import XCTest
@testable import OripackSwift
@testable import OripackArchive

final class SecurityHardeningTests: XCTestCase {

    func testSymlinkEscapeRejectedAcrossAllContainers() throws {
        let fm = FileManager.default
        let dest = fm.temporaryDirectory.appendingPathComponent("oripack_symlink_test_\(UUID().uuidString)")
        try fm.createDirectory(at: dest, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dest) }

        let linkURL = dest.appendingPathComponent("sub/escape_link")
        XCTAssertThrowsError(try MacMetadataFilter.validateSymlinkTarget("/etc/passwd", at: linkURL, within: dest))
        XCTAssertThrowsError(try MacMetadataFilter.validateSymlinkTarget("../../outside.txt", at: linkURL, within: dest))
        XCTAssertNoThrow(try MacMetadataFilter.validateSymlinkTarget("../inside.txt", at: linkURL, within: dest))

        // Craft an ORI archive with an escaping symlink
        let evilItem = ArchiveInputItem(
            path: "evil_link",
            data: Data(),
            isDirectory: false,
            permissions: 0o777,
            symlinkTarget: "../../outside_secret.txt"
        )
        let oriData = try OriArchive.create(items: [evilItem], codec: .lz4, level: .fast)
        XCTAssertThrowsError(try OriArchive.extractAll(from: oriData, to: dest))

        // Craft a TAR archive with an escaping symlink
        let tarData = try TarArchive.create(items: [evilItem], compression: .none)
        XCTAssertThrowsError(try TarArchive.extractAll(from: tarData, to: dest, compression: .none))
    }

    func testSymlinkAncestorWriteBlocked() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("oripack_anc_\(UUID().uuidString)")
        let outside = fm.temporaryDirectory.appendingPathComponent("oripack_out_\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        defer {
            try? fm.removeItem(at: root)
            try? fm.removeItem(at: outside)
        }

        let symDir = root.appendingPathComponent("linked_dir")
        try fm.createSymbolicLink(atPath: symDir.path, withDestinationPath: outside.path)

        let targetFile = symDir.appendingPathComponent("pwned.txt")
        XCTAssertThrowsError(try MacMetadataFilter.ensureNoSymlinkAncestors(for: targetFile, within: root))
    }

    func testCraftedLzipHugeAllocationAbortsFast() {
        // 36-byte crafted LZIP stream claiming 1.5 GiB uncompressed size
        var crafted = Data([0x4C, 0x5A, 0x49, 0x50, 0x01, 0x0C]) // "LZIP" v1, dict=12
        crafted.append(contentsOf: [0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09]) // 10-byte dummy LZMA payload
        // 20-byte trailer: CRC32 (4B) + exp_data_size (8B = 1.5 GiB) + exp_member_size (8B = 36)
        crafted.append(contentsOf: [0x00, 0x00, 0x00, 0x00])
        var hugeSize: UInt64 = 1_500_000_000
        withUnsafeBytes(of: &hugeSize) { crafted.append(contentsOf: $0) }
        var memSize: UInt64 = 36
        withUnsafeBytes(of: &memSize) { crafted.append(contentsOf: $0) }

        let start = DispatchTime.now().uptimeNanoseconds
        XCTAssertThrowsError(try OripackEngine.decompressLzip(crafted))
        let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000.0
        XCTAssertLessThan(elapsedMs, 500.0, "Crafted LZIP DoS must abort quickly")
    }

    func testVaultRejectsExtremePBKDF2Iterations() {
        var fakeVault = Data("ORIVAULT".utf8)
        fakeVault.append(contentsOf: [0x01, 0x00]) // version 1
        fakeVault.append(contentsOf: [0x00, 0x00]) // flags
        var extremeIter: UInt32 = UInt32.max
        withUnsafeBytes(of: &extremeIter) { fakeVault.append(contentsOf: $0) }
        fakeVault.append(Data(count: 64)) // salt + dummy ciphertext

        let start = DispatchTime.now().uptimeNanoseconds
        XCTAssertThrowsError(try OripackVault.decrypt(data: fakeVault, password: "secret"))
        let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000.0
        XCTAssertLessThan(elapsedMs, 200.0, "Extreme PBKDF2 iterations must be rejected immediately")
    }

    func testDecimalVolumeSizeParsing() {
        XCTAssertEqual(OripackVolumePreset.parseByteSize("5 MB"), 5 * 1024 * 1024)
        XCTAssertEqual(OripackVolumePreset.parseByteSize("1.5 GB"), Int64((1.5 * 1024.0 * 1024.0 * 1024.0).rounded()))
        XCTAssertEqual(OripackVolumePreset.parseByteSize("2.5 MB"), Int64((2.5 * 1024.0 * 1024.0).rounded()))
        XCTAssertNil(OripackVolumePreset.parseByteSize("invalid_size"))
    }

    func testSevenZipHandlesDashPrefixedFilenameSafely() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("oripack_7z_dash_\(UUID().uuidString)")
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        let dashFile = tmp.appendingPathComponent("-leading-dash.txt")
        try Data("safe payload".utf8).write(to: dashFile)
        let out7z = tmp.appendingPathComponent("out.7z")

        let res = try OripackExtendedEngine.compress(urls: [dashFile], format: .sevenZip, to: out7z)
        XCTAssertGreaterThan(res.outputBytes, 0)
    }
}

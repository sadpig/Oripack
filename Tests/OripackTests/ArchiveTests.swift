import XCTest
import Foundation
import CoreFoundation
import OripackSwift
import OripackArchive

final class ArchiveTests: XCTestCase {

    private func makeSampleItems() -> [ArchiveInputItem] {
        let readme = Data("# Oripack 折匣\nClean-room compression & archive suite.\n".utf8)
        let json = Data("{\"hello\":\"world\",\"items\":[1,2,3]}\n".utf8)
        let largeText = Data(repeating: 0x41, count: 150_000)
        return [
            ArchiveInputItem(path: "docs/", isDirectory: true),
            ArchiveInputItem(path: "docs/README.md", data: readme),
            ArchiveInputItem(path: "data/log.json", data: json),
            ArchiveInputItem(path: "data/large.txt", data: largeText),
            ArchiveInputItem(path: ".DS_Store", data: Data([1, 2, 3, 4])),
            ArchiveInputItem(path: "__MACOSX/._README.md", data: Data([5, 6, 7, 8])),
            ArchiveInputItem(path: "docs/._secret", data: Data([9, 10]))
        ]
    }

    // MARK: - ZIP Tests

    func testZipRoundTripCleanStripAndSelectiveExtract() throws {
        let items = makeSampleItems()
        let zipData = try ZipArchive.create(items: items, method: .deflate, level: .balanced, cleanMacMetadata: true)

        let toc = try ZipArchive.list(data: zipData)
        XCTAssertFalse(toc.contains(where: { $0.path.contains(".DS_Store") || $0.path.contains("__MACOSX") || $0.path.contains("._") }))
        XCTAssertEqual(toc.count, 4)

        let target = try XCTUnwrap(toc.first(where: { $0.path == "docs/README.md" }))
        let extracted = try ZipArchive.extractEntry(target, from: zipData)
        XCTAssertEqual(String(data: extracted, encoding: .utf8), "# Oripack 折匣\nClean-room compression & archive suite.\n")
    }

    func testZip64RoundTripAndUnzipCLIInterop() throws {
        let items = makeSampleItems().filter { !MacMetadataFilter.isMacMetadata(path: $0.path) }
        let zip64Data = try ZipArchive.create(items: items, method: .deflate, level: .balanced, cleanMacMetadata: true, forceZip64: true)

        let toc = try ZipArchive.list(data: zip64Data)
        XCTAssertEqual(toc.count, 4)
        let largeEntry = try XCTUnwrap(toc.first(where: { $0.path == "data/large.txt" }))
        let extractedLarge = try ZipArchive.extractEntry(largeEntry, from: zip64Data)
        XCTAssertEqual(extractedLarge, Data(repeating: 0x41, count: 150_000))

        // Verify with macOS /usr/bin/unzip -t
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("oripack_zip_test_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let zipURL = tmpDir.appendingPathComponent("test.zip")
        try zip64Data.write(to: zipURL)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        proc.arguments = ["-t", zipURL.path]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        try proc.run()
        proc.waitUntilExit()
        let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        XCTAssertEqual(proc.terminationStatus, 0, "unzip -t failed: \(output)")
    }

    func testZipCJKFilenameFallbackDecoding() throws {
        let gbkCF = CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        let gbkEncoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(gbkCF))
        let gbkName = "中文测试文件/报告.txt"
        let gbkData = try XCTUnwrap(gbkName.data(using: gbkEncoding))
        XCTAssertEqual(CJKFilenameDecoder.decode(gbkData, utf8Flag: false, preference: .auto), gbkName)

        let sjisCF = CFStringEncoding(CFStringEncodings.dosJapanese.rawValue)
        let sjisEncoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(sjisCF))
        let sjisName = "日本語テスト/仕様書.txt"
        let sjisData = try XCTUnwrap(sjisName.data(using: sjisEncoding))
        XCTAssertEqual(CJKFilenameDecoder.decode(sjisData, utf8Flag: false, preference: .shiftJIS), sjisName)
    }

    func testZipRejectsPathTraversal() throws {
        XCTAssertThrowsError(try MacMetadataFilter.sanitizeRelativePath("../../etc/passwd"))
        XCTAssertThrowsError(try MacMetadataFilter.sanitizeRelativePath("foo/../../bar"))
    }

    // MARK: - TAR Tests

    func testTarAllCompressionsAndPAXUTF8() throws {
        let longUTF8Path = "归档目录/这是一个非常长的中文路径用来触发PAX扩展头测试_\(String(repeating: "a", count: 110)).txt"
        let content = Data("PAX UTF-8 TAR payload\n".utf8)
        let items = [
            ArchiveInputItem(path: "normal/hello.txt", data: Data("hello".utf8)),
            ArchiveInputItem(path: longUTF8Path, data: content)
        ]

        for comp in TarCompression.allCases {
            let tarBytes = try TarArchive.create(items: items, compression: comp, level: .balanced)
            let listed = try TarArchive.list(data: tarBytes, compression: comp)
            XCTAssertEqual(listed.count, 2, "TAR list count mismatch for \(comp)")
            let extracted = try TarArchive.extractEntry(path: longUTF8Path, from: tarBytes, compression: comp)
            XCTAssertEqual(extracted, content, "TAR extract mismatch for \(comp)")
        }
    }

    func testTarGzipInteropWithSystemTarCLI() throws {
        let items = [
            ArchiveInputItem(path: "project/", isDirectory: true),
            ArchiveInputItem(path: "project/测试文件.txt", data: Data("Oripack TAR+GZIP interop!".utf8)),
            ArchiveInputItem(path: "project/data.bin", data: Data(repeating: 0x5A, count: 65536))
        ]
        let tgzData = try TarArchive.create(items: items, compression: .gzip, level: .balanced)

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("oripack_tar_test_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let tgzURL = tmpDir.appendingPathComponent("archive.tar.gz")
        try tgzData.write(to: tgzURL)

        // Verify with /usr/bin/tar -tzf
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        proc.arguments = ["-tzf", tgzURL.path]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        try proc.run()
        proc.waitUntilExit()
        let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        XCTAssertEqual(proc.terminationStatus, 0, "tar -tzf failed: \(out)")
        XCTAssertTrue(out.contains("project/data.bin"))
    }

    // MARK: - .ori Parallel Archive Tests

    func testOriArchiveParallelPackBrowseAndRandomAccessExtract() throws {
        let bigPayload = Data((0..<2_500_000).map { UInt8($0 & 0xFF) })
        let items = [
            ArchiveInputItem(path: "folder/", isDirectory: true),
            ArchiveInputItem(path: "folder/small.txt", data: Data("small file".utf8)),
            ArchiveInputItem(path: "folder/big_multiblock.bin", data: bigPayload),
            ArchiveInputItem(path: ".DS_Store", data: Data([1, 2, 3]))
        ]

        let oriData = try OriArchive.create(items: items, codec: .oriz, level: .balanced, blockSize: 524_288, cleanMacMetadata: true)
        let toc = try OriArchive.list(data: oriData)
        XCTAssertEqual(toc.count, 3)

        let bigEntry = try XCTUnwrap(toc.first(where: { $0.path == "folder/big_multiblock.bin" }))
        XCTAssertGreaterThan(bigEntry.blocks.count, 1)

        let extracted = try OriArchive.extractEntry(bigEntry, from: oriData)
        XCTAssertEqual(extracted, bigPayload)

        // Verify corruption detection via XXH64
        var corrupted = oriData
        let blkOffset = Int(bigEntry.blocks[0].offset)
        corrupted[blkOffset] ^= 0xFF
        XCTAssertThrowsError(try OriArchive.extractEntry(bigEntry, from: corrupted))
    }
}

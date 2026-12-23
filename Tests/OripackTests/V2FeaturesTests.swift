import XCTest
import Foundation
import CoreFoundation
import OripackSwift
@testable import OripackArchive

final class V2FeaturesTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OripackV2Tests_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    // MARK: - 1. OripackVerifier Tests

    func testVerifierZipValidAndCorruptedPayload() throws {
        let items = [
            ArchiveInputItem(path: "docs/readme.txt", data: Data(repeating: 0x41, count: 4096)),
            ArchiveInputItem(path: "docs/notes.md", data: Data("折匣 Oripack 完整性校验测试内容\n".utf8))
        ]
        let zipData = try ZipArchive.create(items: items, method: .deflate, level: .balanced)
        let zipURL = tempDir.appendingPathComponent("valid.zip")
        try zipData.write(to: zipURL)

        let report = try OripackVerifier.verify(url: zipURL)
        XCTAssertTrue(report.isValid)
        XCTAssertEqual(report.format, "ZIP")
        XCTAssertEqual(report.checkedEntries, 2)
        XCTAssertTrue(report.failedEntries.isEmpty)
        XCTAssertEqual(report.totalBytes, Int64(items[0].data.count + items[1].data.count))
        XCTAssertGreaterThan(report.elapsedSeconds, 0)
        XCTAssertGreaterThan(report.throughputMBps, 0)

        // Flip a byte inside the first entry's local payload (after 30-byte LFH + filename length)
        let entries = try ZipArchive.list(data: zipData)
        let targetEntry = entries[0]
        var corrupted = zipData
        let nameLen = Int(corrupted.readUInt16LE(at: Int(targetEntry.localHeaderOffset) + 26))
        let extraLen = Int(corrupted.readUInt16LE(at: Int(targetEntry.localHeaderOffset) + 28))
        let payloadOffset = Int(targetEntry.localHeaderOffset) + 30 + nameLen + extraLen
        corrupted[payloadOffset + 2] ^= 0xFF

        let badURL = tempDir.appendingPathComponent("corrupt.zip")
        try corrupted.write(to: badURL)

        let badReport = try OripackVerifier.verify(url: badURL)
        XCTAssertFalse(badReport.isValid)
        XCTAssertEqual(badReport.checkedEntries, 2)
        XCTAssertTrue(badReport.failedEntries.contains(targetEntry.path))
    }

    func testVerifierOriValidAndCorruptedBlockAndTOC() throws {
        let items = [
            ArchiveInputItem(path: "alpha.bin", data: Data((0..<8192).map { UInt8($0 & 0xFF) })),
            ArchiveInputItem(path: "beta.txt", data: Data(String(repeating: "OripackXXH64!", count: 300).utf8))
        ]
        let oriData = try OriArchive.create(items: items, codec: .oriz, level: .balanced)
        let oriURL = tempDir.appendingPathComponent("archive.ori")
        try oriData.write(to: oriURL)

        let okReport = try OripackVerifier.verify(url: oriURL)
        XCTAssertTrue(okReport.isValid)
        XCTAssertEqual(okReport.format, "ORI")
        XCTAssertEqual(okReport.checkedEntries, 2)
        XCTAssertTrue(okReport.failedEntries.isEmpty)
        XCTAssertEqual(okReport.totalBytes, Int64(items[0].data.count + items[1].data.count))

        // Corrupt a data block byte inside alpha.bin
        let entries = try OriArchive.list(data: oriData)
        let firstEntry = entries[0]
        var badBlock = oriData
        let blkOffset = Int(firstEntry.blocks[0].offset)
        badBlock[blkOffset + 1] ^= 0x55
        let badBlockURL = tempDir.appendingPathComponent("badblock.ori")
        try badBlock.write(to: badBlockURL)

        let badBlockReport = try OripackVerifier.verify(url: badBlockURL)
        XCTAssertFalse(badBlockReport.isValid)
        XCTAssertTrue(badBlockReport.failedEntries.contains("alpha.bin"))

        // Corrupt TOC bytes at end of file
        var badTOC = oriData
        badTOC[badTOC.count - 1] ^= 0xFF
        let badTOCURL = tempDir.appendingPathComponent("badtoc.ori")
        try badTOC.write(to: badTOCURL)

        let badTOCReport = try OripackVerifier.verify(url: badTOCURL)
        XCTAssertFalse(badTOCReport.isValid)
        XCTAssertTrue(badTOCReport.failedEntries.contains("<TOC>"))
    }

    func testVerifierTarGzAndCorruptedStream() throws {
        let items = [
            ArchiveInputItem(path: "proj/app.swift", data: Data("print(\"hello oripack\")\n".utf8)),
            ArchiveInputItem(path: "proj/data.json", data: Data("{\"v\":2}\n".utf8))
        ]
        let tgzData = try TarArchive.create(items: items, compression: .gzip, level: .balanced)
        let tgzURL = tempDir.appendingPathComponent("proj.tar.gz")
        try tgzData.write(to: tgzURL)

        let report = try OripackVerifier.verify(url: tgzURL)
        XCTAssertTrue(report.isValid)
        XCTAssertEqual(report.checkedEntries, 2)
        XCTAssertTrue(report.failedEntries.isEmpty)

        // Flip byte near end (GZIP CRC32 trailer)
        var badTgz = tgzData
        badTgz[badTgz.count - 5] ^= 0xAA
        let badURL = tempDir.appendingPathComponent("bad.tar.gz")
        try badTgz.write(to: badURL)

        let badReport = try OripackVerifier.verify(url: badURL)
        XCTAssertFalse(badReport.isValid)
        XCTAssertFalse(badReport.failedEntries.isEmpty)
    }

    // MARK: - 2. OripackVault (AES-256-GCM `.oriv`) Tests

    func testVaultEncryptDecryptAndWrongPasswordAndTamperDetection() throws {
        let secret = Data("机密文档：Oripack v2.0 AES-256-GCM + PBKDF2-HMAC-SHA256 + HKDF".utf8)
        let password = "CorrectHorseBatteryStaple!2026"

        let vault1 = try OripackVault.encrypt(data: secret, password: password)
        let vault2 = try OripackVault.encrypt(data: secret, password: password)

        // Unique random salt + nonce guarantees non-deterministic ciphertext
        XCTAssertNotEqual(vault1, vault2)
        XCTAssertTrue(OripackVault.isEncryptedVault(data: vault1))
        XCTAssertFalse(OripackVault.isEncryptedVault(data: secret))

        // Correct password succeeds
        let decrypted = try OripackVault.decrypt(data: vault1, password: password)
        XCTAssertEqual(decrypted, secret)

        // Wrong password throws .wrongPasswordOrCorrupted
        XCTAssertThrowsError(try OripackVault.decrypt(data: vault1, password: "WrongPassword")) { err in
            XCTAssertEqual(err as? OripackVaultError, .wrongPasswordOrCorrupted)
        }

        // Empty password rejected
        XCTAssertThrowsError(try OripackVault.encrypt(data: secret, password: "")) { err in
            XCTAssertEqual(err as? OripackVaultError, .emptyPassword)
        }

        // Tampered ciphertext byte fails GCM tag check
        var tamperedBody = vault1
        tamperedBody[tamperedBody.count - 1] ^= 0x01
        XCTAssertThrowsError(try OripackVault.decrypt(data: tamperedBody, password: password)) { err in
            XCTAssertEqual(err as? OripackVaultError, .wrongPasswordOrCorrupted)
        }

        // Tampered AAD header byte (reserved flags at offset 10) fails GCM AAD check
        var tamperedHeader = vault1
        tamperedHeader[10] ^= 0x01
        XCTAssertThrowsError(try OripackVault.decrypt(data: tamperedHeader, password: password)) { err in
            XCTAssertEqual(err as? OripackVaultError, .wrongPasswordOrCorrupted)
        }
    }

    func testVaultCompressEncryptedAndExtractEncryptedAndVerify() throws {
        let folder = tempDir.appendingPathComponent("SecretFolder")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let fileA = folder.appendingPathComponent("keys.txt")
        let payload = Data("top-secret-payload-999999".utf8)
        try payload.write(to: fileA)

        let pwd = "OripackVaultPassword#42"
        let encRes = try OripackVault.compressEncrypted(
            urls: [folder],
            format: .ori,
            password: pwd
        )
        XCTAssertEqual(encRes.outputURL.pathExtension, "oriv")
        XCTAssertTrue(OripackVault.isEncryptedVault(url: encRes.outputURL))

        // Verify vault with right & wrong passwords
        let goodVerify = try OripackVerifier.verifyVault(url: encRes.outputURL, password: pwd)
        XCTAssertTrue(goodVerify.isValid)
        XCTAssertGreaterThanOrEqual(goodVerify.checkedEntries, 1)

        let badVerify = try OripackVerifier.verifyVault(url: encRes.outputURL, password: "nope")
        XCTAssertFalse(badVerify.isValid)

        // Zero-extract memory unlock for Explorer
        let unlocked = try OripackVault.decryptArchiveData(from: encRes.outputURL, password: pwd)
        XCTAssertEqual(unlocked.detectedFormat, .ori)
        let entries = try OriArchive.list(data: unlocked.data)
        XCTAssertTrue(entries.contains { $0.path.hasSuffix("keys.txt") })

        // Remove source folder and extract encrypted vault
        try FileManager.default.removeItem(at: folder)
        let extRes = try OripackVault.extractEncrypted(url: encRes.outputURL, password: pwd, mode: .smart)
        let restoredFile = extRes.outputURL.appendingPathComponent("keys.txt")
        XCTAssertEqual(try Data(contentsOf: restoredFile), payload)
    }

    // MARK: - 3. OripackSplitter Tests

    func testSplitterSplitJoinAndQuickActionsAutoExtract() throws {
        // Create an .ori archive with incompressible PRNG bytes large enough to split into 3+ volumes
        let srcFile = tempDir.appendingPathComponent("dataset.bin")
        var randomBytes = Data(count: 10_000)
        var state: UInt64 = 0x85EB_CA6B_C2B2_AE35
        for i in 0..<randomBytes.count {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            randomBytes[i] = UInt8(truncatingIfNeeded: state)
        }
        try randomBytes.write(to: srcFile)

        let compRes = try OripackQuickActions.compress(urls: [srcFile], format: .ori)
        let origArchiveData = try Data(contentsOf: compRes.outputURL)
        let volSize = max(Int64(512), Int64(origArchiveData.count / 3))

        let volumes = try OripackSplitter.split(fileURL: compRes.outputURL, volumeSizeBytes: volSize, deleteOriginal: true)
        XCTAssertGreaterThanOrEqual(volumes.count, 3)
        XCTAssertTrue(volumes[0].lastPathComponent.hasSuffix(".ori.001"))
        XCTAssertTrue(volumes[1].lastPathComponent.hasSuffix(".ori.002"))
        XCTAssertTrue(OripackSplitter.isSplitVolume(url: volumes[0]))
        XCTAssertFalse(OripackSplitter.isSplitVolume(url: srcFile))
        XCTAssertTrue(OripackQuickActions.isSupportedArchive(url: volumes[0]))

        // Manual join from .002 (auto-discovers from .001)
        let joinedURL = tempDir.appendingPathComponent("reassembled.ori")
        let merged = try OripackSplitter.join(firstVolumeURL: volumes[1], outputURL: joinedURL)
        XCTAssertEqual(try Data(contentsOf: merged), origArchiveData)

        // Verify split volume directly via OripackVerifier
        let verifyReport = try OripackVerifier.verify(url: volumes[0])
        XCTAssertTrue(verifyReport.isValid)
        XCTAssertEqual(verifyReport.checkedEntries, 1)

        // Auto-extract split volume directly via OripackQuickActions.extract
        try FileManager.default.removeItem(at: srcFile)
        let extRes = try OripackQuickActions.extract(archiveURL: volumes[0], mode: .smart)
        XCTAssertEqual(try Data(contentsOf: extRes.outputURL), randomBytes)
    }

    func testVolumePresetsAndSizeParser() {
        XCTAssertNil(OripackVolumePreset.none.byteSize)
        XCTAssertEqual(OripackVolumePreset.mb10.byteSize, 10 * 1024 * 1024)
        XCTAssertEqual(OripackVolumePreset.mb25.byteSize, 25 * 1024 * 1024)
        XCTAssertEqual(OripackVolumePreset.mb100.byteSize, 100 * 1024 * 1024)
        XCTAssertEqual(OripackVolumePreset.mb700.byteSize, 700 * 1024 * 1024)
        XCTAssertEqual(OripackVolumePreset.gb4.byteSize, 4 * 1024 * 1024 * 1024)

        XCTAssertEqual(OripackVolumePreset.parseByteSize("10MB"), 10 * 1024 * 1024)
        XCTAssertEqual(OripackVolumePreset.parseByteSize("4GB"), 4 * 1024 * 1024 * 1024)
        XCTAssertEqual(OripackVolumePreset.parseByteSize("512KB"), 512 * 1024)
        XCTAssertEqual(OripackVolumePreset.parseByteSize("8192"), 8192)
        XCTAssertNil(OripackVolumePreset.parseByteSize("none"))
    }

    // MARK: - 4. ArchiveExclusionPreset & ArchiveExclusionFilter Tests

    func testExclusionFilterPresetsAndGlobsAndCollectFiltered() throws {
        let projectDir = tempDir.appendingPathComponent("MyProject")
        let fm = FileManager.default
        try fm.createDirectory(at: projectDir.appendingPathComponent("src"), withIntermediateDirectories: true)
        try fm.createDirectory(at: projectDir.appendingPathComponent(".git/objects"), withIntermediateDirectories: true)
        try fm.createDirectory(at: projectDir.appendingPathComponent("node_modules/pkg"), withIntermediateDirectories: true)
        try fm.createDirectory(at: projectDir.appendingPathComponent(".build/debug"), withIntermediateDirectories: true)
        try fm.createDirectory(at: projectDir.appendingPathComponent("__pycache__"), withIntermediateDirectories: true)

        try Data("print(1)".utf8).write(to: projectDir.appendingPathComponent("src/main.swift"))
        try Data("noise".utf8).write(to: projectDir.appendingPathComponent(".DS_Store"))
        try Data("ref".utf8).write(to: projectDir.appendingPathComponent(".git/HEAD"))
        try Data("js".utf8).write(to: projectDir.appendingPathComponent("node_modules/pkg/index.js"))
        try Data("bin".utf8).write(to: projectDir.appendingPathComponent(".build/debug/app"))
        try Data("pyc".utf8).write(to: projectDir.appendingPathComponent("__pycache__/mod.pyc"))
        try Data("log".utf8).write(to: projectDir.appendingPathComponent("src/debug.log"))

        let filter = ArchiveExclusionFilter(
            presets: [.macMetadata, .vcs, .buildArtifacts],
            customPatterns: ["*.log"]
        )
        XCTAssertTrue(filter.shouldExclude(path: "MyProject/.DS_Store"))
        XCTAssertTrue(filter.shouldExclude(path: "MyProject/.git/HEAD"))
        XCTAssertTrue(filter.shouldExclude(path: "MyProject/node_modules/pkg/index.js"))
        XCTAssertTrue(filter.shouldExclude(path: "MyProject/.build/debug/app"))
        XCTAssertTrue(filter.shouldExclude(path: "MyProject/src/debug.log"))
        XCTAssertFalse(filter.shouldExclude(path: "MyProject/src/main.swift"))

        let collected = try ArchiveInputItem.collectFiltered(from: projectDir, filter: filter)
        let paths = collected.map(\.path)
        XCTAssertTrue(paths.contains("MyProject/src/main.swift"))
        XCTAssertFalse(paths.contains { $0.contains(".DS_Store") })
        XCTAssertFalse(paths.contains { $0.contains(".git") })
        XCTAssertFalse(paths.contains { $0.contains("node_modules") })
        XCTAssertFalse(paths.contains { $0.contains(".build") })
        XCTAssertFalse(paths.contains { $0.contains("__pycache__") })
        XCTAssertFalse(paths.contains { $0.hasSuffix(".log") })
    }

    // MARK: - 5. OripackPreset & OripackPostAction Tests

    func testNamedPresetsAndPostActions() throws {
        let projectDir = tempDir.appendingPathComponent("Repo")
        let fm = FileManager.default
        try fm.createDirectory(at: projectDir.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try fm.createDirectory(at: projectDir.appendingPathComponent("node_modules"), withIntermediateDirectories: true)
        try Data("code".utf8).write(to: projectDir.appendingPathComponent("app.swift"))
        try Data("git".utf8).write(to: projectDir.appendingPathComponent(".git/config"))
        try Data("dep".utf8).write(to: projectDir.appendingPathComponent("node_modules/a.js"))

        // devSourceClean preset excludes .git and node_modules
        let cleanRes = try OripackQuickActions.compress(urls: [projectDir], preset: .devSourceClean)
        let entries = try ZipArchive.list(url: cleanRes.outputURL)
        XCTAssertTrue(entries.contains { $0.path.hasSuffix("app.swift") })
        XCTAssertFalse(entries.contains { $0.path.contains(".git") || $0.path.contains("node_modules") })

        // privateVault requires password
        XCTAssertThrowsError(try OripackQuickActions.compress(urls: [projectDir], preset: .privateVault)) { err in
            XCTAssertEqual(err as? OripackVaultError, .emptyPassword)
        }
        let vaultRes = try OripackQuickActions.compress(urls: [projectDir], preset: .privateVault, password: "vault-pass")
        XCTAssertTrue(OripackVault.isEncryptedVault(url: vaultRes.outputURL))

        // Post-action deleteArchiveAfterExtract removes archive after extract
        let single = tempDir.appendingPathComponent("solo.txt")
        try Data("post-action-test".utf8).write(to: single)
        let zipRes = try OripackQuickActions.compress(urls: [single], preset: .fastOri)
        try fm.removeItem(at: single)
        _ = try OripackQuickActions.extract(
            archiveURL: zipRes.outputURL,
            mode: .smart,
            postAction: .deleteArchiveAfterExtract
        )
        XCTAssertFalse(fm.fileExists(atPath: zipRes.outputURL.path))
        XCTAssertTrue(fm.fileExists(atPath: single.path))
    }

    // MARK: - 6. OripackArchiveAnalyzer Tests

    func testAnalyzerNormalEncryptedSplitAndBombRisk() throws {
        // Normal .ori archive
        let normalItems = [ArchiveInputItem(path: "hello.txt", data: Data("hello world".utf8))]
        let normalURL = tempDir.appendingPathComponent("normal.ori")
        try OriArchive.create(items: normalItems, codec: .oriz).write(to: normalURL)

        let normalReport = try OripackArchiveAnalyzer.analyze(url: normalURL)
        XCTAssertEqual(normalReport.format, "ORI")
        XCTAssertEqual(normalReport.entryCount, 1)
        XCTAssertEqual(normalReport.totalUncompressedBytes, 11)
        XCTAssertGreaterThan(normalReport.archiveSizeBytes, 0)
        XCTAssertFalse(normalReport.isArchiveBombRisk)
        XCTAssertFalse(normalReport.isEncrypted)
        XCTAssertFalse(normalReport.isSplitVolume)
        XCTAssertEqual(normalReport.detectedEncoding, .utf8)

        // Encrypted .oriv vault analysis
        let vaultURL = tempDir.appendingPathComponent("secret.oriv")
        try OripackVault.encrypt(data: Data("secret".utf8), password: "pw").write(to: vaultURL)
        let vaultReport = try OripackArchiveAnalyzer.analyze(url: vaultURL)
        XCTAssertEqual(vaultReport.format, "ORIV")
        XCTAssertTrue(vaultReport.isEncrypted)
        XCTAssertFalse(vaultReport.isArchiveBombRisk)

        // Archive bomb detection: 12 MiB of zeros compresses > 1000x in OriZ/DEFLATE
        let zeroBombData = Data(count: 12 * 1024 * 1024)
        let bombItems = [ArchiveInputItem(path: "zeros.bin", data: zeroBombData)]
        let bombOriURL = tempDir.appendingPathComponent("bomb.ori")
        try OriArchive.create(items: bombItems, codec: .oriz, level: .fast).write(to: bombOriURL)

        let bombReport = try OripackArchiveAnalyzer.analyze(url: bombOriURL)
        XCTAssertTrue(bombReport.isArchiveBombRisk)
        XCTAssertNotNil(bombReport.bombRiskReason)
        XCTAssertGreaterThan(bombReport.expansionFactor, 1000.0)

        // Path traversal bomb risk check directly via evaluator
        let (traversalRisk, traversalReason) = OripackArchiveAnalyzer.evaluateBombRisk(
            entryCount: 1,
            paths: ["../../etc/passwd"],
            totalUncompressedBytes: 100,
            archiveSizeBytes: 100
        )
        XCTAssertTrue(traversalRisk)
        XCTAssertNotNil(traversalReason)

        // Split volume analysis
        let zipItems = [ArchiveInputItem(path: "splitme.txt", data: Data((0..<6000).map { UInt8(($0 * 31) & 0xFF) }))]
        let zipURL = tempDir.appendingPathComponent("multi.zip")
        try ZipArchive.create(items: zipItems, method: .store).write(to: zipURL)
        let vols = try OripackSplitter.split(fileURL: zipURL, volumeSizeBytes: 2048, deleteOriginal: true)

        let splitReport = try OripackArchiveAnalyzer.analyze(url: vols[0])
        XCTAssertTrue(splitReport.isSplitVolume)
        XCTAssertEqual(splitReport.volumeCount, vols.count)
        XCTAssertEqual(splitReport.entryCount, 1)
    }

    func testAnalyzerDetectsLegacyGBKZipEncoding() throws {
        // Construct a minimal valid store ZIP with raw GBK filename bytes and UTF-8 Bit 11 = 0
        let cfEnc = CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        let gbkEncoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cfEnc))
        let gbkName = try XCTUnwrap("中文报告.txt".data(using: gbkEncoding))
        let payload = Data("GBK payload".utf8)
        let crc = OripackEngine.crc32(payload)

        var zip = Data()
        // Local File Header
        zip.appendUInt32LE(0x04034B50)
        zip.appendUInt16LE(20)
        zip.appendUInt16LE(0) // flags: NO UTF-8 bit 11
        zip.appendUInt16LE(0) // store
        zip.appendUInt16LE(0)
        zip.appendUInt16LE(0)
        zip.appendUInt32LE(crc)
        zip.appendUInt32LE(UInt32(payload.count))
        zip.appendUInt32LE(UInt32(payload.count))
        zip.appendUInt16LE(UInt16(gbkName.count))
        zip.appendUInt16LE(0)
        zip.append(gbkName)
        zip.append(payload)

        let cdOffset = UInt32(zip.count)
        var cd = Data()
        cd.appendUInt32LE(0x02014B50)
        cd.appendUInt16LE(0x0014)
        cd.appendUInt16LE(20)
        cd.appendUInt16LE(0) // flags: NO UTF-8 bit 11
        cd.appendUInt16LE(0) // store
        cd.appendUInt16LE(0)
        cd.appendUInt16LE(0)
        cd.appendUInt32LE(crc)
        cd.appendUInt32LE(UInt32(payload.count))
        cd.appendUInt32LE(UInt32(payload.count))
        cd.appendUInt16LE(UInt16(gbkName.count))
        cd.appendUInt16LE(0)
        cd.appendUInt16LE(0)
        cd.appendUInt16LE(0)
        cd.appendUInt16LE(0)
        cd.appendUInt32LE(0)
        cd.appendUInt32LE(0)
        cd.append(gbkName)

        zip.append(cd)
        // EOCD
        zip.appendUInt32LE(0x06054B50)
        zip.appendUInt16LE(0)
        zip.appendUInt16LE(0)
        zip.appendUInt16LE(1)
        zip.appendUInt16LE(1)
        zip.appendUInt32LE(UInt32(cd.count))
        zip.appendUInt32LE(cdOffset)
        zip.appendUInt16LE(0)

        let gbkZipURL = tempDir.appendingPathComponent("legacy_gbk.zip")
        try zip.write(to: gbkZipURL)

        let report = try OripackArchiveAnalyzer.analyze(url: gbkZipURL)
        XCTAssertEqual(report.detectedEncoding, .gbk)
        XCTAssertEqual(report.entryCount, 1)
    }
}

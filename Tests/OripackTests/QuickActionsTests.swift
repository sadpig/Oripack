import XCTest
import Foundation
@testable import OripackArchive

final class QuickActionsTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OripackQuickActionsTests_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    func testSingleFileCompressAndSmartExtractZip() throws {
        let srcFile = tempDir.appendingPathComponent("测试报告.txt")
        let content = Data("折匣 Oripack 纯自研压缩测试内容 1234567890\n".utf8)
        try content.write(to: srcFile)

        let compRes = try OripackQuickActions.compress(urls: [srcFile], format: .zip)
        XCTAssertTrue(FileManager.default.fileExists(atPath: compRes.outputURL.path))
        XCTAssertEqual(compRes.outputURL.lastPathComponent, "测试报告.zip")

        // Remove original so smart extract places 测试报告.txt directly into tempDir
        try FileManager.default.removeItem(at: srcFile)

        let extRes = try OripackQuickActions.extract(archiveURL: compRes.outputURL, mode: .smart)
        XCTAssertEqual(extRes.outputURL.lastPathComponent, "测试报告.txt")
        let restored = try Data(contentsOf: extRes.outputURL)
        XCTAssertEqual(restored, content)
    }

    func testMultiFileCompressOriAndSmartExtractSubfolder() throws {
        let fileA = tempDir.appendingPathComponent("a.txt")
        let fileB = tempDir.appendingPathComponent("b.json")
        try Data("alpha alpha alpha".utf8).write(to: fileA)
        try Data("{\"key\":\"value\"}".utf8).write(to: fileB)

        let compRes = try OripackQuickActions.compress(urls: [fileA, fileB], format: .ori)
        XCTAssertEqual(compRes.outputURL.pathExtension, "ori")
        XCTAssertTrue(FileManager.default.fileExists(atPath: compRes.outputURL.path))

        // Smart extract of multi-root archive must create a subfolder
        let extRes = try OripackQuickActions.extract(archiveURL: compRes.outputURL, mode: .smart)
        var isDir: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: extRes.outputURL.path, isDirectory: &isDir))
        XCTAssertTrue(isDir.boolValue)
        XCTAssertEqual(try Data(contentsOf: extRes.outputURL.appendingPathComponent("a.txt")), Data("alpha alpha alpha".utf8))
        XCTAssertEqual(try Data(contentsOf: extRes.outputURL.appendingPathComponent("b.json")), Data("{\"key\":\"value\"}".utf8))
    }

    func testCompressTarGzAndCollisionSafeNaming() throws {
        let src = tempDir.appendingPathComponent("notes.md")
        try Data("# Oripack\n".utf8).write(to: src)

        let first = try OripackQuickActions.compress(urls: [src], format: .tarGz)
        let second = try OripackQuickActions.compress(urls: [src], format: .tarGz)
        XCTAssertEqual(first.outputURL.lastPathComponent, "notes.tar.gz")
        XCTAssertEqual(second.outputURL.lastPathComponent, "notes 2.tar.gz")
    }

    func testDefaultExtractCreatesSameNameSubfolderWithoutDoubleNesting() throws {
        // Case 1: Archive containing a differently named file -> extracts into <archiveStem>/
        let payload = Data("zip payload content".utf8)
        let zipData = try ZipArchive.create(
            items: [ArchiveInputItem(path: "inner.txt", data: payload)],
            method: .deflate,
            level: .balanced,
            cleanMacMetadata: true
        )
        let zipURL = tempDir.appendingPathComponent("release_v2.zip")
        try zipData.write(to: zipURL)

        let res1 = try OripackQuickActions.extract(archiveURL: zipURL)
        XCTAssertEqual(res1.outputURL.lastPathComponent, "release_v2")
        XCTAssertEqual(
            try Data(contentsOf: res1.outputURL.appendingPathComponent("inner.txt")),
            payload
        )

        // Case 2: Archive whose sole root folder already equals archive stem -> avoids mypkg/mypkg/
        let nestedZip = try ZipArchive.create(
            items: [ArchiveInputItem(path: "mypkg/readme.txt", data: payload)],
            method: .deflate,
            level: .balanced,
            cleanMacMetadata: true
        )
        let nestedURL = tempDir.appendingPathComponent("mypkg.zip")
        try nestedZip.write(to: nestedURL)

        let res2 = try OripackQuickActions.extract(archiveURL: nestedURL)
        XCTAssertEqual(res2.outputURL.lastPathComponent, "mypkg")
        XCTAssertEqual(
            try Data(contentsOf: res2.outputURL.appendingPathComponent("readme.txt")),
            payload
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: res2.outputURL.appendingPathComponent("mypkg").path))
    }
}

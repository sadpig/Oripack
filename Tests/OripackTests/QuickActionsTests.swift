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
}

import XCTest
import Foundation
@testable import OripackSwift
@testable import OripackArchive

final class ExtendedFormatsTests: XCTestCase {

    func testCleanRoomSnappyAndLzipRoundTrip() throws {
        var bytes = [UInt8]()
        bytes.reserveCapacity(4000)
        for i in 0..<4000 {
            let b: UInt8 = i < 2000 ? UInt8(65 + (i % 26)) : UInt8((i * 37) & 0xFF)
            bytes.append(b)
        }
        let payload = Data(bytes)

        let snappy = try OripackEngine.compressSnappy(payload)
        let snappyBack = try OripackEngine.decompressSnappy(snappy)
        XCTAssertEqual(snappyBack, payload, "Snappy Framing round-trip mismatch")

        let lzip = try OripackEngine.compressLzip(payload, level: .balanced)
        let lzipBack = try OripackEngine.decompressLzip(lzip)
        XCTAssertEqual(lzipBack, payload, "LZIP v1 + LZMA1 round-trip mismatch")
    }

    func testAll17FormatsCompressAndExtractRoundTrip() throws {
        let fm = FileManager.default
        let workDir = fm.temporaryDirectory.appendingPathComponent("oripack_17fmt_\(UUID().uuidString)")
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workDir) }

        let srcDir = workDir.appendingPathComponent("demo_pack")
        try fm.createDirectory(at: srcDir, withIntermediateDirectories: true)
        let expectedText = String(repeating: "折匣 Oripack Keka 18-Format Parity Test 2026!\n", count: 120)
        let fileURL = srcDir.appendingPathComponent("readme.txt")
        try Data(expectedText.utf8).write(to: fileURL)

        // Verify ALL 17 OripackFormatKind formats end-to-end (plus .oriv tested in V2FeaturesTests = 18 formats!)
        for kind in OripackFormatKind.allCases {
            let subWork = workDir.appendingPathComponent("case_\(kind.rawValue)")
            try fm.createDirectory(at: subWork, withIntermediateDirectories: true)

            let archiveURL = subWork.appendingPathComponent("output.\(kind.archiveExtension)")
            let metrics = try OripackExtendedEngine.compress(
                urls: [srcDir],
                format: kind,
                to: archiveURL,
                level: .fast
            )
            XCTAssertGreaterThan(metrics.outputBytes, 0, "Compressed output empty for \(kind.displayName)")
            XCTAssertTrue(fm.fileExists(atPath: archiveURL.path), "Archive missing for \(kind.displayName)")

            let extractRes = try OripackQuickActions.extract(
                archiveURL: archiveURL,
                mode: .subfolder,
                cleanMacMetadata: true
            )
            XCTAssertGreaterThan(extractRes.entryCount, 0, "No entries extracted for \(kind.displayName)")

            // Locate readme.txt anywhere under extractRes.outputURL
            var foundData: Data?
            if let enumerator = fm.enumerator(at: extractRes.outputURL, includingPropertiesForKeys: nil) {
                for case let url as URL in enumerator {
                    if url.lastPathComponent.lowercased() == "readme.txt" {
                        foundData = try Data(contentsOf: url)
                        break
                    }
                }
            }
            XCTAssertEqual(foundData, Data(expectedText.utf8), "Byte-for-byte mismatch for format \(kind.displayName)")
        }
    }
}

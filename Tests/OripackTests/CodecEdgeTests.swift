import XCTest
import Foundation
import OripackSwift

final class CodecEdgeTests: XCTestCase {

    private func deterministicRandomData(count: Int, seed: UInt64 = 0x123456789ABCDEF0) -> Data {
        var data = Data(count: count)
        var s = seed
        data.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            for i in 0..<count {
                s &+= 0x9E3779B97F4A7C15
                var z = s
                z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
                z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
                base[i] = UInt8(truncatingIfNeeded: z ^ (z >> 31))
            }
        }
        return data
    }

    private func compressibleTextData(count: Int) -> Data {
        let phrase = Data("Oripack clean-room compression test line 0123456789 ABCDEFGHIJKLMNOPQRSTUVWXYZ.\n".utf8)
        var out = Data()
        out.reserveCapacity(count + phrase.count)
        while out.count < count {
            out.append(phrase)
        }
        return out.prefix(count)
    }

    func testEdgeCaseLengthsAcrossAllCodecs() throws {
        let lengths = [0, 1, 2, 3, 4, 5, 13, 16, 63, 64, 128, 1024, 65535, 65536, 131073]
        for codec in OriCodec.allCases {
            for len in lengths {
                let input = compressibleTextData(count: len)
                let comp = try OripackEngine.compress(input, codec: codec, level: .balanced)
                let decomp = try OripackEngine.decompress(comp.data, codec: codec, expectedSize: len)
                XCTAssertEqual(decomp.data, input, "Failed round-trip for \(codec.displayName) at length \(len)")
            }
        }
    }

    func testAllLevelsOnMultiHundredKB() throws {
        let input = compressibleTextData(count: 300_000)
        for codec in OriCodec.allCases {
            for level in OriLevel.allCases {
                let comp = try OripackEngine.compress(input, codec: codec, level: level)
                let decomp = try OripackEngine.decompress(comp.data, codec: codec, expectedSize: input.count)
                XCTAssertEqual(decomp.data, input, "Failed \(codec.displayName) level \(level.displayName)")
            }
        }
    }

    func testIncompressibleRandomDataAllCodecs() throws {
        let random = deterministicRandomData(count: 150_000)
        for codec in OriCodec.allCases {
            let comp = try OripackEngine.compress(random, codec: codec, level: .balanced)
            let decomp = try OripackEngine.decompress(comp.data, codec: codec, expectedSize: random.count)
            XCTAssertEqual(decomp.data, random, "Failed incompressible random round-trip for \(codec.displayName)")
        }
    }

    func testParallelBlockCompressDecompress() throws {
        let input = compressibleTextData(count: 3_500_000)
        for codec in [OriCodec.lz4, .deflate, .gzip, .oriz, .oribwt] {
            let comp = try OripackEngine.parallelBlockCompress(input, codec: codec, level: .balanced, blockSize: 524_288)
            let decomp = try OripackEngine.parallelBlockDecompress(comp.data)
            XCTAssertEqual(decomp.data, input, "Failed parallelBlock round-trip for \(codec.displayName)")
        }
    }

    func testCorruptStreamThrowsError() throws {
        let input = compressibleTextData(count: 8192)
        for codec in OriCodec.allCases {
            var comp = try OripackEngine.compress(input, codec: codec, level: .balanced).data
            XCTAssertGreaterThan(comp.count, 4)
            // Corrupt a byte near the middle
            comp[comp.count / 2] ^= 0xFF
            // Also test truncated stream
            let truncated = comp.prefix(max(1, comp.count / 3))
            XCTAssertThrowsError(
                try OripackEngine.decompress(truncated, codec: codec, expectedSize: input.count),
                "Expected error on truncated stream for \(codec.displayName)"
            )
            // For checksummed formats (gzip, lz4 frame, oriz, oribwt), flipping a byte must error or fail size
            if codec != .deflate {
                do {
                    let out = try OripackEngine.decompress(comp, codec: codec, expectedSize: input.count).data
                    XCTAssertNotEqual(out, input)
                } catch {
                    // Expected error
                }
            }
        }
    }

    func testGzipInteropWithSystemGzipCLI() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("oripack_gzip_test_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let original = compressibleTextData(count: 256_000) + deterministicRandomData(count: 32_768)
        let gzData = try OripackEngine.compress(original, codec: .gzip, level: .balanced).data
        let gzURL = tmpDir.appendingPathComponent("oripack_out.gz")
        try gzData.write(to: gzURL)

        // 1. Verify /usr/bin/gzip -t passes
        let testProc = Process()
        testProc.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
        testProc.arguments = ["-t", gzURL.path]
        try testProc.run()
        testProc.waitUntilExit()
        XCTAssertEqual(testProc.terminationStatus, 0, "/usr/bin/gzip -t failed on Oripack gzip output")

        // 2. Verify /usr/bin/gzip -dc produces exact bytes
        let decProc = Process()
        decProc.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
        decProc.arguments = ["-dc", gzURL.path]
        let pipe = Pipe()
        decProc.standardOutput = pipe
        try decProc.run()
        let sysDecoded = pipe.fileHandleForReading.readDataToEndOfFile()
        decProc.waitUntilExit()
        XCTAssertEqual(decProc.terminationStatus, 0)
        XCTAssertEqual(sysDecoded, original)

        // 3. Compress with /usr/bin/gzip -c and decompress with OripackEngine
        let rawURL = tmpDir.appendingPathComponent("raw.bin")
        try original.write(to: rawURL)
        let encProc = Process()
        encProc.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
        encProc.arguments = ["-c", rawURL.path]
        let encPipe = Pipe()
        encProc.standardOutput = encPipe
        try encProc.run()
        let sysGz = encPipe.fileHandleForReading.readDataToEndOfFile()
        encProc.waitUntilExit()
        XCTAssertEqual(encProc.terminationStatus, 0)

        let oriDecoded = try OripackEngine.decompress(sysGz, codec: .gzip).data
        XCTAssertEqual(oriDecoded, original)
    }
}

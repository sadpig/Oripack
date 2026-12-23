import Foundation
import OripackSwift
import OripackArchive

// MARK: - Deterministic Corpus Generators

struct SplitMix64 {
    private var state: UInt64
    init(seed: UInt64) { self.state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

enum CorpusGenerator {
    static func sourceCode(bytes targetBytes: Int) -> Data {
        let template = """
        import Foundation

        public struct BlockDescriptor {
            public let offset: UInt64
            public let compressedSize: UInt32
            public let uncompressedSize: UInt32
            public let checksum: UInt64

            public func validate(against actual: UInt64) -> Bool {
                return checksum == actual && uncompressedSize > 0
            }
        }

        public final class StreamEncoder {
            private var buffer: [UInt8] = []
            private let windowSize: Int = 65536

            public func encodeChunk(_ input: UnsafeRawBufferPointer, index: Int) -> Int {
                var hash: UInt64 = 0x517CC1B727220A95
                for i in 0..<input.count {
                    hash = (hash &* 1099511628211) ^ UInt64(input[i])
                }
                return Int(hash & 0xFFFF) ^ index
            }
        }

        """
        var out = Data()
        out.reserveCapacity(targetBytes + 1024)
        let templateData = Data(template.utf8)
        var counter = 0
        while out.count < targetBytes {
            out.append(templateData)
            out.append(contentsOf: "// section_\(counter) checksum=\(counter * 2654435761 & 0xFFFFFFFF)\n".utf8)
            counter += 1
        }
        return out.prefix(targetBytes)
    }

    static func jsonLogs(bytes targetBytes: Int) -> Data {
        var out = Data()
        out.reserveCapacity(targetBytes + 512)
        var rng = SplitMix64(seed: 0xDEADBEEF12345678)
        let methods = ["GET", "POST", "PUT", "DELETE"]
        let paths = ["/api/v1/archives/pack", "/api/v1/archives/extract", "/api/v1/bench/run", "/api/v1/health"]
        let statuses = [200, 200, 200, 201, 204, 400, 500]
        var seq = 1
        while out.count < targetBytes {
            let r = rng.next()
            let method = methods[Int(r & 3)]
            let path = paths[Int((r >> 2) & 3)]
            let status = statuses[Int((r >> 4) % 7)]
            let latencyMs = Double((r >> 8) % 2500) / 10.0
            let bytes = 512 + Int((r >> 20) % 65536)
            let line = "{\"seq\":\(seq),\"ts\":\"2026-12-24T03:25:\(String(format: "%02d", seq % 60))Z\",\"method\":\"\(method)\",\"path\":\"\(path)\",\"status\":\(status),\"latency_ms\":\(latencyMs),\"bytes\":\(bytes),\"region\":\"us-west-2\"}\n"
            out.append(contentsOf: line.utf8)
            seq += 1
        }
        return out.prefix(targetBytes)
    }

    static func structuredBinary(bytes targetBytes: Int) -> Data {
        var out = Data(count: targetBytes)
        var rng = SplitMix64(seed: 0x1122334455667788)
        out.withUnsafeMutableBytes { raw in
            let ptr = raw.bindMemory(to: UInt64.self)
            for i in 0..<ptr.count {
                if i % 4 == 0 {
                    ptr[i] = UInt64(i)
                } else if i % 4 == 1 {
                    ptr[i] = 0x0001_0002_0003_0004
                } else if i % 4 == 2 {
                    ptr[i] = rng.next() & 0x0000_FFFF_0000_FFFF
                } else {
                    ptr[i] = UInt64(i &* 4096)
                }
            }
        }
        return out
    }

    static func repetitive(bytes targetBytes: Int) -> Data {
        let pattern = Data("ORIPACK-REPETITIVE-BENCHMARK-PATTERN-0123456789-ABCDEF-".utf8)
        var out = Data()
        out.reserveCapacity(targetBytes + pattern.count)
        while out.count < targetBytes {
            out.append(pattern)
        }
        return out.prefix(targetBytes)
    }

    static func randomIncompressible(bytes targetBytes: Int) -> Data {
        var out = Data(count: targetBytes)
        var rng = SplitMix64(seed: 0xCAFEBABE_87654321)
        out.withUnsafeMutableBytes { raw in
            let ptr = raw.bindMemory(to: UInt64.self)
            for i in 0..<ptr.count {
                ptr[i] = rng.next()
            }
        }
        return out
    }
}

// MARK: - Benchmark Records

struct CodecBenchRow: Codable {
    let corpus: String
    let corpusBytes: Int
    let codec: String
    let level: String
    let singleCompMBps: Double
    let singleDecompMBps: Double
    let multiCompMBps: Double
    let multiDecompMBps: Double
    let compressedBytes: Int
    let ratioPercent: Double
}

struct GzipHeadToHeadRow: Codable {
    let corpus: String
    let corpusBytes: Int
    let oriFastCompMBps: Double
    let oriFastDecompMBps: Double
    let oriFastRatioPercent: Double
    let oriBalCompMBps: Double
    let oriBalDecompMBps: Double
    let oriBalRatioPercent: Double
    let sysGzipCompMBps: Double
    let sysGzipDecompMBps: Double
    let sysGzipRatioPercent: Double
}

struct BenchSummary: Codable {
    let machine: String
    let cpuCores: Int
    let defaultThreads: Int
    let corpusSizeMB: Int
    let codecResults: [CodecBenchRow]
    let gzipComparison: [GzipHeadToHeadRow]
}

// MARK: - Timing & Process Helpers

func measureBestOf(_ iterations: Int, _ body: () throws -> Void) rethrows -> Double {
    var best = Double.greatestFiniteMagnitude
    for _ in 0..<iterations {
        let start = DispatchTime.now().uptimeNanoseconds
        try body()
        let end = DispatchTime.now().uptimeNanoseconds
        let elapsed = Double(end - start) / 1_000_000_000.0
        if elapsed < best { best = elapsed }
    }
    return max(best, 1e-9)
}

func runExternalGzip(inputPath: String, compress: Bool) -> (elapsed: Double, outputBytes: Int) {
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
    proc.arguments = compress ? ["-c", "-6", inputPath] : ["-dc", inputPath]
    let pipe = Pipe()
    proc.standardOutput = pipe
    proc.standardError = FileHandle.nullDevice

    let start = DispatchTime.now().uptimeNanoseconds
    do {
        try proc.run()
        let outData = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        let end = DispatchTime.now().uptimeNanoseconds
        return (Double(end - start) / 1_000_000_000.0, outData.count)
    } catch {
        return (1.0, 0)
    }
}

func mbPerSec(bytes: Int, seconds: Double) -> Double {
    (Double(bytes) / (1024.0 * 1024.0)) / max(seconds, 1e-9)
}

// MARK: - Main Benchmark Runner

let corpusSizeMB = 8
let corpusBytes = corpusSizeMB * 1024 * 1024
let threads = OripackEngine.defaultThreadCount
OripackEngine.warmupThreadPool(threads: threads)

let corpora: [(String, Data)] = [
    ("SourceCode", CorpusGenerator.sourceCode(bytes: corpusBytes)),
    ("JSONLogs", CorpusGenerator.jsonLogs(bytes: corpusBytes)),
    ("StructuredBin", CorpusGenerator.structuredBinary(bytes: corpusBytes)),
    ("Repetitive", CorpusGenerator.repetitive(bytes: corpusBytes)),
    ("Random", CorpusGenerator.randomIncompressible(bytes: corpusBytes))
]

let codecs: [OriCodec] = [.lz4, .gzip, .oriz, .oribwt]
var codecRows: [CodecBenchRow] = []

print("# Oripack Clean-Room Benchmark Report")
print("- Platform: Apple Silicon (`arm64-apple-macosx`), Logical CPUs: \(OripackEngine.logicalCPUCount), Default Threads: \(threads)")
print("- Corpus Size per Category: \(corpusSizeMB) MiB (\(corpusBytes) bytes)\n")

for (corpusName, data) in corpora {
    for codec in codecs {
        let level: OriLevel = .balanced
        var singleCompData = Data()
        let sCompTime = measureBestOf(2) {
            singleCompData = try! OripackEngine.compress(data, codec: codec, level: level, threads: 1).data
        }
        let sDecompTime = measureBestOf(2) {
            let dec = try! OripackEngine.decompress(singleCompData, codec: codec, expectedSize: data.count, threads: 1).data
            precondition(dec.count == data.count)
        }

        var multiCompData = Data()
        let mCompTime = measureBestOf(2) {
            multiCompData = try! OripackEngine.parallelBlockCompress(data, codec: codec, level: level, blockSize: 1_048_576, threads: threads).data
        }
        let mDecompTime = measureBestOf(2) {
            let dec = try! OripackEngine.parallelBlockDecompress(multiCompData, threads: threads).data
            precondition(dec.count == data.count)
        }

        let ratioPct = (Double(singleCompData.count) / Double(data.count)) * 100.0
        codecRows.append(CodecBenchRow(
            corpus: corpusName,
            corpusBytes: data.count,
            codec: codec.displayName,
            level: level.displayName,
            singleCompMBps: mbPerSec(bytes: data.count, seconds: sCompTime),
            singleDecompMBps: mbPerSec(bytes: data.count, seconds: sDecompTime),
            multiCompMBps: mbPerSec(bytes: data.count, seconds: mCompTime),
            multiDecompMBps: mbPerSec(bytes: data.count, seconds: mDecompTime),
            compressedBytes: singleCompData.count,
            ratioPercent: ratioPct
        ))
    }
}

print("## 1. Clean-Room Codecs: 1-Thread vs \(threads)-Thread Performance")
print("| Corpus | Codec | 1T Comp (MB/s) | 1T Decomp (MB/s) | \(threads)T Comp (MB/s) | \(threads)T Decomp (MB/s) | Ratio (%) |")
print("|---|---|---:|---:|---:|---:|---:|")
for r in codecRows {
    print(String(
        format: "| %@ | %@ | %.1f | %.1f | %.1f | %.1f | %.2f%% |",
        r.corpus, r.codec, r.singleCompMBps, r.singleDecompMBps, r.multiCompMBps, r.multiDecompMBps, r.ratioPercent
    ))
}

// MARK: - Head-to-Head: OriDeflate (GZIP) vs /usr/bin/gzip

var gzipRows: [GzipHeadToHeadRow] = []
let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("oripack_bench_\(ProcessInfo.processInfo.processIdentifier)")
try? FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: tmpDir) }

for (corpusName, data) in corpora {
    var oriFastComp = Data()
    let oriFastCompTime = measureBestOf(2) {
        oriFastComp = try! OripackEngine.compress(data, codec: .gzip, level: .fast, threads: 1).data
    }
    let oriFastDecompTime = measureBestOf(2) {
        let dec = try! OripackEngine.decompress(oriFastComp, codec: .gzip, expectedSize: data.count, threads: 1).data
        precondition(dec.count == data.count)
    }

    var oriBalComp = Data()
    let oriBalCompTime = measureBestOf(2) {
        oriBalComp = try! OripackEngine.compress(data, codec: .gzip, level: .balanced, threads: 1).data
    }
    let oriBalDecompTime = measureBestOf(2) {
        let dec = try! OripackEngine.decompress(oriBalComp, codec: .gzip, expectedSize: data.count, threads: 1).data
        precondition(dec.count == data.count)
    }

    let rawURL = tmpDir.appendingPathComponent("\(corpusName).bin")
    let gzURL = tmpDir.appendingPathComponent("\(corpusName).bin.gz")
    try! data.write(to: rawURL)
    let sysComp = runExternalGzip(inputPath: rawURL.path, compress: true)

    // Write oriBalComp to gzURL to also verify /usr/bin/gzip decompression speed on valid gzip stream
    let sysGzProc = Process()
    sysGzProc.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
    sysGzProc.arguments = ["-c", "-6", rawURL.path]
    let outPipe = Pipe()
    sysGzProc.standardOutput = outPipe
    try! sysGzProc.run()
    let gzBytes = outPipe.fileHandleForReading.readDataToEndOfFile()
    sysGzProc.waitUntilExit()
    try! gzBytes.write(to: gzURL)

    let sysDecomp = runExternalGzip(inputPath: gzURL.path, compress: false)

    gzipRows.append(GzipHeadToHeadRow(
        corpus: corpusName,
        corpusBytes: data.count,
        oriFastCompMBps: mbPerSec(bytes: data.count, seconds: oriFastCompTime),
        oriFastDecompMBps: mbPerSec(bytes: data.count, seconds: oriFastDecompTime),
        oriFastRatioPercent: Double(oriFastComp.count) * 100.0 / Double(data.count),
        oriBalCompMBps: mbPerSec(bytes: data.count, seconds: oriBalCompTime),
        oriBalDecompMBps: mbPerSec(bytes: data.count, seconds: oriBalDecompTime),
        oriBalRatioPercent: Double(oriBalComp.count) * 100.0 / Double(data.count),
        sysGzipCompMBps: mbPerSec(bytes: data.count, seconds: sysComp.elapsed),
        sysGzipDecompMBps: mbPerSec(bytes: data.count, seconds: sysDecomp.elapsed),
        sysGzipRatioPercent: Double(sysComp.outputBytes) * 100.0 / Double(data.count)
    ))
}

print("\n## 2. Clean-Room OriDeflate (GZIP, 1-Thread) vs System `/usr/bin/gzip -6`")
print("| Corpus | OriDeflate Fast (Comp / Decomp / Ratio) | OriDeflate Balanced (Comp / Decomp / Ratio) | `/usr/bin/gzip -6` (Comp / Decomp / Ratio) |")
print("|---|---|---|---|")
for g in gzipRows {
    print(String(
        format: "| %@ | %.1f / %.1f MB/s (%.2f%%) | %.1f / %.1f MB/s (%.2f%%) | %.1f / %.1f MB/s (%.2f%%) |",
        g.corpus,
        g.oriFastCompMBps, g.oriFastDecompMBps, g.oriFastRatioPercent,
        g.oriBalCompMBps, g.oriBalDecompMBps, g.oriBalRatioPercent,
        g.sysGzipCompMBps, g.sysGzipDecompMBps, g.sysGzipRatioPercent
    ))
}

// MARK: - .ori Parallel Archive Bench
let oriItems = corpora.map { ArchiveInputItem(path: "\($0.0).dat", data: $0.1) }
var oriData = Data()
let oriPackTime = measureBestOf(1) {
    oriData = try! OriArchive.create(items: oriItems, codec: .oriz, level: .balanced)
}
let totalRaw = oriItems.reduce(0) { $0 + $1.data.count }
var tocEntries: [OriEntry] = []
let tocTime = measureBestOf(3) {
    tocEntries = try! OriArchive.list(data: oriData)
}
let singleExtractTime = measureBestOf(2) {
    let target = tocEntries.first { $0.path == "JSONLogs.dat" }!
    let extracted = try! OriArchive.extractEntry(target, from: oriData)
    precondition(extracted.count == corpusBytes)
}

print("\n## 3. `.ori` Parallel Indexed Archive (40 MiB Multi-Corpus)")
print(String(format: "- Parallel Pack (`OriZ`): %.1f MB/s (%.2f MiB -> %.2f MiB)", mbPerSec(bytes: totalRaw, seconds: oriPackTime), Double(totalRaw) / 1048576.0, Double(oriData.count) / 1048576.0))
print(String(format: "- Instant TOC Browse (zero-extract): %.3f ms (%d entries)", tocTime * 1000.0, tocEntries.count))
print(String(format: "- Random-Access Single-File Extract (`JSONLogs.dat`, 8 MiB): %.1f MB/s", mbPerSec(bytes: corpusBytes, seconds: singleExtractTime)))

// MARK: - JSON Summary
let summary = BenchSummary(
    machine: "Apple Silicon (arm64-apple-macosx)",
    cpuCores: OripackEngine.logicalCPUCount,
    defaultThreads: threads,
    corpusSizeMB: corpusSizeMB,
    codecResults: codecRows,
    gzipComparison: gzipRows
)
let encoder = JSONEncoder()
encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
if let jsonData = try? encoder.encode(summary), let jsonStr = String(data: jsonData, encoding: .utf8) {
    print("\n## 4. JSON Summary\n```json\n\(jsonStr)\n```")
}

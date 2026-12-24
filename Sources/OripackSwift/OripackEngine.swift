import Foundation
import OripackCore

/// Supported clean-room compression codecs implemented in `OripackCore`.
public enum OriCodec: Int32, CaseIterable, Sendable, Codable, Hashable {
    /// Spec-exact LZ4 Frame (`0x184D2204`) with optional parallel independent blocks.
    case lz4 = 0
    /// Spec-exact raw RFC 1951 DEFLATE stream (used natively inside ZIP containers).
    case deflate = 1
    /// Spec-exact RFC 1952 GZIP stream (100% interoperable with `/usr/bin/gzip`).
    case gzip = 2
    /// Clean-room Zstd-inspired codec: LZ77 + repeat-offset cache + tANS/FSE + parallel blocks.
    case oriz = 3
    /// Clean-room BWT + MTF + RLE-0 + Canonical Huffman parallel block codec for max text ratio.
    case oribwt = 4

    public var cValue: ori_codec_t {
        ori_codec_t(rawValue: UInt32(bitPattern: rawValue))
    }

    public init?(cValue: ori_codec_t) {
        self.init(rawValue: Int32(bitPattern: cValue.rawValue))
    }

    public var displayName: String {
        switch self {
        case .lz4: return "OriLZ4"
        case .deflate: return "OriDeflate"
        case .gzip: return "OriGzip"
        case .oriz: return "OriZ (tANS)"
        case .oribwt: return "OriBWT"
        }
    }

    public var fileExtension: String {
        switch self {
        case .lz4: return "lz4"
        case .deflate: return "deflate"
        case .gzip: return "gz"
        case .oriz: return "oriz"
        case .oribwt: return "oribwt"
        }
    }
}

/// Compression speed-vs-ratio effort level.
public enum OriLevel: Int32, CaseIterable, Sendable, Codable, Hashable {
    case fast = 1
    case balanced = 2
    case max = 3

    public var cValue: ori_level_t {
        ori_level_t(rawValue: UInt32(bitPattern: rawValue))
    }

    public var displayName: String {
        switch self {
        case .fast: return "Fast"
        case .balanced: return "Balanced"
        case .max: return "Maximum"
        }
    }
}

/// Errors thrown by `OripackEngine`.
public enum OriError: Error, LocalizedError, Sendable, Equatable {
    case invalidArgument
    case outputTooSmall
    case corruptData
    case checksumMismatch
    case unsupported
    case allocationFailed
    case unknown(Int32)

    public init(status: ori_status_t) {
        switch status {
        case ORI_ERR_INVALID_ARG: self = .invalidArgument
        case ORI_ERR_OUTPUT_TOO_SMALL: self = .outputTooSmall
        case ORI_ERR_CORRUPT_DATA: self = .corruptData
        case ORI_ERR_CHECKSUM_MISMATCH: self = .checksumMismatch
        case ORI_ERR_UNSUPPORTED: self = .unsupported
        case ORI_ERR_ALLOC: self = .allocationFailed
        default: self = .unknown(status.rawValue)
        }
    }

    public var errorDescription: String? {
        switch self {
        case .invalidArgument: return "Invalid compression argument"
        case .outputTooSmall: return "Output buffer too small"
        case .corruptData: return "Corrupt or truncated compressed stream"
        case .checksumMismatch: return "Integrity checksum mismatch"
        case .unsupported: return "Unsupported stream format or flag"
        case .allocationFailed: return "Memory allocation failed"
        case .unknown(let code): return "Unknown OripackCore error (\(code))"
        }
    }
}

/// Detailed performance & size telemetry returned by compression/decompression calls.
public struct OriMetrics: Sendable, Codable, Hashable {
    public let codec: OriCodec
    public let inputBytes: Int
    public let outputBytes: Int
    public let uncompressedBytes: Int
    public let compressedBytes: Int
    public let elapsedSeconds: Double
    public let threadsUsed: Int

    public init(
        codec: OriCodec,
        inputBytes: Int,
        outputBytes: Int,
        uncompressedBytes: Int,
        compressedBytes: Int,
        elapsedSeconds: Double,
        threadsUsed: Int
    ) {
        self.codec = codec
        self.inputBytes = inputBytes
        self.outputBytes = outputBytes
        self.uncompressedBytes = uncompressedBytes
        self.compressedBytes = compressedBytes
        self.elapsedSeconds = elapsedSeconds
        self.threadsUsed = threadsUsed
    }

    /// Throughput in MiB/s measured on uncompressed payload size.
    public var throughputMBps: Double {
        guard elapsedSeconds > 0 else { return 0 }
        return (Double(uncompressedBytes) / (1024.0 * 1024.0)) / elapsedSeconds
    }

    /// Compressed size divided by uncompressed size (e.g., 0.35 means 35% of original size).
    public var ratio: Double {
        guard uncompressedBytes > 0 else { return 1.0 }
        return Double(compressedBytes) / Double(uncompressedBytes)
    }

    /// Compressed size as a percentage of uncompressed size (0...100+).
    public var ratioPercent: Double {
        ratio * 100.0
    }

    /// Space saved as a percentage (e.g., 65.0% saved when ratio is 0.35).
    public var savingsPercent: Double {
        (1.0 - ratio) * 100.0
    }
}

/// Combined payload and telemetry result.
public struct OriResult: Sendable {
    public let data: Data
    public let metrics: OriMetrics

    public init(data: Data, metrics: OriMetrics) {
        self.data = data
        self.metrics = metrics
    }
}

/// Swift 6 facade over the clean-room C17 + ARM64 NEON/ACLE `OripackCore` engine.
public enum OripackEngine {

    /// Default parallel thread count (tuned to Apple Silicon P-cores).
    public static var defaultThreadCount: Int {
        Int(ori_default_thread_count())
    }

    /// Total logical CPU cores on the host machine.
    public static var logicalCPUCount: Int {
        Int(ori_logical_cpu_count())
    }

    /// Pre-warms the reusable worker thread pool to avoid first-call spawn latency.
    public static func warmupThreadPool(threads: Int = defaultThreadCount) {
        ori_pool_warmup(Int32(max(1, threads)))
    }

    /// Hardware-accelerated ARMv8 IEEE CRC-32.
    public static func crc32(_ data: Data, seed: UInt32 = 0) -> UInt32 {
        data.withUnsafeBytes { raw in
            let ptr = raw.bindMemory(to: UInt8.self).baseAddress
            return ori_crc32(seed, ptr, raw.count)
        }
    }

    /// Hardware-accelerated ARMv8 IEEE CRC-32 on a raw buffer.
    public static func crc32(_ bytes: UnsafeRawBufferPointer, seed: UInt32 = 0) -> UInt32 {
        let ptr = bytes.bindMemory(to: UInt8.self).baseAddress
        return ori_crc32(seed, ptr, bytes.count)
    }

    /// Clean-room XXH32 hash.
    public static func xxh32(_ data: Data, seed: UInt32 = 0) -> UInt32 {
        data.withUnsafeBytes { raw in
            let ptr = raw.bindMemory(to: UInt8.self).baseAddress
            return ori_xxh32(ptr, raw.count, seed)
        }
    }

    /// Clean-room XXH64 hash.
    public static func xxh64(_ data: Data, seed: UInt64 = 0) -> UInt64 {
        data.withUnsafeBytes { raw in
            let ptr = raw.bindMemory(to: UInt8.self).baseAddress
            return ori_xxh64(ptr, raw.count, seed)
        }
    }

    /// Clean-room XXH64 hash on a raw buffer.
    public static func xxh64(_ bytes: UnsafeRawBufferPointer, seed: UInt64 = 0) -> UInt64 {
        let ptr = bytes.bindMemory(to: UInt8.self).baseAddress
        return ori_xxh64(ptr, bytes.count, seed)
    }

    /// Compresses `data` using the selected clean-room codec.
    /// Pass `threads: 1` for deterministic single-thread execution, or `threads: OripackEngine.defaultThreadCount` for parallel execution.
    public static func compress(
        _ data: Data,
        codec: OriCodec,
        level: OriLevel = .balanced,
        threads: Int = 1
    ) throws -> OriResult {
        let effectiveThreads = threads <= 0 ? defaultThreadCount : threads
        let start = DispatchTime.now().uptimeNanoseconds

        var outPtr: UnsafeMutablePointer<UInt8>?
        var outLen: Int = 0
        let status: ori_status_t = data.withUnsafeBytes { raw in
            let srcPtr = raw.bindMemory(to: UInt8.self).baseAddress
            return ori_compress_alloc(
                codec.cValue,
                level.cValue,
                srcPtr,
                raw.count,
                &outPtr,
                &outLen,
                Int32(effectiveThreads)
            )
        }

        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000_000.0
        guard status == ORI_OK else {
            if let ptr = outPtr { ori_free(ptr) }
            throw OriError(status: status)
        }

        let outData: Data
        if let ptr = outPtr, outLen > 0 {
            outData = Data(bytesNoCopy: ptr, count: outLen, deallocator: .custom { p, _ in
                ori_free(p)
            })
        } else {
            if let ptr = outPtr { ori_free(ptr) }
            outData = Data()
        }

        let metrics = OriMetrics(
            codec: codec,
            inputBytes: data.count,
            outputBytes: outData.count,
            uncompressedBytes: data.count,
            compressedBytes: outData.count,
            elapsedSeconds: elapsed,
            threadsUsed: effectiveThreads
        )
        return OriResult(data: outData, metrics: metrics)
    }

    /// Decompresses `data` using the selected clean-room codec.
    public static func decompress(
        _ data: Data,
        codec: OriCodec,
        expectedSize: Int = 0,
        threads: Int = 1
    ) throws -> OriResult {
        let effectiveThreads = threads <= 0 ? defaultThreadCount : threads
        let start = DispatchTime.now().uptimeNanoseconds

        var outPtr: UnsafeMutablePointer<UInt8>?
        var outLen: Int = 0
        let status: ori_status_t = data.withUnsafeBytes { raw in
            let srcPtr = raw.bindMemory(to: UInt8.self).baseAddress
            return ori_decompress_alloc(
                codec.cValue,
                srcPtr,
                raw.count,
                max(0, expectedSize),
                &outPtr,
                &outLen,
                Int32(effectiveThreads)
            )
        }

        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000_000.0
        guard status == ORI_OK else {
            if let ptr = outPtr { ori_free(ptr) }
            throw OriError(status: status)
        }

        let outData: Data
        if let ptr = outPtr, outLen > 0 {
            outData = Data(bytesNoCopy: ptr, count: outLen, deallocator: .custom { p, _ in
                ori_free(p)
            })
        } else {
            if let ptr = outPtr { ori_free(ptr) }
            outData = Data()
        }

        let metrics = OriMetrics(
            codec: codec,
            inputBytes: data.count,
            outputBytes: outData.count,
            uncompressedBytes: outData.count,
            compressedBytes: data.count,
            elapsedSeconds: elapsed,
            threadsUsed: effectiveThreads
        )
        return OriResult(data: outData, metrics: metrics)
    }

    /// Compresses `data` into an `ORPB` parallel multi-block stream across `threads` cores using any `OriCodec`.
    public static func parallelBlockCompress(
        _ data: Data,
        codec: OriCodec,
        level: OriLevel = .balanced,
        blockSize: Int = 1_048_576,
        threads: Int = defaultThreadCount
    ) throws -> OriResult {
        let effectiveThreads = threads <= 0 ? defaultThreadCount : threads
        let start = DispatchTime.now().uptimeNanoseconds

        var outPtr: UnsafeMutablePointer<UInt8>?
        var outLen: Int = 0
        let status: ori_status_t = data.withUnsafeBytes { raw in
            let srcPtr = raw.bindMemory(to: UInt8.self).baseAddress
            return ori_parallel_block_compress_alloc(
                codec.cValue,
                level.cValue,
                srcPtr,
                raw.count,
                max(4096, blockSize),
                Int32(effectiveThreads),
                &outPtr,
                &outLen
            )
        }

        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000_000.0
        guard status == ORI_OK else {
            if let ptr = outPtr { ori_free(ptr) }
            throw OriError(status: status)
        }

        let outData: Data
        if let ptr = outPtr, outLen > 0 {
            outData = Data(bytesNoCopy: ptr, count: outLen, deallocator: .custom { p, _ in
                ori_free(p)
            })
        } else {
            if let ptr = outPtr { ori_free(ptr) }
            outData = Data()
        }

        let metrics = OriMetrics(
            codec: codec,
            inputBytes: data.count,
            outputBytes: outData.count,
            uncompressedBytes: data.count,
            compressedBytes: outData.count,
            elapsedSeconds: elapsed,
            threadsUsed: effectiveThreads
        )
        return OriResult(data: outData, metrics: metrics)
    }

    /// Decompresses an `ORPB` parallel multi-block stream across `threads` cores.
    public static func parallelBlockDecompress(
        _ data: Data,
        threads: Int = defaultThreadCount
    ) throws -> OriResult {
        let effectiveThreads = threads <= 0 ? defaultThreadCount : threads
        let start = DispatchTime.now().uptimeNanoseconds

        var outPtr: UnsafeMutablePointer<UInt8>?
        var outLen: Int = 0
        var cCodec = ORI_CODEC_LZ4
        let status: ori_status_t = data.withUnsafeBytes { raw in
            let srcPtr = raw.bindMemory(to: UInt8.self).baseAddress
            return ori_parallel_block_decompress_alloc(
                srcPtr,
                raw.count,
                Int32(effectiveThreads),
                &outPtr,
                &outLen,
                &cCodec
            )
        }

        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000_000.0
        guard status == ORI_OK else {
            if let ptr = outPtr { ori_free(ptr) }
            throw OriError(status: status)
        }

        let outData: Data
        if let ptr = outPtr, outLen > 0 {
            outData = Data(bytesNoCopy: ptr, count: outLen, deallocator: .custom { p, _ in
                ori_free(p)
            })
        } else {
            if let ptr = outPtr { ori_free(ptr) }
            outData = Data()
        }

        let decodedCodec = OriCodec(cValue: cCodec) ?? .lz4
        let metrics = OriMetrics(
            codec: decodedCodec,
            inputBytes: data.count,
            outputBytes: outData.count,
            uncompressedBytes: outData.count,
            compressedBytes: data.count,
            elapsedSeconds: elapsed,
            threadsUsed: effectiveThreads
        )
        return OriResult(data: outData, metrics: metrics)
    }

    // MARK: - Clean-Room Snappy & LZIP Codecs

    /// Clean-room Snappy Framing Format (`0xFF 06 00 00 sNaPpY`) compression with ARM64 hardware CRC32C.
    public static func compressSnappy(_ input: Data, threads: Int = 0) throws -> Data {
        var outPtr: UnsafeMutablePointer<UInt8>?
        var outLen: Int = 0
        let status: ori_status_t = input.withUnsafeBytes { raw in
            let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self)
            return ori_snappy_frame_compress_alloc(ptr, input.count, &outPtr, &outLen, Int32(threads))
        }
        guard status == ORI_OK else { throw OriError(status: status) }
        guard let buf = outPtr else { return Data() }
        return Data(bytesNoCopy: buf, count: outLen, deallocator: .custom { ptr, _ in ori_free(ptr) })
    }

    /// Clean-room Snappy Framing Format decompression with CRC32C verification.
    public static func decompressSnappy(_ input: Data) throws -> Data {
        var outPtr: UnsafeMutablePointer<UInt8>?
        var outLen: Int = 0
        let status: ori_status_t = input.withUnsafeBytes { raw in
            let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self)
            return ori_snappy_frame_decompress_alloc(ptr, input.count, &outPtr, &outLen)
        }
        guard status == ORI_OK else { throw OriError(status: status) }
        guard let buf = outPtr else { return Data() }
        return Data(bytesNoCopy: buf, count: outLen, deallocator: .custom { ptr, _ in ori_free(ptr) })
    }

    /// Clean-room LZIP v1 (`LZIP`) + LZMA1 range-coded compression.
    public static func compressLzip(_ input: Data, level: OriLevel = .balanced) throws -> Data {
        var outPtr: UnsafeMutablePointer<UInt8>?
        var outLen: Int = 0
        let status: ori_status_t = input.withUnsafeBytes { raw in
            let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self)
            return ori_lzip_compress_alloc(ptr, input.count, &outPtr, &outLen, level.cValue)
        }
        guard status == ORI_OK else { throw OriError(status: status) }
        guard let buf = outPtr else { return Data() }
        return Data(bytesNoCopy: buf, count: outLen, deallocator: .custom { ptr, _ in ori_free(ptr) })
    }

    /// Clean-room LZIP v1 (`LZIP`) + LZMA1 range-coded decompression with CRC32 verification.
    public static func decompressLzip(_ input: Data) throws -> Data {
        var outPtr: UnsafeMutablePointer<UInt8>?
        var outLen: Int = 0
        let status: ori_status_t = input.withUnsafeBytes { raw in
            let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self)
            return ori_lzip_decompress_alloc(ptr, input.count, &outPtr, &outLen)
        }
        guard status == ORI_OK else { throw OriError(status: status) }
        guard let buf = outPtr else { return Data() }
        return Data(bytesNoCopy: buf, count: outLen, deallocator: .custom { ptr, _ in ori_free(ptr) })
    }
}

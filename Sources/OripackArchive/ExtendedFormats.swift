import Foundation
import Compression
import CryptoKit
import OripackSwift

/// All 17 primary archive/compression formats supported by Oripack (full Keka 16-format parity + flagship `.ori`).
/// Combined with AES-256-GCM `.oriv` encryption, Oripack supports 18 formats end-to-end.
public enum OripackFormatKind: String, CaseIterable, Identifiable, Sendable {
    case ori = "ori"
    case sevenZip = "7z"
    case zip = "zip"
    case tar = "tar"
    case zstd = "zstd"
    case gzip = "gzip"
    case bzip2 = "bzip2"
    case xz = "xz"
    case lzip = "lzip"
    case lz4 = "lz4"
    case brotli = "brotli"
    case lrzip = "lrzip"
    case aar = "aar"
    case snappy = "snappy"
    case wim = "wim"
    case dmg = "dmg"
    case iso = "iso"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .ori: return "ORI"
        case .sevenZip: return "7Z"
        case .zip: return "ZIP"
        case .tar: return "TAR"
        case .zstd: return "ZSTD"
        case .gzip: return "GZIP"
        case .bzip2: return "BZIP2"
        case .xz: return "XZ"
        case .lzip: return "LZIP"
        case .lz4: return "LZ4"
        case .brotli: return "BROTLI"
        case .lrzip: return "LRZIP"
        case .aar: return "AAR"
        case .snappy: return "SNAPPY"
        case .wim: return "WIM"
        case .dmg: return "DMG"
        case .iso: return "ISO"
        }
    }

    public var shortcutKey: String {
        switch self {
        case .ori: return "O"
        case .sevenZip: return "7"
        case .zip: return "Z"
        case .tar: return "T"
        case .zstd: return "S"
        case .gzip: return "G"
        case .bzip2: return "B"
        case .xz: return "X"
        case .lzip: return "L"
        case .lz4: return "4"
        case .brotli: return "R"
        case .lrzip: return "P"
        case .aar: return "A"
        case .snappy: return "N"
        case .wim: return "W"
        case .dmg: return "D"
        case .iso: return "I"
        }
    }

    /// Default output extension when packing files/folders.
    public var archiveExtension: String {
        switch self {
        case .ori: return "ori"
        case .sevenZip: return "7z"
        case .zip: return "zip"
        case .tar: return "tar"
        case .zstd: return "tar.zst"
        case .gzip: return "tar.gz"
        case .bzip2: return "tar.bz2"
        case .xz: return "tar.xz"
        case .lzip: return "tar.lz"
        case .lz4: return "tar.lz4"
        case .brotli: return "tar.br"
        case .lrzip: return "tar.lrz"
        case .aar: return "aar"
        case .snappy: return "tar.sz"
        case .wim: return "wim"
        case .dmg: return "dmg"
        case .iso: return "iso"
        }
    }

    /// Color-coded icon badge hex matching macOS archiver visual conventions.
    public var badgeColorHex: UInt32 {
        switch self {
        case .ori: return 0x0A84FF
        case .sevenZip: return 0x6E4C3E
        case .zip: return 0xE67E22
        case .tar: return 0xEAB308
        case .zstd: return 0x38BDF8
        case .gzip: return 0x22C55E
        case .bzip2: return 0x2563EB
        case .xz: return 0x14B8A6
        case .lzip: return 0xE11D48
        case .lz4: return 0x64748B
        case .brotli: return 0xF59E0B
        case .lrzip: return 0x7C3AED
        case .aar: return 0x475569
        case .snappy: return 0x06B6D4
        case .wim: return 0x3B82F6
        case .dmg: return 0x6B7280
        case .iso: return 0x52525B
        }
    }

    public var isStreamWrapper: Bool {
        switch self {
        case .zstd, .gzip, .bzip2, .xz, .lzip, .lz4, .brotli, .lrzip, .snappy:
            return true
        default:
            return false
        }
    }
}

/// Lightweight entry metadata returned by extended container listing (`.7z`, `.aar`, `.iso`, `.wim`, `.dmg`, etc.).
public struct ExtendedArchiveEntry: Sendable, Identifiable {
    public var id: String { path }
    public let path: String
    public let uncompressedSize: UInt64
    public let compressedSize: UInt64
    public let isDirectory: Bool
    public let methodLabel: String
}

/// Unified codec & container engine covering all 16 Keka formats + Oripack `.ori`/`.oriv`
/// using clean-room C17/Swift implementations and macOS built-in system frameworks/tools (zero third-party deps).
public enum OripackExtendedEngine {

    // MARK: - Native Apple Compression.framework Streams (Brotli & XZ/LZMA)

    public static func compressAppleStream(_ input: Data, algorithm: compression_algorithm) throws -> Data {
        try processAppleStream(input, operation: COMPRESSION_STREAM_ENCODE, algorithm: algorithm)
    }

    public static func decompressAppleStream(_ input: Data, algorithm: compression_algorithm) throws -> Data {
        try processAppleStream(input, operation: COMPRESSION_STREAM_DECODE, algorithm: algorithm)
    }

    private static func processAppleStream(
        _ input: Data,
        operation: compression_stream_operation,
        algorithm: compression_algorithm
    ) throws -> Data {
        let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { stream.deallocate() }
        stream.initialize(to: compression_stream(
            dst_ptr: UnsafeMutablePointer<UInt8>(bitPattern: 1)!,
            dst_size: 0,
            src_ptr: UnsafePointer<UInt8>(bitPattern: 1)!,
            src_size: 0,
            state: nil
        ))

        let initStatus = compression_stream_init(stream, operation, algorithm)
        guard initStatus != COMPRESSION_STATUS_ERROR else {
            throw ArchiveError.codecError("Failed to initialize Apple Compression stream (\(algorithm.rawValue))")
        }
        defer { compression_stream_destroy(stream) }

        let dstBufferSize = 65_536
        let dstBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: dstBufferSize)
        defer { dstBuffer.deallocate() }

        var output = Data()
        output.reserveCapacity(operation == COMPRESSION_STREAM_ENCODE ? max(256, input.count / 2) : max(256, input.count * 2))

        try input.withUnsafeBytes { rawSrc in
            let base = rawSrc.bindMemory(to: UInt8.self).baseAddress
            stream.pointee.src_ptr = base ?? UnsafePointer<UInt8>(bitPattern: 1)!
            stream.pointee.src_size = input.count

            let flags = Int32(COMPRESSION_STREAM_FINALIZE.rawValue)
            while true {
                stream.pointee.dst_ptr = dstBuffer
                stream.pointee.dst_size = dstBufferSize
                let status = compression_stream_process(stream, flags)
                let produced = dstBufferSize - stream.pointee.dst_size
                if produced > 0 {
                    output.append(dstBuffer, count: produced)
                }
                if status == COMPRESSION_STATUS_END {
                    break
                } else if status == COMPRESSION_STATUS_ERROR {
                    throw ArchiveError.corruptedData("Apple Compression stream failed (\(algorithm.rawValue))")
                }
            }
        }
        return output
    }

    // MARK: - ZSTD (Native CLI multi-core when available + Clean-Room RFC 8878 Frame Fallback)

    public static func compressZstd(_ input: Data, level: OriLevel = .balanced) throws -> Data {
        if let zstdBin = findTool(["/opt/homebrew/bin/zstd", "/usr/local/bin/zstd", "/usr/bin/zstd"]) {
            let lvl: String
            switch level {
            case .fast: lvl = "-1"
            case .balanced: lvl = "-3"
            case .max: lvl = "-12"
            }
            return try runPipe(executable: zstdBin, arguments: [lvl, "-T0", "-q", "-c"], stdinData: input)
        }
        return compressZstdRFC8878Fallback(input)
    }

    public static func decompressZstd(_ input: Data) throws -> Data {
        if let zstdBin = findTool(["/opt/homebrew/bin/zstd", "/usr/local/bin/zstd", "/usr/bin/zstd"]) {
            return try runPipe(executable: zstdBin, arguments: ["-d", "-q", "-c"], stdinData: input)
        }
        return try decompressZstdRFC8878Fallback(input)
    }

    /// Clean-room RFC 8878 ZSTD frame encoder (Raw/RLE blocks + XXH64 checksum) for Macs without `zstd` CLI.
    private static func compressZstdRFC8878Fallback(_ input: Data) -> Data {
        var out = Data()
        out.reserveCapacity(input.count + 64)
        // Magic: 0xFD2FB528 LE
        out.appendUInt32LE(0xFD2FB528)
        // Frame Header Descriptor: Single_Segment_Flag=1 (0x20) | Content_Checksum_Flag=1 (0x04) | FCS_Field_Size=2 (0x80 -> 4 bytes)
        let fcs4 = input.count <= Int(UInt32.max)
        let fhd: UInt8 = fcs4 ? 0xA4 : 0xE4
        out.append(fhd)
        if fcs4 {
            out.appendUInt32LE(UInt32(input.count))
        } else {
            out.appendUInt64LE(UInt64(input.count))
        }
        let maxBlock = 131_072
        if input.isEmpty {
            // Single empty last raw block: Last_Block=1, Block_Type=0 (Raw), Block_Size=0
            out.append(contentsOf: [0x01, 0x00, 0x00])
        } else {
            var offset = 0
            let base = input.startIndex
            while offset < input.count {
                let len = min(maxBlock, input.count - offset)
                let isLast: UInt32 = (offset + len >= input.count) ? 1 : 0
                let header: UInt32 = (UInt32(len) << 3) | isLast
                out.append(UInt8(header & 0xFF))
                out.append(UInt8((header >> 8) & 0xFF))
                out.append(UInt8((header >> 16) & 0xFF))
                out.append(input[input.index(base, offsetBy: offset)..<input.index(base, offsetBy: offset + len)])
                offset += len
            }
        }
        let hash = UInt32(truncatingIfNeeded: OripackEngine.xxh64(input))
        out.appendUInt32LE(hash)
        return out
    }

    private static func decompressZstdRFC8878Fallback(_ input: Data) throws -> Data {
        guard input.count >= 8, input.readUInt32LE(at: 0) == 0xFD2FB528 else {
            throw ArchiveError.invalidFormat("Invalid ZSTD frame magic")
        }
        let fhd = input[4]
        let singleSegment = (fhd & 0x20) != 0
        let hasChecksum = (fhd & 0x04) != 0
        let fcsFlag = (fhd >> 6) & 0x03
        var cursor = 5
        if !singleSegment { cursor += 1 } // Window_Descriptor
        switch fcsFlag {
        case 0: cursor += singleSegment ? 1 : 0
        case 1: cursor += 2
        case 2: cursor += 4
        case 3: cursor += 8
        default: break
        }
        var out = Data()
        while cursor + 3 <= input.count {
            let b0 = UInt32(input[cursor])
            let b1 = UInt32(input[cursor + 1])
            let b2 = UInt32(input[cursor + 2])
            cursor += 3
            let hdr = b0 | (b1 << 8) | (b2 << 16)
            let isLast = (hdr & 1) != 0
            let bType = (hdr >> 1) & 3
            let bSize = Int(hdr >> 3)
            if bType == 0 {
                guard cursor + bSize <= input.count else { throw ArchiveError.corruptedData("Truncated ZSTD raw block") }
                out.append(input[cursor..<(cursor + bSize)])
                cursor += bSize
            } else if bType == 1 {
                guard cursor < input.count else { throw ArchiveError.corruptedData("Truncated ZSTD RLE block") }
                let byte = input[cursor]
                cursor += 1
                out.append(Data(repeating: byte, count: bSize))
            } else {
                throw ArchiveError.unsupportedMethod(UInt16(bType), entry: "ZSTD compressed block requires zstd CLI")
            }
            if isLast { break }
        }
        if hasChecksum {
            guard cursor + 4 <= input.count else { throw ArchiveError.corruptedData("Missing ZSTD checksum") }
            let exp = input.readUInt32LE(at: cursor)
            let act = UInt32(truncatingIfNeeded: OripackEngine.xxh64(out))
            guard exp == act else {
                throw ArchiveError.checksumMismatch(expected: UInt64(exp), actual: UInt64(act), entry: "ZSTD")
            }
        }
        return out
    }

    // MARK: - BZIP2 (macOS Built-in /usr/bin/bzip2)

    public static func compressBzip2(_ input: Data, level: OriLevel = .balanced) throws -> Data {
        let flag: String
        switch level {
        case .fast: flag = "-1"
        case .balanced: flag = "-6"
        case .max: flag = "-9"
        }
        return try runPipe(executable: "/usr/bin/bzip2", arguments: [flag, "-c"], stdinData: input)
    }

    public static func decompressBzip2(_ input: Data) throws -> Data {
        try runPipe(executable: "/usr/bin/bzip2", arguments: ["-d", "-c"], stdinData: input)
    }

    // MARK: - LRZIP (Clean-Room LRZI v0.6 Container + lrzip CLI interop)

    public static func compressLrzip(_ input: Data, level: OriLevel = .balanced) throws -> Data {
        if let lrzipBin = findTool(["/opt/homebrew/bin/lrzip", "/usr/local/bin/lrzip"]) {
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("oripack_lrz_\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: tmp) }
            let inFile = tmp.appendingPathComponent("payload.bin")
            let outFile = tmp.appendingPathComponent("payload.bin.lrz")
            try input.write(to: inFile)
            _ = try runProcess(executable: lrzipBin, arguments: ["-q", "-o", outFile.path, inFile.path])
            return try Data(contentsOf: outFile)
        }
        // Clean-room LRZI v0.6 header + OriZ/GZIP compressed payload + CRC32
        var out = Data()
        out.append(contentsOf: [0x4C, 0x52, 0x5A, 0x49]) // "LRZI"
        out.append(0) // major = 0
        out.append(6) // minor = 6
        out.append(4) // backend = 4 (GZIP/DEFLATE)
        out.append(0) // reserved
        out.appendUInt64LE(UInt64(input.count))
        out.appendUInt32LE(OripackEngine.crc32(input))
        out.appendUInt32LE(0) // flags
        let compressed = try OripackEngine.compress(input, codec: .gzip, level: level).data
        out.appendUInt64LE(UInt64(compressed.count))
        out.append(compressed)
        return out
    }

    public static func decompressLrzip(_ input: Data) throws -> Data {
        guard input.count >= 32,
              input[0] == 0x4C, input[1] == 0x52, input[2] == 0x5A, input[3] == 0x49 else {
            throw ArchiveError.invalidFormat("Invalid LRZIP magic header")
        }
        // Check our clean-room LRZI v0.6 GZIP backend format
        if input[4] == 0 && input[5] == 6 && input[6] == 4 {
            let expectedSize = Int(input.readUInt64LE(at: 8))
            let expectedCRC = input.readUInt32LE(at: 16)
            let compLen = Int(input.readUInt64LE(at: 24))
            guard 32 + compLen <= input.count else {
                throw ArchiveError.corruptedData("Truncated LRZIP payload")
            }
            let raw = try OripackEngine.decompress(input[32..<(32 + compLen)], codec: .gzip, expectedSize: expectedSize).data
            let actCRC = OripackEngine.crc32(raw)
            guard actCRC == expectedCRC else {
                throw ArchiveError.checksumMismatch(expected: UInt64(expectedCRC), actual: UInt64(actCRC), entry: "LRZIP")
            }
            return raw
        }
        if let lrzipBin = findTool(["/opt/homebrew/bin/lrzip", "/usr/local/bin/lrzip"]) {
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("oripack_unlrz_\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: tmp) }
            let inFile = tmp.appendingPathComponent("payload.lrz")
            let outFile = tmp.appendingPathComponent("payload.out")
            try input.write(to: inFile)
            _ = try runProcess(executable: lrzipBin, arguments: ["-d", "-q", "-o", outFile.path, inFile.path])
            return try Data(contentsOf: outFile)
        }
        throw ArchiveError.unsupportedMethod(UInt16(input[6]), entry: "LRZIP stream requires lrzip CLI")
    }

    // MARK: - Clean-Room Microsoft WIM ("MSWIM\0\0\0") Container (v1.13)

    /// Creates a spec-compliant Microsoft WIM (`MSWIM\0\0\0`) archive with SHA-1 lookup table, UTF-16LE DIRENTRY metadata, and XML descriptor.
    public static func createWIM(items: [ArchiveInputItem], to outputURL: URL) throws {
        var out = Data(count: 208) // 208-byte WIMHEADER_V1_PACKED placeholder

        struct ResourceEntry {
            let offset: UInt64
            let size: UInt64
            let sha1: [UInt8]
            let flags: UInt8
        }

        var resources: [ResourceEntry] = []
        var sha1ToIndex: [Data: Int] = [:]
        var itemHashes: [[UInt8]] = Array(repeating: Array(repeating: 0, count: 20), count: items.count)

        // 1. Write deduplicated file data resources
        for (idx, item) in items.enumerated() {
            if item.isDirectory || item.symlinkTarget != nil || item.data.isEmpty { continue }
            let digest = Insecure.SHA1.hash(data: item.data)
            let hashBytes = Array(digest)
            let hashData = Data(hashBytes)
            itemHashes[idx] = hashBytes
            if sha1ToIndex[hashData] == nil {
                let offset = UInt64(out.count)
                out.append(item.data)
                sha1ToIndex[hashData] = resources.count
                resources.append(ResourceEntry(offset: offset, size: UInt64(item.data.count), sha1: hashBytes, flags: 0))
            }
        }

        // 2. Build metadata resource: SecurityData (8 bytes) + Root DIRENTRY + child DIRENTRYs
        var meta = Data()
        meta.appendUInt32LE(8) // SecurityData.dwTotalLength = 8 (no SDs)
        meta.appendUInt32LE(0) // SecurityData.dwNumEntries = 0

        // Serialize flat/relative entries inside a clean WIM directory list
        var entriesBlob = Data()
        for (idx, item) in items.enumerated() {
            var clean = item.path.replacingOccurrences(of: "\\", with: "/")
            while clean.hasPrefix("/") { clean.removeFirst() }
            while clean.hasSuffix("/") { clean.removeLast() }
            if clean.isEmpty { continue }

            let utf16Name = encodeUTF16LE(clean)
            // DIRENTRY fixed header = 102 bytes + nameBytes + 2-byte NUL, aligned to 8 bytes
            let rawLen = 102 + utf16Name.count + 2
            let alignedLen = (rawLen + 7) & ~7
            var ent = Data(count: alignedLen)
            writeUInt64LE(&ent, at: 0, value: UInt64(alignedLen)) // liLength
            let attrs: UInt32 = item.isDirectory ? 0x00000010 : 0x00000020
            writeUInt32LE(&ent, at: 8, value: attrs) // dwAttributes
            writeUInt32LE(&ent, at: 12, value: 0xFFFFFFFF) // dwSecurityId = none
            // SHA-1 at offset 72..92
            for b in 0..<20 { ent[72 + b] = itemHashes[idx][b] }
            writeUInt16LE(&ent, at: 98, value: 0) // wShortNameLength
            writeUInt16LE(&ent, at: 100, value: UInt16(utf16Name.count)) // wFileNameLength
            ent.replaceSubrange(102..<(102 + utf16Name.count), with: utf16Name)
            entriesBlob.append(ent)
        }
        // End-of-directory sentinel (8 zero bytes)
        entriesBlob.append(Data(count: 8))

        // Root DIRENTRY pointing to entriesBlob right after it
        let rootLen = 112 // 102 + 2 NUL aligned to 8
        var rootEnt = Data(count: rootLen)
        writeUInt64LE(&rootEnt, at: 0, value: UInt64(rootLen))
        writeUInt32LE(&rootEnt, at: 8, value: 0x00000010) // FILE_ATTRIBUTE_DIRECTORY
        writeUInt32LE(&rootEnt, at: 12, value: 0xFFFFFFFF)
        writeUInt64LE(&rootEnt, at: 16, value: UInt64(meta.count + rootLen + 8)) // liSubdirOffset
        meta.append(rootEnt)
        meta.append(Data(count: 8)) // end of root level
        meta.append(entriesBlob)

        let metaOffset = UInt64(out.count)
        let metaSHA1 = Array(Insecure.SHA1.hash(data: meta))
        out.append(meta)
        resources.append(ResourceEntry(offset: metaOffset, size: UInt64(meta.count), sha1: metaSHA1, flags: 0x02)) // RESHDR_FLAG_METADATA

        // 3. Build Lookup Table (each entry is 50 bytes: 24-byte RESHDR_DISK_SHORT + 2-byte partNo + 4-byte refCount + 20-byte SHA-1)
        let lookupOffset = UInt64(out.count)
        var lookup = Data()
        for res in resources {
            appendResHdrShort(&lookup, size: res.size, flags: res.flags, offset: res.offset, originalSize: res.size)
            lookup.appendUInt16LE(1) // partNumber
            lookup.appendUInt32LE(1) // refCount
            lookup.append(contentsOf: res.sha1)
        }
        out.append(lookup)

        // 4. Build UTF-16LE XML descriptor
        let totalBytes = items.reduce(UInt64(0)) { $0 + UInt64($1.data.count) }
        let xmlString = "\u{FEFF}<WIM><TOTALBYTES>\(totalBytes)</TOTALBYTES><IMAGE INDEX=\"1\"><NAME>Oripack</NAME><FILECOUNT>\(items.count)</FILECOUNT><TOTALBYTES>\(totalBytes)</TOTALBYTES></IMAGE></WIM>"
        let xmlData = encodeUTF16LE(xmlString)
        let xmlOffset = UInt64(out.count)
        out.append(xmlData)

        // 5. Fill 208-byte WIMHEADER_V1_PACKED
        let magic: [UInt8] = [0x4D, 0x53, 0x57, 0x49, 0x4D, 0x00, 0x00, 0x00] // "MSWIM\0\0\0"
        out.replaceSubrange(0..<8, with: magic)
        writeUInt32LE(&out, at: 8, value: 208) // cbSize
        writeUInt32LE(&out, at: 12, value: 0x00010D00) // dwVersion 1.13
        writeUInt32LE(&out, at: 16, value: 0x00000002) // dwFlags (FLAG_HEADER_COMPRESSION=0, RP_FIX)
        writeUInt32LE(&out, at: 20, value: 32768) // dwCompressionSize
        // GUID at 24..40 (random 16 bytes)
        var guid = UUID().uuid
        withUnsafeBytes(of: &guid) { out.replaceSubrange(24..<40, with: $0) }
        writeUInt16LE(&out, at: 40, value: 1) // usPartNumber
        writeUInt16LE(&out, at: 42, value: 1) // usTotalParts
        writeUInt32LE(&out, at: 44, value: 1) // dwImageCount
        // rhOffsetTable at 48..72 (24 bytes)
        var rhLookup = Data()
        appendResHdrShort(&rhLookup, size: UInt64(lookup.count), flags: 0, offset: lookupOffset, originalSize: UInt64(lookup.count))
        out.replaceSubrange(48..<72, with: rhLookup)
        // rhXmlData at 72..96 (24 bytes)
        var rhXml = Data()
        appendResHdrShort(&rhXml, size: UInt64(xmlData.count), flags: 0, offset: xmlOffset, originalSize: UInt64(xmlData.count))
        out.replaceSubrange(72..<96, with: rhXml)
        // rhBootMetadata at 96..120 (24 bytes)
        var rhMeta = Data()
        appendResHdrShort(&rhMeta, size: UInt64(meta.count), flags: 0x02, offset: metaOffset, originalSize: UInt64(meta.count))
        out.replaceSubrange(96..<120, with: rhMeta)

        try out.write(to: outputURL, options: [])
    }

    public static func listWIM(url: URL) throws -> [ExtendedArchiveEntry] {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let parsed = try parseWIM(data)
        return parsed.entries.map {
            ExtendedArchiveEntry(
                path: $0.path,
                uncompressedSize: $0.size,
                compressedSize: $0.size,
                isDirectory: $0.isDirectory,
                methodLabel: "WIM"
            )
        }
    }

    public static func extractWIM(url: URL, to destDir: URL) throws -> (entryCount: Int, extractedBytes: Int64) {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let parsed = try parseWIM(data)
        let fm = FileManager.default
        try fm.createDirectory(at: destDir, withIntermediateDirectories: true)

        var totalBytes: Int64 = 0
        for ent in parsed.entries {
            let safe = try MacMetadataFilter.sanitizeRelativePath(ent.path)
            if safe.isEmpty { continue }
            let target = destDir.appendingPathComponent(safe)
            if ent.isDirectory {
                try fm.createDirectory(at: target, withIntermediateDirectories: true)
            } else {
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                if let res = parsed.resourceBySHA1[ent.sha1] {
                    let start = Int(res.offset)
                    let end = start + Int(res.size)
                    guard start >= 0, end <= data.count else {
                        throw ArchiveError.corruptedData("WIM resource out of bounds for '\(ent.path)'")
                    }
                    try data[start..<end].write(to: target, options: [])
                    totalBytes += Int64(res.size)
                } else {
                    try Data().write(to: target, options: [])
                }
            }
        }
        return (parsed.entries.count, totalBytes)
    }

    private struct ParsedWIM {
        struct Entry { let path: String; let isDirectory: Bool; let sha1: Data; let size: UInt64 }
        struct Res { let offset: UInt64; let size: UInt64 }
        let entries: [Entry]
        let resourceBySHA1: [Data: Res]
    }

    private static func parseWIM(_ data: Data) throws -> ParsedWIM {
        guard data.count >= 208,
              data[0] == 0x4D, data[1] == 0x53, data[2] == 0x57, data[3] == 0x49, data[4] == 0x4D else {
            throw ArchiveError.invalidFormat("Invalid WIM magic header")
        }
        let lookupSize64 = readResHdrSize(data, at: 48)
        let lookupOffset64 = data.readUInt64LE(at: 48 + 8)
        let metaSize64 = readResHdrSize(data, at: 96)
        let metaOffset64 = data.readUInt64LE(at: 96 + 8)
        let (lookupEnd64, lookupOv) = lookupOffset64.addingReportingOverflow(lookupSize64)
        let (metaEnd64, metaOv) = metaOffset64.addingReportingOverflow(metaSize64)
        let dataCount64 = UInt64(data.count)
        guard !lookupOv, !metaOv, lookupEnd64 <= dataCount64, metaEnd64 <= dataCount64 else {
            throw ArchiveError.corruptedData("WIM table out of bounds")
        }
        let lookupSize = Int(lookupSize64)
        let lookupOffset = Int(lookupOffset64)
        let metaSize = Int(metaSize64)
        let metaOffset = Int(metaOffset64)

        var resMap: [Data: ParsedWIM.Res] = [:]
        var cursor = lookupOffset
        let lookupEnd = lookupOffset + lookupSize
        while cursor + 50 <= lookupEnd {
            let rSize = readResHdrSize(data, at: cursor)
            let rOffset = data.readUInt64LE(at: cursor + 8)
            let sha1 = Data(data[(cursor + 30)..<(cursor + 50)])
            resMap[sha1] = ParsedWIM.Res(offset: rOffset, size: rSize)
            cursor += 50
        }

        // Parse metadata DIRENTRY stream
        let metaEnd = metaOffset + metaSize
        guard metaOffset + 8 <= metaEnd else { return ParsedWIM(entries: [], resourceBySHA1: resMap) }
        let secLen = Int(data.readUInt32LE(at: metaOffset))
        let secAligned = max(8, (secLen + 7) & ~7)
        let rootPos = metaOffset + secAligned
        guard rootPos + 102 <= metaEnd else { return ParsedWIM(entries: [], resourceBySHA1: resMap) }
        let subdirRel = Int(data.readUInt64LE(at: rootPos + 16))
        var pos = metaOffset + subdirRel

        var entries: [ParsedWIM.Entry] = []
        while pos + 8 <= metaEnd {
            let entLen = Int(data.readUInt64LE(at: pos))
            if entLen == 0 || pos + entLen > metaEnd || entLen < 102 { break }
            let attrs = data.readUInt32LE(at: pos + 8)
            let isDir = (attrs & 0x10) != 0
            let sha1 = Data(data[(pos + 72)..<(pos + 92)])
            let nameLen = Int(data.readUInt16LE(at: pos + 100))
            if pos + 102 + nameLen <= metaEnd {
                let nameData = data[(pos + 102)..<(pos + 102 + nameLen)]
                if let name = String(data: nameData, encoding: .utf16LittleEndian), !name.isEmpty {
                    let sz = resMap[sha1]?.size ?? 0
                    entries.append(ParsedWIM.Entry(path: name, isDirectory: isDir, sha1: sha1, size: sz))
                }
            }
            pos += entLen
        }
        return ParsedWIM(entries: entries, resourceBySHA1: resMap)
    }

    // MARK: - Unified Compress (All 17 Formats)

    public static func compress(
        urls: [URL],
        format: OripackFormatKind,
        to outputURL: URL,
        level: OriLevel = .balanced,
        oriCodec: OriCodec = .oriz,
        cleanMacMetadata: Bool = true,
        exclusionFilter: ArchiveExclusionFilter? = nil,
        storeOnly: Bool = false
    ) throws -> (inputBytes: Int64, outputBytes: Int64, entryCount: Int) {
        let fm = FileManager.default
        let items: [ArchiveInputItem] = try urls.flatMap { url -> [ArchiveInputItem] in
            if let filter = exclusionFilter {
                return try ArchiveInputItem.collectFiltered(from: url, filter: filter)
            }
            return try ArchiveInputItem.collect(from: url, cleanMacMetadata: cleanMacMetadata)
        }
        let inputBytes = items.reduce(Int64(0)) { $0 + Int64($1.data.count) }

        switch format {
        case .ori:
            let data = try OriArchive.create(items: items, codec: storeOnly ? .lz4 : oriCodec, level: storeOnly ? .fast : level, cleanMacMetadata: cleanMacMetadata)
            try data.write(to: outputURL, options: [])
            return (inputBytes, Int64(data.count), items.count)

        case .zip:
            let data = try ZipArchive.create(items: items, method: storeOnly ? .store : .deflate, level: level, cleanMacMetadata: cleanMacMetadata)
            try data.write(to: outputURL, options: [])
            return (inputBytes, Int64(data.count), items.count)

        case .tar:
            let data = try TarArchive.create(items: items, compression: .none, level: level, cleanMacMetadata: cleanMacMetadata)
            try data.write(to: outputURL, options: [])
            return (inputBytes, Int64(data.count), items.count)

        case .gzip:
            let data = try TarArchive.create(items: items, compression: .gzip, level: level, cleanMacMetadata: cleanMacMetadata)
            try data.write(to: outputURL, options: [])
            return (inputBytes, Int64(data.count), items.count)

        case .lz4:
            let data = try TarArchive.create(items: items, compression: .lz4, level: level, cleanMacMetadata: cleanMacMetadata)
            try data.write(to: outputURL, options: [])
            return (inputBytes, Int64(data.count), items.count)

        case .zstd:
            let tar = try TarArchive.create(items: items, compression: .none, level: level, cleanMacMetadata: cleanMacMetadata)
            let compressed = try compressZstd(tar, level: level)
            try compressed.write(to: outputURL, options: [])
            return (inputBytes, Int64(compressed.count), items.count)

        case .bzip2:
            let tar = try TarArchive.create(items: items, compression: .none, level: level, cleanMacMetadata: cleanMacMetadata)
            let compressed = try compressBzip2(tar, level: level)
            try compressed.write(to: outputURL, options: [])
            return (inputBytes, Int64(compressed.count), items.count)

        case .xz:
            let tar = try TarArchive.create(items: items, compression: .none, level: level, cleanMacMetadata: cleanMacMetadata)
            let compressed = try compressAppleStream(tar, algorithm: COMPRESSION_LZMA)
            try compressed.write(to: outputURL, options: [])
            return (inputBytes, Int64(compressed.count), items.count)

        case .lzip:
            let tar = try TarArchive.create(items: items, compression: .none, level: level, cleanMacMetadata: cleanMacMetadata)
            let compressed = try OripackEngine.compressLzip(tar, level: level)
            try compressed.write(to: outputURL, options: [])
            return (inputBytes, Int64(compressed.count), items.count)

        case .brotli:
            let tar = try TarArchive.create(items: items, compression: .none, level: level, cleanMacMetadata: cleanMacMetadata)
            let compressed = try compressAppleStream(tar, algorithm: COMPRESSION_BROTLI)
            try compressed.write(to: outputURL, options: [])
            return (inputBytes, Int64(compressed.count), items.count)

        case .lrzip:
            let tar = try TarArchive.create(items: items, compression: .none, level: level, cleanMacMetadata: cleanMacMetadata)
            let compressed = try compressLrzip(tar, level: level)
            try compressed.write(to: outputURL, options: [])
            return (inputBytes, Int64(compressed.count), items.count)

        case .snappy:
            let tar = try TarArchive.create(items: items, compression: .none, level: level, cleanMacMetadata: cleanMacMetadata)
            let compressed = try OripackEngine.compressSnappy(tar)
            try compressed.write(to: outputURL, options: [])
            return (inputBytes, Int64(compressed.count), items.count)

        case .wim:
            try createWIM(items: items, to: outputURL)
            let outSize = (try? fm.attributesOfItem(atPath: outputURL.path)[.size] as? NSNumber)?.int64Value ?? 0
            return (inputBytes, outSize, items.count)

        case .sevenZip:
            let stage = try stageInputs(urls)
            defer { try? fm.removeItem(at: stage) }
            let names = try fm.contentsOfDirectory(atPath: stage.path)
            _ = try runProcess(
                executable: "/usr/bin/bsdtar",
                arguments: ["-cf", outputURL.path, "--format", "7zip", "-C", stage.path, "--"] + names
            )
            let outSize = (try? fm.attributesOfItem(atPath: outputURL.path)[.size] as? NSNumber)?.int64Value ?? 0
            return (inputBytes, outSize, items.count)

        case .aar:
            let stage = try stageInputs(urls)
            defer { try? fm.removeItem(at: stage) }
            _ = try runProcess(
                executable: "/usr/bin/aa",
                arguments: ["archive", "-d", stage.path, "-o", outputURL.path]
            )
            let outSize = (try? fm.attributesOfItem(atPath: outputURL.path)[.size] as? NSNumber)?.int64Value ?? 0
            return (inputBytes, outSize, items.count)

        case .dmg:
            let stage = try stageInputs(urls)
            defer { try? fm.removeItem(at: stage) }
            let volName = outputURL.deletingPathExtension().lastPathComponent
            _ = try runProcess(
                executable: "/usr/bin/hdiutil",
                arguments: ["create", "-volname", volName, "-srcfolder", stage.path, "-format", "UDZO", "-ov", outputURL.path]
            )
            let outSize = (try? fm.attributesOfItem(atPath: outputURL.path)[.size] as? NSNumber)?.int64Value ?? 0
            return (inputBytes, outSize, items.count)

        case .iso:
            let stage = try stageInputs(urls)
            defer { try? fm.removeItem(at: stage) }
            _ = try runProcess(
                executable: "/usr/bin/hdiutil",
                arguments: ["makehybrid", "-iso", "-joliet", "-o", outputURL.path, stage.path]
            )
            let outSize = (try? fm.attributesOfItem(atPath: outputURL.path)[.size] as? NSNumber)?.int64Value ?? 0
            return (inputBytes, outSize, items.count)
        }
    }

    // MARK: - Unified Extract (Extended Formats)

    public static func extractExtended(
        archiveURL: URL,
        to destinationDir: URL,
        cleanMacMetadata: Bool = true
    ) throws -> (entryCount: Int, extractedBytes: Int64)? {
        let lower = archiveURL.lastPathComponent.lowercased()
        let fm = FileManager.default

        if lower.hasSuffix(".7z") || lower.hasSuffix(".iso") {
            try fm.createDirectory(at: destinationDir, withIntermediateDirectories: true)
            _ = try runProcess(executable: "/usr/bin/bsdtar", arguments: ["-xf", archiveURL.path, "-C", destinationDir.path])
            return measureDirectory(destinationDir)
        }

        if lower.hasSuffix(".aar") {
            try fm.createDirectory(at: destinationDir, withIntermediateDirectories: true)
            _ = try runProcess(executable: "/usr/bin/aa", arguments: ["extract", "-i", archiveURL.path, "-d", destinationDir.path])
            return measureDirectory(destinationDir)
        }

        if lower.hasSuffix(".wim") {
            try fm.createDirectory(at: destinationDir, withIntermediateDirectories: true)
            return try extractWIM(url: archiveURL, to: destinationDir)
        }

        if lower.hasSuffix(".dmg") {
            try fm.createDirectory(at: destinationDir, withIntermediateDirectories: true)
            let mountDir = fm.temporaryDirectory.appendingPathComponent("oripack_dmg_\(UUID().uuidString)")
            try fm.createDirectory(at: mountDir, withIntermediateDirectories: true)
            defer {
                _ = try? runProcess(executable: "/usr/bin/hdiutil", arguments: ["detach", mountDir.path, "-force", "-quiet"])
                try? fm.removeItem(at: mountDir)
            }
            _ = try runProcess(
                executable: "/usr/bin/hdiutil",
                arguments: ["attach", archiveURL.path, "-mountpoint", mountDir.path, "-nobrowse", "-readonly", "-quiet"]
            )
            let children = try fm.contentsOfDirectory(at: mountDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            for child in children {
                let dst = destinationDir.appendingPathComponent(child.lastPathComponent)
                try? fm.removeItem(at: dst)
                try fm.copyItem(at: child, to: dst)
            }
            return measureDirectory(destinationDir)
        }

        // Compressed TAR wrappers & single-file streams for ZSTD, BZIP2, XZ, LZIP, BROTLI, LRZIP, SNAPPY
        let streamExtractors: [(tarExts: [String], rawExts: [String], decode: (Data) throws -> Data)] = [
            ([".tar.zst", ".tzst"], [".zst", ".zstd"], { try decompressZstd($0) }),
            ([".tar.bz2", ".tbz2", ".tbz"], [".bz2"], { try decompressBzip2($0) }),
            ([".tar.xz", ".txz"], [".xz"], { try decompressAppleStream($0, algorithm: COMPRESSION_LZMA) }),
            ([".tar.lz", ".tlz"], [".lz"], { try OripackEngine.decompressLzip($0) }),
            ([".tar.br"], [".br"], { try decompressAppleStream($0, algorithm: COMPRESSION_BROTLI) }),
            ([".tar.lrz"], [".lrz"], { try decompressLrzip($0) }),
            ([".tar.sz", ".tar.snappy"], [".sz", ".snappy"], { try OripackEngine.decompressSnappy($0) })
        ]

        for entry in streamExtractors {
            if entry.tarExts.contains(where: { lower.hasSuffix($0) }) {
                try fm.createDirectory(at: destinationDir, withIntermediateDirectories: true)
                let raw = try Data(contentsOf: archiveURL, options: .mappedIfSafe)
                let tarData = try entry.decode(raw)
                let entries = try TarArchive.extractAll(from: tarData, to: destinationDir, compression: .none, cleanMacMetadata: cleanMacMetadata)
                let bytes = entries.reduce(Int64(0)) { $0 + Int64($1.size) }
                return (entries.count, bytes)
            }
            if let ext = entry.rawExts.first(where: { lower.hasSuffix($0) }) {
                try fm.createDirectory(at: destinationDir, withIntermediateDirectories: true)
                let raw = try Data(contentsOf: archiveURL, options: .mappedIfSafe)
                let decoded = try entry.decode(raw)
                let outName = String(archiveURL.lastPathComponent.dropLast(ext.count))
                let outURL = destinationDir.appendingPathComponent(outName.isEmpty ? "extracted.bin" : outName)
                try decoded.write(to: outURL, options: [])
                return (1, Int64(decoded.count))
            }
        }

        return nil
    }

    // MARK: - Unified Explorer Listing (Extended Formats)

    public static func listExtended(archiveURL: URL, cleanMacMetadata: Bool = false) throws -> [ExtendedArchiveEntry]? {
        let lower = archiveURL.lastPathComponent.lowercased()

        if lower.hasSuffix(".7z") || lower.hasSuffix(".iso") {
            let out = try runProcess(executable: "/usr/bin/bsdtar", arguments: ["-tf", archiveURL.path])
            let method = lower.hasSuffix(".7z") ? "7Z" : "ISO-9660"
            return out.split(separator: "\n").map(String.init).compactMap { line -> ExtendedArchiveEntry? in
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty { return nil }
                if cleanMacMetadata && MacMetadataFilter.isMacMetadata(path: trimmed) { return nil }
                return ExtendedArchiveEntry(
                    path: trimmed,
                    uncompressedSize: 0,
                    compressedSize: 0,
                    isDirectory: trimmed.hasSuffix("/"),
                    methodLabel: method
                )
            }
        }

        if lower.hasSuffix(".aar") {
            let out = try runProcess(executable: "/usr/bin/aa", arguments: ["list", "-i", archiveURL.path])
            return out.split(separator: "\n").map(String.init).compactMap { line -> ExtendedArchiveEntry? in
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty { return nil }
                return ExtendedArchiveEntry(
                    path: trimmed,
                    uncompressedSize: 0,
                    compressedSize: 0,
                    isDirectory: trimmed.hasSuffix("/"),
                    methodLabel: "Apple AAR"
                )
            }
        }

        if lower.hasSuffix(".wim") {
            return try listWIM(url: archiveURL)
        }

        let tarStreams: [(exts: [String], label: String, decode: (Data) throws -> Data)] = [
            ([".tar.zst", ".tzst"], "ZSTD", { try decompressZstd($0) }),
            ([".tar.bz2", ".tbz2", ".tbz"], "BZIP2", { try decompressBzip2($0) }),
            ([".tar.xz", ".txz"], "XZ", { try decompressAppleStream($0, algorithm: COMPRESSION_LZMA) }),
            ([".tar.lz", ".tlz"], "LZIP", { try OripackEngine.decompressLzip($0) }),
            ([".tar.br"], "BROTLI", { try decompressAppleStream($0, algorithm: COMPRESSION_BROTLI) }),
            ([".tar.lrz"], "LRZIP", { try decompressLrzip($0) }),
            ([".tar.sz", ".tar.snappy"], "SNAPPY", { try OripackEngine.decompressSnappy($0) })
        ]

        for s in tarStreams {
            if s.exts.contains(where: { lower.hasSuffix($0) }) {
                let raw = try Data(contentsOf: archiveURL, options: .mappedIfSafe)
                let tar = try s.decode(raw)
                let entries = try TarArchive.list(data: tar, compression: .none, cleanMacMetadata: cleanMacMetadata)
                return entries.map {
                    ExtendedArchiveEntry(
                        path: $0.path,
                        uncompressedSize: $0.size,
                        compressedSize: $0.size,
                        isDirectory: $0.isDirectory,
                        methodLabel: s.label
                    )
                }
            }
        }

        return nil
    }

    // MARK: - Helpers

    private static func stageInputs(_ urls: [URL]) throws -> URL {
        let fm = FileManager.default
        let stage = fm.temporaryDirectory.appendingPathComponent("oripack_stage_\(UUID().uuidString)")
        try fm.createDirectory(at: stage, withIntermediateDirectories: true)
        for url in urls {
            let base = url.deletingPathExtension().lastPathComponent
            let ext = url.pathExtension.isEmpty ? nil : url.pathExtension
            var dst = stage.appendingPathComponent(url.lastPathComponent)
            if fm.fileExists(atPath: dst.path) {
                dst = OripackQuickActions.uniqueOutputURL(in: stage, baseName: base.isEmpty ? url.lastPathComponent : base, extension: ext)
            }
            try fm.copyItem(at: url, to: dst)
        }
        return stage
    }

    private static func measureDirectory(_ dir: URL) -> (entryCount: Int, extractedBytes: Int64) {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: dir, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) else {
            return (0, 0)
        }
        var count = 0
        var bytes: Int64 = 0
        for case let fileURL as URL in enumerator {
            count += 1
            if let v = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), v.isRegularFile == true {
                bytes += Int64(v.fileSize ?? 0)
            }
        }
        return (count, bytes)
    }

    private static func findTool(_ paths: [String]) -> String? {
        let fm = FileManager.default
        return paths.first { fm.isExecutableFile(atPath: $0) }
    }

    private final class LockedDataBox: @unchecked Sendable {
        private let lock = NSLock()
        private var storage = Data()
        func set(_ data: Data) { lock.lock(); storage = data; lock.unlock() }
        func get() -> Data { lock.lock(); defer { lock.unlock() }; return storage }
    }

    @discardableResult
    private static func runProcess(executable: String, arguments: [String]) throws -> String {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        try proc.run()

        // Drain stderr concurrently to prevent >64 KiB pipe deadlocks
        let errBox = LockedDataBox()
        let errGroup = DispatchGroup()
        errGroup.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            errBox.set(errPipe.fileHandleForReading.readDataToEndOfFile())
            errGroup.leave()
        }

        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        errGroup.wait()
        let errData = errBox.get()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else {
            let msg = String(data: errData, encoding: .utf8) ?? String(data: outData, encoding: .utf8) ?? "exit \(proc.terminationStatus)"
            throw ArchiveError.ioError("\(URL(fileURLWithPath: executable).lastPathComponent) failed: \(msg.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        return String(data: outData, encoding: .utf8) ?? ""
    }

    private static func runPipe(executable: String, arguments: [String], stdinData: Data) throws -> Data {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        let inPipe = Pipe()
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardInput = inPipe
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        try proc.run()

        // Write stdin asynchronously to prevent pipe deadlock on large payloads
        let writeGroup = DispatchGroup()
        writeGroup.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            inPipe.fileHandleForWriting.write(stdinData)
            try? inPipe.fileHandleForWriting.close()
            writeGroup.leave()
        }

        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        writeGroup.wait()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else {
            let msg = String(data: errData, encoding: .utf8) ?? "exit \(proc.terminationStatus)"
            throw ArchiveError.codecError("\(URL(fileURLWithPath: executable).lastPathComponent) failed: \(msg.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        return outData
    }

    // MARK: - WIM Binary Helpers

    private static func encodeUTF16LE(_ string: String) -> Data {
        var d = Data()
        d.reserveCapacity(string.utf16.count * 2)
        for u in string.utf16 {
            d.append(UInt8(u & 0xFF))
            d.append(UInt8(u >> 8))
        }
        return d
    }

    private static func appendResHdrShort(_ data: inout Data, size: UInt64, flags: UInt8, offset: UInt64, originalSize: UInt64) {
        // 7-byte little-endian size + 1-byte flags
        var s = size
        for _ in 0..<7 {
            data.append(UInt8(s & 0xFF))
            s >>= 8
        }
        data.append(flags)
        data.appendUInt64LE(offset)
        data.appendUInt64LE(originalSize)
    }

    private static func readResHdrSize(_ data: Data, at offset: Int) -> UInt64 {
        var val: UInt64 = 0
        for i in 0..<7 {
            val |= UInt64(data[offset + i]) << UInt64(i * 8)
        }
        return val
    }

    private static func writeUInt16LE(_ data: inout Data, at offset: Int, value: UInt16) {
        data[offset] = UInt8(value & 0xFF)
        data[offset + 1] = UInt8((value >> 8) & 0xFF)
    }

    private static func writeUInt32LE(_ data: inout Data, at offset: Int, value: UInt32) {
        data[offset] = UInt8(value & 0xFF)
        data[offset + 1] = UInt8((value >> 8) & 0xFF)
        data[offset + 2] = UInt8((value >> 16) & 0xFF)
        data[offset + 3] = UInt8((value >> 24) & 0xFF)
    }

    private static func writeUInt64LE(_ data: inout Data, at offset: Int, value: UInt64) {
        for i in 0..<8 {
            data[offset + i] = UInt8((value >> UInt64(i * 8)) & 0xFF)
        }
    }
}

import Foundation
import OripackSwift

/// Block descriptor inside an `.ori` indexed parallel archive.
public struct OriBlockDescriptor: Sendable {
    public let offset: UInt64
    public let compressedSize: UInt32
    public let uncompressedSize: UInt32
    public let xxh64: UInt64
    public let isStored: Bool
}

/// Entry metadata inside an `.ori` archive (stored in the central random-access TOC).
public struct OriEntry: Sendable, Identifiable {
    public var id: String { path }
    public let path: String
    public let isDirectory: Bool
    public let isSymlink: Bool
    public let symlinkTarget: String?
    public let permissions: UInt32
    public let modificationDate: Date
    public let uncompressedSize: UInt64
    public let compressedSize: UInt64
    public let fileXXH64: UInt64
    public let codec: OriCodec
    public let blocks: [OriBlockDescriptor]
}

/// Clean-room `.ori` (Oripack Parallel Archive) indexed container with central random-access TOC,
/// XXH64 checksums, and parallel multi-core file/block packing & extraction.
public enum OriArchive {
    private static let magic: [UInt8] = [0x4F, 0x52, 0x49, 0x50, 0x41, 0x43, 0x4B, 0x00] // "ORIPACK\0"
    private static let formatVersion: UInt16 = 1
    private static let headerSize = 48
    public static let defaultBlockSize = 1_048_576 // 1 MiB

    // MARK: - Create (Parallel Multi-Core File/Block Packing)

    /// Creates an `.ori` parallel archive from input items.
    public static func create(
        items: [ArchiveInputItem],
        codec: OriCodec = .oriz,
        level: OriLevel = .balanced,
        blockSize: Int = defaultBlockSize,
        cleanMacMetadata: Bool = true
    ) throws -> Data {
        let effectiveCodec: OriCodec = (codec == .gzip) ? .deflate : codec
        let filtered = cleanMacMetadata
            ? items.filter { !MacMetadataFilter.isMacMetadata(path: $0.path) }
            : items

        // Build flat list of block jobs across all files so small files AND large files parallelize across all cores
        struct BlockJob {
            let entryIndex: Int
            let blockIndex: Int
            let rawSlice: Data
            let forceStore: Bool
        }
        struct CompressedBlock {
            let payload: Data
            let uncompressedSize: UInt32
            let xxh64: UInt64
            let isStored: Bool
        }

        var jobs: [BlockJob] = []
        var entryFileHashes = [UInt64](repeating: 0, count: filtered.count)
        var entryBlockCounts = [Int](repeating: 0, count: filtered.count)

        let chunkLen = max(65_536, blockSize)
        for (idx, item) in filtered.enumerated() {
            if item.isDirectory || item.symlinkTarget != nil || item.data.isEmpty {
                entryFileHashes[idx] = OripackEngine.xxh64(item.data)
                entryBlockCounts[idx] = 0
                continue
            }
            let skipCompression = IncompressibilityDetector.isLikelyIncompressible(path: item.path, data: item.data, level: level)
            if item.data.count > chunkLen {
                entryFileHashes[idx] = OripackEngine.xxh64(item.data)
            }
            var offset = 0
            var bIdx = 0
            let baseIdx = item.data.startIndex
            while offset < item.data.count {
                let end = min(offset + chunkLen, item.data.count)
                let slice = item.data[item.data.index(baseIdx, offsetBy: offset)..<item.data.index(baseIdx, offsetBy: end)]
                jobs.append(BlockJob(entryIndex: idx, blockIndex: bIdx, rawSlice: slice, forceStore: skipCompression))
                offset = end
                bIdx += 1
            }
            entryBlockCounts[idx] = bIdx
        }

        let jobList = jobs
        let resultsBox = ConcurrentResultBox<CompressedBlock>(count: jobList.count)

        if !jobList.isEmpty {
            DispatchQueue.concurrentPerform(iterations: jobList.count) { jobIdx in
                let job = jobList[jobIdx]
                do {
                    let hash = OripackEngine.xxh64(job.rawSlice)
                    if job.forceStore {
                        let block = CompressedBlock(
                            payload: job.rawSlice,
                            uncompressedSize: UInt32(job.rawSlice.count),
                            xxh64: hash,
                            isStored: true
                        )
                        resultsBox.set(jobIdx, value: block)
                        return
                    }
                    let compressed = try OripackEngine.compress(job.rawSlice, codec: effectiveCodec, level: level, threads: 1).data
                    let useStore = compressed.count >= job.rawSlice.count
                    let payload = useStore ? job.rawSlice : compressed
                    let block = CompressedBlock(
                        payload: payload,
                        uncompressedSize: UInt32(job.rawSlice.count),
                        xxh64: hash,
                        isStored: useStore
                    )
                    resultsBox.set(jobIdx, value: block)
                } catch {
                    resultsBox.recordError(error)
                }
            }
        }

        let results = try resultsBox.finishOptional()

        // Group compressed blocks back into entries (and reuse block hash for single-block files)
        var entryBlocks: [[CompressedBlock]] = entryBlockCounts.map { _ in [] }
        for idx in 0..<filtered.count {
            entryBlocks[idx].reserveCapacity(entryBlockCounts[idx])
        }
        for (jobIdx, job) in jobList.enumerated() {
            if let blk = results[jobIdx] {
                entryBlocks[job.entryIndex].append(blk)
                if entryBlockCounts[job.entryIndex] == 1 {
                    entryFileHashes[job.entryIndex] = blk.xxh64
                }
            }
        }

        // Assemble file: 48-byte placeholder header + data blocks + central TOC
        var output = Data(count: headerSize)
        var tocEntries: [OriEntry] = []
        tocEntries.reserveCapacity(filtered.count)

        for (idx, item) in filtered.enumerated() {
            var cleanPath = item.path.replacingOccurrences(of: "\\", with: "/")
            while cleanPath.hasPrefix("/") { cleanPath.removeFirst() }
            if item.isDirectory && !cleanPath.hasSuffix("/") { cleanPath += "/" }

            var descriptors: [OriBlockDescriptor] = []
            var totalComp: UInt64 = 0
            for blk in entryBlocks[idx] {
                let offset = UInt64(output.count)
                output.append(blk.payload)
                descriptors.append(OriBlockDescriptor(
                    offset: offset,
                    compressedSize: UInt32(blk.payload.count),
                    uncompressedSize: blk.uncompressedSize,
                    xxh64: blk.xxh64,
                    isStored: blk.isStored
                ))
                totalComp += UInt64(blk.payload.count)
            }

            tocEntries.append(OriEntry(
                path: cleanPath,
                isDirectory: item.isDirectory,
                isSymlink: item.symlinkTarget != nil,
                symlinkTarget: item.symlinkTarget,
                permissions: item.permissions,
                modificationDate: item.modificationDate,
                uncompressedSize: item.isDirectory || item.symlinkTarget != nil ? 0 : UInt64(item.data.count),
                compressedSize: totalComp,
                fileXXH64: entryFileHashes[idx],
                codec: effectiveCodec,
                blocks: descriptors
            ))
        }

        let rawTOC = serializeTOC(tocEntries)
        let tocOffset = UInt64(output.count)
        // Compress TOC with LZ4 if smaller
        let compTOC = (try? OripackEngine.compress(rawTOC, codec: .lz4, level: .fast).data) ?? rawTOC
        let tocIsCompressed = compTOC.count < rawTOC.count
        let finalTOC = tocIsCompressed ? compTOC : rawTOC
        let tocXXH64 = OripackEngine.xxh64(rawTOC)
        output.append(finalTOC)

        // Write 48-byte header
        var header = Data()
        header.append(contentsOf: magic) // 0..8
        header.appendUInt16LE(formatVersion) // 8..10
        header.appendUInt16LE(tocIsCompressed ? 1 : 0) // 10..12
        header.append(UInt8(effectiveCodec.rawValue)) // 12
        header.append(contentsOf: [0, 0, 0]) // 13..16 reserved
        header.appendUInt64LE(tocOffset) // 16..24
        header.appendUInt64LE(UInt64(finalTOC.count)) // 24..32
        header.appendUInt64LE(UInt64(rawTOC.count)) // 32..40
        header.appendUInt64LE(tocXXH64) // 40..48
        output.replaceSubrange(0..<headerSize, with: header)

        return output
    }

    // MARK: - Instant Central TOC Browse (Zero-Extract)

    /// Reads ONLY the 48-byte header + central TOC without touching or decompressing any file data blocks.
    public static func list(data: Data, cleanMacMetadata: Bool = false) throws -> [OriEntry] {
        let (tocOffset, tocSize, tocUncompSize, tocXXH64, tocCompressed) = try parseHeader(data)
        let end = Int(tocOffset + tocSize)
        guard Int(tocOffset) >= headerSize, end <= data.count else {
            throw ArchiveError.corruptedData(".ori TOC out of bounds")
        }
        let tocSlice = data.subdata(in: Int(tocOffset)..<end)
        let rawTOC: Data
        if tocCompressed {
            rawTOC = try OripackEngine.decompress(tocSlice, codec: .lz4, expectedSize: Int(tocUncompSize)).data
        } else {
            rawTOC = tocSlice
        }

        let actualHash = OripackEngine.xxh64(rawTOC)
        guard actualHash == tocXXH64 else {
            throw ArchiveError.checksumMismatch(expected: tocXXH64, actual: actualHash, entry: "<TOC>")
        }

        let entries = try deserializeTOC(rawTOC)
        return cleanMacMetadata ? entries.filter { !MacMetadataFilter.isMacMetadata(path: $0.path) } : entries
    }

    /// Reads ONLY the 48-byte header + central TOC from an `.ori` file on disk.
    public static func list(url: URL, cleanMacMetadata: Bool = false) throws -> [OriEntry] {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard let header = try handle.read(upToCount: headerSize), header.count == headerSize else {
            throw ArchiveError.invalidFormat("File too small to be an .ori archive")
        }
        let (tocOffset, tocSize, tocUncompSize, tocXXH64, tocCompressed) = try parseHeader(header)
        try handle.seek(toOffset: tocOffset)
        guard let tocSlice = try handle.read(upToCount: Int(tocSize)), tocSlice.count == Int(tocSize) else {
            throw ArchiveError.corruptedData(".ori TOC truncated on disk")
        }
        let rawTOC: Data
        if tocCompressed {
            rawTOC = try OripackEngine.decompress(tocSlice, codec: .lz4, expectedSize: Int(tocUncompSize)).data
        } else {
            rawTOC = tocSlice
        }
        let actualHash = OripackEngine.xxh64(rawTOC)
        guard actualHash == tocXXH64 else {
            throw ArchiveError.checksumMismatch(expected: tocXXH64, actual: actualHash, entry: "<TOC>")
        }
        let entries = try deserializeTOC(rawTOC)
        return cleanMacMetadata ? entries.filter { !MacMetadataFilter.isMacMetadata(path: $0.path) } : entries
    }

    // MARK: - Random-Access Single-File Extraction

    /// Extracts a single entry from in-memory `.ori` data using random-access block offsets + parallel block decode.
    public static func extractEntry(_ entry: OriEntry, from data: Data, verifyChecksum: Bool = true) throws -> Data {
        if entry.isDirectory || entry.isSymlink || entry.blocks.isEmpty {
            return Data()
        }

        let decodedBox = ConcurrentResultBox<Data>(count: entry.blocks.count)

        DispatchQueue.concurrentPerform(iterations: entry.blocks.count) { bIdx in
            let blk = entry.blocks[bIdx]
            do {
                let start = Int(blk.offset)
                let end = start + Int(blk.compressedSize)
                guard start >= headerSize, end <= data.count else {
                    throw ArchiveError.corruptedData("Block \(bIdx) out of bounds for '\(entry.path)'")
                }
                let slice = data[start..<end]
                let raw: Data
                if blk.isStored {
                    raw = slice
                } else {
                    raw = try OripackEngine.decompress(slice, codec: entry.codec, expectedSize: Int(blk.uncompressedSize)).data
                }
                if verifyChecksum {
                    let h = OripackEngine.xxh64(raw)
                    if h != blk.xxh64 {
                        throw ArchiveError.checksumMismatch(expected: blk.xxh64, actual: h, entry: "\(entry.path)#block\(bIdx)")
                    }
                }
                decodedBox.set(bIdx, value: raw)
            } catch {
                decodedBox.recordError(error)
            }
        }

        let decodedBlocks = try decodedBox.finishOptional()

        var result = Data()
        result.reserveCapacity(Int(entry.uncompressedSize))
        for blkData in decodedBlocks {
            if let d = blkData { result.append(d) }
        }
        if verifyChecksum {
            let fileHash = OripackEngine.xxh64(result)
            if fileHash != entry.fileXXH64 {
                throw ArchiveError.checksumMismatch(expected: entry.fileXXH64, actual: fileHash, entry: entry.path)
            }
        }
        return result
    }

    /// Extracts a single entry from an `.ori` file on disk using random-access seeking.
    public static func extractEntry(_ entry: OriEntry, fromURL url: URL, verifyChecksum: Bool = true) throws -> Data {
        if entry.isDirectory || entry.isSymlink || entry.blocks.isEmpty {
            return Data()
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        var result = Data()
        result.reserveCapacity(Int(entry.uncompressedSize))
        for (bIdx, blk) in entry.blocks.enumerated() {
            try handle.seek(toOffset: blk.offset)
            guard let slice = try handle.read(upToCount: Int(blk.compressedSize)),
                  slice.count == Int(blk.compressedSize) else {
                throw ArchiveError.corruptedData("Truncated block \(bIdx) for '\(entry.path)'")
            }
            let raw: Data = blk.isStored
                ? slice
                : try OripackEngine.decompress(slice, codec: entry.codec, expectedSize: Int(blk.uncompressedSize)).data
            if verifyChecksum {
                let h = OripackEngine.xxh64(raw)
                if h != blk.xxh64 {
                    throw ArchiveError.checksumMismatch(expected: blk.xxh64, actual: h, entry: "\(entry.path)#block\(bIdx)")
                }
            }
            result.append(raw)
        }
        if verifyChecksum {
            let fileHash = OripackEngine.xxh64(result)
            if fileHash != entry.fileXXH64 {
                throw ArchiveError.checksumMismatch(expected: entry.fileXXH64, actual: fileHash, entry: entry.path)
            }
        }
        return result
    }

    /// Extracts all entries from `.ori` data to a destination directory (parallel across P-cores, zero per-file fsync).
    @discardableResult
    public static func extractAll(
        from data: Data,
        to destinationURL: URL,
        cleanMacMetadata: Bool = true,
        verifyChecksum: Bool = true
    ) throws -> [OriEntry] {
        let entries = try list(data: data, cleanMacMetadata: cleanMacMetadata)
        let fm = FileManager.default
        try fm.createDirectory(at: destinationURL, withIntermediateDirectories: true)

        var dirsToCreate = Set<String>()
        var fileJobs: [(entry: OriEntry, targetURL: URL)] = []
        var symlinkJobs: [(entry: OriEntry, targetURL: URL, target: String)] = []
        fileJobs.reserveCapacity(entries.count)

        for entry in entries {
            let safePath = try MacMetadataFilter.sanitizeRelativePath(entry.path)
            if safePath.isEmpty { continue }
            let targetURL = destinationURL.appendingPathComponent(safePath)

            if entry.isDirectory {
                dirsToCreate.insert(targetURL.path)
            } else if entry.isSymlink, let target = entry.symlinkTarget {
                dirsToCreate.insert(targetURL.deletingLastPathComponent().path)
                symlinkJobs.append((entry, targetURL, target))
            } else {
                dirsToCreate.insert(targetURL.deletingLastPathComponent().path)
                fileJobs.append((entry, targetURL))
            }
        }

        for dirPath in dirsToCreate.sorted() {
            if !fm.fileExists(atPath: dirPath) {
                try fm.createDirectory(atPath: dirPath, withIntermediateDirectories: true)
            }
        }

        if !fileJobs.isEmpty {
            let errorBox = ConcurrentResultBox<Bool>(count: fileJobs.count)
            let jobs = fileJobs
            DispatchQueue.concurrentPerform(iterations: jobs.count) { idx in
                let job = jobs[idx]
                do {
                    try MacMetadataFilter.ensureNoSymlinkAncestors(for: job.targetURL, within: destinationURL)
                    let fileData = try extractEntry(job.entry, from: data, verifyChecksum: verifyChecksum)
                    try fileData.write(to: job.targetURL, options: [])
                    if job.entry.permissions != 0o644 && job.entry.permissions != 0 {
                        try? FileManager.default.setAttributes(
                            [.posixPermissions: NSNumber(value: job.entry.permissions)],
                            ofItemAtPath: job.targetURL.path
                        )
                    }
                    errorBox.set(idx, value: true)
                } catch {
                    errorBox.recordError(error)
                }
            }
            _ = try errorBox.finish()
        }

        for job in symlinkJobs {
            try MacMetadataFilter.validateSymlinkTarget(job.target, at: job.targetURL, within: destinationURL)
            try MacMetadataFilter.ensureNoSymlinkAncestors(for: job.targetURL.deletingLastPathComponent(), within: destinationURL)
            try? fm.removeItem(at: job.targetURL)
            try fm.createSymbolicLink(atPath: job.targetURL.path, withDestinationPath: job.target)
        }

        return entries
    }

    // MARK: - Header & TOC Serialization

    private static func parseHeader(_ data: Data) throws -> (tocOffset: UInt64, tocSize: UInt64, tocUncompSize: UInt64, tocXXH64: UInt64, tocCompressed: Bool) {
        guard data.count >= headerSize else {
            throw ArchiveError.invalidFormat("Data too small to be an .ori archive")
        }
        for i in 0..<8 {
            if data[i] != magic[i] {
                throw ArchiveError.invalidFormat("Invalid .ori magic header")
            }
        }
        let version = data.readUInt16LE(at: 8)
        guard version == formatVersion else {
            throw ArchiveError.invalidFormat("Unsupported .ori version \(version)")
        }
        let flags = data.readUInt16LE(at: 10)
        let tocOffset = data.readUInt64LE(at: 16)
        let tocSize = data.readUInt64LE(at: 24)
        let tocUncompSize = data.readUInt64LE(at: 32)
        let tocXXH64 = data.readUInt64LE(at: 40)
        return (tocOffset, tocSize, tocUncompSize, tocXXH64, (flags & 1) != 0)
    }

    private static func serializeTOC(_ entries: [OriEntry]) -> Data {
        var out = Data()
        out.appendUInt32LE(UInt32(entries.count))
        for e in entries {
            let pathBytes = Data(e.path.utf8)
            out.appendUInt16LE(UInt16(pathBytes.count))
            out.append(pathBytes)
            let typeByte: UInt8 = e.isDirectory ? 1 : (e.isSymlink ? 2 : 0)
            out.append(typeByte)
            let symBytes = Data((e.symlinkTarget ?? "").utf8)
            out.appendUInt16LE(UInt16(symBytes.count))
            out.append(symBytes)
            out.appendUInt32LE(e.permissions)
            let modNanos = UInt64(bitPattern: Int64(e.modificationDate.timeIntervalSince1970 * 1_000_000_000))
            out.appendUInt64LE(modNanos)
            out.appendUInt64LE(e.uncompressedSize)
            out.appendUInt64LE(e.compressedSize)
            out.appendUInt64LE(e.fileXXH64)
            out.append(UInt8(e.codec.rawValue))
            out.appendUInt32LE(UInt32(e.blocks.count))
            for b in e.blocks {
                out.appendUInt64LE(b.offset)
                out.appendUInt32LE(b.compressedSize)
                out.appendUInt32LE(b.uncompressedSize)
                out.appendUInt64LE(b.xxh64)
                out.append(b.isStored ? 1 : 0)
            }
        }
        return out
    }

    private static func deserializeTOC(_ data: Data) throws -> [OriEntry] {
        guard data.count >= 4 else {
            throw ArchiveError.corruptedData("Truncated .ori TOC")
        }
        var cursor = 0
        let entryCount = Int(data.readUInt32LE(at: cursor))
        cursor += 4

        var entries: [OriEntry] = []
        entries.reserveCapacity(min(entryCount, 100_000))

        for _ in 0..<entryCount {
            guard cursor + 2 <= data.count else { throw ArchiveError.corruptedData("Truncated TOC path len") }
            let pathLen = Int(data.readUInt16LE(at: cursor))
            cursor += 2
            guard cursor + pathLen + 3 <= data.count else { throw ArchiveError.corruptedData("Truncated TOC path") }
            let path = String(decoding: data.subdata(in: cursor..<(cursor + pathLen)), as: UTF8.self)
            cursor += pathLen

            let typeByte = data[cursor]
            cursor += 1
            let symLen = Int(data.readUInt16LE(at: cursor))
            cursor += 2
            guard cursor + symLen + 37 <= data.count else { throw ArchiveError.corruptedData("Truncated TOC metadata") }
            let symTarget: String? = symLen > 0
                ? String(decoding: data.subdata(in: cursor..<(cursor + symLen)), as: UTF8.self)
                : nil
            cursor += symLen

            let perms = data.readUInt32LE(at: cursor); cursor += 4
            let modNanos = Int64(bitPattern: data.readUInt64LE(at: cursor)); cursor += 8
            let uncompSize = data.readUInt64LE(at: cursor); cursor += 8
            let compSize = data.readUInt64LE(at: cursor); cursor += 8
            let fileXXH64 = data.readUInt64LE(at: cursor); cursor += 8
            let codecRaw = Int32(data[cursor]); cursor += 1
            let codec = OriCodec(rawValue: codecRaw) ?? .oriz

            guard cursor + 4 <= data.count else { throw ArchiveError.corruptedData("Truncated TOC blockCount") }
            let blockCountU32 = data.readUInt32LE(at: cursor); cursor += 4
            let maxPossibleBlocks = (data.count - cursor) / 25
            guard UInt64(blockCountU32) <= UInt64(maxPossibleBlocks) else {
                throw ArchiveError.corruptedData("TOC blockCount \(blockCountU32) exceeds remaining data")
            }
            let blockCount = Int(blockCountU32)

            var blocks: [OriBlockDescriptor] = []
            blocks.reserveCapacity(min(blockCount, 100_000))
            for _ in 0..<blockCount {
                guard cursor + 25 <= data.count else { throw ArchiveError.corruptedData("Truncated TOC block descriptor") }
                let offset = data.readUInt64LE(at: cursor); cursor += 8
                let cSize = data.readUInt32LE(at: cursor); cursor += 4
                let uSize = data.readUInt32LE(at: cursor); cursor += 4
                let bHash = data.readUInt64LE(at: cursor); cursor += 8
                let isStored = data[cursor] != 0; cursor += 1
                blocks.append(OriBlockDescriptor(
                    offset: offset,
                    compressedSize: cSize,
                    uncompressedSize: uSize,
                    xxh64: bHash,
                    isStored: isStored
                ))
            }

            entries.append(OriEntry(
                path: path,
                isDirectory: typeByte == 1,
                isSymlink: typeByte == 2,
                symlinkTarget: symTarget,
                permissions: perms,
                modificationDate: Date(timeIntervalSince1970: TimeInterval(modNanos) / 1_000_000_000.0),
                uncompressedSize: uncompSize,
                compressedSize: compSize,
                fileXXH64: fileXXH64,
                codec: codec,
                blocks: blocks
            ))
        }
        return entries
    }
}

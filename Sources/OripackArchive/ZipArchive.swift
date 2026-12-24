import Foundation
import OripackSwift

/// Compression method for ZIP entries.
public enum ZipCompressionMethod: UInt16, Sendable {
    case store = 0
    case deflate = 8
}

/// Metadata for a single entry in a ZIP archive (parsed from Central Directory without extracting payloads).
public struct ZipEntry: Sendable, Identifiable {
    public var id: String { path }
    public let path: String
    public let rawPathData: Data
    public let compressionMethod: UInt16
    public let crc32: UInt32
    public let compressedSize: UInt64
    public let uncompressedSize: UInt64
    public let localHeaderOffset: UInt64
    public let modificationDate: Date
    public let permissions: UInt32
    public let isDirectory: Bool
    public let isSymlink: Bool
    public let utf8Flag: Bool

    public var methodName: String {
        switch compressionMethod {
        case 0: return "Store"
        case 8: return "Deflate"
        default: return "Method(\(compressionMethod))"
        }
    }
}

/// Clean-room PKWARE APPNOTE ZIP reader and writer (Store + OriDeflate, ZIP64, UTF-8 Bit 11 + CJK fallback).
public enum ZipArchive {
    private static let localFileHeaderSig: UInt32 = 0x04034B50
    private static let centralDirHeaderSig: UInt32 = 0x02014B50
    private static let eocdSig: UInt32 = 0x06054B50
    private static let zip64EocdSig: UInt32 = 0x06064B50
    private static let zip64LocatorSig: UInt32 = 0x07064B50
    private static let zip64ExtraID: UInt16 = 0x0001
    private static let utf8BitFlag: UInt16 = 0x0800

    // MARK: - TOC Listing (Zero-Extract)

    /// Lists all entries in a ZIP archive from its Central Directory without decompressing file payloads.
    public static func list(
        data: Data,
        encoding: ZipFilenameEncoding = .auto,
        cleanMacMetadata: Bool = false
    ) throws -> [ZipEntry] {
        let (cdOffset, cdSize, entryCount) = try locateCentralDirectory(in: data)
        let (cdEnd64, overflow) = cdOffset.addingReportingOverflow(cdSize)
        guard !overflow, cdEnd64 <= UInt64(data.count), cdOffset <= UInt64(Int.max), cdEnd64 <= UInt64(Int.max) else {
            throw ArchiveError.corruptedData("ZIP Central Directory extends past end of file")
        }

        var entries: [ZipEntry] = []
        entries.reserveCapacity(Int(min(entryCount, 100_000)))
        var cursor = Int(cdOffset)
        let cdEnd = Int(cdEnd64)

        while cursor < cdEnd {
            guard cursor + 46 <= cdEnd else {
                throw ArchiveError.corruptedData("Truncated ZIP Central Directory header at \(cursor)")
            }
            let sig = data.readUInt32LE(at: cursor)
            guard sig == centralDirHeaderSig else {
                throw ArchiveError.invalidFormat("Invalid ZIP Central Directory signature at \(cursor)")
            }

            let versionMadeBy = data.readUInt16LE(at: cursor + 4)
            let flags = data.readUInt16LE(at: cursor + 8)
            let method = data.readUInt16LE(at: cursor + 10)
            let dosTime = data.readUInt16LE(at: cursor + 12)
            let dosDate = data.readUInt16LE(at: cursor + 14)
            let crc32 = data.readUInt32LE(at: cursor + 16)
            var compSize = UInt64(data.readUInt32LE(at: cursor + 20))
            var uncompSize = UInt64(data.readUInt32LE(at: cursor + 24))
            let nameLen = Int(data.readUInt16LE(at: cursor + 28))
            let extraLen = Int(data.readUInt16LE(at: cursor + 30))
            let commentLen = Int(data.readUInt16LE(at: cursor + 32))
            let externalAttrs = data.readUInt32LE(at: cursor + 38)
            var localOffset = UInt64(data.readUInt32LE(at: cursor + 42))

            let nameStart = cursor + 46
            let extraStart = nameStart + nameLen
            let commentStart = extraStart + extraLen
            let nextCursor = commentStart + commentLen
            guard nextCursor <= cdEnd else {
                throw ArchiveError.corruptedData("Truncated ZIP Central Directory variable fields at \(cursor)")
            }

            let nameData = data.subdata(in: nameStart..<extraStart)
            let extraData = data.subdata(in: extraStart..<commentStart)

            // Parse ZIP64 extra field if any 32-bit field is 0xFFFFFFFF
            if compSize == 0xFFFF_FFFF || uncompSize == 0xFFFF_FFFF || localOffset == 0xFFFF_FFFF {
                parseZip64Extra(
                    extraData,
                    uncompressedSize: &uncompSize,
                    compressedSize: &compSize,
                    localHeaderOffset: &localOffset
                )
            }

            let isUTF8 = (flags & utf8BitFlag) != 0
            let decodedPath = CJKFilenameDecoder.decode(nameData, utf8Flag: isUTF8, preference: encoding)
            let creatorOS = versionMadeBy >> 8
            let unixMode = (creatorOS == 3 || creatorOS == 19) ? (externalAttrs >> 16) : 0
            let isDir = decodedPath.hasSuffix("/") || ((unixMode & 0o170000) == 0o040000) || ((externalAttrs & 0x10) != 0 && uncompSize == 0 && decodedPath.hasSuffix("/"))
            let isSymlink = (unixMode & 0o170000) == 0o120000
            let perms = (unixMode & 0o7777) != 0 ? (unixMode & 0o7777) : (isDir ? 0o755 : 0o644)

            if !(cleanMacMetadata && MacMetadataFilter.isMacMetadata(path: decodedPath)) {
                entries.append(ZipEntry(
                    path: decodedPath,
                    rawPathData: nameData,
                    compressionMethod: method,
                    crc32: crc32,
                    compressedSize: compSize,
                    uncompressedSize: uncompSize,
                    localHeaderOffset: localOffset,
                    modificationDate: dateFromDOS(time: dosTime, date: dosDate),
                    permissions: perms,
                    isDirectory: isDir,
                    isSymlink: isSymlink,
                    utf8Flag: isUTF8
                ))
            }

            cursor = nextCursor
        }

        return entries
    }

    /// Lists entries from a ZIP file on disk without loading the entire archive into memory.
    public static func list(
        url: URL,
        encoding: ZipFilenameEncoding = .auto,
        cleanMacMetadata: Bool = false
    ) throws -> [ZipEntry] {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let fileSize = try handle.seekToEnd()
        // Read tail (up to 64KB + 22 bytes) to locate EOCD & CD
        let tailLen = min(fileSize, 65_557 + 128)
        try handle.seek(toOffset: fileSize - tailLen)
        let tailData = try handle.read(upToCount: Int(tailLen)) ?? Data()

        let (cdOffset, cdSize, _) = try locateCentralDirectory(in: tailData, virtualTotalSize: fileSize)
        guard cdOffset + cdSize <= fileSize else {
            throw ArchiveError.corruptedData("ZIP Central Directory extends past EOF")
        }
        try handle.seek(toOffset: cdOffset)
        let cdData = try handle.read(upToCount: Int(cdSize)) ?? Data()
        return try parseCentralDirectory(cdData, encoding: encoding, cleanMacMetadata: cleanMacMetadata)
    }

    // MARK: - Selective Single-File Extraction

    /// Extracts a single entry from in-memory ZIP data without decompressing other entries.
    public static func extractEntry(_ entry: ZipEntry, from data: Data, verifyCRC: Bool = true) throws -> Data {
        if entry.isDirectory { return Data() }
        let lfhOffset = Int(entry.localHeaderOffset)
        guard lfhOffset + 30 <= data.count else {
            throw ArchiveError.corruptedData("ZIP Local File Header out of bounds for '\(entry.path)'")
        }
        let sig = data.readUInt32LE(at: lfhOffset)
        guard sig == localFileHeaderSig else {
            throw ArchiveError.invalidFormat("Invalid Local File Header signature for '\(entry.path)'")
        }
        let nameLen = Int(data.readUInt16LE(at: lfhOffset + 26))
        let extraLen = Int(data.readUInt16LE(at: lfhOffset + 28))
        let payloadStart = lfhOffset + 30 + nameLen + extraLen
        let payloadEnd = payloadStart + Int(entry.compressedSize)
        guard payloadEnd <= data.count else {
            throw ArchiveError.corruptedData("Truncated payload for '\(entry.path)'")
        }
        let compressedPayload = data[payloadStart..<payloadEnd]
        return try decompressPayload(compressedPayload, entry: entry, verifyCRC: verifyCRC)
    }

    /// Extracts a single entry from a ZIP file on disk using random-access seeking.
    public static func extractEntry(_ entry: ZipEntry, fromURL url: URL, verifyCRC: Bool = true) throws -> Data {
        if entry.isDirectory { return Data() }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: entry.localHeaderOffset)
        guard let lfh = try handle.read(upToCount: 30), lfh.count == 30 else {
            throw ArchiveError.corruptedData("Truncated Local File Header for '\(entry.path)'")
        }
        let sig = lfh.readUInt32LE(at: 0)
        guard sig == localFileHeaderSig else {
            throw ArchiveError.invalidFormat("Invalid Local File Header signature for '\(entry.path)'")
        }
        let nameLen = UInt64(lfh.readUInt16LE(at: 26))
        let extraLen = UInt64(lfh.readUInt16LE(at: 28))
        try handle.seek(toOffset: entry.localHeaderOffset + 30 + nameLen + extraLen)
        let compressedPayload = try handle.read(upToCount: Int(entry.compressedSize)) ?? Data()
        guard compressedPayload.count == Int(entry.compressedSize) else {
            throw ArchiveError.corruptedData("Truncated payload for '\(entry.path)'")
        }
        return try decompressPayload(compressedPayload, entry: entry, verifyCRC: verifyCRC)
    }

    /// Extracts all entries from ZIP data to a destination directory (parallel across P-cores, zero per-file fsync).
    @discardableResult
    public static func extractAll(
        from data: Data,
        to destinationURL: URL,
        encoding: ZipFilenameEncoding = .auto,
        cleanMacMetadata: Bool = true,
        verifyCRC: Bool = true
    ) throws -> [ZipEntry] {
        let entries = try list(data: data, encoding: encoding, cleanMacMetadata: cleanMacMetadata)
        let fm = FileManager.default
        try fm.createDirectory(at: destinationURL, withIntermediateDirectories: true)

        // Pass 1: sanitize paths and collect deduplicated directories, regular files, and symlinks
        var dirsToCreate = Set<String>()
        var fileJobs: [(entry: ZipEntry, targetURL: URL)] = []
        var symlinkJobs: [(entry: ZipEntry, targetURL: URL)] = []
        fileJobs.reserveCapacity(entries.count)

        for entry in entries {
            let safePath = try MacMetadataFilter.sanitizeRelativePath(entry.path)
            if safePath.isEmpty { continue }
            let targetURL = destinationURL.appendingPathComponent(safePath)

            if entry.isDirectory {
                dirsToCreate.insert(targetURL.path)
            } else if entry.isSymlink {
                dirsToCreate.insert(targetURL.deletingLastPathComponent().path)
                symlinkJobs.append((entry, targetURL))
            } else {
                dirsToCreate.insert(targetURL.deletingLastPathComponent().path)
                fileJobs.append((entry, targetURL))
            }
        }

        // Create all unique directories once (sorted shallowest first)
        for dirPath in dirsToCreate.sorted() {
            if !fm.fileExists(atPath: dirPath) {
                try fm.createDirectory(atPath: dirPath, withIntermediateDirectories: true)
            }
        }

        // Pass 2: decompress and write regular files in parallel (direct non-atomic write, no per-file temp+fsync)
        if !fileJobs.isEmpty {
            let errorBox = ConcurrentResultBox<Bool>(count: fileJobs.count)
            let jobs = fileJobs
            DispatchQueue.concurrentPerform(iterations: jobs.count) { idx in
                let job = jobs[idx]
                do {
                    try MacMetadataFilter.ensureNoSymlinkAncestors(for: job.targetURL, within: destinationURL)
                    let fileData = try extractEntry(job.entry, from: data, verifyCRC: verifyCRC)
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

        // Pass 3: create symlinks sequentially with target escape validation
        for job in symlinkJobs {
            let linkData = try extractEntry(job.entry, from: data, verifyCRC: verifyCRC)
            if let target = String(data: linkData, encoding: .utf8) {
                try MacMetadataFilter.validateSymlinkTarget(target, at: job.targetURL, within: destinationURL)
                try MacMetadataFilter.ensureNoSymlinkAncestors(for: job.targetURL.deletingLastPathComponent(), within: destinationURL)
                try? fm.removeItem(at: job.targetURL)
                try fm.createSymbolicLink(atPath: job.targetURL.path, withDestinationPath: target)
            }
        }

        return entries
    }

    // MARK: - ZIP Writer (Store + OriDeflate + ZIP64 + UTF-8 Bit 11)

    /// Creates a ZIP archive in memory from the given input items.
    public static func create(
        items: [ArchiveInputItem],
        method: ZipCompressionMethod = .deflate,
        level: OriLevel = .balanced,
        cleanMacMetadata: Bool = true,
        forceZip64: Bool = false
    ) throws -> Data {
        let filteredItems = cleanMacMetadata
            ? items.filter { !MacMetadataFilter.isMacMetadata(path: $0.path) }
            : items

        // Compress entries in parallel when using deflate
        struct PreparedEntry {
            let item: ArchiveInputItem
            let pathData: Data
            let payload: Data
            let crc32: UInt32
            let method: UInt16
            let uncompressedSize: UInt64
            let compressedSize: UInt64
            let dosTime: UInt16
            let dosDate: UInt16
        }

        let preparedBox = ConcurrentResultBox<PreparedEntry>(count: filteredItems.count)

        DispatchQueue.concurrentPerform(iterations: filteredItems.count) { idx in
            let item = filteredItems[idx]
            do {
                var cleanPath = item.path.replacingOccurrences(of: "\\", with: "/")
                while cleanPath.hasPrefix("/") { cleanPath.removeFirst() }
                if item.isDirectory && !cleanPath.hasSuffix("/") {
                    cleanPath += "/"
                }
                let pathData = Data(cleanPath.utf8)
                let rawData: Data
                if item.isDirectory {
                    rawData = Data()
                } else if let sym = item.symlinkTarget {
                    rawData = Data(sym.utf8)
                } else {
                    rawData = item.data
                }

                let crc = OripackEngine.crc32(rawData)
                var actualMethod: UInt16 = ZipCompressionMethod.store.rawValue
                var payload = rawData

                if !item.isDirectory && item.symlinkTarget == nil && method == .deflate && !rawData.isEmpty {
                    if !IncompressibilityDetector.isLikelyIncompressible(path: cleanPath, data: rawData, level: level) {
                        let perEntryThreads = filteredItems.count <= 2 ? 0 : 1
                        let deflated = try OripackEngine.compress(rawData, codec: .deflate, level: level, threads: perEntryThreads).data
                        if deflated.count < rawData.count {
                            payload = deflated
                            actualMethod = ZipCompressionMethod.deflate.rawValue
                        }
                    }
                }

                let (dTime, dDate) = dosDateTime(from: item.modificationDate)
                let entry = PreparedEntry(
                    item: item,
                    pathData: pathData,
                    payload: payload,
                    crc32: crc,
                    method: actualMethod,
                    uncompressedSize: UInt64(rawData.count),
                    compressedSize: UInt64(payload.count),
                    dosTime: dTime,
                    dosDate: dDate
                )
                preparedBox.set(idx, value: entry)
            } catch {
                preparedBox.recordError(error)
            }
        }

        let entries = try preparedBox.finish()
        var output = Data()
        var centralDir = Data()
        var needsZip64Archive = forceZip64 || entries.count >= 0xFFFF

        for entry in entries {
            let localOffset = UInt64(output.count)
            let needsZip64Entry = forceZip64
                || entry.uncompressedSize >= 0xFFFF_FFFF
                || entry.compressedSize >= 0xFFFF_FFFF
                || localOffset >= 0xFFFF_FFFF
            if needsZip64Entry { needsZip64Archive = true }

            // Local File Header extra field (ZIP64 if needed)
            var localExtra = Data()
            if needsZip64Entry {
                localExtra.appendUInt16LE(zip64ExtraID)
                localExtra.appendUInt16LE(16)
                localExtra.appendUInt64LE(entry.uncompressedSize)
                localExtra.appendUInt64LE(entry.compressedSize)
            }

            let versionNeeded: UInt16 = needsZip64Entry ? 45 : (entry.method == 8 ? 20 : 10)
            let flags: UInt16 = utf8BitFlag

            // Write Local File Header
            output.appendUInt32LE(localFileHeaderSig)
            output.appendUInt16LE(versionNeeded)
            output.appendUInt16LE(flags)
            output.appendUInt16LE(entry.method)
            output.appendUInt16LE(entry.dosTime)
            output.appendUInt16LE(entry.dosDate)
            output.appendUInt32LE(entry.crc32)
            output.appendUInt32LE(needsZip64Entry ? 0xFFFF_FFFF : UInt32(entry.compressedSize))
            output.appendUInt32LE(needsZip64Entry ? 0xFFFF_FFFF : UInt32(entry.uncompressedSize))
            output.appendUInt16LE(UInt16(entry.pathData.count))
            output.appendUInt16LE(UInt16(localExtra.count))
            output.append(entry.pathData)
            output.append(localExtra)
            output.append(entry.payload)

            // Central Directory Extra Field (ZIP64 if needed)
            var cdExtra = Data()
            if needsZip64Entry {
                cdExtra.appendUInt16LE(zip64ExtraID)
                cdExtra.appendUInt16LE(24)
                cdExtra.appendUInt64LE(entry.uncompressedSize)
                cdExtra.appendUInt64LE(entry.compressedSize)
                cdExtra.appendUInt64LE(localOffset)
            }

            let unixFileType: UInt32
            if entry.item.isDirectory {
                unixFileType = 0o040000
            } else if entry.item.symlinkTarget != nil {
                unixFileType = 0o120000
            } else {
                unixFileType = 0o100000
            }
            let unixMode = unixFileType | (entry.item.permissions & 0o7777)
            let dosAttr: UInt32 = entry.item.isDirectory ? 0x10 : 0x20
            let externalAttrs = (unixMode << 16) | dosAttr

            // Write Central Directory Header
            centralDir.appendUInt32LE(centralDirHeaderSig)
            centralDir.appendUInt16LE(0x032D) // Unix, PKZIP 4.5
            centralDir.appendUInt16LE(versionNeeded)
            centralDir.appendUInt16LE(flags)
            centralDir.appendUInt16LE(entry.method)
            centralDir.appendUInt16LE(entry.dosTime)
            centralDir.appendUInt16LE(entry.dosDate)
            centralDir.appendUInt32LE(entry.crc32)
            centralDir.appendUInt32LE(needsZip64Entry ? 0xFFFF_FFFF : UInt32(entry.compressedSize))
            centralDir.appendUInt32LE(needsZip64Entry ? 0xFFFF_FFFF : UInt32(entry.uncompressedSize))
            centralDir.appendUInt16LE(UInt16(entry.pathData.count))
            centralDir.appendUInt16LE(UInt16(cdExtra.count))
            centralDir.appendUInt16LE(0) // comment len
            centralDir.appendUInt16LE(0) // disk number start
            centralDir.appendUInt16LE(0) // internal attrs
            centralDir.appendUInt32LE(externalAttrs)
            centralDir.appendUInt32LE(needsZip64Entry ? 0xFFFF_FFFF : UInt32(localOffset))
            centralDir.append(entry.pathData)
            centralDir.append(cdExtra)
        }

        let cdOffset = UInt64(output.count)
        let cdSize = UInt64(centralDir.count)
        output.append(centralDir)

        if cdOffset >= 0xFFFF_FFFF || cdSize >= 0xFFFF_FFFF {
            needsZip64Archive = true
        }

        if needsZip64Archive {
            let zip64EocdOffset = UInt64(output.count)
            // ZIP64 End of Central Directory Record (56 bytes)
            output.appendUInt32LE(zip64EocdSig)
            output.appendUInt64LE(44) // size of remaining record
            output.appendUInt16LE(0x032D)
            output.appendUInt16LE(45)
            output.appendUInt32LE(0) // disk number
            output.appendUInt32LE(0) // CD start disk
            output.appendUInt64LE(UInt64(entries.count))
            output.appendUInt64LE(UInt64(entries.count))
            output.appendUInt64LE(cdSize)
            output.appendUInt64LE(cdOffset)

            // ZIP64 End of Central Directory Locator (20 bytes)
            output.appendUInt32LE(zip64LocatorSig)
            output.appendUInt32LE(0)
            output.appendUInt64LE(zip64EocdOffset)
            output.appendUInt32LE(1)
        }

        // Standard End of Central Directory (22 bytes)
        output.appendUInt32LE(eocdSig)
        output.appendUInt16LE(0) // disk number
        output.appendUInt16LE(0) // CD start disk
        let count16 = entries.count >= 0xFFFF || needsZip64Archive ? UInt16(0xFFFF) : UInt16(entries.count)
        output.appendUInt16LE(count16)
        output.appendUInt16LE(count16)
        output.appendUInt32LE(cdSize >= 0xFFFF_FFFF || needsZip64Archive ? 0xFFFF_FFFF : UInt32(cdSize))
        output.appendUInt32LE(cdOffset >= 0xFFFF_FFFF || needsZip64Archive ? 0xFFFF_FFFF : UInt32(cdOffset))
        output.appendUInt16LE(0) // comment len

        return output
    }

    // MARK: - Private Helpers

    private static func decompressPayload(_ compressed: Data, entry: ZipEntry, verifyCRC: Bool) throws -> Data {
        let output: Data
        switch entry.compressionMethod {
        case ZipCompressionMethod.store.rawValue:
            output = compressed
        case ZipCompressionMethod.deflate.rawValue:
            output = try OripackEngine.decompress(
                compressed,
                codec: .deflate,
                expectedSize: Int(entry.uncompressedSize)
            ).data
        default:
            throw ArchiveError.unsupportedMethod(entry.compressionMethod, entry: entry.path)
        }

        if UInt64(output.count) != entry.uncompressedSize {
            throw ArchiveError.corruptedData("Uncompressed size mismatch for '\(entry.path)': expected \(entry.uncompressedSize), got \(output.count)")
        }

        if verifyCRC {
            let actualCRC = OripackEngine.crc32(output)
            if actualCRC != entry.crc32 {
                throw ArchiveError.checksumMismatch(expected: UInt64(entry.crc32), actual: UInt64(actualCRC), entry: entry.path)
            }
        }
        return output
    }

    private static func locateCentralDirectory(in data: Data, virtualTotalSize: UInt64? = nil) throws -> (offset: UInt64, size: UInt64, entries: UInt64) {
        guard data.count >= 22 else {
            throw ArchiveError.invalidFormat("Data too small to be a ZIP archive")
        }
        let minOffset = max(0, data.count - 65_557)
        var eocdPos: Int?
        for i in stride(from: data.count - 22, through: minOffset, by: -1) {
            if data.readUInt32LE(at: i) == eocdSig {
                let commentLen = Int(data.readUInt16LE(at: i + 20))
                if i + 22 + commentLen == data.count {
                    eocdPos = i
                    break
                }
            }
        }
        guard let eocd = eocdPos else {
            throw ArchiveError.invalidFormat("ZIP End of Central Directory not found")
        }

        let entries16 = UInt64(data.readUInt16LE(at: eocd + 10))
        let cdSize32 = UInt64(data.readUInt32LE(at: eocd + 12))
        let cdOffset32 = UInt64(data.readUInt32LE(at: eocd + 16))

        // Check for ZIP64 Locator right before EOCD
        if (entries16 == 0xFFFF || cdSize32 == 0xFFFF_FFFF || cdOffset32 == 0xFFFF_FFFF),
           eocd >= 20,
           data.readUInt32LE(at: eocd - 20) == zip64LocatorSig {
            let zip64EocdAbsOffset = data.readUInt64LE(at: eocd - 12)
            let totalSize = virtualTotalSize ?? UInt64(data.count)
            let tailStart = totalSize - UInt64(data.count)
            if zip64EocdAbsOffset >= tailStart {
                let relPos = Int(zip64EocdAbsOffset - tailStart)
                if relPos + 56 <= data.count && data.readUInt32LE(at: relPos) == zip64EocdSig {
                    let entries64 = data.readUInt64LE(at: relPos + 32)
                    let cdSize64 = data.readUInt64LE(at: relPos + 40)
                    let cdOffset64 = data.readUInt64LE(at: relPos + 48)
                    return (cdOffset64, cdSize64, entries64)
                }
            }
        }

        return (cdOffset32, cdSize32, entries16)
    }

    private static func parseCentralDirectory(
        _ cdData: Data,
        encoding: ZipFilenameEncoding,
        cleanMacMetadata: Bool
    ) throws -> [ZipEntry] {
        var entries: [ZipEntry] = []
        var cursor = 0
        let cdEnd = cdData.count

        while cursor < cdEnd {
            guard cursor + 46 <= cdEnd else {
                throw ArchiveError.corruptedData("Truncated ZIP Central Directory header")
            }
            guard cdData.readUInt32LE(at: cursor) == centralDirHeaderSig else {
                throw ArchiveError.invalidFormat("Invalid ZIP Central Directory signature")
            }

            let versionMadeBy = cdData.readUInt16LE(at: cursor + 4)
            let flags = cdData.readUInt16LE(at: cursor + 8)
            let method = cdData.readUInt16LE(at: cursor + 10)
            let dosTime = cdData.readUInt16LE(at: cursor + 12)
            let dosDate = cdData.readUInt16LE(at: cursor + 14)
            let crc32 = cdData.readUInt32LE(at: cursor + 16)
            var compSize = UInt64(cdData.readUInt32LE(at: cursor + 20))
            var uncompSize = UInt64(cdData.readUInt32LE(at: cursor + 24))
            let nameLen = Int(cdData.readUInt16LE(at: cursor + 28))
            let extraLen = Int(cdData.readUInt16LE(at: cursor + 30))
            let commentLen = Int(cdData.readUInt16LE(at: cursor + 32))
            let externalAttrs = cdData.readUInt32LE(at: cursor + 38)
            var localOffset = UInt64(cdData.readUInt32LE(at: cursor + 42))

            let nameStart = cursor + 46
            let extraStart = nameStart + nameLen
            let commentStart = extraStart + extraLen
            let nextCursor = commentStart + commentLen
            guard nextCursor <= cdEnd else {
                throw ArchiveError.corruptedData("Truncated ZIP Central Directory variable fields")
            }

            let nameData = cdData.subdata(in: nameStart..<extraStart)
            let extraData = cdData.subdata(in: extraStart..<commentStart)
            if compSize == 0xFFFF_FFFF || uncompSize == 0xFFFF_FFFF || localOffset == 0xFFFF_FFFF {
                parseZip64Extra(extraData, uncompressedSize: &uncompSize, compressedSize: &compSize, localHeaderOffset: &localOffset)
            }

            let isUTF8 = (flags & utf8BitFlag) != 0
            let decodedPath = CJKFilenameDecoder.decode(nameData, utf8Flag: isUTF8, preference: encoding)
            let creatorOS = versionMadeBy >> 8
            let unixMode = (creatorOS == 3 || creatorOS == 19) ? (externalAttrs >> 16) : 0
            let isDir = decodedPath.hasSuffix("/") || ((unixMode & 0o170000) == 0o040000)
            let isSymlink = (unixMode & 0o170000) == 0o120000
            let perms = (unixMode & 0o7777) != 0 ? (unixMode & 0o7777) : (isDir ? 0o755 : 0o644)

            if !(cleanMacMetadata && MacMetadataFilter.isMacMetadata(path: decodedPath)) {
                entries.append(ZipEntry(
                    path: decodedPath,
                    rawPathData: nameData,
                    compressionMethod: method,
                    crc32: crc32,
                    compressedSize: compSize,
                    uncompressedSize: uncompSize,
                    localHeaderOffset: localOffset,
                    modificationDate: dateFromDOS(time: dosTime, date: dosDate),
                    permissions: perms,
                    isDirectory: isDir,
                    isSymlink: isSymlink,
                    utf8Flag: isUTF8
                ))
            }
            cursor = nextCursor
        }
        return entries
    }

    private static func parseZip64Extra(
        _ extra: Data,
        uncompressedSize: inout UInt64,
        compressedSize: inout UInt64,
        localHeaderOffset: inout UInt64
    ) {
        var pos = 0
        while pos + 4 <= extra.count {
            let headerID = extra.readUInt16LE(at: pos)
            let dataSize = Int(extra.readUInt16LE(at: pos + 2))
            let fieldStart = pos + 4
            let fieldEnd = fieldStart + dataSize
            guard fieldEnd <= extra.count else { break }
            if headerID == zip64ExtraID {
                var p = fieldStart
                if uncompressedSize == 0xFFFF_FFFF && p + 8 <= fieldEnd {
                    uncompressedSize = extra.readUInt64LE(at: p)
                    p += 8
                }
                if compressedSize == 0xFFFF_FFFF && p + 8 <= fieldEnd {
                    compressedSize = extra.readUInt64LE(at: p)
                    p += 8
                }
                if localHeaderOffset == 0xFFFF_FFFF && p + 8 <= fieldEnd {
                    localHeaderOffset = extra.readUInt64LE(at: p)
                }
                return
            }
            pos = fieldEnd
        }
    }

    private static func dosDateTime(from date: Date) -> (UInt16, UInt16) {
        let cal = Calendar(identifier: .gregorian)
        let comps = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = max(1980, min(2107, comps.year ?? 2026)) - 1980
        let month = max(1, min(12, comps.month ?? 1))
        let day = max(1, min(31, comps.day ?? 1))
        let hour = max(0, min(23, comps.hour ?? 0))
        let minute = max(0, min(59, comps.minute ?? 0))
        let second = max(0, min(59, comps.second ?? 0)) / 2
        let dTime = UInt16((hour << 11) | (minute << 5) | second)
        let dDate = UInt16((year << 9) | (month << 5) | day)
        return (dTime, dDate)
    }

    private static func dateFromDOS(time: UInt16, date: UInt16) -> Date {
        let year = Int((date >> 9) & 0x7F) + 1980
        let month = Int((date >> 5) & 0x0F)
        let day = Int(date & 0x1F)
        let hour = Int((time >> 11) & 0x1F)
        let minute = Int((time >> 5) & 0x3F)
        let second = Int(time & 0x1F) * 2
        var comps = DateComponents()
        comps.year = year
        comps.month = max(1, month)
        comps.day = max(1, day)
        comps.hour = hour
        comps.minute = minute
        comps.second = second
        return Calendar(identifier: .gregorian).date(from: comps) ?? Date(timeIntervalSince1970: 0)
    }
}

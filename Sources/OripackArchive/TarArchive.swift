import Foundation
import OripackSwift

/// Stream compression wrapper for TAR archives.
public enum TarCompression: String, CaseIterable, Sendable {
    case none
    case gzip
    case lz4
    case oriz
    case oribwt

    public var fileExtension: String {
        switch self {
        case .none: return "tar"
        case .gzip: return "tar.gz"
        case .lz4: return "tar.lz4"
        case .oriz: return "tar.oriz"
        case .oribwt: return "tar.oribwt"
        }
    }
}

/// Entry metadata and payload within a TAR archive.
public struct TarEntry: Sendable, Identifiable {
    public var id: String { path }
    public let path: String
    public let size: UInt64
    public let permissions: UInt32
    public let modificationDate: Date
    public let isDirectory: Bool
    public let isSymlink: Bool
    public let symlinkTarget: String?
    public let dataOffset: Int
    public let data: Data?
}

/// Clean-room POSIX ustar + PAX UTF-8 TAR reader and writer, composable with GZIP, LZ4, OriZ, and OriBWT.
public enum TarArchive {
    private static let blockSize = 512

    // MARK: - Create

    /// Packs items into a TAR archive, optionally compressed with GZIP, LZ4, OriZ, or OriBWT.
    public static func create(
        items: [ArchiveInputItem],
        compression: TarCompression = .none,
        level: OriLevel = .balanced,
        cleanMacMetadata: Bool = true
    ) throws -> Data {
        let filtered = cleanMacMetadata
            ? items.filter { !MacMetadataFilter.isMacMetadata(path: $0.path) }
            : items

        var tarData = Data()
        for item in filtered {
            var cleanPath = item.path.replacingOccurrences(of: "\\", with: "/")
            while cleanPath.hasPrefix("/") { cleanPath.removeFirst() }
            if item.isDirectory && !cleanPath.hasSuffix("/") {
                cleanPath += "/"
            }
            if cleanPath.isEmpty { continue }

            let payload = (item.isDirectory || item.symlinkTarget != nil) ? Data() : item.data
            let size = UInt64(payload.count)
            let (ustarName, ustarPrefix) = splitUstarPath(cleanPath)

            // Check if we need a PAX 'x' extended header (non-ASCII UTF-8, long path, long linkpath, or size >= 8GB)
            var paxRecords: [(String, String)] = []
            let pathBytes = Array(cleanPath.utf8)
            let isASCII = pathBytes.allSatisfy { $0 < 0x80 }
            if !isASCII || ustarName == nil {
                paxRecords.append(("path", cleanPath))
            }
            if let sym = item.symlinkTarget {
                let symBytes = Array(sym.utf8)
                if !symBytes.allSatisfy({ $0 < 0x80 }) || symBytes.count > 100 {
                    paxRecords.append(("linkpath", sym))
                }
            }
            if size >= 0o77777777777 {
                paxRecords.append(("size", String(size)))
            }

            if !paxRecords.isEmpty {
                let paxPayload = encodePAXRecords(paxRecords)
                let paxHeader = buildUstarHeader(
                    name: "PaxHeader/\(URL(fileURLWithPath: cleanPath).lastPathComponent)",
                    prefix: "",
                    mode: 0o644,
                    size: UInt64(paxPayload.count),
                    mtime: item.modificationDate,
                    typeflag: Character("x").asciiValue!,
                    linkname: ""
                )
                tarData.append(paxHeader)
                tarData.append(paxPayload)
                let pad = (blockSize - (paxPayload.count % blockSize)) % blockSize
                if pad > 0 { tarData.append(Data(count: pad)) }
            }

            let typeflag: UInt8
            if item.isDirectory {
                typeflag = Character("5").asciiValue!
            } else if item.symlinkTarget != nil {
                typeflag = Character("2").asciiValue!
            } else {
                typeflag = Character("0").asciiValue!
            }

            let safeName = ustarName ?? String(cleanPath.prefix(100))
            let safePrefix = ustarPrefix ?? ""
            let safeLink = String((item.symlinkTarget ?? "").prefix(100))
            let header = buildUstarHeader(
                name: safeName,
                prefix: safePrefix,
                mode: item.permissions,
                size: size,
                mtime: item.modificationDate,
                typeflag: typeflag,
                linkname: safeLink
            )
            tarData.append(header)
            if !payload.isEmpty {
                tarData.append(payload)
                let pad = (blockSize - (payload.count % blockSize)) % blockSize
                if pad > 0 { tarData.append(Data(count: pad)) }
            }
        }

        // End-of-archive: two 512-byte zero blocks
        tarData.append(Data(count: blockSize * 2))

        return try compressStream(tarData, compression: compression, level: level)
    }

    // MARK: - List & Extract

    /// Lists entries in a TAR archive (decompressing the outer stream if needed).
    public static func list(
        data: Data,
        compression: TarCompression = .none,
        cleanMacMetadata: Bool = false
    ) throws -> [TarEntry] {
        let rawTar = try decompressStream(data, compression: compression)
        return try parseTar(rawTar, includePayload: false, cleanMacMetadata: cleanMacMetadata)
    }

    /// Extracts all entries in a TAR archive into memory.
    public static func readAll(
        data: Data,
        compression: TarCompression = .none,
        cleanMacMetadata: Bool = true
    ) throws -> [TarEntry] {
        let rawTar = try decompressStream(data, compression: compression)
        return try parseTar(rawTar, includePayload: true, cleanMacMetadata: cleanMacMetadata)
    }

    /// Extracts a single entry by path from a TAR archive.
    public static func extractEntry(
        path: String,
        from data: Data,
        compression: TarCompression = .none
    ) throws -> Data {
        let entries = try readAll(data: data, compression: compression, cleanMacMetadata: false)
        let normalizedTarget = path.hasPrefix("./") ? String(path.dropFirst(2)) : path
        for entry in entries {
            let normEntry = entry.path.hasPrefix("./") ? String(entry.path.dropFirst(2)) : entry.path
            if normEntry == normalizedTarget {
                return entry.data ?? Data()
            }
        }
        throw ArchiveError.entryNotFound(path)
    }

    /// Extracts all entries from a TAR archive to a destination directory on disk (parallel non-atomic file writes).
    @discardableResult
    public static func extractAll(
        from data: Data,
        to destinationURL: URL,
        compression: TarCompression = .none,
        cleanMacMetadata: Bool = true
    ) throws -> [TarEntry] {
        let entries = try readAll(data: data, compression: compression, cleanMacMetadata: cleanMacMetadata)
        let fm = FileManager.default
        try fm.createDirectory(at: destinationURL, withIntermediateDirectories: true)

        var dirsToCreate = Set<String>()
        var fileJobs: [(entry: TarEntry, targetURL: URL)] = []
        var symlinkJobs: [(targetURL: URL, target: String)] = []
        fileJobs.reserveCapacity(entries.count)

        for entry in entries {
            let safePath = try MacMetadataFilter.sanitizeRelativePath(entry.path)
            if safePath.isEmpty { continue }
            let targetURL = destinationURL.appendingPathComponent(safePath)

            if entry.isDirectory {
                dirsToCreate.insert(targetURL.path)
            } else if entry.isSymlink, let target = entry.symlinkTarget {
                dirsToCreate.insert(targetURL.deletingLastPathComponent().path)
                symlinkJobs.append((targetURL, target))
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
                    try (job.entry.data ?? Data()).write(to: job.targetURL, options: [])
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

    // MARK: - Stream Composition

    private static func compressStream(_ data: Data, compression: TarCompression, level: OriLevel) throws -> Data {
        switch compression {
        case .none: return data
        case .gzip: return try OripackEngine.compress(data, codec: .gzip, level: level).data
        case .lz4: return try OripackEngine.compress(data, codec: .lz4, level: level).data
        case .oriz: return try OripackEngine.compress(data, codec: .oriz, level: level).data
        case .oribwt: return try OripackEngine.compress(data, codec: .oribwt, level: level).data
        }
    }

    private static func decompressStream(_ data: Data, compression: TarCompression) throws -> Data {
        switch compression {
        case .none: return data
        case .gzip: return try OripackEngine.decompress(data, codec: .gzip).data
        case .lz4: return try OripackEngine.decompress(data, codec: .lz4).data
        case .oriz: return try OripackEngine.decompress(data, codec: .oriz).data
        case .oribwt: return try OripackEngine.decompress(data, codec: .oribwt).data
        }
    }

    // MARK: - TAR Parser

    private static func parseTar(_ rawTar: Data, includePayload: Bool, cleanMacMetadata: Bool) throws -> [TarEntry] {
        var entries: [TarEntry] = []
        var offset = 0
        var paxNext: [String: String] = [:]
        var paxGlobal: [String: String] = [:]
        var gnuLongName: String?
        var gnuLongLink: String?

        while offset + blockSize <= rawTar.count {
            let header = rawTar.subdata(in: offset..<(offset + blockSize))
            if header.allSatisfy({ $0 == 0 }) {
                break // End-of-archive zero block
            }

            try verifyHeaderChecksum(header)

            let rawName = readNullTerminatedUTF8(header, start: 0, length: 100)
            let rawPrefix = readNullTerminatedUTF8(header, start: 345, length: 155)
            let mode = parseOctal(header, start: 100, length: 8)
            var size = parseTarSize(header, start: 124, length: 12)
            let mtimeSec = parseOctal(header, start: 136, length: 12)
            let typeflag = header[156]
            let rawLink = readNullTerminatedUTF8(header, start: 157, length: 100)

            let payloadOffset = offset + blockSize
            let remainingBytes = UInt64(rawTar.count - payloadOffset)
            guard size <= remainingBytes else {
                throw ArchiveError.corruptedData("TAR entry payload truncated at offset \(offset)")
            }
            let (roundedSize, sizeOverflow) = size.addingReportingOverflow(UInt64(blockSize - 1))
            guard !sizeOverflow else {
                throw ArchiveError.corruptedData("TAR entry size overflow at offset \(offset)")
            }
            let paddedSize = Int((roundedSize / UInt64(blockSize)) * UInt64(blockSize))

            let typeChar = Character(UnicodeScalar(typeflag))
            if typeChar == "x" {
                let paxData = rawTar.subdata(in: payloadOffset..<(payloadOffset + Int(size)))
                paxNext = parsePAXRecords(paxData)
                offset = payloadOffset + min(paddedSize, rawTar.count - payloadOffset)
                continue
            } else if typeChar == "g" {
                let paxData = rawTar.subdata(in: payloadOffset..<(payloadOffset + Int(size)))
                for (k, v) in parsePAXRecords(paxData) { paxGlobal[k] = v }
                offset = payloadOffset + min(paddedSize, rawTar.count - payloadOffset)
                continue
            } else if typeChar == "L" {
                let nameData = rawTar.subdata(in: payloadOffset..<(payloadOffset + Int(size)))
                gnuLongName = String(data: nameData, encoding: .utf8)?.trimmingCharacters(in: CharacterSet(charactersIn: "\0"))
                offset = payloadOffset + min(paddedSize, rawTar.count - payloadOffset)
                continue
            } else if typeChar == "K" {
                let linkData = rawTar.subdata(in: payloadOffset..<(payloadOffset + Int(size)))
                gnuLongLink = String(data: linkData, encoding: .utf8)?.trimmingCharacters(in: CharacterSet(charactersIn: "\0"))
                offset = payloadOffset + min(paddedSize, rawTar.count - payloadOffset)
                continue
            }

            // Merge PAX overrides
            let effectivePAX = paxGlobal.merging(paxNext) { _, new in new }
            paxNext.removeAll(keepingCapacity: true)

            var fullName = rawPrefix.isEmpty ? rawName : "\(rawPrefix)/\(rawName)"
            if let gn = gnuLongName {
                fullName = gn
                gnuLongName = nil
            }
            if let paxPath = effectivePAX["path"] {
                fullName = paxPath
            }

            var linkTarget: String? = rawLink.isEmpty ? nil : rawLink
            if let gl = gnuLongLink {
                linkTarget = gl
                gnuLongLink = nil
            }
            if let paxLink = effectivePAX["linkpath"] {
                linkTarget = paxLink
            }

            if let paxSizeStr = effectivePAX["size"], let paxSize = UInt64(paxSizeStr) {
                size = paxSize
            }

            let isDir = (typeChar == "5") || fullName.hasSuffix("/")
            let isSym = (typeChar == "2")
            let perms = UInt32(mode & 0o7777)

            if !(cleanMacMetadata && MacMetadataFilter.isMacMetadata(path: fullName)) {
                let payloadData: Data? = includePayload
                    ? rawTar.subdata(in: payloadOffset..<(payloadOffset + Int(size)))
                    : nil
                entries.append(TarEntry(
                    path: fullName,
                    size: size,
                    permissions: perms == 0 ? (isDir ? 0o755 : 0o644) : perms,
                    modificationDate: Date(timeIntervalSince1970: TimeInterval(mtimeSec)),
                    isDirectory: isDir,
                    isSymlink: isSym,
                    symlinkTarget: isSym ? linkTarget : nil,
                    dataOffset: payloadOffset,
                    data: payloadData
                ))
            }

            offset = payloadOffset + paddedSize
        }

        return entries
    }

    // MARK: - Header & PAX Encoding Helpers

    private static func buildUstarHeader(
        name: String,
        prefix: String,
        mode: UInt32,
        size: UInt64,
        mtime: Date,
        typeflag: UInt8,
        linkname: String
    ) -> Data {
        var h = Data(count: blockSize)
        writeASCII(name, into: &h, offset: 0, length: 100)
        writeOctal(UInt64(mode & 0o7777), into: &h, offset: 100, length: 8)
        writeOctal(0, into: &h, offset: 108, length: 8) // uid
        writeOctal(0, into: &h, offset: 116, length: 8) // gid
        let ustarSize = size <= 0o77777777777 ? size : 0
        writeOctal(ustarSize, into: &h, offset: 124, length: 12)
        let sec = UInt64(max(0, Int64(mtime.timeIntervalSince1970)))
        writeOctal(sec, into: &h, offset: 136, length: 12)

        // Checksum placeholder: 8 spaces
        for i in 148..<156 { h[i] = 0x20 }
        h[156] = typeflag
        writeASCII(linkname, into: &h, offset: 157, length: 100)
        writeASCII("ustar", into: &h, offset: 257, length: 6)
        h[263] = 0x30 // "0"
        h[264] = 0x30 // "0"
        writeASCII("oripack", into: &h, offset: 265, length: 32)
        writeASCII("staff", into: &h, offset: 297, length: 32)
        writeOctal(0, into: &h, offset: 329, length: 8)
        writeOctal(0, into: &h, offset: 337, length: 8)
        writeASCII(prefix, into: &h, offset: 345, length: 155)

        var sum: UInt32 = 0
        for b in h { sum += UInt32(b) }
        let chkStr = String(format: "%06o\0 ", sum)
        writeASCII(chkStr, into: &h, offset: 148, length: 8)
        return h
    }

    private static func splitUstarPath(_ path: String) -> (name: String?, prefix: String?) {
        let bytes = Array(path.utf8)
        if bytes.count <= 100 {
            return (path, "")
        }
        // Try splitting at a '/' such that prefix <= 155 and name <= 100
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        for splitIdx in 1..<parts.count {
            let prefix = parts[0..<splitIdx].joined(separator: "/")
            let name = parts[splitIdx...].joined(separator: "/")
            if prefix.utf8.count <= 155 && name.utf8.count <= 100 && !name.isEmpty {
                return (name, prefix)
            }
        }
        return (nil, nil)
    }

    private static func encodePAXRecords(_ records: [(String, String)]) -> Data {
        var out = Data()
        for (key, value) in records {
            let body = " \(key)=\(value)\n"
            let bodyLen = body.utf8.count
            var totalLen = bodyLen + 1
            while true {
                let digits = String(totalLen).utf8.count
                if digits + bodyLen == totalLen {
                    break
                }
                totalLen = digits + bodyLen
            }
            let record = "\(totalLen)\(body)"
            out.append(contentsOf: record.utf8)
        }
        return out
    }

    private static func parsePAXRecords(_ data: Data) -> [String: String] {
        var result: [String: String] = [:]
        var pos = 0
        while pos < data.count {
            guard let spaceIdx = data[pos...].firstIndex(of: 0x20) else { break }
            guard let lenStr = String(data: data[pos..<spaceIdx], encoding: .ascii),
                  let recordLen = Int(lenStr),
                  recordLen > 0,
                  pos + recordLen <= data.count else {
                break
            }
            let lineData = data[(spaceIdx + 1)..<(pos + recordLen)]
            if let line = String(data: lineData, encoding: .utf8) {
                let trimmed = line.hasSuffix("\n") ? String(line.dropLast()) : line
                if let eqIdx = trimmed.firstIndex(of: "=") {
                    let key = String(trimmed[..<eqIdx])
                    let val = String(trimmed[trimmed.index(after: eqIdx)...])
                    result[key] = val
                }
            }
            pos += recordLen
        }
        return result
    }

    private static func verifyHeaderChecksum(_ header: Data) throws {
        let expected = parseOctal(header, start: 148, length: 8)
        var unsignedSum: UInt64 = 0
        for i in 0..<blockSize {
            if i >= 148 && i < 156 {
                unsignedSum += 0x20
            } else {
                unsignedSum += UInt64(header[i])
            }
        }
        if unsignedSum != expected {
            throw ArchiveError.corruptedData("Invalid TAR header checksum (expected \(expected), got \(unsignedSum))")
        }
    }

    private static func writeASCII(_ str: String, into data: inout Data, offset: Int, length: Int) {
        let bytes = Array(str.utf8)
        let count = min(bytes.count, length)
        for i in 0..<count {
            data[offset + i] = bytes[i]
        }
    }

    private static func writeOctal(_ value: UInt64, into data: inout Data, offset: Int, length: Int) {
        let digits = length - 1
        var v = value
        for i in stride(from: digits - 1, through: 0, by: -1) {
            data[offset + i] = UInt8(0x30 + (v & 7))
            v >>= 3
        }
        data[offset + digits] = 0
    }

    private static func readNullTerminatedUTF8(_ data: Data, start: Int, length: Int) -> String {
        let slice = data.subdata(in: start..<(start + length))
        if let zeroIdx = slice.firstIndex(of: 0) {
            return String(decoding: slice[..<zeroIdx], as: UTF8.self)
        }
        return String(decoding: slice, as: UTF8.self)
    }

    private static func parseOctal(_ data: Data, start: Int, length: Int) -> UInt64 {
        let slice = data.subdata(in: start..<(start + length))
        let str = String(decoding: slice, as: UTF8.self)
            .trimmingCharacters(in: CharacterSet(charactersIn: " \0"))
        return UInt64(str, radix: 8) ?? 0
    }

    private static func parseTarSize(_ data: Data, start: Int, length: Int) -> UInt64 {
        if (data[start] & 0x80) != 0 {
            // GNU/POSIX base-256 big-endian
            var val: UInt64 = UInt64(data[start] & 0x7F)
            for i in 1..<length {
                val = (val << 8) | UInt64(data[start + i])
            }
            return val
        }
        return parseOctal(data, start: start, length: length)
    }
}

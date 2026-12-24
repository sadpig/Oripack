import Foundation
import CoreFoundation
import OripackSwift

/// Errors thrown by OripackArchive container operations.
public enum ArchiveError: Error, LocalizedError, Sendable {
    case invalidFormat(String)
    case corruptedData(String)
    case checksumMismatch(expected: UInt64, actual: UInt64, entry: String)
    case unsupportedMethod(UInt16, entry: String)
    case entryNotFound(String)
    case unsafePath(String)
    case ioError(String)
    case codecError(String)

    public var errorDescription: String? {
        switch self {
        case .invalidFormat(let msg): return "Invalid archive format: \(msg)"
        case .corruptedData(let msg): return "Corrupted archive data: \(msg)"
        case .checksumMismatch(let exp, let act, let entry):
            return "Checksum mismatch for '\(entry)': expected 0x\(String(exp, radix: 16)), got 0x\(String(act, radix: 16))"
        case .unsupportedMethod(let method, let entry):
            return "Unsupported compression method \(method) for '\(entry)'"
        case .entryNotFound(let path): return "Archive entry not found: '\(path)'"
        case .unsafePath(let path): return "Unsafe path rejected (path traversal): '\(path)'"
        case .ioError(let msg): return "I/O error: \(msg)"
        case .codecError(let msg): return "Codec error: \(msg)"
        }
    }
}

/// Filename encoding strategy for legacy ZIP archives without UTF-8 Bit 11.
public enum ZipFilenameEncoding: String, CaseIterable, Sendable {
    case auto
    case utf8
    case gbk
    case shiftJIS
    case big5
    case eucKR
}

/// Helper for decoding legacy ZIP filenames (UTF-8 Bit 11 + CJK fallback via CoreFoundation).
public enum CJKFilenameDecoder {
    public static func decode(_ data: Data, utf8Flag: Bool, preference: ZipFilenameEncoding = .auto) -> String {
        if utf8Flag || preference == .utf8 {
            if let s = String(data: data, encoding: .utf8) {
                return s
            }
        }

        switch preference {
        case .gbk:
            if let s = decodeCF(data, CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)) { return s }
        case .shiftJIS:
            if let s = decodeCF(data, CFStringEncoding(CFStringEncodings.dosJapanese.rawValue)) { return s }
            if let s = decodeCF(data, CFStringEncoding(CFStringEncodings.shiftJIS.rawValue)) { return s }
        case .big5:
            if let s = decodeCF(data, CFStringEncoding(CFStringEncodings.big5.rawValue)) { return s }
        case .eucKR:
            if let s = decodeCF(data, CFStringEncoding(CFStringEncodings.EUC_KR.rawValue)) { return s }
        case .utf8:
            break
        case .auto:
            // 1. Try strict UTF-8 first
            if let s = String(data: data, encoding: .utf8) {
                return s
            }
            // 2. Try GBK / GB18030 (most common for Chinese Windows ZIPs)
            if let s = decodeCF(data, CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)),
               isPlausibleDecodedString(s) {
                return s
            }
            // 3. Try Shift-JIS (DOS/Windows Japanese)
            if let s = decodeCF(data, CFStringEncoding(CFStringEncodings.dosJapanese.rawValue)),
               isPlausibleDecodedString(s) {
                return s
            }
            // 4. Try Big5 (Traditional Chinese)
            if let s = decodeCF(data, CFStringEncoding(CFStringEncodings.big5.rawValue)),
               isPlausibleDecodedString(s) {
                return s
            }
            // 5. Try EUC-KR (Korean)
            if let s = decodeCF(data, CFStringEncoding(CFStringEncodings.EUC_KR.rawValue)),
               isPlausibleDecodedString(s) {
                return s
            }
        }

        // Fallback to CP437 / ISO-8859-1
        if let s = decodeCF(data, CFStringEncoding(CFStringEncodings.dosLatinUS.rawValue)) {
            return s
        }
        return String(decoding: data, as: UTF8.self)
    }

    private static func decodeCF(_ data: Data, _ cfEncoding: CFStringEncoding) -> String? {
        let nsEncoding = CFStringConvertEncodingToNSStringEncoding(cfEncoding)
        let encoding = String.Encoding(rawValue: nsEncoding)
        return String(data: data, encoding: encoding)
    }

    private static func isPlausibleDecodedString(_ s: String) -> Bool {
        if s.isEmpty { return true }
        for scalar in s.unicodeScalars {
            // Reject replacement chars or control chars other than tab/newline
            if scalar.value == 0xFFFD { return false }
            if scalar.value < 0x20 && scalar.value != 0x09 { return false }
        }
        return true
    }
}

/// Filters macOS Finder / resource-fork metadata files.
public enum MacMetadataFilter {
    public static func isMacMetadata(path: String) -> Bool {
        let normalized = path.replacingOccurrences(of: "\\", with: "/")
        let components = normalized.split(separator: "/", omittingEmptySubsequences: true)
        if components.contains("__MACOSX") {
            return true
        }
        guard let last = components.last else { return false }
        if last == ".DS_Store" || last.hasPrefix("._") || last == ".Spotlight-V100" || last == ".Trashes" || last == ".fseventsd" {
            return true
        }
        return false
    }

    /// Validates that an archive entry path does not escape the destination directory.
    public static func sanitizeRelativePath(_ rawPath: String) throws -> String {
        var path = rawPath.replacingOccurrences(of: "\\", with: "/")
        while path.hasPrefix("/") {
            path.removeFirst()
        }
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        var clean: [Substring] = []
        for part in parts {
            if part == "." { continue }
            if part == ".." {
                throw ArchiveError.unsafePath(rawPath)
            }
            clean.append(part)
        }
        return clean.joined(separator: "/")
    }

    /// Validates that a symlink destination target cannot escape `destinationURL` (prevents Symlink-Slip attacks).
    public static func validateSymlinkTarget(
        _ target: String,
        at linkURL: URL,
        within destinationURL: URL
    ) throws {
        if target.isEmpty || target.hasPrefix("/") || target.hasPrefix("\\") {
            throw ArchiveError.unsafePath("Absolute symlink target rejected: \(target)")
        }
        let destRoot = destinationURL.standardizedFileURL.path
        let destPrefix = destRoot.hasSuffix("/") ? destRoot : destRoot + "/"
        let resolved = linkURL.deletingLastPathComponent()
            .appendingPathComponent(target)
            .standardizedFileURL.path
        guard resolved == destRoot || resolved.hasPrefix(destPrefix) else {
            throw ArchiveError.unsafePath("Escaping symlink target rejected: \(target)")
        }
    }

    /// Verifies that no existing path component between `destinationURL` and `targetURL` is a symbolic link.
    public static func ensureNoSymlinkAncestors(
        for targetURL: URL,
        within destinationURL: URL
    ) throws {
        let destRoot = destinationURL.standardizedFileURL.path
        let targetPath = targetURL.standardizedFileURL.path
        let destPrefix = destRoot.hasSuffix("/") ? destRoot : destRoot + "/"
        guard targetPath == destRoot || targetPath.hasPrefix(destPrefix) else {
            throw ArchiveError.unsafePath(targetURL.path)
        }
        let rel = targetPath == destRoot ? "" : String(targetPath.dropFirst(destPrefix.count))
        if rel.isEmpty { return }
        let components = rel.split(separator: "/")
        var current = destinationURL.standardizedFileURL
        for comp in components {
            current.appendPathComponent(String(comp))
            var st = stat()
            if lstat(current.path, &st) == 0 {
                if (st.st_mode & S_IFMT) == S_IFLNK {
                    throw ArchiveError.unsafePath("Refusing to traverse symlink path: \(rel)")
                }
            }
        }
    }
}

/// Little-endian & Big-endian binary helpers on Data.
internal extension Data {
    func readUInt16LE(at offset: Int) -> UInt16 {
        precondition(offset + 2 <= count)
        return self.withUnsafeBytes { ptr in
            let base = ptr.baseAddress!.assumingMemoryBound(to: UInt8.self).advanced(by: offset)
            return UInt16(base[0]) | (UInt16(base[1]) << 8)
        }
    }

    func readUInt32LE(at offset: Int) -> UInt32 {
        precondition(offset + 4 <= count)
        return self.withUnsafeBytes { ptr in
            let base = ptr.baseAddress!.assumingMemoryBound(to: UInt8.self).advanced(by: offset)
            return UInt32(base[0])
                | (UInt32(base[1]) << 8)
                | (UInt32(base[2]) << 16)
                | (UInt32(base[3]) << 24)
        }
    }

    func readUInt64LE(at offset: Int) -> UInt64 {
        precondition(offset + 8 <= count)
        return self.withUnsafeBytes { ptr in
            let base = ptr.baseAddress!.assumingMemoryBound(to: UInt8.self).advanced(by: offset)
            var val: UInt64 = 0
            for i in 0..<8 {
                val |= UInt64(base[i]) << (UInt64(i) * 8)
            }
            return val
        }
    }

    mutating func appendUInt16LE(_ value: UInt16) {
        var v = value.littleEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }

    mutating func appendUInt32LE(_ value: UInt32) {
        var v = value.littleEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }

    mutating func appendUInt64LE(_ value: UInt64) {
        var v = value.littleEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }
}

/// Thread-safe slot array for Swift 6 `DispatchQueue.concurrentPerform` without Sendable warnings.
internal final class ConcurrentResultBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var slots: [T?]
    private var error: Error?

    init(count: Int) {
        self.slots = Array(repeating: nil, count: count)
    }

    func set(_ index: Int, value: T) {
        lock.lock()
        slots[index] = value
        lock.unlock()
    }

    func recordError(_ err: Error) {
        lock.lock()
        if error == nil { error = err }
        lock.unlock()
    }

    func finish() throws -> [T] {
        if let err = error { throw err }
        return slots.compactMap { $0 }
    }

    func finishOptional() throws -> [T?] {
        if let err = error { throw err }
        return slots
    }
}

/// Fast detector for already-compressed or high-entropy incompressible files.
public enum IncompressibilityDetector {
    private static let precompressedExtensions: Set<String> = [
        "mp4", "mov", "mkv", "avi", "webm", "m4v", "ts",
        "mp3", "aac", "m4a", "ogg", "opus", "flac",
        "jpg", "jpeg", "png", "webp", "heic", "heif", "avif", "gif",
        "zip", "gz", "tgz", "bz2", "xz", "zst", "lz4", "7z", "rar",
        "dmg", "pkg", "ipa", "apk", "jar", "war",
        "docx", "xlsx", "pptx", "key", "pages", "numbers", "epub",
        "woff", "woff2", "br", "ori", "oriv", "oriz", "oribwt"
    ]

    public static func isPrecompressedExtension(path: String) -> Bool {
        let ext = (path as NSString).pathExtension.lowercased()
        return !ext.isEmpty && precompressedExtensions.contains(ext)
    }

    /// Returns true if the file is almost certainly incompressible and should be stored directly.
    public static func isLikelyIncompressible(path: String, data: Data, level: OriLevel) -> Bool {
        let count = data.count
        if count < 4096 { return false }
        if isPrecompressedExtension(path: path) {
            return true
        }
        // For larger files (>= 64 KB), run a ~20us 16 KB LZ4 block probe near the middle of the file.
        if count >= 65_536 {
            let probeLen = 16_384
            let midOffset = max(0, (count - probeLen) / 2)
            let sample = data[data.index(data.startIndex, offsetBy: midOffset)..<data.index(data.startIndex, offsetBy: midOffset + probeLen)]
            if let probed = try? OripackEngine.compress(sample, codec: .lz4, level: .fast, threads: 1) {
                let threshold = (level == .max) ? (probeLen * 995 / 1000) : (probeLen * 985 / 1000)
                if probed.data.count >= threshold {
                    return true
                }
            }
        }
        return false
    }
}

/// Shared archive item input for creating ZIP, TAR, and ORI archives.
public struct ArchiveInputItem: Sendable {
    public let path: String
    public let data: Data
    public let isDirectory: Bool
    public let permissions: UInt32
    public let modificationDate: Date
    public let symlinkTarget: String?

    public init(
        path: String,
        data: Data = Data(),
        isDirectory: Bool = false,
        permissions: UInt32 = 0o644,
        modificationDate: Date = Date(),
        symlinkTarget: String? = nil
    ) {
        self.path = path
        self.data = data
        self.isDirectory = isDirectory
        self.permissions = isDirectory ? (permissions == 0o644 ? 0o755 : permissions) : permissions
        self.modificationDate = modificationDate
        self.symlinkTarget = symlinkTarget
    }

    /// Recursively collects files and directories from a local directory or single file URL.
    public static func collect(from url: URL, cleanMacMetadata: Bool = true) throws -> [ArchiveInputItem] {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else {
            throw ArchiveError.ioError("Path does not exist: \(url.path)")
        }

        if !isDir.boolValue {
            let name = url.lastPathComponent
            if cleanMacMetadata && MacMetadataFilter.isMacMetadata(path: name) {
                return []
            }
            let attrs = try fm.attributesOfItem(atPath: url.path)
            let perms = (attrs[.posixPermissions] as? NSNumber)?.uint32Value ?? 0o644
            let modDate = (attrs[.modificationDate] as? Date) ?? Date()
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            return [ArchiveInputItem(path: name, data: data, isDirectory: false, permissions: perms, modificationDate: modDate)]
        }

        let rootName = url.lastPathComponent
        var items: [ArchiveInputItem] = []
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey],
            options: []
        ) else {
            throw ArchiveError.ioError("Failed to enumerate \(url.path)")
        }

        let basePath = url.standardizedFileURL.path
        for case let fileURL as URL in enumerator {
            let fullPath = fileURL.standardizedFileURL.path
            var rel = String(fullPath.dropFirst(basePath.count))
            if rel.hasPrefix("/") { rel.removeFirst() }
            let archivePath = rel.isEmpty ? rootName : "\(rootName)/\(rel)"

            if cleanMacMetadata && MacMetadataFilter.isMacMetadata(path: archivePath) {
                if (try? fileURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    enumerator.skipDescendants()
                }
                continue
            }

            let values = try fileURL.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey])
            let attrs = try fm.attributesOfItem(atPath: fullPath)
            let perms = (attrs[.posixPermissions] as? NSNumber)?.uint32Value ?? 0o644
            let modDate = values.contentModificationDate ?? Date()

            if values.isSymbolicLink == true {
                let target = try fm.destinationOfSymbolicLink(atPath: fullPath)
                items.append(ArchiveInputItem(path: archivePath, data: Data(), isDirectory: false, permissions: 0o777, modificationDate: modDate, symlinkTarget: target))
            } else if values.isDirectory == true {
                let dirPath = archivePath.hasSuffix("/") ? archivePath : archivePath + "/"
                items.append(ArchiveInputItem(path: dirPath, data: Data(), isDirectory: true, permissions: perms, modificationDate: modDate))
            } else {
                let data = try Data(contentsOf: fileURL, options: .mappedIfSafe)
                items.append(ArchiveInputItem(path: archivePath, data: data, isDirectory: false, permissions: perms, modificationDate: modDate))
            }
        }
        return items
    }
}

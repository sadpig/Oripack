import Foundation
import CryptoKit
import CommonCrypto
import OripackSwift

// MARK: - 1. Integrity Verifier (Zero-Extract CRC32 / XXH64 Verification)

/// Result of a zero-extract archive integrity check.
public struct ArchiveVerificationReport: Sendable {
    public let url: URL?
    public let format: String
    public let isValid: Bool
    public let checkedEntries: Int
    public let failedEntries: [String]
    public let failureReasons: [String: String]
    public let totalBytes: Int64
    public let elapsedSeconds: Double

    public var throughputMBps: Double {
        guard elapsedSeconds > 0, totalBytes > 0 else { return 0 }
        return (Double(totalBytes) / (1024.0 * 1024.0)) / elapsedSeconds
    }

    public init(
        url: URL?,
        format: String,
        isValid: Bool,
        checkedEntries: Int,
        failedEntries: [String],
        failureReasons: [String: String] = [:],
        totalBytes: Int64,
        elapsedSeconds: Double
    ) {
        self.url = url
        self.format = format
        self.isValid = isValid
        self.checkedEntries = checkedEntries
        self.failedEntries = failedEntries
        self.failureReasons = failureReasons
        self.totalBytes = totalBytes
        self.elapsedSeconds = elapsedSeconds
    }
}

/// Zero-extract integrity verifier for `.zip`, `.ori`, `.tar.*`, single-stream codecs, and split volumes.
public enum OripackVerifier {

    /// Verifies every entry's checksum (CRC32 / XXH64 / stream checksum) without writing anything to disk.
    public static func verify(
        url: URL,
        encoding: ZipFilenameEncoding = .auto
    ) throws -> ArchiveVerificationReport {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw ArchiveError.ioError("File does not exist: \(url.path)")
        }

        if OripackSplitter.isSplitVolume(url: url) {
            let start = DispatchTime.now().uptimeNanoseconds
            do {
                let joined = try OripackSplitter.joinToData(volumeURL: url)
                let inner = try verify(data: joined.data, filename: joined.baseFilename, encoding: encoding)
                let elapsed = max(0.0001, Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000_000.0)
                return ArchiveVerificationReport(
                    url: url,
                    format: "\(inner.format) (Split ×\(joined.volumeCount))",
                    isValid: inner.isValid,
                    checkedEntries: inner.checkedEntries,
                    failedEntries: inner.failedEntries,
                    failureReasons: inner.failureReasons,
                    totalBytes: inner.totalBytes,
                    elapsedSeconds: elapsed
                )
            } catch {
                let elapsed = max(0.0001, Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000_000.0)
                return ArchiveVerificationReport(
                    url: url,
                    format: "SPLIT",
                    isValid: false,
                    checkedEntries: 0,
                    failedEntries: [url.lastPathComponent],
                    failureReasons: [url.lastPathComponent: error.localizedDescription],
                    totalBytes: 0,
                    elapsedSeconds: elapsed
                )
            }
        }

        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let report = try verify(data: data, filename: url.lastPathComponent, encoding: encoding)
        return ArchiveVerificationReport(
            url: url,
            format: report.format,
            isValid: report.isValid,
            checkedEntries: report.checkedEntries,
            failedEntries: report.failedEntries,
            failureReasons: report.failureReasons,
            totalBytes: report.totalBytes,
            elapsedSeconds: report.elapsedSeconds
        )
    }

    /// Verifies an encrypted `.oriv` vault by authenticating AES-256-GCM and verifying its inner archive.
    public static func verifyVault(
        url: URL,
        password: String,
        encoding: ZipFilenameEncoding = .auto
    ) throws -> ArchiveVerificationReport {
        let start = DispatchTime.now().uptimeNanoseconds
        let encrypted = try Data(contentsOf: url, options: .mappedIfSafe)
        let decrypted: Data
        do {
            decrypted = try OripackVault.decrypt(data: encrypted, password: password)
        } catch {
            let elapsed = max(0.0001, Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000_000.0)
            return ArchiveVerificationReport(
                url: url,
                format: "ORIV",
                isValid: false,
                checkedEntries: 0,
                failedEntries: [url.lastPathComponent],
                failureReasons: [url.lastPathComponent: error.localizedDescription],
                totalBytes: 0,
                elapsedSeconds: elapsed
            )
        }

        if let detectedFormat = OripackVault.detectInnerArchiveFormat(data: decrypted) {
            let pseudoName = "vault.\(detectedFormat.fileExtension)"
            let inner = try verify(data: decrypted, filename: pseudoName, encoding: encoding)
            let elapsed = max(0.0001, Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000_000.0)
            return ArchiveVerificationReport(
                url: url,
                format: "ORIV(\(inner.format))",
                isValid: inner.isValid,
                checkedEntries: inner.checkedEntries,
                failedEntries: inner.failedEntries,
                failureReasons: inner.failureReasons,
                totalBytes: inner.totalBytes,
                elapsedSeconds: elapsed
            )
        }

        // Raw encrypted payload verified by AES-256-GCM tag
        let elapsed = max(0.0001, Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000_000.0)
        return ArchiveVerificationReport(
            url: url,
            format: "ORIV",
            isValid: true,
            checkedEntries: 1,
            failedEntries: [],
            failureReasons: [:],
            totalBytes: Int64(decrypted.count),
            elapsedSeconds: elapsed
        )
    }

    /// Verifies in-memory archive bytes without writing anything to disk.
    public static func verify(
        data: Data,
        filename: String,
        encoding: ZipFilenameEncoding = .auto
    ) throws -> ArchiveVerificationReport {
        let start = DispatchTime.now().uptimeNanoseconds
        let lower = filename.lowercased()

        // Encrypted vault envelope structural verification (GCM authentication requires password)
        if lower.hasSuffix(".\(OripackVault.fileExtension)") || OripackVault.isEncryptedVault(data: data) {
            let elapsed = max(0.0001, Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000_000.0)
            let structuralOK = OripackVault.hasValidEnvelopeStructure(data: data)
            return ArchiveVerificationReport(
                url: nil,
                format: "ORIV",
                isValid: structuralOK,
                checkedEntries: structuralOK ? 1 : 0,
                failedEntries: structuralOK ? [] : [filename],
                failureReasons: structuralOK ? [:] : [filename: "Encrypted vault envelope header or framing is corrupted"],
                totalBytes: Int64(data.count),
                elapsedSeconds: elapsed
            )
        }

        // ZIP verification (CRC32 + uncompressed length check for every entry)
        if lower.hasSuffix(".zip") || isZipMagic(data) {
            return verifyZip(data: data, filename: filename, encoding: encoding, start: start)
        }

        // ORI verification (TOC XXH64 + per-block XXH64 + per-file XXH64 for every entry)
        if lower.hasSuffix(".ori") || isOriMagic(data) {
            return verifyOri(data: data, filename: filename, start: start)
        }

        // TAR / TAR.* verification (outer stream checksum + every 512-byte ustar header checksum + payload bounds)
        if let tarComp = detectTarCompression(lower: lower) {
            return verifyTar(data: data, filename: filename, compression: tarComp, start: start)
        }

        // Single-stream codecs (.gz, .lz4, .oriz, .oribwt, .deflate)
        if let rawCodec = detectSingleStreamCodec(lower: lower) {
            do {
                let decoded = try OripackEngine.decompress(data, codec: rawCodec, threads: OripackEngine.defaultThreadCount)
                let elapsed = max(0.0001, Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000_000.0)
                return ArchiveVerificationReport(
                    url: nil,
                    format: rawCodec.displayName.uppercased(),
                    isValid: true,
                    checkedEntries: 1,
                    failedEntries: [],
                    failureReasons: [:],
                    totalBytes: Int64(decoded.data.count),
                    elapsedSeconds: elapsed
                )
            } catch {
                let elapsed = max(0.0001, Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000_000.0)
                return ArchiveVerificationReport(
                    url: nil,
                    format: rawCodec.displayName.uppercased(),
                    isValid: false,
                    checkedEntries: 1,
                    failedEntries: [filename],
                    failureReasons: [filename: error.localizedDescription],
                    totalBytes: 0,
                    elapsedSeconds: elapsed
                )
            }
        }

        throw ArchiveError.invalidFormat("Unsupported archive format for verification: \(filename)")
    }

    // MARK: - Format-Specific Verifiers

    private static func verifyZip(
        data: Data,
        filename: String,
        encoding: ZipFilenameEncoding,
        start: UInt64
    ) -> ArchiveVerificationReport {
        let entries: [ZipEntry]
        do {
            entries = try ZipArchive.list(data: data, encoding: encoding, cleanMacMetadata: false)
        } catch {
            let elapsed = max(0.0001, Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000_000.0)
            return ArchiveVerificationReport(
                url: nil,
                format: "ZIP",
                isValid: false,
                checkedEntries: 0,
                failedEntries: [filename],
                failureReasons: [filename: error.localizedDescription],
                totalBytes: 0,
                elapsedSeconds: elapsed
            )
        }

        final class VerifyState: @unchecked Sendable {
            let lock = NSLock()
            var totalBytes: Int64 = 0
            var failed: [(Int, String, String)] = []
        }

        let state = VerifyState()
        DispatchQueue.concurrentPerform(iterations: entries.count) { idx in
            let entry = entries[idx]
            if entry.isDirectory { return }
            do {
                let decoded = try ZipArchive.extractEntry(entry, from: data, verifyCRC: true)
                state.lock.lock()
                state.totalBytes += Int64(decoded.count)
                state.lock.unlock()
            } catch {
                state.lock.lock()
                state.failed.append((idx, entry.path, error.localizedDescription))
                state.lock.unlock()
            }
        }

        let sortedFailures = state.failed.sorted { $0.0 < $1.0 }
        let failedPaths = sortedFailures.map(\.1)
        var reasons: [String: String] = [:]
        for (_, path, reason) in sortedFailures {
            reasons[path] = reason
        }

        let elapsed = max(0.0001, Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000_000.0)
        return ArchiveVerificationReport(
            url: nil,
            format: "ZIP",
            isValid: failedPaths.isEmpty,
            checkedEntries: entries.count,
            failedEntries: failedPaths,
            failureReasons: reasons,
            totalBytes: state.totalBytes,
            elapsedSeconds: elapsed
        )
    }

    private static func verifyOri(
        data: Data,
        filename: String,
        start: UInt64
    ) -> ArchiveVerificationReport {
        let entries: [OriEntry]
        do {
            entries = try OriArchive.list(data: data, cleanMacMetadata: false)
        } catch {
            let elapsed = max(0.0001, Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000_000.0)
            return ArchiveVerificationReport(
                url: nil,
                format: "ORI",
                isValid: false,
                checkedEntries: 0,
                failedEntries: ["<TOC>"],
                failureReasons: ["<TOC>": error.localizedDescription],
                totalBytes: 0,
                elapsedSeconds: elapsed
            )
        }

        final class VerifyState: @unchecked Sendable {
            let lock = NSLock()
            var totalBytes: Int64 = 0
            var failed: [(Int, String, String)] = []
        }

        let state = VerifyState()
        DispatchQueue.concurrentPerform(iterations: entries.count) { idx in
            let entry = entries[idx]
            if entry.isDirectory || entry.isSymlink { return }
            do {
                let decoded = try OriArchive.extractEntry(entry, from: data, verifyChecksum: true)
                state.lock.lock()
                state.totalBytes += Int64(decoded.count)
                state.lock.unlock()
            } catch {
                state.lock.lock()
                state.failed.append((idx, entry.path, error.localizedDescription))
                state.lock.unlock()
            }
        }

        let sortedFailures = state.failed.sorted { $0.0 < $1.0 }
        let failedPaths = sortedFailures.map(\.1)
        var reasons: [String: String] = [:]
        for (_, path, reason) in sortedFailures {
            reasons[path] = reason
        }

        let elapsed = max(0.0001, Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000_000.0)
        return ArchiveVerificationReport(
            url: nil,
            format: "ORI",
            isValid: failedPaths.isEmpty,
            checkedEntries: entries.count,
            failedEntries: failedPaths,
            failureReasons: reasons,
            totalBytes: state.totalBytes,
            elapsedSeconds: elapsed
        )
    }

    private static func verifyTar(
        data: Data,
        filename: String,
        compression: TarCompression,
        start: UInt64
    ) -> ArchiveVerificationReport {
        let formatLabel = compression.fileExtension.uppercased()
        do {
            let entries = try TarArchive.readAll(data: data, compression: compression, cleanMacMetadata: false)
            let totalBytes = entries.reduce(Int64(0)) { $0 + Int64($1.size) }
            let elapsed = max(0.0001, Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000_000.0)
            return ArchiveVerificationReport(
                url: nil,
                format: formatLabel,
                isValid: true,
                checkedEntries: entries.count,
                failedEntries: [],
                failureReasons: [:],
                totalBytes: totalBytes,
                elapsedSeconds: elapsed
            )
        } catch {
            let elapsed = max(0.0001, Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000_000.0)
            return ArchiveVerificationReport(
                url: nil,
                format: formatLabel,
                isValid: false,
                checkedEntries: 0,
                failedEntries: [filename],
                failureReasons: [filename: error.localizedDescription],
                totalBytes: 0,
                elapsedSeconds: elapsed
            )
        }
    }

    private static func isZipMagic(_ data: Data) -> Bool {
        data.count >= 4 && data[0] == 0x50 && data[1] == 0x4B && (data[2] == 0x03 || data[2] == 0x05)
    }

    private static func isOriMagic(_ data: Data) -> Bool {
        guard data.count >= 8 else { return false }
        let magic: [UInt8] = [0x4F, 0x52, 0x49, 0x50, 0x41, 0x43, 0x4B, 0x00]
        for i in 0..<8 where data[i] != magic[i] { return false }
        return true
    }

    private static func detectTarCompression(lower: String) -> TarCompression? {
        if lower.hasSuffix(".tar.gz") || lower.hasSuffix(".tgz") { return .gzip }
        if lower.hasSuffix(".tar.lz4") { return .lz4 }
        if lower.hasSuffix(".tar.oriz") { return .oriz }
        if lower.hasSuffix(".tar.oribwt") { return .oribwt }
        if lower.hasSuffix(".tar") { return TarCompression.none }
        return nil
    }

    private static func detectSingleStreamCodec(lower: String) -> OriCodec? {
        if lower.hasSuffix(".gz") { return .gzip }
        if lower.hasSuffix(".lz4") { return .lz4 }
        if lower.hasSuffix(".oriz") { return .oriz }
        if lower.hasSuffix(".oribwt") { return .oribwt }
        if lower.hasSuffix(".deflate") { return .deflate }
        return nil
    }
}

// MARK: - 2. OripackVault (Clean-Room AES-256-GCM Authenticated Encryption Envelope `.oriv`)

/// Errors thrown by `OripackVault` encryption and decryption operations.
public enum OripackVaultError: Error, LocalizedError, Sendable, Equatable {
    case emptyPassword
    case invalidVaultFormat(String)
    case wrongPasswordOrCorrupted
    case keyDerivationFailed
    case encryptionFailed(String)

    public var errorDescription: String? {
        switch self {
        case .emptyPassword:
            return "Password must not be empty"
        case .invalidVaultFormat(let msg):
            return "Invalid .oriv vault format: \(msg)"
        case .wrongPasswordOrCorrupted:
            return "Incorrect password or corrupted vault data (AES-256-GCM authentication failed)"
        case .keyDerivationFailed:
            return "PBKDF2/HKDF key derivation failed"
        case .encryptionFailed(let msg):
            return "AES-256-GCM encryption failed: \(msg)"
        }
    }
}

/// Clean-room `.oriv` authenticated encryption vault built strictly on Apple `CryptoKit` + `CommonCrypto`.
///
/// Envelope Layout (v1):
/// - `[0..<8]`   ASCII magic `"ORIVAULT"`
/// - `[8..<10]`  UInt16 LE version (`1`)
/// - `[10..<12]` UInt16 LE flags (`0`)
/// - `[12..<16]` UInt32 LE PBKDF2-HMAC-SHA256 iteration count (default `100_000`)
/// - `[16..<32]` 16-byte cryptographically random salt
/// - `[32...]`   AES-256-GCM combined box (`12B nonce + ciphertext + 16B authentication tag`),
///               with the 32-byte header bound as Additional Authenticated Data (AAD).
public enum OripackVault {
    public static let fileExtension = "oriv"
    public static let defaultPBKDF2Iterations: UInt32 = 100_000

    private static let magic: [UInt8] = Array("ORIVAULT".utf8) // 8 bytes
    private static let formatVersion: UInt16 = 1
    private static let saltLength = 16
    private static let headerLength = 32 // 8 magic + 2 version + 2 flags + 4 iterations + 16 salt
    private static let gcmOverhead = 12 + 16 // 12-byte nonce + 16-byte Poly/GHASH tag
    private static let hkdfInfo = Data("OripackVault-v1-AES-256-GCM".utf8)

    /// Returns `true` if the file at `url` starts with the `"ORIVAULT"` 8-byte magic signature.
    public static func isEncryptedVault(url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: magic.count), head.count == magic.count else {
            return false
        }
        return isEncryptedVault(data: head)
    }

    /// Returns `true` if `data` starts with the `"ORIVAULT"` 8-byte magic signature.
    public static func isEncryptedVault(data: Data) -> Bool {
        guard data.count >= magic.count else { return false }
        for i in 0..<magic.count {
            if data[i] != magic[i] { return false }
        }
        return true
    }

    /// Checks whether `data` has a structurally valid `.oriv` envelope header and minimum GCM framing size.
    public static func hasValidEnvelopeStructure(data: Data) -> Bool {
        guard isEncryptedVault(data: data), data.count >= headerLength + gcmOverhead else {
            return false
        }
        let version = data.readUInt16LE(at: 8)
        let iterations = data.readUInt32LE(at: 12)
        return version == formatVersion && iterations >= 1000
    }

    /// Encrypts arbitrary bytes into an authenticated `.oriv` AES-256-GCM envelope.
    public static func encrypt(
        data: Data,
        password: String,
        iterations: UInt32 = defaultPBKDF2Iterations
    ) throws -> Data {
        guard !password.isEmpty else {
            throw OripackVaultError.emptyPassword
        }
        let effectiveIterations = max(10_000, iterations)

        // Cryptographically random 16-byte salt from CryptoKit CSPRNG
        let salt = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
        let key = try deriveKey(password: password, salt: salt, iterations: effectiveIterations)

        var header = Data()
        header.reserveCapacity(headerLength)
        header.append(contentsOf: magic)
        header.appendUInt16LE(formatVersion)
        header.appendUInt16LE(0) // reserved flags
        header.appendUInt32LE(effectiveIterations)
        header.append(salt)

        let nonce = AES.GCM.Nonce()
        let sealed: AES.GCM.SealedBox
        do {
            sealed = try AES.GCM.seal(data, using: key, nonce: nonce, authenticating: header)
        } catch {
            throw OripackVaultError.encryptionFailed(error.localizedDescription)
        }
        guard let combined = sealed.combined else {
            throw OripackVaultError.encryptionFailed("Failed to serialize AES-GCM combined box")
        }

        var output = Data()
        output.reserveCapacity(header.count + combined.count)
        output.append(header)
        output.append(combined)
        return output
    }

    /// Decrypts and authenticates an `.oriv` AES-256-GCM envelope. Throws `.wrongPasswordOrCorrupted` on mismatch.
    public static func decrypt(data: Data, password: String) throws -> Data {
        guard !password.isEmpty else {
            throw OripackVaultError.emptyPassword
        }
        guard data.count >= headerLength + gcmOverhead else {
            throw OripackVaultError.invalidVaultFormat("Data too small to be an .oriv vault")
        }
        guard isEncryptedVault(data: data) else {
            throw OripackVaultError.invalidVaultFormat("Missing ORIVAULT magic header")
        }

        let version = data.readUInt16LE(at: 8)
        guard version == formatVersion else {
            throw OripackVaultError.invalidVaultFormat("Unsupported vault version \(version)")
        }
        let iterations = data.readUInt32LE(at: 12)
        guard iterations >= 10_000 && iterations <= 10_000_000 else {
            throw OripackVaultError.invalidVaultFormat("Invalid PBKDF2 iteration count \(iterations)")
        }

        let header = data.subdata(in: 0..<headerLength)
        let salt = data.subdata(in: 16..<32)
        let combined = data.subdata(in: headerLength..<data.count)

        let key = try deriveKey(password: password, salt: salt, iterations: iterations)

        let sealedBox: AES.GCM.SealedBox
        do {
            sealedBox = try AES.GCM.SealedBox(combined: combined)
        } catch {
            throw OripackVaultError.invalidVaultFormat("Malformed AES-GCM payload")
        }

        do {
            return try AES.GCM.open(sealedBox, using: key, authenticating: header)
        } catch {
            throw OripackVaultError.wrongPasswordOrCorrupted
        }
    }

    /// Encrypts a single raw file on disk to `<file>.oriv` (or `destinationURL`).
    public static func encryptFile(
        at sourceURL: URL,
        to destinationURL: URL? = nil,
        password: String
    ) throws -> URL {
        let raw = try Data(contentsOf: sourceURL, options: .mappedIfSafe)
        let encrypted = try encrypt(data: raw, password: password)
        let outURL = destinationURL ?? OripackQuickActions.uniqueOutputURL(
            in: sourceURL.deletingLastPathComponent(),
            baseName: sourceURL.lastPathComponent,
            extension: fileExtension
        )
        try encrypted.write(to: outURL, options: .atomic)
        return outURL
    }

    /// Decrypts a single raw `.oriv` file on disk to `destinationURL` (or strips `.oriv`).
    public static func decryptFile(
        at sourceURL: URL,
        to destinationURL: URL? = nil,
        password: String
    ) throws -> URL {
        let encrypted = try Data(contentsOf: sourceURL, options: .mappedIfSafe)
        let plain = try decrypt(data: encrypted, password: password)
        let outURL: URL
        if let destinationURL {
            outURL = destinationURL
        } else {
            let name = sourceURL.lastPathComponent
            let stripped = name.lowercased().hasSuffix(".\(fileExtension)")
                ? String(name.dropLast(fileExtension.count + 1))
                : "\(name).decrypted"
            outURL = OripackQuickActions.uniqueOutputURL(
                in: sourceURL.deletingLastPathComponent(),
                baseName: stripped,
                extension: nil
            )
        }
        try plain.write(to: outURL, options: .atomic)
        return outURL
    }

    /// Decrypts an `.oriv` vault file in memory and identifies its inner archive format (for zero-extract browsing).
    public static func decryptArchiveData(
        from url: URL,
        password: String
    ) throws -> (data: Data, detectedFormat: QuickCompressFormat) {
        let encrypted = try Data(contentsOf: url, options: .mappedIfSafe)
        let decrypted = try decrypt(data: encrypted, password: password)
        guard let format = detectInnerArchiveFormat(data: decrypted) else {
            throw ArchiveError.invalidFormat("Decrypted vault payload is not a recognized Oripack archive")
        }
        return (decrypted, format)
    }

    /// Compresses input files/folders using `format` and wraps the archive in an AES-256-GCM `.oriv` vault.
    public static func compressEncrypted(
        urls: [URL],
        format: QuickCompressFormat = .ori,
        password: String,
        level: OriLevel = .balanced,
        exclusionFilter: ArchiveExclusionFilter = .default,
        outputURL: URL? = nil,
        postAction: OripackPostAction = .none
    ) throws -> QuickActionResult {
        guard !password.isEmpty else {
            throw OripackVaultError.emptyPassword
        }
        guard let first = urls.first else {
            throw ArchiveError.ioError("No input files provided for encrypted compression.")
        }

        let start = DispatchTime.now().uptimeNanoseconds
        let parentDir = first.deletingLastPathComponent()

        let baseName: String
        if urls.count == 1 {
            var isDir: ObjCBool = false
            FileManager.default.fileExists(atPath: first.path, isDirectory: &isDir)
            if isDir.boolValue {
                baseName = first.lastPathComponent
            } else {
                let stem = first.deletingPathExtension().lastPathComponent
                baseName = stem.isEmpty ? first.lastPathComponent : stem
            }
        } else {
            let parentName = parentDir.lastPathComponent
            baseName = (parentName.isEmpty || parentName == "/") ? "折匣加密卷" : parentName
        }

        let destURL = outputURL ?? OripackQuickActions.uniqueOutputURL(
            in: parentDir,
            baseName: baseName,
            extension: fileExtension
        )

        var inputItems: [ArchiveInputItem] = []
        for url in urls {
            let collected = try ArchiveInputItem.collectFiltered(from: url, filter: exclusionFilter)
            inputItems.append(contentsOf: collected)
        }
        let rawTotal = inputItems.reduce(Int64(0)) { $0 + Int64($1.data.count) }
        let cleanMac = exclusionFilter.presets.contains(.macMetadata)

        let archiveData: Data
        switch format {
        case .zip:
            archiveData = try ZipArchive.create(items: inputItems, method: .deflate, level: level, cleanMacMetadata: cleanMac)
        case .ori:
            archiveData = try OriArchive.create(items: inputItems, codec: .oriz, level: level, blockSize: 1_048_576, cleanMacMetadata: cleanMac)
        case .oriFast:
            archiveData = try OriArchive.create(items: inputItems, codec: .lz4, level: level, blockSize: 1_048_576, cleanMacMetadata: cleanMac)
        case .tarGz:
            archiveData = try TarArchive.create(items: inputItems, compression: .gzip, level: level, cleanMacMetadata: cleanMac)
        case .tarLz4:
            archiveData = try TarArchive.create(items: inputItems, compression: .lz4, level: level, cleanMacMetadata: cleanMac)
        }

        let vaultData = try encrypt(data: archiveData, password: password)
        try vaultData.write(to: destURL, options: .atomic)

        if postAction != .none {
            OripackPostAction.perform(postAction, sourceURLs: urls, outputURL: destURL)
        }

        let elapsed = max(0.0001, Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000_000.0)
        return QuickActionResult(
            outputURL: destURL,
            inputBytes: rawTotal,
            outputBytes: Int64(vaultData.count),
            entryCount: inputItems.count,
            elapsedSeconds: elapsed
        )
    }

    /// Decrypts an `.oriv` vault using `password` and extracts its inner archive.
    public static func extractEncrypted(
        url: URL,
        password: String,
        mode: ExtractDestinationMode = .smart,
        encoding: ZipFilenameEncoding = .auto,
        cleanMacMetadata: Bool = true,
        postAction: OripackPostAction = .none
    ) throws -> QuickActionResult {
        let start = DispatchTime.now().uptimeNanoseconds
        let encryptedData = try Data(contentsOf: url, options: .mappedIfSafe)
        let decrypted = try decrypt(data: encryptedData, password: password)
        let parentDir = url.deletingLastPathComponent()
        let baseName = OripackQuickActions.stripArchiveExtension(filename: url.lastPathComponent)

        guard let innerFormat = detectInnerArchiveFormat(data: decrypted) else {
            // Raw encrypted non-archive payload: write restored file directly
            let outURL = OripackQuickActions.uniqueOutputURL(in: parentDir, baseName: baseName, extension: nil)
            try decrypted.write(to: outURL, options: .atomic)
            if postAction != .none {
                OripackPostAction.perform(postAction, sourceURLs: [url], outputURL: outURL)
            }
            let elapsed = max(0.0001, Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000_000.0)
            return QuickActionResult(
                outputURL: outURL,
                inputBytes: Int64(encryptedData.count),
                outputBytes: Int64(decrypted.count),
                entryCount: 1,
                elapsedSeconds: elapsed
            )
        }

        let pseudoFilename = "\(baseName).\(innerFormat.fileExtension)"
        let result = try OripackQuickActions.extractFromMemory(
            data: decrypted,
            archiveFilename: pseudoFilename,
            parentDir: parentDir,
            mode: mode,
            encoding: encoding,
            cleanMacMetadata: cleanMacMetadata,
            inputSizeOverride: Int64(encryptedData.count),
            startTimeNanos: start
        )

        if postAction != .none {
            OripackPostAction.perform(postAction, sourceURLs: [url], outputURL: result.outputURL)
        }
        return result
    }

    // MARK: - Key Derivation & Format Sniffing

    private static func deriveKey(password: String, salt: Data, iterations: UInt32) throws -> SymmetricKey {
        var passwordBytes = Array(password.utf8)
        let saltBytes = Array(salt)
        var pbkdf2Out = [UInt8](repeating: 0, count: 32)
        defer {
            passwordBytes.withUnsafeMutableBytes { buf in
                if let base = buf.baseAddress { _ = memset_s(base, buf.count, 0, buf.count) }
            }
            pbkdf2Out.withUnsafeMutableBytes { buf in
                if let base = buf.baseAddress { _ = memset_s(base, buf.count, 0, buf.count) }
            }
        }

        let status = passwordBytes.withUnsafeBytes { pwdPtr in
            saltBytes.withUnsafeBytes { saltPtr in
                CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2),
                    pwdPtr.bindMemory(to: Int8.self).baseAddress,
                    passwordBytes.count,
                    saltPtr.bindMemory(to: UInt8.self).baseAddress,
                    saltBytes.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                    iterations,
                    &pbkdf2Out,
                    pbkdf2Out.count
                )
            }
        }

        guard status == kCCSuccess else {
            throw OripackVaultError.keyDerivationFailed
        }

        // Domain-separate with CryptoKit HKDF-SHA256
        let ikm = SymmetricKey(data: pbkdf2Out)
        return HKDF<SHA256>.deriveKey(
            inputKeyMaterial: ikm,
            salt: salt,
            info: hkdfInfo,
            outputByteCount: 32
        )
    }

    internal static func detectInnerArchiveFormat(data: Data) -> QuickCompressFormat? {
        guard data.count >= 4 else { return nil }
        // ORI: "ORIPACK\0"
        if data.count >= 8 {
            let oriMagic: [UInt8] = [0x4F, 0x52, 0x49, 0x50, 0x41, 0x43, 0x4B, 0x00]
            if (0..<8).allSatisfy({ data[$0] == oriMagic[$0] }) {
                return .ori
            }
        }
        // ZIP: PK\x03\x04 or PK\x05\x06 (empty zip)
        if data[0] == 0x50 && data[1] == 0x4B && (data[2] == 0x03 || data[2] == 0x05) {
            return .zip
        }
        // GZIP (tar.gz): 0x1F 0x8B
        if data[0] == 0x1F && data[1] == 0x8B {
            return .tarGz
        }
        // LZ4 Frame (tar.lz4): 0x04 0x22 0x4D 0x18
        if data[0] == 0x04 && data[1] == 0x22 && data[2] == 0x4D && data[3] == 0x18 {
            return .tarLz4
        }
        return nil
    }
}

// MARK: - 3. OripackSplitter (Multi-Volume Splitting & Reassembly `.001`, `.002`, ...)

/// Standard split-volume size presets.
public enum OripackVolumePreset: String, CaseIterable, Sendable, Identifiable {
    case none
    case mb10 = "10MB"
    case mb25 = "25MB"
    case mb100 = "100MB"
    case mb700 = "700MB"
    case gb4 = "4GB"

    public var id: String { rawValue }

    public var byteSize: Int64? {
        switch self {
        case .none: return nil
        case .mb10: return 10 * 1024 * 1024
        case .mb25: return 25 * 1024 * 1024
        case .mb100: return 100 * 1024 * 1024
        case .mb700: return 700 * 1024 * 1024
        case .gb4: return 4 * 1024 * 1024 * 1024
        }
    }

    public var displayName: String {
        switch self {
        case .none: return "不分卷"
        case .mb10: return "10 MB（邮件附件）"
        case .mb25: return "25 MB（标准邮件）"
        case .mb100: return "100 MB（网盘分片）"
        case .mb700: return "700 MB（CD 介质）"
        case .gb4: return "4 GB（FAT32 兼容）"
        }
    }

    public var displayNameEN: String {
        switch self {
        case .none: return "Single file"
        case .mb10: return "10 MB (Email)"
        case .mb25: return "25 MB (Mail limit)"
        case .mb100: return "100 MB (Cloud)"
        case .mb700: return "700 MB (CD)"
        case .gb4: return "4 GB (FAT32)"
        }
    }

    /// Parses human-readable size strings like `"10MB"`, `"25M"`, `"4GB"`, `"512KB"`, or raw byte integers.
    public static func parseByteSize(_ spec: String) -> Int64? {
        let trimmed = spec.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if trimmed.isEmpty || trimmed == "NONE" || trimmed == "0" { return nil }
        if let preset = OripackVolumePreset(rawValue: trimmed) {
            return preset.byteSize
        }
        let suffixes: [(String, Int64)] = [
            ("GB", 1024 * 1024 * 1024),
            ("G", 1024 * 1024 * 1024),
            ("MB", 1024 * 1024),
            ("M", 1024 * 1024),
            ("KB", 1024),
            ("K", 1024),
            ("B", 1)
        ]
        for (suffix, multiplier) in suffixes where trimmed.hasSuffix(suffix) {
            let numPart = String(trimmed.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
            if let val = Double(numPart), val > 0 {
                let bytes = Int64((val * Double(multiplier)).rounded())
                return bytes > 0 ? bytes : nil
            }
        }
        if let raw = Int64(trimmed), raw > 0 {
            return raw
        }
        return nil
    }
}

/// Multi-volume archive splitter & reassembler (`.001`, `.002`, ...).
public enum OripackSplitter {
    private static let ioChunkSize = 4 * 1024 * 1024 // 4 MiB streaming buffer

    /// Returns `true` if `url` has a numeric multi-volume suffix such as `.001`, `.002`, ...
    public static func isSplitVolume(url: URL) -> Bool {
        let name = url.lastPathComponent
        guard let dotIdx = name.lastIndex(of: ".") else { return false }
        let stem = name[..<dotIdx]
        let ext = name[name.index(after: dotIdx)...]
        guard !stem.isEmpty, ext.count >= 3 else { return false }
        guard ext.allSatisfy({ $0.isASCII && $0.isNumber }) else { return false }
        return (Int(ext) ?? 0) >= 1
    }

    /// Strips the `.001` / `.002` volume suffix to yield the underlying archive filename (e.g. `backup.zip.001` -> `backup.zip`).
    public static func baseArchiveFilename(for volumeURL: URL) -> String {
        guard isSplitVolume(url: volumeURL) else { return volumeURL.lastPathComponent }
        return volumeURL.deletingPathExtension().lastPathComponent
    }

    /// Returns the `.001` volume URL corresponding to any volume URL in the sequence.
    public static func firstVolumeURL(for volumeURL: URL) -> URL {
        guard isSplitVolume(url: volumeURL) else { return volumeURL }
        let baseName = baseArchiveFilename(for: volumeURL)
        return volumeURL.deletingLastPathComponent().appendingPathComponent("\(baseName).001")
    }

    /// Discovers all contiguous volume files (`.001`, `.002`, ...) belonging to `volumeURL` in order.
    public static func discoverVolumes(for volumeURL: URL) -> [URL] {
        let dir = volumeURL.deletingLastPathComponent()
        let baseName = baseArchiveFilename(for: volumeURL)
        let fm = FileManager.default
        var volumes: [URL] = []
        var index = 1
        while true {
            let suffix = String(format: "%03d", index)
            let candidate = dir.appendingPathComponent("\(baseName).\(suffix)")
            if fm.fileExists(atPath: candidate.path) {
                volumes.append(candidate)
                index += 1
            } else {
                break
            }
        }
        return volumes
    }

    /// Splits a file into sequential `.001`, `.002`, ... volumes of at most `volumeSizeBytes` each.
    public static func split(
        fileURL: URL,
        volumeSizeBytes: Int64,
        deleteOriginal: Bool = false
    ) throws -> [URL] {
        guard volumeSizeBytes > 0 else {
            throw ArchiveError.ioError("Volume size must be greater than 0 bytes")
        }
        let fm = FileManager.default
        guard fm.fileExists(atPath: fileURL.path) else {
            throw ArchiveError.ioError("Source file does not exist: \(fileURL.path)")
        }

        let attrs = try fm.attributesOfItem(atPath: fileURL.path)
        let totalSize = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        let dir = fileURL.deletingLastPathComponent()
        let baseName = fileURL.lastPathComponent

        let reader = try FileHandle(forReadingFrom: fileURL)
        defer { try? reader.close() }

        var createdVolumes: [URL] = []
        var volumeIndex = 1
        var remainingTotal = totalSize

        if totalSize == 0 {
            let volURL = dir.appendingPathComponent("\(baseName).001")
            try Data().write(to: volURL, options: .atomic)
            createdVolumes.append(volURL)
        } else {
            while remainingTotal > 0 {
                let suffix = String(format: "%03d", volumeIndex)
                let volURL = dir.appendingPathComponent("\(baseName).\(suffix)")
                fm.createFile(atPath: volURL.path, contents: nil)
                let writer = try FileHandle(forWritingTo: volURL)

                var remainingInVolume = min(volumeSizeBytes, remainingTotal)
                while remainingInVolume > 0 {
                    let toRead = Int(min(Int64(ioChunkSize), remainingInVolume))
                    guard let chunk = try reader.read(upToCount: toRead), !chunk.isEmpty else {
                        break
                    }
                    try writer.write(contentsOf: chunk)
                    remainingInVolume -= Int64(chunk.count)
                    remainingTotal -= Int64(chunk.count)
                }
                try writer.close()
                createdVolumes.append(volURL)
                volumeIndex += 1
            }
        }

        if deleteOriginal {
            try? fm.removeItem(at: fileURL)
        }

        return createdVolumes
    }

    /// Splits a file using a named `OripackVolumePreset`. Returns `[fileURL]` unchanged if preset is `.none`.
    public static func split(
        fileURL: URL,
        preset: OripackVolumePreset,
        deleteOriginal: Bool = false
    ) throws -> [URL] {
        guard let bytes = preset.byteSize else {
            return [fileURL]
        }
        return try split(fileURL: fileURL, volumeSizeBytes: bytes, deleteOriginal: deleteOriginal)
    }

    /// Reassembles sequential `.001`, `.002`, ... volumes into a single file on disk.
    public static func join(
        firstVolumeURL: URL,
        outputURL: URL? = nil
    ) throws -> URL {
        let volumes = discoverVolumes(for: firstVolumeURL)
        guard !volumes.isEmpty else {
            throw ArchiveError.ioError("No split volumes (.001, .002, ...) found for \(firstVolumeURL.lastPathComponent)")
        }

        let fm = FileManager.default
        let targetURL: URL
        if let outputURL {
            targetURL = outputURL
        } else {
            let baseName = baseArchiveFilename(for: volumes[0])
            targetURL = OripackQuickActions.uniqueOutputURL(
                in: volumes[0].deletingLastPathComponent(),
                baseName: baseName,
                extension: nil
            )
        }

        try fm.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        fm.createFile(atPath: targetURL.path, contents: nil)
        let writer = try FileHandle(forWritingTo: targetURL)
        defer { try? writer.close() }

        for vol in volumes {
            let reader = try FileHandle(forReadingFrom: vol)
            defer { try? reader.close() }
            while true {
                guard let chunk = try reader.read(upToCount: ioChunkSize), !chunk.isEmpty else {
                    break
                }
                try writer.write(contentsOf: chunk)
            }
        }

        return targetURL
    }

    /// Reassembles sequential `.001`, `.002`, ... volumes into memory for seamless extraction or verification.
    public static func joinToData(
        volumeURL: URL
    ) throws -> (data: Data, baseFilename: String, volumeCount: Int) {
        let volumes = discoverVolumes(for: volumeURL)
        guard !volumes.isEmpty else {
            throw ArchiveError.ioError("No split volumes found for \(volumeURL.lastPathComponent)")
        }

        let fm = FileManager.default
        var estimatedBytes = 0
        for vol in volumes {
            let size = ((try? fm.attributesOfItem(atPath: vol.path)[.size]) as? NSNumber)?.intValue ?? 0
            estimatedBytes += size
        }

        var combined = Data()
        combined.reserveCapacity(estimatedBytes)
        for vol in volumes {
            combined.append(try Data(contentsOf: vol, options: .mappedIfSafe))
        }

        return (combined, baseArchiveFilename(for: volumes[0]), volumes.count)
    }
}

// MARK: - 4. Smart Exclusion Presets & Filter

/// Smart built-in exclusion categories for cleaner, smaller archives.
public enum ArchiveExclusionPreset: String, CaseIterable, Sendable, Hashable, Identifiable {
    case macMetadata
    case vcs
    case buildArtifacts

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .macMetadata: return "macOS 隐藏元数据"
        case .vcs: return "版本控制目录 (.git / .svn)"
        case .buildArtifacts: return "构建产物 (node_modules / .build / DerivedData)"
        }
    }

    public var displayNameEN: String {
        switch self {
        case .macMetadata: return "macOS Metadata (.DS_Store, __MACOSX)"
        case .vcs: return "VCS Directories (.git, .svn)"
        case .buildArtifacts: return "Build Artifacts (node_modules, .build, DerivedData)"
        }
    }

    public var summary: String {
        switch self {
        case .macMetadata: return ".DS_Store, __MACOSX, ._*"
        case .vcs: return ".git, .svn, .hg"
        case .buildArtifacts: return "node_modules, .build, DerivedData, __pycache__, target"
        }
    }
}

/// Configurable file/directory exclusion filter combining built-in presets and custom glob patterns.
public struct ArchiveExclusionFilter: Sendable, Hashable {
    public var presets: Set<ArchiveExclusionPreset>
    public var customPatterns: [String]

    public init(
        presets: Set<ArchiveExclusionPreset> = [.macMetadata],
        customPatterns: [String] = []
    ) {
        self.presets = presets
        self.customPatterns = customPatterns
    }

    public static let none = ArchiveExclusionFilter(presets: [], customPatterns: [])
    public static let `default` = ArchiveExclusionFilter(presets: [.macMetadata], customPatterns: [])
    public static let devClean = ArchiveExclusionFilter(presets: [.macMetadata, .vcs, .buildArtifacts], customPatterns: [])

    private static let vcsNames: Set<String> = [".git", ".svn", ".hg", ".bzr"]
    private static let buildDirNames: Set<String> = [
        "node_modules", ".build", "DerivedData", "__pycache__", "target",
        ".pytest_cache", ".mypy_cache", ".gradle", ".next", ".nuxt", "Pods"
    ]

    /// Evaluates whether a relative archive path should be excluded.
    public func shouldExclude(path: String) -> Bool {
        let normalized = path.replacingOccurrences(of: "\\", with: "/")
        let components = normalized
            .split(separator: "/", omittingEmptySubsequences: true)
            .map(String.init)
        guard !components.isEmpty else { return false }

        if presets.contains(.macMetadata), MacMetadataFilter.isMacMetadata(path: normalized) {
            return true
        }

        if presets.contains(.vcs) {
            for comp in components where Self.vcsNames.contains(comp) {
                return true
            }
        }

        if presets.contains(.buildArtifacts) {
            for comp in components {
                if Self.buildDirNames.contains(comp) {
                    return true
                }
                if comp.hasSuffix(".pyc") || comp.hasSuffix(".pyo") {
                    return true
                }
            }
        }

        if !customPatterns.isEmpty {
            let trimmedPath = normalized.hasSuffix("/") ? String(normalized.dropLast()) : normalized
            let basename = components.last ?? trimmedPath
            for rawPattern in customPatterns {
                let pattern = rawPattern.trimmingCharacters(in: .whitespacesAndNewlines)
                if pattern.isEmpty { continue }
                if pattern.contains("/") {
                    if Self.matchesGlob(pattern: pattern, text: trimmedPath) {
                        return true
                    }
                } else {
                    if Self.matchesGlob(pattern: pattern, text: basename) {
                        return true
                    }
                    if components.contains(where: { Self.matchesGlob(pattern: pattern, text: $0) }) {
                        return true
                    }
                }
            }
        }

        return false
    }

    /// Wildcard glob matcher supporting `*` (0+ chars) and `?` (1 char).
    public static func matchesGlob(pattern: String, text: String) -> Bool {
        let p = Array(pattern)
        let t = Array(text)
        var pi = 0
        var ti = 0
        var starIdx = -1
        var matchIdx = 0

        while ti < t.count {
            if pi < p.count && (p[pi] == "?" || p[pi] == t[ti]) {
                pi += 1
                ti += 1
            } else if pi < p.count && p[pi] == "*" {
                starIdx = pi
                matchIdx = ti
                pi += 1
            } else if starIdx != -1 {
                pi = starIdx + 1
                matchIdx += 1
                ti = matchIdx
            } else {
                return false
            }
        }

        while pi < p.count && p[pi] == "*" {
            pi += 1
        }
        return pi == p.count
    }
}

public extension ArchiveInputItem {
    /// Recursively collects files and directories from `url`, pruning excluded directories early via `filter`.
    static func collectFiltered(
        from url: URL,
        filter: ArchiveExclusionFilter
    ) throws -> [ArchiveInputItem] {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else {
            throw ArchiveError.ioError("Path does not exist: \(url.path)")
        }

        if !isDir.boolValue {
            let name = url.lastPathComponent
            if filter.shouldExclude(path: name) {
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

            if filter.shouldExclude(path: archivePath) || filter.shouldExclude(path: rel) {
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

// MARK: - 5. Named One-Click Presets & Post-Actions

/// Named one-click compression presets combining format, effort level, exclusion filter, and encryption.
public enum OripackPreset: String, CaseIterable, Sendable, Identifiable {
    case fastOri
    case maxOri
    case compatibleZip
    case devSourceClean
    case privateVault

    public var id: String { rawValue }

    public var format: QuickCompressFormat {
        switch self {
        case .fastOri: return .oriFast
        case .maxOri: return .ori
        case .compatibleZip: return .zip
        case .devSourceClean: return .zip
        case .privateVault: return .ori
        }
    }

    public var level: OriLevel {
        switch self {
        case .fastOri: return .fast
        case .maxOri: return .max
        case .compatibleZip: return .balanced
        case .devSourceClean: return .balanced
        case .privateVault: return .balanced
        }
    }

    public var exclusionFilter: ArchiveExclusionFilter {
        switch self {
        case .devSourceClean: return .devClean
        default: return .default
        }
    }

    public var requiresPassword: Bool {
        self == .privateVault
    }

    public var displayName: String {
        switch self {
        case .fastOri: return "极速 .ori"
        case .maxOri: return "极致 .ori"
        case .compatibleZip: return "跨平台 .zip"
        case .devSourceClean: return "源码清理包"
        case .privateVault: return "加密私密包"
        }
    }

    public var displayNameEN: String {
        switch self {
        case .fastOri: return "Fast .ori"
        case .maxOri: return "Max .ori"
        case .compatibleZip: return "Compatible .zip"
        case .devSourceClean: return "Clean Source"
        case .privateVault: return "Private Vault"
        }
    }

    public var summary: String {
        switch self {
        case .fastOri: return "LZ4 多核极速打包，适合大文件秒级归档"
        case .maxOri: return "OriZ 极限压缩率 + 随机索引目录"
        case .compatibleZip: return "标准 UTF-8 ZIP，Windows / macOS 通用"
        case .devSourceClean: return "自动剔除 .git / node_modules / .build / .DS_Store"
        case .privateVault: return "AES-256-GCM 认证加密 .oriv 保险箱"
        }
    }

    public var summaryEN: String {
        switch self {
        case .fastOri: return "Multi-core LZ4 speed for large folders"
        case .maxOri: return "Maximum OriZ ratio with random-access TOC"
        case .compatibleZip: return "Standard UTF-8 ZIP for macOS & Windows"
        case .devSourceClean: return "Excludes .git, node_modules, .build & .DS_Store"
        case .privateVault: return "AES-256-GCM authenticated .oriv vault"
        }
    }

    public var symbolName: String {
        switch self {
        case .fastOri: return "bolt.fill"
        case .maxOri: return "arrow.down.right.and.arrow.up.left"
        case .compatibleZip: return "archivebox"
        case .devSourceClean: return "chevron.left.forwardslash.chevron.right"
        case .privateVault: return "lock.shield"
        }
    }
}

/// Optional automatic post-operation action executed after compression or extraction finishes.
public enum OripackPostAction: String, CaseIterable, Sendable, Identifiable {
    case none
    case revealInFinder
    case moveSourceToTrash
    case deleteArchiveAfterExtract

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .none: return "仅通知"
        case .revealInFinder: return "在访达中显示"
        case .moveSourceToTrash: return "源文件移至废纸篓"
        case .deleteArchiveAfterExtract: return "解压后移除原压缩包"
        }
    }

    public var displayNameEN: String {
        switch self {
        case .none: return "Notify only"
        case .revealInFinder: return "Reveal in Finder"
        case .moveSourceToTrash: return "Move source to Trash"
        case .deleteArchiveAfterExtract: return "Trash archive after extract"
        }
    }

    /// Executes `action` safely on macOS without requiring AppKit.
    public static func perform(
        _ action: OripackPostAction,
        sourceURLs: [URL],
        outputURL: URL
    ) {
        let fm = FileManager.default
        switch action {
        case .none:
            return
        case .revealInFinder:
            DispatchQueue.global(qos: .utility).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
                proc.arguments = ["-R", outputURL.path]
                proc.standardOutput = Pipe()
                proc.standardError = Pipe()
                try? proc.run()
            }
        case .moveSourceToTrash, .deleteArchiveAfterExtract:
            for src in sourceURLs {
                guard src.standardizedFileURL != outputURL.standardizedFileURL else { continue }
                guard fm.fileExists(atPath: src.path) else { continue }
                var trashed: NSURL?
                if (try? fm.trashItem(at: src, resultingItemURL: &trashed)) == nil {
                    try? fm.removeItem(at: src)
                }
            }
        }
    }
}

// MARK: - 6. Zero-Extract Archive Analyzer & Bomb Risk Detector

/// Instant zero-extract health, encoding, encryption, and archive-bomb risk report.
public struct ArchiveAnalysisReport: Sendable {
    public let url: URL
    public let format: String
    public let entryCount: Int
    public let totalUncompressedBytes: Int64
    public let archiveSizeBytes: Int64
    public let compressionRatio: Double
    public let expansionFactor: Double
    public let isArchiveBombRisk: Bool
    public let bombRiskReason: String?
    public let isEncrypted: Bool
    public let isSplitVolume: Bool
    public let volumeCount: Int
    public let detectedEncoding: ZipFilenameEncoding

    public init(
        url: URL,
        format: String,
        entryCount: Int,
        totalUncompressedBytes: Int64,
        archiveSizeBytes: Int64,
        compressionRatio: Double,
        expansionFactor: Double,
        isArchiveBombRisk: Bool,
        bombRiskReason: String?,
        isEncrypted: Bool,
        isSplitVolume: Bool,
        volumeCount: Int,
        detectedEncoding: ZipFilenameEncoding
    ) {
        self.url = url
        self.format = format
        self.entryCount = entryCount
        self.totalUncompressedBytes = totalUncompressedBytes
        self.archiveSizeBytes = archiveSizeBytes
        self.compressionRatio = compressionRatio
        self.expansionFactor = expansionFactor
        self.isArchiveBombRisk = isArchiveBombRisk
        self.bombRiskReason = bombRiskReason
        self.isEncrypted = isEncrypted
        self.isSplitVolume = isSplitVolume
        self.volumeCount = volumeCount
        self.detectedEncoding = detectedEncoding
    }
}

/// Instant zero-extract health & archive-bomb analyzer.
public enum OripackArchiveAnalyzer {

    /// Inspects an archive's headers/TOC without extracting to disk, reporting metrics and bomb risk.
    public static func analyze(
        url: URL,
        encoding: ZipFilenameEncoding = .auto
    ) throws -> ArchiveAnalysisReport {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else {
            throw ArchiveError.ioError("File does not exist: \(url.path)")
        }

        let isSplit = OripackSplitter.isSplitVolume(url: url)
        let volumes = isSplit ? OripackSplitter.discoverVolumes(for: url) : [url]
        let volumeCount = max(1, volumes.count)
        let archiveSizeBytes: Int64 = volumes.reduce(0) { sum, vol in
            let sz = ((try? fm.attributesOfItem(atPath: vol.path)[.size]) as? NSNumber)?.int64Value ?? 0
            return sum + sz
        }

        // Encrypted .oriv vault
        if OripackVault.isEncryptedVault(url: url) || url.lastPathComponent.lowercased().hasSuffix(".\(OripackVault.fileExtension)") {
            return ArchiveAnalysisReport(
                url: url,
                format: "ORIV",
                entryCount: 0,
                totalUncompressedBytes: 0,
                archiveSizeBytes: archiveSizeBytes,
                compressionRatio: 1.0,
                expansionFactor: 1.0,
                isArchiveBombRisk: false,
                bombRiskReason: nil,
                isEncrypted: true,
                isSplitVolume: isSplit,
                volumeCount: volumeCount,
                detectedEncoding: .utf8
            )
        }

        // Split volume inspection
        if isSplit {
            let baseFilename = OripackSplitter.baseArchiveFilename(for: url)
            // If reasonably sized (<= 128 MiB), inspect inner TOC in memory for full health metrics
            if archiveSizeBytes <= 128 * 1024 * 1024,
               let joined = try? OripackSplitter.joinToData(volumeURL: url) {
                return try analyzeInMemory(
                    data: joined.data,
                    url: url,
                    filename: baseFilename,
                    archiveSizeBytes: archiveSizeBytes,
                    isSplitVolume: true,
                    volumeCount: joined.volumeCount,
                    encoding: encoding
                )
            }
            return ArchiveAnalysisReport(
                url: url,
                format: "SPLIT",
                entryCount: 0,
                totalUncompressedBytes: 0,
                archiveSizeBytes: archiveSizeBytes,
                compressionRatio: 1.0,
                expansionFactor: 1.0,
                isArchiveBombRisk: false,
                bombRiskReason: nil,
                isEncrypted: false,
                isSplitVolume: true,
                volumeCount: volumeCount,
                detectedEncoding: .utf8
            )
        }

        let lower = url.lastPathComponent.lowercased()

        // Fast zero-extract disk TOC path for ZIP
        if lower.hasSuffix(".zip") {
            let entries = try ZipArchive.list(url: url, encoding: encoding, cleanMacMetadata: false)
            let totalUncomp = entries.reduce(Int64(0)) { $0 + Int64($1.uncompressedSize) }
            let detectedEnc = detectZipEncoding(entries: entries)
            let zipEncrypted = detectZipEncryptionFlag(url: url)
            let (bombRisk, bombReason) = evaluateBombRisk(
                entryCount: entries.count,
                paths: entries.map(\.path),
                totalUncompressedBytes: totalUncomp,
                archiveSizeBytes: archiveSizeBytes
            )
            let ratio = totalUncomp > 0 ? Double(archiveSizeBytes) / Double(totalUncomp) : 1.0
            let expansion = archiveSizeBytes > 0 ? Double(totalUncomp) / Double(archiveSizeBytes) : 1.0
            return ArchiveAnalysisReport(
                url: url,
                format: "ZIP",
                entryCount: entries.count,
                totalUncompressedBytes: totalUncomp,
                archiveSizeBytes: archiveSizeBytes,
                compressionRatio: ratio,
                expansionFactor: expansion,
                isArchiveBombRisk: bombRisk,
                bombRiskReason: bombReason,
                isEncrypted: zipEncrypted,
                isSplitVolume: false,
                volumeCount: 1,
                detectedEncoding: detectedEnc
            )
        }

        // Fast zero-extract disk TOC path for ORI
        if lower.hasSuffix(".ori") {
            let entries = try OriArchive.list(url: url, cleanMacMetadata: false)
            let totalUncomp = entries.reduce(Int64(0)) { $0 + Int64($1.uncompressedSize) }
            let (bombRisk, bombReason) = evaluateBombRisk(
                entryCount: entries.count,
                paths: entries.map(\.path),
                totalUncompressedBytes: totalUncomp,
                archiveSizeBytes: archiveSizeBytes
            )
            let ratio = totalUncomp > 0 ? Double(archiveSizeBytes) / Double(totalUncomp) : 1.0
            let expansion = archiveSizeBytes > 0 ? Double(totalUncomp) / Double(archiveSizeBytes) : 1.0
            return ArchiveAnalysisReport(
                url: url,
                format: "ORI",
                entryCount: entries.count,
                totalUncompressedBytes: totalUncomp,
                archiveSizeBytes: archiveSizeBytes,
                compressionRatio: ratio,
                expansionFactor: expansion,
                isArchiveBombRisk: bombRisk,
                bombRiskReason: bombReason,
                isEncrypted: false,
                isSplitVolume: false,
                volumeCount: 1,
                detectedEncoding: .utf8
            )
        }

        // Fallback to in-memory analysis for TAR / TAR.* / raw streams
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        return try analyzeInMemory(
            data: data,
            url: url,
            filename: url.lastPathComponent,
            archiveSizeBytes: archiveSizeBytes,
            isSplitVolume: false,
            volumeCount: 1,
            encoding: encoding
        )
    }

    // MARK: - Internal Analysis Helpers

    private static func analyzeInMemory(
        data: Data,
        url: URL,
        filename: String,
        archiveSizeBytes: Int64,
        isSplitVolume: Bool,
        volumeCount: Int,
        encoding: ZipFilenameEncoding
    ) throws -> ArchiveAnalysisReport {
        if OripackVault.isEncryptedVault(data: data) {
            return ArchiveAnalysisReport(
                url: url,
                format: "ORIV",
                entryCount: 0,
                totalUncompressedBytes: 0,
                archiveSizeBytes: archiveSizeBytes,
                compressionRatio: 1.0,
                expansionFactor: 1.0,
                isArchiveBombRisk: false,
                bombRiskReason: nil,
                isEncrypted: true,
                isSplitVolume: isSplitVolume,
                volumeCount: volumeCount,
                detectedEncoding: .utf8
            )
        }

        let lower = filename.lowercased()
        if lower.hasSuffix(".zip") {
            let entries = try ZipArchive.list(data: data, encoding: encoding, cleanMacMetadata: false)
            let totalUncomp = entries.reduce(Int64(0)) { $0 + Int64($1.uncompressedSize) }
            let detectedEnc = detectZipEncoding(entries: entries)
            let (bombRisk, bombReason) = evaluateBombRisk(
                entryCount: entries.count,
                paths: entries.map(\.path),
                totalUncompressedBytes: totalUncomp,
                archiveSizeBytes: archiveSizeBytes
            )
            let ratio = totalUncomp > 0 ? Double(archiveSizeBytes) / Double(totalUncomp) : 1.0
            let expansion = archiveSizeBytes > 0 ? Double(totalUncomp) / Double(archiveSizeBytes) : 1.0
            return ArchiveAnalysisReport(
                url: url,
                format: "ZIP",
                entryCount: entries.count,
                totalUncompressedBytes: totalUncomp,
                archiveSizeBytes: archiveSizeBytes,
                compressionRatio: ratio,
                expansionFactor: expansion,
                isArchiveBombRisk: bombRisk,
                bombRiskReason: bombReason,
                isEncrypted: false,
                isSplitVolume: isSplitVolume,
                volumeCount: volumeCount,
                detectedEncoding: detectedEnc
            )
        }

        if lower.hasSuffix(".ori") {
            let entries = try OriArchive.list(data: data, cleanMacMetadata: false)
            let totalUncomp = entries.reduce(Int64(0)) { $0 + Int64($1.uncompressedSize) }
            let (bombRisk, bombReason) = evaluateBombRisk(
                entryCount: entries.count,
                paths: entries.map(\.path),
                totalUncompressedBytes: totalUncomp,
                archiveSizeBytes: archiveSizeBytes
            )
            let ratio = totalUncomp > 0 ? Double(archiveSizeBytes) / Double(totalUncomp) : 1.0
            let expansion = archiveSizeBytes > 0 ? Double(totalUncomp) / Double(archiveSizeBytes) : 1.0
            return ArchiveAnalysisReport(
                url: url,
                format: "ORI",
                entryCount: entries.count,
                totalUncompressedBytes: totalUncomp,
                archiveSizeBytes: archiveSizeBytes,
                compressionRatio: ratio,
                expansionFactor: expansion,
                isArchiveBombRisk: bombRisk,
                bombRiskReason: bombReason,
                isEncrypted: false,
                isSplitVolume: isSplitVolume,
                volumeCount: volumeCount,
                detectedEncoding: .utf8
            )
        }

        let tarComp: TarCompression?
        if lower.hasSuffix(".tar.gz") || lower.hasSuffix(".tgz") { tarComp = .gzip }
        else if lower.hasSuffix(".tar.lz4") { tarComp = .lz4 }
        else if lower.hasSuffix(".tar.oriz") { tarComp = .oriz }
        else if lower.hasSuffix(".tar.oribwt") { tarComp = .oribwt }
        else if lower.hasSuffix(".tar") { tarComp = TarCompression.none }
        else { tarComp = nil }

        if let tarComp {
            let entries = try TarArchive.list(data: data, compression: tarComp, cleanMacMetadata: false)
            let totalUncomp = entries.reduce(Int64(0)) { $0 + Int64($1.size) }
            let (bombRisk, bombReason) = evaluateBombRisk(
                entryCount: entries.count,
                paths: entries.map(\.path),
                totalUncompressedBytes: totalUncomp,
                archiveSizeBytes: archiveSizeBytes
            )
            let ratio = totalUncomp > 0 ? Double(archiveSizeBytes) / Double(totalUncomp) : 1.0
            let expansion = archiveSizeBytes > 0 ? Double(totalUncomp) / Double(archiveSizeBytes) : 1.0
            return ArchiveAnalysisReport(
                url: url,
                format: tarComp.fileExtension.uppercased(),
                entryCount: entries.count,
                totalUncompressedBytes: totalUncomp,
                archiveSizeBytes: archiveSizeBytes,
                compressionRatio: ratio,
                expansionFactor: expansion,
                isArchiveBombRisk: bombRisk,
                bombRiskReason: bombReason,
                isEncrypted: false,
                isSplitVolume: isSplitVolume,
                volumeCount: volumeCount,
                detectedEncoding: .utf8
            )
        }

        throw ArchiveError.invalidFormat("Unsupported archive format for analysis: \(filename)")
    }

    internal static func evaluateBombRisk(
        entryCount: Int,
        paths: [String],
        totalUncompressedBytes: Int64,
        archiveSizeBytes: Int64
    ) -> (Bool, String?) {
        // 1. Path traversal check
        for p in paths {
            if (try? MacMetadataFilter.sanitizeRelativePath(p)) == nil {
                return (true, "检测到路径穿越条目：\(p)")
            }
        }

        // 2. Entry count explosion check
        if entryCount > 100_000 {
            return (true, "归档包含异常数量的条目（\(entryCount) 项）")
        }

        // 3. Absolute huge uncompressed payload (> 50 GiB)
        let fiftyGiB: Int64 = 50 * 1024 * 1024 * 1024
        if totalUncompressedBytes > fiftyGiB {
            return (true, "预计解压总体积超过 50 GiB")
        }

        // 4. Compression bomb expansion ratio check
        let safeArchiveSize = max(Int64(1), archiveSizeBytes)
        let expansion = Double(totalUncompressedBytes) / Double(safeArchiveSize)

        if expansion >= 100.0 && totalUncompressedBytes >= 100 * 1024 * 1024 {
            return (true, String(format: "疑似解压炸弹：膨胀比 %.0fx，预计展开 %.1f MB", expansion, Double(totalUncompressedBytes) / (1024.0 * 1024.0)))
        }
        if expansion >= 1000.0 && totalUncompressedBytes >= 10 * 1024 * 1024 {
            return (true, String(format: "疑似解压炸弹：极端膨胀比 %.0fx，预计展开 %.1f MB", expansion, Double(totalUncompressedBytes) / (1024.0 * 1024.0)))
        }

        return (false, nil)
    }

    private static func detectZipEncoding(entries: [ZipEntry]) -> ZipFilenameEncoding {
        let nonUTF8Entries = entries.filter { entry in
            if entry.utf8Flag { return false }
            return entry.rawPathData.contains(where: { $0 >= 0x80 })
        }
        if nonUTF8Entries.isEmpty {
            return .utf8
        }
        // Check if all non-ASCII raw names are valid UTF-8
        if nonUTF8Entries.allSatisfy({ String(data: $0.rawPathData, encoding: .utf8) != nil }) {
            return .utf8
        }
        // Score CJK candidate encodings
        let candidates: [(ZipFilenameEncoding, CFStringEncodings)] = [
            (.gbk, .GB_18030_2000),
            (.shiftJIS, .dosJapanese),
            (.big5, .big5),
            (.eucKR, .EUC_KR)
        ]
        for (enc, cfEnc) in candidates {
            let nsEnc = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(cfEnc.rawValue))
            let strEnc = String.Encoding(rawValue: nsEnc)
            if nonUTF8Entries.allSatisfy({ String(data: $0.rawPathData, encoding: strEnc) != nil }) {
                return enc
            }
        }
        return .auto
    }

    private static func detectZipEncryptionFlag(url: URL) -> Bool {
        // Peek Local File Header general purpose bit 0 (0x0001 = traditional/AES encrypted)
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 30), head.count >= 10 else { return false }
        guard head.readUInt32LE(at: 0) == 0x04034B50 else { return false }
        let flags = head.readUInt16LE(at: 6)
        return (flags & 0x0001) != 0
    }
}

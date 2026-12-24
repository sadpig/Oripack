import Foundation
import OripackSwift

/// Extraction target strategy for headless right-click / CLI extraction.
public enum ExtractDestinationMode: String, Sendable {
    case smart
    case subfolder
    case here
}

/// Supported target formats for headless right-click / CLI compression.
public enum QuickCompressFormat: String, Sendable, CaseIterable {
    case zip
    case ori
    case oriFast = "ori-fast"
    case tarGz = "tar.gz"
    case tarLz4 = "tar.lz4"

    public var fileExtension: String {
        switch self {
        case .zip: return "zip"
        case .ori, .oriFast: return "ori"
        case .tarGz: return "tar.gz"
        case .tarLz4: return "tar.lz4"
        }
    }
}

/// Result metrics from a headless compress or extract operation.
public struct QuickActionResult: Sendable {
    public let outputURL: URL
    public let inputBytes: Int64
    public let outputBytes: Int64
    public let entryCount: Int
    public let elapsedSeconds: Double

    public var throughputMBps: Double {
        let referenceBytes = max(inputBytes, outputBytes)
        let mb = Double(max(1, referenceBytes)) / (1024.0 * 1024.0)
        return mb / max(0.0001, elapsedSeconds)
    }

    public var savedPercent: Double {
        guard inputBytes > 0 else { return 0 }
        let ratio = Double(outputBytes) / Double(inputBytes)
        return max(0, (1.0 - ratio) * 100.0)
    }
}

/// Headless, zero-UI compression and extraction engine shared by FinderSync, CLI, Quick Actions, and OripackApp.
public enum OripackQuickActions {
    private static let supportedArchiveExtensions = [
        ".tar.gz", ".tar.lz4", ".tar.oriz", ".tar.oribwt", ".tar.zst", ".tar.bz2", ".tar.xz",
        ".tar.lz", ".tar.br", ".tar.lrz", ".tar.sz", ".tar.snappy",
        ".tgz", ".tzst", ".tbz2", ".tbz", ".txz", ".tlz",
        ".oriv", ".ori", ".zip", ".7z", ".tar", ".aar", ".wim", ".dmg", ".iso",
        ".zst", ".zstd", ".gz", ".bz2", ".xz", ".lz", ".lz4", ".br", ".lrz", ".sz", ".snappy",
        ".oriz", ".oribwt"
    ]

    private static let inspectableArchiveExtensions = [
        ".tar.gz", ".tar.lz4", ".tar.oriz", ".tar.oribwt", ".tar.zst", ".tar.bz2", ".tar.xz",
        ".tar.lz", ".tar.br", ".tar.lrz", ".tar.sz", ".tar.snappy",
        ".tgz", ".tzst", ".tbz2", ".tbz", ".txz", ".tlz",
        ".oriv", ".zip", ".ori", ".7z", ".tar", ".aar", ".wim", ".iso"
    ]

    public static func isSupportedArchive(url: URL) -> Bool {
        let lower = url.lastPathComponent.lowercased()
        if supportedArchiveExtensions.contains(where: { lower.hasSuffix($0) }) {
            return true
        }
        if OripackSplitter.isSplitVolume(url: url) {
            let baseLower = OripackSplitter.baseArchiveFilename(for: url).lowercased()
            return supportedArchiveExtensions.contains { baseLower.hasSuffix($0) }
        }
        return false
    }

    public static func isInspectableArchive(url: URL) -> Bool {
        let lower = url.lastPathComponent.lowercased()
        if inspectableArchiveExtensions.contains(where: { lower.hasSuffix($0) }) {
            return true
        }
        if OripackSplitter.isSplitVolume(url: url) {
            let baseLower = OripackSplitter.baseArchiveFilename(for: url).lowercased()
            return inspectableArchiveExtensions.contains { baseLower.hasSuffix($0) }
        }
        return false
    }

    public static func stripArchiveExtension(filename: String) -> String {
        var working = filename
        let tempURL = URL(fileURLWithPath: working)
        if OripackSplitter.isSplitVolume(url: tempURL) {
            working = OripackSplitter.baseArchiveFilename(for: tempURL)
        }
        let lower = working.lowercased()
        let compound = [
            ".tar.gz", ".tar.lz4", ".tar.oriz", ".tar.oribwt", ".tar.zst", ".tar.bz2",
            ".tar.xz", ".tar.lz", ".tar.br", ".tar.lrz", ".tar.sz", ".tar.snappy",
            ".tgz", ".tzst", ".tbz2", ".tbz", ".txz", ".tlz"
        ]
        for ext in compound where lower.hasSuffix(ext) {
            let stripped = String(working.dropLast(ext.count))
            return stripped.isEmpty ? working : stripped
        }
        let single = [
            ".oriv", ".ori", ".zip", ".7z", ".tar", ".aar", ".wim", ".dmg", ".iso",
            ".zst", ".zstd", ".gz", ".bz2", ".xz", ".lz", ".lz4", ".br", ".lrz",
            ".sz", ".snappy", ".oriz", ".oribwt"
        ]
        for ext in single where lower.hasSuffix(ext) {
            let stripped = String(working.dropLast(ext.count))
            return stripped.isEmpty ? working : stripped
        }
        return working
    }

    /// Returns a collision-free URL in `directory` by appending ` 2`, ` 3`, ... when needed.
    public static func uniqueOutputURL(in directory: URL, baseName: String, extension ext: String?) -> URL {
        let fm = FileManager.default
        let cleanBase = baseName.isEmpty ? "Oripack_Output" : baseName

        func candidateURL(suffix: String) -> URL {
            if let ext, !ext.isEmpty {
                return directory.appendingPathComponent("\(cleanBase)\(suffix).\(ext)")
            } else {
                return directory.appendingPathComponent("\(cleanBase)\(suffix)")
            }
        }

        let initial = candidateURL(suffix: "")
        if !fm.fileExists(atPath: initial.path) {
            return initial
        }

        var index = 2
        while true {
            let candidate = candidateURL(suffix: " \(index)")
            if !fm.fileExists(atPath: candidate.path) {
                return candidate
            }
            index += 1
        }
    }

    // MARK: - Headless Extract

    public static func extract(
        archiveURL: URL,
        mode: ExtractDestinationMode = .subfolder,
        encoding: ZipFilenameEncoding = .auto,
        cleanMacMetadata: Bool = true,
        password: String? = nil,
        postAction: OripackPostAction = .none
    ) throws -> QuickActionResult {
        let start = DispatchTime.now().uptimeNanoseconds
        let parentDir = archiveURL.deletingLastPathComponent()

        // 1. Auto-reassemble multi-volume split archives (.001, .002, ...)
        if OripackSplitter.isSplitVolume(url: archiveURL) {
            let volumes = OripackSplitter.discoverVolumes(for: archiveURL)
            let joined = try OripackSplitter.joinToData(volumeURL: archiveURL)
            let effectiveData: Data
            let effectiveName: String
            if OripackVault.isEncryptedVault(data: joined.data) {
                guard let pwd = password, !pwd.isEmpty else {
                    throw OripackVaultError.emptyPassword
                }
                effectiveData = try OripackVault.decrypt(data: joined.data, password: pwd)
                let baseStem = stripArchiveExtension(filename: joined.baseFilename)
                if let fmt = OripackVault.detectInnerArchiveFormat(data: effectiveData) {
                    effectiveName = "\(baseStem).\(fmt.fileExtension)"
                } else {
                    let outURL = uniqueOutputURL(in: parentDir, baseName: baseStem, extension: nil)
                    try effectiveData.write(to: outURL, options: .atomic)
                    if postAction != .none {
                        OripackPostAction.perform(postAction, sourceURLs: volumes, outputURL: outURL)
                    }
                    let elapsed = max(0.0001, Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000_000.0)
                    return QuickActionResult(
                        outputURL: outURL,
                        inputBytes: Int64(joined.data.count),
                        outputBytes: Int64(effectiveData.count),
                        entryCount: 1,
                        elapsedSeconds: elapsed
                    )
                }
            } else {
                effectiveData = joined.data
                effectiveName = joined.baseFilename
            }

            let res = try extractFromMemory(
                data: effectiveData,
                archiveFilename: effectiveName,
                parentDir: parentDir,
                mode: mode,
                encoding: encoding,
                cleanMacMetadata: cleanMacMetadata,
                inputSizeOverride: Int64(joined.data.count),
                startTimeNanos: start
            )
            if postAction != .none {
                OripackPostAction.perform(postAction, sourceURLs: volumes, outputURL: res.outputURL)
            }
            return res
        }

        // 2. Encrypted .oriv vault
        if OripackVault.isEncryptedVault(url: archiveURL) || archiveURL.lastPathComponent.lowercased().hasSuffix(".\(OripackVault.fileExtension)") {
            guard let pwd = password, !pwd.isEmpty else {
                throw OripackVaultError.emptyPassword
            }
            return try OripackVault.extractEncrypted(
                url: archiveURL,
                password: pwd,
                mode: mode,
                encoding: encoding,
                cleanMacMetadata: cleanMacMetadata,
                postAction: postAction
            )
        }

        // 3. Extended Keka-parity formats (.7z, .aar, .wim, .dmg, .iso, .zst, .bz2, .xz, .lz, .br, .lrz, .sz)
        let extBase = stripArchiveExtension(filename: archiveURL.lastPathComponent)
        let extDest: URL
        switch mode {
        case .here:
            extDest = parentDir
        case .subfolder, .smart:
            extDest = uniqueOutputURL(in: parentDir, baseName: extBase, extension: nil)
        }
        if let extOutcome = try OripackExtendedEngine.extractExtended(
            archiveURL: archiveURL,
            to: extDest,
            cleanMacMetadata: cleanMacMetadata
        ) {
            let inSize = (try? FileManager.default.attributesOfItem(atPath: archiveURL.path)[.size] as? NSNumber)?.int64Value ?? 0
            if postAction != .none {
                OripackPostAction.perform(postAction, sourceURLs: [archiveURL], outputURL: extDest)
            }
            let elapsed = max(0.0001, Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000_000.0)
            return QuickActionResult(
                outputURL: extDest,
                inputBytes: inSize,
                outputBytes: extOutcome.extractedBytes,
                entryCount: extOutcome.entryCount,
                elapsedSeconds: elapsed
            )
        }

        // 4. Standard single-file archive (.zip, .ori, .tar.*, .gz, .lz4, .oriz, .oribwt)
        let data = try Data(contentsOf: archiveURL, options: .mappedIfSafe)
        let res = try extractFromMemory(
            data: data,
            archiveFilename: archiveURL.lastPathComponent,
            parentDir: parentDir,
            mode: mode,
            encoding: encoding,
            cleanMacMetadata: cleanMacMetadata,
            inputSizeOverride: Int64(data.count),
            startTimeNanos: start
        )
        if postAction != .none {
            OripackPostAction.perform(postAction, sourceURLs: [archiveURL], outputURL: res.outputURL)
        }
        return res
    }

    internal static func extractFromMemory(
        data: Data,
        archiveFilename: String,
        parentDir: URL,
        mode: ExtractDestinationMode,
        encoding: ZipFilenameEncoding,
        cleanMacMetadata: Bool,
        inputSizeOverride: Int64? = nil,
        startTimeNanos: UInt64 = DispatchTime.now().uptimeNanoseconds
    ) throws -> QuickActionResult {
        let lower = archiveFilename.lowercased()
        let baseName = stripArchiveExtension(filename: archiveFilename)
        let reportedInputBytes = inputSizeOverride ?? Int64(data.count)

        // Single-stream raw codecs (.gz, .lz4, .oriz, .oribwt)
        if detectTarCompression(filename: lower) == nil,
           let rawCodec = detectSingleStreamCodec(filename: lower) {
            let threads = OripackEngine.defaultThreadCount
            let decoded = try OripackEngine.decompress(data, codec: rawCodec, threads: threads)
            let outURL = uniqueOutputURL(in: parentDir, baseName: baseName, extension: nil)
            try decoded.data.write(to: outURL, options: .atomic)
            let elapsed = max(0.0001, Double(DispatchTime.now().uptimeNanoseconds - startTimeNanos) / 1_000_000_000.0)
            return QuickActionResult(
                outputURL: outURL,
                inputBytes: reportedInputBytes,
                outputBytes: Int64(decoded.data.count),
                entryCount: 1,
                elapsedSeconds: elapsed
            )
        }

        // Inspect top-level entry names to decide smart destination
        let topLevelNames: Set<String>
        if lower.hasSuffix(".zip") {
            let entries = try ZipArchive.list(data: data, encoding: encoding, cleanMacMetadata: cleanMacMetadata)
            topLevelNames = uniqueTopLevelComponents(entries.map(\.path))
        } else if lower.hasSuffix(".ori") {
            let entries = try OriArchive.list(data: data, cleanMacMetadata: cleanMacMetadata)
            topLevelNames = uniqueTopLevelComponents(entries.map(\.path))
        } else if let tarComp = detectTarCompression(filename: lower) {
            let entries = try TarArchive.list(data: data, compression: tarComp, cleanMacMetadata: cleanMacMetadata)
            topLevelNames = uniqueTopLevelComponents(entries.map(\.path))
        } else {
            throw ArchiveError.invalidFormat("Unsupported archive extension: \(archiveFilename)")
        }

        let destDir: URL
        let reportedOutputURL: URL
        switch mode {
        case .here:
            destDir = parentDir
            reportedOutputURL = (topLevelNames.count == 1)
                ? parentDir.appendingPathComponent(topLevelNames.first!)
                : parentDir
        case .subfolder:
            // Extract into a folder named after the archive stem; avoid foo/foo double-nesting
            // when the archive already contains a single root folder with the exact same name.
            if topLevelNames.count == 1,
               let singleTop = topLevelNames.first,
               singleTop == baseName {
                let directTarget = parentDir.appendingPathComponent(singleTop)
                if !FileManager.default.fileExists(atPath: directTarget.path) {
                    destDir = parentDir
                    reportedOutputURL = directTarget
                } else {
                    destDir = uniqueOutputURL(in: parentDir, baseName: baseName, extension: nil)
                    try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
                    reportedOutputURL = destDir
                }
            } else {
                destDir = uniqueOutputURL(in: parentDir, baseName: baseName, extension: nil)
                try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
                reportedOutputURL = destDir
            }
        case .smart:
            if topLevelNames.count == 1, let singleTop = topLevelNames.first {
                let directTarget = parentDir.appendingPathComponent(singleTop)
                if !FileManager.default.fileExists(atPath: directTarget.path) {
                    destDir = parentDir
                    reportedOutputURL = directTarget
                } else {
                    destDir = uniqueOutputURL(in: parentDir, baseName: baseName, extension: nil)
                    try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
                    reportedOutputURL = destDir
                }
            } else {
                destDir = uniqueOutputURL(in: parentDir, baseName: baseName, extension: nil)
                try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
                reportedOutputURL = destDir
            }
        }

        var extractedBytes: Int64 = 0
        var entryCount = 0

        if lower.hasSuffix(".zip") {
            let entries = try ZipArchive.extractAll(
                from: data,
                to: destDir,
                encoding: encoding,
                cleanMacMetadata: cleanMacMetadata
            )
            entryCount = entries.count
            extractedBytes = entries.reduce(0) { $0 + Int64($1.uncompressedSize) }
        } else if lower.hasSuffix(".ori") {
            let entries = try OriArchive.extractAll(
                from: data,
                to: destDir,
                cleanMacMetadata: cleanMacMetadata
            )
            entryCount = entries.count
            extractedBytes = entries.reduce(0) { $0 + Int64($1.uncompressedSize) }
        } else if let tarComp = detectTarCompression(filename: lower) {
            let entries = try TarArchive.extractAll(
                from: data,
                to: destDir,
                compression: tarComp,
                cleanMacMetadata: cleanMacMetadata
            )
            entryCount = entries.count
            extractedBytes = entries.reduce(0) { $0 + Int64($1.size) }
        }

        let elapsed = max(0.0001, Double(DispatchTime.now().uptimeNanoseconds - startTimeNanos) / 1_000_000_000.0)
        return QuickActionResult(
            outputURL: reportedOutputURL,
            inputBytes: reportedInputBytes,
            outputBytes: extractedBytes,
            entryCount: entryCount,
            elapsedSeconds: elapsed
        )
    }

    // MARK: - Headless Compress

    public static func compress(
        urls: [URL],
        format: QuickCompressFormat,
        level: OriLevel = .balanced,
        cleanMacMetadata: Bool = true
    ) throws -> QuickActionResult {
        let filter: ArchiveExclusionFilter = cleanMacMetadata ? .default : .none
        return try compress(
            urls: urls,
            format: format,
            level: level,
            exclusionFilter: filter,
            password: nil,
            volumeSizeBytes: nil,
            postAction: .none
        )
    }

    /// Enhanced v2.0 headless compress supporting smart exclusion filters, AES-256-GCM encryption, split volumes, and post-actions.
    public static func compress(
        urls: [URL],
        format: QuickCompressFormat,
        level: OriLevel = .balanced,
        exclusionFilter: ArchiveExclusionFilter,
        password: String? = nil,
        volumeSizeBytes: Int64? = nil,
        postAction: OripackPostAction = .none
    ) throws -> QuickActionResult {
        if let pwd = password, !pwd.isEmpty {
            let res = try OripackVault.compressEncrypted(
                urls: urls,
                format: format,
                password: pwd,
                level: level,
                exclusionFilter: exclusionFilter,
                postAction: .none
            )
            var finalOutputURL = res.outputURL
            if let volSize = volumeSizeBytes, volSize > 0, res.outputBytes > volSize {
                let volumes = try OripackSplitter.split(fileURL: res.outputURL, volumeSizeBytes: volSize, deleteOriginal: true)
                if let firstVol = volumes.first {
                    finalOutputURL = firstVol
                }
            }
            if postAction != .none {
                OripackPostAction.perform(postAction, sourceURLs: urls, outputURL: finalOutputURL)
            }
            return QuickActionResult(
                outputURL: finalOutputURL,
                inputBytes: res.inputBytes,
                outputBytes: res.outputBytes,
                entryCount: res.entryCount,
                elapsedSeconds: res.elapsedSeconds
            )
        }

        guard let first = urls.first else {
            throw ArchiveError.ioError("No input files provided for compression.")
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
            baseName = (parentName.isEmpty || parentName == "/") ? "折匣归档" : parentName
        }

        let destURL = uniqueOutputURL(in: parentDir, baseName: baseName, extension: format.fileExtension)

        var inputItems: [ArchiveInputItem] = []
        for url in urls {
            let collected = try ArchiveInputItem.collectFiltered(from: url, filter: exclusionFilter)
            inputItems.append(contentsOf: collected)
        }
        let rawTotal = inputItems.reduce(0) { $0 + Int64($1.data.count) }
        let cleanMac = exclusionFilter.presets.contains(.macMetadata)

        let archiveData: Data
        switch format {
        case .zip:
            archiveData = try ZipArchive.create(
                items: inputItems,
                method: .deflate,
                level: level,
                cleanMacMetadata: cleanMac
            )
        case .ori:
            archiveData = try OriArchive.create(
                items: inputItems,
                codec: .oriz,
                level: level,
                blockSize: 1_048_576,
                cleanMacMetadata: cleanMac
            )
        case .oriFast:
            archiveData = try OriArchive.create(
                items: inputItems,
                codec: .lz4,
                level: level,
                blockSize: 1_048_576,
                cleanMacMetadata: cleanMac
            )
        case .tarGz:
            archiveData = try TarArchive.create(
                items: inputItems,
                compression: .gzip,
                level: level,
                cleanMacMetadata: cleanMac
            )
        case .tarLz4:
            archiveData = try TarArchive.create(
                items: inputItems,
                compression: .lz4,
                level: level,
                cleanMacMetadata: cleanMac
            )
        }

        try archiveData.write(to: destURL, options: .atomic)
        var finalOutputURL = destURL
        if let volSize = volumeSizeBytes, volSize > 0, Int64(archiveData.count) > volSize {
            let volumes = try OripackSplitter.split(fileURL: destURL, volumeSizeBytes: volSize, deleteOriginal: true)
            if let firstVol = volumes.first {
                finalOutputURL = firstVol
            }
        }

        if postAction != .none {
            OripackPostAction.perform(postAction, sourceURLs: urls, outputURL: finalOutputURL)
        }

        let elapsed = max(0.0001, Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000_000.0)
        return QuickActionResult(
            outputURL: finalOutputURL,
            inputBytes: rawTotal,
            outputBytes: Int64(archiveData.count),
            entryCount: inputItems.count,
            elapsedSeconds: elapsed
        )
    }

    /// Headless compression supporting all 17 OripackFormatKind formats (full Keka 16-format parity + ORI).
    public static func compress(
        urls: [URL],
        formatKind: OripackFormatKind,
        level: OriLevel = .balanced,
        oriCodec: OriCodec = .oriz,
        cleanMacMetadata: Bool = true,
        exclusionFilter: ArchiveExclusionFilter? = nil,
        password: String? = nil,
        volumeSizeBytes: Int64? = nil,
        postAction: OripackPostAction = .none
    ) throws -> QuickActionResult {
        guard let firstURL = urls.first else {
            throw ArchiveError.ioError("No input paths specified")
        }
        let start = DispatchTime.now().uptimeNanoseconds
        let parentDir = firstURL.deletingLastPathComponent()
        let baseName: String = urls.count == 1
            ? firstURL.deletingPathExtension().lastPathComponent
            : (parentDir.lastPathComponent.isEmpty ? "Oripack_Archive" : parentDir.lastPathComponent)

        let effectiveExt = (password?.isEmpty == false)
            ? "\(formatKind.archiveExtension).\(OripackVault.fileExtension)"
            : formatKind.archiveExtension
        let destURL = uniqueOutputURL(in: parentDir, baseName: baseName, extension: effectiveExt)

        let rawOutURL: URL
        if let pwd = password, !pwd.isEmpty {
            rawOutURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("oripack_enc_\(UUID().uuidString).\(formatKind.archiveExtension)")
        } else {
            rawOutURL = destURL
        }
        defer {
            if rawOutURL != destURL {
                try? FileManager.default.removeItem(at: rawOutURL)
            }
        }

        let metrics = try OripackExtendedEngine.compress(
            urls: urls,
            format: formatKind,
            to: rawOutURL,
            level: level,
            oriCodec: oriCodec,
            cleanMacMetadata: cleanMacMetadata,
            exclusionFilter: exclusionFilter
        )

        var finalBytes = metrics.outputBytes
        if let pwd = password, !pwd.isEmpty {
            let plain = try Data(contentsOf: rawOutURL, options: .mappedIfSafe)
            let encrypted = try OripackVault.encrypt(data: plain, password: pwd)
            try encrypted.write(to: destURL, options: [])
            finalBytes = Int64(encrypted.count)
        }

        var finalOutputURL = destURL
        if let volSize = volumeSizeBytes, volSize > 0, finalBytes > volSize {
            let volumes = try OripackSplitter.split(fileURL: destURL, volumeSizeBytes: volSize, deleteOriginal: true)
            if let firstVol = volumes.first {
                finalOutputURL = firstVol
            }
        }

        if postAction != .none {
            OripackPostAction.perform(postAction, sourceURLs: urls, outputURL: finalOutputURL)
        }

        let elapsed = max(0.0001, Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000_000.0)
        return QuickActionResult(
            outputURL: finalOutputURL,
            inputBytes: metrics.inputBytes,
            outputBytes: finalBytes,
            entryCount: metrics.entryCount,
            elapsedSeconds: elapsed
        )
    }

    /// One-click preset compression combining format, effort level, exclusion filter, optional encryption, split volume, and post-action.
    public static func compress(
        urls: [URL],
        preset: OripackPreset,
        password: String? = nil,
        volumePreset: OripackVolumePreset = .none,
        postAction: OripackPostAction = .none
    ) throws -> QuickActionResult {
        if preset.requiresPassword {
            guard let pwd = password, !pwd.isEmpty else {
                throw OripackVaultError.emptyPassword
            }
            return try compress(
                urls: urls,
                format: preset.format,
                level: preset.level,
                exclusionFilter: preset.exclusionFilter,
                password: pwd,
                volumeSizeBytes: volumePreset.byteSize,
                postAction: postAction
            )
        }
        return try compress(
            urls: urls,
            format: preset.format,
            level: preset.level,
            exclusionFilter: preset.exclusionFilter,
            password: password,
            volumeSizeBytes: volumePreset.byteSize,
            postAction: postAction
        )
    }

    // MARK: - macOS Notification Helper

    public static func postUserNotification(title: String, message: String) {
        let escapedMsg = escapeAppleScript(message)
        let escapedTitle = escapeAppleScript(title)
        let script = "display notification \"\(escapedMsg)\" with title \"\(escapedTitle)\""

        DispatchQueue.global(qos: .utility).async {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            proc.arguments = ["-e", script]
            proc.standardOutput = Pipe()
            proc.standardError = Pipe()
            try? proc.run()
            proc.waitUntilExit()
        }
    }

    // MARK: - Private Helpers

    private static func escapeAppleScript(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: " ")
    }

    private static func uniqueTopLevelComponents(_ paths: [String]) -> Set<String> {
        var set = Set<String>()
        for raw in paths {
            let normalized = raw.replacingOccurrences(of: "\\", with: "/")
            if let first = normalized.split(separator: "/", omittingEmptySubsequences: true).first {
                set.insert(String(first))
            }
        }
        return set
    }

    private static func detectTarCompression(filename lower: String) -> TarCompression? {
        if lower.hasSuffix(".tar.gz") || lower.hasSuffix(".tgz") { return .gzip }
        if lower.hasSuffix(".tar.lz4") { return .lz4 }
        if lower.hasSuffix(".tar.oriz") { return .oriz }
        if lower.hasSuffix(".tar.oribwt") { return .oribwt }
        if lower.hasSuffix(".tar") { return TarCompression.none }
        return nil
    }

    private static func detectSingleStreamCodec(filename lower: String) -> OriCodec? {
        if lower.hasSuffix(".gz") { return .gzip }
        if lower.hasSuffix(".lz4") { return .lz4 }
        if lower.hasSuffix(".oriz") { return .oriz }
        if lower.hasSuffix(".oribwt") { return .oribwt }
        if lower.hasSuffix(".deflate") { return .deflate }
        return nil
    }
}

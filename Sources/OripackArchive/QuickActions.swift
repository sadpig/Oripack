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
        ".tar.gz", ".tar.lz4", ".tar.oriz", ".tar.oribwt", ".tgz",
        ".ori", ".zip", ".tar", ".gz", ".lz4", ".oriz", ".oribwt"
    ]

    private static let inspectableArchiveExtensions = [
        ".tar.gz", ".tar.lz4", ".tar.oriz", ".tar.oribwt", ".tgz",
        ".zip", ".ori", ".tar"
    ]

    public static func isSupportedArchive(url: URL) -> Bool {
        let lower = url.lastPathComponent.lowercased()
        return supportedArchiveExtensions.contains { lower.hasSuffix($0) }
    }

    public static func isInspectableArchive(url: URL) -> Bool {
        let lower = url.lastPathComponent.lowercased()
        return inspectableArchiveExtensions.contains { lower.hasSuffix($0) }
    }

    public static func stripArchiveExtension(filename: String) -> String {
        let lower = filename.lowercased()
        let compound = [".tar.gz", ".tar.lz4", ".tar.oriz", ".tar.oribwt", ".tgz"]
        for ext in compound where lower.hasSuffix(ext) {
            let stripped = String(filename.dropLast(ext.count))
            return stripped.isEmpty ? filename : stripped
        }
        let single = [".ori", ".zip", ".tar", ".gz", ".lz4", ".oriz", ".oribwt"]
        for ext in single where lower.hasSuffix(ext) {
            let stripped = String(filename.dropLast(ext.count))
            return stripped.isEmpty ? filename : stripped
        }
        return filename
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
        mode: ExtractDestinationMode = .smart,
        encoding: ZipFilenameEncoding = .auto,
        cleanMacMetadata: Bool = true
    ) throws -> QuickActionResult {
        let start = DispatchTime.now().uptimeNanoseconds
        let data = try Data(contentsOf: archiveURL)
        let lower = archiveURL.lastPathComponent.lowercased()
        let parentDir = archiveURL.deletingLastPathComponent()
        let baseName = stripArchiveExtension(filename: archiveURL.lastPathComponent)

        // Single-stream raw codecs (.gz, .lz4, .oriz, .oribwt)
        if detectTarCompression(filename: lower) == nil,
           let rawCodec = detectSingleStreamCodec(filename: lower) {
            let threads = OripackEngine.defaultThreadCount
            let decoded = try OripackEngine.decompress(data, codec: rawCodec, threads: threads)
            let outURL = uniqueOutputURL(in: parentDir, baseName: baseName, extension: nil)
            try decoded.data.write(to: outURL, options: .atomic)
            let elapsed = max(0.0001, Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000_000.0)
            return QuickActionResult(
                outputURL: outURL,
                inputBytes: Int64(data.count),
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
            let entries = try OriArchive.list(url: archiveURL, cleanMacMetadata: cleanMacMetadata)
            topLevelNames = uniqueTopLevelComponents(entries.map(\.path))
        } else if let tarComp = detectTarCompression(filename: lower) {
            let entries = try TarArchive.list(data: data, compression: tarComp, cleanMacMetadata: cleanMacMetadata)
            topLevelNames = uniqueTopLevelComponents(entries.map(\.path))
        } else {
            throw ArchiveError.invalidFormat("Unsupported archive extension: \(archiveURL.lastPathComponent)")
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
            destDir = uniqueOutputURL(in: parentDir, baseName: baseName, extension: nil)
            try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
            reportedOutputURL = destDir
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

        let elapsed = max(0.0001, Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000_000.0)
        return QuickActionResult(
            outputURL: reportedOutputURL,
            inputBytes: Int64(data.count),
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
            let collected = try ArchiveInputItem.collect(from: url, cleanMacMetadata: cleanMacMetadata)
            inputItems.append(contentsOf: collected)
        }
        let rawTotal = inputItems.reduce(0) { $0 + Int64($1.data.count) }

        let archiveData: Data
        switch format {
        case .zip:
            archiveData = try ZipArchive.create(
                items: inputItems,
                method: .deflate,
                level: level,
                cleanMacMetadata: cleanMacMetadata
            )
        case .ori:
            archiveData = try OriArchive.create(
                items: inputItems,
                codec: .oriz,
                level: level,
                blockSize: 1_048_576,
                cleanMacMetadata: cleanMacMetadata
            )
        case .oriFast:
            archiveData = try OriArchive.create(
                items: inputItems,
                codec: .lz4,
                level: level,
                blockSize: 1_048_576,
                cleanMacMetadata: cleanMacMetadata
            )
        case .tarGz:
            archiveData = try TarArchive.create(
                items: inputItems,
                compression: .gzip,
                level: level,
                cleanMacMetadata: cleanMacMetadata
            )
        case .tarLz4:
            archiveData = try TarArchive.create(
                items: inputItems,
                compression: .lz4,
                level: level,
                cleanMacMetadata: cleanMacMetadata
            )
        }

        try archiveData.write(to: destURL, options: .atomic)
        let elapsed = max(0.0001, Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000_000.0)
        return QuickActionResult(
            outputURL: destURL,
            inputBytes: rawTotal,
            outputBytes: Int64(archiveData.count),
            entryCount: inputItems.count,
            elapsedSeconds: elapsed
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

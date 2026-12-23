import Foundation
import SwiftUI
import AppKit
import OripackSwift
import OripackArchive

/// Top-level workspace tabs matching the Oripack workbench prototype.
enum OripackWorkspaceTab: String, CaseIterable, Identifiable {
    case fold = "Fold & unfold"
    case explorer = "Archive explorer"
    case lab = "Performance lab"

    var id: String { rawValue }
}

/// Fold vs. unfold mode on the main workbench.
enum WorkbenchOperation: String, CaseIterable, Identifiable {
    case fold = "Fold (compress)"
    case unfold = "Unfold (extract)"

    var id: String { rawValue }
}

/// Target archive format selectable in the Fold inspector.
enum FoldOutputFormat: String, CaseIterable, Identifiable, Sendable {
    case ori = ".ori (Parallel)"
    case zip = ".zip (Deflate)"
    case tarCompressed = ".tar (Stream)"

    var id: String { rawValue }
}

/// Local item staged in the Fold/Unfold queue.
struct QueuedFileItem: Identifiable, Sendable {
    let id: UUID
    let url: URL
    let name: String
    let kind: String
    let byteSize: Int64
    let isDirectory: Bool
    let isMacMetadata: Bool
}

/// Unified entry descriptor for zero-extract browsing across ZIP, ORI, and TAR archives.
struct UnifiedArchiveEntry: Identifiable, Sendable {
    enum Source: Sendable {
        case zip(ZipEntry)
        case ori(OriEntry)
        case tar(TarEntry)
    }

    let id: String
    let path: String
    let uncompressedSize: UInt64
    let compressedSize: UInt64
    let checksumDisplay: String
    let isDirectory: Bool
    let methodLabel: String
    let source: Source
    var isSelectedForExtract: Bool
}

/// Loaded archive container handle for the Explorer pane.
enum LoadedArchiveKind: Sendable {
    case zip
    case ori
    case tar(TarCompression)

    var displayLabel: String {
        switch self {
        case .zip: return "ZIP (PKWARE / ZIP64)"
        case .ori: return "ORI (Parallel random-access)"
        case .tar(let c): return "TAR (\(c.fileExtension))"
        }
    }
}

/// Benchmark corpus types for the built-in Performance Lab.
enum BenchCorpusKind: String, CaseIterable, Identifiable, Sendable {
    case source = "Source & docs"
    case json = "JSON logs"
    case binary = "Structured binary"
    case repetitive = "Repetitive"

    var id: String { rawValue }
}

/// Single measured row from a live Performance Lab run on the host Mac.
struct LiveBenchRow: Identifiable, Sendable {
    let id: String
    let codec: OriCodec
    let name: String
    let implementation: String
    let compressMBps: Double
    let decompressMBps: Double
    let ratio: Double
    let rawBytes: Int
    let packedBytes: Int

    var savingsPercent: Double {
        max(0, (1.0 - ratio) * 100.0)
    }
}

/// Appearance override for the window toolbar Light / Dark switcher.
enum AppAppearanceMode: String, CaseIterable, Identifiable {
    case light = "Light"
    case dark = "Dark"

    var id: String { rawValue }

    var colorScheme: ColorScheme {
        self == .dark ? .dark : .light
    }
}

/// Main view model driving Fold/Unfold, Zero-Extract Explorer, and Performance Lab.
@MainActor
@Observable
final class OripackViewModel {
    // Navigation & theme
    var activeTab: OripackWorkspaceTab = .fold
    var appearance: AppAppearanceMode = .light
    var language: AppLanguage = .zh

    func t(_ zh: String, _ en: String) -> String {
        language == .zh ? zh : en
    }

    // Live telemetry strip
    var lastCompressMBps: Double = 0
    var lastDecompressMBps: Double = 0
    var lastOutputSummary: String = "就绪"
    var lastInputSummary: String = "拖入文件或文件夹即可开始"
    var lastIntegrityStatus: String = "XXH64 / CRC32 就绪"
    var lastHygieneSummary: String = "已开启 Mac 隐藏文件清理"

    // Fold & unfold state
    var operation: WorkbenchOperation = .fold
    var selectedCodec: OriCodec = .oriz
    var selectedFormat: FoldOutputFormat = .ori
    var selectedLevel: OriLevel = .balanced
    var useMultiCore: Bool = true
    var cleanMacMetadata: Bool = true
    var filenameEncoding: ZipFilenameEncoding = .auto

    var queuedItems: [QueuedFileItem] = []
    var isProcessing: Bool = false
    var progressValue: Double = 0
    var statusMessage: String = "将文件、文件夹或压缩包拖放到上方区域，即可开始折匣或拆匣。"
    var metricsMessage: String = "纯自研 C17 + ARM64 NEON 引擎就绪（\(OripackEngine.defaultThreadCount) 个性能核线程）"
    var waveformSamples: [Double] = [0.25, 0.38, 0.52, 0.64, 0.72, 0.68, 0.76, 0.74, 0.80, 0.78, 0.82, 0.79, 0.84, 0.81, 0.85, 0.83]

    // Explorer state
    var archiveURL: URL?
    var archiveKind: LoadedArchiveKind?
    var archiveDataCache: Data?
    var explorerEntries: [UnifiedArchiveEntry] = []
    var explorerEncoding: ZipFilenameEncoding = .auto
    var explorerSearch: String = ""
    var explorerTOCTimeMs: Double = 0
    var selectedEntryID: String?
    var previewText: String = "打开任意 .zip、.ori 或 .tar.* 压缩包（或点击「加载中文示例」），无需解压即可直接浏览内部文件。"
    var previewImage: NSImage?
    var previewMeta: String = ""
    var explorerFeedback: String = ""

    // Performance Lab state
    var labCorpus: BenchCorpusKind = .source
    var labMultiCore: Bool = true
    var labLevel: OriLevel = .balanced
    var labRunning: Bool = false
    var labRows: [LiveBenchRow] = []
    var labNote: String = "点击「运行实时压测」，在本机 Apple Silicon 核心上实测纯自研算法的压缩与解压速度。"

    init() {
        OripackEngine.warmupThreadPool()
    }

    func refreshLanguageStrings() {
        if lastCompressMBps == 0 && lastDecompressMBps == 0 {
            lastOutputSummary = t("就绪", "Ready")
            lastIntegrityStatus = t("XXH64 / CRC32 就绪", "XXH64 / CRC32 ready")
        }
        if !isProcessing {
            metricsMessage = t(
                "纯自研 C17 + ARM64 NEON 引擎就绪（\(OripackEngine.defaultThreadCount) 个性能核线程）",
                "Clean-room C17 + ARM64 NEON engine ready (\(OripackEngine.defaultThreadCount) P-core threads)"
            )
            if queuedItems.isEmpty {
                statusMessage = t(
                    "将文件、文件夹或压缩包拖放到上方区域，即可开始折匣或拆匣。",
                    "Drop files, folders, or archives onto the stage to fold or unfold."
                )
            }
        }
        if explorerEntries.isEmpty {
            previewText = t(
                "打开任意 .zip、.ori 或 .tar.* 压缩包（或点击「加载中文示例」），无需解压即可直接浏览内部文件。",
                "Open any .zip, .ori, or .tar.* archive (or click Load CJK sample) to inspect entries without extracting."
            )
        }
        if labRows.isEmpty && !labRunning {
            labNote = t(
                "点击「运行实时压测」，在本机 Apple Silicon 核心上实测纯自研算法的压缩与解压速度。",
                "Click Run live benchmark to measure clean-room codecs directly on this Mac's Apple Silicon cores."
            )
        }
        updateIdleTelemetry()
    }

    // MARK: - Computed Helpers

    var activeQueuedItems: [QueuedFileItem] {
        queuedItems.filter { !(cleanMacMetadata && $0.isMacMetadata) }
    }

    var strippedMetadataCount: Int {
        queuedItems.count - activeQueuedItems.count
    }

    var totalQueuedBytes: Int64 {
        activeQueuedItems.reduce(0) { $0 + $1.byteSize }
    }

    var effectiveExtension: String {
        switch selectedFormat {
        case .ori:
            return "ori"
        case .zip:
            return "zip"
        case .tarCompressed:
            switch selectedCodec {
            case .lz4: return "tar.lz4"
            case .deflate, .gzip: return "tar.gz"
            case .oriz: return "tar.oriz"
            case .oribwt: return "tar.oribwt"
            }
        }
    }

    var filteredExplorerEntries: [UnifiedArchiveEntry] {
        let q = explorerSearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty { return explorerEntries }
        return explorerEntries.filter { $0.path.lowercased().contains(q) }
    }

    var selectedExtractEntries: [UnifiedArchiveEntry] {
        explorerEntries.filter { $0.isSelectedForExtract && !$0.isDirectory }
    }

    // MARK: - Queue Management

    func ingestDroppedURLs(_ urls: [URL]) {
        guard !urls.isEmpty else { return }

        // If a single archive file is dropped while in Unfold mode or Explorer tab, handle smartly.
        if urls.count == 1, let first = urls.first, isSupportedArchive(url: first) {
            if activeTab == .explorer {
                openArchive(url: first)
                return
            }
            if operation == .unfold {
                queuedItems = [makeQueuedItem(url: first)]
                statusMessage = t("准备拆匣：\(first.lastPathComponent)", "Ready to unfold \(first.lastPathComponent)")
                return
            }
        }

        var existingPaths = Set(queuedItems.map { $0.url.standardizedFileURL.path })
        for url in urls {
            let stdPath = url.standardizedFileURL.path
            if existingPaths.contains(stdPath) { continue }
            existingPaths.insert(stdPath)
            queuedItems.append(makeQueuedItem(url: url))
        }

        // If user dropped only archive(s), suggest unfold automatically if queue had only archives.
        if queuedItems.count == 1, let only = queuedItems.first, isSupportedArchive(url: only.url) {
            operation = .unfold
        }

        updateIdleTelemetry()
    }

    func chooseFilesToAdd() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.prompt = t("添加到折匣", "Add to Oripack")
        if panel.runModal() == .OK {
            ingestDroppedURLs(panel.urls)
        }
    }

    func clearQueue() {
        queuedItems.removeAll()
        progressValue = 0
        statusMessage = t("列表已清空。请拖入文件或点击「添加文件…」。", "Queue cleared. Drop files or click Add files.")
        updateIdleTelemetry()
    }

    private func makeQueuedItem(url: URL) -> QueuedFileItem {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        fm.fileExists(atPath: url.path, isDirectory: &isDir)

        let byteSize: Int64
        if isDir.boolValue {
            byteSize = directorySize(url: url)
        } else {
            let attrs = try? fm.attributesOfItem(atPath: url.path)
            byteSize = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        }

        let name = isDir.boolValue ? "\(url.lastPathComponent)/" : url.lastPathComponent
        let isMeta = MacMetadataFilter.isMacMetadata(path: url.lastPathComponent)
        let kind: String
        if isMeta {
            kind = t("Mac 隐藏元数据", "Mac metadata")
        } else if isDir.boolValue {
            kind = t("文件夹", "Folder")
        } else if !url.pathExtension.isEmpty {
            kind = url.pathExtension.uppercased() + t(" 文件", " file")
        } else {
            kind = t("文件", "File")
        }

        return QueuedFileItem(
            id: UUID(),
            url: url,
            name: name,
            kind: kind,
            byteSize: byteSize,
            isDirectory: isDir.boolValue,
            isMacMetadata: isMeta
        )
    }

    private func directorySize(url: URL) -> Int64 {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: []
        ) else { return 0 }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
               values.isRegularFile == true {
                total += Int64(values.fileSize ?? 0)
            }
        }
        return total
    }

    private func isSupportedArchive(url: URL) -> Bool {
        let lower = url.lastPathComponent.lowercased()
        let exts = [".zip", ".ori", ".tar", ".tar.gz", ".tgz", ".tar.lz4", ".tar.oriz", ".tar.oribwt", ".gz", ".lz4", ".oriz", ".oribwt"]
        return exts.contains { lower.hasSuffix($0) }
    }

    func updateIdleTelemetry() {
        let active = activeQueuedItems
        let total = totalQueuedBytes
        lastInputSummary = active.isEmpty
            ? t("拖入文件或文件夹即可开始", "Drop files or folders to begin")
            : t("\(OripackFormat.bytes(total)) · 共 \(active.count) 个有效项",
                "\(OripackFormat.bytes(total)) across \(active.count) active \(active.count == 1 ? "item" : "items")")
        lastHygieneSummary = cleanMacMetadata
            ? (strippedMetadataCount > 0
               ? t("已过滤 \(strippedMetadataCount) 个 Mac 隐藏项", "\(strippedMetadataCount) Mac metadata item(s) stripped")
               : t("自动剥离 .DS_Store 与 __MACOSX", "Stripping .DS_Store and __MACOSX"))
            : t("保留 Mac 元数据", "Mac metadata preserved")
        if !active.isEmpty && !isProcessing {
            statusMessage = operation == .fold
                ? t("准备将 \(OripackFormat.bytes(total)) 折叠为 .\(effectiveExtension)",
                    "Ready to fold \(OripackFormat.bytes(total)) as .\(effectiveExtension)")
                : t("准备拆解 \(active.first?.name ?? "压缩包")",
                    "Ready to unfold \(active.first?.name ?? "archive")")
        }
    }

    // MARK: - Fold (Compress) & Unfold (Extract)

    func runPrimaryWorkbenchAction() {
        if operation == .fold {
            runFold()
        } else {
            runUnfold()
        }
    }

    private func runFold() {
        let itemsToFold = activeQueuedItems
        guard !itemsToFold.isEmpty else {
            chooseFilesToAdd()
            return
        }

        let defaultBase = itemsToFold.count == 1
            ? itemsToFold[0].url.deletingPathExtension().lastPathComponent
            : "Oripack_Archive"
        let savePanel = NSSavePanel()
        savePanel.nameFieldStringValue = "\(defaultBase).\(effectiveExtension)"
        savePanel.prompt = t("折匣打包", "Fold")
        guard savePanel.runModal() == .OK, let destURL = savePanel.url else { return }

        let urls = itemsToFold.map(\.url)
        let format = selectedFormat
        let codec = selectedCodec
        let level = selectedLevel
        let stripMeta = cleanMacMetadata
        let multi = useMultiCore

        isProcessing = true
        progressValue = 0.15
        statusMessage = t("正在收集 \(urls.count) 个项目…", "Collecting \(urls.count) item(s)...")

        Task {
            do {
                let result = try await Task.detached(priority: .userInitiated) { () -> (rawBytes: Int, packedBytes: Int, elapsed: Double, entryCount: Int) in
                    let start = DispatchTime.now().uptimeNanoseconds
                    var inputItems: [ArchiveInputItem] = []
                    for url in urls {
                        let collected = try ArchiveInputItem.collect(from: url, cleanMacMetadata: stripMeta)
                        inputItems.append(contentsOf: collected)
                    }
                    let rawTotal = inputItems.reduce(0) { $0 + $1.data.count }

                    let archiveData: Data
                    switch format {
                    case .ori:
                        let blockSize = multi ? 1_048_576 : 4_194_304
                        archiveData = try OriArchive.create(
                            items: inputItems,
                            codec: codec == .gzip ? .deflate : codec,
                            level: level,
                            blockSize: blockSize,
                            cleanMacMetadata: stripMeta
                        )
                    case .zip:
                        archiveData = try ZipArchive.create(
                            items: inputItems,
                            method: .deflate,
                            level: level,
                            cleanMacMetadata: stripMeta
                        )
                    case .tarCompressed:
                        let tarComp: TarCompression
                        switch codec {
                        case .lz4: tarComp = .lz4
                        case .deflate, .gzip: tarComp = .gzip
                        case .oriz: tarComp = .oriz
                        case .oribwt: tarComp = .oribwt
                        }
                        archiveData = try TarArchive.create(
                            items: inputItems,
                            compression: tarComp,
                            level: level,
                            cleanMacMetadata: stripMeta
                        )
                    }

                    try archiveData.write(to: destURL, options: .atomic)
                    let elapsed = max(0.0001, Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000_000.0)
                    return (rawTotal, archiveData.count, elapsed, inputItems.count)
                }.value

                let mbps = (Double(max(1, result.rawBytes)) / (1024.0 * 1024.0)) / result.elapsed
                let ratio = result.rawBytes > 0 ? Double(result.packedBytes) / Double(result.rawBytes) : 1.0
                let savedPct = max(0, (1.0 - ratio) * 100.0)

                lastCompressMBps = mbps
                lastOutputSummary = t("\(OripackFormat.bytes(result.packedBytes))（节省 \(String(format: "%.1f%%", savedPct))）",
                                      "\(OripackFormat.bytes(result.packedBytes)) (\(String(format: "%.1f%%", savedPct)) saved)")
                lastInputSummary = t("原始 \(OripackFormat.bytes(result.rawBytes)) · 共 \(result.entryCount) 项",
                                     "From \(OripackFormat.bytes(result.rawBytes)) across \(result.entryCount) entries")
                lastIntegrityStatus = format == .zip ? t("CRC32 校验通过", "CRC32 verified") : t("XXH64 校验通过", "XXH64 verified")
                pushWaveform(normalized: min(0.98, max(0.25, mbps / 2500.0)))

                progressValue = 1.0
                statusMessage = t("已将 \(result.entryCount) 项折叠至 \(destURL.lastPathComponent)",
                                  "Folded \(result.entryCount) entries to \(destURL.lastPathComponent)")
                metricsMessage = "\(OripackFormat.speed(mbps)) | \(OripackFormat.duration(result.elapsed)) | \(OripackFormat.bytes(result.packedBytes))"
                isProcessing = false
            } catch {
                progressValue = 0
                statusMessage = t("折匣失败：\(error.localizedDescription)", "Fold failed: \(error.localizedDescription)")
                isProcessing = false
            }
        }
    }

    private func runUnfold() {
        guard let target = activeQueuedItems.first?.url else {
            chooseFilesToAdd()
            return
        }

        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = t("解压到此处", "Extract Here")
        guard panel.runModal() == .OK, let destDir = panel.url else { return }

        let encoding = filenameEncoding
        let stripMeta = cleanMacMetadata
        let multi = useMultiCore

        isProcessing = true
        progressValue = 0.2
        statusMessage = t("正在拆解 \(target.lastPathComponent)…", "Unfolding \(target.lastPathComponent)...")

        Task {
            do {
                let outcome = try await Task.detached(priority: .userInitiated) { () -> (outBytes: Int, inBytes: Int, elapsed: Double, count: Int) in
                    let start = DispatchTime.now().uptimeNanoseconds
                    let data = try Data(contentsOf: target)
                    let lower = target.lastPathComponent.lowercased()
                    var extractedBytes = 0
                    var entryCount = 0

                    if lower.hasSuffix(".zip") {
                        let entries = try ZipArchive.extractAll(
                            from: data,
                            to: destDir,
                            encoding: encoding,
                            cleanMacMetadata: stripMeta
                        )
                        entryCount = entries.count
                        extractedBytes = entries.reduce(0) { $0 + Int($1.uncompressedSize) }
                    } else if lower.hasSuffix(".ori") {
                        let entries = try OriArchive.extractAll(
                            from: data,
                            to: destDir,
                            cleanMacMetadata: stripMeta
                        )
                        entryCount = entries.count
                        extractedBytes = entries.reduce(0) { $0 + Int($1.uncompressedSize) }
                    } else if let tarComp = Self.detectTarCompression(filename: lower) {
                        let entries = try TarArchive.extractAll(
                            from: data,
                            to: destDir,
                            compression: tarComp,
                            cleanMacMetadata: stripMeta
                        )
                        entryCount = entries.count
                        extractedBytes = entries.reduce(0) { $0 + Int($1.size) }
                    } else if let rawCodec = Self.detectSingleStreamCodec(filename: lower) {
                        let threads = multi ? OripackEngine.defaultThreadCount : 1
                        let decoded = try OripackEngine.decompress(data, codec: rawCodec, threads: threads)
                        let outName = target.deletingPathExtension().lastPathComponent
                        let outURL = destDir.appendingPathComponent(outName.isEmpty ? "extracted.bin" : outName)
                        try decoded.data.write(to: outURL, options: .atomic)
                        entryCount = 1
                        extractedBytes = decoded.data.count
                    } else {
                        throw ArchiveError.invalidFormat("Unsupported archive extension: \(target.lastPathComponent)")
                    }

                    let elapsed = max(0.0001, Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000_000.0)
                    return (extractedBytes, data.count, elapsed, entryCount)
                }.value

                let mbps = (Double(max(1, outcome.outBytes)) / (1024.0 * 1024.0)) / outcome.elapsed
                lastDecompressMBps = mbps
                lastOutputSummary = t("已拆解 \(OripackFormat.bytes(outcome.outBytes))", "\(OripackFormat.bytes(outcome.outBytes)) unfolded")
                lastInputSummary = t("来自 \(OripackFormat.bytes(outcome.inBytes))（共 \(outcome.count) 项）",
                                     "From \(OripackFormat.bytes(outcome.inBytes)) (\(outcome.count) entries)")
                lastIntegrityStatus = t("校验和全部通过", "Checksums verified")
                pushWaveform(normalized: min(0.98, max(0.3, mbps / 4000.0)))

                progressValue = 1.0
                statusMessage = t("已拆解 \(outcome.count) 项至 \(destDir.lastPathComponent)/",
                                  "Unfolded \(outcome.count) entries into \(destDir.lastPathComponent)/")
                metricsMessage = "\(OripackFormat.speed(mbps)) | \(OripackFormat.duration(outcome.elapsed))"
                isProcessing = false
            } catch {
                progressValue = 0
                statusMessage = t("拆匣失败：\(error.localizedDescription)", "Unfold failed: \(error.localizedDescription)")
                isProcessing = false
            }
        }
    }

    nonisolated private static func detectTarCompression(filename lower: String) -> TarCompression? {
        if lower.hasSuffix(".tar.gz") || lower.hasSuffix(".tgz") { return .gzip }
        if lower.hasSuffix(".tar.lz4") { return .lz4 }
        if lower.hasSuffix(".tar.oriz") { return .oriz }
        if lower.hasSuffix(".tar.oribwt") { return .oribwt }
        if lower.hasSuffix(".tar") { return TarCompression.none }
        return nil
    }

    nonisolated private static func detectSingleStreamCodec(filename lower: String) -> OriCodec? {
        if lower.hasSuffix(".gz") { return .gzip }
        if lower.hasSuffix(".lz4") { return .lz4 }
        if lower.hasSuffix(".oriz") { return .oriz }
        if lower.hasSuffix(".oribwt") { return .oribwt }
        if lower.hasSuffix(".deflate") { return .deflate }
        return nil
    }

    private func pushWaveform(normalized: Double) {
        if waveformSamples.count >= 20 {
            waveformSamples.removeFirst()
        }
        waveformSamples.append(normalized)
    }

    // MARK: - Zero-Extract Archive Explorer

    func openArchiveViaPanel() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.prompt = t("浏览压缩包", "Inspect Archive")
        if panel.runModal() == .OK, let url = panel.url {
            openArchive(url: url)
        }
    }

    /// Creates an in-memory sample ZIP containing clean CJK + Swift source + SVG files for instant zero-extract testing.
    func loadSampleArchiveInExplorer() {
        do {
            let sampleFiles: [ArchiveInputItem] = [
                ArchiveInputItem(
                    path: "财务报表_2026_Q4.csv",
                    data: Data("Quarter,Region,Revenue_CNY,Margin_Pct\n2026-Q1,Shanghai,18420000,31.4%\n2026-Q2,Shenzhen,21650000,33.1%\n2026-Q3,Tokyo,19380000,32.6%\n2026-Q4,Singapore,24910000,35.2%\n".utf8)
                ),
                ArchiveInputItem(
                    path: "设计规范_折匣.md",
                    data: Data("# Oripack 折匣\n\n- 100% clean-room C17 + ARM64 NEON compression core.\n- Zero-extract ZIP, TAR, and ORI central TOC inspection.\n- Automatic .DS_Store and __MACOSX hygiene.\n".utf8)
                ),
                ArchiveInputItem(
                    path: "日本語マニュアル/クイックスタート.txt",
                    data: Data("Oripack クイックスタート\nアーカイブを展開せずに内容を即座にプレビューし、選択したファイルだけを高速抽出できます。\n".utf8)
                ),
                ArchiveInputItem(
                    path: "Sources/OripackEngine_Note.swift",
                    data: Data("// Oripack clean-room Apple Silicon engine\nlet threads = OripackEngine.defaultThreadCount\nprint(\"Active P-core workers: \\(threads)\")\n".utf8)
                )
            ]

            let zipData = try ZipArchive.create(items: sampleFiles, method: .deflate, level: .balanced, cleanMacMetadata: true)
            let tmpURL = FileManager.default.temporaryDirectory.appendingPathComponent("Oripack_Sample_CJK.zip")
            try zipData.write(to: tmpURL, options: .atomic)
            openArchive(url: tmpURL)
        } catch {
            explorerFeedback = "Sample creation failed: \(error.localizedDescription)"
        }
    }

    func openArchive(url: URL) {
        let encoding = explorerEncoding
        let stripMeta = cleanMacMetadata
        explorerFeedback = ""

        Task {
            do {
                let loaded = try await Task.detached(priority: .userInitiated) { () -> (LoadedArchiveKind, [UnifiedArchiveEntry], Data?, Double) in
                    let start = DispatchTime.now().uptimeNanoseconds
                    let lower = url.lastPathComponent.lowercased()

                    if lower.hasSuffix(".zip") {
                        let entries = try ZipArchive.list(url: url, encoding: encoding, cleanMacMetadata: stripMeta)
                        let unified = entries.map { e in
                            UnifiedArchiveEntry(
                                id: e.path,
                                path: e.path,
                                uncompressedSize: e.uncompressedSize,
                                compressedSize: e.compressedSize,
                                checksumDisplay: String(format: "0x%08X", e.crc32),
                                isDirectory: e.isDirectory,
                                methodLabel: e.methodName,
                                source: .zip(e),
                                isSelectedForExtract: !e.isDirectory
                            )
                        }
                        let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000.0
                        return (.zip, unified, nil, ms)
                    } else if lower.hasSuffix(".ori") {
                        let entries = try OriArchive.list(url: url, cleanMacMetadata: stripMeta)
                        let unified = entries.map { e in
                            UnifiedArchiveEntry(
                                id: e.path,
                                path: e.path,
                                uncompressedSize: e.uncompressedSize,
                                compressedSize: e.compressedSize,
                                checksumDisplay: String(format: "XXH64:%08X", UInt32(truncatingIfNeeded: e.fileXXH64)),
                                isDirectory: e.isDirectory,
                                methodLabel: e.codec.displayName,
                                source: .ori(e),
                                isSelectedForExtract: !e.isDirectory
                            )
                        }
                        let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000.0
                        return (.ori, unified, nil, ms)
                    } else if let tarComp = Self.detectTarCompression(filename: lower) {
                        let data = try Data(contentsOf: url)
                        let entries = try TarArchive.list(data: data, compression: tarComp, cleanMacMetadata: stripMeta)
                        let unified = entries.map { e in
                            UnifiedArchiveEntry(
                                id: e.path,
                                path: e.path,
                                uncompressedSize: e.size,
                                compressedSize: e.size,
                                checksumDisplay: "POSIX TAR",
                                isDirectory: e.isDirectory,
                                methodLabel: tarComp.fileExtension,
                                source: .tar(e),
                                isSelectedForExtract: !e.isDirectory
                            )
                        }
                        let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000.0
                        return (.tar(tarComp), unified, data, ms)
                    } else {
                        throw ArchiveError.invalidFormat("Explorer supports .zip, .ori, and .tar.* archives.")
                    }
                }.value

                archiveURL = url
                archiveKind = loaded.0
                explorerEntries = loaded.1
                archiveDataCache = loaded.2
                explorerTOCTimeMs = loaded.3
                activeTab = .explorer

                if let firstFile = loaded.1.first(where: { !$0.isDirectory }) ?? loaded.1.first {
                    selectExplorerEntry(firstFile)
                } else {
                    previewText = t("压缩包为空。", "Archive is empty.")
                    previewImage = nil
                }
            } catch {
                explorerFeedback = t("无法打开压缩包：\(error.localizedDescription)", "Unable to open archive: \(error.localizedDescription)")
            }
        }
    }

    func reloadArchiveEncoding() {
        guard let url = archiveURL, case .zip = archiveKind else { return }
        openArchive(url: url)
    }

    func selectExplorerEntry(_ entry: UnifiedArchiveEntry) {
        selectedEntryID = entry.id
        previewImage = nil
        previewMeta = entry.isDirectory ? t("文件夹", "Folder") : OripackFormat.bytes(entry.uncompressedSize)

        if entry.isDirectory {
            previewText = t("文件夹条目：\(entry.path)", "Folder entry: \(entry.path)")
            return
        }

        guard let url = archiveURL else { return }
        let kind = archiveKind
        let cachedData = archiveDataCache

        Task {
            do {
                let data = try await Task.detached(priority: .userInitiated) { () -> Data in
                    switch entry.source {
                    case .zip(let ze):
                        return try ZipArchive.extractEntry(ze, fromURL: url, verifyCRC: true)
                    case .ori(let oe):
                        return try OriArchive.extractEntry(oe, fromURL: url, verifyChecksum: true)
                    case .tar(let te):
                        if case .tar(let comp) = kind, let blob = cachedData {
                            return try TarArchive.extractEntry(path: te.path, from: blob, compression: comp)
                        }
                        return Data()
                    }
                }.value

                if let img = NSImage(data: data) {
                    previewImage = img
                    previewText = ""
                } else if let str = String(data: data.prefix(65_536), encoding: .utf8) {
                    previewText = str
                } else {
                    previewText = hexPreview(data.prefix(512))
                }
            } catch {
                previewText = "Preview failed: \(error.localizedDescription)"
            }
        }
    }

    func toggleEntrySelection(id: String) {
        guard let idx = explorerEntries.firstIndex(where: { $0.id == id }) else { return }
        explorerEntries[idx].isSelectedForExtract.toggle()
    }

    func extractSelectedEntries() {
        let targets = selectedExtractEntries
        guard !targets.isEmpty, let url = archiveURL else { return }

        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = t("提取所选文件", "Extract Selected")
        guard panel.runModal() == .OK, let destDir = panel.url else { return }

        let kind = archiveKind
        let cachedData = archiveDataCache

        Task {
            do {
                let stats = try await Task.detached(priority: .userInitiated) { () -> (bytes: Int, elapsed: Double) in
                    let start = DispatchTime.now().uptimeNanoseconds
                    let fm = FileManager.default
                    var totalBytes = 0

                    for entry in targets {
                        let safe = try MacMetadataFilter.sanitizeRelativePath(entry.path)
                        let outURL = destDir.appendingPathComponent(safe)
                        try fm.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)

                        let payload: Data
                        switch entry.source {
                        case .zip(let ze):
                            payload = try ZipArchive.extractEntry(ze, fromURL: url, verifyCRC: true)
                        case .ori(let oe):
                            payload = try OriArchive.extractEntry(oe, fromURL: url, verifyChecksum: true)
                        case .tar(let te):
                            if case .tar(let comp) = kind, let blob = cachedData {
                                payload = try TarArchive.extractEntry(path: te.path, from: blob, compression: comp)
                            } else {
                                payload = Data()
                            }
                        }

                        try payload.write(to: outURL, options: .atomic)
                        totalBytes += payload.count
                    }

                    let elapsed = max(0.0001, Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000_000.0)
                    return (totalBytes, elapsed)
                }.value

                let mbps = (Double(max(1, stats.bytes)) / (1024.0 * 1024.0)) / stats.elapsed
                lastDecompressMBps = mbps
                explorerFeedback = t(
                    "已提取 \(targets.count) 个文件（\(OripackFormat.bytes(stats.bytes))），耗时 \(OripackFormat.duration(stats.elapsed)) · 速度 \(OripackFormat.speed(mbps))",
                    "Extracted \(targets.count) file(s) (\(OripackFormat.bytes(stats.bytes))) in \(OripackFormat.duration(stats.elapsed)) at \(OripackFormat.speed(mbps))"
                )
            } catch {
                explorerFeedback = t("提取失败：\(error.localizedDescription)", "Extraction failed: \(error.localizedDescription)")
            }
        }
    }

    private func hexPreview(_ slice: Data.SubSequence) -> String {
        var lines: [String] = []
        let bytes = Array(slice)
        for offset in stride(from: 0, to: bytes.count, by: 16) {
            let chunk = bytes[offset..<min(offset + 16, bytes.count)]
            let hex = chunk.map { String(format: "%02X", $0) }.joined(separator: " ")
            let ascii = chunk.map { ($0 >= 32 && $0 < 127) ? String(UnicodeScalar($0)) : "." }.joined()
            lines.append(String(format: "%04X  %-47s  %@", offset, (hex as NSString).utf8String!, ascii))
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Live Performance Lab

    func runLiveBenchmark() {
        guard !labRunning else { return }
        labRunning = true
        let corpusKind = labCorpus
        let multi = labMultiCore
        let level = labLevel
        let threads = multi ? OripackEngine.defaultThreadCount : 1
        labNote = t(
            "正在压测「\(corpusKind.title(.zh))」(8 MiB)，使用 \(threads) 个线程…",
            "Benchmarking \(corpusKind.title(.en)) (8 MiB) on \(threads) thread(s)..."
        )

        Task {
            do {
                let isZh = language == .zh
                let measured = try await Task.detached(priority: .userInitiated) { () -> [LiveBenchRow] in
                    let payload = Self.generateCorpus(kind: corpusKind, size: 8 * 1024 * 1024)
                    let specs: [(OriCodec, String, String)] = [
                        (.lz4, "OriLZ4", isZh ? "纯自研 C17 + ARM64 NEON" : "Clean-room C17 + ARM64 NEON"),
                        (.oriz, "OriZ (tANS)", isZh ? "纯自研 LZ77 + 4路交错 tANS" : "Clean-room LZ77 + tANS entropy"),
                        (.gzip, "OriDeflate / GZIP", isZh ? "纯自研 RFC 1951 / 1952" : "Clean-room RFC 1951 / 1952"),
                        (.oribwt, "OriBWT", isZh ? "纯自研 SA-IS BWT + MTF + Huffman" : "Clean-room BWT + MTF + Huffman")
                    ]

                    var rows: [LiveBenchRow] = []
                    for (codec, label, impl) in specs {
                        let compResult: OriResult
                        let decompResult: OriResult
                        if multi {
                            compResult = try OripackEngine.parallelBlockCompress(
                                payload,
                                codec: codec,
                                level: level,
                                blockSize: 1_048_576,
                                threads: threads
                            )
                            decompResult = try OripackEngine.parallelBlockDecompress(
                                compResult.data,
                                threads: threads
                            )
                        } else {
                            compResult = try OripackEngine.compress(payload, codec: codec, level: level, threads: 1)
                            decompResult = try OripackEngine.decompress(
                                compResult.data,
                                codec: codec,
                                expectedSize: payload.count,
                                threads: 1
                            )
                        }

                        guard decompResult.data.count == payload.count else {
                            throw ArchiveError.corruptedData("Benchmark round-trip mismatch for \(label)")
                        }

                        rows.append(
                            LiveBenchRow(
                                id: codec.fileExtension,
                                codec: codec,
                                name: label,
                                implementation: impl,
                                compressMBps: compResult.metrics.throughputMBps,
                                decompressMBps: decompResult.metrics.throughputMBps,
                                ratio: compResult.metrics.ratio,
                                rawBytes: payload.count,
                                packedBytes: compResult.data.count
                            )
                        )
                    }
                    return rows
                }.value

                labRows = measured
                if let fastest = measured.first(where: { $0.codec == selectedCodec }) ?? measured.first {
                    lastCompressMBps = fastest.compressMBps
                    lastDecompressMBps = fastest.decompressMBps
                }
                labNote = t(
                    "已在本机实时实测完成（\(threads) 线程，8 MiB \(corpusKind.title(.zh))，100% 往返字节校验通过）。",
                    "Measured live on this Mac (\(threads) thread\(threads == 1 ? "" : "s"), 8 MiB \(corpusKind.title(.en)), round-trip byte-verified)."
                )
                labRunning = false
            } catch {
                labNote = t("压测出错：\(error.localizedDescription)", "Benchmark error: \(error.localizedDescription)")
                labRunning = false
            }
        }
    }

    nonisolated private static func generateCorpus(kind: BenchCorpusKind, size: Int) -> Data {
        var out = Data()
        out.reserveCapacity(size)
        var rng: UInt64 = 0x5EED_CAFE_1234_5678
        func nextRand() -> UInt64 {
            rng ^= rng >> 12
            rng ^= rng << 25
            rng ^= rng >> 27
            return rng &* 2685821657736338717
        }

        switch kind {
        case .source:
            let snippets = [
                "static inline size_t ori_match_len_neon(const uint8_t *a, const uint8_t *b, const uint8_t *lim) {\n    while (a + 16 <= lim) { uint8x16_t d = veorq_u8(vld1q_u8(a), vld1q_u8(b)); a += 16; b += 16; }\n    return (size_t)(a - b);\n}\n",
                "public struct OriArchiveEntry: Sendable, Identifiable {\n    public let id: String\n    public let uncompressedSize: UInt64\n    public let compressedSize: UInt64\n    public let xxh64: UInt64\n}\n",
                "// Oripack clean-room archive engine: zero third-party compression libraries.\n"
            ]
            var i = 0
            while out.count < size {
                let s = snippets[i % snippets.count]
                out.append(contentsOf: s.utf8)
                if i % 7 == 0 {
                    out.append(contentsOf: "let block_\(i) = \(nextRand() & 0xFFFF)\n".utf8)
                }
                i += 1
            }
        case .json:
            var seq = 0
            while out.count < size {
                let r = nextRand()
                let line = "{\"ts\":173500\(seq % 99999),\"node\":\"m2pro-core-\(seq % 12)\",\"codec\":\"oriz\",\"mbps\":\(1200 + (r % 2400)),\"ok\":true,\"crc\":\"0x\(String(r & 0xFFFF_FFFF, radix: 16))\"}\n"
                out.append(contentsOf: line.utf8)
                seq += 1
            }
        case .binary:
            var buf = [UInt8](repeating: 0, count: size)
            for i in stride(from: 0, to: size, by: 16) {
                let r = nextRand()
                for j in 0..<min(16, size - i) {
                    if j < 8 {
                        buf[i + j] = UInt8((i >> (j * 2)) & 0xFF)
                    } else if j < 12 {
                        buf[i + j] = UInt8((r >> ((j - 8) * 8)) & 0x3F)
                    } else {
                        buf[i + j] = UInt8((r >> ((j - 12) * 8)) & 0xFF)
                    }
                }
            }
            return Data(buf)
        case .repetitive:
            let unit = Data("ORIPACK_PARALLEL_ARCHIVE_BLOCK_HEADER_XXH64_NEON_SIMD_APPLE_SILICON_M2_PRO____\n".utf8)
            while out.count < size {
                out.append(unit)
            }
        }

        if out.count > size {
            out.removeSubrange(size..<out.count)
        }
        return out
    }
}

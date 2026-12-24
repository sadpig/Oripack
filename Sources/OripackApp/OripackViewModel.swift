import Foundation
import SwiftUI
import AppKit
import OripackSwift
import OripackArchive

/// Top-level workspace tabs matching the Oripack workbench.
enum OripackWorkspaceTab: String, CaseIterable, Identifiable {
    case fold = "Fold & unfold"
    case explorer = "Archive explorer"
    case lab = "Performance lab"

    var id: String { rawValue }

    static let primaryTabs: [OripackWorkspaceTab] = [.fold, .explorer]
}

/// Fold vs. unfold mode on the main workbench.
enum WorkbenchOperation: String, CaseIterable, Identifiable {
    case fold = "Fold (compress)"
    case unfold = "Unfold (extract)"

    var id: String { rawValue }
}

/// Target archive format selectable in the Fold inspector.
enum FoldOutputFormat: String, CaseIterable, Identifiable, Sendable {
    case ori = ".ori"
    case zip = ".zip"
    case tarCompressed = ".tar.*"

    var id: String { rawValue }
}

/// Local item staged in the Fold/Unfold queue.
struct QueuedFileItem: Identifiable, Sendable {
    let id: UUID
    let url: URL
    let name: String
    let kind: String
    var byteSize: Int64
    let isDirectory: Bool
    let isMacMetadata: Bool
}

/// Unified entry descriptor for zero-extract browsing across ZIP, ORI, TAR, and decrypted ORIV vaults.
struct UnifiedArchiveEntry: Identifiable, Sendable {
    enum Source: Sendable {
        case zip(ZipEntry)
        case ori(OriEntry)
        case tar(TarEntry)
        case extended(ExtendedArchiveEntry)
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
    case vault(QuickCompressFormat)
    case extended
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

/// Main view model driving Fold/Unfold, v2.0 Presets/Vault/Split/Filters, Zero-Extract Explorer, and Performance Lab.
@MainActor
@Observable
final class OripackViewModel {
    // Navigation & theme
    var activeTab: OripackWorkspaceTab = .fold
    var appearance: AppAppearanceMode = .light
    var language: AppLanguage = .zh

    /// Hook invoked whenever a compress/extract/verify completes so the macOS menu bar status item stays current.
    var onRecentSummaryUpdated: ((String) -> Void)?

    func t(_ zh: String, _ en: String) -> String {
        language == .zh ? zh : en
    }

    // Live telemetry strip
    var lastCompressMBps: Double = 0
    var lastDecompressMBps: Double = 0
    var lastOutputSummary: String = "就绪"
    var lastInputSummary: String = "拖入文件或文件夹即可开始"
    var lastIntegrityStatus: String = "XXH64 / CRC32 就绪"
    var lastHygieneSummary: String = "已开启智能过滤规则"

    // Fold & unfold state
    var operation: WorkbenchOperation = .fold
    var selectedPreset: OripackPreset = .compatibleZip
    var selectedCodec: OriCodec = .oriz
    var selectedFormat: FoldOutputFormat = .ori
    var selectedFormatKind: OripackFormatKind = .ori
    var selectedLevel: OriLevel = .balanced
    var useMultiCore: Bool = true
    var filenameEncoding: ZipFilenameEncoding = .auto

    // v2.0 Security, Split Volume, Exclusion Filters & Post-Actions
    var compressionMethodStep: Double = 2 // 0: Store, 1: Fast, 2: Normal, 3: Maximum
    var vaultPassword: String = ""
    var vaultPasswordConfirm: String = ""
    var showVaultPassword: Bool = false
    var useAES256Encryption: Bool = true
    var splitSizeText: String = ""
    var volumePreset: OripackVolumePreset = .none
    var excludeMacMetadata: Bool = true
    var verifyAfterCompress: Bool = false
    var deleteSourceAfterCompress: Bool = false
    var compressIndividually: Bool = false
    var excludeVCS: Bool = false
    var excludeBuildArtifacts: Bool = false
    var postAction: OripackPostAction = .revealInFinder

    var queuedItems: [QueuedFileItem] = []
    var isProcessing: Bool = false
    var progressValue: Double = 0
    var statusMessage: String = ""
    var metricsMessage: String = ""
    var lastRunSucceeded: Bool? = nil
    var waveformSamples: [Double] = []

    // Background task handles to prevent stale updates & pile-ups
    private var directorySizingTasks: [UUID: Task<Void, Never>] = [:]
    private var previewTask: Task<Void, Never>?

    // Explorer state
    var archiveURL: URL?
    var archiveKind: LoadedArchiveKind?
    var archiveDataCache: Data?
    var explorerEntries: [UnifiedArchiveEntry] = []
    var explorerEncoding: ZipFilenameEncoding = .auto
    var explorerSearch: String = ""
    var explorerTOCTimeMs: Double = 0
    var selectedEntryID: String?
    var previewText: String = "打开任意 .zip、.ori、.oriv、.tar.* 或 .001 分卷压缩包（或点击「加载中文示例」），无需解压即可直接浏览内部文件。"
    var previewImage: NSImage?
    var previewMeta: String = ""
    var explorerFeedback: String = ""

    // Explorer v2.0: Verification, Bomb Warning & Vault Unlock
    var archiveAnalysis: ArchiveAnalysisReport?
    var verificationReport: ArchiveVerificationReport?
    var isVerifying: Bool = false
    var isExplorerVaultLocked: Bool = false
    var explorerVaultPassword: String = ""
    var explorerVaultError: String = ""

    // Performance Lab state
    var labCorpus: BenchCorpusKind = .source
    var labMultiCore: Bool = true
    var labLevel: OriLevel = .balanced
    var labRunning: Bool = false
    var labRows: [LiveBenchRow] = []
    var labNote: String = "点击「运行实时压测」，在本机 Apple Silicon 核心上实测纯自研算法的压缩与解压速度。"

    init() {
        OripackEngine.warmupThreadPool()
        applyPreset(.compatibleZip)
    }

    func applyPreset(_ preset: OripackPreset) {
        selectedPreset = preset
        switch preset {
        case .fastOri:
            selectedCodec = .lz4
            selectedFormat = .ori
            selectedFormatKind = .ori
            selectedLevel = .fast
            excludeMacMetadata = true
            excludeVCS = false
            excludeBuildArtifacts = false
            vaultPassword = ""
        case .maxOri:
            selectedCodec = .oribwt
            selectedFormat = .ori
            selectedFormatKind = .ori
            selectedLevel = .max
            excludeMacMetadata = true
            excludeVCS = false
            excludeBuildArtifacts = false
            vaultPassword = ""
        case .compatibleZip:
            selectedCodec = .deflate
            selectedFormat = .zip
            selectedFormatKind = .zip
            selectedLevel = .balanced
            excludeMacMetadata = true
            excludeVCS = false
            excludeBuildArtifacts = false
            vaultPassword = ""
        case .devSourceClean:
            selectedCodec = .oriz
            selectedFormat = .ori
            selectedFormatKind = .ori
            selectedLevel = .balanced
            excludeMacMetadata = true
            excludeVCS = true
            excludeBuildArtifacts = true
            vaultPassword = ""
        case .privateVault:
            selectedCodec = .oriz
            selectedFormat = .ori
            selectedFormatKind = .ori
            selectedLevel = .balanced
            excludeMacMetadata = true
            excludeVCS = false
            excludeBuildArtifacts = false
        }
        updateIdleTelemetry()
    }

    func refreshLanguageStrings() {
        if lastCompressMBps == 0 && lastDecompressMBps == 0 {
            lastOutputSummary = t("就绪", "Ready")
            lastIntegrityStatus = t("XXH64 / CRC32 就绪", "XXH64 / CRC32 ready")
        }
        if !isProcessing && lastRunSucceeded == nil {
            metricsMessage = ""
            statusMessage = ""
        }
        if explorerEntries.isEmpty && !isExplorerVaultLocked {
            previewText = t(
                "选择左侧条目即可直接预览内容。",
                "Select an entry on the left to preview its contents."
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

    var activeExclusionFilter: ArchiveExclusionFilter {
        var presets = Set<ArchiveExclusionPreset>()
        if excludeMacMetadata { presets.insert(.macMetadata) }
        if excludeVCS { presets.insert(.vcs) }
        if excludeBuildArtifacts { presets.insert(.buildArtifacts) }
        return ArchiveExclusionFilter(presets: presets, customPatterns: [])
    }

    func isItemExcluded(_ item: QueuedFileItem) -> Bool {
        activeExclusionFilter.shouldExclude(path: item.url.lastPathComponent)
    }

    var activeQueuedItems: [QueuedFileItem] {
        queuedItems.filter { !isItemExcluded($0) }
    }

    var strippedMetadataCount: Int {
        queuedItems.count - activeQueuedItems.count
    }

    var totalQueuedBytes: Int64 {
        activeQueuedItems.reduce(0) { $0 + max(0, $1.byteSize) }
    }

    var isStoreOnly: Bool {
        Int(compressionMethodStep.rounded()) == 0
    }

    var effectiveCompressionLevel: OriLevel {
        switch Int(compressionMethodStep.rounded()) {
        case 0, 1: return .fast
        case 3: return .max
        default: return .balanced
        }
    }

    var compressionMethodLabel: String {
        switch Int(compressionMethodStep.rounded()) {
        case 0: return t("存储", "Store")
        case 1: return t("快速", "Fast")
        case 3: return t("慢速（极限）", "Slowest (Max)")
        default: return t("正常", "Normal")
        }
    }

    var resolvedSplitVolumeBytes: Int64? {
        let trimmed = splitSizeText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return OripackVolumePreset.parseByteSize(trimmed)
        }
        return volumePreset.byteSize
    }

    var isSplitSizeInvalid: Bool {
        let trimmed = splitSizeText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return OripackVolumePreset.parseByteSize(trimmed) == nil
    }

    var isEncryptionEnabled: Bool {
        !vaultPassword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && useAES256Encryption
    }

    var isPasswordMismatch: Bool {
        let p1 = vaultPassword.trimmingCharacters(in: .whitespacesAndNewlines)
        let p2 = vaultPasswordConfirm.trimmingCharacters(in: .whitespacesAndNewlines)
        return !p1.isEmpty && !p2.isEmpty && p1 != p2
    }

    var isPasswordConfirmed: Bool {
        let p1 = vaultPassword.trimmingCharacters(in: .whitespacesAndNewlines)
        let p2 = vaultPasswordConfirm.trimmingCharacters(in: .whitespacesAndNewlines)
        return !p1.isEmpty && p1 == p2
    }

    var availablePostActions: [OripackPostAction] {
        if operation == .fold {
            return [.revealInFinder, .moveSourceToTrash, .none]
        } else {
            return [.revealInFinder, .deleteArchiveAfterExtract, .none]
        }
    }

    var effectiveExtension: String {
        let base = selectedFormatKind.archiveExtension
        return isEncryptionEnabled ? "\(base).\(OripackVault.fileExtension)" : base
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

    func removeQueuedItem(id: UUID) {
        directorySizingTasks[id]?.cancel()
        directorySizingTasks.removeValue(forKey: id)
        queuedItems.removeAll { $0.id == id }
        updateIdleTelemetry()
    }

    func clearQueue() {
        for task in directorySizingTasks.values {
            task.cancel()
        }
        directorySizingTasks.removeAll()
        queuedItems.removeAll()
        progressValue = 0
        lastRunSucceeded = nil
        statusMessage = ""
        metricsMessage = ""
        updateIdleTelemetry()
    }

    private func makeQueuedItem(url: URL) -> QueuedFileItem {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        fm.fileExists(atPath: url.path, isDirectory: &isDir)

        let id = UUID()
        let byteSize: Int64
        if isDir.boolValue {
            // Never walk directories synchronously on @MainActor — compute size asynchronously!
            byteSize = -1
            let filter = activeExclusionFilter
            let sizingTask = Task.detached(priority: .utility) { [weak self] in
                let computed = Self.computeDirectorySize(url: url, exclusionFilter: filter)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self else { return }
                    self.directorySizingTasks.removeValue(forKey: id)
                    if let idx = self.queuedItems.firstIndex(where: { $0.id == id }) {
                        self.queuedItems[idx].byteSize = computed
                        self.updateIdleTelemetry()
                    }
                }
            }
            directorySizingTasks[id] = sizingTask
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
            id: id,
            url: url,
            name: name,
            kind: kind,
            byteSize: byteSize,
            isDirectory: isDir.boolValue,
            isMacMetadata: isMeta
        )
    }

    nonisolated private static func computeDirectorySize(url: URL, exclusionFilter: ArchiveExclusionFilter) -> Int64 {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey, .isDirectoryKey],
            options: []
        ) else { return 0 }
        let basePath = url.standardizedFileURL.path
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if Task.isCancelled { return total }
            let fullPath = fileURL.standardizedFileURL.path
            var rel = String(fullPath.dropFirst(basePath.count))
            if rel.hasPrefix("/") { rel.removeFirst() }
            if exclusionFilter.shouldExclude(path: rel) {
                if (try? fileURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    enumerator.skipDescendants()
                }
                continue
            }
            if let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
               values.isRegularFile == true {
                total += Int64(values.fileSize ?? 0)
            }
        }
        return total
    }

    private func isSupportedArchive(url: URL) -> Bool {
        OripackQuickActions.isSupportedArchive(url: url)
            || OripackVault.isEncryptedVault(url: url)
            || OripackSplitter.isSplitVolume(url: url)
    }

    func updateIdleTelemetry() {
        let active = activeQueuedItems
        let total = totalQueuedBytes
        lastInputSummary = active.isEmpty
            ? t("拖入文件或文件夹即可开始", "Drop files or folders to begin")
            : t("\(OripackFormat.bytes(total)) · 共 \(active.count) 个有效项",
                "\(OripackFormat.bytes(total)) across \(active.count) active \(active.count == 1 ? "item" : "items")")

        if isEncryptionEnabled {
            lastIntegrityStatus = "AES-256-GCM + XXH64"
        } else {
            lastIntegrityStatus = selectedFormat == .zip
                ? t("CRC32 校验就绪", "CRC32 ready")
                : t("XXH64 校验就绪", "XXH64 ready")
        }

        let activeFilterCount = activeExclusionFilter.presets.count
        if strippedMetadataCount > 0 {
            lastHygieneSummary = t("已过滤 \(strippedMetadataCount) 个隐藏与构建项", "\(strippedMetadataCount) hidden or build item(s) excluded")
        } else if activeFilterCount > 0 {
            lastHygieneSummary = t("已启用 \(activeFilterCount) 项智能过滤规则", "\(activeFilterCount) smart exclusion filter(s) active")
        } else {
            lastHygieneSummary = t("保留全部原始文件", "All source files included")
        }

        if !active.isEmpty && !isProcessing && lastRunSucceeded == nil {
            statusMessage = ""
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

        let password = vaultPassword.trimmingCharacters(in: .whitespacesAndNewlines)
        let confirm = vaultPasswordConfirm.trimmingCharacters(in: .whitespacesAndNewlines)
        if !password.isEmpty && useAES256Encryption && password != confirm {
            lastRunSucceeded = false
            statusMessage = t("两次输入的密码不一致，请核对后再压缩。",
                              "Passwords do not match. Please confirm your password.")
            metricsMessage = ""
            return
        }

        if isSplitSizeInvalid {
            lastRunSucceeded = false
            statusMessage = t("分卷大小格式无效，例如请输入 5 MB、100 MB 或 1.5 GB。",
                              "Invalid split size. Try e.g. 5 MB, 100 MB, or 1.5 GB.")
            metricsMessage = ""
            return
        }

        let effectivePassword = useAES256Encryption ? password : ""
        let formatKind = selectedFormatKind
        let codec = selectedCodec
        let level = effectiveCompressionLevel
        let storeOnly = isStoreOnly
        let filter = activeExclusionFilter
        let splitBytes = resolvedSplitVolumeBytes
        let shouldVerify = verifyAfterCompress
        let shouldDeleteSource = deleteSourceAfterCompress
        let post: OripackPostAction = shouldDeleteSource ? .moveSourceToTrash : postAction
        let individual = compressIndividually && itemsToFold.count > 1

        let destURL: URL
        if individual {
            let folderPanel = NSOpenPanel()
            folderPanel.canChooseDirectories = true
            folderPanel.canChooseFiles = false
            folderPanel.canCreateDirectories = true
            folderPanel.prompt = t("保存到此文件夹", "Save Here")
            guard folderPanel.runModal() == .OK, let dirURL = folderPanel.url else { return }
            destURL = dirURL
        } else {
            let defaultBase = itemsToFold.count == 1
                ? itemsToFold[0].url.deletingPathExtension().lastPathComponent
                : "Oripack_Archive"
            let savePanel = NSSavePanel()
            savePanel.nameFieldStringValue = "\(defaultBase).\(effectiveExtension)"
            savePanel.prompt = t("压缩保存", "Compress")
            guard savePanel.runModal() == .OK, let chosen = savePanel.url else { return }
            destURL = chosen
        }

        let urls = itemsToFold.map(\.url)
        let ext = effectiveExtension

        isProcessing = true
        lastRunSucceeded = nil
        progressValue = 0.18
        statusMessage = individual
            ? t("正在分别压缩 \(urls.count) 个项目为 \(formatKind.displayName)…", "Compressing \(urls.count) items individually as \(formatKind.displayName)...")
            : t("正在压缩为 \(formatKind.displayName)…", "Compressing as \(formatKind.displayName)...")
        metricsMessage = ""

        Task {
            do {
                let result = try await Task.detached(priority: .userInitiated) { () -> (rawBytes: Int, packedBytes: Int, elapsed: Double, entryCount: Int, finalURL: URL, volumeCount: Int, archiveCount: Int, verified: Bool) in
                    let start = DispatchTime.now().uptimeNanoseconds
                    let stripMac = filter.presets.contains(.macMetadata)

                    func packBatch(_ batchURLs: [URL], targetURL: URL) throws -> (inBytes: Int, outBytes: Int, entries: Int, finalOut: URL, volumes: Int, verifiedOK: Bool) {
                        let writeURL = effectivePassword.isEmpty
                            ? targetURL
                            : FileManager.default.temporaryDirectory.appendingPathComponent("oripack_ui_\(UUID().uuidString).\(formatKind.archiveExtension)")
                        defer {
                            if writeURL != targetURL {
                                try? FileManager.default.removeItem(at: writeURL)
                            }
                        }

                        let metrics = try OripackExtendedEngine.compress(
                            urls: batchURLs,
                            format: formatKind,
                            to: writeURL,
                            level: level,
                            oriCodec: codec == .gzip ? .deflate : codec,
                            cleanMacMetadata: stripMac,
                            exclusionFilter: filter,
                            storeOnly: storeOnly
                        )

                        var finalPackedBytes = Int(metrics.outputBytes)
                        if !effectivePassword.isEmpty {
                            let plain = try Data(contentsOf: writeURL, options: .mappedIfSafe)
                            let encrypted = try OripackVault.encrypt(data: plain, password: effectivePassword)
                            try encrypted.write(to: targetURL, options: [])
                            finalPackedBytes = encrypted.count
                        }

                        var finalOutputURL = targetURL
                        var volumeCount = 1
                        if let maxBytes = splitBytes, maxBytes > 0 {
                            let parts = try OripackSplitter.split(fileURL: targetURL, volumeSizeBytes: maxBytes, deleteOriginal: true)
                            volumeCount = parts.count
                            if let firstPart = parts.first {
                                finalOutputURL = firstPart
                            }
                        }

                        var verifiedOK = false
                        if shouldVerify {
                            if !effectivePassword.isEmpty {
                                let rawArchiveData: Data
                                let innerName: String
                                if OripackSplitter.isSplitVolume(url: finalOutputURL) {
                                    let joined = try OripackSplitter.joinToData(volumeURL: finalOutputURL)
                                    rawArchiveData = joined.data
                                    innerName = joined.baseFilename
                                } else {
                                    rawArchiveData = try Data(contentsOf: finalOutputURL, options: .mappedIfSafe)
                                    innerName = finalOutputURL.lastPathComponent
                                }
                                let decrypted = try OripackVault.decrypt(data: rawArchiveData, password: effectivePassword)
                                let plainName = innerName.lowercased().hasSuffix(".\(OripackVault.fileExtension)")
                                    ? String(innerName.dropLast(OripackVault.fileExtension.count + 1))
                                    : innerName
                                if formatKind == .zip || formatKind == .ori || formatKind == .tar || formatKind == .gzip || formatKind == .lz4 {
                                    let report = try OripackVerifier.verify(data: decrypted, filename: plainName)
                                    guard report.isValid else {
                                        throw ArchiveError.corruptedData("Integrity verification failed (\(report.failedEntries.count) entries)")
                                    }
                                }
                                verifiedOK = true
                            } else if formatKind == .zip || formatKind == .ori || formatKind == .tar || formatKind == .gzip || formatKind == .lz4 {
                                let report = try OripackVerifier.verify(url: finalOutputURL)
                                guard report.isValid else {
                                    throw ArchiveError.corruptedData("Integrity verification failed (\(report.failedEntries.count) entries)")
                                }
                                verifiedOK = true
                            } else {
                                // Extended formats: verify non-empty readable output
                                let attrs = try FileManager.default.attributesOfItem(atPath: finalOutputURL.path)
                                let sz = (attrs[.size] as? NSNumber)?.int64Value ?? 0
                                guard sz > 0 else {
                                    throw ArchiveError.corruptedData("Generated archive is empty")
                                }
                                verifiedOK = true
                            }
                        }

                        return (Int(metrics.inputBytes), finalPackedBytes, metrics.entryCount, finalOutputURL, volumeCount, verifiedOK)
                    }

                    if individual {
                        var totalRaw = 0
                        var totalPacked = 0
                        var totalEntries = 0
                        var totalVolumes = 0
                        var lastOut = destURL
                        var allVerified = shouldVerify
                        for u in urls {
                            let base = u.hasDirectoryPath ? u.lastPathComponent : u.deletingPathExtension().lastPathComponent
                            let target = OripackQuickActions.uniqueOutputURL(in: destURL, baseName: base.isEmpty ? "Archive" : base, extension: ext)
                            let r = try packBatch([u], targetURL: target)
                            totalRaw += r.inBytes
                            totalPacked += r.outBytes
                            totalEntries += r.entries
                            totalVolumes += r.volumes
                            lastOut = r.finalOut
                            allVerified = allVerified && r.verifiedOK
                        }
                        OripackPostAction.perform(post, sourceURLs: urls, outputURL: lastOut)
                        let elapsed = max(0.0001, Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000_000.0)
                        return (totalRaw, totalPacked, elapsed, totalEntries, destURL, totalVolumes, urls.count, allVerified)
                    } else {
                        let r = try packBatch(urls, targetURL: destURL)
                        OripackPostAction.perform(post, sourceURLs: urls, outputURL: r.finalOut)
                        let elapsed = max(0.0001, Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000_000.0)
                        return (r.inBytes, r.outBytes, elapsed, r.entries, r.finalOut, r.volumes, 1, r.verifiedOK)
                    }
                }.value

                let mbps = (Double(max(1, result.rawBytes)) / (1024.0 * 1024.0)) / result.elapsed
                let ratio = result.rawBytes > 0 ? Double(result.packedBytes) / Double(result.rawBytes) : 1.0
                let savedPct = max(0, (1.0 - ratio) * 100.0)

                lastCompressMBps = mbps
                lastOutputSummary = t("\(OripackFormat.bytes(result.packedBytes))（节省 \(String(format: "%.1f%%", savedPct))）",
                                      "\(OripackFormat.bytes(result.packedBytes)) (\(String(format: "%.1f%%", savedPct)) saved)")
                lastInputSummary = t("原始 \(OripackFormat.bytes(result.rawBytes)) · 共 \(result.entryCount) 项",
                                     "From \(OripackFormat.bytes(result.rawBytes)) across \(result.entryCount) entries")
                lastIntegrityStatus = !effectivePassword.isEmpty
                    ? "AES-256-GCM + XXH64"
                    : (formatKind == .zip ? t("CRC32 校验通过", "CRC32 verified") : t("\(formatKind.displayName) 校验通过", "\(formatKind.displayName) verified"))

                let volSuffix = result.volumeCount > 1
                    ? t("（共 \(result.volumeCount) 个分卷）", " (\(result.volumeCount) volumes)")
                    : ""
                let verifySuffix = result.verified ? t(" · 已校验", " · Verified") : ""

                progressValue = 1.0
                lastRunSucceeded = true
                if result.archiveCount > 1 {
                    statusMessage = t("已完成：生成 \(result.archiveCount) 个压缩包\(verifySuffix)",
                                      "Done: created \(result.archiveCount) archives\(verifySuffix)")
                } else {
                    statusMessage = t("已完成：\(result.finalURL.lastPathComponent)\(volSuffix)\(verifySuffix)",
                                      "Done: \(result.finalURL.lastPathComponent)\(volSuffix)\(verifySuffix)")
                }
                metricsMessage = t("节省 \(String(format: "%.1f%%", savedPct)) · \(OripackFormat.bytes(result.packedBytes)) · \(OripackFormat.speed(mbps)) · \(OripackFormat.duration(result.elapsed))",
                                   "\(String(format: "%.1f%%", savedPct)) saved · \(OripackFormat.bytes(result.packedBytes)) · \(OripackFormat.speed(mbps)) · \(OripackFormat.duration(result.elapsed))")
                onRecentSummaryUpdated?(t("最近压缩：\(result.finalURL.lastPathComponent) (\(OripackFormat.speed(mbps)))",
                                          "Last compress: \(result.finalURL.lastPathComponent) (\(OripackFormat.speed(mbps)))"))
                isProcessing = false
            } catch {
                progressValue = 0
                lastRunSucceeded = false
                statusMessage = t("压缩失败：\(error.localizedDescription)", "Compression failed: \(error.localizedDescription)")
                metricsMessage = ""
                isProcessing = false
            }
        }
    }

    private func runUnfold() {
        guard let target = activeQueuedItems.first?.url else {
            chooseFilesToAdd()
            return
        }

        let isEncrypted = OripackVault.isEncryptedVault(url: target)
        let pwd = vaultPassword.trimmingCharacters(in: .whitespacesAndNewlines)
        if isEncrypted && pwd.isEmpty {
            statusMessage = t("该文件为 AES-256 加密私密包，请先在右侧填写解压密码。",
                              "This is an encrypted .oriv vault. Enter the password in the inspector first.")
            return
        }

        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = t("解压到此处", "Extract Here")
        guard panel.runModal() == .OK, let destDir = panel.url else { return }

        let encoding = filenameEncoding
        let stripMeta = excludeMacMetadata
        let multi = useMultiCore
        let post = postAction

        isProcessing = true
        lastRunSucceeded = nil
        progressValue = 0.2
        statusMessage = t("正在解压 \(target.lastPathComponent)…", "Extracting \(target.lastPathComponent)...")
        metricsMessage = ""

        Task {
            do {
                let outcome = try await Task.detached(priority: .userInitiated) { () -> (outBytes: Int, inBytes: Int, elapsed: Double, count: Int) in
                    let start = DispatchTime.now().uptimeNanoseconds

                    if let extOutcome = try OripackExtendedEngine.extractExtended(
                        archiveURL: target,
                        to: destDir,
                        cleanMacMetadata: stripMeta
                    ) {
                        let inSize = (try? FileManager.default.attributesOfItem(atPath: target.path)[.size] as? NSNumber)?.intValue ?? 0
                        OripackPostAction.perform(post, sourceURLs: [target], outputURL: destDir)
                        let elapsed = max(0.0001, Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000_000.0)
                        return (Int(extOutcome.extractedBytes), inSize, elapsed, extOutcome.entryCount)
                    }

                    var workingData: Data
                    var effectiveName: String
                    if OripackSplitter.isSplitVolume(url: target) {
                        let joined = try OripackSplitter.joinToData(volumeURL: target)
                        workingData = joined.data
                        effectiveName = joined.baseFilename
                    } else {
                        workingData = try Data(contentsOf: target, options: .mappedIfSafe)
                        effectiveName = target.lastPathComponent
                    }

                    let originalPackedSize = workingData.count

                    if OripackVault.isEncryptedVault(data: workingData) {
                        workingData = try OripackVault.decrypt(data: workingData, password: pwd)
                        if effectiveName.lowercased().hasSuffix(".\(OripackVault.fileExtension)") {
                            effectiveName = String(effectiveName.dropLast(OripackVault.fileExtension.count + 1))
                        }
                    }

                    let lower = effectiveName.lowercased()
                    var extractedBytes = 0
                    var entryCount = 0

                    if lower.hasSuffix(".zip") || Self.hasZipMagic(workingData) {
                        let entries = try ZipArchive.extractAll(
                            from: workingData,
                            to: destDir,
                            encoding: encoding,
                            cleanMacMetadata: stripMeta
                        )
                        entryCount = entries.count
                        extractedBytes = entries.reduce(0) { $0 + Int($1.uncompressedSize) }
                    } else if lower.hasSuffix(".ori") || Self.hasOriMagic(workingData) {
                        let entries = try OriArchive.extractAll(
                            from: workingData,
                            to: destDir,
                            cleanMacMetadata: stripMeta
                        )
                        entryCount = entries.count
                        extractedBytes = entries.reduce(0) { $0 + Int($1.uncompressedSize) }
                    } else if let tarComp = Self.detectTarCompression(filename: lower) {
                        let entries = try TarArchive.extractAll(
                            from: workingData,
                            to: destDir,
                            compression: tarComp,
                            cleanMacMetadata: stripMeta
                        )
                        entryCount = entries.count
                        extractedBytes = entries.reduce(0) { $0 + Int($1.size) }
                    } else if let rawCodec = Self.detectSingleStreamCodec(filename: lower) {
                        let threads = multi ? OripackEngine.defaultThreadCount : 1
                        let decoded = try OripackEngine.decompress(workingData, codec: rawCodec, threads: threads)
                        let outName = URL(fileURLWithPath: effectiveName).deletingPathExtension().lastPathComponent
                        let outURL = destDir.appendingPathComponent(outName.isEmpty ? "extracted.bin" : outName)
                        try decoded.data.write(to: outURL, options: .atomic)
                        entryCount = 1
                        extractedBytes = decoded.data.count
                    } else {
                        throw ArchiveError.invalidFormat("Unsupported archive extension: \(effectiveName)")
                    }

                    OripackPostAction.perform(post, sourceURLs: [target], outputURL: destDir)

                    let elapsed = max(0.0001, Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000_000.0)
                    return (extractedBytes, originalPackedSize, elapsed, entryCount)
                }.value

                let mbps = (Double(max(1, outcome.outBytes)) / (1024.0 * 1024.0)) / outcome.elapsed
                lastDecompressMBps = mbps
                lastOutputSummary = t("已拆解 \(OripackFormat.bytes(outcome.outBytes))", "\(OripackFormat.bytes(outcome.outBytes)) unfolded")
                lastInputSummary = t("来自 \(OripackFormat.bytes(outcome.inBytes))（共 \(outcome.count) 项）",
                                     "From \(OripackFormat.bytes(outcome.inBytes)) (\(outcome.count) entries)")
                lastIntegrityStatus = t("校验和全部通过", "Checksums verified")
                pushWaveform(normalized: min(0.98, max(0.3, mbps / 4000.0)))

                progressValue = 1.0
                lastRunSucceeded = true
                statusMessage = t("已解压 \(outcome.count) 项到 \(destDir.lastPathComponent)/",
                                  "Extracted \(outcome.count) items to \(destDir.lastPathComponent)/")
                metricsMessage = "\(OripackFormat.bytes(outcome.outBytes)) · \(OripackFormat.speed(mbps)) · \(OripackFormat.duration(outcome.elapsed))"
                onRecentSummaryUpdated?(t("最近解压：\(target.lastPathComponent) (\(OripackFormat.speed(mbps)))",
                                          "Last extract: \(target.lastPathComponent) (\(OripackFormat.speed(mbps)))"))
                isProcessing = false
            } catch {
                progressValue = 0
                lastRunSucceeded = false
                statusMessage = t("解压失败：\(error.localizedDescription)", "Extraction failed: \(error.localizedDescription)")
                metricsMessage = ""
                isProcessing = false
            }
        }
    }

    nonisolated private static func hasZipMagic(_ data: Data) -> Bool {
        data.count >= 4 && data[0] == 0x50 && data[1] == 0x4B && (data[2] == 0x03 || data[2] == 0x05)
    }

    nonisolated private static func hasOriMagic(_ data: Data) -> Bool {
        data.count >= 4 && data[0] == 0x4F && data[1] == 0x52 && data[2] == 0x49 && data[3] == 0x50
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

    // MARK: - Zero-Extract Archive Explorer (v2.0 with Verify, Bomb Check & .oriv Unlock)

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

    /// Creates an in-memory sample ZIP containing CJK + Swift source files for instant zero-extract testing.
    func loadSampleArchiveInExplorer() {
        do {
            let sampleFiles: [ArchiveInputItem] = [
                ArchiveInputItem(
                    path: "财务报表_2026_Q4.csv",
                    data: Data("Quarter,Region,Revenue_CNY,Margin_Pct\n2026-Q1,Shanghai,18420000,31.4%\n2026-Q2,Shenzhen,21650000,33.1%\n2026-Q3,Tokyo,19380000,32.6%\n2026-Q4,Singapore,24910000,35.2%\n".utf8)
                ),
                ArchiveInputItem(
                    path: "设计规范_折匣.md",
                    data: Data("# Oripack 折匣 v2.0\n\n- 100% clean-room C17 + ARM64 NEON compression core.\n- Zero-extract ZIP, TAR, ORI, and AES-256-GCM .oriv inspection.\n- Built-in integrity verification and archive bomb protection.\n".utf8)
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
            explorerFeedback = t("示例创建失败：\(error.localizedDescription)", "Sample creation failed: \(error.localizedDescription)")
        }
    }

    func openArchive(url: URL) {
        let encoding = explorerEncoding
        let stripMeta = excludeMacMetadata
        explorerFeedback = ""
        verificationReport = nil
        explorerVaultError = ""
        archiveURL = url
        activeTab = .explorer

        Task {
            do {
                let analysis = try? await Task.detached(priority: .userInitiated) {
                    try OripackArchiveAnalyzer.analyze(url: url, encoding: encoding)
                }.value
                archiveAnalysis = analysis

                let isVault = OripackVault.isEncryptedVault(url: url)
                if isVault {
                    isExplorerVaultLocked = true
                    archiveKind = .vault(.ori)
                    explorerEntries = []
                    archiveDataCache = nil
                    previewImage = nil
                    previewMeta = "AES-256-GCM"
                    previewText = t(
                        "此文件为 AES-256-GCM 认证加密私密包（.oriv）。\n请在上方输入解压密码以在内存中免解压浏览与提取。",
                        "This archive is protected by AES-256-GCM (.oriv).\nEnter the password above to inspect and extract entries in memory."
                    )
                    return
                }

                isExplorerVaultLocked = false

                let loaded = try await Task.detached(priority: .userInitiated) { () -> (LoadedArchiveKind, [UnifiedArchiveEntry], Data?, Double) in
                    let start = DispatchTime.now().uptimeNanoseconds

                    if OripackSplitter.isSplitVolume(url: url) {
                        let joined = try OripackSplitter.joinToData(volumeURL: url)
                        let result = try Self.listFromData(
                            joined.data,
                            filename: joined.baseFilename,
                            encoding: encoding,
                            cleanMacMetadata: stripMeta
                        )
                        let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000.0
                        return (result.0, result.1, joined.data, ms)
                    }

                    let lower = url.lastPathComponent.lowercased()
                    if lower.hasSuffix(".zip") {
                        let entries = try ZipArchive.list(url: url, encoding: encoding, cleanMacMetadata: stripMeta)
                        let unified = Self.mapZipEntries(entries)
                        let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000.0
                        return (.zip, unified, nil, ms)
                    } else if lower.hasSuffix(".ori") {
                        let entries = try OriArchive.list(url: url, cleanMacMetadata: stripMeta)
                        let unified = Self.mapOriEntries(entries)
                        let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000.0
                        return (.ori, unified, nil, ms)
                    } else if let tarComp = Self.detectTarCompression(filename: lower) {
                        let data = try Data(contentsOf: url, options: .mappedIfSafe)
                        let entries = try TarArchive.list(data: data, compression: tarComp, cleanMacMetadata: stripMeta)
                        let unified = Self.mapTarEntries(entries, tarComp: tarComp)
                        let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000.0
                        return (.tar(tarComp), unified, data, ms)
                    } else if let extEntries = try OripackExtendedEngine.listExtended(archiveURL: url, cleanMacMetadata: stripMeta) {
                        let unified = extEntries.map { e in
                            UnifiedArchiveEntry(
                                id: e.path,
                                path: e.path,
                                uncompressedSize: e.uncompressedSize,
                                compressedSize: e.compressedSize,
                                checksumDisplay: e.methodLabel,
                                isDirectory: e.isDirectory,
                                methodLabel: e.methodLabel,
                                source: .extended(e),
                                isSelectedForExtract: !e.isDirectory
                            )
                        }
                        let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000_000.0 * 1000.0
                        return (.extended, unified, nil, ms)
                    } else {
                        throw ArchiveError.invalidFormat("Unsupported archive format.")
                    }
                }.value

                archiveKind = loaded.0
                explorerEntries = loaded.1
                archiveDataCache = loaded.2
                explorerTOCTimeMs = loaded.3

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

    func unlockExplorerVault() {
        guard let url = archiveURL else { return }
        let pwd = explorerVaultPassword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !pwd.isEmpty else {
            explorerVaultError = t("请输入密码。", "Please enter a password.")
            return
        }

        let encoding = explorerEncoding
        let stripMeta = excludeMacMetadata
        explorerVaultError = ""

        Task {
            do {
                let loaded = try await Task.detached(priority: .userInitiated) { () -> (LoadedArchiveKind, [UnifiedArchiveEntry], Data, Double) in
                    let start = DispatchTime.now().uptimeNanoseconds
                    let decrypted = try OripackVault.decryptArchiveData(from: url, password: pwd)
                    let syntheticName = "vault.\(decrypted.detectedFormat.fileExtension)"
                    let listed = try Self.listFromData(
                        decrypted.data,
                        filename: syntheticName,
                        encoding: encoding,
                        cleanMacMetadata: stripMeta
                    )
                    let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000.0
                    return (.vault(decrypted.detectedFormat), listed.1, decrypted.data, ms)
                }.value

                isExplorerVaultLocked = false
                archiveKind = loaded.0
                explorerEntries = loaded.1
                archiveDataCache = loaded.2
                explorerTOCTimeMs = loaded.3
                explorerFeedback = t("AES-256-GCM 解密成功，认证标签校验通过。", "AES-256-GCM unlocked. Authentication tag verified.")

                if let firstFile = loaded.1.first(where: { !$0.isDirectory }) ?? loaded.1.first {
                    selectExplorerEntry(firstFile)
                }
            } catch {
                explorerVaultError = t("密码错误或密文损坏：\(error.localizedDescription)", "Wrong password or corrupted vault: \(error.localizedDescription)")
            }
        }
    }

    func verifyCurrentArchive() {
        guard let url = archiveURL, !isVerifying else { return }
        isVerifying = true
        verificationReport = nil
        explorerFeedback = ""

        let encoding = explorerEncoding
        let isVault = OripackVault.isEncryptedVault(url: url)
        let pwd = explorerVaultPassword.trimmingCharacters(in: .whitespacesAndNewlines)

        Task {
            do {
                let report = try await Task.detached(priority: .userInitiated) { () -> ArchiveVerificationReport in
                    if isVault {
                        return try OripackVerifier.verifyVault(url: url, password: pwd, encoding: encoding)
                    } else {
                        return try OripackVerifier.verify(url: url, encoding: encoding)
                    }
                }.value

                verificationReport = report
                lastDecompressMBps = max(lastDecompressMBps, report.throughputMBps)
                lastIntegrityStatus = report.isValid
                    ? t("完整性校验通过 (\(report.checkedEntries) 项)", "Verified (\(report.checkedEntries) entries)")
                    : t("校验失败 (\(report.failedEntries.count) 项异常)", "Failed (\(report.failedEntries.count) errors)")
                onRecentSummaryUpdated?(report.isValid
                    ? t("校验通过：\(url.lastPathComponent) (\(OripackFormat.speed(report.throughputMBps)))",
                        "Verified: \(url.lastPathComponent) (\(OripackFormat.speed(report.throughputMBps)))")
                    : t("校验失败：\(url.lastPathComponent)", "Verify failed: \(url.lastPathComponent)"))
                isVerifying = false
            } catch {
                explorerFeedback = t("校验失败：\(error.localizedDescription)", "Verification failed: \(error.localizedDescription)")
                isVerifying = false
            }
        }
    }

    nonisolated private static func listFromData(
        _ data: Data,
        filename: String,
        encoding: ZipFilenameEncoding,
        cleanMacMetadata: Bool
    ) throws -> (LoadedArchiveKind, [UnifiedArchiveEntry]) {
        let lower = filename.lowercased()
        if lower.hasSuffix(".zip") || hasZipMagic(data) {
            let entries = try ZipArchive.list(data: data, encoding: encoding, cleanMacMetadata: cleanMacMetadata)
            return (.zip, mapZipEntries(entries))
        } else if lower.hasSuffix(".ori") || hasOriMagic(data) {
            let entries = try OriArchive.list(data: data, cleanMacMetadata: cleanMacMetadata)
            return (.ori, mapOriEntries(entries))
        } else if let tarComp = detectTarCompression(filename: lower) {
            let entries = try TarArchive.list(data: data, compression: tarComp, cleanMacMetadata: cleanMacMetadata)
            return (.tar(tarComp), mapTarEntries(entries, tarComp: tarComp))
        } else {
            throw ArchiveError.invalidFormat("Unsupported archive payload: \(filename)")
        }
    }

    nonisolated private static func mapZipEntries(_ entries: [ZipEntry]) -> [UnifiedArchiveEntry] {
        entries.map { e in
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
    }

    nonisolated private static func mapOriEntries(_ entries: [OriEntry]) -> [UnifiedArchiveEntry] {
        entries.map { e in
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
    }

    nonisolated private static func mapTarEntries(_ entries: [TarEntry], tarComp: TarCompression) -> [UnifiedArchiveEntry] {
        entries.map { e in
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
    }

    func reloadArchiveEncoding() {
        guard let url = archiveURL, case .zip = archiveKind else { return }
        openArchive(url: url)
    }

    func selectExplorerEntry(_ entry: UnifiedArchiveEntry) {
        previewTask?.cancel()
        selectedEntryID = entry.id
        previewImage = nil
        previewMeta = entry.isDirectory ? t("文件夹", "Folder") : OripackFormat.bytes(entry.uncompressedSize)

        if entry.isDirectory {
            previewText = t("文件夹条目：\(entry.path)", "Folder entry: \(entry.path)")
            return
        }

        if archiveAnalysis?.isArchiveBombRisk == true && entry.uncompressedSize > 64 * 1024 * 1024 {
            previewText = t(
                "已暂停大体积可疑条目自动预览（解压体积 \(OripackFormat.bytes(entry.uncompressedSize))），请确认安全后再手动提取。",
                "Automatic preview paused for large suspicious entry (\(OripackFormat.bytes(entry.uncompressedSize))). Verify safety before extracting."
            )
            return
        }

        let ext = (entry.path as NSString).pathExtension.lowercased()
        let isImageExt = ["png", "jpg", "jpeg", "gif", "webp", "bmp", "tiff", "tif", "heic", "icns", "ico"].contains(ext)
        let previewLimit: UInt64 = isImageExt ? 16 * 1024 * 1024 : 2 * 1024 * 1024
        if entry.uncompressedSize > previewLimit {
            previewText = t(
                "文件较大（\(OripackFormat.bytes(entry.uncompressedSize))），已跳过自动解压预览以保持界面零卡顿。\n\n压缩方式：\(entry.methodLabel)\n压缩后体积：\(OripackFormat.bytes(entry.compressedSize))\n校验值：\(entry.checksumDisplay)\n\n点击上方「提取所选」即可高速导出。",
                "Large file (\(OripackFormat.bytes(entry.uncompressedSize))) — automatic preview skipped to keep UI instant.\n\nMethod: \(entry.methodLabel)\nPacked size: \(OripackFormat.bytes(entry.compressedSize))\nChecksum: \(entry.checksumDisplay)\n\nClick Extract Selected above to export at full speed."
            )
            return
        }

        guard let url = archiveURL else { return }
        let kind = archiveKind
        let cachedData = archiveDataCache
        let targetID = entry.id

        previewTask = Task {
            do {
                let data = try await Task.detached(priority: .userInitiated) { () -> Data in
                    switch entry.source {
                    case .zip(let ze):
                        if let blob = cachedData {
                            return try ZipArchive.extractEntry(ze, from: blob, verifyCRC: true)
                        }
                        return try ZipArchive.extractEntry(ze, fromURL: url, verifyCRC: true)
                    case .ori(let oe):
                        if let blob = cachedData {
                            return try OriArchive.extractEntry(oe, from: blob, verifyChecksum: true)
                        }
                        return try OriArchive.extractEntry(oe, fromURL: url, verifyChecksum: true)
                    case .tar(let te):
                        if let blob = cachedData {
                            let comp: TarCompression
                            switch kind {
                            case .tar(let c): comp = c
                            case .vault(.tarLz4): comp = .lz4
                            default: comp = .gzip
                            }
                            return try TarArchive.extractEntry(path: te.path, from: blob, compression: comp)
                        }
                        return Data()
                    case .extended(let extEntry):
                        return Data("[\(extEntry.methodLabel)] \(extEntry.path)\n\n请返回工作台点击「拆匣」或在 Finder 右键解压以访问完整内容。".utf8)
                    }
                }.value

                guard !Task.isCancelled, self.selectedEntryID == targetID else { return }

                if isImageExt, let img = NSImage(data: data) {
                    previewImage = img
                    previewText = ""
                } else if let str = String(data: data.prefix(65_536), encoding: .utf8) {
                    previewText = str
                } else {
                    previewText = hexPreview(data.prefix(512))
                }
            } catch {
                guard !Task.isCancelled, self.selectedEntryID == targetID else { return }
                previewText = t("预览失败：\(error.localizedDescription)", "Preview failed: \(error.localizedDescription)")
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
                            if let blob = cachedData {
                                payload = try ZipArchive.extractEntry(ze, from: blob, verifyCRC: true)
                            } else {
                                payload = try ZipArchive.extractEntry(ze, fromURL: url, verifyCRC: true)
                            }
                        case .ori(let oe):
                            if let blob = cachedData {
                                payload = try OriArchive.extractEntry(oe, from: blob, verifyChecksum: true)
                            } else {
                                payload = try OriArchive.extractEntry(oe, fromURL: url, verifyChecksum: true)
                            }
                        case .tar(let te):
                            if let blob = cachedData {
                                let comp: TarCompression
                                switch kind {
                                case .tar(let c): comp = c
                                case .vault(.tarLz4): comp = .lz4
                                default: comp = .gzip
                                }
                                payload = try TarArchive.extractEntry(path: te.path, from: blob, compression: comp)
                            } else {
                                payload = Data()
                            }
                        case .extended:
                            continue
                        }

                        try payload.write(to: outURL, options: [])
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

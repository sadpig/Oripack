import SwiftUI
import UniformTypeIdentifiers
import OripackArchive

/// Clean zero-extract Archive Explorer with integrity verification, bomb risk protection, .oriv unlock, and Quick Look.
struct ArchiveExplorerView: View {
    @Environment(\.colorScheme) private var scheme
    @Bindable var vm: OripackViewModel
    @State private var isDropTargeted = false

    private var hasLoadedArchive: Bool {
        vm.archiveURL != nil || !vm.explorerEntries.isEmpty || vm.isExplorerVaultLocked
    }

    var body: some View {
        VStack(spacing: 0) {
            if hasLoadedArchive {
                explorerToolbar
                loadedSplitView
            } else {
                emptyExplorerDropZone
            }
        }
        .background(OripackColors.canvas(scheme))
    }

    private var explorerToolbar: some View {
        HStack(spacing: 10) {
            Button(vm.t("打开…", "Open...")) {
                vm.openArchiveViaPanel()
            }
            .buttonStyle(.bordered)
            .font(.system(size: 13, weight: .medium))

            TextField(vm.t("搜索文件", "Search entries"), text: $vm.explorerSearch)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 13))
                .frame(maxWidth: 220)

            Picker("Encoding", selection: $vm.explorerEncoding) {
                Text(vm.t("编码：自动", "Encoding: Auto")).tag(ZipFilenameEncoding.auto)
                Text("UTF-8").tag(ZipFilenameEncoding.utf8)
                Text("GBK").tag(ZipFilenameEncoding.gbk)
                Text("Shift-JIS").tag(ZipFilenameEncoding.shiftJIS)
                Text("Big5").tag(ZipFilenameEncoding.big5)
                Text("EUC-KR").tag(ZipFilenameEncoding.eucKR)
            }
            .labelsHidden()
            .frame(width: 118)
            .onChange(of: vm.explorerEncoding) { _, _ in
                vm.reloadArchiveEncoding()
            }

            Spacer()

            Button(vm.isVerifying ? vm.t("校验中…", "Verifying...") : vm.t("校验", "Verify")) {
                vm.verifyCurrentArchive()
            }
            .buttonStyle(.bordered)
            .font(.system(size: 13, weight: .medium))
            .disabled(vm.archiveURL == nil || vm.isVerifying || vm.isExplorerVaultLocked)

            Button {
                vm.extractSelectedEntries()
            } label: {
                let count = vm.selectedExtractEntries.count
                let isExt: Bool = { if case .extended = vm.archiveKind { return true }; return false }()
                let canExtract = count > 0 && !vm.isExplorerVaultLocked && !isExt
                Text(count > 0
                     ? (vm.language == .zh ? "提取所选 (\(count))" : "Extract (\(count))")
                     : vm.t("提取所选", "Extract selected"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(
                        OripackColors.accent(scheme).opacity(canExtract ? 1.0 : 0.45),
                        in: RoundedRectangle(cornerRadius: 7)
                    )
            }
            .buttonStyle(.plain)
            .disabled({
                if case .extended = vm.archiveKind { return true }
                return vm.selectedExtractEntries.isEmpty || vm.isExplorerVaultLocked
            }())
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(OripackColors.surface(scheme))
        .overlay(alignment: .bottom) {
            Rectangle().fill(OripackColors.seam(scheme)).frame(height: 1)
        }
    }

    private var emptyExplorerDropZone: some View {
        VStack(spacing: 14) {
            Image(systemName: "archivebox")
                .font(.system(size: 36, weight: .light))
                .foregroundStyle(OripackColors.accent(scheme))

            VStack(spacing: 5) {
                Text(vm.t("拖放压缩包到此处，无需解压直接浏览", "Drop an archive here to browse without extracting"))
                    .font(.system(size: 16, weight: .semibold))
                Text(vm.t("支持预览文本与图片、自动修复中文乱码、校验完整性及单文件提取",
                          "Preview text and images, auto-fix CJK filenames, verify integrity, or extract single files"))
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            Button(vm.t("选择压缩包…", "Choose archive...")) {
                vm.openArchiveViaPanel()
            }
            .buttonStyle(.bordered)
            .font(.system(size: 13, weight: .medium))
            .padding(.top, 4)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(isDropTargeted ? OripackColors.accent(scheme).opacity(0.07) : OripackColors.surface(scheme))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(
                    isDropTargeted ? OripackColors.accent(scheme) : OripackColors.seam(scheme),
                    style: StrokeStyle(lineWidth: 1.5, dash: [6, 5])
                )
        )
        .padding(22)
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleArchiveDrop(providers)
        }
    }

    private var loadedSplitView: some View {
        HStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Text(vm.archiveURL?.lastPathComponent ?? "")
                            .font(.system(size: 16, weight: .semibold))
                            .lineLimit(1)
                        Spacer()
                        Text(vm.t("共 \(vm.filteredExplorerEntries.count) 项", "\(vm.filteredExplorerEntries.count) items"))
                            .font(.system(size: 13))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }

                    if let analysis = vm.archiveAnalysis, analysis.isArchiveBombRisk {
                        bombWarningBanner(analysis)
                    }

                    if vm.isExplorerVaultLocked {
                        vaultUnlockBanner
                    }

                    if let report = vm.verificationReport {
                        verificationBanner(report)
                    }

                    if !vm.isExplorerVaultLocked {
                        if vm.filteredExplorerEntries.isEmpty {
                            Text(vm.t("没有匹配的文件。", "No matching entries."))
                                .font(.system(size: 14))
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 24)
                        } else {
                            entryListTable
                        }
                    }
                }
                .padding(20)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(isDropTargeted ? OripackColors.accent(scheme).opacity(0.06) : OripackColors.canvas(scheme))
            .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                handleArchiveDrop(providers)
            }

            // Right Quick Look Preview Pane
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(selectedEntryName)
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(1)
                    Spacer()
                    if !vm.previewMeta.isEmpty {
                        Text(vm.previewMeta)
                            .font(.system(size: 13))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }

                ScrollView([.vertical, .horizontal]) {
                    if let image = vm.previewImage {
                        Image(nsImage: image)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: 280, maxHeight: 280)
                            .padding(14)
                    } else {
                        Text(vm.previewText)
                            .font(.system(size: 13, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(OripackColors.canvas(scheme), in: RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(OripackColors.subtleSeam(scheme), lineWidth: 1)
                )

                if !vm.explorerFeedback.isEmpty {
                    Text(vm.explorerFeedback)
                        .font(.system(size: 13))
                        .monospacedDigit()
                        .foregroundStyle(OripackColors.positive(scheme))
                }
            }
            .padding(20)
            .frame(width: 320)
            .background(OripackColors.surface(scheme))
            .overlay(alignment: .leading) {
                Rectangle().fill(OripackColors.seam(scheme)).frame(width: 1)
            }
        }
    }

    private func bombWarningBanner(_ analysis: ArchiveAnalysisReport) -> some View {
        let color = OripackColors.warning(scheme)
        let reason = analysis.bombRiskReason ?? vm.t(
            "检测到异常膨胀率（\(String(format: "%.0fx", analysis.expansionFactor))），解压总大小达 \(OripackFormat.bytes(analysis.totalUncompressedBytes))。",
            "Extreme expansion factor (\(String(format: "%.0fx", analysis.expansionFactor))) expanding to \(OripackFormat.bytes(analysis.totalUncompressedBytes))."
        )
        return HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(color)
            VStack(alignment: .leading, spacing: 2) {
                Text(vm.t("炸包风险预警", "Archive bomb warning"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(color)
                Text(reason)
                    .font(.system(size: 13))
                    .foregroundStyle(.primary)
            }
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(color.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(color.opacity(0.32), lineWidth: 1))
    }

    private var vaultUnlockBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "lock.fill")
                    .foregroundStyle(OripackColors.accent(scheme))
                Text(vm.t("加密包已锁定，请输入密码：", "Encrypted archive. Enter password:"))
                    .font(.system(size: 13, weight: .medium))
                SecureField(vm.t("密码", "Password"), text: $vm.explorerVaultPassword)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 13))
                    .frame(width: 160)
                    .onSubmit { vm.unlockExplorerVault() }
                Button(vm.t("解锁", "Unlock")) {
                    vm.unlockExplorerVault()
                }
                .buttonStyle(.borderedProminent)
                .tint(OripackColors.accent(scheme))
                Spacer()
            }
            if !vm.explorerVaultError.isEmpty {
                Text(vm.explorerVaultError)
                    .font(.system(size: 13))
                    .foregroundStyle(OripackColors.danger(scheme))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(OripackColors.surface(scheme), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(OripackColors.seam(scheme), lineWidth: 1))
    }

    private func verificationBanner(_ report: ArchiveVerificationReport) -> some View {
        let color = report.isValid ? OripackColors.positive(scheme) : OripackColors.danger(scheme)
        let message = report.isValid
            ? vm.t(
                "校验通过：\(report.checkedEntries) 项（\(OripackFormat.bytes(report.totalBytes))），耗时 \(OripackFormat.duration(report.elapsedSeconds))",
                "Verified: \(report.checkedEntries) items (\(OripackFormat.bytes(report.totalBytes))) in \(OripackFormat.duration(report.elapsedSeconds))"
            )
            : vm.t(
                "校验失败：\(report.failedEntries.count) / \(report.checkedEntries) 项损坏",
                "Failed: \(report.failedEntries.count) of \(report.checkedEntries) entries corrupted"
            )
        return HStack(spacing: 8) {
            Image(systemName: report.isValid ? "checkmark.shield.fill" : "xmark.shield.fill")
                .foregroundStyle(color)
            Text(message)
                .font(.system(size: 13, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(color)
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(color.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(color.opacity(0.30), lineWidth: 1))
    }

    private var selectedEntryName: String {
        if let id = vm.selectedEntryID,
           let match = vm.explorerEntries.first(where: { $0.id == id }) {
            return (match.path as NSString).lastPathComponent
        }
        return vm.t("快速预览", "Preview")
    }

    private var entryListTable: some View {
        VStack(spacing: 0) {
            HStack {
                Text(vm.t("名称", "Name")).frame(maxWidth: .infinity, alignment: .leading)
                Text(vm.t("原始大小", "Size")).frame(width: 82, alignment: .trailing)
                Text(vm.t("压缩后", "Packed")).frame(width: 82, alignment: .trailing)
            }
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .overlay(alignment: .bottom) {
                Rectangle().fill(OripackColors.seam(scheme)).frame(height: 1)
            }

            LazyVStack(spacing: 0) {
                ForEach(vm.filteredExplorerEntries) { entry in
                    let isSelected = vm.selectedEntryID == entry.id
                    HStack {
                        HStack(spacing: 8) {
                            Button {
                                vm.toggleEntrySelection(id: entry.id)
                            } label: {
                                Image(systemName: entry.isSelectedForExtract ? "checkmark.square.fill" : "square")
                                    .font(.system(size: 13))
                                    .foregroundStyle(entry.isSelectedForExtract ? OripackColors.accent(scheme) : .secondary)
                            }
                            .buttonStyle(.plain)
                            .disabled(entry.isDirectory)
                            .accessibilityLabel(vm.t("选择 \(entry.path)", "Select \(entry.path)"))

                            Text(entry.path)
                                .font(.system(size: 14))
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        Text(entry.isDirectory ? "—" : OripackFormat.bytes(entry.uncompressedSize))
                            .font(.system(size: 13))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 82, alignment: .trailing)

                        Text(entry.isDirectory ? "—" : OripackFormat.bytes(entry.compressedSize))
                            .font(.system(size: 13))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 82, alignment: .trailing)
                    }
                    .padding(.vertical, 8)
                    .padding(.horizontal, 10)
                    .background(isSelected ? OripackColors.accent(scheme).opacity(0.10) : Color.clear)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        vm.selectExplorerEntry(entry)
                    }
                    .overlay(alignment: .bottom) {
                        Rectangle().fill(OripackColors.subtleSeam(scheme)).frame(height: 1)
                    }
                }
            }
        }
        .background(OripackColors.surface(scheme), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(OripackColors.subtleSeam(scheme), lineWidth: 1)
        )
    }

    private func handleArchiveDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let first = providers.first else { return false }
        first.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            let url = (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) } ?? (item as? URL)
            if let resolved = url {
                Task { @MainActor in vm.openArchive(url: resolved) }
            }
        }
        return true
    }
}

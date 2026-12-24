import SwiftUI
import UniformTypeIdentifiers
import OripackArchive

/// Zero-extract Archive Explorer with integrity verification, bomb risk protection, .oriv vault unlock, CJK repair, and Quick Look.
struct ArchiveExplorerView: View {
    @Environment(\.colorScheme) private var scheme
    @Bindable var vm: OripackViewModel
    @State private var isDropTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            // Top Explorer Control Strip
            HStack(spacing: 12) {
                Button(vm.t("打开压缩包…", "Open archive...")) {
                    vm.openArchiveViaPanel()
                }
                .buttonStyle(.bordered)

                Button(vm.t("加载中文示例", "Load CJK sample")) {
                    vm.loadSampleArchiveInExplorer()
                }
                .buttonStyle(.borderless)
                .foregroundStyle(OripackColors.accent(scheme))

                Divider().frame(height: 18)

                Text(vm.t("编码", "Encoding"))
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                Picker("Encoding", selection: $vm.explorerEncoding) {
                    Text(vm.t("自动 (CJK)", "Auto (CJK)")).tag(ZipFilenameEncoding.auto)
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

                TextField(vm.t("按名称筛选条目", "Filter entries by name"), text: $vm.explorerSearch)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 210)

                Spacer()

                Button {
                    vm.verifyCurrentArchive()
                } label: {
                    Text(vm.isVerifying ? vm.t("校验中…", "Verifying...") : vm.t("校验完整性", "Verify integrity"))
                        .font(.system(size: 13, weight: .semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                }
                .buttonStyle(.bordered)
                .disabled(vm.archiveURL == nil || vm.isVerifying || vm.isExplorerVaultLocked)

                Button {
                    vm.extractSelectedEntries()
                } label: {
                    let count = vm.selectedExtractEntries.count
                    Text(vm.language == .zh ? "提取所选 (\(count))" : "Extract selected (\(count))")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(OripackColors.accent(scheme), in: RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
                .disabled(vm.selectedExtractEntries.isEmpty || vm.isExplorerVaultLocked)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 12)
            .background(OripackColors.secondarySurface(scheme))
            .overlay(alignment: .bottom) {
                Rectangle().fill(OripackColors.seam(scheme)).frame(height: 1)
            }

            // Split: Entry Table + Quick Look Preview
            HStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            Text(vm.archiveURL?.lastPathComponent ?? vm.t("免解压直接浏览并提取单文件", "Browse and extract without unpacking"))
                                .font(.system(size: 20, weight: .bold))
                                .tracking(-0.3)
                            Spacer()
                            if let kind = vm.archiveKind {
                                Text(vm.language == .zh
                                     ? "\(kind.title(.zh)) · 目录读取 \(String(format: "%.2f ms", vm.explorerTOCTimeMs))"
                                     : "\(kind.title(.en)) · TOC \(String(format: "%.2f ms", vm.explorerTOCTimeMs))")
                                    .font(.system(size: 13))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                        }

                        // Archive Bomb Risk Banner
                        if let analysis = vm.archiveAnalysis, analysis.isArchiveBombRisk {
                            bombWarningBanner(analysis)
                        }

                        // Encrypted .oriv Vault Unlock Banner
                        if vm.isExplorerVaultLocked {
                            vaultUnlockBanner
                        }

                        // Integrity Verification Result Banner
                        if let report = vm.verificationReport {
                            verificationBanner(report)
                        }

                        if vm.isExplorerVaultLocked {
                            Text(vm.t("加密私密包已锁定。解锁后即可在内存中直接浏览目录、快速预览与选择性提取。",
                                      "Encrypted vault is locked. Unlock above to inspect entries, preview, and selectively extract in memory."))
                                .font(.system(size: 15))
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 24)
                        } else if vm.filteredExplorerEntries.isEmpty {
                            Text(vm.t("将 .zip、.ori、.oriv、.tar.* 或 .001 压缩包拖放到此处，或点击上方「加载中文示例」。",
                                      "Drop a .zip, .ori, .oriv, .tar.*, or .001 archive here, or click Load CJK sample above."))
                                .font(.system(size: 15))
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 32)
                        } else {
                            entryListTable
                        }
                    }
                    .padding(24)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(isDropTargeted ? OripackColors.accent(scheme).opacity(0.06) : OripackColors.canvas(scheme))
                .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                    guard let first = providers.first else { return false }
                    first.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                        let url = (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) } ?? (item as? URL)
                        if let resolved = url {
                            Task { @MainActor in vm.openArchive(url: resolved) }
                        }
                    }
                    return true
                }

                // Right Preview Pane
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Text(selectedEntryName)
                            .font(.system(size: 18, weight: .semibold))
                            .lineLimit(1)
                        Spacer()
                        Text(vm.previewMeta)
                            .font(.system(size: 13))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }

                    ScrollView([.vertical, .horizontal]) {
                        if let image = vm.previewImage {
                            Image(nsImage: image)
                                .resizable()
                                .scaledToFit()
                                .frame(maxWidth: 320, maxHeight: 320)
                                .padding(16)
                        } else {
                            Text(vm.previewText)
                                .font(.system(size: 13, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(14)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(OripackColors.secondarySurface(scheme), in: RoundedRectangle(cornerRadius: 10))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(OripackColors.subtleSeam(scheme), lineWidth: 1)
                    )

                    if !vm.explorerFeedback.isEmpty {
                        Text(vm.explorerFeedback)
                            .font(.system(size: 13))
                            .monospacedDigit()
                            .foregroundStyle(OripackColors.positive(scheme))
                    }
                }
                .padding(24)
                .frame(width: 410)
                .background(OripackColors.surface(scheme))
                .overlay(alignment: .leading) {
                    Rectangle().fill(OripackColors.seam(scheme)).frame(width: 1)
                }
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
                Text(vm.t("炸包风险预警", "Archive bomb risk warning"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(color)
                Text(reason)
                    .font(.system(size: 13))
                    .foregroundStyle(.primary)
            }
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(color.opacity(0.10), in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(color.opacity(0.36), lineWidth: 1))
    }

    private var vaultUnlockBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Image(systemName: "lock.fill")
                    .foregroundStyle(OripackColors.accent(scheme))
                Text(vm.t("AES-256-GCM 加密私密包，请输入密码解锁：", "AES-256-GCM encrypted vault. Enter password to unlock:"))
                    .font(.system(size: 13, weight: .medium))
                SecureField(vm.t("输入解压密码", "Enter password"), text: $vm.explorerVaultPassword)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 190)
                    .onSubmit { vm.unlockExplorerVault() }
                Button(vm.t("解锁浏览", "Unlock")) {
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
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(OripackColors.surface(scheme), in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(OripackColors.seam(scheme), lineWidth: 1))
    }

    private func verificationBanner(_ report: ArchiveVerificationReport) -> some View {
        let color = report.isValid ? OripackColors.positive(scheme) : OripackColors.danger(scheme)
        let message: String
        if report.isValid {
            message = vm.t(
                "完整性校验通过：已检验 \(report.checkedEntries) 个条目（\(OripackFormat.bytes(report.totalBytes))），耗时 \(OripackFormat.duration(report.elapsedSeconds)) · 吞吐 \(OripackFormat.speed(report.throughputMBps))（零磁盘写入）",
                "Integrity verified: \(report.checkedEntries) entries (\(OripackFormat.bytes(report.totalBytes))) checked in \(OripackFormat.duration(report.elapsedSeconds)) at \(OripackFormat.speed(report.throughputMBps)) (zero disk writes)"
            )
        } else {
            message = vm.t(
                "完整性校验失败：\(report.failedEntries.count) / \(report.checkedEntries) 个条目校验异常（\(report.failedEntries.prefix(3).joined(separator: ", "))）",
                "Integrity check failed: \(report.failedEntries.count) of \(report.checkedEntries) entries failed (\(report.failedEntries.prefix(3).joined(separator: ", ")))"
            )
        }
        return HStack(spacing: 10) {
            Image(systemName: report.isValid ? "checkmark.shield.fill" : "xmark.shield.fill")
                .foregroundStyle(color)
            Text(message)
                .font(.system(size: 13, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(color)
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(color.opacity(0.10), in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(color.opacity(0.32), lineWidth: 1))
    }

    private var selectedEntryName: String {
        if let id = vm.selectedEntryID,
           let match = vm.explorerEntries.first(where: { $0.id == id }) {
            return (match.path as NSString).lastPathComponent
        }
        return vm.t("快速预览", "Quick Look preview")
    }

    private var entryListTable: some View {
        VStack(spacing: 0) {
            HStack {
                Text(vm.t("条目路径", "Entry path")).frame(maxWidth: .infinity, alignment: .leading)
                Text(vm.t("原始大小", "Original")).frame(width: 84, alignment: .trailing)
                Text(vm.t("压缩后", "Packed")).frame(width: 84, alignment: .trailing)
                Text(vm.t("压缩方式", "Method")).frame(width: 88, alignment: .trailing)
                Text(vm.t("校验值", "Checksum")).frame(width: 112, alignment: .trailing)
            }
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.secondary)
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
                                    .foregroundStyle(entry.isSelectedForExtract ? OripackColors.accent(scheme) : .secondary)
                            }
                            .buttonStyle(.plain)
                            .disabled(entry.isDirectory)

                            Text(entry.path)
                                .font(.system(size: 15))
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        Text(entry.isDirectory ? "0 B" : OripackFormat.bytes(entry.uncompressedSize))
                            .font(.system(size: 13))
                            .monospacedDigit()
                            .frame(width: 84, alignment: .trailing)

                        Text(entry.isDirectory ? "0 B" : OripackFormat.bytes(entry.compressedSize))
                            .font(.system(size: 13))
                            .monospacedDigit()
                            .frame(width: 84, alignment: .trailing)

                        Text(entry.methodLabel)
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .frame(width: 88, alignment: .trailing)

                        Text(entry.checksumDisplay)
                            .font(.system(size: 13, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(width: 112, alignment: .trailing)
                    }
                    .padding(.vertical, 9)
                    .padding(.horizontal, 6)
                    .background(isSelected ? OripackColors.accent(scheme).opacity(0.11) : Color.clear)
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
    }
}

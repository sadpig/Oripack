import SwiftUI
import UniformTypeIdentifiers
import OripackArchive

/// Zero-extract Archive Explorer with live CJK encoding repair, Quick Look preview, and selective extraction.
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
                .foregroundStyle(OripackColors.sapphire)

                Divider().frame(height: 18)

                Text(vm.t("编码", "Encoding"))
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                Picker("Encoding", selection: $vm.explorerEncoding) {
                    Text(vm.t("自动 (CJK)", "Auto (CJK)")).tag(ZipFilenameEncoding.auto)
                    Text("UTF-8").tag(ZipFilenameEncoding.utf8)
                    Text("GBK").tag(ZipFilenameEncoding.gbk)
                    Text("Shift-JIS").tag(ZipFilenameEncoding.shiftJIS)
                }
                .labelsHidden()
                .frame(width: 124)
                .onChange(of: vm.explorerEncoding) { _, _ in
                    vm.reloadArchiveEncoding()
                }

                TextField(vm.t("按名称筛选条目", "Filter entries by name"), text: $vm.explorerSearch)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 220)

                Spacer()

                Button {
                    vm.extractSelectedEntries()
                } label: {
                    let count = vm.selectedExtractEntries.count
                    Text(vm.language == .zh ? "提取所选 (\(count))" : "Extract selected (\(count))")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(OripackColors.actionGradient, in: RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
                .disabled(vm.selectedExtractEntries.isEmpty)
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
                                     ? "\(kind.title(.zh))，目录读取耗时 \(String(format: "%.2f ms", vm.explorerTOCTimeMs))"
                                     : "\(kind.title(.en)), TOC read in \(String(format: "%.2f ms", vm.explorerTOCTimeMs))")
                                    .font(.system(size: 13))
                                    .foregroundStyle(.secondary)
                            }
                        }

                        if vm.filteredExplorerEntries.isEmpty {
                            Text(vm.t("将 .zip、.ori 或 .tar.* 压缩包拖放到此处，或点击上方「加载中文示例」。",
                                      "Drop a .zip, .ori, or .tar.* archive here, or click Load CJK sample above."))
                                .font(.system(size: 14))
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 32)
                        } else {
                            entryListTable
                        }
                    }
                    .padding(24)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(isDropTargeted ? OripackColors.sapphire.opacity(0.06) : OripackColors.canvas(scheme))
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
                            .font(.system(size: 13, design: .monospaced))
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
                            .font(.system(size: 13, design: .monospaced))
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

            ForEach(vm.filteredExplorerEntries) { entry in
                let isSelected = vm.selectedEntryID == entry.id
                HStack {
                    HStack(spacing: 8) {
                        Button {
                            vm.toggleEntrySelection(id: entry.id)
                        } label: {
                            Image(systemName: entry.isSelectedForExtract ? "checkmark.square.fill" : "square")
                                .foregroundStyle(entry.isSelectedForExtract ? OripackColors.sapphire : .secondary)
                        }
                        .buttonStyle(.plain)
                        .disabled(entry.isDirectory)

                        Text(entry.path)
                            .font(.system(size: 14))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Text(entry.isDirectory ? "0 B" : OripackFormat.bytes(entry.uncompressedSize))
                        .font(.system(size: 13, design: .monospaced))
                        .monospacedDigit()
                        .frame(width: 84, alignment: .trailing)

                    Text(entry.isDirectory ? "0 B" : OripackFormat.bytes(entry.compressedSize))
                        .font(.system(size: 13, design: .monospaced))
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
                .background(isSelected ? OripackColors.sapphire.opacity(0.11) : Color.clear)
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

import SwiftUI
import UniformTypeIdentifiers
import OripackSwift
import OripackArchive

/// Calm, drop-first macOS compression & extraction workbench.
struct FoldUnfoldView: View {
    @Environment(\.colorScheme) private var scheme
    @Bindable var vm: OripackViewModel
    @State private var isDropTargeted = false
    @State private var showAdvancedOptions = false

    var body: some View {
        HStack(spacing: 0) {
            // Left: Clean Drop Stage + Queue + Inline Status + Primary Action
            VStack(spacing: 0) {
                // Stage Header: Mode Switch + Queue Actions
                HStack(spacing: 12) {
                    Picker("Operation", selection: $vm.operation) {
                        ForEach(WorkbenchOperation.allCases) { op in
                            Text(op.title(vm.language)).tag(op)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 164)
                    .onChange(of: vm.operation) { _, newOp in
                        if newOp == .fold && vm.postAction == .deleteArchiveAfterExtract {
                            vm.postAction = .revealInFinder
                        } else if newOp == .unfold && vm.postAction == .moveSourceToTrash {
                            vm.postAction = .revealInFinder
                        }
                        vm.updateIdleTelemetry()
                    }

                    Spacer()

                    if !vm.queuedItems.isEmpty {
                        Button(vm.t("添加…", "Add...")) {
                            vm.chooseFilesToAdd()
                        }
                        .buttonStyle(.borderless)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(OripackColors.accent(scheme))

                        Button(vm.t("清空", "Clear")) {
                            vm.clearQueue()
                        }
                        .buttonStyle(.borderless)
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 22)
                .padding(.top, 18)
                .padding(.bottom, 14)

                // Centerpiece: Empty Drop Zone OR Compact Drop Bar + File List
                if vm.queuedItems.isEmpty {
                    emptyDropZone
                        .padding(.horizontal, 22)
                        .padding(.bottom, 22)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    VStack(spacing: 14) {
                        compactDropBar
                        queueList
                    }
                    .padding(.horizontal, 22)
                    .padding(.bottom, 16)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                // Inline Progress / Last Run Result (strictly hidden when idle with no result)
                if vm.isProcessing || !vm.statusMessage.isEmpty {
                    inlineStatusBar
                }

                // Bottom Action Bar
                HStack(spacing: 12) {
                    Text(bottomSummaryText)
                        .font(.system(size: 13))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    Spacer()

                    Button {
                        vm.runPrimaryWorkbenchAction()
                    } label: {
                        Text(primaryButtonTitle)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 20)
                            .padding(.vertical, 8)
                            .background(
                                OripackColors.accent(scheme).opacity(vm.isProcessing ? 0.6 : 1.0),
                                in: RoundedRectangle(cornerRadius: 8)
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(vm.isProcessing)
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 14)
                .background(OripackColors.surface(scheme))
                .overlay(alignment: .top) {
                    Rectangle().fill(OripackColors.subtleSeam(scheme)).frame(height: 1)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(OripackColors.canvas(scheme))

            // Right: Focused Settings Inspector
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if vm.operation == .fold {
                        // 1. Format (18 formats)
                        VStack(alignment: .leading, spacing: 8) {
                            Text(vm.t("压缩格式", "Format"))
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(.secondary)

                            formatPickerMenu

                            if vm.selectedFormatKind == .ori {
                                Picker("Codec", selection: $vm.selectedCodec) {
                                    Text("LZ4").tag(OriCodec.lz4)
                                    Text("Deflate").tag(OriCodec.deflate)
                                    Text("OriZ").tag(OriCodec.oriz)
                                    Text("OriBWT").tag(OriCodec.oribwt)
                                }
                                .pickerStyle(.segmented)
                                .labelsHidden()
                                .onChange(of: vm.selectedCodec) { _, _ in vm.updateIdleTelemetry() }
                            }
                        }

                        // 2. Compression Level
                        VStack(alignment: .leading, spacing: 8) {
                            Text(vm.t("压缩强度", "Compression level"))
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(.secondary)

                            Picker("Level", selection: $vm.selectedLevel) {
                                ForEach(OriLevel.allCases, id: \.self) { level in
                                    Text(level.localizedName(vm.language)).tag(level)
                                }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                        }
                    }

                    // 3. Password
                    VStack(alignment: .leading, spacing: 8) {
                        Text(vm.t("密码保护", "Password"))
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.secondary)

                        HStack(spacing: 6) {
                            Group {
                                if vm.showVaultPassword {
                                    TextField(
                                        vm.operation == .fold
                                            ? vm.t("留空则不加密", "Optional password")
                                            : vm.t("若为加密包请输入密码", "Password if encrypted"),
                                        text: $vm.vaultPassword
                                    )
                                } else {
                                    SecureField(
                                        vm.operation == .fold
                                            ? vm.t("留空则不加密", "Optional password")
                                            : vm.t("若为加密包请输入密码", "Password if encrypted"),
                                        text: $vm.vaultPassword
                                    )
                                }
                            }
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 13))
                            .onChange(of: vm.vaultPassword) { _, _ in vm.updateIdleTelemetry() }

                            Button {
                                vm.showVaultPassword.toggle()
                            } label: {
                                Image(systemName: vm.showVaultPassword ? "eye.slash" : "eye")
                                    .font(.system(size: 13))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 24, height: 24)
                            }
                            .buttonStyle(.plain)
                        }

                        if vm.isEncryptionEnabled && vm.operation == .fold {
                            Text(vm.t("将以 AES-256-GCM 加密封装为 .\(vm.effectiveExtension)",
                                      "Encrypts with AES-256-GCM as .\(vm.effectiveExtension)"))
                                .font(.system(size: 13))
                                .foregroundStyle(OripackColors.accent(scheme))
                        }
                    }

                    // 4. After completion
                    VStack(alignment: .leading, spacing: 8) {
                        Text(vm.t("完成后", "After completion"))
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.secondary)

                        Picker("PostAction", selection: $vm.postAction) {
                            ForEach(vm.availablePostActions) { action in
                                Text(action.title(vm.language)).tag(action)
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    Rectangle()
                        .fill(OripackColors.subtleSeam(scheme))
                        .frame(height: 1)

                    // 5. Progressive Disclosure: Advanced Options (collapsed by default)
                    DisclosureGroup(isExpanded: $showAdvancedOptions) {
                        VStack(alignment: .leading, spacing: 14) {
                            if vm.operation == .fold {
                                HStack {
                                    Text(vm.t("分卷大小", "Split volume"))
                                        .font(.system(size: 13))
                                    Spacer()
                                    Picker("Volume", selection: $vm.volumePreset) {
                                        ForEach(OripackVolumePreset.allCases) { preset in
                                            Text(preset.title(vm.language)).tag(preset)
                                        }
                                    }
                                    .labelsHidden()
                                    .frame(width: 112)
                                }

                                VStack(alignment: .leading, spacing: 8) {
                                    Text(vm.t("自动排除", "Exclude"))
                                        .font(.system(size: 13, weight: .medium))
                                        .foregroundStyle(.secondary)

                                    Toggle(vm.t("Mac 隐藏文件 (.DS_Store)", "Mac metadata (.DS_Store)"), isOn: $vm.excludeMacMetadata)
                                        .font(.system(size: 13))
                                        .onChange(of: vm.excludeMacMetadata) { _, _ in vm.updateIdleTelemetry() }

                                    Toggle(vm.t("版本控制 (.git, .svn)", "VCS (.git, .svn)"), isOn: $vm.excludeVCS)
                                        .font(.system(size: 13))
                                        .onChange(of: vm.excludeVCS) { _, _ in vm.updateIdleTelemetry() }

                                    Toggle(vm.t("构建产物 (node_modules)", "Build outputs (node_modules)"), isOn: $vm.excludeBuildArtifacts)
                                        .font(.system(size: 13))
                                        .onChange(of: vm.excludeBuildArtifacts) { _, _ in vm.updateIdleTelemetry() }
                                }
                            }

                            HStack {
                                Text(vm.t("文件名编码", "Filename encoding"))
                                    .font(.system(size: 13))
                                Spacer()
                                Picker("Encoding", selection: $vm.filenameEncoding) {
                                    Text(vm.t("自动识别", "Auto")).tag(ZipFilenameEncoding.auto)
                                    Text("UTF-8").tag(ZipFilenameEncoding.utf8)
                                    Text("GBK").tag(ZipFilenameEncoding.gbk)
                                    Text("Shift-JIS").tag(ZipFilenameEncoding.shiftJIS)
                                }
                                .labelsHidden()
                                .frame(width: 112)
                            }

                            Toggle(vm.t("多核并行加速", "Multi-core parallel"), isOn: $vm.useMultiCore)
                                .font(.system(size: 13))
                        }
                        .padding(.top, 12)
                    } label: {
                        Text(vm.t("高级选项", "Advanced options"))
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(20)
            }
            .frame(width: 296)
            .background(OripackColors.surface(scheme))
            .overlay(alignment: .leading) {
                Rectangle().fill(OripackColors.seam(scheme)).frame(width: 1)
            }
        }
    }

    // MARK: - Subviews

    private var emptyDropZone: some View {
        VStack(spacing: 14) {
            OripackMarkView(size: 46)

            VStack(spacing: 5) {
                Text(vm.operation == .fold
                     ? vm.t("将文件或文件夹拖放到此处", "Drop files or folders here")
                     : vm.t("将压缩包拖放到此处即可解压", "Drop an archive here to extract"))
                    .font(.system(size: 16, weight: .semibold))
                Text(vm.t("支持 ZIP、7Z、TAR、ZSTD、DMG、ISO、ORI 等 18 种格式，拖入压缩包自动切换解压",
                          "Supports 18 formats including ZIP, 7Z, TAR, ZSTD, DMG, ISO, and ORI"))
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            Button(vm.operation == .fold ? vm.t("选择文件…", "Choose files...") : vm.t("选择压缩包…", "Choose archive...")) {
                vm.chooseFilesToAdd()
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
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleFileDrop(providers)
            return true
        }
    }

    private var compactDropBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "plus.circle")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(isDropTargeted ? OripackColors.accent(scheme) : .secondary)
            Text(vm.t("继续拖放文件或压缩包到此处添加", "Drop more files or archives here to add"))
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isDropTargeted ? OripackColors.accent(scheme).opacity(0.08) : OripackColors.surface(scheme))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(
                    isDropTargeted ? OripackColors.accent(scheme) : OripackColors.subtleSeam(scheme),
                    style: StrokeStyle(lineWidth: 1, dash: [5, 4])
                )
        )
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleFileDrop(providers)
            return true
        }
    }

    private var queueList: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(vm.queuedItems) { item in
                    let excluded = vm.isItemExcluded(item)
                    HStack(spacing: 10) {
                        Image(systemName: item.isDirectory ? "folder.fill" : "doc.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(item.isDirectory ? OripackColors.accent(scheme) : .secondary)
                            .frame(width: 18)

                        Text(item.name)
                            .font(.system(size: 14))
                            .strikethrough(excluded)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        if excluded {
                            Text(vm.t("已排除", "Excluded"))
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                        } else {
                            Text(item.byteSize < 0 ? vm.t("计算中…", "Sizing...") : OripackFormat.bytes(item.byteSize))
                                .font(.system(size: 13))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }

                        Button {
                            vm.removeQueuedItem(id: item.id)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 22, height: 22)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .opacity(excluded ? 0.5 : 1.0)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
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

    private var inlineStatusBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                if vm.isProcessing {
                    ProgressView()
                        .controlSize(.small)
                } else if vm.lastRunSucceeded == true {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(OripackColors.positive(scheme))
                } else if vm.lastRunSucceeded == false {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(OripackColors.danger(scheme))
                }

                Text(vm.statusMessage)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(vm.lastRunSucceeded == false ? OripackColors.danger(scheme) : .primary)
                    .lineLimit(1)

                Spacer()

                if !vm.metricsMessage.isEmpty {
                    Text(vm.metricsMessage)
                        .font(.system(size: 13))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            if vm.isProcessing {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(OripackColors.subtleSeam(scheme))
                        Capsule()
                            .fill(OripackColors.progressGradient(scheme))
                            .frame(width: geo.size.width * max(0.06, min(1, vm.progressValue)))
                            .animation(.easeOut(duration: 0.18), value: vm.progressValue)
                    }
                }
                .frame(height: 4)
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 10)
        .background(OripackColors.secondarySurface(scheme))
        .overlay(alignment: .top) {
            Rectangle().fill(OripackColors.subtleSeam(scheme)).frame(height: 1)
        }
    }

    private var formatPickerMenu: some View {
        Menu {
            ForEach(OripackFormatKind.allCases) { kind in
                Button {
                    vm.selectedFormatKind = kind
                    vm.updateIdleTelemetry()
                } label: {
                    HStack {
                        Text("\(kind.displayName)  (.\(kind.archiveExtension))")
                        Spacer()
                        Text("⌃⇧\(kind.shortcutKey)")
                    }
                }
                .keyboardShortcut(KeyEquivalent(Character(kind.shortcutKey.lowercased())), modifiers: [.control, .shift])
            }
        } label: {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color(
                        red: Double((vm.selectedFormatKind.badgeColorHex >> 16) & 0xFF) / 255.0,
                        green: Double((vm.selectedFormatKind.badgeColorHex >> 8) & 0xFF) / 255.0,
                        blue: Double(vm.selectedFormatKind.badgeColorHex & 0xFF) / 255.0
                    ))
                    .frame(width: 11, height: 11)
                Text(vm.selectedFormatKind.displayName)
                    .font(.system(size: 14, weight: .semibold))
                Text(".\(vm.selectedFormatKind.archiveExtension)")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                Spacer()
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity)
            .background(OripackColors.canvas(scheme), in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(OripackColors.seam(scheme), lineWidth: 1))
        }
        .menuStyle(.borderlessButton)
    }

    private var bottomSummaryText: String {
        let active = vm.activeQueuedItems
        if active.isEmpty {
            return vm.operation == .fold
                ? vm.t("输出格式：.\(vm.effectiveExtension)", "Output: .\(vm.effectiveExtension)")
                : vm.t("拖入或选择一个压缩包", "Drop or choose an archive")
        }
        let sizeText = OripackFormat.bytes(vm.totalQueuedBytes)
        if vm.operation == .fold {
            return vm.t("共 \(active.count) 项 · \(sizeText) → .\(vm.effectiveExtension)",
                        "\(active.count) items · \(sizeText) → .\(vm.effectiveExtension)")
        } else {
            return vm.t("共 \(active.count) 个压缩包 · \(sizeText)",
                        "\(active.count) archive(s) · \(sizeText)")
        }
    }

    private var primaryButtonTitle: String {
        if vm.isProcessing {
            return vm.operation == .fold ? vm.t("压缩中…", "Compressing...") : vm.t("解压中…", "Extracting...")
        }
        if vm.activeQueuedItems.isEmpty {
            return vm.operation == .fold ? vm.t("选择文件…", "Choose files...") : vm.t("选择压缩包…", "Choose archive...")
        }
        return vm.operation == .fold ? vm.t("开始压缩", "Compress") : vm.t("开始解压", "Extract")
    }

    private func handleFileDrop(_ providers: [NSItemProvider]) {
        for provider in providers {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let url: URL?
                if let data = item as? Data {
                    url = URL(dataRepresentation: data, relativeTo: nil)
                } else if let direct = item as? URL {
                    url = direct
                } else {
                    url = nil
                }
                if let resolved = url {
                    Task { @MainActor in
                        vm.ingestDroppedURLs([resolved])
                    }
                }
            }
        }
    }
}

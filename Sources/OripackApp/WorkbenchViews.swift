import SwiftUI
import UniformTypeIdentifiers
import OripackSwift
import OripackArchive

/// Always-visible 4-column top telemetry strip keeping throughput, output, and integrity front and center.
struct TelemetryStripView: View {
    @Environment(\.colorScheme) private var scheme
    @Bindable var vm: OripackViewModel

    var body: some View {
        HStack(spacing: 0) {
            telemetryCell(
                label: vm.t("压缩速度", "Compression speed"),
                value: vm.lastCompressMBps > 0 ? OripackFormat.speed(vm.lastCompressMBps) : vm.t("待命", "Standby"),
                sub: "\(vm.selectedCodec.displayName)，\(vm.useMultiCore ? vm.t("多核并行", "multi-core") : vm.t("单线程", "1 thread"))",
                accent: OripackColors.accent(scheme)
            )
            Divider().background(OripackColors.subtleSeam(scheme))
            telemetryCell(
                label: vm.t("解压速度", "Decompression speed"),
                value: vm.lastDecompressMBps > 0 ? OripackFormat.speed(vm.lastDecompressMBps) : vm.t("待命", "Standby"),
                sub: vm.t("ARM64 NEON 极速狂野拷贝解码", "ARM64 NEON wild-copy decode"),
                accent: nil
            )
            Divider().background(OripackColors.subtleSeam(scheme))
            telemetryCell(
                label: vm.t("输出与压缩率", "Output & ratio"),
                value: vm.lastOutputSummary,
                sub: vm.lastInputSummary,
                accent: nil
            )
            Divider().background(OripackColors.subtleSeam(scheme))
            telemetryCell(
                label: vm.t("校验与安全", "Integrity & security"),
                value: vm.lastIntegrityStatus,
                sub: vm.lastHygieneSummary,
                accent: nil
            )
        }
        .frame(maxWidth: .infinity)
        .background(OripackColors.surface(scheme))
        .overlay(alignment: .bottom) {
            Rectangle().fill(OripackColors.seam(scheme)).frame(height: 1)
        }
    }

    private func telemetryCell(label: String, value: String, sub: String, accent: Color?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 18, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(accent ?? .primary)
                .lineLimit(1)
            Text(sub)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Primary Fold & Unfold split-pane workbench with v2.0 Presets, AES-256 Vault, Split Volumes, and Smart Exclusions.
struct FoldUnfoldView: View {
    @Environment(\.colorScheme) private var scheme
    @Bindable var vm: OripackViewModel
    @State private var isDropTargeted = false

    var body: some View {
        HStack(spacing: 0) {
            // Left: Presets + Drop Stage + Progress Waveform + Queue
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack {
                        Text(vm.operation == .fold
                             ? vm.t("以 Apple Silicon 原生速度优雅折匣", "Fold files at native Apple Silicon speed")
                             : vm.t("极速拆匣，自动支持分卷与加密私密包", "Unfold archives, split volumes, and .oriv vaults"))
                            .font(.system(size: 22, weight: .bold))
                            .tracking(-0.4)
                        Spacer()
                        Picker("Operation", selection: $vm.operation) {
                            ForEach(WorkbenchOperation.allCases) { op in
                                Text(op.title(vm.language)).tag(op)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(width: 240)
                        .onChange(of: vm.operation) { _, newOp in
                            if newOp == .fold && vm.postAction == .deleteArchiveAfterExtract {
                                vm.postAction = .revealInFinder
                            } else if newOp == .unfold && vm.postAction == .moveSourceToTrash {
                                vm.postAction = .revealInFinder
                            }
                            vm.updateIdleTelemetry()
                        }
                    }

                    // One-Click Presets Bar (Fold mode)
                    if vm.operation == .fold {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 12) {
                                Text(vm.t("一键方案", "Quick preset"))
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                Picker("Preset", selection: $vm.selectedPreset) {
                                    ForEach(OripackPreset.allCases) { preset in
                                        Text(preset.title(vm.language)).tag(preset)
                                    }
                                }
                                .pickerStyle(.segmented)
                                .labelsHidden()
                                .onChange(of: vm.selectedPreset) { _, newPreset in
                                    vm.applyPreset(newPreset)
                                }
                            }
                            Text(vm.selectedPreset.detail(vm.language))
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(OripackColors.surface(scheme), in: RoundedRectangle(cornerRadius: 10))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10)
                                .strokeBorder(OripackColors.subtleSeam(scheme), lineWidth: 1)
                        )
                    }

                    // Drag-and-Drop Stage
                    dropStage

                    // Live Progress & Throughput Waveform
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text(vm.statusMessage)
                                .font(.system(size: 15, weight: .medium))
                                .lineLimit(1)
                            Spacer()
                            Text(vm.metricsMessage)
                                .font(.system(size: 13))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }

                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule()
                                    .fill(OripackColors.subtleSeam(scheme))
                                Capsule()
                                    .fill(OripackColors.progressGradient(scheme))
                                    .frame(width: geo.size.width * max(0, min(1, vm.progressValue)))
                                    .animation(.easeOut(duration: 0.18), value: vm.progressValue)
                            }
                        }
                        .frame(height: 6)

                        throughputWaveform
                    }
                    .padding(.vertical, 14)
                    .overlay(alignment: .top) {
                        Rectangle().fill(OripackColors.subtleSeam(scheme)).frame(height: 1)
                    }
                    .overlay(alignment: .bottom) {
                        Rectangle().fill(OripackColors.subtleSeam(scheme)).frame(height: 1)
                    }

                    // Queued Items Table
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text(vm.t("待处理列表", "Queued items"))
                                .font(.system(size: 18, weight: .semibold))
                            Spacer()
                            Button(vm.t("添加文件…", "Add files...")) {
                                vm.chooseFilesToAdd()
                            }
                            .buttonStyle(.borderless)
                            .foregroundStyle(OripackColors.accent(scheme))

                            if !vm.queuedItems.isEmpty {
                                Button(vm.t("清空", "Clear")) {
                                    vm.clearQueue()
                                }
                                .buttonStyle(.borderless)
                                .foregroundStyle(.secondary)
                            }
                        }

                        if vm.queuedItems.isEmpty {
                            Text(vm.t("暂无待处理文件。请将文件、文件夹或压缩包拖入上方区域，或点击「添加文件…」。",
                                      "No files queued yet. Drop files, folders, or archives above, or click Add files."))
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 12)
                        } else {
                            queueTable
                        }
                    }
                }
                .padding(24)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(OripackColors.canvas(scheme))

            // Right: Clean Hairline-Separated Inspector
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    inspectorSection(vm.t("目标格式（18 种全格式）", "Target format (18 formats)")) {
                        HStack {
                            Text(vm.t("压缩格式", "Format"))
                                .font(.system(size: 15, weight: .medium))
                            Spacer()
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
                                    RoundedRectangle(cornerRadius: 4)
                                        .fill(Color(
                                            red: Double((vm.selectedFormatKind.badgeColorHex >> 16) & 0xFF) / 255.0,
                                            green: Double((vm.selectedFormatKind.badgeColorHex >> 8) & 0xFF) / 255.0,
                                            blue: Double(vm.selectedFormatKind.badgeColorHex & 0xFF) / 255.0
                                        ))
                                        .frame(width: 12, height: 12)
                                    Text(vm.selectedFormatKind.displayName)
                                        .font(.system(size: 14, weight: .semibold))
                                    Text(".\(vm.selectedFormatKind.archiveExtension)")
                                        .font(.system(size: 12, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                    Image(systemName: "chevron.up.chevron.down")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(OripackColors.canvas(scheme), in: RoundedRectangle(cornerRadius: 7))
                                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(OripackColors.seam(scheme), lineWidth: 1))
                            }
                            .menuStyle(.borderlessButton)
                        }

                        if vm.selectedFormatKind == .ori {
                            Picker("Codec", selection: $vm.selectedCodec) {
                                Text("OriLZ4").tag(OriCodec.lz4)
                                Text("Deflate").tag(OriCodec.deflate)
                                Text("OriZ").tag(OriCodec.oriz)
                                Text("OriBWT").tag(OriCodec.oribwt)
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .onChange(of: vm.selectedCodec) { _, _ in vm.updateIdleTelemetry() }
                        }

                        Picker("Level", selection: $vm.selectedLevel) {
                            ForEach(OriLevel.allCases, id: \.self) { level in
                                Text(level.localizedName(vm.language)).tag(level)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()

                        Text(vm.selectedFormatKind == .ori
                             ? vm.selectedCodec.localizedDescription(vm.language)
                             : vm.t("完整支持 7Z / ZIP / TAR / ZSTD / GZIP / BZIP2 / XZ / LZIP / LZ4 / BROTLI / LRZIP / AAR / SNAPPY / WIM / DMG / ISO / ORI / ORIV 共 18 种格式。",
                                    "Full support for 7Z, ZIP, TAR, ZSTD, GZIP, BZIP2, XZ, LZIP, LZ4, BROTLI, LRZIP, AAR, SNAPPY, WIM, DMG, ISO, ORI, and ORIV (18 formats)."))
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    inspectorSection(vm.t("加密与分卷", "Encryption & splitting")) {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(vm.t("AES-256 密码保护", "AES-256 password"))
                                    .font(.system(size: 15, weight: .medium))
                                Spacer()
                                Text(vm.isEncryptionEnabled ? "AES-256-GCM (.oriv)" : vm.t("未加密", "Unencrypted"))
                                    .font(.system(size: 13))
                                    .foregroundStyle(vm.isEncryptionEnabled ? OripackColors.accent(scheme) : .secondary)
                            }

                            HStack(spacing: 8) {
                                Group {
                                    if vm.showVaultPassword {
                                        TextField(
                                            vm.t("留空不加密，输入密码封装 .oriv", "Optional password for .oriv vault"),
                                            text: $vm.vaultPassword
                                        )
                                    } else {
                                        SecureField(
                                            vm.t("留空不加密，输入密码封装 .oriv", "Optional password for .oriv vault"),
                                            text: $vm.vaultPassword
                                        )
                                    }
                                }
                                .textFieldStyle(.roundedBorder)
                                .onChange(of: vm.vaultPassword) { _, _ in vm.updateIdleTelemetry() }

                                Button(vm.showVaultPassword ? vm.t("隐藏", "Hide") : vm.t("显示", "Show")) {
                                    vm.showVaultPassword.toggle()
                                }
                                .buttonStyle(.borderless)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(OripackColors.accent(scheme))
                            }
                        }

                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(vm.t("分卷大小", "Split volume size"))
                                    .font(.system(size: 15, weight: .medium))
                                Text(vm.t("按容量切分为 .001、.002 分卷", "Split into .001, .002 parts"))
                                    .font(.system(size: 13))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Picker("Volume", selection: $vm.volumePreset) {
                                ForEach(OripackVolumePreset.allCases) { preset in
                                    Text(preset.title(vm.language)).tag(preset)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 118)
                        }
                    }

                    inspectorSection(vm.t("智能过滤规则", "Smart exclusion filters")) {
                        Toggle(isOn: $vm.excludeMacMetadata) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(vm.t("Mac 隐藏文件", "Mac hidden metadata"))
                                    .font(.system(size: 15, weight: .medium))
                                Text(".DS_Store, __MACOSX, ._*")
                                    .font(.system(size: 13))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .toggleStyle(.switch)
                        .onChange(of: vm.excludeMacMetadata) { _, _ in vm.updateIdleTelemetry() }

                        Toggle(isOn: $vm.excludeVCS) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(vm.t("版本控制目录", "VCS directories"))
                                    .font(.system(size: 15, weight: .medium))
                                Text(".git, .svn, .hg")
                                    .font(.system(size: 13))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .toggleStyle(.switch)
                        .onChange(of: vm.excludeVCS) { _, _ in vm.updateIdleTelemetry() }

                        Toggle(isOn: $vm.excludeBuildArtifacts) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(vm.t("依赖与构建产物", "Build & package outputs"))
                                    .font(.system(size: 15, weight: .medium))
                                Text("node_modules, .build, DerivedData, target")
                                    .font(.system(size: 13))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .toggleStyle(.switch)
                        .onChange(of: vm.excludeBuildArtifacts) { _, _ in vm.updateIdleTelemetry() }
                    }

                    inspectorSection(vm.t("并行与完成后动作", "Execution & post-action")) {
                        Toggle(isOn: $vm.useMultiCore) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(vm.t("多核并行加速", "Parallel multi-core"))
                                    .font(.system(size: 15, weight: .medium))
                                Text(vm.t("启用 \(OripackEngine.defaultThreadCount) 个性能核线程",
                                          "Use \(OripackEngine.defaultThreadCount) Apple Silicon threads"))
                                    .font(.system(size: 13))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .toggleStyle(.switch)

                        HStack {
                            Text(vm.t("完成后动作", "After completion"))
                                .font(.system(size: 15, weight: .medium))
                            Spacer()
                            Picker("PostAction", selection: $vm.postAction) {
                                ForEach(vm.availablePostActions) { action in
                                    Text(action.title(vm.language)).tag(action)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 156)
                        }

                        HStack {
                            Text(vm.t("文件名编码", "Filename encoding"))
                                .font(.system(size: 15, weight: .medium))
                            Spacer()
                            Picker("Encoding", selection: $vm.filenameEncoding) {
                                Text(vm.t("自动识别", "Auto")).tag(ZipFilenameEncoding.auto)
                                Text("UTF-8").tag(ZipFilenameEncoding.utf8)
                                Text("GBK").tag(ZipFilenameEncoding.gbk)
                                Text("Shift-JIS").tag(ZipFilenameEncoding.shiftJIS)
                            }
                            .labelsHidden()
                            .frame(width: 118)
                        }
                    }

                    inspectorSection(vm.t("输出摘要", "Output summary"), isLast: true) {
                        summaryRow(vm.t("目标后缀", "Extension"), ".\(vm.effectiveExtension)")
                        summaryRow(
                            vm.t("完整性与加密", "Integrity & cipher"),
                            vm.isEncryptionEnabled
                                ? "AES-256-GCM + SHA256"
                                : (vm.selectedFormat == .zip ? "ARMv8 CRC32" : "XXH64 + CRC32")
                        )
                        summaryRow(vm.t("分卷策略", "Volume layout"), vm.volumePreset.title(vm.language))
                        summaryRow(vm.t("第三方库", "Third-party libs"), vm.t("零依赖（纯自研 C17）", "Zero (clean-room C17)"))
                    }
                }
                .padding(22)
            }
            .frame(width: 372)
            .background(OripackColors.surface(scheme))
            .overlay(alignment: .leading) {
                Rectangle().fill(OripackColors.seam(scheme)).frame(width: 1)
            }
        }
    }

    private var dropStage: some View {
        HStack(spacing: 16) {
            OripackMarkView(size: 42)
            VStack(alignment: .leading, spacing: 3) {
                Text(vm.t("将文件夹、文件或压缩包拖放到此处", "Drop folders, files, or archives anywhere here"))
                    .font(.system(size: 15, weight: .semibold))
                Text(vm.t("支持 .ori、.oriv 加密包、.zip、.tar.* 与 .001 分卷压缩包。",
                          "Supports .ori, encrypted .oriv vaults, .zip, .tar.*, and .001 split volumes."))
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                vm.runPrimaryWorkbenchAction()
            } label: {
                Text(primaryButtonTitle)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 9)
                    .background(OripackColors.accent(scheme), in: RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)
            .disabled(vm.isProcessing)
        }
        .padding(18)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(isDropTargeted ? OripackColors.accent(scheme).opacity(0.08) : OripackColors.surface(scheme))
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

    private var primaryButtonTitle: String {
        if vm.isProcessing {
            return vm.operation == .fold ? vm.t("折匣中…", "Folding...") : vm.t("拆匣中…", "Unfolding...")
        }
        let count = vm.activeQueuedItems.count
        if count == 0 {
            return vm.operation == .fold ? vm.t("选择文件", "Choose files") : vm.t("选择压缩包", "Choose archive")
        }
        if vm.language == .zh {
            return vm.operation == .fold ? "折匣打包 (\(count) 项)" : "拆匣解压 (\(count) 项)"
        }
        let verb = vm.operation == .fold ? "Fold" : "Unfold"
        return "\(verb) \(count) \(count == 1 ? "item" : "items")"
    }

    private var throughputWaveform: some View {
        Canvas { context, size in
            let pts = vm.waveformSamples
            guard pts.count >= 2 else { return }
            let step = size.width / CGFloat(pts.count - 1)
            var stroke = Path()
            for (idx, val) in pts.enumerated() {
                let x = CGFloat(idx) * step
                let y = size.height - 6 - CGFloat(val) * (size.height - 14)
                if idx == 0 { stroke.move(to: CGPoint(x: x, y: y)) }
                else { stroke.addLine(to: CGPoint(x: x, y: y)) }
            }
            var fill = stroke
            fill.addLine(to: CGPoint(x: size.width, y: size.height))
            fill.addLine(to: CGPoint(x: 0, y: size.height))
            fill.closeSubpath()

            let accent = OripackColors.accent(scheme)
            context.fill(
                fill,
                with: .linearGradient(
                    Gradient(colors: [accent.opacity(0.18), accent.opacity(0.0)]),
                    startPoint: CGPoint(x: 0, y: 0),
                    endPoint: CGPoint(x: 0, y: size.height)
                )
            )
            context.stroke(stroke, with: .color(accent), lineWidth: 2)
        }
        .frame(height: 50)
    }

    private var queueTable: some View {
        VStack(spacing: 0) {
            HStack {
                Text(vm.t("名称", "Name")).frame(maxWidth: .infinity, alignment: .leading)
                Text(vm.t("类型", "Kind")).frame(width: 120, alignment: .leading)
                Text(vm.t("大小", "Size")).frame(width: 96, alignment: .trailing)
                Text(vm.t("状态", "Status")).frame(width: 84, alignment: .trailing)
            }
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.vertical, 8)
            .overlay(alignment: .bottom) {
                Rectangle().fill(OripackColors.seam(scheme)).frame(height: 1)
            }

            LazyVStack(spacing: 0) {
                ForEach(vm.queuedItems) { item in
                    let excluded = vm.isItemExcluded(item)
                    HStack {
                        Text(item.name)
                            .font(.system(size: 15))
                            .strikethrough(excluded)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(item.kind)
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .frame(width: 120, alignment: .leading)
                        Text(item.byteSize < 0 ? vm.t("计算中…", "Sizing...") : OripackFormat.bytes(item.byteSize))
                            .font(.system(size: 13))
                            .monospacedDigit()
                            .strikethrough(excluded)
                            .frame(width: 96, alignment: .trailing)
                        Text(excluded ? vm.t("已过滤", "Excluded") : vm.t("待处理", "Active"))
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(excluded ? Color.secondary : OripackColors.positive(scheme))
                            .frame(width: 84, alignment: .trailing)
                    }
                    .opacity(excluded ? 0.56 : 1.0)
                    .padding(.vertical, 9)
                    .overlay(alignment: .bottom) {
                        Rectangle().fill(OripackColors.subtleSeam(scheme)).frame(height: 1)
                    }
                }
            }
        }
    }

    private func inspectorSection<Content: View>(
        _ title: String,
        isLast: Bool = false,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            Text(title)
                .font(.system(size: 18, weight: .semibold))
            content()
        }
        .padding(.vertical, 15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) {
            if !isLast {
                Rectangle().fill(OripackColors.subtleSeam(scheme)).frame(height: 1)
            }
        }
    }

    private func summaryRow(_ key: String, _ value: String) -> some View {
        HStack {
            Text(key)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(.system(size: 13, weight: .medium))
                .monospacedDigit()
        }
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

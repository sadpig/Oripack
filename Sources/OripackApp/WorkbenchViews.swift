import SwiftUI
import UniformTypeIdentifiers
import OripackSwift
import OripackArchive

/// Always-visible 4-column top telemetry strip keeping compression & decompression speed front and center.
struct TelemetryStripView: View {
    @Environment(\.colorScheme) private var scheme
    @Bindable var vm: OripackViewModel

    var body: some View {
        HStack(spacing: 0) {
            telemetryCell(
                label: vm.t("压缩速度", "Compression speed"),
                value: vm.lastCompressMBps > 0 ? OripackFormat.speed(vm.lastCompressMBps) : vm.t("待命", "Standby"),
                sub: "\(vm.selectedCodec.displayName)，\(vm.useMultiCore ? vm.t("多核并行", "multi-core") : vm.t("单线程", "1 thread"))",
                accent: OripackColors.sapphire
            )
            Divider().background(OripackColors.subtleSeam(scheme))
            telemetryCell(
                label: vm.t("解压速度", "Decompression speed"),
                value: vm.lastDecompressMBps > 0 ? OripackFormat.speed(vm.lastDecompressMBps) : vm.t("待命", "Standby"),
                sub: vm.t("ARM64 NEON 极速狂野拷贝解码", "ARM64 NEON wild-copy decode"),
                accent: OripackColors.cyan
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
                label: vm.t("校验与洁净度", "Integrity & hygiene"),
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
                .font(.system(size: 18, weight: .semibold, design: .monospaced))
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

/// Primary Fold & Unfold split-pane workbench.
struct FoldUnfoldView: View {
    @Environment(\.colorScheme) private var scheme
    @Bindable var vm: OripackViewModel
    @State private var isDropTargeted = false

    var body: some View {
        HStack(spacing: 0) {
            // Left: Stage + Progress Waveform + Queue
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    HStack {
                        Text(vm.operation == .fold
                             ? vm.t("以 Apple Silicon 原生速度优雅折匣", "Fold files at native Apple Silicon speed")
                             : vm.t("极速拆匣，自动修复中日文文件名乱码", "Unfold archives with automatic CJK repair"))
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
                                .font(.system(size: 13, design: .monospaced))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }

                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule()
                                    .fill(OripackColors.subtleSeam(scheme))
                                Capsule()
                                    .fill(OripackColors.opticalProgressGradient)
                                    .frame(width: geo.size.width * max(0, min(1, vm.progressValue)))
                                    .animation(.easeOut(duration: 0.18), value: vm.progressValue)
                            }
                        }
                        .frame(height: 7)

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
                            .foregroundStyle(OripackColors.sapphire)

                            if !vm.queuedItems.isEmpty {
                                Button(vm.t("清空", "Clear")) {
                                    vm.clearQueue()
                                }
                                .buttonStyle(.borderless)
                                .foregroundStyle(.secondary)
                            }
                        }

                        if vm.queuedItems.isEmpty {
                            Text(vm.t("暂无待处理文件。请将文件或文件夹拖入上方区域，或点击「添加文件…」。",
                                      "No files queued yet. Drop files or folders above, or click Add files."))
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
                    inspectorSection(vm.t("压缩算法引擎", "Codec engine")) {
                        Picker("Codec", selection: $vm.selectedCodec) {
                            Text("OriLZ4").tag(OriCodec.lz4)
                            Text("Deflate").tag(OriCodec.deflate)
                            Text("OriZ").tag(OriCodec.oriz)
                            Text("OriBWT").tag(OriCodec.oribwt)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .onChange(of: vm.selectedCodec) { _, _ in vm.updateIdleTelemetry() }

                        Text(vm.selectedCodec.localizedDescription(vm.language))
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    inspectorSection(vm.t("归档容器格式", "Container format")) {
                        Picker("Format", selection: $vm.selectedFormat) {
                            ForEach(FoldOutputFormat.allCases) { f in
                                Text(f.title(vm.language)).tag(f)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .onChange(of: vm.selectedFormat) { _, _ in vm.updateIdleTelemetry() }
                    }

                    inspectorSection(vm.t("速度与压缩率档位", "Speed vs. ratio level")) {
                        Picker("Level", selection: $vm.selectedLevel) {
                            ForEach(OriLevel.allCases, id: \.self) { level in
                                Text(level.localizedName(vm.language)).tag(level)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                    }

                    inspectorSection(vm.t("并行与洁净选项", "Execution & hygiene")) {
                        Toggle(isOn: $vm.useMultiCore) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(vm.t("多核并行加速", "Parallel multi-core"))
                                    .font(.system(size: 15, weight: .medium))
                                Text(vm.t("启用 \(OripackEngine.defaultThreadCount) 个 Apple Silicon 工作线程",
                                          "Use \(OripackEngine.defaultThreadCount) Apple Silicon worker threads"))
                                    .font(.system(size: 13))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .toggleStyle(.switch)

                        Toggle(isOn: $vm.cleanMacMetadata) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(vm.t("清理 Mac 隐藏文件", "Clean Mac metadata"))
                                    .font(.system(size: 15, weight: .medium))
                                Text(vm.t("自动剥离 .DS_Store、__MACOSX 与 ._* 文件",
                                          "Strip .DS_Store, __MACOSX, and ._* files"))
                                    .font(.system(size: 13))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .toggleStyle(.switch)
                        .onChange(of: vm.cleanMacMetadata) { _, _ in vm.updateIdleTelemetry() }

                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(vm.t("文件名编码", "Filename encoding"))
                                    .font(.system(size: 15, weight: .medium))
                                Text(vm.t("修复 Windows 中文/日文 ZIP 乱码",
                                          "Repair legacy CJK ZIP names"))
                                    .font(.system(size: 13))
                                    .foregroundStyle(.secondary)
                            }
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
                    }

                    inspectorSection(vm.t("输出摘要", "Output summary"), isLast: true) {
                        summaryRow(vm.t("目标后缀", "Extension"), ".\(vm.effectiveExtension)")
                        summaryRow(vm.t("完整性校验", "Checksum"), vm.selectedFormat == .zip ? "ARMv8 CRC32" : "XXH64 + CRC32")
                        summaryRow(vm.t("工作线程", "Worker threads"),
                                   vm.useMultiCore
                                   ? vm.t("\(OripackEngine.defaultThreadCount) 核并行", "\(OripackEngine.defaultThreadCount) parallel")
                                   : vm.t("1 线程确定性", "1 deterministic"))
                        summaryRow(vm.t("第三方库", "Third-party libs"), vm.t("零依赖（纯自研 C17）", "Zero (clean-room C17)"))
                    }
                }
                .padding(24)
            }
            .frame(width: 356)
            .background(OripackColors.surface(scheme))
            .overlay(alignment: .leading) {
                Rectangle().fill(OripackColors.seam(scheme)).frame(width: 1)
            }
        }
    }

    private var dropStage: some View {
        HStack(spacing: 16) {
            OripackMarkView(size: 44)
            VStack(alignment: .leading, spacing: 3) {
                Text(vm.t("将文件夹、文件或压缩包拖放到此处", "Drop folders, files, or archives anywhere here"))
                    .font(.system(size: 15, weight: .semibold))
                Text(vm.t("支持 ZIP、TAR、GZIP、LZ4、OriZ、OriBWT 及支持随机索引的 ORI 容器。",
                          "Supports ZIP, TAR, GZIP, LZ4, OriZ, OriBWT, and random-access ORI containers."))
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
                    .background(OripackColors.actionGradient, in: RoundedRectangle(cornerRadius: 9))
            }
            .buttonStyle(.plain)
            .disabled(vm.isProcessing)
        }
        .padding(20)
        .background(
            RoundedRectangle(cornerRadius: 14)
                .fill(isDropTargeted ? OripackColors.sapphire.opacity(0.08) : OripackColors.surface(scheme))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(
                    isDropTargeted ? OripackColors.sapphire : OripackColors.seam(scheme),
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

            context.fill(
                fill,
                with: .linearGradient(
                    Gradient(colors: [OripackColors.sapphire.opacity(0.20), OripackColors.cyan.opacity(0.0)]),
                    startPoint: CGPoint(x: 0, y: 0),
                    endPoint: CGPoint(x: 0, y: size.height)
                )
            )
            context.stroke(
                stroke,
                with: .linearGradient(
                    Gradient(colors: [OripackColors.sapphire, OripackColors.cyan]),
                    startPoint: CGPoint(x: 0, y: 0),
                    endPoint: CGPoint(x: size.width, y: 0)
                ),
                lineWidth: 2
            )
        }
        .frame(height: 54)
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

            ForEach(vm.queuedItems) { item in
                let stripped = vm.cleanMacMetadata && item.isMacMetadata
                HStack {
                    Text(item.name)
                        .strikethrough(stripped)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(item.kind)
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .frame(width: 120, alignment: .leading)
                    Text(OripackFormat.bytes(item.byteSize))
                        .font(.system(size: 13, design: .monospaced))
                        .monospacedDigit()
                        .strikethrough(stripped)
                        .frame(width: 96, alignment: .trailing)
                    Text(stripped ? vm.t("已过滤", "Stripped") : vm.t("待处理", "Active"))
                        .font(.system(size: 13, design: .monospaced))
                        .foregroundStyle(stripped ? Color.secondary : OripackColors.positive(scheme))
                        .frame(width: 84, alignment: .trailing)
                }
                .opacity(stripped ? 0.58 : 1.0)
                .padding(.vertical, 9)
                .overlay(alignment: .bottom) {
                    Rectangle().fill(OripackColors.subtleSeam(scheme)).frame(height: 1)
                }
            }
        }
    }

    private func inspectorSection<Content: View>(
        _ title: String,
        isLast: Bool = false,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.system(size: 18, weight: .semibold))
            content()
        }
        .padding(.vertical, 16)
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
                .font(.system(size: 13, design: .monospaced))
                .monospacedDigit()
        }
    }

    private func codecDescription(_ codec: OriCodec) -> String {
        switch codec {
        case .lz4:
            return "Spec-exact LZ4 Block and Frame with NEON 16-byte match scan and wild-copy decode."
        case .deflate, .gzip:
            return "RFC 1951 DEFLATE / RFC 1952 GZIP interoperable with macOS unzip and gzip."
        case .oriz:
            return "Clean-room LZ77 with repeat-offset cache and tANS entropy coding for high ratio and multi-GB/s decode."
        case .oribwt:
            return "Parallel block Burrows-Wheeler Transform + Move-To-Front + Canonical Huffman for maximum text density."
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

import SwiftUI
import OripackSwift

/// Live Apple Silicon Performance Lab running real compression & decompression benchmarks on the user's Mac.
struct PerformanceLabView: View {
    @Environment(\.colorScheme) private var scheme
    @Bindable var vm: OripackViewModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HStack(alignment: .center, spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(vm.t("Apple Silicon 实时压缩性能实验室", "Apple Silicon live codec benchmark studio"))
                            .font(.system(size: 22, weight: .bold))
                            .tracking(-0.4)
                        Text(vm.labNote)
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()

                    Picker("Corpus", selection: $vm.labCorpus) {
                        ForEach(BenchCorpusKind.allCases) { kind in
                            Text(kind.title(vm.language)).tag(kind)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 340)

                    Picker("Threads", selection: $vm.labMultiCore) {
                        Text(vm.t("多核并行", "Multi-core")).tag(true)
                        Text(vm.t("单线程", "1 thread")).tag(false)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 170)

                    Button {
                        vm.runLiveBenchmark()
                    } label: {
                        Text(vm.labRunning ? vm.t("压测中…", "Running...") : vm.t("运行实时压测", "Run live benchmark"))
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                            .background(OripackColors.actionGradient, in: RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                    .disabled(vm.labRunning)
                }
                .padding(.bottom, 16)
                .overlay(alignment: .bottom) {
                    Rectangle().fill(OripackColors.seam(scheme)).frame(height: 1)
                }

                if vm.labRows.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(vm.t("尚未运行性能测试", "No benchmark run yet"))
                            .font(.system(size: 18, weight: .semibold))
                        Text(vm.t("点击「运行实时压测」，直接在本机 CPU 上对 OriLZ4、OriZ (tANS)、OriDeflate / GZIP 与 OriBWT 进行 8 MiB 往返压缩/解压字节级校验测速。",
                                  "Press Run live benchmark to compress, decompress, and byte-verify 8 MiB across OriLZ4, OriZ (tANS), OriDeflate / GZIP, and OriBWT directly on your CPU."))
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 24)
                } else {
                    let maxComp = max(1.0, vm.labRows.map(\.compressMBps).max() ?? 1.0)
                    let maxDecomp = max(1.0, vm.labRows.map(\.decompressMBps).max() ?? 1.0)

                    HStack(alignment: .top, spacing: 32) {
                        barChartBlock(title: vm.t("压缩吞吐量 (MB/s)", "Compression throughput (MB/s)"), rows: vm.labRows, maxVal: maxComp, isDecompress: false)
                        barChartBlock(title: vm.t("解压吞吐量 (MB/s)", "Decompression throughput (MB/s)"), rows: vm.labRows, maxVal: maxDecomp, isDecompress: true)
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        Text(vm.t("实测算法对比", "Measured codec comparison"))
                            .font(.system(size: 18, weight: .semibold))
                        comparisonTable
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: 1280, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(OripackColors.canvas(scheme))
    }

    private func barChartBlock(title: String, rows: [LiveBenchRow], maxVal: Double, isDecompress: Bool) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title)
                .font(.system(size: 18, weight: .semibold))

            ForEach(rows) { row in
                let val = isDecompress ? row.decompressMBps : row.compressMBps
                let frac = max(0.03, min(1.0, val / maxVal))
                HStack(spacing: 12) {
                    Text(row.name)
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 132, alignment: .leading)

                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 6)
                                .fill(OripackColors.subtleSeam(scheme))
                            RoundedRectangle(cornerRadius: 6)
                                .fill(isDecompress
                                      ? LinearGradient(colors: [OripackColors.indigo, OripackColors.cyan], startPoint: .leading, endPoint: .trailing)
                                      : LinearGradient(colors: [OripackColors.sapphire, Color(red: 0x60 / 255, green: 0xA5 / 255, blue: 0xFA / 255)], startPoint: .leading, endPoint: .trailing))
                                .frame(width: geo.size.width * frac)
                        }
                    }
                    .frame(height: 12)

                    Text(OripackFormat.speed(val))
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                        .frame(width: 96, alignment: .trailing)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var comparisonTable: some View {
        VStack(spacing: 0) {
            HStack {
                Text(vm.t("算法", "Codec")).frame(width: 150, alignment: .leading)
                Text(vm.t("自研实现细节", "Implementation")).frame(maxWidth: .infinity, alignment: .leading)
                Text(vm.t("压缩速度", "Compress")).frame(width: 112, alignment: .trailing)
                Text(vm.t("解压速度", "Decompress")).frame(width: 112, alignment: .trailing)
                Text(vm.t("节省空间", "Space saved")).frame(width: 100, alignment: .trailing)
                Text(vm.t("压缩体积", "Packed size")).frame(width: 100, alignment: .trailing)
            }
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.vertical, 8)
            .overlay(alignment: .bottom) {
                Rectangle().fill(OripackColors.seam(scheme)).frame(height: 1)
            }

            ForEach(vm.labRows) { row in
                HStack {
                    Text(row.name)
                        .font(.system(size: 15, weight: .semibold))
                        .frame(width: 150, alignment: .leading)
                    Text(row.implementation)
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(OripackFormat.speed(row.compressMBps))
                        .font(.system(size: 13, design: .monospaced))
                        .monospacedDigit()
                        .frame(width: 112, alignment: .trailing)
                    Text(OripackFormat.speed(row.decompressMBps))
                        .font(.system(size: 13, design: .monospaced))
                        .monospacedDigit()
                        .frame(width: 112, alignment: .trailing)
                    Text(String(format: "%.1f%%", row.savingsPercent))
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(OripackColors.positive(scheme))
                        .frame(width: 100, alignment: .trailing)
                    Text(OripackFormat.bytes(row.packedBytes))
                        .font(.system(size: 13, design: .monospaced))
                        .monospacedDigit()
                        .frame(width: 100, alignment: .trailing)
                }
                .padding(.vertical, 10)
                .overlay(alignment: .bottom) {
                    Rectangle().fill(OripackColors.subtleSeam(scheme)).frame(height: 1)
                }
            }
        }
    }
}

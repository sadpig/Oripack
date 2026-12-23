import SwiftUI
import AppKit

/// Root macOS workbench window combining unified toolbar, live telemetry strip, and active workspace view.
struct OripackRootView: View {
    @Bindable var vm: OripackViewModel

    var body: some View {
        VStack(spacing: 0) {
            unifiedToolbar
            TelemetryStripView(vm: vm)

            Group {
                switch vm.activeTab {
                case .fold:
                    FoldUnfoldView(vm: vm)
                case .explorer:
                    ArchiveExplorerView(vm: vm)
                case .lab:
                    PerformanceLabView(vm: vm)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .preferredColorScheme(vm.appearance.colorScheme)
    }

    private var unifiedToolbar: some View {
        let scheme = vm.appearance.colorScheme
        return HStack(spacing: 16) {
            HStack(spacing: 10) {
                OripackMarkView(size: 28)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(vm.language == .zh ? "折匣" : "Oripack")
                        .font(.system(size: 18, weight: .bold))
                        .tracking(-0.4)
                    Text(vm.language == .zh ? "Oripack" : "折匣")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text("v\(OripackVersion.marketing)")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(OripackColors.seam(scheme).opacity(0.45)))
                }
            }

            Spacer()

            Picker("Workspace", selection: $vm.activeTab) {
                ForEach(OripackWorkspaceTab.allCases) { tab in
                    Text(tab.title(vm.language)).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 340)

            Spacer()

            HStack(spacing: 10) {
                Picker("Language", selection: $vm.language) {
                    ForEach(AppLanguage.allCases) { lang in
                        Text(lang.rawValue).tag(lang)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 96)
                .onChange(of: vm.language) { _, _ in
                    vm.refreshLanguageStrings()
                }

                Picker("Appearance", selection: $vm.appearance) {
                    ForEach(AppAppearanceMode.allCases) { mode in
                        Text(mode.title(vm.language)).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 112)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(OripackColors.surface(scheme).opacity(0.92))
        .overlay(alignment: .bottom) {
            Rectangle().fill(OripackColors.seam(scheme)).frame(height: 1)
        }
    }
}

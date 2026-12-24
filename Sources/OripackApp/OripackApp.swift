import SwiftUI
import AppKit

/// Root macOS workbench window combining a clean single-line toolbar and active workspace view.
struct OripackRootView: View {
    @Bindable var vm: OripackViewModel

    var body: some View {
        VStack(spacing: 0) {
            unifiedToolbar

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
        return HStack(spacing: 14) {
            HStack(spacing: 8) {
                OripackMarkView(size: 22)
                Text(vm.language == .zh ? "折匣" : "Oripack")
                    .font(.system(size: 16, weight: .bold))
                    .tracking(-0.3)
            }

            Spacer()

            Picker("Workspace", selection: $vm.activeTab) {
                ForEach(OripackWorkspaceTab.primaryTabs) { tab in
                    Text(tab.title(vm.language)).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 240)

            Spacer()

            HStack(spacing: 6) {
                Button {
                    vm.language = vm.language == .zh ? .en : .zh
                    vm.refreshLanguageStrings()
                } label: {
                    Text(vm.language == .zh ? "EN" : "中文")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 32, minHeight: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(vm.t("切换界面语言", "Switch language"))

                Button {
                    vm.appearance = vm.appearance == .light ? .dark : .light
                } label: {
                    Image(systemName: vm.appearance == .light ? "moon" : "sun.max")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(vm.t("切换浅色 / 深色外观", "Toggle light / dark appearance"))
            }
        }
        .padding(.leading, 78)
        .padding(.trailing, 18)
        .padding(.vertical, 10)
        .background(OripackColors.surface(scheme))
        .overlay(alignment: .bottom) {
            Rectangle().fill(OripackColors.seam(scheme)).frame(height: 1)
        }
    }
}

import Foundation
import SwiftUI
import AppKit
import OripackSwift
import OripackArchive

@main
@MainActor
final class OripackAppDelegate: NSObject, NSApplicationDelegate {
    private var mainWindow: NSWindow?
    private let viewModel = OripackViewModel()

    // Native macOS Menu Bar Status Item (installed for interactive sessions; omitted on headless Finder/URL tasks)
    private var statusItem: NSStatusItem?
    private var recentSummaryMenuItem: NSMenuItem?

    /// Tracks whether the app was launched via Finder / URL scheme / Services rather than direct user open.
    private var receivedExternalAction = false
    private var userOpenedWindow = false
    private var activeHeadlessTasks = 0

    static func main() {
        let app = NSApplication.shared
        let delegate = OripackAppDelegate()
        app.delegate = delegate
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.servicesProvider = self
        setupMenuBar()

        viewModel.onRecentSummaryUpdated = { [weak self] summary in
            self?.updateRecentSummary(summary)
        }

        // Delay window & status item creation briefly so headless `application(_:open:)` launches never flash UI.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self else { return }
            if !self.receivedExternalAction {
                self.setupStatusItemIfNeeded()
                self.showMainWindow()
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            showMainWindow()
        } else {
            mainWindow?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Keep running in the menu bar when statusItem is active; headless runs terminate when tasks finish.
        return statusItem == nil && activeHeadlessTasks == 0
    }

    // MARK: - Native Menu Bar Status Item (NSStatusItem)

    private func setupStatusItemIfNeeded() {
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            if let img = NSImage(systemSymbolName: "archivebox.fill", accessibilityDescription: "折匣 Oripack") {
                img.isTemplate = true
                button.image = img
            } else {
                button.title = "折匣"
            }
            button.toolTip = "折匣 Oripack"
        }

        let menu = NSMenu(title: "折匣 Oripack")

        let openWorkbench = NSMenuItem(
            title: "打开折匣工作台",
            action: #selector(menuShowMainWindow),
            keyEquivalent: ""
        )
        openWorkbench.target = self
        menu.addItem(openWorkbench)

        menu.addItem(.separator())

        let quickCompress = NSMenuItem(
            title: "选择文件快速压缩…",
            action: #selector(statusBarQuickCompress),
            keyEquivalent: ""
        )
        quickCompress.target = self
        menu.addItem(quickCompress)

        let quickExtract = NSMenuItem(
            title: "选择压缩包快速解压…",
            action: #selector(statusBarQuickExtract),
            keyEquivalent: ""
        )
        quickExtract.target = self
        menu.addItem(quickExtract)

        let quickVerify = NSMenuItem(
            title: "校验压缩包完整性…",
            action: #selector(statusBarVerifyArchive),
            keyEquivalent: ""
        )
        quickVerify.target = self
        menu.addItem(quickVerify)

        menu.addItem(.separator())

        let summaryItem = NSMenuItem(title: "最近操作：就绪", action: nil, keyEquivalent: "")
        summaryItem.isEnabled = false
        menu.addItem(summaryItem)
        self.recentSummaryMenuItem = summaryItem

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: "退出 折匣 Oripack",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        menu.addItem(quitItem)

        item.menu = menu
        self.statusItem = item
    }

    private func updateRecentSummary(_ text: String) {
        recentSummaryMenuItem?.title = text
    }

    @objc private func statusBarQuickCompress() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.prompt = "快速压缩 (.ori)"
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        let urls = panel.urls
        Task.detached(priority: .userInitiated) {
            do {
                let res = try OripackQuickActions.compress(urls: urls, format: .ori, exclusionFilter: .default, postAction: .revealInFinder)
                let msg = "已生成 \(res.outputURL.lastPathComponent) · 节省 \(String(format: "%.1f%%", res.savedPercent)) (\(Self.formatSpeed(res.throughputMBps)))"
                OripackQuickActions.postUserNotification(title: "折匣 · 压缩完成", message: msg)
                await MainActor.run {
                    self.updateRecentSummary("最近压缩：\(res.outputURL.lastPathComponent)")
                }
            } catch {
                OripackQuickActions.postUserNotification(title: "折匣 · 压缩失败", message: error.localizedDescription)
            }
        }
    }

    @objc private func statusBarQuickExtract() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.prompt = "快速解压"
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        let urls = panel.urls
        Task.detached(priority: .userInitiated) {
            for url in urls {
                do {
                    let res = try OripackQuickActions.extract(archiveURL: url, mode: .subfolder, postAction: .revealInFinder)
                    let msg = "已解压 \(res.entryCount) 项 → \(res.outputURL.lastPathComponent) (\(Self.formatSpeed(res.throughputMBps)))"
                    OripackQuickActions.postUserNotification(title: "折匣 · 解压完成", message: msg)
                    await MainActor.run {
                        self.updateRecentSummary("最近解压：\(res.outputURL.lastPathComponent)")
                    }
                } catch {
                    OripackQuickActions.postUserNotification(
                        title: "折匣 · 解压失败",
                        message: "\(url.lastPathComponent)：\(error.localizedDescription)"
                    )
                }
            }
        }
    }

    @objc private func statusBarVerifyArchive() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.prompt = "校验完整性"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task.detached(priority: .userInitiated) {
            do {
                let report = try OripackVerifier.verify(url: url)
                let summary: String
                if report.isValid {
                    summary = "校验通过：\(url.lastPathComponent)（\(report.checkedEntries) 项，\(Self.formatSpeed(report.throughputMBps))）"
                    OripackQuickActions.postUserNotification(title: "折匣 · 完整性校验通过", message: summary)
                } else {
                    summary = "校验失败：\(url.lastPathComponent)（\(report.failedEntries.count) 项异常）"
                    OripackQuickActions.postUserNotification(title: "折匣 · 完整性校验失败", message: summary)
                }
                await MainActor.run {
                    self.updateRecentSummary(summary)
                }
            } catch {
                OripackQuickActions.postUserNotification(
                    title: "折匣 · 校验失败",
                    message: "\(url.lastPathComponent)：\(error.localizedDescription)"
                )
            }
        }
    }

    // MARK: - Window & App Menu Bar

    func showMainWindow() {
        userOpenedWindow = true
        setupStatusItemIfNeeded()
        NSApp.setActivationPolicy(.regular)

        if let window = mainWindow {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let rootView = OripackRootView(vm: viewModel)
            .frame(minWidth: 820, minHeight: 540)
        let hostingController = NSHostingController(rootView: rootView)

        let window = NSWindow(contentViewController: hostingController)
        window.title = "折匣 Oripack"
        window.setContentSize(NSSize(width: 920, height: 600))
        window.minSize = NSSize(width: 820, height: 540)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.center()
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)

        self.mainWindow = window
        NSApp.activate(ignoringOtherApps: true)
    }

    private func setupMenuBar() {
        let mainMenu = NSMenu()

        // App Menu
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: "Oripack")
        appMenu.addItem(
            withTitle: "关于 折匣 Oripack (\(OripackVersion.display))",
            action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
            keyEquivalent: ""
        )
        appMenu.addItem(.separator())
        appMenu.addItem(
            withTitle: "隐藏 折匣 Oripack",
            action: #selector(NSApplication.hide(_:)),
            keyEquivalent: "h"
        )
        let hideOthers = appMenu.addItem(
            withTitle: "隐藏其他",
            action: #selector(NSApplication.hideOtherApplications(_:)),
            keyEquivalent: "h"
        )
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(
            withTitle: "全部显示",
            action: #selector(NSApplication.unhideAllApplications(_:)),
            keyEquivalent: ""
        )
        appMenu.addItem(.separator())
        appMenu.addItem(
            withTitle: "退出 折匣 Oripack",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        // File Menu
        let fileMenuItem = NSMenuItem()
        let fileMenu = NSMenu(title: "文件")
        let openItem = NSMenuItem(
            title: "在浏览器中打开压缩包…",
            action: #selector(menuOpenArchive),
            keyEquivalent: "o"
        )
        openItem.target = self
        fileMenu.addItem(openItem)

        let verifyItem = NSMenuItem(
            title: "校验压缩包完整性…",
            action: #selector(statusBarVerifyArchive),
            keyEquivalent: "t"
        )
        verifyItem.target = self
        fileMenu.addItem(verifyItem)

        let benchItem = NSMenuItem(
            title: "运行实时压测",
            action: #selector(menuRunBenchmark),
            keyEquivalent: "b"
        )
        benchItem.target = self
        fileMenu.addItem(benchItem)

        fileMenu.addItem(.separator())
        fileMenu.addItem(
            withTitle: "关闭窗口",
            action: #selector(NSWindow.performClose(_:)),
            keyEquivalent: "w"
        )
        fileMenuItem.submenu = fileMenu
        mainMenu.addItem(fileMenuItem)

        // Edit Menu
        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        // Window Menu
        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: "窗口")
        windowMenu.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "缩放", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windowMenu.addItem(.separator())
        let showMain = NSMenuItem(title: "折匣工作台", action: #selector(menuShowMainWindow), keyEquivalent: "1")
        showMain.target = self
        windowMenu.addItem(showMain)
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        NSApp.mainMenu = mainMenu
        NSApp.windowsMenu = windowMenu
    }

    @objc private func menuOpenArchive() {
        showMainWindow()
        viewModel.openArchiveViaPanel()
    }

    @objc private func menuRunBenchmark() {
        showMainWindow()
        viewModel.activeTab = .lab
        viewModel.runLiveBenchmark()
    }

    @objc private func menuShowMainWindow() {
        showMainWindow()
    }

    // MARK: - Open URLs / File Drops / Custom `oripack://` Scheme

    func application(_ application: NSApplication, open urls: [URL]) {
        guard !urls.isEmpty else { return }
        receivedExternalAction = true

        var customURLs: [URL] = []
        var fileURLs: [URL] = []
        for url in urls {
            if url.scheme?.lowercased() == "oripack" {
                customURLs.append(url)
            } else if url.isFileURL {
                fileURLs.append(url)
            }
        }

        for url in customURLs {
            handleCustomSchemeURL(url)
        }

        if !fileURLs.isEmpty {
            let vaults = fileURLs.filter { OripackVault.isEncryptedVault(url: $0) }
            let archives = fileURLs.filter { !OripackVault.isEncryptedVault(url: $0) && (OripackQuickActions.isSupportedArchive(url: $0) || OripackSplitter.isSplitVolume(url: $0)) }
            let regular = fileURLs.filter { !OripackVault.isEncryptedVault(url: $0) && !OripackQuickActions.isSupportedArchive(url: $0) && !OripackSplitter.isSplitVolume(url: $0) }

            if !vaults.isEmpty {
                showMainWindow()
                viewModel.openArchive(url: vaults[0])
            }
            if !archives.isEmpty {
                runHeadlessExtract(urls: archives, mode: .subfolder)
            }
            if !regular.isEmpty {
                runHeadlessCompress(urls: regular, format: .zip)
            }
        }
    }

    private func handleCustomSchemeURL(_ url: URL) {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return }
        let action = (url.host ?? "").lowercased()
        let queryItems = components.queryItems ?? []
        let paths = queryItems.filter { $0.name == "path" }.compactMap(\.value)
        let targetURLs = paths.map { URL(fileURLWithPath: $0) }

        switch action {
        case "extract":
            let modeStr = queryItems.first(where: { $0.name == "mode" })?.value ?? "subfolder"
            let mode = ExtractDestinationMode(rawValue: modeStr) ?? .subfolder
            guard !targetURLs.isEmpty else { return }
            runHeadlessExtract(urls: targetURLs, mode: mode)

        case "extract-to":
            guard !targetURLs.isEmpty else { return }
            promptAndExtractTo(urls: targetURLs)

        case "compress-to":
            guard !targetURLs.isEmpty else { return }
            promptAndCompressTo(urls: targetURLs)

        case "compress":
            guard !targetURLs.isEmpty else { return }
            if let presetStr = queryItems.first(where: { $0.name == "preset" })?.value,
               let preset = OripackPreset(rawValue: presetStr) {
                if preset.requiresPassword {
                    showMainWindow()
                    viewModel.activeTab = .fold
                    viewModel.operation = .fold
                    viewModel.applyPreset(preset)
                    viewModel.ingestDroppedURLs(targetURLs)
                } else {
                    runHeadlessCompressPreset(urls: targetURLs, preset: preset)
                }
            } else {
                let fmtStr = queryItems.first(where: { $0.name == "format" })?.value ?? "zip"
                let format = QuickCompressFormat(rawValue: fmtStr) ?? .zip
                runHeadlessCompress(urls: targetURLs, format: format)
            }

        case "verify":
            guard !targetURLs.isEmpty else { return }
            runHeadlessVerify(urls: targetURLs)

        case "encrypt":
            showMainWindow()
            viewModel.activeTab = .fold
            viewModel.operation = .fold
            viewModel.applyPreset(.privateVault)
            if !targetURLs.isEmpty {
                viewModel.ingestDroppedURLs(targetURLs)
            }

        case "inspect":
            showMainWindow()
            if let first = targetURLs.first {
                viewModel.openArchive(url: first)
            }

        case "workbench":
            showMainWindow()
            if !targetURLs.isEmpty {
                viewModel.activeTab = .fold
                viewModel.ingestDroppedURLs(targetURLs)
            }

        default:
            showMainWindow()
        }
    }

    // MARK: - NSServices Provider (Finder -> 服务)

    @objc func serviceExtract(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let urls = readFileURLs(from: pboard)
        guard !urls.isEmpty else { return }
        receivedExternalAction = true
        runHeadlessExtract(urls: urls, mode: .subfolder)
    }

    @objc func serviceCompressZip(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let urls = readFileURLs(from: pboard)
        guard !urls.isEmpty else { return }
        receivedExternalAction = true
        runHeadlessCompress(urls: urls, format: .zip)
    }

    @objc func serviceCompressOri(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let urls = readFileURLs(from: pboard)
        guard !urls.isEmpty else { return }
        receivedExternalAction = true
        runHeadlessCompress(urls: urls, format: .ori)
    }

    private func readFileURLs(from pboard: NSPasteboard) -> [URL] {
        let classes: [AnyClass] = [NSURL.self]
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        return (pboard.readObjects(forClasses: classes, options: options) as? [URL]) ?? []
    }

    // MARK: - Headless Execution Engine (Zero Window Flash)

    private func beginHeadlessTask() {
        activeHeadlessTasks += 1
        if !userOpenedWindow {
            NSApp.setActivationPolicy(.accessory)
        }
    }

    private func endHeadlessTask() {
        activeHeadlessTasks = max(0, activeHeadlessTasks - 1)
        if activeHeadlessTasks == 0 && !userOpenedWindow {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                guard let self else { return }
                if self.activeHeadlessTasks == 0 && !self.userOpenedWindow {
                    NSApp.terminate(nil)
                }
            }
        }
    }

    private func runHeadlessExtract(urls: [URL], mode: ExtractDestinationMode) {
        let vaults = urls.filter { OripackVault.isEncryptedVault(url: $0) }
        let plainArchives = urls.filter { !OripackVault.isEncryptedVault(url: $0) }
        if !vaults.isEmpty {
            showMainWindow()
            viewModel.openArchive(url: vaults[0])
        }
        guard !plainArchives.isEmpty else { return }

        beginHeadlessTask()
        Task.detached(priority: .userInitiated) {
            for url in plainArchives {
                do {
                    let res = try OripackQuickActions.extract(archiveURL: url, mode: mode)
                    let msg = "已解压 \(res.entryCount) 项 → \(res.outputURL.lastPathComponent) (\(Self.formatSpeed(res.throughputMBps)))"
                    OripackQuickActions.postUserNotification(title: "折匣 · 解压完成", message: msg)
                } catch {
                    OripackQuickActions.postUserNotification(
                        title: "折匣 · 解压失败",
                        message: "\(url.lastPathComponent)：\(error.localizedDescription)"
                    )
                }
            }
            await MainActor.run {
                self.endHeadlessTask()
            }
        }
    }

    private func runHeadlessCompress(urls: [URL], format: QuickCompressFormat) {
        beginHeadlessTask()
        Task.detached(priority: .userInitiated) {
            do {
                let res = try OripackQuickActions.compress(urls: urls, format: format)
                let msg = "已生成 \(res.outputURL.lastPathComponent) · 节省 \(String(format: "%.1f%%", res.savedPercent)) (\(Self.formatSpeed(res.throughputMBps)))"
                OripackQuickActions.postUserNotification(title: "折匣 · 压缩完成", message: msg)
            } catch {
                OripackQuickActions.postUserNotification(
                    title: "折匣 · 压缩失败",
                    message: error.localizedDescription
                )
            }
            await MainActor.run {
                self.endHeadlessTask()
            }
        }
    }

    private func runHeadlessCompressPreset(urls: [URL], preset: OripackPreset) {
        beginHeadlessTask()
        Task.detached(priority: .userInitiated) {
            do {
                let res = try OripackQuickActions.compress(urls: urls, preset: preset)
                let msg = "已生成 \(res.outputURL.lastPathComponent) · 节省 \(String(format: "%.1f%%", res.savedPercent)) (\(Self.formatSpeed(res.throughputMBps)))"
                OripackQuickActions.postUserNotification(title: "折匣 · \(preset.displayName) 完成", message: msg)
            } catch {
                OripackQuickActions.postUserNotification(
                    title: "折匣 · 压缩失败",
                    message: error.localizedDescription
                )
            }
            await MainActor.run {
                self.endHeadlessTask()
            }
        }
    }

    private func runHeadlessVerify(urls: [URL]) {
        let vaults = urls.filter { OripackVault.isEncryptedVault(url: $0) }
        let plainArchives = urls.filter { !OripackVault.isEncryptedVault(url: $0) }
        if !vaults.isEmpty {
            showMainWindow()
            viewModel.openArchive(url: vaults[0])
        }
        guard !plainArchives.isEmpty else { return }

        beginHeadlessTask()
        Task.detached(priority: .userInitiated) {
            for url in plainArchives {
                do {
                    let report = try OripackVerifier.verify(url: url)
                    if report.isValid {
                        let msg = "\(url.lastPathComponent) 校验通过（\(report.checkedEntries) 项，\(Self.formatSpeed(report.throughputMBps))）"
                        OripackQuickActions.postUserNotification(title: "折匣 · 完整性校验通过", message: msg)
                    } else {
                        let msg = "\(url.lastPathComponent) 存在 \(report.failedEntries.count) 个损坏条目"
                        OripackQuickActions.postUserNotification(title: "折匣 · 完整性校验失败", message: msg)
                    }
                } catch {
                    OripackQuickActions.postUserNotification(
                        title: "折匣 · 校验失败",
                        message: "\(url.lastPathComponent)：\(error.localizedDescription)"
                    )
                }
            }
            await MainActor.run {
                self.endHeadlessTask()
            }
        }
    }

    private func promptAndExtractTo(urls: [URL]) {
        let vaults = urls.filter { OripackVault.isEncryptedVault(url: $0) }
        let plainArchives = urls.filter { !OripackVault.isEncryptedVault(url: $0) }
        if !vaults.isEmpty {
            showMainWindow()
            viewModel.openArchive(url: vaults[0])
        }
        guard !plainArchives.isEmpty else { return }

        beginHeadlessTask()
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "解压到此处"
        guard panel.runModal() == .OK, let destParent = panel.url else {
            endHeadlessTask()
            return
        }

        Task.detached(priority: .userInitiated) {
            for url in plainArchives {
                do {
                    let baseName = OripackQuickActions.stripArchiveExtension(filename: url.lastPathComponent)
                    let destDir = OripackQuickActions.uniqueOutputURL(in: destParent, baseName: baseName, extension: nil)
                    try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)

                    let start = DispatchTime.now().uptimeNanoseconds
                    var count = 0
                    var bytes: Int64 = 0

                    if let extOutcome = try OripackExtendedEngine.extractExtended(
                        archiveURL: url,
                        to: destDir,
                        cleanMacMetadata: true
                    ) {
                        count = extOutcome.entryCount
                        bytes = extOutcome.extractedBytes
                    } else {
                        let workingData: Data
                        let effectiveName: String
                        if OripackSplitter.isSplitVolume(url: url) {
                            let joined = try OripackSplitter.joinToData(volumeURL: url)
                            workingData = joined.data
                            effectiveName = joined.baseFilename
                        } else {
                            workingData = try Data(contentsOf: url, options: .mappedIfSafe)
                            effectiveName = url.lastPathComponent
                        }
                        let lower = effectiveName.lowercased()
                        if lower.hasSuffix(".zip") {
                            let entries = try ZipArchive.extractAll(from: workingData, to: destDir, encoding: .auto, cleanMacMetadata: true)
                            count = entries.count
                            bytes = entries.reduce(0) { $0 + Int64($1.uncompressedSize) }
                        } else if lower.hasSuffix(".ori") {
                            let entries = try OriArchive.extractAll(from: workingData, to: destDir, cleanMacMetadata: true)
                            count = entries.count
                            bytes = entries.reduce(0) { $0 + Int64($1.uncompressedSize) }
                        } else if lower.hasSuffix(".tar.gz") || lower.hasSuffix(".tgz") {
                            let entries = try TarArchive.extractAll(from: workingData, to: destDir, compression: .gzip, cleanMacMetadata: true)
                            count = entries.count
                            bytes = entries.reduce(0) { $0 + Int64($1.size) }
                        } else if lower.hasSuffix(".tar.lz4") {
                            let entries = try TarArchive.extractAll(from: workingData, to: destDir, compression: .lz4, cleanMacMetadata: true)
                            count = entries.count
                            bytes = entries.reduce(0) { $0 + Int64($1.size) }
                        } else if lower.hasSuffix(".tar.oriz") {
                            let entries = try TarArchive.extractAll(from: workingData, to: destDir, compression: .oriz, cleanMacMetadata: true)
                            count = entries.count
                            bytes = entries.reduce(0) { $0 + Int64($1.size) }
                        } else if lower.hasSuffix(".tar.oribwt") {
                            let entries = try TarArchive.extractAll(from: workingData, to: destDir, compression: .oribwt, cleanMacMetadata: true)
                            count = entries.count
                            bytes = entries.reduce(0) { $0 + Int64($1.size) }
                        } else if lower.hasSuffix(".tar") {
                            let entries = try TarArchive.extractAll(from: workingData, to: destDir, compression: .none, cleanMacMetadata: true)
                            count = entries.count
                            bytes = entries.reduce(0) { $0 + Int64($1.size) }
                        } else {
                            throw ArchiveError.invalidFormat("Unsupported archive format: \(effectiveName)")
                        }
                    }

                    let elapsed = max(0.0001, Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000_000.0)
                    let mbps = (Double(max(1, bytes)) / (1024.0 * 1024.0)) / elapsed
                    let msg = "已解压 \(count) 项 → \(destDir.lastPathComponent) (\(Self.formatSpeed(mbps)))"
                    OripackQuickActions.postUserNotification(title: "折匣 · 解压完成", message: msg)
                    await MainActor.run {
                        self.updateRecentSummary("最近解压：\(destDir.lastPathComponent)")
                    }
                } catch {
                    OripackQuickActions.postUserNotification(
                        title: "折匣 · 解压失败",
                        message: "\(url.lastPathComponent)：\(error.localizedDescription)"
                    )
                }
            }
            await MainActor.run {
                self.endHeadlessTask()
            }
        }
    }

    private func promptAndCompressTo(urls: [URL]) {
        beginHeadlessTask()
        NSApp.activate(ignoringOtherApps: true)
        let defaultBase: String
        if urls.count == 1 {
            var isDir: ObjCBool = false
            FileManager.default.fileExists(atPath: urls[0].path, isDirectory: &isDir)
            defaultBase = isDir.boolValue ? urls[0].lastPathComponent : urls[0].deletingPathExtension().lastPathComponent
        } else {
            defaultBase = urls[0].deletingLastPathComponent().lastPathComponent
        }

        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(defaultBase.isEmpty ? "折匣归档" : defaultBase).zip"
        panel.prompt = "压缩保存"
        guard panel.runModal() == .OK, let destURL = panel.url else {
            endHeadlessTask()
            return
        }

        Task.detached(priority: .userInitiated) {
            do {
                let start = DispatchTime.now().uptimeNanoseconds
                let formatKind = Self.inferFormatKind(from: destURL.lastPathComponent)
                let metrics = try OripackExtendedEngine.compress(
                    urls: urls,
                    format: formatKind,
                    to: destURL,
                    level: .balanced,
                    oriCodec: .oriz,
                    cleanMacMetadata: true,
                    exclusionFilter: .default
                )
                let elapsed = max(0.0001, Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000_000.0)
                let mbps = (Double(max(1, metrics.inputBytes)) / (1024.0 * 1024.0)) / elapsed
                let saved = metrics.inputBytes > 0 ? max(0, (1.0 - Double(metrics.outputBytes) / Double(metrics.inputBytes)) * 100.0) : 0
                let msg = "已生成 \(destURL.lastPathComponent) · 节省 \(String(format: "%.1f%%", saved)) (\(Self.formatSpeed(mbps)))"
                OripackQuickActions.postUserNotification(title: "折匣 · 压缩完成", message: msg)
                await MainActor.run {
                    self.updateRecentSummary("最近压缩：\(destURL.lastPathComponent)")
                }
            } catch {
                OripackQuickActions.postUserNotification(title: "折匣 · 压缩失败", message: error.localizedDescription)
            }
            await MainActor.run {
                self.endHeadlessTask()
            }
        }
    }

    nonisolated private static func inferFormatKind(from filename: String) -> OripackFormatKind {
        let lower = filename.lowercased()
        if lower.hasSuffix(".ori") { return .ori }
        if lower.hasSuffix(".7z") { return .sevenZip }
        if lower.hasSuffix(".tar.zst") || lower.hasSuffix(".tzst") || lower.hasSuffix(".zst") { return .zstd }
        if lower.hasSuffix(".tar.gz") || lower.hasSuffix(".tgz") || lower.hasSuffix(".gz") { return .gzip }
        if lower.hasSuffix(".tar.bz2") || lower.hasSuffix(".tbz2") || lower.hasSuffix(".bz2") { return .bzip2 }
        if lower.hasSuffix(".tar.xz") || lower.hasSuffix(".txz") || lower.hasSuffix(".xz") { return .xz }
        if lower.hasSuffix(".tar.lz") || lower.hasSuffix(".tlz") || lower.hasSuffix(".lz") { return .lzip }
        if lower.hasSuffix(".tar.lz4") || lower.hasSuffix(".lz4") { return .lz4 }
        if lower.hasSuffix(".tar.br") || lower.hasSuffix(".br") { return .brotli }
        if lower.hasSuffix(".tar.lrz") || lower.hasSuffix(".lrz") { return .lrzip }
        if lower.hasSuffix(".tar.sz") || lower.hasSuffix(".sz") || lower.hasSuffix(".snappy") { return .snappy }
        if lower.hasSuffix(".tar") { return .tar }
        if lower.hasSuffix(".aar") { return .aar }
        if lower.hasSuffix(".wim") { return .wim }
        if lower.hasSuffix(".dmg") { return .dmg }
        if lower.hasSuffix(".iso") { return .iso }
        return .zip
    }

    nonisolated private static func formatSpeed(_ mbps: Double) -> String {
        if mbps >= 1024 {
            return String(format: "%.2f GB/s", mbps / 1024.0)
        }
        return String(format: "%.1f MB/s", mbps)
    }
}

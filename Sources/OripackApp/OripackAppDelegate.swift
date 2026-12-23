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

        // Delay window creation briefly so headless `application(_:open:)` launches never flash a window.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self else { return }
            if !self.receivedExternalAction {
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
        return activeHeadlessTasks == 0
    }

    // MARK: - Window & Menu Bar

    func showMainWindow() {
        userOpenedWindow = true
        NSApp.setActivationPolicy(.regular)

        if let window = mainWindow {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let rootView = OripackRootView(vm: viewModel)
            .frame(minWidth: 1040, minHeight: 680)
        let hostingController = NSHostingController(rootView: rootView)

        let window = NSWindow(contentViewController: hostingController)
        window.title = "折匣 Oripack"
        window.setContentSize(NSSize(width: 1080, height: 720))
        window.minSize = NSSize(width: 1040, height: 680)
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
            if fileURLs.allSatisfy({ OripackQuickActions.isSupportedArchive(url: $0) }) {
                runHeadlessExtract(urls: fileURLs, mode: .smart)
            } else {
                runHeadlessCompress(urls: fileURLs, format: .zip)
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
            let modeStr = queryItems.first(where: { $0.name == "mode" })?.value ?? "smart"
            let mode = ExtractDestinationMode(rawValue: modeStr) ?? .smart
            guard !targetURLs.isEmpty else { return }
            runHeadlessExtract(urls: targetURLs, mode: mode)

        case "compress":
            let fmtStr = queryItems.first(where: { $0.name == "format" })?.value ?? "zip"
            let format = QuickCompressFormat(rawValue: fmtStr) ?? .zip
            guard !targetURLs.isEmpty else { return }
            runHeadlessCompress(urls: targetURLs, format: format)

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
        runHeadlessExtract(urls: urls, mode: .smart)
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
        beginHeadlessTask()
        Task.detached(priority: .userInitiated) {
            for url in urls {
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

    nonisolated private static func formatSpeed(_ mbps: Double) -> String {
        if mbps >= 1024 {
            return String(format: "%.2f GB/s", mbps / 1024.0)
        }
        return String(format: "%.1f MB/s", mbps)
    }
}

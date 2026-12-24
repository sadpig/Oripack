import Cocoa
import FinderSync

@objc(OripackFinderSync)
final class FinderSync: FIFinderSync {
    private let supportedArchiveExtensions = [
        ".tar.gz", ".tar.lz4", ".tar.oriz", ".tar.oribwt", ".tar.zst", ".tar.bz2", ".tar.xz",
        ".tar.lz", ".tar.br", ".tar.lrz", ".tar.sz", ".tar.snappy",
        ".tgz", ".tzst", ".tbz2", ".tbz", ".txz", ".tlz",
        ".oriv", ".ori", ".zip", ".7z", ".tar", ".aar", ".wim", ".dmg", ".iso",
        ".zst", ".zstd", ".gz", ".bz2", ".xz", ".lz", ".lz4", ".br", ".lrz", ".sz", ".snappy",
        ".oriz", ".oribwt"
    ]

    private let inspectableArchiveExtensions = [
        ".tar.gz", ".tar.lz4", ".tar.oriz", ".tar.oribwt", ".tar.zst", ".tar.bz2", ".tar.xz",
        ".tar.lz", ".tar.br", ".tar.lrz", ".tar.sz", ".tar.snappy",
        ".tgz", ".tzst", ".tbz2", ".tbz", ".txz", ".tlz",
        ".oriv", ".zip", ".ori", ".7z", ".tar", ".aar", ".wim", ".iso"
    ]

    override init() {
        super.init()
        FIFinderSyncController.default().directoryURLs = [
            URL(fileURLWithPath: "/"),
            URL(fileURLWithPath: "/Volumes")
        ]
    }

    // MARK: - Finder Top-Right Toolbar Button

    override var toolbarItemName: String {
        "折匣 Oripack"
    }

    override var toolbarItemToolTip: String {
        "折匣 Oripack：压缩、解压、加密与校验"
    }

    override var toolbarItemImage: NSImage {
        let bundle = Bundle(for: FinderSync.self)
        if let img = bundle.image(forResource: NSImage.Name("oripack-menubar-template")) {
            img.isTemplate = true
            img.size = NSSize(width: 18, height: 18)
            return img
        }
        let fallback = NSImage(systemSymbolName: "archivebox.fill", accessibilityDescription: "折匣 Oripack") ?? NSImage()
        fallback.isTemplate = true
        return fallback
    }

    // MARK: - Contextual Menu & Toolbar Dropdown Menu

    override func menu(for menuKind: FIMenuKind) -> NSMenu {
        switch menuKind {
        case .toolbarItemMenu:
            return buildToolbarMenu()
        case .contextualMenuForItems:
            return buildContextualMenu()
        default:
            return NSMenu(title: "折匣 Oripack")
        }
    }

    private func buildToolbarMenu() -> NSMenu {
        let menu = NSMenu(title: "折匣 Oripack")
        let urls = currentTargetURLs()
        let allArchives = !urls.isEmpty && urls.allSatisfy { isSupportedArchive($0) }

        if allArchives {
            menu.addItem(makeMenuItem(
                title: "解压到同名文件夹",
                action: #selector(actionExtractSubfolder(_:)),
                symbolName: "folder.badge.plus"
            ))
            menu.addItem(makeMenuItem(
                title: "直接解压到当前目录",
                action: #selector(actionExtractHere(_:)),
                symbolName: "tray.and.arrow.down"
            ))
            menu.addItem(makeMenuItem(
                title: "解压到…",
                action: #selector(actionExtractTo(_:)),
                symbolName: "arrow.up.bin"
            ))
            menu.addItem(makeMenuItem(
                title: "校验完整性",
                action: #selector(actionVerify(_:)),
                symbolName: "checkmark.shield"
            ))
            if urls.count == 1, let first = urls.first, isInspectableArchive(first) {
                menu.addItem(makeMenuItem(
                    title: "免解压预览",
                    action: #selector(actionInspect(_:)),
                    symbolName: "eye"
                ))
            }
            menu.addItem(.separator())
            menu.addItem(makeMenuItem(
                title: "打开折匣工作台",
                action: #selector(actionOpenWorkbench(_:)),
                symbolName: "macwindow"
            ))
        } else {
            menu.addItem(makeMenuItem(
                title: "压缩为 .zip 至当前位置",
                action: #selector(actionCompressZip(_:)),
                symbolName: "archivebox"
            ))
            menu.addItem(makeMenuItem(
                title: "极速压缩为 .ori 至当前位置",
                action: #selector(actionCompressOri(_:)),
                symbolName: "bolt.fill"
            ))
            menu.addItem(makeMenuItem(
                title: "压缩至…",
                action: #selector(actionCompressTo(_:)),
                symbolName: "folder"
            ))
            menu.addItem(makeMenuItem(
                title: "在这里加密 (.oriv)…",
                action: #selector(actionPresetPrivateVault(_:)),
                symbolName: "lock.shield"
            ))
            menu.addItem(.separator())
            menu.addItem(makeMenuItem(
                title: "源码清理包 (过滤 .git / node_modules)",
                action: #selector(actionPresetDevSourceClean(_:)),
                symbolName: "chevron.left.forwardslash.chevron.right"
            ))
            menu.addItem(makeMenuItem(
                title: "极致压缩为 .ori (Max)",
                action: #selector(actionPresetMaxOri(_:)),
                symbolName: "arrow.down.right.and.arrow.up.left"
            ))
            menu.addItem(.separator())
            menu.addItem(makeMenuItem(
                title: "打开折匣工作台",
                action: #selector(actionOpenWorkbench(_:)),
                symbolName: "macwindow"
            ))
        }

        return menu
    }

    private func buildContextualMenu() -> NSMenu {
        let menu = NSMenu(title: "折匣 Oripack")
        let urls = currentTargetURLs()
        guard !urls.isEmpty else {
            return menu
        }

        let allArchives = urls.allSatisfy { isSupportedArchive($0) }

        if allArchives {
            menu.addItem(makeMenuItem(
                title: "折匣：解压到同名文件夹",
                action: #selector(actionExtractSubfolder(_:)),
                symbolName: "folder.badge.plus"
            ))
            menu.addItem(makeMenuItem(
                title: "折匣：解压到…",
                action: #selector(actionExtractTo(_:)),
                symbolName: "arrow.up.bin"
            ))
            menu.addItem(makeMenuItem(
                title: "折匣：直接解压到当前目录",
                action: #selector(actionExtractHere(_:)),
                symbolName: "tray.and.arrow.down"
            ))
            menu.addItem(makeMenuItem(
                title: "折匣：校验完整性",
                action: #selector(actionVerify(_:)),
                symbolName: "checkmark.shield"
            ))
            if urls.count == 1, let first = urls.first, isInspectableArchive(first) {
                menu.addItem(makeMenuItem(
                    title: "折匣：免解压预览",
                    action: #selector(actionInspect(_:)),
                    symbolName: "eye"
                ))
            }
        } else {
            menu.addItem(makeMenuItem(
                title: "折匣：压缩为 .zip",
                action: #selector(actionCompressZip(_:)),
                symbolName: "archivebox"
            ))
            menu.addItem(makeMenuItem(
                title: "折匣：极速压缩为 .ori",
                action: #selector(actionCompressOri(_:)),
                symbolName: "bolt.fill"
            ))
            menu.addItem(makeMenuItem(
                title: "折匣：压缩至…",
                action: #selector(actionCompressTo(_:)),
                symbolName: "folder"
            ))

            let moreItem = makeMenuItem(
                title: "折匣：加密与更多预设",
                action: nil,
                symbolName: "ellipsis.circle"
            )
            let submenu = NSMenu(title: "折匣：加密与更多预设")
            submenu.addItem(makeMenuItem(
                title: "AES-256 加密私密包 (.oriv)…",
                action: #selector(actionPresetPrivateVault(_:)),
                symbolName: "lock.shield"
            ))
            submenu.addItem(makeMenuItem(
                title: "极致压缩为 .ori (Max)",
                action: #selector(actionPresetMaxOri(_:)),
                symbolName: "arrow.down.right.and.arrow.up.left"
            ))
            submenu.addItem(makeMenuItem(
                title: "源码清理包 (过滤 .git / node_modules)",
                action: #selector(actionPresetDevSourceClean(_:)),
                symbolName: "chevron.left.forwardslash.chevron.right"
            ))
            submenu.addItem(.separator())
            submenu.addItem(makeMenuItem(
                title: "极限速度压缩为 .ori (LZ4)",
                action: #selector(actionCompressOriFast(_:)),
                symbolName: "hare"
            ))
            submenu.addItem(makeMenuItem(
                title: "压缩为 .tar.gz",
                action: #selector(actionCompressTarGz(_:)),
                symbolName: "doc.zipper"
            ))
            submenu.addItem(makeMenuItem(
                title: "压缩为 .tar.lz4",
                action: #selector(actionCompressTarLz4(_:)),
                symbolName: "doc.zipper"
            ))
            submenu.addItem(.separator())
            submenu.addItem(makeMenuItem(
                title: "在折匣工作台中打开…",
                action: #selector(actionOpenWorkbench(_:)),
                symbolName: "macwindow"
            ))
            moreItem.submenu = submenu
            menu.addItem(moreItem)
        }

        return menu
    }

    // MARK: - Actions

    @objc private func actionExtractSubfolder(_ sender: Any?) {
        dispatch(action: "extract", params: [("mode", "subfolder")], activate: false)
    }

    @objc private func actionExtractHere(_ sender: Any?) {
        dispatch(action: "extract", params: [("mode", "here")], activate: false)
    }

    @objc private func actionExtractTo(_ sender: Any?) {
        dispatch(action: "extract-to", params: [], activate: true)
    }

    @objc private func actionVerify(_ sender: Any?) {
        dispatch(action: "verify", params: [], activate: false)
    }

    @objc private func actionInspect(_ sender: Any?) {
        dispatch(action: "inspect", params: [], activate: true)
    }

    @objc private func actionCompressZip(_ sender: Any?) {
        dispatch(action: "compress", params: [("format", "zip")], activate: false)
    }

    @objc private func actionCompressOri(_ sender: Any?) {
        dispatch(action: "compress", params: [("format", "ori")], activate: false)
    }

    @objc private func actionCompressTo(_ sender: Any?) {
        dispatch(action: "compress-to", params: [], activate: true)
    }

    @objc private func actionCompressOriFast(_ sender: Any?) {
        dispatch(action: "compress", params: [("format", "ori-fast")], activate: false)
    }

    @objc private func actionCompressTarGz(_ sender: Any?) {
        dispatch(action: "compress", params: [("format", "tar.gz")], activate: false)
    }

    @objc private func actionCompressTarLz4(_ sender: Any?) {
        dispatch(action: "compress", params: [("format", "tar.lz4")], activate: false)
    }

    @objc private func actionPresetMaxOri(_ sender: Any?) {
        dispatch(action: "compress", params: [("preset", "maxOri")], activate: false)
    }

    @objc private func actionPresetDevSourceClean(_ sender: Any?) {
        dispatch(action: "compress", params: [("preset", "devSourceClean")], activate: false)
    }

    @objc private func actionPresetPrivateVault(_ sender: Any?) {
        dispatch(action: "encrypt", params: [], activate: true)
    }

    @objc private func actionOpenWorkbench(_ sender: Any?) {
        dispatch(action: "workbench", params: [], activate: true)
    }

    // MARK: - Helpers

    private func currentTargetURLs() -> [URL] {
        let controller = FIFinderSyncController.default()
        if let selected = controller.selectedItemURLs(), !selected.isEmpty {
            return selected
        }
        if let targeted = controller.targetedURL() {
            return [targeted]
        }
        return []
    }

    private func isSplitVolume(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        guard let dotIdx = name.lastIndex(of: ".") else { return false }
        let stem = name[..<dotIdx]
        let ext = name[name.index(after: dotIdx)...]
        guard !stem.isEmpty, ext.count >= 3 else { return false }
        guard ext.allSatisfy({ $0.isASCII && $0.isNumber }) else { return false }
        return (Int(ext) ?? 0) >= 1
    }

    private func isSupportedArchive(_ url: URL) -> Bool {
        let lower = url.lastPathComponent.lowercased()
        if supportedArchiveExtensions.contains(where: { lower.hasSuffix($0) }) {
            return true
        }
        if isSplitVolume(url) {
            let baseLower = url.deletingPathExtension().lastPathComponent.lowercased()
            return supportedArchiveExtensions.contains { baseLower.hasSuffix($0) }
        }
        return false
    }

    private func isInspectableArchive(_ url: URL) -> Bool {
        let lower = url.lastPathComponent.lowercased()
        if inspectableArchiveExtensions.contains(where: { lower.hasSuffix($0) }) {
            return true
        }
        if isSplitVolume(url) {
            let baseLower = url.deletingPathExtension().lastPathComponent.lowercased()
            return inspectableArchiveExtensions.contains { baseLower.hasSuffix($0) }
        }
        return false
    }

    private func makeMenuItem(title: String, action: Selector?, symbolName: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        if let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: title) {
            img.isTemplate = true
            item.image = img
        }
        return item
    }

    private func dispatch(action: String, params: [(String, String)], activate: Bool) {
        let urls = currentTargetURLs()

        var components = URLComponents()
        components.scheme = "oripack"
        components.host = action

        var queryItems = params.map { URLQueryItem(name: $0.0, value: $0.1) }
        for url in urls {
            queryItems.append(URLQueryItem(name: "path", value: url.path))
        }
        components.queryItems = queryItems

        guard let customURL = components.url else { return }

        let config = NSWorkspace.OpenConfiguration()
        config.activates = activate
        config.hides = !activate
        NSWorkspace.shared.open(customURL, configuration: config) { _, error in
            if let error {
                NSLog("OripackFinderSync failed to dispatch \(action): \(error.localizedDescription)")
            }
        }
    }
}

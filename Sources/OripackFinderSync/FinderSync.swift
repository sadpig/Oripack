import Cocoa
import FinderSync

@objc(OripackFinderSync)
final class FinderSync: FIFinderSync {
    private let supportedArchiveExtensions = [
        ".tar.gz", ".tar.lz4", ".tar.oriz", ".tar.oribwt", ".tgz",
        ".ori", ".zip", ".tar", ".gz", ".lz4", ".oriz", ".oribwt"
    ]

    private let inspectableArchiveExtensions = [
        ".tar.gz", ".tar.lz4", ".tar.oriz", ".tar.oribwt", ".tgz",
        ".zip", ".ori", ".tar"
    ]

    override init() {
        super.init()
        FIFinderSyncController.default().directoryURLs = [
            URL(fileURLWithPath: "/"),
            URL(fileURLWithPath: "/Volumes")
        ]
    }

    override func menu(for menuKind: FIMenuKind) -> NSMenu {
        let menu = NSMenu(title: "折匣 Oripack")
        guard menuKind == .contextualMenuForItems else {
            return menu
        }

        let urls = currentTargetURLs()
        guard !urls.isEmpty else {
            return menu
        }

        let allArchives = urls.allSatisfy { isSupportedArchive($0) }

        if allArchives {
            menu.addItem(makeMenuItem(
                title: "折匣：直接解压到当前目录",
                action: #selector(actionExtractSmart(_:)),
                symbolName: "arrow.up.bin"
            ))
            menu.addItem(makeMenuItem(
                title: "折匣：解压到独立文件夹",
                action: #selector(actionExtractSubfolder(_:)),
                symbolName: "folder.badge.plus"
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

            let moreItem = makeMenuItem(
                title: "折匣：更多选项",
                action: nil,
                symbolName: "ellipsis.circle"
            )
            let submenu = NSMenu(title: "折匣：更多选项")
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

    @objc private func actionExtractSmart(_ sender: Any?) {
        dispatch(action: "extract", params: [("mode", "smart")], activate: false)
    }

    @objc private func actionExtractSubfolder(_ sender: Any?) {
        dispatch(action: "extract", params: [("mode", "subfolder")], activate: false)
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

    @objc private func actionCompressOriFast(_ sender: Any?) {
        dispatch(action: "compress", params: [("format", "ori-fast")], activate: false)
    }

    @objc private func actionCompressTarGz(_ sender: Any?) {
        dispatch(action: "compress", params: [("format", "tar.gz")], activate: false)
    }

    @objc private func actionCompressTarLz4(_ sender: Any?) {
        dispatch(action: "compress", params: [("format", "tar.lz4")], activate: false)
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

    private func isSupportedArchive(_ url: URL) -> Bool {
        let lower = url.lastPathComponent.lowercased()
        return supportedArchiveExtensions.contains { lower.hasSuffix($0) }
    }

    private func isInspectableArchive(_ url: URL) -> Bool {
        let lower = url.lastPathComponent.lowercased()
        return inspectableArchiveExtensions.contains { lower.hasSuffix($0) }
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
        guard !urls.isEmpty else { return }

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
        NSWorkspace.shared.open(customURL, configuration: config, completionHandler: nil)
    }
}

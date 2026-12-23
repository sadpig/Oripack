import Foundation
import OripackSwift
import OripackArchive

@main
struct OripackCLI {
    static func main() {
        OripackEngine.warmupThreadPool()

        let args = Array(CommandLine.arguments.dropFirst())
        guard let subcommand = args.first else {
            printUsage()
            exit(1)
        }

        switch subcommand {
        case "version", "--version", "-v":
            printVersion()
            return
        case "help", "--help", "-h":
            printUsage()
            return
        case "extract":
            runExtract(args: Array(args.dropFirst()))
        case "compress":
            runCompress(args: Array(args.dropFirst()))
        case "auto":
            runAuto(args: Array(args.dropFirst()))
        default:
            // Support direct file paths: decide auto extract vs compress
            runAuto(args: args)
        }
    }

    private static func runExtract(args: [String]) {
        var mode: ExtractDestinationMode = .smart
        var notify = false
        var paths: [String] = []

        var i = 0
        while i < args.count {
            let arg = args[i]
            if arg == "--mode", i + 1 < args.count {
                mode = ExtractDestinationMode(rawValue: args[i + 1]) ?? .smart
                i += 2
            } else if arg == "--notify" {
                notify = true
                i += 1
            } else {
                paths.append(arg)
                i += 1
            }
        }

        let urls = paths.map { URL(fileURLWithPath: $0) }
        guard !urls.isEmpty else {
            fail("未指定要解压的压缩包路径。", notify: notify)
        }

        for url in urls {
            do {
                let res = try OripackQuickActions.extract(archiveURL: url, mode: mode)
                let summary = "已解压 \(res.entryCount) 项 → \(res.outputURL.lastPathComponent) (\(formatSpeed(res.throughputMBps)))"
                print(summary)
                if notify {
                    OripackQuickActions.postUserNotification(title: "折匣 · 解压完成", message: summary)
                }
            } catch {
                fail("解压 \(url.lastPathComponent) 失败：\(error.localizedDescription)", notify: notify)
            }
        }
        if notify { Thread.sleep(forTimeInterval: 0.25) }
    }

    private static func runCompress(args: [String]) {
        var format: QuickCompressFormat = .zip
        var level: OriLevel = .balanced
        var notify = false
        var paths: [String] = []

        var i = 0
        while i < args.count {
            let arg = args[i]
            if arg == "--format", i + 1 < args.count {
                format = QuickCompressFormat(rawValue: args[i + 1]) ?? .zip
                i += 2
            } else if arg == "--level", i + 1 < args.count {
                switch args[i + 1].lowercased() {
                case "fast": level = .fast
                case "max": level = .max
                default: level = .balanced
                }
                i += 2
            } else if arg == "--notify" {
                notify = true
                i += 1
            } else {
                paths.append(arg)
                i += 1
            }
        }

        let urls = paths.map { URL(fileURLWithPath: $0) }
        guard !urls.isEmpty else {
            fail("未指定要压缩的文件或文件夹路径。", notify: notify)
        }

        do {
            let res = try OripackQuickActions.compress(urls: urls, format: format, level: level)
            let summary = "已压缩为 \(res.outputURL.lastPathComponent) · 节省 \(String(format: "%.1f%%", res.savedPercent)) (\(formatSpeed(res.throughputMBps)))"
            print(summary)
            if notify {
                OripackQuickActions.postUserNotification(title: "折匣 · 压缩完成", message: summary)
                Thread.sleep(forTimeInterval: 0.25)
            }
        } catch {
            fail("压缩失败：\(error.localizedDescription)", notify: notify)
        }
    }

    private static func runAuto(args: [String]) {
        var format: QuickCompressFormat = .zip
        var notify = false
        var paths: [String] = []

        var i = 0
        while i < args.count {
            let arg = args[i]
            if arg == "--format", i + 1 < args.count {
                format = QuickCompressFormat(rawValue: args[i + 1]) ?? .zip
                i += 2
            } else if arg == "--notify" {
                notify = true
                i += 1
            } else {
                paths.append(arg)
                i += 1
            }
        }

        let urls = paths.map { URL(fileURLWithPath: $0) }
        guard !urls.isEmpty else {
            fail("未指定文件路径。", notify: notify)
        }

        if urls.allSatisfy({ OripackQuickActions.isSupportedArchive(url: $0) }) {
            var forwardArgs: [String] = []
            if notify { forwardArgs.append("--notify") }
            forwardArgs.append(contentsOf: paths)
            runExtract(args: forwardArgs)
        } else {
            var forwardArgs = ["--format", format.rawValue]
            if notify { forwardArgs.append("--notify") }
            forwardArgs.append(contentsOf: paths)
            runCompress(args: forwardArgs)
        }
    }

    private static func printVersion() {
        let infoURL = Bundle.main.bundleURL
            .deletingLastPathComponent()
            .appendingPathComponent("Info.plist")
        if let dict = NSDictionary(contentsOf: infoURL),
           let short = dict["CFBundleShortVersionString"] as? String,
           let build = dict["CFBundleVersion"] as? String {
            print("OripackCLI \(short) (build \(build))")
        } else {
            print("OripackCLI 1.1.0")
        }
    }

    private static func printUsage() {
        print("""
        折匣 Oripack Headless CLI
        用法:
          OripackCLI extract [--mode smart|subfolder|here] [--notify] <archive...>
          OripackCLI compress [--format zip|ori|ori-fast|tar.gz|tar.lz4] [--level fast|balanced|max] [--notify] <path...>
          OripackCLI auto [--format zip|ori] [--notify] <path...>
          OripackCLI version
        """)
    }

    private static func formatSpeed(_ mbps: Double) -> String {
        if mbps >= 1024 {
            return String(format: "%.2f GB/s", mbps / 1024.0)
        }
        return String(format: "%.1f MB/s", mbps)
    }

    private static func fail(_ message: String, notify: Bool) -> Never {
        fputs("Error: \(message)\n", stderr)
        if notify {
            OripackQuickActions.postUserNotification(title: "折匣 · 操作失败", message: message)
            Thread.sleep(forTimeInterval: 0.25)
        }
        exit(1)
    }
}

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
        case "test", "verify":
            runTest(args: Array(args.dropFirst()))
        case "analyze", "info":
            runAnalyze(args: Array(args.dropFirst()))
        case "split":
            runSplit(args: Array(args.dropFirst()))
        case "join":
            runJoin(args: Array(args.dropFirst()))
        case "encrypt":
            runEncrypt(args: Array(args.dropFirst()))
        case "decrypt":
            runDecrypt(args: Array(args.dropFirst()))
        case "auto":
            runAuto(args: Array(args.dropFirst()))
        default:
            // Support direct file paths: decide auto extract vs compress
            runAuto(args: args)
        }
    }

    // MARK: - Extract

    private static func runExtract(args: [String]) {
        var mode: ExtractDestinationMode = .subfolder
        var encoding: ZipFilenameEncoding = .auto
        var password: String? = ProcessInfo.processInfo.environment["ORIPACK_PASSWORD"]
        var postAction: OripackPostAction = .none
        var notify = false
        var paths: [String] = []

        var i = 0
        while i < args.count {
            let arg = args[i]
            if arg == "--mode", i + 1 < args.count {
                mode = ExtractDestinationMode(rawValue: args[i + 1]) ?? .subfolder
                i += 2
            } else if arg == "--encoding", i + 1 < args.count {
                encoding = ZipFilenameEncoding(rawValue: args[i + 1]) ?? .auto
                i += 2
            } else if (arg == "--password" || arg == "-p"), i + 1 < args.count {
                password = args[i + 1]
                i += 2
            } else if arg == "--post-action", i + 1 < args.count {
                postAction = OripackPostAction(rawValue: args[i + 1]) ?? .none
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
                let res = try OripackQuickActions.extract(
                    archiveURL: url,
                    mode: mode,
                    encoding: encoding,
                    cleanMacMetadata: true,
                    password: password,
                    postAction: postAction
                )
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

    // MARK: - Compress

    private static func runCompress(args: [String]) {
        var preset: OripackPreset?
        var format: QuickCompressFormat = .zip
        var extendedFormat: OripackFormatKind? = nil
        var level: OriLevel = .balanced
        var password: String? = nil
        var volumeSizeBytes: Int64? = nil
        var filterPresets: Set<ArchiveExclusionPreset> = [.macMetadata]
        var customExcludes: [String] = []
        var postAction: OripackPostAction = .none
        var notify = false
        var paths: [String] = []

        var i = 0
        while i < args.count {
            let arg = args[i]
            if arg == "--preset", i + 1 < args.count {
                guard let p = OripackPreset(rawValue: args[i + 1]) else {
                    fail("未知预设：\(args[i + 1])（可选: fastOri, maxOri, compatibleZip, devSourceClean, privateVault）", notify: notify)
                }
                preset = p
                i += 2
            } else if arg == "--format", i + 1 < args.count {
                let raw = args[i + 1].lowercased()
                if let q = QuickCompressFormat(rawValue: raw) {
                    format = q
                    extendedFormat = nil
                } else if let ext = OripackFormatKind(rawValue: raw) {
                    extendedFormat = ext
                } else {
                    fail("未知格式：\(args[i + 1])（支持: ori, 7z, zip, tar, zstd, gzip, bzip2, xz, lzip, lz4, brotli, lrzip, aar, snappy, wim, dmg, iso）", notify: notify)
                }
                i += 2
            } else if arg == "--level", i + 1 < args.count {
                switch args[i + 1].lowercased() {
                case "fast": level = .fast
                case "max": level = .max
                default: level = .balanced
                }
                i += 2
            } else if (arg == "--password" || arg == "-p"), i + 1 < args.count {
                password = args[i + 1]
                i += 2
            } else if arg == "--volume-size", i + 1 < args.count {
                volumeSizeBytes = OripackVolumePreset.parseByteSize(args[i + 1])
                if volumeSizeBytes == nil {
                    fail("无效的分卷大小：\(args[i + 1])", notify: notify)
                }
                i += 2
            } else if arg == "--exclude-dev" {
                filterPresets.insert(.vcs)
                filterPresets.insert(.buildArtifacts)
                i += 1
            } else if arg == "--exclude", i + 1 < args.count {
                customExcludes.append(args[i + 1])
                i += 2
            } else if arg == "--post-action", i + 1 < args.count {
                postAction = OripackPostAction(rawValue: args[i + 1]) ?? .none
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
            let res: QuickActionResult
            if let preset {
                let effectivePassword = password ?? ProcessInfo.processInfo.environment["ORIPACK_PASSWORD"]
                var effectiveFilter = preset.exclusionFilter
                effectiveFilter.presets.formUnion(filterPresets)
                effectiveFilter.customPatterns.append(contentsOf: customExcludes)
                if preset.requiresPassword && (effectivePassword == nil || effectivePassword!.isEmpty) {
                    fail("预设 privateVault 需要通过 --password <pwd> 指定加密密码。", notify: notify)
                }
                res = try OripackQuickActions.compress(
                    urls: urls,
                    format: preset.format,
                    level: preset.level,
                    exclusionFilter: effectiveFilter,
                    password: preset.requiresPassword ? effectivePassword : password,
                    volumeSizeBytes: volumeSizeBytes,
                    postAction: postAction
                )
            } else if let extFmt = extendedFormat {
                let filter = ArchiveExclusionFilter(presets: filterPresets, customPatterns: customExcludes)
                res = try OripackQuickActions.compress(
                    urls: urls,
                    formatKind: extFmt,
                    level: level,
                    exclusionFilter: filter,
                    password: password,
                    volumeSizeBytes: volumeSizeBytes,
                    postAction: postAction
                )
            } else {
                let filter = ArchiveExclusionFilter(presets: filterPresets, customPatterns: customExcludes)
                res = try OripackQuickActions.compress(
                    urls: urls,
                    format: format,
                    level: level,
                    exclusionFilter: filter,
                    password: password,
                    volumeSizeBytes: volumeSizeBytes,
                    postAction: postAction
                )
            }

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

    // MARK: - Test / Verify (Zero-Extract Integrity Check)

    private static func runTest(args: [String]) {
        var encoding: ZipFilenameEncoding = .auto
        var password: String? = ProcessInfo.processInfo.environment["ORIPACK_PASSWORD"]
        var notify = false
        var paths: [String] = []

        var i = 0
        while i < args.count {
            let arg = args[i]
            if arg == "--encoding", i + 1 < args.count {
                encoding = ZipFilenameEncoding(rawValue: args[i + 1]) ?? .auto
                i += 2
            } else if (arg == "--password" || arg == "-p"), i + 1 < args.count {
                password = args[i + 1]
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
            fail("未指定要校验的压缩包路径。", notify: notify)
        }

        var hadFailure = false
        for url in urls {
            do {
                let report: ArchiveVerificationReport
                if OripackVault.isEncryptedVault(url: url), let pwd = password, !pwd.isEmpty {
                    report = try OripackVerifier.verifyVault(url: url, password: pwd, encoding: encoding)
                } else {
                    report = try OripackVerifier.verify(url: url, encoding: encoding)
                }

                if report.isValid {
                    let msg = "OK [\(report.format)] \(url.lastPathComponent): \(report.checkedEntries) 项通过校验 (\(formatBytes(report.totalBytes)), \(formatSpeed(report.throughputMBps)))"
                    print(msg)
                    if notify {
                        OripackQuickActions.postUserNotification(title: "折匣 · 完整性校验通过", message: msg)
                    }
                } else {
                    hadFailure = true
                    let failedList = report.failedEntries.prefix(5).joined(separator: ", ")
                    let msg = "FAIL [\(report.format)] \(url.lastPathComponent): \(report.failedEntries.count) 项损坏 (\(failedList))"
                    fputs("\(msg)\n", stderr)
                    if notify {
                        OripackQuickActions.postUserNotification(title: "折匣 · 发现损坏归档", message: msg)
                    }
                }
            } catch {
                hadFailure = true
                let msg = "校验 \(url.lastPathComponent) 失败：\(error.localizedDescription)"
                fputs("Error: \(msg)\n", stderr)
                if notify {
                    OripackQuickActions.postUserNotification(title: "折匣 · 校验失败", message: msg)
                }
            }
        }

        if notify { Thread.sleep(forTimeInterval: 0.25) }
        if hadFailure { exit(1) }
    }

    // MARK: - Analyze

    private static func runAnalyze(args: [String]) {
        var encoding: ZipFilenameEncoding = .auto
        var paths: [String] = []
        var i = 0
        while i < args.count {
            if args[i] == "--encoding", i + 1 < args.count {
                encoding = ZipFilenameEncoding(rawValue: args[i + 1]) ?? .auto
                i += 2
            } else {
                paths.append(args[i])
                i += 1
            }
        }

        guard !paths.isEmpty else {
            fail("未指定要分析的压缩包路径。", notify: false)
        }

        for path in paths {
            let url = URL(fileURLWithPath: path)
            do {
                let r = try OripackArchiveAnalyzer.analyze(url: url, encoding: encoding)
                print("""
                Archive: \(url.lastPathComponent)
                  Format: \(r.format) | Entries: \(r.entryCount) | Encoding: \(r.detectedEncoding.rawValue)
                  Size: \(formatBytes(r.archiveSizeBytes)) -> Uncompressed: \(formatBytes(r.totalUncompressedBytes)) (Ratio: \(String(format: "%.1f%%", r.compressionRatio * 100.0)))
                  Encrypted: \(r.isEncrypted) | Split: \(r.isSplitVolume) (Volumes: \(r.volumeCount)) | BombRisk: \(r.isArchiveBombRisk)\(r.bombRiskReason.map { " (\($0))" } ?? "")
                """)
            } catch {
                fail("分析 \(url.lastPathComponent) 失败：\(error.localizedDescription)", notify: false)
            }
        }
    }

    // MARK: - Split & Join

    private static func runSplit(args: [String]) {
        var sizeSpec = "100MB"
        var deleteOriginal = false
        var notify = false
        var paths: [String] = []

        var i = 0
        while i < args.count {
            let arg = args[i]
            if (arg == "--size" || arg == "-s"), i + 1 < args.count {
                sizeSpec = args[i + 1]
                i += 2
            } else if arg == "--delete-original" {
                deleteOriginal = true
                i += 1
            } else if arg == "--notify" {
                notify = true
                i += 1
            } else {
                paths.append(arg)
                i += 1
            }
        }

        guard let filePath = paths.first else {
            fail("未指定要分卷的文件路径。", notify: notify)
        }
        guard let volumeSizeBytes = OripackVolumePreset.parseByteSize(sizeSpec) else {
            fail("无效的分卷大小：\(sizeSpec)（示例: 10MB, 25MB, 100MB, 700MB, 4GB 或字节数）", notify: notify)
        }

        let fileURL = URL(fileURLWithPath: filePath)
        do {
            let volumes = try OripackSplitter.split(
                fileURL: fileURL,
                volumeSizeBytes: volumeSizeBytes,
                deleteOriginal: deleteOriginal
            )
            let summary = "已拆分为 \(volumes.count) 个分卷：\(volumes.first?.lastPathComponent ?? "") .. \(volumes.last?.lastPathComponent ?? "")"
            print(summary)
            for vol in volumes {
                print("  \(vol.path)")
            }
            if notify {
                OripackQuickActions.postUserNotification(title: "折匣 · 分卷完成", message: summary)
                Thread.sleep(forTimeInterval: 0.25)
            }
        } catch {
            fail("分卷失败：\(error.localizedDescription)", notify: notify)
        }
    }

    private static func runJoin(args: [String]) {
        var outputPath: String?
        var notify = false
        var paths: [String] = []

        var i = 0
        while i < args.count {
            let arg = args[i]
            if (arg == "--output" || arg == "-o"), i + 1 < args.count {
                outputPath = args[i + 1]
                i += 2
            } else if arg == "--notify" {
                notify = true
                i += 1
            } else {
                paths.append(arg)
                i += 1
            }
        }

        guard let firstPath = paths.first else {
            fail("未指定首个分卷路径（例如 archive.ori.001）。", notify: notify)
        }

        let firstURL = URL(fileURLWithPath: firstPath)
        let outputURL = outputPath.map { URL(fileURLWithPath: $0) }
        do {
            let merged = try OripackSplitter.join(firstVolumeURL: firstURL, outputURL: outputURL)
            let attrs = try? FileManager.default.attributesOfItem(atPath: merged.path)
            let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
            let summary = "已合并分卷 → \(merged.lastPathComponent) (\(formatBytes(size)))"
            print(summary)
            if notify {
                OripackQuickActions.postUserNotification(title: "折匣 · 分卷合并完成", message: summary)
                Thread.sleep(forTimeInterval: 0.25)
            }
        } catch {
            fail("合并分卷失败：\(error.localizedDescription)", notify: notify)
        }
    }

    // MARK: - Encrypt & Decrypt (AES-256-GCM `.oriv`)

    private static func runEncrypt(args: [String]) {
        var password: String? = ProcessInfo.processInfo.environment["ORIPACK_PASSWORD"]
        var format: QuickCompressFormat = .ori
        var level: OriLevel = .balanced
        var rawMode = false
        var outputPath: String?
        var notify = false
        var paths: [String] = []

        var i = 0
        while i < args.count {
            let arg = args[i]
            if (arg == "--password" || arg == "-p"), i + 1 < args.count {
                password = args[i + 1]
                i += 2
            } else if arg == "--format", i + 1 < args.count {
                format = QuickCompressFormat(rawValue: args[i + 1]) ?? .ori
                i += 2
            } else if arg == "--level", i + 1 < args.count {
                switch args[i + 1].lowercased() {
                case "fast": level = .fast
                case "max": level = .max
                default: level = .balanced
                }
                i += 2
            } else if arg == "--raw" {
                rawMode = true
                i += 1
            } else if (arg == "--output" || arg == "-o"), i + 1 < args.count {
                outputPath = args[i + 1]
                i += 2
            } else if arg == "--notify" {
                notify = true
                i += 1
            } else {
                paths.append(arg)
                i += 1
            }
        }

        guard let pwd = password, !pwd.isEmpty else {
            fail("请通过 --password <密码>（或环境变量 ORIPACK_PASSWORD）指定加密密码。", notify: notify)
        }
        let urls = paths.map { URL(fileURLWithPath: $0) }
        guard !urls.isEmpty else {
            fail("未指定要加密的文件或文件夹路径。", notify: notify)
        }

        let outURL = outputPath.map { URL(fileURLWithPath: $0) }

        do {
            if rawMode {
                guard urls.count == 1 else {
                    fail("--raw 模式下一次仅支持加密单个文件。", notify: notify)
                }
                let resultURL = try OripackVault.encryptFile(at: urls[0], to: outURL, password: pwd)
                let summary = "已使用 AES-256-GCM 加密 → \(resultURL.lastPathComponent)"
                print(summary)
                if notify {
                    OripackQuickActions.postUserNotification(title: "折匣 · 加密完成", message: summary)
                    Thread.sleep(forTimeInterval: 0.25)
                }
            } else {
                let res = try OripackVault.compressEncrypted(
                    urls: urls,
                    format: format,
                    password: pwd,
                    level: level,
                    outputURL: outURL
                )
                let summary = "已加密打包 → \(res.outputURL.lastPathComponent) (\(res.entryCount) 项, \(formatBytes(res.outputBytes)), \(formatSpeed(res.throughputMBps)))"
                print(summary)
                if notify {
                    OripackQuickActions.postUserNotification(title: "折匣 · 加密归档完成", message: summary)
                    Thread.sleep(forTimeInterval: 0.25)
                }
            }
        } catch {
            fail("加密失败：\(error.localizedDescription)", notify: notify)
        }
    }

    private static func runDecrypt(args: [String]) {
        var password: String? = ProcessInfo.processInfo.environment["ORIPACK_PASSWORD"]
        var mode: ExtractDestinationMode = .smart
        var rawMode = false
        var outputPath: String?
        var notify = false
        var paths: [String] = []

        var i = 0
        while i < args.count {
            let arg = args[i]
            if (arg == "--password" || arg == "-p"), i + 1 < args.count {
                password = args[i + 1]
                i += 2
            } else if arg == "--mode", i + 1 < args.count {
                mode = ExtractDestinationMode(rawValue: args[i + 1]) ?? .smart
                i += 2
            } else if arg == "--raw" {
                rawMode = true
                i += 1
            } else if (arg == "--output" || arg == "-o"), i + 1 < args.count {
                outputPath = args[i + 1]
                i += 2
            } else if arg == "--notify" {
                notify = true
                i += 1
            } else {
                paths.append(arg)
                i += 1
            }
        }

        guard let pwd = password, !pwd.isEmpty else {
            fail("请通过 --password <密码>（或环境变量 ORIPACK_PASSWORD）指定解密密码。", notify: notify)
        }
        let urls = paths.map { URL(fileURLWithPath: $0) }
        guard !urls.isEmpty else {
            fail("未指定要解密的 .oriv 文件路径。", notify: notify)
        }

        for url in urls {
            do {
                if rawMode || outputPath != nil {
                    let target = outputPath.map { URL(fileURLWithPath: $0) }
                    let outURL = try OripackVault.decryptFile(at: url, to: target, password: pwd)
                    let summary = "已解密 → \(outURL.lastPathComponent)"
                    print(summary)
                    if notify {
                        OripackQuickActions.postUserNotification(title: "折匣 · 解密完成", message: summary)
                    }
                } else {
                    let res = try OripackVault.extractEncrypted(url: url, password: pwd, mode: mode)
                    let summary = "已解密并解压 \(res.entryCount) 项 → \(res.outputURL.lastPathComponent) (\(formatSpeed(res.throughputMBps)))"
                    print(summary)
                    if notify {
                        OripackQuickActions.postUserNotification(title: "折匣 · 解密解压完成", message: summary)
                    }
                }
            } catch {
                fail("解密 \(url.lastPathComponent) 失败：\(error.localizedDescription)", notify: notify)
            }
        }
        if notify { Thread.sleep(forTimeInterval: 0.25) }
    }

    // MARK: - Auto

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

    // MARK: - Formatting & Usage

    private static func printVersion() {
        let infoURL = Bundle.main.bundleURL
            .deletingLastPathComponent()
            .appendingPathComponent("Info.plist")
        if let dict = NSDictionary(contentsOf: infoURL),
           let short = dict["CFBundleShortVersionString"] as? String,
           let build = dict["CFBundleVersion"] as? String {
            print("OripackCLI \(short) (build \(build))")
        } else {
            print("OripackCLI 2.0.0")
        }
    }

    private static func printUsage() {
        print("""
        折匣 Oripack v2.0 Headless CLI
        用法:
          OripackCLI extract  [--mode smart|subfolder|here] [--encoding auto|utf8|gbk|shiftJIS|big5|eucKR] [--password <pwd>] [--notify] <archive...>
          OripackCLI compress [--preset fastOri|maxOri|compatibleZip|devSourceClean|privateVault]
                              [--format zip|ori|ori-fast|tar.gz|tar.lz4] [--level fast|balanced|max]
                              [--password <pwd>] [--volume-size 10MB|25MB|100MB|700MB|4GB|<bytes>]
                              [--exclude-dev] [--exclude <glob>] [--notify] <path...>
          OripackCLI test     [--encoding auto|utf8|gbk|...] [--password <pwd>] [--notify] <archive...>
          OripackCLI analyze  [--encoding auto|utf8|gbk|...] <archive...>
          OripackCLI split    [--size 10MB|25MB|100MB|700MB|4GB|<bytes>] [--delete-original] [--notify] <file>
          OripackCLI join     [--output <path>] [--notify] <archive.001>
          OripackCLI encrypt  --password <pwd> [--format ori|zip|tar.gz|tar.lz4] [--raw] [--output <path>] [--notify] <path...>
          OripackCLI decrypt  --password <pwd> [--mode smart|subfolder|here] [--raw] [--output <path>] [--notify] <vault.oriv...>
          OripackCLI auto     [--format zip|ori] [--notify] <path...>
          OripackCLI version
        """)
    }

    private static func formatSpeed(_ mbps: Double) -> String {
        if mbps >= 1024 {
            return String(format: "%.2f GB/s", mbps / 1024.0)
        }
        return String(format: "%.1f MB/s", mbps)
    }

    private static func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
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

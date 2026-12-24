import Foundation
import OripackSwift
import OripackArchive

/// UI language selector: Simplified Chinese by default, with live English toggle.
enum AppLanguage: String, CaseIterable, Identifiable, Sendable {
    case zh = "中文"
    case en = "EN"

    var id: String { rawValue }
}

extension OripackWorkspaceTab {
    func title(_ lang: AppLanguage) -> String {
        switch (self, lang) {
        case (.fold, .zh): return "折匣 / 拆匣"
        case (.fold, .en): return "Fold & unfold"
        case (.explorer, .zh): return "免解压浏览"
        case (.explorer, .en): return "Archive explorer"
        case (.lab, .zh): return "性能实验室"
        case (.lab, .en): return "Performance lab"
        }
    }
}

extension WorkbenchOperation {
    func title(_ lang: AppLanguage) -> String {
        switch (self, lang) {
        case (.fold, .zh): return "折匣（压缩）"
        case (.fold, .en): return "Fold (compress)"
        case (.unfold, .zh): return "拆匣（解压）"
        case (.unfold, .en): return "Unfold (extract)"
        }
    }
}

extension FoldOutputFormat {
    func title(_ lang: AppLanguage) -> String {
        switch (self, lang) {
        case (.ori, .zh): return ".ori"
        case (.ori, .en): return ".ori"
        case (.zip, .zh): return ".zip"
        case (.zip, .en): return ".zip"
        case (.tarCompressed, .zh): return ".tar.*"
        case (.tarCompressed, .en): return ".tar.*"
        }
    }
}

extension BenchCorpusKind {
    func title(_ lang: AppLanguage) -> String {
        switch (self, lang) {
        case (.source, .zh): return "源码与文档"
        case (.source, .en): return "Source & docs"
        case (.json, .zh): return "JSON 日志"
        case (.json, .en): return "JSON logs"
        case (.binary, .zh): return "结构化二进制"
        case (.binary, .en): return "Structured binary"
        case (.repetitive, .zh): return "高重复数据"
        case (.repetitive, .en): return "Repetitive"
        }
    }
}

extension AppAppearanceMode {
    func title(_ lang: AppLanguage) -> String {
        switch (self, lang) {
        case (.light, .zh): return "浅色"
        case (.light, .en): return "Light"
        case (.dark, .zh): return "深色"
        case (.dark, .en): return "Dark"
        }
    }
}

extension LoadedArchiveKind {
    func title(_ lang: AppLanguage) -> String {
        switch (self, lang) {
        case (.zip, .zh): return "ZIP (PKWARE / ZIP64)"
        case (.zip, .en): return "ZIP (PKWARE / ZIP64)"
        case (.extended, .zh): return "扩展压缩容器"
        case (.extended, .en): return "Extended Archive"
        case (.ori, .zh): return "ORI (并行随机索引)"
        case (.ori, .en): return "ORI (Parallel random-access)"
        case (.tar(let c), _): return "TAR (\(c.fileExtension))"
        case (.vault(let inner), .zh): return "加密私密包 .oriv (\(inner.fileExtension))"
        case (.vault(let inner), .en): return "Encrypted vault .oriv (\(inner.fileExtension))"
        }
    }
}

extension OriLevel {
    func localizedName(_ lang: AppLanguage) -> String {
        switch (self, lang) {
        case (.fast, .zh): return "极速"
        case (.fast, .en): return "Fast"
        case (.balanced, .zh): return "均衡"
        case (.balanced, .en): return "Balanced"
        case (.max, .zh): return "极限"
        case (.max, .en): return "Maximum"
        }
    }
}

extension OriCodec {
    func localizedDescription(_ lang: AppLanguage) -> String {
        switch (self, lang) {
        case (.lz4, .zh):
            return "完全自研 LZ4 块/帧格式，搭配 ARM64 NEON 16 字节匹配扫描与狂野拷贝极速解码。"
        case (.lz4, .en):
            return "Spec-exact LZ4 Block and Frame with NEON 16-byte match scan and wild-copy decode."
        case (.deflate, .zh), (.gzip, .zh):
            return "完全自研 RFC 1951 DEFLATE / RFC 1952 GZIP，与 macOS 自带 unzip 和 gzip 100% 互通。"
        case (.deflate, .en), (.gzip, .en):
            return "RFC 1951 DEFLATE / RFC 1952 GZIP interoperable with macOS unzip and gzip."
        case (.oriz, .zh):
            return "自研 LZ77 + 重复偏移缓存 + 4 路交错 tANS 熵编码，兼具高压缩率与数 GB/s 并行解压。"
        case (.oriz, .en):
            return "Clean-room LZ77 with repeat-offset cache and tANS entropy coding for high ratio and multi-GB/s decode."
        case (.oribwt, .zh):
            return "并行分块线性时间 SA-IS Burrows-Wheeler 变换 + MTF + 规范 Huffman，文本与源码压缩率最高。"
        case (.oribwt, .en):
            return "Parallel block Burrows-Wheeler Transform + Move-To-Front + Canonical Huffman for maximum text density."
        }
    }
}

extension OripackPreset {
    func title(_ lang: AppLanguage) -> String {
        lang == .zh ? displayName : displayNameEN
    }

    func detail(_ lang: AppLanguage) -> String {
        lang == .zh ? summary : summaryEN
    }
}

extension OripackVolumePreset {
    func title(_ lang: AppLanguage) -> String {
        switch (self, lang) {
        case (.none, .zh): return "不分卷"
        case (.none, .en): return "Single file"
        case (.mb10, _): return "10 MB"
        case (.mb25, _): return "25 MB"
        case (.mb100, _): return "100 MB"
        case (.mb700, _): return "700 MB"
        case (.gb4, _): return "4 GB"
        }
    }
}

extension OripackPostAction {
    func title(_ lang: AppLanguage) -> String {
        lang == .zh ? displayName : displayNameEN
    }
}

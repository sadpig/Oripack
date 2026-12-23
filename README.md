# 折匣 Oripack

**折匣 Oripack** 是一款专为 Apple Silicon macOS 打造的纯自研高性能压缩与解压缩工具。所有压缩/解压算法（`OriLZ4`、`OriDeflate`/`OriGzip`、`OriZ` tANS、`OriBWT`）与容器格式（`.ori`、`.zip`、`.tar.*`）均采用 **100% 净室 C17 + ARM64 NEON/ACLE + Swift 6** 独立实现，零第三方压缩库依赖。

## 核心特性

- **原生访达右键菜单（零弹窗直出）**
  - 选中文件/文件夹右键：**折匣：压缩为 .zip**、**折匣：极速压缩为 .ori**、以及更多格式（`.ori (LZ4)` / `.tar.gz` / `.tar.lz4`）。
  - 选中压缩包右键：**折匣：直接解压到当前目录**（智能防炸包）、**折匣：解压到独立文件夹**、**折匣：免解压预览**。
  - 同步提供 macOS **Finder 快速操作（Quick Actions）**、系统「服务」菜单及 `OripackCLI` 命令行工具。
- **纯自研高性能引擎**
  - `OriLZ4`、`OriDeflate` / `OriGzip`、`OriZ`（tANS 有限状态熵编码 + LZ77）、`OriBWT`（SA-IS + MTF + RLE + tANS）。
  - ARM64 硬件 CRC32C / NEON 加速与 XXH64 校验和。
- **免解压零提取浏览器**
  - 直接读取 `.zip` / `.ori` / `.tar.*` 中央目录，支持 CJK（UTF-8 / GBK / Shift-JIS / Big5 / EUC-KR）文件名自动解码与单文件毫秒级预览/按需提取。
- **自动版本管理**
  - 基于 `VERSION` 单一事实源 + Git 提交数自动生成 `CFBundleVersion`、`OripackVersion.swift` 与 `CHANGELOG.md`。

## 快速构建与安装

```bash
# 1. 运行单元测试
swift test

# 2. 编译、签名、安装到 /Applications/Oripack.app 并注册访达右键扩展
bash scripts/package_app.sh

# 3. 自动递增版本号并打 Tag（patch | minor | major）
bash scripts/package_app.sh --bump patch
```

## Headless 命令行用法

```bash
/Applications/Oripack.app/Contents/MacOS/OripackCLI compress --format zip --notify ./MyFolder
/Applications/Oripack.app/Contents/MacOS/OripackCLI extract --mode smart --notify ./MyFolder.zip
```

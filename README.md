# 折匣 Oripack

**折匣 Oripack** 是一款专为 Apple Silicon macOS 打造的纯自研高性能压缩与解压缩工具。所有压缩/解压算法（`OriLZ4`、`OriDeflate`/`OriGzip`、`OriZ` tANS、`OriBWT`）与容器格式（`.ori`、`.oriv`、`.zip`、`.tar.*`）均采用 **100% 净室 C17 + ARM64 NEON/ACLE + Swift 6** 与 Apple 系统原生框架（`Foundation`、`CryptoKit`）独立实现，零第三方压缩库依赖。

## 核心特性（v2.0）

- **一键命名预设与专业工作台**
  - 内置 5 大常用预设：**极速 `.ori`**、**极致 `.ori`**、**跨平台 `.zip`**、**源码清理包**、**加密私密包 `.oriv`**。
  - 支持 **完成后动作**（在访达中显示 / 移至废纸篓 / 解压后删除原包）与 **原生菜单栏快捷入口**（`NSStatusItem`）。
- **AES-256-GCM 认证加密（`.oriv`）**
  - 采用 Apple `CryptoKit` 实现 PBKDF2-HMAC-SHA256 + HKDF + AES-256-GCM 认证加密封装，自动识别密码错误与密文篡改，支持免解压浏览器内存解锁预览。
- **零解压浏览器、完整性校验与炸包预警**
  - 直接读取 `.zip` / `.ori` / `.tar.*` / `.oriv` 中央目录，支持 CJK（UTF-8 / GBK / Shift-JIS / Big5 / EUC-KR）文件名自动解码、一键**零解压完整性校验**（显示 MB/s 吞吐）与**炸包 / 路径穿越风险预警**。
- **分卷压缩与智能过滤**
  - 支持 `10MB` / `25MB` / `100MB` / `700MB` / `4GB` 分卷（`.001`、`.002`…）与解压时自动合并。
  - 智能排除 Mac 隐藏文件（`.DS_Store` / `__MACOSX` / `._*`）、`.git`/`.svn` 与 `node_modules`/`.build`/`DerivedData` 等构建产物，支持自定义 glob 通配符。
- **原生访达右键菜单（零弹窗直出）**
  - 选中文件/文件夹右键：**折匣：压缩为 .zip**、**折匣：极速压缩为 .ori**、预设子菜单（极致 `.ori` / 源码清理包 / 加密为 `.oriv`）。
  - 选中压缩包右键：**折匣：直接解压到当前目录**（智能防炸包，支持 `.001` 自动合并）、**折匣：解压到独立文件夹**、**折匣：校验完整性**、**折匣：免解压预览**。
  - 同步提供 macOS **Finder 快速操作（Quick Actions）**、系统「服务」菜单及 `OripackCLI` 命令行工具。
- **纯自研高性能引擎**
  - `OriLZ4`、`OriDeflate` / `OriGzip`、`OriZ`（tANS 有限状态熵编码 + LZ77）、`OriBWT`（SA-IS + MTF + RLE + tANS），结合 ARM64 硬件 CRC32C / NEON 与 XXH64 校验和。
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
# 压缩与预设
/Applications/Oripack.app/Contents/MacOS/OripackCLI compress --preset devSourceClean --notify ./MyProject
/Applications/Oripack.app/Contents/MacOS/OripackCLI compress --format zip --volume-size 25MB ./MyFolder

# 解压（自动合并 .001 分卷与解密 .oriv）
/Applications/Oripack.app/Contents/MacOS/OripackCLI extract --mode smart --notify ./MyFolder.zip

# 零解压完整性校验与健康分析
/Applications/Oripack.app/Contents/MacOS/OripackCLI test ./MyFolder.ori
/Applications/Oripack.app/Contents/MacOS/OripackCLI analyze ./MyFolder.zip

# 分卷 / 合并 与 AES-256-GCM 加解密
/Applications/Oripack.app/Contents/MacOS/OripackCLI split --size 10MB ./MyFolder.ori
/Applications/Oripack.app/Contents/MacOS/OripackCLI join ./MyFolder.ori.001
/Applications/Oripack.app/Contents/MacOS/OripackCLI encrypt --password "secret" ./MyFolder
/Applications/Oripack.app/Contents/MacOS/OripackCLI decrypt --password "secret" ./MyFolder.oriv
```

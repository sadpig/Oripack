# macOS 压缩与解压缩软件深度竞品调研报告（Oripack 折匣 v2.0 战略基线）
# Deep Research Report: Top macOS Compression & Archiving Utilities (Oripack v2.0 Strategic Baseline)

> **Top-Line Summary / 核心结论**: Across the seven leading macOS archivers (Keka, BetterZip, Bandizip for macOS, The Unarchiver, MacZip/eZip, PeaZip, and Archiver 4/5), no single utility combines **zero-cost native Apple Silicon speed**, **zero-extract browsing & integrity verification**, **strong AES-256 authenticated encryption**, and **clean cross-platform exclusion presets** without either paywall/subscription friction or non-native macOS UX compromises. Oripack (折匣) v2.0 directly captures this high-value white space by pairing its 100% clean-room C17 + ARM64 NEON + Swift 6 engine with BetterZip/Bandizip-grade pro workflows (`OripackVault`, `OripackVerifier`, `OripackSplitter`, smart exclusions, presets, and archive-bomb protection) inside a crisp, native macOS SwiftUI + FinderSync + Menu Bar experience.

---

## 1. 市场格局与竞品总览 / Market Landscape & Positioning Matrix

所有数据均采集自各产品官网、官方文档与 GitHub 仓库一手源（核验日期：2026-12）。

| 产品 / Product | 最新版本 & 日期 | 商业模式 / 授权 | 原生度 & 平台支持 | 核心定位 / Positioning | 一手来源 / Primary Source |
|---|---|---|---|---|---|
| **Keka** | `v1.6.8` (2026-09-24) | 官网免费下载 / Mac App Store 付费赞助（开源仓库 `aonez/Keka`，7,829★） | 原生 macOS (10.10+)，Apple Silicon 原生，另含 iOS 版 | 极简拖拽压缩/解压标杆，无内置浏览窗口 | [keka.io](https://www.keka.io/en/), [GitHub](https://github.com/aonez/Keka) |
| **BetterZip** | `v6.0` (MacItBetter) | $35 一次性买断（30 天全功能试用，无订阅） | 原生 macOS，Apple Silicon 原生，含免费 Quick Look 扩展 | 专业级「像访达一样浏览、原地编辑、预设驱动」全能压缩管理器 | [macitbetter.com](https://macitbetter.com/), [Quick Look](https://macitbetter.com/BetterZip-Quick-Look-Generator/) |
| **Bandizip for macOS** | `v7.40` (2026-11-23) | 商业付费 / Bandizip 365 订阅（提供免费试用） | 原生 macOS，Apple Silicon 多核优化 | 多核极速压缩、ZIP 修复、密码恢复与强安全校验的效率旗舰 | [bandisoft.com](https://en.bandisoft.com/bandizip.mac/), [History](https://en.bandisoft.com/bandizip.mac/history/) |
| **The Unarchiver** | `v4.3.9` (2025-03-18) | 永久免费，无内购（MacPaw 维护） | 原生 macOS (10.13+) | 纯解压工具之王，支持海量冷门/老旧格式与非拉丁字符编码 | [theunarchiver.com](https://theunarchiver.com/) |
| **MacZip (原 eZip)** | `v2.4` (2024-02-01) | 永久免费（闭源，与 QSpace Pro / Qmenu 生态联动） | 原生 macOS (10.10+)，Apple Silicon 原生 | 免费免解压预览 + Quick Look 空格预览 + 批量加密的国产高口碑工具 | [ezip.awehunt.com](https://ezip.awehunt.com/) |
| **PeaZip** | `v11.5.0` (2026-12) | 免费开源（LGPL-3.0，`peazip/PeaZip`，8,326★） | 跨平台 Pascal/Lazarus（macOS aarch64/x86_64，需手动移除隔离属性） | 跨平台极客工具，支持 200+ 格式、双因素加密与 GUI 导出 CLI 脚本 | [peazip.github.io](https://peazip.github.io/), [macOS Page](https://peazip.github.io/peazip-macos.html) |
| **Archiver 4 / 5** | `Archiver 5`（承接 Archiver 4） | 商业买断 / Setapp 订阅（Setapp 好评率 97%） | 原生 macOS（Archiver 5 需 macOS 26 Tahoe / Liquid Glass）+ Windows | 面向大众与设计师的优雅拖拽、快速预览、分卷与媒体压缩体验 | [archiverapp.com](https://archiverapp.com/), [Formats](https://archiverapp.com/formats/) |

---

## 2. 核心能力十维对比矩阵 / 10-Dimension Capability Matrix

下表对照 Oripack v2.0 规划的十项旗舰能力，评估 7 款竞品的覆盖度与实现深度：

| 核心特性 / Feature | Keka | BetterZip 6 | Bandizip Mac | The Unarchiver | MacZip (eZip) | PeaZip | Archiver 4/5 | **Oripack v2.0 目标** |
|---|---|---|---|---|---|---|---|---|
| **1. AES-256 加密** | 7z 支持 AES-256；ZIP 仅 Zip 2.0 传统加密 | AES-256 + 内置密码库 + 密码生成器 | AES-256 + 密码管理器 + 密码恢复 | 仅解密（含 AES ZIP/RAR） | 支持加密/批量加密（RAR/ZIP/7z） | AES-256 + 认证加密 PEA + 密钥文件 2FA | AES-256 密码保护 | **`OripackVault` (`.oriv` AES-256-GCM + HKDF/PBKDF2 via CryptoKit)** |
| **2. 分卷压缩 / 合并** | 支持自定义分卷大小 | 支持分卷创建与 `.001/.002` 合并 | 支持多卷压缩（适配邮件附件） | 仅支持合并 `.001/.002` 与分卷 RAR | 基础分卷解压支持 | 强分卷（Volume Spanning） | 支持 Split & Combine | **`OripackSplitter` (`.001`.. 预设 10MB–4GB + 解压自动合并)** |
| **3. 完整性校验 (Verify)** | 基础解压报错，无独立测试面板 | 支持生成与校验 SHA-256 等哈希 | 独立「测试完整性」+ 压缩包内校验和 (v7.40) + ZIP 修复 | 无独立校验 | 基础解压校验 | 强校验（Test + 多算法哈希） | 基础解压校验 | **`OripackVerifier.verify`（免落盘逐项 CRC32/XXH64 校验 + 吞吐量报告）** |
| **4. 智能过滤规则 (Exclusions)** | 排除 Mac 资源分叉（`.DS_Store` / `._*`） | 一键剔除 Mac 隐藏文件（跨平台洁净） | 支持自定义排除列表与符号链接控制 | 不适用（仅解压） | 基础排除 Mac 隐藏文件 | 支持高级包含/排除过滤器 | 基础过滤 | **`ArchiveExclusionPreset`（Mac 隐藏文件 / `.git` / 构建产物 / 自定义 Glob）** |
| **5. 命名预设 (Presets)** | 支持保存默认格式与压缩配置 | **招牌能力**：多套命名预设，一键绑定访达右键 | 支持常用压缩配置与多核模式 | 仅全局偏好设置 | 基础预设 | 支持任务配置保存与 CLI 导出 | 支持自定义压缩级别/输出目录 | **`OripackPreset`（极速/极致 `.ori`、跨平台 `.zip`、源码清理包、加密私密包）** |
| **6. 完成后动作 (Post-Actions)** | 压缩/解压后删除源文件、在访达显示、声音/通知 | 预设级完成后动作（删除、移动、运行脚本） | 解压后自动删除压缩包、打开目标目录 | 解压后删除压缩包、打开文件夹 | 解压后打开目录/移入废纸篓 | 任务后关机/清理/脚本 | 自动删除原压缩包、打开输出文件夹 | **`OripackPostAction`（在访达中显示 / 移至废纸篓 / 解压后删包 / 仅通知）** |
| **7. 防炸包 / 安全防护** | 基础解压目录控制 | 支持预览后再提取避免散落 | Smart Extract 智能防炸包 + 畸形包安全修复 (v7.38/v7.39) | 智能创建外层目录（防散落） | 智能解压目录 | 路径遍历与安全提取选项 | 智能输出目录控制 | **`OripackArchiveAnalyzer`（零提取炸包膨胀率检测 + 智能单目录防散落）** |
| **8. 免解压预览 (Zero-Extract)** | **缺失（GitHub 最高呼声痛点 `#100`）** | **行业标杆**：4 种视图 + 内置图库 + 免费 Quick Look | 支持列表浏览、图片缩略图预览与拖拽单提 | **缺失（仅直接解压）** | 支持免解压查看/编辑、分类筛选、空格 Quick Look | 支持完整压缩包内文件浏览 | 支持 QuickLook 预览与按需勾选解压 | **SwiftUI 免解压浏览器（搜索、CJK 编码切换、预览、按需提取、一键校验）** |
| **9. 菜单栏 / 拖放浮窗** | Dock 图标直拖即压/即解 | Dropzone 悬浮投递区 + 菜单栏队列 | 窗口拖拽与菜单栏状态 | 拖放至 Dock 图标解压 | 支持菜单栏快捷入口与拖拽 | 仅主窗口拖拽 | 极简拖拽主窗 | **原生 `NSStatusItem` 菜单栏常驻图标（快速压缩/解压/校验 + 无闪窗守护）** |
| **10. 访达右键菜单 (Finder)** | 需安装 Keka Helper / Finder Extension (`#292`) | 访达右键预设子菜单 + 访达工具栏按钮 + 分享扩展 | 访达右键服务菜单集成 | 仅「打开方式」关联 | 通过 Qmenu / QSpace 扩展实现 | macOS 访达深度集成较弱 | 基础系统服务菜单 | **`OripackFinderSync`（沙盒合规右键菜单：压缩/解压/免解压预览/校验完整性）** |

---

## 3. 七大 macOS 压缩软件深度剖析 / Deep-Dive Competitor Profiles

### 3.1 Keka (`v1.6.8`)
- **Primary Sources**: [keka.io](https://www.keka.io/en/), [aonez/Keka GitHub](https://github.com/aonez/Keka), [Keka Releases](https://github.com/aonez/Keka/releases)
- **招牌特性 / Signature Features**:
  - **极简无感工作流**：官网强调 *"You do not even need to open Keka to compress a file, keep it in your dock and use it from there"*，直接拖放至 Dock 图标即可压缩或解压。
  - **广泛格式矩阵**：支持创建 7Z、ZIP、TAR、GZIP、BZIP2、XZ、LZIP、DMG、ISO、BROTLI、ZSTD、LRZIP、AAR、WIM；支持解压 30+ 格式（含 RAR、ZIPX、CAB、MSI、APK、IPA、XIP 等）。
  - **隐私与分卷**：7z 支持 AES-256 加密，支持自定义大小分卷压缩，支持自动剔除 macOS 资源分叉。
- **典型 UX 模式 / UX Patterns**: 单一紧凑型悬浮配置面板 + Dock 拖放 + 任务进度胶囊 + 可选 Helper 访达右键扩展。
- **已核实的用户痛点 / Verified Pain Points**:
  1. **完全缺乏免解压内容预览**：GitHub 长期高赞功能请求 [`aonez/Keka#100` ("See/Preview contents of files", 41 条评论)](https://github.com/aonez/Keka/issues/100) 与 [`#120` ("QuickLook plugin?", 16 条评论)](https://github.com/aonez/Keka/issues/120) 至今未内置原生浏览器，用户想看压缩包里有什么必须先全量解压。
  2. **ZIP 格式加密偏弱**：官网明示 ZIP 仅使用 *"Zip 2.0 legacy encryption specification"*（传统 ZipCrypto 易受已知明文攻击），仅 7z 使用 AES-256。
  3. **访达扩展与大文件解压稳定性**：[`#292` ("Finder App Extension", 37 条评论)](https://github.com/aonez/Keka/issues/292) 需额外配置 Helper；[`#362` ("Error code 13 with unraring large files", 62 条评论)](https://github.com/aonez/Keka/issues/362) 与 [`#1074` ("Document icons not in line with Apple's HIG", 23 条评论)](https://github.com/aonez/Keka/issues/1074) 反映出大文件及视觉一致性痛点。

### 3.2 BetterZip (`v6.0`)
- **Primary Sources**: [macitbetter.com](https://macitbetter.com/), [BetterZip Quick Look](https://macitbetter.com/BetterZip-Quick-Look-Generator/)
- **招牌特性 / Signature Features**:
  - **类访达多视图浏览与原地编辑**：BetterZip 6 新增图标视图（Icon）与分栏视图（Column），配合大纲与列表视图；支持不解压直接增删改重命名包内文件，甚至调用外部应用编辑后自动回写。
  - **行业最强预设与访达集成**：通过「Presets」将格式、加密、过滤 Mac 隐藏文件、完成后动作打包为一键动作，直接暴露在访达右键子菜单、访达工具栏按钮与系统分享扩展中；另带 Spotlight 索引器（搜索压缩包内文件名）与免费 Quick Look 扩展。
  - **安全与校验**：AES-256 加密、内置加密密码库与 Safari 风格密码生成器、SHA-256 哈希生成与校验；支持用户自定义 JSON 格式定义。
- **典型 UX 模式 / UX Patterns**: 重度生产力桌面文件管理器形态（双栏/三栏 + 侧边预设队列 + 独立图库预览模式）。
- **已核实的用户痛点 / Verified Pain Points**:
  1. **定价门槛高**：$35 一次性买断价格对普通轻度用户偏贵。
  2. **界面信息密度高、学习曲线陡峭**：配置面板与预设体系对只想「右键压缩/解压」的普通用户显得偏重。

### 3.3 Bandizip for macOS (`v7.40`)
- **Primary Sources**: [en.bandisoft.com/bandizip.mac](https://en.bandisoft.com/bandizip.mac/), [Version History](https://en.bandisoft.com/bandizip.mac/history/)
- **招牌特性 / Signature Features**:
  - **多核极速性能**：官方宣称利用多核处理器实现最高达 macOS Finder 10 倍的压缩速度。
  - **企业级完整性与修复**：提供独立「Test integrity（测试完整性）」、`v7.40` 新增压缩包内文件校验和计算、受损 ZIP 修复（Repair Archive）以及支持断点续跑的优化暴力密码恢复（v7.38）。
  - **CJK 编码与安全细节**：完善的代码页（Codepage）自动检测、Unicode 规范化（NFC/NFD，解决 macOS 与 Windows 间中文/韩文/日文文件名乱码与拆字问题）、图片缩略图免解压预览，以及针对恶意构造压缩包的持续安全补丁（v7.38/v7.39）。
- **典型 UX 模式 / UX Patterns**: 经典 Windows/macOS 双栖效率管理器，强调「测试 / 预览 / 拖拽单提 / 访达服务菜单」四位一体。
- **已核实的用户痛点 / Verified Pain Points**:
  1. **订阅制与商业分层焦虑**：同时存在 Bandizip 买断与 Bandizip 365 订阅，高阶功能（密码管理、恢复、修复、预览）需付费解锁。
  2. **视觉气质偏工具箱化**：相比原生 SwiftUI macOS 工具，界面仍带有较浓的传统跨平台桌面软件风格。

### 3.4 The Unarchiver (`v4.3.9`)
- **Primary Sources**: [theunarchiver.com](https://theunarchiver.com/)
- **招牌特性 / Signature Features**:
  - **零成本万能解压**：官网承诺 *"Free and always will be. No in-apps for additional features"*。
  - **极致格式与编码兼容**：支持 ZIP（含 Zip64/AES）、Zipx、RAR（含分卷与加密）、7z、Tar/Gz/Bz2/LZMA/XZ、CAB、MSI、NSIS、EXE 自解压包、ISO/BIN/MDF/NRG/CDI 及 `.001/.002` 合并；极强的非拉丁（CJK）文件名编码识别。
- **典型 UX 模式 / UX Patterns**: 纯后台无主窗解压器——双击压缩包即自动识别编码、按规则创建目录并解压，完成后静默退出。
- **已核实的用户痛点 / Verified Pain Points**:
  1. **完全不能压缩、不能加密、不能免解压预览、不能校验完整性**：用户必须额外搭配另一款压缩工具（如 Keka 或系统归档实用工具）。
  2. **更新节奏缓慢**：最新版本停留在 `4.3.9 (2025-03-18)`，处于维护态。

### 3.5 MacZip（原 eZip，`v2.4`）
- **Primary Sources**: [ezip.awehunt.com](https://ezip.awehunt.com/)
- **招牌特性 / Signature Features**:
  - **免费且高颜值的免解压体验**：支持 20+ 主流格式（rar/zip/7z/tar/gz/bz2/iso/xz/lzma/apk/lz4/zst 等）的免解压浏览与编辑，支持一键筛选图片/文档、包内关键字搜索、选中即自动预览并直连 AirDrop/Share。
  - **原生 Quick Look 与批量加密**：在访达中按空格键即可预览加密/非加密压缩包；支持文件批量加密方便上传第三方网盘。
- **典型 UX 模式 / UX Patterns**: 轻量化现代 macOS 浏览窗 + Quick Look 扩展，原生契合深色模式与中文用户习惯。
- **已核实的用户痛点 / Verified Pain Points**:
  1. **版本长期未更新**：官网最新版本为 `v2.4 (2024/02/01)`，对近两年新系统（macOS 15/26）特性与安全隐患的跟进停滞。
  2. **闭源且生态导流明显**：官网与右键能力高度绑定商业产品 QSpace Pro 与 Qmenu，独立访达右键体验不如专精工具。

### 3.6 PeaZip (`v11.5.0`)
- **Primary Sources**: [peazip.github.io](https://peazip.github.io/), [PeaZip for macOS](https://peazip.github.io/peazip-macos.html), [peazip/PeaZip GitHub](https://github.com/peazip/PeaZip)
- **招牌特性 / Signature Features**:
  - **开源极客全能王**：LGPL-3.0 开源（8,326★），支持 200+ 解压格式，内置认证加密（PEA/AES）、双因素加密（密码 + 密钥文件）、分卷（Volume Spanning）、完整性测试、重复文件查找与 **GUI 任务一键导出为 CLI 脚本**。
- **典型 UX 模式 / UX Patterns**: 传统多栏跨平台文件管理器（Lazarus/Free Pascal 构建），参数暴露极其详尽。
- **已核实的用户痛点 / Verified Pain Points**:
  1. **macOS Gatekeeper 安装门槛极高**：官网安装步骤明确要求用户打开终端手动执行 `xattr -dr com.apple.quarantine /Applications/peazip.app` 以绕过未公证/隔离报错，对非极客用户极不友好。
  2. **非原生 UI 违和感与弱访达集成**：跨平台控件与 macOS HIG 差异明显，缺乏深度原生 `FinderSync` 体验。

### 3.7 Archiver 4 / Archiver 5
- **Primary Sources**: [archiverapp.com](https://archiverapp.com/), [Archiver Formats](https://archiverapp.com/formats/)
- **招牌特性 / Signature Features**:
  - **高审美拖拽与预览工作流**：Mapache Softworks 出品，Setapp 用户好评率 97%；主打 *"Drag & Drop Delight"*、QuickLook 免解压预览、勾选按需解压、AES-256 加密、文件分卷/合并、自动解压后删除原包。
  - **Archiver 5 代际跃迁**：扩展至 Windows 跨平台，并在 macOS 上针对 macOS 26 (Tahoe) 的 Liquid Glass 视觉语言进行重构。
- **典型 UX 模式 / UX Patterns**: 极简大面积拖放画布 + 清晰的状态卡片 + 低干扰设置项，强调「开箱即用的愉悦感」。
- **已核实的用户痛点 / Verified Pain Points**:
  1. **系统版本与付费门槛**：Archiver 5 强依赖 macOS 26 (Tahoe)，且属于商业买断或 Setapp 订阅软件。
  2. **开发者级高级过滤与校验能力偏弱**：缺少面向程序员的 `.git` / `node_modules` / `.build` 智能剔除预设、CLI 自动化与吞吐量级完整性报告。

---

## 4. macOS 用户的五大核心痛点与市场空白 / Top 5 macOS User Pain Points & White Space

综合上述一手产品文档、更新日志与 GitHub 高赞 Issue，macOS 压缩工具市场存在五个尚未被同一款免费/自研原生工具同时解决的核心痛点：

1. **「简洁拖拽」与「免解压预览」割裂**：Keka 极简但没有免解压预览（`#100`）；The Unarchiver 免费但不能压缩也不能预览；想要预览 + 预设往往被迫为 BetterZip ($35) 或 Bandizip / Archiver 付费。
2. **跨平台交付污染与 CJK 乱码**：macOS 自带「归档实用工具」打包的 `.zip` 充斥 `.DS_Store`、`__MACOSX`、`._*`，发给 Windows/Linux 同事极其不专业；反向解压 Windows GBK/Shift-JIS 压缩包又频繁乱码。
3. **压缩包安全盲区（弱加密 + 炸包风险）**：许多工具对 ZIP 仍默认传统弱加密（ZipCrypto），且缺少解压前的**零提取完整性校验**与**炸包膨胀率（Archive Bomb）预警**。
4. **开发者打包低效**：前端/Swift/Rust/Python 开发者经常需要打包源码，却不得不手动剔除 `.git`、`node_modules`、`.build`、`DerivedData`、`__pycache__`、`target` 等巨型目录。
5. **macOS 原生合规性落差**：开源跨平台工具（如 PeaZip）存在 Gatekeeper 隔离弹窗、非原生 UI 和缺失沙盒合规 `FinderSync` 扩展的问题。

---

## 5. Oripack（折匣）v2.0 战略落地路线图 / Oripack v2.0 Adoption Roadmap

依托 Oripack **100% 净室 C17 + ARM64 NEON + Swift 6、零第三方库**的技术底座，v2.0 精准承接上述全部高价值空白：

### Phase 1: v2.0 核心引擎与生产力特性（本次发布落地）
| 模块 / Module | 对标竞品标杆 | Oripack v2.0 落地实现 | 关键差异化优势 |
|---|---|---|---|
| **零提取完整性校验** | Bandizip (Test) / BetterZip (SHA-256) | `OripackVerifier.verify(url:encoding:)` + CLI `test` + FinderSync「折匣：校验完整性」 | 不落盘逐项校验 CRC32/XXH64，实时输出校验耗时与 `MB/s` 吞吐量 |
| **AES-256-GCM 认证加密保险箱** | BetterZip / Bandizip / PeaZip | `OripackVault` (`.oriv` 魔数 `ORIVAULT`，Apple `CryptoKit` AES-256-GCM + HKDF/PBKDF2) | 零第三方依赖、硬件加速、认证防篡改、毫秒级错误密码检测 |
| **多卷分卷与自动合并** | Keka / BetterZip / Archiver | `OripackSplitter`（`10MB` / `25MB` / `100MB` / `700MB` / `4GB` 预设，`.001`.. 解压自动合并） | 覆盖邮件附件、网盘限额与 FAT32 4GB 限制，一键无感合并 |
| **开发者级智能过滤** | BetterZip (去 Mac 垃圾) + 开发者刚需 | `ArchiveExclusionPreset`（`macMetadata`、`vcs`、`buildArtifacts` + 自定义 Glob） | 直击程序员打包源码痛点，一键生成洁净跨平台包 |
| **命名预设与完成后动作** | BetterZip Presets / Keka Post-Actions | `OripackPreset`（5 大预设）+ `OripackPostAction`（访达显示/移至废纸篓/解压后删包） | 零学习成本，点击即用，覆盖 95% 日常与开发场景 |
| **炸包与健康度秒级分析** | Bandizip Smart Extract & 安全防护 | `OripackArchiveAnalyzer.analyze(url:)` + Explorer 预警横幅 | 解压前即时检测异常膨胀率（Archive Bomb）、加密状态与分卷特征 |
| **原生常驻与零干扰 UI** | Keka / Archiver 优雅度 + BetterZip 能力 | 原生 `NSStatusItem` 菜单栏图标 + 精简抗杂乱 SwiftUI 工作台 + 合规 `FinderSync` | 保留 `oripack://` 无闪窗体验，同时提供中英双语与深浅色架构级视觉 |

### Phase 2: v2.1+ 演进建议（基于本次调研的下一阶段高价值机会）
1. **原生 Quick Look 扩展（`QLPreviewProvider`）**：对标 BetterZip 与 MacZip，在访达选中 `.ori` / `.oriv` / `.zip` 按空格键即可免开主程序浏览内部目录与安全报告。
2. **macOS Keychain 集成密码库**：对标 BetterZip / Bandizip，利用 Apple 原生 `Security.framework` Keychain 托管常用 `.oriv` 密码与强密码生成器（仍保持零第三方依赖）。
3. **Spotlight Importer**：对标 BetterZip 6，让 macOS 聚焦搜索直接检索 `.ori` / `.zip` 内部文件名。
4. **原地增量更新（In-Place Archive Update）**：允许在免解压浏览器中直接向 `.ori` / `.zip` 拖拽追加或删除单个文件。

---

## 6. 未决项与核验说明 / Unresolved & Verification Notes

- **Bandizip for macOS 精确地区定价**：`https://en.bandisoft.com/bandizip.mac/buy/` 返回 HTTP 404（官网将购买入口跳转至 Paddle/App Store 区域结算页），故报告仅陈述其一手官网确认的「商业买断 + Bandizip 365 订阅 + 免费试用」模式，未臆造具体美元/人民币标价。
- **Archiver 5 定价细则**：官网首页提供 Download 与 Buy Now 入口并明确标注 Setapp 97% 好评及 macOS 26 (Tahoe) 系统要求，具体单机买断价随地区与升级政策浮动，未在报告中硬编码数字。
- **MacZip (eZip) 源码与后续路线图**：MacZip 为闭源软件且官网最后更新记录为 `v2.4 (2024/02/01)`，其未来是否跟进 macOS 26 尚无公开声明。

---

## 7. 一手参考来源 / Primary Sources & Citations

1. **Keka Official Website**: [https://www.keka.io/en/](https://www.keka.io/en/) (v1.6.8, formats, AES-256/Zip 2.0, Dock workflow)
2. **Keka GitHub Repository & Issues**: [https://github.com/aonez/Keka](https://github.com/aonez/Keka) (`#100`, `#120`, `#292`, `#362`, `#932`, `#1074`)
3. **BetterZip 6 Official Website**: [https://macitbetter.com/](https://macitbetter.com/) (v6.0 features, $35 pricing, Finder views, AES-256, SHA-256, Presets)
4. **BetterZip Quick Look Extension**: [https://macitbetter.com/BetterZip-Quick-Look-Generator/](https://macitbetter.com/BetterZip-Quick-Look-Generator/)
5. **Bandizip for macOS Official Website**: [https://en.bandisoft.com/bandizip.mac/](https://en.bandisoft.com/bandizip.mac/) (multi-core benchmark claim, formats, Password Manager, Repair, Integrity Test)
6. **Bandizip for macOS Version History**: [https://en.bandisoft.com/bandizip.mac/history/](https://en.bandisoft.com/bandizip.mac/history/) (v7.40 checksums, v7.38/v7.39 security fixes & password recovery)
7. **The Unarchiver Official Website**: [https://theunarchiver.com/](https://theunarchiver.com/) (v4.3.9, free license, format matrix, non-Latin character support)
8. **MacZip (eZip) Official Website**: [https://ezip.awehunt.com/](https://ezip.awehunt.com/) (v2.4, zero-extract preview, Quick Look, bulk encryption, QSpace/Qmenu integration)
9. **PeaZip Official & macOS Pages**: [https://peazip.github.io/](https://peazip.github.io/) & [https://peazip.github.io/peazip-macos.html](https://peazip.github.io/peazip-macos.html) (v11.5.0, LGPL-3.0, Apple Silicon/Intel, `xattr -dr com.apple.quarantine` install step)
10. **PeaZip GitHub Repository**: [https://github.com/peazip/PeaZip](https://github.com/peazip/PeaZip)
11. **Archiver 5 (Archiver 4 successor) Official Website & Formats**: [https://archiverapp.com/](https://archiverapp.com/) & [https://archiverapp.com/formats/](https://archiverapp.com/formats/) (Mapache Softworks, Setapp 97%, QuickLook preview, AES-256, macOS 26 Tahoe)

# 更新日志 (Changelog)

## [2.4.0] - 2026-12-24
- 版本维护与性能优化


## [2.3.1] - 2026-12-24
- 版本维护与性能优化


## [2.3.0] - 2026-12-24
- 版本维护与性能优化


## [2.2.0] - 2026-12-24
- 版本维护与性能优化


## [2.1.0] - 2026-12-24
- 版本维护与性能优化


## [2.0.1] - 2026-12-24
- feat(finder): add Finder top-right toolbar button and default extract to same-name subfolder


## [2.0.0] - 2026-12-24
### 新增
- **AES-256-GCM 认证加密保险箱（`.oriv`）**：基于 Apple 系统原生 `CryptoKit`（CSPRNG 随机盐 + PBKDF2-HMAC-SHA256 + `HKDF<SHA256>` + `AES.GCM` 32B 头部 AAD），支持密码错误与数据篡改检测，免解压浏览器支持内存解锁浏览。
- **零解压完整性校验（`OripackVerifier`）**：无需写入磁盘即可并行校验 `.zip` / `.ori` / `.tar.*` / `.oriv` 的 CRC32/XXH64 与数据流完整性，实时输出校验条目数与吞吐量（MB/s）。
- **分卷压缩与自动合并（`OripackSplitter`）**：支持 `10MB` / `25MB` / `100MB` / `700MB` / `4GB` 预设及自定义大小流式分卷（`.001`、`.002`…），解压与校验自动识别并重组 `.001` 分卷。
- **智能排除过滤（`ArchiveExclusionFilter`）**：内置 Mac 元数据（`.DS_Store` / `__MACOSX` / `._*`）、版本控制（`.git` / `.svn`）、构建产物（`node_modules` / `.build` / `DerivedData` / `__pycache__` / `target`）三大预设及自定义通配符规则，支持目录早期剪枝。
- **一键命名预设与完成后动作**：新增五大预设（极速 `.ori` / 极致 `.ori` / 跨平台 `.zip` / 源码清理包 / 加密私密包 `.oriv`）及完成后动作（在访达中显示 / 移至废纸篓 / 解压后删除原包）。
- **压缩包健康分析与炸包预警（`OripackArchiveAnalyzer`）**：零解压检测压缩比异常（Archive Bomb）、路径穿越风险、加密/分卷状态及传统 CJK/GBK 编码。
- **原生菜单栏常驻入口（`NSStatusItem`）**：状态栏快捷打开工作台、快速压缩、快速解压与校验完整性，保留无窗口闪烁的 Headless `oripack://` 后台执行体验。
- **CLI 与访达扩展全面升级**：`OripackCLI` 新增 `test` / `analyze` / `split` / `join` / `encrypt` / `decrypt` 命令；访达右键扩展新增「折匣：校验完整性」与预设子菜单。
- **macOS 建筑感 UI/UX 全面重塑**：瓷白/铝灰浅色模式与深墨岩深色模式，单一钴靛蓝强调色、等宽数字（`tabular-nums`）与中英文实时切换。

## [1.1.0] - 2026-12-24
### 新增
- **原生访达右键菜单（FinderSync 扩展）**：选中文件或文件夹右键直接「压缩为 .zip」「极速压缩为 .ori」及更多格式；选中压缩包右键「直接解压到当前目录」「解压到独立文件夹」或「免解压预览」，全程无弹窗后台极速完成并发送系统通知。
- **Finder 快速操作（Quick Actions）**：同步安装 `~/Library/Services/折匣 - *.workflow`，并在系统「服务」菜单注册原生 `NSServices`。
- **Headless 无界面 CLI (`OripackCLI`)**：提供 `extract` / `compress` / `auto` / `version` 命令，复用纯自研 C17 + ARM64 NEON 并行核心。
- **自动版本管理体系**：新增 `VERSION` 单一事实源、`scripts/version.sh`（自动同步 `OripackVersion.swift`、递增 SemVer、生成 `CHANGELOG.md`、Git Tag 自动化）及 `package_app.sh --bump` 一键发版。

## [1.0.0] - 2026-12-24
### 初始发布
- 100% 纯自研 C17 + ARM64 NEON 压缩/解压核心（`OriLZ4`、`OriDeflate`/`OriGzip`、`OriZ` tANS、`OriBWT`、`XXH64`/`CRC32`）。
- 完整支持 `.ori` 并行随机访问容器、`.zip`（含 ZIP64 与 CJK 编码自适应）、`.tar.*`（POSIX ustar + PAX UTF-8）。
- 原生 SwiftUI 液态玻璃中文工作台，支持零解压目录浏览、实时多核压测实验室与自动清理 Mac 隐藏元数据。

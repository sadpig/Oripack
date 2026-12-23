# 更新日志 (Changelog)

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

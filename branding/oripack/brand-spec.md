# Oripack（折匣）品牌视觉规范

## 1. 品牌基础信息
- **英文名称**：`Oripack`（*Origami* + *Pack*）
- **中文名称**：`折匣`
- **品牌标语**：
  - 中文：`优雅折叠，瞬间归档`
  - 英文：`Fold files, effortlessly.`
- **建议 Bundle Identifier**：`com.oripack.app`（XPC Worker: `com.oripack.app.worker`，Quick Look: `com.oripack.app.quicklook`，Finder Sync: `com.oripack.app.finder`）

---

## 2. 色彩系统（Liquid Glass Optical Tokens）

| Token 名称 | Hex 色值 | 用途说明 |
| :--- | :--- | :--- |
| `oripack-sapphire` | `#2563EB` | 主品牌色、主操作按钮、折纸左上方光学面板 |
| `oripack-cyan` | `#06B6D4` | 辅助高光、进度条渐变终点、冰川青折射面 |
| `oripack-indigo` | `#3730A3` | 深邃暗部折射面、夜间模式强调底色 |
| `oripack-silver` | `#CBD5E1` | 中心金属折痕扣、玻璃高光描边（Specular Rim） |
| `oripack-slate-900` | `#0F172A` | 深色模式画布背景、主标题文字（浅色模式下） |
| `oripack-slate-50` | `#F8FAFC` | 浅色模式画布背景、卡片表面 |

---

## 3. 字体规范（Apple Native Typography）
- **品牌展示 / 标题**：`SF Pro Display`（Semibold / Bold，紧凑字距 `-0.02em`）
- **正文 / 控件标签**：`SF Pro Text`（Regular / Medium）
- **文件大小 / 压缩率 / SHA-256 校验值**：`SF Mono`（Tabular Figures 等宽数字，确保列表对齐）

---

## 4. macOS 图标与资产清单

| 资产文件 | 尺寸 / 规格 | 用途与 HIG 规范说明 |
| :--- | :--- | :--- |
| `Oripack_AppIcon_1024.png` | `1024×1024` RGBA | 主视觉母版；内含 `824×824` 连续曲率圆角矩形（Squircle）与苹果标准投影 |
| `Oripack.icns` | 多分辨率合集 | 通过 `iconutil -c icns` 编译，供通用 macOS App 包使用 |
| `AppIcon.appiconset/` | `16`–`512@2x`（10 张）+ `Contents.json` | 直接拖入 Xcode `Assets.xcassets` 即可生效 |
| `oripack-mark.svg` | `256×256` 矢量 | 去掉外框的纯六边形折纸徽标，用于关于页面、官网 Hero、引导页 |
| `oripack-menubar-template.svg` | `36×36` 矢量 | 菜单栏单色线稿矢量源 |
| `oripack-menubar-template.png` / `@2x.png` | `18×18` / `36×36` RGBA | 纯黑透明底模板图（SwiftUI/AppKit 设置 `isTemplate = true` 自动适配深浅菜单栏） |

# ADR-017  菜单只放每天用的，宽度固定

2026-12-19 · 启用

## 决定

- **第一层只放每天用的**：状态、开始听写、复制上一段、语言、字形、输出、热词，当前值在右边。设一次就不动的收进 Overlay、Shortcuts、Advanced。任何设置最多往下两层。
- **菜单不随状态变宽**：菜单的宽度等于最长的一行，所以状态行只用短句，完整原因放在它的提示文字和 Advanced 的 Diagnostics 里，那里超过 36 个字符也截断。右侧的值放不下就不显示。
- **每个选项下面一句话说明作用**（`MenuOption.menuDetail`），不用另外的提示行。
- **不起作用的项目是灰的**：菜单统一用 `NSMenu(items:)` 建，它关掉 AppKit 的自动启用。自动启用会把设成灰的项目重新点亮。
- **缺权限时在第一层提示**，给齐之后只在 Advanced 里。
- **菜单栏图标叠字显示当前设置**。右上角为 `A`／`中`／`EN`。仅在 Auto 或中文优先且指定字形时，右下角显示 `简`／`繁`。English 或 As Recognized 不显示字形。
- **`Copy Last Transcript` 不显示内容**，只能复制。退出时清除菜单使用的内存副本。剪贴板与[诊断日志](../../README.md#privacy)另行保留。

图标只放在第一层：子菜单里那一列是勾选标记，混着放文字对不齐。macOS 27 默认隐藏菜单图标，所以明确要求显示（`preferredImageVisibility`）。右侧的值用制表位对齐的灰字，不用 `NSMenuItemBadge`：带子菜单的项目上，标签会和箭头重叠（macOS 27.2 实测）。

## 来源

- [Apple: NSMenu.autoenablesItems](https://developer.apple.com/documentation/appkit/nsmenu/autoenablesitems)
- macOS 27 SDK 的 `NSMenuItem.h`，`image` 和 `preferredImageVisibility` 的说明

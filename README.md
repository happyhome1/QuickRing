# QuickRing 光圈

在 Windows 上按 **Ctrl + Alt + Q**，在 Mac 上按 **⌃⌥Q**。记一条待办，收下一段灵感，或复制一条常用提示词。再按一次，回到刚才的工作。

| 系统 | 下载 | 开始使用 |
| --- | --- | --- |
| Windows 10 / 11 · Intel 或 AMD 64 位 | [0.3.0 x64 ZIP](https://github.com/happyhome1/QuickRing/releases/download/v0.3.0/QuickRing-0.3.0-Windows-x64.zip) | [Windows 使用说明](docs/Windows使用说明.md) |
| Windows · ARM 64 位 | [0.3.0 ARM64 ZIP](https://github.com/happyhome1/QuickRing/releases/download/v0.3.0/QuickRing-0.3.0-Windows-ARM64.zip) | [在 Windows 上校验文件](docs/Windows使用说明.md#第一次打开) |
| macOS 14 及以上 · Apple 芯片 | [0.2.0 下载页](https://github.com/happyhome1/QuickRing/releases/tag/v0.2.0) | [macOS 使用说明](docs/使用说明.md) |

Windows 版未进行代码签名。下载后请先与[发布页的 SHA-256](https://github.com/happyhome1/QuickRing/releases/download/v0.3.0/SHA256SUMS.txt) 核对。x64 已在 Windows 真机运行，ARM64 只完成了交叉构建与静态检查。[查看验证范围](docs/Windows验收记录.md)

![用光圈查看今天的待办和跨日安排，图中为示例空间](docs/images/overview.png)

## 第一次打开

选「试用示例」就能试一遍，不需要账号、笔记库或日历权限。想从空白清单开始，点顶部的空间名，切到「个人空间」。

| 想做什么 | 试试这样操作 |
| --- | --- |
| 记下一段工作时间 | 在「我的待办」输入 `23:30-01:00 剪辑夜景片段`，回车后会显示结束时间在次日。 |
| 先记灵感，晚点安排 | 在「快速收录」写下想法，补充标签或来源。点「转待办」后仍能找到原文。 |
| 找回参考资料 | 在「收藏」里保存网页或选择本机文档，按关键词、别名和标签查找。 |
| 复用提示词 | 在「技能」中搜索标题，按回车复制正文。内置 12 条，支持添加自己的 Markdown 文件。 |

## 自己决定写到哪里

- **本机**　个人空间和示例空间各自保存。没有接入外部服务也能使用上面的功能。
- **Obsidian**　只选仓库里的 `QuickRing` 文件夹。切到这个空间后，保存会直接写入 Markdown。仓库已有的同步工具也可能传输这些文件。
- **日历**　两端都可单独选择飞书日历。macOS 支持 Apple 日历直连，Windows 可导出单条 `.ics` 文件供手动导入。保存、勾选完成和改期都不会自动发送。要创建、更新或撤销日程，请从那条待办进入日历面板，在系统窗口确认。Google 日历直连尚未开放。
- **跨平台**　两端共用 QuickRing Markdown 格式。文件传输由用户已有的同步工具负责。草稿、最近移除、登录与日历回执分别保存在各端。建议固定一端管理同一条远程日程。

![macOS 版可以把已保存的待办分别发送到两个日历，图中为虚构账号](docs/images/sync-task.png)

## Windows

在 [Windows 发布页](https://github.com/happyhome1/QuickRing/releases/tag/v0.3.0) 选择与系统架构匹配的 ZIP。全部解压后，双击 `QuickRing.exe`。应用使用 Microsoft Edge WebView2 运行时。首次启动与飞书配置见 [Windows 使用说明](docs/Windows使用说明.md)。

![Windows 日历面板的离线测试画面，使用虚构账号，支持导出 .ics 和单独选择飞书](docs/images/windows-calendar.png)

从源码构建需要 Go 1.26 或更新版本、Node.js 20 或更新版本和 npm。以下命令可以在 Windows PowerShell 或 macOS 终端中运行。

```sh
npm ci --ignore-scripts --no-audit --no-fund
npm run build:windows
```

在 `output/Windows-0.3.0/` 中可找到 2 个 ZIP、使用说明和校验值。运行 `npm run test:windows` 另需 Google Chrome。跨平台构建不会启动 Windows 程序，原生验收方法见[开发与验证](docs/开发与验证.md)。

## macOS

0.2.0 提供 **Apple 芯片、macOS 14 及以上** 的 ZIP。下载版使用本地临时签名，未经 Apple 公证。安装前请看[校验与首次打开说明](docs/使用说明.md#安装)。

从源码构建需安装 Swift 命令行工具、Node.js 20 或更高版本、npm 和 Python 3。进入项目目录后执行以下命令。

```sh
npm ci --ignore-scripts --no-audit --no-fund
npm run build
open output/macOS-0.2/QuickRing.app
```

运行 `npm test` 还需要本机装有 Google Chrome。详见[测试覆盖与限制](docs/开发与验证.md)。

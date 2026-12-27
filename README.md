# QuickRing 光圈 · Windows 试用版

在 Windows 上按 **Ctrl + Alt + Q**，在 Mac 上按 **⌃⌥Q**。记一条待办，收下一段灵感，或复制一条常用提示词。再按一次，回到刚才的工作。

**0.4.0 Beta 1** 支持已映射的 NAS、三档悬浮球和跨分类标签检索。试用版单独保存本机资料。切换版本请先从托盘退出原程序。需要正式版可下载 [Windows 0.3.0](https://github.com/happyhome1/QuickRing/releases/tag/v0.3.0)。

| 系统 | 下载 | 开始使用 |
| --- | --- | --- |
| Windows 10 / 11 · Intel 或 AMD 64 位 | [0.4.0-beta.1 x64 ZIP](https://github.com/happyhome1/QuickRing/releases/download/v0.4.0-beta.1/QuickRing-0.4.0-beta.1-Windows-x64.zip) | [Windows 使用说明](docs/Windows使用说明.md) |
| Windows · ARM 64 位 | [0.4.0-beta.1 ARM64 ZIP](https://github.com/happyhome1/QuickRing/releases/download/v0.4.0-beta.1/QuickRing-0.4.0-beta.1-Windows-ARM64.zip) | [在 Windows 上校验文件](docs/Windows使用说明.md#第一次打开) |
| macOS 14 及以上 · Apple 芯片 | [0.2.0 下载页](https://github.com/happyhome1/QuickRing/releases/tag/v0.2.0) | [macOS 使用说明](docs/使用说明.md) |

Windows 版未进行代码签名。下载后请先与[发布页的 SHA-256](https://github.com/happyhome1/QuickRing/releases/download/v0.4.0-beta.1/SHA256SUMS.txt) 核对。x64 已在 Windows 真机运行，ARM64 只完成了交叉构建与静态检查。[查看验证范围](docs/Windows验收记录.md)

![Windows 试用版的搜索和标签。截图使用独立的示例空间。](docs/images/windows-search.png)

## 第一次打开

选「试用示例」就能试一遍，不需要账号、笔记库或日历权限。想从空白清单开始，点顶部的空间名，切到「个人空间」。

| 想做什么 | 试试这样操作 |
| --- | --- |
| 记下一段工作时间 | 在「我的待办」输入 `23:30-01:00 剪辑夜景片段 #春季短片 #剪辑`，回车后会显示结束时间在次日。 |
| 先记灵感，晚点安排 | 在「快速收录」写下想法，补充标签或来源。点「转待办」后保留标签和原文链接。 |
| 找回参考资料 | 在 Windows 试用版内按 `Ctrl + K`，输入 `剪辑 #春季短片`，同时查待办、收录、收藏和技能标题。点「全部标签」查看使用次数。 |
| 集中整理 | 搜索里选「未打标」补标。点击收录或收藏详情中的标签，可找回同一主题的其他内容。 |
| 复用提示词 | 在「技能」中搜索标题，按回车复制正文。内置 12 条，支持添加自己的 Markdown 文件。 |

## 自己决定写到哪里

- **本机**　个人空间和示例空间各自保存。没有接入外部服务也能使用上面的功能。
- **Obsidian**　选择仓库中的 `QuickRing` 文件夹。Windows 试用版也可选父目录，确认后创建缺少的文件夹。切到这个空间后，保存会直接写入 Markdown。仓库已有的同步工具也可能传输这些文件。
- **日历**　两端都可单独选择飞书日历。macOS 支持 Apple 日历直连，Windows 可导出单条 `.ics` 文件供手动导入。保存、勾选完成和改期都不会自动发送。要创建、更新或撤销日程，请从那条待办进入日历面板，在系统窗口确认。Google 日历直连尚未开放。
- **跨平台**　两端共用 QuickRing Markdown 格式。文件传输由用户已有的同步工具负责。草稿、最近移除、登录与日历回执分别保存在各端。建议固定一端管理同一条远程日程。

![macOS 版可以把已保存的待办分别发送到两个日历，图中为虚构账号](docs/images/sync-task.png)

## Windows

在 [Windows 发布页](https://github.com/happyhome1/QuickRing/releases/tag/v0.4.0-beta.1) 选择与系统架构匹配的 ZIP。全部解压后，双击 `QuickRing.exe`。应用使用 Microsoft Edge WebView2 运行时。首次启动与飞书配置见 [Windows 使用说明](docs/Windows使用说明.md)。

### 映射盘读写检查

1. 用同一个 Windows 用户在资源管理器打开映射盘。按普通权限运行光圈，按 `Ctrl + Alt + Q` 唤起，再按 `Ctrl + ,` 打开偏好设置。
2. 在「Obsidian → 选择目录」先选一个允许测试的空文件夹。确认后会创建 `QuickRing` 和分类目录。点「检测读写」并单独确认，应用会在「待办」中用随机临时文件检查新建、修改、读回和清理。
3. 检查通过并备份后，点「更换目录」选择真实仓库，例如 `Z:\笔记` 或 `Z:\笔记\QuickRing`。不同目录权限可能不同。选中仓库后，保存会直接改动其中的 Markdown。

| 已连接时，点「检测读写」 | 暂停时，恢复原映射再点「重新连接」 |
| --- | --- |
| ![测试空间中，偏好设置的 NAS 已连接行有检测读写和刷新按钮](docs/images/windows-nas.png) | ![模拟掉线后显示重新连接和继续草稿](docs/images/windows-nas-offline.png) |

上图取自模拟共享环境。断线时草稿保留在本机，重连后仍需手动提交。如果写入途中发生断线，请先核对目标文件。各 NAS 的协议、权限及文件编号实现会有差异，详见[接入与恢复](docs/Windows使用说明.md#映射盘与-nas)。

### 悬浮球

默认可见直径约 44 个逻辑像素。在「偏好设置 → 悬浮球大小」还可选 36 或 52。数字显示今天和此前的未完成数，红点提示紧急待办，右键可查看准确数量。下图由原生绘制代码按 200% 缩放生成，展示雾白、夜蓝两套外观。

![Windows 悬浮球在不同数量和外观下的示意](docs/images/windows-orbs.png)

### 版本切换与构建

试用版有独立的本机目录，不自动导入正式版设置、草稿和日历回执。选择同一笔记库会读写同一批 Markdown。请避免从两个版本重复发送同一日程。

从源码构建需要 Go 1.26 或更新版本、Node.js 20 或更新版本和 npm。以下命令可以在 Windows PowerShell 或 macOS 终端中运行。

```sh
npm ci --ignore-scripts --no-audit --no-fund
npm run build:windows
```

在 `output/Windows-0.4.0-beta.1/` 中可找到 2 个 ZIP、使用说明和校验值。运行 `npm run test:windows` 另需 Google Chrome。跨平台构建不会启动 Windows 程序，原生验收方法见[开发与验证](docs/开发与验证.md)。

## macOS

0.2.0 提供 **Apple 芯片、macOS 14 及以上** 的 ZIP。下载版使用本地临时签名，未经 Apple 公证。安装前请看[校验与首次打开说明](docs/使用说明.md#安装)。

从源码构建需安装 Swift 命令行工具、Node.js 20 或更高版本、npm 和 Python 3。进入项目目录后执行以下命令。

```sh
npm ci --ignore-scripts --no-audit --no-fund
npm run build
open output/macOS-0.2/QuickRing.app
```

运行 `npm test` 还需要本机装有 Google Chrome。详见[测试覆盖与限制](docs/开发与验证.md)。

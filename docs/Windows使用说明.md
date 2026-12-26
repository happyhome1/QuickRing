# QuickRing 光圈 · Windows 使用说明

在任意应用中按 **Ctrl + Alt + Q** 展开光圈。试着输入 `23:30-01:00 整理拍摄素材`，回车后，光圈会把结束时间放在第二天。再按一次快捷键即可收起。

## 第一次打开

1. 进入 Windows「设置 → 系统 → 系统信息」查看系统类型。Intel、AMD 的 64 位电脑选 **x64**，ARM 电脑选 **ARM64**。本版面向 Windows 10 / 11 的 64 位系统。
2. 在 [0.3.0 下载页](https://github.com/happyhome1/QuickRing/releases/tag/v0.3.0) 下载对应架构的 ZIP 和 `SHA256SUMS.txt`。核对 SHA-256 后选择「全部解压」，双击 `QuickRing.exe`。应用使用当前用户权限运行，不需要管理员权限，不会设置开机启动。标有 Source code 的压缩包供开发者使用。
3. 先选「试用示例」。三种资料空间各自保存内容。想开始正式记录，点左上面板的空间名，选择「个人空间」。如果想直接接入笔记库，请先阅读下方的 Obsidian 部分。

光圈使用 [Microsoft Edge WebView2 运行时](https://developer.microsoft.com/microsoft-edge/webview2/)。若提示缺少运行时，可从微软下载 Evergreen 版本后再试。本版没有 Windows 代码签名，系统可能提示发布者未知。请先核对下载来源与哈希，保留系统安全防护。公司设备请遵循组织的软件安装要求。

下载后，在下载目录打开 PowerShell 运行以下命令，核对第一列摘要。ARM64 用户把文件名换成对应的版本。若两处摘要不一致，请停止运行并重新下载。

```powershell
Get-FileHash .\QuickRing-0.3.0-Windows-x64.zip -Algorithm SHA256
Get-Content .\SHA256SUMS.txt
```

## 快捷键与悬浮球

| 操作 | 按键或入口 |
| --- | --- |
| 展开或收起 | `Ctrl + Alt + Q`，也可以点系统托盘的光圈图标 |
| 轮盘六个入口 | `Ctrl + 1` 待办，`Ctrl + 2` 收藏，`Ctrl + 3` 新建，`Ctrl + 4` 快速收录，`Ctrl + 5` 技能，`Ctrl + 6` 历史 |
| 打开偏好设置 | `Ctrl + ,` 或上方的设置按钮 |
| 提交当前表单 | `Ctrl + Enter`。一句待办直接按 `Enter` 即可 |
| 返回或收起 | `Esc`。在子页面先返回，回到主页面后收起 |
| 完全退出 | 右键托盘图标或悬浮球，选择「退出光圈」 |

若快捷键已被占用，到「偏好设置 → 全局快捷键」换一个组合。收起时可显示悬浮球，蓝色数字为未完成数，红色数字为紧急数。拖动悬浮球可调整屏幕位置。偏好设置里还可以关闭悬浮球、降低轮盘动效或改用夜蓝外观。

## 用它做什么

- **我的待办**　输入「9:15 联系摄影师」会安排半小时。输入「23:30-01:00 剪辑」会跨到次日。在详细编辑中可以指定时区、起止日期和全天范围。遇到夏令时重复时刻，按提示选择 UTC 偏移。
- **快速收录**　先写几行正文，按需加标签与来源。「转待办」会保留对应的原文链接。没提交的草稿可以在偏好设置中找回。
- **收藏与历史**　可以保存网页、普通文档和媒体，按标题、别名与标签查找。换到另一台电脑后，本机文档需要重新选择。网址、文档路径或备注可能含个人信息，放进共享仓库前请核对。
- **技能**　内置 12 份可复制的提示词。也可以在「调度提示词」文件夹放入自己的 Markdown。光圈只复制正文，不会执行提示词中的命令。
- **收工回顾**　可以开启每天首次唤起先看待办、指定时间的收工提示。收工提示需要光圈保持运行，通知显示还取决于 Windows 设置。

## 接入 Obsidian

1. 请先备份仓库。在 Obsidian 仓库中创建或找到 `QuickRing` 子文件夹，确保所需文件已完整保存在本地。第一次试用也可以选一个空的测试仓库。
2. 到「偏好设置 → Obsidian → 选择目录」，选中 **QuickRing 子文件夹本身**。核对系统对话框里的路径、可读记录数和准备创建的子目录。
3. 确认后，光圈使用其中的「待办」「快速收录」「收藏」「调度提示词」四个目录。切换到 Obsidian 空间后，保存会直接写入 Markdown。选回个人空间时不会迁移原有文件。断开连接也不会删除原文件。

光圈读取符合 QuickRing 格式的记录和提示词。普通笔记、不能安全处理的属性、同编号副本、链接与未落地的占位文件可能被跳过。可从偏好设置重新载入，或查看本机保留的历史原稿。请在本机磁盘上使用，避免映射网络盘、目录联接和正在被其他程序改写的文件。

**Mac 和 Windows 共用仓库**时，请先等一端保存并由你已有的同步工具传输完成，再在另一端展开光圈或点「重新载入」。光圈本身不提供文件传输服务。已有的 Obsidian Sync、OneDrive 等工具可能在保存后传输笔记。日历关联、登录与草稿各自保存在本机。建议同一条日程固定在一台设备上管理，避免两端分别创建重复事件。

## 日历由你逐条确认

只有保存过的定时或全天待办可以创建日程。点击该条待办旁的日历图标查看预览。完成待办、改期、移除笔记、切换资料空间或启动应用都不会自动发送日程。示例空间不允许发送。

**导出 .ics**　选择一个新文件名保存单条日程，再自行导入支持 iCalendar 的应用，例如 Apple 日历或 Outlook。文件包含标题、时间、标识和日历格式所需信息，不包含笔记正文、文件路径或标签。重复导入可能创建副本。导出文件不会跟随后续修改自动更新。Windows 版暂不直连 Apple 或 Google 日历。

**飞书**　需要另行配置这台 Windows 电脑上的官方 CLI。配置好后，在「偏好设置 → 管理日历 → 连接飞书」选择可写目标。选择目标时不会发送待办。每次创建、更新或撤销都要在系统窗口确认账号、日历、标题和时间。确认框默认选择「否」。如果结果不明，先点「核对结果」。它只读相关日程，不会补发。若仍无法确认，请先在飞书核对原事件。

### 可选的飞书配置

1. 从 [飞书官方 CLI v1.0.102](https://github.com/larksuite/cli/releases/tag/v1.0.102) 获取同架构的 Windows ZIP。x64 对应 `windows-amd64`，ARM64 对应 `windows-arm64`。本版只识别下表对应的官方可执行文件。安装其他版本时请保留原工具，单独放置光圈使用的版本。
2. 按 `Win + R`，输入 `%LOCALAPPDATA%\QuickRing`，创建 `Tools` 文件夹，把解压得到的 `lark-cli.exe` 放进去。光圈也可读取 `%USERPROFILE%\.local\bin\lark-cli.exe`。请在执行前使用 PowerShell 核对解压后 EXE 的摘要。
3. 按[官方配置说明](https://github.com/larksuite/cli)设置个人应用并登录。已有有效配置时跳过 `config init`。企业租户可能需要管理员开通权限。应用密钥和授权码只在官方工具内处理，无需写入笔记、提交到仓库或发给其他人。

| 架构 | `lark-cli.exe` 的 SHA-256 |
| --- | --- |
| x64 | `3bb5daa8a0a0da937ce03640ccb46150124f6eb01657df43c83c112d07a0766a` |
| ARM64 | `10ed734e3f990b43bcedd1e1137ab91e373ab00757ff6535d71eac4b8cc23ae1` |

```powershell
$cli = Join-Path $env:LOCALAPPDATA 'QuickRing\Tools\lark-cli.exe'
Get-FileHash $cli -Algorithm SHA256
```

确认摘要一致后，再按需执行以下命令。登录时只请求日历所需权限和离线授权。

```powershell
& $cli config init
& $cli auth login --scope "calendar:calendar:read calendar:calendar.event:read calendar:calendar.event:create calendar:calendar.event:update calendar:calendar.event:delete offline_access"
```

断开目标只清除光圈中的选择，不删除飞书日程，也不注销 CLI。Mac 上的飞书授权不会自动迁移到 Windows。

## 本机数据与排查

- **备份**　先退出应用，备份 `%LOCALAPPDATA%\QuickRing` 中的 `settings.json`、`personal`、`example`、`vault-…` 目录，以及实际的 Obsidian 仓库。`Versions` 保存旧稿，`RecentlyRemoved` 保存最近移除的记录，`Calendar` 保存本机日历关联。仅复制 Markdown 无法恢复关联。本机数据没有额外的应用层加密，请避免公开分享整个数据目录。
- **升级**　先退出应用，解压新版本后运行。删除程序文件不会清除个人资料。若需移除全部本机资料，请先备份并核对目录。原始 Obsidian 仓库和飞书日程需单独管理。
- **离线自检**　在程序目录打开 PowerShell，执行下方命令。自检会等待 WebView2 退出并清理临时空间，可能要花几秒钟。返回 `0` 代表自检通过。自检不访问个人仓库、真实日历、剪贴板或全局快捷键。失败时请核对系统架构和 WebView2 运行时。

```powershell
$check = Start-Process -FilePath .\QuickRing.exe -ArgumentList '--self-test' -Wait -PassThru
$check.ExitCode
```

## 灵感与致谢

QuickRing 的灵感来自「Renee AI交流群」里的一次讨论。感谢 Renee 社群的启发。

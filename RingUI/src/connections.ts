type Provider = "feishu" | "apple" | "google"
type Destination = { service: Provider; key: string; label: string; account: string }
type CalendarChoice = Destination & {
  connected: boolean
  bound?: boolean
  pending?: boolean
  last?: string
  lastPeriod?: string
  lastTitle?: string
  action?: "local" | "same" | "create" | "update" | "check"
}
type SyncPreview = { targets: CalendarChoice[]; title: string; period: string; eligible: boolean }
const providers = { feishu: "飞书", apple: "Apple 日历", google: "Google 日历" }

async function reconnectNAS() {
  if (meta.space !== "vault" || !meta.vault.network) return
  await exclusive(async () => {
    await flushDrafts()
    const initial = meta.vault.initial
    const answer = await rpc<{ skipped: number }>("rescan")
    if (initial) await go({ view: meta.prefs.home })
    else await reloadPage()
    notifyUser(
      answer.skipped ? "NAS 已连接，跳过 " + answer.skipped + " 项" : "NAS 已重新载入，草稿需手动保存"
    )
  })
}
function changeVault(action: "pick" | "unlink") {
  return exclusive(async () => {
    await flushDrafts()
    const next = await rpc<{ drafts: Record<string, string>; cancelled?: boolean }>("vault." + action)
    if (next.cancelled) return
    loadDrafts(next.drafts)
    skillScroll = skillIndex = 0
    await go({ view: meta.prefs.home })
    notifyUser(action === "pick" ? "已连接 Obsidian · " + meta.vault.label : "已断开，原文件保留")
  })
}
function noteButton(row: Row) {
  return btn("在 Obsidian 打开", "plain open-note", () => rpc("vault.note", idOf(row)), "out")
}
function openSchedule(row: Row) {
  if (drafts.taskEdit?.id === row.id) return notifyUser("请先保存或放弃这条待办的修改，再同步日历。")
  return go({ view: "schedule", ...idOf(row) }, true)
}
function targetLabel(target: Destination) {
  return target.account + " / " + target.label
}
function connectionHead(choice: CalendarChoice) {
  const title = box("row", make("strong", "", providers[choice.service]))
  if (choice.connected) title.append(label("已选择", "chip connected"))
  const detail = choice.connected
    ? targetLabel(choice)
    : choice.service === "google"
      ? "稍后配置授权"
      : "未选择日历"
  return box("calendar-account", title, label(detail, "hint"))
}
function calendarHint(message: string) {
  const hint = make("p", "hint calendar-hint", message)
  hint.setAttribute("role", "status")
  return hint
}
async function drawCalendars(token: number) {
  heading("日历连接", "手动同步")
  const { targets } = await rpc<SyncPreview>("calendar.info")
  if (token !== renderToken) return
  const area = scrollBox("connections")
  area.append(calendarHint("连接只获取可写日历。保存待办后，点日历图标选择要发送的那一条。"))
  for (const target of targets) {
    const service = target.service
    const row = box("row", connectionHead(target), box("spacer"))
    const block = box("calendar-group", row)
    area.append(block)
    if (service === "google") continue
    const list = box("calendar-options")
    block.append(list)
    const choose = (destination: Destination) =>
      exclusive(async () => {
        await rpc("calendar.select", { service, key: destination.key })
        await reloadPage()
        notifyUser("已选择 " + destination.label + "，未发送日程")
      })
    const connect = () =>
      exclusive(async () => {
        list.replaceChildren(
          calendarHint(
            service === "apple"
              ? "正在读取系统日历，请留意权限提示…"
              : isWindows
                ? "正在通过官方 lark-cli 读取可写日历…"
                : "正在连接飞书，授权过期时请在浏览器中确认…"
          )
        )
        try {
          const { choices } = await rpc<{ choices: Destination[] }>("calendar.connect", { service })
          if (token !== renderToken) return
          list.replaceChildren(calendarHint("选择日历 · " + choices.length + " 个可写"))
          for (const option of choices) {
            const b = btn("", "calendar-option", () => choose(option))
            const selected = target.connected && option.key === target.key
            b.append(
              box("calendar-account", label(option.label, "strong"), label(option.account, "hint")),
              label(selected ? "已选" : "选择", "option-action")
            )
            list.append(pressed(b, selected))
          }
          block.scrollIntoView({ block: "nearest" })
        } catch (error) {
          list.replaceChildren(
            calendarHint(error instanceof RingFailure ? error.message : "未能读取日历，请重新连接。")
          )
          if (!(error instanceof RingFailure)) throw error
        }
      })
    if (target.connected)
      row.append(
        btn("断开", "plain", async () => {
          const ok = await confirmAction(
            "断开" + providers[service] + "？",
            "只移除光圈中的目标选择。既有日程、系统权限和账号登录状态都保留。",
            "断开"
          )
          if (ok)
            await exclusive(async () => {
              await rpc("calendar.disconnect", { service })
              await reloadPage()
            })
        })
      )
    const connectButton = btn(target.connected ? "核对与更换" : "连接", "mini", connect)
    connectButton.setAttribute("aria-label", (target.connected ? "核对与更换" : "连接") + providers[service])
    row.append(connectButton)
  }
  area.append(
    calendarHint(
      isWindows
        ? "在这台电脑上配置飞书后即可连接。使用 Apple 日历等其他服务时，可在待办里导出 .ics 再手动导入。"
        : "每次只操作所选目标。Apple 日历是否同步到其他设备，取决于所选账户。"
    )
  )
  content.append(
    area,
    box("footer", label("没有自动上传或补发"), box("spacer"), btn("完成", "primary", back))
  )
  reveal(area)
}
async function drawSchedule(token: number) {
  heading("日历同步", "仅此待办")
  const record = { id: page.id, version: page.version }
  const preview = await rpc<SyncPreview>("calendar.info", record)
  if (token !== renderToken) return
  const area = scrollBox("connections")
  const detail = box("calendar-preview", make("h2", "", preview.title), label(preview.period, "hint"))
  area.append(detail)
  if (isWindows && preview.eligible) {
    const saveFile = () =>
      exclusive(async () => {
        const result = await rpc<{ completed: boolean }>("calendar.export", record)
        if (result.completed) notifyUser("已保存 .ics 文件，未发送日程")
      })
    area.append(
      box(
        "calendar-group",
        box(
          "row",
          box(
            "calendar-account",
            make("strong", "", "日历文件"),
            label("保存到本机，手动导入其他日历", "hint")
          ),
          box("spacer"),
          btn("导出 .ics", "mini", saveFile, "folder")
        )
      )
    )
  }
  if (!preview.eligible)
    area.append(calendarHint("要创建日程，请先将待办设为定时或全天并保存。可以单独撤销之前发出的日程。"))
  for (const target of preview.targets) {
    const service = target.service
    if (service === "google") continue
    const row = box("row", connectionHead(target), box("spacer"))
    const block = box("calendar-group", row)
    area.append(block)
    if (!target.connected) {
      row.append(btn("去连接", "mini", () => go({ view: "calendars" }, true)))
      continue
    }
    const perform = (action: "create" | "update" | "remove" | "check") =>
      exclusive(async () => {
        const titles = { create: "已创建", update: "已更新", remove: "已撤销", check: "已核对" }
        const progress = calendarHint("请在系统窗口核对，确认后等待结果…")
        block.append(progress)
        try {
          const answer = await rpc<{ completed?: boolean; cancelled?: boolean }>("calendar.perform", {
            ...record,
            service,
            key: target.key,
            action,
          })
          if (answer.cancelled) return
          if (answer.completed) {
            await reloadPage()
            notifyUser(
              providers[service] + " · " + titles[action] + (service === "apple" ? "（系统日历）" : "")
            )
          }
        } catch (e) {
          await reloadPage()
          throw e
        } finally {
          progress.remove()
        }
      })
    if (target.action === "check") {
      row.append(btn("核对结果", "mini", () => perform("check")))
      block.append(calendarHint("上次结果不明，已暂停写入，不会自动重试。"))
    } else {
      if (target.action === "same") row.append(label("与上次一致", "hint"))
      if (target.bound) {
        row.append(btn("撤销日程", "plain danger", () => perform("remove")))
        if (target.action !== "same")
          block.append(calendarHint("上次 · " + target.lastTitle + " " + target.lastPeriod))
      }
      if (target.action === "update") row.append(btn("更新日程", "mini", () => perform("update")))
      if (target.action === "create") row.append(btn("创建日程", "mini", () => perform("create")))
    }
  }
  area.append(
    calendarHint(
      "仅发送标题、时间和用于识别日程的标记。正文、来源和标签留在原处。改期、完成或移除后不会自动改动日程。"
    )
  )
  content.append(
    area,
    box(
      "footer",
      btn("管理日历", "plain", () => go({ view: "calendars" }, true), "gear"),
      box("spacer"),
      btn("返回", "primary", back)
    )
  )
  reveal(area)
}

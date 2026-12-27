async function chooseSpace(name: "personal" | "example" | "vault") {
  if (meta.space === name) return
  await exclusive(async () => {
    await flushDrafts()
    const answer = await rpc<{ drafts: Record<string, string> }>("space.choose", { name })
    loadDrafts(answer.drafts)
    skillIndex = skillScroll = 0
    await go({ view: meta.prefs.home })
    if (name === "example") notifyUser("示例空间 · 内容单独保存")
  })
}
function drawWelcome() {
  heading("光圈", "QuickRing")
  const intro = box(
    "intro",
    label(isWindows ? "QUICKRING   /   WINDOWS   ·   BETA 1" : "QUICKRING   /   0.2", "kicker"),
    make("h2", "", "先把想到的事记下来。"),
    make("p", "", "安排今天的待办，随手收录灵感，或从轮盘里复制一条常用提示词。")
  )
  const personal = btn("开始使用", "primary", () => chooseSpace("personal"), "add")
  const example = btn("试用示例", "muted-button", () => chooseSpace("example"))
  intro.append(
    box(
      "row",
      personal,
      example,
      btn("接入 Obsidian", "plain", () => changeVault("pick"), "folder")
    ),
    label(
      isWindows
        ? "试用版使用独立的本机空间。正式版的记录、设置和草稿会留在原处。"
        : "个人空间从空白清单开始。示例内容单独保存，两边都内置 12 条提示词。",
      "sub"
    )
  )
  const foot = box(
    "footer",
    icon("folder"),
    label(
      meta.vault.needsAccess
        ? "上次的 Obsidian 目录不可用，请重新授权。"
        : isWindows
          ? "Ctrl + Alt + Q 唤起光圈 · 日历同步逐条确认"
          : "日历默认不上传，每次同步由你确认。"
    )
  )
  content.append(intro, foot)
}
function drawNew(token: number) {
  const kind = page.filter || "task"
  const tabs = box("segmented wide")
  for (const [value, name] of [
    ["task", "待办"],
    ["capture", "收录"],
    ["favorite", "收藏"],
  ]) {
    const b = btn(name, "", () => replacePage({ view: "new", filter: value }))
    if (value in drafts) b.classList.add("has-draft")
    tabs.append(pressed(b, kind === value))
  }
  const resume = kind === "task" ? drafts.task : kind === "favorite" ? drafts.favorite : drafts.capture
  heading("新建", resume ? (resume.id ? "编辑草稿" : "已恢复草稿") : "")
  content.append(tabs)
  if (kind === "task") return drawTaskEditor(token, true)
  if (kind === "capture") return drawCapture(true)
  return drawFavoriteEditor(token, true)
}
function prefRow(name: string, input: HTMLElement, hint?: string) {
  const description = box("description", label(name))
  if (hint) description.append(label(hint, "hint"))
  return box("preference", description, input)
}
function prefToggle(key: "keepOpen" | "showOrb" | "recap" | "morning", title: string) {
  const b = btn("", "switch", async () => {
    await activePrefs(key, !meta.prefs[key])
    b.setAttribute("aria-checked", String(meta.prefs[key]))
    if (key === "recap") await reloadPage()
  })
  b.setAttribute("role", "switch")
  b.setAttribute("aria-label", title)
  b.setAttribute("aria-checked", String(meta.prefs[key]))
  return b
}
function prefSelect(
  key: "home" | "hotkey" | "motion" | "skin" | "orbSize",
  title: string,
  options: Record<string, string>
) {
  const select = make("select")
  select.setAttribute("aria-label", title)
  for (const [value, name] of Object.entries(options)) select.add(new Option(name, value))
  select.value = meta.prefs[key]
  select.onchange = () =>
    run(async () => {
      select.disabled = true
      try {
        await activePrefs(key, select.value)
      } finally {
        select.value = meta.prefs[key]
        select.disabled = false
      }
    })
  return select
}
const shortcutNames = isWindows
  ? {
      ctrlOptionQ: "Ctrl + Alt + Q",
      ctrlShiftSpace: "Ctrl + Shift + 空格",
      optionShiftSpace: "Alt + Shift + 空格",
      ctrlOptionSpace: "Ctrl + Alt + 空格",
      none: "关闭",
    }
  : {
      ctrlOptionQ: "⌃ ⌥ Q",
      ctrlShiftSpace: "⌃ ⇧ 空格",
      optionShiftSpace: "⌥ ⇧ 空格",
      ctrlOptionSpace: "⌃ ⌥ 空格",
      none: "关闭",
    }
function drawSettings() {
  heading("偏好设置")
  const section = (title: string) => make("h3", "section-title", title)
  const area = scrollBox("settings")
  const space = box("segmented")
  for (const [value, name] of [
    ["personal", "个人空间"],
    ["example", "示例空间"],
  ] as const)
    space.append(
      pressed(
        btn(name, "", () => chooseSpace(value)),
        meta.space === value
      )
    )
  if (meta.vault.connected)
    space.append(
      pressed(
        btn("Obsidian", "", () => chooseSpace("vault")),
        meta.space === "vault"
      )
    )
  area.append(section("资料与连接"), prefRow("当前空间", space, "切换时保留草稿"))
  const vaultButtons = box("row")
  if (meta.vault.connected) {
    vaultButtons.append(btn("断开", "plain", () => changeVault("unlink")))
  }
  vaultButtons.append(
    btn(meta.vault.connected ? "更换目录" : "选择目录", "mini", () => changeVault("pick"), "folder")
  )
  const labelVault = meta.vault.connected
    ? (meta.vault.network ? "NAS · " : "") + meta.vault.label + "/QuickRing"
    : meta.vault.needsAccess
      ? "上次的目录无法访问，请重新授权"
      : isWindows
        ? "选择仓库或 QuickRing 子目录，支持 NAS 映射盘"
        : "选择仓库下的 QuickRing 文件夹"
  area.append(prefRow("Obsidian", vaultButtons, labelVault))
  if (meta.space === "vault" && meta.vault.network) {
    area.append(
      prefRow(
        meta.vault.paused ? "NAS 已暂停" : "NAS 已连接",
        box(
          "row",
          ...(meta.vault.paused
            ? []
            : [
                btn("检测读写", "plain", () =>
                  exclusive(async () => {
                    await flushDrafts()
                    const result = await rpc<{ cancelled?: boolean }>("vault.probe")
                    if (!result.cancelled) notifyUser("NAS 检测通过 · 已新建、更新、读回并清理测试文件")
                  })
                ),
              ]),
          btn(meta.vault.paused ? "重新连接" : "刷新 NAS", "mini", reconnectNAS)
        ),
        meta.vault.paused
          ? "先在资源管理器确认原映射。草稿在本机，不自动补写。"
          : "按需读取，检索时不访问共享盘。"
      )
    )
  }
  area.append(
    prefRow(
      "日历同步",
      btn("管理日历", "mini", () => go({ view: "calendars" }, true), "calendar"),
      isWindows ? "飞书逐条确认 · 导出 .ics" : "飞书、Apple · 逐条确认"
    )
  )
  if (meta.space) {
    const entries: [DraftName, string, Route][] = [
      ["quick", "一句待办", { view: "tasks", day: drafts.quick?.day }],
      ["task", "详细待办", { view: "taskEditor" }],
      ["taskEdit", "待办编辑", { view: "taskEditor", id: drafts.taskEdit?.id }],
      ["capture", "收录", { view: "capture" }],
      ["captureEdit", "收录编辑", { view: "captureEditor" }],
      ["favorite", "收藏", { view: "favoriteEditor" }],
      ["favoriteEdit", "收藏编辑", { view: "favoriteEditor", id: drafts.favoriteEdit?.id }],
    ]
    if (Object.keys(drafts).length) {
      const draftLinks = box("chips")
      for (const [key, name, route] of entries) {
        if (!drafts[key]) continue
        const b = btn(name, "mini", () => go(route, true))
        draftLinks.append(b)
      }
      area.append(prefRow("继续草稿", draftLinks))
    }
    const rescan = async () => {
      const result = await rpc<{ skipped: number; total: number }>("rescan")
      await reloadPage()
      notifyUser("已载入 " + result.total + " 条，跳过 " + result.skipped + " 个文件")
    }
    area.append(
      prefRow(
        meta.space === "vault" ? "仓库文件" : "本机记录",
        box(
          "row",
          btn("查看目录", "plain", () => rpc("folder"), "folder"),
          ...(meta.space === "vault" && meta.vault.network ? [] : [btn("重新载入", "plain", rescan)])
        )
      ),
      prefRow(
        "最近移除",
        btn("查看与恢复", "plain", () => go({ view: "trash" }, true), "trash")
      )
    )
    if (meta.space === "vault")
      area.append(
        prefRow(
          "历史原稿",
          btn("查看原稿", "plain", () => rpc("folder", { versions: true }), "folder"),
          "改写前的 Markdown 保留在本机"
        )
      )
    if (meta.skipped || meta.indexDirty)
      area.append(
        box(
          "hint warm",
          meta.skipped
            ? "跳过了 " + meta.skipped + " 个无法读取或编号冲突的文件，原文已保留。"
            : "搜索索引需要重建，请重新载入。"
        )
      )
  }
  area.append(
    section("唤起和外观"),
    prefRow(
      "默认首页",
      prefSelect("home", "默认首页", {
        tasks: "我的待办",
        capture: "快速收录",
        favorites: "收藏",
        skills: "技能",
      })
    ),
    prefRow("全局快捷键", prefSelect("hotkey", "全局快捷键", shortcutNames)),
    prefRow(
      "显示悬浮球",
      prefToggle("showOrb", "显示悬浮球"),
      isWindows ? "数字是未完成数，红点表示有紧急待办" : "收起后显示未完成数和紧急数"
    ),
    ...(isWindows
      ? [
          prefRow(
            "悬浮球大小",
            prefSelect("orbSize", "悬浮球大小", {
              small: "小巧 · 36",
              standard: "标准 · 44",
              large: "宽松 · 52",
            }),
            "随显示器缩放，右键查看紧急数"
          ),
        ]
      : []),
    prefRow("复制技能后保持展开", prefToggle("keepOpen", "复制技能后保持展开")),
    prefRow("外观", prefSelect("skin", "外观", { mist: "雾白", night: "夜蓝" })),
    prefRow(
      "轮盘动效",
      prefSelect("motion", "轮盘动效", { orbit: "跟随转动", fixed: "固定位置", off: "关闭动效" }),
      matchMedia("(prefers-reduced-motion: reduce)").matches
        ? "系统已开启减少动态效果"
        : "闲置约 10 秒后停止绘制"
    ),
    section("本机提醒"),
    prefRow(
      "每天首次唤起先看待办",
      prefToggle("morning", "每天首次唤起先看待办"),
      "当天还有未完成事项时生效"
    ),
    prefRow("收工提醒", prefToggle("recap", "收工提醒"), "应用运行时，每天最多提示一次")
  )
  if (meta.prefs.recap) {
    const time = control("收工时间", meta.prefs.recapTime, "time")
    time.onchange = () =>
      run(async () => {
        try {
          await activePrefs("recapTime", time.value)
        } finally {
          time.value = meta.prefs.recapTime
        }
      })
    area.append(prefRow("收工时间", time))
  }
  area.append(
    section("保存与同步"),
    box(
      "scope-note",
      make("strong", "", meta.space === "vault" ? "保存到 Obsidian" : "保存到当前空间"),
      make(
        "p",
        "",
        meta.space === "vault"
          ? "仓库原有的同步工具可能传输 Markdown。日历单独确认，修改或移除笔记不会改动日程。"
          : "本机和示例资料不会迁入仓库。日历只接收你主动选择并确认的已保存待办。"
      )
    )
  )
  content.append(
    area,
    box(
      "footer",
      label(isWindows ? "QuickRing · Windows 0.4 试用版" : "QuickRing · 0.2"),
      box("spacer"),
      btn("退出应用", "plain", quitApp)
    )
  )
  reveal(area)
}
async function drawTrash(token: number) {
  heading("最近移除")
  const area = scrollBox()
  content.append(area, box("footer", label("恢复后会回到原来的分类")))
  async function load(offset: number) {
    const entries = await rpc<Listing>("list", { scope: "trash", offset, limit: 50 })
    if (token !== renderToken) return
    stamp(entries.total + " 条")
    area.querySelector(".load-more")?.remove()
    if (!entries.total) area.append(empty("这里是空的", "移除的待办、收录和收藏可以在这里恢复。", "trash"))
    for (const row of entries.items) {
      const restore = () =>
        exclusive(async () => {
          await rpc("restore", idOf(row))
          await reloadPage()
          notifyUser("已恢复")
        })
      const names = { task: "待办", favorite: "收藏", capture: "收录", skill: "技能" }
      area.append(
        box(
          "item",
          box("item-main", label(row.title, "title"), label(names[row.kind], "hint")),
          btn("恢复", "mini", restore)
        )
      )
    }
    if (offset + entries.items.length < entries.total)
      area.append(btn("更多", "plain load-more", () => load(offset + entries.items.length)))
  }
  await load(0)
}

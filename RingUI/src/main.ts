let lastInteraction = 0
let folded = false
function highlightView(view: View) {
  const targets: Partial<Record<View, View>> = {
    review: "tasks",
    schedule: "tasks",
    taskEditor: "tasks",
    captureDetail: "capture",
    captureEditor: "capture",
    favoriteDetail: "favorites",
    favoriteEditor: "favorites",
  }
  const type = targets[view] || view
  let active: number = views.indexOf(type as (typeof views)[number])
  if (active < 0) active = views.indexOf(meta.prefs.home)
  motion.update(active)
  symbols.forEach((b, n) => pressed(b, n === active))
}
async function render() {
  const token = ++renderToken
  firstEscape = submitKey = refocus = undefined
  composing = false
  const view = page.view
  const backButton = find<HTMLButtonElement>(".back")
  backButton.hidden = !stack.length
  find<HTMLButtonElement>(".prefs").disabled = view === "settings"
  pressed(find<HTMLButtonElement>(".find-all"), view === "search")
  content.dataset.view = view
  content.replaceChildren()
  heading("")
  find("#notice").hidden = true
  highlightView(view)
  try {
    switch (view) {
      case "welcome":
        return drawWelcome()
      case "tasks":
        return await drawTasks(token, false)
      case "review":
        return await drawTasks(token, true)
      case "taskEditor":
        return await drawTaskEditor(token, false)
      case "new":
        return await drawNew(token)
      case "capture":
        return drawCapture(false)
      case "captureDetail":
        return await drawCaptureDetail(token)
      case "captureEditor":
        return await drawCaptureDetail(token, true)
      case "skills":
        return drawSkills()
      case "favorites":
        return drawFavorites(false)
      case "history":
        return drawFavorites(true)
      case "favoriteDetail":
        return await drawFavoriteDetail(token)
      case "favoriteEditor":
        return await drawFavoriteEditor(token, false)
      case "calendars":
        return await drawCalendars(token)
      case "schedule":
        return await drawSchedule(token)
      case "search":
        return drawSearch()
      case "tagCatalog":
        return drawCatalog()
      case "settings":
        return drawSettings()
      case "trash":
        return await drawTrash(token)
    }
  } catch (e) {
    if (token !== renderToken) return
    const message = e instanceof RingFailure ? e.message : "无法显示这个入口。"
    heading("无法载入")
    content.replaceChildren(
      empty(message, "原文件和输入会保留。", "folder"),
      box(
        "footer",
        btn("返回", "plain", back),
        box("spacer"),
        btn("重新载入", "primary", async () => {
          await rpc("rescan")
          await reloadPage()
        })
      )
    )
    if (!(e instanceof RingFailure)) console.error(e)
  }
}
function go(route: Route, push = false) {
  if (push) stack.push(page)
  else stack = []
  return replacePage(route)
}
function replacePage(route: Route) {
  page = route
  return render()
}
function reloadPage() {
  return render()
}
function back() {
  return replacePage(stack.pop() || { view: meta.space ? meta.prefs.home : "welcome" })
}
function selectSymbol(index: number) {
  if (busy || dialogBox.open || !meta || folded) return
  if (!meta.space) {
    motion.update(index)
    symbols.forEach((b, i) => pressed(b, i === index))
    notifyUser("先选择资料空间")
    return
  }
  run(() => go({ view: views[index] }))
}
function settings() {
  if (!busy && page.view !== "settings") return go({ view: "settings" }, true)
}
async function fold() {
  if (folded || busy || dialogBox.open || composing) return
  await flushDrafts()
  folded = true
  motion.foldState(true)
  try {
    await rpc("close")
  } catch (e) {
    folded = false
    motion.foldState(false)
    throw e
  }
}
async function quitApp() {
  if (busy || dialogBox.open || composing) return
  await flushDrafts()
  if (
    Object.keys(drafts).length &&
    !(await confirmAction("还有未提交的草稿", "已保存在本机，可在下次打开时从偏好设置继续。", "保留并退出"))
  )
    return
  await rpc("quit")
}
async function onNative(event: UIEventName) {
  if (event === "fold") return fold()
  if (event === "clock" || event === "refresh") {
    const previous = meta
    await rpc("status")
    if (busy || dialogBox.open || composing || folded) return
    if (page.view === "settings" && event === "refresh") return reloadPage()
    if (
      (page.view === "tasks" || page.view === "review") &&
      (previous.today !== meta.today || previous.zone !== meta.zone)
    )
      return reloadPage()
    return
  }
  if (folded) {
    folded = false
    motion.foldState(false)
  }
  if (busy || dialogBox.open || composing) return
  if (event === "quit") return quitApp()
  if (event === "connected" || event === "calendars") {
    if (event === "calendars") await flushDrafts()
    const fresh = await rpc<{ drafts: Record<string, string> }>("boot")
    loadDrafts(fresh.drafts)
    if (event === "connected") {
      await go({ view: meta.prefs.home })
      notifyUser("已连接 Obsidian · " + meta.vault.label)
      return
    }
    return go({ view: "calendars" }, true)
  }
  const refresh =
    meta.space === "vault" &&
    !(meta.vault.network && (event === "focus" || meta.vault.paused)) &&
    ["show", "focus", "morning", "tasks", "review", "capture"].includes(event)
  if (refresh) {
    try {
      await rpc("vault.refresh")
    } catch (e) {
      if (meta.vault.network) await rpc("status")
      await go({ view: "settings" })
      report(e)
      return
    }
  } else await rpc("status")
  if (!meta.space) return go({ view: event === "settings" ? "settings" : "welcome" })
  if (meta.vault.paused && meta.vault.initial && event === "show") return go({ view: "settings" })
  if (event === "focus") {
    if (refresh && ["tasks", "review", "skills", "favorites", "history"].includes(page.view))
      return reloadPage()
    refocus?.()
    return
  }
  if (event === "settings") return settings()
  if (event === "review") return go({ view: "review" }, true)
  if (event === "capture") return go({ view: "capture" })
  if (event === "morning" || event === "tasks") return go({ view: "tasks" })
  if (event === "show") {
    if (
      !refresh &&
      !stack.length &&
      page.view === meta.prefs.home &&
      page.view !== "skills" &&
      page.view !== "tasks"
    )
      refocus?.()
    else await go({ view: meta.prefs.home })
  }
}
function keydown(e: KeyboardEvent) {
  if (imeActive(e) || dialogBox.open || busy || !meta || folded || e.defaultPrevented) return
  const command = isWindows ? e.ctrlKey && !e.altKey && !e.metaKey : e.metaKey
  if (e.key === "Escape") {
    e.preventDefault()
    if (firstEscape?.()) return
    run(stack.length ? back : fold)
  } else if (command && e.key.toLowerCase() === "k" && meta.space) {
    e.preventDefault()
    if (!e.repeat) run(() => openSearch())
  } else if (command && e.key === ",") {
    e.preventDefault()
    run(settings)
  } else if (command && e.key === "Enter" && submitKey) {
    e.preventDefault()
    if (!e.repeat) run(submitKey)
  } else if (command && /^[1-6]$/.test(e.key)) {
    e.preventDefault()
    selectSymbol(Number(e.key) - 1)
  } else if (e.key === "ArrowDown" || e.key === "ArrowUp") {
    const target = e.target
    if (target instanceof HTMLElement && target.matches(".item-main,.completion")) {
      const direction = e.key === "ArrowDown" ? 1 : -1
      const nodes = [...target.closest(".scroll")!.querySelectorAll<HTMLElement>(".item-main")]
      const active = target.closest(".item")!.querySelector<HTMLElement>(".item-main")!
      const n = nodes.indexOf(active) + direction
      e.preventDefault()
      if (nodes[n]) nodes[n].focus()
      else if (n < 0) refocus?.()
    }
  }
}
async function startRing() {
  symbols.forEach((b, index) => {
    const title = names[index]
    find("span", b).textContent = title
    b.title = title + (isWindows ? "  Ctrl+" : "  ⌘") + (index + 1)
    b.setAttribute("aria-label", title)
  })
  motion = window.createRing(selectSymbol)
  find(".back").onclick = () => run(back)
  find(".find-all").title = isWindows ? "搜索与标签  Ctrl+K" : "搜索与标签  ⌘K"
  find(".find-all").onclick = () => run(() => openSearch())
  find(".prefs").onclick = find(".space-tag").onclick = () => run(settings)
  find(".fold").onclick = find(".hub").onclick = () => run(fold)
  find(".theme").onclick = () =>
    run(async () => {
      await activePrefs("skin", meta.prefs.skin === "night" ? "mist" : "night")
      if (page.view === "settings") await reloadPage()
    })
  document.addEventListener("compositionstart", () => (composing = true), true)
  document.addEventListener("compositionend", () => (composing = false), true)
  document.addEventListener("keydown", keydown)
  for (const name of ["keydown", "pointerdown", "wheel"])
    document.addEventListener(name, () => lastInteraction++, { capture: true, passive: true })
  document.addEventListener("dragover", e => e.preventDefault())
  document.addEventListener("drop", e => e.preventDefault())
  document.addEventListener(
    "click",
    e => {
      if (busy && !dialogBox.open) {
        e.preventDefault()
        e.stopPropagation()
      }
    },
    true
  )
  const boot = await rpc<{ drafts: Record<string, string> }>("boot")
  loadDrafts(boot.drafts)
  if (meta.space === "vault" && meta.vault.initial) {
    heading("连接 NAS")
    content.replaceChildren(
      empty("正在读取上次选择的目录", "本机草稿已载入。连接失败时可切换到个人空间。", "folder")
    )
  } else await go({ view: meta.space ? meta.prefs.home : "welcome" })
  window.quickRingEvent = async event => {
    try {
      await onNative(event)
    } catch (e) {
      report(e)
    }
  }
  window.quickRingReady = true
  await rpc("ready")
}
startRing().catch(error => {
  heading("光圈")
  content.replaceChildren(
    empty(
      "无法打开本机资料",
      error instanceof RingFailure ? error.message : "请启动 QuickRing 应用。",
      "folder"
    ),
    box(
      "footer",
      btn("再试一次", "primary", () => location.reload())
    )
  )
  console.error(error)
})

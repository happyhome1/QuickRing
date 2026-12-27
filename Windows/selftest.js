// Runs only in a fresh, offline self-test profile.
;(async () => {
  const select = s => document.querySelector(s)
  let stage = "boot"
  const check = (condition, name) => {
    stage = name
    if (!condition) throw new Error(name)
  }
  try {
    check(window.quickRingReady && select("#content").dataset.view === "welcome", "welcome")
    await chooseSpace("example")
    check(document.querySelectorAll(".task-row").length === 5, "example")
    const input = select(".quick input")
    input.value = "23:30-01:00 本地自检 #归档 ＃样例/标签"
    input.dispatchEvent(new Event("input", { bubbles: true }))
    await submitKey()
    check(document.body.textContent.includes("本地自检") && meta.badge.pending === 5, "save")
    const { items } = await rpc("tasks", { day: meta.today })
    const item = items.find(i => i.title === "本地自检")
    check(item && item.plan.mode === "timed" && item.plan.day !== item.plan.endDay, "overnight")
    check(item.tags.join(",") === "归档,样例/标签", "tagged")
    const tagged = await rpc("list", { scope: "search", query: "＃归档 #样例/标签", filter: "task" })
    check(tagged.total === 1 && tagged.items[0].id === item.id, "tag-search")
    let rejected = false
    try {
      await rpc("save", {
        kind: "task",
        action: "create",
        title: "deny",
        requestId: crypto.randomUUID(),
        targets: ["feishu"],
      })
    } catch (e) {
      rejected = e.code === "DENIED"
    }
    check(rejected, "consent")
    await go({ view: "calendars" })
    const info = await rpc("calendar.info")
    check(
      info.targets.length === 1 && info.targets[0].service === "feishu" && !info.targets[0].connected,
      "calendar"
    )
    rejected = false
    try {
      await rpc("calendar.info", { id: item.id, version: item.version })
    } catch (e) {
      rejected = e.code === "EXAMPLE"
    }
    check(rejected, "demo")
    await go({ view: "capture" })
    const body = select("textarea")
    body.value = "隔离记录\n第二行"
    body.dispatchEvent(new Event("input", { bubbles: true }))
    await submitKey()
    check((await rpc("list", { scope: "captures", query: "第二行" })).total === 1, "capture")
    await go({ view: "skills" })
    const result = await rpc("list", { scope: "skills" })
    check(result.total === 12 && !("body" in result.items[0]), "skills")
    await go({ view: "favorites" })
    check((await rpc("list", { scope: "favorites", query: "达芬奇 #剪辑 #视频创作" })).total === 1, "search")
    await go({ view: "tasks" })
    motion.foldState(true)
    check(select(".stage").classList.contains("collapsed"), "fold")
    motion.chooseMode("off")
    motion.foldState(false)
    const bounds = select(".dial").getBoundingClientRect()
    const scale = Math.min(innerWidth / 1040, innerHeight / 550)
    check(Math.abs(bounds.width - 438 * scale) < 2 && Math.abs(bounds.left - 567 * scale) < 2, "layout")
    const ref = { id: item.id, version: item.version }
    await rpc("trash", ref)
    check((await rpc("tasks", { day: meta.today })).items.length === 5, "remove")
    await rpc("restore", ref)
    check((await rpc("tasks", { day: meta.today })).items.length === 6, "restore")
    const edit = await rpc("save", {
      ...ref,
      action: "done",
      kind: "task",
      value: true,
      requestId: crypto.randomUUID(),
    })
    check(edit.item.done, "replace")
    window.chrome.webview.postMessage(JSON.stringify({ test: "passed" }))
  } catch {
    window.chrome.webview.postMessage(JSON.stringify({ test: "failed-" + stage }))
  }
})()

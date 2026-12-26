// Embedded only by the Windows test executable. Wait for a full Win32
// message -> WebView2 -> UI -> Go round trip before starting the next cycle.
;(async () => {
  const send = test => window.chrome.webview.postMessage(JSON.stringify({ test }))
  let stage = "setup"
  try {
    await chooseSpace("example")
    motion.chooseMode("off")
    const nativeEvent = window.quickRingEvent
    let wake
    window.quickRingEvent = async event => {
      await nativeEvent(event)
      if (event === "show" && wake) wake()
    }
    const collapsed = () => document.querySelector(".stage").classList.contains("collapsed")
    for (let cycle = 1; cycle <= 150; cycle++) {
      const start = performance.now()
      stage = "fold-" + cycle
      await nativeEvent("fold")
      if (!collapsed()) throw Error()
      stage = "show-" + cycle
      await new Promise(resolve => {
        wake = resolve
        send("cycle")
      })
      wake = null
      if (collapsed() || document.querySelector("#content").dataset.view !== "tasks") throw Error()
      stage = "requests-" + cycle
      const batch = await Promise.all([
        rpc("status"),
        rpc("tasks", { day: meta.today }),
        rpc("list", { scope: "skills" }),
      ])
      if (batch[1].items.length !== 5 + Math.floor((cycle - 1) / 10) || batch[2].total !== 12) throw Error()
      if (cycle % 10 === 0) {
        stage = "save-" + cycle
        const create = {
          action: "create",
          kind: "task",
          quick: "23:30-01:00 临时待办 " + cycle,
          requestId: crypto.randomUUID(),
        }
        const { item } = await rpc("save", create)
        if (item.plan.day === item.plan.endDay || !(await rpc("save", create)).replayed) throw Error()
        const ref = { id: item.id, version: item.version }
        stage = "restore-" + cycle
        await rpc("trash", ref)
        await rpc("restore", ref)
        const saved = await rpc("save", {
          ...ref,
          action: "done",
          kind: "task",
          value: true,
          requestId: crypto.randomUUID(),
        })
        if (!saved.item.done) throw Error()
      }
      stage = "deadline-" + cycle
      if (performance.now() - start > 5000) throw Error()
    }
    stage = "final"
    const result = await rpc("tasks", { day: meta.today })
    if (
      result.items.length !== 20 ||
      result.items.filter(i => i.done && i.title.startsWith("临时待办")).length !== 15
    )
      throw Error()
    send("passed")
  } catch {
    send("failed-" + stage)
  }
})()

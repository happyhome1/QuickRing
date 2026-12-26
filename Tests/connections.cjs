const windows = process.env.QUICKRING_WINDOWS_TEST === "1"
const assert = require("node:assert/strict")
const withPage = require("./bridge.cjs")

async function connections({ page: p, send, shot, messages }) {
  const button = name => p.getByRole("button", { name, exact: true })
  const text = name => p.getByText(name, { exact: true })
  const area = () => p.locator("#content")
  const view = async name => {
    await p.waitForFunction(
      name =>
        document.querySelector("#content").dataset.view === name &&
        !document.querySelector("[aria-busy=true]"),
      name
    )
    await p.locator("#notice").evaluate(n => (n.hidden = true))
  }
  const assertLayout = async name => {
    const over = await p
      .locator(".scroll,.toolbar,.footer,.calendar-group,.calendar-option,.preference,.task-row")
      .evaluateAll(ns =>
        ns
          .filter(n => n.scrollWidth > n.clientWidth + 2)
          .map(n => [n.className, n.clientWidth, n.scrollWidth])
      )
    assert.deepEqual(over, [], name)
  }
  const restart = async () => {
    await send("RESTART")
    await p.reload()
    await p.waitForFunction(() => window.quickRingReady)
  }
  const events = () => messages.filter(([q]) => q.op === "calendar.perform")
  if (windows) {
    await p.keyboard.press("Control+,")
    await view("settings")
    assert.equal(
      await p.getByLabel("全局快捷键", { exact: true }).locator("option:checked").textContent(),
      "Ctrl + Alt + Q"
    )
    await p.keyboard.press("Escape")
    await view("welcome")
  }
  await button("接入 Obsidian").click()
  await view("tasks")
  assert.equal(await p.locator(".space-tag").textContent(), "Obsidian")
  await assertLayout("vault")
  const quick = p.getByLabel("快速新建待办", { exact: true })
  await quick.fill("10:00-11:30 编排下周的拍摄计划")
  await quick.press("Enter")
  const trigger = button("日历同步 · 编排下周的拍摄计划")
  await trigger.waitFor()
  await view("tasks")
  assert.equal(events().length, 0)
  await shot("connected-tasks")
  await trigger.click()
  await view("schedule")
  if (windows) {
    await button("导出 .ics").click()
    await view("schedule")
    assert.equal(messages.filter(([q]) => q.op === "calendar.export").at(-1)[1].data.completed, true)
    assert.equal(events().length, 0)
  }
  await button("管理日历").click()
  await view("calendars")
  if (!windows) await text("稍后配置授权").waitFor()
  assert.equal(events().length, 0)
  await button("连接飞书").click()
  await text("个人安排").click()
  if (windows) {
    await button("核对与更换飞书").waitFor()
    assert.equal(await button("连接Apple 日历").count(), 0)
  } else {
    await button("连接Apple 日历").click()
    await text("选择日历 · 2 个可写").waitFor()
    await assertLayout("choose account")
    await shot("pick-calendar")
    await text("家庭与创作").click()
    await button("核对与更换Apple 日历").waitFor()
  }
  await view("calendars")
  await assertLayout("connected")
  await shot("calendars")
  await button("完成").click()
  await view("schedule")
  await button("创建日程").first().waitFor()
  assert.equal(await button("创建日程").count(), windows ? 1 : 2)
  await assertLayout("sync")
  await shot("sync-task")
  assert.equal(events().length, 0)
  await button("创建日程").first().click()
  await view("schedule")
  assert.equal(events().length, 1)
  assert.equal(events()[0][1].data.cancelled, true)
  await send("APPROVE_TEST")
  await button("创建日程").first().click()
  await text("与上次一致").waitFor()
  await view("schedule")
  assert.equal(await button("创建日程").count(), windows ? 0 : 1)
  assert.equal(await button("撤销日程").count(), 1)
  await button("返回").last().click()
  await view("tasks")
  await text("已发送").waitFor()
  await restart()
  await view("tasks")
  await text("已发送").waitFor()
  assert.equal(events().length, 2)
  await p.locator(".completion").click()
  await text("日程有差异").waitFor()
  assert.equal(events().length, 2)
  await trigger.click()
  await view("schedule")
  await button("更新日程").waitFor()
  await assertLayout("update")
  await shot("sync-update")
  assert((await area().textContent()).includes("✓ 编排"))
  await send("APPROVE_TEST")
  await button("更新日程").click()
  await text("与上次一致").waitFor()
  await view("schedule")
  await send("APPROVE_TEST")
  await button("撤销日程").click()
  await button("创建日程")
    .nth(windows ? 0 : 1)
    .waitFor()
  await view("schedule")
  await button("返回").last().click()
  await view("tasks")
  await text("编排下周的拍摄计划").click()
  await view("taskEditor")
  await assertLayout("editor")
  await button("在 Obsidian 打开").click()
  await p.getByLabel("待办标题", { exact: true }).fill("不要上传未保存的修改")
  await button("日历同步").click()
  await p
    .locator("#notice")
    .getByText(/请先保存/)
    .waitFor()
  await button("偏好设置").click()
  await view("settings")
  await assertLayout("settings")
  await shot("connections-settings")
  await button("示例空间").click()
  await view("tasks")
  assert.equal(await p.locator(".schedule-link").count(), 0)
  await button("偏好设置").click()
  await view("settings")
  await p.locator(".segmented").getByText("Obsidian", { exact: true }).click()
  await view("tasks")
  await button("偏好设置").click()
  await view("settings")
  await button("断开").click()
  await view("tasks")
  await text("今天还没有待办").waitFor()
  if (windows) {
    await p.keyboard.press("Control+4")
    await view("capture")
    await p.getByLabel("收录正文", { exact: true }).fill("用键盘快速收录")
    await p.keyboard.press("Control+Enter")
    await p.getByText("用键盘快速收录", { exact: true }).first().waitFor()
    await p.keyboard.press("Control+1")
    await view("tasks")
  }
  assert.equal(events().length, 4)
  assert.deepEqual(
    events().map(([q]) => q.action),
    ["create", "create", "update", "remove"]
  )
  assert.equal(messages.filter(([q]) => q.service === "google").length, 0)
  console.log(
    "Offline connection UI passed · " +
      messages.length +
      " calls. Explicit simulated consent, separate calendars, restart, draft isolation, disconnect."
  )
}
withPage(connections).catch(e => {
  console.error(e)
  process.exitCode = 1
})

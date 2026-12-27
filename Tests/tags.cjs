// Shared browser workflows use disposable Go/Swift fixtures. No real vault.
const assert = require("node:assert/strict")
const withPage = require("./bridge.cjs")
const win = process.env.QUICKRING_WINDOWS_TEST === "1"
async function check({ page: p, messages, send, shot }) {
  const button = name => p.getByRole("button", { name, exact: true })
  const input = name => p.getByLabel(name, { exact: true })
  const l = q => p.locator(q)
  const waitView = view => p.waitForFunction(v => document.querySelector("#content").dataset.view === v, view)
  const hide = () => l("#notice").evaluate(n => (n.hidden = true))
  const shortcut = () => p.keyboard.press(win ? "Control+k" : "Meta+k")
  const last = () => messages.filter(([req]) => req.op === "save").at(-1)
  const quick = input("快速新建待办")
  await button("开始使用").click()
  await quick.fill("23:30-01:00 剪辑 C# https://example.org/#片段 ＃项目/春天 #拍摄 #DEMO #demo")
  await l(".quick-hint").getByText("#项目/春天").waitFor()
  await quick.evaluate(el => {
    el.dispatchEvent(new CompositionEvent("compositionstart", { bubbles: true }))
    el.dispatchEvent(
      new KeyboardEvent("keydown", {
        key: "k",
        ctrlKey: true,
        metaKey: true,
        isComposing: true,
        bubbles: true,
      })
    )
    el.dispatchEvent(new CompositionEvent("compositionend", { bubbles: true }))
  })
  assert.equal(await l("#content").getAttribute("data-view"), "tasks")
  await quick.press("Enter")
  await l(".task-row").waitFor()
  let item = last()[1].data.item
  assert.deepEqual(item.tags, ["项目/春天", "拍摄", "DEMO"])
  assert.equal(item.title, "剪辑 C# https://example.org/#片段")
  assert.notEqual(item.plan.day, item.plan.endDay)
  await l(".task-row .item-main").click()
  await input("待办标签").waitFor()
  await button("移除 #DEMO").click()
  await button("保存待办").click()
  await l(".task-row").waitFor()
  assert.deepEqual(last()[1].data.item.tags, ["项目/春天", "拍摄"])
  await l(".symbol").nth(3).click()
  await input("收录正文").fill("镜头表\n天亮前先拍空镜")
  await button("补充标签").click()
  await input("收录标签").fill("项")
  await button("#项目/春天").click()
  await button("#拍摄").click()
  await button("收录").click()
  await l("#notice button").getByText("转待办").click()
  assert.equal(await input("待办标签").inputValue(), "项目/春天 拍摄")
  await input("待办标题").fill("整理镜头表")
  await button("保存待办").click()
  await l(".task-row").first().waitFor()
  await quick.fill("未归类")
  await quick.press("Enter")
  await p.getByText("未归类", { exact: true }).waitFor()
  await shortcut()
  const search = input("搜索当前空间")
  await search.fill("空镜 ＃拍摄 #项目/春天")
  await p.waitForFunction(
    () =>
      document.querySelectorAll(".found").length === 1 &&
      document.querySelector(".found .title")?.textContent === "镜头表"
  )
  await search.press("Enter")
  await waitView("captureDetail")
  await l(".linked-tags").getByText("#拍摄", { exact: true }).click()
  await p.waitForFunction(() => document.querySelectorAll(".found").length === 3)
  await hide()
  await shot("tagged")
  await button("全部标签").click()
  await input("查找标签").fill("春天")
  await p.waitForFunction(() => document.querySelectorAll(".tag-catalog .tag-choice").length === 1)
  await input("查找标签").press("Enter")
  await p.waitForFunction(() => document.querySelectorAll(".browse-tags [aria-pressed=true]").length === 2)
  await button("移除 #项目/春天").click()
  await button("待办").click()
  await p.waitForFunction(() => document.querySelectorAll(".found").length === 2)
  await button("未打标").click()
  await p.waitForFunction(() => document.querySelectorAll(".found").length === 1)
  assert.equal(await l(".found .title").textContent(), "未归类")
  await button("清空筛选").click()
  await search.fill("镜头表")
  await p.waitForFunction(() => document.querySelectorAll(".found").length === 2)
  await search.press("ArrowDown")
  assert.equal(await l(".found.highlighted .title").textContent(), "整理镜头表")
  await search.press("Escape")
  assert.equal(await search.inputValue(), "")
  await button("偏好设置").click()
  await button("示例空间").click()
  await p.waitForFunction(
    () => !busy && meta.space === "example" && document.querySelectorAll(".task-row").length === 5
  )
  await shortcut()
  await search.fill("#项目/春天")
  await p.getByText("没有匹配的内容").waitFor()
  await search.fill("达芬奇 #剪辑 #视频创作")
  await l(".found .kind-favorite").waitFor()
  assert.equal(await l(".found").count(), 1)
  await search.fill("")
  await p.waitForFunction(() => document.querySelectorAll(".found").length > 10)
  await hide()
  await p.mouse.move(10, 10)
  await shot("search")
  if (win) {
    await button("偏好设置").click()
    const size = input("悬浮球大小")
    await size.selectOption("small")
    await p.waitForFunction(() => meta.prefs.orbSize === "small")
    await send("RESTART")
    await p.reload()
    await p.waitForFunction(() => window.quickRingReady)
    await button("偏好设置").click()
    assert.equal(await size.inputValue(), "small")
  }
  assert(!messages.some(([r]) => r.op === "calendar.perform"))
  console.log(
    "Tags passed: quick capture, IME, suggestions, inheritance, search, filtering, keyboard and workspace boundaries."
  )
}
withPage(check).catch(e => {
  console.error(e)
  process.exitCode = 1
})

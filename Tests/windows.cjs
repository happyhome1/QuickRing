const assert = require("node:assert/strict")
const fs = require("node:fs")
process.env.QUICKRING_WINDOWS_TEST = "1"
const withPage = require("./bridge.cjs")
async function test({ page: p, shot }) {
  await p.evaluate(() => {
    const view = window.chrome.webview
    const send = view.postMessage
    view.postMessage = msg => {
      const { test } = JSON.parse(msg)
      if (test) window.nativeResult = test
      else return send(msg)
    }
  })
  await p.evaluate(fs.readFileSync("Windows/selftest.js", "utf8"))
  await p.waitForFunction(() => window.nativeResult)
  assert.equal(await p.evaluate(() => window.nativeResult), "passed")
  for (const [width, height] of [
    [1040, 550],
    [895, 473],
    [676, 357],
    [520, 275],
    [1387, 733],
  ]) {
    await p.setViewportSize({ width, height })
    await p.waitForFunction(
      () =>
        Math.abs(
          document.querySelector(".dial").getBoundingClientRect().width -
            438 * Math.min(innerWidth / 1040, innerHeight / 550)
        ) < 2
    )
    const scale = Math.min(width / 1040, height / 550)
    for (const [selector, x, y, w, h] of [
      [".library", 35, 31, 500, 488],
      [".dial", 567, 56, 438, 438],
    ]) {
      const box = await p.locator(selector).boundingBox()
      for (const [k, n] of Object.entries({ x, y, width: w, height: h }))
        assert(
          Math.abs(box[k] - n * scale) < 1.5,
          selector + " " + k + " " + width + " " + JSON.stringify(box)
        )
    }
    await p.locator(".symbol").nth(3).click()
    await p.waitForFunction(() => document.querySelector("#content").dataset.view === "capture")
    await p.locator(".symbol").nth(0).click()
    await p.waitForFunction(() => document.querySelector("#content").dataset.view === "tasks")
    await p.evaluate(() => {
      void confirmAction("确定移除？", "测试不同缩放比例下的确认按钮。", "确定移除", true)
    })
    const dialog = await p.locator("dialog").boundingBox()
    assert(
      dialog.x >= 35 * scale &&
        dialog.x + dialog.width <= 535 * scale &&
        dialog.y >= 31 * scale &&
        dialog.y + dialog.height <= 519 * scale,
      JSON.stringify({ width, dialog })
    )
    if (width === 676) await shot("scaled")
    await p.locator("dialog").getByText("取消").click()
  }
  console.log("Windows self-test script and 5 desktop scales passed with real clicks.")
}
async function session({ page, messages }) {
  await page.evaluate(() => {
    const view = window.chrome.webview
    const forward = view.postMessage
    view.postMessage = msg => {
      const { test } = JSON.parse(msg)
      if (test === "cycle") return window.quickRingEvent("show")
      if (test) window.nativeResult = test
      else return forward(msg)
    }
  })
  await page.evaluate(fs.readFileSync("Windows/session_test.js", "utf8") + "\n;void 0")
  await page.waitForFunction(() => window.nativeResult, null, { timeout: 90000 })
  assert.equal(await page.evaluate(() => window.nativeResult), "passed")
  assert.equal(messages.filter(([payload]) => payload.op === "close").length, 150)
  console.log("Windows session script passed 150 UI cycles in the offline browser.")
}
withPage(test)
  .then(() => withPage(session))
  .catch(e => {
    console.error(e)
    process.exitCode = 1
  })

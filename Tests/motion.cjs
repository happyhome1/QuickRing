const assert = require("node:assert/strict")
const withPage = require("./bridge.cjs")
const long = process.argv.includes("--long")
const ms = long ? 60000 : 1500
withPage(async ({ page: p, shot }) => {
  const draws = () => p.evaluate(() => window.testDraws)
  await p.getByText("试用示例").click()
  await p.waitForFunction(() => document.querySelectorAll(".task-row").length === 5)
  await p.mouse.move(15, 15)
  await p.waitForTimeout(1050)
  await shot("orbit")
  const geometry = () =>
    p.evaluate(() => {
      const buttons = Array.from(document.querySelectorAll(".symbol"))
      const dial = document.querySelector(".dial").getBoundingClientRect()
      const pos = buttons.map(el => {
        const b = el.getBoundingClientRect()
        return { x: b.x + b.width / 2, y: b.y + b.height / 2, selected: el.ariaPressed === "true" }
      })
      return { pos, cx: dial.x + dial.width / 2, cy: dial.y + dial.height / 2 }
    })
  const start = await geometry()
  assert.equal(start.pos[0].selected, true)
  assert.ok(Math.abs(start.pos[0].x - start.cx + 152) < 3)
  assert.ok(Math.abs(start.pos[0].y - start.cy) < 2)
  for (const b of start.pos) assert.ok(Math.abs(Math.hypot(b.x - start.cx, b.y - start.cy) - 152) < 2)
  await p.mouse.click(start.pos[3].x, start.pos[3].y)
  await p.waitForFunction(() => document.querySelector("#content").dataset.view === "capture")
  await p.waitForTimeout(1050)
  const end = await geometry()
  assert.ok(Math.abs(end.pos[3].x - end.cx + 152) < 3)
  await p.mouse.move(end.pos[3].x, end.pos[3].y)
  await p.mouse.down()
  for (let i = 0; i <= 12; i++) {
    const angle = Math.PI + (i * Math.PI) / 36
    await p.mouse.move(end.cx + 152 * Math.cos(angle), end.cy + 152 * Math.sin(angle))
  }
  await p.mouse.up()
  await p.waitForTimeout(950)
  assert.equal((await geometry()).pos[2].selected, true, "drag snaps to adjacent item")
  const frames = await p.evaluate(async () => {
    let frame = 0,
      last = 0,
      steps = 0
    const samples = [],
      buttons = document.querySelectorAll(".symbol")
    return new Promise(resolve => {
      function measure(t) {
        if (last) samples.push(t - last)
        last = t
        if (frame++ % 7 === 0) buttons[(steps++ + 3) % 6].click()
        if (steps === 30) resolve(samples.sort((a, b) => a - b))
        else requestAnimationFrame(measure)
      }
      requestAnimationFrame(measure)
    })
  })
  console.log(
    "Headless Chromium, 30 changes, frames " +
      frames.length +
      ", P95 " +
      frames[Math.ceil(frames.length * 0.95) - 1].toFixed(2) +
      " ms"
  )
  if (long) {
    const before = await draws()
    await p.waitForTimeout(process.env.QUICKRING_WINDOWS_TEST === "1" ? 2650 : 11200)
    const after = await draws()
    assert.ok(after > before, "idle transition drawn")
    await p.waitForTimeout(1500)
    assert.equal(await draws(), after, "stops when idle")
    await p.keyboard.press("Tab")
    await p.waitForTimeout(300)
    assert.ok((await draws()) > after, "input resumes")
  }
  await p.locator(".hub").click()
  await p.waitForFunction(() => document.querySelector(".stage").classList.contains("collapsed"))
  await p.waitForTimeout(1200)
  const count = await draws()
  await p.waitForTimeout(ms)
  assert.equal(await draws(), count, "folded canvas must be still")
  await p.evaluate(() => window.quickRingEvent("show"))
  await p.waitForTimeout(250)
  assert.ok((await draws()) > count)
  await p.emulateMedia({ reducedMotion: "reduce" })
  await p.waitForTimeout(300)
  const reduced = await draws()
  await p.locator(".symbol").nth(4).click()
  await p.waitForTimeout(550)
  assert.equal(await draws(), reduced)
  console.log(
    "Motion passed — geometry, drag, " +
      (long ? "idle stop, restart, " : "") +
      "0 canvas draws in " +
      ms +
      " ms folded, reduced motion."
  )
}, "no-preference").catch(e => {
  console.error(e)
  process.exitCode = 1
})

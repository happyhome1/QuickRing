// Offline DOM checks exercise the native WebKit and WebView2 request shapes.
const windows = process.env.QUICKRING_WINDOWS_TEST === "1"
const { chromium } = require("playwright-core")
const { spawn } = require("node:child_process")
const { createInterface } = require("node:readline")
const { pathToFileURL } = require("node:url")
const path = require("node:path")
const { once } = require("node:events")

module.exports = async function withPage(test, reducedMotion = "reduce") {
  const web = await chromium.launch({
    channel: "chrome",
    headless: true,
    args: ["--disable-background-networking", "--disable-sync"],
  })
  const child = spawn(
    windows
      ? ".build/QuickRingWindowsChecks" + (process.platform === "win32" ? ".exe" : "")
      : ".build/debug/QuickRingChecks",
    ["--rpc"],
    { stdio: ["pipe", "pipe", "inherit"] }
  )
  const pending = [],
    messages = [],
    errors = [],
    outgoing = []
  createInterface({ input: child.stdout }).on("line", line => pending.shift()(line))
  function send(payload) {
    return new Promise(resolve => {
      pending.push(line => {
        if (process.env.QUICKRING_TRACE && !JSON.parse(line).ok) console.log("Failed", payload, line)
        messages.push([
          payload === "RESTART"
            ? { op: "_restart" }
            : payload === "APPROVE_TEST"
              ? { op: "_approve" }
              : payload.startsWith("TEST_NAS_")
                ? { op: payload }
                : JSON.parse(payload),
          JSON.parse(line),
        ])
        resolve(line)
      })
      child.stdin.write(payload + "\n")
    })
  }
  try {
    const context = await web.newContext({
      offline: true,
      viewport: { width: 1040, height: 550 },
      timezoneId: "America/New_York",
      reducedMotion,
    })
    const page = await context.newPage()
    page.setDefaultTimeout(4000)
    page.on("pageerror", error => {
      errors.push(error.message)
      console.error(error)
    })
    page.on("request", req => {
      if (!req.url().startsWith("file:")) outgoing.push(req.url())
    })
    page.on("console", message => {
      if (message.type() === "error") {
        errors.push(message.text())
        console.error(message.text())
      }
    })
    await page.exposeFunction("__send", send)
    await page.addInitScript(useWindows => {
      if (useWindows) {
        window.chrome ??= {}
        let deliver
        window.chrome.webview = {
          addEventListener: (_, listener) => (deliver = listener),
          postMessage: async text => {
            const { id, payload } = JSON.parse(text)
            deliver({ data: text })
            const reply = await window.__send(payload)
            deliver({ data: JSON.stringify({ id, reply }) })
          },
        }
      } else window.webkit = { messageHandlers: { quickRing: { postMessage: window.__send } } }
      window.testDraws = 0
      const clear = CanvasRenderingContext2D.prototype.clearRect
      CanvasRenderingContext2D.prototype.clearRect = function (...args) {
        if (this.canvas.classList.contains("iris")) window.testDraws++
        return clear.apply(this, args)
      }
    }, windows)
    await page.goto(pathToFileURL(path.resolve(".build/ui/index.html")).href)
    await page.waitForFunction(() => window.quickRingReady)
    const shot = async name => {
      if (process.env.QUICKRING_SHOTS)
        await page.screenshot({
          path: path.join(process.env.QUICKRING_SHOTS, name + ".png"),
          omitBackground: true,
        })
    }
    await test({ page, send, messages, errors, outgoing, shot })
    if (errors.length || outgoing.length) throw Error(JSON.stringify({ errors, outgoing }))
  } finally {
    const finished = once(child, "exit")
    child.stdin.end()
    await web.close()
    await finished
  }
}

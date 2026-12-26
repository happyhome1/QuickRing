// Run the actual extracted GUI program, one isolated WebView2 profile at a time.
// No global shortcuts, clipboard, calendar, normal profile or personal vault.
const assert = require("node:assert/strict")
const fs = require("node:fs")
const os = require("node:os")
const path = require("node:path")
const { spawn } = require("node:child_process")
const { performance } = require("node:perf_hooks")

async function check(exe, index, preview) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "QuickRing-Restart-"))
  const started = performance.now()
  let output = ""
  let failed = false
  try {
    const exit = await new Promise((resolve, reject) => {
      const child = spawn(exe, [preview ? "--self-test-visible" : "--self-test"], {
        cwd: dir,
        stdio: ["ignore", "pipe", "pipe"],
        env: { ...process.env, TEMP: dir, TMP: dir },
      })
      const collect = chunk => {
        if (output.length < 2048) output += chunk.toString("utf8")
      }
      child.stdout.on("data", collect)
      child.stderr.on("data", collect)
      let timeout = false
      const timer = setTimeout(() => {
        timeout = true
        child.kill()
      }, 60000)
      child.once("error", reject)
      child.once("close", (code, signal) => {
        clearTimeout(timer)
        if (timeout) reject(Error("Self-test did not exit within 60 seconds"))
        else resolve({ code, signal })
      })
    })
    const ms = Math.round(performance.now() - started)
    if (exit.code !== 0 || exit.signal || !output.includes("QuickRing Windows self-test passed")) {
      throw Error("Run " + index + " failed " + JSON.stringify(exit) + " " + output.trim().slice(0, 800))
    }
    const left = fs.readdirSync(dir).filter(name => name.startsWith("QuickRing-SelfTest-"))
    assert.equal(left.length, 0, "Self-test profile still present after exit")
    console.log("PASS", index, preview ? "visible" : "hidden", ms, "ms")
    return ms
  } catch (error) {
    failed = true
    throw error
  } finally {
    try {
      fs.rmSync(dir, { recursive: true, force: true, maxRetries: 20, retryDelay: 50 })
    } catch (error) {
      if (!failed) throw error
      console.error("Temporary profile cleanup also failed", error.code)
    }
  }
}

async function main() {
  assert.equal(process.platform, "win32", "Requires Windows")
  const [, , file, count = "20", flag] = process.argv
  assert(file && path.basename(file).toLowerCase() === "quickring.exe", "Provide a trusted QuickRing.exe")
  const exe = fs.realpathSync(file)
  const runs = Number(count)
  assert(Number.isInteger(runs) && runs > 0 && runs <= 50)
  assert(flag === undefined || flag === "--preview-once")
  const elapsed = []
  for (let i = 1; i <= runs; i++) {
    elapsed.push(await check(exe, i, flag === "--preview-once" && i === 1))
  }
  elapsed.sort((a, b) => a - b)
  const percentile = p => elapsed[Math.ceil(elapsed.length * p) - 1]
  console.log(
    JSON.stringify({ runs, medianMs: percentile(0.5), p95Ms: percentile(0.95), maxMs: percentile(1) })
  )
}

main().catch(error => {
  console.error(error.message)
  process.exitCode = 1
})

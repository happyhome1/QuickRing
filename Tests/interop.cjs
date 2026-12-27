// Copy only files produced by two isolated test processes. No vault on the
// developer's computer is discovered or opened.
const { spawn } = require("node:child_process")
const { createInterface } = require("node:readline")
const { once } = require("node:events")
const { randomUUID } = require("node:crypto")
const fs = require("node:fs")
const path = require("node:path")
const assert = require("node:assert/strict")
function transport(exe) {
  const child = spawn(exe, ["--rpc"], { stdio: ["pipe", "pipe", "inherit"] })
  const lines = createInterface({ input: child.stdout })[Symbol.asyncIterator]()
  let space = ""
  const call = async (op, data = {}) => {
    const msg = op === "TEST_DIRECTORY" ? op : JSON.stringify({ v: 1, op, space, ...data })
    child.stdin.write(msg + "\n")
    const { value, done } = await lines.next()
    assert(!done)
    const reply = JSON.parse(value)
    if (!reply.ok) throw Error(op + " failed " + reply.code + " " + reply.message)
    if (reply.meta) space = reply.meta.space
    return reply.data
  }
  return {
    call,
    async setup() {
      await call("vault.pick")
      const { path: dir } = await call("TEST_DIRECTORY")
      assert.equal(path.basename(dir), "QuickRing")
      assert.match(dir, /QuickRing-(Test|Checks)-/)
      this.dir = dir
    },
    async save(kind, fields, item, action = "edit") {
      return (
        await call("save", {
          kind,
          action: item ? action : "create",
          requestId: randomUUID(),
          ...fields,
          ...(item ? { id: item.id, version: item.version } : {}),
        })
      ).item
    },
    async close() {
      const done = once(child, "exit")
      child.stdin.end()
      const [code] = await done
      assert.equal(code, 0)
    },
  }
}
function copyNotes(from, to) {
  let count = 0
  for (const folder of ["待办", "快速收录", "收藏", "调度提示词"]) {
    const src = path.join(from.dir, folder)
    const dst = path.join(to.dir, folder)
    for (const name of fs.readdirSync(src)) {
      if (!name.endsWith(".md")) continue
      const p = path.join(src, name)
      assert(fs.lstatSync(p).isFile())
      fs.copyFileSync(p, path.join(dst, name))
      count++
    }
  }
  return count
}
async function roundtrip(a, b) {
  const source = await a.save("capture", {
    body: "一段灵感\n第二行 🌙",
    tags: ["镜头", "灵感"],
    source: "https://example.org/?a=1&b=2",
  })
  const task = await a.save("task", {
    sourceID: source.id,
    quick: "23:30-01:00 夜景拍摄",
    urgent: true,
    day: "2026-12-25",
  })
  const repeated = await a.save("task", {
    quick: "01:30 次日剪辑",
    day: "2027-11-07",
    startOffset: "-05:00",
    urgent: false,
  })
  const all = await a.save("task", {
    title: "三天拍摄",
    plan: { mode: "all_day", day: "2026-12-26", endDay: "2026-12-28" },
    urgent: false,
  })
  const fav = await a.save("favorite", {
    format: "网页",
    title: "镜头示例",
    source: "https://example.org/path?q=1&lang=zh",
    body: "中英混排 × 50 mm",
    tags: ["照片"],
    aliases: ["样片"],
  })
  fs.writeFileSync(
    path.join(a.dir, "调度提示词", "示例卡片.md"),
    "---\nqr_kind: 调度提示词\nqr_order: 3\n---\n只保留这个正文。"
  )
  const captureDir = path.join(a.dir, "快速收录")
  const filename = path.join(
    captureDir,
    fs.readdirSync(captureDir).find(n => n.endsWith(".md"))
  )
  const doc = fs.readFileSync(filename, "utf8")
  fs.writeFileSync(
    filename,
    "\ufeff" +
      doc
        .replace(
          /tags: .*?\n/,
          "# 笔记属性\ntags:\n  - 其他标签\n  - QuickRing/镜头\n  - QuickRing/灵感\nproject: 纪录片\n"
        )
        .replaceAll("\n", "\r\n")
  )
  assert.equal(copyNotes(a, b), 6)
  await b.call("vault.refresh")
  const other = await b.call("detail", { id: task.id })
  assert.equal(other.urgent, true)
  assert.equal(other.plan.endDay, "2026-12-26")
  assert.equal(other.plan.zone, "America/New_York")
  assert.equal(other.minutes, 90)
  assert.equal((await b.call("detail", { id: repeated.id })).plan.startOffset, "-05:00")
  assert.equal(other.sourceID, source.id)
  assert.deepEqual(other.tags, ["镜头", "灵感"])
  assert.equal((await b.call("list", { scope: "search", query: "#镜头 ＃灵感" })).total, 2)
  assert.equal((await b.call("list", { scope: "search", query: "夜景", tags: ["灵感"] })).total, 1)
  const cap = await b.call("detail", { id: source.id })
  assert.equal(cap.body.replaceAll("\r\n", "\n"), "一段灵感\n第二行 🌙")
  assert.deepEqual(cap.tags, ["镜头", "灵感"])
  assert.equal(cap.linked[0].id, task.id)
  const item = await b.call("detail", { id: fav.id })
  assert.deepEqual(item.aliases, ["样片"])
  assert.equal(item.source, "https://example.org/path?q=1&lang=zh")
  assert.equal((await b.call("detail", { id: all.id })).plan.endDay, "2026-12-28")
  const skill = (await b.call("list", { scope: "skills", query: "示例卡片" })).items[0]
  assert.equal((await b.call("copy", { id: skill.id, version: skill.version })).testText, "只保留这个正文。")
  await b.save(
    "capture",
    { body: "校对后的原文\n第二行 🌙", tags: ["剪辑"], source: "https://example.org/" },
    cap
  )
  const tagged = await b.save(
    "task",
    { title: other.title, plan: other.plan, tags: ["镜头", "项目/样片"] },
    other
  )
  await b.save("task", { value: true }, tagged, "done")
  await b.save("favorite", { value: true }, item, "pin")
  assert.equal(copyNotes(b, a), 6)
  await a.call("vault.refresh")
  const edited = await a.call("detail", { id: source.id })
  assert.deepEqual(edited.tags, ["剪辑"])
  assert.equal(edited.body.replaceAll("\r\n", "\n"), "校对后的原文\n第二行 🌙")
  assert.equal((await a.call("detail", { id: task.id })).done, true)
  assert.deepEqual((await a.call("detail", { id: task.id })).tags, ["镜头", "项目/样片"])
  assert.equal((await a.call("detail", { id: fav.id })).pinned, true)
  const final = fs.readFileSync(filename, "utf8")
  for (const text of ["\ufeff---\r\n", "# 笔记属性", "其他标签", "project: 纪录片", "QuickRing/剪辑"])
    assert(final.includes(text), text)
  assert(!final.replaceAll("\r\n", "").includes("\n"))
}
async function run() {
  for (const reverse of [false, true]) {
    const mac = transport(".build/debug/QuickRingChecks"),
      win = transport(".build/QuickRingWindowsChecks")
    try {
      await Promise.all([mac.setup(), win.setup()])
      await (reverse ? roundtrip(win, mac) : roundtrip(mac, win))
      console.log(
        (reverse ? "Windows → Mac → Windows" : "Mac → Windows → Mac") +
          " · 6 Markdown files, saved metadata, source links and CRLF passed."
      )
    } finally {
      await Promise.all([mac.close(), win.close()])
    }
  }
}
run().catch(e => {
  console.error(e)
  process.exitCode = 1
})

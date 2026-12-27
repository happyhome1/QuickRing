// The view receives sanitized fields, never a filesystem API or runnable note content.
type Args = Record<string, unknown>
type Space = "" | "personal" | "example" | "vault"
type Home = "tasks" | "capture" | "skills" | "favorites"
type View =
  | Home
  | "welcome"
  | "new"
  | "history"
  | "settings"
  | "review"
  | "taskEditor"
  | "captureDetail"
  | "captureEditor"
  | "favoriteDetail"
  | "favoriteEditor"
  | "trash"
  | "calendars"
  | "schedule"
  | "search"
  | "tagCatalog"
type Kind = "task" | "capture" | "favorite" | "skill"
type Plan = {
  mode: "task" | "all_day" | "timed"
  day: string
  start: string
  endDay: string
  end: string
  zone: string
  startOffset: string
  endOffset: string
}
type Row = {
  id: string
  kind: Kind
  title: string
  version: string
  createdDay: string
  tags: string[]
  plan: Plan
  urgent: boolean
  done: boolean
  sourceID: string
  format: "网页" | "文档"
  pinned: boolean
  builtIn?: boolean
  calendarState?: string
  linkedID?: string
  prior?: boolean
  period?: string
  firstDay?: string
  lastDay?: string
}
type Detail = Row & {
  body: string
  source: string
  aliases: string[]
  minutes?: number
  linked?: Row[]
  reference?: Row
}
type Saved = { item: Row; linked?: boolean; replayed?: boolean }
type Preview = {
  plan: Plan
  period: string
  minutes: number
  firstDay: string
  lastDay: string
  title?: string
}
type Listing = { items: Row[]; total: number; tags: string[]; skipped: number }
type Preferences = {
  skin: "mist" | "night"
  motion: "orbit" | "fixed" | "off"
  home: Home
  showOrb: boolean
  orbSize: "small" | "standard" | "large"
  keepOpen: boolean
  hotkey: string
  recap: boolean
  recapTime: string
  morning: boolean
}
type AppMeta = {
  space: Space
  vault: {
    connected: boolean
    label: string
    needsAccess: boolean
    network?: boolean
    paused?: boolean
    initial?: boolean
  }
  prefs: Preferences
  badge: { pending: number; urgent: number }
  today: string
  zone: string
  indexDirty: boolean
  skipped: number
}
type Route = {
  view: View
  id?: string
  version?: string
  day?: string
  jump?: string
  query?: string
  filter?: string
  tags?: string[]
  scroll?: number
  explicit?: boolean
}
type Drafts = {
  quick: { quick: string; day: string; urgent: boolean; requestId: string }
  task: {
    title: string
    tags?: string
    plan: Plan
    urgent: boolean
    requestId: string
    id?: string
    version?: string
    sourceID?: string
    sourceTitle?: string
    minutes?: number
    fromQuick?: string
  }
  taskEdit: Drafts["task"]
  favoriteEdit: FavoriteDraft
  capture: CaptureDraft
  captureEdit: CaptureDraft
  favorite: FavoriteDraft
}
type DraftName = keyof Drafts
type Action = () => unknown
type Choice = [value: string, title: string, tone?: string]
type UIEventName =
  | "show"
  | "focus"
  | "fold"
  | "clock"
  | "settings"
  | "capture"
  | "review"
  | "morning"
  | "refresh"
  | "connected"
  | "calendars"
  | "quit"
  | "tasks"
interface RingWebView {
  postMessage: (value: string) => void
  addEventListener: (event: "message", listener: (e: MessageEvent) => void) => void
}
interface Window {
  chrome?: { webview?: RingWebView }
  createRing: (select: (index: number) => void) => {
    update: (index: number) => void
    chooseMode: (mode: Preferences["motion"]) => void
    foldState: (closed: boolean) => void
    repaint: () => void
  }
  webkit: { messageHandlers: { quickRing: { postMessage: (payload: string) => Promise<string> } } }
  quickRingEvent: (event: UIEventName) => Promise<void>
  quickRingReady: boolean
}

// WebView2 delivers replies asynchronously. Only a numbered native response
// can resolve a request. Echoes of requests have no reply field.
const windowsView = window.chrome?.webview
const isWindows = !!windowsView
if (isWindows) {
  appWindowGeometry()
  window.addEventListener("resize", appWindowGeometry)
}
function appWindowGeometry() {
  const root = document.documentElement
  root.classList.add("quickring-win")
  const scale = Math.min(innerWidth / 1040, innerHeight / 550)
  root.style.setProperty("--desktop-scale", String(scale))
  root.style.setProperty("--dialog-left", 98 * scale + "px")
}
const replies = new Map<number, (reply: string) => void>()
windowsView?.addEventListener("message", e => {
  if (typeof e.data !== "string") return
  const value = JSON.parse(e.data)
  if (typeof value.event === "string" && window.quickRingReady) {
    void window.quickRingEvent(value.event)
  } else if (typeof value.reply === "string" && replies.has(value.id)) {
    replies.get(value.id)!(value.reply)
    replies.delete(value.id)
  }
})
function nativeRequest(id: number, payload: string) {
  const view = windowsView
  if (!view) return window.webkit.messageHandlers.quickRing.postMessage(payload)
  return new Promise<string>((resolve, reject) => {
    replies.set(id, resolve)
    try {
      view.postMessage(
        JSON.stringify({ id, payload, zone: Intl.DateTimeFormat().resolvedOptions().timeZone })
      )
    } catch (error) {
      replies.delete(id)
      reject(error)
    }
  })
}
const find = <T extends Element = HTMLElement>(selector: string, scope: ParentNode = document) =>
  scope.querySelector<T>(selector)!
const appRoot = find("#dial-preview"),
  content = find("#content"),
  dialogBox = find<HTMLDialogElement>("dialog")
const symbols = [...document.querySelectorAll<HTMLButtonElement>(".symbol")]
const views = ["tasks", "favorites", "new", "capture", "skills", "history"] as const
const names = ["我的待办", "收藏", "新建", "快速收录", "技能", "历史"]
let meta: AppMeta, motion: ReturnType<Window["createRing"]>
let page: Route = { view: "welcome" },
  stack: Route[] = []
let renderToken = 0,
  busy = false,
  composing = false
let drafts: Partial<Drafts> = {}
let firstEscape: (() => boolean) | undefined
let submitKey: Action | undefined
let refocus: (() => void) | undefined
let noticeTimer = 0
let lastResponse = 0,
  callCount = 0

class RingFailure extends Error {
  constructor(
    readonly code: string,
    message: string,
    readonly info: Args = {}
  ) {
    super(message)
  }
}
async function rpc<T = Args>(op: string, args: Args = {}): Promise<T> {
  if (op === "save" && meta?.space === "vault" && meta.vault.network) await flushDrafts()
  const sequence = ++callCount
  const payload = JSON.stringify({ ...args, v: 1, op, space: meta?.space || "" })
  const response = JSON.parse(await nativeRequest(sequence, payload))
  if (!response.ok) throw new RingFailure(response.code, response.message, response.info)
  if (response.meta && sequence > lastResponse) {
    lastResponse = sequence
    const old = meta
    meta = response.meta
    if (
      !old ||
      old.space !== meta.space ||
      old.prefs.skin !== meta.prefs.skin ||
      old.prefs.motion !== meta.prefs.motion ||
      old.skipped !== meta.skipped ||
      old.indexDirty !== meta.indexDirty ||
      old.vault.label !== meta.vault.label ||
      old.vault.network !== meta.vault.network ||
      old.vault.paused !== meta.vault.paused ||
      old.vault.initial !== meta.vault.initial
    ) {
      updateShell(old)
    }
  }
  return response.data as T
}

function make<K extends keyof HTMLElementTagNameMap>(tag: K, className = "", text = "") {
  const el = document.createElement(tag)
  if (className) el.className = className
  if (text) el.textContent = text
  return el
}
function box(className: string, ...nodes: (Node | string)[]) {
  const el = make("div", className)
  el.append(...nodes)
  return el
}
function label(text: string, className = "") {
  return make("span", className, text)
}
function icon(key: string) {
  const svg = document.createElementNS("http://www.w3.org/2000/svg", "svg")
  const use = document.createElementNS(svg.namespaceURI, "use")
  svg.setAttribute("aria-hidden", "true")
  use.setAttribute("href", "#lib-" + key)
  svg.append(use)
  return svg
}
function btn(title: string, className: string, handler: Action, symbol?: string) {
  const b = make("button", className)
  b.type = "button"
  if (symbol) b.append(icon(symbol))
  if (title) b.append(title)
  b.onclick = () => run(handler)
  return b
}
function glyph(key: string, title: string, handler: Action, style = "") {
  const b = btn("", "ico " + style, handler, key)
  b.title = title
  b.setAttribute("aria-label", title)
  return b
}
function pressed(b: HTMLButtonElement, active: boolean) {
  b.setAttribute("aria-pressed", String(active))
  return b
}
function control(desc: string, value = "", type = "text", placeholder = desc) {
  const el = make("input")
  el.type = type
  el.value = value
  el.placeholder = placeholder
  el.autocomplete = "off"
  el.spellcheck = false
  el.setAttribute("aria-label", desc)
  return el
}
function multiline(desc: string, value: string, hint: string, rows = 3) {
  const el = make("textarea")
  el.value = value
  el.placeholder = hint
  el.rows = rows
  el.spellcheck = false
  el.setAttribute("aria-label", desc)
  return el
}
function field(title: string, ...nodes: Node[]) {
  const el = make("label", "field")
  el.append(label(title, "field-name"), ...nodes)
  return el
}
function empty(title: string, sub: string, symbol = "check") {
  return box("empty", box("empty-mark", icon(symbol)), make("strong", "", title), label(sub))
}
function scrollBox(name = "") {
  const el = box("scroll " + name)
  el.tabIndex = -1
  el.onscroll = () => {
    if (el.isConnected) page.scroll = el.scrollTop
  }
  return el
}
function reveal(el: HTMLElement, id?: string) {
  const item = id && [...el.querySelectorAll<HTMLElement>("[data-id]")].find(n => n.dataset.id === id)
  if (item) {
    item.classList.add("just-saved")
    item.scrollIntoView({ block: "nearest" })
    page.jump = undefined
  } else if (page.scroll) el.scrollTop = page.scroll
}
function autoFocus(el: HTMLElement) {
  refocus = () => {
    if (el.isConnected && !dialogBox.open) el.focus({ preventScroll: true })
  }
  refocus()
}
function handleReturn(el: HTMLElement, fn: Action) {
  el.addEventListener("keydown", e => {
    if (e.key === "Enter" && !e.shiftKey && !e.altKey && !imeActive(e)) {
      e.preventDefault()
      e.stopPropagation()
      if (!e.repeat) run(fn)
    }
  })
}
function imeActive(e: KeyboardEvent) {
  return composing || e.isComposing || e.keyCode === 229
}
function heading(title: string, detail = "") {
  find("#heading").textContent = title
  find("#stamp").textContent = detail
}
function stamp(text: string) {
  find("#stamp").textContent = text
}
function notifyUser(text: string, undo?: Action, actionName = "撤销", error = false) {
  const notice = find("#notice")
  clearTimeout(noticeTimer)
  notice.replaceChildren(label(text))
  if (undo) notice.append(btn(actionName, "", undo))
  notice.className = error ? "error" : ""
  notice.hidden = false
  noticeTimer = window.setTimeout(() => (notice.hidden = true), undo ? 7000 : error ? 5200 : 2100)
}
function report(error: unknown) {
  if (error instanceof RingFailure && error.code === "CANCEL") return
  const message = error instanceof RingFailure ? error.message : "操作未完成，请再试一次。"
  if (
    error instanceof RingFailure &&
    error.code.startsWith("NAS") &&
    meta?.space === "vault" &&
    meta.vault.network
  ) {
    run(() => rpc("status"))
    notifyUser(
      message,
      error.code === "NAS_CHANGED" ? settings : reconnectNAS,
      error.code === "NAS_CHANGED" ? "检查目录" : "重新载入",
      true
    )
  } else if (error instanceof RingFailure && ["CONFLICT", "MISSING", "CHANGED"].includes(error.code)) {
    notifyUser(
      message,
      async () => {
        await rpc("rescan")
        await go({ view: meta.prefs.home })
        notifyUser("已重新载入，草稿保留在本机")
      },
      "重新载入",
      true
    )
  } else notifyUser(message, undefined, "", true)
  if (!(error instanceof RingFailure)) console.error(error)
}
function run(action: Action) {
  try {
    Promise.resolve(action()).catch(report)
  } catch (e) {
    report(e)
  }
}
async function exclusive(action: Action) {
  if (busy || composing) return
  busy = true
  appRoot.setAttribute("aria-busy", "true")
  // Freeze the current form while its snapshot is being committed; keep dialogs operable.
  const active = document.activeElement
  const fields = [
    ...content.querySelectorAll<HTMLInputElement | HTMLTextAreaElement>("input,textarea"),
  ].filter(el => !el.readOnly)
  fields.forEach(el => (el.readOnly = true))
  try {
    await action()
  } finally {
    busy = false
    fields.forEach(el => (el.readOnly = false))
    appRoot.removeAttribute("aria-busy")
    if (active instanceof HTMLElement && active.isConnected && !dialogBox.open)
      active.focus({ preventScroll: true })
  }
}
function ask(title: string, note: string, choices: Choice[]): Promise<string> {
  if (dialogBox.open) return Promise.resolve("")
  return new Promise(resolve => {
    const head = make("h2", "", title)
    head.id = "dialog-title"
    const buttons = box("actions")
    const finish = (value: string) => {
      dialogBox.close()
      resolve(value)
    }
    dialogBox.oncancel = e => {
      e.preventDefault()
      finish("")
    }
    for (const [value, text, tone] of choices) {
      buttons.append(btn(text, tone || "muted-button", () => finish(value)))
    }
    dialogBox.replaceChildren(head, make("p", "", note), buttons)
    dialogBox.showModal()
  })
}
async function confirmAction(title: string, note: string, yes: string, danger = false) {
  return Boolean(
    await ask(title, note, [
      ["", "取消"],
      ["yes", yes, danger ? "danger-solid" : "primary"],
    ])
  )
}
function splitTags(value: string) {
  const unique = new Map<string, string>()
  for (const raw of value.split(/[\s,，、;；]+/)) {
    const name = raw.replace(/^[#＃]+/u, "").replace(/^quickring\//i, "")
    const key = name.toLowerCase()
    if (name && !unique.has(key)) unique.set(key, name)
  }
  return [...unique.values()]
}
function splitAliases(value: string) {
  return value
    .split(/[\n,，、;；]+/)
    .map(s => s.trim())
    .filter(Boolean)
}
function chips(tags: string[]) {
  const result = box("chips")
  tags.forEach(t => result.append(label("#" + t, "chip")))
  return result
}
function idOf(row: Row) {
  return { id: row.id, version: row.version }
}
function newId() {
  return crypto.randomUUID()
}
async function modify(row: Row, action: string, args: Args = {}) {
  return rpc<Saved>("save", { ...args, ...idOf(row), kind: row.kind, action, requestId: newId() })
}
async function removeItem(row: Row, success: Action) {
  const keepRemote =
    row.kind === "task" && meta.space !== "example"
      ? " 日历中的日程会保留，需要撤销时请先打开该待办的日历面板。"
      : ""
  if (
    !(await confirmAction(
      "移到最近移除？",
      "「" + row.title + "」可以在偏好设置里恢复。" + keepRemote,
      "移除",
      true
    ))
  )
    return
  await exclusive(async () => {
    await rpc("trash", idOf(row))
    await success()
    notifyUser("已移到最近移除", async () => {
      await rpc("restore", idOf(row))
      await reloadPage()
      notifyUser("已恢复")
    })
  })
}
async function copyItem(row: Row, body = false) {
  await rpc("copy", { ...idOf(row), body })
  notifyUser(row.kind === "favorite" && !body ? "已复制地址" : "已复制正文")
}

// Drafts have distinct keys per space. Flush the old space before switching or quitting.
const dirty = new Set<DraftName>()
let draftTimer = 0,
  writeQueue: Promise<void> = Promise.resolve()
function keep<K extends DraftName>(key: K, value?: Drafts[K]) {
  if (value) drafts[key] = value
  else delete drafts[key]
  dirty.add(key)
  clearTimeout(draftTimer)
  draftTimer = window.setTimeout(() => run(flushDrafts), 160)
}
function flushDrafts() {
  clearTimeout(draftTimer)
  writeQueue = writeQueue
    .catch(() => {})
    .then(async () => {
      for (const key of [...dirty]) {
        const value = drafts[key] ? JSON.stringify(drafts[key]) : ""
        dirty.delete(key)
        try {
          await rpc("draft.set", { key, value })
        } catch (e) {
          dirty.add(key)
          throw e
        }
      }
    })
  return writeQueue
}
function loadDrafts(values: Record<string, string>) {
  drafts = {}
  dirty.clear()
  for (const [key, value] of Object.entries(values)) {
    if (
      ["quick", "task", "taskEdit", "capture", "captureEdit", "favorite", "favoriteEdit"].includes(key) &&
      value
    ) {
      try {
        Object.assign(drafts, { [key]: JSON.parse(value) })
      } catch {
        notifyUser("有一份草稿无法读取")
      }
    }
  }
}
function discardDraft(key: DraftName, after: Action) {
  return async () => {
    if (
      drafts[key] &&
      !(await confirmAction("放弃这次输入？", "原记录会保留，草稿将从本机清除。", "放弃草稿", true))
    )
      return
    keep(key)
    await flushDrafts()
    await after()
  }
}
async function resolveDraft(key: "favoriteEdit" | "taskEdit" | "captureEdit" | "task", same: boolean) {
  if (same || !drafts[key]) return true
  const answer = await ask("有一份未完成的草稿", "继续上次的内容，或放弃它再开始这次操作。", [
    ["", "取消"],
    ["drop", "放弃旧草稿", "danger"],
    ["resume", "继续上次", "primary"],
  ])
  if (answer === "resume") {
    await go(
      {
        view:
          key === "task" || key === "taskEdit"
            ? "taskEditor"
            : key === "favoriteEdit"
              ? "favoriteEditor"
              : "captureEditor",
        id: drafts[key]?.id,
      },
      true
    )
  }
  if (answer === "drop") {
    keep(key)
    return true
  }
  return false
}
function updateShell(old?: AppMeta) {
  appRoot.dataset.skin = meta.prefs.skin
  const space = find<HTMLButtonElement>(".space-tag")
  space.hidden = !meta.space
  find(".find-all").hidden = !meta.space
  const network = meta.space === "vault" && meta.vault.network
  space.textContent = network
    ? meta.vault.paused
      ? "NAS 暂停"
      : meta.vault.initial
        ? "NAS 连接中"
        : "NAS"
    : meta.space === "example"
      ? "示例"
      : meta.space === "vault"
        ? "Obsidian"
        : "本机"
  space.classList.toggle("offline", !!network && !!meta.vault.paused)
  space.title = meta.space === "vault" ? meta.vault.label + "/QuickRing" : "切换空间与连接"
  space.classList.toggle("demo", meta.space === "example")
  const warn = meta.indexDirty || meta.skipped > 0 || !!meta.vault.paused
  find(".prefs").classList.toggle("warning", warn)
  find(".theme").replaceChildren(icon(meta.prefs.skin === "night" ? "sun" : "moon"))
  if (motion && old?.prefs.motion !== meta.prefs.motion) motion.chooseMode(meta.prefs.motion)
  if (motion && old?.prefs.skin !== meta.prefs.skin) motion.repaint()
}
async function activePrefs(key: keyof Preferences, value: string | boolean) {
  await rpc("prefs.set", { key, value })
}
function dayLabel(day: string, showWeekday = true) {
  const [year, month, n] = day.split("-").map(Number)
  const date = new Date(Date.UTC(year, month - 1, n))
  return (
    (year === Number(meta.today.slice(0, 4)) ? "" : year + "年") +
    month +
    "月" +
    n +
    "日" +
    (showWeekday ? " 周" + "日一二三四五六"[date.getUTCDay()] : "")
  )
}
async function shift(day: string, days: number) {
  return (await rpc<{ day: string }>("day.shift", { day, days })).day
}
function labeledSearch(desc: string, value: string, callback: (text: string) => void) {
  const el = control(desc, value, "search")
  const bar = box("search", icon("search"), el)
  el.oninput = () => {
    if (!composing) callback(el.value)
  }
  el.addEventListener("compositionend", () => callback(el.value))
  el.onkeydown = e => {
    if (imeActive(e) || e.key !== "Escape" || !el.value) return
    e.preventDefault()
    e.stopPropagation()
    el.value = ""
    callback("")
  }
  return { bar, el }
}

type EditKey = "taskEdit" | "favoriteEdit" | "captureEdit"
// Stale or missing records should never strand an edit inside SQLite.
async function loadForEdit(key: EditKey, id: string, token: number) {
  const draft = drafts[key]
  let row: Detail | undefined
  try {
    row = await rpc<Detail>("detail", { id })
  } catch (e) {
    if (!draft || !(e instanceof RingFailure) || e.code !== "MISSING") throw e
  }
  if (!draft || draft.version === row?.version || token !== renderToken) return row
  const fresh = key === "taskEdit" ? "task" : key === "favoriteEdit" ? "favorite" : "capture"
  const note = row
    ? "原记录有新版本。继续编辑前，请先处理这份草稿。"
    : "找不到原记录。草稿仍在本机，可转为新建内容。"
  const area = scrollBox("detail")
  heading("保留的编辑草稿")
  area.append(box("callout", label(note, "warm")))
  if ("title" in draft) area.append(make("h2", "", draft.title))
  if (!("body" in draft) && draft.tags) area.append(chips(splitTags(draft.tags)))
  if ("body" in draft)
    area.append(
      make("p", "body-text", draft.body),
      box("source", label(draft.source)),
      chips(splitTags(draft.tags))
    )
  else
    area.append(
      label(
        [draft.plan.day, draft.plan.start, draft.plan.endDay, draft.plan.end].filter(Boolean).join(" "),
        "sub"
      )
    )
  const convert = async () => {
    if (
      drafts[fresh] &&
      !(await confirmAction(
        "替换已有的新建草稿？",
        "此分类另有一份新建草稿。替换后只会保留当前这份编辑内容。",
        "替换草稿",
        true
      ))
    )
      return
    const identity = { id: undefined, version: undefined, requestId: newId() }
    if (key === "taskEdit" && drafts.taskEdit)
      keep("task", { ...drafts.taskEdit, ...identity, sourceID: undefined, sourceTitle: undefined })
    if (key === "captureEdit" && drafts.captureEdit) keep("capture", { ...drafts.captureEdit, ...identity })
    if (key === "favoriteEdit" && drafts.favoriteEdit)
      keep("favorite", { ...drafts.favoriteEdit, ...identity })
    await flushDrafts()
    keep(key)
    await flushDrafts()
    await go({ view: "new", filter: fresh })
    notifyUser("已转为新建草稿，检查后再保存")
  }
  content.append(
    area,
    box(
      "footer",
      btn("放弃草稿", "plain", discardDraft(key, row ? reloadPage : back)),
      box("spacer"),
      btn("转为新建草稿", "primary", convert)
    )
  )
  return undefined
}

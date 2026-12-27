type CaptureDraft = {
  requestId: string
  body: string
  tags: string
  source: string
  id?: string
  version?: string
}

function drawCapture(isNew: boolean, edit?: Detail) {
  const key = edit ? "captureEdit" : "capture"
  const initial: CaptureDraft = edit
    ? { ...idOf(edit), body: edit.body, tags: edit.tags.join(" "), source: edit.source, requestId: newId() }
    : { requestId: newId(), body: "", tags: "", source: "" }
  const d = drafts[key] || initial
  if (!isNew) heading(edit ? "编辑收录" : "快速收录", drafts[key] ? "已恢复草稿" : "")
  const area = multiline("收录正文", d.body, "记个想法，或粘贴一段内容…", edit || isNew ? 5 : 2)
  area.maxLength = 60000
  const tags = control("收录标签", d.tags, "text", "多个标签用空格分隔")
  const source = control("收录来源", d.source, "text", "链接、文档或出处")
  source.maxLength = 3000
  const save = () =>
    exclusive(async () => {
      if (!d.body.trim()) {
        area.focus()
        return notifyUser("请输入收录内容")
      }
      const saved = await rpc<Saved>("save", {
        kind: "capture",
        action: edit ? "edit" : "create",
        requestId: d.requestId,
        id: d.id,
        version: d.version,
        body: d.body,
        source: d.source,
        tags: splitTags(d.tags),
      })
      keep(key)
      await flushDrafts()
      if (edit) await back()
      else await go({ view: "capture", jump: saved.item.id })
      if (edit) notifyUser("已更新收录")
      else notifyUser("已收录", () => openTask(undefined, saved.item), "转待办")
    })
  const onChange = () => {
    d.body = area.value
    d.tags = tags.value
    d.source = source.value
    keep(key, d.body || d.tags || d.source || edit ? d : undefined)
  }
  for (const input of [area, tags, source]) {
    input.oninput = onChange
    handleReturn(input, save)
  }
  const tray = box("composer capture-composer", area)
  const tagRow = box("capture-tags", box("row extras", icon("hash"), tags), tagAssist(tags))
  const sourceRow = box("row extras", icon("chain"), source)
  tagRow.hidden = !d.tags && !isNew && !edit
  sourceRow.hidden = !d.source && !isNew && !edit
  const toggle = (which: "tags" | "source", forceClose = false) => {
    const row = which === "tags" ? tagRow : sourceRow
    const input = which === "tags" ? tags : source
    const button = which === "tags" ? tagButton : sourceButton
    row.hidden = forceClose || !row.hidden
    pressed(button, !row.hidden || !!input.value)
    if (row.hidden) area.focus()
    else input.focus()
  }
  const tagButton = pressed(
    glyph("hash", "补充标签", () => toggle("tags")),
    !tagRow.hidden
  )
  const sourceButton = pressed(
    glyph("chain", "补充来源", () => toggle("source")),
    !sourceRow.hidden
  )
  firstEscape = () => {
    if (!sourceRow.hidden && (document.activeElement === source || tagRow.hidden)) {
      toggle("source", true)
      return true
    }
    if (!tagRow.hidden) {
      toggle("tags", true)
      return true
    }
    return false
  }
  const send = btn(edit ? "保存修改" : "收录", "primary small", save, "return")
  tray.append(
    tagRow,
    sourceRow,
    box("row capture-buttons", tagButton, sourceButton, box("spacer"), label("Shift ↵ 换行", "hint"), send)
  )
  if (isNew || edit) {
    const form = scrollBox("form")
    form.append(tray)
    content.append(
      form,
      box(
        "footer",
        btn("放弃草稿", "plain", discardDraft(key, isNew ? reloadPage : back)),
        box("spacer"),
        label(meta.space === "vault" ? "按回车保存到 Obsidian" : "按回车保存到本机")
      )
    )
  } else {
    content.append(tray)
    captureList()
  }
  autoFocus(area)
  submitKey = save
}
function captureList() {
  const route = page
  const list = scrollBox("capture-list")
  let sequence = 0
  const { bar } = labeledSearch("查找收录或 #标签", route.query || "", query => {
    route.query = query
    route.scroll = 0
    run(() => load())
  })
  const caption = label("最近收录", "section-title")
  content.append(box("row list-heading", caption, box("spacer"), bar), list)
  async function load(offset = 0) {
    const id = ++sequence
    const result = await rpc<Listing>("list", { scope: "captures", query: route.query, offset, limit: 40 })
    if (!list.isConnected || id !== sequence) return
    caption.textContent = (route.query ? "搜索结果" : "最近收录") + " · " + result.total
    if (!offset) list.replaceChildren()
    list.querySelector(".load-more")?.remove()
    if (!result.total)
      list.append(
        empty(
          route.query ? "没有匹配的收录" : "把刚才的想法记下来",
          route.query ? "换个关键词再试。" : "按回车保存，之后可以转成待办。",
          "pencil"
        )
      )
    for (const row of result.items) {
      const head = btn("", "item-main", () => go({ view: "captureDetail", id: row.id }, true))
      head.append(
        label(row.title, "title"),
        box(
          "caption",
          label(row.createdDay === meta.today ? "今天" : dayLabel(row.createdDay, false)),
          chips(row.tags)
        )
      )
      const task = btn(row.linkedID ? "看待办" : "转待办", "mini", () =>
        row.linkedID ? openTask(row.linkedID) : openTask(undefined, row)
      )
      const item = box("item", head, task)
      item.dataset.id = row.id
      list.append(item)
    }
    const next = offset + result.items.length
    if (next < result.total) list.append(btn("显示更多", "plain load-more", () => load(next)))
    if (!offset) reveal(list, route.jump)
  }
  run(() => load())
}
async function drawCaptureDetail(token: number, edit = false) {
  const id = edit ? drafts.captureEdit?.id || page.id : page.id
  const item = edit && id ? await loadForEdit("captureEdit", id, token) : await rpc<Detail>("detail", { id })
  if (token !== renderToken || !item) return
  if (edit) return drawCapture(false, item)
  heading("收录详情", dayLabel(item.createdDay, false))
  const area = scrollBox("detail")
  area.append(make("p", "body-text", item.body))
  if (item.source) area.append(box("source", icon("chain"), label(item.source)))
  if (item.tags.length) area.append(linkedTags(item.tags))
  if (meta.space === "vault") area.append(noteButton(item))
  const active = item.linked?.find(t => !t.done)
  if (item.linked?.length) {
    area.append(make("h3", "section-title", "关联待办"))
    for (const row of item.linked) {
      area.append(
        btn(
          (row.done ? "已完成 · " : "未完成 · ") + row.title,
          "plain truncate",
          () => openTask(row.id),
          "check"
        )
      )
    }
  }
  const editRow = async () => {
    if (await resolveDraft("captureEdit", drafts.captureEdit?.id === item.id))
      await go({ view: "captureEditor", id: item.id }, true)
  }
  const remove = () =>
    removeItem(item, () => {
      if (drafts.captureEdit?.id === item.id) keep("captureEdit")
      return go({ view: "capture" })
    })
  content.append(
    area,
    box(
      "footer",
      glyph("trash", "移除收录", remove, "danger"),
      btn("编辑", "plain", editRow, "pencil"),
      btn("复制正文", "plain", () => copyItem(item, true), "copy"),
      box("spacer"),
      btn(
        active ? "看待办" : "转待办",
        "primary",
        () => (active ? openTask(active.id) : openTask(undefined, item)),
        "check"
      )
    )
  )
}

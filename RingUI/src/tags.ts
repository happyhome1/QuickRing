type TagCount = { name: string; count: number }

// Only peel off complete, separate hashtags at the end. Keep issue references
// inside a sentence, URL fragments, punctuation and C# in the title.
function quickParts(value: string) {
  let quick = value.trim()
  const tokens: string[] = []
  while (quick) {
    const m = /\s+[#＃]([\p{L}\p{M}\p{N}_-]+(?:\/[\p{L}\p{M}\p{N}_-]+)*)$/u.exec(quick)
    if (!m) break
    quick = quick.slice(0, m.index).trimEnd()
    tokens.unshift(m[1])
  }
  return { quick, tags: splitTags(tokens.join(" ")) }
}

function tagButtonFor(name: string, action: Action, selected = false, count?: number) {
  const b = pressed(btn("", "tag-choice", action), selected)
  b.append(label("#" + name))
  if (selected) b.append(icon("close"))
  else if (count !== undefined) b.append(label(String(count), "tag-count"))
  b.title = selected ? "移除 #" + name : "#" + name + (count !== undefined ? " · " + count + " 条" : "")
  b.setAttribute("aria-label", b.title)
  return b
}

// Fetch suggestions just once per editor, and only when the field is used.
// Both suggestions and selected tags are plain text, including imported YAML.
function tagAssist(input: HTMLInputElement) {
  const tray = box("tag-strip editor-tags")
  tray.hidden = true
  let suggestions: TagCount[] = []
  let asked = false
  const update = (names: string[]) => {
    input.value = names.join(" ") + (names.length ? " " : "")
    input.dispatchEvent(new Event("input", { bubbles: true }))
    input.focus()
  }
  const renderTags = () => {
    if (composing) return
    const selected = splitTags(input.value)
    const keys = new Set(selected.map(t => t.toLowerCase()))
    const last = selected[selected.length - 1]?.toLowerCase() || ""
    const partial =
      /[^\s,，、;；]$/u.test(input.value) && last && !suggestions.some(t => t.name.toLowerCase() === last)
        ? last
        : ""
    const relevant = suggestions.filter(
      t => !keys.has(t.name.toLowerCase()) && (!partial || t.name.toLowerCase().startsWith(partial))
    )
    tray.replaceChildren()
    for (const t of selected) {
      tray.append(tagButtonFor(t, () => update(selected.filter(v => v !== t)), true))
    }
    for (const t of relevant.slice(0, 6)) {
      tray.append(
        tagButtonFor(t.name, () => update([...(partial ? selected.slice(0, -1) : selected), t.name]))
      )
    }
    tray.hidden = !tray.childElementCount
    if (partial) tray.scrollLeft = tray.scrollWidth
    else tray.scrollLeft = 0
  }
  input.addEventListener("focus", () => {
    if (asked) return
    asked = true
    run(async () => {
      const { facets } = await rpc<{ facets: TagCount[] }>("list", { scope: "tags" })
      if (!input.isConnected) return
      suggestions = facets
      renderTags()
    })
  })
  input.addEventListener("input", renderTags)
  input.addEventListener("compositionend", () => queueMicrotask(renderTags))
  renderTags()
  return tray
}
function linkedTags(tags: string[]) {
  const area = box("chips linked-tags")
  for (const name of tags) area.append(tagButtonFor(name, () => openSearch(name)))
  return area
}
function openSearch(tag?: string) {
  if (!meta?.space || busy || folded) return
  if (page.view === "search") return refocus?.()
  return go({ view: "search", tags: tag ? [tag] : [] }, true)
}
function drawSearch() {
  const route = page
  heading("搜索与标签")
  const tags = route.tags ?? (route.tags = [])
  const types = box("search-types")
  const facets = box("tag-strip browse-tags")
  const browse = btn("全部标签", "plain browse-all", () => go({ view: "tagCatalog" }, true), "tag")
  const shelf = box("row tag-shelf", facets, browse)
  const results = scrollBox("search-results")
  const foot = label("↑ ↓ 选择 · 回车查看", "hint")
  const clear = btn("清空筛选", "plain", () => {
    search.el.value = ""
    route.query = route.filter = ""
    tags.length = 0
    refresh()
    search.el.focus()
  })
  let generation = 0,
    delay = 0,
    active = 0
  const search = labeledSearch("搜索当前空间", route.query || "", value => {
    route.query = value
    refresh(true)
  })
  search.el.placeholder = "搜标题、正文和别名，或输入 #标签"
  search.el.maxLength = 400
  search.el.addEventListener("keydown", e => {
    if (imeActive(e) || e.defaultPrevented) return
    if (e.key === "ArrowDown" || e.key === "ArrowUp") {
      e.preventDefault()
      highlight(active + (e.key === "ArrowDown" ? 1 : -1))
    } else if (e.key === "Enter") {
      e.preventDefault()
      if (!e.repeat && !delay) buttons[active]?.click()
    }
  })
  const buttons: HTMLButtonElement[] = []
  function highlight(n: number, scroll = true) {
    active = Math.max(0, Math.min(buttons.length - 1, n))
    buttons.forEach((b, i) => b.closest(".item")?.classList.toggle("highlighted", active === i))
    if (scroll) buttons[active]?.scrollIntoView({ block: "nearest" })
  }
  const categories = [
    ["", "全部"],
    ["task", "待办"],
    ["capture", "收录"],
    ["favorite", "收藏"],
    ["skill", "技能"],
    ["untagged", "未打标"],
  ]
  for (const [kind, name] of categories) {
    const b = btn(name, "filter", () => {
      route.filter = kind
      if (kind === "untagged" || kind === "skill") tags.length = 0
      refresh()
      search.el.focus()
    })
    b.dataset.kind = kind
    types.append(b)
  }
  function updateFilters(choices: TagCount[]) {
    facets.replaceChildren()
    for (const t of tags) {
      facets.append(
        tagButtonFor(
          t,
          () => {
            tags.splice(tags.indexOf(t), 1)
            refresh()
            search.el.focus()
          },
          true
        )
      )
    }
    const selected = new Set(tags.map(t => t.toLowerCase()))
    for (const t of choices) {
      if (facets.childElementCount >= 4) break
      if (selected.has(t.name.toLowerCase())) continue
      facets.append(
        tagButtonFor(
          t.name,
          () => {
            tags.push(t.name)
            refresh()
            search.el.focus()
          },
          false,
          t.count
        )
      )
    }
    shelf.hidden = route.filter === "skill" || route.filter === "untagged"
    facets.classList.toggle("many", tags.length > 4)
    facets.scrollLeft = 0
  }
  function refresh(debounce = false) {
    clearTimeout(delay)
    generation++
    buttons.length = 0
    results.inert = true
    results.scrollTop = 0
    route.scroll = 0
    delay = window.setTimeout(
      () => {
        delay = 0
        if (results.isConnected) run(() => load())
      },
      debounce ? 90 : 0
    )
  }
  const kinds = { task: "待办", capture: "收录", favorite: "收藏", skill: "技能" }
  async function load(offset = 0) {
    const id = ++generation
    clear.hidden = !(tags.length || route.filter || route.query)
    for (const b of types.querySelectorAll("button")) pressed(b, b.dataset.kind === (route.filter || ""))
    const data = await rpc<Listing & { facets: TagCount[] }>("list", {
      scope: "search",
      query: route.query,
      tags,
      filter: route.filter,
      limit: 30,
      offset,
    })
    if (id !== generation || !results.isConnected) return
    results.inert = false
    stamp(data.total + " 条")
    if (!offset) {
      results.replaceChildren()
      buttons.length = 0
      updateFilters(data.facets)
    }
    results.querySelector(".load-more")?.remove()
    if (!data.total) results.append(empty("没有匹配的内容", "试试减少关键词或移除一个标签。", "search"))
    for (const row of data.items) {
      const main = btn("", "item-main", () => {
        if (row.kind === "task") return openTask(row.id)
        if (row.kind === "capture") return go({ view: "captureDetail", id: row.id }, true)
        if (row.kind === "skill") return copyItem(row)
        return go({ view: "favoriteDetail", id: row.id, explicit: true }, true)
      })
      const sub = box("caption")
      if (row.kind === "task")
        sub.append(
          ...(row.done || row.urgent ? [label(row.done ? "已完成" : "紧急", row.done ? "" : "warm")] : []),
          label(dayLabel(row.plan.day, false) + (row.plan.start ? " " + row.plan.start : ""))
        )
      else if (row.kind === "skill") sub.append(label("回车复制正文"))
      else sub.append(label(row.kind === "favorite" ? row.format : dayLabel(row.createdDay, false)))
      if (row.tags?.length) sub.append(chips(row.tags.slice(0, 3)))
      main.append(label(row.title, "title"), sub)
      main.title = row.title
      const item = box("item found", label(kinds[row.kind], "kind-" + row.kind), main)
      item.dataset.id = row.id
      const index = buttons.length
      buttons.push(main)
      main.onfocus = () => highlight(index, false)
      if (row.kind === "capture")
        item.append(glyph("check", "转待办 · " + row.title, () => openTask(undefined, row)))
      else if (row.kind === "task")
        item.append(
          glyph("calendar", "定位到当天 · " + row.title, () =>
            go({ view: "tasks", day: row.plan.day, jump: row.id }, true)
          )
        )
      else item.append(glyph("copy", row.kind === "skill" ? "复制提示词" : "复制地址", () => copyItem(row)))
      results.append(item)
    }
    const next = offset + data.items.length
    if (next < data.total) results.append(btn("显示更多", "plain load-more", () => load(next)))
    if (!offset) {
      reveal(results)
      highlight(0, false)
    }
    foot.textContent = tags.length > 1 ? "同时包含所选标签" : "↑ ↓ 选择 · 回车查看或复制技能"
  }
  content.append(search.bar, types, shelf, results, box("footer", foot, box("spacer"), clear))
  autoFocus(search.el)
  run(() => load())
}

function drawCatalog() {
  heading("全部标签")
  const origin = stack[stack.length - 1]
  const route = page
  const list = scrollBox("tag-catalog")
  const tags = origin?.tags ?? []
  const toggle = (name: string) => {
    if (!origin || origin.view !== "search") return go({ view: "search", tags: [name] })
    const old = tags.findIndex(t => t.toLowerCase() === name.toLowerCase())
    if (old >= 0) tags.splice(old, 1)
    else tags.push(name)
    origin.tags = tags
    origin.scroll = 0
    return back()
  }
  let token = 0,
    timer = 0
  const search = labeledSearch("查找标签", route.query || "", text => {
    route.query = text
    token++
    list.inert = true
    clearTimeout(timer)
    timer = window.setTimeout(() => {
      if (list.isConnected) run(() => load())
    }, 90)
  })
  search.el.placeholder = "输入标签名或项目路径"
  search.el.maxLength = 80
  handleReturn(search.el, () => {
    if (!list.inert) list.querySelector<HTMLButtonElement>(".tag-choice")?.click()
  })
  async function load(offset = 0) {
    const id = ++token
    const reply = await rpc<{ total: number; facets: TagCount[] }>("list", {
      scope: "tags",
      query: route.query,
      limit: 60,
      offset,
    })
    if (!list.isConnected || id !== token) return
    list.inert = false
    stamp(reply.total + " 个")
    if (!offset) list.replaceChildren()
    list.querySelector(".load-more")?.remove()
    if (!reply.total)
      list.append(
        empty(
          route.query ? "没有匹配的标签" : "还没有标签",
          "在一句待办末尾输入 #项目，或在收录和收藏里添加。",
          "tag"
        )
      )
    for (const tag of reply.facets) {
      const selected = tags.some(t => t.toLowerCase() === tag.name.toLowerCase())
      list.append(tagButtonFor(tag.name, () => toggle(tag.name), selected, tag.count))
    }
    const next = offset + reply.facets.length
    if (next < reply.total) list.append(btn("显示更多", "plain load-more", () => load(next)))
  }
  content.append(
    search.bar,
    list,
    box("footer", label("按当前空间的使用次数排序"), box("spacer"), btn("返回搜索", "plain", back))
  )
  autoFocus(search.el)
  run(() => load())
}

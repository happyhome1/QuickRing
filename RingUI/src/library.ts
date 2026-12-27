type FavoriteDraft = {
  requestId: string
  title: string
  body: string
  tags: string
  source: string
  format: "网页" | "文档"
  aliases: string
  id?: string
  version?: string
}

let skillScroll = 0,
  skillIndex = 0
function drawSkills() {
  heading("技能")
  const list = scrollBox("skills")
  const route = page
  let generation = 0
  const search = labeledSearch("搜索提示词标题", route.query || "", q => {
    route.query = q
    skillIndex = skillScroll = 0
    run(() => load())
  })
  const foot = label(meta.space === "vault" ? "内置与仓库提示词 · 回车复制正文" : "↑ ↓ 选择，回车复制正文")
  const folder = btn("提示词目录", "plain", () => rpc("folder", { skills: true }), "folder")
  content.append(search.bar, list, box("footer", foot, box("spacer"), folder))
  const controls: HTMLButtonElement[] = []
  const highlight = (n: number, scroll = true) => {
    if (!controls.length) return
    skillIndex = Math.max(0, Math.min(n, controls.length - 1))
    controls.forEach((button, index) => {
      button.classList.toggle("selected", index === skillIndex)
      button.tabIndex = index === skillIndex ? 0 : -1
    })
    if (scroll) controls[skillIndex].scrollIntoView({ block: "nearest" })
  }
  const arrows = (e: KeyboardEvent) => {
    if (imeActive(e) || !controls.length) return
    if (e.key === "ArrowDown" || e.key === "ArrowUp") {
      e.preventDefault()
      highlight(skillIndex + (e.key === "ArrowDown" ? 1 : -1))
      if (e.target !== search.el) controls[skillIndex].focus({ preventScroll: true })
    }
    if (e.key === "Enter" && e.target === search.el) {
      e.preventDefault()
      if (!e.repeat) controls[skillIndex].click()
    }
  }
  search.el.addEventListener("keydown", arrows)
  list.onkeydown = arrows
  list.onscroll = () => {
    if (list.isConnected) skillScroll = list.scrollTop
  }
  let copySequence = 0
  async function load(offset = 0) {
    const id = ++generation
    const result = await rpc<Listing>("list", { scope: "skills", query: route.query, limit: 100, offset })
    if (!list.isConnected || generation !== id) return
    stamp(result.total + " 条")
    if (!offset) {
      list.replaceChildren()
      controls.length = 0
    }
    list.querySelector(".load-more")?.remove()
    foot.textContent = result.skipped ? "跳过 " + result.skipped + " 个无效文件" : "↑ ↓ 选择，回车复制正文"
    if (!result.total)
      list.append(
        empty(
          "没有匹配的提示词",
          route.query ? "换个标题试试。" : "可以在提示词目录中添加 Markdown 文件。",
          "folder"
        )
      )
    for (const row of result.items) {
      const n = controls.length
      const copy = label("复制", "copy-tag")
      const b = btn("", "skill-row", async () => {
        highlight(n)
        const order = ++copySequence
        await rpc("copy", idOf(row))
        if (order !== copySequence || !b.isConnected) return
        b.classList.add("copied")
        copy.textContent = "已复制"
        window.setTimeout(() => {
          if (order === copySequence || b !== controls[skillIndex]) {
            copy.textContent = "复制"
            b.classList.remove("copied")
          }
        }, 1100)
        if (!meta.prefs.keepOpen) {
          const interaction = lastInteraction
          window.setTimeout(() => {
            if (order === copySequence && b.isConnected && interaction === lastInteraction) run(fold)
          }, 280)
        }
      })
      b.title = "复制「" + row.title + "」的正文"
      b.append(label(String(n + 1).padStart(2, "0"), "number"), label(row.title, "title"), copy)
      b.onfocus = () => highlight(n, false)
      controls.push(b)
      list.append(b)
    }
    const next = offset + result.items.length
    if (next < result.total) list.append(btn("显示更多", "plain load-more", () => load(next)))
    if (!offset) {
      list.scrollTop = skillScroll
      highlight(skillIndex, false)
    }
  }
  run(() => load())
  autoFocus(search.el)
}
function drawFavorites(historyOnly: boolean) {
  heading(historyOnly ? "浏览历史" : "我的收藏")
  const route = page
  const list = scrollBox("favorites")
  const filterBox = box("row filters")
  const available = box("filter-tags")
  const footer = box("footer")
  let sequence = 0
  const { bar, el } = labeledSearch(
    historyOnly ? "搜索浏览过的收藏" : "搜标题、别名、备注或多个 #标签",
    route.query || "",
    query => {
      route.query = query
      route.scroll = 0
      run(() => load())
    }
  )
  const add = btn("添加", "primary small", () => openFavorite(), "add")
  const tagToggle = glyph("tag", "按标签筛选", () => {
    available.hidden = !available.hidden
    pressed(tagToggle, !available.hidden || !!route.tags?.length)
  })
  available.hidden = !route.tags?.length
  if (historyOnly) content.append(bar, list, footer)
  else content.append(box("row", bar, add), filterBox, available, list, footer)
  const renderFilters = (tags: string[]) => {
    filterBox.replaceChildren()
    for (const [value, title] of [
      ["", "全部"],
      ["pinned", "置顶"],
      ["web", "网页"],
      ["file", "文档"],
    ]) {
      filterBox.append(
        pressed(
          btn(title, "filter", () => {
            route.filter = value
            route.scroll = 0
            return load()
          }),
          value === (route.filter || "")
        )
      )
    }
    filterBox.append(box("spacer"), tagToggle)
    available.replaceChildren()
    pressed(tagToggle, !available.hidden || !!route.tags?.length)
    const active = new Set(route.tags)
    const choices = [...new Set([...active, ...tags])]
    if (!choices.length) available.append(label("收藏还没有标签", "hint"))
    for (const tag of choices) {
      available.append(
        pressed(
          btn("#" + tag, "mini", () => {
            if (active.has(tag)) active.delete(tag)
            else active.add(tag)
            route.tags = [...active]
            route.scroll = 0
            return load()
          }),
          active.has(tag)
        )
      )
    }
  }
  const clearHistory = async () => {
    if (!(await confirmAction("清空浏览历史？", "只会清除此空间的本机查看记录，收藏会保留。", "清空", true)))
      return
    await rpc("history.clear")
    await load()
    notifyUser("已清空浏览历史")
  }
  async function load(offset = 0) {
    const id = ++sequence
    const response = await rpc<Listing>("list", {
      scope: historyOnly ? "history" : "favorites",
      query: route.query,
      tags: route.tags,
      filter: route.filter,
      limit: 40,
      offset,
    })
    if (!list.isConnected || id !== sequence) return
    stamp(response.total + " 条")
    if (!offset) list.replaceChildren()
    list.querySelector(".load-more")?.remove()
    if (!historyOnly) renderFilters(response.tags)
    if (!response.total) {
      const filtered = route.query || route.filter || route.tags?.length
      list.append(
        empty(
          filtered ? "没有匹配的收藏" : historyOnly ? "还没有浏览历史" : "先存一条常用参考",
          filtered
            ? "减少关键词或标签再试。"
            : historyOnly
              ? "在收藏里查看详情后会出现在这里。"
              : isWindows
                ? "支持网页、本机文档和已映射的 NAS 文档。"
                : "支持网页和本地文档。",
          "star"
        )
      )
    }
    for (const row of response.items) {
      const main = btn("", "item-main", () =>
        go({ view: "favoriteDetail", id: row.id, explicit: true }, true)
      )
      main.append(label(row.title, "title"), box("caption", label(row.format), chips(row.tags)))
      main.title = row.title
      const item = box("item", main)
      item.dataset.id = row.id
      if (historyOnly)
        item.append(
          glyph("close", "移除这条历史", async () => {
            await rpc("history.clear", { id: row.id })
            await load()
          })
        )
      else {
        const pin = pressed(
          glyph(
            "star",
            row.pinned ? "取消置顶" : "置顶",
            () =>
              exclusive(async () => {
                await modify(row, "pin", { value: !row.pinned })
                route.jump = row.id
                await load()
              }),
            "pin"
          ),
          row.pinned
        )
        item.prepend(pin)
        item.append(glyph("copy", "复制地址", () => copyItem(row)))
      }
      list.append(item)
    }
    const next = offset + response.items.length
    if (next < response.total) list.append(btn("显示更多", "plain load-more", () => load(next)))
    footer.replaceChildren(
      label(historyOnly ? "只记录本机查看过的收藏，保留最近 20 条" : "空格分词 · 多个标签同时匹配"),
      box("spacer")
    )
    if (historyOnly && response.total) footer.append(btn("清空历史", "plain danger", clearHistory))
    if (!historyOnly && drafts.favorite)
      footer.append(btn("继续草稿", "plain", () => go({ view: "favoriteEditor" }, true), "pencil"))
    if (!offset) reveal(list, route.jump)
  }
  el.addEventListener("keydown", e => {
    if (imeActive(e)) return
    if (e.key === "ArrowDown" || e.key === "Enter") {
      e.preventDefault()
      const first = list.querySelector<HTMLButtonElement>(".item-main")
      if (e.key === "Enter" && !e.repeat) first?.click()
      else first?.focus()
    }
  })
  run(() => load())
  autoFocus(el)
}
async function drawFavoriteDetail(token: number) {
  const row = await rpc<Detail>("detail", { id: page.id, visit: !!page.explicit })
  if (token !== renderToken) return
  page.explicit = false
  heading("收藏详情", row.format)
  const area = scrollBox("detail")
  area.append(
    make("h2", "", row.title),
    box("source", icon(row.format === "网页" ? "chain" : "folder"), label(row.source))
  )
  if (row.tags.length) area.append(linkedTags(row.tags))
  if (row.aliases.length) area.append(label("别名 · " + row.aliases.join("、"), "sub"))
  if (row.body)
    area.append(
      make("p", "body-text", row.body),
      btn("复制摘录", "plain", () => copyItem(row, true), "copy")
    )
  const capture = async () => {
    if (
      drafts.capture &&
      !(await confirmAction("带入这条收藏？", "内容将追加到当前收录草稿，原文会保留。", "追加"))
    )
      return
    const old = drafts.capture
    const text = row.body || row.title
    keep("capture", {
      requestId: old?.requestId || newId(),
      body: old ? [old.body, text, old.source ? row.source : ""].filter(Boolean).join("\n") : text,
      source: old?.source || row.source,
      tags: [old?.tags, ...row.tags].filter(Boolean).join(" "),
    })
    await go({ view: "capture" })
  }
  area.append(btn("带入收录", "plain", capture, "add"))
  if (meta.space === "vault") area.append(noteButton(row))
  const openSource = async () => {
    if (meta.space === "example") {
      notifyUser("示例空间不打开外部资源")
      return
    }
    await rpc("open", idOf(row))
  }
  const external = btn("打开原文", "primary", openSource, "out")
  if (meta.space === "example") {
    external.disabled = true
    external.title = "示例空间不打开外部资源"
    area.append(label(external.title, "hint"))
  }
  const remove = () =>
    removeItem(row, () => {
      if (drafts.favoriteEdit?.id === row.id) keep("favoriteEdit")
      return go({ view: "favorites" })
    })
  content.append(
    area,
    box(
      "footer",
      glyph("trash", "移除收藏", remove, "danger"),
      btn("编辑", "plain", () => openFavorite(row), "pencil"),
      btn("复制地址", "plain", () => copyItem(row), "copy"),
      box("spacer"),
      external
    )
  )
}

async function openFavorite(row?: Row) {
  if (row && !(await resolveDraft("favoriteEdit", drafts.favoriteEdit?.id === row.id))) return
  await go({ view: "favoriteEditor", id: row?.id }, true)
}
async function drawFavoriteEditor(token: number, isNew: boolean) {
  const id = page.id
  const key = id ? "favoriteEdit" : "favorite"
  const old = id ? await loadForEdit("favoriteEdit", id, token) : undefined
  if (token !== renderToken || (id && !old)) return
  if (!isNew) heading(old ? "编辑收藏" : "添加收藏", drafts[key] ? "已恢复草稿" : "")
  const draft: FavoriteDraft =
    drafts[key] ||
    (old
      ? {
          title: old.title,
          source: old.source,
          body: old.body,
          format: old.format,
          tags: old.tags.join(" "),
          aliases: old.aliases.join("，"),
          requestId: newId(),
          ...idOf(old),
        }
      : { title: "", source: "", body: "", format: "网页", tags: "", aliases: "", requestId: newId() })
  const form = scrollBox("form")
  const title = control("收藏标题", draft.title, "text", "收藏标题")
  title.maxLength = 240
  const tags = control("收藏标签", draft.tags, "text", "用空格分隔")
  const aliases = control("收藏别名", draft.aliases, "text", "用逗号分隔")
  const memo = multiline("收藏备注", draft.body, "写下有用的段落或收藏理由…", 2)
  memo.maxLength = 20000
  const source = control("收藏地址", draft.source, "url", "https://")
  source.maxLength = 3000
  const format = box("segmented")
  const address = box("row address")
  const saveDraft = () => {
    Object.assign(draft, {
      title: title.value,
      body: memo.value,
      source: source.value,
      tags: tags.value,
      aliases: aliases.value,
    })
    keep(key, draft)
  }
  const pick = async () => {
    const result = await rpc<{ path?: string }>("pick")
    if (result.path) {
      source.value = result.path
      if (!title.value.trim())
        title.value =
          result.path
            .split("/")
            .pop()
            ?.replace(/\.[^.]+$/, "") || ""
      saveDraft()
    }
  }
  const showAddress = () => {
    const web = draft.format === "网页"
    source.type = web ? "url" : "text"
    source.readOnly = !web
    source.placeholder = web ? "https://" : "只保留所选文档的引用"
    format.replaceChildren()
    for (const kind of ["网页", "文档"] as const) {
      const b = pressed(
        btn(kind, "", async () => {
          if (draft.format === kind) return
          if (source.value && !(await confirmAction("切换收藏类型？", "切换后需要重新填写地址。", "切换")))
            return
          draft.format = kind
          source.value = ""
          saveDraft()
          showAddress()
        }),
        kind === draft.format
      )
      if (kind === "文档" && meta.space === "example") {
        b.disabled = true
        b.title = "请在个人空间选择文档"
      }
      format.append(b)
    }
    address.replaceChildren(format, source)
    if (!web) address.append(btn("选择", "mini", pick, "folder"))
  }
  const save = () =>
    exclusive(async () => {
      if (!title.value.trim()) {
        title.focus()
        return notifyUser("请填写收藏标题")
      }
      if (!source.value.trim()) {
        source.focus()
        return notifyUser(draft.format === "网页" ? "请输入完整的网页地址" : "请先选择文档")
      }
      saveDraft()
      if (
        draft.format === "网页" &&
        /[?&#](?:[^=&#]*(?:token|secret|auth|password|signature|session|api[_-]?key)|key|code|sig)=/i.test(
          draft.source
        )
      ) {
        if (
          !(await confirmAction(
            "链接中可能有访问凭据",
            "地址会以明文写入当前空间的 Markdown。建议先去掉临时令牌或口令。",
            "仍然保存"
          ))
        )
          return
      }
      let result: Saved
      let merged = false
      const tagList = splitTags(draft.tags)
      try {
        result = await rpc<Saved>("save", {
          kind: "favorite",
          action: old ? "edit" : "create",
          ...draft,
          tags: tagList,
          aliases: splitAliases(draft.aliases),
        })
      } catch (e) {
        if (!(e instanceof RingFailure) || e.code !== "DUPLICATE") throw e
        const match = e.info.match as Row
        if (
          !(await confirmAction(
            "这个地址已收藏",
            "只把标签并入「" + match.title + "」。本次填写的标题、备注和别名不会保存。",
            "合并标签"
          ))
        )
          return
        result = await modify(match, "merge", { tags: tagList })
        merged = true
      }
      keep(key)
      await flushDrafts()
      await go({ view: "favorites", jump: result.item.id })
      notifyUser(merged ? "已合并标签" : old ? "已更新收藏" : "已添加收藏")
    })
  for (const input of [title, tags, aliases, source, memo]) {
    input.oninput = saveDraft
    if (input !== memo) handleReturn(input, save)
  }
  form.append(
    title,
    address,
    box("pair", field("标签", tags), field("别名", aliases)),
    tagAssist(tags),
    field("备注", memo)
  )
  showAddress()
  content.append(
    form,
    box(
      "footer",
      btn("放弃草稿", "plain", discardDraft(key, isNew ? reloadPage : back)),
      box("spacer"),
      btn("保存收藏", "primary", save, "check")
    )
  )
  autoFocus(title)
  submitKey = save
}

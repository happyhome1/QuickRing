function blankPlan(day: string): Plan {
  return { mode: "task", day, endDay: "", start: "", end: "", zone: "", startOffset: "", endOffset: "" }
}
async function previewWithChoice(args: Args): Promise<Preview> {
  const data = { ...args }
  if (args.plan) data.plan = { ...(args.plan as Plan) }
  for (;;) {
    try {
      return await rpc<Preview>("task.preview", data)
    } catch (e) {
      if (!(e instanceof RingFailure) || e.code !== "AMBIGUOUS") throw e
      const choices: Choice[] = (e.info.choices as string[]).map(v => [v, "UTC" + v])
      const chosen = await ask("请选择实际钟点", e.message, [["", "取消"], ...choices])
      if (!chosen) throw new RingFailure("CANCEL", "已取消")
      const target = (data.plan ?? data) as Args
      target[String(e.info.field)] = chosen
    }
  }
}
function previewText(t: Preview) {
  if (t.plan.mode === "task") return "普通待办"
  if (t.plan.mode === "all_day") return t.period
  return (t.plan.day !== t.plan.endDay ? "跨天 · " : "") + t.period
}
function urgentToggle(initial: boolean, change: (urgent: boolean) => void) {
  const b = pressed(
    btn("紧急", "urgent", () => {
      initial = !initial
      pressed(b, initial)
      change(initial)
    }),
    initial
  )
  b.title = "切换紧急程度"
  return b
}
function dayPicker(day: string, callback: (next: string) => unknown) {
  const picker = control("查看日期", day, "date")
  picker.min = "1900-01-01"
  picker.max = "9999-12-31"
  picker.onchange = () => {
    if (picker.value) run(() => callback(picker.value))
  }
  const area = make("label", "day-picker")
  area.append(icon("calendar"), label(dayLabel(day)), picker)
  return area
}
async function drawTasks(token: number, review: boolean) {
  const day = review ? meta.today : page.day || meta.today
  const [days, prev, next, tomorrow] = await Promise.all([
    rpc<Listing>("tasks", { day, review }),
    shift(day, -1),
    shift(day, 1),
    shift(meta.today, 1),
  ])
  if (renderToken !== token) return
  const pending = days.items.filter(r => !r.done)
  const urgent = pending.filter(r => r.urgent)
  heading(review ? "收工回顾" : "我的待办", pending.length + " 项未完")
  const area = scrollBox("task-list")
  if (!review) {
    const change = (d: string) => replacePage({ view: "tasks", day: d === meta.today ? undefined : d })
    const tabs = box("segmented")
    const yesterday = day === meta.today ? prev : await shift(meta.today, -1)
    if (renderToken !== token) return
    for (const [d, text] of [
      [yesterday, "昨天"],
      [meta.today, "今天"],
      [tomorrow, "明天"],
    ]) {
      tabs.append(
        pressed(
          btn(text, "", () => change(d)),
          d === day
        )
      )
    }
    content.append(
      box(
        "row day-nav",
        tabs,
        box("spacer"),
        glyph("back", "前一天", () => change(prev)),
        dayPicker(day, change),
        glyph("back", "后一天", () => change(next), "next")
      )
    )
    drawQuick(day)
  } else {
    content.append(
      box("callout", label("今天还剩 " + pending.length + " 项"), label("勾掉、改期，或原样保留。", "sub"))
    )
  }
  const renderRow = (row: Row) => {
    const line = box("item task-row")
    line.dataset.id = row.id
    line.classList.toggle("done", row.done)
    const done = btn("", "completion", () =>
      exclusive(async () => {
        const result = await modify(row, "done", { value: !row.done })
        await reloadPage()
        notifyUser(row.done ? "已恢复为未完成" : "已完成", async () => {
          await modify(result.item, "done", { value: row.done })
          await reloadPage()
        })
      })
    )
    done.setAttribute("role", "checkbox")
    done.setAttribute("aria-checked", String(row.done))
    done.setAttribute("aria-label", (row.done ? "撤销完成 " : "完成 ") + row.title)
    if (row.done) done.append(icon("check"))
    const main = btn("", "item-main", () => openTask(row.id))
    const caption = box("caption")
    if (row.prior) caption.append(label("此前未完 · " + dayLabel(row.firstDay!, false), "earlier"))
    else if (row.firstDay! < day) caption.append(label("从 " + dayLabel(row.firstDay!, false) + " 开始"))
    if (row.period) caption.append(label(row.period))
    if (row.sourceID) caption.append(label("来自收录"))
    if (row.tags?.length) caption.append(chips(row.tags.slice(0, 2)))
    if (row.calendarState) caption.append(label(row.calendarState, "calendar-state"))
    if (row.done && row.prior) caption.firstChild?.remove()
    main.append(label(row.title, "title"))
    if (caption.childNodes.length) main.append(caption)
    main.title = row.title
    const changeUrgency = pressed(
      btn(row.urgent ? "紧急" : "普通", "urgent subtle", () =>
        exclusive(async () => {
          await modify(row, "urgent", { value: !row.urgent })
          await reloadPage()
        })
      ),
      row.urgent
    )
    changeUrgency.setAttribute("aria-label", "切换紧急程度 " + row.title)
    line.append(done, main)
    if (!review && meta.space !== "example" && (row.plan.mode !== "task" || row.calendarState))
      line.append(glyph("calendar", "日历同步 · " + row.title, () => openSchedule(row), "schedule-link"))
    if (!review) line.append(changeUrgency)
    if (!row.done && (day < tomorrow || review)) {
      const move = btn(review ? "改到明天" : "明天", "plain move", () => moveTomorrow(row, tomorrow))
      move.title = "改到明天"
      line.append(move)
    } else if (row.done) line.append(label("已完成", "completed-label"))
    else line.append(glyph("pencil", "编辑待办", () => openTask(row.id)))
    return line
  }
  const rows = days.items.filter(r => !page.filter || (!!r.urgent && !r.done))
  if (!rows.length) {
    area.append(
      empty(
        page.filter
          ? "没有紧急待办"
          : review
            ? "今天的事都完成了"
            : day === meta.today
              ? "今天还没有待办"
              : "这天还没有安排",
        page.filter
          ? "点击下方紧急数，查看全部。"
          : review
            ? "可以安心收工了。"
            : "直接输入一件事，按回车保存。"
      )
    )
  }
  rows.forEach(row => area.append(renderRow(row)))
  const foot = box("footer")
  if (review) {
    foot.append(label("暂留的事项仍会出现在待办里"), box("spacer"), btn("暂留并返回", "primary", back))
  } else {
    foot.append(
      label("未完成 " + pending.length, "strong"),
      pressed(
        btn("紧急 " + urgent.length, "warm-button", () =>
          replacePage({ ...page, filter: page.filter ? "" : "urgent", scroll: 0 })
        ),
        !!page.filter
      ),
      box("spacer"),
      btn("收工回顾", "plain", () => go({ view: "review" }, true), "moon")
    )
  }
  content.append(area, foot)
  reveal(area, page.jump)
}
async function moveTomorrow(row: Row, tomorrow: string) {
  await exclusive(async () => {
    const p = await previewWithChoice({ plan: row.plan, moveTo: tomorrow })
    const write = (old: Row, plan: Plan) =>
      modify(old, "edit", { title: old.title, urgent: old.urgent, plan })
    const saved = await write(row, p.plan)
    await reloadPage()
    notifyUser("已改到明天", async () => {
      await write(saved.item, row.plan)
      await reloadPage()
      notifyUser("已撤销改期")
    })
  })
}
function drawQuick(day: string) {
  const draft = drafts.quick || { quick: "", day, urgent: false, requestId: newId() }
  const otherDay = draft.day !== day
  const edit = control("快速新建待办", draft.quick, "text", "添加待办，如 15:30 改封面 #视频")
  edit.maxLength = 240
  const preview = box("hint quick-hint")
  let sequence = 0
  const renderPreview = async () => {
    const id = ++sequence
    const text = draft.quick.trim()
    preview.replaceChildren()
    preview.hidden = !text && !otherDay
    if (otherDay) {
      preview.append(
        btn(dayLabel(draft.day, false) + " 的草稿", "plain", () =>
          replacePage({ view: "tasks", day: draft.day })
        ),
        btn("改为当前日", "mini", () => {
          draft.day = day
          keep("quick", draft)
          return reloadPage()
        })
      )
    }
    if (!text) return
    try {
      const { quick, tags } = quickParts(draft.quick)
      const check = await rpc<Preview>("task.preview", { quick, day: draft.day })
      if (id !== sequence || !edit.isConnected) return
      preview.append(label(previewText(check), "ice"))
      if (tags.length) preview.append(chips(tags.slice(0, 3)))
    } catch (e) {
      if (id === sequence && e instanceof RingFailure) preview.append(label(e.message, "warm"))
    }
  }
  const changed = () => {
    draft.quick = edit.value
    keep("quick", draft.quick || draft.urgent ? draft : undefined)
    run(renderPreview)
  }
  const save = () =>
    exclusive(async () => {
      if (!draft.quick.trim()) {
        edit.focus()
        return notifyUser("先写一件事")
      }
      const { quick, tags } = quickParts(draft.quick)
      const { plan, title } = await previewWithChoice({ quick, day: draft.day })
      const result = await rpc<Saved>("save", {
        kind: "task",
        action: "create",
        requestId: draft.requestId,
        title,
        tags,
        plan,
        urgent: draft.urgent,
      })
      keep("quick")
      await flushDrafts()
      await replacePage({
        view: "tasks",
        day: draft.day === meta.today ? undefined : draft.day,
        jump: result.item.id,
      })
      notifyUser("已保存到 " + dayLabel(draft.day, false))
    })
  const expand = async () => {
    if (!(await resolveDraft("task", false))) return
    const { quick, tags } = quickParts(draft.quick)
    const p = quick ? await previewWithChoice({ quick, day: draft.day }) : undefined
    const plan = p?.plan ?? (await rpc<Preview>("task.default", { day: draft.day })).plan
    keep("task", {
      title: p?.title || "",
      tags: tags.join(" "),
      plan,
      urgent: draft.urgent,
      requestId: newId(),
      minutes: p?.minutes,
      fromQuick: JSON.stringify(drafts.quick),
    })
    await go({ view: "taskEditor" }, true)
  }
  edit.oninput = changed
  handleReturn(edit, save)
  const urgency = urgentToggle(draft.urgent, urgent => {
    draft.urgent = urgent
    changed()
    edit.focus()
  })
  content.append(
    box(
      "composer",
      box(
        "row quick",
        edit,
        urgency,
        glyph("clock", "详细安排", expand),
        glyph("return", "保存待办", save, "solid")
      ),
      preview
    )
  )
  run(renderPreview)
  autoFocus(edit)
  submitKey = save
}
async function openTask(id?: string, source?: Row) {
  if (id) {
    if (!(await resolveDraft("taskEdit", drafts.taskEdit?.id === id))) return
  } else if (!(await resolveDraft("task", !!source && drafts.task?.sourceID === source.id))) return
  if (!drafts.task && source) {
    keep("task", {
      title: source.title,
      tags: source.tags.join(" "),
      plan: blankPlan(meta.today),
      urgent: false,
      requestId: newId(),
      sourceID: source.id,
      sourceTitle: source.title,
    })
  }
  await go({ view: "taskEditor", id }, true)
}
async function drawTaskEditor(token: number, isNew: boolean) {
  const recordId = page.id
  const key = recordId ? "taskEdit" : "task"
  const row = recordId ? await loadForEdit("taskEdit", recordId, token) : undefined
  if (renderToken !== token || (recordId && !row)) return
  const data: Drafts["task"] =
    drafts[key] ||
    (row
      ? {
          title: row.title,
          tags: row.tags.join(" "),
          plan: row.plan,
          urgent: row.urgent,
          minutes: row.minutes,
          requestId: newId(),
          ...idOf(row),
          sourceID: row.sourceID,
          sourceTitle: row.reference?.title,
        }
      : { title: "", plan: blankPlan(meta.today), urgent: false, requestId: newId() })
  if (!isNew)
    heading(row ? "编辑待办" : data.sourceID ? "转为待办" : "新建待办", drafts[key] ? "已恢复草稿" : "")
  const saveDraft = () => keep(key, data)
  const edit = control("待办标题", data.title, "text", "这件事叫什么？")
  edit.maxLength = 240
  edit.oninput = () => {
    data.title = edit.value
    saveDraft()
  }
  const urgency = urgentToggle(data.urgent, v => {
    data.urgent = v
    saveDraft()
  })
  const form = scrollBox("form")
  form.append(box("row", edit, urgency))
  const schedule = box("schedule")
  form.append(schedule)
  const tags = control("待办标签", data.tags ?? row?.tags.join(" ") ?? "", "text", "标签可选，用空格分隔")
  tags.oninput = () => {
    data.tags = tags.value
    saveDraft()
  }
  form.append(box("task-tags", box("row extras", icon("hash"), tags), tagAssist(tags)))
  if (data.sourceID) {
    const ref = btn(
      "原收录 · " + (data.sourceTitle || "暂不可用"),
      "plain truncate",
      () => go({ view: "captureDetail", id: data.sourceID }, true),
      "chain"
    )
    ref.disabled = !data.sourceTitle
    form.append(ref)
  }
  if (row && meta.space === "vault") form.append(noteButton(row))
  let revision = 0
  let pending: Promise<void> = Promise.resolve()
  const apply = (operation: () => Promise<void>) => {
    const step = pending.then(operation)
    pending = step.catch(report)
    return pending
  }
  function scheduleControls() {
    const p = data.plan,
      seq = ++revision
    const modes = box("segmented")
    for (const [value, title] of [
      ["task", "普通"],
      ["timed", "定时"],
      ["all_day", "全天"],
    ] as const) {
      modes.append(
        pressed(
          btn(title, "", () =>
            apply(async () => {
              if (value === data.plan.mode) return
              const day = data.plan.day || meta.today
              if (value === "timed") {
                const example = await rpc<Preview>("task.default", { day })
                data.plan = example.plan
                data.minutes = example.minutes
              } else {
                data.plan = { ...blankPlan(day), mode: value, endDay: value === "all_day" ? day : "" }
                data.minutes = 0
              }
              saveDraft()
              scheduleControls()
            })
          ),
          p.mode === value
        )
      )
    }
    const syncHint =
      meta.space === "example"
        ? "示例不发送日程"
        : p.mode === "task"
          ? "普通待办不占日历"
          : "保存后可手动同步"
    schedule.replaceChildren(box("row", modes, box("spacer"), label(syncHint, "hint")))
    const day = control("开始日期", p.day, "date")
    const endDay = control("结束日期", p.endDay, "date")
    const start = control("开始时间", p.start, "time"),
      end = control("结束时间", p.end, "time")
    const first = field(p.mode === "task" ? "计划日" : "开始", day)
    const message = box("hint")
    const error = (e: unknown) => {
      if (e instanceof RingFailure && e.code !== "CANCEL") message.replaceChildren(label(e.message, "warm"))
      else if (!(e instanceof RingFailure)) report(e)
    }
    const check = async (args: Args = {}, interactive = false) => {
      if (seq !== revision || !schedule.isConnected) return
      try {
        const request = { plan: { ...data.plan }, ...args }
        const validated = interactive
          ? await previewWithChoice(request)
          : await rpc<Preview>("task.preview", request)
        if (seq !== revision) return
        data.plan = validated.plan
        data.minutes = validated.minutes
        if (interactive) saveDraft()
        day.value = data.plan.day
        start.value = data.plan.start
        endDay.value = data.plan.endDay
        end.value = data.plan.end
        message.replaceChildren(
          label(
            previewText(validated) + (p.mode === "timed" ? " · " + validated.minutes + " 分钟" : ""),
            "ice"
          )
        )
        schedule
          .querySelectorAll<HTMLButtonElement>("[data-min]")
          .forEach(b => pressed(b, Number(b.dataset.min) === data.minutes))
      } catch (e) {
        error(e)
      }
    }
    day.onchange = () => {
      const target = day.value
      if (!target) {
        day.value = data.plan.day
        return
      }
      run(() =>
        apply(async () => {
          if (data.plan.mode === "task") {
            data.plan.day = target
            saveDraft()
            return
          }
          await check({ moveTo: target }, true)
          day.value = data.plan.day
        })
      )
    }
    if (p.mode === "task") {
      schedule.append(first)
      return
    }
    const second = field(p.mode === "all_day" ? "结束（含当日）" : "结束", endDay)
    if (p.mode === "timed") {
      first.append(start)
      second.append(end)
    }
    schedule.append(box("pair", first, second))
    function changeEndpoint(which: "start" | "end" | "endDay", value: string) {
      return apply(async () => {
        data.plan[which] = value
        if (which === "start") data.plan.startOffset = ""
        else data.plan.endOffset = ""
        saveDraft()
        await check(which === "start" ? { duration: data.minutes || 30 } : {}, true)
      })
    }
    start.onchange = () => {
      void changeEndpoint("start", start.value)
    }
    end.onchange = () => {
      void changeEndpoint("end", end.value)
    }
    endDay.onchange = () => {
      void changeEndpoint("endDay", endDay.value)
    }
    if (p.mode === "timed") {
      const presets = box("row durations")
      for (const m of [30, 60, 120]) {
        const b = btn(m + " 分钟", "mini", () => apply(() => check({ duration: m }, true)))
        b.dataset.min = String(m)
        presets.append(b)
      }
      presets.append(box("spacer"), label(p.zone, "hint"))
      schedule.append(presets)
    }
    schedule.append(message)
    void apply(() => check())
  }
  const save = () =>
    exclusive(async () => {
      await pending
      if (!data.title.trim()) {
        edit.focus()
        return notifyUser("请填写待办标题")
      }
      const preview = await previewWithChoice({ plan: data.plan })
      const result = await rpc<Saved>("save", {
        kind: "task",
        action: row ? "edit" : "create",
        id: data.id,
        version: data.version,
        requestId: data.requestId,
        title: data.title,
        tags: splitTags(tags.value),
        plan: preview.plan,
        urgent: data.urgent,
        sourceID: row ? undefined : data.sourceID,
      })
      if (data.fromQuick && data.fromQuick === JSON.stringify(drafts.quick)) keep("quick")
      keep(key)
      await flushDrafts()
      const day = result.linked ? result.item.plan.day : preview.firstDay
      await go({ view: "tasks", day: day === meta.today ? undefined : day, jump: result.item.id })
      notifyUser(result.linked ? "已有未完成待办，已为你定位" : "已保存到 " + dayLabel(day, false))
    })
  const foot = box("footer")
  if (row)
    foot.append(
      glyph(
        "trash",
        "移除待办",
        () =>
          removeItem(row, () => {
            keep(key)
            return go({ view: "tasks" })
          }),
        "danger"
      )
    )
  if (row && meta.space !== "example")
    foot.append(btn("日历同步", "plain", () => openSchedule(row), "calendar"))
  foot.append(
    btn("放弃草稿", "plain", discardDraft(key, isNew ? reloadPage : back)),
    box("spacer"),
    btn("保存待办", "primary", save, "check")
  )
  content.append(form, foot)
  scheduleControls()
  autoFocus(edit)
  handleReturn(edit, save)
  submitKey = save
}

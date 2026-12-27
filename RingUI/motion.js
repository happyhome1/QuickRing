// Adapted from QuickRing 08. This module owns only geometry, gestures and drawing.
window.createRing = function (choose) {
  "use strict"
  const root = document.querySelector("#dial-preview")
  const $ = selector => root.querySelector(selector),
    $$ = selector => Array.from(root.querySelectorAll(selector))
  const icons = $$(".symbol"),
    wheel = $(".dial")
  // The light is a bundle of closed curves. Two travelling waves change its inner and outer contours independently.
  function createLens() {
    const el = $(".iris"),
      ctx = el.getContext("2d")

    const segments = 112,
      threads = 56,
      tau = 2 * Math.PI
    const { sin, cos } = Math
    el.width = el.height = 384
    const sections = Array.from({ length: segments }, (_, j) => {
      const a = (tau * j) / segments
      return {
        a,
        c: cos(a),
        s: sin(a),
        u: cos(3 * a - 1.2),
        v: sin(3 * a - 1.2),
        r: cos(2 * a),
        t: sin(2 * a),
      }
    })
    const fibers = Array.from({ length: threads }, (_, j) => {
      const p = (tau * j) / threads
      return { c: cos(p), s: sin(p), dy: 21 * sin(p + 0.4) }
    })
    function gradient(colors) {
      const g = ctx.createLinearGradient(-160, -210, 170, 207)
      colors.forEach((c, i) => g.addColorStop(i / (colors.length - 1), c))
      return g
    }
    const palette = [false, true].map(night => [
      gradient(
        night
          ? ["#8cf9ff", "#14baff", "#5481ff", "#9178fa", "#d08aff"]
          : ["#08cfec", "#0089fe", "#2143ed", "#7834f7", "#a560ff"]
      ),
      gradient(
        night
          ? ["#9bffe9", "#64e2ff", "#4a8dff", "#7775ff", "#f9adff"]
          : ["#17e8dd", "#17c2ff", "#2483ee", "#644efa", "#ba91fa"]
      ),
      gradient(["#edffff", "#a2faff", "#bddbff", "#decfff", "#f0d6ff"]),
    ])
    ctx.setTransform(0.6, 0, 0, 0.6, 192, 192)
    ctx.lineJoin = "round"
    function paint(clock, pulse, travel, still = false) {
      ctx.clearRect(-320, -320, 640, 640)
      const [deep, blue, glint] = palette[Number(root.dataset.skin === "night")]
      const phase = clock * 0.96 + travel
      const aperture = 180 + 5 * sin(clock * 1.44) - pulse * 14
      const flux = 0.48 + 0.15 * sin(phase * 0.72) + pulse * 0.45
      const sweep = clock * 0.75 + travel * 1.2
      const ca = cos(phase * 0.7),
        sa = sin(phase * 0.7)
      for (const q of sections) {
        const { a, c, s, u, v, r, t } = q
        const wave = 3 * a - 0.8 + 0.37 * sin(phase) + 0.48 * pulse
        const breadth = 57 + 14 * cos(3 * a - 0.4 + phase * 0.54) + pulse * 6
        const shift = flux * sin(wave) + 0.18 * sin(a * 2 + phase * 0.83) + 0.1 * travel
        const mid = aperture + (7 + pulse * 13) * sin(2 * a - phase) + 6 * cos(3 * a + phase * 0.71)
        const ru = breadth * cos(shift) + 15 * (u * ca - v * sa) + 8 * r
        const rv = -breadth * sin(shift) - 15 * (v * ca + u * sa) + 8 * t
        q.x = mid * c
        q.y = mid * s
        q.cx = ru * c + 12 + 13 * c
        q.sx = rv * c - 13 * s
        q.cy = ru * s - 11 * s
        q.sy = rv * s + 11 * c
      }
      const paths = []
      for (const f of fibers) {
        const p = new Path2D()
        for (let i = 0; i < segments; i++) {
          const q = sections[i],
            x = q.x + q.cx * f.c + q.sx * f.s,
            y = q.y + q.cy * f.c + q.sy * f.s + f.dy
          if (i) p.lineTo(x, y)
          else p.moveTo(x, y)
        }
        p.closePath()
        paths.push(p)
      }
      ctx.strokeStyle = deep
      ctx.globalAlpha = 0.118
      ctx.lineWidth = 15
      for (let j = 0; j < threads; j += 2) ctx.stroke(paths[j])
      ctx.lineWidth = 6
      for (let j = 0; j < threads; j++) {
        const w = (tau * j) / threads
        ctx.strokeStyle = j < 35 ? deep : blue
        ctx.globalAlpha = 0.34 + 0.085 * cos(2 * w - sweep)
        ctx.stroke(paths[j])
      }
      ctx.strokeStyle = glint
      for (let j = 0; j < threads; j += 2) {
        const sheen = (1 + cos((2 * tau * j) / threads - sweep * 1.6)) * 0.5
        ctx.lineWidth = 1.25 + 1.45 * sheen
        ctx.globalAlpha = 0.11 + sheen * (0.27 + 0.12 * pulse)
        ctx.stroke(paths[j])
      }
    }
    return paint
  }

  // Angles in degrees, clockwise from twelve. Only the button centres orbit the hub.
  const motion = (() => {
    const reduced = matchMedia("(prefers-reduced-motion: reduce)")
    const stage = $(".stage"),
      marker = $(".needle"),
      glass = $(".glint"),
      paint = createLens()
    const panel = $(".library")
    const compact = !!window.chrome?.webview
    const angle = i => 30 + 60 * i,
      mod = (a, b) => ((a % b) + b) % b
    const shortest = (from, to) => mod(to - from + 180, 360) - 180
    const limit = (v, d) => Math.max(-d, Math.min(d, v))
    let choice = "orbit",
      visible = true,
      selected = -1,
      radius = 0,
      raf = 0,
      timeout = 0,
      previous = 0,
      painted = 0
    let clock = 0,
      travel = 0,
      energy = 0,
      expansion = 0,
      hovered = false,
      handle = null,
      panelMotion = null
    const turn = { pos: 0, to: 0, speed: 0 },
      pointer = { pos: 270, to: 270, speed: 0 }
    const quiet = () => reduced.matches || choice === "off"
    const rotating = () => choice === "orbit" && !quiet()
    let lastActive = performance.now()
    const awake = () => visible && !document.hidden && !stage.classList.contains("collapsed")
    const dock = 270
    function settle(axis) {
      axis.pos = axis.to
      axis.speed = 0
    }
    function aim(axis, to) {
      axis.to = axis.pos + shortest(axis.pos, to)
      if (quiet()) settle(axis)
    }
    function advance(axis, dt) {
      // Exact critically damped spring, preserving momentum on rapid retargets.
      const gap = axis.pos - axis.to
      if (Math.abs(gap) < 0.025 && Math.abs(axis.speed) < 0.5) {
        settle(axis)
        return false
      }
      const omega = 16.8,
        k = axis.speed + gap * omega,
        decay = Math.exp(-omega * dt)
      axis.pos = axis.to + (gap + k * dt) * decay
      axis.speed = (axis.speed - omega * k * dt) * decay
      return true
    }
    function place() {
      const phase = turn.pos
      for (let i = 0; i < icons.length; i++) {
        const a = ((angle(i) + phase) * Math.PI) / 180
        const x = (radius * Math.sin(a)).toFixed(3),
          y = (-radius * Math.cos(a)).toFixed(3)
        icons[i].style.transform = "translate(" + x + "px," + y + "px) translate(-50%,-50%)"
      }
      marker.style.transform = "rotate(" + pointer.pos + "deg)"
      glass.style.transform = "rotate(" + (phase + pointer.pos * 0.23) + "deg)"
      glass.style.opacity = String(
        Math.min(0.95, 0.26 + Math.abs(turn.speed + pointer.speed) * 0.0007 + expansion * 0.28)
      )
    }
    function resize() {
      radius = (wheel.clientWidth || wheel.getBoundingClientRect().width) * 0.3485
      place()
    }
    function stop() {
      if (raf) cancelAnimationFrame(raf)
      if (timeout) clearTimeout(timeout)
      previous = raf = timeout = 0
    }
    function start() {
      if (!awake() || quiet()) return
      if (timeout) {
        clearTimeout(timeout)
        timeout = 0
      }
      if (!raf) raf = requestAnimationFrame(frame)
    }
    function frame(now) {
      raf = 0
      if (!awake() || quiet()) {
        previous = 0
        return
      }
      const dt = previous ? Math.min(0.065, Math.max(0, (now - previous) * 0.001)) : 1 / 60
      previous = now
      let moving = false
      if (!handle) {
        moving = advance(turn, dt)
        moving = advance(pointer, dt) || moving
      }
      clock += dt
      // Short lens response trails the hand, then returns to a very low-amplitude idle.
      expansion += (energy + (hovered ? 0.22 : 0) - expansion) * (1 - Math.exp(-dt * 14))
      energy *= Math.exp(-dt * 3.8)
      travel += dt * (energy * 4 + Math.min(1.4, Math.abs(turn.speed + pointer.speed) * 0.0017))
      if (moving || stage.dataset.moving === "true") place()
      else glass.style.opacity = String(0.26 + expansion * 0.28)
      const flag = String(moving || !!handle?.drag)
      if (stage.dataset.moving !== flag) stage.dataset.moving = flag
      if (!moving && !handle && now - lastActive > (compact ? 1800 : 10000)) {
        stop()
        return
      }
      const fast = moving || handle?.drag || energy > 0.015 || expansion > 0.024
      if (now - painted >= (fast ? 13 : compact ? 65 : 39)) {
        paint(clock, expansion, travel)
        painted = now
      }
      if (fast) start()
      else
        timeout = setTimeout(
          () => {
            timeout = 0
            start()
          },
          compact ? 54 : 27
        )
    }
    function nudge(amount = 1) {
      lastActive = performance.now()
      if (quiet()) return
      energy = Math.min(1.45, Math.max(amount, energy + amount * 0.6))
      start()
    }
    function update(i) {
      if (i === selected) return
      const first = selected < 0
      selected = i
      aim(turn, rotating() ? dock - angle(i) : 0)
      aim(pointer, rotating() ? dock : angle(i))
      if (first && !rotating()) settle(pointer)
      if (quiet() || !awake()) {
        settle(turn)
        settle(pointer)
        place()
        return
      }
      if (!first && panel.animate) {
        panelMotion?.cancel()
        panelMotion = panel.animate(
          [
            { opacity: 0.78, transform: "translateY(3px)" },
            { opacity: 1, transform: "translateY(0)" },
          ],
          { duration: 175, easing: "cubic-bezier(.18,.74,.25,1)" }
        )
      }
      nudge(first ? 0.85 : 1.22)
    }
    function reset() {
      stop()
      panelMotion?.cancel()
      handle = null
      wheel.classList.remove("gripped")
      if (quiet()) {
        energy = expansion = travel = clock = 0
      }
      if (selected >= 0) {
        aim(turn, rotating() ? dock - angle(selected) : 0)
        aim(pointer, rotating() ? dock : angle(selected))
      }
      if (quiet() || !awake()) {
        settle(turn)
        settle(pointer)
      }
      stage.dataset.moving = "false"
      stage.dataset.motion = quiet() ? "off" : choice
      for (const b of $$("[data-feel]")) {
        b.setAttribute("aria-pressed", String(b.dataset.feel === (quiet() ? "off" : choice)))
        b.disabled = reduced.matches && b.dataset.feel !== "off"
      }
      place()
      paint(clock, expansion, travel, true)
      if (!quiet() && awake()) start()
    }
    function chooseMode(k) {
      choice = k
      reset()
    }
    function visibility() {
      if (!awake()) {
        stop()
        settle(turn)
        settle(pointer)
        place()
        hovered = false
        handle = null
        wheel.classList.remove("gripped")
        energy = expansion = 0
        stage.dataset.moving = "false"
      } else start()
    }
    const zone = (e, rect = wheel.getBoundingClientRect()) => {
      const x = (e.clientX - rect.left) / rect.width - 0.5,
        y = (e.clientY - rect.top) / rect.height - 0.5
      const r = Math.hypot(x, y),
        a = (Math.atan2(y, x) * 180) / Math.PI + 90
      const slot = r > 0.51 || r < 0.215 ? -1 : Math.floor(mod(a - turn.pos, 360) / 60)
      return { slot, a, r }
    }
    function hover(i) {
      icons.forEach((b, n) => b.classList.toggle("hot", n === i))
      wheel.style.cursor = i < 0 ? "" : "pointer"
    }
    function indexAt(e) {
      const button = e.target.closest(".symbol")
      return button ? icons.indexOf(button) : zone(e).slot
    }
    function select(i) {
      hover(-1)
      if (i === selected) nudge(0.68)
      choose(i)
    }
    function step(dir) {
      if (selected >= 0) select(mod(selected + dir, 6))
    }
    let downSlot = -1,
      skipClick = false
    icons.forEach((b, i) => {
      b.style.left = b.style.top = "50%"
      b.onclick = e => {
        e.stopPropagation()
        if (e.detail && skipClick) return
        select(e.detail && downSlot >= 0 ? downSlot : i)
        downSlot = -1
      }
      b.onkeydown = e => {
        if (e.metaKey || e.ctrlKey || e.altKey) return
        if (e.key === "ArrowRight" || e.key === "ArrowLeft") {
          e.preventDefault()
          step(e.key === "ArrowRight" ? 1 : -1)
          icons[selected].focus({ preventScroll: true })
        }
      }
    })
    wheel.onclick = e => {
      if (e.target.closest(".hub") || (e.detail && skipClick)) return
      const i = e.detail && downSlot >= 0 ? downSlot : indexAt(e)
      downSlot = -1
      if (i >= 0) select(i)
    }
    wheel.addEventListener("pointerdown", e => {
      if (!e.isPrimary || e.button !== 0) return
      skipClick = false
      downSlot = -1
      if (e.target.closest(".hub")) return
      downSlot = indexAt(e)
      if (!rotating() || downSlot < 0) return
      const rect = wheel.getBoundingClientRect()
      handle = {
        id: e.pointerId,
        x: e.clientX,
        y: e.clientY,
        last: zone(e, rect).a,
        rect,
        drag: false,
        at: e.timeStamp,
        velocity: 0,
      }
      turn.speed = 0
    })
    wheel.addEventListener("pointermove", e => {
      const p = handle
      if (!p || p.id !== e.pointerId) {
        if (e.pointerType !== "touch" && stage.dataset.moving !== "true") hover(indexAt(e))
        return
      }
      if (!p.drag && Math.hypot(e.clientX - p.x, e.clientY - p.y) < 6) return
      const { r, a } = zone(e, p.rect)
      if (r < 0.16) {
        p.last = null
        return
      }
      if (!p.drag) {
        p.drag = skipClick = true
        downSlot = -1
        wheel.setPointerCapture(e.pointerId)
        wheel.classList.add("gripped")
        hover(-1)
        nudge(0.55)
      }
      const diff = p.last === null ? 0 : shortest(p.last, a)
      p.last = a
      if (Math.abs(diff) < 100) {
        p.velocity = 0.4 * p.velocity + 0.6 * limit((diff * 1000) / Math.max(8, e.timeStamp - p.at), 740)
        turn.pos += diff
        place()
      }
      p.at = e.timeStamp
      const near = mod(Math.round((dock - 30 - turn.pos) / 60), 6)
      icons.forEach((b, i) => b.setAttribute("aria-pressed", String(i === near)))
    })
    function finish(e, abort) {
      if (!handle || handle.id !== e.pointerId) return
      const p = handle
      handle = null
      wheel.classList.remove("gripped")
      if (wheel.hasPointerCapture(e.pointerId)) wheel.releasePointerCapture(e.pointerId)
      if (abort) downSlot = -1
      if (p.drag) {
        const inertia = e.timeStamp - p.at < 90 ? limit(p.velocity * 0.041, 17) : 0
        const near = mod(Math.round((dock - 30 - turn.pos - inertia) / 60), 6)
        const target = abort ? selected : near
        turn.speed = abort ? 0 : inertia * 13
        icons.forEach((b, i) => b.setAttribute("aria-pressed", String(i === target)))
        if (target !== selected) select(target)
        else {
          aim(turn, dock - angle(selected))
          nudge(0.52)
        }
      }
      start()
    }
    window.addEventListener("pointerup", e => finish(e, false), true)
    window.addEventListener("pointercancel", e => finish(e, true), true)
    // Ignore implicit capture being transferred from a touch target to the rim.
    wheel.addEventListener("lostpointercapture", e => {
      if (e.target === wheel) finish(e, true)
    })
    wheel.onpointerleave = () => hover(-1)
    let lastInput = -Infinity,
      lastStep = -Infinity,
      total = 0,
      lastSign = 0
    wheel.addEventListener(
      "wheel",
      e => {
        if (e.ctrlKey || e.metaKey || handle || !awake()) return
        const delta =
          (Math.abs(e.deltaX) > Math.abs(e.deltaY) ? e.deltaX : e.deltaY) *
          (e.deltaMode === 1 ? 16 : e.deltaMode === 2 ? 220 : 1)
        if (!delta) return
        e.preventDefault()
        const now = e.timeStamp,
          dir = Math.sign(delta)
        if (now - lastInput > 145 || dir !== lastSign) total = 0
        lastInput = now
        lastSign = dir
        if (now - lastStep < 125) return
        total += delta
        if (Math.abs(total) >= 42) {
          step(dir)
          lastStep = now
          total = 0
        }
      },
      { passive: false }
    )
    $(".hub").addEventListener("pointerenter", () => {
      hovered = true
      nudge(0.45)
    })
    $(".hub").addEventListener("pointerleave", () => {
      hovered = false
      start()
    })
    for (const name of ["keydown", "pointerdown", "wheel"])
      root.addEventListener(
        name,
        event => {
          if (
            compact &&
            event.target instanceof HTMLElement &&
            event.target.matches("input,textarea,select") &&
            event.key !== "Tab"
          )
            return
          lastActive = performance.now()
          start()
        },
        { passive: true, capture: true }
      )
    new ResizeObserver(resize).observe(wheel)
    reduced.addEventListener("change", reset)
    document.addEventListener("visibilitychange", visibility)
    window.addEventListener("blur", () => {
      if (handle) finish({ pointerId: handle.id, timeStamp: performance.now() }, true)
    })
    if ("IntersectionObserver" in window)
      new IntersectionObserver(entries => {
        visible = entries[0].isIntersecting
        visibility()
      }).observe(wheel)
    function foldState(closed) {
      stage.classList.toggle("collapsed", closed)
      visibility()
      if (quiet()) return
      if (!closed) {
        wheel.animate?.(
          [
            { opacity: 0.55, scale: ".96" },
            { opacity: 1, scale: "1" },
          ],
          { duration: 260, easing: "ease-out" }
        )
        nudge(1.05)
      }
    }
    resize()
    reset()
    return {
      update,
      chooseMode,
      foldState,
      repaint: () => {
        paint(clock, expansion, travel, true)
        nudge(0.55)
      },
    }
  })()

  return motion
}

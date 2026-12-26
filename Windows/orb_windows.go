package main

import (
	"strconv"
	"unsafe"
)

type orbState struct {
	pos, offset, down      point
	placed, pressed, moved bool
	side                   int32
}
type paintData struct {
	dc                 uintptr
	erase              int32
	area               rect
	restore, incUpdate int32
	reserved           [32]byte
}

func (h *host) positionOrb() {
	o := &h.orb
	if !o.placed {
		area := workArea(h.anchor)
		o.pos = point{area.Right - 112, area.Top + (area.Bottom-area.Top)/2 - 36}
		o.placed = true
	}
	setPos.Call(h.ball, hwndTopmost, uintptr(o.pos.X), uintptr(o.pos.Y), 0, 0, 0x11)
	side := dpi(h.ball) * 72 / 96
	o.pos = workArea(o.pos).fit(o.pos, side, side)
	setPos.Call(h.ball, hwndTopmost, uintptr(o.pos.X), uintptr(o.pos.Y), uintptr(side), uintptr(side), 0x10)
	if side != o.side {
		o.side = side
		r, _, _ := createEllipse.Call(0, 0, uintptr(side), uintptr(side))
		applyRegion(h.ball, r)
	}
	invalidate.Call(h.ball, 0, 0)
}
func (h *host) orbProc(hwnd uintptr, msg uint32, wp, lp uintptr) uintptr {
	o := &h.orb
	switch msg {
	case wmLeftDown:
		p := cursorPos()
		o.down = p
		o.offset = point{p.X - o.pos.X, p.Y - o.pos.Y}
		o.pressed = true
		o.moved = false
		user.NewProc("SetCapture").Call(hwnd)
	case wmMouseMove:
		if o.pressed {
			p := cursorPos()
			dx, dy := p.X-o.down.X, p.Y-o.down.Y
			if o.moved || dx*dx+dy*dy >= 25 {
				o.moved = true
				o.pos = workArea(p).fit(point{p.X - o.offset.X, p.Y - o.offset.Y}, o.side, o.side)
				h.positionOrb()
			}
		}
	case wmLeftUp:
		click := o.pressed && !o.moved
		o.pressed = false
		user.NewProc("ReleaseCapture").Call()
		if click {
			h.show("show")
		}
	case wmCaptureChanged:
		o.pressed = false
	case wmRightUp:
		h.menu()
	case wmPaint:
		h.paintOrb(hwnd)
	case wmClose:
		h.show("quit")
	default:
		value, _, _ := defProc.Call(hwnd, uintptr(msg), wp, lp)
		return value
	}
	return 0
}
func (h *host) paintOrb(hwnd uintptr) {
	var ps paintData
	dc, _, _ := user.NewProc("BeginPaint").Call(hwnd, uintptr(unsafe.Pointer(&ps)))
	defer user.NewProc("EndPaint").Call(hwnd, uintptr(unsafe.Pointer(&ps)))
	if dc == 0 || h.orb.side < 1 {
		return
	}
	unit := func(n int32) int32 { return n * h.orb.side / 72 }
	// Draw the same app icon and two separate, high-contrast count badges.
	fill := func(r rect, col uintptr, round bool) {
		brush, _, _ := gdi.NewProc("CreateSolidBrush").Call(col)
		defer deleteGDI.Call(brush)
		if round {
			region, _, _ := gdi.NewProc("CreateRoundRectRgn").Call(uintptr(r.Left), uintptr(r.Top), uintptr(r.Right+1), uintptr(r.Bottom+1), uintptr(unit(16)), uintptr(unit(16)))
			defer deleteGDI.Call(region)
			gdi.NewProc("FillRgn").Call(dc, region, brush)
		} else {
			user.NewProc("FillRect").Call(dc, uintptr(unsafe.Pointer(&r)), brush)
		}
	}
	fill(rect{0, 0, unit(72), unit(72)}, 0xfee7cb, false)
	fill(rect{unit(2), unit(2), unit(70), unit(70)}, 0xfff7ee, true)
	// Negative coordinates remove the icon's transparent margin.
	x := unit(-4)
	user.NewProc("DrawIconEx").Call(dc, uintptr(x), uintptr(x), h.icon, uintptr(unit(80)), uintptr(unit(80)), 0, 0, 3)
	font, _, _ := gdi.NewProc("CreateFontW").Call(uintptr(unit(-13)), 0, 0, 0, 700, 0, 0, 0, 1, 0, 0, 4, 0, uintptr(unsafe.Pointer(wide("Segoe UI"))))
	old, _, _ := gdi.NewProc("SelectObject").Call(dc, font)
	defer deleteGDI.Call(font)
	defer gdi.NewProc("SelectObject").Call(dc, old)
	gdi.NewProc("SetTextColor").Call(dc, 0xffffff)
	gdi.NewProc("SetBkMode").Call(dc, 1)
	badge := func(count, limit int, prefix string, y int32, col uintptr) {
		if count == 0 {
			return
		}
		text := prefix + strconv.Itoa(min(count, limit))
		if count > limit {
			text += "+"
		}
		r := rect{unit(21), unit(y), unit(51), unit(y + 17)}
		fill(r, col, true)
		user.NewProc("DrawTextW").Call(dc, uintptr(unsafe.Pointer(wide(text))), ^uintptr(0), uintptr(unsafe.Pointer(&r)), 0x25)
	}
	badge(h.pending, 99, "", 3, 0xd7600e)
	badge(h.urgent, 9, "!", 52, 0x223dc5)
}

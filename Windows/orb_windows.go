package main

import (
	"runtime"
	"unsafe"
)

type orbState struct {
	pos, offset, down      point
	placed, pressed, moved bool
	hover, night, placing  bool
	side                   int32
	size                   string
	drawn                  orbFrame
}
type bitmapHeader struct {
	Size                   uint32
	Width, Height          int32
	Planes, Bits           uint16
	Compression, ImageSize uint32
	X, Y                   int32
	Used, Important        uint32
}
type trackLeave struct {
	Size, Flags uint32
	Window      uintptr
	Hover       uint32
}

// UpdateLayeredWindow retains the completed bitmap. We release the temporary
// DIB and DC immediately and move that same surface for the rest of a drag.
func layerOrb(hwnd uintptr, frame orbFrame) bool {
	header := bitmapHeader{Size: 40, Width: frame.side, Height: -frame.side, Planes: 1, Bits: 32}
	dc, _, _ := gdi.NewProc("CreateCompatibleDC").Call(0)
	if dc == 0 {
		return false
	}
	defer gdi.NewProc("DeleteDC").Call(dc)
	var pixels *byte
	bitmap, _, _ := gdi.NewProc("CreateDIBSection").Call(dc, uintptr(unsafe.Pointer(&header)), 0, uintptr(unsafe.Pointer(&pixels)), 0, 0)
	if bitmap == 0 {
		return false
	}
	defer deleteGDI.Call(bitmap)
	if pixels == nil {
		return false
	}
	b := orbPixels(frame)
	copy(unsafe.Slice(pixels, len(b)), b)
	old, _, _ := gdi.NewProc("SelectObject").Call(dc, bitmap)
	if old == 0 {
		return false
	}
	defer gdi.NewProc("SelectObject").Call(dc, old)
	origin, size := point{}, point{frame.side, frame.side}
	blend := [4]byte{0, 0, 255, 1} // AC_SRC_OVER, global opacity, AC_SRC_ALPHA
	ok, _, _ := user.NewProc("UpdateLayeredWindow").Call(hwnd, 0, 0, uintptr(unsafe.Pointer(&size)), dc, uintptr(unsafe.Pointer(&origin)), 0, uintptr(unsafe.Pointer(&blend)), 2)
	runtime.KeepAlive(pixels)
	return ok != 0
}
func (h *host) drawOrb() bool {
	o := &h.orb
	if o.side < 1 || h.ball == 0 {
		return false
	}
	next := orbFrame{o.side, min(100, h.pending), h.urgent > 0, o.night, o.hover}
	if o.drawn == next {
		return true
	}
	if !layerOrb(h.ball, next) {
		return false
	}
	o.drawn = next
	return true
}
func (h *host) positionOrb() bool {
	o := &h.orb
	if o.placing || h.ball == 0 {
		return false
	}
	o.placing = true
	defer func() { o.placing = false }()
	if !o.placed {
		area := workArea(h.anchor)
		o.pos = point{area.Right - 92, area.Top + (area.Bottom-area.Top)/2 - 26}
		o.placed = true
	}
	setPos.Call(h.ball, hwndTopmost, uintptr(o.pos.X), uintptr(o.pos.Y), 0, 0, 0x11)
	side := orbSide(o.size, dpi(h.ball))
	if o.side > 0 && o.side != side {
		// Resize about the grip, also when dragging across monitor DPIs.
		old := point{o.side / 2, o.side / 2}
		if o.pressed {
			old = o.offset
		}
		at := point{old.X * side / o.side, old.Y * side / o.side}
		o.pos.X += old.X - at.X
		o.pos.Y += old.Y - at.Y
		if o.pressed {
			o.offset = at
		}
	}
	o.side = side
	o.pos = workArea(o.pos).fit(o.pos, side, side)
	setPos.Call(h.ball, hwndTopmost, uintptr(o.pos.X), uintptr(o.pos.Y), 0, 0, 0x11)
	return h.drawOrb()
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
			threshold := max(int32(4), dpi(hwnd)*4/96)
			if o.moved || dx*dx+dy*dy >= threshold*threshold {
				o.moved = true
				o.pos = workArea(p).fit(point{p.X - o.offset.X, p.Y - o.offset.Y}, o.side, o.side)
				// WM_DPICHANGED handles a display crossing. Moving alone does
				// not recreate the bitmap or reformat any text.
				setPos.Call(hwnd, hwndTopmost, uintptr(o.pos.X), uintptr(o.pos.Y), 0, 0, 0x11)
			}
		} else if !o.hover {
			req := trackLeave{Flags: 2, Window: hwnd}
			req.Size = uint32(unsafe.Sizeof(req))
			if ok, _, _ := user.NewProc("TrackMouseEvent").Call(uintptr(unsafe.Pointer(&req))); ok != 0 {
				o.hover = true
				h.drawOrb()
			}
		}
	case 0x2a3: // WM_MOUSELEAVE
		o.hover = false
		if !h.visible {
			h.drawOrb()
		}
	case wmDpiChanged, wmDisplayChange:
		if o.placed && !o.placing && h.hwnd != 0 {
			post.Call(h.hwnd, wmLayout, 0, 0)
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
	case wmClose:
		h.show("quit")
	default:
		value, _, _ := defProc.Call(hwnd, uintptr(msg), wp, lp)
		return value
	}
	return 0
}

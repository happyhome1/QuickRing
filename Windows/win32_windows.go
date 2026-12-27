package main

import (
	"fmt"
	"golang.org/x/sys/windows"
	"math"
	"unsafe"
)

var (
	user             = windows.NewLazySystemDLL("user32.dll")
	kernel           = windows.NewLazySystemDLL("kernel32.dll")
	gdi              = windows.NewLazySystemDLL("gdi32.dll")
	shell            = windows.NewLazySystemDLL("shell32.dll")
	ole              = windows.NewLazySystemDLL("ole32.dll")
	defProc          = user.NewProc("DefWindowProcW")
	post             = user.NewProc("PostMessageW")
	setPos           = user.NewProc("SetWindowPos")
	showWindow       = user.NewProc("ShowWindow")
	getMessage       = user.NewProc("GetMessageW")
	translateMessage = user.NewProc("TranslateMessage")
	dispatchMessage  = user.NewProc("DispatchMessageW")
	createEllipse    = gdi.NewProc("CreateEllipticRgn")
	deleteGDI        = gdi.NewProc("DeleteObject")
)

const (
	wmClose          = 0x10
	wmDestroy        = 0x02
	wmTimer          = 0x113
	wmHotKey         = 0x312
	wmDpiChanged     = 0x2e0
	wmDisplayChange  = 0x7e
	wmRun            = 0x8001
	wmTray           = 0x8002
	wmShow           = 0x8003
	wmLayout         = 0x8004
	wmStop           = 0x8005
	wmLeftDown       = 0x201
	wmLeftUp         = 0x202
	wmRightUp        = 0x205
	wmMouseMove      = 0x200
	wmCaptureChanged = 0x215
	hwndTopmost      = ^uintptr(0)
)

type messageData struct {
	window  uintptr
	msg     uint32
	wp, lp  uintptr
	time    uint32
	cursor  point
	private uint32
}
type windowClass struct {
	size, style                        uint32
	fn                                 uintptr
	classExtra, windowExtra            int32
	instance, icon, cursor, background uintptr
	menu, name                         *uint16
	iconSmall                          uintptr
}
type monitor struct {
	Size         uint32
	Bounds, Work rect
	Flags        uint32
}

func cursorPos() point {
	var p point
	user.NewProc("GetCursorPos").Call(uintptr(unsafe.Pointer(&p)))
	return p
}
func workArea(p point) rect {
	// POINT is passed by value on both supported 64-bit architectures.
	monitorID, _, _ := user.NewProc("MonitorFromPoint").Call(uintptr(uint64(uint32(p.X))|uint64(uint32(p.Y))<<32), 2)
	var m monitor
	m.Size = uint32(unsafe.Sizeof(m))
	ok, _, _ := user.NewProc("GetMonitorInfoW").Call(monitorID, uintptr(unsafe.Pointer(&m)))
	if ok == 0 {
		return rect{0, 0, 1040, 550}
	}
	return m.Work
}
func dpi(hwnd uintptr) int32 {
	n, _, _ := user.NewProc("GetDpiForWindow").Call(hwnd)
	if n == 0 {
		return 96
	}
	return int32(n)
}
func registerWindow(instance, icon uintptr, class string, handler func(uintptr, uint32, uintptr, uintptr) uintptr, ball bool) (uintptr, error) {
	cursor, _, _ := user.NewProc("LoadCursorW").Call(0, 32512)
	wc := windowClass{instance: instance, name: wide(class), fn: windows.NewCallback(handler), icon: icon, iconSmall: icon, cursor: cursor}
	wc.size = uint32(unsafe.Sizeof(wc))
	atom, _, err := user.NewProc("RegisterClassExW").Call(uintptr(unsafe.Pointer(&wc)))
	if atom == 0 {
		return 0, err
	}
	// WS_EX_TOOLWINDOW | WS_EX_TOPMOST. The compact orb never takes focus.
	style := uintptr(0x88)
	if ball {
		style |= 0x08000000 | 0x00080000 // WS_EX_NOACTIVATE | WS_EX_LAYERED
	}
	p := cursorPos()
	hwnd, _, err := user.NewProc("CreateWindowExW").Call(style, atom, uintptr(unsafe.Pointer(wide("QuickRing · 光圈"))), 0x82000000, uintptr(p.X), uintptr(p.Y), 20, 20, 0, 0, instance, 0)
	if hwnd == 0 {
		return 0, err
	}
	return hwnd, nil
}
func applyRegion(hwnd, region uintptr) {
	if region != 0 {
		ok, _, _ := user.NewProc("SetWindowRgn").Call(hwnd, region, 1)
		if ok == 0 {
			deleteGDI.Call(region)
		}
	}
}
func (h *host) layout() {
	if h.placing || h.window == nil {
		return
	}
	h.placing = true
	defer func() { h.placing = false }()
	p := h.anchor
	area := workArea(p)
	// Move onto the target monitor first, then use its native DPI.
	setPos.Call(h.hwnd, hwndTopmost, uintptr(p.X), uintptr(p.Y), 0, 0, 0x0011)
	ratio := dpi(h.hwnd)
	frame := area.place(p, ratio)
	setPos.Call(h.hwnd, hwndTopmost, uintptr(frame.origin.X), uintptr(frame.origin.Y), uintptr(frame.width), uintptr(frame.height), 0x0010)
	// Clip to the two visible surfaces. The gap and corners pass clicks
	// through to the underlying application.
	px := func(n float64) uintptr { return uintptr(math.Round(n * frame.scale)) }
	panel, _, _ := gdi.NewProc("CreateRoundRectRgn").Call(px(35), px(31), px(535)+1, px(519)+1, px(58), px(58))
	ring, _, _ := createEllipse.Call(px(567), px(56), px(1005)+1, px(494)+1)
	if panel != 0 && ring != 0 {
		gdi.NewProc("CombineRgn").Call(panel, panel, ring, 2)
	}
	deleteGDI.Call(ring)
	applyRegion(h.hwnd, panel)
	// Use CSS sizing for small monitors rather than fractional COM calls,
	// which differ across x64/ARM64 calling conventions.
	h.window.Resize()
	_ = h.window.NotifyParentWindowPositionChanged()
}
func (h *host) setShortcut(name string) error {
	if name == h.shortcut {
		return nil
	}
	if name == "none" {
		if h.shortcutID != 0 {
			user.NewProc("UnregisterHotKey").Call(h.hwnd, h.shortcutID)
		}
		h.shortcutID = 0
		h.shortcut = "none"
		return nil
	}
	bindings := map[string][2]uintptr{"ctrlOptionQ": {3, 'Q'}, "ctrlShiftSpace": {6, 32}, "optionShiftSpace": {5, 32}, "ctrlOptionSpace": {3, 32}}
	pair, ok := bindings[name]
	if !ok {
		return denied
	}
	// Keep the old shortcut working until the replacement has registered.
	next := uintptr(1)
	if h.shortcutID == 1 {
		next = 2
	}
	success, _, _ := user.NewProc("RegisterHotKey").Call(h.hwnd, next, pair[0]|0x4000, pair[1])
	if success == 0 {
		return fail("HOTKEY", "快捷键被占用，请改用其他组合。")
	}
	if h.shortcutID != 0 {
		user.NewProc("UnregisterHotKey").Call(h.hwnd, h.shortcutID)
	}
	h.shortcutID = next
	h.shortcut = name
	return nil
}

type notifyIcon struct {
	size                uint32
	hwnd                uintptr
	id, flags, callback uint32
	icon                uintptr
	tip                 [128]uint16
	state, stateMask    uint32
	info                [256]uint16
	timeout             uint32
	title               [64]uint16
	infoFlags           uint32
	guid                windows.GUID
	balloon             uintptr
}

func textArray(dest []uint16, s string) { a, _ := windows.UTF16FromString(s); copy(dest, a) }
func (h *host) tray(action uintptr, remind bool) bool {
	n := notifyIcon{hwnd: h.hwnd, id: 1, flags: 7, callback: wmTray, icon: h.icon}
	n.size = uint32(unsafe.Sizeof(n))
	textArray(n.tip[:], fmt.Sprintf("光圈试用版 · 未完成 %d · 紧急 %d", h.pending, h.urgent))
	if remind {
		n.flags |= 16
		n.infoFlags = 1
		textArray(n.title[:], "光圈 · 收工回顾")
		textArray(n.info[:], fmt.Sprintf("今天还有 %d 项待办，点击查看。", h.pending))
	}
	ok, _, _ := shell.NewProc("Shell_NotifyIconW").Call(action, uintptr(unsafe.Pointer(&n)))
	return ok != 0
}
func (h *host) menu() {
	if h.modalOpen || !h.ready {
		return
	}
	menu, _, _ := user.NewProc("CreatePopupMenu").Call()
	if menu == 0 {
		return
	}
	defer user.NewProc("DestroyMenu").Call(menu)
	label := "展开光圈"
	if h.visible {
		label = "收起光圈"
	}
	tasks := fmt.Sprintf("我的待办    %d 未完成 · %d 紧急", h.pending, h.urgent)
	for i, name := range []string{label, tasks, "快速收录", "收工回顾", "偏好设置", "", "退出光圈"} {
		flags := uintptr(0)
		if name == "" {
			flags = 0x800
		}
		user.NewProc("AppendMenuW").Call(menu, flags, uintptr(i+1), uintptr(unsafe.Pointer(wide(name))))
	}
	p := cursorPos()
	user.NewProc("SetForegroundWindow").Call(h.hwnd)
	item, _, _ := user.NewProc("TrackPopupMenu").Call(menu, 0x102, uintptr(p.X), uintptr(p.Y), 0, h.hwnd, 0)
	post.Call(h.hwnd, 0, 0, 0)
	if item == 1 {
		h.toggle()
	} else if item >= 2 && item <= 7 && item != 6 {
		h.show([]string{"", "", "tasks", "capture", "review", "settings", "", "quit"}[item])
	}
}

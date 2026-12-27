// QuickRing Windows uses one STA thread for the desktop and a serialized
// worker for records. No HTTP server, persistent service or elevated rights.
package main

import (
	"errors"
	"fmt"
	"github.com/wailsapp/go-webview2/pkg/edge"
	"golang.org/x/sys/windows"
	"os"
	"path/filepath"
	"runtime"
	"syscall"
	"time"
	"unsafe"
)

const className = "QuickRing.Windows.Panel.1"

type host struct {
	suspendRequested                                                   bool
	hwnd, ball, icon, taskbarMessage, shortcutID                       uintptr
	shortcut                                                           string
	anchor                                                             point
	orb                                                                orbState
	visible, ready, stopping, placing, modalOpen, trayVisible, showOrb bool
	pending, urgent                                                    int
	window                                                             *edge.Chromium
	web                                                                *edge.ICoreWebView2
	guard                                                              navigationGuard
	requests                                                           chan envelope
	ui                                                                 chan func()
	testing, preview                                                   bool
	testResult, testBase                                               string
	testBrowser                                                        windows.Handle
}

func main() {
	runtime.LockOSThread()
	h := &host{ui: make(chan func(), 16), requests: make(chan envelope, 128), testResult: "no-result"}
	if len(os.Args) > 1 {
		if len(os.Args) != 2 || !has("--self-test --self-test-visible", os.Args[1]) {
			os.Exit(2)
		}
		h.testing = true
		h.preview = os.Args[1] == "--self-test-visible"
	}
	if err := h.run(); err != nil {
		if h.testing {
			fmt.Fprintln(os.Stdout, "QuickRing Windows check failed:", h.testResult)
		} else {
			var p *problem
			text := "启动未完成。请检查本地存储权限和 Microsoft Edge WebView2 运行时。"
			if errors.As(err, &p) {
				text = p.Message
			}
			message(0, "光圈 · QuickRing", text, windows.MB_ICONERROR)
		}
		os.Exit(1)
	}
	if h.testing {
		fmt.Fprintln(os.Stdout, "QuickRing Windows self-test passed")
	}
}
func (h *host) run() (result error) {
	if err := windows.CoInitializeEx(0, windows.COINIT_APARTMENTTHREADED|windows.COINIT_DISABLE_OLE1DDE); err != nil && err != syscall.Errno(1) {
		return err
	}
	defer func() {
		if err := h.finishDesktop(); result == nil {
			result = err
		}
	}()
	var base string
	var err error
	c := clock{time.UTC, time.Now}
	var calendar *lark
	if h.testing {
		base, err = os.MkdirTemp("", "QuickRing-SelfTest-")
		if err != nil {
			return err
		}
		h.testBase = base
		z, _ := time.LoadLocation("America/New_York")
		c = clock{z, func() time.Time { return time.Date(2026, 12, 25, 17, 15, 0, 0, z) }}
	} else {
		lock, err := windows.CreateMutex(nil, false, wide(`Local\QuickRing.Windows.Instance.1`))
		if lock != 0 {
			defer windows.CloseHandle(lock)
		}
		if errors.Is(err, windows.ERROR_ALREADY_EXISTS) {
			prev, _, _ := user.NewProc("FindWindowW").Call(uintptr(unsafe.Pointer(wide(className))), 0)
			if prev != 0 {
				post.Call(prev, wmShow, 0, 0)
			}
			return nil
		}
		if err != nil {
			return err
		}
		dir, err := windows.KnownFolderPath(windows.FOLDERID_LocalAppData, 0)
		if err != nil {
			return err
		}
		// A beta must not write new settings into a stable installation's
		// strict profile. Keep the single-instance lock shared for hotkeys.
		base = filepath.Join(dir, "QuickRing-Preview")
		calendar = &lark{run: runLark}
	}
	engine, err := startEngine(base, c, h, calendar)
	if err != nil {
		return err
	}
	// Registering a DPI-aware manifest keeps cursor coordinates and window
	// regions in physical pixels. The API also covers local debug builds.
	user.NewProc("SetProcessDpiAwarenessContext").Call(^uintptr(3))
	instance, _, _ := kernel.NewProc("GetModuleHandleW").Call(0)
	h.icon, _, _ = user.NewProc("LoadImageW").Call(instance, 1, 1, 96, 96, 0x8000)
	if h.icon == 0 {
		h.icon, _, _ = user.NewProc("LoadIconW").Call(0, 32512)
	}
	name := className
	if h.testing {
		name += ".Check"
	}
	h.hwnd, err = registerWindow(instance, h.icon, name, h.windowProc, false)
	if err != nil {
		return err
	}
	defer h.cleanup()
	h.anchor = cursorPos()
	if !h.testing {
		h.ball, err = registerWindow(instance, h.icon, className+".Orb", h.orbProc, true)
		if err != nil {
			return err
		}
		h.taskbarMessage, _, _ = user.NewProc("RegisterWindowMessageW").Call(uintptr(unsafe.Pointer(wide("TaskbarCreated"))))
		h.trayVisible = h.tray(0, false)
		if err = h.setShortcut(str(engine.config.Prefs, "hotkey")); err != nil {
			message(0, "光圈 · 快捷键", err.Error()+"\n可以先点击托盘中的光圈图标，再到偏好设置换键。", windows.MB_ICONWARNING)
		}
	}
	h.testResult = "webview"
	user.NewProc("SetTimer").Call(h.hwnd, 1, 45000, 0)
	go h.serve(engine)
	if err := h.embed(base); err != nil {
		return err
	}
	return h.messageLoop()
}
func (h *host) messageLoop() error {
	var m messageData
	for {
		n, _, _ := getMessage.Call(uintptr(unsafe.Pointer(&m)), 0, 0, 0)
		if int32(n) == -1 {
			return invalid
		}
		if n == 0 {
			break
		}
		translateMessage.Call(uintptr(unsafe.Pointer(&m)))
		dispatchMessage.Call(uintptr(unsafe.Pointer(&m)))
	}
	if h.testing && h.testResult != "passed" {
		return invalid
	}
	if m.wp != 0 {
		return fail("WEBVIEW", "光圈界面意外停止。请重新打开并检查 WebView2 运行时。")
	}
	return nil
}
func (h *host) finishDesktop() error {
	// WebView2 sends window messages while it releases profile files.
	// A blocking WaitForSingleObject on its STA would prevent shutdown.
	defer windows.CoUninitialize()
	if h.testBrowser != 0 {
		defer windows.CloseHandle(h.testBrowser)
		if !waitForBrowser(h.testBrowser, 8*time.Second) {
			h.testResult = "browser-exit"
			return invalid
		}
	}
	if h.testBase != "" && !cleanTest(h.testBase) {
		h.testResult = "profile-cleanup"
		return invalid
	}
	return nil
}

// This runs only after the isolated panel's window and controller are gone.
func waitForBrowser(process windows.Handle, limit time.Duration) bool {
	const allInput, inputAvailable, remove = 0x04ff, 0x4, 1
	wait := user.NewProc("MsgWaitForMultipleObjectsEx")
	peek := user.NewProc("PeekMessageW")
	end := time.Now().Add(limit)
	var msg messageData
	for time.Now().Before(end) {
		timeout := max(1, time.Until(end).Milliseconds())
		result, _, _ := wait.Call(1, uintptr(unsafe.Pointer(&process)), uintptr(timeout), allInput, inputAvailable)
		switch result {
		case windows.WAIT_OBJECT_0:
			return true
		case windows.WAIT_OBJECT_0 + 1:
			if ok, _, _ := peek.Call(uintptr(unsafe.Pointer(&msg)), 0, 0, 0, remove); ok != 0 {
				translateMessage.Call(uintptr(unsafe.Pointer(&msg)))
				dispatchMessage.Call(uintptr(unsafe.Pointer(&msg)))
			}
		default:
			return false
		}
	}
	return false
}
func cleanTest(path string) bool {
	// File locks held by a utility process can take another moment to clear.
	for i := 0; i < 50; i++ {
		if os.RemoveAll(path) == nil {
			return true
		}
		time.Sleep(100 * time.Millisecond)
	}
	return false
}
func (h *host) abort(reason string) {
	if h.testing {
		fmt.Fprintln(os.Stdout, "QuickRing Windows check failed:", reason)
		if h.testBase != "" {
			cleanTest(h.testBase)
		}
	} else {
		if h.trayVisible {
			h.tray(2, false)
		}
		message(0, "无法启动光圈", "请安装或更新 Microsoft Edge WebView2 运行时，随后重新启动光圈。详见 Windows 使用说明。", windows.MB_ICONERROR)
	}
	// A fatal loader failure can happen during the embedded GetMessage loop.
	os.Exit(1)
}
func (h *host) cleanup() {
	h.stopping = true
	if h.trayVisible {
		h.tray(2, false)
	}
	if h.shortcutID != 0 {
		h.setShortcut("none")
	}
	h.releaseWeb()
	if h.ball != 0 {
		user.NewProc("DestroyWindow").Call(h.ball)
	}
	user.NewProc("DestroyWindow").Call(h.hwnd)
}
func (h *host) onUI(work func()) {
	done := make(chan struct{})
	h.ui <- func() { defer close(done); work() }
	post.Call(h.hwnd, wmRun, 0, 0)
	<-done
}
func (h *host) modal(work func()) {
	h.onUI(func() {
		if h.testing {
			return
		}
		h.modalOpen = true
		defer func() { h.modalOpen = false }()
		work()
	})
}
func (h *host) didLoad() {
	if h.ready {
		return
	}
	h.ready = true
	if h.testing {
		if h.preview {
			h.present()
		}
		h.testResult = "script"
		h.window.Eval(nativeCheck)
		return
	}
	user.NewProc("KillTimer").Call(h.hwnd, 1)
	user.NewProc("SetTimer").Call(h.hwnd, 2, 30000, 0)
	h.show("show")
}
func (h *host) present() {
	user.NewProc("KillTimer").Call(h.hwnd, 3)
	h.resumeBrowser()
	if h.ball != 0 {
		h.orb.hover = false
		showWindow.Call(h.ball, 0)
	}
	h.anchor = cursorPos()
	h.layout()
	h.visible = true
	showWindow.Call(h.hwnd, 5)
	_ = h.window.Show()
	user.NewProc("SetForegroundWindow").Call(h.hwnd)
	h.window.Focus()
}
func (h *host) show(event string) {
	if !h.ready || h.modalOpen || h.stopping {
		return
	}
	h.present()
	if event == "show" && !h.testing {
		select {
		case h.requests <- envelope{Payload: "morning"}:
			return
		default:
		}
	}
	h.send(event)
}
func (h *host) fold() {
	if h.testing {
		return
	}
	h.visible = false
	_ = h.window.Hide()
	showWindow.Call(h.hwnd, 0)
	user.NewProc("SetTimer").Call(h.hwnd, 3, 5000, 0)
	if h.showOrb || !h.trayVisible && h.shortcutID == 0 {
		if h.positionOrb() {
			showWindow.Call(h.ball, 4)
		} else if !h.trayVisible && h.shortcutID == 0 {
			h.present()
		}
	}
}
func (h *host) toggle() {
	if h.modalOpen || !h.ready {
		return
	}
	if h.visible {
		h.send("fold")
	} else {
		h.show("show")
	}
}
func (h *host) windowProc(hwnd uintptr, msg uint32, wp, lp uintptr) uintptr {
	switch msg {
	case wmRun:
		select {
		case f := <-h.ui:
			f()
		default:
		}
	case wmShow:
		h.show("show")
	case wmHotKey:
		if wp == h.shortcutID && h.shortcutID != 0 {
			h.toggle()
		}
	case wmClose:
		if h.ready {
			h.send("fold")
		}
	case wmStop:
		if !h.stopping {
			h.stopping = true
			user.NewProc("PostQuitMessage").Call(wp)
		}
	case wmTray:
		switch lp & 0xffff {
		case wmLeftUp:
			h.toggle()
		case wmRightUp:
			h.menu()
		case 0x405:
			h.show("review")
		}
	case wmTimer:
		if wp == 1 && (!h.ready || h.testing) {
			if h.window == nil {
				h.abort("timeout")
			}
			post.Call(hwnd, wmStop, 1, 0)
		} else if wp == 3 {
			user.NewProc("KillTimer").Call(hwnd, 3)
			if h.ready && !h.modalOpen {
				h.suspendBrowser()
			}
		} else if wp == 2 && h.ready && !h.modalOpen {
			if !h.trayVisible {
				h.trayVisible = h.tray(0, false)
			}
			if h.visible {
				h.send("clock")
			}
			select {
			case h.requests <- envelope{Payload: "recap"}:
			default:
			}
		}
	case wmDpiChanged, wmDisplayChange:
		if !h.placing && h.window != nil {
			post.Call(hwnd, wmLayout, 0, 0)
		}
	case wmLayout:
		if h.visible {
			h.layout()
		} else if h.orb.placed {
			h.positionOrb()
		}
	case 0x1c: // WM_ACTIVATEAPP
		if wp != 0 && h.ready && h.visible && !h.modalOpen && !h.testing {
			h.send("focus")
		}
	case wmDestroy:
		if !h.stopping {
			user.NewProc("PostQuitMessage").Call(0)
		}
	default:
		if h.taskbarMessage != 0 && uintptr(msg) == h.taskbarMessage {
			h.trayVisible = h.tray(0, false)
			return 0
		}
		n, _, _ := defProc.Call(hwnd, uintptr(msg), wp, lp)
		return n
	}
	return 0
}

package main

import (
	_ "embed"
	"fmt"
	"os"
	"runtime"
	"syscall"
	"testing"
	"time"
	"unsafe"

	"github.com/wailsapp/go-webview2/pkg/edge"
	"golang.org/x/sys/windows"
)

//go:embed session_test.js
var sessionCheck string

// Run on an interactive Windows desktop. The native panel stays hidden.
// Only the WebView2 controller changes visibility, without stealing focus,
// installing shortcuts, attaching the tray or interacting with other apps.
func TestWindowsWebViewSession(t *testing.T) {
	if os.Getenv("QUICKRING_WEBVIEW_TEST") != "1" {
		t.Skip("set QUICKRING_WEBVIEW_TEST=1 to exercise WebView2 on a Windows desktop")
	}
	runtime.LockOSThread()
	defer runtime.UnlockOSThread()
	if err := windows.CoInitializeEx(0, windows.COINIT_APARTMENTTHREADED|windows.COINIT_DISABLE_OLE1DDE); err != nil && err != syscall.Errno(1) {
		t.Fatal(err)
	}
	base := t.TempDir()
	h := &host{testing: true, testBase: base, testResult: "loading", ui: make(chan func(), 16), requests: make(chan envelope, 128)}
	defer func() {
		if err := h.finishDesktop(); err != nil {
			t.Error(h.testResult, err)
		}
	}()
	e, err := startEngine(base, testClock(), h, nil)
	if err != nil {
		t.Fatal(err)
	}
	old := nativeCheck
	nativeCheck = sessionCheck
	defer func() { nativeCheck = old }()
	const cycleMessage = 0x8081
	const resumeMessage = 0x8082
	suspended := false
	holdIdle := os.Getenv("QUICKRING_HOLD_IDLE") == "1"
	count := 0
	var slowest time.Duration
	var previous time.Time
	proc := func(hwnd uintptr, msg uint32, wp, lp uintptr) uintptr {
		if msg == wmStop && wp == 0 && h.testResult == "passed" && holdIdle {
			holdIdle = false
			if h.window.Hide() == nil && h.suspendBrowser() {
				// Allow a profiler to sample just this test and its private
				// WebView2 process group. No work runs in a background loop.
				if timer, _, _ := user.NewProc("SetTimer").Call(hwnd, 43, 24000, 0); timer != 0 {
					fmt.Println("QUICKRING_IDLE_SAMPLE")
					return 0
				}
			}
		}
		if msg == wmTimer && wp == 43 {
			user.NewProc("KillTimer").Call(hwnd, 43)
			return h.windowProc(hwnd, wmStop, 0, 0)
		}
		if msg == wmTimer && wp == 42 {
			user.NewProc("KillTimer").Call(hwnd, 42)
			msg = resumeMessage
		}
		if msg != cycleMessage && msg != resumeMessage {
			return h.windowProc(hwnd, msg, wp, lp)
		}
		if h.window == nil || !h.ready || h.stopping {
			return 0
		}
		if msg == cycleMessage {
			if h.window.Hide() != nil {
				h.testResult = "hide"
				post.Call(h.hwnd, wmStop, 1, 0)
				return 0
			}
			if count == 2 && h.suspendBrowser() {
				user.NewProc("SetTimer").Call(hwnd, 42, 850, 0)
				return 0
			}
		} else {
			view := h.web.GetICoreWebView2_3()
			if view != nil {
				var flag int32
				methods := *(**suspendMethods)(unsafe.Pointer(view))
				hr, _, _ := methods.isSuspended.Call(uintptr(unsafe.Pointer(view)), uintptr(unsafe.Pointer(&flag)))
				suspended = hr == 0 && flag != 0
				view.Release()
			}
			h.resumeBrowser()
		}
		if h.window.Show() != nil {
			h.testResult = "controller"
			post.Call(hwnd, wmStop, 1, 0)
			return 0
		}
		h.layout()
		now := time.Now()
		if !previous.IsZero() {
			slowest = max(slowest, now.Sub(previous))
		}
		previous = now
		count++
		h.send("show")
		return 0
	}
	instance, _, _ := kernel.NewProc("GetModuleHandleW").Call(0)
	h.hwnd, err = registerWindow(instance, 0, className+".Session."+uuid(), proc, false)
	if err != nil {
		t.Fatal(err)
	}
	defer h.cleanup()
	h.anchor = cursorPos()
	user.NewProc("SetTimer").Call(h.hwnd, 1, 90000, 0)
	go h.serve(e)
	defer close(h.requests)
	if err := h.embed(base); err != nil {
		t.Fatal(err)
	}
	h.window.MessageCallback = func(s string, web *edge.ICoreWebView2, args *edge.ICoreWebView2WebMessageReceivedEventArgs) {
		if s == `{"test":"cycle"}` {
			if origin, err := args.GetSource(); err == nil && origin == pageURL {
				post.Call(h.hwnd, cycleMessage, 0, 0)
			}
			return
		}
		h.receive(s, web, args)
	}
	err = h.messageLoop()
	t.Logf("cycles=%d longest interval=%s suspend confirmed=%v result=%s", count, slowest, suspended, h.testResult)
	if err != nil || count != 150 || slowest > 5*time.Second || !h.guard.start.navigated {
		t.Fatal("WebView2 session failed", err)
	}
}

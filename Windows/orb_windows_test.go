package main

import (
	"runtime"
	"testing"
	"unsafe"
)

func TestWindowsLayeredOrb(t *testing.T) {
	runtime.LockOSThread()
	defer runtime.UnlockOSThread()
	instance, _, _ := kernel.NewProc("GetModuleHandleW").Call(0)
	class := className + ".TestOrb." + uuid()
	h := &host{testing: true, anchor: cursorPos()}
	var err error
	h.ball, err = registerWindow(instance, 0, class, h.orbProc, true)
	if err != nil {
		t.Fatal(err)
	}
	defer user.NewProc("UnregisterClassW").Call(uintptr(unsafe.Pointer(wide(class))), instance)
	defer user.NewProc("DestroyWindow").Call(h.ball)
	if !h.positionOrb() {
		t.Fatal("native layered window update failed")
	}
	get := func() uintptr {
		process, _, _ := kernel.NewProc("GetCurrentProcess").Call()
		n, _, _ := user.NewProc("GetGuiResources").Call(process, 0)
		return n
	}
	brush, _, _ := gdi.NewProc("CreateSolidBrush").Call(0)
	if brush == 0 {
		t.Fatal("reference brush")
	}
	defer deleteGDI.Call(brush)
	before := get()
	if before < 1 {
		t.Fatal("GDI counter unavailable")
	}
	for i := 0; i < 150; i++ {
		h.orb.size = []string{"standard", "small", "large"}[i%3]
		h.orb.night = i%2 == 0
		h.pending, h.urgent = i, i%5
		if !h.positionOrb() {
			t.Fatalf("redraw #%d", i)
		}
		var r rect
		user.NewProc("GetWindowRect").Call(h.ball, uintptr(unsafe.Pointer(&r)))
		if r.Right-r.Left != h.orb.side || r.Bottom-r.Top != h.orb.side || h.orb.drawn.count != min(100, i) {
			t.Fatal("geometry/contents", r, h.orb)
		}
	}
	after := get()
	if after > before+1 {
		t.Fatalf("GDI resources increased: %d to %d", before, after)
	}
	if n := testing.AllocsPerRun(500, func() { h.drawOrb() }); n != 0 {
		t.Fatal("cached frame allocated", n)
	}
	t.Logf("150 layered updates, DPI %d, process GDI %d -> %d; cached frame 0 allocs", dpi(h.ball), before, after)
}

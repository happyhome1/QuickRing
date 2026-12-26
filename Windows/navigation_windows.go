package main

import (
	"sync/atomic"
	"unsafe"

	"github.com/wailsapp/go-webview2/pkg/edge"
	"golang.org/x/sys/windows"
)

// Use the base WebView2 COM interfaces in WebView2.h. The full generated
// pkg/webview2 in go-webview2 v1.0.23 registers unrelated callbacks taking
// Go strings during init, which panics before main on Windows. Keep callback
// parameters pointer-sized, including the UTF-16 out parameter of get_Uri.
// The edge package supplies the controller and resource/message handlers.
// Addresses below are zero-based slots including the three IUnknown methods.
type viewMethods struct {
	_                     [7]edge.ComProc
	addNavigationStarting edge.ComProc // 7
	_                     [29]edge.ComProc
	getBrowserProcessID   edge.ComProc // 37
	_                     [6]edge.ComProc
	addNewWindowRequested edge.ComProc // 44
}
type controllerMethods struct {
	_     [24]edge.ComProc
	close edge.ComProc // 24
}
type startingArgs struct {
	methods *struct {
		_         [3]edge.ComProc
		getURI    edge.ComProc // 3
		_         [4]edge.ComProc
		putCancel edge.ComProc // 8
	}
}
type popupArgs struct {
	methods *struct {
		_          [6]edge.ComProc
		putHandled edge.ComProc // 6
	}
}

var (
	unknownID  = windows.GUID{Data4: [8]byte{0xc0, 0, 0, 0, 0, 0, 0, 0x46}}
	startingID = windows.GUID{Data1: 0x9adbe429, Data2: 0xf36d, Data3: 0x432b, Data4: [8]byte{0x9d, 0xdc, 0xf8, 0x88, 0x1f, 0xbd, 0x76, 0xe3}}
	popupID    = windows.GUID{Data1: 0xd4c185fe, Data2: 0xc81c, Data3: 0x4989, Data4: [8]byte{0x97, 0xaf, 0x2d, 0x3f, 0xa7, 0xab, 0x56, 0x51}}
)

type handlerMethods struct {
	query, addRef, release, invoke edge.ComProc
}
type viewHandler struct {
	methods   *handlerMethods
	iid       windows.GUID
	refs      atomic.Uint32
	navigated bool // Accessed only by the WebView2 STA.
}

func handlerQuery(h *viewHandler, iid *windows.GUID, out **viewHandler) uintptr {
	if out == nil {
		return 0x80004003
	} // E_POINTER
	*out = nil
	if iid == nil || (*iid != unknownID && *iid != h.iid) {
		return 0x80004002
	} // E_NOINTERFACE
	handlerAddRef(h)
	*out = h
	return 0
}
func handlerAddRef(h *viewHandler) uintptr  { return uintptr(h.refs.Add(1)) }
func handlerRelease(h *viewHandler) uintptr { return uintptr(h.refs.Add(^uint32(0))) }
func methodsFor(invoke any) handlerMethods {
	return handlerMethods{edge.NewComProc(handlerQuery), edge.NewComProc(handlerAddRef), edge.NewComProc(handlerRelease), edge.NewComProc(invoke)}
}

var startingMethods = methodsFor(onNavigation)
var popupMethods = methodsFor(onPopup)

func onNavigation(h *viewHandler, _ *edge.ICoreWebView2, args *startingArgs) uintptr {
	var uri *uint16
	hr, _, _ := args.methods.getURI.Call(uintptr(unsafe.Pointer(args)), uintptr(unsafe.Pointer(&uri)))
	if uri != nil {
		defer windows.CoTaskMemFree(unsafe.Pointer(uri))
	}
	if hr != 0 || uri == nil || windows.UTF16PtrToString(uri) != pageURL || h.navigated {
		result, _, _ := args.methods.putCancel.Call(uintptr(unsafe.Pointer(args)), 1)
		return result
	}
	h.navigated = true
	return 0
}
func onPopup(_ *viewHandler, _ *edge.ICoreWebView2, args *popupArgs) uintptr {
	result, _, _ := args.methods.putHandled.Call(uintptr(unsafe.Pointer(args)), 1)
	return result
}

// The host owns both handlers through controller.Close, which detaches
// the events. No handler references an engine, vault or calendar object.
type navigationGuard struct {
	start, popup viewHandler
}

func (g *navigationGuard) attach(web *edge.ICoreWebView2) error {
	g.start.methods, g.start.iid = &startingMethods, startingID
	g.popup.methods, g.popup.iid = &popupMethods, popupID
	methods := *(**viewMethods)(unsafe.Pointer(web))
	for _, event := range []struct {
		add     edge.ComProc
		handler *viewHandler
	}{
		{methods.addNavigationStarting, &g.start},
		{methods.addNewWindowRequested, &g.popup},
	} {
		var token edge.EventRegistrationToken
		event.handler.refs.Store(1)
		hr, _, _ := event.add.Call(uintptr(unsafe.Pointer(web)), uintptr(unsafe.Pointer(event.handler)), uintptr(unsafe.Pointer(&token)))
		handlerRelease(event.handler)
		if hr != 0 {
			return windows.Errno(hr)
		}
	}
	return nil
}
func closeController(controller *edge.ICoreWebView2Controller) {
	methods := *(**controllerMethods)(unsafe.Pointer(controller))
	methods.close.Call(uintptr(unsafe.Pointer(controller)))
	controller.Release()
}

func releaseEnvironment(env *edge.ICoreWebView2Environment) {
	// Balance edge.Chromium.EnvironmentCompleted's AddRef after Close.
	if env != nil {
		(*edge.IUnknown)(unsafe.Pointer(env)).Vtbl.CallRelease(unsafe.Pointer(env))
	}
}

// The process handle is only for waiting on our temporary WebView2 profile.
// It carries no permission to terminate or modify the browser process.
func testBrowserHandle(web *edge.ICoreWebView2) (windows.Handle, error) {
	methods := *(**viewMethods)(unsafe.Pointer(web))
	var pid uint32
	hr, _, _ := methods.getBrowserProcessID.Call(uintptr(unsafe.Pointer(web)), uintptr(unsafe.Pointer(&pid)))
	if hr != 0 || pid == 0 {
		return 0, invalid
	}
	return windows.OpenProcess(windows.SYNCHRONIZE, false, pid)
}

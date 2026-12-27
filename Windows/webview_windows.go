package main

import (
	"embed"
	"os"
	"path/filepath"
	"runtime"
	"strings"

	"github.com/wailsapp/go-webview2/pkg/edge"
)

//go:embed assets/ui/index.html assets/ui/motion.js assets/ui/app.js assets/ui/panel.css assets/ui/ring.css
var uiFiles embed.FS

//go:embed selftest.js
var nativeCheck string

const pageURL = "https://quickring.invalid/index.html"

var mimeTypes = map[string]string{"index.html": "text/html", "motion.js": "text/javascript", "app.js": "text/javascript", "panel.css": "text/css", "ring.css": "text/css"}

func (h *host) resource(req *edge.ICoreWebView2WebResourceRequest, args *edge.ICoreWebView2WebResourceRequestedEventArgs) {
	uri, err := req.GetUri()
	method, err2 := req.GetMethod()
	status, reason, mime := 403, "Forbidden", "text/plain"
	data := []byte("Blocked")
	const origin = "https://quickring.invalid/"
	if err == nil && err2 == nil && method == "GET" && strings.HasPrefix(uri, origin) {
		file := strings.TrimPrefix(uri, origin)
		if t, ok := mimeTypes[file]; ok {
			if b, err := uiFiles.ReadFile("assets/ui/" + file); err == nil {
				data, status, reason, mime = b, 200, "OK", t
			}
		}
	}
	headers := "Content-Type: " + mime + "; charset=utf-8\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nReferrer-Policy: no-referrer\r\nCross-Origin-Resource-Policy: same-origin\r\n"
	if uri == pageURL {
		headers += "Content-Security-Policy: default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; frame-ancestors 'none'; form-action 'none'; base-uri 'none'\r\n"
	}
	// In go-webview2 v1.0.23 CreateWebResourceResponse shadows its stream
	// variable and passes a null body. Attach the bytes explicitly, including
	// for the blocked response. Never fall back to fetching a missing asset.
	response, err := h.window.Environment().CreateWebResourceResponse(nil, status, reason, headers)
	if err != nil {
		h.abort("resources")
		return
	}
	defer response.Release()
	if err = response.PutByteContent(data); err != nil {
		h.abort("resource-content")
		return
	}
	if err = args.PutResponse(response); err != nil {
		h.abort("resources")
	}
	if h.testing && !h.ready && status == 200 {
		switch uri {
		case pageURL:
			h.testResult = "document"
		case origin + "app.js":
			h.testResult = "app-script"
		}
	}
}

func (h *host) embed(base string) error {
	// No browser command-line flags, remote debugging endpoint or profile
	// override should come from our launcher.
	for _, key := range []string{"WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS", "WEBVIEW2_BROWSER_EXECUTABLE_FOLDER", "WEBVIEW2_USER_DATA_FOLDER", "WEBVIEW2_PIPE_FOR_SCRIPT_DEBUGGER"} {
		os.Unsetenv(key)
	}
	browser := edge.NewChromium()
	browser.DataPath = filepath.Join(base, "WebView2")
	if _, err := directory(browser.DataPath, true); err != nil {
		return err
	}
	browser.SetGlobalPermission(edge.CoreWebView2PermissionStateDeny)
	browser.SetErrorCallback(func(err error) { h.abort("webview") })
	browser.WebResourceRequestedCallback = h.resource
	browser.MessageCallback = h.receive
	browser.ProcessFailedCallback = func(_ *edge.ICoreWebView2, _ *edge.ICoreWebView2ProcessFailedEventArgs) {
		if !h.stopping {
			post.Call(h.hwnd, wmStop, 1, 0)
		}
	}
	if !browser.Embed(h.hwnd) {
		return invalid
	}
	h.window = browser
	web, err := browser.GetController().GetCoreWebView2()
	if err != nil {
		return err
	}
	h.web = web
	if h.testing {
		h.testBrowser, err = testBrowserHandle(web)
		if err != nil {
			h.testResult = "browser-process"
			return err
		}
	}
	settings, err := browser.GetSettings()
	if err != nil {
		return err
	}
	defer settings.Release()
	for _, put := range []func(bool) error{
		settings.PutAreDevToolsEnabled, settings.PutAreHostObjectsAllowed, settings.PutAreDefaultContextMenusEnabled, settings.PutAreDefaultScriptDialogsEnabled,
		settings.PutIsStatusBarEnabled, settings.PutIsZoomControlEnabled, settings.PutAreBrowserAcceleratorKeysEnabled,
	} {
		if err := put(false); err != nil {
			return err
		}
	}
	_ = browser.PutIsGeneralAutofillEnabled(false)
	_ = browser.PutIsPasswordAutosaveEnabled(false)
	_ = browser.PutIsSwipeNavigationEnabled(false)
	_ = browser.AllowExternalDrag(false)
	browser.AddWebResourceRequestedFilter("*", edge.COREWEBVIEW2_WEB_RESOURCE_CONTEXT_ALL)
	if err = h.guard.attach(web); err != nil {
		return err
	}
	browser.SetBackgroundColour(0, 0, 0, 0)
	h.layout()
	h.testResult = "navigation"
	browser.Navigate(pageURL)
	return nil
}
func (h *host) releaseWeb() {
	if h.window == nil {
		return
	}
	h.window.ShuttingDown()
	if h.web != nil {
		h.web.Release()
	}
	controller := h.window.GetController()
	if controller != nil {
		closeController(controller)
	}
	releaseEnvironment(h.window.Environment())
	runtime.KeepAlive(&h.guard)
}

type envelope struct {
	ID      int    `json:"id"`
	Payload string `json:"payload"`
	Zone    string `json:"zone"`
	Test    string `json:"test"`
}

func (h *host) receive(text string, _ *edge.ICoreWebView2, args *edge.ICoreWebView2WebMessageReceivedEventArgs) {
	source, err := args.GetSource()
	if h.stopping || err != nil || source != pageURL || len(text) > 3<<20 {
		return
	}
	var msg envelope
	if decodeStrict([]byte(text), &msg) != nil {
		return
	}
	if h.testing && msg.Test != "" {
		if msg.Test == "passed" && h.ready && h.guard.start.navigated {
			h.testResult = "passed"
		} else if strings.HasPrefix(msg.Test, "failed-") && validText(msg.Test, 40, false, false) {
			h.testResult = msg.Test
		} else {
			h.testResult = "invalid-result"
		}
		post.Call(h.hwnd, wmStop, 0, 0)
		return
	}
	if msg.ID < 1 || msg.Payload == "" {
		return
	}
	if h.testing && !h.ready {
		h.testResult = "bridge"
	}
	select {
	case h.requests <- msg:
	default:
		h.reply(msg.ID, failure(fail("BUSY", "请求过多，请稍候再试。")))
	}
}
func (h *host) reply(id int, reply string) {
	if err := h.web.PostWebMessageAsString(jsonText(obj{"id": id, "reply": reply})); err != nil {
		post.Call(h.hwnd, wmStop, 1, 0)
	}
}
func (h *host) send(event string) {
	if h.ready && !h.stopping {
		_ = h.web.PostWebMessageAsString(jsonText(obj{"event": event}))
	}
}

// One worker serializes the local index, state journal and CLI. Only the
// original STA thread handles COM and modal UI, outside WebView callbacks.
func (h *host) serve(e *engine) {
	for msg := range h.requests {
		if msg.ID == 0 {
			if msg.Payload == "morning" {
				morning := e.reminder(true)
				h.onUI(func() {
					if morning {
						h.send("morning")
					} else {
						h.send("show")
					}
				})
			} else {
				remind := e.reminder(false)
				pending, urgent := e.counts(e.today())
				h.onUI(func() {
					if h.pending != pending || h.urgent != urgent || remind {
						h.pending, h.urgent = pending, urgent
						if h.trayVisible {
							h.tray(1, remind)
						}
						if !h.visible && h.orb.placed {
							h.drawOrb()
						}
					}
				})
			}
			continue
		}
		if !h.testing {
			e.updateZone(msg.Zone)
		}
		q, err := request(msg.Payload)
		op := str(q, "op")
		if h.testing && (has("pick vault.pick vault.unlink vault.probe open folder copy calendar.connect calendar.perform calendar.export vault.note prefs.set", op)) {
			err = denied
		}
		var meta obj
		var reply string
		if err == nil {
			data, callErr := e.execute(q)
			err = callErr
			if err == nil {
				meta = e.meta()
				reply = jsonText(obj{"ok": true, "data": data, "meta": meta})
			}
		}
		if err != nil {
			reply = failure(err)
			op = ""
		}
		if meta == nil {
			meta = e.meta()
		}
		badge := child(meta, "badge")
		size, night := str(e.config.Prefs, "orbSize"), str(e.config.Prefs, "skin") == "night"
		pending, urgent, orb := number(badge, "pending", 0), number(badge, "urgent", 0), yes(e.config.Prefs, "showOrb")
		h.onUI(func() {
			h.reply(msg.ID, reply)
			if pending != h.pending || urgent != h.urgent {
				h.pending, h.urgent = pending, urgent
				if h.trayVisible {
					h.tray(1, false)
				}
			}
			resize := h.orb.size != size
			h.orb.size, h.orb.night = size, night
			h.showOrb = orb
			if !h.visible && h.ball != 0 && h.orb.placed {
				if resize {
					h.positionOrb()
				} else {
					h.drawOrb()
				}
			}
			switch op {
			case "ready":
				h.didLoad()
			case "close":
				h.fold()
			case "quit":
				post.Call(h.hwnd, wmStop, 0, 0)
			}
		})
	}
}

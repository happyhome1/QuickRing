package main

import (
	"bufio"
	"fmt"
	"maps"
	"os"
	"path/filepath"
	"testing"
	"time"
)

// Only compiled by go test. Neither credentials, user files, the clipboard
// nor remote calendars are used by the browser and protocol test suites.
type fakeHost struct {
	root          string
	approve       bool
	exported      []byte
	beforeConfirm func()
}

func (h *fakeHost) confirm(title, detail string) bool {
	if h.beforeConfirm != nil {
		h.beforeConfirm()
	}
	if title == "连接此 Obsidian 目录？" || title == "断开 Obsidian？" {
		return true
	}
	ok := h.approve
	h.approve = false
	return ok
}
func (h *fakeHost) pick(folder bool) (string, error) {
	if folder {
		return filepath.Join(h.root, "文稿", "QuickRing"), nil
	}
	return filepath.Join(h.root, "说明.txt"), nil
}
func (h *fakeHost) export(b []byte) (bool, error)  { h.exported = b; return true, nil }
func (h *fakeHost) open(s string) error            { return nil }
func (h *fakeHost) copyText(s string) (obj, error) { return obj{"testText": s}, nil }
func (h *fakeHost) hotkey(s string) error          { return nil }

type fakeLark struct {
	current     obj
	log         []string
	drop, other bool
}

func (f *fakeLark) run(args []string, body obj) (obj, error) {
	if args[0] == "auth" {
		id := "user-sample"
		if f.other {
			id = "user-changed"
		}
		return obj{"brand": "feishu", "appId": "app-sample", "identities": obj{"user": obj{"available": true, "openId": id, "scope": calendarScopes, "userName": "演示账号"}}}, nil
	}
	action := args[2]
	f.log = append(f.log, action)
	switch action {
	case "list":
		return obj{"calendar_list": []any{obj{"calendar_id": "example", "summary": "个人安排", "role": "owner"}, obj{"calendar_id": "readonly", "summary": "只读", "role": "reader"}}}, nil
	case "create", "patch":
		if action == "create" {
			f.current = obj{"event_id": "test_123", "organizer_calendar_id": "example"}
		}
		maps.Copy(f.current, body)
		if f.drop {
			return nil, offline
		}
	case "get":
	case "instance_view":
		return obj{"items": []any{f.current}}, nil
	case "delete":
		f.current["status"] = "cancelled"
		if f.drop {
			return nil, offline
		}
		return obj{}, nil
	default:
		return nil, denied
	}
	return obj{"event": f.current}, nil
}
func testClock() clock {
	z, _ := time.LoadLocation("America/New_York")
	t, _ := time.Parse(time.RFC3339, "2026-12-25T22:15:00Z")
	return clock{z, func() time.Time { return t }}
}
func testHost(root string) *fakeHost {
	if err := os.MkdirAll(filepath.Join(root, "文稿", "QuickRing"), 0700); err != nil {
		panic(err)
	}
	if err := os.WriteFile(filepath.Join(root, "说明.txt"), []byte("demo"), 0600); err != nil {
		panic(err)
	}
	return &fakeHost{root: root}
}
func TestMain(m *testing.M) {
	if len(os.Args) != 2 || os.Args[1] != "--rpc" {
		os.Exit(m.Run())
	}
	base, err := os.MkdirTemp("", "QuickRing-Checks-")
	if err != nil {
		panic(err)
	}
	defer os.RemoveAll(base)
	h, f := testHost(base), &fakeLark{}
	var e *engine
	boot := func() {
		e, err = startEngine(filepath.Join(base, "Settings"), testClock(), h, &lark{run: f.run})
		if err != nil {
			panic(err)
		}
	}
	boot()
	var shareStatus string
	realResolver := resolveShare
	picked, _ := h.pick(true)
	resolveShare = func(path string) (string, error) {
		if path == picked && shareStatus != "" {
			switch shareStatus {
			case "TEST_NAS_OFFLINE":
				return "", shareUnavailable
			case "TEST_NAS_CHANGED":
				return filepath.Join(base, "other", "QuickRing"), nil
			default:
				return path, nil
			}
		}
		return realResolver(path)
	}
	in := bufio.NewScanner(os.Stdin)
	in.Buffer(make([]byte, 8192), 2<<20)
	for in.Scan() {
		switch in.Text() {
		case "TEST_NAS_ONLINE", "TEST_NAS_OFFLINE", "TEST_NAS_CHANGED":
			shareStatus = in.Text()
		case "TEST_DIRECTORY":
			path, _ := h.pick(true)
			fmt.Println(jsonText(obj{"ok": true, "data": obj{"path": path}}))
			continue
		case "RESTART":
			boot()
		case "APPROVE_TEST":
			h.approve = true
		default:
			fmt.Println(e.handle(in.Text()))
			continue
		}
		fmt.Println(jsonText(obj{"ok": true, "meta": e.meta(), "data": obj{}}))
	}
}

package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"
)

type fixture struct {
	t      *testing.T
	e      *engine
	host   *fakeHost
	remote *fakeLark
}

func testApp(t *testing.T, space string) *fixture {
	t.Helper()
	root := t.TempDir()
	x := &fixture{t: t, host: testHost(root), remote: &fakeLark{}}
	e, err := startEngine(filepath.Join(root, "Profile"), testClock(), x.host, &lark{run: x.remote.run})
	if err != nil {
		t.Fatal(err)
	}
	x.e = e
	if space == "vault" {
		x.ok("vault.pick", nil)
	} else if space != "" {
		x.ok("space.choose", obj{"name": space})
	}
	return x
}
func (x *fixture) reply(op string, q obj) obj {
	x.t.Helper()
	if q == nil {
		q = obj{}
	}
	q["op"], q["space"], q["v"] = op, x.e.spaceName(), 1
	var r obj
	if err := json.Unmarshal([]byte(x.e.handle(jsonText(q))), &r); err != nil {
		x.t.Fatal(err)
	}
	return r
}
func (x *fixture) ok(op string, q obj) obj {
	x.t.Helper()
	a := x.reply(op, q)
	if !yes(a, "ok") {
		x.t.Fatalf("%s: %s", op, jsonText(a))
	}
	return child(a, "data")
}
func (x *fixture) blocked(op string, q obj, code string) {
	x.t.Helper()
	a := x.reply(op, q)
	if yes(a, "ok") || str(a, "code") != code {
		x.t.Fatalf("%s: expected %s, got %s", op, code, jsonText(a))
	}
}
func (x *fixture) save(kind string, q obj) obj {
	x.t.Helper()
	q["action"], q["kind"], q["requestId"] = "create", kind, uuid()
	return child(x.ok("save", q), "item")
}
func ref(item obj) obj { return obj{"id": item["id"], "version": item["version"]} }
func edit(item obj, action string, value bool) obj {
	q := ref(item)
	q["kind"], q["action"], q["requestId"], q["value"] = item["kind"], action, uuid(), value
	return q
}
func (x *fixture) restart() {
	x.t.Helper()
	e, err := startEngine(x.e.base, testClock(), x.host, &lark{run: x.remote.run})
	if err != nil {
		x.t.Fatal(err)
	}
	x.e = e
}

func TestSpaceBoundaries(t *testing.T) {
	x := testApp(t, "personal")
	x.ok("draft.set", obj{"key": "capture", "value": `{"body":"草稿"}`})
	x.save("capture", obj{"body": "未公开的材料"})
	x.ok("space.choose", obj{"name": "example"})
	if len(child(x.ok("boot", nil), "drafts")) != 0 {
		t.Fatal("leaked draft")
	}
	if number(x.ok("list", obj{"scope": "captures"}), "total", 0) != 3 {
		t.Fatal("sample contents")
	}
	if !strings.Contains(x.e.handle(`{"v":1,"op":"draft.set","space":"personal","key":"capture","value":""}`), "SPACE") {
		t.Fatal("stale page")
	}
	x.restart()
	if number(x.ok("list", obj{"scope": "skills"}), "total", 0) != 12 {
		t.Fatal("skills")
	}
	x.ok("space.choose", obj{"name": "personal"})
	if !strings.Contains(str(child(x.ok("boot", nil), "drafts"), "capture"), "草稿") {
		t.Fatal("missing draft")
	}
	if number(x.ok("list", obj{"scope": "captures"}), "total", 0) != 1 {
		t.Fatal("wrong personal contents")
	}
	x.ok("vault.pick", nil)
	if number(x.ok("list", obj{"scope": "captures"}), "total", 9) != 0 {
		t.Fatal("unexpected migration")
	}
	x.ok("vault.unlink", nil)
	if x.e.spaceName() != "personal" {
		t.Fatal("unlink")
	}
}
func TestRequestBoundary(t *testing.T) {
	x := testApp(t, "personal")
	for _, bad := range []string{
		`{"op":"boot","v":2}`, `{"v":1,"op":"open","path":"file:///foo"}`, `{"v":1,"op":"calendar.perform","approve":true}`,
		`{"v":1,"op":"calendar.export","destination":" C:"}`, `{"v":1,"op":"calendar.connect","arguments":[]}`,
		`{"v":1,"op":"save","kind":"task","action":"create","quick":"a","targets":["feishu"]}`,
		`{"v":1,"op":"save","kind":"capture","action":"create","body":true}`,
		`{"v":1,"op":"save","kind":"capture","action":"create","body":"正文","tags":[14]}`,
		`{"v":1,"op":"save","kind":"task","action":"create","title":"test","plan":{"mode":"timed","day":"2026-10-10","send":true}}`,
		`{"v":1,"op":"prefs.set","key":"hotkey","value":{"args":"..."} }`, `{"v":1,"op":"vault.pick","root":"."}`,
		`{"v":1,"op":"folder","skills":"yes"}`, `{"v":1,"op":"list","offset":1.5}`,
		`{"v":1,"op":"shell"}`, `{"v":1,"op":"folder","versions":true}{}`, strings.Repeat("x", 1<<20+1),
	} {
		if _, err := request(bad); err == nil {
			t.Fatalf("accepted %.100s", bad)
		}
	}
	x.blocked("calendar.connect", obj{"service": "apple"}, "DENIED")
	x.blocked("calendar.connect", obj{"service": "google"}, "DENIED")
	x.blocked("prefs.set", obj{"key": "hotkey", "value": "launch"}, "DENIED")
	if len(x.remote.log) != 0 {
		t.Fatal("unexpected service call")
	}
}
func TestVaultRoundTrip(t *testing.T) {
	x := testApp(t, "vault")
	a := x.save("capture", obj{"body": "正文\n保留换行", "tags": []string{"灵感"}})
	r := x.e.space.items[str(a, "id")]
	path, err := x.e.space.verified(r)
	if err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	src := "\ufeff" + strings.ReplaceAll(strings.Replace(string(data), `tags: ["QuickRing/灵感"]`, "# 备注\ntags: # 列表\n  - 外部 # 保留\n  - QuickRing/灵感\nunknown_key: '外部编辑器'\nqr_calendar_targets: [feishu]", 1), "\n", "\r\n")
	if err := os.WriteFile(path, []byte(src), 0600); err != nil {
		t.Fatal(err)
	}
	q := obj{"kind": "capture", "requestId": uuid(), "action": "edit", "id": a["id"], "version": a["version"], "body": "新正文\n不改换行", "tags": []string{"测试"}}
	x.blocked("save", q, "CONFLICT")
	if b, _ := os.ReadFile(path); string(b) != src {
		t.Fatal("newer file overwritten")
	}
	q["version"] = digest([]byte(src))
	saved := child(x.ok("save", q), "item")
	if !yes(x.ok("save", q), "replayed") {
		t.Fatal("missing idempotency")
	}
	data, _ = os.ReadFile(path)
	for _, expected := range []string{"\ufeff---\r\n", "# 备注", "# 列表", "# 保留", "外部", "QuickRing/测试", "unknown_key: '外部编辑器'", "qr_calendar_targets: [feishu]", "新正文\r\n不改换行"} {
		if !strings.Contains(string(data), expected) {
			t.Fatalf("lost %q", expected)
		}
	}
	backups, err := os.ReadDir(x.e.space.versions)
	if err != nil || len(backups) != 1 {
		t.Fatal("expected one backup")
	}
	if b, _ := os.ReadFile(filepath.Join(x.e.space.versions, backups[0].Name())); string(b) != src {
		t.Fatal("backup not byte-identical")
	}
	x.ok("trash", ref(saved))
	if _, err = os.Stat(path); !os.IsNotExist(err) {
		t.Fatal("trash")
	}
	x.restart()
	x.ok("restore", ref(saved))
	if b, _ := os.ReadFile(path); digest(b) != str(saved, "version") {
		t.Fatal("restore not byte-identical")
	}
	if len(x.remote.log) > 0 {
		t.Fatal("unexpected sync")
	}
}
func TestVaultReplacedOrDuplicated(t *testing.T) {
	x := testApp(t, "vault")
	task := x.save("task", obj{"quick": "笔记"})
	r := x.e.space.items[str(task, "id")]
	path, err := x.e.space.verified(r)
	if err != nil {
		t.Fatal(err)
	}
	data, _ := os.ReadFile(path)
	duplicate := filepath.Join(filepath.Dir(path), "冲突副本.md")
	if err = os.WriteFile(duplicate, data, 0600); err != nil {
		t.Fatal(err)
	}
	x.ok("vault.refresh", nil)
	if x.e.space.skipped != 2 || x.e.space.items[r.ID] != nil {
		t.Fatal("accepted duplicate")
	}
	x.blocked("save", edit(task, "done", true), "MISSING")
	if err = os.Remove(duplicate); err != nil {
		t.Fatal(err)
	}
	x.ok("vault.refresh", nil)
	old := filepath.Dir(path)
	if err = os.Rename(old, old+"-original"); err != nil {
		t.Fatal(err)
	}
	if err = os.Mkdir(old, 0700); err != nil {
		t.Fatal(err)
	}
	x.blocked("save", edit(task, "done", true), "VAULT_MISSING")
	if files, _ := os.ReadDir(old); len(files) > 0 {
		t.Fatal("wrote into replacement")
	}
	x.restart()
	if x.e.space != nil || !x.e.needsAccess {
		t.Fatal("reconnected to substituted folder")
	}
}
func TestRejectLinksAndInvalidNotes(t *testing.T) {
	x := testApp(t, "vault")
	dir := filepath.Join(x.e.space.root.Root, "待办")
	outside := filepath.Join(x.host.root, "说明.txt")
	if err := os.Link(outside, filepath.Join(dir, "外部.md")); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(outside, filepath.Join(dir, "链接.md")); err != nil && runtime.GOOS != "windows" {
		t.Fatal(err)
	}
	if _, err := readFile(outside, maxNote); err == nil {
		t.Fatal("read a hard link")
	}
	for i, b := range [][]byte{[]byte("手动笔记"), {0xff}, []byte("---\nqr_id: a\nqr_id: b\n---\n"), []byte("---\nqr_schema: 7\n---\n"), []byte("---\nqr_title: |-\n  external\n---\ntext")} {
		if err := os.WriteFile(filepath.Join(dir, fmt.Sprintf("invalid-%d.md", i)), b, 0600); err != nil {
			t.Fatal(err)
		}
	}
	x.ok("vault.refresh", nil)
	if x.e.space.skipped < 6 || len(x.e.space.items) != 12 {
		t.Fatal("invalid notes entered the index")
	}
	if b, _ := os.ReadFile(outside); string(b) != "demo" {
		t.Fatal("changed file outside vault")
	}
}
func TestFavoriteDocumentsAndURLs(t *testing.T) {
	x := testApp(t, "personal")
	raw := obj{"action": "create", "kind": "favorite", "requestId": uuid(), "title": "说明", "format": "文档", "source": filepath.Join(x.host.root, "说明.txt")}
	x.blocked("save", raw, "FILE")
	path := str(x.ok("pick", nil), "path")
	if path != raw["source"] {
		t.Fatal("picker")
	}
	item := child(x.ok("save", raw), "item")
	x.restart()
	x.ok("open", ref(item))
	x.ok("space.choose", obj{"name": "example"})
	x.blocked("pick", nil, "DENIED")
	for _, v := range []string{"file:///x", "javascript:alert(1)", "https://user:pass@example.org", "https://example.org:70000", "https://example.org/\nextra", "http://example.org\\x"} {
		if _, err := webAddress(v); err == nil {
			t.Fatalf("unsafe URL %s", v)
		}
	}
	if s, err := webAddress("https://Example.ORG:443"); err != nil || s != "https://example.org/" {
		t.Fatal("canonical URL")
	}
}
func TestScheduleRules(t *testing.T) {
	c := testClock()
	for _, test := range []struct {
		input, day string
		minutes    int
		code       string
	}{
		{"23:30-01:00 跨天", "2026-12-25", 90, ""}, {"09：00 至 10：00 拍摄", "2026-12-25", 60, ""},
		{"23:50 收尾", "2026-12-25", 30, ""}, {"10:00-10:00 同时", "2026-12-25", 0, "RANGE"},
		{"10:00-次日10:00 全天", "2026-12-25", 1440, ""}, {"02:15 不存在", "2027-03-14", 0, "GAP"},
		{"01:30 重复", "2027-11-07", 0, "AMBIGUOUS"}, {"25:05 无效", "2026-12-25", 0, "TIME"},
		{"00:00-03:00 夏令", "2027-03-14", 120, ""}, {"00:00-03:00 冬令", "2027-11-07", 240, ""},
	} {
		_, v, err := c.quick(obj{"quick": test.input, "day": test.day})
		if test.code != "" {
			var p *problem
			if !errors.As(err, &p) || p.Code != test.code {
				t.Errorf("%s: %v", test.input, err)
			}
		} else if err != nil || v.Minutes != test.minutes {
			t.Errorf("%s: %d %v", test.input, v.Minutes, err)
		}
	}
	if tmr, err := shift("2028-02-28", 1); err != nil || tmr != "2028-02-29" {
		t.Fatal("leap year")
	}
	_, v, _ := c.quick(obj{"quick": "23:30-00:00 午夜", "day": "2026-12-25"})
	if v.Last != v.First {
		t.Fatal("midnight included twice")
	}
}
func TestGeometryAndReminders(t *testing.T) {
	for _, desk := range []rect{{0, 0, 1920, 1040}, {-1366, -100, 0, 630}, {1440, 0, 2240, 1000}, {0, 0, 3840, 2080}} {
		for _, dpi := range []int32{96, 120, 144, 192, 288} {
			p := desk.place(point{desk.Right - 1, desk.Bottom - 1}, dpi)
			if p.origin.X < desk.Left || p.origin.Y < desk.Top || p.origin.X+p.width > desk.Right || p.origin.Y+p.height > desk.Bottom {
				t.Fatal("off-screen panel")
			}
		}
	}
	x := testApp(t, "example")
	for _, k := range []string{"morning", "recap"} {
		x.ok("prefs.set", obj{"key": k, "value": true})
	}
	if !x.e.reminder(true) || x.e.reminder(true) || x.e.reminder(false) {
		t.Fatal("early or duplicate reminder")
	}
	x.restart()
	x.e.now = func() time.Time { return testClock().now().Add(time.Hour) }
	if x.e.reminder(true) || !x.e.reminder(false) || x.e.reminder(false) {
		t.Fatal("reminder persistence")
	}
}

func TestCrossVolumeTransfer(t *testing.T) {
	root := t.TempDir()
	from, to := filepath.Join(root, "待办.md"), filepath.Join(root, "回收.md")
	body := []byte("待办\r\n本机内容")
	hash := digest(body)
	ok := func() error { return nil }
	if err := os.WriteFile(from, body, 0600); err != nil {
		t.Fatal(err)
	}
	if err := copyToVolume(from, to, hash, ok); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(from); !os.IsNotExist(err) {
		t.Fatal("retained original after a verified copy")
	}
	if err := copyToVolume(to, from, hash, ok); err != nil {
		t.Fatal(err)
	}
	if b, _ := os.ReadFile(from); digest(b) != hash {
		t.Fatal("restore changed data")
	}
	if err := os.WriteFile(to, []byte("occupied"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := copyToVolume(from, to, hash, ok); err == nil {
		t.Fatal("overwrote an existing destination")
	}
	if b, _ := os.ReadFile(to); string(b) != "occupied" {
		t.Fatal("destination lost")
	}
	if err := os.Remove(to); err != nil {
		t.Fatal(err)
	}
	n := 0
	err := copyToVolume(from, to, hash, func() error {
		n++
		if n == 2 {
			return os.WriteFile(from, []byte("external edit"), 0600)
		}
		return nil
	})
	if err == nil {
		t.Fatal("ignored a conflicting save")
	}
	if b, _ := os.ReadFile(from); string(b) != "external edit" {
		t.Fatal("deleted the newer version")
	}
	if b, _ := os.ReadFile(to); digest(b) != hash {
		t.Fatal("lost verified copy")
	}
}

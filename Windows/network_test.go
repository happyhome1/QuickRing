package main

import (
	"bytes"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

// Replace only the OS mapping lookup. All scans, draft persistence, writes,
// conflict checks and cross-volume transfers still use real temporary files.
type testMapping struct {
	target  string
	offline bool
	calls   atomic.Int32
}

func mockShare(t *testing.T, x *fixture) *testMapping {
	t.Helper()
	picked, _ := x.host.pick(true)
	m := &testMapping{target: filepath.Join(x.host.root, "测试共享", "QuickRing")}
	if err := os.MkdirAll(filepath.Dir(m.target), 0700); err != nil {
		t.Fatal(err)
	}
	old := resolveShare
	t.Cleanup(func() { resolveShare = old })
	resolveShare = func(path string) (string, error) {
		if path != picked {
			return old(path)
		}
		m.calls.Add(1)
		if m.offline {
			return "", shareUnavailable
		}
		return m.target, nil
	}
	return m
}
func TestShareRoundTripAndIdle(t *testing.T) {
	x := testApp(t, "personal")
	m := mockShare(t, x)
	x.ok("vault.pick", nil)
	if x.e.space.root.path() != m.target || !yes(child(x.e.meta(), "vault"), "network") {
		t.Fatal("not bound to share")
	}
	created := x.save("task", obj{"quick": "23:30-01:00 检查跨日"})
	edited := child(x.ok("save", edit(created, "urgent", true)), "item")
	x.ok("trash", ref(edited))
	x.ok("restore", ref(edited))
	x.ok("draft.set", obj{"key": "quick", "value": `{"text":"本地草稿"}`})
	m.calls.Store(0)
	for range 15 {
		x.ok("status", nil)
		x.ok("list", obj{"scope": "skills", "query": "写"})
		x.ok("list", obj{"scope": "captures"})
		x.ok("vault.refresh", nil)
	}
	if m.calls.Load() != 0 {
		t.Fatal("idle or typing accessed the share")
	}
	m.offline = true
	x.restart()
	if m.calls.Load() != 0 || !yes(child(x.e.meta(), "vault"), "initial") {
		t.Fatal("startup touched a share")
	}
	if !strings.Contains(str(child(x.ok("boot", nil), "drafts"), "quick"), "本地草稿") {
		t.Fatal("missing local draft")
	}
	x.blocked("vault.refresh", nil, "NAS")
	if !yes(child(x.e.meta(), "vault"), "paused") {
		t.Fatal("not paused")
	}
	x.ok("space.choose", obj{"name": "personal"})
	m.calls.Store(0)
	x.restart()
	if m.calls.Load() != 0 {
		t.Fatal("inactive share requested")
	}
	x.blocked("space.choose", obj{"name": "vault"}, "NAS")
	if x.e.spaceName() != "personal" {
		t.Fatal("lost working personal space")
	}
	m.offline = false
	x.ok("space.choose", obj{"name": "vault"})
	if !yes(x.ok("detail", obj{"id": created["id"]}), "urgent") {
		t.Fatal("recovery")
	}
	if len(x.remote.log) != 0 {
		t.Fatal("automatic calendar request")
	}
}
func TestShareRefusesRebindAndStaleWrites(t *testing.T) {
	x := testApp(t, "")
	m := mockShare(t, x)
	x.ok("vault.pick", nil)
	item := x.save("task", obj{"quick": "外部甲"})
	w := x.e.space
	x.ok("rescan", nil)
	r := w.items[str(item, "id")]
	path, err := w.verified(r)
	if err != nil {
		t.Fatal(err)
	}
	if err = w.refresh(x.e.clock, false, true); err != nil || w.items[r.ID] != r {
		t.Fatal("unchanged note was decoded again", err)
	}
	m.offline = true
	x.blocked("save", edit(item, "urgent", true), "NAS")
	if w.items[r.ID] != r {
		t.Fatal("discarded last snapshot")
	}
	m.offline = false
	original := m.target
	m.target = filepath.Join(t.TempDir(), "QuickRing")
	x.blocked("rescan", nil, "NAS_CHANGED")
	if _, err := os.Stat(m.target); !os.IsNotExist(err) {
		t.Fatal("wrote to rebound drive")
	}
	m.target = original
	x.ok("rescan", nil)
	stat, err := os.Stat(path)
	if err != nil {
		t.Fatal(err)
	}
	raw, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	other := bytes.ReplaceAll(raw, []byte("外部甲"), []byte("外部乙"))
	if bytes.Equal(raw, other) {
		t.Fatal("fixture")
	}
	if err = os.WriteFile(path, other, 0600); err != nil {
		t.Fatal(err)
	}
	if err = os.Chtimes(path, stat.ModTime(), stat.ModTime()); err != nil {
		t.Fatal(err)
	}
	x.blocked("save", edit(item, "urgent", true), "CONFLICT")
	x.blocked("calendar.export", ref(item), "CONFLICT")
	if b, _ := os.ReadFile(path); !bytes.Equal(other, b) || len(x.host.exported) > 0 {
		t.Fatal("stale action on same-size file")
	}
	x.ok("rescan", nil)
	if w.items[r.ID].Title != "外部乙" {
		t.Fatal("manual refresh used cache")
	}
	dir := filepath.Join(original, folders["task"])
	if err = os.Rename(dir, dir+"-old"); err != nil {
		t.Fatal(err)
	}
	if err = os.Mkdir(dir, 0700); err != nil {
		t.Fatal(err)
	}
	x.blocked("rescan", nil, "NAS_CHANGED")
	if w.items[r.ID].Title != "外部乙" {
		t.Fatal("partial result replaced snapshot")
	}
}
func TestVaultParentConsent(t *testing.T) {
	root := t.TempDir()
	parent := filepath.Join(root, "我的笔记")
	if err := os.Mkdir(parent, 0700); err != nil {
		t.Fatal(err)
	}
	note := filepath.Join(parent, "未授权.md")
	if err := os.WriteFile(note, []byte("不移动"), 0600); err != nil {
		t.Fatal(err)
	}
	s, err := previewVault(parent)
	if err != nil || s.Identity != "" {
		t.Fatal(err)
	}
	if _, err = os.Stat(s.path()); !os.IsNotExist(err) {
		t.Fatal("created before approval")
	}
	full, err := s.prepare()
	if err != nil || full.check() != nil || full.Root != filepath.Join(parent, "QuickRing") {
		t.Fatal("parent selection", err)
	}
	if b, _ := os.ReadFile(note); string(b) != "不移动" {
		t.Fatal("touched sibling")
	}
	if _, err = s.prepare(); err == nil {
		t.Fatal("folder appeared during confirmation")
	}
	if _, err = previewVault("."); err == nil {
		t.Fatal("relative path accepted")
	}
}
func TestShareChangeDuringConfirmation(t *testing.T) {
	x := testApp(t, "personal")
	m := mockShare(t, x)
	original := m.target
	next := filepath.Join(t.TempDir(), "QuickRing")
	x.host.beforeConfirm = func() { m.target = next }
	x.blocked("vault.pick", nil, "NAS_CHANGED")
	for _, path := range []string{original, next} {
		if _, err := os.Lstat(path); !os.IsNotExist(err) {
			t.Fatal("unexpected write")
		}
	}
	if x.e.spaceName() != "personal" || x.e.config.Vault != nil {
		t.Fatal("changed current workspace")
	}
}

func TestOfflineCachePausesWrites(t *testing.T) {
	x := testApp(t, "personal")
	m := mockShare(t, x)
	x.ok("vault.pick", nil)
	original := x.save("task", obj{"quick": "保持原稿"})
	w := x.e.space
	path, err := w.verified(w.items[str(original, "id")])
	if err != nil {
		t.Fatal(err)
	}
	online := resolveShare
	resolveShare = func(string) (string, error) { return "", shareOffline }
	x.blocked("save", edit(original, "urgent", true), "NAS_OFFLINE")
	resolveShare = online
	if !w.disconnected || w.root.Network != m.target {
		t.Fatal("offline cache did not pause the existing grant")
	}
	x.blocked("save", edit(original, "urgent", true), "NAS")
	x.ok("rescan", nil)
	if b, err := readFile(path, maxNote); err != nil || digest(b) != str(original, "version") || w.disconnected {
		t.Fatal("reconnect replayed a change or failed to refresh")
	}
	if len(x.remote.log) != 0 {
		t.Fatal("calendar request without consent")
	}
}
func TestSlowShareReadBounded(t *testing.T) {
	done := make(chan error, 1)
	gate := make(chan struct{})
	_, err := readWithLimit(20*time.Millisecond, func(p progress) (int, error) {
		<-gate
		done <- p()
		return 1, nil
	})
	_, second := readWithLimit(time.Second, func(progress) (int, error) { return 2, nil })
	close(gate)
	if !errors.Is(err, shareSlow) || !errors.Is(second, shareSlow) || !errors.Is(<-done, shareSlow) {
		t.Fatal("unbounded reader", err, second)
	}
	deadline := time.Now().Add(time.Second)
	for len(networkSlot) > 0 && time.Now().Before(deadline) {
		time.Sleep(time.Millisecond)
	}
	v, err := readWithLimit(time.Second, func(progress) (int, error) { return 3, nil })
	if err != nil || v != 3 {
		t.Fatal("reader did not recover", err)
	}
}

func TestShareSingleDocument(t *testing.T) {
	x := testApp(t, "personal")
	original, _ := x.host.pick(false)
	mapped := filepath.Join(t.TempDir(), "说明.txt")
	if err := os.WriteFile(mapped, []byte("reference"), 0600); err != nil {
		t.Fatal(err)
	}
	old := resolveShare
	defer func() { resolveShare = old }()
	calls := 0
	resolveShare = func(name string) (string, error) {
		if name == original {
			calls++
			return mapped, nil
		}
		return old(name)
	}
	q := obj{"action": "create", "kind": "favorite", "requestId": uuid(), "title": "说明", "format": "文档", "source": original}
	x.blocked("save", q, "FILE")
	if calls != 0 {
		t.Fatal("probed an unapproved path")
	}
	x.ok("pick", nil)
	item := child(x.ok("save", q), "item")
	x.restart()
	x.ok("open", ref(item))
	mapped = filepath.Join(t.TempDir(), "说明.txt")
	x.blocked("open", ref(item), "FILE")
	if _, err := documentLocation(mapped+".exe", "", true); err == nil {
		t.Fatal("executable")
	}
}

func TestShareProbeRequiresConsent(t *testing.T) {
	x := testApp(t, "personal")
	x.blocked("vault.probe", nil, "DENIED")
	m := mockShare(t, x)
	x.ok("vault.pick", nil)
	if !yes(x.ok("vault.probe", nil), "cancelled") {
		t.Fatal("no consent")
	}
	a := x.save("task", obj{"quick": "不动原文"})
	x.host.approve = true
	x.ok("vault.probe", nil)
	files, err := os.ReadDir(filepath.Join(m.target, folders["task"]))
	if err != nil || len(files) != 1 {
		t.Fatal("left files", files, err)
	}
	if _, err = x.e.space.verified(x.e.space.items[str(a, "id")]); err != nil || len(x.remote.log) != 0 {
		t.Fatal("changed data", err)
	}
}

func TestReservedWindowsStems(t *testing.T) {
	for _, name := range []string{"AUX.txt", "aux.md", "lpt1.md", "Nul .md", "prn", "COM².log.md", "cOnIN$.md", "CONOUT$.md", "clock$.md"} {
		if !reservedStem(name) || safeName(name) {
			t.Errorf("device name %q", name)
		}
	}
	for _, name := range []string{"auxiliary.md", "com10.md", "component.md", "剪辑.md", "lpt.md", "aux - 1234.md"} {
		if reservedStem(name) || !safeName(name) {
			t.Errorf("safe %q", name)
		}
	}
}

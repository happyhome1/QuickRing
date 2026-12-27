package main

import (
	"errors"
	"fmt"
	"io/fs"
	"maps"
	"net/url"
	"path/filepath"
	"slices"
	"strings"
	"time"
)

// Implemented by the STA window thread. Only the native host can pick files,
// change a system shortcut or consent to a calendar operation.
type desktop interface {
	confirm(title, detail string) bool
	pick(folder bool) (string, error)
	export(data []byte) (bool, error)
	open(path string) error
	copyText(s string) (obj, error)
	hotkey(name string) error
}
type settings struct {
	Active string
	Vault  *grant
	Prefs  obj
	Target *destination
}
type spaceState struct {
	Drafts         map[string]string
	History        []string
	Seeded         bool
	Morning, Recap string
	Documents      map[string]string
	Shares         map[string]string `json:"Shares,omitempty"`
}
type engine struct {
	base string
	clock
	host          desktop
	config        settings
	state         spaceState
	space         *workspace
	selectedFile  string
	selectedShare string
	needsAccess   bool
	calendar      *lark
	choices       []destination
}

func defaults() obj {
	return obj{"skin": "mist", "motion": "orbit", "home": "tasks", "showOrb": true, "orbSize": "standard", "keepOpen": false, "hotkey": "ctrlOptionQ", "recap": false, "recapTime": "18:00", "morning": false}
}
func readState(path string, dest any) error {
	b, err := readFile(path, 12<<20)
	if errors.Is(err, fs.ErrNotExist) {
		return nil
	}
	if err != nil || decodeStrict(b, dest) != nil {
		return fail("STATE", "本机设置无法安全读取。请备份资料后检查文件。")
	}
	return nil
}
func startEngine(base string, c clock, host desktop, calendar *lark) (*engine, error) {
	if _, err := directory(base, true); err != nil {
		return nil, err
	}
	e := &engine{base: base, clock: c, config: settings{Prefs: defaults()}, host: host, calendar: calendar}
	if err := readState(filepath.Join(base, "settings.json"), &e.config); err != nil {
		return nil, err
	}
	if e.config.Prefs == nil {
		return nil, invalid
	}
	for k, v := range e.config.Prefs {
		if !validSetting(k, v) {
			return nil, invalid
		}
	}
	if g := e.config.Vault; g != nil && g.Network == "" && g.check() != nil {
		e.needsAccess = true
	}
	if e.config.Active != "" {
		if e.config.Active == "vault" && (e.config.Vault == nil || e.needsAccess) {
			e.needsAccess = true
			return e, nil
		}
		if err := e.choose(e.config, false); err != nil {
			return nil, err
		}
	}
	return e, nil
}
func (e *engine) setConfig(s settings) error {
	if err := writeFile(filepath.Join(e.base, "settings.json"), []byte(jsonText(s)), true); err != nil {
		return err
	}
	e.config = s
	return nil
}
func (e *engine) setState(s spaceState) error {
	if err := writeFile(filepath.Join(e.space.base, "local.json"), []byte(jsonText(s)), true); err != nil {
		return err
	}
	e.state = s
	return nil
}
func (e *engine) spaceName() string {
	if e.space == nil {
		return ""
	}
	return e.space.name
}
func (e *engine) choose(s settings, persist bool) error {
	w := &workspace{name: s.Active, key: s.Active}
	if s.Active == "vault" {
		if s.Vault == nil || s.Vault.Identity == "" || filepath.Base(s.Vault.Root) != "QuickRing" {
			return lost
		}
		w.root = *s.Vault
		w.key = "vault-" + w.root.key()
	} else if !has("personal example", s.Active) {
		return denied
	}
	w.base = filepath.Join(e.base, w.key)
	w.trash = filepath.Join(w.base, "RecentlyRemoved")
	w.versions = filepath.Join(w.base, "Versions")
	for _, path := range []string{w.base, w.trash, w.versions} {
		if _, err := directory(path, true); err != nil {
			return err
		}
	}
	for k, f := range folders {
		if k != "skill" {
			if _, err := directory(filepath.Join(w.trash, f), true); err != nil {
				return err
			}
		}
	}
	if w.name != "vault" {
		g, err := inspectRoot(filepath.Join(w.base, "QuickRing"), true)
		if err != nil {
			return err
		}
		w.root = g
	}
	if !persist && w.root.Network != "" {
		// Make settings and local drafts available at startup, even when the
		// office drive is asleep. The first visible panel requests a refresh.
		w.pendingLoad = true
		w.items = map[string]*entry{}
	} else if err := w.rescan(e.clock, false); err != nil {
		return err
	}
	local := spaceState{Drafts: map[string]string{}, Documents: map[string]string{}}
	if err := readState(filepath.Join(w.base, "local.json"), &local); err != nil {
		return err
	}
	if local.Drafts == nil || local.Documents == nil {
		return invalid
	}
	next := *e
	next.space = w
	next.state = local
	next.selectedFile, next.selectedShare = "", ""
	next.config = s
	if w.name == "example" && !local.Seeded {
		if err := next.seed(); err != nil {
			return err
		}
		local.Seeded = true
		if err := next.setState(local); err != nil {
			return err
		}
	}
	if persist {
		if err := next.setConfig(s); err != nil {
			return err
		}
	}
	*e = next
	return nil
}
func (e *engine) counts(today string) (int, int) {
	w := e.space
	if w == nil {
		return 0, 0
	}
	if w.badgeDay != today {
		w.pending, w.urgent = 0, 0
		for _, r := range w.items {
			if r.Kind == "task" && !r.Done && r.Time.First <= today {
				w.pending++
				if r.Urgent {
					w.urgent++
				}
			}
		}
		w.badgeDay = today
	}
	return w.pending, w.urgent
}
func (e *engine) meta() obj {
	today := e.today()
	pending, urgent := e.counts(today)
	skipped := 0
	if w := e.space; w != nil {
		skipped = w.skipped
	}
	label := ""
	network, paused, initial := false, false, false
	if e.space != nil {
		paused, initial = e.space.disconnected, e.space.pendingLoad
	}
	if g := e.config.Vault; g != nil {
		network = g.Network != ""
		label = filepath.Base(filepath.Dir(g.Root))
		if label == "\\" || label == "." {
			label = filepath.VolumeName(g.Root)
		}
		if strings.HasPrefix(label, "\\\\") {
			label = "NAS"
		}
	}
	return obj{"space": e.spaceName(), "prefs": e.config.Prefs, "platform": "windows", "badge": obj{"pending": pending, "urgent": urgent}, "today": today, "zone": e.loc.String(), "skipped": skipped, "indexDirty": false, "vault": obj{"label": label, "connected": e.config.Vault != nil && !e.needsAccess, "needsAccess": e.needsAccess, "network": network, "paused": paused, "initial": initial}}
}
func validSetting(k string, v any) bool {
	options := map[string]string{"orbSize": "small standard large", "skin": "mist night", "motion": "orbit fixed off", "home": "tasks capture favorites skills", "hotkey": "ctrlOptionQ ctrlShiftSpace optionShiftSpace ctrlOptionSpace none"}
	if has("showOrb keepOpen recap morning", k) {
		_, ok := v.(bool)
		return ok
	}
	value, ok := v.(string)
	if !ok {
		return false
	}
	return k == "recapTime" && validClock(value) || has(options[k], value)
}
func (e *engine) pref(q obj) error {
	key, value := str(q, "key"), q["value"]
	if !validSetting(key, value) {
		return denied
	}
	s := e.config
	s.Prefs = maps.Clone(s.Prefs)
	s.Prefs[key] = value
	if key == "hotkey" {
		if err := e.host.hotkey(value.(string)); err != nil {
			return err
		}
	}
	old := str(e.config.Prefs, key)
	err := e.setConfig(s)
	if err != nil && key == "hotkey" {
		_ = e.host.hotkey(old)
	}
	return err
}
func (e *engine) connect(unlink bool) (obj, error) {
	s := e.config
	if unlink {
		if !e.host.confirm("断开 Obsidian？", "停止访问原目录，保留文件、原稿和已发送的日程。") {
			return obj{"cancelled": true}, nil
		}
		s.Vault = nil
		if e.spaceName() == "vault" || e.space == nil {
			s.Active = "personal"
		}
	} else {
		path, err := e.host.pick(true)
		if err != nil {
			return nil, err
		}
		if path == "" {
			return obj{"cancelled": true}, nil
		}
		g, err := readWithLimit(networkWait, func(_ progress) (selection, error) { return previewVault(path) })
		if err != nil {
			return nil, err
		}
		missing := []string{}
		for key, folder := range folders {
			if g.Children[key] == "" {
				missing = append(missing, folder)
			}
		}
		slices.Sort(missing)
		message := g.Root
		if g.Network != "" {
			message += "\nNAS · " + g.Network + "\n只在此目录读写。草稿、历史原稿和最近移除保留在本机。"
		} else if g.Identity != "" {
			found, _, skip, err := scan(g.path(), e.clock, false, false)
			if err != nil {
				return nil, err
			}
			message += fmt.Sprintf("\n\n可读取 %d 条，跳过 %d 项。", len(found), skip)
		}
		if g.Identity == "" {
			message += "\n将创建 QuickRing 文件夹。"
		}
		if len(missing) > 0 {
			message += "\n将创建 " + strings.Join(missing, "、") + "。"
		}
		if !e.host.confirm("连接此 Obsidian 目录？", message+"\n保存会直接写入 Markdown，已有同步工具可能传输文件。试用版与正式版独立保存草稿和日历回执，不会自动发送日程。") {
			return obj{"cancelled": true}, nil
		}
		full, err := g.prepare()
		if err != nil {
			return nil, err
		}
		s.Vault = &full
		s.Active = "vault"
	}
	if err := e.choose(s, true); err != nil {
		return nil, err
	}
	e.needsAccess = false
	return obj{"drafts": e.state.Drafts}, nil
}
func (w *workspace) item(q obj, check bool) (*entry, error) {
	r := w.items[str(q, "id")]
	if r == nil {
		return nil, fail("MISSING", "记录已移除或编号重复，请重新载入。")
	}
	if check && r.Version != str(q, "version") {
		return nil, conflict
	}
	return r, nil
}
func (e *engine) execute(q obj) (obj, error) {
	result, err := e.dispatch(q)
	if err != nil && e.space != nil && e.space.root.Network != "" {
		var p *problem
		if !errors.As(err, &p) && has("save trash restore", str(q, "op")) {
			err = shareWrite
		}
		if errors.As(err, &p) && strings.HasPrefix(p.Code, "NAS") && !has("vault.pick space.choose pick open", str(q, "op")) {
			e.space.disconnected = true
		}
	}
	return result, err
}
func (e *engine) dispatch(q obj) (obj, error) {
	op := str(q, "op")
	w := e.space
	if str(q, "space") != e.spaceName() && !has("boot ready status", op) {
		return nil, fail("SPACE", "资料空间已切换，请重新打开面板。")
	}
	switch op {
	case "boot":
		drafts := e.state.Drafts
		if drafts == nil {
			drafts = map[string]string{}
		}
		return obj{"drafts": drafts}, nil
	case "status", "ready", "close", "quit":
		return obj{}, nil
	case "space.choose":
		s := e.config
		s.Active = str(q, "name")
		if err := e.choose(s, true); err != nil {
			return nil, err
		}
		return obj{"drafts": e.state.Drafts}, nil
	case "prefs.set":
		return obj{}, e.pref(q)
	case "vault.probe":
		return e.checkShare()
	case "vault.pick", "vault.unlink":
		return e.connect(op == "vault.unlink")
	case "calendar.info", "calendar.connect", "calendar.select", "calendar.disconnect", "calendar.perform", "calendar.export":
		return e.calendarRequest(q)
	}
	if w == nil {
		return nil, denied
	}
	if w.name == "vault" && has("save trash restore vault.refresh", op) {
		if w.root.Network != "" {
			if w.disconnected {
				return nil, shareUnavailable
			}
			if op == "vault.refresh" && !w.pendingLoad && time.Since(w.refreshed) < 30*time.Second {
				return obj{}, nil
			}
		}
		if err := w.refresh(e.clock, false, true); err != nil {
			return nil, err
		}
	}
	switch op {
	case "vault.refresh":
		return obj{}, nil
	case "rescan":
		if err := w.rescan(e.clock, false); err != nil {
			return nil, err
		}
		return obj{"skipped": w.skipped, "total": len(w.items)}, nil
	case "draft.set":
		s := e.state
		s.Drafts = maps.Clone(s.Drafts)
		k, v := str(q, "key"), str(q, "value")
		if !has("quick task taskEdit capture favorite favoriteEdit captureEdit", k) || len(v) > 512000 {
			return nil, fail("DRAFT", "请检查草稿内容或长度。")
		}
		if v == "" {
			delete(s.Drafts, k)
		} else {
			var fields obj
			if decodeStrict([]byte(v), &fields) != nil || fields == nil {
				return nil, invalid
			}
			s.Drafts[k] = v
		}
		return obj{}, e.setState(s)
	case "task.default", "task.preview", "day.shift":
		return e.tools(q)
	case "save":
		return e.save(q)
	case "trash", "restore":
		return e.changeTrash(q, op == "restore")
	case "tasks":
		return e.tasks(q)
	case "list":
		return e.collection(q)
	case "detail":
		return e.detail(q)
	case "history.clear":
		s := e.state
		s.History = slices.Clone(s.History)
		id := str(q, "id")
		s.History = slices.DeleteFunc(s.History, func(k string) bool { return id == "" || id == k })
		return obj{}, e.setState(s)
	case "pick":
		if w.name == "example" {
			return nil, denied
		}
		path, err := e.host.pick(false)
		if err != nil || path == "" {
			return obj{}, err
		}
		share, err := documentLocation(path, "", true)
		if err != nil {
			return nil, err
		}
		e.selectedFile, e.selectedShare = path, share
		return obj{"path": path}, nil
	case "folder":
		if yes(q, "versions") {
			if _, err := directory(w.versions, false); err != nil {
				return nil, err
			}
			return obj{}, e.host.open(w.versions)
		}
		if err := w.check(); err != nil {
			return nil, err
		}
		path := w.root.path()
		if yes(q, "skills") {
			path = filepath.Join(path, folders["skill"])
		}
		if _, err := directory(path, false); err != nil {
			return nil, err
		}
		return obj{}, e.host.open(path)
	case "copy", "open", "vault.note":
		r, err := w.item(q, true)
		if err != nil {
			return nil, err
		}
		var path string
		if !r.Builtin {
			path, err = w.verified(r)
			if err != nil {
				return nil, err
			}
		}
		if op == "copy" {
			if r.Kind == "task" {
				return nil, denied
			}
			content := r.Body
			if r.Kind == "favorite" && !yes(q, "body") {
				content = r.Source
			}
			return e.host.copyText(content)
		}
		if op == "vault.note" {
			if w.name != "vault" || r.Builtin {
				return nil, denied
			}
			if w.root.Network != "" {
				path = filepath.Join(w.root.Root, folders[r.Kind], r.File)
			}
			return obj{}, e.host.open("obsidian://open?path=" + strings.ReplaceAll(url.QueryEscape(filepath.ToSlash(path)), "+", "%20"))
		}
		if w.name == "example" || r.Kind != "favorite" {
			return nil, denied
		}
		if r.Format == "网页" {
			address, err := webAddress(r.Source)
			if err != nil {
				return nil, err
			}
			return obj{}, e.host.open(address)
		}
		if e.state.Documents[r.ID] != r.Source {
			return nil, fail("FILE", "请在此电脑上重新选择文档。")
		}
		share, err := documentLocation(r.Source, e.state.Shares[r.ID], false)
		if err != nil {
			return nil, err
		}
		if share != "" {
			return obj{}, e.host.open(share)
		}
		return obj{}, e.host.open(r.Source)
	default:
		return nil, denied
	}
}
func (e *engine) reminder(morning bool) bool {
	if e.space == nil {
		return false
	}
	s := e.state
	today := e.today()
	if morning {
		if !yes(e.config.Prefs, "morning") || s.Morning == today {
			return false
		}
		s.Morning = today
	} else {
		if !yes(e.config.Prefs, "recap") || s.Recap == today || e.now().In(e.loc).Format("15:04") < str(e.config.Prefs, "recapTime") {
			return false
		}
		s.Recap = today
	}
	if e.setState(s) != nil {
		return false
	}
	return number(e.meta()["badge"].(obj), "pending", 0) > 0
}
func (e *engine) updateZone(name string) {
	if name == e.loc.String() {
		return
	}
	z, err := zoneName(name)
	if err != nil {
		return
	}
	e.loc = z
	if e.space != nil {
		e.space.badgeDay = ""
		for _, r := range e.space.items {
			if r.Kind == "task" {
				if v, err := e.resolve(r.Time.Plan, 0); err == nil {
					r.Time = v
				}
			}
		}
	}
}
func (e *engine) stamp() string {
	t := e.now().UTC()
	if previous, err := time.Parse(time.RFC3339Nano, e.space.last); err == nil && !previous.Before(t.Truncate(time.Millisecond)) && previous.Sub(t) < time.Second {
		t = previous.Add(time.Millisecond)
	}
	e.space.last = t.Format("2006-01-02T15:04:05.000Z")
	return e.space.last
}

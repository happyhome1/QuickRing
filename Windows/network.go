package main

import (
	"errors"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
	"time"
)

var (
	shareUnavailable = fail("NAS", "无法访问 NAS。请先在资源管理器打开原映射盘，检查网络和权限后重连。")
	shareOffline     = fail("NAS_OFFLINE", "Windows 正在使用脱机缓存，无法确认 NAS 上的内容。请恢复联机后重新连接。")
	shareChanged     = fail("NAS_CHANGED", "盘符指向或目录身份已变，已暂停写入。请核对映射后重新选择目录。")
	shareUnsupported = fail("NAS_TYPE", "请选本机文件夹或已在 Windows 登录的 SMB 共享。需要稳定的文件编号，不能使用链接或脱机占位文件。")
	shareSlow        = fail("NAS_SLOW", "NAS 暂未响应。草稿仍在本机，请稍后重连或先切换空间。")
	shareWrite       = fail("NAS_WRITE", "无法确认 NAS 的写入结果。请检查权限并重新载入核对，暂勿重复提交。")
)

// Windows builds differ in whether names such as AUX.txt resolve to a
// device. Treat the stem as reserved even on systems that allow such names.
func reservedStem(name string) bool {
	stem, _, _ := strings.Cut(name, ".")
	stem = strings.ToUpper(strings.TrimRight(stem, " "))
	switch stem {
	case "CON", "PRN", "AUX", "NUL", "CONIN$", "CONOUT$", "CLOCK$":
		return true
	}
	if strings.HasPrefix(stem, "COM") || strings.HasPrefix(stem, "LPT") {
		n := stem[3:]
		return n != "" && strings.Contains("0123456789¹²³", n) && len([]rune(n)) == 1
	}
	return false
}

// This resolver is used only for the folder granted by the native Obsidian
// picker and explicitly chosen documents. Exports and the CLI stay local.
var resolveShare = networkPath

func (g grant) path() string {
	if g.Network != "" {
		return g.Network
	}
	return g.Root
}
func (g grant) key() string {
	if g.Network != "" {
		return fingerprint(g.Network, g.Identity)
	}
	return fingerprint(g.Identity)
}
func (g grant) match() error {
	current, err := resolveShare(g.Root)
	if err != nil {
		return err
	}
	if current != g.Network {
		if g.Network != "" || current != "" {
			return shareChanged
		}
		return lost
	}
	return nil
}
func (g grant) problem(err error) error {
	if err == nil || g.Network == "" {
		return err
	}
	if errors.Is(err, lost) || errors.Is(err, fs.ErrNotExist) {
		return shareChanged
	}
	var p *problem
	if errors.As(err, &p) {
		return err
	}
	return shareUnavailable
}

// An SMB provider can stall inside a synchronous system call. Only read-only
// work may time out. No write, credential request or dialog is ever detached.
// Keep at most one outstanding read and stop it between files after timeout.
var networkSlot = make(chan struct{}, 1)

const networkWait = 8 * time.Second

type progress func() error

func readWithLimit[T any](wait time.Duration, fn func(progress) (T, error)) (T, error) {
	var empty T
	select {
	case networkSlot <- struct{}{}:
	default:
		return empty, shareSlow
	}
	type result struct {
		value T
		err   error
	}
	done := make(chan result, 1)
	stop := make(chan struct{})
	defer close(stop)
	pulse := make(chan struct{}, 1)
	go func() {
		v, err := fn(func() error {
			select {
			case <-stop:
				return shareSlow
			default:
			}
			select {
			case pulse <- struct{}{}:
			default:
			}
			return nil
		})
		<-networkSlot
		done <- result{v, err}
	}()
	timer := time.NewTimer(wait)
	defer timer.Stop()
	for {
		select {
		case <-timer.C:
			return empty, shareSlow
		case <-pulse:
			timer.Reset(wait)
		case r := <-done:
			return r.value, r.err
		}
	}
}

type selection struct {
	grant
	parent string
}

// The dialog can return either the vault or its QuickRing child. No other
// folders or notes in the parent are enumerated or created during preview.
func previewVault(chosen string) (selection, error) {
	if !filepath.IsAbs(chosen) || filepath.Clean(chosen) != chosen || strings.ContainsRune(chosen, 0) {
		return selection{}, shareUnsupported
	}
	root := chosen
	if !strings.EqualFold(filepath.Base(root), "QuickRing") {
		root = filepath.Join(root, "QuickRing")
	} else {
		root = filepath.Join(filepath.Dir(root), "QuickRing")
	}
	network, err := resolveShare(root)
	if err != nil {
		return selection{}, err
	}
	g := grant{Root: root, Network: network, Children: map[string]string{}}
	parent, err := directory(filepath.Dir(g.path()), false)
	if err != nil {
		return selection{}, g.problem(err)
	}
	if _, err := os.Lstat(g.path()); errors.Is(err, fs.ErrNotExist) {
		return selection{g, parent}, nil
	} else if err != nil {
		return selection{}, g.problem(err)
	}
	g, err = g.inspect(false)
	return selection{g, parent}, g.problem(err)
}

func (s selection) prepare() (grant, error) {
	if err := s.match(); err != nil {
		return grant{}, err
	}
	parent, err := directory(filepath.Dir(s.path()), false)
	if err != nil {
		return grant{}, s.problem(err)
	}
	if parent != s.parent {
		return grant{}, s.problem(lost)
	}
	if s.Identity == "" {
		// Only the one explicitly approved leaf, never MkdirAll on a share.
		if err := os.Mkdir(s.path(), 0700); err != nil {
			return grant{}, s.problem(err)
		}
	} else {
		current, err := s.inspect(false)
		if err != nil {
			return grant{}, s.problem(err)
		}
		if !s.same(current) {
			return grant{}, s.problem(lost)
		}
	}
	full, err := s.inspect(true)
	if err != nil {
		return grant{}, s.problem(err)
	}
	if s.Identity != "" && s.Identity != full.Identity {
		return grant{}, s.problem(lost)
	}
	for k, key := range s.Children {
		if full.Children[k] != key {
			return grant{}, s.problem(lost)
		}
	}
	return full, nil
}

// A favorite grants a reference to one picked document, never its parent.
// Check the extension before any OS lookup. A Markdown path alone is not a grant.
func documentLocation(path, pinned string, picking bool) (string, error) {
	bad := fail("FILE", "请重新选择普通文档。快捷方式、程序及未授权的路径不能打开。")
	if !has(".pdf .txt .md .csv .doc .docx .xls .xlsx .ppt .pptx .rtf .odt .ods .png .jpg .jpeg .webp .gif .mp4 .mov .mp3 .wav", strings.ToLower(filepath.Ext(path))) {
		return "", bad
	}
	return readWithLimit(networkWait, func(_ progress) (string, error) {
		share, err := resolveShare(path)
		if err != nil {
			return "", err
		}
		if !picking && share != pinned {
			return "", fail("FILE", "文档所在盘符已经变化，请核对后重新选择。")
		}
		target := path
		if share != "" {
			target = share
		}
		info, err := os.Lstat(target)
		if err != nil || !info.Mode().IsRegular() || isSpecial(info) {
			return "", bad
		}
		if share != "" {
			f, err := os.Open(target)
			if err != nil {
				return "", bad
			}
			defer f.Close()
			if err := checkProtocol(f); err != nil {
				return "", err
			}
			if _, links, err := fileIdentity(f); err != nil || links != 1 {
				return "", bad
			}
		}
		return share, nil
	})
}

// A user-initiated capability check in the actual task directory. Use a
// random non-note name and compare its bytes before removing it. Do not
// create a real task, update the index or open a calendar.
func (e *engine) checkShare() (obj, error) {
	w := e.space
	if w == nil || w.name != "vault" || w.root.Network == "" {
		return nil, denied
	}
	if w.pendingLoad || w.disconnected {
		return nil, shareUnavailable
	}
	if !e.host.confirm("检测 NAS 读写？", w.root.Root+"\n\n将在「待办」里新建、更新、读回并删除随机命名的临时测试文件。内容只含随机编号，不修改现有笔记。共享盘本身可能保留操作记录。") {
		return obj{"cancelled": true}, nil
	}
	if err := probeShare(w); err != nil {
		return nil, err
	}
	return obj{}, nil
}
func probeShare(w *workspace) (result error) {
	if err := w.check(); err != nil {
		return err
	}
	path := filepath.Join(w.root.path(), folders["task"], ".qr-test-"+uuid()+".tmp")
	before, after := []byte(uuid()), []byte(uuid())
	if err := writeFile(path, before, false); err != nil {
		return fail("PROBE", "未能在待办目录新建文件，请检查共享盘的写入权限。")
	}
	expected := digest(before)
	defer func() {
		if w.check() != nil || removeIfUnchanged(path, expected) != nil {
			result = fail("PROBE", "未确认测试文件已清理。请核对「待办」中的 .qr-test-*.tmp 和 .qr-*.bak 文件。")
		}
	}()
	if b, err := readFile(path, maxNote); err != nil || digest(b) != expected {
		return fail("PROBE", "NAS 新文件读回失败。")
	}
	temp, err := stageFile(path, after)
	if err != nil {
		return fail("PROBE", "未能暂存修改，请检查空间或写入权限。")
	}
	defer os.Remove(temp)
	if err := w.check(); err != nil {
		return err
	}
	if err := replaceNote(temp, path, expected, w.versions); err != nil {
		return fail("PROBE", "NAS 能新建文件，但安全替换未通过，请检查改名和删除权限。")
	}
	expected = digest(after)
	if b, err := readFile(path, maxNote); err != nil || digest(b) != expected {
		return fail("PROBE", "NAS 更新后读回失败。")
	}
	return nil
}

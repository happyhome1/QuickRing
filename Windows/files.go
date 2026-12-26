package main

import (
	"embed"
	"errors"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
)

//go:embed assets/skills/*.md
var resources embed.FS

const maxNote = 2 << 20

type grant struct {
	Root     string
	Identity string
	Children map[string]string
}

func directory(path string, create bool) (string, error) {
	if create {
		if err := os.MkdirAll(path, 0700); err != nil {
			return "", err
		}
	}
	info, err := os.Lstat(path)
	if err != nil || !info.IsDir() || info.Mode()&os.ModeSymlink != 0 || isSpecial(info) {
		return "", lost
	}
	f, err := os.Open(path)
	if err != nil {
		return "", err
	}
	defer f.Close()
	key, _, err := fileIdentity(f)
	return key, err
}
func inspectRoot(root string, create bool) (grant, error) {
	if !localPath(root) || filepath.Base(root) != "QuickRing" {
		return grant{}, fail("VAULT", "请选择本地仓库中的 QuickRing 子目录。")
	}
	id, err := directory(root, create)
	if err != nil {
		return grant{}, err
	}
	g := grant{root, id, map[string]string{}}
	for k, name := range folders {
		p := filepath.Join(root, name)
		if _, err := os.Lstat(p); !create && errors.Is(err, fs.ErrNotExist) {
			continue
		}
		key, err := directory(p, create)
		if err != nil {
			return grant{}, err
		}
		g.Children[k] = key
	}
	return g, nil
}
func (g grant) check() error {
	actual, err := inspectRoot(g.Root, false)
	if err != nil || actual.Identity != g.Identity || len(g.Children) != len(folders) {
		return lost
	}
	for k := range folders {
		if actual.Children[k] != g.Children[k] || g.Children[k] == "" {
			return lost
		}
	}
	return nil
}
func safeName(name string) bool {
	return filepath.IsLocal(name) && filepath.Base(name) == name && !strings.HasPrefix(name, ".") && !strings.ContainsAny(name, "/\\:\x00") && strings.EqualFold(filepath.Ext(name), ".md")
}
func readFile(path string, limit int64) ([]byte, error) {
	info, err := os.Lstat(path)
	if err != nil {
		return nil, err
	}
	if !info.Mode().IsRegular() || isSpecial(info) || info.Size() > limit {
		return nil, invalid
	}
	f, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	actual, err := f.Stat()
	if err != nil || !actual.Mode().IsRegular() || !os.SameFile(info, actual) {
		return nil, conflict
	}
	if _, links, err := fileIdentity(f); err != nil || links != 1 {
		return nil, invalid
	}
	b, err := io.ReadAll(io.LimitReader(f, limit+1))
	if err != nil || int64(len(b)) != actual.Size() || int64(len(b)) > limit {
		return nil, conflict
	}
	return b, nil
}
func stageFile(dest string, data []byte) (string, error) {
	dir := filepath.Dir(dest)
	if _, err := directory(dir, false); err != nil {
		return "", err
	}
	f, err := os.CreateTemp(dir, ".qr-*.tmp")
	if err != nil {
		return "", err
	}
	path := f.Name()
	if _, err = f.Write(data); err == nil {
		err = f.Sync()
	}
	if end := f.Close(); err == nil {
		err = end
	}
	if err != nil {
		os.Remove(path)
		return "", err
	}
	return path, nil
}
func writeFile(dest string, data []byte, replace bool) error {
	temp, err := stageFile(dest, data)
	if err != nil {
		return err
	}
	defer os.Remove(temp)
	if replace {
		return os.Rename(temp, dest)
	}
	return moveNew(temp, dest)
}
func markdownName(r entry) string {
	stem := strings.Map(func(c rune) rune {
		if c < 32 || strings.ContainsRune("/:\\[]#^|?*<>\"", c) {
			return ' '
		}
		return c
	}, r.Title)
	stem = strings.Trim(stem, " .")
	letters := []rune(stem)
	if len(letters) > 32 {
		letters = letters[:32]
	}
	stem = string(letters)
	if stem == "" {
		stem = folders[r.Kind]
	}
	out := stem + " - " + r.ID[:10] + ".md"
	if !safeName(out) {
		return r.ID + ".md"
	}
	return out
}

type workspace struct {
	name, key, base, trash, versions string
	root                             grant
	items                            map[string]*entry
	skipped                          int
	duplicates                       map[string]bool
	last                             string
}

func (w *workspace) check() error {
	if _, err := directory(w.base, false); err != nil {
		return err
	}
	return w.root.check()
}
func (w *workspace) path(r *entry, removed bool) (string, error) {
	if err := w.check(); err != nil {
		return "", err
	}
	if !safeName(r.File) || r.Builtin || folders[r.Kind] == "" {
		return "", denied
	}
	root := w.root.Root
	if removed {
		root = w.trash
		if _, err := directory(root, false); err != nil {
			return "", err
		}
	}
	dir := filepath.Join(root, folders[r.Kind])
	if _, err := directory(dir, false); err != nil {
		return "", err
	}
	return filepath.Join(dir, r.File), nil
}
func (w *workspace) verified(r *entry) (string, error) {
	path, err := w.path(r, false)
	if err != nil {
		return "", err
	}
	b, err := readFile(path, maxNote)
	if err != nil || digest(b) != r.Version {
		return "", conflict
	}
	return path, nil
}
func scan(root string, c clock, trash, skillsOnly bool) (map[string]*entry, map[string]bool, int, error) {
	items := map[string]*entry{}
	dup := map[string]bool{}
	skipped := 0
	if _, err := directory(root, false); err != nil {
		return nil, nil, 0, err
	}
	for kind, folder := range folders {
		if trash && kind == "skill" || skillsOnly && kind != "skill" {
			continue
		}
		dir := filepath.Join(root, folder)
		if _, err := os.Lstat(dir); errors.Is(err, fs.ErrNotExist) {
			continue
		}
		if _, err := directory(dir, false); err != nil {
			return nil, nil, 0, err
		}
		files, err := os.ReadDir(dir)
		if err != nil {
			return nil, nil, 0, err
		}
		for _, file := range files {
			name := file.Name()
			if !safeName(name) {
				continue
			}
			b, err := readFile(filepath.Join(dir, name), maxNote)
			if err != nil {
				skipped++
				continue
			}
			r, err := decodeEntry(b, kind, name, c)
			if err != nil {
				skipped++
				continue
			}
			if items[r.ID] != nil || dup[r.ID] {
				if items[r.ID] != nil {
					delete(items, r.ID)
					skipped++
				}
				dup[r.ID] = true
				skipped++
				continue
			}
			items[r.ID] = r
		}
	}
	return items, dup, skipped, nil
}
func (w *workspace) rescan(c clock, skillsOnly bool) error {
	if err := w.check(); err != nil {
		return err
	}
	items, dup, skipped, err := scan(w.root.Root, c, false, skillsOnly)
	if err != nil {
		return err
	}
	if err = w.check(); err != nil {
		return err
	}
	built, err := resources.ReadDir("assets/skills")
	if err != nil || len(built) != 12 {
		return invalid
	}
	for _, f := range built {
		b, err := resources.ReadFile("assets/skills/" + f.Name())
		if err != nil {
			return err
		}
		r, err := decodeEntry(b, "skill", f.Name(), c)
		if err != nil {
			return err
		}
		if items[r.ID] == nil && !dup[r.ID] {
			r.Builtin = true
			items[r.ID] = r
		}
	}
	if skillsOnly {
		for id, r := range w.items {
			if r.Kind != "skill" {
				items[id] = r
			}
		}
	} else {
		w.skipped = skipped
		w.duplicates = dup
	}
	w.items = items
	for _, r := range items {
		if r.Created > w.last {
			w.last = r.Created
		}
	}
	return nil
}
func (w *workspace) save(r entry, c clock) (*entry, error) {
	if r.Kind == "skill" || !uuidPattern.MatchString(r.ID) {
		return nil, denied
	}
	fresh := r.File == ""
	if fresh {
		r.File = markdownName(r)
	}
	dest, err := w.path(&r, false)
	if err != nil {
		return nil, err
	}
	var data []byte
	if fresh {
		data = r.encode()
	} else {
		original, err := readFile(dest, maxNote)
		if err != nil || digest(original) != r.Version {
			return nil, conflict
		}
		doc, err := parseDoc(original)
		if err != nil {
			return nil, err
		}
		before, err := decodeEntry(original, r.Kind, r.File, c)
		if err != nil || before.ID != r.ID {
			return nil, conflict
		}
		data = doc.patch(before, &r)
		if w.name == "vault" {
			if _, err := directory(w.versions, false); err != nil {
				return nil, err
			}
			backup := filepath.Join(w.versions, r.ID+"-"+r.Version+".md")
			if err := writeFile(backup, original, false); err != nil {
				b, readErr := readFile(backup, maxNote)
				if readErr != nil || digest(b) != r.Version {
					return nil, err
				}
			}
		}
	}
	saved, err := decodeEntry(data, r.Kind, r.File, c)
	if err != nil || saved.ID != r.ID || saved.Operation != r.Operation {
		return nil, invalid
	}
	temp, err := stageFile(dest, data)
	if err != nil {
		return nil, err
	}
	defer os.Remove(temp)
	if err = w.check(); err != nil {
		return nil, err
	}
	if fresh {
		err = moveNew(temp, dest)
	} else {
		before, err2 := readFile(dest, maxNote)
		if err2 != nil || digest(before) != r.Version {
			return nil, conflict
		}
		err = replaceNote(temp, dest, r.Version, w.versions)
	}
	if err != nil {
		return nil, err
	}
	w.items[r.ID] = saved
	return saved, nil
}
func (w *workspace) move(r *entry, restore bool) error {
	if r.Kind == "skill" {
		return denied
	}
	src, err := w.path(r, restore)
	if err != nil {
		return err
	}
	dest, err := w.path(r, !restore)
	if err != nil {
		return err
	}
	if b, err := readFile(src, maxNote); err != nil || digest(b) != r.Version {
		return conflict
	}
	if err = moveNew(src, dest); differentVolume(err) {
		if e := copyToVolume(src, dest, r.Version, w.check); e != nil {
			return e
		}
	} else if err != nil {
		return fail("MOVE", "无法安全移动文件。请检查是否有重名文件、文件占用或目录权限问题。")
	}
	if b, err := readFile(dest, maxNote); err != nil || digest(b) != r.Version {
		_ = moveNew(dest, src)
		return conflict
	}
	if restore {
		w.items[r.ID] = r
	} else {
		delete(w.items, r.ID)
	}
	return nil
}

func localPath(path string) bool {
	return filepath.IsAbs(path) && filepath.Clean(path) == path && !strings.HasPrefix(path, `\\`) && !strings.Contains(path[len(filepath.VolumeName(path)):], ":") && localDrive(path)
}

// Windows users may keep an Obsidian vault on D: and application state on C:.
// Never ask the OS to perform an unverified copy-and-delete across volumes.
func copyToVolume(src, dest, expected string, recheck func() error) error {
	original, err := readFile(src, maxNote)
	if err != nil || digest(original) != expected {
		return conflict
	}
	if err = recheck(); err != nil {
		return err
	}
	if err = writeFile(dest, original, false); err != nil {
		return fail("MOVE", "未能在目标盘保存副本，原件仍保留。请检查空间和文件名。")
	}
	copied, err := readFile(dest, maxNote)
	if err != nil || digest(copied) != expected {
		return fail("MOVE", "副本核对失败，原件仍保留。请核对两个目录。")
	}
	if recheck() != nil || removeIfUnchanged(src, expected) != nil {
		// Preserve the verified second copy if ownership or source contents
		// changed. Silently deleting either could lose the only intact version.
		return fail("CONFLICT", "原文件变更或正在使用，已保留副本。请核对原目录和最近移除目录。")
	}
	return nil
}

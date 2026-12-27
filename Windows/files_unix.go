//go:build darwin || linux

package main

import (
	"errors"
	"fmt"
	"os"
	"syscall"
)

func isSpecial(i os.FileInfo) bool { return i.Mode()&os.ModeSymlink != 0 }
func fileIdentity(f *os.File) (string, uint32, error) {
	i, err := f.Stat()
	if err != nil {
		return "", 0, err
	}
	st := i.Sys().(*syscall.Stat_t)
	return fmt.Sprintf("%x-%x", st.Dev, st.Ino), uint32(st.Nlink), nil
}
func moveNew(src, dest string) error {
	if err := os.Link(src, dest); err != nil {
		return err
	}
	return os.Remove(src)
}
func replaceNote(src, dest, version, versions string) error {
	if b, err := readFile(dest, maxNote); err != nil || digest(b) != version {
		return conflict
	}
	return os.Rename(src, dest)
}

func localDrive(string) bool         { return true }
func differentVolume(err error) bool { return errors.Is(err, syscall.EXDEV) }
func removeIfUnchanged(path, expected string) error {
	if b, err := readFile(path, maxNote); err != nil || digest(b) != expected {
		return conflict
	}
	return os.Remove(path)
}

func networkPath(path string) (string, error) {
	if !localPath(path) {
		return "", shareUnsupported
	}
	return "", nil
}
func checkProtocol(*os.File) error { return nil }

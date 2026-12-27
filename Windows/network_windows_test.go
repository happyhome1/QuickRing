package main

import (
	"encoding/binary"
	"testing"

	"golang.org/x/sys/windows"
)

func TestWindowsSMBStatus(t *testing.T) {
	// Raw FILE_REMOTE_PROTOCOL_INFO prefix. Keep Loopback, signed, encrypted
	// and persistent connections available but never trust an offline cache.
	info := make([]byte, 116)
	binary.LittleEndian.PutUint16(info, 2)
	binary.LittleEndian.PutUint16(info[2:], uint16(len(info)))
	for _, c := range []struct {
		protocol uint32
		major    uint16
		flags    uint32
		want     error
	}{
		{0x00020000, 2, 0, nil},
		{0x00020000, 3, 0x3d, nil},
		{0x00020000, 3, 2, shareOffline},
		{0x00020000, 2, 0x3f, shareOffline},
		{0x00020000, 1, 0, shareUnsupported},
		{0x002e0000, 3, 0, shareUnsupported},
		{0, 0, 0, shareUnsupported},
	} {
		binary.LittleEndian.PutUint32(info[4:], c.protocol)
		binary.LittleEndian.PutUint16(info[8:], c.major)
		binary.LittleEndian.PutUint32(info[16:], c.flags)
		if got := smbStatus(info); got != c.want {
			t.Fatalf("protocol %x major %d flags %x: got %v, want %v", c.protocol, c.major, c.flags, got, c.want)
		}
	}
	if smbStatus(info[:19]) != shareUnsupported {
		t.Fatal("accepted truncated protocol info")
	}
}

func TestWindowsMappedPath(t *testing.T) {
	drive := func(volume string) uint32 {
		if volume != "Z:" {
			t.Fatal(volume)
		}
		return windows.DRIVE_REMOTE
	}
	mapping := func(volume string) (string, error) { return "\\\\fileserver\\share\\项目", nil }
	path, err := shareTarget("Z:\\笔记\\QuickRing", drive, mapping)
	if err != nil || path != "\\\\fileserver\\share\\项目\\笔记\\QuickRing" {
		t.Fatal(path, err)
	}
	unc, err := shareTarget(path, drive, mapping)
	if err != nil || unc != path {
		t.Fatal(unc, err)
	}
	if _, err = shareTarget("Z:\\笔记\\QuickRing", drive, func(string) (string, error) { return "", shareUnavailable }); err != shareUnavailable {
		t.Fatal("unmapped fallback")
	}
	for _, path := range []string{
		"\\\\.\\pipe\\x", "\\\\?\\UNC\\server\\share", "\\\\server@SSL\\DavWWWRoot\\x", "\\\\server\\IPC$", "\\\\server\\share\\..\\QuickRing",
		"\\\\server\\share\\name:ads", "\\\\server\\share\\AUX.txt", "\\\\server\\share\\trail. ", "Z:folder", "Z:\\AUX.txt", "Z:\\NUL.MD", "Z:\\COM2\\QuickRing", "Z:\\a\\..\\b", "Z:\\a:ads", "\\\\server",
	} {
		if p, err := shareTarget(path, drive, mapping); err == nil {
			t.Fatalf("accepted %q as %q", path, p)
		}
	}
}

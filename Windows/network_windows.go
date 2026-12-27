package main

import (
	"encoding/binary"
	"os"
	"path/filepath"
	"strings"
	"unicode"
	"unsafe"

	"golang.org/x/sys/windows"
)

var getConnection = windows.NewLazySystemDLL("mpr.dll").NewProc("WNetGetConnectionW")

func mappedRoot(volume string) (string, error) {
	n := uint32(512)
	for {
		b := make([]uint16, n)
		status, _, _ := getConnection.Call(uintptr(unsafe.Pointer(wide(volume))), uintptr(unsafe.Pointer(&b[0])), uintptr(unsafe.Pointer(&n)))
		if status == 0 {
			return windows.UTF16ToString(b), nil
		}
		if status != uintptr(windows.ERROR_MORE_DATA) || n <= uint32(len(b)) || n > 32768 {
			return "", shareUnavailable
		}
	}
}

// Restrict UNC paths to ordinary shares. Reject device aliases, WebDAV
// redirectors, ADS, traversal, reserved names and Windows-normalized suffixes.
func ordinaryShare(path string) bool {
	if !strings.HasPrefix(path, `\\`) || filepath.Clean(path) != path || strings.ContainsAny(path, "/:*?\"<>|") || strings.IndexFunc(path, unicode.IsControl) >= 0 {
		return false
	}
	parts := strings.Split(path[2:], `\`)
	if len(parts) < 2 || strings.Contains(parts[0], "@") || strings.EqualFold(parts[1], "DavWWWRoot") || strings.EqualFold(parts[1], "IPC$") {
		return false
	}
	for _, part := range parts {
		if part == "" || strings.TrimRight(part, " .") != part || reservedStem(part) || !filepath.IsLocal(part) {
			return false
		}
	}
	return true
}
func shareTarget(path string, drive func(string) uint32, mapping func(string) (string, error)) (string, error) {
	if strings.HasPrefix(path, `\\`) {
		if !ordinaryShare(path) {
			return "", shareUnsupported
		}
		return path, nil
	}
	volume := filepath.VolumeName(path)
	if !filepath.IsAbs(path) || len(volume) != 2 || volume[1] != ':' || filepath.Clean(path) != path || strings.ContainsAny(path[2:], ":\x00") {
		return "", shareUnsupported
	}
	if len(path) < 3 || path[2] != filepath.Separator {
		return "", shareUnsupported
	}
	for _, part := range strings.Split(path[3:], string(filepath.Separator)) {
		if reservedStem(part) || strings.TrimRight(part, " .") != part {
			return "", shareUnsupported
		}
	}
	switch drive(volume) {
	case windows.DRIVE_FIXED, windows.DRIVE_REMOVABLE, windows.DRIVE_RAMDISK:
		return "", nil
	case windows.DRIVE_REMOTE:
		base, err := mapping(volume)
		if err != nil {
			return "", err
		}
		base = strings.TrimSuffix(base, `\`)
		if !ordinaryShare(base) || !ordinaryShare(base+path[2:]) {
			return "", shareUnsupported
		}
		return base + path[2:], nil
	default:
		return "", shareUnavailable
	}
}
func networkPath(path string) (string, error) {
	return shareTarget(path, func(v string) uint32 { return windows.GetDriveType(wide(v + `\`)) }, mappedRoot)
}

// Validate the actual redirector, not only the path syntax. Read the common
// FILE_REMOTE_PROTOCOL_INFO prefix (the larger union varies by SDK).
func checkProtocol(f *os.File) error {
	if !strings.HasPrefix(f.Name(), `\\`) {
		return nil
	}
	var info [256]byte
	err := windows.GetFileInformationByHandleEx(windows.Handle(f.Fd()), windows.FileRemoteProtocolInfo, &info[0], uint32(len(info)))
	if err != nil {
		return shareUnsupported
	}
	return smbStatus(info[:])
}

func smbStatus(info []byte) error {
	// FILE_REMOTE_PROTOCOL_INFO.Flags is independent of the file's
	// FILE_ATTRIBUTE_OFFLINE bit. Offline Files can serve cached content
	// even when a normal directory listing and read-back would succeed.
	const (
		wnncNetSMB            = 0x00020000
		remoteProtocolOffline = 0x2
	)
	if len(info) < 20 || binary.LittleEndian.Uint32(info[4:]) != wnncNetSMB || binary.LittleEndian.Uint16(info[8:]) < 2 {
		return shareUnsupported
	}
	if binary.LittleEndian.Uint32(info[16:])&remoteProtocolOffline != 0 {
		return shareOffline
	}
	return nil
}

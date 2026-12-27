package main

import (
	"errors"
	"fmt"
	"golang.org/x/sys/windows"
	"io"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"unsafe"
)

func isSpecial(i os.FileInfo) bool {
	a, ok := i.Sys().(*syscall.Win32FileAttributeData)
	return !ok || a.FileAttributes&(windows.FILE_ATTRIBUTE_REPARSE_POINT|windows.FILE_ATTRIBUTE_OFFLINE) != 0
}
func fileIdentity(f *os.File) (string, uint32, error) {
	var info windows.ByHandleFileInformation
	if err := windows.GetFileInformationByHandle(windows.Handle(f.Fd()), &info); err != nil {
		return "", 0, err
	}
	if info.FileAttributes&windows.FILE_ATTRIBUTE_REPARSE_POINT != 0 {
		return "", 0, invalid
	}
	if strings.HasPrefix(f.Name(), `\\`) && (info.FileIndexLow == 0 && info.FileIndexHigh == 0 || info.FileIndexLow == ^uint32(0) && info.FileIndexHigh == ^uint32(0)) {
		return "", 0, shareUnsupported
	}
	return fmt.Sprintf("%x-%x-%x", info.VolumeSerialNumber, info.FileIndexHigh, info.FileIndexLow), info.NumberOfLinks, nil
}
func moveNew(src, dest string) error {
	a, err := windows.UTF16PtrFromString(src)
	if err != nil {
		return err
	}
	b, err := windows.UTF16PtrFromString(dest)
	if err != nil {
		return err
	}
	return windows.MoveFileEx(a, b, windows.MOVEFILE_WRITE_THROUGH)
}

var replaceFile = windows.NewLazySystemDLL("kernel32.dll").NewProc("ReplaceFileW")

func replaceNote(src, dest, version, versions string) error {
	// Keep the exact displaced file until the comparison succeeds. An editor may
	// have saved between our final read and the atomic Windows replacement.
	backup := filepath.Join(filepath.Dir(dest), ".qr-"+uuid()+".bak")
	a, _ := windows.UTF16PtrFromString(dest)
	b, _ := windows.UTF16PtrFromString(src)
	old, _ := windows.UTF16PtrFromString(backup)
	ok, _, err := replaceFile.Call(uintptr(unsafe.Pointer(a)), uintptr(unsafe.Pointer(b)), uintptr(unsafe.Pointer(old)), 0, 0, 0)
	if ok == 0 {
		return err
	}
	previous, readErr := readFile(backup, maxNote)
	if readErr != nil || digest(previous) != version {
		if readErr == nil {
			if err := writeFile(filepath.Join(versions, "conflict-"+uuid()+".md"), previous, false); err == nil {
				_ = os.Remove(backup)
				return fail("CONFLICT", "检测到同时编辑，外部版本已保留到本机历史原稿。请重新载入。")
			}
		}
		return fail("CONFLICT", "检测到同时编辑，原文件保留在同目录的 .qr-*.bak 文件中。请先核对。")
	}
	return os.Remove(backup)
}

func localDrive(path string) bool {
	volume := filepath.VolumeName(path)
	if len(volume) != 2 || volume[1] != ':' {
		return false
	}
	drive := windows.GetDriveType(wide(volume + `\`))
	return drive == windows.DRIVE_FIXED || drive == windows.DRIVE_REMOVABLE || drive == windows.DRIVE_RAMDISK
}
func differentVolume(err error) bool { return errors.Is(err, windows.ERROR_NOT_SAME_DEVICE) }
func removeIfUnchanged(path, expected string) error {
	// The source deletion must apply to the exact file we read, even if an
	// external editor tries to save between the last comparison and deletion.
	handle, err := windows.CreateFile(wide(path), windows.GENERIC_READ|windows.DELETE, windows.FILE_SHARE_READ, nil, windows.OPEN_EXISTING, windows.FILE_FLAG_OPEN_REPARSE_POINT, 0)
	if err != nil {
		return err
	}
	f := os.NewFile(uintptr(handle), path)
	defer f.Close()
	if _, links, err := fileIdentity(f); err != nil || links != 1 {
		return conflict
	}
	data, err := io.ReadAll(io.LimitReader(f, maxNote+1))
	if err != nil || len(data) > maxNote || digest(data) != expected {
		return conflict
	}
	// FILE_DISPOSITION_INFO.DeleteFile = TRUE, applied when this handle closes.
	disposition := [4]byte{1}
	return windows.SetFileInformationByHandle(handle, windows.FileDispositionInfo, &disposition[0], uint32(len(disposition)))
}

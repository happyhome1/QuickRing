package main

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"golang.org/x/sys/windows"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"syscall"
	"time"
)

// Official larksuite/cli v1.0.102 for Windows. These hashes identify the
// extracted EXEs, not the ZIP archives. Never run a program found via PATH.
var cliHashes = map[string]string{
	"amd64": "3bb5daa8a0a0da937ce03640ccb46150124f6eb01657df43c83c112d07a0766a",
	"arm64": "10ed734e3f990b43bcedd1e1137ab91e373ab00757ff6535d71eac4b8cc23ae1",
}

func lockedCLI(path string) (*os.File, error) {
	if !localPath(path) {
		return nil, missingCLI
	}
	if _, err := directory(filepath.Dir(path), false); err != nil {
		return nil, missingCLI
	}
	handle, err := windows.CreateFile(wide(path), windows.GENERIC_READ, windows.FILE_SHARE_READ, nil, windows.OPEN_EXISTING, windows.FILE_FLAG_OPEN_REPARSE_POINT, 0)
	if err != nil {
		return nil, missingCLI
	}
	f := os.NewFile(uintptr(handle), path)
	if _, n, err := fileIdentity(f); err != nil || n != 1 {
		f.Close()
		return nil, missingCLI
	}
	hash := sha256.New()
	if _, err := io.Copy(hash, io.LimitReader(f, 64<<20)); err != nil || hex.EncodeToString(hash.Sum(nil)) != cliHashes[runtime.GOARCH] {
		f.Close()
		return nil, missingCLI
	}
	return f, nil
}

type boundedOutput struct{ bytes.Buffer }

func (b *boundedOutput) Write(data []byte) (int, error) {
	if len(data)+b.Len() > 10_000_000 {
		return 0, offline
	}
	return b.Buffer.Write(data)
}
func runLark(args []string, body obj) (obj, error) {
	home, err := windows.KnownFolderPath(windows.FOLDERID_Profile, 0)
	if err != nil {
		return nil, missingCLI
	}
	local, err := windows.KnownFolderPath(windows.FOLDERID_LocalAppData, 0)
	if err != nil {
		return nil, missingCLI
	}
	sys, err := windows.GetSystemDirectory()
	if err != nil {
		return nil, missingCLI
	}
	var binary *os.File
	for _, path := range []string{filepath.Join(local, "QuickRing", "Tools", "lark-cli.exe"), filepath.Join(home, ".local", "bin", "lark-cli.exe")} {
		if binary, err = lockedCLI(path); err == nil {
			break
		}
	}
	if binary == nil {
		return nil, missingCLI
	}
	defer binary.Close()
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, binary.Name(), append(args, "--json")...)
	cmd.WaitDelay = 2 * time.Second
	cmd.Dir = home
	cmd.Env = []string{"PATH=" + sys, "NO_COLOR=1", "USERPROFILE=" + home, "LOCALAPPDATA=" + local}
	for _, name := range []string{"SystemRoot", "WINDIR", "APPDATA", "TMP", "TEMP", "HOMEDRIVE", "HOMEPATH", "USERNAME"} {
		if value := os.Getenv(name); value != "" {
			cmd.Env = append(cmd.Env, name+"="+value)
		}
	}
	cmd.SysProcAttr = &syscall.SysProcAttr{HideWindow: true, CreationFlags: windows.CREATE_NO_WINDOW}
	if body != nil {
		cmd.Stdin = bytes.NewBufferString(jsonText(body))
	}
	var output boundedOutput
	cmd.Stdout = &output
	if err := cmd.Run(); err != nil {
		if cmd.ProcessState != nil && cmd.ProcessState.ExitCode() == 3 {
			return nil, loginRequired
		}
		return nil, offline
	}
	var reply obj
	if json.Unmarshal(output.Bytes(), &reply) != nil || reply == nil || reply["ok"] == false {
		return nil, offline
	}
	if args[0] == "calendar" && reply["identity"] != nil && str(reply, "identity") != "user" {
		return nil, loginRequired
	}
	if data := child(reply, "data"); data != nil {
		return data, nil
	}
	return reply, nil
}

// Run from the Windows module via npm run build:windows. Writes no user data.
package main

import (
	"archive/zip"
	"bytes"
	"crypto/sha256"
	"debug/pe"
	"fmt"
	"image/png"
	"io"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/tc-hib/winres"
	"github.com/tc-hib/winres/version"
)

const release = "0.4.0-beta.1"
const resourceVersion = "0.4.0.1"

var builds = []struct {
	arch    winres.Arch
	name    string
	machine uint16
}{{winres.ArchAMD64, "x64", pe.IMAGE_FILE_MACHINE_AMD64}, {winres.ArchARM64, "ARM64", pe.IMAGE_FILE_MACHINE_ARM64}}

func must(err error) {
	if err != nil {
		panic(err)
	}
}
func read(path string) []byte { data, err := os.ReadFile(path); must(err); return data }
func resources() {
	img, err := png.Decode(bytes.NewReader(read("icon.png")))
	must(err)
	icon, err := winres.NewIconFromResizedImage(img, []int{16, 20, 24, 32, 40, 48, 64, 96, 128, 256})
	must(err)
	var rs winres.ResourceSet
	must(rs.SetIcon(winres.ID(1), icon))
	rs.SetManifest(winres.AppManifest{
		Description: "QuickRing", Compatibility: winres.Win10AndAbove,
		ExecutionLevel: winres.AsInvoker, DPIAwareness: winres.DPIPerMonitorV2,
		LongPathAware: true, UseCommonControlsV6: true,
	})
	var vi version.Info
	vi.SetFileVersion(resourceVersion)
	vi.SetProductVersion(resourceVersion)
	for key, value := range map[string]string{
		version.ProductName: "QuickRing", version.FileDescription: "QuickRing · 光圈",
		version.OriginalFilename: "QuickRing.exe", version.InternalName: "QuickRing", version.FileVersion: release, version.ProductVersion: release,
	} {
		must(vi.Set(version.LangNeutral, key, value))
	}
	rs.SetVersionInfo(vi)
	for _, b := range builds {
		var buf bytes.Buffer
		must(rs.WriteObject(&buf, b.arch))
		must(os.WriteFile("quickring_windows_"+string(b.arch)+".syso", buf.Bytes(), 0644))
	}
}
func checkPE(data []byte, machine uint16) {
	p, err := pe.NewFile(bytes.NewReader(data))
	must(err)
	defer p.Close()
	opt, ok := p.OptionalHeader.(*pe.OptionalHeader64)
	if !ok || p.Machine != machine || opt.Subsystem != pe.IMAGE_SUBSYSTEM_WINDOWS_GUI || p.Section(".rsrc") == nil || opt.AddressOfEntryPoint == 0 {
		panic("unexpected Windows GUI executable")
	}
	for _, expected := range []string{"asInvoker", "permonitorv2,system", "https://quickring.invalid/index.html"} {
		if !bytes.Contains(data, []byte(expected)) {
			panic("missing " + expected)
		}
	}
	for _, private := range []string{"APPROVE_TEST", "TEST_NAS_", "/Users/", `C:\Users\`, ".obsidian/workspace.json", "-----BEGIN PRIVATE KEY-----"} {
		if bytes.Contains(data, []byte(private)) {
			panic("unexpected content in executable")
		}
	}
}

type part struct {
	name string
	data []byte
}

func archive(parts []part) []byte {
	var buf bytes.Buffer
	z := zip.NewWriter(&buf)
	for _, item := range parts {
		header := zip.FileHeader{Name: item.name, Method: zip.Deflate, Modified: time.Date(2026, 12, 26, 0, 0, 0, 0, time.UTC)}
		w, err := z.CreateHeader(&header)
		must(err)
		_, err = w.Write(item.data)
		must(err)
	}
	must(z.Close())
	// Read the entire archive back, including the CRCs and exact file list.
	a, err := zip.NewReader(bytes.NewReader(buf.Bytes()), int64(buf.Len()))
	must(err)
	if len(a.File) != len(parts) {
		panic("unexpected ZIP file count")
	}
	for i, file := range a.File {
		f, err := file.Open()
		must(err)
		data, err := io.ReadAll(f)
		must(err)
		must(f.Close())
		if file.Name != parts[i].name || !bytes.Equal(data, parts[i].data) {
			panic("invalid archive")
		}
	}
	return buf.Bytes()
}
func pack() {
	out := "../output/Windows-" + release
	must(os.MkdirAll(out, 0755))
	var sums strings.Builder
	guide := read("../docs/Windows使用说明.md")
	notices := read("THIRD-PARTY-NOTICES.txt")
	for _, b := range builds {
		exe := read("../.build/windows/" + string(b.arch) + "/QuickRing.exe")
		checkPE(exe, b.machine)
		name := "QuickRing-" + release + "-Windows-" + b.name + ".zip"
		data := archive([]part{{"QuickRing.exe", exe}, {"Windows使用说明.md", guide}, {"THIRD-PARTY-NOTICES.txt", notices}})
		must(os.WriteFile(filepath.Join(out, name), data, 0644))
		fmt.Fprintf(&sums, "%x  %s\n", sha256.Sum256(data), name)
		fmt.Printf("Verified %s · PE %04X · EXE SHA256 %x\n", name, b.machine, sha256.Sum256(exe))
	}
	must(os.WriteFile(filepath.Join(out, "SHA256SUMS.txt"), []byte(sums.String()), 0644))
	must(os.WriteFile(filepath.Join(out, "Windows使用说明.md"), guide, 0644))
	fmt.Print(sums.String())
}
func main() {
	if len(os.Args) != 2 {
		panic("expected resources or archive")
	}
	switch os.Args[1] {
	case "resources":
		resources()
	case "archive":
		pack()
	default:
		panic("unknown packaging operation")
	}
}

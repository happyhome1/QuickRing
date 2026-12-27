package main

import (
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"unsafe"

	"golang.org/x/sys/windows"
)

func wide(s string) *uint16 {
	p, err := windows.UTF16PtrFromString(s)
	if err != nil {
		return nil
	}
	return p
}
func message(owner uintptr, caption, body string, flags uint32) int32 {
	result, _ := windows.MessageBox(windows.HWND(owner), wide(body), wide(caption), flags|windows.MB_TOPMOST|windows.MB_SETFOREGROUND)
	return result
}
func (h *host) confirm(title, detail string) (yes bool) {
	h.modal(func() {
		yes = message(h.hwnd, title, detail, windows.MB_YESNO|windows.MB_DEFBUTTON2|windows.MB_ICONQUESTION) == 6 // IDYES
	})
	return
}

// Use the common item dialog for Unicode paths, folder navigation and the
// native save picker. Only the file-system display name can leave this API.
type comDialog struct{ vtable *[27]uintptr }
type filterSpec struct{ label, pattern *uint16 }

func (c *comDialog) release() { syscall.SyscallN(c.vtable[2], uintptr(unsafe.Pointer(c))) }
func commonDialog(owner uintptr, kind string) (string, error) {
	const (
		fsOnly        = 0x40
		noChangeDir   = 8
		pathMustExist = 0x800
		noRecent      = 0x02000000
		noLinks       = 0x00100000
		pickFolders   = 0x20
		fileMustExist = 0x1000
		filePath      = 0x80058000
	)
	cls := "{DC1C5A9C-E88A-4DDE-A5A1-60F82A20AEF7}"
	options := uintptr(fsOnly | noChangeDir | pathMustExist | noRecent | noLinks)
	title := "选择要收藏的文档"
	var filter filterSpec
	switch kind {
	case "folder":
		options |= pickFolders
		title = "选择 Obsidian 仓库或其 QuickRing 文件夹（支持已映射的 NAS）"
	case "document":
		options |= fileMustExist
		filter = filterSpec{wide("文档和媒体"), wide("*.pdf;*.txt;*.md;*.csv;*.doc;*.docx;*.xls;*.xlsx;*.ppt;*.pptx;*.rtf;*.odt;*.ods;*.png;*.jpg;*.jpeg;*.webp;*.gif;*.mp4;*.mov;*.mp3;*.wav")}
	case "export":
		cls = "{C0B4E2F3-BA21-4773-8DBA-335EC946EB8B}"
		title = "保存日历文件"
		filter = filterSpec{wide("日历文件 (*.ics)"), wide("*.ics")}
	default:
		return "", denied
	}
	class, err := windows.GUIDFromString(cls)
	if err != nil {
		return "", err
	}
	iid, err := windows.GUIDFromString("{42F85136-DB7E-439C-85F1-E4075D135FC8}")
	if err != nil {
		return "", err
	}
	var d *comDialog
	hr, _, _ := ole.NewProc("CoCreateInstance").Call(uintptr(unsafe.Pointer(&class)), 0, 1, uintptr(unsafe.Pointer(&iid)), uintptr(unsafe.Pointer(&d)))
	if int32(hr) < 0 || d == nil {
		return "", fail("DIALOG", "无法打开系统文件选择窗口。")
	}
	defer d.release()
	// IFileDialog::SetOptions, SetTitle, SetFileTypes
	if hr, _, _ := syscall.SyscallN(d.vtable[9], uintptr(unsafe.Pointer(d)), options); int32(hr) < 0 {
		return "", syscall.Errno(hr)
	}
	syscall.SyscallN(d.vtable[17], uintptr(unsafe.Pointer(d)), uintptr(unsafe.Pointer(wide(title))))
	if filter.pattern != nil {
		if hr, _, _ := syscall.SyscallN(d.vtable[4], uintptr(unsafe.Pointer(d)), 1, uintptr(unsafe.Pointer(&filter))); int32(hr) < 0 {
			return "", syscall.Errno(hr)
		}
	}
	if kind == "export" {
		syscall.SyscallN(d.vtable[22], uintptr(unsafe.Pointer(d)), uintptr(unsafe.Pointer(wide("ics"))))
		syscall.SyscallN(d.vtable[15], uintptr(unsafe.Pointer(d)), uintptr(unsafe.Pointer(wide("QuickRing.ics"))))
	}
	hr, _, _ = syscall.SyscallN(d.vtable[3], uintptr(unsafe.Pointer(d)), owner)
	if uint32(hr) == 0x800704c7 {
		return "", nil
	}
	if int32(hr) < 0 {
		return "", syscall.Errno(hr)
	}
	var item *comDialog
	hr, _, _ = syscall.SyscallN(d.vtable[20], uintptr(unsafe.Pointer(d)), uintptr(unsafe.Pointer(&item)))
	if int32(hr) < 0 || item == nil {
		return "", invalid
	}
	defer item.release()
	var p *uint16
	// IShellItem::GetDisplayName(SIGDN_FILESYSPATH)
	hr, _, _ = syscall.SyscallN(item.vtable[5], uintptr(unsafe.Pointer(item)), filePath, uintptr(unsafe.Pointer(&p)))
	if int32(hr) < 0 || p == nil {
		return "", invalid
	}
	defer windows.CoTaskMemFree(unsafe.Pointer(p))
	path := windows.UTF16PtrToString(p)
	if kind == "export" && !localPath(path) {
		return "", fail("FILE", "请选择本机磁盘上的普通路径。")
	}
	return path, nil
}
func (h *host) pick(folder bool) (path string, err error) {
	kind := "document"
	if folder {
		kind = "folder"
	}
	h.modal(func() { path, err = commonDialog(h.hwnd, kind) })
	return
}
func (h *host) export(data []byte) (bool, error) {
	var path string
	var err error
	h.modal(func() { path, err = commonDialog(h.hwnd, "export") })
	if path == "" || err != nil {
		return false, err
	}
	if !strings.EqualFold(filepath.Ext(path), ".ics") {
		return false, fail("EXPORT", "请输入以 .ics 结尾的文件名。")
	}
	// Never overwrite another export, a link or an existing personal file.
	if _, err = os.Lstat(path); !os.IsNotExist(err) {
		return false, fail("EXISTS", "文件名已被占用，请换个名称再导出。")
	}
	err = writeFile(path, data, false)
	return err == nil, err
}
func (h *host) open(path string) (err error) {
	if !localPath(path) && !ordinaryShare(path) && !strings.HasPrefix(path, "https://") && !strings.HasPrefix(path, "http://") && !strings.HasPrefix(path, "obsidian://open?path=") {
		return denied
	}
	h.modal(func() {
		err = windows.ShellExecute(windows.Handle(h.hwnd), wide("open"), wide(path), nil, nil, windows.SW_SHOWNORMAL)
	})
	if err != nil {
		return fail("OPEN", "无法打开，请检查是否已安装对应应用。")
	}
	return nil
}
func clipboard(owner uintptr, s string) error {
	chars, err := windows.UTF16FromString(s)
	if err != nil {
		return denied
	}
	size := uintptr(len(chars)) * 2
	handle, _, _ := kernel.NewProc("GlobalAlloc").Call(2, size) // GMEM_MOVEABLE
	if handle == 0 {
		return invalid
	}
	defer func() {
		if handle != 0 {
			kernel.NewProc("GlobalFree").Call(handle)
		}
	}()
	address, _, _ := kernel.NewProc("GlobalLock").Call(handle)
	if address == 0 {
		return invalid
	}
	kernel.NewProc("RtlMoveMemory").Call(address, uintptr(unsafe.Pointer(&chars[0])), size)
	kernel.NewProc("GlobalUnlock").Call(handle)
	ok, _, _ := user.NewProc("OpenClipboard").Call(owner)
	if ok == 0 {
		return fail("CLIPBOARD", "剪贴板正被其他应用占用，请稍后再试。")
	}
	defer user.NewProc("CloseClipboard").Call()
	ok, _, _ = user.NewProc("EmptyClipboard").Call()
	if ok == 0 {
		return invalid
	}
	ok, _, _ = user.NewProc("SetClipboardData").Call(13, handle) // CF_UNICODETEXT
	if ok == 0 {
		return invalid
	}
	handle = 0
	return nil
}
func (h *host) copyText(s string) (obj, error) {
	var err error
	h.onUI(func() { err = clipboard(h.hwnd, s) })
	return obj{}, err
}
func (h *host) hotkey(name string) (err error) {
	h.onUI(func() { err = h.setShortcut(name) })
	return
}

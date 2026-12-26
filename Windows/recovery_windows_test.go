package main

import (
	"os"
	"testing"

	"golang.org/x/sys/windows"
)

// Hold the same kind of sharing lock a second Windows editor can acquire.
// A blocked ReplaceFileW must not lose the note or mark the edit complete.
func TestWindowsLockedNote(t *testing.T) {
	x := testApp(t, "vault")
	item := x.save("task", obj{"quick": "09:15 原始任务"})
	note := x.e.space.items[str(item, "id")]
	file, err := x.e.space.verified(note)
	if err != nil {
		t.Fatal(err)
	}
	current := edit(item, "done", true)
	func() {
		lock, err := windows.CreateFile(wide(file), windows.GENERIC_READ, windows.FILE_SHARE_READ, nil, windows.OPEN_EXISTING, 0, 0)
		if err != nil {
			t.Fatal(err)
		}
		defer windows.CloseHandle(lock)
		if yes(x.reply("save", current), "ok") {
			t.Fatal("locked note changed")
		}
		if yes(x.reply("trash", ref(item)), "ok") {
			t.Fatal("moved a locked note")
		}
	}()
	if data, err := os.ReadFile(file); err != nil || digest(data) != note.Version {
		t.Fatal("original bytes changed under lock", err)
	}
	x.restart()
	saved := child(x.ok("save", current), "item")
	if !yes(saved, "done") || str(item, "version") == str(saved, "version") {
		t.Fatal("could not retry after release")
	}
	x.ok("trash", ref(saved))
	x.ok("restore", ref(saved))
	if data, err := os.ReadFile(file); err != nil || digest(data) != str(saved, "version") {
		t.Fatal("restore after lock release", err)
	}
}

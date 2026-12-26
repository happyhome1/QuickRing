package main

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"testing"
	"time"
)

// Kill only a subprocess of this test binary. A normal --rpc exit deletes
// its synthetic profile, so recovery really requires an interrupted process.
func TestInterruptedSession(t *testing.T) {
	root := t.TempDir()
	exe, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(t.Context(), 30*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, exe, "--rpc")
	cmd.Dir = root
	cmd.Env = append(cmd.Environ(), "TMPDIR="+root, "TMP="+root, "TEMP="+root)
	in, err := cmd.StdinPipe()
	if err != nil {
		t.Fatal(err)
	}
	out, err := cmd.StdoutPipe()
	if err != nil {
		t.Fatal(err)
	}
	if err = cmd.Start(); err != nil {
		t.Fatal(err)
	}
	defer func() {
		if cmd.ProcessState == nil {
			_ = cmd.Process.Kill()
			_ = cmd.Wait()
		}
	}()
	reader := json.NewDecoder(out)
	call := func(space, op string, q obj) obj {
		t.Helper()
		q["op"], q["space"], q["v"] = op, space, 1
		if _, err := fmt.Fprintln(in, jsonText(q)); err != nil {
			t.Fatal(err)
		}
		var reply obj
		if err := reader.Decode(&reply); err != nil {
			t.Fatal(err)
		}
		if !yes(reply, "ok") {
			t.Fatalf("child %s: %s", op, jsonText(reply))
		}
		return child(reply, "data")
	}
	call("", "vault.pick", obj{})
	const draft = `{"body":"临时草稿"}`
	call("vault", "draft.set", obj{"key": "capture", "value": draft})
	made := child(call("vault", "save", obj{"kind": "task", "action": "create", "requestId": uuid(), "quick": "23:30-01:00 临时待办"}), "item")
	update := edit(made, "done", true)
	saved := child(call("vault", "save", update), "item")
	if !yes(saved, "done") {
		t.Fatal("edit not acknowledged")
	}
	if err = cmd.Process.Kill(); err != nil {
		t.Fatal(err)
	}
	if cmd.Wait() == nil || ctx.Err() != nil {
		t.Fatal("expected abrupt termination")
	}
	dirs, err := filepath.Glob(filepath.Join(root, "QuickRing-Checks-*"))
	if err != nil || len(dirs) != 1 {
		t.Fatal("missing isolated profile", err)
	}
	h := &fakeHost{root: dirs[0]}
	e, err := startEngine(filepath.Join(dirs[0], "Settings"), testClock(), h, nil)
	if err != nil {
		t.Fatal(err)
	}
	x := &fixture{t: t, e: e, host: h}
	if e.spaceName() != "vault" || str(child(x.ok("boot", nil), "drafts"), "capture") != draft {
		t.Fatal("space or draft lost")
	}
	replay := x.ok("save", update)
	if !yes(replay, "replayed") || str(child(replay, "item"), "version") != str(saved, "version") {
		t.Fatal("uncertain retry changed the saved note")
	}
	count := 0
	for _, r := range e.space.items {
		if r.Kind == "task" {
			count++
			if !r.Done || r.ID != str(saved, "id") || r.Version != str(saved, "version") {
				t.Fatal("recovered task differs")
			}
		}
	}
	if count != 1 {
		t.Fatal("missing or duplicate task", count)
	}
}

package main

import (
	"bytes"
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"testing"
)

// Optional acceptance check against an official CLI executable. All calls
// must be calendar --dry-run. The CLI sees only a disposable synthetic app.
func TestOfficialCLIDryRun(t *testing.T) {
	exe := os.Getenv("QUICKRING_TEST_LARK")
	if exe == "" {
		t.Skip("set QUICKRING_TEST_LARK to an absolute path for the optional offline CLI check")
	}
	if !filepath.IsAbs(exe) {
		t.Fatal("expected an absolute CLI path")
	}
	home := t.TempDir()
	config := filepath.Join(home, ".lark-cli")
	if err := os.Mkdir(config, 0700); err != nil {
		t.Fatal(err)
	}
	synthetic := obj{"apps": []any{obj{"appId": "cli_exampleonly", "appSecret": "sample-for-dry-run", "brand": "feishu", "users": []any{obj{"openId": "ou_exampleonly", "name": "QuickRing Test"}}}}}
	if err := os.WriteFile(filepath.Join(config, "config.json"), []byte(jsonText(synthetic)), 0600); err != nil {
		t.Fatal(err)
	}
	calls := []string{}
	var f fakeLark
	run := func(args []string, body obj) (obj, error) {
		if args[0] == "auth" {
			return f.run(args, body)
		}
		if args[0] != "calendar" || len(args) < 5 || !slices.Contains(args, "user") {
			t.Fatal("invalid service or identity")
		}
		op := args[2]
		methods := map[string]string{"list": "GET", "get": "GET", "instance_view": "GET", "create": "POST", "patch": "PATCH", "delete": "DELETE"}
		if methods[op] == "" {
			t.Fatal("invalid operation")
		}
		cmd := exec.Command(exe, append(args, "--dry-run", "--json")...)
		cmd.Dir = home
		cmd.Env = []string{"HOME=" + home, "USERPROFILE=" + home, "APPDATA=" + home, "LOCALAPPDATA=" + home, "TMPDIR=" + home, "TEMP=" + home, "TMP=" + home, "NO_COLOR=1"}
		for _, key := range []string{"SystemRoot", "WINDIR"} {
			if val := os.Getenv(key); val != "" {
				cmd.Env = append(cmd.Env, key+"="+val)
			}
		}
		if body != nil {
			cmd.Stdin = bytes.NewBufferString(jsonText(body))
		}
		output, err := cmd.Output()
		var response obj
		if err != nil || json.Unmarshal(output, &response) != nil || !yes(response, "ok") || !yes(response, "dry_run") || str(response, "identity") != "user" {
			t.Fatalf("CLI did not accept dry-run for %s: %v", op, err)
		}
		data := child(response, "data")
		if str(child(data, "context"), "app_id") != "cli_exampleonly" {
			t.Fatal("unexpected profile")
		}
		apis := children(data, "api")
		if len(apis) != 1 {
			t.Fatal("unexpected API count")
		}
		api := apis[0].(obj)
		if str(api, "method") != methods[op] {
			t.Fatal("unexpected method")
		}
		if body != nil && jsonText(body) != jsonText(child(api, "body")) {
			t.Fatal("CLI altered body")
		}
		calls = append(calls, op)
		return f.run(args, body)
	}
	l := &lark{run: run}
	dest, err := l.list()
	if err != nil || len(dest) != 1 {
		t.Fatal(err)
	}
	x := testApp(t, "personal")
	task := x.save("task", obj{"quick": "23:30-01:00 跨天"})
	v := eventFor(x.e.space.items[str(task, "id")])
	b := binding{Marker: uuid(), Requested: v, Pending: "create"}
	saved, err := l.apply(dest[0], b)
	if err != nil {
		t.Fatal(err)
	}
	if err = l.verify(dest[0], saved); err != nil {
		t.Fatal(err)
	}
	if _, err = l.check(dest[0], b); err != nil {
		t.Fatal(err)
	}
	saved.Requested = event{Title: "三天", Day: "2026-12-25", EndDay: "2026-12-27", Mode: "all_day"}
	saved.Pending = "update"
	updated, err := l.apply(dest[0], saved)
	if err != nil {
		t.Fatal(err)
	}
	updated.Pending = "remove"
	if _, err = l.apply(dest[0], updated); err != nil {
		t.Fatal(err)
	}
	if !slices.Equal(calls, []string{"list", "create", "get", "instance_view", "get", "patch", "delete"}) {
		t.Fatalf("unexpected CLI calls %v", calls)
	}
}

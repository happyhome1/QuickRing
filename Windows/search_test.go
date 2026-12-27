package main

import (
	"fmt"
	"strings"
	"testing"
)

func TestTagFlowAndSearch(t *testing.T) {
	x := testApp(t, "vault")
	c := x.save("capture", obj{"body": "外拍\n清晨日出", "tags": []string{"＃影像", "QuickRing/项目/春天"}})
	a := x.save("task", obj{"sourceID": c["id"], "quick": "12:00 把照片交给客户"})
	if strings.Join(list(a, "tags"), ",") != "影像,项目/春天" {
		t.Fatal("link did not inherit tags")
	}
	b := x.save("favorite", obj{"title": "场地", "source": "https://example.org/path#test", "format": "网页", "aliases": []string{"PARK"}, "tags": []string{"#影像", "Demo", "demo"}})
	x.save("task", obj{"quick": "去公园"})
	check := func(query, kind string, total int, ids ...any) {
		t.Helper()
		out := x.ok("list", obj{"scope": "search", "query": query, "filter": kind})
		if number(out, "total", -1) != total {
			t.Fatal(query, kind, total, out)
		}
		for _, id := range ids {
			if !strings.Contains(jsonText(out["items"]), id.(string)) {
				t.Fatal("missing", id)
			}
		}
	}
	check("#影像", "", 3, a["id"], b["id"], c["id"])
	check("＃影像 #项目/春天", "", 2)
	check("#QuickRing/影像 park", "favorite", 1, b["id"])
	check("照片 客户", "", 1, a["id"])
	check("清晨 #影像", "", 1, c["id"])
	check("", "untagged", 1)
	check("#项目", "", 0)
	x.blocked("list", obj{"scope": "search", "query": strings.Repeat("#a ", 33)}, "SEARCH")
	x.blocked("list", obj{"scope": "search", "filter": "trash"}, "DENIED")
	req := ref(a)
	req["action"], req["kind"], req["requestId"], req["tags"], req["plan"], req["title"] = "edit", "task", uuid(), []string{"two words"}, a["plan"], a["title"]
	x.blocked("save", req, "TAG")
	req["tags"] = []string{"#DEMO", "＃demo", "镜头"}
	a = child(x.ok("save", req), "item")
	if len(list(a, "tags")) != 2 {
		t.Fatal("duplicates")
	}
	check("＃Demo", "", 2)
	check("#镜头", "task", 1)
	x.ok("calendar.export", ref(a))
	if strings.Contains(string(x.host.exported), "DEMO") || strings.Contains(string(x.host.exported), "镜头") {
		t.Fatal("calendar leaks tags")
	}
	x.ok("trash", ref(a))
	check("#镜头", "", 0)
	x.ok("restore", ref(a))
	x.restart()
	check("#镜头", "task", 1)
	x.ok("space.choose", obj{"name": "personal"})
	check("#影像", "", 0)
}
func TestOrbPrefsAndCachedCounts(t *testing.T) {
	x := testApp(t, "personal")
	if str(x.e.config.Prefs, "orbSize") != "standard" {
		t.Fatal("default size")
	}
	x.blocked("prefs.set", obj{"key": "orbSize", "value": "huge"}, "DENIED")
	x.ok("prefs.set", obj{"key": "orbSize", "value": "small"})
	x.restart()
	if str(x.e.config.Prefs, "orbSize") != "small" {
		t.Fatal("size not persisted")
	}
	check := func(count int) {
		if p, u := x.e.counts(x.e.today()); p != count || u != count {
			t.Fatalf("stale count %d %d", p, u)
		}
	}
	check(0)
	a := x.save("task", obj{"quick": "今天", "urgent": true})
	check(1)
	x.ok("trash", ref(a))
	check(0)
	x.ok("restore", ref(a))
	check(1)
	x.ok("save", edit(a, "done", true))
	check(0)
}
func BenchmarkWorkspaceSearch(b *testing.B) {
	w := &workspace{items: map[string]*entry{}}
	e := &engine{space: w, clock: testClock()}
	for i := range 5000 {
		id := fmt.Sprintf("%07d", i)
		w.items[id] = &entry{ID: id, Kind: "capture", Created: id, Title: "项目进度" + id, Body: strings.Repeat("Projects 工作会议 • ", 80) + "外拍安排", Tags: []string{"样片", fmt.Sprintf("季度/%02d", i%50)}}
	}
	for _, c := range []struct{ name, query string }{{"tag", "#季度/02"}, {"multi", "#季度/02 #样片 外拍"}, {"body", "外拍"}, {"empty", ""}, {"missing", "no-match"}} {
		b.Run(c.name, func(b *testing.B) {
			q := obj{"scope": "search", "query": c.query, "limit": 30}
			b.ReportAllocs()
			for b.Loop() {
				if _, err := e.collection(q); err != nil {
					b.Fatal(err)
				}
			}
		})
	}
}

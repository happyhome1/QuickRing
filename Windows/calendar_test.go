package main

import (
	"os"
	"slices"
	"strings"
	"testing"
	"unicode/utf8"
)

func (x *fixture) selectCalendar() {
	x.t.Helper()
	data := x.ok("calendar.connect", obj{"service": "feishu"})
	choices := children(data, "choices")
	if len(choices) != 1 {
		x.t.Fatal("writable calendars filter")
	}
	d := choices[0].(obj)
	if str(d, "label") != "个人安排" || d["ID"] != nil || d["id"] != nil {
		x.t.Fatal("unexpected destination")
	}
	x.ok("calendar.select", obj{"service": "feishu", "key": d["key"]})
}
func (x *fixture) calendarItem() obj {
	x.t.Helper()
	item := x.save("task", obj{"quick": "23:30-01:00 测试日程"})
	x.selectCalendar()
	return item
}
func (x *fixture) job(item obj, action string) obj {
	q := ref(item)
	q["service"], q["action"], q["key"] = "feishu", action, x.e.config.Target.key()
	return q
}
func (x *fixture) perform(item obj, action string) {
	x.t.Helper()
	x.host.approve = true
	result := x.ok("calendar.perform", x.job(item, action))
	if !yes(result, "completed") {
		x.t.Fatal("incomplete job")
	}
}
func (x *fixture) action(item obj) string {
	x.t.Helper()
	info := x.ok("calendar.info", ref(item))
	return str(children(info, "targets")[0].(obj), "action")
}
func TestCalendarConsentAndSelection(t *testing.T) {
	x := testApp(t, "personal")
	x.blocked("calendar.select", obj{"service": "feishu", "key": "handwritten"}, "ACCOUNT_CHANGED")
	item := x.calendarItem()
	if x.action(item) != "create" || !slices.Equal(x.remote.log, []string{"list"}) {
		t.Fatal("unexpected write")
	}
	if !yes(x.ok("calendar.perform", x.job(item, "create")), "cancelled") {
		t.Fatal("missing system confirmation")
	}
	if len(x.remote.log) != 1 {
		t.Fatal("cancelled job called provider")
	}
	bad := x.job(item, "create")
	bad["key"] = "unknown"
	x.blocked("calendar.perform", bad, "ACCOUNT_CHANGED")
	x.perform(item, "create")
	if x.action(item) != "same" {
		t.Fatal("receipt missing")
	}
	x.blocked("calendar.perform", x.job(item, "create"), "REMOTE_CHANGED")
	event := x.remote.current
	for _, k := range []string{"description", "body", "tags", "attendees", "qr_source", "qr_id", "location"} {
		if event[k] != nil {
			t.Fatal("excess field: " + k)
		}
	}
	if str(event, "visibility") != "private" || str(child(event, "vchat"), "vc_type") != "no_meeting" || yes(event, "need_notification") || !strings.HasPrefix(str(event, "source"), "QuickRing-") {
		t.Fatal("wrong event settings")
	}
	x.restart()
	if x.action(item) != "same" {
		t.Fatal("restart lost receipt")
	}
	n := len(x.remote.log)
	done := child(x.ok("save", edit(item, "done", true)), "item")
	if x.action(done) != "update" || len(x.remote.log) != n {
		t.Fatal("completion reached provider")
	}
	x.perform(done, "update")
	if str(x.remote.current, "summary") != "✓ 测试日程" {
		t.Fatal("missing completion")
	}
	x.perform(done, "remove")
	if x.action(done) != "create" {
		t.Fatal("receipt retained")
	}
	x.ok("calendar.disconnect", obj{"service": "feishu"})
	if x.e.config.Target != nil {
		t.Fatal("unlink")
	}
	if !slices.Equal(x.remote.log, []string{"list", "list", "create", "list", "get", "patch", "list", "get", "delete"}) {
		t.Fatalf("unexpected calls %v", x.remote.log)
	}
}
func TestUncertainJobsAreReadOnly(t *testing.T) {
	x := testApp(t, "vault")
	item := x.calendarItem()
	for _, action := range []string{"create", "update", "remove"} {
		if action == "update" {
			item = child(x.ok("save", edit(item, "done", true)), "item")
		}
		x.remote.drop = true
		x.host.approve = true
		x.blocked("calendar.perform", x.job(item, action), "UNCERTAIN")
		x.restart()
		if x.action(item) != "check" {
			t.Fatal("pending job lost")
		}
		x.remote.drop = false
		first := len(x.remote.log)
		x.blocked("calendar.perform", x.job(item, action), "REMOTE_CHANGED")
		if action == "create" {
			marker := x.remote.current["source"]
			x.remote.current["source"] = "QuickRing-" + uuid()
			x.host.approve = true
			x.blocked("calendar.perform", x.job(item, "check"), "UNCERTAIN")
			if x.action(item) != "check" {
				t.Fatal("matched only by title")
			}
			x.remote.current["source"] = marker
		}
		x.perform(item, "check")
		for _, call := range x.remote.log[first:] {
			if !has("list instance_view get", call) {
				t.Fatalf("unapproved retry %s", call)
			}
		}
	}
}
func TestRefuseChangedRecordOrAccount(t *testing.T) {
	x := testApp(t, "vault")
	item := x.calendarItem()
	x.remote.other = true
	x.host.approve = true
	x.blocked("calendar.perform", x.job(item, "create"), "ACCOUNT_CHANGED")
	x.remote.other = false
	path, err := x.e.space.verified(x.e.space.items[str(item, "id")])
	if err != nil {
		t.Fatal(err)
	}
	x.host.beforeConfirm = func() {
		f, err := os.OpenFile(path, os.O_WRONLY|os.O_APPEND, 0)
		if err != nil {
			t.Fatal(err)
		}
		defer f.Close()
		if _, err = f.WriteString("外部保存的内容"); err != nil {
			t.Fatal(err)
		}
	}
	x.host.approve = true
	x.blocked("calendar.perform", x.job(item, "create"), "CONFLICT")
	if slices.Contains(x.remote.log, "create") {
		t.Fatal("stale action reached provider")
	}
}
func TestDoNotOverwriteRemoteChanges(t *testing.T) {
	x := testApp(t, "personal")
	item := x.calendarItem()
	x.perform(item, "create")
	changedItem := child(x.ok("save", edit(item, "done", true)), "item")
	for field, change := range (obj{"attendees": []any{obj{"user_id": "other"}}, "description": "notes", "recurrence": "RRULE", "attachments": []any{obj{}}, "location": obj{"address": "away"}, "is_exception": true, "event_organizer": obj{"user_id": "other"}, "has_more_attendee": true, "reminders": []any{obj{"minutes": 30}}, "summary": "different", "visibility": "public", "vchat": obj{"vc_type": "vc"}, "source": "foreign"}) {
		original := x.remote.current[field]
		x.remote.current[field] = change
		x.host.approve = true
		x.blocked("calendar.perform", x.job(changedItem, "remove"), "REMOTE_CHANGED")
		x.host.approve = true
		x.blocked("calendar.perform", x.job(changedItem, "update"), "REMOTE_CHANGED")
		x.remote.current[field] = original
	}
	if slices.Contains(x.remote.log, "delete") {
		t.Fatal("removed a changed event")
	}
}
func TestMissingOrCorruptJournalDoesNotAuthorise(t *testing.T) {
	x := testApp(t, "personal")
	item := x.calendarItem()
	x.perform(item, "create")
	path := x.e.bindingPath(x.e.space.items[str(item, "id")])
	if err := os.WriteFile(path, []byte("{}"), 0600); err != nil {
		t.Fatal(err)
	}
	x.blocked("calendar.perform", x.job(item, "create"), "UNCERTAIN")
	if len(x.remote.log) != 3 {
		t.Fatal("contacted provider after corruption")
	}
}
func TestICSExport(t *testing.T) {
	x := testApp(t, "personal")
	ordinary := x.save("task", obj{"quick": "只在本机"})
	x.blocked("calendar.export", ref(ordinary), "DENIED")
	title := strings.Repeat("测试日程🌙", 35) + "\\行,末;"
	capture := x.save("capture", obj{"body": "保密正文", "source": "private", "tags": []string{"标签"}})
	item := x.save("task", obj{"title": title, "sourceID": capture["id"], "plan": obj{"day": "2026-12-25", "endDay": "2026-12-27", "mode": "all_day"}})
	x.ok("calendar.export", ref(item))
	ics := string(x.host.exported)
	if !strings.HasSuffix(ics, "END:VCALENDAR\r\n") || strings.Contains(strings.ReplaceAll(ics, "\r\n", ""), "\n") {
		t.Fatal("invalid line endings")
	}
	for _, line := range strings.Split(ics, "\r\n") {
		if !utf8.ValidString(line) || len(line) > 75 {
			t.Fatal("invalid UTF-8 fold")
		}
	}
	unfolded := strings.ReplaceAll(ics, "\r\n ", "")
	for _, s := range []string{"DTSTART;VALUE=DATE:20261225", "DTEND;VALUE=DATE:20261228", "CLASS:PRIVATE", `\\行\,末\;`} {
		if !strings.Contains(unfolded, s) {
			t.Fatal("missing " + s)
		}
	}
	for _, s := range []string{"保密正文", "private", "标签", "QuickRing/快速收录", str(item, "id"), str(capture, "id")} {
		if strings.Contains(unfolded, s) {
			t.Fatal("unwanted export content")
		}
	}
	timed := x.save("task", obj{"quick": "23:30-01:00 跨天时段"})
	x.ok("calendar.export", ref(timed))
	if !strings.Contains(string(x.host.exported), "DTSTART:20261226T043000Z\r\nDTEND:20261226T060000Z") {
		t.Fatal("wrong UTC range")
	}
	if len(x.remote.log) != 0 {
		t.Fatal("ICS export contacted provider")
	}
	x.ok("space.choose", obj{"name": "example"})
	x.blocked("calendar.export", ref(timed), "EXAMPLE")
}
func TestCLIFiltersAndAllDay(t *testing.T) {
	x := testApp(t, "personal")
	l := x.e.calendar
	initial := l.run
	l.run = func(args []string, body obj) (obj, error) {
		data, err := initial(args, body)
		if args[0] == "auth" {
			child(child(data, "identities"), "user")["scope"] = "calendar:calendar:read"
		}
		return data, err
	}
	x.blocked("calendar.connect", obj{"service": "feishu"}, "FEISHU_LOGIN")
	if len(x.remote.log) != 0 {
		t.Fatal("read without required scopes")
	}
	l.run = initial
	x.selectCalendar()
	item := x.save("task", obj{"title": "三天", "plan": obj{"mode": "all_day", "day": "2026-12-25", "endDay": "2026-12-27"}})
	x.perform(item, "create")
	if str(child(x.remote.current, "end_time"), "date") != "2026-12-27" {
		t.Fatal("Feishu all-day end must be inclusive")
	}
}

package main

import (
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"
)

var (
	changed        = fail("REMOTE_CHANGED", "日历、归属或日程内容发生了变化，已停止。请先核对原日程。")
	uncertain      = fail("UNCERTAIN", "未能确认日历结果。不会自动补发，请先核对。")
	accountChanged = fail("ACCOUNT_CHANGED", "日历账号或写入权限变了，请重新连接并选择。")
	offline        = fail("OFFLINE", "未能读取远端日历，请检查网络和授权。")
	missingCLI     = fail("FEISHU_CLI", "请按 Windows 使用说明安装已校验的官方 lark-cli 并登录。")
	loginRequired  = fail("FEISHU_LOGIN", "请先按 Windows 使用说明在官方 lark-cli 中登录飞书并授予日历权限。")
)

type destination struct{ ID, Account, Label, AccountLabel string }

func (d destination) key() string { return fingerprint("feishu", d.Account, d.ID) }
func (d destination) brief() obj {
	return obj{"service": "feishu", "key": d.key(), "label": d.Label, "account": d.AccountLabel, "connected": true}
}

type event struct {
	Title, Mode, Day, EndDay, Zone string
	Start, End                     int64
}

func eventFor(r *entry) event {
	p := r.Time.Plan
	v := event{Title: r.Title, Mode: p.Mode, Day: p.Day, EndDay: p.EndDay, Zone: p.Zone}
	if r.Done && !strings.HasPrefix(v.Title, "✓ ") {
		v.Title = "✓ " + v.Title
	}
	if p.Mode == "timed" {
		v.Start = r.Time.Start.Unix()
		v.End = r.Time.End.Unix()
	}
	return v
}
func cleanLabel(s string) bool {
	return validText(s, 250, false, false) && strings.IndexFunc(s, func(r rune) bool { return unicode.IsControl(r) || unicode.Is(unicode.Bidi_Control, r) }) < 0
}
func (v event) eligible() bool {
	if !cleanLabel(v.Title) || v.Day > v.EndDay {
		return false
	}
	if _, err := day(v.Day); err != nil {
		return false
	}
	if _, err := shift(v.EndDay, 1); err != nil {
		return false
	}
	if v.Mode == "all_day" {
		return v.Start == 0 && v.End == 0 && v.Zone == ""
	}
	z, err := zoneName(v.Zone)
	return err == nil && v.Mode == "timed" && v.End > v.Start && time.Unix(v.Start, 0).In(z).Format(time.DateOnly) == v.Day && time.Unix(v.End, 0).In(z).Format(time.DateOnly) == v.EndDay
}
func (v event) period() string {
	if v.Mode == "all_day" {
		if v.Day == v.EndDay {
			return v.Day + " 全天"
		}
		return v.Day + " 至 " + v.EndDay + " 全天（含结束日）"
	}
	if v.Mode != "timed" {
		return "普通待办，仅本地"
	}
	z, err := zoneName(v.Zone)
	if err != nil {
		return "时区无效"
	}
	a, b := time.Unix(v.Start, 0).In(z), time.Unix(v.End, 0).In(z)
	end := b.Format("15:04")
	if v.Day != v.EndDay {
		end = v.EndDay + " " + end
	}
	offset := a.Format("UTC-07:00")
	if last := b.Format("UTC-07:00"); last != offset {
		offset += " → " + last
	}
	return a.Format("2006-01-02 15:04") + " – " + end + " · " + v.Zone + " (" + offset + ")"
}

// RFC 5545 folds lines by octets, never splitting UTF-8. Keep this allowlist
// independent of the Markdown record to avoid including tags or local paths.
func ical(v event, id string, now time.Time) ([]byte, error) {
	if !v.eligible() {
		return nil, denied
	}
	const utc = "20060102T150405Z"
	title := strings.NewReplacer("\\", "\\\\", ";", "\\;", ",", "\\,").Replace(v.Title)
	lines := []string{"BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//QuickRing//Windows//ZH", "CALSCALE:GREGORIAN", "BEGIN:VEVENT", "UID:" + fingerprint("ics", id) + "@quickring.invalid", "DTSTAMP:" + now.UTC().Format(utc), "SUMMARY:" + title, "CLASS:PRIVATE"}
	if v.Mode == "timed" {
		lines = append(lines, "DTSTART:"+time.Unix(v.Start, 0).UTC().Format(utc), "DTEND:"+time.Unix(v.End, 0).UTC().Format(utc))
	} else {
		next, _ := shift(v.EndDay, 1)
		lines = append(lines, "DTSTART;VALUE=DATE:"+strings.ReplaceAll(v.Day, "-", ""), "DTEND;VALUE=DATE:"+strings.ReplaceAll(next, "-", ""))
	}
	var out strings.Builder
	for _, line := range append(lines, "END:VEVENT", "END:VCALENDAR") {
		n := 0
		for _, r := range line {
			l := utf8.RuneLen(r)
			if n+l > 75 {
				out.WriteString("\r\n ")
				n = 1
			}
			out.WriteRune(r)
			n += l
		}
		out.WriteString("\r\n")
	}
	return []byte(out.String()), nil
}

// The journal lives on this PC. Synced Markdown never grants remote authority.
type binding struct {
	ID, Marker, Revision, Pending string
	Sent, Requested               event
}

func (b binding) action(v event) string {
	switch {
	case b.Pending != "":
		return "check"
	case !v.eligible():
		return "local"
	case b.ID == "":
		return "create"
	case b.Sent == v:
		return "same"
	default:
		return "update"
	}
}
func (e *engine) bindingPath(r *entry) string {
	return filepath.Join(e.space.base, "Calendar", fingerprint(e.config.Target.key(), r.ID)+".json")
}
func (e *engine) binding(r *entry) (binding, error) {
	var b binding
	path := e.bindingPath(r)
	if _, err := directory(filepath.Dir(path), true); err != nil {
		return b, err
	}
	raw, err := readFile(path, 1<<16)
	if errors.Is(err, fs.ErrNotExist) {
		return b, nil
	}
	if err != nil || decodeStrict(raw, &b) != nil || !uuidPattern.MatchString(b.Marker) {
		return b, uncertain
	}
	if b.Pending != "" && (!has("create update remove", b.Pending) || !b.Requested.eligible()) {
		return b, uncertain
	}
	if b.Pending == "create" {
		if b.ID != "" {
			return b, uncertain
		}
	} else if !remoteID(b.ID) || b.Revision == "" || !b.Sent.eligible() {
		return b, uncertain
	}
	return b, nil
}
func (e *engine) calendarRecord(q obj) (*entry, error) {
	w := e.space
	if w == nil || w.name == "example" {
		return nil, fail("EXAMPLE", "示例空间不允许发送日程。")
	}
	if w.disconnected {
		return nil, shareUnavailable
	}
	if err := w.refresh(e.clock, false, true); err != nil {
		return nil, err
	}
	r, err := w.item(q, true)
	if err != nil {
		return nil, err
	}
	if w.root.Network != "" {
		if _, err := w.verified(r); err != nil {
			return nil, err
		}
	}
	if r.Kind != "task" {
		return nil, denied
	}
	return r, nil
}
func (e *engine) calendarRequest(q obj) (obj, error) {
	op := str(q, "op")
	if !has("calendar.info calendar.export", op) && str(q, "service") != "feishu" {
		return nil, denied
	}
	s := e.config
	switch op {
	case "calendar.connect":
		e.choices = nil
		options, err := e.calendar.list()
		if err != nil {
			return nil, err
		}
		if len(options) == 0 {
			return nil, fail("EMPTY", "没有找到可写的飞书日历。")
		}
		e.choices = options
		result := []obj{}
		for _, o := range options {
			result = append(result, o.brief())
		}
		return obj{"choices": result}, nil
	case "calendar.select":
		for _, o := range e.choices {
			if o.key() == str(q, "key") {
				s.Target = &o
				e.choices = nil
				return obj{}, e.setConfig(s)
			}
		}
		return nil, accountChanged
	case "calendar.disconnect":
		s.Target = nil
		e.choices = nil
		return obj{}, e.setConfig(s)
	}
	choice := obj{"service": "feishu", "connected": false, "label": "飞书"}
	if s.Target != nil {
		choice = s.Target.brief()
	}
	info := obj{"targets": []obj{choice}}
	if op == "calendar.info" && q["id"] == nil {
		return info, nil
	}
	r, err := e.calendarRecord(q)
	if err != nil {
		return nil, err
	}
	v := eventFor(r)
	if op == "calendar.export" {
		data, err := ical(v, r.ID, e.now())
		if err != nil {
			return nil, err
		}
		saved, err := e.host.export(data)
		return obj{"completed": saved, "cancelled": !saved}, err
	}
	var b binding
	if s.Target != nil {
		b, err = e.binding(r)
		if err != nil {
			return nil, err
		}
		choice["action"], choice["pending"], choice["bound"] = b.action(v), b.Pending != "", b.ID != ""
		if b.ID != "" {
			choice["lastTitle"], choice["lastPeriod"] = b.Sent.Title, b.Sent.period()
		}
	}
	if op == "calendar.info" {
		info["title"], info["period"], info["eligible"] = v.Title, v.period(), v.eligible()
		return info, nil
	}
	if op != "calendar.perform" || s.Target == nil || str(q, "key") != s.Target.key() {
		return nil, accountChanged
	}
	action := str(q, "action")
	switch action {
	case "create", "update":
		if b.action(v) != action {
			return nil, changed
		}
	case "remove":
		if b.ID == "" || b.Pending != "" {
			return nil, changed
		}
		v = b.Sent
	case "check":
		if b.Pending == "" {
			return nil, changed
		}
		v = b.Requested
	default:
		return nil, denied
	}
	target := *s.Target
	title := map[string]string{"create": "创建", "update": "更新", "remove": "撤销", "check": "只读核对"}[action] + "飞书日程"
	detail := fmt.Sprintf("%s / %s\n\n%s\n%s", target.AccountLabel, target.Label, v.Title, v.period())
	if action == "update" {
		detail += "\n\n上次发送\n" + b.Sent.Title + "\n" + b.Sent.period()
	}
	if action == "check" {
		detail += "\n\n只读取相关日程，不会补发。"
	} else {
		detail += "\n\n仅此一条。正文、来源、标签不会上传。"
	}
	if !e.host.confirm(title+"？", detail) {
		return obj{"cancelled": true}, nil
	}
	options, err := e.calendar.list()
	if err != nil {
		return nil, err
	}
	if !slices.Contains(options, target) {
		return nil, accountChanged
	}
	var completed binding
	if action == "check" {
		completed, err = e.calendar.check(target, b)
	} else {
		// Verify the old event before writing the intent so a failed GET does
		// not make a known, unsent operation look ambiguous.
		if action != "create" {
			if err := e.calendar.verify(target, b); err != nil {
				return nil, err
			}
		}
		if _, err = e.calendarRecord(q); err != nil {
			return nil, err
		}
		if current, err := e.binding(r); err != nil || current != b {
			return nil, changed
		}
		if b.Marker == "" {
			b.Marker = uuid()
		}
		b.Pending, b.Requested = action, v
		if err = writeFile(e.bindingPath(r), []byte(jsonText(b)), action != "create"); err != nil {
			return nil, err
		}
		completed, err = e.calendar.apply(target, b)
		if err != nil {
			return nil, uncertain
		}
	}
	if err != nil {
		return nil, err
	}
	if current, err := e.binding(r); err != nil || current != b {
		return nil, uncertain
	}
	if completed.ID == "" {
		err = os.Remove(e.bindingPath(r))
	} else {
		err = writeFile(e.bindingPath(r), []byte(jsonText(completed)), true)
	}
	if err != nil {
		return nil, uncertain
	}
	return obj{"completed": true}, nil
}

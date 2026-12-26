package main

import (
	"encoding/json"
	"net/url"
	"path/filepath"
	"strconv"
	"strings"
	"unicode"
	"unicode/utf8"
)

var folders = map[string]string{"task": "待办", "capture": "快速收录", "favorite": "收藏", "skill": "调度提示词"}

type entry struct {
	ID, Kind, Title, Created, CreatedDay, Operation string
	Body, Source, SourceID, Completed, Format       string
	Tags, Aliases                                   []string
	Urgent, Done, Pinned, Builtin                   bool
	Time                                            span
	File, Version                                   string
	Order                                           int
}

func (r *entry) brief() obj {
	o := obj{"id": r.ID, "kind": r.Kind, "version": r.Version, "title": r.Title}
	if r.Kind == "skill" {
		o["builtIn"] = r.Builtin
		return o
	}
	o["tags"] = append([]string{}, r.Tags...)
	o["created"] = r.Created
	o["createdDay"] = r.CreatedDay
	if r.Kind == "task" {
		o["plan"] = r.Time.Plan
		o["urgent"] = r.Urgent
		o["done"] = r.Done
		o["completed"] = r.Completed
		o["sourceID"] = r.SourceID
	}
	if r.Kind == "favorite" {
		o["format"] = r.Format
		o["pinned"] = r.Pinned
	}
	return o
}
func clean(items []string, tags bool) ([]string, error) {
	if len(items) > 32 {
		return nil, fail("LIMIT", "标签或别名不能超过 32 个。")
	}
	out := []string{}
	seen := map[string]bool{}
	for _, s := range items {
		s = strings.TrimSpace(s)
		if tags {
			s = strings.TrimLeft(s, "#＃")
			if strings.HasPrefix(strings.ToLower(s), "quickring/") {
				s = s[10:]
			}
			if strings.ContainsAny(s, "#＃") || strings.IndexFunc(s, unicode.IsSpace) >= 0 {
				return nil, fail("TAG", "标签中不能有空格或 #。")
			}
		}
		if s == "" || seen[strings.ToLower(s)] {
			continue
		}
		if !validText(s, 80, false, false) {
			return nil, invalid
		}
		seen[strings.ToLower(s)] = true
		out = append(out, s)
	}
	return out, nil
}
func webAddress(raw string) (string, error) {
	bad := fail("URL", "请输入完整的 http 或 https 网址，不要包含登录密码。")
	s := strings.TrimSpace(raw)
	u, err := url.Parse(s)
	if err != nil || u.Hostname() == "" || u.User != nil || u.Opaque != "" || !has("http https", u.Scheme) || strings.Contains(s, `\`) || strings.IndexFunc(s, unicode.IsControl) >= 0 {
		return "", bad
	}
	u.Host = strings.ToLower(u.Host)
	if u.Port() != "" {
		n, err := strconv.Atoi(u.Port())
		if err != nil || n > 65535 || n == 0 {
			return "", bad
		}
		if (n == 443 && u.Scheme == "https") || (n == 80 && u.Scheme == "http") {
			u.Host = strings.TrimSuffix(u.Host, ":"+u.Port())
		}
	}
	if u.Path == "" {
		u.Path = "/"
	}
	return u.String(), nil
}

const fieldOrder = "qr_schema qr_kind qr_id qr_title qr_created qr_created_at qr_operation tags qr_aliases qr_source qr_source_id qr_schedule qr_date qr_end_date qr_time qr_end_time qr_timezone qr_start_offset qr_end_offset qr_urgent qr_done qr_completed qr_format qr_pinned"

func (r *entry) fields(foreign []string) map[string]string {
	out := map[string]string{"qr_schema": "1", "qr_kind": jsonText(folders[r.Kind]), "qr_id": jsonText(r.ID), "qr_title": jsonText(r.Title), "qr_created": r.CreatedDay, "qr_created_at": jsonText(r.Created), "qr_operation": jsonText(r.Operation)}
	tags := append([]string{}, foreign...)
	for _, s := range r.Tags {
		tags = append(tags, "QuickRing/"+s)
	}
	if len(tags) > 0 {
		out["tags"] = jsonText(tags)
	}
	if len(r.Aliases) > 0 {
		out["qr_aliases"] = jsonText(r.Aliases)
	}
	if r.Source != "" {
		out["qr_source"] = jsonText(r.Source)
	}
	if r.SourceID != "" {
		out["qr_source_id"] = jsonText(r.SourceID)
	}
	if r.Kind == "task" {
		p := r.Time.Plan
		out["qr_schedule"] = jsonText(p.Mode)
		out["qr_date"] = p.Day
		if p.EndDay != "" {
			out["qr_end_date"] = p.EndDay
		}
		if p.Mode == "timed" {
			out["qr_time"] = jsonText(p.Start)
			out["qr_end_time"] = jsonText(p.End)
			out["qr_timezone"] = jsonText(p.Zone)
			if p.StartOffset != "" {
				out["qr_start_offset"] = jsonText(p.StartOffset)
			}
			if p.EndOffset != "" {
				out["qr_end_offset"] = jsonText(p.EndOffset)
			}
		}
		out["qr_urgent"] = jsonText(r.Urgent)
		out["qr_done"] = jsonText(r.Done)
		if r.Done && r.Completed != "" {
			out["qr_completed"] = r.Completed
		}
	}
	if r.Kind == "favorite" {
		out["qr_format"] = jsonText(r.Format)
		out["qr_pinned"] = jsonText(r.Pinned)
	}
	return out
}
func (r *entry) encode() []byte {
	fields := r.fields(nil)
	lines := []string{"---"}
	for _, key := range strings.Fields(fieldOrder) {
		if val, ok := fields[key]; ok {
			lines = append(lines, key+": "+val)
		}
	}
	if r.Kind == "task" {
		lines = append(lines, "qr_calendar_targets: []")
	}
	return []byte(strings.Join(lines, "\n") + "\n---\n" + r.Body)
}

// Parse a narrow, round-trippable subset of Obsidian properties. Preserve
// unknown lines verbatim. No property, including qr_calendar_targets, is consent.
type document struct {
	prefix, eol, body string
	lines             []string
	pos               map[string]int
	comments          map[int]string
	children          map[string][]int
	values            map[string]string
	arrays            map[string][]string
	foreign           []string
}

func scalar(raw string) (string, error) {
	if strings.HasPrefix(raw, `"`) {
		var s string
		if json.Unmarshal([]byte(raw), &s) != nil || strings.ContainsAny(s, "\r\n\x00") {
			return "", invalid
		}
		return s, nil
	}
	if strings.HasPrefix(raw, "'") && strings.HasSuffix(raw, "'") && len(raw) > 1 {
		return strings.ReplaceAll(raw[1:len(raw)-1], "''", "'"), nil
	}
	if raw != "" && (strings.ContainsRune("[{}]&*!|>%@'", rune(raw[0])) || strings.Contains(raw, ": ")) {
		return "", invalid
	}
	return raw, nil
}
func peelComment(s string) (string, string) {
	var quote rune
	escape := false
	space := true
	for i, r := range s {
		if escape {
			escape = false
			continue
		}
		if quote == '"' && r == '\\' {
			escape = true
			continue
		}
		if quote == 0 && space && r == '#' {
			return strings.TrimSpace(s[:i]), s[i:]
		}
		if r == '"' || r == '\'' {
			if quote == 0 {
				quote = r
			} else if quote == r {
				quote = 0
			}
		}
		space = unicode.IsSpace(r)
	}
	return strings.TrimSpace(s), ""
}
func parseDoc(b []byte) (*document, error) {
	if !utf8.Valid(b) || len(b) > 2<<20 || strings.IndexByte(string(b), 0) >= 0 {
		return nil, invalid
	}
	raw := string(b)
	s := strings.TrimPrefix(raw, "\ufeff")
	eol := "\n"
	if strings.HasPrefix(s, "---\r\n") {
		eol = "\r\n"
	}
	if !strings.HasPrefix(s, "---"+eol) {
		return nil, invalid
	}
	start := 3 + len(eol)
	end := strings.Index(s, eol+"---"+eol)
	if end <= start || end > 65536 {
		return nil, invalid
	}
	doc := &document{prefix: raw[:len(raw)-len(s)+start], eol: eol, body: s[end+3+2*len(eol):], lines: strings.Split(s[start:end], eol), pos: map[string]int{}, comments: map[int]string{}, children: map[string][]int{}, values: map[string]string{}, arrays: map[string][]string{}}
	key := ""
	block := false
	for n, line := range doc.lines {
		if strings.ContainsAny(line, "\r\n") {
			return nil, invalid
		}
		trimmed := strings.TrimSpace(line)
		if trimmed == "" || strings.HasPrefix(trimmed, "#") {
			continue
		}
		if strings.HasPrefix(line, " ") || strings.HasPrefix(line, "\t") || strings.HasPrefix(line, "- ") {
			if key == "" {
				return nil, invalid
			}
			if !has(fieldOrder, key) {
				continue
			}
			if !block || !strings.HasPrefix(trimmed, "- ") {
				return nil, invalid
			}
			item, comment := peelComment(trimmed[2:])
			value, err := scalar(item)
			if err != nil {
				return nil, err
			}
			doc.arrays[key] = append(doc.arrays[key], value)
			doc.children[key] = append(doc.children[key], n)
			doc.comments[n] = comment
			continue
		}
		var value string
		var ok bool
		key, value, ok = strings.Cut(line, ":")
		if !ok || key == "" || strings.TrimSpace(key) != key || strings.ContainsAny(key, `'"{}[]!&*|?`) || key == "<<" {
			return nil, invalid
		}
		if _, seen := doc.pos[key]; seen {
			return nil, invalid
		}
		doc.pos[key] = n
		block = false
		if !has(fieldOrder, key) {
			continue
		}
		value, doc.comments[n] = peelComment(value)
		if has("tags qr_aliases", key) {
			if value == "" {
				block = true
				continue
			}
			var parts []string
			if !strings.HasPrefix(value, "[") || !strings.HasSuffix(value, "]") {
				return nil, invalid
			}
			if json.Unmarshal([]byte(value), &parts) != nil {
				if strings.ContainsAny(value, `'"`) {
					return nil, invalid
				}
				parts = nil
				for _, p := range strings.Split(value[1:len(value)-1], ",") {
					token, err := scalar(strings.TrimSpace(p))
					if err != nil {
						return nil, err
					}
					parts = append(parts, token)
				}
			}
			doc.arrays[key] = parts
		} else if has("qr_urgent qr_done qr_pinned", key) {
			v := strings.ToLower(value)
			if v != "true" && v != "false" {
				return nil, invalid
			}
			doc.values[key] = v
		} else {
			v, err := scalar(value)
			if err != nil {
				return nil, err
			}
			doc.values[key] = v
		}
	}
	for _, s := range doc.arrays["tags"] {
		if !strings.HasPrefix(strings.ToLower(s), "quickring/") {
			doc.foreign = append(doc.foreign, s)
		}
	}
	return doc, nil
}
func (d *document) patch(before, after *entry) []byte {
	old, next := before.fields(d.foreign), after.fields(d.foreign)
	lines := append([]string{}, d.lines...)
	remove := map[int]bool{}
	for _, k := range strings.Fields(fieldOrder) {
		if old[k] == next[k] {
			continue
		}
		text := ""
		if v, ok := next[k]; ok {
			text = k + ": " + v
		}
		if n, ok := d.pos[k]; ok {
			if comment := d.comments[n]; comment != "" {
				text = strings.TrimSpace(text + " " + comment)
			}
			lines[n] = text
			remove[n] = text == ""
			for _, i := range d.children[k] {
				lines[i] = d.comments[i]
				remove[i] = lines[i] == ""
			}
		} else if text != "" {
			lines = append(lines, text)
		}
	}
	kept := []string{}
	for i, s := range lines {
		if !remove[i] {
			kept = append(kept, s)
		}
	}
	body := d.body
	if strings.ReplaceAll(body, "\r\n", "\n") != strings.ReplaceAll(after.Body, "\r\n", "\n") {
		body = strings.ReplaceAll(strings.ReplaceAll(after.Body, "\r\n", "\n"), "\n", d.eol)
	}
	return []byte(d.prefix + strings.Join(kept, d.eol) + d.eol + "---" + d.eol + body)
}
func decodeEntry(b []byte, kind, name string, c clock) (*entry, error) {
	r := &entry{Kind: kind, File: name, Version: digest(b), Title: strings.TrimSuffix(name, filepath.Ext(name))}
	if kind == "skill" {
		if !utf8.Valid(b) || len(b) > 2<<20 || strings.IndexByte(string(b), 0) >= 0 {
			return nil, invalid
		}
		r.ID = "s-" + digest([]byte(name))
		r.Order = 1<<31 - 1
		r.Body = strings.TrimPrefix(string(b), "\ufeff")
		if strings.HasPrefix(r.Body, "---\n") || strings.HasPrefix(r.Body, "---\r\n") {
			d, err := parseDoc(b)
			if err != nil {
				return nil, err
			}
			if k := d.values["qr_kind"]; k != "" && k != folders[kind] {
				return nil, invalid
			}
			if i, ok := d.pos["qr_order"]; ok {
				raw, _ := peelComment(strings.TrimPrefix(d.lines[i], "qr_order:"))
				r.Order, err = strconv.Atoi(raw)
				if err != nil {
					return nil, invalid
				}
			}
			r.Body = d.body
		}
		if strings.TrimSpace(r.Body) == "" {
			return nil, invalid
		}
		return r, nil
	}
	d, err := parseDoc(b)
	if err != nil {
		return nil, err
	}
	v := d.values
	r.ID = strings.ToLower(v["qr_id"])
	if !uuidPattern.MatchString(r.ID) || v["qr_kind"] != folders[kind] || (v["qr_schema"] != "" && v["qr_schema"] != "1") {
		return nil, invalid
	}
	if v["qr_title"] != "" {
		r.Title = v["qr_title"]
	}
	if !validText(r.Title, 240, false, false) {
		return nil, invalid
	}
	r.CreatedDay = v["qr_created"]
	if r.CreatedDay == "" {
		r.CreatedDay = v["qr_date"]
	}
	if r.CreatedDay == "" {
		r.CreatedDay = "1970-01-01"
	}
	if _, err := day(r.CreatedDay); err != nil {
		return nil, invalid
	}
	r.Created = v["qr_created_at"]
	if r.Created == "" {
		r.Created = r.CreatedDay + "T00:00:00.000Z"
	}
	r.Operation = v["qr_operation"]
	r.Source = v["qr_source"]
	r.SourceID = v["qr_source_id"]
	r.Body = d.body
	var tags []string
	for _, s := range d.arrays["tags"] {
		if strings.HasPrefix(strings.ToLower(s), "quickring/") {
			tags = append(tags, s)
		}
	}
	r.Tags, err = clean(tags, true)
	if err != nil {
		return nil, err
	}
	r.Aliases, err = clean(d.arrays["qr_aliases"], false)
	if err != nil {
		return nil, err
	}
	switch kind {
	case "task":
		p := plan{v["qr_schedule"], v["qr_date"], v["qr_time"], v["qr_end_date"], v["qr_end_time"], v["qr_timezone"], v["qr_start_offset"], v["qr_end_offset"]}
		if p.Mode == "" {
			p.Mode = "task"
		}
		if p.Mode == "task" && (p.Start != "" || p.End != "" || p.EndDay != "") || p.Mode == "all_day" && (p.Start != "" || p.End != "") {
			return nil, invalid
		}
		r.Time, err = c.resolve(p, 0)
		if err != nil {
			return nil, err
		}
		r.Done = v["qr_done"] == "true"
		r.Urgent = v["qr_urgent"] == "true"
		r.Completed = v["qr_completed"]
		if r.Completed != "" {
			if _, err := day(r.Completed); err != nil {
				return nil, err
			}
		}
	case "favorite":
		r.Pinned = v["qr_pinned"] == "true"
		r.Format = v["qr_format"]
		if !has("文档 网页", r.Format) {
			return nil, invalid
		}
		if r.Format == "网页" {
			if _, err := webAddress(r.Source); err != nil {
				return nil, err
			}
		}
	case "capture":
	default:
		return nil, invalid
	}
	return r, nil
}

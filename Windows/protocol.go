// QuickRing uses the same versioned request shapes as the Mac host. The page
// cannot supply a file destination, CLI arguments or raw calendar payloads.
package main

import (
	"bytes"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"regexp"
	"slices"
	"strings"
	"unicode/utf8"
)

type obj = map[string]any
type problem struct {
	Code    string `json:"code"`
	Message string `json:"message"`
	Info    obj    `json:"info,omitempty"`
}

func (p *problem) Error() string   { return p.Message }
func fail(code, text string) error { return &problem{code, text, nil} }

var (
	denied      = fail("DENIED", "指令或参数无效，未进行操作。")
	invalid     = fail("FORMAT", "无法安全读取或修改这个文件，原文已保留。")
	conflict    = fail("CONFLICT", "记录已经变化，请重新载入或保留草稿。")
	lost        = fail("VAULT_MISSING", "目录已移动、被替换或无法访问，请重新选择。")
	uuidPattern = regexp.MustCompile(`^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$`)
)

func uuid() string {
	var b [16]byte
	rand.Read(b[:])
	b[6] = b[6]&15 | 64
	b[8] = b[8]&63 | 128
	return fmt.Sprintf("%x-%x-%x-%x-%x", b[:4], b[4:6], b[6:8], b[8:10], b[10:])
}
func digest(b []byte) string             { s := sha256.Sum256(b); return hex.EncodeToString(s[:]) }
func fingerprint(parts ...string) string { return digest([]byte(strings.Join(parts, "\x00"))) }
func str(o obj, key string) string       { s, _ := o[key].(string); return s }
func yes(o obj, key string) bool         { b, _ := o[key].(bool); return b }
func number(o obj, key string, fallback int) int {
	switch v := o[key].(type) {
	case int:
		return v
	case float64:
		return int(v)
	}
	return fallback
}
func list(o obj, key string) []string {
	out := []string{}
	switch a := o[key].(type) {
	case []string:
		return slices.Clone(a)
	case []any:
		for _, i := range a {
			if s, ok := i.(string); ok {
				out = append(out, s)
			}
		}
	}
	return out
}
func jsonText(v any) string      { b, _ := json.Marshal(v); return string(b) }
func has(options, s string) bool { return slices.Contains(strings.Fields(options), s) }
func validText(s string, max int, empty, multi bool) bool {
	return (empty || strings.TrimSpace(s) != "") && utf8.ValidString(s) && utf8.RuneCountInString(s) <= max && !strings.ContainsRune(s, 0) && (multi || !strings.ContainsAny(s, "\r\n\u2028\u2029"))
}

var operations = map[string]string{
	"boot": "", "status": "", "ready": "", "close": "", "quit": "", "pick": "", "rescan": "",
	"space.choose": "name", "prefs.set": "key value", "draft.set": "key value",
	"day.shift": "day days", "task.default": "day", "task.preview": "quick day plan startOffset endOffset moveTo duration",
	"tasks": "day review", "list": "scope query filter limit offset tags", "detail": "id visit", "history.clear": "id",
	"folder": "skills versions", "vault.pick": "", "vault.unlink": "", "vault.note": "id version", "vault.refresh": "", "vault.probe": "",
	"calendar.info": "id version", "calendar.connect": "service", "calendar.disconnect": "service", "calendar.select": "service key",
	"calendar.perform": "id version key service action", "calendar.export": "id version",
	"copy": "id version body", "open": "id version", "trash": "id version", "restore": "id version",
}

func request(payload string) (obj, error) {
	if len(payload) > 1<<20 || !utf8.ValidString(payload) {
		return nil, denied
	}
	var q obj
	if json.Unmarshal([]byte(payload), &q) != nil || q["v"] != float64(1) {
		return nil, denied
	}
	op := str(q, "op")
	fields, ok := operations[op]
	if op == "save" {
		kind, action := str(q, "kind"), str(q, "action")
		fields = "requestId kind action "
		if action != "create" {
			fields += "id version "
		}
		switch kind + "." + action {
		case "task.done", "task.urgent", "favorite.pin":
			if _, ok := q["value"].(bool); !ok {
				return nil, denied
			}
			fields += "value"
		case "task.move":
			fields += "to"
		case "favorite.merge":
			fields += "tags"
			if q["tags"] == nil {
				return nil, denied
			}
		case "task.create", "task.edit":
			fields += "tags "
			if action == "create" {
				fields += "sourceID "
			}
			if q["quick"] != nil {
				fields += "day quick urgent startOffset endOffset"
			} else {
				fields += "plan title urgent"
				if q["plan"] == nil || q["title"] == nil {
					return nil, denied
				}
			}
		case "capture.create", "capture.edit":
			fields += "body tags source"
			if q["body"] == nil {
				return nil, denied
			}
		case "favorite.create", "favorite.edit":
			fields += "format title source tags aliases body"
			if !has("文档 网页", str(q, "format")) {
				return nil, denied
			}
		default:
			return nil, denied
		}
	} else if !ok {
		return nil, denied
	}
	for k, v := range q {
		if !has("op v space "+fields, k) {
			return nil, denied
		}
		switch k {
		case "v":
		case "plan":
			p, ok := v.(obj)
			if !ok || p["mode"] == nil || p["day"] == nil {
				return nil, denied
			}
			for f, val := range p {
				if _, ok := val.(string); !ok || !has("mode day start endDay end zone startOffset endOffset", f) {
					return nil, denied
				}
			}
		case "tags", "aliases":
			arr, ok := v.([]any)
			if !ok {
				return nil, denied
			}
			for _, val := range arr {
				if _, ok := val.(string); !ok {
					return nil, denied
				}
			}
		case "review", "urgent", "skills", "versions", "visit":
			if _, ok := v.(bool); !ok {
				return nil, denied
			}
		case "value", "body":
			_, b := v.(bool)
			_, s := v.(string)
			if !(b && (op == "copy" || op == "prefs.set" || op == "save" && k == "value") || s && (op == "save" && k == "body" || op == "prefs.set" || op == "draft.set")) {
				return nil, denied
			}
		case "days", "limit", "offset", "duration":
			n, ok := v.(float64)
			if !ok || n != float64(int32(n)) {
				return nil, denied
			}
		default:
			if s, ok := v.(string); !ok || strings.ContainsRune(s, 0) {
				return nil, denied
			}
		}
	}
	if op == "draft.set" && q["value"] == nil || op == "history.clear" && q["id"] != nil && str(q, "id") == "" {
		return nil, denied
	}
	return q, nil
}

func failure(err error) string {
	var p *problem
	if !errors.As(err, &p) {
		p = &problem{"IO", "本地操作未完成，请检查目录权限、可用空间或文件占用。", nil}
	}
	return jsonText(obj{"ok": false, "code": p.Code, "message": p.Message, "info": p.Info})
}
func (e *engine) handle(payload string) string {
	q, err := request(payload)
	if err != nil {
		return failure(err)
	}
	data, err := e.execute(q)
	if err != nil {
		return failure(err)
	}
	if data == nil {
		data = obj{}
	}
	return jsonText(obj{"ok": true, "data": data, "meta": e.meta()})
}
func decodeStrict(raw []byte, dest any) error {
	if !json.Valid(raw) {
		return invalid
	}
	d := json.NewDecoder(bytes.NewReader(raw))
	d.DisallowUnknownFields()
	return d.Decode(dest)
}

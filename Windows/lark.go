package main

import (
	"strconv"
	"strings"
)

type lark struct {
	run    func(args []string, body obj) (obj, error)
	userID string
}

const calendarScopes = "calendar:calendar:read calendar:calendar.event:read calendar:calendar.event:create calendar:calendar.event:update calendar:calendar.event:delete"

func child(o obj, k string) obj      { v, _ := o[k].(obj); return v }
func children(o obj, k string) []any { v, _ := o[k].([]any); return v }
func remoteID(v string) bool {
	return validText(v, 512, false, false) && !strings.HasPrefix(v, "-") && !strings.ContainsAny(v, " \t/\\?#")
}
func (l *lark) list() ([]destination, error) {
	if l == nil || l.run == nil {
		return nil, missingCLI
	}
	status, err := l.run([]string{"auth", "status"}, nil)
	if err != nil {
		return nil, err
	}
	u := child(child(status, "identities"), "user")
	uid, app := str(u, "openId"), str(status, "appId")
	if !yes(u, "available") || str(status, "brand") != "feishu" || !remoteID(uid) || !remoteID(app) {
		return nil, loginRequired
	}
	scopes := strings.ReplaceAll(str(u, "scope"), ",", " ")
	for _, scope := range strings.Fields(calendarScopes) {
		if !has(scopes, scope) {
			return nil, loginRequired
		}
	}
	account := fingerprint(app, uid)
	name := str(u, "userName")
	if !cleanLabel(name) {
		name = "飞书个人账号"
	}
	l.userID = uid
	var out []destination
	cursor := ""
	for page := 0; page < 10; page++ {
		args := []string{"calendar", "calendars", "list", "--as", "user", "--page-size", "500"}
		if cursor != "" {
			args = append(args, "--page-token", cursor)
		}
		data, err := l.run(args, nil)
		if err != nil {
			return nil, err
		}
		calendars := children(data, "calendar_list")
		if calendars == nil {
			return nil, offline
		}
		for _, v := range calendars {
			item, _ := v.(obj)
			id := str(item, "calendar_id")
			if !remoteID(id) || yes(item, "is_deleted") || yes(item, "is_third_party") || !has("writer owner", str(item, "role")) {
				continue
			}
			label := str(item, "summary")
			if label == "" {
				label = "飞书主日历"
			}
			if !cleanLabel(label) {
				continue
			}
			out = append(out, destination{id, account, label, name})
		}
		next := str(data, "page_token")
		if !yes(data, "has_more") {
			break
		}
		if !validText(next, 8192, false, false) || next == cursor || strings.HasPrefix(next, "-") {
			return nil, offline
		}
		cursor = next
	}
	return out, nil
}

func decimal(v int64) string { return strconv.FormatInt(v, 10) }
func (v event) fields(marker string) obj {
	endpoint := func(day string, second int64) obj {
		if v.Mode == "all_day" {
			return obj{"date": day}
		}
		return obj{"timestamp": decimal(second), "timezone": v.Zone}
	}
	data := obj{"summary": v.Title, "start_time": endpoint(v.Day, v.Start), "end_time": endpoint(v.EndDay, v.End), "need_notification": false, "reminders": []any{}}
	if marker != "" {
		data["source"] = "QuickRing-" + marker
		data["visibility"] = "private"
		data["vchat"] = obj{"vc_type": "no_meeting"}
	}
	return data
}
func (v event) matches(item obj) bool {
	match := func(field, key string, stamp int64) bool {
		point := child(item, field)
		if v.Mode == "all_day" {
			return str(point, "date") == key
		}
		return str(point, "timestamp") == decimal(stamp) && (point["timezone"] == nil || str(point, "timezone") == v.Zone)
	}
	return str(item, "summary") == v.Title && match("start_time", v.Day, v.Start) && match("end_time", v.EndDay, v.End)
}
func (l *lark) call(op string, d destination, b binding) (obj, error) {
	args := []string{"calendar", "events", op, "--as", "user", "--calendar-id", d.ID}
	marker := ""
	if op == "create" {
		marker = b.Marker
		args = append(args, "--idempotency-key", marker)
	} else {
		if !remoteID(b.ID) {
			return nil, changed
		}
		args = append(args, "--event-id", b.ID)
	}
	if op == "delete" {
		args = append(args, "--need-notification", "false")
	} else {
		args = append(args, "--user-id-type", "open_id")
	}
	if op == "get" {
		args = append(args, "--need-attendee", "--max-attendee-num", "100")
	}
	var fields obj
	if op == "create" || op == "patch" {
		args = append(args, "--data", "-")
		fields = b.Requested.fields(marker)
	}
	data, err := l.run(args, fields)
	return child(data, "event"), err
}

func (l *lark) receipt(d destination, b binding, v event, item obj) (binding, error) {
	id := str(item, "event_id")
	if !remoteID(id) || (b.ID != "" && b.ID != id) || !v.matches(item) || str(item, "status") == "cancelled" || str(item, "recurrence") != "" || yes(item, "is_exception") || str(item, "recurring_event_id") != "" || yes(item, "has_more_attendee") {
		return binding{}, changed
	}
	owner, calendar := str(child(item, "event_organizer"), "user_id"), str(item, "organizer_calendar_id")
	if owner != "" && owner != l.userID || owner == "" && calendar != d.ID {
		return binding{}, changed
	}
	// Never silently replace an event that has acquired independent state.
	if item["visibility"] != nil && str(item, "visibility") != "private" {
		return binding{}, changed
	}
	for _, key := range []string{"attendees", "attachments", "reminders"} {
		if item[key] != nil && children(item, key) == nil {
			return binding{}, changed
		}
	}
	for _, key := range []string{"event_organizer", "location", "vchat"} {
		if item[key] != nil && child(item, key) == nil {
			return binding{}, changed
		}
	}
	for _, key := range []string{"description", "source", "recurrence", "recurring_event_id"} {
		if _, ok := item[key].(string); item[key] != nil && !ok {
			return binding{}, changed
		}
	}
	for _, guest := range children(item, "attendees") {
		user, _ := guest.(obj)
		if str(user, "user_id") != l.userID {
			return binding{}, changed
		}
	}
	place, video := child(item, "location"), str(child(item, "vchat"), "vc_type")
	if str(item, "description") != "" || len(children(item, "attachments")) > 0 || str(place, "name") != "" || str(place, "address") != "" || (video != "" && video != "no_meeting") || len(children(item, "reminders")) > 0 {
		return binding{}, changed
	}
	if source := str(item, "source"); source != "" && source != "QuickRing-"+b.Marker {
		return binding{}, changed
	}
	return binding{ID: id, Marker: b.Marker, Revision: fingerprint(id, calendar, v.Title, v.period(), str(item, "create_time")), Sent: v}, nil
}
func (l *lark) verify(d destination, b binding) error {
	item, err := l.call("get", d, b)
	if err != nil {
		return err
	}
	current, err := l.receipt(d, b, b.Sent, item)
	if err != nil || current != b {
		return changed
	}
	return nil
}
func (l *lark) apply(d destination, b binding) (binding, error) {
	op := map[string]string{"create": "create", "update": "patch", "remove": "delete"}[b.Pending]
	if op == "" {
		return binding{}, denied
	}
	item, err := l.call(op, d, b)
	if err != nil || op == "delete" {
		return binding{}, err
	}
	return l.receipt(d, b, b.Requested, item)
}

// This method is read-only. A matching title alone is never a receipt.
func (l *lark) check(d destination, b binding) (binding, error) {
	v := b.Requested
	if b.Pending == "create" {
		start, end := v.Start-60, v.Start+60
		if v.Mode == "all_day" {
			midnight, _ := day(v.Day)
			start, end = midnight.Unix()-14*3600, midnight.Unix()+14*3600
		}
		data, err := l.run([]string{"calendar", "events", "instance_view", "--as", "user", "--calendar-id", d.ID, "--user-id-type", "open_id", "--start-time", decimal(start), "--end-time", decimal(end)}, nil)
		if err != nil {
			return binding{}, err
		}
		var ids []string
		for _, x := range children(data, "items") {
			candidate, _ := x.(obj)
			if v.matches(candidate) && remoteID(str(candidate, "event_id")) {
				ids = append(ids, str(candidate, "event_id"))
			}
		}
		if len(ids) != 1 || yes(data, "has_more") {
			return binding{}, uncertain
		}
		b.ID = ids[0]
	}
	item, err := l.call("get", d, b)
	if err != nil || b.Pending == "create" && str(item, "source") != "QuickRing-"+b.Marker {
		return binding{}, uncertain
	}
	if b.Pending == "remove" {
		if str(item, "event_id") == b.ID && str(item, "status") == "cancelled" {
			return binding{}, nil
		}
		return binding{}, uncertain
	}
	result, err := l.receipt(d, b, v, item)
	if err != nil {
		return binding{}, uncertain
	}
	return result, nil
}

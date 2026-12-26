package main

import (
	"fmt"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"time"
	_ "time/tzdata" // IANA zones are not part of a standard Windows installation.
)

type plan struct {
	Mode        string `json:"mode"`
	Day         string `json:"day"`
	Start       string `json:"start"`
	EndDay      string `json:"endDay"`
	End         string `json:"end"`
	Zone        string `json:"zone"`
	StartOffset string `json:"startOffset"`
	EndOffset   string `json:"endOffset"`
}
type span struct {
	Plan                      plan
	First, Last, Label, Order string
	Minutes                   int
	Start, End                time.Time
}

func (p span) preview() obj {
	return obj{"plan": p.Plan, "period": p.Label, "minutes": p.Minutes, "firstDay": p.First, "lastDay": p.Last}
}
func readPlan(q obj) plan {
	f, _ := q["plan"].(obj)
	return plan{str(f, "mode"), str(f, "day"), str(f, "start"), str(f, "endDay"), str(f, "end"), str(f, "zone"), str(f, "startOffset"), str(f, "endOffset")}
}

type clock struct {
	loc *time.Location
	now func() time.Time
}

func (c clock) today() string { return c.now().In(c.loc).Format(time.DateOnly) }
func day(s string) (time.Time, error) {
	d, err := time.Parse(time.DateOnly, s)
	if err != nil || d.Year() < 1 || d.Format(time.DateOnly) != s {
		return d, fail("DATE", "请填写有效的日期。")
	}
	return d, nil
}
func shift(s string, n int) (string, error) {
	d, err := day(s)
	if err != nil {
		return "", err
	}
	out := d.AddDate(0, 0, n).Format(time.DateOnly)
	_, err = day(out)
	return out, err
}
func zoneName(s string) (*time.Location, error) {
	if s == "" || s == "Local" || strings.ContainsAny(s, ":\\") || strings.Contains(s, "..") || strings.HasPrefix(s, "/") {
		return nil, fail("ZONE", "请检查时区。")
	}
	z, err := time.LoadLocation(s)
	if err != nil {
		return nil, fail("ZONE", "该时区不可用，请检查时区名称。")
	}
	return z, nil
}
func validClock(s string) bool {
	t, err := time.Parse("15:04", s)
	return err == nil && t.Format("15:04") == s
}

// Match a wall clock against both neighbouring offsets. time.Date alone
// silently normalises gaps and chooses one side of a repeated hour.
func instant(d, h string, z *time.Location, choice, field string) (time.Time, string, error) {
	base, err := time.Parse("2006-01-02 15:04", d+" "+h)
	if err != nil || !validClock(h) || base.Year() < 1 {
		return time.Time{}, "", fail("TIME", "请填写有效的日期和时间。")
	}
	candidates := map[string]time.Time{}
	for _, delta := range []int{-36, 0, 36} {
		_, off := base.Add(time.Duration(delta) * time.Hour).In(z).Zone()
		t := base.Add(-time.Duration(off) * time.Second).In(z)
		if t.Format("2006-01-02 15:04") == d+" "+h {
			candidates[t.Format("-07:00")] = t
		}
	}
	if len(candidates) == 0 {
		return time.Time{}, "", fail("GAP", "这个时间在当地不存在，请更换时间。")
	}
	if len(candidates) > 1 {
		if t, ok := candidates[choice]; ok {
			return t, choice, nil
		}
		options := []string{}
		for k := range candidates {
			options = append(options, k)
		}
		slices.SortFunc(options, func(a, b string) int { return candidates[a].Compare(candidates[b]) })
		return time.Time{}, "", &problem{"AMBIGUOUS", "这个时间出现两次，请选择 UTC 偏移。", obj{"field": field, "choices": options}}
	}
	for k, t := range candidates {
		if choice != "" && choice != k {
			return time.Time{}, "", fail("OFFSET", "时区偏移已变化，请重新选择时间。")
		}
		return t, "", nil
	}
	return time.Time{}, "", invalid
}
func (c clock) resolve(p plan, duration int) (span, error) {
	a, err := day(p.Day)
	if err != nil {
		return span{}, err
	}
	v := span{First: p.Day, Last: p.Day, Order: "99"}
	switch p.Mode {
	case "task":
		v.Plan = plan{Mode: "task", Day: p.Day}
		return v, nil
	case "all_day":
		b, err := day(p.EndDay)
		if err != nil || b.Before(a) {
			return v, fail("RANGE", "结束日不能早于开始日。")
		}
		count := int((b.Unix()-a.Unix())/86400) + 1
		v.Plan = plan{Mode: "all_day", Day: p.Day, EndDay: p.EndDay}
		v.Last = p.EndDay
		v.Minutes = count * 1440
		v.Order = "00:00"
		v.Label = "全天"
		if count > 1 {
			v.Label = fmt.Sprintf("全天 · 含结束日，共 %d 天", count)
		}
		return v, nil
	case "timed":
	default:
		return v, invalid
	}
	z, err := zoneName(p.Zone)
	if err != nil {
		return v, err
	}
	v.Start, p.StartOffset, err = instant(p.Day, p.Start, z, p.StartOffset, "startOffset")
	if err != nil {
		return v, err
	}
	if duration != 0 {
		if duration <= 0 || duration > 5270400 {
			return v, fail("RANGE", "请检查时段长度。")
		}
		end := v.Start.Add(time.Duration(duration) * time.Minute)
		p.EndDay = end.Format(time.DateOnly)
		p.End = end.Format("15:04")
		p.EndOffset = end.Format("-07:00")
	}
	v.End, p.EndOffset, err = instant(p.EndDay, p.End, z, p.EndOffset, "endOffset")
	if err != nil {
		return v, err
	}
	if !v.End.After(v.Start) {
		return v, fail("RANGE", "结束时间须晚于开始时间。跨天时请调整结束日。")
	}
	first, last := v.Start.In(c.loc), v.End.In(c.loc)
	v.First = first.Format(time.DateOnly)
	v.Last = last.Add(-time.Second).Format(time.DateOnly)
	v.Minutes = int((v.End.Unix() - v.Start.Unix()) / 60)
	v.Order = first.Format("15:04")
	cross := ""
	if endDay := last.Format(time.DateOnly); endDay != v.First {
		cross = endDay + " "
		if endDay == first.AddDate(0, 0, 1).Format(time.DateOnly) {
			cross = "次日 "
		}
	}
	v.Label = v.Order + " – " + cross + last.Format("15:04")
	if c.loc.String() != p.Zone {
		v.Label += " · 原时区 " + p.Zone
	}
	v.Plan = p
	return v, nil
}
func movePlan(p plan, to string) (plan, error) {
	a, err := day(p.Day)
	if err != nil {
		return p, err
	}
	b, err := day(to)
	if err != nil {
		return p, err
	}
	if to != p.Day {
		p.StartOffset = ""
		p.EndOffset = ""
	}
	if p.EndDay != "" {
		p.EndDay, err = shift(p.EndDay, int((b.Unix()-a.Unix())/86400))
	}
	p.Day = to
	return p, err
}

var quickPattern = regexp.MustCompile(`^([0-9]{1,2})[:：]([0-9]{2})(?:\s*[-－~～—–至到]\s*(次日|翌日|明天)?\s*([0-9]{1,2})[:：]([0-9]{2}))?\s+(.+)$`)
var startsTime = regexp.MustCompile(`^[0-9]{1,2}[:：][0-9]`)
var badSeparator = regexp.MustCompile(`^(?:[-－~～—–]|(?:至|到)\s*(次日|翌日|明天)?\s*[0-9]{1,2}[:：])`)

func (c clock) quick(q obj) (string, span, error) {
	text := strings.TrimSpace(str(q, "quick"))
	p := plan{Mode: "task", Day: str(q, "day")}
	if p.Day == "" {
		p.Day = c.today()
	}
	if !validText(text, 240, false, false) {
		return "", span{}, fail("TITLE", "请填写 1 至 240 字的待办。")
	}
	m := quickPattern.FindStringSubmatch(text)
	if m == nil {
		if startsTime.MatchString(text) {
			return "", span{}, fail("TIME", "请按「15:30-17:00 改封面」填写。")
		}
		v, err := c.resolve(p, 0)
		return text, v, err
	}
	title := strings.TrimSpace(m[6])
	if title == "" || badSeparator.MatchString(title) {
		return "", span{}, fail("TIME", "请检查起止时间和标题。")
	}
	fmtTime := func(h, m string) string { i, _ := strconv.Atoi(h); return fmt.Sprintf("%02d:%s", i, m) }
	p.Mode = "timed"
	p.Start = fmtTime(m[1], m[2])
	p.Zone = c.loc.String()
	p.StartOffset = str(q, "startOffset")
	p.EndOffset = str(q, "endOffset")
	if m[4] == "" {
		v, err := c.resolve(p, 30)
		return title, v, err
	}
	p.End = fmtTime(m[4], m[5])
	p.EndDay = p.Day
	if m[3] == "" && p.Start == p.End {
		return "", span{}, fail("RANGE", "钟点相同时请明确写「次日」。")
	}
	if m[3] != "" || p.End < p.Start {
		d, err := shift(p.Day, 1)
		if err != nil {
			return "", span{}, err
		}
		p.EndDay = d
	}
	v, err := c.resolve(p, 0)
	return title, v, err
}
func (c clock) tools(q obj) (obj, error) {
	d := str(q, "day")
	if d == "" {
		d = c.today()
	}
	var v span
	var err error
	switch str(q, "op") {
	case "day.shift":
		n := number(q, "days", 0)
		if n > 3660 || n < -3660 {
			return nil, invalid
		}
		date, err := shift(d, n)
		return obj{"day": date}, err
	case "task.default":
		p := plan{Mode: "timed", Day: d, Start: "09:00", Zone: c.loc.String()}
		if d == c.today() {
			t := c.now().In(c.loc)
			t = t.Add(time.Duration(30-t.Minute()%30) * time.Minute)
			p.Day = t.Format(time.DateOnly)
			p.Start = t.Format("15:04")
			p.StartOffset = t.Format("-07:00")
		}
		v, err = c.resolve(p, 30)
	default:
		if q["quick"] != nil {
			title, s, err := c.quick(q)
			res := s.preview()
			res["title"] = title
			return res, err
		}
		p := readPlan(q)
		if q["moveTo"] != nil {
			p, err = movePlan(p, str(q, "moveTo"))
			if err != nil {
				return nil, err
			}
		}
		if q["duration"] != nil && number(q, "duration", 0) <= 0 {
			return nil, invalid
		}
		v, err = c.resolve(p, number(q, "duration", 0))
	}
	return v.preview(), err
}

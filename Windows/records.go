package main

import (
	"fmt"
	"maps"
	"path/filepath"
	"slices"
	"sort"
	"strings"
)

func (w *workspace) linked(id string) []*entry {
	rows := []*entry{}
	for _, r := range w.items {
		if r.Kind == "task" && r.SourceID == id {
			rows = append(rows, r)
		}
	}
	sort.Slice(rows, func(i, j int) bool {
		if rows[i].Done != rows[j].Done {
			return !rows[i].Done
		}
		return rows[i].Created > rows[j].Created
	})
	return rows
}
func (w *workspace) activeTask(id string) *entry {
	if id != "" {
		for _, r := range w.linked(id) {
			if !r.Done {
				return r
			}
		}
	}
	return nil
}
func (w *workspace) duplicate(r *entry) *entry {
	for _, other := range w.items {
		if other.ID != r.ID && other.Kind == "favorite" && other.Format == r.Format && other.Source == r.Source {
			return other
		}
	}
	return nil
}
func (e *engine) save(q obj) (obj, error) {
	w := e.space
	action, kind := str(q, "action"), str(q, "kind")
	request := strings.ToLower(str(q, "requestId"))
	if !uuidPattern.MatchString(request) {
		return nil, fail("REQUEST", "缺少有效的保存编号。")
	}
	fresh := action == "create"
	id := str(q, "id")
	if fresh {
		id = request
	}
	if r := w.items[id]; r != nil && r.Kind == kind && r.Operation == request {
		if _, err := w.verified(r); err != nil {
			return nil, err
		}
		return obj{"item": r.brief(), "replayed": true}, nil
	}
	var r entry
	var err error
	if fresh {
		if w.items[id] != nil || w.duplicates[id] {
			return nil, conflict
		}
		r = entry{ID: id, Created: e.stamp(), CreatedDay: e.today(), Kind: kind}
	} else {
		existing, err := w.item(q, true)
		if err != nil {
			return nil, err
		}
		if existing.Kind != kind {
			return nil, denied
		}
		r = *existing
	}
	switch kind + "." + action {
	case "task.done":
		if !yes(q, "value") && r.Done && w.activeTask(r.SourceID) != nil {
			return nil, fail("LINKED", "这条收录已有未完成的待办。")
		}
		r.Done = yes(q, "value")
		r.Completed = ""
		if r.Done {
			r.Completed = e.today()
		}
	case "task.urgent":
		r.Urgent = yes(q, "value")
	case "task.move":
		p, err := movePlan(r.Time.Plan, str(q, "to"))
		if err != nil {
			return nil, err
		}
		r.Time, err = e.resolve(p, 0)
		if err != nil {
			return nil, err
		}
	case "task.create", "task.edit":
		if ref := str(q, "sourceID"); fresh && ref != "" {
			cap := w.items[ref]
			if cap == nil || cap.Kind != "capture" {
				return nil, fail("SOURCE", "关联收录已移除，请先恢复原文。")
			}
			if active := w.activeTask(ref); active != nil {
				return obj{"item": active.brief(), "linked": true}, nil
			}
			r.SourceID = ref
			r.Source = "[[QuickRing/快速收录/" + strings.TrimSuffix(cap.File, filepath.Ext(cap.File)) + "]]"
		}
		if q["quick"] != nil {
			r.Title, r.Time, err = e.quick(q)
		} else {
			r.Title = strings.TrimSpace(str(q, "title"))
			if !validText(r.Title, 240, false, false) {
				return nil, fail("TITLE", "请填写 1 至 240 字的标题。")
			}
			r.Time, err = e.resolve(readPlan(q), 0)
		}
		r.Urgent = yes(q, "urgent")
	case "capture.create", "capture.edit":
		r.Body = str(q, "body")
		r.Source = strings.TrimSpace(str(q, "source"))
		if !validText(r.Body, 60000, false, true) || !validText(r.Source, 3000, true, false) {
			return nil, fail("INVALID", "请填写正文并检查内容长度。")
		}
		first := strings.FieldsFunc(strings.TrimSpace(r.Body), func(c rune) bool { return c == '\n' || c == '\r' || c == '\u2028' || c == '\u2029' })
		if len(first) == 0 {
			return nil, invalid
		}
		chars := []rune(first[0])
		r.Title = string(chars[:min(len(chars), 180)])
		r.Tags, err = clean(list(q, "tags"), true)
	case "favorite.pin":
		r.Pinned = yes(q, "value")
	case "favorite.merge":
		r.Tags, err = clean(append(slices.Clone(r.Tags), list(q, "tags")...), true)
	case "favorite.create", "favorite.edit":
		r.Title = strings.TrimSpace(str(q, "title"))
		r.Body = str(q, "body")
		address := strings.TrimSpace(str(q, "source"))
		if !validText(r.Title, 240, false, false) || !validText(r.Body, 20000, true, true) || !validText(address, 4096, false, false) {
			return nil, fail("INVALID", "请检查收藏标题、备注和地址。")
		}
		if str(q, "format") == "文档" {
			if w.name == "example" || address != e.selectedFile && address != e.state.Documents[r.ID] || !safeDocument(address) {
				return nil, fail("FILE", "请通过系统窗口选择文档。")
			}
			r.Format = "文档"
			r.Source = address
		} else {
			r.Format = "网页"
			r.Source, err = webAddress(address)
			if err != nil {
				return nil, err
			}
		}
		if other := w.duplicate(&r); other != nil {
			return nil, &problem{"DUPLICATE", "该地址已收藏，可合并标签并保留原备注。", obj{"match": other.brief()}}
		}
		r.Tags, err = clean(list(q, "tags"), true)
		if err != nil {
			return nil, err
		}
		r.Aliases, err = clean(list(q, "aliases"), false)
	default:
		return nil, denied
	}
	if err != nil {
		return nil, err
	}
	r.Operation = request
	saved, err := w.save(r, e.clock)
	if err != nil {
		return nil, err
	}
	if kind == "favorite" && (fresh || action == "edit") {
		s := e.state
		s.Documents = maps.Clone(s.Documents)
		if r.Format == "文档" {
			s.Documents[r.ID] = r.Source
			e.selectedFile = ""
		} else {
			delete(s.Documents, r.ID)
		}
		if !maps.Equal(s.Documents, e.state.Documents) {
			if err := e.setState(s); err != nil {
				return nil, err
			}
		}
	}
	return obj{"item": saved.brief()}, nil
}
func (e *engine) changeTrash(q obj, restore bool) (obj, error) {
	w := e.space
	var r *entry
	if restore {
		items, _, _, err := scan(w.trash, e.clock, true, false)
		if err != nil {
			return nil, err
		}
		r = items[str(q, "id")]
		if r == nil || r.Version != str(q, "version") || w.items[r.ID] != nil || w.duplicates[r.ID] {
			return nil, conflict
		}
		if r.Kind == "task" && !r.Done && w.activeTask(r.SourceID) != nil || r.Kind == "favorite" && w.duplicate(r) != nil {
			return nil, conflict
		}
	} else {
		var err error
		r, err = w.item(q, true)
		if err != nil {
			return nil, err
		}
	}
	if err := w.move(r, restore); err != nil {
		return nil, err
	}
	if !restore && r.Kind == "favorite" {
		s := e.state
		s.History = slices.DeleteFunc(slices.Clone(s.History), func(k string) bool { return k == r.ID })
		if err := e.setState(s); err != nil {
			return nil, err
		}
	}
	return obj{"item": r.brief()}, nil
}
func (e *engine) detail(q obj) (obj, error) {
	w := e.space
	r, err := w.item(q, false)
	if err != nil {
		return nil, err
	}
	data := r.brief()
	if r.Kind != "skill" {
		data["body"] = r.Body
		data["source"] = r.Source
		data["aliases"] = append([]string{}, r.Aliases...)
	}
	if r.Kind == "capture" {
		linked := []obj{}
		for _, t := range w.linked(r.ID) {
			linked = append(linked, t.brief())
		}
		data["linked"] = linked
	}
	if r.Kind == "task" {
		data["minutes"] = r.Time.Minutes
		if ref := w.items[r.SourceID]; ref != nil && ref.Kind == "capture" {
			data["reference"] = ref.brief()
		}
	}
	if r.Kind == "favorite" && yes(q, "visit") {
		s := e.state
		s.History = []string{r.ID}
		for _, key := range e.state.History {
			if key != r.ID && len(s.History) < 500 {
				s.History = append(s.History, key)
			}
		}
		if err := e.setState(s); err != nil {
			return nil, err
		}
	}
	return data, nil
}
func (e *engine) tasks(q obj) (obj, error) {
	today := e.today()
	d := str(q, "day")
	if d == "" {
		d = today
	}
	if _, err := day(d); err != nil {
		return nil, err
	}
	type row struct {
		r     *entry
		prior bool
		order string
	}
	rows := []row{}
	for _, r := range e.space.items {
		if r.Kind != "task" || r.Time.First > d || yes(q, "review") && r.Done {
			continue
		}
		prior := r.Time.Last < d
		if prior && (d != today || r.Done && r.Completed != today) {
			continue
		}
		order := r.Time.Order
		if !prior && r.Time.First < d {
			order = "00:00"
		}
		rows = append(rows, row{r, prior, order})
	}
	sort.Slice(rows, func(i, j int) bool {
		a, b := rows[i], rows[j]
		if a.r.Done != b.r.Done {
			return !a.r.Done
		}
		if a.r.Urgent != b.r.Urgent {
			return a.r.Urgent
		}
		if a.prior != b.prior {
			return !a.prior
		}
		if a.order != b.order {
			return a.order < b.order
		}
		if a.r.Created != b.r.Created {
			return a.r.Created > b.r.Created
		}
		return a.r.ID < b.r.ID
	})
	result := []obj{}
	for _, x := range rows {
		r := x.r
		item := r.brief()
		item["period"] = r.Time.Label
		item["firstDay"] = r.Time.First
		item["lastDay"] = r.Time.Last
		item["prior"] = x.prior
		if target := e.config.Target; target != nil && e.space.name != "example" {
			b, err := e.binding(r)
			if err != nil {
				return nil, err
			}
			if b.Pending != "" {
				item["calendarState"] = "待核对"
			} else if b.ID != "" {
				if b.Sent == eventFor(r) {
					item["calendarState"] = "已发送"
				} else {
					item["calendarState"] = "日程有差异"
				}
			}
		}
		result = append(result, item)
	}
	return obj{"items": result, "day": d, "today": today}, nil
}
func score(r *entry, tokens, filterTags []string) (int, bool) {
	fields := []string{r.Title, strings.Join(r.Aliases, "\n"), strings.Join(r.Tags, "\n"), r.Body, r.Source}
	for i, s := range fields {
		fields[i] = strings.ToLower(s)
	}
	tags := map[string]bool{}
	for _, tag := range r.Tags {
		tags[strings.ToLower(tag)] = true
	}
	for _, tag := range filterTags {
		if !tags[strings.ToLower(tag)] {
			return 0, false
		}
	}
	total := 0
	for _, term := range tokens {
		if strings.HasPrefix(term, "#") {
			tag := strings.TrimPrefix(strings.TrimPrefix(term, "#"), "quickring/")
			if !tags[tag] {
				return 0, false
			}
			continue
		}
		if fields[0] == term {
			total += 12
			continue
		}
		match := false
		for i, s := range fields {
			if strings.Contains(s, term) {
				total += 8 - i
				match = true
				break
			}
		}
		if !match {
			return 0, false
		}
	}
	return total, true
}
func (e *engine) collection(q obj) (obj, error) {
	scope := str(q, "scope")
	w := e.space
	if !has("skills tasks captures favorites history trash", scope) {
		return nil, denied
	}
	if scope == "skills" {
		if err := w.rescan(e.clock, true); err != nil {
			return nil, err
		}
	}
	items := w.items
	if scope == "trash" {
		var err error
		items, _, _, err = scan(w.trash, e.clock, true, false)
		if err != nil {
			return nil, err
		}
	}
	filter := str(q, "filter")
	terms := strings.ToLower(strings.TrimSpace(str(q, "query")))
	tokens := strings.Fields(terms)
	chosen := list(q, "tags")
	if len(tokens)+len(chosen) > 32 || len([]rune(terms)) > 400 {
		return nil, fail("SEARCH", "请减少关键词或标签。")
	}
	scores := map[string]int{}
	rows := []*entry{}
	tagSet := map[string]bool{}
	recent := map[string]int{}
	for i, id := range e.state.History {
		recent[id] = len(e.state.History) - i
	}
	for _, r := range items {
		switch scope {
		case "skills":
			if r.Kind != "skill" || !strings.Contains(strings.ToLower(r.Title), terms) {
				continue
			}
		case "captures":
			if r.Kind != "capture" {
				continue
			}
			if _, ok := score(r, tokens, chosen); !ok {
				continue
			}
		case "favorites", "history":
			if r.Kind != "favorite" {
				continue
			}
			for _, t := range r.Tags {
				tagSet[t] = true
			}
			if filter == "pinned" && !r.Pinned || filter == "web" && r.Format != "网页" || filter == "file" && r.Format != "文档" {
				continue
			}
			s, ok := score(r, tokens, chosen)
			if !ok {
				continue
			}
			if scope == "history" {
				if recent[r.ID] == 0 {
					continue
				}
				s = recent[r.ID]
			}
			scores[r.ID] = s
		case "trash":
		default:
			return nil, denied
		}
		rows = append(rows, r)
	}
	sort.Slice(rows, func(i, j int) bool {
		a, b := rows[i], rows[j]
		if scope == "skills" {
			if a.Order != b.Order {
				return a.Order < b.Order
			}
			if a.Title != b.Title {
				return strings.ToLower(a.Title) < strings.ToLower(b.Title)
			}
		}
		if scores[a.ID] != scores[b.ID] {
			return scores[a.ID] > scores[b.ID]
		}
		if scope == "favorites" && a.Pinned != b.Pinned {
			return a.Pinned
		}
		if a.Created != b.Created {
			return a.Created > b.Created
		}
		return a.ID < b.ID
	})
	offset := min(max(0, number(q, "offset", 0)), len(rows))
	limit := min(100, max(1, number(q, "limit", 30)))
	result := []obj{}
	for _, r := range rows[offset:min(offset+limit, len(rows))] {
		item := r.brief()
		if r.Kind == "capture" && scope != "trash" {
			if active := w.activeTask(r.ID); active != nil {
				item["linkedID"] = active.ID
			}
		}
		result = append(result, item)
	}
	tags := []string{}
	for t := range tagSet {
		tags = append(tags, t)
	}
	slices.Sort(tags)
	return obj{"items": result, "total": len(rows), "tags": tags, "skipped": w.skipped}, nil
}
func (e *engine) seed() error {
	if e.space.name != "example" {
		return denied
	}
	today := e.today()
	prev, _ := shift(today, -1)
	next, _ := shift(today, 1)
	key := func(i int) string { return fmt.Sprintf("4a561aee-3340-41a7-8a40-64708675%04d", i) }
	rows := []obj{
		{"kind": "capture", "body": "周五复盘，选一件事坚持。", "tags": []string{"每周回顾"}},
		{"kind": "capture", "body": "用侧光统一分镜色调。", "tags": []string{"镜头", "AIGC"}},
		{"kind": "capture", "body": "先听见声音，再切画面。\n下一场的雨声提前半秒进入，转场会更自然。", "tags": []string{"剪辑", "声音设计"}, "source": "剪辑练习 · J-cut"},
		{"kind": "task", "quick": "10:30–11:30 确认拍摄场地", "day": today, "urgent": true},
		{"kind": "task", "quick": "整理分镜参考", "day": today},
		{"kind": "task", "quick": "给短片补环境音", "day": prev, "sourceID": key(12)},
		{"kind": "task", "quick": "备份拍摄素材", "day": today},
		{"kind": "task", "quick": "14:00 和摄影师核对机位", "day": next},
		{"kind": "task", "quick": "23:30–01:00 剪辑夜景片段", "day": today},
		{"kind": "favorite", "format": "网页", "title": "Kando 主题制作指南", "source": "https://kando.menu/create-menu-themes/", "tags": []string{"轮盘", "工具", "界面设计"}, "body": "主题图层、图标与交互反馈。"},
		{"kind": "favorite", "format": "网页", "title": "Obsidian 属性说明", "source": "https://help.obsidian.md/properties", "tags": []string{"知识管理", "工具"}, "aliases": []string{"笔记属性"}},
		{"kind": "favorite", "format": "网页", "title": "DaVinci Resolve 剪辑训练", "source": "https://www.blackmagicdesign.com/products/davinciresolve/training", "tags": []string{"剪辑", "视频创作"}, "aliases": []string{"达芬奇"}, "body": "查找剪辑、调色和声音课程。"},
	}
	for i, k := range []int{10, 11, 12, 1, 2, 3, 4, 5, 6, 30, 31, 32} {
		if e.space.items[key(k)] != nil {
			continue
		}
		rows[i]["action"] = "create"
		rows[i]["requestId"] = key(k)
		if _, err := e.save(rows[i]); err != nil {
			return err
		}
	}
	if r := e.space.items[key(4)]; r != nil && !r.Done {
		_, err := e.save(obj{"action": "done", "kind": "task", "requestId": key(20), "id": r.ID, "version": r.Version, "value": true})
		return err
	}
	return nil
}

package term

// Command Center scoring + row builders.

import "core:strings"

// command_center_score ranks title/description against an already lowercased query.
command_center_score :: proc(query_lower, title, description: string) -> int {
	q := query_lower
	if len(q) == 0 do return 1
	t := strings.to_lower(title, context.temp_allocator)
	if strings.has_prefix(t, q) do return 1000
	for i in 1..<len(t) {
		boundary := t[i - 1] == ' ' || t[i - 1] == '/' || t[i - 1] == '-' || t[i - 1] == '('
		if boundary && strings.has_prefix(t[i:], q) do return 700
	}
	if strings.contains(t, q) do return 400
	if strings.contains(strings.to_lower(description, context.temp_allocator), q) do return 150
	qi := 0
	for ti in 0..<len(t) do if qi < len(q) && t[ti] == q[qi] do qi += 1
	return 50 if qi == len(q) else 0
}

@(private = "file")
_push :: proc(cc: ^Command_Center_State, row: Command_Center_Row) -> bool {
	if cc.row_count >= COMMAND_CENTER_MAX_ROWS do return false
	cc.rows[cc.row_count] = row
	cc.row_count += 1
	return true
}

// _sort_by_score is a stable insertion sort, best score first.
@(private = "file")
_sort_by_score :: proc(cc: ^Command_Center_State) {
	for i in 1..<cc.row_count {
		key := cc.rows[i]
		j := i - 1
		for j >= 0 && key.score > cc.rows[j].score {
			cc.rows[j + 1] = cc.rows[j]
			j -= 1
		}
		cc.rows[j + 1] = key
	}
}

@(private = "file")
_build_command_groups :: proc(cc: ^Command_Center_State) {
	for cat in Action_Category {
		header_done := false
		for m in ACTION_CATALOG {
			if m.id == .Command_Center_Toggle || len(m.title) == 0 || m.category != cat do continue
			if !header_done do header_done = _push(cc, {kind = .Header, category = cat})
			_ = _push(cc, {kind = .Action, category = cat, action = m.id, score = 1})
		}
	}
}

@(private = "file")
_build_command_matches :: proc(cc: ^Command_Center_State, q: string) {
	for m in ACTION_CATALOG {
		if m.id == .Command_Center_Toggle || len(m.title) == 0 do continue
		if sc := command_center_score(q, m.title, m.description); sc > 0 {
			_ = _push(cc, {kind = .Action, category = m.category, action = m.id, score = sc})
		}
	}
	_sort_by_score(cc)
}

// command_center_build_rows fills rows for the current query.
command_center_build_rows :: proc(cc: ^Command_Center_State) {
	if cc == nil do return
	cc.row_count = 0
	q := strings.to_lower(text_input_as_string(&cc.input), context.temp_allocator)
	if len(q) == 0 do _build_command_groups(cc)
	else do _build_command_matches(cc, q)
}

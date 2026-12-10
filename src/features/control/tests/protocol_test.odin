package feature_control_tests

import "core:strings"
import "core:testing"
import control ".."

@test
test_parse_valid :: proc(t: ^testing.T) {
	cases := []struct {
		line: string,
		verb: control.Control_Verb,
	}{
		{"ping", .Ping},
		{"view ls", .View_Ls},
		{"view ls --tree", .View_Ls},
		{"group new", .Group_New},
		{"group new --name project", .Group_New},
		{"group new --name project --view 2", .Group_New},
		{"group ls", .Group_Ls},
		{"group ls --json", .Group_Ls},
		{"group rename 1 newname", .Group_Rename},
		{"group rename old newname", .Group_Rename},
		{"group close 1", .Group_Close},
		{"group close mygroup", .Group_Close},
		{"tab new", .Tab_New},
		{"tab new --view 2", .Tab_New},
		{"tab new --session 42", .Tab_New},
		{"tab new --group 3", .Tab_New},
		{"tab new --group proj --session 42", .Tab_New},
		{"tab new --view 1 --session 42", .Tab_New},
		{"tab close", .Tab_Close},
		{"tab close 5", .Tab_Close},
		{"tab rename MyTab", .Tab_Rename},
		{"tab rename 3 MyTab", .Tab_Rename},
		{"tab rename --auto", .Tab_Rename},
		{"tab rename 3 --auto", .Tab_Rename},
		{"tab move 3 1", .Tab_Move},
		{"tab move 3 --group 2", .Tab_Move},
		{"tab move 3 --group mygroup", .Tab_Move},
		{"tab move 3 --ungroup", .Tab_Move},
		{"pane split", .Pane_Split},
		{"pane split --dir v", .Pane_Split},
		{"pane split --dir h --tab 2 --ratio 0.3 --session 99", .Pane_Split},
		{"pane close", .Pane_Close},
		{"pane close 8", .Pane_Close},
		{"pane swap 1 2", .Pane_Swap},
	}
	for c in cases {
		req, err := control.control_parse_request(c.line)
		testing.expectf(t, err == .None, "%q: expected no error, got %v", c.line, err)
		testing.expectf(t, req.verb == c.verb, "%q: expected verb %v, got %v", c.line, c.verb, req.verb)
	}
}

@test
test_parse_errors :: proc(t: ^testing.T) {
	cases := []struct {
		line: string,
		err:  control.Control_Parse_Error,
	}{
		{"", .Empty},
		{"   ", .Empty},
		{"foo", .Unknown_Verb},
		{"ls", .Unknown_Verb},
		{"kill 1", .Unknown_Verb},
		{"show", .Unknown_Verb},
		{"quit", .Unknown_Verb},
		{"attach 1", .Unknown_Verb},
		{"group bogus", .Unknown_Verb},
		{"group new --name", .Missing_Arg},
		{"group new --view x", .Bad_Id},
		{"group ls extra", .Extra_Args},
		{"group rename", .Missing_Arg},
		{"group rename 1", .Missing_Arg},
		{"group close", .Missing_Arg},
		{"view ls --bogus", .Extra_Args},
		{"tab new --view", .Missing_Arg},
		{"tab new --view x", .Bad_Id},
		{"tab new --session 0", .Bad_Id},
		{"tab close 1 extra", .Extra_Args},
		{"tab rename", .Missing_Arg},
		{"tab move", .Missing_Arg},
		{"tab move 1", .Missing_Arg},
		{"tab move 1 x", .Bad_Arg},
		{"pane split --dir", .Missing_Direction},
		{"pane split --dir bogus", .Bad_Direction},
		{"pane split --ratio 1.5", .Bad_Arg},
		{"pane close x", .Bad_Id},
		{"pane swap 1", .Missing_Arg},
		{"pane swap 1 0", .Bad_Id},
	}
	for c in cases {
		_, err := control.control_parse_request(c.line)
		testing.expectf(t, err == c.err, "%q: expected %v, got %v", c.line, c.err, err)
	}
}

@test
test_format_roundtrip :: proc(t: ^testing.T) {
	reqs := []control.Control_Request{
		{verb = .Ping},
		{verb = .View_Ls, tree = false},
		{verb = .View_Ls, tree = true},
		{verb = .Group_New, name = "myproj", view_id = 1},
		{verb = .Group_Ls, json = false},
		{verb = .Group_Ls, json = true},
		{verb = .Group_Rename, group_id = 3, name = "newname"},
		{verb = .Group_Close, group_id = 3},
		{verb = .Tab_New, view_id = 1, session_id = 42},
		{verb = .Tab_New, group_id = 2, session_id = 10},
		{verb = .Tab_Close, tab_id = 5},
		{verb = .Tab_Close, tab_id = 0},
		{verb = .Tab_Rename, tab_id = 3, name = "Custom"},
		{verb = .Tab_Rename, tab_id = 3, auto_rename = true},
		{verb = .Tab_Rename, name = "Active"},
		{verb = .Tab_Rename, auto_rename = true},
		{verb = .Tab_Move, tab_id = 2, index = 1},
		{verb = .Tab_Move, tab_id = 2, group_id = 5},
		{verb = .Tab_Move, tab_id = 2, ungroup = true},
		{verb = .Pane_Split, tab_id = 1, split_dir = .Vertical, ratio = 0.3, session_id = 10},
		{verb = .Pane_Close, pane_id = 4},
		{verb = .Pane_Close, pane_id = 0},
		{verb = .Pane_Swap, pane_id = 2, target_pane = 5},
	}
	buf: [128]u8
	for r in reqs {
		line := control.control_format_request(r, buf[:])
		parsed, err := control.control_parse_request(line)
		testing.expectf(t, err == .None, "roundtrip parse failed for %q: %v", line, err)
		testing.expectf(t, parsed.verb == r.verb, "%q: verb mismatch %v vs %v", line, parsed.verb, r.verb)
	}
}

// ctl.sock is strictly local and owner-only (docs/SPEC.md §1.5): no line may
// assert another principal, so an as= prefix is no verb.
@test
test_principal_prefix_is_refused :: proc(t: ^testing.T) {
	for line in ([]string{"as=g ping", "as=laptop-b group ls", "as=g tab close 1"}) {
		_, err := control.control_parse_request(line)
		testing.expectf(t, err == .Unknown_Verb, "%q: expected unknown verb, got %v", line, err)
	}
}

@test
test_write_err_and_split_reply :: proc(t: ^testing.T) {
	b := strings.builder_make(context.temp_allocator)
	control.control_write_err(&b, .Not_Found, "no such\ntab")
	written := strings.to_string(b)
	testing.expect_value(t, written, "err not_found no such tab\n")

	ok, code, message, _, well_formed := control.control_split_reply(written)
	testing.expect(t, !ok, "err reply must not be ok")
	testing.expect(t, well_formed, "err reply must be well formed")
	testing.expect_value(t, code, "not_found")
	testing.expect_value(t, message, "no such tab")
}

// Every error code a reply carries reads back as itself; other words do not.
@test
test_err_code_roundtrip :: proc(t: ^testing.T) {
	for c in control.Control_Err_Code {
		b := strings.builder_make(context.temp_allocator)
		control.control_write_err(&b, c, "why")
		_, word, _, _, well_formed := control.control_split_reply(strings.to_string(b))
		got, known := control.control_err_code_parse(word)
		testing.expectf(t, well_formed && known && got == c, "%v: read back %v (%v)", c, got, known)
	}
	_, known := control.control_err_code_parse("forbidden")
	testing.expect(t, !known, "forbidden is no longer a control error code")
}

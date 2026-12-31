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
		{"app reload", .App_Reload},
		{"view ls", .View_Ls},
		{"view ls --tree --json", .View_Ls},
		{"group new", .Group_New},
		{"group new --name project --view 2", .Group_New},
		{"group ls --json", .Group_Ls},
		{"group 1 rename newname", .Group_Rename},
		{"group old rename newname", .Group_Rename},
		{"group . close", .Group_Close},
		{"tab new", .Tab_New},
		{"tab new --view 1 --group proj --session 42", .Tab_New},
		{"tab new --no-focus", .Tab_New},
		{"tab new --session 42 --no-focus", .Tab_New},
		{"tab 5 close", .Tab_Close},
		{"tab . detach", .Tab_Detach},
		{"tab \"my tab\" select", .Tab_Select},
		{"tab 3 rename MyTab", .Tab_Rename},
		{"tab . rename --auto", .Tab_Rename},
		{"tab 3 move 1", .Tab_Move},
		{"tab 3 move --group mygroup", .Tab_Move},
		{"tab 3 ungroup", .Tab_Ungroup},
		{"session 7 attach", .Session_Attach},
		{"session . focus", .Session_Focus},
		{"session 7 zoom", .Session_Zoom},
		{"session 7 detach", .Session_Detach},
		{"session 7 close", .Session_Close},
		{"session 7 swap 9", .Session_Swap},
		{"session . split", .Session_Split},
		{"session 7 split --dir v --ratio 0.3 --session 99", .Session_Split},
		{"session . split --dir h --no-focus", .Session_Split},
		{"session 7 --peer box attach", .Session_Attach},
		{"tab new --session 3 --peer box", .Tab_New},
		{"popup new", .Popup_New},
		{"popup new --title \"my logs\" --session 42", .Popup_New},
		{"popup ls", .Popup_Ls},
		{"popup ls --json", .Popup_Ls},
		{"popup close 42", .Popup_Close},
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
		{"quit", .Unknown_Verb},
		{"attach 1", .Unknown_Verb},
		{"\"tab\" 1 close", .Unknown_Verb},
		{"app", .Missing_Arg},
		{"app quit", .Unknown_Verb},
		{"view ls --bogus", .Extra_Args},
		{"group", .Missing_Arg},
		{"group new --name", .Missing_Arg},
		{"group new --view x", .Bad_Id},
		{"group ls extra", .Extra_Args},
		{"group 1", .Missing_Arg},
		{"group 1 rename", .Missing_Arg},
		{"group 1 bogus", .Unknown_Verb},
		{"tab new --session 0", .Bad_Id},
		{"tab new --view", .Missing_Arg},
		{"tab 1 close extra", .Extra_Args},
		{"tab 1 rename", .Missing_Arg},
		{"tab 1 move", .Missing_Arg},
		{"tab 1 move x", .Bad_Arg},
		{"tab 1 move \"2\"", .Bad_Arg},
		{"tab 1 \"close\"", .Unknown_Verb},
		{"session", .Missing_Arg},
		{"session x focus", .Bad_Id},
		{"session 0 focus", .Bad_Id},
		{"session 7", .Missing_Arg},
		{"session 7 kill", .Unknown_Verb},
		{"session 7 swap", .Missing_Arg},
		{"session 7 swap 0", .Bad_Id},
		{"session 7 split --dir", .Missing_Arg},
		{"session 7 split --dir bogus", .Bad_Direction},
		{"session 7 split --ratio 1.5", .Bad_Arg},
		{"tab \"open", .Bad_Quote},
		{"tab \"a\"b close", .Bad_Quote},
		{"tab \"a\\x\" close", .Bad_Quote},
		{"pane split", .Unknown_Verb},
		{"tab close", .Missing_Arg},
		{"tab 1 rename --aut", .Bad_Arg},
		{"tab 1 rename -x", .Bad_Arg},
		{"group 1 rename --x", .Bad_Arg},
		{"group new --name --x", .Bad_Arg},
		{"tab new --peer box", .Missing_Arg},
		{"session 7 --peer", .Missing_Arg},
		{"session 7 --bogus box attach", .Extra_Args},
		{"popup", .Missing_Arg},
		{"popup bogus", .Unknown_Verb},
		{"popup \"new\"", .Unknown_Verb},
		{"popup new --title", .Missing_Arg},
		{"popup new --title --x", .Bad_Arg},
		{"popup new --session 0", .Bad_Id},
		{"popup new --peer box", .Extra_Args},
		{"popup new extra", .Extra_Args},
		{"popup ls extra", .Extra_Args},
		{"popup ls --tree", .Extra_Args},
		{"popup close", .Missing_Arg},
		{"popup close x", .Bad_Id},
		{"popup close 0", .Bad_Id},
		{"popup close 7 8", .Extra_Args},
	}
	for c in cases {
		_, err := control.control_parse_request(c.line)
		testing.expectf(t, err == c.err, "%q: expected %v, got %v", c.line, c.err, err)
	}
}

// What the formatter writes reads back as the same request, names with
// spaces, quotes, a leading '-' or a keyword's spelling included.
@test
test_format_roundtrip :: proc(t: ^testing.T) {
	reqs := []control.Control_Request{
		{verb = .Ping},
		{verb = .App_Reload},
		{verb = .View_Ls, tree = true, json = true},
		{verb = .Group_New, name = "my proj", view_id = 1},
		{verb = .Group_Ls, json = true},
		{verb = .Group_Rename, group = "3", name = "new name"},
		{verb = .Group_Close, group = "ls"},
		{verb = .Tab_New, view_id = 1, group = "a \"b\"", session_id = 42},
		{verb = .Tab_New, session_id = 42, no_focus = true},
		{verb = .Tab_Close, tab = "."},
		{verb = .Tab_Detach, tab = "5"},
		{verb = .Tab_Select, tab = "new"},
		{verb = .Tab_Rename, tab = "3", name = "--auto"},
		{verb = .Tab_Rename, tab = "3", auto_rename = true},
		{verb = .Tab_Rename, tab = "c:\\x", name = "-dash"},
		{verb = .Tab_Move, tab = "2", index = 1},
		{verb = .Tab_Move, tab = "2", group = "proj"},
		{verb = .Tab_Ungroup, tab = "2"},
		{verb = .Session_Attach, session_id = 7},
		{verb = .Session_Focus},
		{verb = .Session_Swap, session_id = 7, other_id = 9},
		{verb = .Session_Split, session_id = 7, split_dir = .Vertical, ratio = 0.25, other_id = 10},
		{verb = .Session_Split, session_id = 7, split_dir = .Horizontal, no_focus = true},
		{verb = .Session_Split, split_dir = .Horizontal},
		{verb = .Session_Attach, session_id = 7, peer = "box"},
		{verb = .Session_Split, session_id = 7, other_id = 9, peer = "my box"},
		{verb = .Tab_New, session_id = 3, peer = "box"},
		{verb = .Popup_New},
		{verb = .Popup_New, name = "my \"logs\"", session_id = 42},
		{verb = .Popup_New, name = "--title"},
		{verb = .Popup_Ls, json = true},
		{verb = .Popup_Close, session_id = 42},
	}
	for r in reqs {
		line := control.control_format_request(r)
		back, err := control.control_parse_request(line)
		testing.expectf(t, err == .None, "roundtrip parse failed for %q: %v", line, err)
		testing.expectf(t, back == r, "%q: read back %v, wrote %v", line, back, r)
	}
	// A control character in a name becomes a space: the line stays one request.
	line := control.control_format_request({verb = .Tab_Rename, tab = "1", name = "a\nb"})
	testing.expect(t, !strings.contains(line, "\n"), "no newline inside a request")
	back, err := control.control_parse_request(line)
	testing.expect(t, err == .None && back.name == "a b", "the newline became a space")
}

// ctl.sock is strictly local and owner-only (docs/internal/SPEC.md §4): no line may
// assert another principal, so an as= prefix is no verb.
@test
test_principal_prefix_is_refused :: proc(t: ^testing.T) {
	for line in ([]string{"as=g ping", "as=laptop-b group ls", "as=g tab 1 close"}) {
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

// CLI arguments become one line that parses as the CLI meant: a title with
// spaces stays one ref, keywords and options stay words.
@test
test_args_line_keeps_each_argument :: proc(t: ^testing.T) {
	line := control.control_args_line({"tab", "my tab", "rename", "new \"name\""})
	req, err := control.control_parse_request(line)
	testing.expect(t, err == .None && req.verb == .Tab_Rename && req.tab == "my tab" && req.name == "new \"name\"", "spaces and quotes survive")
	req, err = control.control_parse_request(control.control_args_line({"tab", "3", "rename", "--auto"}))
	testing.expect(t, err == .None && req.auto_rename, "an option stays an option")
	req, err = control.control_parse_request(control.control_args_line({"tab", "new", "--group", "a b"}))
	testing.expect(t, err == .None && req.verb == .Tab_New && req.group == "a b", "a keyword stays a keyword")
	_, err = control.control_parse_request(control.control_args_line({"tab", ""}))
	testing.expect(t, err == .Missing_Arg, "an empty ref is no verb")
}

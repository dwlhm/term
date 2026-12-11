package cli

import "core:strings"
import "core:testing"
import proto "../../../packages/session_wire"
@(test)
test_block_parse_valid_forms :: proc(t: ^testing.T) {
	cases := []struct{ args: []string, want: Read_Block_Sel }{
		{{"1", "--block", "last"}, {.Last, 0}},
		{{"1", "--block", "1"}, {.Nth, 1}},
		{{"1", "--block=3"}, {.Nth, 3}},
		{{"1", "--block", "id:999"}, {.Id, 999}},
		{{"1", "--block=id:7", "--output", "json"}, {.Id, 7}},
	}
	for c in cases {
		opts, ok := app_cli_parse_read(c.args)
		testing.expect(t, ok, "valid --block form parses")
		testing.expect_value(t, opts.block, c.want)
	}
	opts, ok := app_cli_parse_read({"1", "--block", "last", "--until", "finish", "-t", "5"})
	testing.expect(t, ok, "--block last with --until finish parses")
	testing.expect_value(t, opts.until_count, 1)
}

@(test)
test_block_parse_forbidden :: proc(t: ^testing.T) {
	bad := [][]string{
		{"1", "--block"},
		{"1", "--block", "0"},
		{"1", "--block", "-1"},
		{"1", "--block", "abc"},
		{"1", "--block", "id:0"},
		{"1", "--block", "id:"},
		{"1", "--block", "last", "--elements"},
		{"1", "--block", "last", "--last"},
		{"1", "--block", "last", "-n", "5"},
		{"1", "--block", "last", "--tail"},
		{"1", "--block", "last", "--until", "prompt"},
		{"1", "--block", "last", "--until", "finish", "--until", "exit"},
		{"1", "--block", "2", "--until", "finish"},
		{"1", "--block", "id:4", "--until", "finish"},
	}
	for a in bad {
		opts, ok := app_cli_parse_read(a)
		testing.expectf(t, !ok, "%v rejected", a)
		testing.expectf(t, len(opts.err_msg) > 0, "%v has a message", a)
	}
}

@(test)
test_block_text_lines_verbatim :: proc(t: ^testing.T) {
	testing.expect_value(t, _block_text({"1", "2", "  x"}, false), "1\n2\n  x\n")
	testing.expect_value(t, _block_text({}, false), "")
}

@(test)
test_block_json_fields :: proc(t: ^testing.T) {
	m := proto.History_Meta{
		id = 4, command = "seq 1 2", cwd = "/tmp", has_exit_code = true, exit_code = 3,
		status = .Error, started_ns = 5_000_000, ended_ns = 9_000_000, gap = true,
	}
	got := _block_json(8, m, {"1", "2"})
	for want in ([]string{
		`"session":8`, `"id":4`, `"command":"seq 1 2"`, `"cwd":"/tmp"`, `"exit":3`,
		`"status":"error"`, `"started_ms":5`, `"ended_ms":9`, `"lines":["1","2"]`,
		`"truncated":false`, `"gap":true`, `"alt":false`,
	}) {
		testing.expectf(t, strings.contains(got, want), "json has %s: %s", want, got)
	}
	m.has_exit_code = false
	testing.expect(t, strings.contains(_block_json(8, m, {}), `"exit":null`), "no exit code is null")
}

@(test)
test_block_newer_id_only :: proc(t: ^testing.T) {
	old := []proto.History_Meta{{id = 2}, {id = 3}}
	_, found := _newer_block_id(old, 3)
	testing.expect(t, !found, "the block seen before waiting is not new")
	id, ok := _newer_block_id([]proto.History_Meta{{id = 2}, {id = 3}, {id = 4}}, 3)
	testing.expect(t, ok, "a later block is new")
	testing.expect_value(t, id, u32(4))
	_, any := _newer_block_id({}, 0)
	testing.expect(t, !any, "an empty history has nothing")
}

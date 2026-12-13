package cli

// Session refs are ids or exact live names (MSG_LIST rows).

import "core:os"
import "core:testing"
import proto "../../../packages/session_wire"
@(test)
test_ref_numeric_id_needs_no_rows :: proc(t: ^testing.T) {
	id, err := session_ref_from_rows(nil, "12")
	testing.expect_value(t, err.code, 0)
	testing.expect_value(t, id, u32(12))
}

@(test)
test_ref_unique_name :: proc(t: ^testing.T) {
	rows := []proto.Session_Row{
		{id = 3, name = "worker"},
		{id = 7, name = "inbox"},
	}
	id, err := session_ref_from_rows(rows, "inbox")
	testing.expect_value(t, err.code, 0)
	testing.expect_value(t, id, u32(7))
}

@(test)
test_ref_unknown_name :: proc(t: ^testing.T) {
	rows := []proto.Session_Row{{id = 3, name = "worker"}}
	id, err := session_ref_from_rows(rows, "ghost")
	testing.expect_value(t, id, u32(0))
	testing.expect_value(t, err.msg, "no session named ghost")
	testing.expect_value(t, err.code, 1)
}

@(test)
test_ref_duplicate_name_lists_ids :: proc(t: ^testing.T) {
	rows := []proto.Session_Row{
		{id = 7, name = "inbox"},
		{id = 3, name = "inbox"},
	}
	id, err := session_ref_from_rows(rows, "inbox")
	testing.expect_value(t, id, u32(0))
	testing.expect_value(t, err.msg, "name inbox matches sessions 3, 7 — use the id")
	testing.expect_value(t, err.code, 2)
}

@(test)
test_ref_live_name_wins_over_exited :: proc(t: ^testing.T) {
	rows := []proto.Session_Row{
		{id = 3, name = "inbox", state = .Exit},
		{id = 7, name = "inbox", state = .Running},
	}
	id, err := session_ref_from_rows(rows, "inbox")
	testing.expect_value(t, err.code, 0)
	testing.expect_value(t, id, u32(7))

	gone, gerr := session_ref_from_rows(rows[:1], "inbox")
	testing.expect_value(t, gerr.code, 0)
	testing.expect_value(t, gone, u32(3))
}

@(test)
test_ref_dot_resolves_self_session_id :: proc(t: ^testing.T) {
	old, had := os.lookup_env("TERM_SESSION_ID", context.allocator)
	defer {
		if had do os.set_env("TERM_SESSION_ID", old)
		else do os.unset_env("TERM_SESSION_ID")
		delete(old)
	}

	os.set_env("TERM_SESSION_ID", "77")
	id, err := session_ref_from_rows(nil, ".")
	testing.expect_value(t, err.code, EXIT_OK)
	testing.expect_value(t, id, u32(77))

	os.unset_env("TERM_SESSION_ID")
	_, missing_err := session_ref_from_rows(nil, ".")
	testing.expect_value(t, missing_err.code, EXIT_USAGE)
}

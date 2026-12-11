package feature_session_core_tests

// Session ids are never 0 (0 means "no session" on the wire and in
// lookups) and never one still in use, also after their counter wraps.

import "core:testing"
import core ".."

@(test)
test_session_ids_skip_0_and_live_ones_after_a_wrap :: proc(t: ^testing.T) {
	c := core.core_new()
	defer core.core_destroy(c)
	core.core_session_adopt(c, -1, {id = max(u32), size = {cols = 80, rows = 24}})
	core.core_session_adopt(c, -1, {id = 1, size = {cols = 80, rows = 24}})
	if !testing.expect(t, core.core_session_find(c, max(u32)) != nil, "a held max(u32) is adopted") do return
	c.next_id = max(u32)
	id := core.core_session_new_id(c)
	testing.expect_value(t, id, u32(2)) // max(u32) and 1 are held, 0 is never an id
	testing.expect(t, core.core_session_find(c, id) == nil, "the new id is free")
}

@(test)
test_session_adopt_refuses_id_0 :: proc(t: ^testing.T) {
	c := core.core_new()
	defer core.core_destroy(c)
	core.core_session_adopt(c, -1, {id = 0, size = {cols = 80, rows = 24}})
	testing.expect(t, core.core_session_find(c, 0) == nil, "no session answers to id 0")
	n := 0
	for &s in c.sessions do if s.used do n += 1
	testing.expect_value(t, n, 0)
}

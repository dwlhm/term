package feature_session_core_tests

import "core:testing"
import "core:time"
import proto "../../session_proto"
import core ".."

Catalog_Entry :: struct {
	msg:    u8,
	cls:    proto.Grant_Class,
	scoped: bool,
}

CATALOG_TABLE := [?]Catalog_Entry{
	{proto.MSG_CREATE, .Spawn, false},
	{proto.MSG_KILL, .Kill, true},
	{proto.MSG_SESSION_SIZE, .Shape, true},
	{proto.MSG_ATTACH, .Observe, true},
	{proto.MSG_OBSERVE, .Observe, true},
	{proto.MSG_READ, .Observe, true},
	{proto.MSG_WATCH, .Observe, true},
	{proto.MSG_SNAPSHOT, .Observe, true},
	{proto.MSG_SETTLE, .Observe, true},
	{proto.MSG_ELEMENTS, .Observe, true},
	{proto.MSG_QUEUE_LIST, .Observe, true},
	{proto.MSG_QUEUE_SHOW, .Observe, true},
	{proto.MSG_QUEUE_WAIT, .Observe, true},
	{proto.MSG_BLOCK_SUB, .Observe, true},
	{proto.MSG_SEND, .Act, true},
	{proto.MSG_SESSION_SIGNAL, .Act, true},
	{proto.MSG_ACT, .Act, true},
	{proto.MSG_LEASE, .Act, true},
	{proto.MSG_LEASE_RELEASE, .Act, true},
	{proto.MSG_LEASE_MODE, .Act, true},
	{proto.MSG_TELL, .Message, true},
	{proto.MSG_QUEUE_CLAIM, .Message, true},
	{proto.MSG_QUEUE_RELEASE, .Message, true},
	{proto.MSG_QUEUE_SET, .Message, true},
	{proto.MSG_QUEUE_UNCLAIM_WAIT, .Message, true},
}

OWNER_TABLE := [?]u8{proto.MSG_SHUTDOWN, proto.MSG_CLIENTS, proto.MSG_CLIENT_KICK, proto.MSG_CLIENT_DETACH, proto.MSG_CLIENT_REVOKE, proto.MSG_PAIR_START, proto.MSG_PAIR_CONFIRM}

// DISPATCHED_VIEWER_REQUESTS enumerates every kind handled by core_viewer_request
// (src/features/session_core/core_viewer_req.odin:17-47).
// Note: Odin does not have compile-time AST reflection to read switch cases across files,
// so this list explicitly enumerates the 32 dispatched kinds to ensure every dispatched
// request belongs to exactly one partition table.
DISPATCHED_VIEWER_REQUESTS := [?]u8{
	proto.MSG_LIST,
	proto.MSG_CREATE,
	proto.MSG_ATTACH,
	proto.MSG_KILL,
	proto.MSG_SHUTDOWN,
	proto.MSG_OBSERVE,
	proto.MSG_READ,
	proto.MSG_SEND,
	proto.MSG_WATCH,
	proto.MSG_BLOCK_SUB,
	proto.MSG_SNAPSHOT,
	proto.MSG_SETTLE,
	proto.MSG_ACT,
	proto.MSG_LEASE,
	proto.MSG_LEASE_RELEASE,
	proto.MSG_LEASE_MODE,
	proto.MSG_ELEMENTS,
	proto.MSG_NARROW,
	proto.MSG_CLIENTS,
	proto.MSG_CLIENT_KICK,
	proto.MSG_CLIENT_DETACH,
	proto.MSG_CLIENT_REVOKE,
	proto.MSG_PAIR_START,
	proto.MSG_PAIR_CONFIRM,
	proto.MSG_SESSION_SIGNAL,
	proto.MSG_SESSION_SIZE,
	proto.MSG_TELL,
	proto.MSG_QUEUE_LIST,
	proto.MSG_QUEUE_SHOW,
	proto.MSG_QUEUE_CLAIM,
	proto.MSG_QUEUE_RELEASE,
	proto.MSG_QUEUE_WAIT,
	proto.MSG_QUEUE_SET,
	proto.MSG_QUEUE_UNCLAIM_WAIT,
}

@(test)
test_catalog_class_map :: proc(t: ^testing.T) {
	for entry in CATALOG_TABLE {
		cls, scoped, gated, ok := core._action_of(entry.msg)
		testing.expectf(t, gated && ok, "msg %d must be gated with valid class", entry.msg)
		testing.expectf(t, cls == entry.cls, "msg %d expected class %v, got %v", entry.msg, entry.cls, cls)
		testing.expectf(t, scoped == entry.scoped, "msg %d expected scoped %v, got %v", entry.msg, entry.scoped, scoped)
	}
	for msg in OWNER_TABLE {
		_, _, gated, ok := core._action_of(msg)
		testing.expectf(t, gated && !ok, "owner msg %d must be gated and not a guest class", msg)
	}
	for msg in core.CORE_UNGATED_REQUESTS {
		_, _, gated, _ := core._action_of(msg)
		testing.expectf(t, !gated, "msg %d should be ungated", msg)
	}
}

@(test)
test_catalog_enumeration_0_to_255 :: proc(t: ^testing.T) {
	// Verify that every kind dispatched by core_viewer_request is in exactly one table
	for b in DISPATCHED_VIEWER_REQUESTS {
		in_cat := _in_catalog(b)
		in_owner := _in_owner(b)
		in_ungated := _in_ungated(b)
		count := (1 if in_cat else 0) + (1 if in_owner else 0) + (1 if in_ungated else 0)
		testing.expectf(t, count == 1, "dispatched msg %d must belong to exactly 1 partition (got %d)", b, count)
	}

	for k in 0 ..= 255 {
		b := u8(k)
		in_cat := _in_catalog(b)
		in_owner := _in_owner(b)
		in_ungated := _in_ungated(b)
		is_known := in_cat || in_owner || in_ungated
		if is_known {
			count := (1 if in_cat else 0) + (1 if in_owner else 0) + (1 if in_ungated else 0)
			testing.expectf(t, count == 1, "known msg %d must belong to exactly 1 partition (got %d)", b, count)
		} else {
			_, _, gated, ok := core._action_of(b)
			testing.expectf(t, gated && !ok, "unknown msg %d must default to gated Forbidden", b)
		}
	}
}

@(private = "file")
_in_catalog :: proc(b: u8) -> bool {
	for e in CATALOG_TABLE do if e.msg == b do return true
	return false
}

@(private = "file")
_in_owner :: proc(b: u8) -> bool {
	for o in OWNER_TABLE do if o == b do return true
	return false
}

@(private = "file")
_in_ungated :: proc(b: u8) -> bool {
	for u in core.CORE_UNGATED_REQUESTS do if u == b do return true
	return false
}

@(test)
test_G_L1_unnamed_class_denied :: proc(t: ^testing.T) {
	v: core.Core_Viewer
	v.guest_kind = .Local
	v.contract = {}
	for cls in proto.Grant_Class {
		greq := proto.Guest_Req{cls = cls, target_own = true, session_id = 1, now = 0}
		testing.expectf(t, !proto.contract_allows(v.contract, greq, v.guest_kind), "omitted class %v must be denied", cls)
	}
	s := core.Core_Session{id = 1}
	testing.expect(t, !core.core_viewer_may_read(&v, &s), "may_read must be denied on omitted observe")
}

@(test)
test_G_L2_empty_field_denied :: proc(t: ^testing.T) {
	v: core.Core_Viewer
	v.guest_kind = .Local
	v.contract.spawn = {
		omitted = false,
		rule = {max = {present = true, limit = 0}, expiry = {use_limit = .Unlimited, duration = time.Hour}},
	}
	v.contract.observe = {
		omitted = false,
		rule = {sessions = {}, expiry = {use_limit = .Unlimited, duration = time.Hour}},
	}
	v.contract.act = {
		omitted = false,
		rule = {sessions = {}, expiry = {use_limit = .Unlimited, duration = time.Hour}},
	}

	req_spawn := proto.Guest_Req{cls = .Spawn, used = 0, now = 0}
	testing.expect(t, !proto.contract_allows(v.contract, req_spawn, v.guest_kind), "spawn with limit 0 must be denied")

	req_obs := proto.Guest_Req{cls = .Observe, target_own = true, session_id = 1, now = 0}
	testing.expect(t, !proto.contract_allows(v.contract, req_obs, v.guest_kind), "observe with missing sessions must be denied")

	req_act := proto.Guest_Req{cls = .Act, target_own = true, session_id = 1, now = 0}
	testing.expect(t, !proto.contract_allows(v.contract, req_act, v.guest_kind), "act with missing sessions must be denied")
}

@(test)
test_G_L8_local_full :: proc(t: ^testing.T) {
	v: core.Core_Viewer
	v.guest_kind = .Local
	v.contract = core.CORE_CONTRACT_LOCAL

	for cls in proto.Grant_Class {
		greq := proto.Guest_Req{cls = cls, target_own = false, session_id = 42, session_name = "test", now = 0}
		testing.expectf(t, proto.contract_allows(v.contract, greq, v.guest_kind), "CORE_CONTRACT_LOCAL must allow class %v", cls)
	}
	s := core.Core_Session{id = 42}
	testing.expect(t, core.core_viewer_may_read(&v, &s), "CORE_CONTRACT_LOCAL must allow read on any session")
}

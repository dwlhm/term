package feature_session_proto

// Term's two protocols on packages/ipc, as Protocol values (IPC spec 7.3,
// 7.10), built from the message kinds of this package (msg*.odin).
//
// Both links keep term's HELLO = 10 and FAIL = 84. The holder link stays
// 0.0.2 byte for byte, since a holder lives through upgrades. The session
// link is 0.16.0: every channel 0 frame starts with u32 req; an attach takes
// state-sync frames or a read-only raw stream (no PTY bytes to parse, no
// typing as bytes); detaching is a CLOSE on the attach channel.

import ipc "../../../packages/ipc"

HOLDER_VERSION  :: ipc.Version{0, 0, 2}
SESSION_VERSION :: ipc.Version{0, 16, 0}
HISTORY_VERSION :: ipc.Version{0, 1, 0}

// A client that sends nothing for SESSION_IDLE_MS is dropped (D16, Q6);
// every client says something at least every SESSION_KEEPALIVE_MS while it
// waits, so only a dead or stuck one ever is.
SESSION_IDLE_MS      :: 60_000
SESSION_KEEPALIVE_MS :: 20_000

STREAM_PROTO_VERSION :: 2 // WELCOME's version on the holder link (HOLDER_VERSION packed)

@(rodata)
session_catalog := [?]ipc.Msg_Spec{
	{request = MSG_LIST, answer = MSG_SESSIONS},
	{request = MSG_CREATE, answer = MSG_ATTACHED},
	{request = MSG_KILL, answer = MSG_OK},
	{request = MSG_SHUTDOWN, answer = MSG_OK},
	{request = MSG_ATTACH, answer = MSG_ATTACHED},
	{request = MSG_OBSERVE, answer = MSG_OBSERVE_RESULT},
	{request = MSG_READ, answer = MSG_TEXT},
	{request = MSG_WATCH, answer = MSG_WATCH_RESULT},
	{request = MSG_SEND, answer = MSG_OK},
	{request = MSG_SESSION_SIGNAL, answer = MSG_OK},
	{request = MSG_SESSION_SIZE, answer = MSG_OK},
	{request = MSG_SNAPSHOT, answer = MSG_SNAPSHOT_RESULT},
	{request = MSG_SETTLE, answer = MSG_SETTLE_RESULT},
	{request = MSG_ACT, answer = MSG_ACT_RESULT},
	{request = MSG_LEASE, answer = MSG_OK},
	{request = MSG_LEASE_RELEASE, answer = MSG_OK},
	{request = MSG_LEASE_MODE, answer = MSG_OK},
	{request = MSG_ELEMENTS, answer = MSG_ELEMENTS_RESULT},
	{request = MSG_NARROW, answer = MSG_OK},
	{request = MSG_GUEST_START, answer = MSG_GUEST_STARTED},
	{request = MSG_CLIENTS, answer = MSG_CLIENTS_RESULT},
	{request = MSG_CLIENT_KICK, answer = MSG_OK},
	{request = MSG_CLIENT_DETACH, answer = MSG_OK},
	{request = MSG_CLIENT_REVOKE, answer = MSG_OK},
	{request = MSG_PAIR_START, answer = MSG_PAIR_RESULT},
	{request = MSG_PAIR_CODE, notice = true},
	{request = MSG_PAIR_CONFIRM, answer = MSG_PAIR_RESULT},
	{request = MSG_TELL, answer = MSG_TELL_RESULT},
	{request = MSG_QUEUE_LIST, answer = MSG_QUEUE_LIST_RESULT},
	{request = MSG_QUEUE_SHOW, answer = MSG_QUEUE_SHOW_RESULT},
	{request = MSG_QUEUE_CLAIM, answer = MSG_QUEUE_CLAIM_RESULT},
	{request = MSG_QUEUE_RELEASE, answer = MSG_OK},
	{request = MSG_QUEUE_WAIT, answer = MSG_QUEUE_WAIT_RESULT},
	{request = MSG_QUEUE_SET, answer = MSG_OK},
	{request = MSG_QUEUE_UNCLAIM_WAIT, answer = MSG_OK},
	{request = MSG_EVENT, notice = true},
	{request = MSG_FINISH, notice = true},
	{request = MSG_BLOCK, notice = true},
	{request = MSG_BLOCK_SUB, answer = MSG_OK},
	{request = MSG_REMOVED, notice = true},
	{request = MSG_LEASE_EVENT, notice = true},
}

// holder: core ↔ holder, a Link (no catalog, no req).
holder :: proc() -> ipc.Protocol {
	return {
		name = "term holder",
		version = HOLDER_VERSION,
		roles = {int(Stream_Role.Core)},
		hello_kind = MSG_HELLO,
		fail_kind = MSG_FAIL,
	}
}

// session: viewers and CLIs ↔ core, a Server/Client.
session :: proc() -> ipc.Protocol {
	return {
		name = "term session",
		version = SESSION_VERSION,
		roles = {int(Stream_Role.Viewer), int(Stream_Role.Cli), int(Stream_Role.Derived)},
		catalog = session_catalog[:],
		hello_kind = MSG_HELLO,
		fail_kind = MSG_FAIL,
	}
}

@(rodata)
history_catalog := [?]ipc.Msg_Spec{
	{request = MSG_HISTORY_LIST, answer = MSG_HISTORY_LIST_RESULT},
	{request = MSG_HISTORY_READ, answer = MSG_HISTORY_BLOCK},
}

// history: clients ↔ history tier, a Server/Client.
history :: proc() -> ipc.Protocol {
	return {
		name = "term history",
		version = HISTORY_VERSION,
		roles = {int(Stream_Role.Cli)},
		catalog = history_catalog[:],
		hello_kind = MSG_HELLO,
		fail_kind = MSG_FAIL,
	}
}

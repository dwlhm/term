package session_wire

// Term's two protocols on packages/ipc, as Protocol values (IPC spec 7.3,
// 7.10), built from the message kinds of this package (msg*.odin).
//
// Both links keep term's HELLO = 10 and FAIL = 84. The holder link's HELLO
// stays 0.0.2 byte for byte (P33), since a holder lives through upgrades and
// one from an older build must still take a new core. What it can do is
// told by WELCOME's version instead (STREAM_PROTO_VERSION). The session
// link is 0.22.0: every channel 0 frame starts with u32 req; an attach takes
// state-sync frames or a read-only raw stream (no PTY bytes to parse, no
// typing as bytes); detaching is a CLOSE on the attach channel.

import codec "../ipc/codec"

HOLDER_VERSION  :: codec.Version{0, 0, 2}
SESSION_VERSION :: codec.Version{0, 22, 0}
HISTORY_VERSION :: codec.Version{0, 1, 0}

// A client that sends nothing for SESSION_IDLE_MS is dropped (D16, Q6);
// every client says something at least every SESSION_KEEPALIVE_MS while it
// waits, so only a dead or stuck one ever is.
SESSION_IDLE_MS      :: 60_000
SESSION_KEEPALIVE_MS :: 20_000

// STREAM_PROTO_VERSION: WELCOME's version on the holder link. 3 added
// MSG_INPUT_TAKEN (input credit). A core also takes STREAM_PROTO_LEGACY: a
// holder lives through core upgrades, so one from an older build keeps its
// sessions; it reports no credit, and its input is bounded as before.
STREAM_PROTO_VERSION :: 3
STREAM_PROTO_LEGACY  :: 2

// RETIRED_KINDS: channel 0 kinds of messages taken out of the session link,
// never given to another message (an old client must get FAIL, not a
// different answer). 0.17.0 retired the task queue: TELL 74, QUEUE_LIST 75,
// QUEUE_SHOW 76, QUEUE_CLAIM 79, TELL_RESULT 91, QUEUE_LIST_RESULT 96,
// QUEUE_SHOW_RESULT 98, QUEUE_CLAIM_RESULT 100, QUEUE_RELEASE 101,
// QUEUE_WAIT 102, QUEUE_SET 121, QUEUE_UNCLAIM_WAIT 122. (QUEUE_WAIT_RESULT
// shared 120 with BLOCK, which keeps it.) 0.20.0 retired the core's E2E
// pairing (termbridge pairs nodes now): PAIR_START 125, PAIR_CODE 126,
// PAIR_CONFIRM 127, PAIR_RESULT 128. 0.22.0 retired guests of a process
// tree (a confined session took their place, CREATE 0.21.0): GUEST_START
// 124, GUEST_STARTED 81.
RETIRED_KINDS :: [?]u8{74, 75, 76, 79, 81, 91, 96, 98, 100, 101, 102, 121, 122, 124, 125, 126, 127, 128}

@(rodata)
session_catalog := [?]codec.Msg_Spec{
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
	{request = MSG_CLIENTS, answer = MSG_CLIENTS_RESULT},
	{request = MSG_CLIENT_KICK, answer = MSG_OK},
	{request = MSG_CLIENT_DETACH, answer = MSG_OK},
	{request = MSG_CLIENT_REVOKE, answer = MSG_OK},
	{request = MSG_EVENT, notice = true},
	{request = MSG_FINISH, notice = true},
	{request = MSG_BLOCK, notice = true},
	{request = MSG_BLOCK_SUB, answer = MSG_OK},
	{request = MSG_REMOVED, notice = true},
	{request = MSG_LEASE_EVENT, notice = true},
}

// holder: core ↔ holder, a Link (no catalog, no req).
holder :: proc() -> codec.Protocol {
	return {
		name = "term holder",
		version = HOLDER_VERSION,
		roles = {int(Stream_Role.Core)},
		hello_kind = MSG_HELLO,
		fail_kind = MSG_FAIL,
	}
}

// session: viewers and CLIs ↔ core, a Server/Client.
session :: proc() -> codec.Protocol {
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
history_catalog := [?]codec.Msg_Spec{
	{request = MSG_HISTORY_LIST, answer = MSG_HISTORY_LIST_RESULT},
	{request = MSG_HISTORY_READ, answer = MSG_HISTORY_BLOCK},
}

// history: clients ↔ history tier, a Server/Client.
history :: proc() -> codec.Protocol {
	return {
		name = "term history",
		version = HISTORY_VERSION,
		roles = {int(Stream_Role.Cli)},
		catalog = history_catalog[:],
		hello_kind = MSG_HELLO,
		fail_kind = MSG_FAIL,
	}
}

package feature_session_proto

// Requests between parties (docs/PROTOCOL.md "Requests"): one party asks a
// session to process something (TELL) and gets exactly one result back. A
// worker of that session takes it (NEXT), may report progress (PROGRESS) and
// answers (ANSWER). There is no queue: with no worker waiting, a TELL is
// rejected at once. TELL, NEXT, ANSWER and PROGRESS start with the session
// they act on (grant: input to it), as does UNLISTEN, which withdraws a
// NEXT; CANCEL and RESULT name a request.

MSG_TELL          :: u8(74)  // Tell_Request → MSG_TELL_RESULT Accepted | Rejected (wait: MSG_TELL_PROGRESS Accepted, Progress…, then MSG_TELL_RESULT Finished) | MSG_FAIL
MSG_CANCEL        :: u8(75)  // u64 request → MSG_OK | MSG_FAIL (its sender, or a client that may give the target input)
MSG_NEXT          :: u8(76)  // Next_Request → MSG_REQUEST when one comes | MSG_FAIL (Timeout, Exited: the session ended)
MSG_ANSWER        :: u8(79)  // Answer_Msg → MSG_OK | MSG_FAIL: the request ends with text
MSG_PROGRESS      :: u8(100) // Answer_Msg → MSG_OK | MSG_FAIL: the request's progress note
MSG_UNLISTEN      :: u8(102) // Unlisten_Request → MSG_OK | MSG_FAIL 1: this connection's NEXT (its req) stops waiting (it fails 1)
MSG_RESULT        :: u8(101) // Result_Request → MSG_TELL_RESULT Running | Finished (wait: MSG_TELL_PROGRESS Progress… first with follow) | MSG_FAIL
MSG_TELL_RESULT   :: u8(89)  // Tell_Result
MSG_REQUEST       :: u8(91)  // Next_Result: the request a worker took
MSG_TELL_PROGRESS :: u8(96)  // Tell_Result: a progress answer of a waiting TELL or RESULT
MSG_REQUEST_ENDED :: u8(98)  // Request_Ended, core → the worker that took it, when it ends without its answer

TELL_BODY_MAX     :: 16 * 1024 // a request's body
TELL_TEXT_MAX     :: 64 * 1024 // its result (head and tail kept around a marker)
TELL_PROGRESS_MAX :: 4 * 1024  // its progress note
RESULT_MAX_IDS    :: 8         // requests one RESULT names

Tell_Request :: struct {
	to:         u32,
	from:       u32, // the sender's own session ($TERM_SESSION_ID), 0 = outside term
	timeout_ms: u32, // 0 = the core's default (30 min)
	parent:     u64, // the request of from this one serves (0 = the only one from runs, if any)
	wait:       bool, // this connection gets the progress and the result
	body:       string,
}

Tell_Reject :: enum u8 {
	None,
	Empty,         // no body
	Too_Large,     // body over TELL_BODY_MAX
	Busy,          // every worker of the target is taken
	Not_Listening, // no worker waits in NEXT
	Full,          // too many requests in flight
}

Tell_Status :: enum u8 {
	Done,
	Failed,    // the worker answered failed
	Cancelled, // its sender cancelled it, stopped waiting or its session ended; or the request it served ended
	Timeout,
	Error,     // the target session ended, or the worker holding it went away
}

Tell_Phase :: enum u8 {
	Accepted = 1, // started; a waiting sender gets Progress and Finished next
	Rejected,
	Running,      // a RESULT read: still runs (progress so far)
	Progress,
	Finished,
}

Tell_Result :: struct {
	id:       u64,
	phase:    Tell_Phase,
	reject:   Tell_Reject,
	status:   Tell_Status,
	from, to: u32,
	progress: string,
	text:     string,
}

// Next_Request: a worker of sid waits for one request. hold: the request it
// takes ends (Error) when this connection goes, and it hears MSG_REQUEST_ENDED;
// without hold another client may answer it later (`term session next`).
Next_Request :: struct {
	sid:        u32,
	timeout_ms: u32, // 0 = wait until one comes
	hold:       bool,
}

// Unlisten_Request: the NEXT of this connection sent as req (its ticket) on
// sid stops waiting, so it takes no request nobody would handle.
Unlisten_Request :: struct {
	sid: u32,
	req: u32,
}

Next_Result :: struct {
	id:     u64,
	from:   u32,
	parent: u64,
	body:   string,
}

// Answer_Msg: MSG_ANSWER (final) or MSG_PROGRESS for a request sid took.
Answer_Msg :: struct {
	sid:    u32,
	id:     u64,
	failed: bool,
	text:   string,
}

// Result_Request: wait = answer when one of ids ends (follow: on progress
// too); otherwise read ids[0] now. The sender reading a finished result takes
// it (it is forgotten).
Result_Request :: struct {
	wait:       bool,
	follow:     bool,
	timeout_ms: u32,
	ids:        [RESULT_MAX_IDS]u64,
	n_ids:      u32,
}

Request_Ended :: struct {
	sid:    u32,
	id:     u64,
	status: Tell_Status,
}

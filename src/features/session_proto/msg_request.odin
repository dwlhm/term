package feature_session_proto

// Internal per-session queue protocol (Kompas v3, FM-1 Queue.tla):
//   session id = 54 · task (req) = 54#7 · thread message = 54#7.3
// Every request begins with `session: u32` so core_grant.odin enforces
// target-scoped grants uniformly (message -> Input, observe -> Read).

MSG_TELL               :: u8(74)  // Queue_Tell_Request -> MSG_TELL_RESULT | MSG_FAIL
MSG_QUEUE_LIST         :: u8(75)  // Queue_List_Request -> MSG_QUEUE_LIST_RESULT | MSG_FAIL
MSG_QUEUE_SHOW         :: u8(76)  // Queue_Show_Request -> MSG_QUEUE_SHOW_RESULT | MSG_FAIL
MSG_QUEUE_CLAIM        :: u8(79)  // Queue_Claim_Request -> MSG_QUEUE_CLAIM_RESULT | MSG_FAIL
MSG_QUEUE_RELEASE      :: u8(101) // Queue_Release_Request -> MSG_OK | MSG_FAIL
MSG_QUEUE_WAIT         :: u8(102) // Queue_Wait_Request -> MSG_QUEUE_WAIT_RESULT | MSG_FAIL
MSG_QUEUE_SET          :: u8(121) // Queue_Set_Request -> MSG_OK | MSG_FAIL
MSG_QUEUE_UNCLAIM_WAIT :: u8(122) // Queue_Unclaim_Wait_Request -> MSG_OK | MSG_FAIL

MSG_TELL_RESULT        :: u8(91)  // Queue_Tell_Result
MSG_QUEUE_LIST_RESULT  :: u8(96)  // Queue_List_Result
MSG_QUEUE_SHOW_RESULT  :: u8(98)  // Queue_Show_Result
MSG_QUEUE_CLAIM_RESULT :: u8(100) // Queue_Claim_Result
MSG_QUEUE_WAIT_RESULT  :: u8(120) // Queue_Wait_Result

QUEUE_TEXT_MAX          :: 16 * 1024
QUEUE_CAP_MAX           :: 256
QUEUE_MAX_CLAIM_MAX     :: 64
QUEUE_DEFAULT_CAP       :: 64
QUEUE_DEFAULT_MAX_CLAIM :: 4
// QUEUE_LIST_MAX: the most tasks a queue holds, live and finished together,
// so every QUEUE_LIST answer decodes (a core drops the oldest finished first).
QUEUE_LIST_MAX          :: QUEUE_CAP_MAX * 4

Queue_Urgency :: enum u8 {
	Low      = 1,
	Normal   = 2,
	High     = 3,
	Critical = 4,
}

Queue_State :: enum u8 {
	Pending   = 1,
	Claimed   = 2,
	Done      = 3,
	Cancelled = 4,
	Timeout   = 5,
}

Queue_Done_Result :: enum u8 {
	None = 0,
	Ok   = 1,
	Fail = 2,
}

Queue_Tell_Action :: enum u8 {
	Create    = 1,
	Reply     = 2,
	Done_Ok   = 3,
	Done_Fail = 4,
	Cancel    = 5,
}

Queue_Wait_For :: enum u8 {
	Done  = 1,
	Reply = 2,
}

Queue_Task_Id :: struct {
	session: u32,
	seq:     u32,
}

Queue_Tell_Request :: struct {
	session:    u32,
	seq:        u32, // 0 for Create; >0 for Reply/Done/Cancel
	from:       u32, // $TERM_SESSION_ID of sender (0 = outside term)
	action:     Queue_Tell_Action,
	urgency:    Queue_Urgency,
	timeout_ms: u32, // 0 = core default
	text:       string,
}

Queue_Tell_Result :: struct {
	session:     u32,
	seq:         u32,
	msg_seq:     u32, // >0 if a message was appended
	state:       Queue_State,
	urgency:     Queue_Urgency,
	done_result: Queue_Done_Result,
}

Queue_List_Request :: struct {
	session:        u32,
	filter_state:   u8, // 0 = all, else Queue_State
	filter_urgency: u8, // 0 = all, else Queue_Urgency
}

Queue_Task_Summary :: struct {
	session:           u32,
	seq:               u32,
	from:              u32,
	state:             Queue_State,
	urgency:           Queue_Urgency,
	done_result:       Queue_Done_Result,
	claimer_session:   u32,
	claimer_principal: string,
	msg_count:         u32,
	text:              string,
}

Queue_List_Result :: struct {
	session:   u32,
	cap:       u32,
	max_claim: u32,
	tasks:     []Queue_Task_Summary,
}

Queue_Show_Request :: struct {
	session:   u32,
	seq:       u32,
	since_msg: u32, // 0 = all messages, else msg.seq > since_msg
}

Queue_Message_View :: struct {
	seq:  u32,
	from: u32,
	text: string,
}

Queue_Show_Result :: struct {
	task:     Queue_Task_Summary,
	messages: []Queue_Message_View,
}

Queue_Claim_Request :: struct {
	session:        u32,
	seq:            u32, // 0 = highest-urgency pending; >0 = specific task
	worker_session: u32, // $TERM_SESSION_ID of claiming worker (0 = outside term)
	max_count:      u32, // 0 or 1 = single task; up to QUEUE_MAX_CLAIM_MAX
	timeout_ms:     u32, // 0 = wait forever unless no_wait
	no_wait:        bool,
}

Queue_Claim_Result :: struct {
	tasks: []Queue_Task_Summary,
}

Queue_Release_Request :: struct {
	session:        u32,
	seq:            u32,
	worker_session: u32,
}

Queue_Wait_Request :: struct {
	session:    u32,
	seq:        u32,
	since_msg:  u32,
	timeout_ms: u32, // 0 = wait forever
	wait_for:   Queue_Wait_For,
}

Queue_Wait_Result :: struct {
	task:          Queue_Task_Summary,
	last_msg_seq:  u32,
	last_msg_from: u32,
	last_msg_text: string,
}

Queue_Set_Request :: struct {
	session:   u32,
	max_claim: u32, // 0 = unchanged
	cap:       u32, // 0 = unchanged
}

Queue_Unclaim_Wait_Request :: struct {
	session: u32,
	req:     u32,
}


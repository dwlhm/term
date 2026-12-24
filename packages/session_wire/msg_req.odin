package session_wire

// Bodies of the channel 0 requests that have no struct of their own
// elsewhere (msg.odin, msg_auto.odin). The core reads each
// with ipc.request_decode and the matching dec_* of codec_req.odin.

Empty_Request :: struct {} // LIST

// Create_Request: raw is the Spawn_Msg as sent, forwarded to the holder.
Create_Request :: struct {
	spec: Spawn_Msg,
	raw:  []u8,  // the Spawn_Msg bytes, forwarded to the holder as they came
	caps: u64,   // tail: state_sync.Caps for the creator's attach (Attach_Msg.caps)
	budget_min, budget_max: u64, // tail after caps (Attach_Msg)
	model:  u32, // tail after the budget (Attach_Msg)
	// tail after model (0.21.0): the session's processes act under contract,
	// as principal (NARROW's rules; "" = the creator's), cut by what the
	// creator has. A creator without the local grant confines its sessions
	// to its own grant whether it asks or not.
	confine:   bool,
	contract:  Contract,
	principal: string, // a view into the body
}

Observe_Request :: struct {
	id, lines: u32,
}

Read_Request :: struct {
	id, history: u32, // history: scrollback lines
	last:        bool,
}

Send_Request :: struct {
	id:    u32,
	bytes: []u8, // the rest of the body: raw bytes for the program
}

Signal_Request :: struct {
	id:     u32,
	signal: i32,
}

Size_Request :: struct {
	id:   u32,
	size: Size_Msg,
}

Lease_Request :: struct {
	id:    u32,
	owner: string,
}

// Lease_Flag_Request: LEASE_RELEASE (on = flush the held input) and
// LEASE_MODE (on = pass a person's input through).
Lease_Flag_Request :: struct {
	id: u32,
	on: bool,
}

Act_Request :: struct {
	id:      u32,
	kind:    Act_Kind,
	n_keys:  int,
	keys:    [ACT_KEYS_MAX]Act_Key,
	paste:   bool,
	text:    string,
	mouse:   Act_Mouse,
	n_items: int,
	items:   [ACT_ITEMS_MAX]Act_Batch_Item,
}

// Narrow_Request: the contract a connection keeps from now on; it may only
// narrow what it has (an adapter's or plugin's own hands, D21). Durations in
// it count from the moment it is accepted. principal ("" = keep) names who
// the connection acts as from now on; only a connection with the local
// transport's contract names one, so only once. remote marks an inbound
// bridge: it can only turn a Local connection Remote, never back.
Narrow_Request :: struct {
	contract:  Contract,
	principal: string, // ≤ NARROW_PRINCIPAL_MAX bytes, printable, never "local"; a view into the body
	remote:    bool,
}

NARROW_PRINCIPAL_MAX :: 64

NARROW_MAX_SESSIONS :: 64

// Client_Row: one connected client, as `termctl grant ls` shows it.
Client_Row :: struct {
	id:        u32, // stable while it stays connected
	role:      Stream_Role,
	control:   bool, // false = observe
	local:     bool, // the local transport's full grant
	principal: string,
	idle_s:    u32, // since it last sent anything
	attaches:  []Client_Attach,
	remote:    bool, // an inbound bridge, not a local or locally narrowed client
}

Client_Attach :: struct {
	session: u32,
	observe: bool,
	frames:  bool, // state sync; false = a raw stream
}

Client_Detach_Request :: struct {
	client, session: u32,
}

CLIENT_MAX_ATTACHES :: 32 // per row on the wire

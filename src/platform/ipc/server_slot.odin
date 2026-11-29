package platform_ipc

// Slot helpers for Server: queueing events and slot-handle conversion.
// Placed here to keep server_impl.odin within 250 lines.

@(private)
_server_push :: proc(k: ^_Server, ev: Server_Event) {
	if k.ev_len == len(k.events) do return // cannot happen: 2 events per slot + Down fit
	k.events[(k.ev_head + k.ev_len) % len(k.events)] = ev
	k.ev_len += 1
}

@(private)
_server_pop :: proc(k: ^_Server) -> (ev: Server_Event, ok: bool) {
	if k.ev_len == 0 do return
	ev = k.events[k.ev_head]
	k.ev_head = (k.ev_head + 1) % len(k.events)
	k.ev_len -= 1
	return ev, true
}

@(private)
_peer_of :: proc(k: ^_Server, p: Peer) -> ^_Peer_Slot {
	if k == nil || int(p.slot) >= len(k.peers) do return nil
	slot := &k.peers[p.slot]
	return slot if slot.state == .Joined && slot.gen == p.gen else nil
}

@(private)
_peer_handle :: proc(slot: ^_Peer_Slot) -> Peer {
	return {u16((uintptr(slot) - uintptr(raw_data(slot.srv.peers))) / size_of(_Peer_Slot)), slot.gen}
}

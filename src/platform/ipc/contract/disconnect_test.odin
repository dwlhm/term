package platform_ipc_contract

// P46: the owner may drop a peer (a client kicked out): the peer sees its
// connection close, the owner gets Peer_Left once, and a stale Peer handle
// later does nothing.

import "core:testing"
import "core:time"
import ipc "../"

@(private = "file")
_kick_on_ping :: proc(o: ^Owner, ev: ipc.Server_Event) {
	#partial switch e in ev {
	case ipc.Request:
		if e.kind == TEST_PING {
			ipc.server_disconnect(&o.srv, e.peer)
			ipc.server_disconnect(&o.srv, e.peer) // again: the handle is stale, nothing happens
			return
		}
	}
	echo(o, ev)
}

@(test)
test_P46_the_owner_can_disconnect_a_peer :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 20 * time.Second)
	dir := test_dir()
	defer test_dir_remove(dir)
	o := Owner{handle = _kick_on_ping}
	if !owner_open(t, &o, {dir, "s"}) do return
	defer owner_close(&o)
	c: ipc.Client
	if !open_client(t, &c, {dir, "s"}) do return
	defer ipc.client_close(&c)
	body := u32le_bytes(1)
	_, err := ipc.client_call(&c, TEST_PING, body[:], {timeout = 3 * time.Second})
	testing.expectf(t, err.kind == .Closed, "the kicked client sees its connection close, got %v", err.kind)
	other: ipc.Client
	if !open_client(t, &other, {dir, "s"}) do return // its slot is free again
	ipc.client_close(&other)
}

package ipc_contract

// P47-P48: a server drops a peer idle past idle_ms, unless it keeps alive
// (Client_Opts.keepalive_ms, also while it waits for an answer); and it keeps
// reserve slots for one role, so that role can join when others filled the rest.

import "core:testing"
import "core:time"
import ipc "../"
import codec "../codec"

@(private = "file")
_ROLE_RESERVED :: u8(2)

@(private = "file")
_two_roles :: proc() -> codec.Protocol {
	p := test_protocol()
	p.roles = {int(TEST_ROLE_CLIENT), int(_ROLE_RESERVED)}
	return p
}

@(test)
test_P47_idle_peers_are_dropped_keepalives_keep_them :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 20 * time.Second)
	dir := test_dir()
	defer test_dir_remove(dir)
	o: Owner
	if !owner_open(t, &o, {dir, "s"}, nil, {idle_ms = 300}) do return
	defer owner_close(&o)
	quiet, alive: ipc.Client
	if !open_client(t, &quiet, {dir, "s"}) do return
	defer ipc.client_close(&quiet)
	if !expect_ok(t, ipc.client_open(&alive, {dir, "s"}, test_protocol(), {role = TEST_ROLE_CLIENT, keepalive_ms = 100}), "client_open") do return
	defer ipc.client_close(&alive)
	// alive only waits (as a GUI or a long wait does); quiet says nothing at all
	start := time.tick_now()
	for time.tick_since(start) < time.Second do _, _ = ipc.client_poll(&alive, 50 * time.Millisecond)
	testing.expect(t, ping(t, &alive, 7), "a client that keeps alive stays")
	_, err := ipc.client_call(&quiet, TEST_PING, []u8{1, 0, 0, 0}, {timeout = time.Second})
	testing.expectf(t, err.kind == .Closed, "a silent client is dropped after idle_ms, got %v", err.kind)
}

@(test)
test_P47_no_idle_roles_stay_without_keepalive :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 20 * time.Second)
	dir := test_dir()
	defer test_dir_remove(dir)
	o: Owner
	if !owner_open(t, &o, {dir, "s"}, _two_roles(), {idle_ms = 250, no_idle_roles = {int(_ROLE_RESERVED)}}) do return
	defer owner_close(&o)
	exempt, normal: ipc.Client
	if !expect_ok(t, ipc.client_open(&exempt, {dir, "s"}, _two_roles(), {role = _ROLE_RESERVED}), "exempt joins") do return
	defer ipc.client_close(&exempt)
	if !expect_ok(t, ipc.client_open(&normal, {dir, "s"}, _two_roles(), {role = TEST_ROLE_CLIENT}), "normal joins") do return
	defer ipc.client_close(&normal)
	time.sleep(600 * time.Millisecond)
	testing.expect(t, ping(t, &exempt, 11), "no_idle_roles peer stays connected without keepalive")
	_, err := ipc.client_call(&normal, TEST_PING, []u8{2, 0, 0, 0}, {timeout = time.Second})
	testing.expectf(t, err.kind == .Closed, "normal silent peer is still dropped after idle_ms, got %v", err.kind)
}

@(test)
test_P48_reserved_slots_are_kept_for_their_role :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 20 * time.Second)
	dir := test_dir()
	defer test_dir_remove(dir)
	o: Owner
	if !owner_open(t, &o, {dir, "s"}, _two_roles(), {max_peers = 3, reserve = 1, reserve_role = _ROLE_RESERVED}) do return
	defer owner_close(&o)
	cs: [3]ipc.Client
	for i in 0 ..< 2 do if !expect_ok(t, ipc.client_open(&cs[i], {dir, "s"}, _two_roles(), {role = TEST_ROLE_CLIENT}), "a client joins") do return
	defer for i in 0 ..< 3 do ipc.client_close(&cs[i])
	err := ipc.client_open(&cs[2], {dir, "s"}, _two_roles(), {role = TEST_ROLE_CLIENT})
	testing.expectf(t, err.kind == .Busy, "a third client takes the reserved place: %v", err)
	testing.expect(t, expect_ok(t, ipc.client_open(&cs[2], {dir, "s"}, _two_roles(), {role = _ROLE_RESERVED}), "the reserved role joins"), "reserved role")
}

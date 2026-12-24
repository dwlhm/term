package feature_session_core_tests

// A viewer Client aimed at a peer reaches that machine's core through
// peers/<name>.sock and shows its sessions like local ones; the process-wide
// peer stays untouched. termbridge is played by a symlink from
// peers/box.sock to this test's own core.sock, so the link is a real one.

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import "core:time"
import proto "../../../../packages/session_wire"
import session "../../session"
import client "../../session_client"
import rt "../../session_runtime"

@(test)
test_a_peer_client_shows_the_peers_session :: proc(t: ^testing.T) {
	tiers := tiers_start()
	local := view_open()
	sa := view_sh(local, "printf 'on-the-peer'; sleep 30")
	id := view_attached(local, sa)
	testing.expect(t, id != 0, "the session exists")

	peers := fmt.tprintf("%s/peers", tiers.dir)
	testing.expect(t, os.make_directory(peers, {.Read_User, .Write_User, .Execute_User}) == nil, "peers dir")
	target := strings.clone_to_cstring(fmt.tprintf("%s/core.sock", tiers.dir), context.temp_allocator)
	link := strings.clone_to_cstring(fmt.tprintf("%s/box.sock", peers), context.temp_allocator)
	testing.expect(t, posix.symlink(target, link) == .OK, "peers/box.sock")

	v := new(View)
	v.drain = true
	if testing.expect(t, client.client_connect(&v.c, nil, nil, "box"), "a peer client connects") {
		testing.expect_value(t, client.client_peer(&v.c), "box")
		testing.expect_value(t, rt.session_peer(), "")
		sb := client.client_attach(&v.c, {id = id, size = {cols = 80, rows = 24}})
		testing.expect(t, view_attached(v, sb) == id, "the peer's session attaches")
		testing.expect(t, view_wait_screen(v, sb, "on-the-peer"), "its screen arrives")
		view_close(v)
	} else {
		free(v)
	}

	bad: client.Client
	testing.expect(t, !client.client_connect(&bad, nil, nil, "../x"), "a bad peer name is refused")
	// A peer without a link is no core, and the failed connect keeps nothing.
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	{
		context.allocator = mem.tracking_allocator(&track)
		testing.expect(t, !client.client_connect(&bad, nil, nil, "nobox"), "a peer without a link is no core")
	}
	testing.expectf(t, track.current_memory_allocated == 0, "a failed connect keeps %d bytes", track.current_memory_allocated)
	testing.expect(t, !os.exists(fmt.tprintf("%s/nobox.sock", peers)), "nothing is started for it")
	view_close(local)
	os.remove_all(peers) // the test's stand-in for termbridge's dir
	testing.expect(t, tiers_stop(tiers), "tiers end and remove the dir")
}

// A Client_Set holds the local client and a peer's at once: the same core
// session shown through both is two panes' worth, told apart by origin; the
// set's provider never kills a peer's program, whatever the caller asks.
@(test)
test_a_client_set_tells_origins_apart_and_spares_peers :: proc(t: ^testing.T) {
	tiers := tiers_start()
	local := view_open()
	sa := view_sh(local, "printf 'on-the-peer'; sleep 30")
	id := view_attached(local, sa)
	testing.expect(t, id != 0, "the session exists")
	peers := fmt.tprintf("%s/peers", tiers.dir)
	testing.expect(t, os.make_directory(peers, {.Read_User, .Write_User, .Execute_User}) == nil, "peers dir")
	target := strings.clone_to_cstring(fmt.tprintf("%s/core.sock", tiers.dir), context.temp_allocator)
	link := strings.clone_to_cstring(fmt.tprintf("%s/box.sock", peers), context.temp_allocator)
	testing.expect(t, posix.symlink(target, link) == .OK, "peers/box.sock")

	set := new(client.Client_Set)
	defer free(set)
	if !testing.expect(t, client.client_set_connect(set, nil, nil), "the set links its local client") do return
	pc := client.client_set_open_peer(set, "box")
	if testing.expect(t, pc != nil, "the set opens the peer's client") {
		testing.expect(t, client.client_set_open_peer(set, "box") == pc, "one client per peer")
		testing.expect(t, client.client_set_open_peer(set, "nobox") == nil, "a peer without a link")
		testing.expect(t, _peer_lists(set, "box", id, 2000), "opening a peer's client lists its sessions, tagged with the peer")
		sl :=client.client_attach(&set.local, {id = id, size = {cols = 80, rows = 24}})
		sp := client.client_attach(pc, {id = id, size = {cols = 80, rows = 24}})
		_pump_set(set, 2000, proc(s: ^client.Client_Set, a, b: rawptr) -> bool {
			return client.client_link_of(&s.local, (^session.Terminal_Session)(a)).state == .Attached &&
			       client.client_link_of(client.client_set_owner(s, (^session.Terminal_Session)(b)), (^session.Terminal_Session)(b)).state == .Attached
		}, sl, sp)
		lid, lpeer := client.client_set_session(set, sl)
		pid, ppeer := client.client_set_session(set, sp)
		testing.expect(t, lid == id && lpeer == "", "the local pane: this machine's session")
		testing.expect(t, pid == id && ppeer == "box", "the peer pane: the same id, on box")
		testing.expect(t, client.client_set_owner(set, sp) == pc, "the peer client owns its pane")

		// A lost peer: no new attach through it, a wake within the retry
		// time, then it links again and its pane comes back attached.
		peer := client.client_set_peer(set, "box")
		peer.lost, peer.retry_ns = true, time.tick_now()._nsec + 1500 * 1_000_000
		testing.expect(t, client.client_set_lost(set, sp), "its pane is lost")
		testing.expect(t, client.client_set_open_peer(set, "box") == nil, "no attach through a lost peer")
		wait := client.client_set_retry_wait_ms(set)
		testing.expectf(t, wait >= 1 && wait <= 1500, "wake within the retry time, got %d ms", wait)
		testing.expect(t, !client.client_set_retry(set), "not before its time")
		peer.retry_ns = time.tick_now()._nsec
		testing.expect(t, client.client_set_retry(set), "it links again")
		testing.expect(t, !client.client_set_lost(set, sp) && client.client_set_retry_wait_ms(set) == -1, "nothing is lost now")
		_pump_set(set, 3000, proc(s: ^client.Client_Set, a, b: rawptr) -> bool {
			sess := (^session.Terminal_Session)(b)
			return client.client_link_of(client.client_set_owner(s, sess), sess).state == .Attached
		}, sl, sp)
		testing.expect(t, client.client_link_of(pc, sp).state == .Attached, "its pane is attached again")

		prov := client.client_set_provider(set)
		session.session_provider_release(&prov, sp, true) // closing a peer's tab
		testing.expect(t, client.client_set_owner(set, sp) == nil, "released")
		session.session_write_string(sa, "still-here")
		testing.expect(t, view_wait_screen(local, sa, "still-here"), "the peer's program was not killed")
		testing.expect(t, client.client_set_peer(set, "box") == peer, "a linked peer's client stays with no pane: its background sessions keep coming")
		peer.lost, peer.retry_ns = true, time.tick_now()._nsec
		testing.expect(t, !client.client_set_retry(set), "a lost peer showing nothing does not come back")
		testing.expect(t, client.client_set_peer(set, "box") == nil, "it is closed")
		session.session_provider_release(&prov, sl, false)
	}
	client.client_set_disconnect(set)
	view_close(local)
	os.remove_all(peers)
	testing.expect(t, tiers_stop(tiers), "tiers end and remove the dir")
}

// _peer_lists: within ms, s gives a session list from peer that has id.
@(private = "file")
_peer_lists :: proc(s: ^client.Client_Set, peer: string, id: u32, ms: int) -> bool {
	deadline := time.tick_now()._nsec + i64(ms) * 1_000_000
	ev: client.Set_Event
	for time.tick_now()._nsec < deadline {
		for client.client_set_poll(s, &ev) {
			if ev.kind != .Sessions || ev.peer != peer do continue
			for _ in 0..<ev.count {
				row := proto.dec_row(&ev.sessions)
				if ev.sessions.ok && row.id == id do return true
			}
		}
		time.sleep(5 * time.Millisecond)
	}
	return false
}

// _pump_set drains every client of s until done or ms pass.
@(private = "file")
_pump_set :: proc(s: ^client.Client_Set, ms: int, done: proc(s: ^client.Client_Set, a, b: rawptr) -> bool, a, b: rawptr) {
	deadline := time.tick_now()._nsec + i64(ms) * 1_000_000
	ev: client.Set_Event
	for time.tick_now()._nsec < deadline {
		for client.client_set_poll(s, &ev) {}
		client.client_pump(&s.local)
		for p in s.peers do if p != nil do client.client_pump(&p.c)
		if done(s, a, b) do return
		time.sleep(5 * time.Millisecond)
	}
}

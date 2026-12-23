package feature_session_core_tests

// A viewer Client aimed at a peer reaches that machine's core through
// peers/<name>.sock and shows its sessions like local ones; the process-wide
// peer stays untouched. termbridge is played by a symlink from
// peers/box.sock to this test's own core.sock, so the link is a real one.

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:testing"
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
	testing.expect(t, !client.client_connect(&bad, nil, nil, "nobox"), "a peer without a link is no core")
	testing.expect(t, !os.exists(fmt.tprintf("%s/nobox.sock", peers)), "nothing is started for it")
	view_close(local)
	os.remove_all(peers) // the test's stand-in for termbridge's dir
	testing.expect(t, tiers_stop(tiers), "tiers end and remove the dir")
}

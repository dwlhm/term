package terminal_tests

// SS-16 / EC-14: a transfer into a surface-bound image may only name this
// session's SHM objects; ordinary Kitty t=s is unchanged. EC-9: a session's
// pins go with its surfaces.

import "core:encoding/base64"
import "core:fmt"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import term ".."
import ext "../extension"
import vt_media "../../vt_media"

SHM_SESSION :: u32(77)

_shm_guard_send :: proc(tm: ^term.Terminal, image: u32, name: string) {
	term.terminal_set_media_loader(tm, vt_media.loader()) // the name guard under test lives there
	enc := base64.encode(transmute([]u8)name, base64.ENC_TABLE, context.temp_allocator)
	term.terminal_feed_string(tm, fmt.tprintf("\x1b_Ga=t,q=2,t=s,i=%d,f=32,s=2,v=1;%s\x1b\\", image, enc))
}

_shm_guard_unlink :: proc(name: string) {
	posix.shm_unlink(strings.clone_to_cstring(name, context.temp_allocator))
}

@(test)
test_pinned_shm_needs_session_prefix :: proc(t: ^testing.T) {
	tm: term.Terminal
	ks := _surface_image_test_init(&tm)
	defer term.terminal_destroy(&tm)
	term.terminal_set_session_id(&tm, SHM_SESSION)
	term.terminal_feed_string(&tm, "\x1b]8400;10;5;7\x1b\\")
	pid, uid := int(posix.getpid()), int(posix.getuid())
	pixels := [8]u8{1, 2, 3, 4, 5, 6, 7, 8}

	others := [?]string{
		fmt.tprintf("/term-shm-%d-%d-a%d", uid, SHM_SESSION + 1, pid), // another session
		fmt.tprintf("/term-shm-%d-%d-a%d", uid + 1, SHM_SESSION, pid), // another user
		fmt.tprintf("/term-other-%d-%d-a%d", uid, SHM_SESSION, pid), // no term prefix
		fmt.tprintf("/term-shm-%d-%d-", uid, SHM_SESSION), // prefix only
		fmt.tprintf("/term-shm-%d-%d-x/%d", uid, SHM_SESSION, pid), // extra slash
	}
	for name in others {
		made := _surface_shm_make(name, pixels[:])
		_shm_guard_send(&tm, 7, name)
		testing.expect(t, _surface_frame_px(ks, 7) == nil, fmt.tprintf("%q is not read", name))
		if made {
			testing.expect(t, _surface_shm_exists(name), fmt.tprintf("%q is not unlinked", name))
			_shm_guard_unlink(name)
		}
	}

	own := fmt.tprintf("/term-shm-%d-%d-b%d", uid, SHM_SESSION, pid)
	testing.expect(t, _surface_shm_make(own, pixels[:]), "own shm")
	defer _shm_guard_unlink(own)
	_shm_guard_send(&tm, 7, own)
	testing.expect(t, _surface_frame_px(ks, 7) != nil, "an object of this session is read")
	testing.expect(t, !_surface_shm_exists(own), "and unlinked")
}

@(test)
test_unpinned_shm_keeps_kitty_naming :: proc(t: ^testing.T) {
	tm: term.Terminal
	ks := _surface_image_test_init(&tm)
	defer term.terminal_destroy(&tm)
	term.terminal_set_session_id(&tm, SHM_SESSION)
	name := fmt.tprintf("/term-plain-%d", posix.getpid())
	pixels := [8]u8{1, 2, 3, 4, 5, 6, 7, 8}
	testing.expect(t, _surface_shm_make(name, pixels[:]), "shm")
	defer _shm_guard_unlink(name)
	_shm_guard_send(&tm, 9, name)
	testing.expect(t, _surface_frame_px(ks, 9) != nil, "any name works for an unbound image")
	testing.expect(t, !_surface_shm_exists(name), "and is unlinked")
}

@(test)
test_surface_pins_released_on_destroy_and_reset :: proc(t: ^testing.T) {
	tm: term.Terminal
	ks := _surface_image_test_init(&tm)
	defer term.terminal_destroy(&tm)
	term.terminal_feed_string(&tm, "\x1b]8400;10;5;7\x1b\\")
	pixels := [8]u8{1, 2, 3, 4, 5, 6, 7, 8}
	term.terminal_feed_string(&tm, _surface_frame_apc(7, 2, 1, pixels[:]))
	testing.expect(t, ext.kitty_is_pinned(ks, 7), "bound")
	term.terminal_reset(&tm)
	testing.expect(t, !ext.kitty_is_pinned(ks, 7), "a full reset releases the pin")

	term.terminal_feed_string(&tm, "\x1b]8400;3;5;20;6;0;0;0;10;1;0\x1b\\\x1b]8400;10;5;7\x1b\\")
	testing.expect(t, ext.kitty_is_pinned(ks, 7), "bound again")
	term.terminal_surfaces_destroy(&tm)
	testing.expect(t, !ext.kitty_is_pinned(ks, 7), "destroy releases the pin")
	for pin in ks.pins do testing.expect_value(t, pin.id, u32(0))
}

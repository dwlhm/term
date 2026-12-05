package feature_session_tests

// A hidden window drains frames but does not ask for image pixels; the first
// drain after exposure asks for what is still missing.

import "core:testing"

import session "../"
import ss "../../../../packages/state_sync"
import wire "../../../../packages/state_sync/wire"

Pixel_Pause_Link :: struct {
	image_reqs: int,
}

_pixel_pause_session :: proc(l: ^Pixel_Pause_Link) -> ^session.Terminal_Session {
	return session.session_create({cols = 80, rows = 24}, 1, {
		image_req = proc(user: rawptr, hashes: []u64) {
			(^Pixel_Pause_Link)(user).image_reqs += len(hashes)
		},
		user = l,
	})
}

_push_image_frame :: proc(sess: ^session.Terminal_Session) {
	frames := [1]ss.Image_Frame{{hash = 1234, width = 2, height = 2, size = 16}}
	defs := [1]ss.Image_Define{{id = 7, width = 2, height = 2, hash = 99, frames = frames[:]}}
	f := ss.Frame{seq = 1, epoch = 1, images = defs[:]}
	msg := make([dynamic]u8, context.temp_allocator)
	at := wire.begin_message(&msg)
	wire.encode_frame(&f, &msg)
	wire.end_message(&msg, at)
	session.session_inbox_push(sess, msg[:])
}

@test
test_hidden_window_defers_pixel_request_until_visible :: proc(t: ^testing.T) {
	l: Pixel_Pause_Link
	sess := _pixel_pause_session(&l)
	defer session.session_destroy(sess)
	other: Pixel_Pause_Link
	other_sess := _pixel_pause_session(&other)
	defer session.session_destroy(other_sess)
	session.session_enable_sync(sess)
	session.session_enable_sync(other_sess)
	_push_image_frame(sess)
	_push_image_frame(other_sess)

	session.session_set_pixel_requests_paused(sess, true)
	defer session.session_set_pixel_requests_paused(sess, false)
	_, _ = session.session_drain(sess)
	testing.expect_value(t, l.image_reqs, 0)
	testing.expect(t, session.session_inbox_pending(sess) == false, "the frame itself was still drained")

	_, _ = session.session_drain(other_sess)
	testing.expect_value(t, other.image_reqs, 1)

	session.session_set_pixel_requests_paused(sess, false)
	_, _ = session.session_drain(sess)
	testing.expect_value(t, l.image_reqs, 1)

	_, _ = session.session_drain(sess)
	testing.expect_value(t, l.image_reqs, 1)
}

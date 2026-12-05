package feature_session_tests

import "core:testing"
import session "../"

// OSC 1337 ScrollSpeed comes from the program in the pane. A speed that is
// not a finite number is ignored: an infinite one made every wheel tick an
// infinite scroll.
@test
test_osc_1337_scroll_speed_refuses_inf_and_nan :: proc(t: ^testing.T) {
	l: Loopback_Link
	defer delete(l.written)
	sess := loopback_session(&l)
	defer session.session_destroy(sess)
	feed(sess, "\x1b]1337;ScrollSpeed=0.75\x07")
	for speed in ([]string{"inf", "+Inf", "nan", "-inf"}) {
		feed(sess, "\x1b]1337;ScrollSpeed=")
		feed(sess, speed)
		feed(sess, "\x07")
		testing.expectf(t, sess.custom_scroll_speed == 0.75, "ScrollSpeed=%s is ignored, speed %v", speed, sess.custom_scroll_speed)
	}
}

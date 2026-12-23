package state_sync_tests

// vt V7 across the wire: notifications the terminal's full effect queue turns
// away reach the viewer as one Dropped_Event, so received + dropped is every
// one the program sent.

import "core:fmt"
import "core:strings"
import "core:testing"
import ss ".."
import wire "../wire"

@(test)
test_dropped_notifications_reach_the_viewer :: proc(t: ^testing.T) {
	BURST :: 1000
	r := rig_open(t, 6, 40)
	defer rig_close(r)
	b := strings.builder_make(context.temp_allocator)
	for i in 0 ..< BURST do fmt.sbprintf(&b, "\x1b]9;n%d\x07", i)
	rig_feed(r, strings.to_string(b))

	f, ok := rig_frame(t, r)
	if !ok do return
	out := make([dynamic]u8, context.temp_allocator)
	wire.encode_frame(&f, &out)
	back: ss.Frame
	if !testing.expect(t, wire.decode_frame(out[:], &back, context.temp_allocator), "the frame decodes") do return
	if !rig_deliver(t, r, &back) do return

	received, dropped := 0, 0
	for ev in r.events {
		#partial switch e in ev {
		case ss.Notify_Event:  received += 1
		case ss.Dropped_Event: dropped += int(e.count)
		}
	}
	testing.expectf(t, received + dropped == BURST && dropped > 0, "received %d + dropped %d, want %d", received, dropped, BURST)
}

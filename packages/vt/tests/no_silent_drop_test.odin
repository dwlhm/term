package terminal_tests

// V7 (Term core Spec v0, tab vt): every effect the outbox turns away is
// counted in Effects_Dropped. A burst of notifications in one chunk: those
// received plus those counted as dropped are all of them, the kept ones are
// the first, in order, and the count comes after them.

import "core:fmt"
import "core:strings"
import "core:testing"
import term ".."
import extension "../extension"

@(private = "file")
V7_BURST :: 1000

@(test)
test_V7_every_dropped_effect_is_counted :: proc(t: ^testing.T) {
	tv: term.Terminal
	term.terminal_init(&tv, 24, 80)
	defer term.terminal_destroy(&tv)
	defer free_all(context.temp_allocator)

	b := strings.builder_make(context.temp_allocator)
	for i in 0 ..< V7_BURST do fmt.sbprintf(&b, "\x1b]9;n%d\x07", i)
	term.terminal_feed_string(&tv, strings.to_string(b))

	events := make([dynamic]term.Terminal_Event, context.temp_allocator)
	term.terminal_take_events(&tv, &events)
	received, dropped, dropped_at := 0, 0, -1
	for ev, i in events {
		#partial switch e in ev {
		case extension.Terminal_Notification:
			n := e
			body := extension.terminal_notification_body(&n)
			testing.expectf(t, body == fmt.tprintf("n%d", received), "kept notification %d is %q", received, body)
			received += 1
		case term.Effects_Dropped:
			dropped += e.count
			dropped_at = i
		case term.Clipboard_Write:
			testing.fail_now(t, "no clipboard write was sent")
		}
		term.terminal_event_free(&tv, ev)
	}
	testing.expectf(t, received + dropped == V7_BURST, "received %d + dropped %d, want %d", received, dropped, V7_BURST)
	testing.expect(t, dropped == 0 || dropped_at == len(events) - 1, "the count comes after the kept effects")

	// The count is reset: the next take starts from zero.
	clear(&events)
	term.terminal_feed_string(&tv, "\x1b]9;after\x07")
	term.terminal_take_events(&tv, &events)
	testing.expect_value(t, len(events), 1)
	for ev in events do term.terminal_event_free(&tv, ev)
}

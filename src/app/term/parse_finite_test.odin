package term

import "core:testing"

// Numbers a user or agent passes on the command line are finite: NaN
// compares false with every bound, so a check written as "out of range" let
// it through (a NaN timeout became u32(NaN), a NaN opacity reached clamp).
@(test)
test_cli_numbers_refuse_nan_and_inf :: proc(t: ^testing.T) {
	for s in ([]string{"nan", "NaN", "inf", "-1"}) {
		_, ok := _queue_parse_timeout_ms(s)
		testing.expectf(t, !ok, "timeout %q is refused", s)
	}
	ms, ok := _queue_parse_timeout_ms("1.5")
	testing.expect(t, ok && ms == 1500, "a plain timeout in seconds parses")

	for v in ([]string{"nan", "inf", "-inf"}) {
		opts, _ := app_parse_cli_args({"term", "--opacity", v, "--pane-opacity", v, "--scroll-speed", v})
		testing.expectf(t, opts.opacity_override == -1.0, "--opacity %s is ignored, got %v", v, opts.opacity_override)
		testing.expectf(t, opts.pane_opacity_override == -1.0, "--pane-opacity %s is ignored, got %v", v, opts.pane_opacity_override)
		testing.expectf(t, opts.scroll_speed_override == -1.0, "--scroll-speed %s is ignored, got %v", v, opts.scroll_speed_override)
	}
	opts, _ := app_parse_cli_args({"term", "--opacity", "0.5", "--scroll-speed", "2"})
	testing.expect(t, opts.opacity_override == 0.5 && opts.scroll_speed_override == 2, "plain values parse")
}

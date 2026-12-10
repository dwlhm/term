package term

// Window options are numbers too: one that overflows names nothing, and NaN
// compares false with every bound, so a NaN opacity once reached clamp.

import "core:testing"

@(test)
test_cli_options_parse_decimal_only :: proc(t: ^testing.T) {
	for s in ([]string{"18446744073709551617", "4294967297", "+1", "0x1", "1_0"}) {
		opts, _ := app_parse_cli_args({"term", "--attach-window", s})
		testing.expectf(t, opts.attach_session_id == 0, "--attach-window %s names no session, got %d", s, opts.attach_session_id)
	}
	_, _, pos_ok := _parse_pos("4294967297,1")
	testing.expect(t, !pos_ok, "a window position that overflows i32 is refused")
}

@(test)
test_cli_options_refuse_nan_and_inf :: proc(t: ^testing.T) {
	for v in ([]string{"nan", "inf", "-inf"}) {
		opts, _ := app_parse_cli_args({"term", "--opacity", v, "--pane-opacity", v, "--scroll-speed", v})
		testing.expectf(t, opts.opacity_override == -1.0, "--opacity %s is ignored, got %v", v, opts.opacity_override)
		testing.expectf(t, opts.pane_opacity_override == -1.0, "--pane-opacity %s is ignored, got %v", v, opts.pane_opacity_override)
		testing.expectf(t, opts.scroll_speed_override == -1.0, "--scroll-speed %s is ignored, got %v", v, opts.scroll_speed_override)
	}
	opts, _ := app_parse_cli_args({"term", "--opacity", "0.5", "--scroll-speed", "2"})
	testing.expect(t, opts.opacity_override == 0.5 && opts.scroll_speed_override == 2, "plain values parse")
}

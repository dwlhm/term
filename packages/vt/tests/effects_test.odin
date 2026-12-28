package terminal_tests

import "core:testing"
import term ".."
import extension "../extension"

@(test)
test_full_effect_union_emits_and_frees_every_kind :: proc(t: ^testing.T) {
	tv: term.Terminal
	term.terminal_init(&tv, 24, 80)
	defer term.terminal_destroy(&tv)
	defer free_all(context.temp_allocator)

	term.terminal_set_effect_mask(&tv, term.EFFECT_MASK_ALL)
	term.terminal_set_clipboard_read(&tv, true)

	// Feed one sequence for every Effect variant in the closed union.
	term.terminal_feed_string(&tv, "\x07")                                    // Bell
	term.terminal_feed_string(&tv, "\x1b]2;my title\x07")                     // Title
	term.terminal_feed_string(&tv, "\x1b]1;my icon\x07")                      // Icon_Name
	term.terminal_feed_string(&tv, "\x1b]7;file://host/tmp\x07")              // Cwd
	term.terminal_feed_string(&tv, "\x1b]52;c;SGVsbG8=\x07")                  // Clipboard_Write ("Hello")
	term.terminal_feed_string(&tv, "\x1b]52;c;?\x07")                         // Clipboard_Read
	term.terminal_feed_string(&tv, "\x1b]9;hi there\x07")                     // Notification
	term.terminal_feed_string(&tv, "\x1b]9;4;1;75\x07")                       // Progress
	term.terminal_feed_string(&tv, "\x1b]133;A\x07")                          // Prompt_Mark
	term.terminal_feed_string(&tv, "\x1b]7501;state=working:app=cargo\x07")   // Program_Status
	term.terminal_feed_string(&tv, "\x1b[?1049h\x1b[2J\x1b[?1049l")           // Screen_Mode (alt enter, clear, alt leave)
	term.terminal_feed_string(&tv, "\x1b]9999;custom\x07")                    // Unknown_Sequence (OSC)
	term.terminal_feed_string(&tv, "\x1b_unknown-apc\x1b\\")                  // Unknown_Sequence (APC)
	term.terminal_feed_string(&tv, "\x1bPunknown-dcs\x1b\\")                  // Unknown_Sequence (DCS)

	events := make([dynamic]term.Effect, context.temp_allocator)
	term.vt_take_effects(&tv, &events)

	saw_bell, saw_title, saw_icon, saw_cwd := false, false, false, false
	saw_cwrite, saw_cread, saw_notif, saw_prog := false, false, false, false
	saw_prompt, saw_status, saw_alt_enter, saw_clear, saw_alt_leave := false, false, false, false, false
	saw_unk_osc, saw_unk_apc, saw_unk_dcs := false, false, false

	for ev in events {
		switch e in ev {
		case term.Bell:
			saw_bell = true
		case term.Title_Effect:
			if e.text == "my title" do saw_title = true
		case term.Icon_Name_Effect:
			if e.text == "my icon" do saw_icon = true
		case term.Cwd_Effect:
			if e.uri == "file://host/tmp" do saw_cwd = true
		case term.Clipboard_Write:
			if e.text == "Hello" do saw_cwrite = true
		case term.Clipboard_Read:
			if e.req != 0 do saw_cread = true
			_ = term.vt_answer(&tv, e.req, nil, allow = false)
		case extension.Terminal_Notification:
			n := e
			if extension.terminal_notification_body(&n) == "hi there" do saw_notif = true
		case term.Progress_Effect:
			if e.progress.state == .Normal && e.progress.value == 75 do saw_prog = true
		case term.Prompt_Mark_Effect:
			if e.osc_id == 133 && e.payload == "A" do saw_prompt = true
		case extension.Program_Status:
			s := e
			if s.state == .Working && extension.program_status_app(&s) == "cargo" do saw_status = true
		case term.Screen_Mode_Effect:
			if e.kind == .Alt_Screen && e.alt_screen do saw_alt_enter = true
			if e.kind == .Alt_Screen && !e.alt_screen do saw_alt_leave = true
			if e.kind == .Clear do saw_clear = true
		case term.Unknown_Sequence_Effect:
			if e.kind == .OSC && e.osc_id == 9999 && string(e.data) == "custom" do saw_unk_osc = true
			if e.kind == .APC && string(e.data) == "unknown-apc" do saw_unk_apc = true
			if e.kind == .DCS && string(e.data) == "unknown-dcs" do saw_unk_dcs = true
		case term.Effects_Dropped:
		}
		term.terminal_event_free(&tv, ev)
	}

	testing.expect(t, saw_bell, "Bell")
	testing.expect(t, saw_title, "Title")
	testing.expect(t, saw_icon, "Icon_Name")
	testing.expect(t, saw_cwd, "Cwd")
	testing.expect(t, saw_cwrite, "Clipboard_Write")
	testing.expect(t, saw_cread, "Clipboard_Read")
	testing.expect(t, saw_notif, "Notification")
	testing.expect(t, saw_prog, "Progress")
	testing.expect(t, saw_prompt, "Prompt_Mark")
	testing.expect(t, saw_status, "Program_Status")
	testing.expect(t, saw_alt_enter && saw_clear && saw_alt_leave, "Screen_Mode")
	testing.expect(t, saw_unk_osc && saw_unk_apc && saw_unk_dcs, "Unknown_Sequence (OSC/APC/DCS)")
}

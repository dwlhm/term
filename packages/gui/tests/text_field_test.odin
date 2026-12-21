package gui_tests

// Headless tests for K3b single-line text field (packages/gui + gui/widgets):
// - Every editing Command on ASCII, combining marks, emoji ZWJ, RI flags, Indic conjuncts
// - UAX #29 word moves & deletes across Mac, Windows, and Linux key tables
// - Selection replace, clipboard cut/copy/paste, missing clipboard/carets/keymap errors
// - max_len and failing-allocator rejection (string unchanged, error reported)
// - IME preedit (L10 resolve skipped, underline draw cmd, commit, cancel, caret rect)
// - Undo coalescing, redo branch drop, history overflow, undo-on-focus-loss preservation
// - Caret blink timing (advance time, 0 disables, no frame requested when unfocused)
// - Mouse click, drag selection, double-click word selection with fake text_carets
// - Horizontal scroll & Clip_Push/Clip_Pop, placeholder
// - Zero heap allocations per frame (tracking allocator)

import "core:mem"
import "core:strings"
import "core:testing"
import "core:time"
import gui ".."
import w "../widgets"
import keymap "../../keymap"
import segment "../../text/segment"

@(private = "file")
Fake_Clipboard :: struct {
	data: [256]u8,
	len:  int,
}

@(private = "file")
fake_clip_get :: proc(user: rawptr, buf: []u8) -> (int, bool) {
	c := (^Fake_Clipboard)(user)
	if c.len > len(buf) do return c.len, false
	copy(buf[:c.len], c.data[:c.len])
	return c.len, true
}

@(private = "file")
fake_clip_set :: proc(user: rawptr, text: string) -> bool {
	c := (^Fake_Clipboard)(user)
	if len(text) > len(c.data) do return false
	copy(c.data[:len(text)], text)
	c.len = len(text)
	return true
}

// 10 px per grapheme cluster (independent of UTF-8 byte length).
@(private = "file")
grapheme_measure :: proc(user: rawptr, text: string, size: f32) -> [2]f32 {
	count := 0
	pos := 0
	for pos < len(text) {
		pos = segment.grapheme_next(text, pos)
		count += 1
	}
	return {f32(count) * 10, size * 1.25}
}

@(private = "file")
TF_Harness :: struct {
	km:      keymap.Keymap,
	ui:      gui.Ui,
	clip:    Fake_Clipboard,
	measure: gui.Text_Carets_Measure,
	buf:     [dynamic]u8,
	opts:    w.Text_Field_Options,
	now:     time.Duration,
	width:   f32,
	height:  f32,
	last_r:  gui.Response,
}

@(private = "file")
tf_init :: proc(
	t: ^testing.T,
	h: ^TF_Harness,
	plat: keymap.Platform,
	initial := "",
	cfg_in: Maybe(gui.Config) = nil,
	with_clip := true,
	with_carets := true,
	with_text_cmds := true,
) {
	h.width = 240
	h.height = 60
	h.measure = {measure = grapheme_measure}

	testing.expect_value(t, keymap.keymap_init(&h.km), mem.Allocator_Error.None)
	gui.commands_register(&h.km)
	if with_text_cmds {
		w.text_commands_register(&h.km)
		layers := [?]keymap.Layer {
			{source = .Default, name = "gui focus", bindings = gui.FOCUS_KEYS},
			{source = .Default, name = "gui text", bindings = w.text_keys(plat)},
		}
		problems := keymap.keymap_build(&h.km, plat, layers[:])
		testing.expect_value(t, len(problems), 0)
	} else {
		layers := [?]keymap.Layer {
			{source = .Default, name = "gui focus", bindings = gui.FOCUS_KEYS},
		}
		problems := keymap.keymap_build(&h.km, plat, layers[:])
		testing.expect_value(t, len(problems), 0)
	}

	cfg := cfg_in.? or_else gui.DEFAULT_CONFIG
	cfg.max_nodes = 256
	cfg.measure_text = grapheme_measure
	cfg.keymap = &h.km
	if with_carets && cfg.text_carets == nil {
		cfg.text_carets, cfg.text_carets_user = gui.text_carets_from_measure(&h.measure)
	}
	if with_clip {
		cfg.clipboard_get = fake_clip_get
		cfg.clipboard_set = fake_clip_set
		cfg.clipboard_user = &h.clip
	}
	testing.expect_value(t, gui.init(&h.ui, cfg), nil)

	if len(initial) > 0 {
		append(&h.buf, ..transmute([]u8)initial)
	}
}

@(private = "file")
tf_destroy :: proc(h: ^TF_Harness) {
	delete(h.buf)
	gui.destroy(&h.ui)
	keymap.keymap_destroy(&h.km)
}

@(private = "file")
tf_frame :: proc(h: ^TF_Harness) -> gui.Response {
	gui.frame_begin(&h.ui, h.width, h.height, h.now)
	h.last_r = w.text_field(&h.ui, &h.buf, h.opts)
	gui.frame_end(&h.ui)
	return h.last_r
}

@(private = "file")
tf_focus :: proc(h: ^TF_Harness) {
	tf_frame(h)
	gui.input_key(&h.ui, keymap.K_TAB, true, {})
	gui.input_key(&h.ui, keymap.K_TAB, false, {})
	tf_frame(h)
	tf_frame(h)
}

@(private = "file")
tf_key :: proc(h: ^TF_Harness, key: keymap.Key, mods: keymap.Mods = {}) {
	gui.input_key(&h.ui, key, true, mods)
	gui.input_key(&h.ui, key, false, mods)
	tf_frame(h)
}

@(private = "file")
tf_type :: proc(h: ^TF_Harness, s: string) {
	gui.input_text(&h.ui, s)
	tf_frame(h)
}

@(private = "file")
tf_str :: proc(h: ^TF_Harness) -> string {
	return string(h.buf[:])
}

@(private = "file")
tf_dump :: proc(h: ^TF_Harness) -> string {
	b := strings.builder_make(context.temp_allocator)
	gui.dump(&h.ui, &b)
	return strings.to_string(b)
}

@(test)
ascii_and_unicode_graphemes_stay_whole :: proc(t: ^testing.T) {
	// Combining mark (e + U+0301), emoji ZWJ family, RI flags (US + FR), Devanagari conjunct (क्ष = क + ् + ष).
	combining := "e\u0301" // 3 bytes, 1 grapheme
	zwj := "👨\u200d👩\u200d👧\u200d👦" // 25 bytes, 1 grapheme
	flag_us := "🇺🇸" // 8 bytes, 1 grapheme
	flag_fr := "🇫🇷" // 8 bytes, 1 grapheme
	indic := "क\u094dष" // 9 bytes, 1 grapheme (GB9c InCB=Linker × Consonant)
	sample := strings.concatenate({"A", combining, zwj, flag_us, flag_fr, indic, "Z"}, context.temp_allocator)

	h: TF_Harness
	tf_init(t, &h, .Mac, initial = sample)
	defer tf_destroy(&h)
	tf_focus(&h)

	// Move to end, then delete backward one grapheme at a time.
	tf_key(&h, keymap.K_RIGHT, {.Super}) // Cmd+Right -> end
	tf_key(&h, keymap.K_BACKSPACE) // deletes "Z"
	testing.expect_value(t, tf_str(&h), strings.concatenate({"A", combining, zwj, flag_us, flag_fr, indic}, context.temp_allocator))
	testing.expect(t, .Changed in h.last_r, "Changed set on delete")

	tf_key(&h, keymap.K_BACKSPACE) // deletes whole Indic conjunct क्ष
	testing.expect_value(t, tf_str(&h), strings.concatenate({"A", combining, zwj, flag_us, flag_fr}, context.temp_allocator))

	tf_key(&h, keymap.K_BACKSPACE) // deletes whole FR flag
	testing.expect_value(t, tf_str(&h), strings.concatenate({"A", combining, zwj, flag_us}, context.temp_allocator))

	tf_key(&h, keymap.K_BACKSPACE) // deletes whole US flag
	testing.expect_value(t, tf_str(&h), strings.concatenate({"A", combining, zwj}, context.temp_allocator))

	tf_key(&h, keymap.K_BACKSPACE) // deletes whole ZWJ family
	testing.expect_value(t, tf_str(&h), strings.concatenate({"A", combining}, context.temp_allocator))

	// Move to start, move right 1 grapheme (past "A"), delete forward 1 grapheme (deletes whole e+combining).
	tf_key(&h, keymap.K_LEFT, {.Super}) // Cmd+Left -> start
	tf_key(&h, keymap.K_RIGHT) // past "A"
	tf_key(&h, keymap.K_DELETE) // forward-delete whole combining cluster
	testing.expect_value(t, tf_str(&h), "A")

	// Move left past "A", insert combining mark, select right 1 grapheme, replace with "B".
	tf_key(&h, keymap.K_LEFT)
	tf_type(&h, combining)
	testing.expect_value(t, tf_str(&h), strings.concatenate({combining, "A"}, context.temp_allocator))
	tf_key(&h, keymap.K_LEFT) // back to 0 (jumps whole combining cluster)
	tf_key(&h, keymap.K_RIGHT, {.Shift}) // selects whole combining cluster
	tf_type(&h, "B")
	testing.expect_value(t, tf_str(&h), "BA")
}

@(test)
word_moves_and_os_tables_mac_windows_linux :: proc(t: ^testing.T) {
	// 1. macOS: Alt+Right -> word end (0->5->11), Up/Down -> start/end,
	//    Home/End -> scroll only (caret stays), Alt+Backspace / Alt+Delete / Cmd+Backspace / Ctrl+K.
	{
		h: TF_Harness
		h.opts.style = {width = gui.px(60)} // narrow so Home/End scroll is observable
		tf_init(t, &h, .Mac, initial = "hello world")
		defer tf_destroy(&h)
		tf_focus(&h)

		// Alt+Right from 0 -> 5 ("hello| world"), type "!" -> "hello! world"
		tf_key(&h, keymap.K_RIGHT, {.Alt})
		tf_type(&h, "!")
		testing.expect_value(t, tf_str(&h), "hello! world")

		// Undo restores "hello world" at caret 5; Alt+Right again -> 11 ("hello world|")
		tf_key(&h, keymap.K_Z, {.Super})
		testing.expect_value(t, tf_str(&h), "hello world")
		tf_key(&h, keymap.K_RIGHT, {.Alt})
		tf_type(&h, "?")
		testing.expect_value(t, tf_str(&h), "hello world?")

		// Up moves to start (0), Down moves to end.
		tf_key(&h, keymap.K_UP)
		tf_type(&h, ">")
		testing.expect_value(t, tf_str(&h), ">hello world?")
		tf_key(&h, keymap.K_DOWN)
		tf_type(&h, "<")
		testing.expect_value(t, tf_str(&h), ">hello world?<")

		// Home on macOS scrolls only — caret stays at end!
		tf_key(&h, keymap.K_HOME)
		tf_type(&h, "X")
		testing.expect_value(t, tf_str(&h), ">hello world?<X")

		// Alt+Backspace deletes previous word ("X" / "<X" -> let's test on clean "one two three").
		tf_key(&h, keymap.K_A, {.Super}) // Cmd+A select all
		tf_type(&h, "one two three")
		tf_key(&h, keymap.K_BACKSPACE, {.Alt}) // delete "three"
		testing.expect_value(t, tf_str(&h), "one two ")
		tf_key(&h, keymap.K_LEFT, {.Super}) // start
		tf_key(&h, keymap.K_DELETE, {.Alt}) // delete "one" (word end right)
		testing.expect_value(t, tf_str(&h), " two ")
		tf_key(&h, keymap.K_RIGHT, {.Super}) // end
		tf_key(&h, keymap.K_BACKSPACE, {.Super}) // Cmd+Backspace delete to line start
		testing.expect_value(t, tf_str(&h), "")
	}

	// 2. Windows: Ctrl+Right -> word start (0->6 on "hello world"), Home/End -> move line start/end,
	//    Ctrl+Delete -> delete to start of next word, Ctrl+Z / Ctrl+Y.
	{
		h: TF_Harness
		tf_init(t, &h, .Windows, initial = "hello world")
		defer tf_destroy(&h)
		tf_focus(&h)

		// Ctrl+Right from 0 -> 6 ("hello |world"), type "X" -> "hello Xworld"
		tf_key(&h, keymap.K_RIGHT, {.Ctrl})
		tf_type(&h, "X")
		testing.expect_value(t, tf_str(&h), "hello Xworld")

		// Ctrl+Z undo -> "hello world", Ctrl+Y redo -> "hello Xworld"
		tf_key(&h, keymap.K_Z, {.Ctrl})
		testing.expect_value(t, tf_str(&h), "hello world")
		tf_key(&h, keymap.K_Y, {.Ctrl})
		testing.expect_value(t, tf_str(&h), "hello Xworld")

		// Home moves to start; Ctrl+Delete deletes "hello " (to start of next word "Xworld").
		tf_key(&h, keymap.K_HOME)
		tf_key(&h, keymap.K_DELETE, {.Ctrl})
		testing.expect_value(t, tf_str(&h), "Xworld")

		// End moves to end; Ctrl+Backspace deletes "Xworld".
		tf_key(&h, keymap.K_END)
		tf_key(&h, keymap.K_BACKSPACE, {.Ctrl})
		testing.expect_value(t, tf_str(&h), "")
	}

	// 3. Linux (GTK4): Ctrl+Right -> word end (0->5 on "hello world"), Ctrl+Delete -> word end right,
	//    Ctrl+U -> delete to line start, Ctrl+Shift+Z and Ctrl+Y both redo.
	{
		h: TF_Harness
		tf_init(t, &h, .Linux, initial = "hello world")
		defer tf_destroy(&h)
		tf_focus(&h)

		tf_key(&h, keymap.K_RIGHT, {.Ctrl}) // 0 -> 5 ("hello| world")
		tf_type(&h, "!")
		testing.expect_value(t, tf_str(&h), "hello! world")

		tf_key(&h, keymap.K_Z, {.Ctrl})
		testing.expect_value(t, tf_str(&h), "hello world")
		tf_key(&h, keymap.K_Z, {.Ctrl, .Shift}) // Ctrl+Shift+Z redo
		testing.expect_value(t, tf_str(&h), "hello! world")

		// Ctrl+U deletes to line start (from caret 6 -> deletes "hello!").
		tf_key(&h, keymap.K_U, {.Ctrl})
		testing.expect_value(t, tf_str(&h), " world")

		// Home then Ctrl+Delete deletes " world" (word end right).
		tf_key(&h, keymap.K_HOME)
		tf_key(&h, keymap.K_DELETE, {.Ctrl})
		testing.expect_value(t, tf_str(&h), "")
	}
}

@(test)
selection_clipboard_and_missing_callbacks :: proc(t: ^testing.T) {
	// With clipboard callbacks: select, copy, paste over selection, cut.
	{
		h: TF_Harness
		tf_init(t, &h, .Windows, initial = "abcdef")
		defer tf_destroy(&h)
		tf_focus(&h)

		// Select "abc" (Shift+Right x 3) and copy.
		tf_key(&h, keymap.K_RIGHT, {.Shift})
		tf_key(&h, keymap.K_RIGHT, {.Shift})
		tf_key(&h, keymap.K_RIGHT, {.Shift})
		tf_key(&h, keymap.K_C, {.Ctrl})
		testing.expect_value(t, string(h.clip.data[:h.clip.len]), "abc")

		// Move to end, select "ef" (Shift+Left x 2), paste "abc" over "ef" -> "abcdabc".
		tf_key(&h, keymap.K_END)
		tf_key(&h, keymap.K_LEFT, {.Shift})
		tf_key(&h, keymap.K_LEFT, {.Shift})
		tf_key(&h, keymap.K_V, {.Ctrl})
		testing.expect_value(t, tf_str(&h), "abcdabc")

		// Select all and cut -> buffer empty, clipboard = "abcdabc".
		tf_key(&h, keymap.K_A, {.Ctrl})
		tf_key(&h, keymap.K_X, {.Ctrl})
		testing.expect_value(t, tf_str(&h), "")
		testing.expect_value(t, string(h.clip.data[:h.clip.len]), "abcdabc")
	}

	// Without clipboard callbacks: cut/copy/paste report prescriptive errors.
	{
		h: TF_Harness
		tf_init(t, &h, .Windows, initial = "hello", with_clip = false)
		defer tf_destroy(&h)
		tf_focus(&h)

		tf_key(&h, keymap.K_A, {.Ctrl})
		tf_key(&h, keymap.K_C, {.Ctrl})
		errs := gui.errors_take(&h.ui)
		testing.expect(t, len(errs) > 0 && strings.contains(errs[0], "clipboard_set"), "copy without clipboard_set reports error")

		tf_key(&h, keymap.K_X, {.Ctrl})
		errs = gui.errors_take(&h.ui)
		testing.expect(t, len(errs) > 0 && strings.contains(errs[0], "clipboard_set"), "cut without clipboard_set reports error")
		testing.expect_value(t, tf_str(&h), "hello")

		tf_key(&h, keymap.K_V, {.Ctrl})
		errs = gui.errors_take(&h.ui)
		testing.expect(t, len(errs) > 0 && strings.contains(errs[0], "clipboard_get"), "paste without clipboard_get reports error")
	}

	// Missing Config.text_carets -> prescriptive error, no fallback.
	{
		h: TF_Harness
		tf_init(t, &h, .Mac, initial = "hi", with_carets = false)
		defer tf_destroy(&h)
		tf_frame(&h)
		errs := gui.errors_take(&h.ui)
		testing.expect(t, len(errs) > 0 && strings.contains(errs[0], "text_carets"), "missing text_carets reports error")
	}

	// Missing text_commands_register -> prescriptive error naming text_commands_register.
	{
		h: TF_Harness
		tf_init(t, &h, .Mac, initial = "hi", with_text_cmds = false)
		defer tf_destroy(&h)
		tf_frame(&h)
		errs := gui.errors_take(&h.ui)
		testing.expect(t, len(errs) > 0 && strings.contains(errs[0], "text_commands_register"), "missing text commands names helper")
	}

	// text_carets buffer overflow -> reported.
	{
		h: TF_Harness
		cfg := gui.DEFAULT_CONFIG
		cfg.max_text_carets = 3 // holds at most 2 graphemes (3 boundaries)
		tf_init(t, &h, .Mac, initial = "abcd", cfg_in = cfg)
		defer tf_destroy(&h)
		tf_frame(&h)
		errs := gui.errors_take(&h.ui)
		testing.expect(t, len(errs) > 0 && strings.contains(errs[0], "max_text_carets"), "caret buffer overflow reported")
	}
}

@(private = "file")
failing_alloc_proc :: proc(
	allocator_data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> ([]byte, mem.Allocator_Error) {
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		return nil, .Out_Of_Memory
	case .Free, .Free_All:
		return nil, nil
	}
	return nil, .Mode_Not_Implemented
}

@(test)
max_len_and_allocation_failure_reject_without_mutation :: proc(t: ^testing.T) {
	// 1. max_len rejects edit completely (never cuts).
	{
		h: TF_Harness
		h.opts.max_len = 5
		tf_init(t, &h, .Windows, initial = "abc")
		defer tf_destroy(&h)
		tf_focus(&h)

		tf_key(&h, keymap.K_END)
		tf_type(&h, "def") // 3 + 3 = 6 > 5 -> rejected!
		testing.expect_value(t, tf_str(&h), "abc")
		testing.expect(t, .Changed not_in h.last_r, "rejected edit does not set Changed")
		errs := gui.errors_take(&h.ui)
		testing.expect(t, len(errs) > 0 && strings.contains(errs[0], "max_len"), "max_len error reported")

		tf_type(&h, "de") // 3 + 2 = 5 -> accepted!
		testing.expect_value(t, tf_str(&h), "abcde")
		testing.expect(t, .Changed in h.last_r, "accepted edit sets Changed")
	}

	// 2. Failing allocator on buf rejects edit and leaves string unchanged.
	{
		h: TF_Harness
		tf_init(t, &h, .Windows)
		defer tf_destroy(&h)
		// Replace h.buf's allocator with one that always fails allocation.
		h.buf.allocator = mem.Allocator{procedure = failing_alloc_proc}
		tf_focus(&h)

		tf_type(&h, "hello")
		testing.expect_value(t, tf_str(&h), "")
		testing.expect(t, .Changed not_in h.last_r, "OOM edit does not set Changed")
		errs := gui.errors_take(&h.ui)
		testing.expect(t, len(errs) > 0 && strings.contains(errs[0], "allocation failed"), "OOM error reported")
	}
}

@(test)
preedit_skips_resolve_draws_underlined_commits_and_cancels :: proc(t: ^testing.T) {
	h: TF_Harness
	h.opts.placeholder = "Search..."
	tf_init(t, &h, .Mac)
	defer tf_destroy(&h)
	tf_focus(&h)

	// Empty field with no preedit shows placeholder.
	testing.expect(t, strings.contains(tf_dump(&h), `text_field_placeholder "Search..."`), "placeholder shown when empty")

	// Start IME preedit: placeholder hidden, preedit drawn underlined, buf still empty.
	gui.input_preedit(&h.ui, "nihon", 5)
	// Tab during preedit must NOT move focus (L10: resolve skipped).
	gui.input_key(&h.ui, keymap.K_TAB, true, {})
	gui.input_key(&h.ui, keymap.K_TAB, false, {})
	tf_frame(&h)
	testing.expect(t, .Focused in h.last_r, "focus stayed during preedit")
	testing.expect_value(t, tf_str(&h), "")
	dump := tf_dump(&h)
	testing.expect(t, !strings.contains(dump, "text_field_placeholder"), "placeholder hidden during preedit")
	testing.expect(t, strings.contains(dump, `text_field_preedit "nihon"`), "preedit text drawn")
	testing.expect(t, strings.contains(dump, "text_field_preedit_underline"), "preedit underline drawn")

	// Caret rect reported for SDL_SetTextInputArea.
	ime_r, has_ime := gui.text_input_wanted(&h.ui)
	testing.expect(t, has_ime && ime_r.w > 0 && ime_r.h > 0, "caret rect reported")

	// Verify draw commands include Text("nihon") and underline Rect (height 1) inside Clip_Push/Clip_Pop.
	found_clip := false
	found_preedit_text := false
	found_underline := false
	for cmd in gui.commands(&h.ui) {
		if cmd.kind == .Clip_Push do found_clip = true
		if cmd.kind == .Text && cmd.text == "nihon" do found_preedit_text = true
		if cmd.kind == .Rect && cmd.rect.h == 1 && cmd.rect.w == 50 do found_underline = true
	}
	testing.expect(t, found_clip && found_preedit_text && found_underline, "draw commands contain clip, preedit text, and underline")

	// Cancel preedit via empty string -> buf still empty, placeholder returns.
	gui.input_preedit(&h.ui, "", 0)
	tf_frame(&h)
	testing.expect_value(t, tf_str(&h), "")
	testing.expect(t, strings.contains(tf_dump(&h), "text_field_placeholder"), "placeholder returns after cancel")

	// Start preedit again and commit via input_text + empty preedit.
	gui.input_preedit(&h.ui, "kanji", 5)
	tf_frame(&h)
	gui.input_preedit(&h.ui, "", 0)
	gui.input_text(&h.ui, "漢字")
	tf_frame(&h)
	testing.expect_value(t, tf_str(&h), "漢字")
	testing.expect(t, .Changed in h.last_r, "commit sets Changed")
}

@(test)
undo_coalescing_redo_drop_overflow_and_focus_loss :: proc(t: ^testing.T) {
	// 1. Consecutive typing coalesced into one undo step; new edit drops redo branch;
	//    focus loss preserves undo history and breaks coalescing.
	{
		h: TF_Harness
		tf_init(t, &h, .Windows)
		defer tf_destroy(&h)
		tf_focus(&h)

		tf_type(&h, "a")
		tf_type(&h, "b")
		tf_type(&h, "c")
		testing.expect_value(t, tf_str(&h), "abc")

		// One undo removes all of "abc" (coalesced).
		tf_key(&h, keymap.K_Z, {.Ctrl})
		testing.expect_value(t, tf_str(&h), "")

		// Redo brings back "abc".
		tf_key(&h, keymap.K_Y, {.Ctrl})
		testing.expect_value(t, tf_str(&h), "abc")

		// Undo, then type "x" -> drops redo branch ("abc").
		tf_key(&h, keymap.K_Z, {.Ctrl})
		tf_type(&h, "x")
		testing.expect_value(t, tf_str(&h), "x")
		tf_key(&h, keymap.K_Y, {.Ctrl}) // redo does nothing
		testing.expect_value(t, tf_str(&h), "x")

		// Lose focus (click outside), regain focus, type "y" -> separate undo step from "x".
		gui.input_mouse_move(&h.ui, 235, 55)
		gui.input_mouse_button(&h.ui, true, 1)
		gui.input_mouse_button(&h.ui, false, 1)
		tf_frame(&h)
		testing.expect(t, .Focused not_in h.last_r, "focus lost")

		tf_focus(&h)
		tf_type(&h, "y")
		testing.expect_value(t, tf_str(&h), "xy")
		tf_key(&h, keymap.K_Z, {.Ctrl}) // undoes "y" only
		testing.expect_value(t, tf_str(&h), "x")
		tf_key(&h, keymap.K_Z, {.Ctrl}) // undoes "x" (preserved across focus loss)
		testing.expect_value(t, tf_str(&h), "")
	}

	// 2. Fixed history capacity overflow drops oldest step and reports error.
	{
		h: TF_Harness
		cfg := gui.DEFAULT_CONFIG
		cfg.extra_state_bytes = 96 // tiny undo buffer
		tf_init(t, &h, .Windows, cfg_in = cfg)
		defer tf_destroy(&h)
		tf_focus(&h)

		saw_overflow := false
		for _ in 0 ..< 8 {
			tf_type(&h, "ab")
			for e in gui.errors_take(&h.ui) {
				if strings.contains(e, "undo history full") do saw_overflow = true
			}
			tf_key(&h, keymap.K_LEFT) // break coalescing
			tf_key(&h, keymap.K_RIGHT)
		}
		testing.expect(t, saw_overflow, "undo history overflow reported")
		// Undoing all remaining steps cannot reach empty because oldest steps were dropped.
		for _ in 0 ..< 10 do tf_key(&h, keymap.K_Z, {.Ctrl})
		testing.expect(t, len(tf_str(&h)) > 0, "oldest steps were dropped on overflow")
	}
}

@(test)
caret_blink_timing_and_next_wake :: proc(t: ^testing.T) {
	// 1. Default blink (600 ms half-period): schedules next_wake instead of keeping
	//    wants_frame true every frame; wants_frame is false between toggles with no
	//    input and true at/after the deadline.
	{
		h: TF_Harness
		tf_init(t, &h, .Mac, initial = "hi")
		defer tf_destroy(&h)

		// Unfocused: no caret drawn, next_wake ok=false, wants_frame false.
		tf_frame(&h)
		tf_frame(&h)
		testing.expect(t, !strings.contains(tf_dump(&h), "text_field_caret"), "no caret when unfocused")
		_, wake_ok := gui.next_wake(&h.ui)
		testing.expect(t, !wake_ok, "no wake when unfocused")
		testing.expect(t, !gui.wants_frame(&h.ui, 0), "no frame requested when unfocused")
		testing.expect(t, !gui.wants_frame(&h.ui, 10 * time.Second), "still no frame as time advances when unfocused")

		// Focus at t = 0: caret visible, deadline = 0 + 600ms, wants_frame false between toggles.
		tf_focus(&h)
		testing.expect(t, strings.contains(tf_dump(&h), "text_field_caret"), "caret visible at t=0")
		deadline, ok := gui.next_wake(&h.ui)
		testing.expect(t, ok, "wake scheduled while focused & blinking")
		testing.expect_value(t, deadline, 600 * time.Millisecond)
		testing.expect(t, !gui.wants_frame(&h.ui, 0), "wants_frame false between toggles (now 0, deadline 600 ms)")
		testing.expect(t, !gui.wants_frame(&h.ui, 300 * time.Millisecond), "wants_frame false before deadline")
		testing.expect(t, gui.wants_frame(&h.ui, 600 * time.Millisecond), "wants_frame true at deadline")
		testing.expect(t, gui.wants_frame(&h.ui, 750 * time.Millisecond), "wants_frame true after deadline")

		// Advance to t = 600 ms: caret hidden, deadline = last toggle (600ms) + interval (600ms) = 1200ms.
		h.now = 600 * time.Millisecond
		tf_frame(&h)
		testing.expect(t, !strings.contains(tf_dump(&h), "text_field_caret"), "caret hidden at t=600ms")
		deadline, ok = gui.next_wake(&h.ui)
		testing.expect(t, ok, "next wake scheduled after toggle")
		testing.expect_value(t, deadline, 1200 * time.Millisecond)
		testing.expect(t, !gui.wants_frame(&h.ui, 1199 * time.Millisecond), "wants_frame false just before next toggle")
		testing.expect(t, gui.wants_frame(&h.ui, 1200 * time.Millisecond), "wants_frame true at next toggle")

		// Advance to t = 1200 ms: caret visible again, deadline = 1800ms.
		h.now = 1200 * time.Millisecond
		tf_frame(&h)
		testing.expect(t, strings.contains(tf_dump(&h), "text_field_caret"), "caret visible at t=1200ms")
		deadline, ok = gui.next_wake(&h.ui)
		testing.expect(t, ok, "wake continues")
		testing.expect_value(t, deadline, 1800 * time.Millisecond)
	}

	// 2. blink_interval == 0 disables blinking: next_wake ok=false and wants_frame false.
	{
		h: TF_Harness
		cfg := gui.DEFAULT_CONFIG
		cfg.caret_blink_interval = 0
		tf_init(t, &h, .Mac, initial = "hi", cfg_in = cfg)
		defer tf_destroy(&h)
		tf_focus(&h)

		h.now = 600 * time.Millisecond
		tf_frame(&h)
		testing.expect(t, strings.contains(tf_dump(&h), "text_field_caret"), "caret stays visible when blink=0")
		_, wake_ok := gui.next_wake(&h.ui)
		testing.expect(t, !wake_ok, "no wake when blink=0")
		testing.expect(t, !gui.wants_frame(&h.ui, 0), "no frame requested when blink=0")
		testing.expect(t, !gui.wants_frame(&h.ui, 10 * time.Second), "no frame even later when blink=0")
	}

	// 3. Multiple request_wake calls in one frame keep the earliest deadline.
	{
		h: TF_Harness
		tf_init(t, &h, .Mac)
		defer tf_destroy(&h)
		gui.frame_begin(&h.ui, h.width, h.height, 100 * time.Millisecond)
		gui.request_wake(&h.ui, 900 * time.Millisecond)
		gui.request_wake(&h.ui, 250 * time.Millisecond)
		gui.request_wake(&h.ui, 500 * time.Millisecond)
		gui.frame_end(&h.ui)
		deadline, ok := gui.next_wake(&h.ui)
		testing.expect(t, ok, "earliest wake reported")
		testing.expect_value(t, deadline, 250 * time.Millisecond)
	}
}

@(test)
text_input_wanted_follows_focused_node_flag :: proc(t: ^testing.T) {
	h: TF_Harness
	tf_init(t, &h, .Mac, initial = "abc")
	defer tf_destroy(&h)

	field_rect: gui.Layout_Rect
	custom_rect: gui.Layout_Rect
	frame :: proc(h: ^TF_Harness, field_rect, custom_rect: ^gui.Layout_Rect) {
		gui.frame_begin(&h.ui, 300, 120, h.now)
		if w.column(&h.ui, gap = 8) {
			_ = w.text_field(&h.ui, &h.buf, {style = {width = gui.px(200)}})
			_ = w.button(&h.ui, "OK")
			cn := gui.node_open(&h.ui, "custom_editor", {width = gui.px(120), height = gui.px(24)}, {flags = {.Hit, .Focusable, .Text_Input}})
			if cr, ok := gui.node_rect(&h.ui, cn); ok do custom_rect^ = cr
			gui.node_close(&h.ui)
		}
		gui.frame_end(&h.ui)
		// Capture text_field's laid-out rect from the first Rect command of the field.
		for cmd in gui.commands(&h.ui) {
			if cmd.kind == .Rect && cmd.rect.w == 200 {
				field_rect^ = cmd.rect
				break
			}
		}
	}

	// No focus -> ok=false.
	frame(&h, &field_rect, &custom_rect)
	frame(&h, &field_rect, &custom_rect)
	_, ok := gui.text_input_wanted(&h.ui)
	testing.expect(t, !ok, "no focus -> text_input_wanted is false")

	// Tab 1 -> text_field focused -> ok=true with caret rect inside the field.
	gui.input_key(&h.ui, keymap.K_TAB, true, {})
	gui.input_key(&h.ui, keymap.K_TAB, false, {})
	frame(&h, &field_rect, &custom_rect)
	frame(&h, &field_rect, &custom_rect)
	ime_r, ok1 := gui.text_input_wanted(&h.ui)
	testing.expect(t, ok1, "focused text_field -> text_input_wanted is true")
	testing.expect(
		t,
		ime_r.w > 0 && ime_r.h > 0 &&
		ime_r.x >= field_rect.x && ime_r.x + ime_r.w <= field_rect.x + field_rect.w &&
		ime_r.y >= field_rect.y && ime_r.y + ime_r.h <= field_rect.y + field_rect.h,
		"caret rect lies inside the focused text_field",
	)

	// Tab 2 -> button focused -> ok=false.
	gui.input_key(&h.ui, keymap.K_TAB, true, {})
	gui.input_key(&h.ui, keymap.K_TAB, false, {})
	frame(&h, &field_rect, &custom_rect)
	frame(&h, &field_rect, &custom_rect)
	_, ok2 := gui.text_input_wanted(&h.ui)
	testing.expect(t, !ok2, "focused button -> text_input_wanted is false")

	// Tab 3 -> custom .Text_Input node (not a text_field) -> ok=true with its rect.
	gui.input_key(&h.ui, keymap.K_TAB, true, {})
	gui.input_key(&h.ui, keymap.K_TAB, false, {})
	frame(&h, &field_rect, &custom_rect)
	frame(&h, &field_rect, &custom_rect)
	ime_r3, ok3 := gui.text_input_wanted(&h.ui)
	testing.expect(t, ok3, "custom .Text_Input node -> text_input_wanted is true")
	testing.expect_value(t, ime_r3, custom_rect)
}

// Variable-width fake text_carets: grapheme 0 = 10px, grapheme 1 = 30px, grapheme 2 = 20px, rest = 10px.
@(private = "file")
var_width_carets :: proc(user: rawptr, text: string, font_size: f32, out: []f32) -> (int, bool) {
	if len(out) < 1 do return 0, false
	out[0] = 0
	count := 1
	x: f32 = 0
	pos := 0
	idx := 0
	widths := [?]f32{10, 30, 20}
	for pos < len(text) {
		pos = segment.grapheme_next(text, pos)
		if count >= len(out) do return count, false
		w := widths[idx] if idx < len(widths) else f32(10)
		x += w
		out[count] = x
		count += 1
		idx += 1
	}
	return count, true
}

@(test)
mouse_click_drag_and_double_click :: proc(t: ^testing.T) {
	h: TF_Harness
	cfg := gui.DEFAULT_CONFIG
	cfg.text_carets = var_width_carets
	tf_init(t, &h, .Mac, initial = "ab cd", cfg_in = cfg)
	defer tf_destroy(&h)
	tf_frame(&h)

	// Content starts at x = 8 (TF_PAD_X).
	// Grapheme boundaries in "ab cd":
	//   0 ('a'): 0..10  (screen 8..18)
	//   1 ('b'): 10..40 (screen 18..48)
	//   2 (' '): 40..60 (screen 48..68)
	//   3 ('c'): 60..70 (screen 68..78)
	//   4 ('d'): 70..80 (screen 78..88)

	// Click at screen x = 44 (closer to right edge of 'b' at 48 than left edge at 18 -> byte 2).
	gui.input_mouse_move(&h.ui, 44, 15)
	gui.input_mouse_button(&h.ui, true, 1)
	tf_frame(&h)
	gui.input_mouse_button(&h.ui, false, 1)
	tf_frame(&h)
	tf_type(&h, "!")
	testing.expect_value(t, tf_str(&h), "ab! cd")

	// Undo back to "ab cd".
	tf_key(&h, keymap.K_Z, {.Super})
	testing.expect_value(t, tf_str(&h), "ab cd")

	// Drag from x = 9 (byte 0) to x = 47 (byte 2) selects "ab", typing "XY" replaces it.
	gui.input_mouse_move(&h.ui, 9, 15)
	gui.input_mouse_button(&h.ui, true, 1)
	tf_frame(&h)
	gui.input_mouse_move(&h.ui, 47, 15)
	tf_frame(&h)
	gui.input_mouse_button(&h.ui, false, 1)
	tf_frame(&h)
	tf_type(&h, "XY")
	testing.expect_value(t, tf_str(&h), "XY cd")

	// Double-click inside "cd" (screen x = 72) selects "cd", typing "Z" replaces it.
	gui.input_mouse_move(&h.ui, 72, 15)
	gui.input_mouse_button(&h.ui, true, 2)
	tf_frame(&h)
	gui.input_mouse_button(&h.ui, false, 2)
	tf_frame(&h)
	tf_type(&h, "Z")
	testing.expect_value(t, tf_str(&h), "XY Z")

	// Triple-click anywhere in the field selects all, typing "ALL" replaces the whole buffer.
	gui.input_mouse_move(&h.ui, 20, 15)
	gui.input_mouse_button(&h.ui, true, 3)
	tf_frame(&h)
	gui.input_mouse_button(&h.ui, false, 3)
	tf_frame(&h)
	tf_type(&h, "ALL")
	testing.expect_value(t, tf_str(&h), "ALL")
}

@(test)
horizontal_scroll_and_clip_keep_caret_visible :: proc(t: ^testing.T) {
	h: TF_Harness
	h.opts.style = {width = gui.px(66)} // inner view_w = 66 - 16 = 50 px (5 graphemes)
	tf_init(t, &h, .Windows, initial = "abcdefghij") // 100 px wide
	defer tf_destroy(&h)
	tf_focus(&h)

	// Move to end: caret at x=100, view_w=50 -> must scroll right so caret is inside clip rect.
	tf_key(&h, keymap.K_END)
	clip_rect: gui.Layout_Rect
	caret_rect: gui.Layout_Rect
	has_clip, has_caret := false, false
	for cmd in gui.commands(&h.ui) {
		if cmd.kind == .Clip_Push {
			clip_rect = cmd.rect
			has_clip = true
		}
		if cmd.kind == .Rect && cmd.rect.w == 2 {
			caret_rect = cmd.rect
			has_caret = true
		}
	}
	testing.expect(t, has_clip && has_caret, "clip and caret commands present")
	testing.expect(t, caret_rect.x >= clip_rect.x && caret_rect.x + caret_rect.w <= clip_rect.x + clip_rect.w + 0.5, "caret stays inside clip viewport")
}

@(test)
text_field_allocates_nothing_per_frame :: proc(t: ^testing.T) {
	h: TF_Harness
	tf_init(t, &h, .Mac, initial = "hello world")
	defer tf_destroy(&h)
	reserve(&h.buf, 128) // app pre-reserves its own buffer
	tf_focus(&h)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)
	context.temp_allocator = mem.tracking_allocator(&track)

	for i in 0 ..< 10 {
		h.now += 300 * time.Millisecond
		gui.input_text(&h.ui, "a")
		tf_frame(&h)
		gui.input_key(&h.ui, keymap.K_LEFT, true, {})
		gui.input_key(&h.ui, keymap.K_LEFT, false, {})
		tf_frame(&h)
		gui.input_key(&h.ui, keymap.K_Z, true, {.Super})
		gui.input_key(&h.ui, keymap.K_Z, false, {.Super})
		tf_frame(&h)
		_ = gui.errors_take(&h.ui)
		_, _ = gui.next_wake(&h.ui)
		_, _ = gui.text_input_wanted(&h.ui)
		_ = i
	}
	testing.expect_value(t, track.total_allocation_count, 0)
}

package conformance

// Conformance suites for the public and third-party protocols Term implements.
//
// Every suite is a table of cases derived from the protocol's spec; each case
// names the clause it checks. A case either must pass, or carries `gap`: the
// reason Term does not meet that clause yet. The runner fails on both drifts:
//
//   - a case without a gap fails            → a regression against the spec;
//   - a case with a gap passes              → the gap is closed, remove it.
//
// A case with `run = nil` cannot be expressed against Term's API yet (the
// input it needs does not exist), so it always counts as a gap.
//
// The suites drive a real Terminal_Session (what the session core runs for
// every pane), so handlers a session registers (OSC 7, 22, 133 …) are in
// scope, not only the bare Terminal.

import "core:fmt"
import "core:strings"
import "core:testing"
import "core:time"
import proto "../../packages/session_wire"
import terminal "../../packages/vt"
import extension "../../packages/vt/extension"
import session "../../src/features/session"
import hl "../../packages/headless"

Case :: struct {
	id:   string,                 // stable, e.g. "kgp.delete.p"
	spec: string,                 // clause it checks
	gap:  string,                 // non-empty: known gap, why
	run:  proc(c: ^Ctx) -> bool,  // nil: not expressible yet
}

Ctx :: struct {
	sess:    ^session.Terminal_Session,
	written: [dynamic]u8, // bytes the session sent to its program
	why:     string,      // optional detail a failing case leaves behind
}

ctx_open :: proc(c: ^Ctx, cols: u16 = 80, rows: u16 = 24) {
	c.sess = session.session_create({cols = cols, rows = rows, xpixel = cols * 10, ypixel = rows * 20}, 0, {
		write  = proc(user: rawptr, data: []u8) { append(&(^Ctx)(user).written, ..data) },
		resize = proc(user: rawptr, size: proto.Size_Msg) {},
		user   = c,
	})
}

ctx_close :: proc(c: ^Ctx) {
	session.session_destroy(c.sess)
	delete(c.written)
}

// feed gives program output to the session the way the core does: stamped
// with the wall clock first (core_feed_clock), since the engine reads none.
feed :: proc(c: ^Ctx, s: string) {
	terminal.terminal_set_clock(&c.sess.term, time.to_unix_nanoseconds(time.now()) / i64(time.Millisecond))
	terminal.terminal_feed_string(&c.sess.term, s)
	hl.model_take_terminal_events(c.sess)
}

// reply drains every answer the terminal queued for the program.
reply :: proc(c: ^Ctx) -> string {
	b := strings.builder_make(context.temp_allocator)
	buf: [4096]u8
	for {
		n := terminal.terminal_drain_response(&c.sess.term, buf[:])
		if n <= 0 do break
		strings.write_bytes(&b, buf[:n])
	}
	return strings.to_string(b)
}

// ask feeds a query and returns the answer.
ask :: proc(c: ^Ctx, s: string) -> string {
	_ = reply(c)
	feed(c, s)
	return reply(c)
}

expect_reply :: proc(c: ^Ctx, query, want: string) -> bool {
	got := ask(c, query)
	if got != want do c.why = fmt_q(got, want)
	return got == want
}

fmt_q :: proc(got, want: string) -> string {
	return fmt.tprintf("got %q, want %q", got, want)
}

cursor :: proc(c: ^Ctx) -> (row, col: int) {
	return c.sess.term.parser.cursor.row, c.sess.term.parser.cursor.col
}

kitty :: proc(c: ^Ctx) -> ^extension.Kitty_Extension {
	for i in 0..<c.sess.term.extensions.ext_count {
		e := &c.sess.term.extensions.extensions[i]
		if e.name == "kitty_graphics" && e.user_data != nil do return (^extension.Kitty_Extension)(e.user_data)
	}
	return nil
}

image :: proc(c: ^Ctx, id: u32) -> ^extension.Kitty_Image {
	return extension.kitty_graphics_get_image(rawptr(kitty(c)), id)
}

// placements counts the active placements of image id (0 = any image).
placements :: proc(c: ^Ctx, id: u32) -> int {
	n := 0
	for p in kitty(c).placements do if p.is_active && (id == 0 || p.image_id == id) do n += 1
	return n
}

placement :: proc(c: ^Ctx, id, pid: u32) -> ^extension.Kitty_Placement {
	k := kitty(c)
	for &p in k.placements do if p.is_active && p.image_id == id && p.placement_id == pid do return &p
	return nil
}

// sgr_params_before: the parameters of the SGR a repaint puts in effect for
// the first `ch` it draws after its screen erase ("" when none precedes it).
sgr_params_before :: proc(paint: string, ch: byte) -> string {
	start := strings.index(paint, "\x1b[2J")
	if start < 0 do return ""
	i := strings.index_byte(paint[start:], ch)
	if i < 0 do return ""
	head := paint[:start + i]
	open := strings.last_index(head, "\x1b[")
	if open < 0 || !strings.has_suffix(head, "m") do return ""
	return head[open + 2:len(head) - 1]
}

// overline_on_x_only: in a repaint of "X" drawn with SGR 53 and "Y" after
// SGR 55, X's SGR carries 53 and Y's does not.
overline_on_x_only :: proc(c: ^Ctx, paint: string) -> bool {
	x, y := sgr_params_before(paint, 'X'), sgr_params_before(paint, 'Y')
	has53 :: proc(params: string) -> bool {
		for p in strings.split(params, ";", context.temp_allocator) do if p == "53" do return true
		return false
	}
	ok := has53(x) && !has53(y)
	if !ok do c.why = fmt.tprintf("SGR before X %q, before Y %q", x, y)
	return ok
}

// -define:CONFORMANCE_VERBOSE=true also prints every known gap and why it fails.
CONFORMANCE_VERBOSE :: #config(CONFORMANCE_VERBOSE, false)

Result :: struct {
	total, passed, gaps, broken: int,
}

// run_suite runs every case in a fresh session and reports drift.
run_suite :: proc(t: ^testing.T, name: string, cases: []Case) -> (r: Result) {
	ids := make(map[string]bool, context.temp_allocator)
	for k in cases {
		testing.expectf(t, !(k.id in ids), "%s: duplicate case id %s", name, k.id)
		ids[k.id] = true
		r.total += 1
		ok := false
		why := ""
		if k.run != nil {
			c: Ctx
			ctx_open(&c)
			ok = k.run(&c)
			why = c.why
			ctx_close(&c)
		}
		if ok do r.passed += 1
		if k.gap != "" do r.gaps += 1
		switch {
		case k.gap == "" && !ok:
			r.broken += 1
			testing.expectf(t, false, "%s %s FAILS (%s)%s%s", name, k.id, k.spec, ": " if why != "" else "", why)
		case k.gap != "" && !ok && CONFORMANCE_VERBOSE:
			fmt.printfln("  gap  %-34s %s%s%s", k.id, k.gap, " | " if why != "" else "", why)
		case k.gap != "" && ok:
			r.broken += 1
			testing.expectf(t, false, "%s %s now PASSES: remove its gap (%s)", name, k.id, k.gap)
		}
	}
	fmt.printfln("[conformance] %-22s %d/%d pass, %d known gaps", name, r.passed, r.total, r.gaps)
	return r
}

package conformance

// Shell integration: the marks a shell sends around its prompt and commands.
//   [SP] Semantic prompts (FinalTerm OSC 133), Per Bothner:
//        https://gitlab.freedesktop.org/Per_Bothner/specifications/blob/master/proposals/semantic-prompts.md
//        (last commit to the file: 6b555699, 2019-10-17)
//   [KI] kitty's OSC 133 extensions: https://sw.kovidgoyal.net/kitty/shell-integration/
//        ("Notes for shell developers"; docs/shell-integration.rst and
//        kitty/mouse.c, kitty/screen.c at kitty e970d21f)
//   [FI] what fish sends: https://fishshell.com/docs/4.2/terminal-compatibility.html
//   [VS] VS Code OSC 633: https://code.visualstudio.com/docs/terminal/shell-integration
//        and src/vs/platform/terminal/common/xterm/shellIntegrationAddon.ts
//        at microsoft/vscode 9fcdd644
//
// Each case quotes the clause it checks.

import "core:fmt"
import "core:testing"
import terminal "../../src/core/terminal"
import ie "../../src/core/terminal/input_encode"
import parser "../../src/core/terminal/parser"
import session "../../src/features/session"

@(private = "file")
ps :: proc(c: ^Ctx) -> ^parser.Parser { return &c.sess.term.parser }

@(private = "file")
state_is :: proc(c: ^Ctx, want: parser.Prompt_State) -> bool {
	got := ps(c).prompt_state
	if got != want do c.why = fmt_q(fmt_state(got), fmt_state(want))
	return got == want
}

@(private = "file")
fmt_state :: proc(s: parser.Prompt_State) -> string {
	switch s {
	case .None:      return "None"
	case .Prompt:    return "Prompt"
	case .Input:     return "Input"
	case .Executing: return "Executing"
	}
	return "?"
}

@(private = "file")
text_at :: proc(c: ^Ctx, row, n: int) -> string {
	b := make([]u8, n, context.temp_allocator)
	for col in 0 ..< n {
		ch := terminal.terminal_get_cell(&c.sess.term, row, col).char
		b[col] = u8(ch) if ch >= 0x20 && ch < 0x7f else ' '
	}
	return string(b)
}

@(private = "file")
at_cursor :: proc(c: ^Ctx, row, col: int) -> bool {
	r, cl := cursor(c)
	if r != row || cl != col do c.why = fmt.tprintf("cursor at %d,%d, want %d,%d", r, cl, row, col)
	return r == row && cl == col
}

// click: what a plain left press at (col, row), 1-based, in the prompt sends.
@(private = "file")
click :: proc(c: ^Ctx, col, row: int, mods: ie.Mods = {}) -> string {
	res, ok := ie.encode_prompt_click({kind = .Press, button = .Left, mods = mods, col = col, row = row}, ie.prompt_click_modes(ps(c)))
	if !ok do return ""
	b := make([]u8, res.len, context.temp_allocator)
	copy(b, res.bytes[:res.len])
	return string(b)
}

@(private = "file")
click_is :: proc(c: ^Ctx, col, row: int, want: string, mods: ie.Mods = {}) -> bool {
	got := click(c, col, row, mods)
	if got != want do c.why = fmt_q(got, want)
	return got == want
}

@(private = "file")
command_is :: proc(c: ^Ctx, want: string) -> bool {
	got := session.session_shell_command(c.sess)
	if got != want do c.why = fmt_q(got, want)
	return got == want
}

@(private = "file")
exit_is :: proc(c: ^Ctx, has: bool, code: i32 = 0) -> bool {
	p := ps(c)
	ok := p.has_cmd_exit == has && (!has || p.last_cmd_exit == code)
	if !ok do c.why = fmt.tprintf("exit (%v, %d), want (%v, %d)", p.has_cmd_exit, p.last_cmd_exit, has, code)
	return ok
}

SHELL_INTEGRATION_CASES := [?]Case{
	// --- OSC 133 [SP] -----------------------------------------------------
	{id = "osc133.A.prompt-mode", spec = "[SP] A: \"start a new command, and enter prompt mode\"", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]133;A\x07$ ")
		return state_is(c, .Prompt) && c.sess.in_prompt && !c.sess.command_running
	}},
	{id = "osc133.A.fresh-line", spec = "[SP] A: \"First do a fresh-line\" (L: \"Otherwise, do the equivalent of \\r\\n\")", run = proc(c: ^Ctx) -> bool {
		feed(c, "out\x1b]133;A\x07")
		return at_cursor(c, 1, 0)
	}},
	{id = "osc133.A.fresh-line-col0", spec = "[SP] L: \"If the cursor is the initial column ..., do nothing\"", run = proc(c: ^Ctx) -> bool {
		feed(c, "out\r\n\x1b]133;A\x07")
		return at_cursor(c, 1, 0)
	}},
	{id = "osc133.A.unknown-options", spec = "[SP] \"A terminal must ignore an option whose option-name it doesn't recognize\"", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]133;A;foo=bar;aid=12;cl=m;special_key=1\x07$ ")
		return state_is(c, .Prompt) && c.sess.in_prompt
	}},
	{id = "osc133.unknown-command", spec = "[SP] a command is one letter (\"OSC \\\"133;C\\\"\"): 133;CX is no C", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]133;A\x07$ \x1b]133;CX\x07")
		return state_is(c, .Prompt) && !c.sess.command_running
	}},
	{id = "osc133.L.fresh-line", spec = "[SP] L: \"If the cursor is the initial column ..., do nothing. Otherwise, do the equivalent of \\\"\\r\\n\\\"\"", run = proc(c: ^Ctx) -> bool {
		feed(c, "out\x1b]133;L\x07")
		if !at_cursor(c, 1, 0) do return false
		feed(c, "\x1b]133;L\x07")
		return at_cursor(c, 1, 0)
	}},
	{id = "osc133.N.prompt", spec = "[SP] N: \"Same as OSC \\\"133;A\\\" but may first implicitly terminate a previous command\"", run = proc(c: ^Ctx) -> bool {
		feed(c, "out\x1b]133;N;aid=7\x07$ ")
		return state_is(c, .Prompt) && c.sess.in_prompt && at_cursor(c, 1, 2)
	}},
	{id = "osc133.P.prompt", spec = "[SP] P: \"Explicit start of prompt. Optional after an A or N command\" (k=i default)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]133;A\x07\x1b]133;P;k=i\x07$ ")
		return state_is(c, .Prompt)
	}},
	{id = "osc133.P.continuation", spec = "[SP] \"on a fresh (empty) line ... OSC 133;P ... is the start of a continuation input line\" (k=c)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]133;A\x07$ \x1b]133;B\x07echo \\\r\n\x1b]133;P;k=c\x07> \x1b]133;B\x07")
		return state_is(c, .Input) && text_at(c, 0, 8) == "$ echo \\"
	}},
	{id = "osc133.B.input", spec = "[SP] B: \"End of prompt and start of user input\"", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]133;A\x07$ \x1b]133;B\x07")
		return state_is(c, .Input) && c.sess.in_prompt && !c.sess.command_running
	}},
	{id = "osc133.B.options", spec = "[SP] B takes _options_; unknown ones are ignored", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]133;A\x07$ \x1b]133;B;aid=3;x=y\x07")
		return state_is(c, .Input)
	}},
	{id = "osc133.I.input", spec = "[SP] I: \"End of prompt and start of user input, terminated by end-of-line\"", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]133;A\x07$ \x1b]133;I\x07")
		return state_is(c, .Input) && c.sess.in_prompt
	}},
	{id = "osc133.C.output", spec = "[SP] C: \"End of input, and start of output\"", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]133;A\x07$ \x1b]133;B\x07ls\r\n\x1b]133;C\x07")
		return state_is(c, .Executing) && c.sess.command_running && ps(c).cmd_out.started
	}},
	{id = "osc133.D.exit-code", spec = "[SP] D: exit-code \"must be an integer code, where 0 means the command succeeded\"", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]133;A\x07\x1b]133;C\x07\x1b]133;D;2\x07")
		return state_is(c, .None) && !c.sess.command_running && exit_is(c, true, 2)
	}},
	{id = "osc133.D.no-code", spec = "[SP] D: \"The exit-code need not be specified\": a D without one reports none, not the last command's", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]133;A\x07\x1b]133;C\x07\x1b]133;D;2\x07")
		feed(c, "\x1b]133;A\x07\x1b]133;C\x07\x1b]133;D\x07")
		return state_is(c, .None) && exit_is(c, false)
	}},
	{id = "osc133.D.cancelled", spec = "[SP] \"If input is cancelled ... avoid emitting a OSC 133;C command, and instead just emit a OSC 133;D\"", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]133;A\x07$ \x1b]133;B\x07ls^C\r\n\x1b]133;D\x07")
		return state_is(c, .None) && !c.sess.command_running && !c.sess.in_prompt && !ps(c).cmd_out.started
	}},
	{id = "osc133.D.without-A", spec = "[SP] D: \"End of current command\", also when no A was seen", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]133;D;0\x07")
		return state_is(c, .None) && !c.sess.command_running && exit_is(c, true, 0)
	}},
	{id = "osc133.D.err-precedence", spec = "[SP] D: \"there may be an err= option, which non-legacy terminals should give precedence to\"", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]133;A\x07\x1b]133;C\x07\x1b]133;D;0;err=3\x07")
		return exit_is(c, true, 3)
	}},
	{id = "osc133.D.err-empty", spec = "[SP] D: \"The err=_value_ option is more general: an empty string is success\"", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]133;A\x07\x1b]133;C\x07\x1b]133;D;1;err=\x07")
		return exit_is(c, true, 0)
	}},
	// --- kitty's OSC 133 extensions [KI], sent by fish [FI] ----------------
	{id = "osc133.A.k-s", spec = "[KI] A;k=s: \"the secondary (PS2) prompt is starting at the current line\": the primary prompt stays", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]133;A\x07$ \x1b]133;B\x07echo \\\r\n\x1b]133;A;k=s\x07> ")
		return state_is(c, .Prompt) && text_at(c, 0, 8) == "$ echo \\" && at_cursor(c, 1, 2)
	}},
	{id = "osc133.A.redraw-0", spec = "[KI] A;redraw=0: \"the shell will not redraw the prompt on resize so it should not erase it\"", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]133;A;redraw=0\x07$ one\r\n\x1b]133;A;redraw=0\x07$ ")
		return text_at(c, 0, 5) == "$ one"
	}},
	{id = "osc133.A.click-events", spec = "[KI] A;click_events=1: \"kitty will thus send a click event to the shell when the user clicks somewhere in the prompt ... encoded in the SGR encoding from xterm\" (mouse.c: encode_mouse_event_impl(&mpos, SGR_PROTOCOL, 1, PRESS, 0))", run = proc(c: ^Ctx) -> bool {
		feed(c, "out\r\n\x1b]133;A;click_events=1\x07$ \x1b]133;B\x07ls -l")
		return click_is(c, 5, 2, "\x1b[<0;5;2M") && click_is(c, 1, 9, "\x1b[<0;1;9M")
	}},
	{id = "osc133.A.click-events-relative", spec = "[KI] click_events=2: \"y-coordinates relative to the top line of the current prompt ... y is zero for cells on the top line\"", run = proc(c: ^Ctx) -> bool {
		feed(c, "out\r\n\x1b]133;A;click_events=2\x07$ \x1b]133;B\x07echo \\")
		if !click_is(c, 5, 2, "\x1b[<0;5;1M") do return false
		// kitty/screen.c screen_cursor_at_a_shell_prompt: the nearest prompt line, a secondary one too
		feed(c, "\r\n\x1b]133;A;k=s\x07> \x1b]133;B\x07")
		return click_is(c, 3, 3, "\x1b[<0;3;1M")
	}},
	{id = "osc133.A.click-events-off-prompt", spec = "[KI] mouse.c move_cursor_to_mouse_if_at_shell_prompt: no event unless the cursor is at a shell prompt at or above the click", run = proc(c: ^Ctx) -> bool {
		feed(c, "out\r\n\x1b]133;A\x07$ \x1b]133;B\x07")
		if !click_is(c, 3, 2, "") do return false // no click_events
		feed(c, "\x1b]133;A;click_events=1\x07$ \x1b]133;B\x07")
		if !click_is(c, 3, 1, "") do return false // above the prompt
		if !click_is(c, 3, 2, "", {.Ctrl}) do return false // a modified click is no click event
		feed(c, "\x1b]133;C\x07")
		return click_is(c, 3, 2, "") // the command runs: no prompt
	}},
	{id = "osc133.C.cmdline_url", spec = "[KI] \"<OSC>133;C;cmdline_url=cmdline as UTF-8 URL %-escaped text<ST>\"; [FI] fish 4.2 sends it", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]133;A;click_events=1\x07$ \x1b]133;C;cmdline_url=ls%20-la%20%C3%BC%3Bx\x07")
		return command_is(c, "ls -la ü;x")
	}},
	{id = "osc133.C.cmdline", spec = "[KI] \"<OSC>133;C;cmdline=cmdline encoded by %q<ST>\" (bash printf %q, $'' for control characters)", run = proc(c: ^Ctx) -> bool {
		// bash 5.3: printf %q "echo 'a b' $HOME", and a two-line command
		feed(c, "\x1b]133;A\x07$ \x1b]133;C;cmdline=echo\\ \\'a\\ b\\'\\ \\$HOME\x07")
		if !command_is(c, "echo 'a b' $HOME") do return false
		feed(c, "\x1b]133;D;0\x07\x1b]133;A\x07$ \x1b]133;C;cmdline=$'for i in 1\\ndo x; done'\x07")
		return command_is(c, "for i in 1 do x; done") // Term shows a line break as a space
	}},
	// --- OSC 633 [VS] -----------------------------------------------------
	{id = "osc633.A", spec = "[VS] \"OSC 633 ; A ST: Mark prompt start.\"", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]633;A\x07$ ")
		return state_is(c, .Prompt) && c.sess.in_prompt
	}},
	{id = "osc633.B", spec = "[VS] \"OSC 633 ; B ST: Mark prompt end.\"", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]633;A\x07$ \x1b]633;B\x07")
		return state_is(c, .Input) && c.sess.in_prompt
	}},
	{id = "osc633.C", spec = "[VS] \"OSC 633 ; C ST: Mark pre-execution.\"", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]633;A\x07$ \x1b]633;B\x07ls\r\n\x1b]633;C\x07")
		return state_is(c, .Executing) && c.sess.command_running
	}},
	{id = "osc633.D.exit", spec = "[VS] \"OSC 633 ; D [; <exitcode>] ST: Mark execution finished with an optional exit code.\"", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]633;A\x07\x1b]633;C\x07\x1b]633;D;7\x07")
		return state_is(c, .None) && !c.sess.command_running && exit_is(c, true, 7) && ps(c).cmd_seq == 1
	}},
	{id = "osc633.D.no-code", spec = "[VS] D: the exit code is optional", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]633;A\x07\x1b]633;C\x07\x1b]633;D\x07")
		return state_is(c, .None) && !c.sess.command_running && exit_is(c, false) && ps(c).cmd_seq == 1
	}},
	{id = "osc633.E.commandline", spec = "[VS] \"E ; <commandline>\": \"escape ascii characters using the \\xAB format ... and escape the \\ character using \\\\\"", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]633;A\x07$ \x1b]633;B\x07\x1b]633;E;echo\\x20a\\x3b echo b\\\\c\x07\x1b]633;C\x07")
		return command_is(c, "echo a; echo b\\c")
	}},
	{id = "osc633.E.nonce", spec = "[VS] \"Format: OSC 633 ; E [; <CommandLine> [; <Nonce>]] ST\": the nonce is no part of the command line", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]633;A\x07$ \x1b]633;E;ls\\x20-l;5f3e0c1a-nonce\x07")
		return command_is(c, "ls -l")
	}},
	{id = "osc633.P.cwd", spec = "[VS] \"Cwd: Reports the current working directory to the terminal.\" (OSC 633 ; P ; Cwd=<value> ; <nonce>, value deserialized)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]633;P;Cwd=/tmp/a\\x3bb c;0123abcd\x07")
		got := session.session_get_cwd_path(c.sess)
		if got != "/tmp/a;b c" do c.why = fmt_q(got, "/tmp/a;b c")
		return got == "/tmp/a;b c"
	}},
	{id = "osc633.P.unknown", spec = "[VS] P: \"only known properties will be handled\"", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]7;file:///tmp/x\x07\x1b]633;P;Foo=/elsewhere\x07\x1b]633;P;Cwd\x07")
		return session.session_get_cwd_path(c.sess) == "/tmp/x"
	}},
	{id = "osc633.P.is-property", spec = "[VS] 633;P is \"Set a property\", not 133's prompt start: the input area stays open", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]133;A\x07$ \x1b]133;B\x07\x1b]633;P;IsWindows=False\x07")
		return state_is(c, .Input)
	}},
}

@(test)
test_shell_integration_conformance :: proc(t: ^testing.T) {
	run_suite(t, "shell-integration", SHELL_INTEGRATION_CASES[:])
}

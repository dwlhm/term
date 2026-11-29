package feature_program_tests

// term.ui: the OSC 8400 strings it builds and the events it reads back.

import "core:os"
import "core:strings"
import "core:testing"
import proto "../../session_proto"

@(test)
test_ui_builds_surfaces_and_reads_events :: proc(t: ^testing.T) {
	r := rig_run(`local ui = require "term.ui"
return term.program { name = "t", main = function(p)
  assert(ui.probe() == "\27]8400;?\27\\")
  assert(ui.reset() == "\27]8400;0\27\\")
  assert(ui.target(0) == "\27]8400;1;0\7")
  assert(ui.target(2, "hello") == "\27]8400;1;2\7hello")
  local sp = ui.split { id = 1, parent = 0, dir = "right", ratio = 40, focus = true }
  assert(sp == "\27]8400;2;1;0;0;40;1\27\\", "split: " .. sp)
  assert(ui.split { id = 2, ratio = 99 } == "\27]8400;2;2;0;0;90;0\27\\", "ratio is clamped")
  local pop = ui.popup { id = 5, w = 32, h = 10, anchor = "center", z = 20, chrome = "modal", title = "Find" }
  assert(pop == "\27]8400;3;5;32;10;0;0;0;20;2;1;RmluZA==\27\\", "popup: " .. pop)
  assert(ui.popup { title = "ab" }:find(";YWI=\27\\", 1, true), "base64 pads")
  assert(ui.focus(1) == "\27]8400;4;1\27\\")
  assert(ui.show(5) == "\27]8400;5;5;1\27\\")
  assert(ui.hide(5) == "\27]8400;5;5;0\27\\")
  assert(ui.close(5) == "\27]8400;6;5\27\\")
  assert(ui.bind(3, 7, "cover") == "\27]8400;10;3;7;1\27\\")
  assert(ui.bind(3, 0) == "\27]8400;10;3;0;0\27\\", "image 0 unbinds")
  assert(ui.fence(3, 42) == "\27]8400;13;3;42\27\\")
  local ev = ui.parse_event("\27]8400;?1\27\\")
  assert(ev.kind == "probe" and ev.supported and not ev.layer)
  ev = ui.parse_event("\27]8400;?1;layer=1\27\\")
  assert(ev.kind == "probe" and ev.supported and ev.layer, "probe with layers")
  ev = ui.parse_event("\27]8400;13;3;42\27\\")
  assert(ev and ev.kind == "fence" and ev.id == 3 and ev.seq == 42, "fence")
  ev = ui.parse_event("\27]8400;6;5\27\\")
  assert(ev.kind == "close" and ev.id == 5)
  ev = ui.parse_event("\27]8400;7;2;68656c6c6f\27\\")
  assert(ev.kind == "input" and ev.id == 2 and ev.data == "hello")
  ev = ui.parse_event("\27]8400;8;5\7")
  assert(ev.kind == "focus" and ev.id == 5)
  ev = ui.parse_event("\27]8400;9;1;40;24\27\\")
  assert(ev.kind == "resize" and ev.cols == 40 and ev.rows == 24 and ev.w_px == nil and ev.h_px == nil and ev.scale == nil)
  ev = ui.parse_event("\27]8400;9;1;40;24;800;480;200\27\\")
  assert(ev.kind == "resize" and ev.cols == 40 and ev.rows == 24 and ev.w_px == 800 and ev.h_px == 480 and ev.scale == 200)
  -- a caller that cut the event out of its input passes it without ST
  ev = ui.parse_event("\27]8400;7;1;71")
  assert(ev and ev.kind == "input" and ev.id == 1 and ev.data == "q", "input without ST")
  ev = ui.parse_event("\27]8400;8;2")
  assert(ev and ev.kind == "focus" and ev.id == 2, "focus without ST")
  ev = ui.parse_event("typed\27]8400;6;3\27\\more")
  assert(ev and ev.kind == "close" and ev.id == 3, "an event amid other bytes")
  assert(ui.parse_event("plain text") == nil and ui.parse_event(42) == nil)
  local ok = pcall(ui.split, "right")
  assert(not ok, "split takes a table")
  p:print("ok")
end }`)
	testing.expectf(t, r.code == 0 && r.out == "ok\n", "%s", rig_describe(r))
}

@(test)
test_window_says_why_it_cannot :: proc(t: ^testing.T) {
	dir := rig_dir()
	// a control socket nobody listens on: no GUI window is touched
	os.set_env(proto.CTL_SOCK_ENV, strings.concatenate({dir, "/ctl.sock"}, context.temp_allocator))
	defer os.unset_env(proto.CTL_SOCK_ENV)
	r := rig_run(`return term.program { name = "t", main = function(p)
  for _, spec in ipairs({ { "show" }, { "split", direction = "down", session = 3 }, { "tab" },
      { "attach" }, { "split", direction = "sideways" }, { "fly" } }) do
    local ok, e = pcall(p.window, p, spec)
    p:print(spec[1], ok, e)
  end
  p:print(pcall(p.window, p, "show"))
end }`, dir = dir)
	want := "show\tfalse\twindow: the GUI is not running\n" +
		"split\tfalse\twindow: the GUI is not running\n" +
		"tab\tfalse\twindow: the GUI is not running\n" +
		"attach\tfalse\twindow attach needs a session\n" +
		"split\tfalse\twindow split: direction \"sideways\" is not right, down, left or up\n" +
		"fly\tfalse\twindow: \"fly\" is not split, tab, show or attach\n"
	testing.expectf(t, r.code == 0 && strings.has_prefix(r.out, want) && strings.contains(r.out, "window takes {verb, …}"), "%s", rig_describe(r))
}

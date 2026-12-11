package feature_program_tests

// A screen as a program reads it (p:screen_load of a saved snapshot), and
// term.screen, term.input and term.status over it.

import "core:testing"

SCREEN_DATA :: #directory + "../../../../packages/headless/elements/tests/testdata/"

@(test)
test_a_saved_screen_and_the_packages_that_read_it :: proc(t: ^testing.T) {
	r := rig_run(`local screen, input, status = require "term.screen", require "term.input", require "term.status"
return term.program { name = "t", main = function(p)
  local s = p:screen_load("` + SCREEN_DATA + `gum_choose.json")
  assert(s.cols == 100 and s.rows == 30, "size")
  assert(s:line(2) == "> apple" and #s:lines() == 30 and s:lines()[3] == "  banana", "lines")
  local c = s:cell(2, 1)
  assert(c.char == ">" and c.fg == 212 and not c.bold and s:cell(99, 1) == nil, "cells")
  local es = s:elements()
  assert(#es == 4 and es[1].ref == "@e1" and es[1].role == "listitem" and es[1].selected and es[1].name == "apple", "elements")
  assert(s.cursor.visible == false and s.prompt == "none" and s.status.state == "clear")
  assert(not pcall(function() s.cols = 1 end), "read-only")
  -- term.screen
  assert(screen.match(s, "@e1").name == "apple" and screen.match(s, "@e9") == nil, "by ref")
  local b = screen.match(s, "banana")
  assert(b.role == "text" and b.row == 3 and b.col == 3 and b.width == 6, "by text")
  assert(screen.match(s, { role = "listitem", selected = true }).name == "apple", "by locator")
  assert(screen.match(s, { role = "listitem", nth = 2 }).name == "banana", "nth")
  assert(screen.match(s, function(x) return x.rows == 30 and "yes" end) == "yes", "a predicate's value")
  assert(not pcall(screen.match, s, { colour = "red" }), "an unknown locator field")
  local hit = screen.find(s, "^> (%a+)$")
  assert(hit.row == 2 and hit.col == 1 and hit.text == "> apple" and hit[1] == "apple", "find")
  assert(screen.find_last(s, "^  (%a+)$") ~= nil and screen.find(s, "zzz") == nil, "find_last / none")
  local refined = screen.elements(s, function(x, base) return { { role = "button", name = "Go", row = 1, col = 1 } } end)
  assert(refined[1].ref == "@e5" and refined[1].text == "" and refined[1].source == "refined", "refine adds after the base refs")
  -- term.input
  local k = input.key("Ctrl+C", "Enter")
  assert(k.kind == "keys" and k.keys[2] == "Enter" and k.keys.n == nil, "keys")
  local click = input.click(es[1])
  assert(click.row == es[1].row and click.col == es[1].col + (es[1].width - 1) // 2, "the middle of an element")
  assert(input.paste("x").paste and input.scroll({ row = 2, col = 3 }, -2).n == -2, "paste, scroll")
  assert(not pcall(input.text, "") and not pcall(input.click, "nowhere") and not pcall(input.key), "checked")
  -- term.status
  assert(status.state(s) == "clear" and not status.idle(s) and not status.settled(s), "status")
  assert(status.is({ status = { app = "x" }, process = "zsh" }, "y", "zsh"), "status.is by process")
  assert(status.gen(s) == s.status.gen and math.type(s.status.gen) == "integer", "status.gen")
  local later = { status = { state = "done", gen = 9 } }
  assert(status.since(later, 8) and not status.since(later, 9) and status.settled(later), "a report after gen 8")
  p:print("ok")
end }`)
	testing.expectf(t, r.code == 0 && r.out == "ok\n", "%s", rig_describe(r))
}

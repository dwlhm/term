package gui

import "core:fmt"
import "core:strings"

// dump writes the last built frame as text, one node per line, indented by
// depth: name, quoted text, [x,y wxh] in absolute pixels, then state words.
//
//	root [0,0 800x600]
//	  button "Save" [12,40 80x24] hovered
dump :: proc(ui: ^Ui, b: ^strings.Builder) {
	f := &ui.frames[ui.cur]
	for i in 0 ..< u32(f.tree.count) {
		depth := 0
		for p := f.parent[i]; p != NONE; p = f.parent[p] do depth += 1
		for _ in 0 ..< depth do strings.write_string(b, "  ")
		strings.write_string(b, f.name[i])
		if f.text[i].len > 0 do fmt.sbprintf(b, " %q", node_text(f, i))
		r := abs_rect(f, i)
		fmt.sbprintf(b, " [%v,%v %vx%v]", r.x, r.y, r.w, r.h)
		resp := response(ui, i)
		if .Hovered in resp do strings.write_string(b, " hovered")
		if .Pressed in resp do strings.write_string(b, " pressed")
		if .Focused in resp do strings.write_string(b, " focused")
		if .Focus_Visible in resp do strings.write_string(b, " focus-visible")
		strings.write_byte(b, '\n')
	}
}

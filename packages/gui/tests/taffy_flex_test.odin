package gui_tests

// Layout conformance against Taffy's flex fixtures: CSS in, Chrome's layout
// out. Source and licence: conformance/taffy/ (MIT). A fixture that uses CSS
// the engine does not support is skipped with its reason; every other
// fixture must match exactly.

import "core:encoding/xml"
import "core:fmt"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"
import gui ".."

TAFFY_FLEX :: #load("conformance/taffy/flex_border_box_ltr.xml", string)

// The number of fixtures skipped for unsupported CSS. A change here means
// support was added (lower it) or a fixture was newly excluded (justify it).
TAFFY_FLEX_EXPECTED_SKIPS :: 332

@(test)
taffy_flex_conformance :: proc(t: ^testing.T) {
	doc, err := xml.parse_string(TAFFY_FLEX)
	testing.expect_value(t, err, xml.Error.None)
	if err != .None do return
	defer xml.destroy(doc)

	tree: gui.Layout_Tree
	testing.expect_value(t, gui.layout_tree_init(&tree, 256), nil)
	defer gui.layout_tree_destroy(&tree)

	reasons := make(map[string]int)
	defer {
		for k in reasons do delete(k)
		delete(reasons)
	}
	failures: [dynamic]string
	defer {
		for f in failures do delete(f)
		delete(failures)
	}
	pass, skipped := 0, 0

	for v in doc.elements[0].value {
		id, is_el := v.(xml.Element_ID)
		if !is_el || doc.elements[id].ident != "test" do continue
		name, _ := xml.find_attribute_val_by_key(doc, id, "name")
		rounding, _ := xml.find_attribute_val_by_key(doc, id, "use-rounding")

		reason := ""
		viewport, _ := xml.find_child_by_ident(doc, id, "viewport")
		vw, _ := xml.find_attribute_val_by_key(doc, viewport, "width")
		vh, _ := xml.find_attribute_val_by_key(doc, viewport, "height")
		if vw != "max-content" || vh != "max-content" do reason = "viewport"

		input, _ := xml.find_child_by_ident(doc, id, "input")
		root_el, has_div := xml.find_child_by_ident(doc, input, "div")
		if !has_div do reason = "element text"
		tree.count = 0
		root := gui.NONE
		if reason == "" do root, reason = build_node(doc, root_el, &tree, gui.NONE, true, true)
		if reason != "" {
			skipped += 1
			if reason in reasons {
				reasons[reason] += 1
			} else {
				reasons[strings.clone(reason)] = 1
			}
			continue
		}

		gui.layout_compute(&tree, root, {gui.MAX_CONTENT, gui.MAX_CONTENT})
		expect, _ := xml.find_child_by_ident(doc, id, "expectations")
		exp_root, _ := xml.find_child_by_ident(doc, expect, "node")
		if msg, ok := compare_node(doc, exp_root, &tree, root, rounding != "false", "root"); ok {
			pass += 1
		} else {
			append(&failures, fmt.aprintf("%s: %s", name, msg))
		}
	}

	keys, _ := slice.map_keys(reasons, context.temp_allocator)
	slice.sort(keys)
	fmt.printfln("taffy flex: %d pass, %d fail, %d skipped", pass, len(failures), skipped)
	for k in keys do fmt.printfln("  skip %-28s %d", k, reasons[k])
	for f in failures do fmt.printfln("  FAIL %s", f)

	testing.expect_value(t, len(failures), 0)
	testing.expect_value(t, skipped, TAFFY_FLEX_EXPECTED_SKIPS)
}

@(private = "file")
compare_node :: proc(doc: ^xml.Document, exp: xml.Element_ID, tree: ^gui.Layout_Tree, node: u32, rounded: bool, path: string) -> (string, bool) {
	r := tree.rounded[node] if rounded else tree.rect[node]
	want := [4]f32{attr_f32(doc, exp, "x"), attr_f32(doc, exp, "y"), attr_f32(doc, exp, "width"), attr_f32(doc, exp, "height")}
	got := [4]f32{r.x, r.y, r.w, r.h}
	for i in 0 ..< 4 {
		// Taffy's own tolerance (tests/xml.rs at 6d53ad8): "Chrome and Taffy
		// format/round subpixel used sizes slightly differently".
		if abs(got[i] - want[i]) >= 0.1 {
			return fmt.tprintf("%s: got %v want %v", path, got, want), false
		}
	}
	child := tree.first_child[node]
	i := 0
	for v in doc.elements[exp].value {
		cid, is_el := v.(xml.Element_ID)
		if !is_el || doc.elements[cid].ident != "node" do continue
		if child == gui.NONE do return fmt.tprintf("%s: missing child %d", path, i), false
		if msg, ok := compare_node(doc, cid, tree, child, rounded, fmt.tprintf("%s/%d", path, i)); !ok do return msg, false
		child = tree.next_sibling[child]
		i += 1
	}
	return "", true
}

@(private = "file")
attr_f32 :: proc(doc: ^xml.Document, id: xml.Element_ID, key: string) -> f32 {
	s, _ := xml.find_attribute_val_by_key(doc, id, key)
	v, _ := strconv.parse_f32(s)
	return v
}

// build_node turns a fixture <div> into a node, or returns why it cannot.
@(private = "file")
build_node :: proc(doc: ^xml.Document, el: xml.Element_ID, tree: ^gui.Layout_Tree, parent: u32, is_root: bool, parent_positioned: bool) -> (u32, string) {
	st: gui.Style
	positioned := false
	for a in doc.elements[el].attribs {
		if a.key == "position" && (a.val == "relative" || a.val == "absolute") do positioned = true
		if reason := apply_attr(&st, a.key, a.val, is_root); reason != "" do return gui.NONE, reason
	}
	// Only direct flex parents act as containing blocks; skip absolute children
	// whose parent is position: static (containing block is an ancestor).
	if !is_root && st.position == .Absolute && !parent_positioned {
		return gui.NONE, "containing block"
	}
	node := gui.layout_tree_add(tree, st, parent)
	for v in doc.elements[el].value {
		switch x in v {
		case string:
			if strings.trim_space(x) != "" do return gui.NONE, "text content"
		case xml.Element_ID:
			if doc.elements[x].ident != "div" do return gui.NONE, fmt.tprintf("element %s", doc.elements[x].ident)
			if _, reason := build_node(doc, x, tree, node, false, positioned); reason != "" do return gui.NONE, reason
		}
	}
	return node, ""
}

@(private = "file")
apply_attr :: proc(st: ^gui.Style, key, val: string, is_root: bool) -> string {
	ok := true
	switch key {
	case "direction":
		ok = val == "ltr"
	case "position":
		switch val {
		case "relative":
			st.position = .Relative
		case "absolute":
			// The fixture root is absolute only to place it at the origin.
			if !is_root do st.position = .Absolute
		case:
			ok = false
		}
	case "display":
		switch val {
		case "flex":
		case "none":
			st.hidden = true
		case:
			ok = false
		}
	case "box-sizing":
		ok = val == "border-box"
	case "flex-wrap":
		ok = val == "nowrap"
	case "flex-direction":
		switch val {
		case "row":
			st.direction = .Row
		case "column":
			st.direction = .Column
		case "row-reverse":
			st.direction = .Row_Reverse
		case "column-reverse":
			st.direction = .Column_Reverse
		case:
			ok = false
		}
	case "justify-content":
		switch val {
		case "normal", "flex-start":
			st.justify = .Flex_Start
		case "flex-end":
			st.justify = .Flex_End
		case "start":
			st.justify = .Start
		case "end":
			st.justify = .End
		case "center":
			st.justify = .Center
		case "space-between":
			st.justify = .Space_Between
		case "space-around":
			st.justify = .Space_Around
		case "space-evenly":
			st.justify = .Space_Evenly
		case:
			ok = false
		}
	case "align-items":
		st.align_items, ok = parse_align(val)
	case "align-self":
		if val == "auto" {
			st.align_self = .Auto
		} else {
			a: gui.Align
			a, ok = parse_align(val)
			st.align_self = gui.Align_Self(u8(a) + 1)
		}
	case "align-content":
		switch val {
		case "normal", "stretch":
			st.align_content = .Stretch
		case "flex-start":
			st.align_content = .Flex_Start
		case "flex-end":
			st.align_content = .Flex_End
		case "start":
			st.align_content = .Start
		case "end":
			st.align_content = .End
		case "center":
			st.align_content = .Center
		case "space-between":
			st.align_content = .Space_Between
		case "space-around":
			st.align_content = .Space_Around
		case "space-evenly":
			st.align_content = .Space_Evenly
		case:
			ok = false
		}
	case "width":
		st.width, ok = parse_dim(val, false)
	case "height":
		st.height, ok = parse_dim(val, false)
	case "min-width":
		st.min_width, ok = parse_dim(val, false)
	case "min-height":
		st.min_height, ok = parse_dim(val, false)
	case "max-width":
		st.max_width, ok = parse_dim(val, true)
	case "max-height":
		st.max_height, ok = parse_dim(val, true)
	case "flex-basis":
		st.basis, ok = parse_dim(val, false)
	case "flex-grow":
		st.grow, ok = strconv.parse_f32(val)
	case "flex-shrink":
		v: f32
		v, ok = strconv.parse_f32(val)
		st.shrink = v
	case "margin-left":
		st.margin.left, ok = parse_dim(val, false)
	case "margin-right":
		st.margin.right, ok = parse_dim(val, false)
	case "margin-top":
		st.margin.top, ok = parse_dim(val, false)
	case "margin-bottom":
		st.margin.bottom, ok = parse_dim(val, false)
	case "padding-left":
		st.padding.left, ok = parse_length(val)
	case "padding-right":
		st.padding.right, ok = parse_length(val)
	case "padding-top":
		st.padding.top, ok = parse_length(val)
	case "padding-bottom":
		st.padding.bottom, ok = parse_length(val)
	case "border-left":
		st.border.left, ok = parse_length(val)
	case "border-right":
		st.border.right, ok = parse_length(val)
	case "border-top":
		st.border.top, ok = parse_length(val)
	case "border-bottom":
		st.border.bottom, ok = parse_length(val)
	case "left":
		st.inset.left, ok = parse_dim(val, false)
	case "right":
		st.inset.right, ok = parse_dim(val, false)
	case "top":
		st.inset.top, ok = parse_dim(val, false)
	case "bottom":
		st.inset.bottom, ok = parse_dim(val, false)
	case "column-gap":
		st.column_gap, ok = parse_length(val)
	case "row-gap":
		st.row_gap, ok = parse_length(val)
	case "overflow-x", "overflow-y":
		axis := 0 if key == "overflow-x" else 1
		switch val {
		case "visible":
			st.overflow[axis] = .Visible
		case "clip":
			st.overflow[axis] = .Clip
		case "hidden":
			st.overflow[axis] = .Hidden
		case:
			ok = false
		}
	case "scrollbar-width":
	// Only overflow: scroll reserves the gutter, and such fixtures skip on that.
	case:
		return key
	}
	return "" if ok else fmt.tprintf("%s=%s", key, val)
}

@(private = "file")
parse_align :: proc(val: string) -> (gui.Align, bool) {
	switch val {
	case "normal", "stretch":
		return .Stretch, true
	case "flex-start":
		return .Flex_Start, true
	case "flex-end":
		return .Flex_End, true
	case "start", "self-start":
		return .Start, true
	case "end", "self-end":
		return .End, true
	case "center":
		return .Center, true
	}
	return {}, false
}

@(private = "file")
parse_dim :: proc(val: string, none_is_auto: bool) -> (gui.Dim, bool) {
	if val == "auto" || (none_is_auto && val == "none") do return gui.AUTO, true
	return parse_length(val)
}

@(private = "file")
parse_length :: proc(val: string) -> (gui.Dim, bool) {
	if strings.has_suffix(val, "px") {
		v, ok := strconv.parse_f32(val[:len(val) - 2])
		return gui.px(v), ok
	}
	if strings.has_suffix(val, "%") {
		v, ok := strconv.parse_f32(val[:len(val) - 1])
		return gui.pct(v), ok
	}
	if v, ok := strconv.parse_f32(val); ok && v == 0 do return gui.px(0), true
	return {}, false
}

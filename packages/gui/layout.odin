package gui

// Flex layout engine: single-line CSS Flexbox Level 1 §9
// (https://www.w3.org/TR/css-flexbox-1/#layout-algorithm, CR Draft 14 October 2025).
//
// The step structure and the browser-compatible intrinsic sizing are ported
// from Taffy's flexbox algorithm (https://github.com/DioxusLabs/taffy,
// src/compute/flexbox.rs at 6d53ad8, MIT). §9.9.1.1 says the spec's own
// intrinsic sizing "is not Web-compatible"; Taffy follows Chrome, and so does
// this engine, which is what the Chrome-generated conformance fixtures check.
//
// Not implemented yet: flex-wrap, baseline alignment, aspect-ratio, overflow
// and scrollbars, content-box sizing, right-to-left, and out-of-flow containing
// blocks above the direct flex parent (absolute children always position
// against their direct parent; no fixed/sticky).

import "core:math"
import "core:mem"

NONE :: ~u32(0)

Layout_Rect :: struct {
	x, y, w, h: f32,
}

Avail_Kind :: enum u8 {
	Definite,
	Min_Content,
	Max_Content,
}

// Avail is the space a box may size into along one axis.
Avail :: struct {
	kind:  Avail_Kind,
	value: f32,
}

MAX_CONTENT :: Avail{kind = .Max_Content}
MIN_CONTENT :: Avail{kind = .Min_Content}

definite :: #force_inline proc "contextless" (v: f32) -> Avail {return {.Definite, v}}

CACHE_SLOTS :: 8

// Measure_Proc reports the content size of a leaf (a node with no children),
// such as text, given the sizes already known and the space available. It
// returns the content-box size; nil measures every leaf as empty.
Measure_Proc :: #type proc(user: rawptr, node: u32, known: [2]Maybe(f32), avail: [2]Avail) -> [2]f32

// Layout_Tree holds the nodes the engine lays out. Arrays are indexed by node;
// children are linked through first_child / next_sibling (NONE ends a list).
// rect is the unrounded result relative to the parent's border box; rounded
// snaps it to whole pixels.
//
// Each node has a result cache, valid while its stamp equals the tree's (one
// stamp per layout pass, so stale entries cost nothing to drop). A clean
// node, one whose subtree and rects are unchanged since the last layout,
// keeps its cache and skips layout when its inputs repeat. cache_ref, when
// set, maps a node to a cache slot that outlives node indices, or NONE for a
// node that is not cached (the caller then owns cache and keeps stamps
// increasing across trees). All memory is taken at init.
Layout_Tree :: struct {
	count:        int,
	style:        []Style,
	first_child:  []u32,
	next_sibling: []u32,
	rect:         []Layout_Rect,
	rounded:      []Layout_Rect,
	cache:        []Layout_Cache,
	cache_ref:    []u32,
	stamp:        u64,
	clean:        []bool,
	items:        []Flex_Item,
	items_top:    int,
	measure:      Measure_Proc,
	measure_user: rawptr,
}

layout_tree_init :: proc(t: ^Layout_Tree, capacity: int, allocator := context.allocator, own_cache := true) -> mem.Allocator_Error {
	err: mem.Allocator_Error
	t.style = make([]Style, capacity, allocator) or_return
	t.first_child = make([]u32, capacity, allocator) or_return
	t.next_sibling = make([]u32, capacity, allocator) or_return
	t.rect, err = make([]Layout_Rect, capacity, allocator)
	if err != nil do return err
	t.rounded = make([]Layout_Rect, capacity, allocator) or_return
	if own_cache do t.cache = make([]Layout_Cache, capacity, allocator) or_return
	t.clean = make([]bool, capacity, allocator) or_return
	t.items = make([]Flex_Item, capacity, allocator) or_return
	t.count = 0
	return nil
}

layout_tree_destroy :: proc(t: ^Layout_Tree, allocator := context.allocator, own_cache := true) {
	delete(t.style, allocator)
	delete(t.first_child, allocator)
	delete(t.next_sibling, allocator)
	delete(t.rect, allocator)
	delete(t.rounded, allocator)
	if own_cache do delete(t.cache, allocator)
	delete(t.clean, allocator)
	delete(t.items, allocator)
	t^ = {}
}

// layout_tree_add appends a node with no children and returns its index, or
// NONE when the tree is full.
layout_tree_add :: proc(t: ^Layout_Tree, style: Style, parent: u32 = NONE) -> u32 {
	if t.count >= len(t.style) do return NONE
	n := u32(t.count)
	t.count += 1
	t.style[n] = style
	t.first_child[n] = NONE
	t.next_sibling[n] = NONE
	t.clean[n] = false
	if parent != NONE {
		if t.first_child[parent] == NONE {
			t.first_child[parent] = n
		} else {
			c := t.first_child[parent]
			for t.next_sibling[c] != NONE do c = t.next_sibling[c]
			t.next_sibling[c] = n
		}
	}
	return n
}

// layout_compute lays out the subtree at root inside the given space and
// fills rect and rounded for every node in it.
layout_compute :: proc(t: ^Layout_Tree, root: u32, avail: [2]Avail) {
	layout_prepare(t)
	layout_run(t, root, avail)
}

// layout_prepare starts a pass: caches go stale except those of clean nodes.
layout_prepare :: proc "contextless" (t: ^Layout_Tree) {
	t.stamp += 1
	for i in 0 ..< t.count {
		if !t.clean[i] do continue
		if c := cache_of(t, u32(i)); c != nil do c.stamp = t.stamp
	}
}

layout_run :: proc(t: ^Layout_Tree, root: u32, avail: [2]Avail) {
	t.items_top = 0
	st := &t.style[root]
	if st.hidden {
		zero_subtree(t, root)
		round_layout(t, root, 0, 0)
		return
	}
	parent := [2]Maybe(f32){avail_opt(avail[0]), avail_opt(avail[1])}
	margin := edges_resolve(st.margin, parent[0])
	root_avail := [2]Avail{avail_sub(avail[0], margin.left + margin.right), avail_sub(avail[1], margin.top + margin.bottom)}
	size := compute_child(
		t,
		root,
		{known_definite = {true, true}, parent = parent, avail = root_avail, run = .Perform_Layout, sizing = .Inherent_Size, axis = .Both},
	)
	x, y := margin.left, margin.top
	if st.position == .Relative {
		x += inset_offset(st.inset.left, st.inset.right, parent[0])
		y += inset_offset(st.inset.top, st.inset.bottom, parent[1])
	}
	t.rect[root] = {x, y, size[0], size[1]}
	round_layout(t, root, 0, 0)
}

// ---------------------------------------------------------------------------
// Inputs, cache, small helpers

@(private)
Run_Mode :: enum u8 {
	Compute_Size,
	Perform_Layout,
}

@(private)
Sizing_Mode :: enum u8 {
	Content_Size,
	Inherent_Size,
}

@(private)
Req_Axis :: enum u8 {
	Horizontal,
	Vertical,
	Both,
}

@(private)
Layout_Input :: struct {
	known:          [2]Maybe(f32),
	known_definite: [2]bool,
	parent:         [2]Maybe(f32),
	avail:          [2]Avail,
	run:            Run_Mode,
	sizing:         Sizing_Mode,
	axis:           Req_Axis,
}

// Cache_Key packs a Layout_Input into four words so a lookup is four integer
// compares: known and parent sizes (nil as NaN bits), available sizes, then
// kinds and flags.
@(private)
Cache_Key :: struct {
	known, parent, avail, meta: u64,
}

@(private)
key_eq :: #force_inline proc "contextless" (a, b: Cache_Key) -> bool {
	return a.known == b.known && a.parent == b.parent && a.avail == b.avail && a.meta == b.meta
}

@(private)
Cache_Entry :: struct {
	key: Cache_Key,
	out: [2]f32,
}

@(private)
NIL_BITS :: 0x7FC0_0001

@(private)
opt_bits :: #force_inline proc "contextless" (v: Maybe(f32)) -> u32 {
	f, ok := v.?
	return transmute(u32)f if ok else NIL_BITS
}

@(private)
cache_key :: proc "contextless" (inp: Layout_Input) -> Cache_Key {
	meta := u32(inp.avail[0].kind) | u32(inp.avail[1].kind) << 2 | u32(inp.run) << 4 | u32(inp.sizing) << 5 | u32(inp.axis) << 6
	meta |= u32(inp.known_definite[0]) << 8 | u32(inp.known_definite[1]) << 9
	a0 := transmute(u32)inp.avail[0].value if inp.avail[0].kind == .Definite else 0
	a1 := transmute(u32)inp.avail[1].value if inp.avail[1].kind == .Definite else 0
	return {
		known = u64(opt_bits(inp.known[0])) | u64(opt_bits(inp.known[1])) << 32,
		parent = u64(opt_bits(inp.parent[0])) | u64(opt_bits(inp.parent[1])) << 32,
		avail = u64(a0) | u64(a1) << 32,
		meta = u64(meta),
	}
}

// FACT_SLOTS item facts per node: a parent's flex pass asks for its
// children's max-content, min-content and final sizes, each in its own context.
FACT_SLOTS :: 3

Layout_Cache :: struct {
	entries:     [CACHE_SLOTS]Cache_Entry,
	perform:     Cache_Entry,
	facts:       [FACT_SLOTS]Item_Facts,
	stamp:       u64,
	used:        u8, // bit i: entries[i] holds a result
	facts_used:  u8, // bit i: facts[i] holds an item
	next:        u8,
	facts_next:  u8,
	has_perform: bool,
	// The last two passes that laid this node's children out, so a parent
	// keeps its children's facts only while it changes frame after frame.
	ran_at, ran_before: u64,
}

// Item_Facts holds what §9.2 step 3 measured for a child in one context of
// its parent's pass. It follows from the child's style, its subtree's sizes
// (fixed while its cache stamp holds) and the key, and spares the two
// measurements of the child that step makes.
@(private)
Item_Facts :: struct {
	key:                          Facts_Key,
	flex_basis, resolved_min_main: f32,
	basis_definite:               bool,
}

// Facts_Key is what generate_items and flex_base_sizes read from the parent:
// its inner size, the space available on each axis, and flags.
@(private)
Facts_Key :: struct {
	inner, cross_avail: u64,
	meta:               u32,
}

@(private)
facts_key :: proc "contextless" (c: ^Flex_Ctx, avail: [2]Avail) -> Facts_Key {
	meta := u32(c.known_definite[0]) | u32(c.known_definite[1]) << 1 | u32(c.row) << 2 | u32(c.align_items) << 3
	meta |= u32(avail[c.main].kind) << 6
	ca := avail[c.cross]
	cv := transmute(u32)ca.value if ca.kind == .Definite else 0
	return {
		inner = u64(opt_bits(c.node_inner[0])) << 32 | u64(opt_bits(c.node_inner[1])),
		cross_avail = u64(ca.kind) << 32 | u64(cv),
		meta = meta,
	}
}

@(private)
cache_of :: #force_inline proc "contextless" (t: ^Layout_Tree, node: u32) -> ^Layout_Cache {
	if t.cache_ref == nil do return &t.cache[node]
	i := t.cache_ref[node]
	return &t.cache[i] if i != NONE else nil
}

@(private)
cache_fresh :: #force_inline proc "contextless" (t: ^Layout_Tree, c: ^Layout_Cache) {
	// Validity lives in the bit masks, so going stale clears only those.
	if c.stamp != t.stamp {
		c.stamp = t.stamp
		c.used, c.facts_used, c.next, c.facts_next = 0, 0, 0, 0
		c.has_perform = false
	}
}

@(private)
Edges :: struct {
	left, right, top, bottom: f32,
}

@(private)
Edge_Flags :: struct {
	left, right, top, bottom: bool,
}

@(private)
Flex_Item :: struct {
	node:                     u32,
	size, min_size, max_size: [2]Maybe(f32),
	size_auto:                [2]bool,
	margin, padding, border:  Edges,
	margin_auto:              Edge_Flags,
	inset_main, inset_cross:  f32,
	align_self:               Align,
	grow, shrink:             f32,
	basis_definite, frozen:   bool,
	flex_basis:               f32,
	inner_flex_basis:         f32,
	violation:                f32,
	resolved_min_main:        f32,
	content_flex_fraction:    f32,
	hyp_inner, hyp_outer:     [2]f32,
	target, outer_target:     [2]f32,
	offset_main:              f32,
	offset_cross:             f32,
}

@(private)
Flex_Ctx :: struct {
	row, reverse:                       bool,
	main, cross:                        int,
	align_items:                        Align,
	align_content:                      Align_Content,
	justify:                            Justify,
	inset:                              Edges, // padding + border
	pb:                                 [2]f32,
	gap:                                [2]f32,
	min_size, max_size:                 [2]Maybe(f32),
	node_outer, node_inner:             [2]Maybe(f32),
	known_definite, has_definite:       [2]bool,
	container_size, inner_container:    [2]f32,
	line_cross, line_offset_cross:      f32,
	keep_facts:                         bool,
}

@(private)
resolve_dim :: proc "contextless" (d: Dim, basis: Maybe(f32)) -> Maybe(f32) {
	switch d.unit {
	case .Unset, .Auto:
		return nil
	case .Px:
		return d.value
	case .Pct:
		if b, ok := basis.?; ok do return b * d.value
	}
	return nil
}

@(private)
resolve_or_zero :: #force_inline proc "contextless" (d: Dim, basis: Maybe(f32)) -> f32 {
	return or0(resolve_dim(d, basis))
}

@(private)
edges_resolve :: proc "contextless" (s: Sides, basis: Maybe(f32)) -> Edges {
	return {
		resolve_or_zero(s.left, basis),
		resolve_or_zero(s.right, basis),
		resolve_or_zero(s.top, basis),
		resolve_or_zero(s.bottom, basis),
	}
}

@(private)
size_dim :: #force_inline proc "contextless" (s: ^Style, axis: int) -> Dim {return s.width if axis == 0 else s.height}
@(private)
min_dim :: #force_inline proc "contextless" (s: ^Style, axis: int) -> Dim {return s.min_width if axis == 0 else s.min_height}
@(private)
max_dim :: #force_inline proc "contextless" (s: ^Style, axis: int) -> Dim {return s.max_width if axis == 0 else s.max_height}

@(private)
or0 :: #force_inline proc "contextless" (a: Maybe(f32)) -> f32 {
	v, ok := a.?
	return v if ok else 0
}

@(private)
opt_or :: #force_inline proc "contextless" (a, b: Maybe(f32)) -> Maybe(f32) {
	if _, ok := a.?; ok do return a
	return b
}

// opt_max / opt_min: nil stays nil; a nil bound leaves the value unchanged.
@(private)
opt_max :: proc "contextless" (a, b: Maybe(f32)) -> Maybe(f32) {
	av, aok := a.?
	if !aok do return nil
	bv, bok := b.?
	return max(av, bv) if bok else av
}

@(private)
opt_min :: proc "contextless" (a, b: Maybe(f32)) -> Maybe(f32) {
	av, aok := a.?
	if !aok do return nil
	bv, bok := b.?
	return min(av, bv) if bok else av
}

// opt_clamp applies max first and min last, so min wins (CSS).
@(private)
opt_clamp :: proc "contextless" (a, lo, hi: Maybe(f32)) -> Maybe(f32) {
	return opt_max(opt_min(a, hi), lo)
}

@(private)
opt_max_f :: proc "contextless" (a: Maybe(f32), b: f32) -> Maybe(f32) {
	av, ok := a.?
	if !ok do return nil
	return max(av, b)
}

@(private)
opt_sub :: proc "contextless" (a: Maybe(f32), b: f32) -> Maybe(f32) {
	av, ok := a.?
	if !ok do return nil
	return av - b
}

@(private)
f_max :: #force_inline proc "contextless" (a: f32, b: Maybe(f32)) -> f32 {
	bv, ok := b.?
	return max(a, bv) if ok else a
}

@(private)
f_min :: #force_inline proc "contextless" (a: f32, b: Maybe(f32)) -> f32 {
	bv, ok := b.?
	return min(a, bv) if ok else a
}

@(private)
f_clamp :: #force_inline proc "contextless" (a: f32, lo, hi: Maybe(f32)) -> f32 {
	return f_max(f_min(a, hi), lo)
}

@(private)
avail_opt :: #force_inline proc "contextless" (a: Avail) -> Maybe(f32) {
	if a.kind == .Definite do return a.value
	return nil
}

// avail_sub shrinks definite space by v, floored at zero.
@(private)
avail_sub :: #force_inline proc "contextless" (a: Avail, v: f32) -> Avail {
	if a.kind == .Definite do return definite(max(a.value - v, 0))
	return a
}

@(private)
avail_clamp :: proc "contextless" (a: Avail, lo, hi: Maybe(f32)) -> Avail {
	if a.kind == .Definite do return definite(f_clamp(a.value, lo, hi))
	return a
}

@(private)
inset_offset :: proc "contextless" (start, end: Dim, basis: Maybe(f32)) -> f32 {
	if v, ok := resolve_dim(start, basis).?; ok do return v
	if v, ok := resolve_dim(end, basis).?; ok do return -v
	return 0
}

@(private)
main_start :: #force_inline proc "contextless" (e: Edges, row: bool) -> f32 {return e.left if row else e.top}
@(private)
cross_start :: #force_inline proc "contextless" (e: Edges, row: bool) -> f32 {return e.top if row else e.left}
@(private)
main_sum :: #force_inline proc "contextless" (e: Edges, row: bool) -> f32 {return e.left + e.right if row else e.top + e.bottom}
@(private)
cross_sum :: #force_inline proc "contextless" (e: Edges, row: bool) -> f32 {return e.top + e.bottom if row else e.left + e.right}

@(private)
edges_add :: #force_inline proc "contextless" (a, b: Edges) -> Edges {
	return {a.left + b.left, a.right + b.right, a.top + b.top, a.bottom + b.bottom}
}

@(private)
gaps :: #force_inline proc "contextless" (gap: f32, n: int) -> f32 {
	return gap * f32(n - 1) if n > 1 else 0
}

// ---------------------------------------------------------------------------
// Dispatch and cache

@(private)
compute_child :: proc(t: ^Layout_Tree, node: u32, inp: Layout_Input) -> [2]f32 {
	if t.style[node].hidden {
		if inp.run == .Perform_Layout do zero_subtree(t, node)
		return {}
	}
	c := cache_of(t, node)
	if c == nil do return flex_compute(t, node, inp) if t.first_child[node] != NONE else leaf_compute(t, node, inp)
	cache_fresh(t, c)
	key := cache_key(inp)
	if inp.run == .Compute_Size {
		for i in 0 ..< u8(CACHE_SLOTS) {
			if c.used & (1 << i) != 0 && key_eq(c.entries[i].key, key) do return c.entries[i].out
		}
	} else if t.clean[node] && c.has_perform && key_eq(c.perform.key, key) {
		// The subtree and its rects are unchanged and were laid out for these inputs.
		return c.perform.out
	}
	out := flex_compute(t, node, inp) if t.first_child[node] != NONE else leaf_compute(t, node, inp)
	cache_fresh(t, c)
	if inp.run == .Compute_Size {
		c.entries[c.next] = {key, out}
		c.used |= 1 << c.next
		c.next = (c.next + 1) % CACHE_SLOTS
	} else {
		c.perform = {key, out}
		c.has_perform = true
	}
	return out
}

@(private)
measure_child :: proc(
	t: ^Layout_Tree,
	node: u32,
	known, parent: [2]Maybe(f32),
	avail: [2]Avail,
	sizing: Sizing_Mode,
	axis: int,
) -> f32 {
	out := compute_child(
		t,
		node,
		{
			known = known,
			known_definite = {true, true},
			parent = parent,
			avail = avail,
			run = .Compute_Size,
			sizing = sizing,
			axis = .Horizontal if axis == 0 else .Vertical,
		},
	)
	return out[axis]
}

@(private)
zero_subtree :: proc(t: ^Layout_Tree, node: u32) {
	t.rect[node] = {}
	for c := t.first_child[node]; c != NONE; c = t.next_sibling[c] do zero_subtree(t, c)
}

// round_layout snaps edges to whole pixels from the cumulative position, so
// adjacent boxes share an edge and no gap or overlap appears.
@(private)
round_layout :: proc(t: ^Layout_Tree, node: u32, parent_x, parent_y: f32) {
	r := t.rect[node]
	cx := parent_x + r.x
	cy := parent_y + r.y
	t.rounded[node] = {
		x = math.round(cx) - math.round(parent_x),
		y = math.round(cy) - math.round(parent_y),
		w = math.round(cx + r.w) - math.round(cx),
		h = math.round(cy + r.h) - math.round(cy),
	}
	for c := t.first_child[node]; c != NONE; c = t.next_sibling[c] do round_layout(t, c, cx, cy)
}

// leaf_compute sizes a node with no children (Taffy compute_leaf_layout).
// Under Content_Size the parent has already applied the node's own sizes and
// limits, so only padding and border floor the result.
@(private)
leaf_compute :: proc(t: ^Layout_Tree, node: u32, inp: Layout_Input) -> [2]f32 {
	st := &t.style[node]
	padding := edges_resolve(st.padding, inp.parent[0])
	border := edges_resolve(st.border, inp.parent[0])
	inset := edges_add(padding, border)
	pb := [2]f32{inset.left + inset.right, inset.top + inset.bottom}
	style_size, min_size, max_size: [2]Maybe(f32)
	if inp.sizing == .Inherent_Size {
		for a in 0 ..< 2 {
			style_size[a] = resolve_dim(size_dim(st, a), inp.parent[a])
			min_size[a] = resolve_dim(min_dim(st, a), inp.parent[a])
			max_size[a] = resolve_dim(max_dim(st, a), inp.parent[a])
		}
	}
	pref := [2]Maybe(f32){opt_or(inp.known[0], style_size[0]), opt_or(inp.known[1], style_size[1])}
	_, wok := pref[0].?
	_, hok := pref[1].?
	measured: [2]f32
	if !(inp.run == .Compute_Size && wok && hok) && t.measure != nil {
		avail: [2]Avail
		for a in 0 ..< 2 {
			avail[a] = inp.avail[a]
			if pv, ok := pref[a].?; ok do avail[a] = definite(pv)
			if avail[a].kind == .Definite do avail[a].value = f_clamp(avail[a].value, min_size[a], max_size[a]) - pb[a]
		}
		known := inp.known if inp.run == .Compute_Size else [2]Maybe(f32){}
		measured = t.measure(t.measure_user, node, known, avail)
	}
	out: [2]f32
	for a in 0 ..< 2 {
		out[a] = max(f_clamp(unwrap_or(pref[a], measured[a] + pb[a]), min_size[a], max_size[a]), pb[a])
	}
	return out
}

// ---------------------------------------------------------------------------
// The flex algorithm

@(private)
flex_compute :: proc(t: ^Layout_Tree, node: u32, inp: Layout_Input) -> [2]f32 {
	st := &t.style[node]
	padding := edges_resolve(st.padding, inp.parent[0])
	border := edges_resolve(st.border, inp.parent[0])
	inset := edges_add(padding, border)
	pb := [2]f32{inset.left + inset.right, inset.top + inset.bottom}
	min_size, max_size, known: [2]Maybe(f32)
	for a in 0 ..< 2 {
		min_size[a] = resolve_dim(min_dim(st, a), inp.parent[a])
		max_size[a] = resolve_dim(max_dim(st, a), inp.parent[a])
		clamped: Maybe(f32)
		if inp.sizing == .Inherent_Size {
			clamped = opt_clamp(resolve_dim(size_dim(st, a), inp.parent[a]), min_size[a], max_size[a])
		}
		min_max: Maybe(f32)
		if mn, ok := min_size[a].?; ok {
			if mx, ok2 := max_size[a].?; ok2 && mx <= mn do min_max = mn
		}
		known[a] = opt_or(inp.known[a], opt_max_f(opt_or(min_max, clamped), pb[a]))
	}

	row := st.direction == .Row || st.direction == .Row_Reverse
	main := 0 if row else 1
	cross := 1 - main

	if inp.run == .Compute_Size {
		_, wok := known[0].?
		_, hok := known[1].?
		if wok && (hok || inp.axis == .Horizontal) {
			out: [2]f32
			out[main] = or0(known[main])
			if cv, ok := known[cross].?; ok do out[cross] = max(f_clamp(cv, min_size[cross], max_size[cross]), pb[cross])
			return out
		}
	}

	c := Flex_Ctx {
		row           = row,
		reverse       = st.direction == .Row_Reverse || st.direction == .Column_Reverse,
		main          = main,
		cross         = cross,
		align_items   = st.align_items,
		align_content = st.align_content,
		justify       = st.justify,
		inset         = inset,
		pb            = pb,
		min_size      = min_size,
		max_size      = max_size,
		node_outer    = known,
	}
	for a in 0 ..< 2 {
		c.node_inner[a] = opt_sub(known[a], pb[a])
		_, kok := inp.known[a].?
		c.known_definite[a] = inp.known_definite[a] || !kok
		_, has := known[a].?
		c.has_definite[a] = c.known_definite[a] && has
	}
	c.gap[0] = resolve_or_zero(st.column_gap, opt_or(c.node_inner[0], 0))
	c.gap[1] = resolve_or_zero(st.row_gap, opt_or(c.node_inner[1], 0))
	c.container_size[main] = or0(known[main])
	c.inner_container[main] = or0(c.node_inner[main])

	avail: [2]Avail
	for a in 0 ..< 2 {
		if kv, ok := known[a].?; ok {
			avail[a] = definite(max(kv - pb[a], 0))
		} else {
			avail[a] = avail_sub(inp.avail[a], pb[a])
		}
	}

	// Keeping facts costs a write per child; it pays off only when the
	// node is laid out again next pass, as it is while it keeps changing.
	if nc := cache_of(t, node); nc != nil {
		if nc.ran_at != t.stamp {
			nc.ran_before = nc.ran_at
			nc.ran_at = t.stamp
		}
		c.keep_facts = nc.ran_before + 1 == t.stamp
	}

	base := t.items_top
	items := generate_items(t, node, &c)
	t.items_top = base + len(items)
	defer t.items_top = base

	flex_base_sizes(t, &c, avail, items)

	if _, ok := c.node_outer[main].?; !ok {
		container_main_size(t, avail, items, &c)
		c.node_inner[main] = c.inner_container[main]
		c.node_outer[main] = c.container_size[main]
		gap_dim := st.column_gap if main == 0 else st.row_gap
		c.gap[main] = resolve_or_zero(gap_dim, c.inner_container[main])
	}
	if inp.run == .Compute_Size && main_is_requested(inp.axis, row) {
		out: [2]f32
		out[main] = c.container_size[main]
		return out
	}

	resolve_flexible_lengths(&c, items)
	hypothetical_cross_sizes(t, &c, items, known, avail)
	line_cross_size(&c, items, known)
	align_content_stretch(&c, known)
	used_cross_sizes(t, &c, items)
	distribute_main_free_space(&c, items)
	cross_auto_margins_and_align(&c, items)
	total_cross := container_cross_size(&c, known, items)
	if inp.run == .Compute_Size do return c.container_size

	align_line(&c, total_cross)
	final_layout_pass(t, &c, items)
	layout_absolute_children(t, node, &c, border, st.overflow)
	for ch := t.first_child[node]; ch != NONE; ch = t.next_sibling[ch] {
		if t.style[ch].hidden do zero_subtree(t, ch)
	}
	return c.container_size
}

@(private)
main_is_requested :: #force_inline proc "contextless" (axis: Req_Axis, row: bool) -> bool {
	return (axis == .Horizontal && row) || (axis == .Vertical && !row)
}

@(private)
generate_items :: proc(t: ^Layout_Tree, node: u32, c: ^Flex_Ctx) -> []Flex_Item {
	pr := c.node_inner
	if !c.known_definite[c.main] do pr[c.main] = nil
	if !c.known_definite[c.cross] do pr[c.cross] = nil
	n := 0
	for ch := t.first_child[node]; ch != NONE; ch = t.next_sibling[ch] {
		cs := &t.style[ch]
		if cs.hidden || cs.position == .Absolute do continue
		assert(t.items_top + n < len(t.items), "gui: flex item stack overflow")
		it := &t.items[t.items_top + n]
		n += 1
		it^ = {
			node    = ch,
			padding = edges_resolve(cs.padding, c.node_inner[0]),
			border  = edges_resolve(cs.border, c.node_inner[0]),
			margin  = edges_resolve(cs.margin, c.node_inner[0]),
			grow    = cs.grow,
			shrink  = style_shrink(cs),
		}
		for a in 0 ..< 2 {
			it.size[a] = resolve_dim(size_dim(cs, a), pr[a])
			it.min_size[a] = resolve_dim(min_dim(cs, a), pr[a])
			it.max_size[a] = resolve_dim(max_dim(cs, a), pr[a])
			it.size_auto[a] = size_dim(cs, a).unit <= .Auto
		}
		it.margin_auto = {
			cs.margin.left.unit == .Auto,
			cs.margin.right.unit == .Auto,
			cs.margin.top.unit == .Auto,
			cs.margin.bottom.unit == .Auto,
		}
		if cs.position == .Relative {
			x := inset_offset(cs.inset.left, cs.inset.right, c.node_inner[0])
			y := inset_offset(cs.inset.top, cs.inset.bottom, c.node_inner[1])
			if c.row {
				it.inset_main, it.inset_cross = x, y
			} else {
				it.inset_main, it.inset_cross = y, x
			}
		}
		it.align_self = c.align_items if cs.align_self == .Auto else Align(u8(cs.align_self) - 1)
	}
	return t.items[t.items_top:][:n]
}

@(private)
cross_margin_auto :: #force_inline proc "contextless" (it: ^Flex_Item, row: bool) -> bool {
	if row do return it.margin_auto.top || it.margin_auto.bottom
	return it.margin_auto.left || it.margin_auto.right
}

@(private)
is_stretched :: #force_inline proc "contextless" (it: ^Flex_Item, c: ^Flex_Ctx) -> bool {
	return !cross_margin_auto(it, c.row) && it.align_self == .Stretch && it.size_auto[c.cross]
}

@(private)
item_known_definite :: proc "contextless" (c: ^Flex_Ctx, it: ^Flex_Item) -> [2]bool {
	h: bool
	if c.row {
		_, has := it.size[c.cross].?
		h = is_stretched(it, c) || has
	} else {
		h = c.has_definite[c.main] || it.basis_definite
	}
	return {true, h}
}

// §9.2 step 3: flex base size and hypothetical main size.
@(private)
flex_base_sizes :: proc(t: ^Layout_Tree, c: ^Flex_Ctx, avail: [2]Avail, items: []Flex_Item) {
	main, cross := c.main, c.cross
	key := facts_key(c, avail)
	for &it in items {
		cs := &t.style[it.node]
		pb_main := main_sum(it.padding, c.row) + main_sum(it.border, c.row)
		if f := facts_find(t, it.node, key); f != nil {
			it.flex_basis = f.flex_basis
			it.basis_definite = f.basis_definite
			it.inner_flex_basis = f.flex_basis - pb_main
			it.resolved_min_main = f.resolved_min_main
			hyp_main(&it, c, pb_main)
			continue
		}
		cross_parent := c.node_inner[cross]
		child_parent: [2]Maybe(f32)
		child_parent[cross] = cross_parent
		min_cross, max_cross := it.min_size[cross], it.max_size[cross]

		cross_avail: Avail
		switch avail[cross].kind {
		case .Definite:
			base := or0(opt_or(cross_parent, avail[cross].value))
			cross_avail = definite(f_clamp(max(base - cross_sum(it.margin, c.row), 0), min_cross, max_cross))
		case .Min_Content:
			if mv, ok := min_cross.?; ok {cross_avail = definite(mv)} else {cross_avail = MIN_CONTENT}
		case .Max_Content:
			if mv, ok := max_cross.?; ok {cross_avail = definite(mv)} else {cross_avail = MAX_CONTENT}
		}

		ckd := it.size
		ckd[main] = nil
		ckd[cross] = opt_clamp(ckd[cross], min_cross, max_cross)
		if _, ok := ckd[cross].?; !ok && it.align_self == .Stretch && !cross_margin_auto(&it, c.row) {
			ckd[cross] = avail_opt(cross_avail)
		}

		pct_main := c.node_inner[main] if c.known_definite[main] else nil
		basis_style := cs.basis
		basis := resolve_dim(basis_style, pct_main)
		if basis_style.unit <= .Auto do basis = it.size[main]
		if bv, ok := basis.?; ok {
			it.flex_basis = bv
			it.basis_definite = true
		} else {
			child_avail: [2]Avail
			child_avail[main] = MIN_CONTENT if avail[main].kind == .Min_Content else MAX_CONTENT
			child_avail[cross] = cross_avail
			it.flex_basis = measure_child(t, it.node, ckd, child_parent, child_avail, .Content_Size, main)
		}

		it.flex_basis = max(it.flex_basis, pb_main)
		it.inner_flex_basis = it.flex_basis - pb_main

		// A scroll container's automatic minimum size is 0 (Taffy flexbox.rs:1221).
		if mv, ok := it.min_size[main].?; ok {
			it.resolved_min_main = mv
		} else if cs.overflow[main] == .Hidden {
			it.resolved_min_main = 0
		} else {
			child_avail: [2]Avail
			child_avail[main] = MIN_CONTENT
			child_avail[cross] = cross_avail
			min_content := measure_child(t, it.node, ckd, child_parent, child_avail, .Content_Size, main)
			it.resolved_min_main = max(f_min(f_min(min_content, it.size[main]), it.max_size[main]), pb_main)
		}

		hyp_main(&it, c, pb_main)
		if c.keep_facts do facts_store(t, it.node, key, &it)
	}
}

// hyp_main sets an item's hypothetical main size from its base sizes.
@(private)
hyp_main :: #force_inline proc "contextless" (it: ^Flex_Item, c: ^Flex_Ctx, pb_main: f32) {
	main := c.main
	hyp_min := max(f_max(it.resolved_min_main, it.min_size[main]), pb_main)
	it.hyp_inner[main] = f_clamp(it.flex_basis, hyp_min, it.max_size[main])
	it.hyp_outer[main] = it.hyp_inner[main] + main_sum(it.margin, c.row)
}

@(private)
facts_find :: #force_inline proc "contextless" (t: ^Layout_Tree, node: u32, key: Facts_Key) -> ^Item_Facts {
	c := cache_of(t, node)
	if c == nil || c.stamp != t.stamp do return nil
	for i in 0 ..< u8(FACT_SLOTS) {
		if c.facts_used & (1 << i) != 0 && c.facts[i].key == key do return &c.facts[i]
	}
	return nil
}

// facts_store keeps a clean node's item facts: only a clean node is asked the
// same again next frame, and storing a new one costs more than it saves.
@(private)
facts_store :: proc "contextless" (t: ^Layout_Tree, node: u32, key: Facts_Key, it: ^Flex_Item) {
	if !t.clean[node] do return
	c := cache_of(t, node)
	if c == nil do return
	cache_fresh(t, c)
	c.facts[c.facts_next] = {key, it.flex_basis, it.resolved_min_main, it.basis_definite}
	c.facts_used |= 1 << c.facts_next
	c.facts_next = (c.facts_next + 1) % FACT_SLOTS
}

// §9.2 step 4: the main size of a container whose main size is not known.
@(private)
container_main_size :: proc(t: ^Layout_Tree, avail: [2]Avail, items: []Flex_Item, c: ^Flex_Ctx) {
	main, cross := c.main, c.cross
	inset_main := c.pb[main]
	outer: f32
	switch avail[main].kind {
	case .Definite:
		sum: f32
		for &it in items {
			pb_main := main_sum(it.padding, c.row) + main_sum(it.border, c.row)
			sum += max(f_max(it.flex_basis, it.min_size[main]) + main_sum(it.margin, c.row), pb_main)
		}
		outer = sum + gaps(c.gap[main], len(items)) + inset_main
	case .Min_Content, .Max_Content:
		for &it in items {
			style_min := it.min_size[main]
			style_pref := it.size[main]
			style_max := it.max_size[main]
			margin_sum := main_sum(it.margin, c.row)

			clamping_basis: Maybe(f32) = it.flex_basis
			if c.row do clamping_basis = opt_max(clamping_basis, style_pref)
			basis_min := clamping_basis if it.shrink == 0 else nil
			basis_max := clamping_basis if it.grow == 0 else nil
			min_main := max(unwrap_or(opt_or(opt_max(style_min, basis_min), basis_min), it.resolved_min_main), it.resolved_min_main)
			max_main := unwrap_or(opt_or(opt_min(style_max, basis_max), basis_max), math.INF_F32)

			contribution: f32
			pref, has_pref := style_pref.?
			switch {
			case has_pref && (max_main <= min_main || max_main <= pref):
				contribution = max(min(pref, max_main), min_main) + margin_sum
			case max_main <= min_main:
				contribution = min_main + margin_sum
			case is_scroll_container(&t.style[it.node]):
				// Taffy flexbox.rs:1606; no enabled fixture covers it yet.
				contribution = it.flex_basis + margin_sum
			case has_pref:
				pb_main := main_sum(it.padding, c.row) + main_sum(it.border, c.row)
				inner := max(pref, pb_main)
				if !c.row do inner = max(inner, it.flex_basis)
				contribution = f_clamp(inner + margin_sum, style_min, style_max)
			case:
				cross_avail := avail[cross]
				if cross_avail.kind == .Definite {
					base := or0(opt_or(c.node_inner[cross], cross_avail.value))
					cross_avail = definite(max(base - cross_sum(it.margin, c.row), 0))
				}
				cross_avail = avail_clamp(cross_avail, it.min_size[cross], it.max_size[cross])
				child_avail := avail
				child_avail[cross] = cross_avail
				ckd := it.size
				ckd[main] = nil
				ckd[cross] = opt_clamp(ckd[cross], it.min_size[cross], it.max_size[cross])
				if _, ok := ckd[cross].?; !ok && it.align_self == .Stretch do ckd[cross] = avail_opt(cross_avail)
				inner := measure_child(t, it.node, ckd, c.node_inner, child_avail, .Content_Size, main)
				if !c.row do inner = max(inner, it.flex_basis)
				contribution = f_clamp(inner + margin_sum, style_min, style_max)
			}

			diff := contribution - margin_sum - it.flex_basis
			switch {
			case diff > 0:
				it.content_flex_fraction = diff / max(1, it.grow)
			case diff < 0:
				it.content_flex_fraction = diff / (max(1, it.shrink) * it.inner_flex_basis)
			case:
				it.content_flex_fraction = 0
			}
		}
		sum: f32
		for &it in items {
			ff := it.content_flex_fraction
			contrib: f32
			if ff > 0 {
				contrib = 0 if it.grow == 0 else max(1, it.grow) * ff
			} else if ff < 0 {
				scaled := max(1, it.shrink) * it.inner_flex_basis
				contrib = 0 if scaled == 0 else scaled * ff
			}
			sum += f_clamp(it.flex_basis + contrib, it.resolved_min_main, it.max_size[main]) + main_sum(it.margin, c.row)
		}
		outer = sum + gaps(c.gap[main], len(items)) + inset_main
	}
	if v, ok := c.node_outer[main].?; ok do outer = v
	outer = max(f_clamp(outer, c.min_size[main], c.max_size[main]), inset_main)
	c.container_size[main] = outer
	c.inner_container[main] = max(outer - inset_main, 0)
	c.node_inner[main] = c.inner_container[main]
}

@(private)
unwrap_or :: #force_inline proc "contextless" (a: Maybe(f32), b: f32) -> f32 {
	v, ok := a.?
	return v if ok else b
}

// §9.7 Resolving Flexible Lengths.
@(private)
resolve_flexible_lengths :: proc(c: ^Flex_Ctx, items: []Flex_Item) {
	main := c.main
	gap_total := gaps(c.gap[main], len(items))
	hyp_sum: f32
	for &it in items do hyp_sum += it.hyp_outer[main]
	used_flex_factor := gap_total + hyp_sum
	inner_main := or0(c.node_inner[main])
	growing := used_flex_factor < inner_main
	shrinking := used_flex_factor > inner_main
	exact := !growing && !shrinking

	for &it in items {
		it.target[main] = it.hyp_inner[main]
		if exact ||
		   (it.grow == 0 && it.shrink == 0) ||
		   (growing && it.flex_basis > it.hyp_inner[main]) ||
		   (shrinking && it.flex_basis < it.hyp_inner[main]) {
			it.frozen = true
			it.outer_target[main] = it.target[main] + main_sum(it.margin, c.row)
		}
	}
	if exact do return

	used: f32 = gap_total
	for &it in items {
		used += it.outer_target[main] if it.frozen else it.flex_basis + main_sum(it.margin, c.row)
	}
	initial_free := inner_main - used

	for {
		all_frozen := true
		items_space: f32
		sum_grow, sum_shrink: f32
		for &it in items {
			if it.frozen {
				items_space += it.outer_target[main]
			} else {
				all_frozen = false
				items_space += it.flex_basis + main_sum(it.margin, c.row)
				sum_grow += it.grow
				sum_shrink += it.shrink
			}
		}
		if all_frozen do break

		used_space := gap_total + items_space
		free: f32
		if growing && sum_grow < 1 {
			free = min(initial_free * sum_grow - gap_total, inner_main - used_space)
		} else if shrinking && sum_shrink < 1 {
			free = max(initial_free * sum_shrink - gap_total, inner_main - used_space)
		} else {
			free = inner_main - used_space
		}

		if free != 0 && !math.is_nan(free) && !math.is_inf(free) {
			if growing && sum_grow > 0 {
				for &it in items {
					if !it.frozen do it.target[main] = it.flex_basis + free * (it.grow / sum_grow)
				}
			} else if shrinking && sum_shrink > 0 {
				sum_scaled: f32
				for &it in items {
					if !it.frozen do sum_scaled += it.inner_flex_basis * it.shrink
				}
				if sum_scaled > 0 {
					for &it in items {
						if !it.frozen do it.target[main] = it.flex_basis + free * (it.inner_flex_basis * it.shrink / sum_scaled)
					}
				}
			}
		}

		total_violation: f32
		for &it in items {
			if it.frozen do continue
			clamped := max(f_clamp(it.target[main], it.resolved_min_main, it.max_size[main]), 0)
			it.violation = clamped - it.target[main]
			it.target[main] = clamped
			it.outer_target[main] = clamped + main_sum(it.margin, c.row)
			total_violation += it.violation
		}
		for &it in items {
			if it.frozen do continue
			switch {
			case total_violation > 0:
				it.frozen = it.violation > 0
			case total_violation < 0:
				it.frozen = it.violation < 0
			case:
				it.frozen = true
			}
		}
	}
}

// §9.4 step 7: hypothetical cross size of each item.
@(private)
hypothetical_cross_sizes :: proc(t: ^Layout_Tree, c: ^Flex_Ctx, items: []Flex_Item, known: [2]Maybe(f32), avail: [2]Avail) {
	main, cross := c.main, c.cross
	_, line_known := known[cross].?
	for &it in items {
		pb_cross := cross_sum(it.padding, c.row) + cross_sum(it.border, c.row)
		if line_known && is_stretched(&it, c) do continue
		avail_main := definite(max(c.container_size[main] - main_sum(it.margin, c.row), 0))
		child_cross := opt_max_f(opt_clamp(it.size[cross], it.min_size[cross], it.max_size[cross]), pb_cross)
		avail_cross := avail[cross]
		if avail_cross.kind == .Definite do avail_cross = definite(max(avail_cross.value - cross_sum(it.margin, c.row), 0))
		avail_cross = avail_clamp(avail_cross, it.min_size[cross], it.max_size[cross])
		if avail_cross.kind == .Definite do avail_cross.value = max(avail_cross.value, pb_cross)

		inner_cross: f32
		if v, ok := child_cross.?; ok {
			inner_cross = v
		} else {
			kn: [2]Maybe(f32)
			kn[main] = it.target[main]
			av: [2]Avail
			av[main] = avail_main
			av[cross] = avail_cross
			out := compute_child(
				t,
				it.node,
				{
					known = kn,
					known_definite = item_known_definite(c, &it),
					parent = c.node_inner,
					avail = av,
					run = .Compute_Size,
					sizing = .Content_Size,
					axis = .Horizontal if cross == 0 else .Vertical,
				},
			)
			inner_cross = max(f_clamp(out[cross], it.min_size[cross], it.max_size[cross]), pb_cross)
		}
		it.hyp_inner[cross] = inner_cross
		it.hyp_outer[cross] = inner_cross + cross_sum(it.margin, c.row)
	}
}

// §9.4 step 8: cross size of the (single) flex line.
@(private)
line_cross_size :: proc(c: ^Flex_Ctx, items: []Flex_Item, known: [2]Maybe(f32)) {
	cross := c.cross
	pb_cross := c.pb[cross]
	if kv, ok := known[cross].?; ok {
		c.line_cross = max(f_clamp(kv, c.min_size[cross], c.max_size[cross]) - pb_cross, 0)
		return
	}
	size: f32
	for &it in items do size = max(size, it.hyp_outer[cross])
	c.line_cross = f_clamp(size, opt_sub(c.min_size[cross], pb_cross), opt_sub(c.max_size[cross], pb_cross))
}

// §9.4 step 9.
@(private)
align_content_stretch :: proc(c: ^Flex_Ctx, known: [2]Maybe(f32)) {
	if c.align_content != .Stretch do return
	cross := c.cross
	min_inner := max(or0(opt_sub(opt_clamp(opt_or(known[cross], c.min_size[cross]), c.min_size[cross], c.max_size[cross]), c.pb[cross])), 0)
	if c.line_cross < min_inner do c.line_cross = min_inner
}

// §9.4 step 11: used cross size of each item.
@(private)
used_cross_sizes :: proc(t: ^Layout_Tree, c: ^Flex_Ctx, items: []Flex_Item) {
	cross := c.cross
	for &it in items {
		if is_stretched(&it, c) {
			max_cross := resolve_dim(max_dim(&t.style[it.node], cross), c.node_inner[cross])
			it.target[cross] = f_clamp(max(c.line_cross - cross_sum(it.margin, c.row), 0), it.min_size[cross], max_cross)
		} else {
			it.target[cross] = it.hyp_inner[cross]
		}
		it.outer_target[cross] = it.target[cross] + cross_sum(it.margin, c.row)
	}
}

// §9.5: auto margins and justify-content.
@(private)
distribute_main_free_space :: proc(c: ^Flex_Ctx, items: []Flex_Item) {
	main := c.main
	used := gaps(c.gap[main], len(items))
	for &it in items do used += it.outer_target[main]
	free := c.inner_container[main] - used

	auto_count := 0
	for &it in items {
		if c.row {
			auto_count += int(it.margin_auto.left) + int(it.margin_auto.right)
		} else {
			auto_count += int(it.margin_auto.top) + int(it.margin_auto.bottom)
		}
	}
	if free > 0 && auto_count > 0 {
		m := free / f32(auto_count)
		for &it in items {
			if c.row {
				if it.margin_auto.left do it.margin.left = m
				if it.margin_auto.right do it.margin.right = m
			} else {
				if it.margin_auto.top do it.margin.top = m
				if it.margin_auto.bottom do it.margin.bottom = m
			}
		}
		free = 0
	}

	n := len(items)
	mode := alignment_fallback(free, n, Align_Content(justify_to_content(c.justify)))
	for i in 0 ..< n {
		idx := n - 1 - i if c.reverse else i
		items[idx].offset_main = alignment_offset(free, n, c.gap[main], mode, c.reverse, i == 0)
	}
}

@(private)
justify_to_content :: #force_inline proc "contextless" (j: Justify) -> Align_Content {
	return Align_Content(u8(j) + 1)
}

// Box Alignment fallback: distributed alignment with one item or no free
// space falls back as Taffy's apply_alignment_fallback does.
@(private)
alignment_fallback :: proc "contextless" (free: f32, n: int, mode: Align_Content) -> Align_Content {
	if n <= 1 || free <= 0 {
		#partial switch mode {
		case .Stretch:
			return .Flex_Start
		case .Space_Between:
			if free <= 0 do return .Start
			return .Flex_Start
		case .Space_Around, .Space_Evenly:
			if free <= 0 do return .Start
			return .Center
		}
	}
	return mode
}

@(private)
alignment_offset :: proc "contextless" (free: f32, n: int, gap: f32, mode: Align_Content, reversed, first: bool) -> f32 {
	if first {
		switch mode {
		case .Start, .Stretch, .Space_Between:
			return 0
		case .Flex_Start:
			return free if reversed else 0
		case .End:
			return free
		case .Flex_End:
			return 0 if reversed else free
		case .Center:
			return free / 2
		case .Space_Around:
			return free / f32(n) / 2 if free >= 0 else free / 2
		case .Space_Evenly:
			return free / f32(n + 1) if free >= 0 else free / 2
		}
		return 0
	}
	f := max(free, 0)
	#partial switch mode {
	case .Space_Between:
		return gap + f / f32(n - 1)
	case .Space_Around:
		return gap + f / f32(n)
	case .Space_Evenly:
		return gap + f / f32(n + 1)
	}
	return gap
}

// §9.6 steps 1-2: cross-axis auto margins and align-self.
@(private)
cross_auto_margins_and_align :: proc(c: ^Flex_Ctx, items: []Flex_Item) {
	cross := c.cross
	for &it in items {
		free := c.line_cross - it.outer_target[cross]
		start_auto := it.margin_auto.top if c.row else it.margin_auto.left
		end_auto := it.margin_auto.bottom if c.row else it.margin_auto.right
		switch {
		case start_auto && end_auto:
			if c.row {it.margin.top = free / 2; it.margin.bottom = free / 2} else {it.margin.left = free / 2; it.margin.right = free / 2}
		case start_auto:
			if c.row {it.margin.top = free} else {it.margin.left = free}
		case end_auto:
			if c.row {it.margin.bottom = free} else {it.margin.right = free}
		case:
			switch it.align_self {
			case .Stretch, .Start, .Flex_Start:
				it.offset_cross = 0
			case .End, .Flex_End:
				it.offset_cross = free
			case .Center:
				it.offset_cross = free / 2
			}
		}
	}
}

// §9.6 step 3: the container's cross size. Returns the lines' total cross size.
@(private)
container_cross_size :: proc(c: ^Flex_Ctx, known: [2]Maybe(f32), items: []Flex_Item) -> f32 {
	cross := c.cross
	total := c.line_cross if items != nil else 0
	pb_cross := c.pb[cross]
	outer := max(f_clamp(unwrap_or(known[cross], total + pb_cross), c.min_size[cross], c.max_size[cross]), pb_cross)
	c.container_size[cross] = outer
	c.inner_container[cross] = max(outer - pb_cross, 0)
	return total
}

// §9.6 step 4: align-content for the single line.
@(private)
align_line :: proc(c: ^Flex_Ctx, total_cross: f32) {
	free := c.inner_container[c.cross] - total_cross
	mode := alignment_fallback(free, 1, c.align_content)
	c.line_offset_cross = alignment_offset(free, 1, c.gap[c.cross], mode, false, true)
}

@(private)
final_layout_pass :: proc(t: ^Layout_Tree, c: ^Flex_Ctx, items: []Flex_Item) {
	main, cross := c.main, c.cross
	total_main := main_start(c.inset, c.row)
	total_cross := cross_start(c.inset, c.row)
	n := len(items)
	for i in 0 ..< n {
		it := &items[n - 1 - i if c.reverse else i]
		kn := [2]Maybe(f32){it.target[0], it.target[1]}
		av := [2]Avail {
			definite(max(c.container_size[0] - (it.margin.left + it.margin.right), 0)),
			definite(max(c.container_size[1] - (it.margin.top + it.margin.bottom), 0)),
		}
		size := compute_child(
			t,
			it.node,
			{
				known = kn,
				known_definite = item_known_definite(c, it),
				parent = c.node_inner,
				avail = av,
				run = .Perform_Layout,
				sizing = .Content_Size,
				axis = .Both,
			},
		)
		offset_main := total_main + it.offset_main + main_start(it.margin, c.row) + it.inset_main
		offset_cross := total_cross + it.offset_cross + c.line_offset_cross + cross_start(it.margin, c.row) + it.inset_cross
		pos: [2]f32
		pos[main] = offset_main
		pos[cross] = offset_cross
		t.rect[it.node] = {pos[0], pos[1], size[0], size[1]}
		total_main += it.offset_main + main_sum(it.margin, c.row) + size[main]
	}
}

// ---------------------------------------------------------------------------
// Out-of-flow (position: absolute) children
//
// CSS Flexbox Level 1 §4.1 (https://www.w3.org/TR/css-flexbox-1/#abspos-items)
// and CSS Positioned Layout Level 3 §5 (https://www.w3.org/TR/css-position-3/#abspos-layout),
// ported from Taffy (src/compute/flexbox.rs and src/compute/oof.rs at 6d53ad8, MIT).
// Containing block is always the direct flex parent's padding box.

@(private)
Static_Edge :: enum u8 {
	Start,
	Center,
	End,
}

@(private)
Oof_Align :: enum u8 {
	Normal,
	Stretch,
	Start,
	Center,
	End,
}

@(private)
Oof_Axis :: struct {
	cb_size:        f32,
	inset:          [2]Maybe(f32),
	margin:         [2]Maybe(f32),
	static_area:    [2]f32, // {start, end} relative to containing block's padding box
	static_edge:    Static_Edge,
	alignment:      Oof_Align,
	is_inline:      bool,
	is_scroll_axis: bool,
}

@(private)
resolve_margin_opt :: proc "contextless" (d: Dim, basis: f32) -> Maybe(f32) {
	switch d.unit {
	case .Unset:
		return 0
	case .Auto:
		return nil
	case .Px:
		return d.value
	case .Pct:
		return basis * d.value
	}
	return 0
}

@(private)
align_in_line :: #force_inline proc "contextless" (line: [2]f32, size: f32, edge: Static_Edge) -> f32 {
	switch edge {
	case .Start:
		return line[0]
	case .End:
		return line[1] - size
	case .Center:
		return (line[0] + line[1] - size) / 2
	}
	return line[0]
}

// CSS Flexbox §4.1: static-position main-axis edge from justify-content (LTR).
@(private)
abs_static_main_edge :: proc "contextless" (j: Justify, reverse: bool) -> Static_Edge {
	switch j {
	case .Start:
		return .Start
	case .End:
		return .End
	case .Flex_Start, .Space_Between:
		return .End if reverse else .Start
	case .Flex_End:
		return .Start if reverse else .End
	case .Center, .Space_Around, .Space_Evenly:
		return .Center
	}
	return .Start
}

// CSS Flexbox §4.1: static-position cross-axis edge from align-self / align-items (LTR, nowrap).
// Stretch does not apply to absolutely positioned items and falls back to flex-start (Example 3).
@(private)
abs_static_cross_edge :: proc "contextless" (a: Align) -> Static_Edge {
	switch a {
	case .Stretch, .Flex_Start, .Start:
		return .Start
	case .Flex_End, .End:
		return .End
	case .Center:
		return .Center
	}
	return .Start
}

// Self-alignment for an absolutely positioned box: `auto` behaves as `normal`
// and does not inherit the containing block's `align-items` (css-align-3).
@(private)
oof_align_from_self :: proc "contextless" (a: Align_Self) -> Oof_Align {
	switch a {
	case .Auto:
		return .Normal
	case .Stretch:
		return .Stretch
	case .Flex_Start, .Start:
		return .Start
	case .Flex_End, .End:
		return .End
	case .Center:
		return .Center
	}
	return .Normal
}

// Inset-modified containing block (css-position-3 §5.2 #resolving-insets).
@(private)
oof_imcb :: proc "contextless" (ax: Oof_Axis) -> [2]f32 {
	s, s_ok := ax.inset[0].?
	e, e_ok := ax.inset[1].?
	imcb: [2]f32
	weaker := Static_Edge.End
	switch {
	case s_ok && e_ok:
		imcb = {s, ax.cb_size - e}
	case s_ok:
		imcb = {s, ax.cb_size}
	case e_ok:
		imcb = {0, ax.cb_size - e}
		weaker = .Start
	case:
		switch ax.static_edge {
		case .Start:
			imcb = {ax.static_area[0], ax.cb_size}
		case .End:
			imcb = {0, ax.static_area[1]}
		case .Center:
			center := (ax.static_area[0] + ax.static_area[1]) / 2
			start_dist := center
			end_dist := ax.cb_size - center
			if abs(start_dist) <= abs(end_dist) {
				imcb = {0, 2 * start_dist}
			} else {
				imcb = {ax.cb_size - 2 * end_dist, ax.cb_size}
			}
		}
	}
	if imcb[1] < imcb[0] {
		if weaker == .Start {
			imcb[0] = imcb[1]
		} else {
			imcb[1] = imcb[0]
		}
	}
	return imcb
}

// Stretch-fit size: IMCB size minus non-auto margins (css-position-3 #abspos-auto-size).
@(private)
oof_stretch_fit_size :: proc "contextless" (ax: Oof_Axis) -> f32 {
	imcb := oof_imcb(ax)
	return max(imcb[1] - imcb[0] - (or0(ax.margin[0]) + or0(ax.margin[1])), 0)
}

@(private)
oof_is_stretch_sized :: #force_inline proc "contextless" (ax: Oof_Axis) -> bool {
	_, s_ok := ax.inset[0].?
	_, e_ok := ax.inset[1].?
	return s_ok && e_ok && (ax.alignment == .Normal || ax.alignment == .Stretch)
}

// Resolve auto margins given the box's final size (css-position-3 #abspos-margins).
@(private)
oof_resolve_margins :: proc "contextless" (ax: Oof_Axis, size: f32) -> [2]f32 {
	_, s_in := ax.inset[0].?
	_, e_in := ax.inset[1].?
	ms, ms_ok := ax.margin[0].?
	me, me_ok := ax.margin[1].?
	if ms_ok && me_ok do return {ms, me}
	if !(s_in && e_in) do return {ms if ms_ok else 0, me if me_ok else 0}
	imcb := oof_imcb(ax)
	free := imcb[1] - imcb[0] - size
	if ms_ok do return {ms, free - ms}
	if me_ok do return {free - me, me}
	if free < 0 && ax.is_inline do return {0, free}
	return {free / 2, free / 2}
}

// Align the margin box within the IMCB (css-position-3 #abspos-alignment).
@(private)
oof_position :: proc "contextless" (ax: Oof_Axis, size: f32, margin: [2]f32) -> f32 {
	imcb := oof_imcb(ax)
	_, s_in := ax.inset[0].?
	_, e_in := ax.inset[1].?
	switch {
	case !s_in && !e_in:
		margin_box := size + margin[0] + margin[1]
		return align_in_line(ax.static_area, margin_box, ax.static_edge) + margin[0]
	case s_in && !e_in:
		return imcb[0] + margin[0]
	case !s_in && e_in:
		return imcb[1] - size - margin[1]
	}
	_, ms_ok := ax.margin[0].?
	_, me_ok := ax.margin[1].?
	if !ms_ok || !me_ok do return imcb[0] + margin[0]

	margin_box := size + margin[0] + margin[1]
	imcb_size := imcb[1] - imcb[0]
	edge := Static_Edge.Start
	if ax.alignment == .Center do edge = .Center
	else if ax.alignment == .End do edge = .End

	// Default overflow alignment for absolutely positioned boxes (css-align-3 #auto-safety-position).
	if margin_box <= imcb_size || ax.alignment == .Normal {
		return align_in_line(imcb, margin_box, edge) + margin[0]
	}
	limit := [2]f32{min(imcb[0], 0), max(imcb[1], ax.cb_size)}
	if ax.is_scroll_axis do limit[1] = math.INF_F32
	if margin_box <= limit[1] - limit[0] {
		start := align_in_line(imcb, margin_box, edge)
		return max(min(start, limit[1] - margin_box), limit[0]) + margin[0]
	}
	return align_in_line(limit, margin_box, .Start) + margin[0]
}

// CSS Flexbox §4.1: lay out absolutely positioned direct children against the
// container's padding box (border box minus border).
@(private)
layout_absolute_children :: proc(t: ^Layout_Tree, node: u32, c: ^Flex_Ctx, parent_border: Edges, parent_overflow: [2]Overflow) {
	area_size := [2]f32 {
		c.container_size[0] - (parent_border.left + parent_border.right),
		c.container_size[1] - (parent_border.top + parent_border.bottom),
	}
	area_offset := [2]f32{parent_border.left, parent_border.top}
	// Static-position area is the container's content box, relative to its padding box.
	static_x := [2]f32{c.inset.left - area_offset[0], c.container_size[0] - c.inset.right - area_offset[0]}
	static_y := [2]f32{c.inset.top - area_offset[1], c.container_size[1] - c.inset.bottom - area_offset[1]}
	main_edge := abs_static_main_edge(c.justify, c.reverse)

	for ch := t.first_child[node]; ch != NONE; ch = t.next_sibling[ch] {
		cs := &t.style[ch]
		if cs.hidden || cs.position != .Absolute do continue

		padding := edges_resolve(cs.padding, area_size[0])
		border := edges_resolve(cs.border, area_size[0])
		pb := [2]f32 {
			padding.left + padding.right + border.left + border.right,
			padding.top + padding.bottom + border.top + border.bottom,
		}

		min_size, max_size, known: [2]Maybe(f32)
		for a in 0 ..< 2 {
			style_size := resolve_dim(size_dim(cs, a), area_size[a])
			min_size[a] = max(unwrap_or(resolve_dim(min_dim(cs, a), area_size[a]), pb[a]), pb[a])
			max_size[a] = resolve_dim(max_dim(cs, a), area_size[a])
			known[a] = opt_clamp(style_size, min_size[a], max_size[a])
		}

		cross_align := c.align_items if cs.align_self == .Auto else Align(u8(cs.align_self) - 1)
		cross_edge := abs_static_cross_edge(cross_align)
		edge_x := main_edge if c.row else cross_edge
		edge_y := cross_edge if c.row else main_edge

		axes := [2]Oof_Axis {
			{
				cb_size        = area_size[0],
				inset          = {resolve_dim(cs.inset.left, area_size[0]), resolve_dim(cs.inset.right, area_size[0])},
				margin         = {resolve_margin_opt(cs.margin.left, area_size[0]), resolve_margin_opt(cs.margin.right, area_size[0])},
				static_area    = static_x,
				static_edge    = edge_x,
				alignment      = .Normal,
				is_inline      = true,
				is_scroll_axis = parent_overflow[0] == .Hidden,
			},
			{
				cb_size        = area_size[1],
				inset          = {resolve_dim(cs.inset.top, area_size[1]), resolve_dim(cs.inset.bottom, area_size[1])},
				margin         = {resolve_margin_opt(cs.margin.top, area_size[0]), resolve_margin_opt(cs.margin.bottom, area_size[0])},
				static_area    = static_y,
				static_edge    = edge_y,
				alignment      = oof_align_from_self(cs.align_self),
				is_inline      = false,
				is_scroll_axis = parent_overflow[1] == .Hidden,
			},
		}

		stretch_fit := [2]f32{oof_stretch_fit_size(axes[0]), oof_stretch_fit_size(axes[1])}
		avail := [2]Avail {
			definite(f_clamp(stretch_fit[0], min_size[0], max_size[0])),
			definite(f_clamp(stretch_fit[1], min_size[1], max_size[1])),
		}
		for a in 0 ..< 2 {
			if _, ok := known[a].?; !ok && oof_is_stretch_sized(axes[a]) {
				known[a] = f_clamp(stretch_fit[a], min_size[a], max_size[a])
			}
		}
		_, height_definite := known[1].?

		w, wok := known[0].?
		h, hok := known[1].?
		final_size: [2]f32
		if wok && hok {
			final_size = {w, h}
		} else {
			measured := compute_child(
				t,
				ch,
				{
					known          = known,
					known_definite = {true, true},
					parent         = {area_size[0], area_size[1]},
					avail          = avail,
					run            = .Compute_Size,
					sizing         = .Content_Size,
					axis           = .Both,
				},
			)
			final_size = {w if wok else measured[0], h if hok else measured[1]}
		}
		final_size[0] = f_clamp(final_size[0], min_size[0], max_size[0])
		final_size[1] = f_clamp(final_size[1], min_size[1], max_size[1])

		compute_child(
			t,
			ch,
			{
				known          = {final_size[0], final_size[1]},
				known_definite = {true, height_definite},
				parent         = {area_size[0], area_size[1]},
				avail          = avail,
				run            = .Perform_Layout,
				sizing         = .Content_Size,
				axis           = .Both,
			},
		)

		hm := oof_resolve_margins(axes[0], final_size[0])
		vm := oof_resolve_margins(axes[1], final_size[1])
		t.rect[ch] = {
			oof_position(axes[0], final_size[0], hm) + area_offset[0],
			oof_position(axes[1], final_size[1], vm) + area_offset[1],
			final_size[0],
			final_size[1],
		}
	}
}

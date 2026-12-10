package gui

// Layout style: a single-line subset of CSS Flexbox Level 1
// (https://www.w3.org/TR/css-flexbox-1/, CR Draft 14 October 2025).
// Every field's zero value is the CSS initial value, so `Style{}` is a plain
// `display: flex` box and a struct literal only names what differs.

// Unset (the zero value) means the property's CSS initial value: auto for
// sizes, basis and insets, none for max sizes, 0 for margin, padding, border
// and gaps. Auto is the explicit `auto` keyword (an auto margin, for one).
Unit :: enum u8 {
	Unset,
	Auto,
	Px,
	Pct,
}

// Dim is a length: unset, auto, pixels, or a fraction of the containing
// block. A Pct value is stored as a fraction (50% -> 0.5).
Dim :: struct {
	unit:  Unit,
	value: f32,
}

AUTO :: Dim{unit = .Auto}

px :: #force_inline proc "contextless" (v: f32) -> Dim {return {.Px, v}}
pct :: #force_inline proc "contextless" (v: f32) -> Dim {return {.Pct, v / 100}}

Sides :: struct {
	left, right, top, bottom: Dim,
}

Flex_Direction :: enum u8 {
	Row,
	Column,
	Row_Reverse,
	Column_Reverse,
}

// Justify is justify-content; the zero value is `normal`, which behaves as flex-start.
Justify :: enum u8 {
	Flex_Start,
	Flex_End,
	Start,
	End,
	Center,
	Space_Between,
	Space_Around,
	Space_Evenly,
}

// Align is align-items and a resolved align-self; the zero value is
// `normal`, which behaves as stretch for flex items.
Align :: enum u8 {
	Stretch,
	Flex_Start,
	Flex_End,
	Start,
	End,
	Center,
}

// Align_Self adds `auto` (use the parent's align-items) as the zero value.
Align_Self :: enum u8 {
	Auto,
	Stretch,
	Flex_Start,
	Flex_End,
	Start,
	End,
	Center,
}

// Align_Content is align-content; the zero value is `normal` (stretch).
Align_Content :: enum u8 {
	Stretch,
	Flex_Start,
	Flex_End,
	Start,
	End,
	Center,
	Space_Between,
	Space_Around,
	Space_Evenly,
}

// Overflow is overflow-x / overflow-y. Hidden makes the box a scroll
// container: its content is clipped and can scroll, and as a flex item its
// automatic minimum size is 0 (css-flexbox-1 §4.5). Scroll, which also
// reserves a scrollbar gutter, is not supported yet.
Overflow :: enum u8 {
	Visible,
	Clip,
	Hidden,
}

Position :: enum u8 {
	Relative,
	Absolute,
}

Style :: struct {
	direction:     Flex_Direction,
	justify:       Justify,
	align_items:   Align,
	align_self:    Align_Self,
	align_content: Align_Content,
	position:      Position,
	hidden:        bool, // display: none

	width, height:         Dim,
	min_width, min_height: Dim, // unset/auto = automatic minimum size
	max_width, max_height: Dim, // unset/auto = none

	basis:  Dim, // flex-basis
	grow:   f32, // flex-grow
	shrink: Maybe(f32), // flex-shrink; nil = 1

	margin:  Sides, // unset = 0, AUTO = auto margin
	padding: Sides,
	border:  Sides, // border widths
	inset:   Sides, // top/right/bottom/left offsets; unset/auto = none

	column_gap, row_gap: Dim,

	overflow: [2]Overflow, // x, y
}

style_shrink :: #force_inline proc "contextless" (s: ^Style) -> f32 {
	v, ok := s.shrink.?
	return v if ok else 1
}

// is_scroll_container: overflow on either axis is Hidden.
is_scroll_container :: #force_inline proc "contextless" (s: ^Style) -> bool {
	return s.overflow[0] == .Hidden || s.overflow[1] == .Hidden
}

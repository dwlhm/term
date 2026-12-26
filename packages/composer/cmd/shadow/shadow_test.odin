package shadow

// The shader's math is checked against a brute-force 2D Gaussian convolution. The procs
// prefixed wgsl_ repeat shadow.wgsl line by line and take their constants from its text, so a
// changed constant is tested; a changed formula must be changed here too.

import "core:math"
import "core:mem"
import "core:reflect"
import "core:strconv"
import "core:strings"
import "core:testing"
import contract "../../backend"
import "../prim"

// CSS Backgrounds 3 § 6.1.2: "each pixel being within 5% of its expected value".
@(private = "file")
CSS_TOLERANCE :: 0.05
// Half a step of an 8-bit channel: a smaller difference does not reach the screen.
@(private = "file")
HALF_LSB :: 0.5 / 255.0

@(private = "file")
SCREEN :: [2]f32{800, 600}

@(private = "file")
BLACK :: prim.Color_Premul{0, 0, 0, 1}

// ---------------------------------------------------------------------------
// The shader on the CPU
// ---------------------------------------------------------------------------

@(private = "file")
Wgsl :: struct {
	samples:                 int,
	reach, margin:           f32,
	sharp_sigma:             f32,
	sqrt_half, inv_sqrt_tau: f32,
	erf_p:                   f32,
	erf_a:                   [5]f32,
}

@(private = "file")
_wgsl_const :: proc(t: ^testing.T, name: string) -> f32 {
	text := string(SHADOW_WGSL)
	key := strings.concatenate({"const ", name, ":"}, context.temp_allocator)
	at := strings.index(text, key)
	if !testing.expectf(t, at >= 0, "shadow.wgsl has no const %s", name) do return 0
	line := text[at:]
	line = line[strings.index_byte(line, '=') + 1:strings.index_byte(line, ';')]
	value, ok := strconv.parse_f32(strings.trim_right(strings.trim_space(line), "u"))
	testing.expectf(t, ok, "const %s: cannot parse %q", name, line)
	return value
}

@(private = "file")
_wgsl_load :: proc(t: ^testing.T) -> (w: Wgsl) {
	w.samples = int(_wgsl_const(t, "SAMPLES"))
	w.reach = _wgsl_const(t, "REACH")
	w.margin = _wgsl_const(t, "QUAD_MARGIN")
	w.sharp_sigma = _wgsl_const(t, "SHARP_SIGMA")
	w.sqrt_half = _wgsl_const(t, "SQRT_HALF")
	w.inv_sqrt_tau = _wgsl_const(t, "INV_SQRT_TAU")
	w.erf_p = _wgsl_const(t, "ERF_P")
	for name, i in ([5]string{"ERF_A1", "ERF_A2", "ERF_A3", "ERF_A4", "ERF_A5"}) {
		w.erf_a[i] = _wgsl_const(t, name)
	}
	return
}

@(private = "file")
wgsl_erf :: proc(w: Wgsl, x: f32) -> f32 {
	a := abs(x)
	t := 1 / (1 + w.erf_p * a)
	poly := ((((w.erf_a[4] * t + w.erf_a[3]) * t + w.erf_a[2]) * t + w.erf_a[1]) * t + w.erf_a[0]) * t
	return math.sign(x) * (1 - poly * math.exp(-a * a))
}

@(private = "file")
wgsl_edge_area :: proc(d: f32, n: [2]f32) -> f32 {
	wide := max(abs(n.x), abs(n.y))
	narrow := min(abs(n.x), abs(n.y))
	t := abs(d)
	beyond: f32
	if t <= 0.5 * (wide - narrow) {
		beyond = 0.5 - t / wide
	} else if t < 0.5 * (wide + narrow) {
		rest := 0.5 * (wide + narrow) - t
		beyond = rest * rest / (2 * wide * narrow)
	}
	return beyond if d > 0 else 1 - beyond
}

@(private = "file")
wgsl_coverage :: proc(p, half_size: [2]f32, radius: f32) -> f32 {
	if min(half_size.x, half_size.y) <= 0 do return 0
	r := min(radius, min(half_size.x, half_size.y))
	q := [2]f32{abs(p.x) - half_size.x + r, abs(p.y) - half_size.y + r}
	outer := [2]f32{max(q.x, 0), max(q.y, 0)}
	from_arc := math.sqrt(outer.x * outer.x + outer.y * outer.y)
	d := from_arc + min(max(q.x, q.y), 0) - r
	n := [2]f32{1, 0}
	if min(q.x, q.y) > 0 do n = q / from_arc
	return wgsl_edge_area(d, n)
}

@(private = "file")
wgsl_blurred_row :: proc(w: Wgsl, x, y, sigma: f32, half_size: [2]f32, radius: f32) -> f32 {
	into_corner := min(half_size.y - radius - abs(y), 0)
	half_row := half_size.x - radius + math.sqrt(max(0, radius * radius - into_corner * into_corner))
	k := w.sqrt_half / sigma
	return 0.5 * wgsl_erf(w, (x + half_row) * k) - 0.5 * wgsl_erf(w, (x - half_row) * k)
}

@(private = "file")
wgsl_blurred :: proc(w: Wgsl, p, half_size: [2]f32, radius, sigma: f32) -> f32 {
	low := p.y - half_size.y
	high := p.y + half_size.y
	start := clamp(-w.reach * sigma, low, high)
	end := clamp(w.reach * sigma, low, high)
	step := (end - start) / f32(w.samples)

	value: f32
	for i in 0 ..< w.samples {
		y := start + step * (f32(i) + 0.5)
		z := y / sigma
		weight := math.exp(-0.5 * z * z) * w.inv_sqrt_tau / sigma * step
		value += wgsl_blurred_row(w, p.x, p.y - y, sigma, half_size, radius) * weight
	}
	return value
}

@(private = "file")
wgsl_shadow_mask :: proc(w: Wgsl, s: Shadow_Instance, pixel: [2]f32) -> f32 {
	box_half := s.box.zw * 0.5
	p := pixel - s.box.xy - box_half
	box_coverage := wgsl_coverage(p, box_half, s.radius)
	if box_coverage >= 1 do return 0

	shadow_half := [2]f32{max(box_half.x + s.spread, 0), max(box_half.y + s.spread, 0)}
	shadow_p := p - s.offset
	if s.sigma < w.sharp_sigma {
		return max(wgsl_coverage(shadow_p, shadow_half, s.shadow_radius) - box_coverage, 0)
	}
	return wgsl_blurred(w, shadow_p, shadow_half, s.shadow_radius, s.sigma) * (1 - box_coverage)
}

@(private = "file")
wgsl_clip_mask :: proc(s: Shadow_Instance, pixel: [2]f32) -> f32 {
	if s.clip_rect[2] <= 0 || s.clip_rect[3] <= 0 do return 1
	half_size := s.clip_rect.zw * 0.5
	return wgsl_coverage(pixel - s.clip_rect.xy - half_size, half_size, s.clip_radius)
}

@(private = "file")
wgsl_to_screen :: proc(s: Shadow_Instance, p: [2]f32) -> [2]f32 {
	if s.rotation == 0 do return p
	co := math.cos(s.rotation)
	si := math.sin(s.rotation)
	d := p - s.pivot
	return s.pivot + {d.x * co - d.y * si, d.x * si + d.y * co}
}

// wgsl_fragment is the colour at a screen pixel. The rasterizer interpolates local_pos there;
// here the opposite turn gives it.
@(private = "file")
wgsl_fragment :: proc(w: Wgsl, s: Shadow_Instance, screen_pos: [2]f32) -> [4]f32 {
	back := s
	back.rotation = -s.rotation
	local_pos := wgsl_to_screen(back, screen_pos)
	return s.color * (wgsl_shadow_mask(w, s, local_pos) * wgsl_clip_mask(s, screen_pos))
}

@(private = "file")
wgsl_quad_expand :: proc(w: Wgsl, s: Shadow_Instance) -> [2]f32 {
	reach := max(s.spread, 0) + w.reach * s.sigma + w.margin
	return {abs(s.offset.x) + reach, abs(s.offset.y) + reach}
}

// ---------------------------------------------------------------------------
// The reference
// ---------------------------------------------------------------------------

@(private = "file")
Shape :: struct {
	x, y, w, h, r: f64,
}

@(private = "file")
_inside :: proc(s: Shape, x, y: f64) -> bool {
	if x <= s.x || x >= s.x + s.w || y <= s.y || y >= s.y + s.h do return false
	// Distance to the nearest corner circle's centre counts only beyond both centre lines.
	cx := clamp(x, s.x + s.r, s.x + s.w - s.r)
	cy := clamp(y, s.y + s.r, s.y + s.h - s.r)
	dx, dy := x - cx, y - cy
	return dx * dx + dy * dy <= s.r * s.r || dx == 0 || dy == 0
}

// _shapes gives the element and its shadow from the CSS terms alone.
@(private = "file")
_shapes :: proc(s: Shadow, shadow_radius: f64) -> (box, shadow: Shape) {
	box = {f64(s.box[0]), f64(s.box[1]), f64(s.box[2]), f64(s.box[3]), f64(s.radius)}
	sp := f64(s.spread)
	shadow = {
		box.x + f64(s.offset.x) - sp,
		box.y + f64(s.offset.y) - sp,
		box.w + 2 * sp,
		box.h + 2 * sp,
		shadow_radius,
	}
	return
}

// _pixel_inside reports whether the whole pixel centred at x, y lies in the shape. The shape
// is convex, so its four corners decide; a corner on the edge counts as inside.
@(private = "file")
_pixel_inside :: proc(s: Shape, x, y: f64) -> bool {
	EPS :: 1e-5
	grown := Shape{s.x - EPS, s.y - EPS, s.w + 2 * EPS, s.h + 2 * EPS, s.r + EPS if s.r > 0 else 0}
	for dy in ([2]f64{-0.5, 0.5}) {
		for dx in ([2]f64{-0.5, 0.5}) {
			if !_inside(grown, x + dx, y + dy) do return false
		}
	}
	return true
}

@(private = "file")
KERNEL_PER_SIGMA :: 400
@(private = "file")
KERNEL_SIGMAS :: 5
@(private = "file")
KERNEL_N :: 2 * KERNEL_PER_SIGMA * KERNEL_SIGMAS

// Kernel is the 1D Gaussian in cells of sigma / KERNEL_PER_SIGMA, and its running sum.
@(private = "file")
Kernel :: struct {
	weight: [KERNEL_N]f64,
	below:  [KERNEL_N + 1]f64, // below[i]: sum of the weights of the cells before i
}

@(private = "file")
_kernel :: proc() -> ^Kernel {
	k := new(Kernel, context.temp_allocator)
	total: f64
	for &g, i in k.weight {
		z := (f64(i) + 0.5) / KERNEL_PER_SIGMA - KERNEL_SIGMAS
		g = math.exp(-0.5 * z * z)
		total += g
	}
	for &g, i in k.weight {
		g /= total
		k.below[i + 1] = k.below[i] + g
	}
	return k
}

// _kernel_below is the kernel's sum up to z standard deviations, linear within a cell.
@(private = "file")
_kernel_below :: proc(k: ^Kernel, z: f64) -> f64 {
	at := clamp((z + KERNEL_SIGMAS) * KERNEL_PER_SIGMA, 0, KERNEL_N)
	i := min(int(at), KERNEL_N - 1)
	return k.below[i] + k.weight[i] * (at - f64(i))
}

// _convolve sums the shape times the 2D Gaussian, row of cells by row of cells. It uses only
// samples of the Gaussian: no erf, no reach shorter than 5 sigma.
@(private = "file")
_convolve :: proc(k: ^Kernel, s: Shape, x, y, sigma: f64) -> f64 {
	if s.w <= 0 || s.h <= 0 do return 0
	sum: f64
	for g, j in k.weight {
		py := y + ((f64(j) + 0.5) / KERNEL_PER_SIGMA - KERNEL_SIGMAS) * sigma
		if py <= s.y || py >= s.y + s.h do continue
		// How far the corner arc moves the row's ends inwards.
		dy := max(s.y + s.r - py, py - (s.y + s.h - s.r), 0)
		cut := s.r - math.sqrt(max(s.r * s.r - dy * dy, 0))
		left := _kernel_below(k, (s.x + cut - x) / sigma)
		right := _kernel_below(k, (s.x + s.w - cut - x) / sigma)
		sum += g * (right - left)
	}
	return sum
}

// _area is the share of the pixel inside a, outside of not_b.
@(private = "file")
_area :: proc(a, not_b: Shape, x, y: f64) -> f64 {
	N :: 16
	hits := 0
	for j in 0 ..< N {
		for i in 0 ..< N {
			px := x - 0.5 + (f64(i) + 0.5) / N
			py := y - 0.5 + (f64(j) + 0.5) / N
			if _inside(a, px, py) && !_inside(not_b, px, py) do hits += 1
		}
	}
	return f64(hits) / (N * N)
}

// ---------------------------------------------------------------------------
// Pixel tests
// ---------------------------------------------------------------------------

@(private = "file")
_instance :: proc(t: ^testing.T, s: Shadow) -> Shadow_Instance {
	buf: [1]Shadow_Instance
	p := Shadow_Pipeline{available = true, instances = buf[:]}
	testing.expect_value(t, shadow_push(&p, s, SCREEN), prim.Push_Error.None)
	return buf[0]
}

// _check compares every stride-th pixel of the shadow's quad with the reference and requires
// that the wanted kinds of pixels were met, so no case passes by testing nothing.
@(private = "file")
_check :: proc(t: ^testing.T, name: string, s: Shadow, shadow_radius: f64, stride: int) {
	w := _wgsl_load(t)
	inst := _instance(t, s)
	box, shape := _shapes(s, shadow_radius)
	everything := Shape{-1e6, -1e6, 2e6, 2e6, 0}
	sigma := f64(s.blur) / 2
	kernel := _kernel()

	expand := wgsl_quad_expand(w, inst)
	x0, y0 := int(math.floor(s.box[0] - expand.x)), int(math.floor(s.box[1] - expand.y))
	x1 := int(math.ceil(s.box[0] + s.box[2] + expand.x))
	y1 := int(math.ceil(s.box[1] + s.box[3] + expand.y))

	inside, edge, visible: int
	worst: f64
	for iy := y0; iy < y1; iy += stride {
		for ix := x0; ix < x1; ix += stride {
			x, y := f64(ix) + 0.5, f64(iy) + 0.5
			got := f64(wgsl_shadow_mask(w, inst, {f32(x), f32(y)}))
			outside := _area(everything, box, x, y)
			if _pixel_inside(box, x, y) {
				inside += 1
				testing.expectf(t, got == 0, "%s (%d,%d): %v painted inside the border box", name, ix, iy, got)
				continue
			}

			want, limit: f64
			if sigma == 0 {
				want = _area(shape, box, x, y)
				limit = CSS_TOLERANCE
			} else {
				want = _convolve(kernel, shape, x, y, sigma) * outside
				limit = CSS_TOLERANCE * want + HALF_LSB
			}
			if outside < 1 {
				// The box's own anti-aliased edge: of full coverage, not of the value.
				edge += 1
				limit = CSS_TOLERANCE
			}
			if want > 0.1 do visible += 1
			worst = max(worst, abs(got - want))
			testing.expectf(t, abs(got - want) <= limit, "%s (%d,%d): got %.4f, want %.4f ± %.4f", name, ix, iy, got, want, limit)
		}
	}
	testing.expectf(t, inside > 0 && visible > 0, "%s: inside %d, visible %d: nothing tested", name, inside, visible)
	if s.radius > 0 do testing.expectf(t, edge > 0, "%s: no pixel on the box's edge", name)
	testing.expectf(t, worst > 0 || sigma == 0, "%s: no difference at all: the reference is not independent", name)
}

@(test)
test_erf_matches_as_7_1_26 :: proc(t: ^testing.T) {
	w := _wgsl_load(t)
	// erf at 0, 0.5, 1, 2: Abramowitz & Stegun table 7.1.
	for c in ([4][2]f32{{0, 0}, {0.5, 0.5204998778}, {1, 0.8427007929}, {2, 0.9953222650}}) {
		testing.expectf(t, abs(wgsl_erf(w, c[0]) - c[1]) < 1e-6, "erf(%v) = %v", c[0], wgsl_erf(w, c[0]))
		testing.expectf(t, abs(wgsl_erf(w, -c[0]) + c[1]) < 1e-6, "erf(%v) = %v", -c[0], wgsl_erf(w, -c[0]))
	}
	testing.expect(t, abs(w.sharp_sigma - 1 / math.sqrt(f32(12))) < 1e-6)
	testing.expect(t, abs(w.inv_sqrt_tau - 1 / math.sqrt(f32(math.TAU))) < 1e-6)
	testing.expect(t, abs(w.sqrt_half - math.sqrt(f32(0.5))) < 1e-6)
}

@(test)
test_blur_straight_edges :: proc(t: ^testing.T) {
	_check(t, "square corners", {box = {100, 100, 80, 60}, blur = 16, color = BLACK}, 0, 5)
	// The falloff across the middle of the right edge, pixel by pixel, against the closed form.
	w := _wgsl_load(t)
	inst := _instance(t, {box = {100, 100, 200, 200}, blur = 16, color = BLACK})
	for i in 0 ..< 26 {
		d := f64(i) + 0.5
		want := 0.5 * math.erfc(d / (8 * math.SQRT_TWO))
		got := f64(wgsl_shadow_mask(w, inst, {f32(300 + d), 200}))
		testing.expectf(t, abs(got - want) <= CSS_TOLERANCE * want + HALF_LSB, "at %v px: got %v, want %v", d, got, want)
	}
}

@(test)
test_blur_rounded_corners :: proc(t: ^testing.T) {
	_check(t, "corner", {box = {100, 100, 80, 60}, radius = 16, blur = 16, color = BLACK}, 16, 5)
	_check(t, "corner, small blur", {box = {100, 100, 60, 50}, radius = 20, blur = 2, color = BLACK}, 20, 2)
	_check(t, "corner, offset and spread", {box = {100, 100, 70, 50}, radius = 12, offset = {6, 10}, blur = 12, spread = 4, color = BLACK}, 16, 5)
	_check(t, "corner, negative spread", {box = {100, 100, 70, 50}, radius = 12, offset = {0, 14}, blur = 12, spread = -5, color = BLACK}, 7, 5)
	_check(t, "blur wider than the box", {box = {100, 100, 12, 10}, radius = 3, blur = 24, color = BLACK}, 3, 1)
}

@(test)
test_reference_matches_closed_form :: proc(t: ^testing.T) {
	// Square corners have an exact answer: the product of two 1D integrals.
	k := _kernel()
	phi :: proc(z: f64) -> f64 {return 0.5 * math.erfc(-z / math.SQRT_TWO)}
	for x in ([5]f64{-9, 0, 3.3, 20, 47.5}) {
		for y in ([4]f64{-15.5, 0.25, 12, 39}) {
			want := (phi((40 - x) / 8) - phi(-x / 8)) * (phi((30 - y) / 8) - phi(-y / 8))
			got := _convolve(k, {0, 0, 40, 30, 0}, x, y, 8)
			testing.expectf(t, abs(got - want) < 0.003 * want + 1e-5, "(%v,%v): %v, want %v", x, y, got, want)
		}
	}
}

@(test)
test_blur_full_pill :: proc(t: ^testing.T) {
	_check(t, "pill", {box = {100, 100, 90, 36}, radius = 18, blur = 14, color = BLACK}, 18, 5)
	_check(t, "pill, small blur", {box = {100, 100, 60, 40}, radius = 20, blur = 1, color = BLACK}, 20, 1)
	_check(t, "circle", {box = {100, 100, 60, 60}, radius = 30, blur = 8, color = BLACK}, 30, 3)
}

@(test)
test_sharp_spread :: proc(t: ^testing.T) {
	_check(t, "ring", {box = {100, 100, 40, 30}, spread = 3, color = BLACK}, 0, 1)
	_check(t, "rounded ring", {box = {100, 100, 40, 30}, radius = 10, spread = 3, color = BLACK}, 13, 1)
	_check(t, "pill ring", {box = {100, 100, 60, 24}, radius = 12, spread = 1, color = BLACK}, 13, 1)
	// Both edges of the ring cross the same pixels, at every angle of a wide curve.
	_check(t, "wide pill ring", {box = {70, 90, 110, 40}, radius = 20, spread = 1, color = BLACK}, 21, 1)
	_check(t, "wide circle ring", {box = {100, 100, 160, 160}, radius = 80, spread = 1, color = BLACK}, 81, 1)
	_check(t, "offset", {box = {100, 100, 40, 30}, radius = 8, offset = {5, 7}, color = BLACK}, 8, 1)

	w := _wgsl_load(t)
	// On whole pixels the ring is exact: full on it, nothing beside it.
	ring := _instance(t, {box = {100, 100, 40, 30}, spread = 3, color = BLACK})
	testing.expect_value(t, wgsl_shadow_mask(w, ring, {142.5, 115.5}), 1)
	testing.expect_value(t, wgsl_shadow_mask(w, ring, {143.5, 115.5}), 0)
	testing.expect_value(t, wgsl_shadow_mask(w, ring, {139.5, 115.5}), 0)

	// Neither blur, spread nor offset: the box hides its shadow wholly, also on curved edges.
	hidden := _instance(t, {box = {100.3, 100.7, 40, 30}, radius = 10, color = BLACK})
	for y in 95 ..< 136 {
		for x in 95 ..< 146 {
			got := wgsl_shadow_mask(w, hidden, {f32(x) + 0.5, f32(y) + 0.5})
			testing.expectf(t, got == 0, "(%d,%d): %v from a hidden shadow", x, y, got)
		}
	}
}

@(test)
test_no_nan_at_the_limits :: proc(t: ^testing.T) {
	w := _wgsl_load(t)
	cases := [?]Shadow {
		{box = {100, 100, 40, 30}, radius = 8},
		{box = {100, 100, 40, 30}, radius = 8, blur = math.F32_MIN},
		{box = {100, 100, 40, 30}, radius = 8, blur = 0.6},
		{box = {100, 100, 0, 0}, blur = 8, spread = 5},
		{box = {100, 100, 0, 0}},
		{box = {100, 100, 40, 30}, blur = 8, spread = -20}, // height floored at zero
		{box = {100, 100, 40, 30}, spread = -20},
		{box = {100, 100, 40, 30}, radius = 1000, blur = 1000},
	}
	for c in cases {
		s := c
		s.color = BLACK
		inst := _instance(t, s)
		for y in 90 ..< 140 {
			for x in 90 ..< 150 {
				// Centres, and points on the edges themselves.
				for at in ([2]f32{0.5, 0}) {
					got := wgsl_shadow_mask(w, inst, {f32(x) + at, f32(y) + at})
					testing.expectf(t, got >= 0 && got <= 1.001, "%v at (%d,%d): %v", c, x, y, got)
					if s.spread == -20 do testing.expectf(t, got == 0, "a shadow without height painted %v", got)
				}
			}
		}
	}
}

@(test)
test_quad_holds_the_tails :: proc(t: ^testing.T) {
	w := _wgsl_load(t)
	cases := [?]Shadow {
		{box = {200, 200, 120, 80}, radius = 10, blur = 30},
		{box = {200, 200, 120, 80}, radius = 10, offset = {-9, 25}, blur = 12, spread = 6},
		{box = {200, 200, 120, 80}, offset = {30, 0}, blur = 4, spread = -8},
		{box = {200, 200, 120, 80}, radius = 40, spread = 9},
	}
	kernel := _kernel()
	for c in cases {
		s := c
		s.color = BLACK
		inst := _instance(t, s)
		expand := wgsl_quad_expand(w, inst)
		reach := max(s.spread, 0) + 3 * s.blur / 2 + 2
		testing.expect_value(t, expand, [2]f32{abs(s.offset.x) + reach, abs(s.offset.y) + reach})

		_, shape := _shapes(s, f64(inst.shadow_radius))
		lo := [2]f64{f64(s.box[0] - expand.x), f64(s.box[1] - expand.y)}
		hi := [2]f64{f64(s.box[0] + s.box[2] + expand.x), f64(s.box[1] + s.box[3] + expand.y)}
		mid := [2]f64{shape.x + shape.w / 2, shape.y + shape.h / 2}
		for at in ([4][2]f64{{lo.x, mid.y}, {hi.x, mid.y}, {mid.x, lo.y}, {mid.x, hi.y}}) {
			cut := _convolve(kernel, shape, at.x, at.y, f64(s.blur) / 2) if s.blur > 0 else _area(shape, {}, at.x, at.y)
			testing.expectf(t, cut < HALF_LSB, "%v: the quad cuts the shadow off at %.5f", c, cut)
		}
	}
}

@(test)
test_corner_radius_follows_css :: proc(t: ^testing.T) {
	testing.expect_value(t, shadow_corner_radius(10, 20), 27.5) // the example of § 6.1.1
	testing.expect_value(t, shadow_corner_radius(0, 20), 0) // square stays square
	testing.expect_value(t, shadow_corner_radius(20, 10), 30)
	testing.expect_value(t, shadow_corner_radius(10, 10), 20) // both branches meet here
	testing.expect_value(t, shadow_corner_radius(10, -4), 6)
	testing.expect_value(t, shadow_corner_radius(10, -40), 0)
	testing.expect_value(t, shadow_corner_radius(0, 0), 0)
}

@(test)
test_clip_and_colour :: proc(t: ^testing.T) {
	w := _wgsl_load(t)
	s := Shadow {
		box    = {100, 100, 40, 30},
		spread = 10,
		color  = prim.color_premul_from_straight({1, 0.5, 0, 0.5}),
	}
	on_ring := [2]f32{145.5, 115.5}
	testing.expect_value(t, wgsl_fragment(w, _instance(t, s), on_ring), [4]f32{0.5, 0.25, 0, 0.5})

	s.clip = {rect = {100, 100, 46, 40}, radius = 10}
	clipped := _instance(t, s)
	testing.expect_value(t, wgsl_fragment(w, clipped, on_ring), [4]f32{0.5, 0.25, 0, 0.5})
	testing.expect_value(t, wgsl_fragment(w, clipped, {146.5, 115.5}), [4]f32{})
	testing.expect_value(t, wgsl_fragment(w, clipped, {145.5, 139.5}), [4]f32{}) // the clip's rounded corner

	// The clip's curved edge covers part of a pixel; the colour stays premultiplied there.
	partial := 0
	for y in 130 ..< 140 {
		for x in 136 ..< 146 {
			c := wgsl_fragment(w, clipped, {f32(x) + 0.5, f32(y) + 0.5})
			if c.a > 0 && c.a < 0.5 {
				partial += 1
				testing.expectf(t, abs(c.r - c.a) < 1e-6 && abs(c.g - c.a / 2) < 1e-6 && c.b == 0, "%v", c)
			}
		}
	}
	testing.expect(t, partial > 0)

	s.clip = {rect = {0, 0, 0, 50}, radius = 4} // no width: clipping is off
	testing.expect_value(t, wgsl_fragment(w, _instance(t, s), on_ring), [4]f32{0.5, 0.25, 0, 0.5})
}

// _wgsl_struct_body is the text between the braces of Shadow_Instance in shadow.wgsl.
@(private = "file")
_wgsl_struct_body :: proc(t: ^testing.T) -> string {
	OPEN :: "struct Shadow_Instance {"
	text := string(SHADOW_WGSL)
	at := strings.index(text, OPEN)
	if !testing.expect(t, at >= 0, "shadow.wgsl has no Shadow_Instance") do return ""
	body := text[at + len(OPEN):]
	return body[:strings.index_byte(body, '}')]
}

@(test)
test_instance_layout_matches_wgsl :: proc(t: ^testing.T) {
	fields := reflect.struct_fields_zipped(Shadow_Instance)
	body := _wgsl_struct_body(t)
	offset, count: int
	for raw in strings.split_lines_iterator(&body) {
		line := strings.trim_space(raw)
		if line == "" do continue
		if !testing.expectf(t, count < len(fields), "only in shadow.wgsl: %s", line) do return
		colon := strings.index_byte(line, ':')
		type := strings.trim_space(line[colon + 1:])
		type = type[:strings.index_byte(type, ',')]

		// WGSL § 14.4.1, "Alignment and Size".
		size, align: int
		switch type {
		case "f32":
			size, align = 4, 4
		case "vec2<f32>":
			size, align = 8, 8
		case "vec4<f32>":
			size, align = 16, 16
		case:
			testing.expectf(t, false, "no size known for %s", type)
			return
		}
		offset = mem.align_forward_int(offset, align)
		field := fields[count]
		testing.expect_value(t, field.name, line[:colon])
		testing.expectf(t, int(field.offset) == offset, "%s: offset %d, in WGSL %d", field.name, field.offset, offset)
		testing.expectf(t, field.type.size == size, "%s: size %d, in WGSL %d", field.name, field.type.size, size)
		offset += size
		count += 1
	}
	testing.expect_value(t, count, len(fields))
	testing.expect_value(t, size_of(Shadow_Instance), mem.align_forward_int(offset, 16))
	testing.expect_value(t, size_of(Shadow_Instance), 96)
}

@(test)
test_rotation_turns_clockwise_around_pivot :: proc(t: ^testing.T) {
	near :: proc(a, b: [2]f32) -> bool {return abs(a.x - b.x) < 1e-3 && abs(a.y - b.y) < 1e-3}
	s := Shadow_Instance{pivot = {100, 50}, rotation = math.PI / 2}
	// With y down, a clockwise quarter turn takes right to bottom and bottom to left.
	testing.expect(t, near(wgsl_to_screen(s, {110, 50}), {100, 60}))
	testing.expect(t, near(wgsl_to_screen(s, {100, 60}), {90, 50}))
	testing.expect(t, near(wgsl_to_screen(s, s.pivot), s.pivot))
	s.rotation = math.PI / 6
	testing.expect(t, near(wgsl_to_screen(s, {110, 50}), {108.660254, 55}))

	// No rotation: the same bits, also where pivot + (p - pivot) would round.
	s = {pivot = {1e8, -1e8}}
	testing.expect_value(t, wgsl_to_screen(s, {100.3, 7.7}), [2]f32{100.3, 7.7})
}

@(test)
test_rotated_shadow_is_a_rigid_body :: proc(t: ^testing.T) {
	w := _wgsl_load(t)
	for blur in ([2]f32{0, 12}) {
		s := Shadow{box = {100, 100, 80, 40}, radius = 8, offset = {6, 10}, blur = blur, spread = 3, color = BLACK}
		upright := _instance(t, s)
		s.pivot = {140, 120} // the box's centre

		// A quarter turn maps pixel centres on pixel centres.
		s.rotation = math.PI / 2
		turned := _instance(t, s)
		visible := 0
		for y in 70 ..< 180 {
			for x in 70 ..< 220 {
				p := [2]f32{f32(x) + 0.5, f32(y) + 0.5}
				d := p - s.pivot
				want := wgsl_fragment(w, upright, p)
				got := wgsl_fragment(w, turned, s.pivot + {-d.y, d.x})
				if want.a > 0.1 do visible += 1
				testing.expectf(t, abs(got.a - want.a) < 1e-3, "blur %v (%d,%d): %v, want %v", blur, x, y, got.a, want.a)
			}
		}
		testing.expect(t, visible > 0)

		// The border box stays clipped out at any angle.
		s.rotation = 0.7
		tilted := _instance(t, s)
		for local in ([3][2]f32{{140, 120}, {105, 120}, {175, 135}}) {
			testing.expect_value(t, wgsl_fragment(w, tilted, wgsl_to_screen(tilted, local)), [4]f32{})
		}
	}
}

@(test)
test_rotation_leaves_the_clip_upright :: proc(t: ^testing.T) {
	w := _wgsl_load(t)
	s := Shadow {
		box      = {100, 100, 80, 40},
		spread   = 10,
		color    = BLACK,
		rotation = math.PI / 2,
		pivot    = {140, 120},
	}
	// Turned, the box is x 120..160, y 80..160, and the ring ends 10 px further out.
	above, below := [2]f32{140.5, 75.5}, [2]f32{140.5, 164.5}
	testing.expect(t, abs(wgsl_fragment(w, _instance(t, s), above).a - 1) < 1e-3)
	testing.expect(t, abs(wgsl_fragment(w, _instance(t, s), below).a - 1) < 1e-3)
	s.clip = {rect = {0, 0, 800, 120}} // the upper half of the screen box
	testing.expect(t, abs(wgsl_fragment(w, _instance(t, s), above).a - 1) < 1e-3)
	testing.expect_value(t, wgsl_fragment(w, _instance(t, s), below), [4]f32{})
}

// ---------------------------------------------------------------------------
// Pipeline on a backend that only records
// ---------------------------------------------------------------------------

@(private = "file")
HANDLE :: rawptr(uintptr(1))

@(private = "file")
Null_Backend :: struct {
	created, destroyed: int,
	fail_at:            int, // the create call that returns nil, counted from 1; 0: none
	blend:              contract.Gpu_Blend_Mode,
	buffer_size:        u64,
	buffer_usage:       contract.Gpu_Buffer_Usage,
	written:            u64,
	writes, draws:      int,
	draw:               [4]u32,
}

@(private = "file")
null_backend: Null_Backend

@(private = "file")
_create :: proc() -> rawptr {
	if null_backend.created + 1 == null_backend.fail_at do return nil
	null_backend.created += 1
	return HANDLE
}

@(private = "file")
_bind_null_backend :: proc(fail_at := 0) {
	null_backend = {fail_at = fail_at}
	contract.create_shader_module = proc(device: contract.Gpu_Device, source: string) -> contract.Gpu_ShaderModule {
		return contract.Gpu_ShaderModule(_create())
	}
	contract.create_render_pipeline = proc(device: contract.Gpu_Device, vertex_shader: contract.Gpu_ShaderModule, vertex_entry: string, fragment_shader: contract.Gpu_ShaderModule, fragment_entry: string, vertex_layouts: []contract.Gpu_Vertex_Layout, format: contract.Gpu_Format, blend: contract.Gpu_Blend_Mode, topology: contract.Gpu_Primitive_Topology) -> contract.Gpu_RenderPipeline {
		null_backend.blend = blend
		return contract.Gpu_RenderPipeline(_create())
	}
	contract.pipeline_get_bind_group_layout = proc(pipeline: contract.Gpu_RenderPipeline, index: u32) -> contract.Gpu_BindGroupLayout {
		return contract.Gpu_BindGroupLayout(_create())
	}
	contract.create_buffer = proc(device: contract.Gpu_Device, size: u64, usage: contract.Gpu_Buffer_Usage, mapped_at_creation: bool) -> contract.Gpu_Buffer {
		null_backend.buffer_size = size
		null_backend.buffer_usage = usage
		return contract.Gpu_Buffer(_create())
	}
	contract.create_bind_group = proc(device: contract.Gpu_Device, layout: contract.Gpu_BindGroupLayout, entries: []contract.Gpu_Bind_Entry) -> contract.Gpu_BindGroup {
		return contract.Gpu_BindGroup(_create())
	}
	contract.destroy_shader_module = proc(module: contract.Gpu_ShaderModule) {null_backend.destroyed += 1}
	contract.destroy_render_pipeline = proc(pipeline: contract.Gpu_RenderPipeline) {null_backend.destroyed += 1}
	contract.destroy_bind_group_layout = proc(layout: contract.Gpu_BindGroupLayout) {null_backend.destroyed += 1}
	contract.destroy_buffer = proc(buffer: contract.Gpu_Buffer) {null_backend.destroyed += 1}
	contract.destroy_bind_group = proc(group: contract.Gpu_BindGroup) {null_backend.destroyed += 1}
	contract.write_buffer = proc(queue: contract.Gpu_Queue, buffer: contract.Gpu_Buffer, offset: u64, data: rawptr, size: u64) {
		null_backend.writes += 1
		null_backend.written = size
	}
	contract.render_set_pipeline = proc(pass: contract.Gpu_RenderPassEncoder, pipeline: contract.Gpu_RenderPipeline) {}
	contract.render_set_bind_group = proc(pass: contract.Gpu_RenderPassEncoder, index: u32, group: contract.Gpu_BindGroup) {}
	contract.render_draw_range = proc(pass: contract.Gpu_RenderPassEncoder, vertex_count, instance_count, first_vertex, first_instance: u32) {
		null_backend.draws += 1
		null_backend.draw = {vertex_count, instance_count, first_vertex, first_instance}
	}
}

@(private = "file")
_init :: proc(p: ^Shadow_Pipeline) -> bool {
	return shadow_pipeline_init(p, contract.Gpu_Device(HANDLE), contract.Gpu_Queue(HANDLE), .BGRA8_Unorm)
}

@(private = "file")
VALID :: Shadow{box = {10, 10, 100, 50}, radius = 8, offset = {0, 4}, blur = 12, spread = 1, color = {0, 0, 0, 0.4}}

@(test)
test_pipeline_init_and_destroy :: proc(t: ^testing.T) {
	_bind_null_backend()
	p := new(Shadow_Pipeline)
	defer free(p)
	testing.expect(t, _init(p))
	testing.expect(t, p.available)
	testing.expect_value(t, null_backend.blend, contract.Gpu_Blend_Mode.Premultiplied)
	testing.expect_value(t, null_backend.buffer_size, u64(DEFAULT_MAX_SHADOW_INSTANCES * size_of(Shadow_Instance)))
	testing.expect_value(t, null_backend.buffer_usage, contract.Gpu_Buffer_Usage.Storage | contract.Gpu_Buffer_Usage.Copy_Dst)
	created := null_backend.created
	shadow_pipeline_destroy(p)
	shadow_pipeline_destroy(p) // a second call must not free twice
	testing.expect_value(t, null_backend.destroyed, created)
	testing.expect(t, !p.available)

	// Whichever create call fails, init says so and gives back what it had made.
	for step in 1 ..= created {
		_bind_null_backend(step)
		testing.expectf(t, !_init(p), "init succeeded although create call %d failed", step)
		testing.expect(t, !p.available)
		testing.expect_value(t, null_backend.created, step - 1)
		testing.expect_value(t, null_backend.destroyed, step - 1)
	}

	testing.expect(t, !shadow_pipeline_init(nil, contract.Gpu_Device(HANDLE), contract.Gpu_Queue(HANDLE), .BGRA8_Unorm))
	testing.expect(t, !shadow_pipeline_init(p, nil, contract.Gpu_Queue(HANDLE), .BGRA8_Unorm))
	testing.expect(t, !shadow_pipeline_init(p, contract.Gpu_Device(HANDLE), nil, .BGRA8_Unorm))
}

@(test)
test_push_errors :: proc(t: ^testing.T) {
	_bind_null_backend()
	p := new(Shadow_Pipeline)
	defer free(p)
	testing.expect_value(t, shadow_push(nil, VALID, SCREEN), prim.Push_Error.Invalid_Args)
	testing.expect_value(t, shadow_push(p, VALID, SCREEN), prim.Push_Error.Backend_Unavailable)
	testing.expect(t, _init(p))
	defer shadow_pipeline_destroy(p)

	nan, inf := math.nan_f32(), math.inf_f32(1)
	bad: [20]Shadow
	for &b in bad do b = VALID
	bad[0].box[0] = nan
	bad[1].box[2] = -1
	bad[2].box[3] = inf
	bad[3].radius = -1
	bad[4].radius = nan
	bad[5].blur = -0.1 // § 6.1: "Negative values are invalid."
	bad[6].blur = inf
	bad[7].spread = nan
	bad[8].offset[1] = -inf
	bad[9].color = {1, 0, 0, 0.5} // not premultiplied
	bad[10].color = {0, 0, 0, 1.5}
	bad[11].color = {0, nan, 0, 1}
	bad[12].color = {-0.1, 0, 0, 1}
	bad[13].clip.rect[2] = nan
	bad[14].clip.radius = -1
	bad[15].rotation = nan
	bad[16].rotation = -inf
	bad[17].pivot[0] = nan
	bad[18].pivot[1] = inf
	bad[19].pivot[0] = -inf
	for b, i in bad {
		testing.expectf(t, shadow_push(p, b, SCREEN) == .Invalid_Args, "bad[%d] was accepted", i)
	}
	for screen in ([3][2]f32{{0, 600}, {800, -1}, {nan, 600}}) {
		testing.expect_value(t, shadow_push(p, VALID, screen), prim.Push_Error.Invalid_Args)
	}
	testing.expect_value(t, p.instance_count, 0)

	for _ in 0 ..< DEFAULT_MAX_SHADOW_INSTANCES {
		testing.expect_value(t, shadow_push(p, VALID, SCREEN), prim.Push_Error.None)
	}
	testing.expect_value(t, shadow_push(p, VALID, SCREEN), prim.Push_Error.Full)
	testing.expect_value(t, p.instance_count, DEFAULT_MAX_SHADOW_INSTANCES)
	shadow_pipeline_reset(p)
	testing.expect_value(t, shadow_push(p, VALID, SCREEN), prim.Push_Error.None)
}

@(test)
test_push_fills_the_instance :: proc(t: ^testing.T) {
	inst := _instance(t, {box = {10, 20, 100, 30}, radius = 99, offset = {1, 2}, blur = 12, spread = 5, color = {0.1, 0.2, 0.3, 0.4}, clip = {{1, 2, 3, 4}, 6}})
	testing.expect_value(t, inst, Shadow_Instance{
		box           = {10, 20, 100, 30},
		color         = {0.1, 0.2, 0.3, 0.4},
		clip_rect     = {1, 2, 3, 4},
		offset        = {1, 2},
		spread        = 5,
		sigma         = 6, // half the blur
		screen_size   = SCREEN,
		radius        = 15, // no more than half the height
		shadow_radius = 20,
		clip_radius   = 6,
	})

	// Rotation and pivot arrive as given and change no other field.
	turned := VALID
	turned.rotation = -0.5
	turned.pivot = {60, -35}
	want := _instance(t, VALID)
	testing.expect_value(t, want.rotation, 0)
	testing.expect_value(t, want.pivot, [2]f32{})
	want.rotation = -0.5
	want.pivot = {60, -35}
	testing.expect_value(t, _instance(t, turned), want)
}

@(test)
test_flush_draw_without_allocations :: proc(t: ^testing.T) {
	_bind_null_backend()
	p := new(Shadow_Pipeline)
	defer free(p)
	pass := contract.Gpu_RenderPassEncoder(HANDLE)

	shadow_flush(nil)
	shadow_draw(nil, pass, 0, 1)
	shadow_draw(p, pass, 0, 1) // not initialised
	testing.expect(t, _init(p))
	defer shadow_pipeline_destroy(p)
	shadow_flush(p) // empty
	shadow_draw(p, pass, 0, 0)
	shadow_draw(p, nil, 0, 1)
	testing.expect_value(t, null_backend.writes, 0)
	testing.expect_value(t, null_backend.draws, 0)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	pushed := true
	{
		context.allocator = mem.tracking_allocator(&track)
		context.temp_allocator = mem.tracking_allocator(&track)
		for _ in 0 ..< 3 {
			shadow_pipeline_reset(p)
			for _ in 0 ..< 5 do pushed &&= shadow_push(p, VALID, SCREEN) == .None
			shadow_flush(p)
			shadow_draw(p, pass, 2, 3)
		}
	}
	testing.expect(t, pushed)
	testing.expect_value(t, track.total_allocation_count, 0)
	testing.expect_value(t, null_backend.writes, 3)
	testing.expect_value(t, null_backend.written, u64(5 * size_of(Shadow_Instance)))
	testing.expect_value(t, null_backend.draws, 3)
	testing.expect_value(t, null_backend.draw, [4]u32{6, 3, 0, 2})
}

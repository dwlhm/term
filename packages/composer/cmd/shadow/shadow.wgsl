// Outer box shadow of a rounded rectangle: the shape convolved with a 2D Gaussian, clipped
// out of the element's border box, returned as premultiplied colour.
//
// Rules: https://www.w3.org/TR/css-backgrounds-3/ § 6.1.1 (shape, spread, knockout) and
// § 6.1.2 (Gaussian with a standard deviation of half the blur radius, each pixel within 5%).
//
// Blur: Evan Wallace, "Fast Rounded Rectangle Shadows" (CC0),
// https://madebyevan.com/shaders/fast-rounded-rectangle-shadows/
// The Gaussian is separable: along x the convolution with one row of the shape has a closed
// form in erf; along y it is summed at a few points. Two differences from his listing:
// - erf is Abramowitz & Stegun 7.1.26 (|error| <= 1.5e-7) instead of his shortened 7.1.27.
// - SAMPLES is 8, not 4: at 4 the corner and pill error exceeds the 5% of § 6.1.2 when the
//   blur is small against the radius (up to 0.078 of full coverage for a 40 px radius at
//   sigma 0.5; at 8 every case in shadow_test.odin passes).

struct Shadow_Instance {
    box:           vec4<f32>, // border box: x, y, w, h
    color:         vec4<f32>, // premultiplied
    clip_rect:     vec4<f32>, // w <= 0 or h <= 0: no clip
    offset:        vec2<f32>,
    spread:        f32,
    sigma:         f32,
    screen_size:   vec2<f32>,
    radius:        f32,
    shadow_radius: f32,
    clip_radius:   f32,
    rotation:      f32,       // radians, clockwise on screen (y points down)
    pivot:         vec2<f32>, // screen position the box and its shadow turn around
};

@group(0) @binding(0) var<storage, read> instances: array<Shadow_Instance>;

const SAMPLES: u32 = 8u;

// Reach of the Gaussian in standard deviations: 0.13% of a straight edge's shadow lies
// beyond it, less than half a step of an 8-bit channel.
const REACH: f32 = 3.0;
// Extra pixels around the quad for the anti-aliased edges.
const QUAD_MARGIN: f32 = 2.0;

// Below the standard deviation of a one-pixel box filter, 1/sqrt(12), a blur is narrower than
// the pixel itself: pixel coverage describes the edge better than a sample at the centre. It
// also keeps sigma == 0 away from every division.
const SHARP_SIGMA: f32 = 0.28867513;

const SQRT_HALF: f32 = 0.70710678;
const INV_SQRT_TAU: f32 = 0.39894228;

// Abramowitz & Stegun, Handbook of Mathematical Functions, 7.1.26 (p. 299).
const ERF_P: f32 = 0.3275911;
const ERF_A1: f32 = 0.254829592;
const ERF_A2: f32 = -0.284496736;
const ERF_A3: f32 = 1.421413741;
const ERF_A4: f32 = -1.453152027;
const ERF_A5: f32 = 1.061405429;

struct VertexOutput {
    @builtin(position) position: vec4<f32>,
    @location(0) local_pos: vec2<f32>,  // before rotation: box and shadow are upright here
    @location(1) screen_pos: vec2<f32>, // after rotation: the clip is upright here
    @location(2) @interpolate(flat) instance: u32,
};

var<private> quad_corners: array<vec2<f32>, 6> = array<vec2<f32>, 6>(
    vec2<f32>(0.0, 0.0), vec2<f32>(1.0, 0.0), vec2<f32>(0.0, 1.0),
    vec2<f32>(0.0, 1.0), vec2<f32>(1.0, 0.0), vec2<f32>(1.0, 1.0),
);

// The point p of the unrotated box, turned around the pivot.
fn to_screen(s: Shadow_Instance, p: vec2<f32>) -> vec2<f32> {
    if (s.rotation == 0.0) {
        return p; // exact: pivot + (p - pivot) can round
    }
    let co = cos(s.rotation);
    let si = sin(s.rotation);
    let d = p - s.pivot;
    return s.pivot + vec2<f32>(d.x * co - d.y * si, d.x * si + d.y * co);
}

@vertex
fn vs_main(@builtin(vertex_index) vid: u32, @builtin(instance_index) iid: u32) -> VertexOutput {
    let s = instances[iid];
    let expand = abs(s.offset) + max(s.spread, 0.0) + REACH * s.sigma + QUAD_MARGIN;
    let local_pos = s.box.xy - expand + quad_corners[vid % 6u] * (s.box.zw + 2.0 * expand);
    let screen_pos = to_screen(s, local_pos);

    var out: VertexOutput;
    out.position = vec4<f32>(
        screen_pos.x / s.screen_size.x * 2.0 - 1.0,
        1.0 - screen_pos.y / s.screen_size.y * 2.0,
        0.0,
        1.0,
    );
    out.local_pos = local_pos;
    out.screen_pos = screen_pos;
    out.instance = iid;
    return out;
}

fn erf(x: vec2<f32>) -> vec2<f32> {
    let a = abs(x);
    let t = 1.0 / (1.0 + ERF_P * a);
    let poly = ((((ERF_A5 * t + ERF_A4) * t + ERF_A3) * t + ERF_A2) * t + ERF_A1) * t;
    return sign(x) * (1.0 - poly * exp(-a * a));
}

// Area of a one-pixel square on the inner side of a straight edge: d is the signed distance
// from its centre to the edge, n the edge's unit normal. Along n the square's width is the
// sum of two uniform spans, |n.x| and |n.y|, so the area is the integral of a trapezoid. The
// shortcut clamp(0.5 - d) is off by up to 0.043 on a diagonal; a thin ring adds two of those.
fn edge_area(d: f32, n: vec2<f32>) -> f32 {
    let wide = max(abs(n.x), abs(n.y));
    let narrow = min(abs(n.x), abs(n.y));
    let t = abs(d);
    var beyond = 0.0; // the area on the far side of the edge from the centre
    if (t <= 0.5 * (wide - narrow)) {
        beyond = 0.5 - t / wide;
    } else if (t < 0.5 * (wide + narrow)) {
        let rest = 0.5 * (wide + narrow) - t;
        beyond = rest * rest / (2.0 * wide * narrow);
    }
    return select(1.0 - beyond, beyond, d > 0.0);
}

// Share of the pixel centred at p that a rounded rectangle around the origin covers.
fn coverage(p: vec2<f32>, half_size: vec2<f32>, radius: f32) -> f32 {
    if (min(half_size.x, half_size.y) <= 0.0) {
        return 0.0;
    }
    let r = min(radius, min(half_size.x, half_size.y));
    let q = abs(p) - half_size + r;
    let from_arc = length(max(q, vec2<f32>(0.0)));
    let d = from_arc + min(max(q.x, q.y), 0.0) - r;
    var n = vec2<f32>(1.0, 0.0); // a straight side; x or y gives the same area
    if (min(q.x, q.y) > 0.0) {
        n = q / from_arc;
    }
    return edge_area(d, n);
}

// The row of the shape at height y, blurred along x.
fn blurred_row(x: f32, y: f32, sigma: f32, half_size: vec2<f32>, radius: f32) -> f32 {
    let into_corner = min(half_size.y - radius - abs(y), 0.0);
    let half_row = half_size.x - radius + sqrt(max(0.0, radius * radius - into_corner * into_corner));
    let integral = 0.5 * erf((x + vec2<f32>(-half_row, half_row)) * (SQRT_HALF / sigma));
    return integral.y - integral.x;
}

// The shape convolved with the 2D Gaussian, at p; sigma > 0.
fn blurred(p: vec2<f32>, half_size: vec2<f32>, radius: f32, sigma: f32) -> f32 {
    // Only rows of the shape within REACH contribute.
    let low = p.y - half_size.y;
    let high = p.y + half_size.y;
    let start = clamp(-REACH * sigma, low, high);
    let end = clamp(REACH * sigma, low, high);
    let step = (end - start) / f32(SAMPLES);

    var value = 0.0;
    for (var i = 0u; i < SAMPLES; i += 1u) {
        let y = start + step * (f32(i) + 0.5);
        let z = y / sigma;
        let weight = exp(-0.5 * z * z) * INV_SQRT_TAU / sigma * step;
        value += blurred_row(p.x, p.y - y, sigma, half_size, radius) * weight;
    }
    return value;
}

// The shadow outside the border box, before clip and colour.
fn shadow_mask(s: Shadow_Instance, pixel: vec2<f32>) -> f32 {
    let box_half = s.box.zw * 0.5;
    let p = pixel - s.box.xy - box_half;
    let box_coverage = coverage(p, box_half, s.radius);
    if (box_coverage >= 1.0) {
        return 0.0;
    }

    let shadow_half = max(box_half + s.spread, vec2<f32>(0.0));
    let shadow_p = p - s.offset;
    if (s.sigma < SHARP_SIGMA) {
        // Both edges are sharp, so the box takes its own area out of the shadow's. The product
        // of the two coverages would leave a hairline where the edges coincide.
        return max(coverage(shadow_p, shadow_half, s.shadow_radius) - box_coverage, 0.0);
    }
    return blurred(shadow_p, shadow_half, s.shadow_radius, s.sigma) * (1.0 - box_coverage);
}

fn clip_mask(s: Shadow_Instance, pixel: vec2<f32>) -> f32 {
    if (s.clip_rect.z <= 0.0 || s.clip_rect.w <= 0.0) {
        return 1.0;
    }
    let half_size = s.clip_rect.zw * 0.5;
    return coverage(pixel - s.clip_rect.xy - half_size, half_size, s.clip_radius);
}

@fragment
fn fs_main(in: VertexOutput) -> @location(0) vec4<f32> {
    let s = instances[in.instance];
    let clip = clip_mask(s, in.screen_pos);
    if (clip <= 0.0) {
        return vec4<f32>(0.0);
    }
    return s.color * (shadow_mask(s, in.local_pos) * clip);
}

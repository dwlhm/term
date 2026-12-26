// Rounded rectangle with a fill, an inner border, a directional bevel and a rounded clip mask.
// Colours are premultiplied in and out; the blend state is Porter-Duff "over".

// Byte for byte Quad_Instance in quad.odin. The clip is flattened: a nested WGSL struct
// would be padded to 32 bytes.
struct Quad_Instance {
    rect:          vec4<f32>, // x, y, w, h
    radii:         vec4<f32>, // top-left, top-right, bottom-right, bottom-left
    fill:          vec4<f32>,
    border_color:  vec4<f32>,
    clip_rect:     vec4<f32>,
    clip_radius:   f32,
    border_width:  f32,
    screen_size:   vec2<f32>,
    top_highlight: vec4<f32>,
    bottom_shade:  vec4<f32>,
    pivot:         vec2<f32>, // on the screen
    rotation:      f32,       // radians, clockwise
    gradient_mode: u32,       // one of GRADIENT_*
    fill_end:      vec4<f32>,
};

// Same values as in quad.odin.
const GRADIENT_NONE: u32 = 0u;
const GRADIENT_VERTICAL: u32 = 1u;
const GRADIENT_HORIZONTAL: u32 = 2u;

@group(0) @binding(0) var<storage, read> instances: array<Quad_Instance>;

struct Vertex_Output {
    @builtin(position) position: vec4<f32>,
    @location(0) local_pos: vec2<f32>, // before the rotation, in the frame of rect
    @location(1) @interpolate(flat) instance: u32,
    @location(2) screen_pos: vec2<f32>, // after the rotation, in the frame of clip_rect
};

// Coverage reaches half a pixel past the edge; one pixel keeps those pixel centres inside.
const AA_MARGIN: f32 = 1.0;

const BEVEL_WIDTH: f32 = 1.0; // physical pixels

var<private> corners: array<vec2<f32>, 6> = array<vec2<f32>, 6>(
    vec2<f32>(0.0, 0.0), vec2<f32>(1.0, 0.0), vec2<f32>(0.0, 1.0),
    vec2<f32>(0.0, 1.0), vec2<f32>(1.0, 0.0), vec2<f32>(1.0, 1.0),
);

@vertex
fn vs_main(@builtin(vertex_index) vid: u32, @builtin(instance_index) iid: u32) -> Vertex_Output {
    let rect = instances[iid].rect;
    let screen = instances[iid].screen_size;
    let local_pos = rect.xy - AA_MARGIN + corners[vid % 6u] * (rect.zw + 2.0 * AA_MARGIN);

    // Skipped at 0: subtracting and adding the pivot would round.
    var screen_pos = local_pos;
    let rotation = instances[iid].rotation;
    if (rotation != 0.0) {
        screen_pos = rotate(local_pos, instances[iid].pivot, rotation);
    }

    var out: Vertex_Output;
    out.position = vec4<f32>(screen_pos.x / screen.x * 2.0 - 1.0, 1.0 - screen_pos.y / screen.y * 2.0, 0.0, 1.0);
    out.local_pos = local_pos;
    out.instance = iid;
    out.screen_pos = screen_pos;
    return out;
}

// p turned around pivot by angle radians: clockwise, as y points down. Lengths are kept, so
// a distance in the frame of rect is still in screen pixels and coverage needs no scaling.
fn rotate(p: vec2<f32>, pivot: vec2<f32>, angle: f32) -> vec2<f32> {
    let c = cos(angle);
    let s = sin(angle);
    let d = p - pivot;
    return pivot + vec2<f32>(d.x * c - d.y * s, d.x * s + d.y * c);
}

// Exact signed distance to a box with a radius per corner: Inigo Quilez, "Rounded Box - exact",
// https://iquilezles.org/articles/distfunctions2d/
//
//   float sdRoundedBox( in vec2 p, in vec2 b, in vec4 r )
//   {
//       r.xy = (p.x>0.0)?r.xy : r.zw;
//       r.x  = (p.y>0.0)?r.x  : r.y;
//       vec2 q = abs(p)-b+r.x;
//       return min(max(q.x,q.y),0.0) + length(max(q,0.0)) - r.x;
//   }
//
// Two differences: r is in CSS corner order with y down, and each radius is limited to half
// the shorter side, past which the formula is no distance.
fn sd_rounded_box(p: vec2<f32>, b: vec2<f32>, r: vec4<f32>) -> f32 {
    let radius = corner_radius(p, b, r);
    let q = abs(p) - b + radius;
    return min(max(q.x, q.y), 0.0) + length(max(q, vec2<f32>(0.0))) - radius;
}

// Radius of the corner in p's quadrant.
fn corner_radius(p: vec2<f32>, b: vec2<f32>, r: vec4<f32>) -> f32 {
    let side = select(r.xw, r.yz, p.x > 0.0); // (top, bottom) of the left or the right side
    return min(select(side.x, side.y, p.y > 0.0), min(b.x, b.y));
}

// Unit outward normal of the same box: the gradient of sd_rounded_box. Around a corner it is
// the direction from the corner's centre, elsewhere the axis of the nearest side.
fn rounded_box_normal(p: vec2<f32>, b: vec2<f32>, r: vec4<f32>) -> vec2<f32> {
    let q = abs(p) - b + corner_radius(p, b, r);
    let facing = select(vec2<f32>(-1.0), vec2<f32>(1.0), p > vec2<f32>(0.0));
    if (min(q.x, q.y) > 0.0) {
        return normalize(q) * facing;
    }
    return select(vec2<f32>(0.0, facing.y), vec2<f32>(facing.x, 0.0), q.x > q.y);
}

fn rect_distance(pixel: vec2<f32>, rect: vec4<f32>, radii: vec4<f32>) -> f32 {
    let half_size = rect.zw * 0.5;
    return sd_rounded_box(pixel - rect.xy - half_size, half_size, radii);
}

// Share of a pixel inside an edge at signed distance d from its centre: a one pixel wide ramp.
fn coverage(d: f32) -> f32 {
    return clamp(0.5 - d, 0.0, 1.0);
}

// The fill at local_pos. Both stops are premultiplied, so their mix is too. The clamp covers
// the antialiasing margin around rect.
fn fill_at(local_pos: vec2<f32>, quad: Quad_Instance) -> vec4<f32> {
    let from_corner = local_pos - quad.rect.xy;
    if (quad.gradient_mode == GRADIENT_VERTICAL) {
        let t = clamp(from_corner.y / max(quad.rect.w, 1e-6), 0.0, 1.0);
        return mix(quad.fill, quad.fill_end, t);
    }
    if (quad.gradient_mode == GRADIENT_HORIZONTAL) {
        let t = clamp(from_corner.x / max(quad.rect.z, 1e-6), 0.0, 1.0);
        return mix(quad.fill, quad.fill_end, t);
    }
    return quad.fill; // GRADIENT_NONE
}

@fragment
fn fs_main(in: Vertex_Output) -> @location(0) vec4<f32> {
    let quad = instances[in.instance];
    let d = rect_distance(in.local_pos, quad.rect, quad.radii);

    var clip = 1.0;
    if (quad.clip_rect.z > 0.0 && quad.clip_rect.w > 0.0) {
        clip = coverage(rect_distance(in.screen_pos, quad.clip_rect, vec4<f32>(quad.clip_radius)));
    }

    // Intersection is the smaller coverage (the larger distance), not the product: a quad
    // that fills its clip exactly must not have its shared edge faded twice.
    let outer = min(coverage(d), clip);
    let inner = min(coverage(d + quad.border_width), clip); // the edge moved inwards by the border
    let ring = outer - inner;

    // Border "over" fill, with the fill also under a translucent border:
    //   ring * (border + fill * (1 - border.a)) + inner * fill
    // Weighting by area keeps the fill from bleeding through the antialiased outer edge.
    let fill = fill_at(in.local_pos, quad);
    let face = quad.border_color * ring + fill * (outer - quad.border_color.a * ring);

    if (max(quad.top_highlight.a, quad.bottom_shade.a) <= 0.0) {
        return face;
    }
    let rim = outer - min(coverage(d + BEVEL_WIDTH), clip);
    if (rim <= 0.0) {
        return face;
    }
    let half_size = quad.rect.zw * 0.5;
    let n = rounded_box_normal(in.local_pos - quad.rect.xy - half_size, half_size, quad.radii);
    let bevel = quad.top_highlight * max(-n.y, 0.0) + quad.bottom_shade * max(n.y, 0.0);
    // Bevel "over" face. The rim lies inside outer, so it hides rim / outer of what the face
    // covers in this pixel; outer >= rim > 0.
    return bevel * rim + face * (1.0 - bevel.a * rim / outer);
}

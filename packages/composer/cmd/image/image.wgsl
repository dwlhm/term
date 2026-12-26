// Pictures with rounded corners and a rounded clip. Texels are premultiplied and stay so:
// coverage and opacity scale all four channels, and the blend state does the "over".

// Image_Instance in image.odin.
struct Image_Instance {
    rect:        vec4<f32>, // x, y, w, h in physical pixels
    uv:          vec4<f32>, // u0, v0 at the rect's top left; u1, v1 at its bottom right
    radii:       vec4<f32>, // top left, top right, bottom right, bottom left
    clip_rect:   vec4<f32>, // x, y, w, h; no clip when w or h <= 0
    screen_size: vec2<f32>,
    clip_radius: f32,
    opacity:     f32,
    pivot:       vec2<f32>, // screen point the picture rotates around
    rotation:    f32,       // radians, clockwise on screen (y points down)
    _pad:        f32,
};

@group(0) @binding(0) var<storage, read> instances: array<Image_Instance>;
@group(1) @binding(0) var image_texture: texture_2d<f32>;
@group(1) @binding(1) var image_sampler: sampler;

// Room for the anti-aliased edge, which reaches half a pixel out of the rect.
const EDGE_PAD: f32 = 1.0;

struct Vertex_Output {
    @builtin(position) position: vec4<f32>,
    @location(0) local_pos: vec2<f32>,  // before rotation: for the picture and its corners
    @location(1) screen_pos: vec2<f32>, // after rotation: for the clip
    @location(2) @interpolate(flat) instance: u32,
};

var<private> quad_corners: array<vec2<f32>, 6> = array<vec2<f32>, 6>(
    vec2<f32>(0.0, 0.0), vec2<f32>(1.0, 0.0), vec2<f32>(0.0, 1.0),
    vec2<f32>(0.0, 1.0), vec2<f32>(1.0, 0.0), vec2<f32>(1.0, 1.0),
);

@vertex
fn vs_main(@builtin(vertex_index) vid: u32, @builtin(instance_index) iid: u32) -> Vertex_Output {
    let rect = instances[iid].rect;
    let screen = instances[iid].screen_size;
    let rotation = instances[iid].rotation;
    let local_pos = rect.xy - EDGE_PAD + quad_corners[vid % 6u] * (rect.zw + 2.0 * EDGE_PAD);

    // Unrotated pictures skip the maths: cos and sin are approximate in WGSL, even at 0.
    var screen_pos = local_pos;
    if (rotation != 0.0) {
        let pivot = instances[iid].pivot;
        let d = local_pos - pivot;
        let c = cos(rotation);
        let s = sin(rotation);
        screen_pos = pivot + vec2<f32>(d.x * c - d.y * s, d.x * s + d.y * c);
    }

    var out: Vertex_Output;
    out.position = vec4<f32>(screen_pos.x / screen.x * 2.0 - 1.0, 1.0 - screen_pos.y / screen.y * 2.0, 0.0, 1.0);
    out.local_pos = local_pos;
    out.screen_pos = screen_pos;
    out.instance = iid;
    return out;
}

// Exact signed distance to a rounded box centred on the origin (Inigo Quilez, sdRoundedBox).
// y points down here. Exact while no radius exceeds half the shorter side; image_push sees to it.
fn sd_rounded_box(p: vec2<f32>, half_size: vec2<f32>, radii: vec4<f32>) -> f32 {
    let side = select(radii.xw, radii.yz, p.x > 0.0); // (top, bottom) of p's side
    let r = select(side.x, side.y, p.y > 0.0);
    let q = abs(p) - half_size + r;
    return min(max(q.x, q.y), 0.0) + length(max(q, vec2<f32>(0.0))) - r;
}

fn box_coverage(pixel: vec2<f32>, rect: vec4<f32>, radii: vec4<f32>) -> f32 {
    let half_size = rect.zw * 0.5;
    return clamp(0.5 - sd_rounded_box(pixel - rect.xy - half_size, half_size, radii), 0.0, 1.0);
}

// Keeps the linear filter inside the uv rect, so a part of a picture never shows its neighbours.
fn clamp_to_uv_rect(at: vec2<f32>, uv: vec4<f32>) -> vec2<f32> {
    let half_texel = 0.5 / vec2<f32>(textureDimensions(image_texture));
    let middle = (uv.xy + uv.zw) * 0.5;
    let low = min(min(uv.xy, uv.zw) + half_texel, middle);
    let high = max(max(uv.xy, uv.zw) - half_texel, middle);
    return clamp(at, low, high);
}

@fragment
fn fs_main(in: Vertex_Output) -> @location(0) vec4<f32> {
    let inst = instances[in.instance];

    // Intersection is the smaller coverage (matching quad.wgsl), so an image filling its
    // rounded clip has no double-faded seam along the shared edge.
    var coverage = box_coverage(in.local_pos, inst.rect, inst.radii);
    if (inst.clip_rect.z > 0.0 && inst.clip_rect.w > 0.0) {
        coverage = min(coverage, box_coverage(in.screen_pos, inst.clip_rect, vec4<f32>(inst.clip_radius)));
    }

    let at = mix(inst.uv.xy, inst.uv.zw, (in.local_pos - inst.rect.xy) / inst.rect.zw);
    let texel = textureSampleLevel(image_texture, image_sampler, clamp_to_uv_rect(at, inst.uv), 0.0);
    return texel * (coverage * inst.opacity);
}

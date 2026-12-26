// Glyph quads: R8 coverage tinted by the text colour (fs_mono) and premultiplied
// colour bitmaps (fs_color). Both return premultiplied colour.

struct Globals {
    screen_size: vec2<f32>,
    _pad: vec2<f32>,
};

// Sprite_Instance in sprite.odin.
struct Sprite {
    rect: vec4<f32>,      // x, y, w, h in physical pixels
    uv: vec4<f32>,        // x, y, w, h in atlas texels
    color: vec4<f32>,     // premultiplied
    clip_rect: vec4<f32>, // x, y, w, h in physical pixels; w or h <= 0: no clip
    clip_radius: f32,
    rotation: f32,        // radians, clockwise
    pivot: vec2<f32>,     // physical pixels, y down
};

@group(0) @binding(0) var<storage, read> sprites: array<Sprite>;
@group(0) @binding(1) var<uniform> globals: Globals;
@group(0) @binding(2) var atlas: texture_2d<f32>;
@group(0) @binding(3) var atlas_sampler: sampler;

struct VertexOutput {
    @builtin(position) position: vec4<f32>,
    @location(0) screen_pos: vec2<f32>, // after the rotation, in the frame of clip_rect
    @location(1) texel: vec2<f32>,
    @location(2) @interpolate(flat) uv: vec4<f32>,
    @location(3) @interpolate(flat) footprint: vec2<f32>, // atlas texels per screen pixel
    @location(4) @interpolate(flat) color: vec4<f32>,
    @location(5) @interpolate(flat) clip_rect: vec4<f32>,
    @location(6) @interpolate(flat) clip_radius: f32,
};

var<private> quad_corners: array<vec2<f32>, 6> = array<vec2<f32>, 6>(
    vec2<f32>(0.0, 0.0), vec2<f32>(1.0, 0.0), vec2<f32>(0.0, 1.0),
    vec2<f32>(0.0, 1.0), vec2<f32>(1.0, 0.0), vec2<f32>(1.0, 1.0),
);

@vertex
fn vs_main(@builtin(vertex_index) vid: u32, @builtin(instance_index) iid: u32) -> VertexOutput {
    let s = sprites[iid];
    // One pixel more on each side: a scaled bitmap's edge can cover part of a pixel
    // whose centre lies outside rect.
    let local_pos = s.rect.xy - 1.0 + quad_corners[vid % 6u] * (s.rect.zw + 2.0);

    // Skipped at 0: subtracting and adding the pivot would round.
    var screen_pos = local_pos;
    if (s.rotation != 0.0) {
        screen_pos = rotate(local_pos, s.pivot, s.rotation);
    }
    let ndc = screen_pos / globals.screen_size * 2.0 - 1.0;

    var out: VertexOutput;
    out.position = vec4<f32>(ndc.x, -ndc.y, 0.0, 1.0);
    out.screen_pos = screen_pos;
    out.footprint = s.uv.zw / s.rect.zw;
    out.texel = s.uv.xy + (local_pos - s.rect.xy) * out.footprint;
    out.uv = s.uv;
    out.color = s.color;
    out.clip_rect = s.clip_rect;
    out.clip_radius = s.clip_radius;
    return out;
}

// p turned around pivot by angle radians: clockwise, as y points down.
fn rotate(p: vec2<f32>, pivot: vec2<f32>, angle: f32) -> vec2<f32> {
    let c = cos(angle);
    let s = sin(angle);
    let d = p - pivot;
    return pivot + vec2<f32>(d.x * c - d.y * s, d.x * s + d.y * c);
}

// Coverage of the rounded clip rectangle: its signed distance through a one-pixel box
// filter, which is the exact pixel coverage of an axis-aligned edge.
fn clip_coverage(pixel: vec2<f32>, rect: vec4<f32>, radius: f32) -> f32 {
    if (rect.z <= 0.0 || rect.w <= 0.0) {
        return 1.0;
    }
    let half_size = rect.zw * 0.5;
    let r = clamp(radius, 0.0, min(half_size.x, half_size.y));
    let q = abs(pixel - rect.xy - half_size) - half_size + r;
    let d = length(max(q, vec2<f32>(0.0))) + min(max(q.x, q.y), 0.0) - r;
    return clamp(0.5 - d, 0.0, 1.0);
}

const MAX_TAPS: f32 = 8.0;

// The mean of the bitmap over the pixel's footprint. Reducing a fixed-strike bitmap
// needs a low-pass filter before resampling (sampling theorem); a box one pixel wide is
// the pixel-coverage filter. At 1:1 it is one tap on a texel centre: the exact texel.
// Taps stop at the centre of the transparent padding texel, so neighbours never bleed in.
fn sample_atlas(in: VertexOutput) -> vec4<f32> {
    let lo = in.uv.xy - 0.5;
    let hi = in.uv.xy + in.uv.zw + 0.5;
    let size = vec2<f32>(textureDimensions(atlas));
    let taps = clamp(ceil(in.footprint), vec2<f32>(1.0), vec2<f32>(MAX_TAPS));
    var sum = vec4<f32>(0.0);
    for (var j = 0.0; j < taps.y; j += 1.0) {
        for (var i = 0.0; i < taps.x; i += 1.0) {
            let offset = ((vec2<f32>(i, j) + 0.5) / taps - 0.5) * in.footprint;
            let at = clamp(in.texel + offset, lo, hi);
            sum += textureSampleLevel(atlas, atlas_sampler, at / size, 0.0);
        }
    }
    return sum / (taps.x * taps.y);
}

@fragment
fn fs_mono(in: VertexOutput) -> @location(0) vec4<f32> {
    return in.color * (sample_atlas(in).r * clip_coverage(in.screen_pos, in.clip_rect, in.clip_radius));
}

// A colour glyph keeps its own colours; the text colour gives it only its opacity.
@fragment
fn fs_color(in: VertexOutput) -> @location(0) vec4<f32> {
    return sample_atlas(in) * (in.color.a * clip_coverage(in.screen_pos, in.clip_rect, in.clip_radius));
}

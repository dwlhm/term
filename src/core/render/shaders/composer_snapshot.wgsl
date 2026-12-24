// Downscaling copy of one rect of a layer texture into a snapshot texture.
// One bilinear tap would skip source pixels once the scale passes 2:1 and break
// up thin glyph strokes, so each target pixel averages TAPS x TAPS taps spread
// over the source area it covers.

struct Snapshot_Uniforms {
    src_uv_pos:  vec2<f32>,
    src_uv_size: vec2<f32>,
    dst_size:    vec2<f32>,
    pad:         vec2<f32>,
};

@group(0) @binding(0) var<uniform> uniforms: Snapshot_Uniforms;
@group(0) @binding(1) var src_texture: texture_2d<f32>;
@group(0) @binding(2) var src_sampler: sampler;

const TAPS: i32 = 4;

// One triangle that covers the whole target.
@vertex
fn vs_main(@builtin(vertex_index) vid: u32) -> @builtin(position) vec4<f32> {
    let x = f32(i32(vid & 1u) * 4 - 1);
    let y = f32(i32(vid >> 1u) * 4 - 1);
    return vec4<f32>(x, y, 0.0, 1.0);
}

@fragment
fn fs_main(@builtin(position) pos: vec4<f32>) -> @location(0) vec4<f32> {
    let pixel = floor(pos.xy);
    // Half a source pixel inside the rect: a linear tap must not blend in what lies outside.
    let half_px = 0.5 / vec2<f32>(textureDimensions(src_texture));
    let uv_min = uniforms.src_uv_pos + half_px;
    let uv_max = max(uv_min, uniforms.src_uv_pos + uniforms.src_uv_size - half_px);
    var sum = vec4<f32>(0.0);
    for (var j = 0; j < TAPS; j++) {
        for (var i = 0; i < TAPS; i++) {
            let tap = (vec2<f32>(f32(i), f32(j)) + 0.5) / f32(TAPS);
            let uv = uniforms.src_uv_pos + (pixel + tap) / uniforms.dst_size * uniforms.src_uv_size;
            sum += textureSampleLevel(src_texture, src_sampler, clamp(uv, uv_min, uv_max), 0.0);
        }
    }
    return sum / f32(TAPS * TAPS);
}

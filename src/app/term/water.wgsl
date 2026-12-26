// Lit slopes of a water surface, drawn over the pane as premultiplied colour.
//
// The waves are solved on the CPU (water_pass.odin): each one arrives as its slope dh/dr,
// sampled over the distance r from its centre. Linear waves superpose, so the slope of the
// surface is the sum of theirs, and its normal follows without finite differences.

const MAX_WAVES: u32 = 32u;
const SLOPE_SAMPLES: u32 = 512u;
const SLOPE_COUNT: u32 = 16384u; // MAX_WAVES * SLOPE_SAMPLES

struct Water_Wave {
    center: vec2<f32>,
    reach:  f32, // the wave is flat from this distance on
    pad:    f32,
};

// Byte for byte Water_Frame in water_pass.odin. The clip is flattened: a nested WGSL struct
// would be padded to 32 bytes.
struct Water_Frame {
    rect:        vec4<f32>, // x, y, w, h
    clip_rect:   vec4<f32>,
    clip_radius: f32,
    opacity:     f32,
    screen_size: vec2<f32>,
    wave_count:  u32,
    sample_step: f32, // distance between two slope samples
    pad:         vec2<f32>,
    waves:       array<Water_Wave, MAX_WAVES>,
    slopes:      array<f32, SLOPE_COUNT>, // SLOPE_SAMPLES per wave
};

@group(0) @binding(0) var<storage, read> frame: Water_Frame;

struct Vertex_Output {
    @builtin(position) position: vec4<f32>,
    @location(0) pixel: vec2<f32>,
};

var<private> corners: array<vec2<f32>, 6> = array<vec2<f32>, 6>(
    vec2<f32>(0.0, 0.0), vec2<f32>(1.0, 0.0), vec2<f32>(0.0, 1.0),
    vec2<f32>(0.0, 1.0), vec2<f32>(1.0, 0.0), vec2<f32>(1.0, 1.0),
);

@vertex
fn vs_main(@builtin(vertex_index) vid: u32) -> Vertex_Output {
    let pixel = frame.rect.xy + corners[vid % 6u] * frame.rect.zw;
    let ndc = pixel / frame.screen_size * 2.0 - 1.0;

    var out: Vertex_Output;
    out.position = vec4<f32>(ndc.x, -ndc.y, 0.0, 1.0);
    out.pixel = pixel;
    return out;
}

// Gradient of the surface height at a pixel. Each wave depends on r alone, so its gradient
// is dh/dr along the unit vector away from its centre.
fn surface_gradient(pixel: vec2<f32>) -> vec2<f32> {
    var gradient = vec2<f32>(0.0);
    for (var i = 0u; i < min(frame.wave_count, MAX_WAVES); i += 1u) {
        let wave = frame.waves[i];
        let delta = pixel - wave.center;
        let r = length(delta);
        if (r >= wave.reach || r <= 0.0) { continue; } // at the centre the slope is 0

        let at = r / frame.sample_step;
        let j = min(u32(at), SLOPE_SAMPLES - 2u);
        let first = i * SLOPE_SAMPLES + j;
        let slope = mix(frame.slopes[first], frame.slopes[first + 1u], at - f32(j));
        gradient += delta * (slope / r);
    }
    return gradient;
}

// Refractive index of water for visible light.
const WATER_INDEX: f32 = 1.333;

// Share of unpolarised light that water reflects, by the Fresnel equations: Pharr, Jakob,
// Humphreys, "Physically Based Rendering" 4th ed., section 9.3,
// https://pbr-book.org/4ed/Reflection_Models/Specular_Reflection_and_Transmission
fn fresnel(cos_i: f32) -> f32 {
    let sin2_t = (1.0 - cos_i * cos_i) / (WATER_INDEX * WATER_INDEX); // Snell's law
    let cos_t = sqrt(1.0 - sin2_t);
    let parallel = (WATER_INDEX * cos_i - cos_t) / (WATER_INDEX * cos_i + cos_t);
    let perpendicular = (cos_i - WATER_INDEX * cos_t) / (cos_i + WATER_INDEX * cos_t);
    return 0.5 * (parallel * parallel + perpendicular * perpendicular);
}

// Design values: the scene the water mirrors. Radiance 1 is display white. x points right,
// y down, z at the viewer. A ring glints where it leans towards a light, so there are two
// opposite ones: top left and bottom right.
const SKY: vec3<f32> = vec3<f32>(0.55, 0.75, 1.0);
const KEY_DIRECTION: vec3<f32> = vec3<f32>(-0.424, -0.566, 0.707);
const KEY_RADIANCE: vec3<f32> = vec3<f32>(34.0, 38.0, 42.0);
const FILL_DIRECTION: vec3<f32> = vec3<f32>(0.424, 0.566, 0.707);
const FILL_RADIANCE: vec3<f32> = vec3<f32>(12.0, 15.0, 18.0);
const LIGHT_SHARPNESS: f32 = 14.0; // larger is a smaller light

// A light with a soft edge: the von Mises-Fisher lobe exp(k (cos(angle) - 1)).
fn light(direction: vec3<f32>, center: vec3<f32>) -> f32 {
    return exp(LIGHT_SHARPNESS * (dot(direction, center) - 1.0));
}

// Light a surface with this normal mirrors to a viewer straight above it.
fn reflected(normal: vec3<f32>) -> vec3<f32> {
    let view = vec3<f32>(0.0, 0.0, 1.0);
    let mirrored = 2.0 * normal.z * normal - view; // law of reflection, eq. (9.1) of the book above
    let scene = SKY
        + KEY_RADIANCE * light(mirrored, KEY_DIRECTION)
        + FILL_RADIANCE * light(mirrored, FILL_DIRECTION);
    return fresnel(normal.z) * scene;
}

// Exact signed distance to a rounded box: Inigo Quilez,
// https://iquilezles.org/articles/distfunctions2d/ ; the radius is limited to half the
// shorter side, past which the formula is no distance.
fn clip_coverage(pixel: vec2<f32>) -> f32 {
    let half_size = frame.clip_rect.zw * 0.5;
    if (half_size.x <= 0.0 || half_size.y <= 0.0) { return 1.0; }
    let radius = min(frame.clip_radius, min(half_size.x, half_size.y));
    let q = abs(pixel - frame.clip_rect.xy - half_size) - half_size + radius;
    let d = min(max(q.x, q.y), 0.0) + length(max(q, vec2<f32>(0.0))) - radius;
    return clamp(0.5 - d, 0.0, 1.0);
}

@fragment
fn fs_main(in: Vertex_Output) -> @location(0) vec4<f32> {
    let gradient = surface_gradient(in.pixel);
    let normal = normalize(vec3<f32>(-gradient, 1.0));
    let flat_normal = vec3<f32>(0.0, 0.0, 1.0);

    // Only what the waves add to still water is drawn, so still water is invisible.
    let glow = clamp(reflected(normal) - reflected(flat_normal), vec3<f32>(0.0), vec3<f32>(1.0));
    // Water hides the share of the pane it reflects. Alpha is at least the brightest
    // channel, which keeps the colour premultiplied.
    let hidden = fresnel(normal.z) - fresnel(1.0);
    let alpha = clamp(max(hidden, max(glow.r, max(glow.g, glow.b))), 0.0, 1.0);
    return vec4<f32>(glow, alpha) * (frame.opacity * clip_coverage(in.pixel));
}

package term

// Ripples of drops falling on water: linear gravity-capillary waves, drawn as one quad.
//
// Sources
// - Lamb, "Hydrodynamics", 6th ed. (1932), https://archive.org/details/dli.ernet.3284
//   Art. 236: group velocity U = d(omega)/dk.
//   Art. 255: waves spreading from the origin, as an integral of J0(kr) over k.
//   Art. 267: waves under gravity and capillarity, omega^2 = g k + (T/rho) k^3.
//   Art. 348: viscosity damps the amplitude, da/dt = -2 nu k^2 a.
// - NIST DLMF, https://dlmf.nist.gov/10 : Bessel functions, equations named below.
//
// Solution
// A drop hits still water with a pressure impulse I(r) = I0 exp(-r^2 / 2a^2). On a disk of
// radius R the impulse is a Fourier-Bessel series (DLMF 10.23.18-19) of modes J0(k_n r) with
// J0(k_n R) = 0, and each mode is a free wave of its own:
//
//   h(r, t) = -sum_n C_n (k_n / omega_n) sin(omega_n t) exp(-2 nu k_n^2 t) J0(k_n r)
//   C_n     = (I0 / rho) 2 a^2 exp(-k_n^2 a^2 / 2) / (R J1(k_n R))^2    (DLMF 10.22.51)
//
// R is so large that no visible wave reaches it in the longest life of a splash. Shading
// needs only the slope: J0' = -J1 (DLMF 10.6.3) gives dh/dr term by term. The CPU sums it
// for every splash once per frame; the shader interpolates it (water.wgsl).

import "base:runtime"
import "core:math"
import contract "../../../packages/composer/backend"
import "../../../packages/composer/cmd/prim"

WATER_WGSL :: #load("water.wgsl")

when ODIN_OS == .Darwin {
	foreign import libm "system:System.framework"
} else {
	foreign import libm "system:m"
}

@(default_calling_convention = "c", private = "file")
foreign libm {
	j0 :: proc(x: f64) -> f64 ---
	j1 :: proc(x: f64) -> f64 ---
}

// Samples of one wave's slope between its centre and Water_Pass.radius.
WATER_SLOPE_SAMPLES :: 512

// The shortest wave then spans over 5 samples.
@(private = "file")
WATER_MAX_MODES :: 192

// The impulse makes waves of every length, but the slope is weak outside of
// LOW / a < k < HIGH / a. Modes past HIGH are left out; LOW sets how fast the front runs.
@(private = "file")
WATER_BAND_LOW :: 0.15
@(private = "file")
WATER_BAND_HIGH :: 3.7

// Half-width of the impulse in drop radii: exp(-r^2 / 2a^2) is nothing past it.
@(private = "file")
WATER_IMPULSE_EXTENT :: 8.0

// Design value: a splash fades out over this last share of its life.
@(private = "file")
WATER_FADE_SHARE :: 0.5

@(private = "file")
WATER_VERTICES :: 6

// Water_Config describes the water in SI units and how it is shown.
Water_Config :: struct {
	gravity:          f64, // m/s^2
	surface_tension:  f64, // surface tension over density, m^3/s^2
	viscosity:        f64, // kinematic, m^2/s
	drop_radius:      f64, // m; also the width a of the impulse
	drop_speed:       f64, // m/s at impact, for a splash of strength 1
	pixels_per_meter: f64, // physical pixels
	time_scale:       f64, // seconds of water per second on screen; below 1 is slow motion
	max_lifetime:     f64, // seconds on screen; no splash may live longer
}

// WATER_CONFIG_DEFAULT is for a display scale of 1. The water is that of Lamb: gravity and
// tension from Art. 267 (g = 981, T = 74 in CGS units: the slowest wave is 1.73 cm long and
// runs at 23.2 cm/s), viscosity from Art. 348 (a wave of length L cm decays in 0.712 L^2 s).
// The drop, the scale and the slow motion are design values.
WATER_CONFIG_DEFAULT :: Water_Config {
	gravity          = 9.81,
	surface_tension  = 7.4e-5,
	viscosity        = 1.78e-6,
	drop_radius      = 0.0035,
	drop_speed       = 2.0,
	pixels_per_meter = 110.0 / 0.0254, // 110 pixels per inch: life size on a laptop display
	time_scale       = 0.4,
	max_lifetime     = DROP_IMPACT_LIFETIME,
}

// Water_Medium is the water in physical pixels and seconds on screen.
Water_Medium :: struct {
	gravity:         f64, // px/s^2
	surface_tension: f64, // px^3/s^2
	viscosity:       f64, // px^2/s
}

water_medium :: proc "contextless" (cfg: Water_Config) -> Water_Medium {
	ppm, rate := cfg.pixels_per_meter, cfg.time_scale
	return {
		gravity         = cfg.gravity * ppm * rate * rate,
		surface_tension = cfg.surface_tension * ppm * ppm * ppm * rate * rate,
		viscosity       = cfg.viscosity * ppm * ppm * rate,
	}
}

// water_omega is the dispersion relation omega(k) = sqrt(g k + (T/rho) k^3) of deep water.
water_omega :: proc "contextless" (m: Water_Medium, k: f64) -> f64 {
	return math.sqrt(k * (m.gravity + m.surface_tension * k * k))
}

// water_group_velocity is d(omega)/dk, the speed of a group of waves around k > 0.
water_group_velocity :: proc "contextless" (m: Water_Medium, k: f64) -> f64 {
	return (m.gravity + 3 * m.surface_tension * k * k) / (2 * water_omega(m, k))
}

// Water_Wave is one splash on the GPU.
Water_Wave :: struct #align (16) {
	center: [2]f32,
	reach:  f32, // the wave is flat from this distance on
	_pad:   f32,
}
#assert(size_of(Water_Wave) == 16)

// Water_Frame is the storage buffer, byte for byte Water_Frame in water.wgsl. The slopes come
// last so that only those of live waves are uploaded.
Water_Frame :: struct #align (16) {
	rect:        [4]f32, // the part of the surface the waves reach
	clip:        prim.Clip,
	opacity:     f32,
	screen_size: [2]f32,
	wave_count:  u32,
	sample_step: f32,
	_pad:        [2]f32,
	waves:       [MAX_WATER_SPLASHES]Water_Wave,
	slopes:      [MAX_WATER_SPLASHES][WATER_SLOPE_SAMPLES]f32,
}
#assert(align_of(Water_Frame) == 16)
#assert(offset_of(Water_Frame, clip) == 16)
#assert(offset_of(prim.Clip, radius) == 16)
#assert(offset_of(Water_Frame, opacity) == 36)
#assert(offset_of(Water_Frame, screen_size) == 40)
#assert(offset_of(Water_Frame, wave_count) == 48)
#assert(offset_of(Water_Frame, sample_step) == 52)
#assert(offset_of(Water_Frame, waves) == 64)
#assert(offset_of(Water_Frame, slopes) == 576)
#assert(size_of(Water_Frame) == 576 + MAX_WATER_SPLASHES * WATER_SLOPE_SAMPLES * size_of(f32))

// Water_Mode is one term of the series.
Water_Mode :: struct {
	omega:  f64,
	decay:  f64, // 2 nu k^2
	weight: f64, // C_n k_n^2 / omega_n: slope for a splash of strength 1
}

Water_Pass :: struct {
	device:        contract.Gpu_Device,
	queue:         contract.Gpu_Queue,
	shader_module: contract.Gpu_ShaderModule,
	pipeline:      contract.Gpu_RenderPipeline,
	bind_layout:   contract.Gpu_BindGroupLayout,
	buffer:        contract.Gpu_Buffer,
	bind_group:    contract.Gpu_BindGroup,
	frame:         ^Water_Frame,
	modes:         []Water_Mode,
	shapes:        [][WATER_SLOPE_SAMPLES]f32, // J1(k_n r) of every mode at every sample
	radius:        f64, // R, px
	front_speed:   f64, // px/s
	drop_radius:   f64, // px
	max_lifetime:  f64,
	allocator:     runtime.Allocator,
	available:     bool,
}

// Water_Surface is where the waves are seen, in physical pixels with y down.
Water_Surface :: struct {
	rect:        [4]f32, // x, y, w, h
	clip:        prim.Clip,
	screen_size: [2]f32,
	opacity:     f32, // 0 to 1
}

// water_pass_init overwrites p: destroy a live pass first. On false, p holds nothing. It
// computes some 70 000 Bessel functions, so call it once, not per effect.
water_pass_init :: proc(
	p: ^Water_Pass,
	device: contract.Gpu_Device,
	queue: contract.Gpu_Queue,
	format: contract.Gpu_Format,
	cfg := WATER_CONFIG_DEFAULT,
	allocator := context.allocator,
) -> bool {
	if p == nil do return false
	p^ = {}
	if rawptr(device) == nil || rawptr(queue) == nil || format == .Undefined do return false
	if !_water_config_is_valid(cfg) do return false
	if contract.create_shader_module == nil do return false // no driver bound

	p.device = device
	p.queue = queue
	p.allocator = allocator
	if !_water_solve_modes(p, cfg) || !_water_create_resources(p, format) {
		water_pass_destroy(p)
		return false
	}
	p.available = true
	return true
}

water_pass_destroy :: proc(p: ^Water_Pass) {
	if p == nil do return
	if rawptr(p.bind_group) != nil do contract.destroy_bind_group(p.bind_group)
	if rawptr(p.buffer) != nil do contract.destroy_buffer(p.buffer)
	if rawptr(p.bind_layout) != nil do contract.destroy_bind_group_layout(p.bind_layout)
	if rawptr(p.pipeline) != nil do contract.destroy_render_pipeline(p.pipeline)
	if rawptr(p.shader_module) != nil do contract.destroy_shader_module(p.shader_module)
	if p.frame != nil do free(p.frame, p.allocator)
	delete(p.modes, p.allocator)
	delete(p.shapes, p.allocator)
	p^ = {}
}

// water_pass_upload solves the live splashes and uploads them. Call it once per submit,
// before the render pass. Splashes that are inactive or over are skipped. On an error
// water_pass_draw has nothing to draw.
@(require_results)
water_pass_upload :: proc(p: ^Water_Pass, surface: Water_Surface, splashes: []Water_Splash_3D) -> prim.Push_Error {
	if p == nil do return .Invalid_Args
	if !p.available do return .Backend_Unavailable
	f := p.frame
	f.wave_count = 0
	if !_water_surface_is_valid(surface) do return .Invalid_Args

	count := 0
	lo := [2]f32{max(f32), max(f32)}
	hi := -lo
	for s in splashes {
		if !s.active do continue
		if !_water_splash_is_valid(p, s) do return .Invalid_Args
		if s.time >= s.max_t do continue
		if count >= MAX_WATER_SPLASHES do return .Full

		center := [2]f32{s.x, s.y}
		reach := water_slope_profile(p, f64(s.time), f64(s.strength) * _water_fade(s), &f.slopes[count])
		f.waves[count] = {center = center, reach = reach}
		for axis in 0 ..< 2 {
			lo[axis] = min(lo[axis], center[axis] - reach)
			hi[axis] = max(hi[axis], center[axis] + reach)
		}
		count += 1
	}

	// Whole pixels, so that neighbouring samples stay on pixel centres.
	for axis in 0 ..< 2 {
		start, size := surface.rect[axis], surface.rect[axis + 2]
		lo[axis] = max(math.floor(lo[axis]), start)
		hi[axis] = min(math.ceil(hi[axis]), start + size)
	}
	if count == 0 || lo.x >= hi.x || lo.y >= hi.y || surface.opacity == 0 do return .None

	f.rect = {lo.x, lo.y, hi.x - lo.x, hi.y - lo.y}
	f.clip = surface.clip
	f.opacity = surface.opacity
	f.screen_size = surface.screen_size
	f.wave_count = u32(count)
	used := offset_of(Water_Frame, slopes) + uintptr(count) * size_of(f.slopes[0])
	contract.write_buffer(p.queue, p.buffer, 0, f, u64(used))
	return .None
}

// water_pass_draw draws what water_pass_upload left; still water is true and draws nothing.
// It changes the pass's pipeline and bind group 0, and leaves viewport and scissor alone.
water_pass_draw :: proc(p: ^Water_Pass, pass: contract.Gpu_RenderPassEncoder) -> bool {
	if p == nil || !p.available || rawptr(pass) == nil do return false
	if p.frame.wave_count == 0 do return true
	contract.render_set_pipeline(pass, p.pipeline)
	contract.render_set_bind_group(pass, 0, p.bind_group)
	contract.render_draw(pass, WATER_VERTICES, 1)
	return true
}

// water_slope_profile writes gain * dh/dr of a splash of this age at the distances
// j * radius / (WATER_SLOPE_SAMPLES - 1), and returns how far the wave has come.
water_slope_profile :: proc "contextless" (p: ^Water_Pass, age, gain: f64, out: ^[WATER_SLOPE_SAMPLES]f32) -> f32 {
	out^ = {}
	reach := min(p.front_speed * age + WATER_IMPULSE_EXTENT * p.drop_radius, p.radius)
	used := min(int(reach / _water_sample_step(p)) + 2, WATER_SLOPE_SAMPLES)
	for mode, n in p.modes {
		amplitude := f32(gain * mode.weight * math.sin(mode.omega * age) * math.exp(-mode.decay * age))
		shape := &p.shapes[n]
		#no_bounds_check for j in 0 ..< used do out[j] += amplitude * shape[j]
	}
	return f32(reach)
}

@(private = "file")
_water_sample_step :: proc "contextless" (p: ^Water_Pass) -> f64 {
	return p.radius / (WATER_SLOPE_SAMPLES - 1)
}

// _water_solve_modes computes everything about the waves that does not depend on time.
@(private = "file")
_water_solve_modes :: proc(p: ^Water_Pass, cfg: Water_Config) -> bool {
	m := water_medium(cfg)
	a := cfg.drop_radius * cfg.pixels_per_meter
	k_low, k_high := WATER_BAND_LOW / a, WATER_BAND_HIGH / a

	// The group velocity has a single minimum, so its maximum is at an end of the band.
	p.front_speed = max(water_group_velocity(m, k_low), water_group_velocity(m, k_high))
	p.drop_radius = a
	p.max_lifetime = cfg.max_lifetime
	p.radius = p.front_speed * cfg.max_lifetime + WATER_IMPULSE_EXTENT * a

	// The zeros of J0 are close to (n - 1/4) pi (DLMF 10.21.19).
	wanted := math.ceil(k_high * p.radius / math.PI + 0.25)
	if !(wanted <= WATER_MAX_MODES) do return false
	count := int(wanted)

	// Some allocators return nil without an error, so the memory itself is checked.
	p.modes = make([]Water_Mode, count, p.allocator)
	p.shapes = make([][WATER_SLOPE_SAMPLES]f32, count, p.allocator)
	if p.modes == nil || p.shapes == nil do return false

	// The impulse carries the momentum of the drop: integrating I0 exp(-r^2 / 2a^2) over the
	// plane, 2 pi a^2 I0 = (4/3) pi a^3 rho U.
	impulse := 2.0 / 3.0 * a * cfg.drop_speed * cfg.pixels_per_meter * cfg.time_scale // I0 / rho, px^2/s

	for &mode, i in p.modes {
		zero := water_bessel_zero(i + 1)
		k := zero / p.radius
		norm := p.radius * j1(zero)
		mode.omega = water_omega(m, k)
		mode.decay = 2 * m.viscosity * k * k
		mode.weight = impulse * 2 * a * a * math.exp(-0.5 * k * k * a * a) / (norm * norm) * k * k / mode.omega
		for &v, j in p.shapes[i] do v = f32(j1(zero * f64(j) / (WATER_SLOPE_SAMPLES - 1)))
	}
	return true
}

// water_bessel_zero is the n-th positive zero of J0, n from 1: McMahon's expansion (DLMF
// 10.21.19) to its second term, then Newton's method with J0' = -J1.
water_bessel_zero :: proc "contextless" (n: int) -> f64 {
	b := (f64(n) - 0.25) * math.PI
	x := b + 1 / (8 * b)
	for _ in 0 ..< 4 do x += j0(x) / j1(x)
	return x
}

@(private = "file")
_water_create_resources :: proc(p: ^Water_Pass, format: contract.Gpu_Format) -> bool {
	p.frame = new(Water_Frame, p.allocator)
	if p.frame == nil do return false
	p.frame.sample_step = f32(_water_sample_step(p))

	p.shader_module = contract.create_shader_module(p.device, string(WATER_WGSL))
	if rawptr(p.shader_module) == nil do return false

	p.pipeline = contract.create_render_pipeline(
		p.device,
		p.shader_module,
		"vs_main",
		p.shader_module,
		"fs_main",
		nil, // corners come from the vertex index
		format,
		.Premultiplied,
		.Triangle_List,
	)
	if rawptr(p.pipeline) == nil do return false

	p.bind_layout = contract.pipeline_get_bind_group_layout(p.pipeline, 0)
	if rawptr(p.bind_layout) == nil do return false

	usage := contract.Gpu_Buffer_Usage.Storage | contract.Gpu_Buffer_Usage.Copy_Dst
	p.buffer = contract.create_buffer(p.device, size_of(Water_Frame), usage, false)
	if rawptr(p.buffer) == nil do return false

	entries := [?]contract.Gpu_Bind_Entry {
		{binding = 0, buffer = p.buffer, size = size_of(Water_Frame), entry_type = .Buffer},
	}
	p.bind_group = contract.create_bind_group(p.device, p.bind_layout, entries[:])
	return rawptr(p.bind_group) != nil
}

// _water_fade is 1, then falls to 0 as half a cosine wave until the splash is over.
@(private = "file")
_water_fade :: proc "contextless" (s: Water_Splash_3D) -> f64 {
	left := f64(1 - s.time / s.max_t) / WATER_FADE_SHARE
	return 0.5 - 0.5 * math.cos(math.PI * min(left, 1))
}

// Comparisons with NaN are false, so the checks below also reject NaN.

@(private = "file")
_water_config_is_valid :: proc "contextless" (cfg: Water_Config) -> bool {
	for v in ([?]f64{cfg.gravity, cfg.drop_radius, cfg.drop_speed, cfg.pixels_per_meter, cfg.time_scale, cfg.max_lifetime}) {
		if !(v > 0 && v <= max(f64)) do return false
	}
	for v in ([?]f64{cfg.surface_tension, cfg.viscosity}) {
		if !(v >= 0 && v <= max(f64)) do return false
	}
	return true
}

@(private = "file")
_water_surface_is_valid :: proc "contextless" (s: Water_Surface) -> bool {
	for v in s.rect do if !(abs(v) <= max(f32)) do return false
	for v in s.clip.rect do if !(abs(v) <= max(f32)) do return false
	if s.rect[2] <= 0 || s.rect[3] <= 0 do return false
	if !(s.clip.radius >= 0 && s.clip.radius <= max(f32)) do return false
	for v in s.screen_size do if !(v > 0 && v <= max(f32)) do return false
	return s.opacity >= 0 && s.opacity <= 1
}

@(private = "file")
_water_splash_is_valid :: proc "contextless" (p: ^Water_Pass, s: Water_Splash_3D) -> bool {
	if !(abs(s.x) <= max(f32) && abs(s.y) <= max(f32)) do return false
	if !(s.time >= 0 && s.time <= max(f32)) do return false
	if !(s.strength >= 0 && s.strength <= max(f32)) do return false
	// The waves of an older splash would come back from the rim of the disk.
	return s.max_t > 0 && s.max_t <= f32(p.max_lifetime)
}

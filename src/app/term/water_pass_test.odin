package term

// The waves are checked against the integral they approximate and against the numbers Lamb
// prints for water; the pass is checked on a null backend. The backend's procs are globals,
// so the test needs ODIN_TEST_THREADS=1.

import "core:fmt"
import "core:math"
import "core:mem"
import "core:strings"
import "core:testing"
import contract "../../../packages/composer/backend"
import "../../../packages/composer/cmd/prim"

@(test)
test_water_pass :: proc(t: ^testing.T) {
	_water_test_dispersion(t)
	_water_test_bessel_zeros(t)
	_water_test_slopes_match_integral(t)
	_water_test_layout(t)

	saved := _water_save_backend()
	defer _water_restore_backend(saved)
	_water_test_lifecycle(t)
	_water_test_init_failures(t)
	_water_test_init_arguments(t)
	_water_test_nil_pass(t)
	_water_test_upload_and_draw(t)
	_water_test_bounds(t)
	_water_test_upload_errors(t)
	_water_test_steady_frames_do_not_allocate(t)
}

// ----------------------------------------------------------------------------
// Physics
// ----------------------------------------------------------------------------

@(private = "file")
_near :: proc(t: ^testing.T, what: string, got, want, relative: f64, loc := #caller_location) {
	testing.expectf(t, abs(got - want) <= relative * abs(want), "%s: got %v, want %v", what, got, want, loc = loc)
}

@(private = "file")
_water_test_dispersion :: proc(t: ^testing.T) {
	cfg := WATER_CONFIG_DEFAULT
	si := Water_Medium{cfg.gravity, cfg.surface_tension, cfg.viscosity}

	testing.expect_value(t, water_omega(si, 0), 0)

	// Longer k is always a higher frequency, and the group velocity is its derivative.
	slowest, slowest_k := max(f64), 0.0
	last := 0.0
	for k := 1.0; k < 20_000; k *= 1.01 {
		omega := water_omega(si, k)
		testing.expectf(t, omega > last, "omega falls at k = %v", k)
		last = omega

		step := k * 1e-4
		derivative := (water_omega(si, k + step) - water_omega(si, k - step)) / (2 * step)
		_near(t, fmt.tprintf("group velocity at k = %v", k), water_group_velocity(si, k), derivative, 1e-6)

		if c := omega / k; c < slowest do slowest, slowest_k = c, k
	}

	// Lamb Art. 267, for water: lambda_m = 1.73 cm, c_m = 23.2 cm/s; there both velocities
	// are equal, longer waves are faster than their group and shorter ones slower.
	_near(t, "slowest wave", slowest, 0.232, 0.005)
	k_m := math.sqrt(si.gravity / si.surface_tension)
	_near(t, "its wave number", slowest_k, k_m, 0.01)
	_near(t, "its length", 2 * math.PI / k_m, 0.0173, 0.005)
	_near(t, "group velocity at the minimum", water_group_velocity(si, k_m), water_omega(si, k_m) / k_m, 1e-9)
	testing.expect(t, water_group_velocity(si, k_m / 4) < water_omega(si, k_m / 4) / (k_m / 4))
	testing.expect(t, water_group_velocity(si, k_m * 4) > water_omega(si, k_m * 4) / (k_m * 4))

	// Lamb Art. 267: the group velocity tends to c/2 for long waves and 3c/2 for short ones.
	_near(t, "gravity limit", water_group_velocity(si, 0.01), 0.5 * water_omega(si, 0.01) / 0.01, 1e-3)
	_near(t, "capillary limit", water_group_velocity(si, 1e6), 1.5 * water_omega(si, 1e6) / 1e6, 1e-3)

	// Lamb Art. 348: the amplitude falls to 1/e in 0.712 L^2 seconds, L in centimetres.
	k_1cm := 2 * math.PI / 0.01
	_near(t, "decay time of a 1 cm wave", 1 / (2 * si.viscosity * k_1cm * k_1cm), 0.712, 0.005)

	// In pixels the same waves keep their frequency, apart from the slow motion.
	px := water_medium(cfg)
	for k in ([?]f64{20, 363, 2000}) {
		_near(t, "omega in pixels", water_omega(px, k / cfg.pixels_per_meter), water_omega(si, k) * cfg.time_scale, 1e-12)
	}
}

// _bessel is J_n(z) by Bessel's integral (DLMF 10.9.2). The integrand is periodic, so the
// trapezoidal rule converges exponentially once it has more points than z.
@(private = "file")
_bessel :: proc(n: int, z: f64) -> f64 {
	points := int(z) + 40
	sum := 0.0
	for i in 0 ..< points {
		theta := (f64(i) + 0.5) * math.PI / f64(points)
		sum += math.cos(z * math.sin(theta) - f64(n) * theta)
	}
	return sum / f64(points)
}

@(private = "file")
_water_test_bessel_zeros :: proc(t: ^testing.T) {
	last := 0.0
	for n in 1 ..= 192 {
		zero := water_bessel_zero(n)
		testing.expectf(t, abs(_bessel(0, zero)) < 1e-9, "J0(%v) is not 0", zero)
		// One zero in each interval ((n - 1/2) pi, n pi): none is skipped or found twice.
		testing.expectf(t, zero > (f64(n) - 0.5) * math.PI && zero < f64(n) * math.PI, "zero %d is %v", n, zero)
		testing.expect(t, zero > last)
		last = zero
	}
}

// The wave on an unbounded surface: the impulse of Art. 255 with the waves of Arts. 267 and
// 348, integrated over k with the trapezoidal rule.
//   dh/dr = integral of (k^2 / omega) sin(omega t) exp(-2 nu k^2 t) I^(k) J1(kr) k dk
//   I^(k) = (I0 / rho) a^2 exp(-k^2 a^2 / 2)
@(private = "file")
_water_reference_slope :: proc(cfg: Water_Config, r, age: f64) -> f64 {
	STEPS :: 1500
	m := water_medium(cfg)
	a := cfg.drop_radius * cfg.pixels_per_meter
	impulse := 2.0 / 3.0 * a * cfg.drop_speed * cfg.pixels_per_meter * cfg.time_scale
	dk := 6 / a / STEPS
	sum := 0.0
	for i in 1 ..= STEPS {
		k := f64(i) * dk
		omega := water_omega(m, k)
		wave := math.sin(omega * age) * math.exp(-2 * m.viscosity * k * k * age)
		sum += k * k * k / omega * wave * impulse * a * a * math.exp(-0.5 * k * k * a * a) * _bessel(1, k * r) * dk
	}
	return sum
}

@(private = "file")
_water_test_slopes_match_integral :: proc(t: ^testing.T) {
	TOLERANCE :: 0.02 // of the steepest slope at that age

	_water_install_null_backend()
	p := _water_new_pass(t)
	defer _water_free_pass(p)
	cfg := WATER_CONFIG_DEFAULT
	step := p.radius / (WATER_SLOPE_SAMPLES - 1)

	slopes: [WATER_SLOPE_SAMPLES]f32
	for age in ([?]f64{0.05, 0.4, 1.2, cfg.max_lifetime}) {
		reach := f64(water_slope_profile(p, age, 1, &slopes))
		steepest := 0.0
		for v in slopes do steepest = max(steepest, f64(abs(v)))
		testing.expect(t, steepest > 0)
		testing.expect(t, reach <= p.radius)

		worst, worst_r := 0.0, 0.0
		for i in 0 ..< 60 {
			// Between the samples as well as on them, and past the front.
			r := (f64(i) + 0.37) / 60 * p.radius
			got := 0.0
			if r < reach {
				at := r / step
				j := min(int(at), WATER_SLOPE_SAMPLES - 2)
				got = math.lerp(f64(slopes[j]), f64(slopes[j + 1]), at - f64(j))
			}
			if d := abs(got - _water_reference_slope(cfg, r, age)); d > worst do worst, worst_r = d, r
		}
		testing.expectf(
			t,
			worst <= TOLERANCE * steepest,
			"age %v: off by %.2f%% of the steepest slope at r = %.0f of %.0f",
			age, 100 * worst / steepest, worst_r, p.radius,
		)
	}

	// Still water at the moment of impact, and nothing without a drop.
	water_slope_profile(p, 0, 1, &slopes)
	for v in slopes do testing.expect_value(t, v, 0)
	water_slope_profile(p, 0.4, 0, &slopes)
	for v in slopes do testing.expect_value(t, v, 0)
}

// ----------------------------------------------------------------------------
// Null backend: hands out fake handles, counts live objects, records calls.
// ----------------------------------------------------------------------------

@(private = "file")
Water_Create_Step :: enum {
	None,
	Shader_Module,
	Pipeline,
	Bind_Layout,
	Buffer,
	Bind_Group,
}

@(private = "file")
Water_Null_Backend :: struct {
	fail_at:       Water_Create_Step,
	next_handle:   uintptr,
	live:          [Water_Create_Step]int,
	blend:         contract.Gpu_Blend_Mode,
	entries_found: bool,
	buffer_size:   u64,
	bound_size:    u64,
	writes:        int,
	write_size:    u64,
	draws:         int,
	draw_args:     [2]u32,
}

@(private = "file")
_water_null: Water_Null_Backend

@(private = "file")
Water_Saved_Backend :: struct {
	create_shader_module:           type_of(contract.create_shader_module),
	destroy_shader_module:          type_of(contract.destroy_shader_module),
	create_render_pipeline:         type_of(contract.create_render_pipeline),
	destroy_render_pipeline:        type_of(contract.destroy_render_pipeline),
	pipeline_get_bind_group_layout: type_of(contract.pipeline_get_bind_group_layout),
	destroy_bind_group_layout:      type_of(contract.destroy_bind_group_layout),
	create_buffer:                  type_of(contract.create_buffer),
	destroy_buffer:                 type_of(contract.destroy_buffer),
	create_bind_group:              type_of(contract.create_bind_group),
	destroy_bind_group:             type_of(contract.destroy_bind_group),
	write_buffer:                   type_of(contract.write_buffer),
	render_set_pipeline:            type_of(contract.render_set_pipeline),
	render_set_bind_group:          type_of(contract.render_set_bind_group),
	render_draw:                    type_of(contract.render_draw),
}

@(private = "file")
_water_save_backend :: proc() -> Water_Saved_Backend {
	return {
		contract.create_shader_module,
		contract.destroy_shader_module,
		contract.create_render_pipeline,
		contract.destroy_render_pipeline,
		contract.pipeline_get_bind_group_layout,
		contract.destroy_bind_group_layout,
		contract.create_buffer,
		contract.destroy_buffer,
		contract.create_bind_group,
		contract.destroy_bind_group,
		contract.write_buffer,
		contract.render_set_pipeline,
		contract.render_set_bind_group,
		contract.render_draw,
	}
}

@(private = "file")
_water_restore_backend :: proc(s: Water_Saved_Backend) {
	contract.create_shader_module = s.create_shader_module
	contract.destroy_shader_module = s.destroy_shader_module
	contract.create_render_pipeline = s.create_render_pipeline
	contract.destroy_render_pipeline = s.destroy_render_pipeline
	contract.pipeline_get_bind_group_layout = s.pipeline_get_bind_group_layout
	contract.destroy_bind_group_layout = s.destroy_bind_group_layout
	contract.create_buffer = s.create_buffer
	contract.destroy_buffer = s.destroy_buffer
	contract.create_bind_group = s.create_bind_group
	contract.destroy_bind_group = s.destroy_bind_group
	contract.write_buffer = s.write_buffer
	contract.render_set_pipeline = s.render_set_pipeline
	contract.render_set_bind_group = s.render_set_bind_group
	contract.render_draw = s.render_draw
}

@(private = "file")
_water_create :: proc(step: Water_Create_Step) -> rawptr {
	if _water_null.fail_at == step do return nil
	_water_null.live[step] += 1
	_water_null.next_handle += 1
	return rawptr(_water_null.next_handle)
}

@(private = "file")
_water_install_null_backend :: proc(fail_at := Water_Create_Step.None) {
	_water_null = {fail_at = fail_at}

	contract.create_shader_module = proc(_: contract.Gpu_Device, _: string) -> contract.Gpu_ShaderModule {
		return contract.Gpu_ShaderModule(_water_create(.Shader_Module))
	}
	contract.destroy_shader_module = proc(_: contract.Gpu_ShaderModule) {_water_null.live[.Shader_Module] -= 1}
	contract.create_render_pipeline = proc(
		_: contract.Gpu_Device,
		_: contract.Gpu_ShaderModule,
		vertex_entry: string,
		_: contract.Gpu_ShaderModule,
		fragment_entry: string,
		_: []contract.Gpu_Vertex_Layout,
		_: contract.Gpu_Format,
		blend: contract.Gpu_Blend_Mode,
		_: contract.Gpu_Primitive_Topology,
	) -> contract.Gpu_RenderPipeline {
		source := string(WATER_WGSL)
		_water_null.entries_found = strings.contains(source, vertex_entry) && strings.contains(source, fragment_entry)
		_water_null.blend = blend
		return contract.Gpu_RenderPipeline(_water_create(.Pipeline))
	}
	contract.destroy_render_pipeline = proc(_: contract.Gpu_RenderPipeline) {_water_null.live[.Pipeline] -= 1}
	contract.pipeline_get_bind_group_layout = proc(_: contract.Gpu_RenderPipeline, _: u32) -> contract.Gpu_BindGroupLayout {
		return contract.Gpu_BindGroupLayout(_water_create(.Bind_Layout))
	}
	contract.destroy_bind_group_layout = proc(_: contract.Gpu_BindGroupLayout) {_water_null.live[.Bind_Layout] -= 1}
	contract.create_buffer = proc(_: contract.Gpu_Device, size: u64, _: contract.Gpu_Buffer_Usage, _: bool) -> contract.Gpu_Buffer {
		_water_null.buffer_size = size
		return contract.Gpu_Buffer(_water_create(.Buffer))
	}
	contract.destroy_buffer = proc(_: contract.Gpu_Buffer) {_water_null.live[.Buffer] -= 1}
	contract.create_bind_group = proc(
		_: contract.Gpu_Device,
		_: contract.Gpu_BindGroupLayout,
		entries: []contract.Gpu_Bind_Entry,
	) -> contract.Gpu_BindGroup {
		if len(entries) == 1 do _water_null.bound_size = entries[0].size
		return contract.Gpu_BindGroup(_water_create(.Bind_Group))
	}
	contract.destroy_bind_group = proc(_: contract.Gpu_BindGroup) {_water_null.live[.Bind_Group] -= 1}
	contract.write_buffer = proc(_: contract.Gpu_Queue, _: contract.Gpu_Buffer, _: u64, _: rawptr, size: u64) {
		_water_null.writes += 1
		_water_null.write_size = size
	}
	contract.render_set_pipeline = proc(_: contract.Gpu_RenderPassEncoder, _: contract.Gpu_RenderPipeline) {}
	contract.render_set_bind_group = proc(_: contract.Gpu_RenderPassEncoder, _: u32, _: contract.Gpu_BindGroup) {}
	contract.render_draw = proc(_: contract.Gpu_RenderPassEncoder, vertex_count, instance_count: u32) {
		_water_null.draws += 1
		_water_null.draw_args = {vertex_count, instance_count}
	}
}

@(private = "file")
WATER_FAKE_DEVICE := contract.Gpu_Device(uintptr(0xD0))
@(private = "file")
WATER_FAKE_QUEUE := contract.Gpu_Queue(uintptr(0xD1))
@(private = "file")
WATER_FAKE_PASS := contract.Gpu_RenderPassEncoder(uintptr(0xD2))

@(private = "file")
_water_new_pass :: proc(t: ^testing.T) -> ^Water_Pass {
	p := new(Water_Pass)
	testing.expect(t, water_pass_init(p, WATER_FAKE_DEVICE, WATER_FAKE_QUEUE, .BGRA8_Unorm), "init on the null backend")
	return p
}

@(private = "file")
_water_free_pass :: proc(p: ^Water_Pass) {
	water_pass_destroy(p)
	free(p)
}

@(private = "file")
_water_surface :: proc() -> Water_Surface {
	return {rect = {0, 0, 8000, 6000}, screen_size = {8000, 6000}, opacity = 1}
}

@(private = "file")
_water_splash :: proc(x, y: f32, time: f32 = 0.3) -> Water_Splash_3D {
	return {x = x, y = y, time = time, max_t = DROP_WAKE_LIFETIME, strength = DROP_WAKE_STRENGTH, active = true}
}

// ----------------------------------------------------------------------------
// Pass
// ----------------------------------------------------------------------------

@(private = "file")
_water_test_layout :: proc(t: ^testing.T) {
	// The offsets are #asserted next to the struct; here the array sizes of the shader.
	source := string(WATER_WGSL)
	for line in ([?]string {
		fmt.tprintf("MAX_WAVES: u32 = %du;", MAX_WATER_SPLASHES),
		fmt.tprintf("SLOPE_SAMPLES: u32 = %du;", WATER_SLOPE_SAMPLES),
		fmt.tprintf("SLOPE_COUNT: u32 = %du;", MAX_WATER_SPLASHES * WATER_SLOPE_SAMPLES),
	}) {
		testing.expectf(t, strings.contains(source, line), "water.wgsl lacks %q", line)
	}
	testing.expect_value(t, size_of(Water_Wave), 16)
	testing.expect_value(t, size_of(Water_Frame) % 16, 0)

	// The head as floats, in the member order of water.wgsl.
	f := new(Water_Frame)
	defer free(f)
	f.rect = {0, 1, 2, 3}
	f.clip = {rect = {4, 5, 6, 7}, radius = 8}
	f.opacity = 9
	f.screen_size = {10, 11}
	f.wave_count = transmute(u32)f32(12)
	f.sample_step = 13
	f._pad = {14, 15}
	f.waves[0] = {{16, 17}, 18, 19}
	for v, i in (^[20]f32)(f)^ do testing.expect_value(t, v, f32(i))
}

@(private = "file")
_water_test_lifecycle :: proc(t: ^testing.T) {
	_water_install_null_backend()
	p := _water_new_pass(t)
	defer free(p)

	testing.expect(t, p.available)
	testing.expect_value(t, _water_null.blend, contract.Gpu_Blend_Mode.Premultiplied)
	testing.expect(t, _water_null.entries_found, "the shader has both entry points")
	testing.expect_value(t, _water_null.buffer_size, u64(size_of(Water_Frame)))
	testing.expect_value(t, _water_null.bound_size, _water_null.buffer_size)
	for step in Water_Create_Step do testing.expect_value(t, _water_null.live[step], 0 if step == .None else 1)

	water_pass_destroy(p)
	water_pass_destroy(p) // a second destroy must release nothing twice
	for n in _water_null.live do testing.expect_value(t, n, 0)
	testing.expect(t, !water_pass_draw(p, WATER_FAKE_PASS))
	testing.expect_value(t, water_pass_upload(p, _water_surface(), nil), prim.Push_Error.Backend_Unavailable)
}

@(private = "file")
_water_test_init_failures :: proc(t: ^testing.T) {
	heap: mem.Tracking_Allocator
	mem.tracking_allocator_init(&heap, context.allocator)
	defer mem.tracking_allocator_destroy(&heap)

	p := new(Water_Pass)
	defer free(p)
	for step in Water_Create_Step {
		if step == .None do continue
		_water_install_null_backend(step)
		ok := water_pass_init(p, WATER_FAKE_DEVICE, WATER_FAKE_QUEUE, .BGRA8_Unorm, allocator = mem.tracking_allocator(&heap))
		testing.expectf(t, !ok && !p.available, "init must fail at %v", step)
		for n, kind in _water_null.live do testing.expectf(t, n == 0, "failing at %v leaks %v", step, kind)
		testing.expectf(t, len(heap.allocation_map) == 0, "failing at %v leaks memory", step)
	}

	_water_install_null_backend()
	testing.expect(t, !water_pass_init(p, WATER_FAKE_DEVICE, WATER_FAKE_QUEUE, .BGRA8_Unorm, allocator = mem.nil_allocator()))
	for n in _water_null.live do testing.expect_value(t, n, 0)
}

@(private = "file")
_water_test_init_arguments :: proc(t: ^testing.T) {
	_water_install_null_backend()
	p := new(Water_Pass)
	defer free(p)
	testing.expect(t, !water_pass_init(nil, WATER_FAKE_DEVICE, WATER_FAKE_QUEUE, .BGRA8_Unorm))
	testing.expect(t, !water_pass_init(p, nil, WATER_FAKE_QUEUE, .BGRA8_Unorm))
	testing.expect(t, !water_pass_init(p, WATER_FAKE_DEVICE, nil, .BGRA8_Unorm))
	testing.expect(t, !water_pass_init(p, WATER_FAKE_DEVICE, WATER_FAKE_QUEUE, .Undefined))

	FIELDS :: size_of(Water_Config) / size_of(f64)
	for i in 0 ..< FIELDS {
		for bad in ([?]f64{-1, math.nan_f64(), math.inf_f64(1)}) {
			values := transmute([FIELDS]f64)WATER_CONFIG_DEFAULT
			values[i] = bad
			ok := water_pass_init(p, WATER_FAKE_DEVICE, WATER_FAKE_QUEUE, .BGRA8_Unorm, transmute(Water_Config)values)
			testing.expectf(t, !ok, "config field %d = %v", i, bad)
		}
	}
	long := WATER_CONFIG_DEFAULT
	long.max_lifetime = 60 // the disk would need more modes than there are
	testing.expect(t, !water_pass_init(p, WATER_FAKE_DEVICE, WATER_FAKE_QUEUE, .BGRA8_Unorm, long))
	testing.expect_value(t, _water_null.next_handle, 0)

	retina := WATER_CONFIG_DEFAULT
	retina.pixels_per_meter *= 2
	testing.expect(t, water_pass_init(p, WATER_FAKE_DEVICE, WATER_FAKE_QUEUE, .BGRA8_Unorm, retina))
	water_pass_destroy(p)

	contract.create_shader_module = nil // no driver bound
	testing.expect(t, !water_pass_init(p, WATER_FAKE_DEVICE, WATER_FAKE_QUEUE, .BGRA8_Unorm))
}

@(private = "file")
_water_test_nil_pass :: proc(t: ^testing.T) {
	_water_install_null_backend()
	water_pass_destroy(nil)
	testing.expect(t, !water_pass_draw(nil, WATER_FAKE_PASS))
	testing.expect_value(t, water_pass_upload(nil, _water_surface(), nil), prim.Push_Error.Invalid_Args)

	p := new(Water_Pass)
	defer free(p)
	testing.expect(t, !water_pass_draw(p, WATER_FAKE_PASS))
	testing.expect_value(t, water_pass_upload(p, _water_surface(), nil), prim.Push_Error.Backend_Unavailable)
	testing.expect_value(t, _water_null.writes, 0)
}

@(private = "file")
_water_test_upload_and_draw :: proc(t: ^testing.T) {
	_water_install_null_backend()
	p := _water_new_pass(t)
	defer _water_free_pass(p)

	// Still water: nothing to upload or draw, and no error.
	over := _water_splash(100, 100, DROP_WAKE_LIFETIME)
	testing.expect(t, water_pass_draw(p, WATER_FAKE_PASS), "before the first upload")
	testing.expect_value(t, water_pass_upload(p, _water_surface(), {{}, over}), prim.Push_Error.None)
	testing.expect(t, water_pass_draw(p, WATER_FAKE_PASS))
	testing.expect_value(t, _water_null.writes, 0)
	testing.expect_value(t, _water_null.draws, 0)

	// Live splashes move up to the front, whatever lies between them.
	splashes := [?]Water_Splash_3D{{}, _water_splash(4000, 3000), over, _water_splash(4100, 3000)}
	testing.expect_value(t, water_pass_upload(p, _water_surface(), splashes[:]), prim.Push_Error.None)
	testing.expect_value(t, p.frame.wave_count, 2)
	testing.expect_value(t, p.frame.waves[0].center, [2]f32{4000, 3000})
	testing.expect_value(t, p.frame.waves[1].center, [2]f32{4100, 3000})
	testing.expect_value(t, p.frame.slopes[0], p.frame.slopes[1])
	testing.expect_value(t, _water_null.writes, 1)
	testing.expect_value(t, _water_null.write_size, u64(576 + 2 * WATER_SLOPE_SAMPLES * 4))
	testing.expect(t, water_pass_draw(p, WATER_FAKE_PASS))
	testing.expect_value(t, _water_null.draw_args, [2]u32{6, 1})
	testing.expect(t, !water_pass_draw(p, nil))
	testing.expect_value(t, _water_null.draws, 1)

	// The fade ends at 0, so a splash does not vanish with a jump.
	slopes := &p.frame.slopes[0]
	ending := _water_splash(4000, 3000, DROP_WAKE_LIFETIME * 0.9999)
	testing.expect_value(t, water_pass_upload(p, _water_surface(), {ending}), prim.Push_Error.None)
	for v in slopes do testing.expect(t, abs(v) < 1e-5)
}

@(private = "file")
_water_test_bounds :: proc(t: ^testing.T) {
	_water_install_null_backend()
	p := _water_new_pass(t)
	defer _water_free_pass(p)

	surface := _water_surface()
	surface.rect = {1000, 1000, 5000, 4000}
	testing.expect_value(t, water_pass_upload(p, surface, {_water_splash(3000, 1010)}), prim.Push_Error.None)
	rect, reach := p.frame.rect, p.frame.waves[0].reach
	testing.expect_value(t, rect.x, math.floor(3000 - reach))
	testing.expect_value(t, rect.x + rect.z, math.ceil(3000 + reach))
	testing.expect_value(t, rect.y, 1000) // cut at the surface
	testing.expect_value(t, rect.y + rect.w, math.ceil(1010 + reach))

	// A drop beside the surface whose waves have not arrived, and one seen at no opacity.
	testing.expect_value(t, water_pass_upload(p, surface, {_water_splash(-3000, 2000)}), prim.Push_Error.None)
	testing.expect_value(t, p.frame.wave_count, 0)
	surface.opacity = 0
	testing.expect_value(t, water_pass_upload(p, surface, {_water_splash(3000, 2000)}), prim.Push_Error.None)
	testing.expect_value(t, p.frame.wave_count, 0)
	testing.expect_value(t, _water_null.writes, 1)
}

@(private = "file")
_water_test_upload_errors :: proc(t: ^testing.T) {
	_water_install_null_backend()
	p := _water_new_pass(t)
	defer _water_free_pass(p)
	nan := math.nan_f32()
	good := _water_splash(4000, 3000)

	bad_splashes: [7]Water_Splash_3D
	for &s in bad_splashes do s = good
	bad_splashes[0].x = nan
	bad_splashes[1].y = math.inf_f32(1)
	bad_splashes[2].time = -0.1
	bad_splashes[3].time = nan
	bad_splashes[4].max_t = 0
	bad_splashes[5].max_t = DROP_IMPACT_LIFETIME * 2 // outlives the disk
	bad_splashes[6].strength = -1
	for s, i in bad_splashes {
		testing.expect_value(t, water_pass_upload(p, _water_surface(), {good}), prim.Push_Error.None)
		err := water_pass_upload(p, _water_surface(), {good, s})
		testing.expectf(t, err == .Invalid_Args, "splash %d: got %v", i, err)
		testing.expectf(t, p.frame.wave_count == 0, "splash %d: the last frame would be drawn again", i)
	}

	bad_surfaces: [6]Water_Surface
	for &s in bad_surfaces do s = _water_surface()
	bad_surfaces[0].rect.x = nan
	bad_surfaces[1].rect.z = 0
	bad_surfaces[2].clip.radius = -1
	bad_surfaces[3].screen_size.y = 0
	bad_surfaces[4].opacity = 1.5
	bad_surfaces[5].opacity = nan
	for s, i in bad_surfaces {
		err := water_pass_upload(p, s, {good})
		testing.expectf(t, err == .Invalid_Args, "surface %d: got %v", i, err)
	}

	many: [MAX_WATER_SPLASHES + 1]Water_Splash_3D
	for &s in many do s = good
	testing.expect_value(t, water_pass_upload(p, _water_surface(), many[:MAX_WATER_SPLASHES]), prim.Push_Error.None)
	testing.expect_value(t, _water_null.write_size, u64(size_of(Water_Frame)))
	testing.expect_value(t, water_pass_upload(p, _water_surface(), many[:]), prim.Push_Error.Full)
	testing.expect_value(t, p.frame.wave_count, 0)
}

@(private = "file")
_water_test_steady_frames_do_not_allocate :: proc(t: ^testing.T) {
	_water_install_null_backend()
	heap, temp: mem.Tracking_Allocator
	mem.tracking_allocator_init(&heap, context.allocator)
	mem.tracking_allocator_init(&temp, context.temp_allocator)
	defer mem.tracking_allocator_destroy(&heap)
	defer mem.tracking_allocator_destroy(&temp)

	p := new(Water_Pass)
	defer free(p)
	testing.expect(t, water_pass_init(p, WATER_FAKE_DEVICE, WATER_FAKE_QUEUE, .BGRA8_Unorm, allocator = mem.tracking_allocator(&heap)))
	after_init := heap.total_allocation_count

	splashes: [MAX_WATER_SPLASHES]Water_Splash_3D
	failed := 0
	{
		context.allocator = mem.tracking_allocator(&heap)
		context.temp_allocator = mem.tracking_allocator(&temp)
		for frame in 0 ..< 16 {
			for &s, i in splashes do s = _water_splash(f32(100 * i), 3000, f32(frame) / 60)
			if water_pass_upload(p, _water_surface(), splashes[:]) != .None do failed += 1
			if !water_pass_draw(p, WATER_FAKE_PASS) do failed += 1
		}
	}
	testing.expect_value(t, failed, 0)
	testing.expect_value(t, _water_null.draws, 16)
	testing.expect_value(t, heap.total_allocation_count, after_init)
	testing.expect_value(t, temp.total_allocation_count, 0)

	water_pass_destroy(p)
	testing.expect_value(t, len(heap.allocation_map), 0)
}

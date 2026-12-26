package composer_bench

// CPU cost of one chrome frame: building the command list, hashing it, and encoding it
// into draw calls. The GPU interface is bound to procs that do nothing, so neither the
// driver nor the GPU is in these numbers. Counts heap allocations during the frame.
//
//	odin run packages/composer/bench -o:speed

import "core:fmt"
import "core:mem"
import "core:os"
import "core:slice"
import "core:time"
import atlas "../../../src/core/render/atlas"
import contract "../../../src/core/render/contract"
import ui "../../ui"
import comp "../../ui/components"
import dl "../../ui/draw_list"
import chrome_gpu "../chrome_gpu"

SCREEN_W :: 2940
SCREEN_H :: 1846
SCALE    :: f32(2)

WARMUP  :: 200
SAMPLES :: 2000

// Rows of a full-window list, each with a panel, a title and a detail text.
LIST_ROWS :: 40
LIST_ROW_H :: f32(SCREEN_H) / LIST_ROWS

Frame :: struct {
	scene: ui.Ui_Scene,
	list:  dl.Ui_Draw_List,
	rend:  chrome_gpu.Chrome_Renderer,
}

Scenario :: struct {
	name:  string,
	build: proc(f: ^Frame),
}

SCENARIOS := [?]Scenario {
	{"identity pill", build_pill},
	{"pill + dialog", build_dialog},
	{"full-window list", build_list},
}

build_pill :: proc(f: ^Frame) {
	props := comp.Identity_Pill_Props {
		screen_w          = SCREEN_W,
		bar_h             = 52 * SCALE,
		alpha             = 1,
		scale             = SCALE,
		interactive       = true,
		traffic_clearance = 78 * SCALE,
		title             = "~/project/term",
		group_name        = "web",
		group_color       = {0.5, 0.7, 1, 1},
	}
	res := comp.identity_pill_resolve(&f.scene, props)
	comp.identity_pill_emit(&f.list, &res, props)
}

build_dialog :: proc(f: ^Frame) {
	build_pill(f)
	hints := [?][2]string{{"⎋", "cancel"}, {"↵", "confirm"}}
	props := comp.Confirm_Dialog_Props {
		screen_w       = SCREEN_W,
		screen_h       = SCREEN_H,
		scale          = SCALE,
		anim           = {visible = true, t = 1},
		title          = "Take over this session?",
		highlight_text = "agent:build is typing",
		body_text      = "Its input stops until you hand the session back.",
		cancel_label   = "Cancel",
		confirm_label  = "Take over",
		hints          = hints[:],
	}
	res := comp.confirm_dialog_resolve(&f.scene, props)
	comp.confirm_dialog_emit(&f.list, res, props)
}

build_list :: proc(f: ^Frame) {
	for i in 0 ..< LIST_ROWS {
		y := f32(i) * LIST_ROW_H
		dl.ui_draw_rounded_rect(&f.list, {8, y, SCREEN_W - 16, LIST_ROW_H - 4}, ui.COLOR_CHROME_RAISED, 8)
		dl.ui_draw_text_bold(&f.list, {24, y + 6, 900, 30}, "session title 14 chars", ui.COLOR_CHROME_TEXT)
		dl.ui_draw_text(&f.list, {1000, y + 6, 900, 30}, "~/project", ui.COLOR_CHROME_TEXT_MUTED)
	}
}

// frame builds, hashes and encodes once; false when the renderer refused.
frame :: proc(f: ^Frame, build: proc(f: ^Frame), target: contract.Gpu_TextureView) -> bool {
	ui.ui_scene_reset(&f.scene, SCREEN_W, SCREEN_H)
	dl.ui_draw_list_clear(&f.list)
	build(f)
	_ = chrome_gpu.chrome_renderer_needs_redraw(&f.rend, &f.list)
	return chrome_gpu.chrome_renderer_encode(&f.rend, HANDLE_ENCODER, &f.list, target)
}

// Any non-nil handle: the procs below never look at one.
HANDLE :: rawptr(uintptr(1))
HANDLE_ENCODER :: contract.Gpu_CommandEncoder(HANDLE)

draw_calls: int

bind_null_backend :: proc() {
	contract.create_buffer = proc(device: contract.Gpu_Device, size: u64, usage: contract.Gpu_Buffer_Usage, mapped_at_creation: bool) -> contract.Gpu_Buffer {return contract.Gpu_Buffer(HANDLE)}
	contract.destroy_buffer = proc(buffer: contract.Gpu_Buffer) {}
	contract.write_buffer = proc(queue: contract.Gpu_Queue, buffer: contract.Gpu_Buffer, offset: u64, data: rawptr, size: u64) {}
	contract.create_texture = proc(device: contract.Gpu_Device, width, height: u32, format: contract.Gpu_Format, usage: contract.Gpu_Texture_Usage) -> contract.Gpu_Texture {return contract.Gpu_Texture(HANDLE)}
	contract.destroy_texture = proc(texture: contract.Gpu_Texture) {}
	contract.create_texture_view = proc(texture: contract.Gpu_Texture) -> contract.Gpu_TextureView {return contract.Gpu_TextureView(HANDLE)}
	contract.destroy_texture_view = proc(view: contract.Gpu_TextureView) {}
	contract.write_texture = proc(queue: contract.Gpu_Queue, texture: contract.Gpu_Texture, data: []u8, width, height: u32) {}
	contract.create_shader_module = proc(device: contract.Gpu_Device, source: string) -> contract.Gpu_ShaderModule {return contract.Gpu_ShaderModule(HANDLE)}
	contract.destroy_shader_module = proc(module: contract.Gpu_ShaderModule) {}
	contract.create_render_pipeline = proc(device: contract.Gpu_Device, vertex_shader: contract.Gpu_ShaderModule, vertex_entry: string, fragment_shader: contract.Gpu_ShaderModule, fragment_entry: string, vertex_layouts: []contract.Gpu_Vertex_Layout, format: contract.Gpu_Format, blend: contract.Gpu_Blend_Mode, topology: contract.Gpu_Primitive_Topology) -> contract.Gpu_RenderPipeline {return contract.Gpu_RenderPipeline(HANDLE)}
	contract.destroy_render_pipeline = proc(pipeline: contract.Gpu_RenderPipeline) {}
	contract.pipeline_get_bind_group_layout = proc(pipeline: contract.Gpu_RenderPipeline, index: u32) -> contract.Gpu_BindGroupLayout {return contract.Gpu_BindGroupLayout(HANDLE)}
	contract.destroy_bind_group_layout = proc(layout: contract.Gpu_BindGroupLayout) {}
	contract.create_bind_group = proc(device: contract.Gpu_Device, layout: contract.Gpu_BindGroupLayout, entries: []contract.Gpu_Bind_Entry) -> contract.Gpu_BindGroup {return contract.Gpu_BindGroup(HANDLE)}
	contract.destroy_bind_group = proc(group: contract.Gpu_BindGroup) {}
	contract.create_sampler = proc(device: contract.Gpu_Device) -> contract.Gpu_Sampler {return contract.Gpu_Sampler(HANDLE)}
	contract.destroy_sampler = proc(sampler: contract.Gpu_Sampler) {}
	contract.begin_render_pass = proc(encoder: contract.Gpu_CommandEncoder, color_view: contract.Gpu_TextureView, clear_color: [4]f64, load_op: contract.Gpu_Load_Op) -> contract.Gpu_RenderPassEncoder {return contract.Gpu_RenderPassEncoder(HANDLE)}
	contract.end_render_pass = proc(pass: contract.Gpu_RenderPassEncoder) {}
	contract.render_set_pipeline = proc(pass: contract.Gpu_RenderPassEncoder, pipeline: contract.Gpu_RenderPipeline) {}
	contract.render_set_bind_group = proc(pass: contract.Gpu_RenderPassEncoder, index: u32, group: contract.Gpu_BindGroup) {}
	contract.render_set_vertex_buffer = proc(pass: contract.Gpu_RenderPassEncoder, slot: u32, buffer: contract.Gpu_Buffer, offset: u64) {}
	contract.render_set_scissor_rect = proc(pass: contract.Gpu_RenderPassEncoder, x, y, width, height: u32) {}
	contract.render_draw_range = proc(pass: contract.Gpu_RenderPassEncoder, vertex_count, instance_count, first_vertex, first_instance: u32) {draw_calls += 1}
}

// fail prints why the run is worthless and exits 1.
fail :: proc(format: string, args: ..any) -> ! {
	fmt.eprintfln(format, ..args)
	os.exit(1)
}

main :: proc() {
	bind_null_backend()
	slots := new([atlas.ATLAS_SLOT_COUNT]atlas.Atlas_Slot)
	for &s, i in slots {
		u0, v0, u1, v1 := atlas.atlas_slot_uv(u32(i), 19, 43)
		s = {u0 = u0, v0 = v0, u1 = u1, v1 = v1, draw_w = 19, advance = 19, valid = true}
	}
	target := contract.Gpu_TextureView(HANDLE)
	samples := make([]f64, SAMPLES)
	allocs: i64

	fmt.println("scenario            cmds  shapes  glyphs draws  median us     p99 us  allocs")
	for sc in SCENARIOS {
		f := new(Frame)
		dl.ui_draw_list_init(&f.list)
		if !chrome_gpu.chrome_renderer_init(&f.rend, contract.Gpu_Device(HANDLE), contract.Gpu_Queue(HANDLE), SCREEN_W, SCREEN_H, .BGRA8_Unorm) {
			fail("chrome renderer init failed")
		}
		if !chrome_gpu.chrome_renderer_set_atlas(&f.rend, target, 19, 43, slots) do fail("chrome atlas failed")
		for _ in 0 ..< WARMUP {
			if !frame(f, sc.build, target) do fail("%s: encode failed", sc.name)
		}
		if f.rend.sdf.instance_count == 0 || f.rend.batch.active_count == 0 do fail("%s: drew nothing", sc.name)

		for &s in samples {
			start := time.tick_now()
			ok := frame(f, sc.build, target)
			s = time.duration_microseconds(time.tick_since(start))
			if !ok do fail("%s: encode failed", sc.name)
		}

		// Apart from the timed frames: tracking costs time.
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		{
			context.allocator = mem.tracking_allocator(&track)
			context.temp_allocator = mem.tracking_allocator(&track)
			draw_calls = 0
			_ = frame(f, sc.build, target)
		}
		allocs += track.total_allocation_count

		slice.sort(samples)
		fmt.printfln(
			"%-18s %5d %7d %7d %5d %10.2f %10.2f %7d",
			sc.name,
			len(f.list.commands),
			f.rend.sdf.instance_count,
			f.rend.batch.active_count / 6,
			draw_calls,
			samples[SAMPLES / 2],
			samples[SAMPLES * 99 / 100],
			track.total_allocation_count,
		)
		mem.tracking_allocator_destroy(&track)
		chrome_gpu.chrome_renderer_destroy(&f.rend)
		dl.ui_draw_list_destroy(&f.list)
		free(f)
	}
	if allocs != 0 do fail("FAIL: a steady chrome frame must not allocate")
}

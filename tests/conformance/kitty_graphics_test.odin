package conformance

// Kitty graphics protocol — https://sw.kovidgoyal.net/kitty/graphics-protocol/
// Clause names follow the spec's sections; `kgp.<key|action>.<detail>`.

import "core:c"
import "core:encoding/base64"
import extension "../../src/core/terminal/extension"
import "core:fmt"
import "core:hash"
import "core:os"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:testing"
import "core:thread"
import "core:time"

// One RGBA pixel (10,20,30,255), the same pixel as RGB, as zlib, as PNG.
@(private = "file") PX_RGBA :: "ChQe/w=="
@(private = "file") PX_RGB  :: "ChQe"
@(private = "file") PX_ZLIB :: "eJzjEpH7DwABowE8"
@(private = "file") PX_PNG  :: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGPgEpH7DwABpAE8k4sOtwAAAABJRU5ErkJggg=="
@(private = "file") PX_RED  :: "/wAA/w=="

@(private = "file")
apc :: proc(ctrl: string, payload := "") -> string {
	return fmt.tprintf("\x1b_G%s;%s\x1b\\", ctrl, payload) if payload != "" else fmt.tprintf("\x1b_G%s\x1b\\", ctrl)
}

// put1 transmits a 1×1 image id and, when place, displays it with placement pid.
@(private = "file")
put1 :: proc(c: ^Ctx, id: u32, pid: u32 = 0, extra := "") {
	feed(c, apc(fmt.tprintf("a=t,i=%d,f=32,s=1,v=1,q=2", id), PX_RGBA))
	feed(c, apc(fmt.tprintf("a=p,i=%d,p=%d,q=2%s", id, pid, extra)))
}

@(private = "file")
ok_reply :: proc(id: u32) -> string { return fmt.tprintf("\x1b_Gi=%d;OK\x1b\\", id) }

@(private = "file")
temp_file :: proc(name: string, data: []u8) -> string {
	dir := os.get_env("TMPDIR", context.temp_allocator)
	if dir == "" do dir = "/tmp"
	dir = strings.trim_right(dir, "/")
	path := fmt.tprintf("%s/%s-%d", dir, name, os.get_pid())
	_ = os.write_entire_file(path, data)
	return path
}

@(private = "file")
b64 :: proc(s: string) -> string {
	return base64.encode(transmute([]u8)s, allocator = context.temp_allocator)
}

// png_header is a w×h PNG that ends after IHDR: kitty checks the size in the
// header (png-reader.c inflate_png_inner, right after png_read_info) before
// it inflates anything, so no pixel data is needed for the rejection.
@(private = "file")
png_header :: proc(w, h: u32) -> string {
	be :: proc(buf: ^[dynamic]u8, v: u32) { append(buf, u8(v >> 24), u8(v >> 16), u8(v >> 8), u8(v)) }
	chunk :: proc(buf: ^[dynamic]u8, kind: string, data: []u8) {
		be(buf, u32(len(data)))
		start := len(buf)
		append(buf, kind)
		append(buf, ..data)
		be(buf, hash.crc32(buf[start:]))
	}
	buf := make([dynamic]u8, context.temp_allocator)
	append(&buf, "\x89PNG\r\n\x1a\n")
	ihdr := make([dynamic]u8, context.temp_allocator)
	be(&ihdr, w)
	be(&ihdr, h)
	append(&ihdr, 8, 6, 0, 0, 0) // 8-bit RGBA, deflate, adaptive filter, no interlace
	chunk(&buf, "IHDR", ihdr[:])
	chunk(&buf, "IEND", nil)
	return base64.encode(buf[:], allocator = context.temp_allocator)
}

// shm_make creates a POSIX shared memory object name holding data.
@(private = "file")
shm_make :: proc(name: string, data: []u8) -> bool {
	c_name := strings.clone_to_cstring(name, context.temp_allocator)
	posix.shm_unlink(c_name)
	fd := posix.shm_open(c_name, {.CREAT, .EXCL, .RDWR}, c.uint(0o600)) // a C vararg: an int-sized mode
	if fd < 0 do return false
	defer posix.close(fd)
	if posix.ftruncate(fd, posix.off_t(len(data))) != .OK do return false
	ptr := posix.mmap(nil, uint(len(data)), {.READ, .WRITE}, {.SHARED}, fd, 0)
	if uintptr(ptr) == ~uintptr(0) do return false
	copy(([^]u8)(ptr)[:len(data)], data)
	posix.munmap(ptr, uint(len(data)))
	return true
}

// geometry_rejected: the transfer answers `want` for image id and stores
// nothing (frames > 0: the image keeps exactly that many frames).
@(private = "file")
geometry_rejected :: proc(c: ^Ctx, id: u32, ctrl, payload, want: string, frames := 0) -> bool {
	got := ask(c, apc(ctrl, payload))
	wanted := fmt.tprintf("\x1b_Gi=%d,r=%d;%s\x1b\\", id, frames + 1, want) if frames > 0 else fmt.tprintf("\x1b_Gi=%d;%s\x1b\\", id, want)
	img := image(c, id)
	kept := img == nil if frames == 0 else (img != nil && max(1, len(img.animation.frames)) == frames)
	if got != wanted {
		c.why = fmt.tprintf("%s: %s", ctrl, fmt_q(got, wanted))
	} else if !kept {
		c.why = fmt.tprintf("%s: the image was stored or changed", ctrl)
	}
	return got == wanted && kept
}

KITTY_GRAPHICS_CASES := [?]Case{
	// --- Transmission ---------------------------------------------------
	{id = "kgp.t.rgba32", spec = "f=32 RGBA, a=t stores without displaying", run = proc(c: ^Ctx) -> bool {
		r := ask(c, apc("a=t,i=1,f=32,s=1,v=1", PX_RGBA))
		return image(c, 1) != nil && placements(c, 1) == 0 && r == ok_reply(1)
	}},
	{id = "kgp.t.rgb24", spec = "f=24 RGB", run = proc(c: ^Ctx) -> bool {
		feed(c, apc("a=t,i=1,f=24,s=1,v=1", PX_RGB))
		return image(c, 1) != nil
	}},
	{id = "kgp.t.png", spec = "f=100 PNG, size from the PNG", run = proc(c: ^Ctx) -> bool {
		feed(c, apc("a=t,i=1,f=100", PX_PNG))
		img := image(c, 1)
		return img != nil && img.width == 1 && img.height == 1
	}},
	{id = "kgp.t.zlib", spec = "o=z deflate-compressed payload", run = proc(c: ^Ctx) -> bool {
		feed(c, apc("a=t,i=1,f=32,s=1,v=1,o=z", PX_ZLIB))
		return image(c, 1) != nil
	}},
	{id = "kgp.t.chunked", spec = "m=1 chunks; later chunks carry only m (and q)", run = proc(c: ^Ctx) -> bool {
		feed(c, apc("a=t,i=1,f=32,s=1,v=1,m=1", "ChQe"))
		if image(c, 1) != nil do return false
		feed(c, apc("m=0", "/w=="))
		return image(c, 1) != nil
	}},
	{id = "kgp.t.default-action", spec = "a defaults to t (transmit only)", run = proc(c: ^Ctx) -> bool {
		feed(c, apc("i=1,f=32,s=1,v=1", PX_RGBA))
		return image(c, 1) != nil && placements(c, 1) == 0
	}},
	{id = "kgp.T.chunked-keeps-action", spec = "later chunks carry only m: the first chunk's a=T still applies", run = proc(c: ^Ctx) -> bool {
		feed(c, apc("a=T,i=1,f=32,s=1,v=1,q=2,m=1", "ChQe"))
		feed(c, apc("m=0", "/w=="))
		return image(c, 1) != nil && placements(c, 1) == 1
	}},
	{id = "kgp.t.default-action-chunked", spec = "a missing on the first chunk is t for the whole transfer", run = proc(c: ^Ctx) -> bool {
		feed(c, apc("i=1,f=32,s=1,v=1,q=2,m=1", "ChQe"))
		feed(c, apc("m=0", "/w=="))
		return image(c, 1) != nil && placements(c, 1) == 0
	}},
	{id = "kgp.t.anonymous-silent", spec = "i=0 and no I: no response", run = proc(c: ^Ctx) -> bool {
		return ask(c, apc("a=t,f=32,s=1,v=1", PX_RGBA)) == ""
	}},
	// kitty graphics.c finish_command_response_with_keys answers only
	// `if (g->id || g->image_number)`: without i and I nothing is sent, errors included.
	{id = "kgp.t.anonymous-error-silent", spec = "i=0 and no I: no error response either", run = proc(c: ^Ctx) -> bool {
		bad_file := ask(c, apc("a=t,t=f,f=32,s=1,v=1", b64("/nonexistent/tty-graphics-protocol")))
		no_image := ask(c, apc("a=f,f=32,s=1,v=1", PX_RED))
		if bad_file != "" || no_image != "" do c.why = fmt.tprintf("got %q and %q, want none", bad_file, no_image)
		return bad_file == "" && no_image == ""
	}},
	// --- Failed loads ------------------------------------------------------
	// The spec answers a transfer with "OK if reading the pixel data succeeded
	// or an error message"; the codes follow kitty. graphics.c
	// process_image_data: raw data shorter than s*v*bytes is
	// ABRT_INSUFFICIENT_DATA, "ENODATA" for t=d and, for t=f/t/s
	// (is_file_transmission), the one file error "EBADF" (the spec: a file
	// "smaller than the client claimed" answers the same error as any other
	// read failure). inflate_zlib: a stream that does not end, or inflates to
	// another size than s*v*bytes, is ABRT(EINVAL). png-reader.c
	// read_png_error_handler: a PNG libpng rejects is "EBADPNG". The payload's
	// base64 never fails by itself: base64.h base64_decode8 ignores the
	// decoder's result, so a bad or cut payload decodes to fewer bytes and
	// fails as short data. load_image_data_from_file: a shm object that does
	// not open is FAIL_IMAGE_FILE, "EBADF". Nothing is stored in any case.
	{id = "kgp.t.short-data-error", spec = "too little raw pixel data: ENODATA, nothing stored",
	 run = proc(c: ^Ctx) -> bool {
		return geometry_rejected(c, 3, "a=t,i=3,f=32,s=2,v=2", PX_RGBA, "ENODATA") &&
			geometry_rejected(c, 3, "a=t,i=3,f=24,s=2,v=1", PX_RGB, "ENODATA") &&
			geometry_rejected(c, 3, "a=T,i=3,f=32,s=1,v=1", "ChQe", "ENODATA")
	}},
	{id = "kgp.t.no-data-enodata", spec = "a raw transfer with no payload at all: ENODATA",
	 run = proc(c: ^Ctx) -> bool {
		return geometry_rejected(c, 3, "a=t,i=3,f=32,s=1,v=1", "", "ENODATA")
	}},
	{id = "kgp.t.bad-base64-short", spec = "a payload that is not base64, or ends inside a group, decodes short: ENODATA",
	 run = proc(c: ^Ctx) -> bool {
		return geometry_rejected(c, 3, "a=t,i=3,f=32,s=1,v=1", "!!!!", "ENODATA") &&
			geometry_rejected(c, 3, "a=t,i=3,f=32,s=1,v=1", "ChQe/", "ENODATA")
	}},
	{id = "kgp.f.short-data-error", spec = "a=f: too little raw pixel data: ENODATA, the image keeps its frames",
	 run = proc(c: ^Ctx) -> bool {
		feed(c, apc("a=t,i=1,f=32,s=1,v=1,q=2", PX_RGBA))
		return geometry_rejected(c, 1, "a=f,i=1,f=32,s=1,v=1", "/wAA", "ENODATA", frames = 1)
	}},
	{id = "kgp.t.file-short-ebadf", spec = "t=f/t=t: a file smaller than s*v*bytes answers the file error EBADF",
	 run = proc(c: ^Ctx) -> bool {
		path := temp_file("tty-graphics-protocol-conf-short", {10, 20, 30, 255})
		defer os.remove(path)
		return geometry_rejected(c, 3, "a=t,i=3,t=f,f=32,s=2,v=2", b64(path), "EBADF")
	}},
	{id = "kgp.t.shm-short-ebadf", spec = "t=s: an object smaller than s*v*bytes answers the file error EBADF",
	 run = proc(c: ^Ctx) -> bool {
		// macOS rounds an object up to whole pages: the frame (64 KiB) is
		// larger than one page, the object a few bytes. macOS also caps a
		// name at 31 bytes.
		name := fmt.tprintf("/tgp-conf-short-%d", os.get_pid())
		if !shm_make(name, {10, 20, 30, 255}) do return false
		defer posix.shm_unlink(strings.clone_to_cstring(name, context.temp_allocator))
		return geometry_rejected(c, 3, "a=t,i=3,t=s,f=32,s=128,v=128", b64(name), "EBADF")
	}},
	{id = "kgp.t.shm-missing-ebadf", spec = "t=s: an object that does not open answers EBADF",
	 run = proc(c: ^Ctx) -> bool {
		return geometry_rejected(c, 3, "a=t,i=3,t=s,f=32,s=1,v=1", b64("/tgp-conf-none"), "EBADF")
	}},
	{id = "kgp.t.png-corrupt-ebadpng", spec = "f=100: data that is not a decodable PNG: EBADPNG",
	 run = proc(c: ^Ctx) -> bool {
		return geometry_rejected(c, 3, "a=t,i=3,f=100", "iVBORw0KGgoAAAAA", "EBADPNG") &&
			geometry_rejected(c, 3, "a=t,i=3,f=100", png_header(1, 1), "EBADPNG") &&
			geometry_rejected(c, 3, "a=t,i=3,f=100", "", "EBADPNG")
	}},
	{id = "kgp.t.zlib-corrupt-einval", spec = "o=z: a stream that does not inflate: EINVAL",
	 run = proc(c: ^Ctx) -> bool {
		return geometry_rejected(c, 3, "a=t,i=3,f=32,s=1,v=1,o=z", "AAAAAAAA", "EINVAL") &&
			geometry_rejected(c, 3, "a=t,i=3,f=32,s=1,v=1,o=z", PX_ZLIB[:8], "EINVAL")
	}},
	{id = "kgp.t.zlib-size-einval", spec = "o=z: data that inflates to another size than s*v*bytes: EINVAL",
	 run = proc(c: ^Ctx) -> bool {
		return geometry_rejected(c, 3, "a=t,i=3,f=32,s=2,v=2,o=z", PX_ZLIB, "EINVAL") &&
			geometry_rejected(c, 3, "a=t,i=3,f=24,s=1,v=1,o=z", PX_ZLIB, "EINVAL")
	}},
	{id = "kgp.t.file-zlib", spec = "o=z applies to the data of any medium: t=f inflates the file's data",
	 run = proc(c: ^Ctx) -> bool {
		data, _ := base64.decode(PX_ZLIB, allocator = context.temp_allocator)
		path := temp_file("tty-graphics-protocol-conf-z", data)
		defer os.remove(path)
		r := ask(c, apc("a=t,i=1,t=f,f=32,s=1,v=1,o=z", b64(path)))
		img := image(c, 1)
		if r != ok_reply(1) do c.why = fmt_q(r, ok_reply(1))
		return r == ok_reply(1) && img != nil && len(img.pixels) == 4 && img.pixels[0] == 10
	}},
	{id = "kgp.t.indexed-8-16", spec = `https://sw.kovidgoyal.net/kitty/graphics-protocol/ "Indexed color data": "With f=8 every pixel is a single byte, the palette index, and the image is fully opaque... With f=16 every pixel is two bytes, the palette index followed by the alpha (opacity) of the pixel... Animation and frame composition are not supported for images in these formats."`,
	 run = proc(c: ^Ctx) -> bool {
		// f=8: 1 byte per pixel (index 1 = ANSI red), opaque (alpha 255).
		r8 := ask(c, apc("a=t,i=1,f=8,s=1,v=1", b64("\x01")))
		img8 := image(c, 1)
		// f=16: 2 bytes per pixel (index 248 = default bg, alpha 128).
		r16 := ask(c, apc("a=t,i=2,f=16,s=1,v=1", b64("\xf8\x80")))
		img16 := image(c, 2)
		// Animation frame on indexed image is rejected with EINVAL (kitty/graphics.c).
		rf := ask(c, apc("a=f,i=1,f=32,s=1,v=1", PX_RGBA))
		return r8 == ok_reply(1) && img8 != nil && len(img8.pixels) == 4 && img8.pixels[3] == 255 &&
			r16 == ok_reply(2) && img16 != nil && len(img16.pixels) == 4 && img16.pixels[3] == 128 &&
			strings.contains(rf, "EINVAL")
	}},
	{id = "kgp.t.indexed-redraw", spec = `https://sw.kovidgoyal.net/kitty/graphics-protocol/ "Indexed color data": "The image is drawn using the current colors of the terminal and is automatically redrawn when they change"`,
	 gap = "indexed colours are resolved at load, not redrawn on a palette change",
	 run = proc(c: ^Ctx) -> bool {
		feed(c, apc("a=t,i=1,f=8,s=1,v=1,q=2", b64("\x01")))
		feed(c, "\x1b]4;1;rgb:12/34/56\x1b\\")
		img := image(c, 1)
		return img != nil && len(img.pixels) == 4 &&
			img.pixels[0] == 0x12 && img.pixels[1] == 0x34 && img.pixels[2] == 0x56
	}},
	{id = "kgp.t.unknown-format-einval", spec = `https://sw.kovidgoyal.net/kitty/graphics-protocol/ "Control data reference": "f: The format in which the image data is sent (8, 16, 24, 32, 100)."; kitty/graphics.c:919 default: ABRT("EINVAL", "Unknown image format: %u", data_fmt)`,
	 run = proc(c: ^Ctx) -> bool {
		return strings.contains(ask(c, apc("a=t,i=1,f=7,s=1,v=1", PX_RGBA)), "EINVAL") && image(c, 1) == nil
	}},
	{id = "kgp.t.image-number", spec = `https://sw.kovidgoyal.net/kitty/graphics-protocol/ "Requesting image ids from the terminal": "When creating a new image, even if an existing image has the same number a new one is created. And the terminal will reply with the id of the newly created image. For example, when creating an image with I=13, the terminal will send the response: <ESC>_Gi=99,I=13;OK<ESC>\\"`,
	 run = proc(c: ^Ctx) -> bool {
		r1 := ask(c, apc("a=t,I=13,f=32,s=1,v=1", PX_RGBA))
		r2 := ask(c, apc("a=t,I=13,f=32,s=1,v=1", PX_RED))
		return strings.has_prefix(r1, "\x1b_Gi=") && strings.contains(r1, ",I=13;OK") &&
			strings.has_prefix(r2, "\x1b_Gi=") && strings.contains(r2, ",I=13;OK") &&
			r1 != r2
	}},
	{id = "kgp.t.i-and-I-einval", spec = `https://sw.kovidgoyal.net/kitty/graphics-protocol/ "Requesting image ids from the terminal": "Specifying both i and I keys in any command is an error. The terminal must reply with an EINVAL error message, unless silenced."; kitty/graphics.c:3124-3127`,
	 run = proc(c: ^Ctx) -> bool {
		return strings.contains(ask(c, apc("a=t,i=4,I=13,f=32,s=1,v=1", PX_RGBA)), "EINVAL")
	}},
	{id = "kgp.t.file", spec = "t=f reads a regular file", run = proc(c: ^Ctx) -> bool {
		path := temp_file("tty-graphics-protocol-conf-f", {10, 20, 30, 255})
		defer os.remove(path)
		feed(c, apc("a=t,i=1,t=f,f=32,s=1,v=1", b64(path)))
		return image(c, 1) != nil
	}},
	{id = "kgp.t.file-offset", spec = `https://sw.kovidgoyal.net/kitty/graphics-protocol/ "Local client": "The client can also specify a size and offset to tell the terminal emulator to only read a part of the specified file. This is done using the S and O keys respectively."; kitty/graphics.c:407-447`,
	 run = proc(c: ^Ctx) -> bool {
		path := temp_file("tty-graphics-protocol-conf-o", {0, 0, 0, 0, 10, 20, 30, 255})
		defer os.remove(path)
		feed(c, apc("a=t,i=1,t=f,f=32,s=1,v=1,S=4,O=4", b64(path)))
		img := image(c, 1)
		return img != nil && len(img.pixels) >= 4 && img.pixels[0] == 10
	}},
	{id = "kgp.t.tempfile-deleted", spec = "t=t: the file is deleted after reading", run = proc(c: ^Ctx) -> bool {
		path := temp_file("tty-graphics-protocol-conf-t", {10, 20, 30, 255})
		feed(c, apc("a=t,i=1,t=t,f=32,s=1,v=1", b64(path)))
		gone := !os.exists(path)
		if !gone do os.remove(path)
		return image(c, 1) != nil && gone
	}},
	{id = "kgp.t.tempfile-name-guard", spec = "t=t should delete only a temp-dir file whose path contains tty-graphics-protocol (security)",
	 run = proc(c: ^Ctx) -> bool {
		path := temp_file("term-conf-not-doomed", {10, 20, 30, 255})
		defer os.remove(path)
		feed(c, apc("a=t,i=1,t=t,f=32,s=1,v=1", b64(path)))
		return os.exists(path)
	}},

	{id = "kgp.t.tempfile-unguarded-still-read", spec = "the guard only limits deletion: the file is still read", run = proc(c: ^Ctx) -> bool {
		path := temp_file("term-conf-kept", {10, 20, 30, 255})
		defer os.remove(path)
		feed(c, apc("a=t,i=1,t=t,f=32,s=1,v=1", b64(path)))
		return image(c, 1) != nil
	}},
	{id = "kgp.t.file-symlink", spec = "file media must follow symlinks", run = proc(c: ^Ctx) -> bool {
		target := temp_file("tty-graphics-protocol-conf-target", {10, 20, 30, 255})
		defer os.remove(target)
		link := strings.concatenate({target, "-link"}, context.temp_allocator)
		if os.symlink(target, link) != nil do return false
		defer os.remove(link)
		feed(c, apc("a=t,i=1,t=f,f=32,s=1,v=1", b64(link)))
		return image(c, 1) != nil
	}},
	{id = "kgp.t.file-special-refused", spec = "special files must be refused (only regular files)", run = proc(c: ^Ctx) -> bool {
		feed(c, apc("a=t,i=1,t=f,f=32,s=1,v=1", b64("/dev/zero")))
		return image(c, 1) == nil
	}},
	{id = "kgp.t.file-check-before-open", spec = "path checks should run before the file is opened (a FIFO must not block the terminal)",
	 run = proc(c: ^Ctx) -> bool {
		path := temp_file("tty-graphics-protocol-conf-fifo", nil)
		cpath := strings.clone_to_cstring(path, context.temp_allocator)
		posix.unlink(cpath)
		if posix.mkfifo(cpath, {.IRUSR, .IWUSR}) != .OK do return false
		defer posix.unlink(cpath)

		Job :: struct { c: ^Ctx, seq: string, done: bool }
		job := Job{c = c, seq = apc("a=t,i=1,t=f,f=32,s=1,v=1", b64(path))}
		thr := thread.create_and_start_with_poly_data(&job, proc(j: ^Job) {
			feed(j.c, j.seq)
			sync.atomic_store(&j.done, true)
		})
		for _ in 0..<100 {
			if sync.atomic_load(&job.done) do break
			time.sleep(10 * time.Millisecond)
		}
		finished := sync.atomic_load(&job.done)
		if !finished {
			// The feed is stuck in open(): a writer releases it so the test ends.
			c.why = "feeding the FIFO path blocked the parser for 1 s"
			if fd := posix.open(cpath, {.WRONLY, .NONBLOCK}); fd >= 0 do posix.close(fd)
		}
		thread.join(thr)
		thread.destroy(thr)
		return finished && image(c, 1) == nil
	}},
	{id = "kgp.t.file-read-error", spec = "a failed read must answer an error (kitty: EBADF)", run = proc(c: ^Ctx) -> bool {
		r := ask(c, apc("a=t,i=1,t=f,f=32,s=1,v=1", b64("/nonexistent/tty-graphics-protocol")))
		if r != "\x1b_Gi=1;EBADF\x1b\\" do c.why = fmt_q(r, "\x1b_Gi=1;EBADF\x1b\\")
		return r == "\x1b_Gi=1;EBADF\x1b\\"
	}},
	{id = "kgp.t.no-ok-on-failure", spec = "OK only when the image loaded: a corrupt PNG never answers OK", run = proc(c: ^Ctx) -> bool {
		r := ask(c, apc("a=t,i=1,f=100", "iVBORw0KGgoAAAAA"))
		return image(c, 1) == nil && !strings.contains(r, ";OK")
	}},
	{id = "kgp.t.file-read-error-identical", spec = "every read failure must answer one identical error", run = proc(c: ^Ctx) -> bool {
		missing := ask(c, apc("a=t,i=1,t=f,f=32,s=1,v=1", b64("/nonexistent/tty-graphics-protocol")))
		special := ask(c, apc("a=t,i=1,t=f,f=32,s=1,v=1", b64("/dev/zero")))
		relative := ask(c, apc("a=t,i=1,t=t,f=32,s=1,v=1", b64("tty-graphics-protocol")))
		return strings.has_prefix(missing, "\x1b_Gi=1;E") && missing == special && special == relative
	}},
	{id = "kgp.f.file-read-error", spec = "a frame from an unreadable file answers the same error", run = proc(c: ^Ctx) -> bool {
		feed(c, apc("a=t,i=1,f=32,s=1,v=1,q=2", PX_RGBA))
		return expect_reply(c, apc("a=f,i=1,t=f,f=32,s=1,v=1", b64("/nonexistent/tty-graphics-protocol")), "\x1b_Gi=1,r=2;EBADF\x1b\\")
	}},

	// --- Geometry limits ---------------------------------------------------
	// The spec answers a transfer with "OK if reading the pixel data succeeded
	// or an error message" and leaves the code open; these follow kitty
	// graphics.c: zero raw geometry is initialize_load_data `ABRT("EINVAL",
	// "Zero width/height not allowed")`, a side over the limit is
	// handle_add_command and handle_animation_frame_load_command
	// `ABRT("EINVAL", "Image too large, width or height greater than %u")`,
	// and a PNG over it is png-reader.c `ABRT(ENOMEM, "PNG image is too
	// large")`. Term's per-image pixel cap (KITTY_MAX_PIXELS) answers as its
	// side cap does. Nothing is stored either way (kitty_security_test.odin).
	{id = "kgp.t.zero-size-einval", spec = "zero (or negative, read as 0) width or height: EINVAL",
	 run = proc(c: ^Ctx) -> bool {
		return geometry_rejected(c, 5, "a=t,i=5,f=32,s=0,v=1", PX_RGBA, "EINVAL") &&
			geometry_rejected(c, 5, "a=t,i=5,f=32,s=1,v=0", PX_RGBA, "EINVAL") &&
			geometry_rejected(c, 5, "a=t,i=5,f=24,s=-1,v=1", PX_RGB, "EINVAL") &&
			geometry_rejected(c, 5, "a=t,i=5,f=32", PX_RGBA, "EINVAL")
	}},
	{id = "kgp.t.dimension-cap-einval", spec = "a width or height over the terminal's limit: EINVAL",
	 run = proc(c: ^Ctx) -> bool {
		return geometry_rejected(c, 5, "a=t,i=5,f=32,s=100000,v=1", PX_RGBA, "EINVAL") &&
			geometry_rejected(c, 5, "a=T,i=5,f=32,s=1,v=8193", PX_RGBA, "EINVAL")
	}},
	{id = "kgp.t.pixel-cap-einval", spec = "a pixel count over the terminal's per-image cap: EINVAL",
	 run = proc(c: ^Ctx) -> bool {
		return geometry_rejected(c, 5, "a=t,i=5,f=32,s=5000,v=5000", PX_RGBA, "EINVAL")
	}},
	{id = "kgp.t.png-over-cap-enomem", spec = "f=100: a PNG whose size is over the limit: ENOMEM",
	 run = proc(c: ^Ctx) -> bool {
		return geometry_rejected(c, 5, "a=t,i=5,f=100", png_header(8193, 1), "ENOMEM") &&
			geometry_rejected(c, 5, "a=t,i=5,f=100", png_header(5000, 5000), "ENOMEM")
	}},
	{id = "kgp.f.zero-size-einval", spec = "a=f: zero width or height: EINVAL",
	 run = proc(c: ^Ctx) -> bool {
		feed(c, apc("a=t,i=1,f=32,s=1,v=1,q=2", PX_RGBA))
		return geometry_rejected(c, 1, "a=f,i=1,f=32,s=0,v=1", PX_RED, "EINVAL", frames = 1) &&
			geometry_rejected(c, 1, "a=f,i=1,f=32,s=1,v=0", PX_RED, "EINVAL", frames = 1)
	}},
	{id = "kgp.f.dimension-cap-einval", spec = "a=f: a width or height over the limit: EINVAL",
	 run = proc(c: ^Ctx) -> bool {
		feed(c, apc("a=t,i=1,f=32,s=1,v=1,q=2", PX_RGBA))
		return geometry_rejected(c, 1, "a=f,i=1,f=32,s=100000,v=1", PX_RED, "EINVAL", frames = 1)
	}},
	{id = "kgp.f.pixel-cap-einval", spec = "a=f: a pixel count over the per-image cap: EINVAL",
	 run = proc(c: ^Ctx) -> bool {
		feed(c, apc("a=t,i=1,f=32,s=1,v=1,q=2", PX_RGBA))
		return geometry_rejected(c, 1, "a=f,i=1,f=32,s=5000,v=5000", PX_RED, "EINVAL", frames = 1)
	}},
	{id = "kgp.f.png-over-cap-enomem", spec = "a=f, f=100: a PNG over the limit: ENOMEM",
	 run = proc(c: ^Ctx) -> bool {
		feed(c, apc("a=t,i=1,f=32,s=1,v=1,q=2", PX_RGBA))
		return geometry_rejected(c, 1, "a=f,i=1,f=100", png_header(8193, 1), "ENOMEM", frames = 1)
	}},
	{id = "kgp.t.geometry-error-q2-silent", spec = "q=2 silences the geometry errors too", run = proc(c: ^Ctx) -> bool {
		r := ask(c, apc("a=t,i=5,f=32,s=100000,v=1,q=2", PX_RGBA))
		return r == "" && image(c, 5) == nil
	}},

	// --- Responses and quiet ---------------------------------------------
	{id = "kgp.q.1-no-ok", spec = "q=1 suppresses OK", run = proc(c: ^Ctx) -> bool {
		return ask(c, apc("a=t,i=1,f=32,s=1,v=1,q=1", PX_RGBA)) == ""
	}},
	{id = "kgp.q.1-keeps-errors", spec = "q=1 still reports failures", run = proc(c: ^Ctx) -> bool {
		return strings.has_prefix(ask(c, apc("a=f,i=99,f=32,s=1,v=1,q=1", PX_RED)), "\x1b_Gi=99;E")
	}},
	{id = "kgp.q.2-no-errors", spec = "q=2 suppresses failure responses", run = proc(c: ^Ctx) -> bool {
		no_image := ask(c, apc("a=f,i=99,f=32,s=1,v=1,q=2", PX_RED))
		bad_file := ask(c, apc("a=t,i=6,t=f,f=32,s=1,v=1,q=2", b64("/nonexistent/tty-graphics-protocol")))
		if no_image != "" || bad_file != "" do c.why = fmt.tprintf("got %q and %q, want none", no_image, bad_file)
		return no_image == "" && bad_file == ""
	}},
	// The spec's Unicode-placeholder section: "in quiet mode (q=2) so that there
	// are no responses from the terminal"; kitty: `if (is_ok_response || g->quiet > 1) return NULL`.
	{id = "kgp.q.2-no-ok", spec = "q=2 sends no response at all, OK included", run = proc(c: ^Ctx) -> bool {
		return ask(c, apc("a=t,i=1,f=32,s=1,v=1,q=2", PX_RGBA)) == ""
	}},
	{id = "kgp.q.1-query-no-ok", spec = "q applies to every command: a=q with q=1 answers no OK", run = proc(c: ^Ctx) -> bool {
		return ask(c, apc("a=q,i=31,s=1,v=1,f=24,t=d,q=1", PX_RGB)) == ""
	}},
	{id = "kgp.p.with-placement-reply", spec = "reply names p when a placement id was given", run = proc(c: ^Ctx) -> bool {
		feed(c, apc("a=t,i=1,f=32,s=1,v=1,q=2", PX_RGBA))
		return expect_reply(c, apc("a=p,i=1,p=7"), "\x1b_Gi=1,p=7;OK\x1b\\")
	}},
	{id = "kgp.p.missing-enoent", spec = `https://sw.kovidgoyal.net/kitty/graphics-protocol/ "Display images on screen": "<ESC>_Gi=<id>;ENOENT:<some detailed error msg><ESC>\\ when the image with the specified id was not found."; kitty/graphics.c:1453-1456`,
	 run = proc(c: ^Ctx) -> bool {
		return strings.has_prefix(ask(c, apc("a=p,i=99")), "\x1b_Gi=99;ENOENT")
	}},

	// --- Query -----------------------------------------------------------
	{id = "kgp.a=q.ok-not-stored", spec = "a=q loads, answers OK, never stores", run = proc(c: ^Ctx) -> bool {
		r := ask(c, apc("a=q,i=31,s=1,v=1,f=24,t=d", PX_RGB))
		return r == ok_reply(31) && image(c, 31) == nil
	}},
	{id = "kgp.a=q.validates", spec = `https://sw.kovidgoyal.net/kitty/graphics-protocol/ "Querying support and available transmission mediums": "use the query action, set a=q. Then the terminal emulator will try to load the image and respond with either OK or an error, as above, but it will not replace an existing image with the same id, nor will it store the image."; kitty/graphics.c:3156-3164`,
	 run = proc(c: ^Ctx) -> bool {
		return strings.has_prefix(ask(c, apc("a=q,i=32,s=2,v=2,f=24", PX_RGB)), "\x1b_Gi=32;E")
	}},
	{id = "kgp.a=q.no-id-silent", spec = "a=q needs i; without i or I the query is malformed and gets no reply", run = proc(c: ^Ctx) -> bool {
		return ask(c, apc("a=q,s=1,v=1,f=24,t=d", PX_RGB)) == ""
	}},
	{id = "kgp.a=q.no-replace", spec = "a=q never replaces an image with the same id", run = proc(c: ^Ctx) -> bool {
		feed(c, apc("a=t,i=1,f=32,s=1,v=1,q=2", PX_RGBA))
		feed(c, apc("a=q,i=1,f=32,s=2,v=1,q=2", "ChQe/woUHv8="))
		img := image(c, 1)
		return img != nil && img.width == 1
	}},
	{id = "kgp.a=q.feature-e", spec = `https://sw.kovidgoyal.net/kitty/graphics-protocol/ "Querying support for protocol features": "send a feature query: a query action with the e key set to the action you are interested in... The terminal emulator will include in its reply every key from the feature query that has a non-default value which it supports for that action, with that value, as well as e itself"; kitty/graphics.c:1050-1146,3150-3155`,
	 run = proc(c: ^Ctx) -> bool {
		r_t := ask(c, apc("a=q,i=40,e=T,U=1,C=1"))
		r_unsup := ask(c, apc("a=q,i=41,e=T,f=42,C=7"))
		r_bad_act := ask(c, apc("a=q,i=42,e=z,r=1"))
		return strings.has_prefix(r_t, "\x1b_Gi=40,") &&
			strings.contains(r_t, "e=T") &&
			strings.contains(r_t, "U=1") &&
			strings.contains(r_t, "C=1") &&
			strings.has_suffix(r_t, ";OK\x1b\\") &&
			strings.contains(r_unsup, "e=T") &&
			!strings.contains(r_unsup, "f=42") &&
			!strings.contains(r_unsup, "C=7") &&
			!strings.contains(r_bad_act, "e=") &&
			strings.has_suffix(r_bad_act, ";OK\x1b\\")
	}},
	{id = "kgp.a=q.feature-e-placement", spec = `https://sw.kovidgoyal.net/kitty/graphics-protocol/ "Querying support for protocol features": "The terminal emulator will include in its reply every key from the feature query that has a non-default value which it supports for that action, with that value"; kitty/graphics.c:1096-1113 (X, Y, P, Q, H, V for e=T and e=p)`,
	 run = proc(c: ^Ctx) -> bool {
		r_p := ask(c, apc("a=q,i=43,e=p,X=3,Y=4,P=1,Q=2,H=-1,V=2"))
		r_T := ask(c, apc("a=q,i=44,e=T,X=3,Y=4,P=1,Q=2,H=2,V=-3"))
		r_def := ask(c, apc("a=q,i=45,e=p,X=0,Y=0,P=0,Q=0,H=0,V=0"))
		r_t := ask(c, apc("a=q,i=46,e=t,X=3,Y=4,P=1,Q=2,H=1,V=1"))
		return strings.contains(r_p, "e=p") &&
			strings.contains(r_p, "X=3") && strings.contains(r_p, "Y=4") &&
			strings.contains(r_p, "P=1") && strings.contains(r_p, "Q=2") &&
			strings.contains(r_p, "H=-1") && strings.contains(r_p, "V=2") &&
			strings.has_suffix(r_p, ";OK\x1b\\") &&
			strings.contains(r_T, "e=T") &&
			strings.contains(r_T, "X=3") && strings.contains(r_T, "Y=4") &&
			strings.contains(r_T, "P=1") && strings.contains(r_T, "Q=2") &&
			strings.contains(r_T, "H=2") && strings.contains(r_T, "V=-3") &&
			!strings.contains(r_def, "X=") && !strings.contains(r_def, "P=") && !strings.contains(r_def, "H=") &&
			!strings.contains(r_t, "X=") && !strings.contains(r_t, "P=") && !strings.contains(r_t, "H=")
	}},
	{id = "kgp.a=q.feature-e-animation", spec = `https://sw.kovidgoyal.net/kitty/graphics-protocol/ "Animation": "Clients can detect support for animation by sending feature queries with e=f, e=a and e=c for loading frames, controlling animations and composing frames, respectively."; kitty/graphics.c:1075-1094,1114-1138 (commit d8b932e2)`,
	 run = proc(c: ^Ctx) -> bool {
		r_f := ask(c, apc("a=q,i=47,e=f,x=1,y=2,c=1,r=2,z=-1,X=1,Y=255,f=8"))
		r_a := ask(c, apc("a=q,i=48,e=a,s=2,v=3,r=1,c=2,z=50"))
		r_c := ask(c, apc("a=q,i=49,e=c,r=1,c=2,x=1,y=2,w=3,h=4,X=5,Y=6,C=1"))
		r_df := ask(c, apc("a=q,i=50,e=d,d=f"))
		r_dF := ask(c, apc("a=q,i=51,e=d,d=F"))
		return strings.contains(r_f, "e=f") && strings.contains(r_f, "x=1") && strings.contains(r_f, "y=2") &&
			strings.contains(r_f, "c=1") && strings.contains(r_f, "r=2") && strings.contains(r_f, "z=-1") &&
			strings.contains(r_f, "X=1") && strings.contains(r_f, "Y=255") && !strings.contains(r_f, "f=8") &&
			strings.has_suffix(r_f, ";OK\x1b\\") &&
			strings.contains(r_a, "e=a") && strings.contains(r_a, "s=2") && strings.contains(r_a, "v=3") &&
			strings.contains(r_a, "r=1") && strings.contains(r_a, "c=2") && strings.contains(r_a, "z=50") &&
			strings.has_suffix(r_a, ";OK\x1b\\") &&
			strings.contains(r_c, "e=c") && strings.contains(r_c, "r=1") && strings.contains(r_c, "c=2") &&
			strings.contains(r_c, "x=1") && strings.contains(r_c, "y=2") && strings.contains(r_c, "w=3") &&
			strings.contains(r_c, "h=4") && strings.contains(r_c, "X=5") && strings.contains(r_c, "Y=6") &&
			strings.contains(r_c, "C=1") && strings.has_suffix(r_c, ";OK\x1b\\") &&
			strings.contains(r_df, "e=d") && strings.contains(r_df, "d=f") &&
			strings.contains(r_dF, "e=d") && strings.contains(r_dF, "d=F")
	}},

	// --- Display ---------------------------------------------------------
	{id = "kgp.T.displays", spec = "a=T transmits and displays", run = proc(c: ^Ctx) -> bool {
		feed(c, apc("a=T,i=1,f=32,s=1,v=1,q=2", PX_RGBA))
		return placements(c, 1) == 1
	}},
	{id = "kgp.p.put", spec = "a=p displays a stored image", run = proc(c: ^Ctx) -> bool {
		put1(c, 1, 7)
		return placement(c, 1, 7) != nil
	}},
	{id = "kgp.p.at-cursor", spec = "placement starts at the cursor cell", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[5;10H")
		put1(c, 1, 7)
		p := placement(c, 1, 7)
		return p != nil && p.y_row == 4 && p.x_col == 9
	}},
	{id = "kgp.p.cols-rows", spec = "c/r give the cell span", run = proc(c: ^Ctx) -> bool {
		put1(c, 1, 7, ",c=4,r=2")
		p := placement(c, 1, 7)
		return p != nil && p.cols == 4 && p.rows == 2
	}},
	{id = "kgp.p.source-rect", spec = "x/y/w/h select the source rectangle", run = proc(c: ^Ctx) -> bool {
		put1(c, 1, 7, ",x=0,y=0,w=1,h=1")
		p := placement(c, 1, 7)
		return p != nil && p.src_w == 1 && p.src_h == 1
	}},
	{id = "kgp.p.z-index", spec = "z is a signed 32-bit z-index", run = proc(c: ^Ctx) -> bool {
		put1(c, 1, 7, ",z=-1073741825")
		p := placement(c, 1, 7)
		return p != nil && p.z_index == -1073741825
	}},
	{id = "kgp.p.cell-offset", spec = `https://sw.kovidgoyal.net/kitty/graphics-protocol/ "Controlling displayed image layout": "You can also specify extra X=3 and Y=4 pixel offsets to display from a different origin within the cell. Note that the offsets must be smaller than the size of the cell... if you specify a start cell offset via the X,Y keys, it is not added to the number of rows/columns."; kitty/graphics.c:1525-1526`,
	 run = proc(c: ^Ctx) -> bool {
		put1(c, 1, 7, ",X=3,Y=4,c=2,r=2")
		p := placement(c, 1, 7)
		return p != nil && p.cell_x_offset == 3 && p.cell_y_offset == 4 && p.cols == 2 && p.rows == 2
	}},
	{id = "kgp.p.cell-offset-clamped", spec = `https://sw.kovidgoyal.net/kitty/graphics-protocol/ "Controlling displayed image layout": "Note that the offsets must be smaller than the size of the cell."; kitty/graphics.c:1525-1526 (MIN(g->cell_x_offset, cell.width - 1))`,
	 run = proc(c: ^Ctx) -> bool {
		put1(c, 1, 7, ",X=50,Y=50")
		p := placement(c, 1, 7)
		// Ctx opens with 80x24 cells of 10x20 pixels.
		return p != nil && p.cell_x_offset == 9 && p.cell_y_offset == 19
	}},
	{id = "kgp.p.same-id-replaces", spec = "a put with an existing i,p moves that placement", run = proc(c: ^Ctx) -> bool {
		put1(c, 1, 7)
		feed(c, "\x1b[3;3H")
		feed(c, apc("a=p,i=1,p=7,q=2"))
		p := placement(c, 1, 7)
		return placements(c, 1) == 1 && p != nil && p.y_row == 2
	}},
	{id = "kgp.C.0-moves-cursor", spec = "C=0 moves the cursor past the image", run = proc(c: ^Ctx) -> bool {
		put1(c, 1, 7, ",c=3,r=2")
		row, col := cursor(c)
		return row != 0 || col != 0
	}},
	{id = "kgp.C.1-keeps-cursor", spec = "C=1 leaves the cursor where it was", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[2;2H")
		put1(c, 1, 7, ",c=3,r=2,C=1")
		row, col := cursor(c)
		return row == 1 && col == 1
	}},
	{id = "kgp.p.relative", spec = `https://sw.kovidgoyal.net/kitty/graphics-protocol/ "Relative placements": "use the P=<image_id>,Q=<placement_id> keys... offset from the parent's location by a specified number of cells, using the H and V keys for horizontal and vertical displacement. Positive values move right and down. Negative values move left and up."; kitty/graphics.c:1463-1535`,
	 run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[4;5H")
		put1(c, 1, 7)
		feed(c, apc("a=t,i=2,f=32,s=1,v=1,q=2", PX_RGBA))
		r := ask(c, apc("a=p,i=2,p=1,P=1,Q=7,H=2,V=1"))
		par, ch := placement(c, 1, 7), placement(c, 2, 1)
		return r == "\x1b_Gi=2,p=1;OK\x1b\\" && par != nil && ch != nil &&
			ch.x_col == par.x_col + 2 && ch.y_row == par.y_row + 1
	}},
	{id = "kgp.p.relative-default-offsets", spec = `https://sw.kovidgoyal.net/kitty/graphics-protocol/ "Relative placements" & "Control data reference": H/V default to 0 (origin is parent's top-left cell), negative H/V move left/up; omitting Q binds to the parent image's first placement (kitty/graphics.c:1473-1486, kitty_tests/graphics.py:1098-1108)`,
	 run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[5;6H")
		put1(c, 1, 7)
		feed(c, apc("a=t,i=2,f=32,s=1,v=1,q=2", PX_RGBA))
		r0 := ask(c, apc("a=p,i=2,p=1,P=1"))
		r_neg := ask(c, apc("a=p,i=2,p=2,P=1,Q=7,H=-2,V=-3"))
		par, c0, cn := placement(c, 1, 7), placement(c, 2, 1), placement(c, 2, 2)
		return strings.has_suffix(r0, ";OK\x1b\\") && strings.has_suffix(r_neg, ";OK\x1b\\") &&
			par != nil && c0 != nil && cn != nil &&
			c0.x_col == par.x_col && c0.y_row == par.y_row &&
			cn.x_col == par.x_col - 2 && cn.y_row == par.y_row - 3
	}},
	{id = "kgp.p.relative-cursor-unchanged", spec = `https://sw.kovidgoyal.net/kitty/graphics-protocol/ "Relative placements": "the cursor must not move after a relative position, regardless of the value of the C key to control cursor movement."; kitty/graphics.c:1546-1552`,
	 run = proc(c: ^Ctx) -> bool {
		put1(c, 1, 7, ",C=1")
		feed(c, "\x1b[3;4H")
		feed(c, apc("a=t,i=2,f=32,s=1,v=1,q=2", PX_RGBA))
		feed(c, apc("a=p,i=2,p=1,P=1,Q=7,c=3,r=2,C=0,q=2"))
		row, col := cursor(c)
		return row == 2 && col == 3
	}},
	{id = "kgp.p.relative-missing-parent", spec = `https://sw.kovidgoyal.net/kitty/graphics-protocol/ "Relative placements": "If a client attempts to create a reference to a placement that does not exist the terminal must respond with the ENOPARENT error code."; kitty/graphics.c:1463-1484`,
	 run = proc(c: ^Ctx) -> bool {
		feed(c, apc("a=t,i=1,f=32,s=1,v=1,q=2", PX_RGBA)) // image 1 with no placements
		feed(c, apc("a=t,i=2,f=32,s=1,v=1,q=2", PX_RGBA))
		r_no_img := ask(c, apc("a=p,i=2,p=1,P=9,Q=9"))
		r_no_pl := ask(c, apc("a=p,i=2,p=2,P=1"))
		feed(c, apc("a=p,i=1,p=7,q=2"))
		r_bad_q := ask(c, apc("a=p,i=2,p=3,P=1,Q=99"))
		return strings.contains(r_no_img, "ENOPARENT") &&
			strings.contains(r_no_pl, "ENOPARENT") &&
			strings.contains(r_bad_q, "ENOPARENT") &&
			placements(c, 2) == 0
	}},
	{id = "kgp.p.relative-self-parent", spec = `https://sw.kovidgoyal.net/kitty/graphics-protocol/ "Relative placements"; kitty/graphics.c:1494-1497 ("Put command refers to itself as its own parent": EINVAL); kitty_tests/graphics.py:1091`,
	 run = proc(c: ^Ctx) -> bool {
		put1(c, 1, 7)
		r := ask(c, apc("a=p,i=1,p=7,P=1,Q=7"))
		return strings.contains(r, "EINVAL") && placement(c, 1, 7) != nil
	}},
	{id = "kgp.p.relative-chain", spec = `https://sw.kovidgoyal.net/kitty/graphics-protocol/ "Relative placements": "When the parent placement moves, the relative placement moves along with it... A relative placement can refer to another relative placement as its parent. Thus the relative placements can form a chain."; kitty/graphics.c:1589-1623`,
	 run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[2;3H")
		put1(c, 1, 1)
		feed(c, apc("a=p,i=1,p=2,P=1,Q=1,H=2,V=1,q=2"))
		feed(c, apc("a=p,i=1,p=3,P=1,Q=2,H=-1,V=2,q=2"))
		p3 := placement(c, 1, 3)
		if p3 == nil || p3.x_col != 3 || p3.y_row != 4 do return false
		// Move root placement (1, 1) to row 6, col 8 (0-based 5, 7)
		feed(c, "\x1b[6;8H")
		feed(c, apc("a=p,i=1,p=1,q=2"))
		p2, p3_after := placement(c, 1, 2), placement(c, 1, 3)
		return p2 != nil && p2.x_col == 9 && p2.y_row == 6 &&
			p3_after != nil && p3_after.x_col == 8 && p3_after.y_row == 8
	}},
	{id = "kgp.p.relative-cycle", spec = `https://sw.kovidgoyal.net/kitty/graphics-protocol/ "Relative placements": "Terminals are required to reject the creation of a relative placement that would create a cycle... In such cases, the terminal must respond with the ECYCLE error code."; kitty/graphics.c:1416-1423,1498-1506`,
	 run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[2;2H")
		put1(c, 1, 1)
		feed(c, apc("a=p,i=1,p=2,P=1,Q=1,H=1,V=0,q=2"))
		feed(c, apc("a=p,i=1,p=3,P=1,Q=2,H=1,V=0,q=2"))
		r := ask(c, apc("a=p,i=1,p=1,P=1,Q=3"))
		p1, p3 := placement(c, 1, 1), placement(c, 1, 3)
		return strings.contains(r, "ECYCLE") && p1 != nil && p1.x_col == 1 && p3 != nil && p3.x_col == 3
	}},
	{id = "kgp.p.relative-toodeep", spec = `https://sw.kovidgoyal.net/kitty/graphics-protocol/ "Relative placements": "implementation must allow a chain of length at least 8. If the implementation max depth is exceeded, the terminal must respond with the ETOODEEP error code."; kitty/graphics.c:83,1424-1427`,
	 run = proc(c: ^Ctx) -> bool {
		put1(c, 1, 1) // depth 0 (root)
		for i in u32(2) ..= 9 { // depth 1..8 must succeed
			r := ask(c, apc(fmt.tprintf("a=p,i=1,p=%d,P=1,Q=%d,H=1", i, i - 1)))
			if !strings.has_suffix(r, ";OK\x1b\\") {
				c.why = fmt.tprintf("depth %d failed: %q", i - 1, r)
				return false
			}
		}
		r_deep := ask(c, apc("a=p,i=1,p=10,P=1,Q=9,H=1"))
		return strings.contains(r_deep, "ETOODEEP") && placement(c, 1, 10) == nil
	}},
	{id = "kgp.p.relative-parent-deleted", spec = `https://sw.kovidgoyal.net/kitty/graphics-protocol/ "Relative placements": "If its parent is deleted, it is deleted as well. If the image that the relative placement is a placement of, has no more placements, the image is deleted as well."; kitty_tests/graphics.py:1120-1134`,
	 run = proc(c: ^Ctx) -> bool {
		put1(c, 1, 1)
		feed(c, apc("a=t,i=2,f=32,s=1,v=1,q=2", PX_RGBA))
		feed(c, apc("a=t,i=3,f=32,s=1,v=1,q=2", PX_RGBA))
		// image 2 has placement 1 (independent) and placement 2 (child of 1,1)
		feed(c, apc("a=p,i=2,p=1,q=2"))
		feed(c, apc("a=p,i=2,p=2,P=1,Q=1,H=1,q=2"))
		// image 3 has only placement 1 (grandchild via 2,2)
		feed(c, apc("a=p,i=3,p=1,P=2,Q=2,V=1,q=2"))
		feed(c, apc("a=d,d=i,i=1,p=1"))
		// 2,2 and 3,1 must be deleted; image 3 has no remaining placements so it is freed; image 2 keeps placement 1
		return placement(c, 1, 1) == nil &&
			placement(c, 2, 2) == nil &&
			placement(c, 3, 1) == nil &&
			image(c, 3) == nil &&
			placement(c, 2, 1) != nil && image(c, 2) != nil
	}},
	{id = "kgp.p.relative-scroll", spec = `https://sw.kovidgoyal.net/kitty/graphics-protocol/ "Relative placements" & "Interaction with other terminal actions": "When the parent placement moves, the relative placement moves along with it... When scrolling the screen... images must be scrolled along with text."; kitty/graphics.c:2740-2741`,
	 run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[5;3H")
		put1(c, 1, 1, ",C=1")
		feed(c, apc("a=p,i=1,p=2,P=1,Q=1,H=2,V=1,q=2"))
		feed(c, "\x1b[24;1H\n\n") // scroll screen up by 2 rows
		p1, p2 := placement(c, 1, 1), placement(c, 1, 2)
		return p1 != nil && p2 != nil && p1.y_row == 2 && p2.y_row == 3 && p2.x_col == 4
	}},
	{id = "kgp.p.relative-virtual-rejected", spec = `https://sw.kovidgoyal.net/kitty/graphics-protocol/ "Relative placements": "Virtual placements created for Unicode placeholder based images cannot also be relative placements... If a client attempts to make a virtual placement relative the terminal must respond with the EINVAL error code."; kitty/graphics.c:1446-1449`,
	 run = proc(c: ^Ctx) -> bool {
		put1(c, 1, 1)
		feed(c, apc("a=t,i=2,f=32,s=1,v=1,q=2", PX_RGBA))
		r := ask(c, apc("a=p,i=2,p=1,U=1,P=1,Q=1"))
		img2 := image(c, 2)
		return strings.contains(r, "EINVAL") && img2 != nil && !img2.is_virtual && placements(c, 2) == 0
	}},
	{id = "kgp.p.relative-virtual-parent", spec = `https://sw.kovidgoyal.net/kitty/graphics-protocol/ "Relative placements": "a relative placement can refer to a virtual placement as its parent. When a virtual placement is the parent, its position is derived from all the actual Unicode placeholder images that refer to it."; kitty/graphics.c:1603-1607`,
	 gap = "virtual placements are stored as img.is_virtual without placement records or live U+10EEEE grid-cell min(x,y) tracking in Kitty_Extension",
	 run = nil},
	{id = "kgp.U.virtual", spec = "U=1 creates a virtual placement, nothing drawn", run = proc(c: ^Ctx) -> bool {
		feed(c, apc("a=t,i=1,f=32,s=1,v=1,q=2", PX_RGBA))
		feed(c, apc("a=p,U=1,i=1,c=2,r=1,q=2"))
		img := image(c, 1)
		return img != nil && img.is_virtual && placements(c, 1) == 0
	}},

	// --- Screen erases ---------------------------------------------------
	// ED 3 is xterm's "Erase Saved Lines" (ctlseqs CSI 3 J): the scrollback
	// only, the screen stays, and so do the images on it. ED 2 erases the
	// screen, RIS the whole terminal.
	{id = "kgp.erase.ed3-keeps-screen", spec = "ED 3 keeps a placement on the screen (ctlseqs ED 3: saved lines only)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[3;3H")
		put1(c, 1, 7)
		feed(c, "\x1b[3J")
		return placement(c, 1, 7) != nil
	}},
	{id = "kgp.erase.ed3-drops-history", spec = "ED 3 drops a placement wholly in the scrollback", run = proc(c: ^Ctx) -> bool {
		put1(c, 1, 7, ",C=1")
		feed(c, "\x1b[24;1H")
		for _ in 0 ..< 30 do feed(c, "\n")
		if placement(c, 1, 7) == nil { c.why = "the placement left before ED 3"; return false }
		feed(c, "\x1b[3J")
		return placements(c, 1) == 0
	}},
	{id = "kgp.erase.ed3-keeps-straddling", spec = "ED 3 keeps a placement still partly on the screen", run = proc(c: ^Ctx) -> bool {
		put1(c, 1, 7, ",r=4,C=1")
		feed(c, "\x1b[24;1H\n\n")
		p := placement(c, 1, 7)
		if p == nil || p.y_row >= 0 { c.why = "the placement did not reach the scrollback"; return false }
		feed(c, "\x1b[3J")
		return placement(c, 1, 7) != nil
	}},
	{id = "kgp.erase.ed2-drops-screen", spec = "ED 2 drops the placements on the screen", run = proc(c: ^Ctx) -> bool {
		put1(c, 1, 7)
		feed(c, "\x1b[2J")
		return placements(c, 1) == 0
	}},
	{id = "kgp.erase.ris-drops-all", spec = "RIS drops every placement, screen and scrollback", run = proc(c: ^Ctx) -> bool {
		put1(c, 1, 7, ",C=1")
		feed(c, "\x1b[24;1H")
		for _ in 0 ..< 30 do feed(c, "\n")
		put1(c, 2, 8)
		feed(c, "\x1bc")
		return placements(c, 0) == 0
	}},
	{id = "kgp.erase.alt-exit-drops-alt", spec = "leaving the alternate screen (?1049 l) drops the placements made on it", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[?1049h")
		put1(c, 1, 7)
		feed(c, "\x1b[?1049l")
		return placements(c, 1) == 0
	}},

	// --- Delete ----------------------------------------------------------
	{id = "kgp.d.no-reply", spec = `kitty/graphics.c:3120,3214 (commit d8b932e2): "const char *ret = NULL;" ... "case 'd': handle_delete_command(self, g, c, is_dirty, cell); break;" (ret stays NULL: a delete never replies, whatever q is); kitty_tests/graphics.py:1983: "self.assertIsNone(li(a='d', d='f', i=1, r=3))"`,
	 run = proc(c: ^Ctx) -> bool {
		put1(c, 1, 7)
		return ask(c, apc("a=d,d=i,i=1")) == "" && ask(c, apc("a=d,d=I,i=1")) == "" &&
			ask(c, apc("a=d,d=I,i=99")) == "" && ask(c, apc("a=d")) == ""
	}},
	{id = "kgp.d.default-all", spec = "a=d with no keys deletes all visible placements", run = proc(c: ^Ctx) -> bool {
		put1(c, 1, 7); put1(c, 2, 1)
		feed(c, apc("a=d"))
		return placements(c, 0) == 0
	}},
	{id = "kgp.d.A-frees", spec = "d=A also frees unreferenced image data", run = proc(c: ^Ctx) -> bool {
		put1(c, 1, 7)
		feed(c, apc("a=d,d=A"))
		return image(c, 1) == nil
	}},
	{id = "kgp.d.i", spec = "d=i deletes the placements of image i", run = proc(c: ^Ctx) -> bool {
		put1(c, 1, 7); put1(c, 2, 1)
		feed(c, apc("a=d,d=i,i=1"))
		return placements(c, 1) == 0 && placements(c, 2) == 1
	}},
	{id = "kgp.d.I-frees", spec = "d=I also frees image i", run = proc(c: ^Ctx) -> bool {
		put1(c, 1, 7)
		feed(c, apc("a=d,d=I,i=1"))
		return image(c, 1) == nil
	}},
	{id = "kgp.d.i-with-p", spec = "d=i with p deletes only that placement", run = proc(c: ^Ctx) -> bool {
		put1(c, 1, 7)
		feed(c, "\x1b[3;1H")
		feed(c, apc("a=p,i=1,p=8,q=2"))
		feed(c, apc("a=d,d=i,i=1,p=7"))
		return placement(c, 1, 7) == nil && placement(c, 1, 8) != nil
	}},
	{id = "kgp.d.p-cell", spec = "d=p deletes placements over cell (x,y), 1-based", run = proc(c: ^Ctx) -> bool {
		put1(c, 1, 7)
		feed(c, "\x1b[5;5H")
		put1(c, 2, 1)
		feed(c, apc("a=d,d=p,x=1,y=1"))
		return placements(c, 1) == 0 && placements(c, 2) == 1
	}},
	{id = "kgp.d.c-cursor", spec = "d=c deletes placements under the cursor", run = proc(c: ^Ctx) -> bool {
		put1(c, 1, 7, ",C=1")
		feed(c, apc("a=d,d=c"))
		return placements(c, 1) == 0
	}},
	{id = "kgp.d.z", spec = "d=z deletes placements with z-index z", run = proc(c: ^Ctx) -> bool {
		put1(c, 1, 7, ",z=5"); put1(c, 2, 1)
		feed(c, apc("a=d,d=z,z=5"))
		return placements(c, 1) == 0 && placements(c, 2) == 1
	}},
	{id = "kgp.d.q", spec = "d=q: cell (x,y) and z-index z", run = proc(c: ^Ctx) -> bool {
		put1(c, 1, 7, ",z=5"); put1(c, 2, 1, ",C=1")
		feed(c, apc("a=d,d=q,x=1,y=1,z=5"))
		return placements(c, 1) == 0 && placements(c, 2) == 1
	}},
	{id = "kgp.d.x-column", spec = "d=x deletes placements over column x", run = proc(c: ^Ctx) -> bool {
		put1(c, 1, 7)
		feed(c, apc("a=d,d=x,x=1"))
		return placements(c, 1) == 0
	}},
	{id = "kgp.d.y-row", spec = "d=y deletes placements over row y", run = proc(c: ^Ctx) -> bool {
		put1(c, 1, 7)
		feed(c, apc("a=d,d=y,y=1"))
		return placements(c, 1) == 0
	}},
	{id = "kgp.d.r-range", spec = "d=r deletes images with x ≤ id ≤ y", run = proc(c: ^Ctx) -> bool {
		put1(c, 1, 7); put1(c, 2, 1); put1(c, 5, 1)
		feed(c, apc("a=d,d=r,x=1,y=3"))
		return placements(c, 1) == 0 && placements(c, 2) == 0 && placements(c, 5) == 1
	}},
	{id = "kgp.d.n-number", spec = `https://sw.kovidgoyal.net/kitty/graphics-protocol/ "Deleting images": "n or N: Delete newest image with the specified number, specified using the I key. If you specify a p key for the placement id as well, then only the placement with the specified number and placement id will be deleted."; kitty/graphics.c:3003,3042-3055`,
	 run = proc(c: ^Ctx) -> bool {
		// Create two images with the same number I=7; both are placed.
		r1 := ask(c, apc("a=T,I=7,f=32,s=1,v=1", PX_RGBA))
		r2 := ask(c, apc("a=T,I=7,f=32,s=1,v=1", PX_RED))
		// Parse the assigned image ids from "\x1b_Gi=<id>,I=7;OK\x1b\\".
		parse_id :: proc(resp: string) -> u32 {
			if !strings.has_prefix(resp, "\x1b_Gi=") do return 0
			rest := resp[len("\x1b_Gi="):]
			end := strings.index_byte(rest, ',')
			if end <= 0 do return 0
			val: u32 = 0
			for ch in transmute([]u8)rest[:end] {
				if ch < '0' || ch > '9' do return 0
				val = val * 10 + u32(ch - '0')
			}
			return val
		}
		id1, id2 := parse_id(r1), parse_id(r2)
		if id1 == 0 || id2 == 0 || id1 == id2 do return false
		// d=n removes placement of newest image (id2) but keeps its image data and keeps id1's placement.
		feed(c, apc("a=d,d=n,I=7"))
		if placements(c, id2) != 0 || image(c, id2) == nil || placements(c, id1) != 1 do return false
		// d=N frees newest image (id2) completely; id1 still stays.
		feed(c, apc("a=d,d=N,I=7"))
		return image(c, id2) == nil && image(c, id1) != nil && placements(c, id1) == 1
	}},
	{id = "kgp.d.f-frames", spec = `https://sw.kovidgoyal.net/kitty/graphics-protocol/ "Deleting images": "f or F: Delete animation frames."; kitty/graphics.c:2287-2339,3056-3064 (commit d8b932e2): "uint32_t frame_number = MIN(img->extra_framecnt + 1, g->frame_number); if (!frame_number) frame_number = 1; if (!img->extra_framecnt) return g->delete_action == 'F' ? img : NULL;"; kitty_tests/graphics.py:2147-2178`,
	 run = proc(c: ^Ctx) -> bool {
		// 2x1 image with 4 frames: root(10,20,30,255 | 10,20,30,255), f2(red|red), f3(c=2 + green at x=1), f4(blue|blue).
		px_root :: "ChQe/woUHv8="
		px_f2   :: "/wAA//8AAP8="
		px_grn  :: "AP8A/w=="
		px_f4   :: "AAD//wAA//8="
		feed(c, apc("a=t,i=1,f=32,s=2,v=1,q=2", px_root))
		feed(c, apc("a=f,i=1,f=32,s=2,v=1,q=2", px_f2))
		feed(c, apc("a=f,i=1,c=2,x=1,f=32,s=1,v=1,q=2", px_grn)) // dependent on frame 2: [red, green]
		feed(c, apc("a=f,i=1,f=32,s=2,v=1,q=2", px_f4))
		img := image(c, 1)
		if img == nil || len(img.animation.frames) != 4 do return false
		bytes_before := kitty(c).total_pixel_bytes
		ver_before := img.version

		// d=f,r=2 deletes frame 2; frame 3 (now frame 2) keeps its composed [red, green] pixels; storage reclaimed & version bumped.
		feed(c, apc("a=d,d=f,i=1,r=2,q=2"))
		if len(img.animation.frames) != 3 do return false
		if kitty(c).total_pixel_bytes >= bytes_before || img.version == ver_before do return false
		f2_px := img.animation.frames[1].pixels
		if len(f2_px) != 8 || f2_px[0] != 255 || f2_px[5] != 255 do return false

		// d=f with r > count clamps to last frame (deletes frame 3 = blue).
		feed(c, apc("a=d,d=f,i=1,r=99,q=2"))
		if len(img.animation.frames) != 2 do return false
		if img.animation.frames[1].pixels[5] != 255 do return false

		// d=f with no r (r=0 -> frame 1) deletes root; frame 2 ([red, green]) becomes root.
		feed(c, apc("a=d,d=f,i=1,q=2"))
		if len(img.animation.frames) != 1 do return false
		if img.animation.frames[0].pixels[0] != 255 || img.animation.frames[0].pixels[5] != 255 do return false

		// d=f on single-frame image keeps the image intact.
		feed(c, apc("a=d,d=f,i=1,q=2"))
		if image(c, 1) == nil || len(img.animation.frames) != 1 do return false

		// d=F on single-frame image deletes the entire image and releases storage.
		feed(c, apc("a=d,d=F,i=1,q=2"))
		if image(c, 1) != nil || kitty(c).total_pixel_bytes != 0 do return false

		// Also works by image number I=.
		feed(c, apc("a=t,I=55,f=32,s=1,v=1,q=2", PX_RGBA))
		feed(c, apc("a=f,I=55,f=32,s=1,v=1,q=2", PX_RED))
		feed(c, apc("a=d,d=f,I=55,r=2,q=2"))
		feed(c, apc("a=d,d=F,I=55,q=2"))
		return kitty(c).total_pixel_bytes == 0
	}},
	{id = "kgp.d.f-current-frame", spec = `kitty/graphics.c:2330-2337 (commit d8b932e2): "if (img->current_frame_index > img->extra_framecnt) { img->current_frame_index = img->extra_framecnt; update_current_frame(...); } ... if (img->current_frame_index > removed_index) img->current_frame_index--; else if (img->current_frame_index == removed_index) update_current_frame(...);"; kitty_tests/graphics.py:1977-2007`,
	 run = proc(c: ^Ctx) -> bool {
		px_g :: "AP8A/w==" // (0,255,0,255)
		px_b :: "AAD//w==" // (0,0,255,255)
		feed(c, apc("a=t,i=1,f=32,s=1,v=1,q=2", PX_RGBA)) // f1: (10,20,30)
		feed(c, apc("a=f,i=1,f=32,s=1,v=1,q=2", PX_RED))  // f2: (255,0,0)
		feed(c, apc("a=f,i=1,f=32,s=1,v=1,q=2", px_g))    // f3: (0,255,0)
		feed(c, apc("a=f,i=1,f=32,s=1,v=1,q=2", px_b))    // f4: (0,0,255)
		img := image(c, 1)
		if img == nil do return false

		// Current = frame 3 (idx 2, green); delete frame 3 -> current stays idx 2, now shows successor (blue).
		feed(c, apc("a=a,i=1,s=1,c=3,q=2"))
		feed(c, apc("a=d,d=f,i=1,r=3,q=2"))
		if img.animation.current_frame != 2 || img.pixels[2] != 255 do return false

		// Current = last frame (idx 2, blue); delete last frame (r=3) -> current clamps to idx 1 (red).
		feed(c, apc("a=d,d=f,i=1,r=3,q=2"))
		if img.animation.current_frame != 1 || img.pixels[0] != 255 do return false

		// Current = frame 2 (idx 1, red); delete frame 1 (before current) -> current decrements to idx 0 (still red).
		feed(c, apc("a=d,d=f,i=1,r=1,q=2"))
		return img.animation.current_frame == 0 && img.pixels[0] == 255 && len(img.animation.frames) == 1
	}},
	{id = "kgp.d.keeps-virtual", spec = "only d=i/I/r/R/n/N touch virtual placements", run = proc(c: ^Ctx) -> bool {
		feed(c, apc("a=t,i=1,f=32,s=1,v=1,q=2", PX_RGBA))
		feed(c, apc("a=p,U=1,i=1,c=2,r=1,q=2"))
		feed(c, apc("a=d,d=a"))
		img := image(c, 1)
		return img != nil && img.is_virtual
	}},
	{id = "kgp.d.aborts-chunked", spec = "a delete during a chunked upload aborts it", run = proc(c: ^Ctx) -> bool {
		feed(c, apc("a=t,i=1,f=32,s=1,v=1,m=1", "ChQe"))
		feed(c, apc("a=d"))
		feed(c, apc("m=0", "/w=="))
		return image(c, 1) == nil
	}},

	// --- Animation -------------------------------------------------------
	{id = "kgp.f.adds-frame", spec = `https://sw.kovidgoyal.net/kitty/graphics-protocol/ "Transferring animation frame data": "To transfer frame data the a=f key must be used in all escape codes. First, to transfer a simple frame that has data for the full image area, the escape codes used are exactly the same as for transferring image data, with the addition of: a=f,i=<image id> or a=f,I=<image number>."; kitty/graphics.c:2081-2138 (commit d8b932e2)`,
	 run = proc(c: ^Ctx) -> bool {
		feed(c, apc("a=t,i=1,f=32,s=1,v=1,q=2", PX_RGBA))
		feed(c, apc("a=f,i=1,f=32,s=1,v=1,q=2", PX_RED))
		img := image(c, 1)
		return img != nil && len(img.animation.frames) == 2
	}},
	{id = "kgp.f.by-image-number", spec = `https://sw.kovidgoyal.net/kitty/graphics-protocol/ "Transferring animation frame data": "with the addition of: a=f,i=<image id> or a=f,I=<image number>."; kitty/graphics.c:1164-1169,3176 (commit d8b932e2)`,
	 run = proc(c: ^Ctx) -> bool {
		r1 := ask(c, apc("a=t,I=21,f=32,s=1,v=1", PX_RGBA))
		rf := ask(c, apc("a=f,I=21,f=32,s=1,v=1", PX_RED))
		return strings.contains(r1, ",I=21;OK") && strings.contains(rf, ",I=21,r=2;OK")
	}},
	{id = "kgp.f.reply-frame-number", spec = `kitty/graphics.h:34, kitty/graphics.c:1164-1169,2089-2092,3186-3196 (commit d8b932e2): "if (g->num_lines && (g->action == 'f' || g->action == 'a')) print(\",r=%u\", g->num_lines);"; "if (!frame_number || frame_number > img->extra_framecnt + 2) frame_number = img->extra_framecnt + 2; g->frame_number = frame_number;"; kitty_tests/graphics.py:2052-2060,2309-2330`,
	 run = proc(c: ^Ctx) -> bool {
		feed(c, apc("a=t,i=1,f=32,s=1,v=1,q=2", PX_RGBA))
		r_new := ask(c, apc("a=f,i=1,f=32,s=1,v=1", PX_RED))
		r_edit := ask(c, apc("a=f,i=1,r=2,f=32,s=1,v=1", PX_RGBA))
		r_clamp := ask(c, apc("a=f,i=1,r=9,f=32,s=1,v=1", PX_RED))
		// Chunked a=f whose continuation has no r carries the start chunk's r.
		feed(c, apc("a=f,i=1,r=2,f=32,s=1,v=1,m=1", "/wAA"))
		r_chunk := ask(c, apc("a=f,m=0", "/w=="))
		// With I= the reply carries i=<id>,I=<num>,r=<frame>;OK.
		feed(c, apc("a=t,I=77,f=32,s=1,v=1,q=2", PX_RGBA))
		r_num := ask(c, apc("a=f,I=77,f=32,s=1,v=1", PX_RED))
		return r_new == "\x1b_Gi=1,r=2;OK\x1b\\" &&
			r_edit == "\x1b_Gi=1,r=2;OK\x1b\\" &&
			r_clamp == "\x1b_Gi=1,r=3;OK\x1b\\" &&
			r_chunk == "\x1b_Gi=1,r=2;OK\x1b\\" &&
			strings.has_prefix(r_num, "\x1b_Gi=") &&
			strings.has_suffix(r_num, ",I=77,r=2;OK\x1b\\")
	}},
	{id = "kgp.f.error-frame-number", spec = `kitty/graphics.c:1164-1169,2088-2092,2109-2110,3177-3179 (commit d8b932e2): errors after frame_number resolution carry r=<resolved>; indexed EINVAL (line 2088) and missing-image ENOENT (line 3177) carry only the client's own r if nonzero`,
	 run = proc(c: ^Ctx) -> bool {
		feed(c, apc("a=t,i=1,f=32,s=1,v=1,q=2", PX_RGBA))
		r_over := ask(c, apc("a=f,i=1,f=32,s=2,v=1", "ChQe/woUHv8="))
		feed(c, apc("a=t,i=2,f=8,s=1,v=1,q=2", b64("\x01")))
		r_idx0 := ask(c, apc("a=f,i=2,f=32,s=1,v=1", PX_RGBA))
		r_idx5 := ask(c, apc("a=f,i=2,r=5,f=32,s=1,v=1", PX_RGBA))
		r_miss := ask(c, apc("a=f,i=99,r=4,f=32,s=1,v=1", PX_RGBA))
		return r_over == "\x1b_Gi=1,r=2;EINVAL\x1b\\" &&
			r_idx0 == "\x1b_Gi=2;EINVAL\x1b\\" &&
			r_idx5 == "\x1b_Gi=2,r=5;EINVAL\x1b\\" &&
			r_miss == "\x1b_Gi=99,r=4;ENOENT\x1b\\"
	}},
	{id = "kgp.f.gap", spec = `https://sw.kovidgoyal.net/kitty/graphics-protocol/ "Transferring animation frame data": "while transferring frame data, the frame gap can also be specified using the z key... z=positive number sets the gap to the specified number of milliseconds"; kitty/graphics.c:2124-2126 (commit d8b932e2)`,
	 run = proc(c: ^Ctx) -> bool {
		feed(c, apc("a=t,i=1,f=32,s=1,v=1,q=2", PX_RGBA))
		feed(c, apc("a=f,i=1,f=32,s=1,v=1,z=100,q=2", PX_RED))
		img := image(c, 1)
		return img != nil && len(img.animation.frames) == 2 && img.animation.frames[1].duration_ms == 100
	}},
	{id = "kgp.f.gap-semantics", spec = `https://sw.kovidgoyal.net/kitty/graphics-protocol/ "Control data reference": "z: The gap (in milliseconds) of this frame from the next one. A value of zero is ignored. Negative values create a gapless frame. If not specified, frames have a default gap of 40ms. The root frame defaults to zero gap."; kitty/graphics.c:2124-2126,2196 (commit d8b932e2); kitty_tests/graphics.py:2122`,
	 run = proc(c: ^Ctx) -> bool {
		feed(c, apc("a=t,i=1,f=32,s=1,v=1,q=2", PX_RGBA))
		feed(c, apc("a=f,i=1,f=32,s=1,v=1,q=2", PX_RED))         // f2: unspecified z -> 40ms
		feed(c, apc("a=f,i=1,f=32,s=1,v=1,z=0,q=2", PX_RED))     // f3: z=0 ignored -> 40ms
		feed(c, apc("a=f,i=1,f=32,s=1,v=1,z=-5,q=2", PX_RED))    // f4: negative -> gapless (0)
		feed(c, apc("a=f,i=1,r=2,f=32,s=1,v=1,z=90,q=2", PX_RED))
		feed(c, apc("a=f,i=1,r=2,f=32,s=1,v=1,z=0,q=2", PX_RED)) // edit z=0 ignored -> stays 90ms
		img := image(c, 1)
		return img != nil && len(img.animation.frames) == 4 &&
			img.animation.frames[0].duration_ms == 0 &&
			img.animation.frames[1].duration_ms == 90 &&
			img.animation.frames[2].duration_ms == 40 &&
			img.animation.frames[3].duration_ms == 0
	}},
	{id = "kgp.f.oversize-einval", spec = `kitty/graphics.c:2109-2110 (commit d8b932e2): "if (load_data->width > img->width) ABRT(\"EINVAL\", ...); if (load_data->height > img->height) ABRT(\"EINVAL\", ...);"`,
	 run = proc(c: ^Ctx) -> bool {
		feed(c, apc("a=t,i=1,f=32,s=1,v=1,q=2", PX_RGBA))
		r_w := ask(c, apc("a=f,i=1,f=32,s=2,v=1", "ChQe/woUHv8="))
		r_h := ask(c, apc("a=f,i=1,f=32,s=1,v=2", "ChQe/woUHv8="))
		img := image(c, 1)
		return strings.contains(r_w, "EINVAL") && strings.contains(r_h, "EINVAL") &&
			img != nil && len(img.animation.frames) <= 1
	}},
	{id = "kgp.f.chunked", spec = `https://sw.kovidgoyal.net/kitty/graphics-protocol/ "Transferring animation frame data": "To transfer frame data the a=f key must be used in all escape codes."; kitty/graphics.c:3130-3135,3182-3195 (commit d8b932e2); kitty_tests/graphics.py:2294-2338`,
	 run = proc(c: ^Ctx) -> bool {
		feed(c, apc("a=t,i=1,f=32,s=1,v=1,q=2", PX_RGBA))
		// Subsequent chunk carries a=f without i=.
		feed(c, apc("a=f,i=1,f=32,s=1,v=1,z=77,m=1", "/wAA"))
		r1 := ask(c, apc("a=f,m=0", "/w=="))
		// Subsequent chunk carries only m=0.
		feed(c, apc("a=f,i=1,f=32,s=1,v=1,z=88,m=1", "ChQe"))
		r2 := ask(c, apc("m=0", "/w=="))
		img := image(c, 1)
		return r1 == "\x1b_Gi=1,r=2;OK\x1b\\" && r2 == "\x1b_Gi=1,r=3;OK\x1b\\" &&
			img != nil && len(img.animation.frames) == 3 &&
			img.animation.frames[1].duration_ms == 77 && img.animation.frames[1].pixels[0] == 255 &&
			img.animation.frames[2].duration_ms == 88 && img.animation.frames[2].pixels[0] == 10
	}},
	{id = "kgp.f.edit-r", spec = `https://sw.kovidgoyal.net/kitty/graphics-protocol/ "Transferring animation frame data": "When specifying the r key the data for an existing frame is edited. The same composition operation as above happens, but now the background canvas is the existing frame itself. r is a 1-based index"; kitty/graphics.c:2194-2235 (commit d8b932e2)`,
	 run = proc(c: ^Ctx) -> bool {
		feed(c, apc("a=t,i=1,f=32,s=1,v=1,q=2", PX_RGBA))
		feed(c, apc("a=f,i=1,f=32,s=1,v=1,q=2", PX_RED))
		feed(c, apc("a=f,i=1,r=2,f=32,s=1,v=1,q=2", PX_RGBA))
		img := image(c, 1)
		return img != nil && len(img.animation.frames) == 2 && img.animation.frames[1].pixels[0] == 10
	}},
	{id = "kgp.f.rect-xy", spec = `https://sw.kovidgoyal.net/kitty/graphics-protocol/ "Transferring animation frame data": "If the frame has data for only a part of the image, you can specify the rectangle for it using the x, y, s, v keys"; kitty/graphics.c:2116-2120 (commit d8b932e2)`,
	 run = proc(c: ^Ctx) -> bool {
		feed(c, apc("a=t,i=1,f=32,s=2,v=1,q=2", "ChQe/woUHv8="))
		feed(c, apc("a=f,i=1,f=32,x=1,y=0,s=1,v=1,q=2", PX_RED))
		img := image(c, 1)
		if img == nil || len(img.animation.frames) != 2 do return false
		px := img.animation.frames[1].pixels
		return len(px) == 8 && px[4] == 255 && px[5] == 0
	}},
	{id = "kgp.f.base-c", spec = `https://sw.kovidgoyal.net/kitty/graphics-protocol/ "Transferring animation frame data": "To use the data from a previous frame, specify the c key which is a 1-based frame number. Thus c=1 refers to the root frame (the base image data), c=2 refers to the second frame and so on."; kitty/graphics.c:2139-2181 (commit d8b932e2)`,
	 run = proc(c: ^Ctx) -> bool {
		feed(c, apc("a=t,i=1,f=32,s=2,v=1,q=2", "ChQe/woUHv8="))
		feed(c, apc("a=f,i=1,c=1,f=32,x=1,y=0,s=1,v=1,q=2", PX_RED))
		img := image(c, 1)
		if img == nil || len(img.animation.frames) != 2 do return false
		px := img.animation.frames[1].pixels
		return len(px) == 8 && px[0] == 10
	}},
	{id = "kgp.f.compose-mode-X", spec = `https://sw.kovidgoyal.net/kitty/graphics-protocol/ "Transferring animation frame data": "The composition can be of two types, either a simple replacement (X=1) key or a full alpha blend (the default)."; kitty/graphics.c:2123 (commit d8b932e2); kitty_tests/graphics.py:2095-2106`,
	 run = proc(c: ^Ctx) -> bool {
		feed(c, apc("a=t,i=1,f=32,s=2,v=1,q=2", "ChQe/woUHv8="))
		feed(c, apc("a=f,i=1,c=1,X=1,x=1,f=32,s=1,v=1,q=2", "AAAAAA=="))
		img := image(c, 1)
		if img == nil || len(img.animation.frames) != 2 || len(img.animation.frames[1].pixels) != 8 do return false
		px := img.animation.frames[1].pixels
		return px[0] == 10 && px[3] == 255 && px[7] == 0
	}},
	{id = "kgp.f.blend-default", spec = `https://sw.kovidgoyal.net/kitty/graphics-protocol/ "Transferring animation frame data": "The composition can be of two types, either a simple replacement (X=1) key or a full alpha blend (the default)."; kitty/graphics.c:2123 (commit d8b932e2); kitty_tests/graphics.py:2095-2100`,
	 run = proc(c: ^Ctx) -> bool {
		feed(c, apc("a=t,i=1,f=32,s=1,v=1,q=2", PX_RGBA))
		feed(c, apc("a=f,i=1,c=1,f=32,s=1,v=1,q=2", "AAAAAA=="))
		img := image(c, 1)
		return img != nil && len(img.animation.frames) == 2 && len(img.animation.frames[1].pixels) == 4 &&
			img.animation.frames[1].pixels[0] == 10
	}},
	{id = "kgp.f.background-Y", spec = `https://sw.kovidgoyal.net/kitty/graphics-protocol/ "Transferring animation frame data": "To use a background color for the canvas, specify the Y key as a 32-bit RGBA color... The default background color when none is specified is 0 i.e. a black, transparent pixel."; kitty/graphics.c:2127 (commit d8b932e2)`,
	 run = proc(c: ^Ctx) -> bool {
		feed(c, apc("a=t,i=1,f=32,s=2,v=1,q=2", "ChQe/woUHv8="))
		feed(c, apc("a=f,i=1,Y=4278190335,f=32,s=1,v=1,q=2", PX_RED))
		img := image(c, 1)
		if img == nil || len(img.animation.frames) != 2 do return false
		px := img.animation.frames[1].pixels
		return len(px) == 8 && px[4] == 255 && px[5] == 0 && px[6] == 0 && px[7] == 255
	}},
	{id = "kgp.f.key-order", spec = `https://sw.kovidgoyal.net/kitty/graphics-protocol/ "Control data reference": keys in the comma-separated control block may appear in any order regardless of a= position`,
	 run = proc(c: ^Ctx) -> bool {
		feed(c, apc("a=t,i=1,f=32,s=1,v=1,q=2", PX_RGBA))
		feed(c, apc("a=f,i=1,f=32,s=1,v=1,q=2", PX_RED))
		feed(c, apc("r=1,z=250,i=1,a=a,q=2"))
		img := image(c, 1)
		return img != nil && len(img.animation.frames) == 2 && img.animation.frames[0].duration_ms == 250
	}},
	{id = "kgp.d.P-frees-unused", spec = "d=P frees an image once no placement uses it", run = proc(c: ^Ctx) -> bool {
		put1(c, 1, 7)
		feed(c, apc("a=d,d=P,x=1,y=1"))
		return image(c, 1) == nil
	}},
	{id = "kgp.a.stop", spec = `https://sw.kovidgoyal.net/kitty/graphics-protocol/ "Controlling animations": "The animation state is controlled by the s key. s=1 stops the animation."; kitty/graphics.c:2361 (commit d8b932e2)`,
	 run = proc(c: ^Ctx) -> bool {
		feed(c, apc("a=t,i=1,f=32,s=1,v=1,q=2", PX_RGBA))
		feed(c, apc("a=f,i=1,f=32,s=1,v=1,q=2", PX_RED))
		feed(c, apc("a=a,i=1,s=1,q=2"))
		img := image(c, 1)
		return img != nil && img.animation.state == .Stopped
	}},
	{id = "kgp.a.loading-s2", spec = `https://sw.kovidgoyal.net/kitty/graphics-protocol/ "Controlling animations": "s=2 runs the animation, but in loading mode, in this mode when reaching the last frame, instead of looping, the terminal will wait for the arrival of more frames."; kitty/graphics.c:2362,2407-2408 (commit d8b932e2)`,
	 run = proc(c: ^Ctx) -> bool {
		feed(c, apc("a=t,i=1,f=32,s=1,v=1,q=2", PX_RGBA))
		feed(c, apc("a=f,i=1,f=32,s=1,v=1,z=10,q=2", PX_RED))
		feed(c, apc("a=a,i=1,r=1,z=10,q=2"))
		feed(c, apc("a=a,i=1,s=2,c=1,q=2"))
		img := image(c, 1)
		if img == nil || img.animation.state != .Loading do return false
		now := img.animation.last_tick_ms + 50
		t1 := extension.kitty_animation_tick(img, now)
		if !t1 || img.animation.current_frame != 1 do return false
		// At last frame in Loading mode: does not loop back to frame 0, stays .Loading at frame 1.
		now += 50
		t2 := extension.kitty_animation_tick(img, now)
		return !t2 && img.animation.state == .Loading && img.animation.current_frame == 1
	}},
	{id = "kgp.a.run", spec = `https://sw.kovidgoyal.net/kitty/graphics-protocol/ "Controlling animations": "s=3 runs the animation normally, after the last frame, the terminal loops back to the first frame."; kitty/graphics.c:2363 (commit d8b932e2)`,
	 run = proc(c: ^Ctx) -> bool {
		feed(c, apc("a=t,i=1,f=32,s=1,v=1,q=2", PX_RGBA))
		feed(c, apc("a=f,i=1,f=32,s=1,v=1,q=2", PX_RED))
		feed(c, apc("a=a,i=1,s=1,q=2"))
		feed(c, apc("a=a,i=1,s=3,q=2"))
		img := image(c, 1)
		return img != nil && img.animation.state == .Running
	}},
	{id = "kgp.a.current-c", spec = `https://sw.kovidgoyal.net/kitty/graphics-protocol/ "Controlling animations": "To change the current frame, use the c key: <ESC>_Ga=a,i=3,c=7<ESC>\\ This will make the seventh frame in the image with id 3 the current frame."; kitty/graphics.c:2350-2357 (commit d8b932e2)`,
	 run = proc(c: ^Ctx) -> bool {
		feed(c, apc("a=t,i=1,f=32,s=1,v=1,q=2", PX_RGBA))
		feed(c, apc("a=f,i=1,f=32,s=1,v=1,q=2", PX_RED))
		feed(c, apc("a=a,i=1,s=1,c=2,q=2"))
		img := image(c, 1)
		return img != nil && img.animation.current_frame == 1
	}},
	{id = "kgp.a.loops-v1-infinite", spec = `https://sw.kovidgoyal.net/kitty/graphics-protocol/ "Controlling animations": "The number of loops can be controlled by the v key. v=0 is ignored (acts as though v was not specified), v=1 is loop infinitely, and any other positive number is loop number - 1 times."; kitty/graphics.c:2378-2381 (commit d8b932e2)`,
	 run = proc(c: ^Ctx) -> bool {
		feed(c, apc("a=t,i=1,f=32,s=1,v=1,q=2", PX_RGBA))
		feed(c, apc("a=f,i=1,f=32,s=1,v=1,z=10,q=2", PX_RED))
		feed(c, apc("a=a,i=1,s=3,v=1,q=2"))
		img := image(c, 1)
		if img == nil do return false
		now := img.animation.last_tick_ms
		for _ in 0..<10 { now += 1000; _ = extension.kitty_animation_tick(img, now) }
		return img.animation.state == .Running
	}},
	{id = "kgp.a.loops-finite-and-stop-resets", spec = `https://sw.kovidgoyal.net/kitty/graphics-protocol/ "Controlling animations": "v=0 is ignored (acts as though v was not specified), v=1 is loop infinitely, and any other positive number is loop number - 1 times. Note that stopping the animation resets the loop counter."; kitty/graphics.c:2366-2367,2378-2381 (commit d8b932e2)`,
	 run = proc(c: ^Ctx) -> bool {
		feed(c, apc("a=t,i=1,f=32,s=1,v=1,q=2", PX_RGBA))
		feed(c, apc("a=f,i=1,f=32,s=1,v=1,z=10,q=2", PX_RED))
		feed(c, apc("a=a,i=1,r=1,z=10,q=2"))
		feed(c, apc("a=a,i=1,s=3,v=3,q=2")) // 2 loops
		feed(c, apc("a=a,i=1,v=0,q=2"))     // v=0 ignored -> still 2 loops
		img := image(c, 1)
		if img == nil || img.animation.loop_count != 2 do return false
		now := img.animation.last_tick_ms
		// 1 full loop (0->1->0) increments current_loop to 1.
		now += 50; _ = extension.kitty_animation_tick(img, now)
		now += 50; _ = extension.kitty_animation_tick(img, now)
		if img.animation.current_loop != 1 || img.animation.state != .Running do return false
		// Stopping resets loop counter.
		feed(c, apc("a=a,i=1,s=1,q=2"))
		return img.animation.state == .Stopped && img.animation.current_loop == 0
	}},
	{id = "kgp.a.gapless-skip", spec = `https://sw.kovidgoyal.net/kitty/graphics-protocol/ "Transferring animation frame data": "Gapless frames are not displayed to the user since they are instantly skipped over"; kitty/graphics.c:2405-2412 (commit d8b932e2): "do { uint32_t next = (img->current_frame_index + 1) % (img->extra_framecnt + 1); ... img->current_frame_index = next; } while (!current_frame(img)->gap);"`,
	 run = proc(c: ^Ctx) -> bool {
		feed(c, apc("a=t,i=1,f=32,s=1,v=1,q=2", PX_RGBA))         // f1 (root): default gap 0
		feed(c, apc("a=f,i=1,f=32,s=1,v=1,z=100,q=2", PX_RED))    // f2: gap 100
		feed(c, apc("a=f,i=1,f=32,s=1,v=1,z=-1,q=2", PX_RGBA))    // f3: gapless (0)
		feed(c, apc("a=f,i=1,f=32,s=1,v=1,z=100,q=2", PX_RED))    // f4: gap 100
		feed(c, apc("a=a,i=1,s=3,v=1,q=2"))
		img := image(c, 1)
		if img == nil || len(img.animation.frames) != 4 do return false
		now := img.animation.last_tick_ms
		// First tick (at now): skips gapless root (idx 0) -> lands on f2 (idx 1).
		if !extension.kitty_animation_tick(img, now) || img.animation.current_frame != 1 do return false
		// Next tick (+100ms): skips gapless f3 (idx 2) -> lands on f4 (idx 3).
		now += 100
		if !extension.kitty_animation_tick(img, now) || img.animation.current_frame != 3 do return false
		// Next tick (+100ms): wraps past gapless root (idx 0) -> lands on f2 (idx 1).
		now += 100
		return extension.kitty_animation_tick(img, now) && img.animation.current_frame == 1
	}},
	{id = "kgp.a.all-gapless", spec = `kitty/graphics.c:2384-2388 (commit d8b932e2): "image_is_animatable: ... && img->animation_duration && ..." (all-gapless frames -> animation_duration == 0 -> never animates)`,
	 run = proc(c: ^Ctx) -> bool {
		feed(c, apc("a=t,i=1,f=32,s=1,v=1,q=2", PX_RGBA))      // f1: default gap 0
		feed(c, apc("a=f,i=1,f=32,s=1,v=1,z=-1,q=2", PX_RED))  // f2: gapless (0)
		feed(c, apc("a=a,i=1,s=3,q=2"))
		img := image(c, 1)
		if img == nil do return false
		_, ok := extension.kitty_animation_due_ms(img)
		now := img.animation.last_tick_ms + 1000
		return !ok && !extension.kitty_animation_tick(img, now)
	}},
	{id = "kgp.a.root-gap-default-zero", spec = `https://sw.kovidgoyal.net/kitty/graphics-protocol/ "Controlling animations": "In particular, the first frame or root frame is created with the base image data and has no gap, so its gap must be set using this control code."; kitty/graphics.c:2405-2412 (commit d8b932e2)`,
	 run = proc(c: ^Ctx) -> bool {
		feed(c, apc("a=t,i=1,f=32,s=1,v=1,q=2", PX_RGBA))      // f1 (root): default gap 0
		feed(c, apc("a=f,i=1,f=32,s=1,v=1,z=100,q=2", PX_RED)) // f2: gap 100
		feed(c, apc("a=a,i=1,s=3,c=2,q=2"))
		img := image(c, 1)
		if img == nil do return false
		now := img.animation.last_tick_ms + 100
		// With root gap 0, ticking from f2 (idx 1) skips root (idx 0) and stays on f2 (idx 1).
		if !extension.kitty_animation_tick(img, now) || img.animation.current_frame != 1 do return false
		// After a=a r=1,z=100, ticking from f2 lands on root (idx 0).
		feed(c, apc("a=a,i=1,r=1,z=100,q=2"))
		now += 100
		return extension.kitty_animation_tick(img, now) && img.animation.current_frame == 0
	}},
	{id = "kgp.a.restart-resets-clock", spec = `kitty/graphics.c:2359-2377 (commit d8b932e2): "if (old_state == ANIMATION_STOPPED) { img->current_frame_shown_at = monotonic(); ... } img->current_loop = 0;"`,
	 run = proc(c: ^Ctx) -> bool {
		feed(c, apc("a=t,i=1,f=32,s=1,v=1,q=2", PX_RGBA))
		feed(c, apc("a=f,i=1,f=32,s=1,v=1,z=500,q=2", PX_RED))
		feed(c, apc("a=a,i=1,r=1,z=500,s=1,q=2"))
		img := image(c, 1)
		if img == nil do return false
		// Simulate stale last_tick_ms from long before restart.
		img.animation.last_tick_ms = 1000
		feed(c, apc("a=a,i=1,s=3,q=2"))
		// Clock must have been reset to now (>> 1000), so ticking at last_tick_ms + 100 must NOT jump immediately.
		return img.animation.last_tick_ms > 1000 &&
			!extension.kitty_animation_tick(img, img.animation.last_tick_ms + 100)
	}},
	{id = "kgp.a.loop-wrap-gapless", spec = `kitty/graphics.c:2405-2412 (commit d8b932e2): "if (!next) { ... if (++img->current_loop >= img->max_loops && img->max_loops) goto skip_image; } ... while (!current_frame(img)->gap);"`,
	 run = proc(c: ^Ctx) -> bool {
		feed(c, apc("a=t,i=1,f=32,s=1,v=1,q=2", PX_RGBA))      // f1: gap 0
		feed(c, apc("a=f,i=1,f=32,s=1,v=1,z=100,q=2", PX_RED)) // f2: gap 100
		feed(c, apc("a=f,i=1,f=32,s=1,v=1,z=-1,q=2", PX_RGBA)) // f3: gapless (0)
		feed(c, apc("a=a,i=1,s=3,v=3,q=2"))                    // 2 loops
		img := image(c, 1)
		if img == nil do return false
		now := img.animation.last_tick_ms
		// Skip root -> f2 (idx 1), loop 0.
		if !extension.kitty_animation_tick(img, now) || img.animation.current_frame != 1 || img.animation.current_loop != 0 do return false
		// Wrap past gapless f3 and gapless root -> back to f2, loop 1.
		now += 100
		if !extension.kitty_animation_tick(img, now) || img.animation.current_frame != 1 || img.animation.current_loop != 1 || img.animation.state != .Running do return false
		// Second wrap exhausts loops (2 >= 2) -> stops on f2.
		now += 100
		return extension.kitty_animation_tick(img, now) && img.animation.state == .Stopped && img.animation.current_frame == 1
	}},
	{id = "kgp.a.gap-r", spec = `https://sw.kovidgoyal.net/kitty/graphics-protocol/ "Controlling animations": "Finally, the gap for frames can be set using the z key... <ESC>_Ga=a,i=7,r=3,z=48<ESC>\\ This sets the gap for the third frame of the image with id 7 to 48 milliseconds."; kitty/graphics.c:2343-2349 (commit d8b932e2)`,
	 run = proc(c: ^Ctx) -> bool {
		feed(c, apc("a=t,i=1,f=32,s=1,v=1,q=2", PX_RGBA))
		feed(c, apc("a=f,i=1,f=32,s=1,v=1,q=2", PX_RED))
		feed(c, apc("a=a,i=1,r=1,z=250,q=2"))
		img := image(c, 1)
		return img != nil && len(img.animation.frames) == 2 && img.animation.frames[0].duration_ms == 250
	}},
	{id = "kgp.a.no-reply", spec = `kitty/graphics.c:3197-3199 (commit d8b932e2): "else if (ag.action == 'a') { handle_animation_control_command(self, is_dirty, &ag, img); }" (no ret: a=a success sends no reply at all, whatever q is)`,
	 run = proc(c: ^Ctx) -> bool {
		feed(c, apc("a=t,i=1,f=32,s=1,v=1,q=2", PX_RGBA))
		feed(c, apc("a=f,i=1,f=32,s=1,v=1,q=2", PX_RED))
		return ask(c, apc("a=a,i=1,s=3")) == ""
	}},
	{id = "kgp.a.missing-enoent", spec = `kitty/graphics.c:1164-1169,3177-3179 (commit d8b932e2): "if (!img) { set_command_failed_response(\"ENOENT\", ...); ret = finish_command_response(g, false); }" and "if (g->num_lines && (g->action == 'f' || g->action == 'a')) print(\",r=%u\", g->num_lines);"`,
	 run = proc(c: ^Ctx) -> bool {
		r0 := ask(c, apc("a=a,i=99,s=1"))
		rr := ask(c, apc("a=a,i=99,r=3,z=50"))
		return r0 == "\x1b_Gi=99;ENOENT\x1b\\" && rr == "\x1b_Gi=99,r=3;ENOENT\x1b\\"
	}},
	{id = "kgp.c.compose", spec = `https://sw.kovidgoyal.net/kitty/graphics-protocol/ "Composing animation frames": "To achieve this use the a=c key. The source frame is specified with r=frame number and the destination frame as c=frame number. The size of the rectangle is specified as w=width,h=height pixels. If unspecified, the full image width and height are used."; kitty/graphics.c:2435-2520,3215-3228 (commit d8b932e2)`,
	 run = proc(c: ^Ctx) -> bool {
		feed(c, apc("a=t,i=1,f=32,s=1,v=1,q=2", PX_RGBA))
		feed(c, apc("a=f,i=1,f=32,s=1,v=1,q=2", PX_RED))
		feed(c, apc("a=a,i=1,s=1,c=2,q=2")) // frame 2 is current (red)
		img := image(c, 1)
		if img == nil do return false
		ver_before := img.version
		r := ask(c, apc("a=c,i=1,r=1,c=2"))
		// Full frame 1 (10,20,30,255) composed onto frame 2; version bumped; active canvas updated.
		ok_id := r == ok_reply(1) && img.version != ver_before &&
			img.animation.frames[1].pixels[0] == 10 && img.animation.frames[1].pixels[1] == 20 &&
			img.pixels[0] == 10 && img.pixels[1] == 20
		// Also works by image number I=.
		feed(c, apc("a=t,I=66,f=32,s=1,v=1,q=2", PX_RGBA))
		feed(c, apc("a=f,I=66,f=32,s=1,v=1,q=2", PX_RED))
		r_num := ask(c, apc("a=c,I=66,r=1,c=2"))
		return ok_id && strings.contains(r_num, ",I=66;OK")
	}},
	{id = "kgp.c.rect-and-mode", spec = `https://sw.kovidgoyal.net/kitty/graphics-protocol/ "Composing animation frames": "The offset of the rectangle from the top-left corner for the source frame is specified by the X,Y keys and the destination frame by the x,y keys. The composition operation is specified by the C key with the default being to alpha blend the source rectangle onto the destination rectangle. With C=1 it will be a simple replacement of pixels."; kitty/graphics.c:2451-2494 (commit d8b932e2)`,
	 run = proc(c: ^Ctx) -> bool {
		// 2x1 image: frame 1 = [(0,0,0,0) transparent, (255,0,0,255) red]; frame 2 = [(10,20,30,255), (10,20,30,255)].
		f1 := base64.encode([]u8{0, 0, 0, 0, 255, 0, 0, 255}, allocator = context.temp_allocator)
		f2 := base64.encode([]u8{10, 20, 30, 255, 10, 20, 30, 255}, allocator = context.temp_allocator)
		feed(c, apc("a=t,i=1,f=32,s=2,v=1,q=2", f1))
		feed(c, apc("a=f,i=1,f=32,s=2,v=1,q=2", f2))
		// Default C=0 (alpha blend): copy src(0,0) transparent onto dst(0,0) -> dst(0,0) unchanged (10,20,30,255).
		r_blend := ask(c, apc("a=c,i=1,r=1,c=2,w=1,h=1,X=0,Y=0,x=0,y=0"))
		// Copy src(1,0) red onto dst(1,0).
		r_rect := ask(c, apc("a=c,i=1,r=1,c=2,w=1,h=1,X=1,Y=0,x=1,y=0"))
		img := image(c, 1)
		if img == nil || r_blend != ok_reply(1) || r_rect != ok_reply(1) do return false
		px := img.animation.frames[1].pixels
		if px[0] != 10 || px[3] != 255 || px[4] != 255 || px[5] != 0 do return false
		// C=1 (overwrite): copy src(0,0) transparent onto dst(0,0) -> dst(0,0) becomes transparent (0,0,0,0).
		r_over := ask(c, apc("a=c,i=1,r=1,c=2,w=1,h=1,X=0,Y=0,x=0,y=0,C=1"))
		if r_over != ok_reply(1) || px[0] != 0 || px[3] != 0 do return false
		// Verify C/w/h from a=c did NOT leak into a subsequent a=p (C=0 must advance cursor).
		feed(c, "\x1b[1;1H")
		feed(c, apc("a=p,i=1,p=1,c=2,r=1,q=2"))
		row, col := cursor(c)
		return row != 0 || col != 0
	}},
	{id = "kgp.c.errors", spec = `https://sw.kovidgoyal.net/kitty/graphics-protocol/ "Composing animation frames" & "Indexed color data": "If the frames or the image are not found the terminal emulator must respond with ENOENT. If the rectangles go out of bounds of the image the terminal must respond with EINVAL."; "Animation and frame composition are not supported for images in these formats."; kitty/graphics.c:2436-2461,3221-3223 (commit d8b932e2); kitty_tests/graphics.py:2226-2235`,
	 run = proc(c: ^Ctx) -> bool {
		feed(c, apc("a=t,i=1,f=32,s=2,v=2,q=2", base64.encode([]u8{
			10, 20, 30, 255, 10, 20, 30, 255,
			10, 20, 30, 255, 10, 20, 30, 255,
		}, allocator = context.temp_allocator)))
		feed(c, apc("a=f,i=1,f=32,s=2,v=2,q=2", base64.encode([]u8{
			255, 0, 0, 255, 255, 0, 0, 255,
			255, 0, 0, 255, 255, 0, 0, 255,
		}, allocator = context.temp_allocator)))
		feed(c, apc("a=t,i=2,f=8,s=1,v=1,q=2", b64("\x01")))
		r_no_img := ask(c, apc("a=c,i=99,r=1,c=2"))
		r_no_src := ask(c, apc("a=c,i=1,r=9,c=2"))
		r_no_dst := ask(c, apc("a=c,i=1,r=1,c=9"))
		r_oob_dst := ask(c, apc("a=c,i=1,r=1,c=2,w=2,h=1,x=1,y=0"))
		r_oob_src := ask(c, apc("a=c,i=1,r=1,c=2,w=1,h=2,X=0,Y=1"))
		r_ovf_x := ask(c, apc("a=c,i=1,r=1,c=2,x=4294967295"))
		r_ovf_X := ask(c, apc("a=c,i=1,r=1,c=2,X=4294967295"))
		r_idx := ask(c, apc("a=c,i=2,r=1,c=1"))
		return strings.contains(r_no_img, "ENOENT") &&
			strings.contains(r_no_src, "ENOENT") &&
			strings.contains(r_no_dst, "ENOENT") &&
			strings.contains(r_oob_dst, "EINVAL") &&
			strings.contains(r_oob_src, "EINVAL") &&
			strings.contains(r_ovf_x, "EINVAL") &&
			strings.contains(r_ovf_X, "EINVAL") &&
			strings.contains(r_idx, "EINVAL")
	}},
	{id = "kgp.c.same-frame-overlap", spec = `https://sw.kovidgoyal.net/kitty/graphics-protocol/ "Composing animation frames": "If the source and destination frames are the same and the rectangles overlap, the terminal must respond with EINVAL."; kitty/graphics.c:2462-2469 (commit d8b932e2)`,
	 run = proc(c: ^Ctx) -> bool {
		// 2x1 image: [red, blue]
		f1 := base64.encode([]u8{255, 0, 0, 255, 0, 0, 255, 255}, allocator = context.temp_allocator)
		feed(c, apc("a=t,i=1,f=32,s=2,v=1,q=2", f1))
		// Same frame, overlapping (full frame onto itself) -> EINVAL.
		r_ov := ask(c, apc("a=c,i=1,r=1,c=1"))
		// Same frame, non-overlapping: src(0,0) 1x1 red -> dst(1,0) -> OK, pixel 1 becomes red.
		r_ok := ask(c, apc("a=c,i=1,r=1,c=1,w=1,h=1,X=0,Y=0,x=1,y=0,C=1"))
		img := image(c, 1)
		return strings.contains(r_ov, "EINVAL") && r_ok == ok_reply(1) &&
			img != nil && len(img.pixels) == 8 && img.pixels[4] == 255 && img.pixels[6] == 0
	}},
}

@test
test_conformance_kitty_graphics :: proc(t: ^testing.T) {
	run_suite(t, "kitty-graphics", KITTY_GRAPHICS_CASES[:])
}

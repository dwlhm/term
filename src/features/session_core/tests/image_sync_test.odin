package feature_session_core_tests

// S6c end to end: a program shows a kitty image; a state-sync viewer gets its
// define in a frame, asks for the pixels, and the core passes them as a
// read-only shm fd (Image_Shm) that the viewer's kitty extension shows.

import "core:encoding/base64"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import "core:time"
import ss "../../../../packages/state_sync"
import session "../../session"
import terminal "../../../../packages/vt"
import extension "../../../../packages/vt/extension"

@(private = "file")
_shown :: proc(s: ^session.Terminal_Session, id: u32) -> ^extension.Kitty_Image {
	ks := terminal.terminal_kitty_state(&s.term)
	if ks == nil do return nil
	for &img in ks.images do if img.id == id && img.borrowed do return &img
	return nil
}

@(test)
test_state_sync_viewer_shows_images_from_shared_memory :: proc(t: ^testing.T) {
	tiers := tiers_start()
	v := view_open()
	v.c.sync_caps = transmute(u64)ss.Caps{.State_Sync, .Semantic_Input, .Images, .Image_Shm}
	s := view_sh(v, `printf '\033_Ga=T,i=1,f=32,s=2,v=1,c=2,r=1,q=2;/wAA/wD/AP8=\033\\READY'; /bin/sleep 100`)
	// Drain by hand, from before the attach (its fd may arrive while the
	// attach is confirmed): the drain that installs the image must say the
	// screen changed, though its pixels came as an fd without any bytes.
	v.drain = false
	_ = view_attached(v, s)
	said_shown := false
	deadline := time.tick_now()._nsec + 5 * i64(time.Second)
	for _shown(s, 1) == nil && time.tick_now()._nsec < deadline {
		view_pump(v, 2)
		_, said_shown = session.session_drain(s)
	}
	testing.expect(t, said_shown, "the drain that showed the image reported a change")
	img := _shown(s, 1)
	if testing.expect(t, img != nil, "the viewer shows image 1") {
		want := [8]u8{0xff, 0, 0, 0xff, 0, 0xff, 0, 0xff}
		testing.expect_value(t, string(img.pixels), string(want[:]))
		ks := terminal.terminal_kitty_state(&s.term)
		testing.expect(t, len(ks.placements) == 1 && ks.placements[0].image_id == 1, "placed once")
	}
	view_close(v)
	testing.expect(t, tiers_stop(tiers), "tiers end")
}

// kitten icat asks first whether the terminal shows images: with only
// state-sync viewers (they parse nothing) the core answers.
@(test)
test_state_sync_programs_get_kitty_query_answers :: proc(t: ^testing.T) {
	tiers := tiers_start()
	v := view_open()
	v.c.sync_caps = transmute(u64)ss.Caps{.State_Sync, .Semantic_Input, .Images, .Image_Shm}
	script := `stty raw -echo; printf '\033_Gi=31,s=1,v=1,a=q,t=d,f=24;AAAA\033\\'; r=$(dd bs=1 count=12 2>/dev/null | tr -dc 'A-Za-z0-9=;'); stty sane; echo "GOT:$r"; /bin/sleep 100`
	s := view_sh(v, script)
	_ = view_attached(v, s)
	testing.expectf(t, view_wait_screen(v, s, "GOT:Gi=31;OK", 5000), "the program read %q", screen_text(s))
	view_close(v)
	testing.expect(t, tiers_stop(tiers), "tiers end")
}

// A viewer that takes no fds gets the pixels in chunks on its attach stream.
@(test)
test_state_sync_viewer_without_fds_gets_streamed_pixels :: proc(t: ^testing.T) {
	W :: 200
	px := make([]u8, W * W * 4, context.temp_allocator)
	for &b, i in px do b = u8(i * 7 + i / 13)
	b := strings.builder_make(context.temp_allocator)
	enc := base64.encode(px, allocator = context.temp_allocator)
	for at := 0; at < len(enc); at += 4096 {
		more := 1 if at + 4096 < len(enc) else 0
		if at == 0 do fmt.sbprintf(&b, "\x1b_Ga=T,i=3,f=32,s=%d,v=%d,q=2,m=%d;", W, W, more)
		else do fmt.sbprintf(&b, "\x1b_Gm=%d,q=2;", more)
		strings.write_string(&b, enc[at:min(at + 4096, len(enc))])
		strings.write_string(&b, "\x1b\\")
	}
	path := fmt.tprintf("/tmp/tsc-img-%d.kgp", posix.getpid())
	if !testing.expect(t, os.write_entire_file(path, transmute([]u8)strings.to_string(b)) == nil, "wrote the image") do return
	defer os.remove(path)

	tiers := tiers_start()
	v := view_open()
	v.c.sync_caps = transmute(u64)ss.Caps{.State_Sync, .Semantic_Input, .Images, .Surfaces}
	s := view_sh(v, fmt.tprintf(
		"cat %s; printf '\\033]8400;2;5\\033\\\\'; printf '\\033]8400;10;5;3\\033\\\\'; /bin/sleep 100",
		path,
	))
	_ = view_attached(v, s)
	deadline := time.tick_now()._nsec + 5 * i64(time.Second)
	for _shown(s, 3) == nil && time.tick_now()._nsec < deadline do view_pump(v, 5)
	img := _shown(s, 3)
	if testing.expect(t, img != nil, "the viewer shows image 3") {
		testing.expect(t, len(img.pixels) == len(px) && string(img.pixels) == string(px), "every pixel arrived intact")
	}
	deadline = time.tick_now()._nsec + 5 * i64(time.Second)
	for terminal.terminal_surface_find(&s.term, 5) == nil && time.tick_now()._nsec < deadline do view_pump(v, 5)
	if surf := terminal.terminal_surface_find(&s.term, 5); testing.expect(t, surf != nil, "the viewer mirrors the bound surface") {
		testing.expect_value(t, surf.image_id, u32(3))
	}
	view_close(v)
	testing.expect(t, tiers_stop(tiers), "tiers end")
}

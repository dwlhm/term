package feature_session_core_tests

// S6c end to end: a program shows a kitty image; a state-sync viewer gets its
// define in a frame, asks for the pixels, and the core passes them as a
// read-only shm fd (Image_Shm) that the viewer's kitty extension shows.

import "core:testing"
import "core:time"
import ss "../../../../packages/state_sync"
import session "../../session"
import terminal "../../../core/terminal"
import extension "../../../core/terminal/extension"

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
	_ = view_attached(v, s)
	// Drain by hand: the drain that installs the image must say the screen
	// changed, though its pixels came as an fd without any bytes.
	v.drain = false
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

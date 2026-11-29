package feature_session_core_tests

// Unit tests for core_pixel_cache: entry budget, size budget, eviction,
// and process-wide open fd count restoration on session destruction.

import "core:sys/posix"
import "core:testing"
import "core:time"
import core ".."
import session "../../session"
import proto "../../session_proto"
import terminal "../../../core/terminal"
import extension "../../../core/terminal/extension"
import ss "../../../../packages/state_sync"
import client "../../session_client"

@(private = "file")
_count_open_fds :: proc() -> int {
	n := 0
	for fd in 0 ..< 1024 do if posix.fcntl(posix.FD(fd), .GETFD) != -1 do n += 1
	return n
}

@(private = "file")
_find_shown_img :: proc(s: ^session.Terminal_Session, id: u32) -> ^extension.Kitty_Image {
	ks := terminal.terminal_kitty_state(&s.term)
	if ks == nil do return nil
	for &img in ks.images do if img.id == id && img.borrowed do return &img
	return nil
}

@(test)
test_pixel_cache_budget_and_eviction :: proc(t: ^testing.T) {
	pc: core.Pixel_Cache
	core.pixel_cache_init(&pc)
	defer core.pixel_cache_clear(&pc)

	px := []u8{1, 2, 3, 4}
	fd1, b1, ok1 := core.pixel_cache_get(&pc, 500, px)
	testing.expect(t, ok1 && b1 && fd1 >= 0, "first get ok")
	testing.expect_value(t, core.pixel_cache_creates(&pc), 1)

	// Reuse same hash -> same fd
	fd2, b2, ok2 := core.pixel_cache_get(&pc, 500, px)
	testing.expect(t, ok2 && b2 && fd2 == fd1, "reuse fd")
	testing.expect_value(t, core.pixel_cache_creates(&pc), 1)

	// Insert 16 more distinct entries (total 17) -> oldest evicted
	for i in 1 ..= 16 {
		data := []u8{u8(i), 10, 20, 30}
		fd, b, ok := core.pixel_cache_get(&pc, u64(500 + i), data)
		testing.expect(t, ok && b && fd >= 0, "inserted")
	}
	testing.expect(t, core.pixel_cache_len(&pc) <= 16, "at most 16 entries")
	testing.expect(t, core.pixel_cache_bytes(&pc) <= 64 << 20, "at most 64 MiB")
	testing.expect(t, posix.fcntl(fd1, .GETFD) == -1, "oldest fd closed on eviction")
}

@(test)
test_pixel_cache_drop_and_clear :: proc(t: ^testing.T) {
	pc: core.Pixel_Cache
	core.pixel_cache_init(&pc)

	data := []u8{4, 3, 2, 1}
	fd, b, ok := core.pixel_cache_get(&pc, 999, data)
	testing.expect(t, ok && b && fd >= 0, "inserted 999")
	testing.expect_value(t, core.pixel_cache_len(&pc), 1)

	core.pixel_cache_drop(&pc, 999)
	testing.expect_value(t, core.pixel_cache_len(&pc), 0)
	testing.expect_value(t, core.pixel_cache_bytes(&pc), 0)
	testing.expect(t, posix.fcntl(fd, .GETFD) == -1, "dropped fd is closed")

	// Insert again and clear
	fd2, _, ok2 := core.pixel_cache_get(&pc, 1000, data)
	testing.expect(t, ok2 && fd2 >= 0, "inserted 1000")
	core.pixel_cache_clear(&pc)
	testing.expect_value(t, core.pixel_cache_len(&pc), 0)
	testing.expect(t, posix.fcntl(fd2, .GETFD) == -1, "cleared fd is closed")
}

@(test)
test_pixel_cache_session_kill_restores_fds :: proc(t: ^testing.T) {
	b4 := _count_open_fds()
	tiers := tiers_start()
	v := view_open()
	v.c.sync_caps = transmute(u64)ss.Caps{.State_Sync, .Semantic_Input, .Images, .Image_Shm}
	s := view_sh(v, `printf '\033_Ga=T,i=1,f=32,s=2,v=1,c=2,r=1,q=2;/wAA/wD/AP8=\033\\READY'; /bin/sleep 100`)
	sid := view_attached(v, s)
	testing.expect(t, sid != 0, "session attached")

	deadline := time.tick_now()._nsec + 5 * i64(time.Second)
	for _find_shown_img(s, 1) == nil && time.tick_now()._nsec < deadline do view_pump(v, 5)
	testing.expect(t, _find_shown_img(s, 1) != nil, "image displayed")

	view_close(v)
	testing.expect(t, tiers_stop(tiers), "tiers stop")
	testing.expectf(t, _count_open_fds() <= b4, "open fds %d after, %d before", _count_open_fds(), b4)
}

@(test)
test_pixel_cache_shared_across_two_attaches :: proc(t: ^testing.T) {
	tiers := tiers_start()
	v1 := view_open()
	v1.c.sync_caps = transmute(u64)ss.Caps{.State_Sync, .Semantic_Input, .Images, .Image_Shm}
	s1 := view_sh(v1, `printf '\033_Ga=T,i=1,f=32,s=2,v=1,c=2,r=1,q=2;/wAA/wD/AP8=\033\\READY'; /bin/sleep 100`)
	sid := view_attached(v1, s1)
	testing.expect(t, sid != 0, "attached v1")

	deadline := time.tick_now()._nsec + 5 * i64(time.Second)
	for _find_shown_img(s1, 1) == nil && time.tick_now()._nsec < deadline do view_pump(v1, 5)
	testing.expect(t, _find_shown_img(s1, 1) != nil, "v1 received image")

	// Second attach to the same session
	v2 := view_open()
	v2.c.sync_caps = transmute(u64)ss.Caps{.State_Sync, .Semantic_Input, .Images, .Image_Shm}
	s2 := client.client_attach(&v2.c, {id = sid, size = {cols = 80, rows = 24}})
	testing.expect(t, s2 != nil, "v2 attached")

	deadline = time.tick_now()._nsec + 5 * i64(time.Second)
	for _find_shown_img(s2, 1) == nil && time.tick_now()._nsec < deadline do view_pump(v2, 5)
	testing.expect(t, _find_shown_img(s2, 1) != nil, "v2 received image")

	view_close(v2)
	view_close(v1)
	testing.expect(t, tiers_stop(tiers), "tiers stop")
}

@(test)
test_coalesced_frame_flip :: proc(t: ^testing.T) {
	tiers := tiers_start()
	v := view_open()
	v.c.sync_caps = transmute(u64)ss.Caps{.State_Sync, .Semantic_Input, .Images, .Image_Shm}
	// Rapidly define and flip images 10 times with the same image id before sleeping
	script := `for i in 1 2 3 4 5 6 7 8 9 10; do printf '\033_Ga=T,i=1,f=32,s=2,v=1,c=2,r=1,q=2;/wAA/wD/AP8=\033\\'; done; printf 'DONE\n'; /bin/sleep 100`
	s := view_sh(v, script)
	sid := view_attached(v, s)
	testing.expect(t, sid != 0, "attached")

	testing.expect(t, view_wait_screen(v, s, "DONE", 5000), "saw DONE")
	deadline := time.tick_now()._nsec + 5 * i64(time.Second)
	for _find_shown_img(s, 1) == nil && time.tick_now()._nsec < deadline do view_pump(v, 5)
	testing.expect(t, _find_shown_img(s, 1) != nil, "final image placed")

	view_close(v)
	testing.expect(t, tiers_stop(tiers), "tiers stop")
}

package feature_session_core_tests

import "core:sys/posix"
import "core:testing"
import core ".."

@(test)
test_pixel_cache_reuses_one_object :: proc(t: ^testing.T) {
	pc: core.Pixel_Cache
	core.pixel_cache_init(&pc)
	defer core.pixel_cache_clear(&pc)

	px := []u8{1, 2, 3, 4}
	fd1, _, ok1 := core.pixel_cache_get(&pc, 777, px)
	testing.expect(t, ok1 && fd1 >= 0, "first get ok")
	b4_creates := core.pixel_cache_creates(&pc)

	fd2, _, ok2 := core.pixel_cache_get(&pc, 777, px)
	testing.expect(t, ok2 && fd2 >= 0, "second get ok")
	after_creates := core.pixel_cache_creates(&pc)

	testing.expect_value(t, after_creates, b4_creates)
}

@(test)
test_pixel_cache_clear_closes_fds :: proc(t: ^testing.T) {
	pc: core.Pixel_Cache
	core.pixel_cache_init(&pc)

	px := []u8{1, 2, 3, 4}
	fd, _, ok := core.pixel_cache_get(&pc, 888, px)
	testing.expect(t, ok && fd >= 0, "first get ok")

	core.pixel_cache_clear(&pc)
	testing.expect(t, posix.fcntl(fd, .GETFD) == -1, "fd must be closed after clear")
}

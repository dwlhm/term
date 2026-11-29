package platform_shm

import "core:sys/posix"
import "core:testing"

@(test)
test_shm_hands_over_bytes_read_only :: proc(t: ^testing.T) {
	data := []u8{1, 2, 3, 4, 5, 6, 7, 8}
	fd, ok := shm_create(data)
	if !testing.expect(t, ok, "created") do return
	defer posix.close(fd)
	got, mapped := shm_map_read(fd, len(data))
	if !testing.expect(t, mapped, "mapped") do return
	defer posix.munmap(raw_data(got), uint(len(got)))
	testing.expect(t, string(got) == string(data), "the bytes arrive")
	_, bigger := shm_map_read(fd, 1 << 20)
	testing.expect(t, !bigger, "a size past the object is refused (it would fault)")
	_, tiny := shm_map_read(fd, 0)
	testing.expect(t, !tiny, "an empty size is refused")
}

@(test)
test_shm_refuses_what_is_not_shared_memory :: proc(t: ^testing.T) {
	_, ok := shm_create(nil)
	testing.expect(t, !ok, "nothing to share")
	p: [2]posix.FD
	if !testing.expect(t, posix.pipe(&p) == .OK, "pipe") do return
	defer { posix.close(p[0]); posix.close(p[1]) }
	_, mapped := shm_map_read(p[0], 8)
	testing.expect(t, !mapped, "a pipe is not mapped")
}

@(test)
test_shm_fd_cannot_be_written_or_resized :: proc(t: ^testing.T) {
	fd, ok := shm_create([]u8{1, 2, 3, 4})
	if !testing.expect(t, ok, "created") do return
	defer posix.close(fd)
	ptr := posix.mmap(nil, 4, {.READ, .WRITE}, {.SHARED}, fd, 0)
	testing.expect(t, ptr == posix.MAP_FAILED, "no writable mapping")
	testing.expect(t, posix.ftruncate(fd, 1 << 20) != .OK, "no resize")
}

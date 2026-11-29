#+build linux
package platform_procinfo

// Linux process info via /proc/<pid>/stat and /proc/stat.

import "core:fmt"
import "core:strconv"
import "core:strings"
import "core:sys/posix"

@(private = "file")
_boot_time_sec :: proc() -> i64 {
	buf: [2048]u8
	fd := posix.open("/proc/stat", {.CLOEXEC})
	if fd < 0 do return 0
	defer posix.close(fd)
	n := posix.read(fd, raw_data(buf[:]), len(buf) - 1)
	if n <= 0 do return 0
	buf[n] = 0
	content := string(buf[:n])
	for line in strings.split_lines_iterator(&content) {
		if strings.has_prefix(line, "btime ") {
			rest := strings.trim_space(line[6:])
			val, _ := strconv.parse_i64(rest)
			return val
		}
	}
	return 0
}

@(private = "file")
_parse_stat :: proc(s: string) -> (ppid: i32, starttime: i64, ok: bool) {
	rparen := strings.last_index_byte(s, ')')
	if rparen < 0 || rparen + 2 >= len(s) do return 0, 0, false
	rest := s[rparen + 2:]
	field_idx := 3
	for field in strings.fields_iterator(&rest) {
		if field_idx == 4 {
			val, parse_ok := strconv.parse_i64(field)
			if !parse_ok do return 0, 0, false
			ppid = i32(val)
		} else if field_idx == 22 {
			val, parse_ok := strconv.parse_i64(field)
			if !parse_ok do return 0, 0, false
			starttime = val
			return ppid, starttime, true
		}
		field_idx += 1
	}
	return 0, 0, false
}

@(private)
_proc_info_os :: proc(pid: i32) -> (ppid: i32, start_ns: i64, ok: bool) {
	if pid <= 0 do return 0, 0, false
	path_buf: [64]u8
	path := fmt.bprintf(path_buf[:len(path_buf) - 1], "/proc/%d/stat", pid)
	path_buf[len(path)] = 0
	fd := posix.open(cstring(&path_buf[0]), {.CLOEXEC})
	if fd < 0 do return 0, 0, false
	defer posix.close(fd)

	buf: [1024]u8
	n := posix.read(fd, raw_data(buf[:]), len(buf) - 1)
	if n <= 0 do return 0, 0, false
	buf[n] = 0

	ppid_val, starttime_ticks, parse_ok := _parse_stat(string(buf[:n]))
	if !parse_ok do return 0, 0, false

	clk_tck := posix.sysconf(._CLK_TCK)
	if clk_tck <= 0 do clk_tck = 100
	btime := _boot_time_sec()

	start_sec := btime + (starttime_ticks / i64(clk_tck))
	rem_ticks := starttime_ticks % i64(clk_tck)
	ns := start_sec * 1_000_000_000 + (rem_ticks * 1_000_000_000 / i64(clk_tck))
	return ppid_val, ns, true
}

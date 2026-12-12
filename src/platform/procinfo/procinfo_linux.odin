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

// Stat: the fields of /proc/<pid>/stat these queries read.
@(private = "file")
Stat :: struct {
	ppid:      i32,
	session:   i32,
	starttime: i64,
}

// _parse_stat reads fields 4 (ppid), 6 (session) and 22 (starttime) of
// /proc/<pid>/stat, counting from the field after the last ')' (comm may
// hold spaces and parentheses).
@(private = "file")
_parse_stat :: proc(s: string) -> (st: Stat, ok: bool) {
	rparen := strings.last_index_byte(s, ')')
	if rparen < 0 || rparen + 2 >= len(s) do return {}, false
	rest := s[rparen + 2:]
	field_idx := 3
	for field in strings.fields_iterator(&rest) {
		switch field_idx {
		case 4, 6, 22:
			val, parse_ok := strconv.parse_i64(field)
			if !parse_ok do return {}, false
			switch field_idx {
			case 4: st.ppid = i32(val)
			case 6: st.session = i32(val)
			case 22:
				st.starttime = val
				return st, true
			}
		}
		field_idx += 1
	}
	return {}, false
}

// _read_stat reads and parses /proc/<pid>/stat.
@(private = "file")
_read_stat :: proc(pid: i32) -> (st: Stat, ok: bool) {
	path_buf: [64]u8
	path := fmt.bprintf(path_buf[:len(path_buf) - 1], "/proc/%d/stat", pid)
	path_buf[len(path)] = 0
	fd := posix.open(cstring(&path_buf[0]), {.CLOEXEC})
	if fd < 0 do return {}, false
	defer posix.close(fd)
	buf: [1024]u8
	n := posix.read(fd, raw_data(buf[:]), len(buf) - 1)
	if n <= 0 do return {}, false
	return _parse_stat(string(buf[:n]))
}

@(private)
_proc_info_os :: proc(pid: i32) -> (ppid: i32, start_ns: i64, ok: bool) {
	if pid <= 0 do return 0, 0, false
	st := _read_stat(pid) or_return
	starttime_ticks := st.starttime

	clk_tck := posix.sysconf(._CLK_TCK)
	if clk_tck <= 0 do clk_tck = 100
	btime := _boot_time_sec()

	start_sec := btime + (starttime_ticks / i64(clk_tck))
	rem_ticks := starttime_ticks % i64(clk_tck)
	ns := start_sec * 1_000_000_000 + (rem_ticks * 1_000_000_000 / i64(clk_tck))
	return st.ppid, ns, true
}

@(private)
_proc_sid_os :: proc(pid: i32) -> (sid: i32, ok: bool) {
	st := _read_stat(pid) or_return
	return st.session, true
}

@(private)
_sid_has_members_os :: proc(sid: i32) -> bool {
	dir := posix.opendir("/proc")
	if dir == nil do return true
	defer posix.closedir(dir)
	for {
		ent := posix.readdir(dir)
		if ent == nil do break
		name := string(cstring(&ent.d_name[0]))
		pid, is_pid := strconv.parse_int(name)
		if !is_pid || pid <= 0 do continue
		if got, ok := _proc_sid_os(i32(pid)); ok && got == sid do return true
	}
	return false
}

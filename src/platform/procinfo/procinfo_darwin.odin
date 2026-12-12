#+build darwin
package platform_procinfo

// Darwin process info via proc_pidinfo(PROC_PIDTBSDINFO).

import "core:c"
import "core:sys/posix"

foreign import libc "system:System.framework"

@(default_calling_convention="c")
foreign libc {
	proc_pidinfo :: proc(pid: c.int, flavor: c.int, arg: c.uint64_t, buffer: rawptr, buffersize: c.int) -> c.int ---
	proc_listallpids :: proc(buffer: rawptr, buffersize: c.int) -> c.int ---
	getsid :: proc(pid: posix.pid_t) -> posix.pid_t ---
}

// PIDS_MAX: the pids sid_has_members lists at most (kern.maxproc is below it
// on a Mac); a fuller listing answers true.
@(private = "file")
PIDS_MAX :: 16384

@(private = "file")
PROC_PIDTBSDINFO :: 3

@(private = "file")
Proc_Bsd_Info :: struct {
	pbi_flags:        u32,
	pbi_status:       u32,
	pbi_xstatus:      u32,
	pbi_pid:          u32,
	pbi_ppid:         u32,
	pbi_uid:          posix.uid_t,
	pbi_gid:          posix.gid_t,
	pbi_ruid:         posix.uid_t,
	pbi_rgid:         posix.gid_t,
	pbi_svuid:        posix.uid_t,
	pbi_svgid:        posix.gid_t,
	rfu_1:            u32,
	pbi_comm:         [16]u8,
	pbi_name:         [32]u8,
	pbi_nfiles:       u32,
	pbi_pgid:         u32,
	pbi_pjobc:        u32,
	e_tdev:           u32,
	e_tpgid:          u32,
	pbi_nice:         i32,
	pbi_start_tvsec:  u64,
	pbi_start_tvusec: u64,
}

@(private)
_proc_info_os :: proc(pid: i32) -> (ppid: i32, start_ns: i64, ok: bool) {
	if pid <= 0 do return 0, 0, false
	info: Proc_Bsd_Info
	ret := proc_pidinfo(c.int(pid), PROC_PIDTBSDINFO, 0, &info, size_of(info))
	if ret < size_of(info) do return 0, 0, false
	ns := i64(info.pbi_start_tvsec) * 1_000_000_000 + i64(info.pbi_start_tvusec) * 1_000
	return i32(info.pbi_ppid), ns, true
}

@(private)
_proc_sid_os :: proc(pid: i32) -> (sid: i32, ok: bool) {
	got := getsid(posix.pid_t(pid))
	if got < 0 do return 0, false
	return i32(got), true
}

@(private)
_sid_has_members_os :: proc(sid: i32) -> bool {
	pids := make([]i32, PIDS_MAX, context.temp_allocator)
	n := int(proc_listallpids(raw_data(pids), c.int(len(pids) * size_of(i32))))
	if n <= 0 || n >= len(pids) do return true
	for pid in pids[:n] {
		if got, ok := _proc_sid_os(pid); ok && got == sid do return true
	}
	return false
}

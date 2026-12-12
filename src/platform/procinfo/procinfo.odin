package platform_procinfo

// Process identity and lineage queries.
// Callers compare Proc_Id (pid + start_ns), not pid alone, to be immune to pid reuse.

Proc_Id :: struct {
	pid:      i32,
	start_ns: i64,
}

// proc_info returns the parent pid and process start time in nanoseconds.
// Processes that no longer exist or cannot be queried return ok = false.
proc_info :: proc(pid: i32) -> (ppid: i32, start_ns: i64, ok: bool) {
	return _proc_info_os(pid)
}

// proc_ancestors fills out with the process lineage starting with pid itself
// down to pid 1 or the capacity of out (zero alloc).
// Returns the number of entries written. Stale or vanished processes stop early.
proc_ancestors :: proc(pid: i32, out: []Proc_Id) -> int {
	if len(out) == 0 || pid <= 0 do return 0
	cur := pid
	n := 0
	for n < len(out) {
		ppid, start_ns, ok := proc_info(cur)
		if !ok do break
		out[n] = {pid = cur, start_ns = start_ns}
		n += 1
		if cur == 1 || ppid <= 0 || ppid == cur do break
		cur = ppid
	}
	return n
}

// proc_sid returns the POSIX session pid belongs to: the pid of its leader.
// A process gone or not visible returns ok = false.
proc_sid :: proc(pid: i32) -> (sid: i32, ok: bool) {
	if pid <= 0 do return 0, false
	return _proc_sid_os(pid)
}

// sid_has_members: a live process belongs to POSIX session sid. A listing
// that cannot be read or does not fit answers true: a caller keeping a
// confinement while its session has members keeps it then.
sid_has_members :: proc(sid: i32) -> bool {
	if sid <= 0 do return false
	return _sid_has_members_os(sid)
}

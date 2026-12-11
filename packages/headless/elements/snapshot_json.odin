package headless_elements

// Snapshots saved by `term session snapshot --save` (JSON, enum names), for
// adapter tests (term.screen.load) and golden files. Reading the file is the
// caller's: elements is sans-I/O.

import "core:encoding/json"
import proto "../../session_wire"

snapshot_parse :: proc(data: []u8, allocator := context.allocator) -> (snap: proto.Snapshot, ok: bool) {
	if json.unmarshal(data, &snap, allocator = allocator) != nil do return {}, false
	return snap, int(snap.cols) > 0 && int(snap.rows) > 0 && len(snap.screen) <= int(snap.rows)
}

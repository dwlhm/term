package ui

import "core:fmt"

// Geometric & structural invariant verifier for Ui_Scene.

// SINGLE_INSTANCE_KINDS may appear at most once per scene: there is one identity pill.
SINGLE_INSTANCE_KINDS :: bit_set[Ui_Target_Kind]{.Identity_Title, .Identity_Group}

Verify_Report :: struct {
	ok:                 bool,
	containment_errors: int,
	duplicate_errors:   int,
	bounds_errors:      int,
	first_error:        [256]u8,
	first_error_len:    int,
}

@(private = "file")
_record_error :: proc(rep: ^Verify_Report, format: string, args: ..any) {
	if rep == nil || rep.first_error_len > 0 do return
	msg := fmt.bprintf(rep.first_error[:], format, ..args)
	rep.first_error_len = len(msg)
}

ui_verify_scene :: proc(s: ^Ui_Scene) -> Verify_Report {
	rep: Verify_Report
	if s == nil {
		rep.ok = true
		return rep
	}

	screen_box := box_root(s.screen_w, s.screen_h)

	// (a) Check child containment within parent_box and (b) a single-instance kind appears once
	for i in 0..<s.visual_count {
		v := s.visuals[i]
		if v.has_parent && !box_contains(v.parent_box, v.box) {
			rep.containment_errors += 1
			_record_error(&rep, "visual[%d] kind=%v index=%d outside parent_box", i, v.kind, v.index)
		}

		if v.kind in SINGLE_INSTANCE_KINDS {
			for j in (i + 1)..<s.visual_count {
				if s.visuals[j].kind == v.kind {
					rep.duplicate_errors += 1
					_record_error(&rep, "duplicate %v at visual[%d] and [%d]", v.kind, i, j)
					break
				}
			}
		}
	}

	// (c) Check every hit box is within [0, 0, screen_w, screen_h] (within 1.0px eps)
	for i in 0..<s.hit_count {
		h := s.hits[i]
		if !box_contains(screen_box, h.box, 1.0) {
			rep.bounds_errors += 1
			_record_error(&rep, "hit[%d] kind=%v index=%d outside screen bounds", i, h.kind, h.index)
		}
	}

	rep.ok = rep.containment_errors == 0 &&
		rep.duplicate_errors == 0 &&
		rep.bounds_errors == 0
	return rep
}

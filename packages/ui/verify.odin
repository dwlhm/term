package ui

import "core:fmt"

// Geometric & structural invariant verifier for Ui_Scene.

Verify_Report :: struct {
	ok:                 bool,
	containment_errors: int,
	overlap_errors:     int,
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

	// (a) Check child containment within parent_box and (b) duplicate Tab_Item (kind, index)
	for i in 0..<s.visual_count {
		v := s.visuals[i]
		if v.has_parent && !box_contains(v.parent_box, v.box) {
			rep.containment_errors += 1
			_record_error(&rep, "visual[%d] kind=%v index=%d outside parent_box", i, v.kind, v.index)
		}

		if v.kind == .Tab_Item {
			for j in (i + 1)..<s.visual_count {
				other := s.visuals[j]
				if other.kind == v.kind && other.index == v.index {
					rep.duplicate_errors += 1
					_record_error(&rep, "duplicate Tab_Item index=%d at visual[%d] and [%d]", v.index, i, j)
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

	_check_label_overlaps(s, &rep)

	rep.ok = rep.containment_errors == 0 &&
		rep.overlap_errors == 0 &&
		rep.duplicate_errors == 0 &&
		rep.bounds_errors == 0
	return rep
}

// _check_label_overlaps: a group label never overlaps a tab card or another label.
@(private = "file")
_check_label_overlaps :: proc(s: ^Ui_Scene, rep: ^Verify_Report) {
	for i in 0..<s.visual_count {
		v := s.visuals[i]
		if v.kind != .Group_Label do continue
		for j in 0..<s.visual_count {
			o := s.visuals[j]
			if j == i || (o.kind != .Tab_Item && o.kind != .Group_Label) do continue
			if box_overlaps(v.box, o.box, 0.5) {
				rep.overlap_errors += 1
				_record_error(rep, "group label visual[%d] overlaps %v visual[%d]", i, o.kind, j)
			}
		}
	}
}

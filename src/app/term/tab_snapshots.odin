package term

// The last picture of each tab, for the Overview's cards.
//
// The terminal layer holds the whole active tab. When it is about to be drawn for
// another tab, the pixels still in it are the old tab's last screen, so that is
// when they are copied. Not in the picture: popups (their own layer) and panes that
// show an OSC 8400 image (their own app layers).

import contract "../../../packages/composer/backend"
import snapshot "../../core/render/snapshot"
import composer "../../../packages/composer"
import tabs_feat "../../features/tabs"

// Drawn_Tab is what the terminal layer holds now; tab_id 0 is no tab.
Drawn_Tab :: struct {
	tab_id:        u32,
	rect:          composer.Composer_Rect,
	layer_version: u32, // a new texture (resize) no longer holds the tab
}

// composer_view_snapshot_tabs runs before the terminal layer l is drawn for the active
// tab, in the encoder that will draw it. rect is the part of l the active tab will fill.
composer_view_snapshot_tabs :: proc(
	cv: ^Composer_View,
	enc: contract.Gpu_CommandEncoder,
	l: ^composer.Composer_Layer,
	tm: ^tabs_feat.Tabs_Manager,
	rect: composer.Composer_Rect,
) {
	if cv == nil || l == nil || tm == nil do return

	for item in cv.snapshots.items {
		if item.key != 0 && tabs_feat.tabs_manager_tab_index(tm, u32(item.key)) < 0 {
			snapshot.snapshot_drop(&cv.snapshots, item.key)
		}
	}

	next := Drawn_Tab{rect = rect, layer_version = l.version}
	if _, active := tabs_feat.tabs_manager_get_active(tm); active != nil do next.tab_id = active.id

	old := cv.drawn_tab
	cv.drawn_tab = next
	if old.tab_id == next.tab_id || old.layer_version != l.version do return
	if tabs_feat.tabs_manager_tab_index(tm, old.tab_id) < 0 do return
	_ = snapshot.snapshot_capture(&cv.snapshots, enc, snapshot.Snapshot_Key(old.tab_id), l, old.rect)
}

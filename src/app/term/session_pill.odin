package term

import "core:fmt"

import ui "../../../packages/ui"
import comp "../../../packages/ui/components"
import sess_feat "../../features/session"

// session_pill_label formats the background-session pill label into buf.
session_pill_label :: proc(reg: ^sess_feat.Session_Registry, buf: []u8) -> string {
	count := sess_feat.session_registry_count(reg)
	attention := sess_feat.session_registry_attention_count(reg)
	if count == 0 do return ""
	if attention == 0 do return fmt.bprintf(buf, "%d background", count)
	return fmt.bprintf(buf, "%d background · %d new", count, attention)
}

// session_pill_width returns the pill width for the given registry (0 when empty).
session_pill_width :: proc(layout: ^Layout_State, reg: ^sess_feat.Session_Registry) -> f32 {
	if layout == nil || sess_feat.session_registry_count(reg) == 0 do return 0
	buf: [64]u8
	label := session_pill_label(reg, buf[:])
	return comp.status_pill_width(label, layout.metrics.scale, metrics_text_measure(&layout.metrics))
}

session_pill_props :: proc(
	layout: ^Layout_State,
	g: Tab_Bar_Geometry,
	reg: ^sess_feat.Session_Registry,
	active: bool,
) -> (props: comp.Status_Pill_Props, ok: bool) {
	if g.pill_rect[2] <= 0 || layout == nil do return {}, false
	label := session_pill_label(reg, make([]u8, 64, context.temp_allocator))
	if len(label) == 0 do return {}, false
	attention := sess_feat.session_registry_attention_count(reg)
	busy := false
	if reg != nil do for entry in reg.entries do busy ||= entry.state == .Running || entry.state == .Blocked
	return comp.Status_Pill_Props{
		box             = ui.box_from_rect(g.pill_rect),
		label           = label,
		attention_count = attention,
		busy            = busy,
		active          = active,
		hovered         = layout.tab_bar_hover.kind == .Session_Pill,
		scale           = layout.metrics.scale,
		alpha           = g.alpha,
		measure         = metrics_text_measure(&layout.metrics),
	}, true
}

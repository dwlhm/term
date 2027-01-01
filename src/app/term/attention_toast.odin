package term

// Attention toast (chrome-on-demand 9a, 9g): the tab that most urgently waits for the person,
// next to the identity pill. There is one toast; "+N" counts the other waiting tabs.
// With no tab waiting, a notification of the tab on screen has the place for a few seconds (9p).
// Entrance/exit uses gui.spring_step + Visual.offset (zero Taffy relayout, zero alloc, 0% idle CPU).

import "core:fmt"
import "core:time"
import "../../../packages/gui"
import gui_widgets "../../../packages/gui/widgets"
import extension "../../../packages/vt/extension"
import mux_feat "../../features/multiplexer"
import client_feat "../../features/session_client"
import tabs_feat "../../features/tabs"

@(private = "file")
TOAST_PILL_GAP :: f32(8) // logical pixels, to the right of the identity pill
@(private = "file")
TOAST_RIM_RED :: gui.Color(0xF38BA842) // 0.26
@(private = "file")
TOAST_RIM_YELLOW :: gui.Color(0xF9E2AF38) // 0.22
@(private = "file")
TOAST_RIM_BLUE :: gui.Color(0x89B4FA38) // 0.22

// Spring physics constants for top-bar attention toast.
TOAST_OPEN_OMEGA   :: f32(26.0) // rad/s (~240ms organic settle)
TOAST_OPEN_ZETA    :: f32(0.86) // subtle tactile settle on entrance
TOAST_CLOSE_OMEGA  :: f32(34.0) // rad/s (~185ms crisp exit)
TOAST_CLOSE_ZETA   :: f32(1.0)  // critically damped exit: fast start, smooth zero-vel tail
TOAST_SETTLE_POS   :: f32(0.001)
TOAST_SETTLE_VEL   :: f32(0.005)
TOAST_SLIDE_PX     :: f32(14.0) // horizontal emergence from beside identity pill
TOAST_ANIM_FRAME   :: 16 * time.Millisecond
TOAST_TITLE_BYTES  :: 128

ATTENTION_CONTEXT_BYTES :: len("in ") + tabs_feat.GROUP_NAME_MAX

TAB_NOTICE_TIME       :: 5 * time.Second
TAB_NOTICE_BODY_BYTES :: 256 // one line never shows more
@(private)
TAB_NOTICE_ICON :: "\uf0a2" // Nerd Fonts' outlined bell, in plat_font.SYMBOLS_FONT_PATH
@(private = "file")
TAB_NOTICE_BODY_COLOR :: gui.Color(0xBAC2DEFF) // Catppuccin Mocha subtext1
@(private = "file")
TAB_NOTICE_TITLE_GAP :: f32(8)

// Tab_Notice is the last notification that came from the tab on screen.
Tab_Notice :: struct {
	seq:       u32, // a new one for each notification; 0 = there never was one
	tab_id:    u32, // 0 = it ended
	until:     time.Duration, // on the gui's clock
	title_buf: [TOAST_TITLE_BYTES]u8,
	title_len: int,
	body_buf:  [TAB_NOTICE_BODY_BYTES]u8, // may be empty
	body_len:  int,
}

tab_notice_set :: proc(n: ^Tab_Notice, tab_id: u32, title, body: string, now: time.Duration) {
	n.seq = max(n.seq + 1, 1) // 0 is taken, also after a wrap
	n.tab_id = tab_id
	n.until = now + TAB_NOTICE_TIME
	n.title_len = copy(n.title_buf[:], _cut_utf8(title, len(n.title_buf)))
	n.body_len = copy(n.body_buf[:], _cut_utf8(body, len(n.body_buf)))
}

// app_show_tab_notice posts a transient top-bar notice anchored to the active tab.
app_show_tab_notice :: proc(app: ^Term_App, title, body: string) {
	if app == nil do return
	_, tab := tabs_feat.tabs_manager_get_active(&app.tabs_mgr)
	if tab == nil do return
	tab_notice_set(&app.gui.notice, tab.id, title, body, time.since(app.start_time))
	app_mark_chrome_dirty(app)
}

// app_see_active_tab shows a new notification (or dropped-notification notice,
// vt V7) of the tab on screen in the top bar and in its pane's status corner
// (9p/9q), then marks the tab as seen.
app_see_active_tab :: proc(app: ^Term_App) {
	idx, tab := tabs_feat.tabs_manager_get_active(&app.tabs_mgr)
	if pane := app_tab_notified_pane(tab, &app.mux); pane != nil && pane.session != nil {
		dropped := pane.session.dropped_unread
		title, body: string
		if pane.session.notify_unread > 0 {
			title = extension.terminal_notification_title(&pane.session.last_notification)
			body = extension.terminal_notification_body(&pane.session.last_notification)
			if len(title) > 0 || len(body) > 0 {
				// OSC 9 sends only a message body with no separate title; promote it
				// to the primary label so it is never hidden by a long tab/command title,
				// keeping the tab title as secondary context that trims first.
				if len(title) == 0 && len(body) > 0 {
					title = body
					body = tab_peer_display_title(&app.tabs_mgr, &app.mux, &app.clients, idx)
				} else if len(title) == 0 {
					title = tab_peer_display_title(&app.tabs_mgr, &app.mux, &app.clients, idx)
				}
				if dropped > 0 {
					if len(body) > 0 do body = fmt.tprintf("%s (+%d dropped)", body, dropped)
					else do body = fmt.tprintf("%d notifications dropped", dropped)
				}
			} else if dropped > 0 {
				title = "1 notification dropped" if dropped == 1 else fmt.tprintf("%d notifications dropped", dropped)
				body = tab_peer_display_title(&app.tabs_mgr, &app.mux, &app.clients, idx)
			}
		} else if dropped > 0 {
			title = "1 notification dropped" if dropped == 1 else fmt.tprintf("%d notifications dropped", dropped)
			body = tab_peer_display_title(&app.tabs_mgr, &app.mux, &app.clients, idx)
		}
		if len(title) > 0 || len(body) > 0 {
			now := time.since(app.start_time)
			tab_notice_set(&app.gui.notice, tab.id, title, body, now)
			// In a split tab, also show the notification in the originating pane's status corner
			// so the user sees which pane notified (single-pane tabs already use the top-bar toast).
			if !pane.is_floating && pane.surface_id == 0 && tab.split_tree != nil && tab.split_tree.kind != .Leaf {
				pane_notice_set(&app.gui.pane_notice, pane.id, title, body, now)
			}
		}
	}
	app_mark_active_tab_seen(&app.tabs_mgr, &app.mux)
}

// Attention_Tab is what the toast is about.
Attention_Tab :: struct {
	tab_id: u32,
	idx:    int,
	status: Overview_Status, // Unread or more urgent
	more:   int, // other tabs that wait too
}

// Attention_Toast_Anim drives C1-continuous spring fade + horizontal slide for the top-bar toast
// and freezes the last toast's content while it fades out. Zero heap allocations.
Attention_Toast_Anim :: struct {
	active:      bool,
	t:           f32, // spring position (0 = hidden, 1 = shown)
	vel:         f32, // spring velocity (units/s)
	last_now:    time.Duration,
	has_time:    bool,

	// Frozen snapshot for smooth fade-out when the last waiting tab clears.
	tab_id:      u32,
	notice_seq:  u32, // Tab_Notice.seq; 0 = a waiting tab, not a notification
	avatar:      Program_Avatar,
	status:      Overview_Status,
	more:        int,
	title_buf:   [TOAST_TITLE_BYTES]u8,
	title_len:   int,
	context_buf: [max(ATTENTION_CONTEXT_BYTES, TAB_NOTICE_BODY_BYTES)]u8, // or the notification's body
	context_len: int,
}

// attention_tab picks the most urgent waiting tab that is not already visible in the active
// group's tab strip (same group_id as active tab, unless hidden by overflow in visible_tab_ids).
// When visible_tab_ids is empty, falls back to suppressing tabs in the active tab's group_id
// when multiple groups exist, or always suppressing only the active tab when suppress_visible is false.
attention_tab :: proc(
	tabs: ^tabs_feat.Tabs_Manager,
	mux: ^mux_feat.Multiplexer,
	visible_tab_ids: []u32 = nil,
	suppress_active_group := true,
) -> (top: Attention_Tab, ok: bool) {
	if tabs == nil || mux == nil do return {}, false
	_, active := tabs_feat.tabs_manager_get_active(tabs)
	waiting := 0
	for &tab, i in tabs.entries {
		status := overview_tab_waiting(tabs, mux, i)
		if status == .None do continue
		if suppress_active_group && active != nil && tab.group_id == active.group_id {
			if len(visible_tab_ids) == 0 {
				continue
			}
			shown := false
			for vid in visible_tab_ids do if vid == tab.id { shown = true; break }
			if shown do continue
		}
		waiting += 1
		if status > top.status do top = {tab_id = tab.id, idx = i, status = status}
	}
	top.more = waiting - 1
	return top, waiting > 0
}

@(private = "file")
_toast_rim_for :: proc "contextless" (status: Overview_Status) -> gui.Color {
	p := term_palette()
	#partial switch status {
	case .Failed:    return term_color(p.danger_rim)
	case .Needs_You: return term_color(p.warning_rim)
	case .Unread:    return term_color(p.accent_rim)
	}
	return 0
}

// attention_toast_props is the toast for top, beside pill. The context label is in context_buf.
attention_toast_props :: proc(
	tabs: ^tabs_feat.Tabs_Manager,
	top: Attention_Tab,
	pill: gui.Layout_Rect,
	opacity: f32,
	context_buf: ^[ATTENTION_CONTEXT_BYTES]u8,
	mux: ^mux_feat.Multiplexer = nil,
	clients: ^client_feat.Client_Set = nil,
) -> gui_widgets.Toast_Props {
	theme := term_toast_theme(term_palette())
	props := gui_widgets.Toast_Props {
		x            = pill.x + pill.w + TOAST_PILL_GAP,
		y            = pill.y + (pill.h - theme.height) / 2,
		title        = tab_peer_display_title(tabs, mux, clients, top.idx),
		status       = overview_status_text(top.status),
		accent_color = overview_status_color(top.status),
		rim_color    = _toast_rim_for(top.status),
		action_label = gui_widgets.TOAST_ACTION_DEFAULT,
		more_count   = top.more,
		opacity      = opacity,
		theme        = theme,
	}
	if group := tabs_feat.tabs_manager_find_group(tabs, tabs.entries[top.idx].group_id); group != nil {
		props.context_label = fmt.bprintf(context_buf[:], "in %s", tabs_feat.group_name(group))
	}
	return props
}

// attention_toast_anim_step advances the toast spring at now, schedules gui.request_wake while
// in motion, and builds the Toast_Props to draw (or ok = false when fully hidden). notice, which
// may be nil, shows only when has_toast is false.
attention_toast_anim_step :: proc(
	a: ^Attention_Toast_Anim,
	ui: ^gui.Ui,
	now: time.Duration,
	tabs: ^tabs_feat.Tabs_Manager,
	top: Attention_Tab,
	has_toast: bool,
	pill: gui.Layout_Rect,
	pill_alpha: f32,
	notice: ^Tab_Notice,
	avatar: Program_Avatar = {},
	mux: ^mux_feat.Multiplexer = nil,
	clients: ^client_feat.Client_Set = nil,
) -> (props: gui_widgets.Toast_Props, tab_id: u32, ok: bool) {
	if a == nil do return {}, 0, false

	// Snapshot live toast data when present; keep the previous snapshot frozen while closing.
	just_started := false
	if has_toast && tabs != nil {
		if !a.active {
			just_started = true
		} else if top.tab_id != a.tab_id || a.notice_seq != 0 {
			// Gentle tactile impulse when a different waiting tab promotes into the toast slot.
			a.t = min(a.t, f32(0.76))
			a.vel = max(a.vel, f32(2.0))
		} else if top.more > a.more {
			// Subtle nudge when additional waiting tabs join "+N".
			a.t = min(a.t, f32(0.88))
			a.vel = max(a.vel, f32(1.5))
		}
		a.active = true
		a.tab_id = top.tab_id
		a.notice_seq = 0
		a.avatar = avatar
		a.status = top.status
		a.more = top.more
		title := tab_peer_display_title(tabs, mux, clients, top.idx)
		a.title_len = copy(a.title_buf[:], title)
		a.context_len = 0
		if group := tabs_feat.tabs_manager_find_group(tabs, tabs.entries[top.idx].group_id); group != nil {
			ctx := fmt.bprintf(a.context_buf[:], "in %s", tabs_feat.group_name(group))
			a.context_len = len(ctx)
		}
	} else if notice != nil {
		if !a.active {
			just_started = true
		} else if a.notice_seq != notice.seq {
			a.t = min(a.t, f32(0.76))
			a.vel = max(a.vel, f32(2.0))
		}
		a.active = true
		a.tab_id = notice.tab_id
		a.notice_seq = notice.seq
		a.avatar = avatar if !avatar.is_shell else {} // the bell says more than a prompt
		a.status = .None
		a.more = 0
		a.title_len = copy(a.title_buf[:], notice.title_buf[:notice.title_len])
		a.context_len = copy(a.context_buf[:], notice.body_buf[:notice.body_len])
	} else {
		if a.active do just_started = true
		a.active = false
	}

	target: f32 = 1.0 if a.active else 0.0
	if !a.active && a.t <= TOAST_SETTLE_POS && abs(a.vel) < TOAST_SETTLE_VEL {
		a.t, a.vel = 0, 0
		a.has_time = false
		return {}, 0, false
	}

	// Compute dt safely: never eat an idle sleep gap on the trigger frame.
	dt: f32 = 0
	if a.has_time && !just_started {
		raw := f32(time.duration_seconds(now - a.last_now))
		if raw > 0 do dt = min(raw, f32(0.05))
	} else if a.active && a.t == 0 {
		// On first appear frame (including unit tests at constant now=0), advance a small step
		// so the toast is immediately visible and starts moving smoothly.
		dt = f32(1.0 / 60.0)
	}
	a.last_now = now
	a.has_time = true

	if dt > 0 {
		omega := TOAST_OPEN_OMEGA if a.active else TOAST_CLOSE_OMEGA
		zeta := TOAST_OPEN_ZETA if a.active else TOAST_CLOSE_ZETA
		a.t, a.vel = gui.spring_step(a.t, a.vel, target, omega, zeta, dt)
	}

	if abs(a.t - target) < TOAST_SETTLE_POS && abs(a.vel) < TOAST_SETTLE_VEL {
		a.t = target
		a.vel = 0
		if !a.active {
			a.has_time = false
			return {}, 0, false
		}
	} else if ui != nil {
		gui.request_wake(ui, now + TOAST_ANIM_FRAME)
	}

	eff_opacity := clamp(a.t, f32(0), f32(1)) * clamp(pill_alpha, f32(0), f32(1))
	if eff_opacity <= 0.002 do return {}, 0, false

	p := term_palette()
	theme := term_toast_theme(p)
	props = gui_widgets.Toast_Props {
		x               = pill.x + pill.w + TOAST_PILL_GAP,
		y               = pill.y + (pill.h - theme.height) / 2,
		title           = string(a.title_buf[:a.title_len]),
		icon            = a.avatar.image,
		icon_letter     = a.avatar.tile,
		context_label   = string(a.context_buf[:a.context_len]),
		status          = overview_status_text(a.status),
		accent_color    = overview_status_color(a.status),
		rim_color       = _toast_rim_for(a.status),
		action_label    = gui_widgets.TOAST_ACTION_DEFAULT,
		more_count      = a.more,
		opacity         = eff_opacity,
		offset          = {-(1.0 - a.t) * TOAST_SLIDE_PX, 0},
		non_interactive = !a.active,
		theme           = theme,
	}
	if a.notice_seq != 0 {
		props.status = ""
		props.hide_action = true
		props.leading_icon = TAB_NOTICE_ICON
		props.theme.context_text = term_color(p.text_soft)
		props.theme.title_gap = TAB_NOTICE_TITLE_GAP
	}
	return props, a.tab_id, true
}

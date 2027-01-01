package term

// Single owner mapping core_theme.Chrome_Palette -> every packages/gui/widgets theme.
// Zero allocations; packages/gui/widgets stays generic and Term-free.

import gui "../../../packages/gui"
import gui_widgets "../../../packages/gui/widgets"
import ui "../../core/theme"

term_color :: #force_inline proc "contextless" (c: u32) -> gui.Color {
	return gui.Color(c)
}

term_shadow :: #force_inline proc "contextless" (s: ui.Shadow_Token) -> gui.Shadow {
	return {offset = s.offset, blur = s.blur, spread = s.spread, color = gui.Color(s.color)}
}

term_palette :: #force_inline proc "contextless" () -> ui.Chrome_Palette {
	return ui.chrome_palette()
}

term_window_bg_color :: #force_inline proc "contextless" () -> gui.Color {
	rgb := ui.chrome_palette().window_bg_rgb
	return gui.rgba(rgb[0], rgb[1], rgb[2])
}

term_dialog_theme :: proc "contextless" (p: ui.Chrome_Palette) -> gui_widgets.Dialog_Theme {
	return gui_widgets.Dialog_Theme{
		scrim_bg             = gui.Color(p.scrim),
		panel_bg             = gui.Color(p.surface),
		panel_border         = gui.Color(p.border),
		panel_top_highlight  = gui.Color(p.top_highlight_strong),
		panel_bottom_shade   = gui.Color(p.bottom_shade),
		panel_shadow         = term_shadow(p.shadow_modal),
		title_color          = gui.Color(p.text),
		body_color           = gui.Color(p.text_soft),
		highlight_bg         = gui.Color(p.canvas_bg),
		highlight_border     = gui.Color(p.border),
		highlight_text       = gui.Color(p.highlight_text),
		list_bg              = gui.Color(p.canvas_bg),
		list_border          = gui.Color(p.border_recessed),
		list_top_shade       = gui.Color(p.recessed_top_shade),
		list_bottom_hl       = gui.Color(p.recessed_bottom_hl),
		row_bg               = 0,
		row_alt_bg           = 0,
		row_hover_bg         = gui.Color(p.row_hover),
		row_selected_bg      = gui.Color(p.row_selected),
		row_text             = gui.Color(p.text),
		row_sub_text         = gui.Color(p.text_muted),
		seg_track_bg         = gui.Color(p.surface),
		seg_on_bg            = gui.Color(p.surface_hover),
		seg_on_text          = gui.Color(p.text),
		seg_off_bg           = gui.Color(p.danger),
		seg_off_text         = gui.Color(p.text_on_accent),
		seg_idle_text        = gui.Color(p.text_muted),
		bar_bg               = gui.Color(p.surface),
		bar_border           = gui.Color(p.border),
		bar_top_highlight    = gui.Color(p.top_highlight_soft),
		bar_shadow           = term_shadow(p.shadow_sm),
		btn_bg               = gui.Color(p.surface_raised),
		btn_hover_bg         = gui.Color(p.surface_hover),
		btn_ghost_text       = gui.Color(p.text_soft),
		btn_ghost_hover_bg   = gui.Color(p.toast_btn_bg),
		btn_primary_bg       = gui.Color(p.accent),
		btn_primary_hover_bg = gui.Color(p.accent_hover),
		btn_danger_bg        = gui.Color(p.danger),
		btn_danger_hover_bg  = gui.Color(p.danger_hover),
		btn_text             = gui.Color(p.text),
		btn_primary_text     = gui.Color(p.text_on_accent),
		keycap_bg            = gui.Color(p.surface),
		keycap_on_accent_bg  = gui.Color(p.keycap_on_accent_bg),
		keycap_text          = gui.Color(p.text),
		radius               = 16,
		width                = 420,
	}
}

term_palette_theme :: proc "contextless" (p: ui.Chrome_Palette) -> gui_widgets.Palette_Theme {
	return gui_widgets.Palette_Theme{
		scrim_bg          = gui.Color(p.scrim),
		panel_bg          = gui.Color(p.panel_bg),
		panel_border      = gui.Color(p.border_strong),
		panel_top_hl      = gui.Color(p.top_highlight),
		panel_bottom_sh   = gui.Color(p.bottom_shade),
		panel_shadow      = term_shadow(p.shadow_menu),
		panel_outline     = gui.Color(p.outline),
		input_bg          = gui.Color(p.surface if p.scheme == .Light else p.canvas_bg),
		input_ring        = gui.Color(p.accent),
		input_shadow      = term_shadow(p.shadow_card_selected if p.scheme == .Dark else p.shadow_md),
		input_icon        = gui.Color(p.text_muted),
		input_text        = gui.Color(p.text),
		placeholder_color = gui.Color(p.text_faint),
		selection_color   = gui.Color(p.accent_selection),
		sep_color         = gui.Color(p.divider),
		header_color      = gui.Color(p.text_muted),
		row_text          = gui.Color(p.text),
		row_sub_text      = gui.Color(p.text_muted),
		row_hover_bg      = gui.Color(p.row_hover),
		row_selected_bg   = gui.Color(p.surface_selected),
		row_selected_bdr  = 0,
		shortcut_color    = gui.Color(p.text_muted),
		empty_color       = gui.Color(p.text_soft),
		hint_bg           = gui.Color(p.surface),
		hint_border       = gui.Color(p.border),
		hint_top_hl       = gui.Color(p.top_highlight),
		hint_shadow       = term_shadow(p.shadow_md),
		hint_text         = gui.Color(p.text),
		keycap_bg         = gui.Color(p.surface_raised),
		keycap_text       = gui.Color(p.text),
		width             = 520,
		radius            = 12,
		top               = 60,
	}
}

term_settings_theme :: proc "contextless" (p: ui.Chrome_Palette) -> gui_widgets.Settings_Theme {
	return gui_widgets.Settings_Theme{
		scrim_bg         = gui.Color(p.scrim_strong),
		bg               = gui.Color(p.surface if p.scheme == .Light else p.canvas_bg),
		sidebar_bg       = gui.Color(p.mantle_bg),
		border           = gui.Color(p.border_strong),
		top_highlight    = gui.Color(p.top_highlight),
		divider          = gui.Color(p.divider if p.scheme == .Light else p.surface),
		shadow           = term_shadow(p.shadow_modal),
		title_text       = gui.Color(p.text),
		text             = gui.Color(p.text),
		muted_text       = gui.Color(p.text_muted),
		accent           = gui.Color(p.accent),
		accent_text      = gui.Color(p.text_on_accent),
		row_hover_bg     = gui.Color(p.row_hover if p.scheme == .Light else 0x31324466),
		control_bg       = gui.Color(p.surface_raised if p.scheme == .Light else p.surface),
		control_hover_bg = gui.Color(p.surface_hover if p.scheme == .Light else p.surface_raised),
		toggle_off_bg    = gui.Color(p.surface_hover if p.scheme == .Light else p.surface_raised),
		knob_bg          = gui.Color(0xFFFFFFFF if p.scheme == .Light else p.text),
		keycap_bg        = gui.Color(p.surface_raised if p.scheme == .Light else p.surface),
		radius           = 14,
	}
}

term_menu_theme :: proc "contextless" (p: ui.Chrome_Palette) -> gui_widgets.Menu_Theme {
	def := gui_widgets.MENU_THEME_DEFAULT
	return gui_widgets.Menu_Theme{
		bg                   = gui.Color(p.panel_bg | 0xFF),
		border               = gui.Color(p.border_strong),
		top_highlight        = gui.Color(p.top_highlight),
		bottom_shade         = gui.Color(p.bottom_shade),
		shadow               = term_shadow(p.shadow_menu),
		row_current_bg       = gui.Color(p.surface_raised if p.scheme == .Light else p.surface),
		text                 = gui.Color(p.text),
		danger_text          = gui.Color(p.danger),
		separator            = gui.Color(p.divider if p.scheme == .Light else p.surface_raised),
		keycap_bg            = gui.Color(p.surface_raised),
		keycap_text          = gui.Color(p.text),
		keycap_top_highlight = gui.Color(p.top_highlight_soft),
		keycap_bottom_shade  = gui.Color(p.bottom_shade),
		swatch_ring          = gui.Color(p.text),
		swatch_current_ring  = gui.Color((p.text & ~u32(0xFF)) | 0x80),
		radius               = def.radius,
		width                = def.width,
		font_size            = def.font_size,
	}
}

term_toast_theme :: proc "contextless" (p: ui.Chrome_Palette) -> gui_widgets.Toast_Theme {
	def := gui_widgets.TOAST_THEME_DEFAULT
	return gui_widgets.Toast_Theme{
		bg               = gui.Color(p.surface_toast),
		top_highlight    = gui.Color(p.top_highlight),
		bottom_shade     = gui.Color(p.bottom_shade),
		shadow           = term_shadow(p.shadow_toast),
		accent           = gui.Color(p.warning),
		rim              = gui.Color(p.border),
		title_text       = gui.Color(p.text),
		context_text     = gui.Color(p.text_muted),
		button_text      = gui.Color(p.text),
		button_bg        = gui.Color(p.toast_btn_bg),
		button_hover_bg  = gui.Color(p.toast_btn_hover),
		divider          = gui.Color(p.divider),
		more_bg          = gui.Color(p.surface_raised),
		more_hover_bg    = gui.Color(p.surface_hover),
		height           = PILL_H,
		radius           = PILL_H / 2,
		font_size        = TOP_BAR_NAME_FONT,
		button_font_size = TOP_BAR_META_FONT,
		more_font_size   = TOP_BAR_META_FONT,
		title_gap        = def.title_gap,
	}
}

term_popup_chips_theme :: proc "contextless" (p: ui.Chrome_Palette) -> gui_widgets.Popup_Chips_Theme {
	return gui_widgets.Popup_Chips_Theme{
		bg                = gui.Color(p.surface_pill),
		top_highlight     = gui.Color(p.top_highlight),
		bottom_shade      = gui.Color(p.bottom_shade),
		border            = gui.Color(p.border_strong if p.scheme == .Light else 0xFFFFFF12),
		stack_border      = gui.Color(p.border_strong),
		open_border       = gui.Color(p.accent),
		shadow            = term_shadow(p.shadow_md),
		avatar_text       = gui.Color(p.text_on_accent),
		avatar_ring       = gui.Color(p.surface),
		label_text        = gui.Color(p.text),
		running           = gui.Color(p.accent),
		more_bg           = gui.Color(p.surface_raised),
		more_hover_bg     = gui.Color(p.surface_hover),
		divider           = gui.Color(p.divider),
		add_icon          = gui.Color(p.text_muted),
		add_hover_bg      = gui.Color(p.pill_hover),
		border_width      = 1,
		open_border_width = 1.5,
		height            = PILL_H,
		radius            = PILL_H / 2,
		gap               = 0,
		chip_overlap      = 4, // leaves 7 px right padding clearance past each label
		stack_overlap     = 6, // 22 px avatars with 2 px ring stay clearly readable
		font_size         = TOP_BAR_NAME_FONT,
		avatar_font_size  = TOP_BAR_META_FONT,
	}
}

term_corner_pill_theme :: proc "contextless" (p: ui.Chrome_Palette) -> gui_widgets.Corner_Pill_Theme {
	return gui_widgets.Corner_Pill_Theme{
		bg              = gui.Color(p.surface),
		border          = gui.Color(p.border),
		top_highlight   = gui.Color(p.top_highlight_soft),
		shadow          = term_shadow(p.shadow_sm),
		drag_border     = gui.Color(p.border_strong),
		drag_shadow     = term_shadow(p.shadow_drag),
		detail_text     = gui.Color(p.text_muted),
		target_border   = gui.Color(p.surface_hover),
		active_border   = gui.Color(p.accent),
		active_bg       = gui.Color(p.accent_soft),
		grip            = gui.Color(p.text_faint),
		button_bg       = gui.Color(p.surface_raised),
		button_hover_bg = gui.Color(p.surface_hover),
		button_icon     = gui.Color(p.text),
	}
}

term_banner_theme :: proc "contextless" (p: ui.Chrome_Palette) -> gui_widgets.Banner_Theme {
	return gui_widgets.Banner_Theme{
		bg            = gui.Color(p.surface),
		highlight_bg  = gui.Color(p.surface),
		border        = gui.Color(p.border),
		top_highlight = gui.Color(p.top_highlight_soft),
		bottom_shade  = 0,
		shadow        = term_shadow(p.shadow_sm),
		text_color    = gui.Color(p.text),
		dot_color     = gui.Color(p.controlled),
		radius        = 14,
		height        = 28,
		font_size     = 11,
	}
}

term_panel_theme :: proc "contextless" (p: ui.Chrome_Palette) -> gui_widgets.Panel_Theme {
	return gui_widgets.Panel_Theme{
		scrim_bg           = gui.Color(p.scrim),
		bg                 = gui.Color(p.canvas_bg),
		border             = gui.Color(p.border_strong),
		top_highlight      = gui.Color(p.top_highlight_strong),
		bottom_shade       = 0,
		shadow             = term_shadow(p.shadow_modal),
		radius             = 10,
		outline            = gui.Color(p.outline),
		pill_bg            = gui.Color(p.surface),
		pill_border        = gui.Color(p.border),
		pill_top_highlight = gui.Color(p.top_highlight_soft),
		pill_bottom_shade  = gui.Color(p.bottom_shade),
		pill_shadow        = term_shadow(p.shadow_sm),
		grip               = gui.Color(p.text_faint),
		button_bg          = gui.Color(p.surface_raised),
		button_hover_bg    = gui.Color(p.surface_hover),
		button_icon        = gui.Color(p.text),
		title_text         = gui.Color(p.text),
		status_text        = gui.Color(p.text_muted),
	}
}

term_overview_theme :: proc "contextless" (p: ui.Chrome_Palette, level := Overview_Level.Groups) -> gui_widgets.Overview_Theme {
	def := gui_widgets.OVERVIEW_THEME_DEFAULT
	crust := gui.rgba(p.window_bg_rgb[0], p.window_bg_rgb[1], p.window_bg_rgb[2])
	theme := def
	theme.backdrop_bg = crust
	theme.preview_bg = gui.Color(p.canvas_bg)
	theme.tile_bg = gui.Color(p.canvas_bg)
	theme.card_border = gui.Color(p.border)
	theme.card_shadow = term_shadow(p.shadow_card)
	theme.card_selected_border = gui.Color(p.accent)
	theme.card_selected_shadow = term_shadow(p.shadow_card_selected)
	theme.pill_bg = gui.Color(p.surface)
	theme.pill_hover_bg = gui.Color(p.surface_raised)
	theme.pill_shadow = term_shadow(p.shadow_sm)
	theme.button_bg = gui.Color(p.surface_raised if p.scheme == .Light else p.surface_hover)
	theme.button_hover_bg = gui.Color(p.surface_hover if p.scheme == .Light else p.text_faint)
	theme.button_shadow = term_shadow(p.shadow_xs)
	theme.text = gui.Color(p.text)
	theme.text_soft = gui.Color(p.text_soft)
	theme.text_muted = gui.Color(p.text_muted)
	theme.text_faint = gui.Color(p.text_faint)
	theme.badge_text = gui.Color(p.text_on_accent)
	theme.field_bg = gui.Color(p.surface if p.scheme == .Light else p.canvas_bg)
	theme.field_border = gui.Color(p.border_strong)
	theme.field_shadow = term_shadow(p.shadow_md)
	theme.field_icon = gui.Color(p.text_muted)
	theme.bar_bg = gui.Color(p.surface_pill)
	theme.bar_hover_bg = gui.Color((p.surface_raised & ~u32(0xFF)) | 0xF0)
	theme.bar_border = gui.Color(p.border)
	theme.bar_shadow = term_shadow(p.shadow_md)
	theme.bar_divider = gui.Color(p.divider)
	theme.keycap_bg = gui.Color(p.surface_raised)
	theme.card_top_highlight = gui.Color(p.top_highlight_strong)
	theme.card_bottom_shade = gui.Color(p.bottom_shade)
	theme.pill_top_highlight = gui.Color(p.top_highlight)
	theme.pill_bottom_shade = gui.Color(p.bottom_shade)
	theme.status_top_highlight = gui.Color(p.top_highlight_strong)
	theme.button_top_highlight = gui.Color(p.top_highlight_strong)
	theme.field_top_highlight = gui.Color(p.top_highlight_soft)
	theme.field_bottom_shade = gui.Color(p.bottom_shade_soft)
	theme.keycap_top_highlight = gui.Color(p.top_highlight)
	theme.keycap_bottom_shade = gui.Color(p.bottom_shade)
	if level == .Popups {
		theme.card_min_w = 200
		theme.row_h = 196
	}
	return theme
}

package core_theme

// Flexoki (Dark and Light) design tokens and terminal color palette definitions.
// Colors: https://github.com/kepano/flexoki README (MIT, Steph Ango); roles:
// https://stephango.com/flexoki "Mappings". Every color here is a step of that
// palette, apart from pure black and white in translucent shades and highlights
// (src/app/term/theme_flexoki_test.odin checks it).
// Part of Core (may import only base: and core:).

import "core:math"

RADIUS_SM: f32 : 4.0
RADIUS_MD: f32 : 6.0
RADIUS_LG: f32 : 8.0

// 3-Tier Chrome UI Typography Scale (logical line-box height before DPI scale)
FONT_CHROME_TITLE: f32 : 20.0
FONT_CHROME_BODY:  f32 : 17.0
FONT_CHROME_META:  f32 : 15.0

// Color_Scheme is the resolved visual mode currently active.
Color_Scheme :: enum u8 {
	Dark = 0,
	Light,
}

// Theme_Mode is the user's configured appearance preference.
Theme_Mode :: enum u8 {
	System = 0, // follows OS appearance (falls back to Dark when unknown)
	Dark,
	Light,
}

// Shadow_Token matches gui.Shadow layout without importing packages/gui.
Shadow_Token :: struct {
	offset: [2]f32,
	blur:   f32,
	spread: f32,
	color:  u32, // 0xRRGGBBAA
}

// Chrome_Palette is the single source of truth for all chrome UI and terminal
// overlay colors in a Color_Scheme. All u32 fields are 0xRRGGBBAA sRGB.
Chrome_Palette :: struct {
	scheme:               Color_Scheme,

	// Window & Backdrop
	window_bg_rgb:        [3]u8, // window clear, top bar strip, overview backdrop
	scrim:                u32,   // modal/popup backdrop scrim
	scrim_strong:         u32,   // settings modal scrim

	// Surfaces (from recessed to elevated)
	canvas_bg:            u32,   // terminal pane, settings body, overview card preview, modal list
	mantle_bg:            u32,   // settings sidebar, peek header
	panel_bg:             u32,   // Command palette / menu panel surface
	surface:              u32,   // pills, dialogs, banners, search bar, zoom pill, dividers
	surface_pill:         u32,   // Top-bar floating pill / popup chips (translucent ~94-96%)
	surface_toast:        u32,   // Top-bar attention toast (translucent ~96%)
	surface_raised:       u32,   // buttons, keycaps, toggle-off, segmented controls
	surface_hover:        u32,   // hovered buttons, icon buttons
	surface_selected:     u32,   // Selected palette row
	row_hover:            u32,   // Subtle row hover fill
	row_selected:         u32,   // Subtle dialog row selected fill
	pill_hover:           u32,   // Hover tint inside identity pill / toast button
	toast_btn_bg:         u32,   // Toast action button resting bg
	toast_btn_hover:      u32,   // Toast action button hover bg
	disabled_btn_bg:      u32,   // Disabled round button bg (search bar)
	disabled_icon:        u32,   // Disabled round button icon (search bar)

	// Borders, Dividers & Bevels
	border:               u32,   // Standard subtle 1px border on pills/cards
	border_strong:        u32,   // Stronger border on modals/menus/inputs
	border_recessed:      u32,   // Recessed list border
	outline:              u32,   // 1px outer ring around floating cards
	divider:              u32,   // Hairline separator inside pills/bars/menus
	top_highlight:        u32,   // Specular top bevel (standard)
	top_highlight_soft:   u32,   // Specular top bevel (subtle)
	top_highlight_strong: u32,   // Specular top bevel (card/button)
	bottom_shade:         u32,   // Bottom edge shade
	bottom_shade_soft:    u32,   // Softer bottom edge shade
	recessed_top_shade:   u32,   // Sunken list top inner shadow
	recessed_bottom_hl:   u32,   // Sunken list bottom catch-light

	// Shadows
	shadow_xs:            Shadow_Token, // icon buttons / chips
	shadow_sm:            Shadow_Token, // search bar, corner pill, banner, zoom pill
	shadow_md:            Shadow_Token, // top-bar pill, popup chips, filter field
	shadow_toast:         Shadow_Token, // top-bar toast
	shadow_card:          Shadow_Token, // overview card
	shadow_card_selected: Shadow_Token, // overview selected card / peek sheet
	shadow_menu:          Shadow_Token, // context menu / palette card
	shadow_modal:         Shadow_Token, // dialog / settings / popup panel
	shadow_drag:          Shadow_Token, // dragging corner pill
	badge_hover_halo:     Shadow_Token, // identity pill group badge hover ring

	// Text Hierarchy
	text:                 u32,   // Primary text (≥ 7:1)
	text_soft:            u32,   // Secondary body text (≥ 5.5:1)
	text_muted:           u32,   // Metadata, labels, shortcuts, lens (≥ 4.5:1)
	text_faint:           u32,   // Placeholders, grips, inactive hollow cursor (≥ 3:1)
	text_on_accent:       u32,   // Text on colored badges, avatars, primary/danger buttons
	keycap_on_accent_bg:  u32,   // Keycap pill inside primary/danger button
	highlight_text:       u32,   // Highlighted controller/owner pill text (takeover dialog)

	// Semantic Accents
	accent:               u32,   // Orange (active tab, focus ring, primary action)
	accent_hover:         u32,   // Hover state for primary button
	accent_soft:          u32,   // Translucent accent tint (drop target fill, 14%)
	accent_selection:     u32,   // Text field selection highlight (35%)
	running:              u32,   // Cyan (running, progress, unread); the accent is too close to danger
	running_rim:          u32,   // Subtle cyan rim (toast unread)
	success:              u32,   // Green (done, your turn)
	warning:              u32,   // Yellow/Amber (needs you, not sent)
	warning_rim:          u32,   // Subtle warning rim (toast needs you)
	danger:               u32,   // Red (failed, kill/danger button)
	danger_hover:         u32,   // Hover state for danger button
	danger_soft:          u32,   // Subtle red hover bg (close pane button, 22%)
	danger_rim:           u32,   // Subtle red rim (toast failed / zoom pill urgent)
	controlled:           u32,   // Purple (controlled session banner dot)

	// Terminal Overlays (linear RGBA [4]f32)
	selection_bg:          [4]f32,
	selection_fg:          [4]f32,
	search_match_bg:       [4]f32,
	search_match_fg:       [4]f32,
	hyperlink_openable_bg: [4]f32,
	hyperlink_blocked_bg:  [4]f32,

	// Group & Popup Accents
	group_accents:        [6][3]u8, // Blue, Magenta, Cyan, Green, Yellow, Red
	popup_avatars:        [6]u32,   // 6 distinct avatar badge colors
}

// CHROME_PALETTE_DARK: Flexoki Dark. The window is as dark as the pane, so it
// never frames the pane in a lighter color. Accents are the 400 steps; red is
// 300, because red-400 is below 4.5:1 on surface.
CHROME_PALETTE_DARK :: Chrome_Palette {
	scheme               = .Dark,

	window_bg_rgb        = {0x10, 0x0F, 0x0F}, // black
	scrim                = 0x100F0F99,         // black, 60%
	scrim_strong         = 0x100F0FA6,         // black, 65%

	canvas_bg            = 0x100F0FFF,         // black
	mantle_bg            = 0x1C1B1AFF,         // base-950
	panel_bg             = 0x1C1B1AFF,         // base-950
	surface              = 0x1C1B1AFF,         // base-950
	surface_pill         = 0x1C1B1AF0,         // base-950, 94%
	surface_toast        = 0x1C1B1AF5,         // base-950, 96%
	surface_raised       = 0x282726FF,         // base-900
	surface_hover        = 0x343331FF,         // base-850
	surface_selected     = 0x282726FF,         // base-900
	row_hover            = 0xFFFFFF0A,
	row_selected         = 0xFFFFFF12,
	pill_hover           = 0x34333180,         // base-850, 50%
	toast_btn_bg         = 0xFFFFFF14,         // 8% white
	toast_btn_hover      = 0xFFFFFF29,         // 16% white
	disabled_btn_bg      = 0x1C1B1AFF,         // base-950
	disabled_icon        = 0x575653FF,         // base-700

	border               = 0xFFFFFF0F,         // 6% white
	border_strong        = 0xFFFFFF14,         // 8% white
	border_recessed      = 0x00000040,
	outline              = 0x00000080,
	divider              = 0xFFFFFF1A,         // 10% white
	top_highlight        = 0xFFFFFF17,         // 9% white
	top_highlight_soft   = 0xFFFFFF14,         // 8% white
	top_highlight_strong = 0xFFFFFF1A,         // 10% white
	bottom_shade         = 0x00000059,         // 35% black
	bottom_shade_soft    = 0x00000040,         // 25% black
	recessed_top_shade   = 0x00000066,
	recessed_bottom_hl   = 0xFFFFFF1A,

	shadow_xs            = {offset = {0, 1}, blur = 4, color = 0x00000080},
	shadow_sm            = {offset = {0, 2}, blur = 8, color = 0x00000066},
	shadow_md            = {offset = {0, 4}, blur = 14, color = 0x00000066},
	shadow_toast         = {offset = {0, 6}, blur = 18, color = 0x00000073},
	shadow_card          = {offset = {0, 6}, blur = 18, color = 0x00000073},
	shadow_card_selected = {offset = {0, 10}, blur = 28, color = 0x0000008C},
	shadow_menu          = {offset = {0, 14}, blur = 36, color = 0x00000099},
	shadow_modal         = {offset = {0, 20}, blur = 56, color = 0x00000099},
	shadow_drag          = {offset = {0, 10}, blur = 24, color = 0x00000099},
	badge_hover_halo     = {offset = {0, 0}, blur = 0, spread = 2, color = 0x34333199},

	text                 = 0xCECDC3FF,         // base-200
	text_soft            = 0xB7B5ACFF,         // base-300
	text_muted           = 0x878580FF,         // base-500 (4.67:1 on surface)
	text_faint           = 0x6F6E69FF,         // base-600 (Flexoki's tx-3, base-700, is below 3:1)
	text_on_accent       = 0x100F0FFF,         // black
	keycap_on_accent_bg  = 0x100F0F2E,         // black, 18%
	highlight_text       = 0xEC8B49FF,         // orange-300

	accent               = 0xDA702CFF,         // orange-400 (5.19:1 on surface)
	accent_hover         = 0xEC8B49FF,         // orange-300
	accent_soft          = 0xDA702C24,         // orange-400, 14%
	accent_selection     = 0xDA702C59,         // orange-400, 35%
	running              = 0x3AA99FFF,         // cyan-400 (6.02:1 on surface)
	running_rim          = 0x3AA99F38,         // cyan-400, 22%
	success              = 0x879A39FF,         // green-400 (5.50:1 on surface)
	warning              = 0xD0A215FF,         // yellow-400 (7.26:1 on surface)
	warning_rim          = 0xD0A21538,         // yellow-400, 22%
	danger               = 0xE8705FFF,         // red-300 (5.66:1 on surface)
	danger_hover         = 0xF89A8AFF,         // red-200
	danger_soft          = 0xE8705F38,         // red-300, 22%
	danger_rim           = 0xE8705F42,         // red-300, 26%
	controlled           = 0x8B7EC8FF,         // purple-400 (4.85:1 on surface)

	selection_bg          = {0x40 / 255.0, 0x3E / 255.0, 0x3C / 255.0, 1.0}, // base-800
	selection_fg          = {0xCE / 255.0, 0xCD / 255.0, 0xC3 / 255.0, 1.0}, // base-200
	search_match_bg       = {0xD0 / 255.0, 0xA2 / 255.0, 0x15 / 255.0, 1.0}, // yellow-400
	search_match_fg       = {0x10 / 255.0, 0x0F / 255.0, 0x0F / 255.0, 1.0}, // black
	hyperlink_openable_bg = COLOR_HYPERLINK_OPENABLE_BG,
	hyperlink_blocked_bg  = COLOR_HYPERLINK_BLOCKED_BG,

	group_accents        = {
		{0x43, 0x85, 0xBE}, // blue-400
		{0xCE, 0x5D, 0x97}, // magenta-400
		{0x3A, 0xA9, 0x9F}, // cyan-400
		{0x87, 0x9A, 0x39}, // green-400
		{0xD0, 0xA2, 0x15}, // yellow-400
		{0xE8, 0x70, 0x5F}, // red-300
	},
	popup_avatars        = {
		0x879A39FF, // green-400
		0xDA702CFF, // orange-400
		0x3AA99FFF, // cyan-400
		0x8B7EC8FF, // purple-400
		0xCE5D97FF, // magenta-400
		0xD0A215FF, // yellow-400
	},
}

// CHROME_PALETTE_LIGHT: Flexoki Light. Accents are the 600 steps; green, yellow
// and cyan are 700, because their 600 steps are below 4.5:1 on paper.
CHROME_PALETTE_LIGHT :: Chrome_Palette {
	scheme               = .Light,

	window_bg_rgb        = {0xF2, 0xF0, 0xE5}, // base-50
	scrim                = 0x100F0F40,         // black, 25%
	scrim_strong         = 0x100F0F4D,         // black, 30%

	canvas_bg            = 0xFFFCF0FF,         // paper
	mantle_bg            = 0xF2F0E5FF,         // base-50
	panel_bg             = 0xFFFCF0FF,         // paper
	surface              = 0xFFFCF0FF,         // paper
	surface_pill         = 0xFFFCF0F2,         // paper, 95%
	surface_toast        = 0xFFFCF0F5,         // paper, 96%
	surface_raised       = 0xE6E4D9FF,         // base-100
	surface_hover        = 0xDAD8CEFF,         // base-150
	surface_selected     = 0xE6E4D9FF,         // base-100
	row_hover            = 0x100F0F0D,         // black, 5%
	row_selected         = 0xBC52151A,         // orange-600, 10%
	pill_hover           = 0xDAD8CE99,         // base-150, 60%
	toast_btn_bg         = 0x100F0F0D,         // black, 5%
	toast_btn_hover      = 0x100F0F1A,         // black, 10%
	disabled_btn_bg      = 0xF2F0E5FF,         // base-50
	disabled_icon        = 0xB7B5ACFF,         // base-300

	border               = 0x100F0F1A,         // black, 10%
	border_strong        = 0x100F0F24,         // black, 14%
	border_recessed      = 0x100F0F17,         // black, 9%
	outline              = 0x100F0F14,         // black, 8%
	divider              = 0x100F0F17,         // black, 9%
	top_highlight        = 0xFFFFFFCC,         // 80% white specular edge
	top_highlight_soft   = 0xFFFFFF99,         // 60% white specular edge
	top_highlight_strong = 0xFFFFFFE6,         // 90% white specular edge
	bottom_shade         = 0x100F0F17,         // black, 9%
	bottom_shade_soft    = 0x100F0F0F,         // black, 6%
	recessed_top_shade   = 0x100F0F14,
	recessed_bottom_hl   = 0xFFFFFFB3,

	shadow_xs            = {offset = {0, 1}, blur = 4, color = 0x100F0F1A},
	shadow_sm            = {offset = {0, 2}, blur = 8, color = 0x100F0F1C},
	shadow_md            = {offset = {0, 4}, blur = 14, color = 0x100F0F21},
	shadow_toast         = {offset = {0, 6}, blur = 18, color = 0x100F0F26},
	shadow_card          = {offset = {0, 6}, blur = 18, color = 0x100F0F1F},
	shadow_card_selected = {offset = {0, 10}, blur = 28, color = 0x100F0F29},
	shadow_menu          = {offset = {0, 12}, blur = 32, color = 0x100F0F2E},
	shadow_modal         = {offset = {0, 18}, blur = 48, color = 0x100F0F33},
	shadow_drag          = {offset = {0, 10}, blur = 24, color = 0x100F0F33},
	badge_hover_halo     = {offset = {0, 0}, blur = 0, spread = 2, color = 0x100F0F26},

	text                 = 0x100F0FFF,         // black
	text_soft            = 0x575653FF,         // base-700
	text_muted           = 0x6F6E69FF,         // base-600 (4.97:1 on paper)
	text_faint           = 0x878580FF,         // base-500 (Flexoki's tx-3, base-300, is below 3:1)
	text_on_accent       = 0xFFFCF0FF,         // paper
	keycap_on_accent_bg  = 0xFFFCF033,         // paper, 20%
	highlight_text       = 0x5E409DFF,         // purple-600

	accent               = 0xBC5215FF,         // orange-600 (4.69:1 on paper)
	accent_hover         = 0x9D4310FF,         // orange-700
	accent_soft          = 0xBC52151F,         // orange-600, 12%
	accent_selection     = 0xBC521540,         // orange-600, 25%
	running              = 0x1C6C66FF,         // cyan-700 (6.03:1 on paper)
	running_rim          = 0x1C6C6652,         // cyan-700, 32%
	success              = 0x536907FF,         // green-700 (6.03:1 on paper)
	warning              = 0x8E6B01FF,         // yellow-700 (4.80:1 on paper)
	warning_rim          = 0x8E6B014D,         // yellow-700, 30%
	danger               = 0xAF3029FF,         // red-600 (6.23:1 on paper)
	danger_hover         = 0x942822FF,         // red-700
	danger_soft          = 0xAF302926,         // red-600, 15%
	danger_rim           = 0xAF302959,         // red-600, 35%
	controlled           = 0x5E409DFF,         // purple-600 (7.58:1 on paper)

	selection_bg          = {0xCE / 255.0, 0xCD / 255.0, 0xC3 / 255.0, 1.0}, // base-200
	selection_fg          = {0x10 / 255.0, 0x0F / 255.0, 0x0F / 255.0, 1.0}, // black
	search_match_bg       = {0xDF / 255.0, 0xB4 / 255.0, 0x31 / 255.0, 1.0}, // yellow-300
	search_match_fg       = {0x10 / 255.0, 0x0F / 255.0, 0x0F / 255.0, 1.0}, // black
	hyperlink_openable_bg = {0xDD / 255.0, 0xE2 / 255.0, 0xB2 / 255.0, 1.0}, // green-100
	hyperlink_blocked_bg  = {0xFF / 255.0, 0xCA / 255.0, 0xBB / 255.0, 1.0}, // red-100

	group_accents        = {
		{0x20, 0x5E, 0xA6}, // blue-600
		{0xA0, 0x2F, 0x6F}, // magenta-600
		{0x1C, 0x6C, 0x66}, // cyan-700
		{0x53, 0x69, 0x07}, // green-700
		{0x8E, 0x6B, 0x01}, // yellow-700
		{0xAF, 0x30, 0x29}, // red-600
	},
	popup_avatars        = {
		0x536907FF, // green-700
		0xBC5215FF, // orange-600
		0x1C6C66FF, // cyan-700
		0x5E409DFF, // purple-600
		0xA02F6FFF, // magenta-600
		0x8E6B01FF, // yellow-700
	},
}

// Terminal Hyperlink Tokens
COLOR_HYPERLINK_OPENABLE_BG :: [4]f32{0x25 / 255.0, 0x2D / 255.0, 0x09 / 255.0, 1.0} // green-900
COLOR_HYPERLINK_BLOCKED_BG  :: [4]f32{0x3E / 255.0, 0x17 / 255.0, 0x15 / 255.0, 1.0} // red-900

// Flexoki Dark 16-Color ANSI Palette: the 400 accents, which Flexoki's dark theme
// uses; neutrals as in its kitty/flexoki_dark.conf.
ANSI_PALETTE_RGB :: [16][3]u8{
	{0x10, 0x0F, 0x0F}, // 0: black
	{0xD1, 0x4D, 0x41}, // 1: red-400
	{0x87, 0x9A, 0x39}, // 2: green-400
	{0xD0, 0xA2, 0x15}, // 3: yellow-400
	{0x43, 0x85, 0xBE}, // 4: blue-400
	{0xCE, 0x5D, 0x97}, // 5: magenta-400
	{0x3A, 0xA9, 0x9F}, // 6: cyan-400
	{0x87, 0x85, 0x80}, // 7: base-500
	{0x6F, 0x6E, 0x69}, // 8: base-600
	{0xD1, 0x4D, 0x41}, // 9: red-400
	{0x87, 0x9A, 0x39}, // 10: green-400
	{0xD0, 0xA2, 0x15}, // 11: yellow-400
	{0x43, 0x85, 0xBE}, // 12: blue-400
	{0xCE, 0x5D, 0x97}, // 13: magenta-400
	{0x3A, 0xA9, 0x9F}, // 14: cyan-400
	{0xCE, 0xCD, 0xC3}, // 15: base-200
}

// Flexoki Light 16-Color ANSI Palette: the 600 accents, which Flexoki's light theme
// uses. 7 and 15 are base-300 and base-200: kitty/flexoki_light.conf has paper
// and base-50 there, which cannot be seen on paper.
ANSI_PALETTE_LIGHT_RGB :: [16][3]u8{
	{0x10, 0x0F, 0x0F}, // 0: black
	{0xAF, 0x30, 0x29}, // 1: red-600
	{0x66, 0x80, 0x0B}, // 2: green-600
	{0xAD, 0x83, 0x01}, // 3: yellow-600
	{0x20, 0x5E, 0xA6}, // 4: blue-600
	{0xA0, 0x2F, 0x6F}, // 5: magenta-600
	{0x24, 0x83, 0x7B}, // 6: cyan-600
	{0xB7, 0xB5, 0xAC}, // 7: base-300
	{0x6F, 0x6E, 0x69}, // 8: base-600
	{0xAF, 0x30, 0x29}, // 9: red-600
	{0x66, 0x80, 0x0B}, // 10: green-600
	{0xAD, 0x83, 0x01}, // 11: yellow-600
	{0x20, 0x5E, 0xA6}, // 12: blue-600
	{0xA0, 0x2F, 0x6F}, // 13: magenta-600
	{0x24, 0x83, 0x7B}, // 14: cyan-600
	{0xCE, 0xCD, 0xC3}, // 15: base-200
}

// GROUP_ACCENT_ANSI lists the ANSI_PALETTE_RGB indices a tab group takes its color from:
// Blue, Magenta, Cyan, Green, Yellow, Red.
GROUP_ACCENT_ANSI :: [6]int{4, 5, 6, 2, 3, 1}

// Terminal_Theme: the colours the terminal viewport is drawn in where a
// program set none of its own: the default foreground (SGR 39), the default
// background (SGR 49), the text cursor, and the 16 ANSI colours (the 256-colour
// cube and grey ramp follow from xterm's formula, ansi_256_rgb).
//
// One source: the renderer draws terminal_theme, config.theme changes it, and
// the viewer tells the session core (docs/PROTOCOL.md `V_THEME`), which answers
// OSC 4/10/11/12 queries and mode 2031 with it.
Terminal_Theme :: struct {
	foreground: [3]u8,
	background: [3]u8,
	cursor:     [3]u8,
	palette:    [16][3]u8,
}

// TERMINAL_THEME_DARK: Flexoki Dark, as in its kitty/flexoki_dark.conf.
TERMINAL_THEME_DARK :: Terminal_Theme{
	foreground = {0xCE, 0xCD, 0xC3}, // base-200
	background = {0x10, 0x0F, 0x0F}, // black
	cursor     = {0xCE, 0xCD, 0xC3}, // base-200
	palette    = ANSI_PALETTE_RGB,
}

// TERMINAL_THEME_LIGHT: Flexoki Light, as in its kitty/flexoki_light.conf.
TERMINAL_THEME_LIGHT :: Terminal_Theme{
	foreground = {0x10, 0x0F, 0x0F}, // black
	background = {0xFF, 0xFC, 0xF0}, // paper
	cursor     = {0x10, 0x0F, 0x0F}, // black
	palette    = ANSI_PALETTE_LIGHT_RGB,
}

// TERMINAL_THEME_DEFAULT: Flexoki Dark (engine default when no viewer connected).
TERMINAL_THEME_DEFAULT :: TERMINAL_THEME_DARK

// terminal_theme: the live terminal colours (config.theme overrides them).
terminal_theme := TERMINAL_THEME_DEFAULT

// active_scheme: the currently active chrome color scheme (Dark or Light).
active_scheme: Color_Scheme = .Dark

// chrome_palette_for returns the immutable Chrome_Palette for scheme.
chrome_palette_for :: proc "contextless" (scheme: Color_Scheme) -> Chrome_Palette {
	return CHROME_PALETTE_LIGHT if scheme == .Light else CHROME_PALETTE_DARK
}

// chrome_palette returns the active Chrome_Palette.
chrome_palette :: proc "contextless" () -> Chrome_Palette {
	return chrome_palette_for(active_scheme)
}

// terminal_theme_for returns the built-in Terminal_Theme for scheme.
terminal_theme_for :: proc "contextless" (scheme: Color_Scheme) -> Terminal_Theme {
	return TERMINAL_THEME_LIGHT if scheme == .Light else TERMINAL_THEME_DARK
}

// theme_set_scheme switches active_scheme.
theme_set_scheme :: proc(scheme: Color_Scheme) {
	active_scheme = scheme
}

// rgb_f32: an 8-bit colour as RGBA.
rgb_f32 :: #force_inline proc "contextless" (c: [3]u8, alpha: f32 = 1) -> [4]f32 {
	return {f32(c[0]) / 255, f32(c[1]) / 255, f32(c[2]) / 255, alpha}
}

// ansi_256_rgb: entry idx of the 256-colour table built on `base` (xterm
// 256colres.h): 0-15 the base colours, 16-231 the 6x6x6 cube (levels 0, 95,
// 135, 175, 215, 255), 232-255 the grey ramp 8, 18, … 238.
ansi_256_rgb :: proc "contextless" (base: [16][3]u8, idx: u8) -> [3]u8 {
	level :: proc "contextless" (v: u8) -> u8 { return 0 if v == 0 else v * 40 + 55 }
	if idx < 16 do return base[idx]
	if idx < 232 {
		c := idx - 16
		return {level(c / 36), level((c / 6) % 6), level(c % 6)}
	}
	g := (idx - 232) * 10 + 8
	return {g, g, g}
}

// rgb_relative_luminance returns WCAG 2.x sRGB relative luminance Y in [0, 1].
rgb_relative_luminance :: proc(rgb: [3]u8) -> f32 {
	lin :: proc(v: u8) -> f32 {
		c := f32(v) / 255.0
		return c / 12.92 if c <= 0.04045 else math.pow((c + 0.055) / 1.055, 2.4)
	}
	return 0.2126 * lin(rgb[0]) + 0.7152 * lin(rgb[1]) + 0.0722 * lin(rgb[2])
}

// color_contrast_ratio returns WCAG 2.x contrast ratio between two opaque 0xRRGGBBAA colors.
color_contrast_ratio :: proc(a, b: u32) -> f32 {
	la := rgb_relative_luminance({u8((a >> 24) & 0xFF), u8((a >> 16) & 0xFF), u8((a >> 8) & 0xFF)})
	lb := rgb_relative_luminance({u8((b >> 24) & 0xFF), u8((b >> 16) & 0xFF), u8((b >> 8) & 0xFF)})
	hi := max(la, lb)
	lo := min(la, lb)
	return (hi + 0.05) / (lo + 0.05)
}

// rgb_is_dark reports whether rgb is darker than mid grey (CIE L* < 50, Y < 0.1842).
rgb_is_dark :: proc(rgb: [3]u8) -> bool {
	return rgb_relative_luminance(rgb) < 0.1842
}

// terminal_theme_is_dark: the theme's background is darker than mid grey,
// CIE L* below 50 (relative luminance Y below 0.1842, sRGB / WCAG 2.x).
terminal_theme_is_dark :: proc(theme: Terminal_Theme) -> bool {
	return rgb_is_dark(theme.background)
}

ansi_palette_default :: proc "contextless" () -> (out: [16][4]f32) {
	raw := ANSI_PALETTE_RGB
	for i in 0..<16 {
		c := raw[i]
		out[i] = {f32(c[0]) / 255.0, f32(c[1]) / 255.0, f32(c[2]) / 255.0, 1.0}
	}
	return out
}

Text_Measure_Proc :: #type proc(ctx: rawptr, text: string, height: f32) -> f32

color_with_alpha :: #force_inline proc "contextless" (c: [4]f32, a: f32) -> [4]f32 {
	return {c[0], c[1], c[2], c[3] * a}
}

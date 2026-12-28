package core_theme

// Catppuccin Mocha (Dark) & Catppuccin Latte (Light) design tokens and
// terminal color palette definitions.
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
	window_bg_rgb:        [3]u8, // Crust (window clear, top bar strip, overview backdrop)
	scrim:                u32,   // modal/popup backdrop scrim
	scrim_strong:         u32,   // settings modal scrim

	// Surfaces (from recessed to elevated)
	canvas_bg:            u32,   // Base (terminal pane, settings body, overview card preview, modal list)
	mantle_bg:            u32,   // Mantle (settings sidebar, peek header, palette panel dark)
	panel_bg:             u32,   // Command palette / menu panel surface
	surface:              u32,   // Surface0 (pills, dialogs, banners, search bar, zoom pill, dividers)
	surface_pill:         u32,   // Top-bar floating pill / popup chips (translucent ~94-96%)
	surface_toast:        u32,   // Top-bar attention toast (translucent ~96%)
	surface_raised:       u32,   // Surface1 (buttons, keycaps, toggle-off, segmented controls)
	surface_hover:        u32,   // Surface2 (hovered buttons, icon buttons)
	surface_selected:     u32,   // Selected palette row
	row_hover:            u32,   // Subtle row hover fill
	row_selected:         u32,   // Subtle dialog row selected fill
	pill_hover:           u32,   // Hover tint inside identity pill / toast button
	toast_btn_bg:         u32,   // Toast action button resting bg
	toast_btn_hover:      u32,   // Toast action button hover bg
	disabled_btn_bg:      u32,   // Pre-blended disabled round button bg (search bar)
	disabled_icon:        u32,   // Pre-blended disabled round button icon (search bar)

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
	accent:               u32,   // Blue (focus ring, running, unread, primary action)
	accent_hover:         u32,   // Hover state for primary button
	accent_soft:          u32,   // Translucent accent tint (drop target fill, 14%)
	accent_selection:     u32,   // Text field selection highlight (35%)
	accent_rim:           u32,   // Subtle blue rim (toast unread/running)
	success:              u32,   // Green (done, your turn)
	warning:              u32,   // Yellow/Amber (needs you, not sent)
	warning_rim:          u32,   // Subtle warning rim (toast needs you)
	danger:               u32,   // Red (failed, kill/danger button)
	danger_hover:         u32,   // Hover state for danger button
	danger_soft:          u32,   // Subtle red hover bg (close pane button, 22%)
	danger_rim:           u32,   // Subtle red rim (toast failed / zoom pill urgent)
	controlled:           u32,   // Mauve (controlled session banner dot)

	// Terminal Overlays (linear RGBA [4]f32)
	selection_bg:          [4]f32,
	selection_fg:          [4]f32,
	search_match_bg:       [4]f32,
	search_match_fg:       [4]f32,
	hyperlink_openable_bg: [4]f32,
	hyperlink_blocked_bg:  [4]f32,

	// Group & Popup Accents
	group_accents:        [6][3]u8, // Blue, Mauve, Teal, Green, Yellow/Amber, Red
	popup_avatars:        [6]u32,   // 6 distinct avatar badge colors
}

// CHROME_PALETTE_DARK: Catppuccin Mocha (exact original dark tokens preserved).
CHROME_PALETTE_DARK :: Chrome_Palette {
	scheme               = .Dark,

	window_bg_rgb        = {0x11, 0x11, 0x1B}, // Crust (#11111b)
	scrim                = 0x11111B99,         // Crust, 60%
	scrim_strong         = 0x11111BA6,         // Crust, 65%

	canvas_bg            = 0x1E1E2EFF,         // Base (#1e1e2e)
	mantle_bg            = 0x181825FF,         // Mantle (#181825)
	panel_bg             = 0x24253AFF,         // Elevated Mantle/Surface0
	surface              = 0x313244FF,         // Surface0 (#313244)
	surface_pill         = 0x313244F0,         // Surface0, 94%
	surface_toast        = 0x313244F5,         // Surface0, 96%
	surface_raised       = 0x45475AFF,         // Surface1 (#45475a)
	surface_hover        = 0x585B70FF,         // Surface2 (#585b70)
	surface_selected     = 0x3B3D55FF,         // Palette selected row
	row_hover            = 0xFFFFFF0A,
	row_selected         = 0xFFFFFF12,
	pill_hover           = 0x45475A80,         // Surface1, 50%
	toast_btn_bg         = 0xFFFFFF14,         // 8% white
	toast_btn_hover      = 0xFFFFFF29,         // 16% white
	disabled_btn_bg      = 0x393A4DFF,         // 40% Surface1 over Surface0
	disabled_icon        = 0x6F748AFF,         // 40% Text over Surface0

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
	badge_hover_halo     = {offset = {0, 0}, blur = 0, spread = 2, color = 0x45475A99},

	text                 = 0xCDD6F4FF,         // Text (#cdd6f4)
	text_soft            = 0xBAC2DEFF,         // Subtext1 (#bac2de)
	text_muted           = 0xA6ADC8FF,         // Subtext0 (#a6adc8)
	text_faint           = 0x6C7086FF,         // Overlay0 (#6c7086)
	text_on_accent       = 0x11111BFF,         // Crust (#11111b)
	keycap_on_accent_bg  = 0x11111B2E,         // Crust, 18%
	highlight_text       = 0xF5E0DCFF,         // Rosewater

	accent               = 0x89B4FAFF,         // Blue (#89b4fa)
	accent_hover         = 0xB4BEFEFF,         // Lavender (#b4befe)
	accent_soft          = 0x89B4FA24,         // Blue, 14%
	accent_selection     = 0x89B4FA59,         // Blue, 35%
	accent_rim           = 0x89B4FA38,         // Blue, 22%
	success              = 0xA6E3A1FF,         // Green (#a6e3a1)
	warning              = 0xF9E2AFFF,         // Yellow (#f9e2af)
	warning_rim          = 0xF9E2AF38,         // Yellow, 22%
	danger               = 0xF38BA8FF,         // Red (#f38ba8)
	danger_hover         = 0xEBA0ACFF,         // Maroon (#eba0ac)
	danger_soft          = 0xF38BA838,         // Red, 22%
	danger_rim           = 0xF38BA842,         // Red, 26%
	controlled           = 0xCBA6F7FF,         // Mauve (#cba6f7)

	selection_bg          = {0.23, 0.39, 0.70, 0.60},
	selection_fg          = {1.0, 1.0, 1.0, 1.0},
	search_match_bg       = {0.976, 0.886, 0.686, 1.0}, // Yellow (#f9e2af)
	search_match_fg       = {0.067, 0.067, 0.106, 1.0}, // Crust (#11111b)
	hyperlink_openable_bg = {0.141, 0.322, 0.220, 1.0},
	hyperlink_blocked_bg  = {0.380, 0.161, 0.149, 1.0},

	group_accents        = {
		{137, 180, 250}, // Blue (#89b4fa)
		{203, 166, 247}, // Mauve (#cba6f7)
		{148, 226, 213}, // Teal (#94e2d5)
		{166, 227, 161}, // Green (#a6e3a1)
		{249, 226, 175}, // Yellow (#f9e2af)
		{243, 139, 168}, // Red (#f38ba8)
	},
	popup_avatars        = {
		0xA6E3A1FF, // green
		0xFAB387FF, // peach
		0x89DCEBFF, // sky
		0xCBA6F7FF, // mauve
		0xF5C2E7FF, // pink
		0xF9E2AFFF, // yellow
	},
}

// CHROME_PALETTE_LIGHT: Catppuccin Latte with elevated white floating chrome,
// soft cool-slate shadows, and WCAG AA verified contrast ratios.
CHROME_PALETTE_LIGHT :: Chrome_Palette {
	scheme               = .Light,

	window_bg_rgb        = {0xDC, 0xE0, 0xE8}, // Crust (#dce0e8)
	scrim                = 0x4C4F694D,         // Latte Text, 30%
	scrim_strong         = 0x4C4F6959,         // Latte Text, 35%

	canvas_bg            = 0xEFF1F5FF,         // Base (#eff1f5)
	mantle_bg            = 0xE6E9EFFF,         // Mantle (#e6e9ef)
	panel_bg             = 0xF8F9FCFF,         // Elevated light panel
	surface              = 0xFFFFFFFF,         // Pure elevated white for floating pills/dialogs
	surface_pill         = 0xFFFFFFF2,         // White, 95%
	surface_toast        = 0xFFFFFFF5,         // White, 96%
	surface_raised       = 0xE6E9EFFF,         // Mantle (#e6e9ef) for buttons/keycaps on white
	surface_hover        = 0xCCD0DAFF,         // Surface0 (#ccd0da)
	surface_selected     = 0xDCE0E8FF,         // Crust (#dce0e8) selected palette row
	row_hover            = 0x4C4F6912,         // Slate, 7%
	row_selected         = 0x1E66F51A,         // Latte Blue, 10%
	pill_hover           = 0xCCD0DA99,         // Surface0, 60%
	toast_btn_bg         = 0x4C4F6912,         // Slate, 7%
	toast_btn_hover      = 0x4C4F6924,         // Slate, 14%
	disabled_btn_bg      = 0xEFF1F5FF,         // Base over white
	disabled_icon        = 0x9CA0B0FF,         // Overlay0 (#9ca0b0)

	border               = 0x4C4F6924,         // Slate, 14%
	border_strong        = 0x4C4F6930,         // Slate, 19%
	border_recessed      = 0x4C4F691F,         // Slate, 12%
	outline              = 0x4C4F691A,         // Slate, 10%
	divider              = 0x4C4F691F,         // Slate, 12%
	top_highlight        = 0xFFFFFFCC,         // 80% white specular edge
	top_highlight_soft   = 0xFFFFFF99,         // 60% white specular edge
	top_highlight_strong = 0xFFFFFFE6,         // 90% white specular edge
	bottom_shade         = 0x4C4F691F,         // Slate, 12%
	bottom_shade_soft    = 0x4C4F6914,         // Slate, 8%
	recessed_top_shade   = 0x4C4F691A,
	recessed_bottom_hl   = 0xFFFFFFB3,

	shadow_xs            = {offset = {0, 1}, blur = 4, color = 0x4C4F6924},
	shadow_sm            = {offset = {0, 2}, blur = 8, color = 0x4C4F6926},
	shadow_md            = {offset = {0, 4}, blur = 14, color = 0x4C4F692E},
	shadow_toast         = {offset = {0, 6}, blur = 18, color = 0x4C4F6933},
	shadow_card          = {offset = {0, 6}, blur = 18, color = 0x4C4F6929},
	shadow_card_selected = {offset = {0, 10}, blur = 28, color = 0x4C4F6938},
	shadow_menu          = {offset = {0, 12}, blur = 32, color = 0x4C4F693D},
	shadow_modal         = {offset = {0, 18}, blur = 48, color = 0x4C4F6945},
	shadow_drag          = {offset = {0, 10}, blur = 24, color = 0x4C4F6945},
	badge_hover_halo     = {offset = {0, 0}, blur = 0, spread = 2, color = 0x4C4F6933},

	text                 = 0x4C4F69FF,         // Latte Text (#4c4f69, 8.2:1 on white, 7.25:1 on Base)
	text_soft            = 0x5C5F77FF,         // Latte Subtext1 (#5c5f77, 6.4:1 on white, 5.6:1 on Base)
	text_muted           = 0x62657CFF,         // Deepened Subtext0 (5.8:1 on white, 5.1:1 on Base)
	text_faint           = 0x7C7F93FF,         // Latte Overlay2 (#7c7f93, 4.0:1 on white, 3.5:1 on Base)
	text_on_accent       = 0xFFFFFFFF,         // White on saturated Latte badges/buttons
	keycap_on_accent_bg  = 0xFFFFFF33,         // White, 20%
	highlight_text       = 0x8839EFFF,         // Latte Mauve (#8839ef, 5.46:1 on white)

	accent               = 0x1E66F5FF,         // Latte Blue (#1e66f5, 4.76:1 on white)
	accent_hover         = 0x1755D4FF,         // Deepened Blue (6.1:1 on white)
	accent_soft          = 0x1E66F51F,         // Blue, 12%
	accent_selection     = 0x1E66F540,         // Blue, 25%
	accent_rim           = 0x1E66F552,         // Blue, 32%
	success              = 0x2C7A22FF,         // Deepened Latte Green (5.36:1 on white, 4.73:1 on Base)
	warning              = 0x9E5D00FF,         // Deepened Latte Amber (5.29:1 on white, 4.67:1 on Base)
	warning_rim          = 0x9E5D004D,         // Amber, 30%
	danger               = 0xD20F39FF,         // Latte Red (#d20f39, 5.47:1 on white, 4.83:1 on Base)
	danger_hover         = 0xB30C30FF,         // Deepened Red (7.1:1 on white)
	danger_soft          = 0xD20F3926,         // Red, 15%
	danger_rim           = 0xD20F3959,         // Red, 35%
	controlled           = 0x8839EFFF,         // Latte Mauve (#8839ef)

	selection_bg          = {0.118, 0.400, 0.961, 0.28}, // Latte Blue, 28%
	selection_fg          = {0.16, 0.18, 0.26, 1.0},     // High-contrast dark ink on soft blue
	search_match_bg       = {0.980, 0.800, 0.280, 1.0},  // Vivid amber-yellow (#facc47)
	search_match_fg       = {0.120, 0.130, 0.200, 1.0},  // Deep dark ink (> 11:1)
	hyperlink_openable_bg = {0.760, 0.920, 0.780, 1.0},  // Soft mint
	hyperlink_blocked_bg  = {0.960, 0.780, 0.810, 1.0},  // Soft rose

	group_accents        = {
		{0x1E, 0x66, 0xF5}, // Blue (#1e66f5, 4.76:1 with white)
		{0x88, 0x39, 0xEF}, // Mauve (#8839ef, 5.46:1 with white)
		{0x14, 0x7E, 0x85}, // Deep Teal (4.85:1 with white)
		{0x2C, 0x7A, 0x22}, // Deep Green (5.36:1 with white)
		{0x9E, 0x5D, 0x00}, // Deep Amber (5.29:1 with white)
		{0xD2, 0x0F, 0x39}, // Red (#d20f39, 5.47:1 with white)
	},
	popup_avatars        = {
		0x2C7A22FF, // green
		0xC84B00FF, // peach
		0x147E85FF, // teal
		0x8839EFFF, // mauve
		0xB82E8AFF, // pink
		0x9E5D00FF, // amber
	},
}

// Legacy mutable globals kept synchronized with active_scheme via theme_set_scheme
// for existing callers reading core_theme.COLOR_*.
COLOR_WINDOW_BG   := [4]f32{0.067, 0.067, 0.106, 1.0} // Crust (#11111b)
COLOR_PANE_BORDER := [4]f32{0.000, 0.000, 0.000, 0.0} // Borderless
COLOR_PANE_FOCUS  := [4]f32{0.537, 0.706, 0.980, 0.0} // Borderless

// Chrome surface tokens (modals, palettes, pills).
COLOR_CHROME_BACKDROP      := [4]f32{0.000, 0.000, 0.000, 0.35}
COLOR_CHROME_SURFACE       := [4]f32{0.094, 0.094, 0.145, 0.96} // Mantle (#181825)
COLOR_CHROME_RAISED        := [4]f32{0.192, 0.196, 0.267, 1.00} // Surface0 (#313244)
COLOR_CHROME_HOVER         := [4]f32{0.271, 0.278, 0.353, 0.50} // Surface1 (#45475a)
COLOR_CHROME_BORDER        := [4]f32{0.000, 0.000, 0.000, 0.00}
COLOR_CHROME_SHADOW        := [4]f32{0.000, 0.000, 0.000, 0.35}
COLOR_CHROME_TEXT          := [4]f32{0.804, 0.839, 0.957, 1.00} // Text (#cdd6f4)
COLOR_CHROME_TEXT_MUTED    := [4]f32{0.651, 0.678, 0.784, 1.00} // Subtext0 (#a6adc8)
COLOR_CHROME_TEXT_FAINT    := [4]f32{0.424, 0.439, 0.525, 1.00} // Overlay0 (#6c7086)
COLOR_CHROME_ACCENT        := [4]f32{0.537, 0.706, 0.980, 1.00} // Blue (#89b4fa)
COLOR_CHROME_ACCENT_SOFT   := [4]f32{0.537, 0.706, 0.980, 0.16}
COLOR_CHROME_SUCCESS       := [4]f32{0.651, 0.890, 0.631, 1.00} // Green (#a6e3a1)
COLOR_CHROME_WARNING       := [4]f32{0.976, 0.886, 0.686, 1.00} // Yellow (#f9e2af)
COLOR_CHROME_DANGER        := [4]f32{0.953, 0.545, 0.659, 1.00} // Red (#f38ba8)
COLOR_CHROME_KEYCAP_BG     := [4]f32{0.192, 0.196, 0.267, 0.80} // Surface0
COLOR_CHROME_KEYCAP_BORDER := [4]f32{0.000, 0.000, 0.000, 0.00}

// Terminal Cursor, Selection & Hyperlink Tokens (the cursor's colour is terminal_theme.cursor)
CURSOR_BLOCK_ALPHA: f32 : 0.85
COLOR_SELECTION_BG          := [4]f32{0.345, 0.357, 0.439, 0.45} // Surface2
COLOR_HYPERLINK_OPENABLE_BG :: [4]f32{0.141, 0.322, 0.220, 1.0}
COLOR_HYPERLINK_BLOCKED_BG  :: [4]f32{0.380, 0.161, 0.149, 1.0}

// Catppuccin Mocha 16-Color ANSI Palette (single source of truth; index 0 = Base #1e1e2e)
ANSI_PALETTE_RGB :: [16][3]u8{
	{30, 30, 46},    // 0: Base (#1e1e2e)
	{243, 139, 168}, // 1: Red (#f38ba8)
	{166, 227, 161}, // 2: Green (#a6e3a1)
	{249, 226, 175}, // 3: Yellow (#f9e2af)
	{137, 180, 250}, // 4: Blue (#89b4fa)
	{203, 166, 247}, // 5: Magenta / Mauve (#cba6f7)
	{148, 226, 213}, // 6: Cyan / Teal (#94e2d5)
	{186, 194, 222}, // 7: Light Gray / Subtext1 (#bac2de)
	{88, 91, 112},   // 8: Dark Gray / Surface2 (#585b70)
	{243, 139, 168}, // 9: Bright Red (#f38ba8)
	{166, 227, 161}, // 10: Bright Green (#a6e3a1)
	{249, 226, 175}, // 11: Bright Yellow (#f9e2af)
	{137, 180, 250}, // 12: Bright Blue (#89b4fa)
	{203, 166, 247}, // 13: Bright Magenta (#cba6f7)
	{148, 226, 213}, // 14: Bright Cyan (#94e2d5)
	{205, 214, 244}, // 15: Bright White / Text (#cdd6f4)
}

// Catppuccin Latte 16-Color ANSI Palette (official Latte terminal palette, Mauve on 5/13).
ANSI_PALETTE_LIGHT_RGB :: [16][3]u8{
	{92, 95, 119},   // 0: Black / Subtext1 (#5c5f77)
	{210, 15, 57},   // 1: Red (#d20f39)
	{64, 160, 43},   // 2: Green (#40a02b)
	{223, 142, 29},  // 3: Yellow (#df8e1d)
	{30, 102, 245},  // 4: Blue (#1e66f5)
	{136, 57, 239},  // 5: Magenta / Mauve (#8839ef)
	{23, 146, 153},  // 6: Cyan / Teal (#179299)
	{172, 176, 190}, // 7: White / Surface2 (#acb0be)
	{108, 111, 133}, // 8: Bright Black / Subtext0 (#6c6f85)
	{210, 15, 57},   // 9: Bright Red (#d20f39)
	{64, 160, 43},   // 10: Bright Green (#40a02b)
	{223, 142, 29},  // 11: Bright Yellow (#df8e1d)
	{30, 102, 245},  // 12: Bright Blue (#1e66f5)
	{136, 57, 239},  // 13: Bright Magenta / Mauve (#8839ef)
	{23, 146, 153},  // 14: Bright Cyan / Teal (#179299)
	{188, 192, 204}, // 15: Bright White / Surface1 (#bcc0cc)
}

// GROUP_ACCENT_ANSI lists the ANSI_PALETTE_RGB indices a tab group takes its color from:
// Blue, Mauve, Teal, Green, Yellow, Red.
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

// TERMINAL_THEME_DARK: Catppuccin Mocha.
TERMINAL_THEME_DARK :: Terminal_Theme{
	foreground = {205, 214, 244}, // Text (#cdd6f4)
	background = {30, 30, 46},    // Base (#1e1e2e)
	cursor     = {137, 180, 250}, // Blue (#89b4fa)
	palette    = ANSI_PALETTE_RGB,
}

// TERMINAL_THEME_LIGHT: Catppuccin Latte.
TERMINAL_THEME_LIGHT :: Terminal_Theme{
	foreground = {76, 79, 105},   // Text (#4c4f69)
	background = {239, 241, 245}, // Base (#eff1f5)
	cursor     = {30, 102, 245},  // Blue (#1e66f5)
	palette    = ANSI_PALETTE_LIGHT_RGB,
}

// TERMINAL_THEME_DEFAULT: Catppuccin Mocha (engine default when no viewer connected).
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

// u32_rgba_f32 converts a 0xRRGGBBAA color to linear [4]f32.
u32_rgba_f32 :: #force_inline proc "contextless" (c: u32) -> [4]f32 {
	return {
		f32((c >> 24) & 0xFF) / 255.0,
		f32((c >> 16) & 0xFF) / 255.0,
		f32((c >> 8) & 0xFF) / 255.0,
		f32(c & 0xFF) / 255.0,
	}
}

// theme_set_scheme switches active_scheme and syncs the legacy COLOR_* globals.
theme_set_scheme :: proc(scheme: Color_Scheme) {
	active_scheme = scheme
	p := chrome_palette_for(scheme)
	COLOR_WINDOW_BG = rgb_f32(p.window_bg_rgb)
	COLOR_CHROME_SURFACE = u32_rgba_f32(p.mantle_bg)
	COLOR_CHROME_RAISED = u32_rgba_f32(p.surface)
	COLOR_CHROME_HOVER = u32_rgba_f32(p.pill_hover)
	COLOR_CHROME_TEXT = u32_rgba_f32(p.text)
	COLOR_CHROME_TEXT_MUTED = u32_rgba_f32(p.text_muted)
	COLOR_CHROME_TEXT_FAINT = u32_rgba_f32(p.text_faint)
	COLOR_CHROME_ACCENT = u32_rgba_f32(p.accent)
	COLOR_CHROME_ACCENT_SOFT = u32_rgba_f32(p.accent_soft)
	COLOR_CHROME_SUCCESS = u32_rgba_f32(p.success)
	COLOR_CHROME_WARNING = u32_rgba_f32(p.warning)
	COLOR_CHROME_DANGER = u32_rgba_f32(p.danger)
	COLOR_CHROME_KEYCAP_BG = u32_rgba_f32(p.surface_raised)
	COLOR_SELECTION_BG = p.selection_bg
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

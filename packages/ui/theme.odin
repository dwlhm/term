package ui

// Catppuccin Mocha chrome/tab design tokens and text measurement callback.

RADIUS_SM: f32 : 4.0
RADIUS_MD: f32 : 6.0
RADIUS_LG: f32 : 8.0

// 3-Tier Chrome UI Typography Scale (logical line-box height before DPI scale)
FONT_CHROME_TITLE: f32 : 20.0
FONT_CHROME_BODY:  f32 : 17.0
FONT_CHROME_META:  f32 : 15.0

// Background & Card Colors (Catppuccin Mocha)
COLOR_WINDOW_BG   := [4]f32{0.067, 0.067, 0.106, 1.0} // Crust (#11111b)
COLOR_PANE_BG     := [4]f32{0.118, 0.118, 0.180, 1.0} // Base (#1e1e2e)
COLOR_PANE_BORDER := [4]f32{0.000, 0.000, 0.000, 0.0} // Borderless
COLOR_PANE_FOCUS  := [4]f32{0.537, 0.706, 0.980, 0.0} // Borderless

// Tab Colors (Catppuccin Mocha segmented tabs, zero borders)
COLOR_TAB_INACTIVE_BG     := [4]f32{0.000, 0.000, 0.000, 0.00}
COLOR_TAB_HOVER_BG        := [4]f32{0.271, 0.278, 0.353, 0.50} // Surface1 (#45475a) hover
COLOR_TAB_ACTIVE_BG       := [4]f32{0.192, 0.196, 0.267, 1.00} // Surface0 (#313244) solid capsule
COLOR_TAB_ACTIVE_LINE     := [4]f32{0.537, 0.706, 0.980, 0.95} // Blue (#89b4fa)
COLOR_TAB_ACTIVE_BORDER   := [4]f32{0.000, 0.000, 0.000, 0.00}
COLOR_TAB_INACTIVE_BORDER := [4]f32{0.000, 0.000, 0.000, 0.00}
COLOR_TAB_TEXT_ACTIVE     := [4]f32{0.920, 0.940, 0.990, 1.00} // Text (#cdd6f4)
COLOR_TAB_TEXT_HOVER      := [4]f32{0.804, 0.839, 0.957, 1.00}
COLOR_TAB_TEXT_INACT      := [4]f32{0.680, 0.710, 0.800, 0.88}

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

Text_Measure_Proc :: #type proc(ctx: rawptr, text: string, height: f32) -> f32

color_with_alpha :: #force_inline proc "contextless" (c: [4]f32, a: f32) -> [4]f32 {
	return {c[0], c[1], c[2], c[3] * a}
}

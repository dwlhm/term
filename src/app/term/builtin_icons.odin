package term

// Built-in program icons (chrome-on-demand 9r, tier 3).
// Each icon is an embedded 64x64 PNG with a transparent background, rendered by
// scripts/render_program_icons.swift from open-source brand outlines (see
// assets/icons/LICENSE.txt). Decoded once on first use via
// stb_image and cached in Program_Icon_Store as a premultiplied RGBA8 texture.
// Zero external runtime file dependencies; zero steady-state heap allocations.

import "core:c"
import "core:strings"
import stbi "vendor:stb/image"
import hl "../../../packages/headless"
import extension "../../../packages/vt/extension"

Builtin_Icon_Kind :: enum u8 {
	None = 0,
	Neovim,
	Vim,
	Git,
	Python,
	Node,
	Go,
	Rust,
	Make,
	Docker,
	SSH,
	Tmux,
	Claude,
	Shell, // matched by no name: only a tab without another program shows it
}

BUILTIN_ICON_COUNT :: len(Builtin_Icon_Kind)

@(private = "file")
BUILTIN_ICON_PNGS := [Builtin_Icon_Kind][]u8 {
	.None   = nil,
	.Neovim = #load("../../../assets/icons/nvim.png"),
	.Vim    = #load("../../../assets/icons/vim.png"),
	.Git    = #load("../../../assets/icons/git.png"),
	.Python = #load("../../../assets/icons/python.png"),
	.Node   = #load("../../../assets/icons/node.png"),
	.Go     = #load("../../../assets/icons/go.png"),
	.Rust   = #load("../../../assets/icons/rust.png"),
	.Make   = #load("../../../assets/icons/make.png"),
	.Docker = #load("../../../assets/icons/docker.png"),
	.SSH    = #load("../../../assets/icons/ssh.png"),
	.Tmux   = #load("../../../assets/icons/tmux.png"),
	.Claude = #load("../../../assets/icons/claude.png"),
	.Shell  = #load("../../../assets/icons/shell.png"),
}

// icon_lower_ascii copies src into buf lowercased (ASCII only) without allocating.
icon_lower_ascii :: proc(src: string, buf: []u8) -> string {
	n := min(len(src), len(buf))
	for i in 0 ..< n {
		c := src[i]
		if c >= 'A' && c <= 'Z' do c += 'a' - 'A'
		buf[i] = c
	}
	return string(buf[:n])
}

// builtin_icon_match_name returns the built-in icon kind for a single lowercase
// program or app identifier, or .None when unrecognized.
// Only matches the program/brand whose logo is embedded in assets/icons/ (and
// its direct binaries), never borrowing another brand's logo for unrelated tools.
builtin_icon_match_name :: proc(name: string) -> Builtin_Icon_Kind {
	if len(name) == 0 do return .None
	switch name {
	case "nvim", "neovim":
		return .Neovim
	case "vim", "vi", "view", "gvim", "vimdiff":
		return .Vim
	case "git":
		return .Git
	case "python", "python2", "python3", "ipython", "pytest", "pip", "pip3":
		return .Python
	case "node", "nodejs", "npm", "npx":
		return .Node
	case "go", "gofmt", "gopls":
		return .Go
	case "cargo", "rustc", "rust-analyzer", "cargo-clippy", "clippy-driver", "rustup":
		return .Rust
	case "make", "gmake", "cmake":
		return .Make
	case "docker", "docker-compose":
		return .Docker
	case "ssh", "scp", "sftp":
		return .SSH
	case "tmux":
		return .Tmux
	case "claude", "claude-code":
		return .Claude
	}
	if strings.has_prefix(name, "python3.") || strings.has_prefix(name, "python2.") {
		return .Python
	}
	// Everything else (including shells and other tools like agy/codex/helix)
	// stays tier 4 (no built-in icon) unless overridden in Settings or via OSC 8403.
	return .None
}

// builtin_icon_kind resolves the built-in icon kind from an app status id and a
// raw foreground process name. Prefers app_status when it matches. Zero alloc.
builtin_icon_kind :: proc(app_status, process_name: string) -> Builtin_Icon_Kind {
	buf: [128]u8
	if len(app_status) > 0 {
		low := icon_lower_ascii(app_status, buf[:])
		if k := builtin_icon_match_name(low); k != .None do return k
	}
	if len(process_name) > 0 {
		clean := hl.clean_process_name(process_name)
		low := icon_lower_ascii(clean, buf[:])
		if k := builtin_icon_match_name(low); k != .None do return k
	}
	return .None
}

// builtin_icon_rasterize decodes kind's embedded PNG into dst as ICON_SIZE x
// ICON_SIZE premultiplied RGBA8. Returns false for .None or a short buffer.
builtin_icon_rasterize :: proc(kind: Builtin_Icon_Kind, dst: []u8) -> bool {
	if kind == .None || len(dst) < ICON_BYTES do return false
	png_data := BUILTIN_ICON_PNGS[kind]
	if len(png_data) == 0 do return false

	w_c, h_c, comp_c: c.int
	px := stbi.load_from_memory(raw_data(png_data), c.int(len(png_data)), &w_c, &h_c, &comp_c, 4)
	if px == nil do return false
	defer stbi.image_free(px)
	w, h := int(w_c), int(h_c)
	if !extension.kitty_dims_valid(w, h) do return false
	total := u64(w) * u64(h) * 4
	return icon_copy_square_premul(([^]u8)(px)[:total], w, h, 4, dst)
}

package term

// Built-in program icons (chrome-on-demand 9r, tier 3).
// Each icon is an embedded 64x64 PNG rasterized from official open-source
// brand vectors (see assets/icons/LICENSE.txt). Decoded once on first use via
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
	Monitor,
	AI,
}

BUILTIN_ICON_COUNT :: len(Builtin_Icon_Kind)

@(private = "file")
BUILTIN_ICON_PNGS := [Builtin_Icon_Kind][]u8 {
	.None    = nil,
	.Neovim  = #load("../../../assets/icons/nvim.png"),
	.Vim     = #load("../../../assets/icons/vim.png"),
	.Git     = #load("../../../assets/icons/git.png"),
	.Python  = #load("../../../assets/icons/python.png"),
	.Node    = #load("../../../assets/icons/node.png"),
	.Go      = #load("../../../assets/icons/go.png"),
	.Rust    = #load("../../../assets/icons/rust.png"),
	.Make    = #load("../../../assets/icons/make.png"),
	.Docker  = #load("../../../assets/icons/docker.png"),
	.SSH     = #load("../../../assets/icons/ssh.png"),
	.Monitor = #load("../../../assets/icons/tmux.png"),
	.AI      = #load("../../../assets/icons/claude.png"),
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
builtin_icon_match_name :: proc(name: string) -> Builtin_Icon_Kind {
	if len(name) == 0 do return .None
	switch name {
	case "nvim", "neovim":
		return .Neovim
	case "vim", "vi", "view", "hx", "helix", "emacs", "nano", "kak":
		return .Vim
	case "git", "lazygit", "tig", "gh", "gitui":
		return .Git
	case "python", "python3", "ipython", "pytest", "uv", "pip", "pip3", "ruff":
		return .Python
	case "node", "npm", "pnpm", "yarn", "bun", "deno", "tsx", "vite":
		return .Node
	case "go", "dlv", "golangci-lint":
		return .Go
	case "cargo", "rustc", "rust-analyzer", "clippy", "rustup":
		return .Rust
	case "make", "cmake", "ninja", "just", "bazel", "gradle", "mvn":
		return .Make
	case "docker", "podman", "nerdctl", "kubectl", "k9s", "helm", "compose":
		return .Docker
	case "ssh", "mosh", "scp", "sftp", "rsync":
		return .SSH
	case "htop", "btop", "top", "nvtop", "tmux", "zellij", "screen", "bmon":
		return .Monitor
	case "claude", "claude-code", "antigravity", "agy", "codex", "opencode", "aider":
		return .AI
	}
	if strings.contains(name, "claude") || strings.contains(name, "antigravity") do return .AI
	if strings.contains(name, "python") do return .Python
	if strings.contains(name, "cargo") || strings.contains(name, "rust") do return .Rust
	if strings.contains(name, "nvim") || strings.contains(name, "neovim") do return .Neovim
	if strings.contains(name, "vim") do return .Vim
	// Shells stay tier 4 (no built-in icon) so popup chips keep their letter
	// avatars and same-tab notifications keep the bell glyph (9r).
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

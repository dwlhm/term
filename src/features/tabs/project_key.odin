package feature_tabs

import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sys/posix"
import ui "../../core/theme"

fnv1a_32 :: proc "contextless" (s: string) -> u32 {
	h: u32 = 2166136261
	for i in 0..<len(s) {
		h ~= u32(s[i])
		h *= 16777619
	}
	return h
}

GROUP_COLOR_COUNT :: len(ui.GROUP_ACCENT_ANSI)

// group_color_index_from_key picks a stable palette index in 0..<GROUP_COLOR_COUNT.
group_color_index_from_key :: proc "contextless" (key: string) -> int {
	return int(fnv1a_32(key) % GROUP_COLOR_COUNT)
}

// group_color_at is a colour of the active theme's group palette; index is below GROUP_COLOR_COUNT.
group_color_at :: proc "contextless" (index: int) -> [4]f32 {
	accents := ui.chrome_palette().group_accents
	rgb := accents[index]
	return {f32(rgb[0]) / 255.0, f32(rgb[1]) / 255.0, f32(rgb[2]) / 255.0, 1.0}
}

group_color_from_key :: proc "contextless" (key: string) -> [4]f32 {
	return group_color_at(group_color_index_from_key(key))
}

Path_Exists_Proc :: #type proc(path: string) -> bool
Path_Realpath_Proc :: #type proc(path: string, out: []u8) -> (string, bool)

os_exists_proc :: proc(path: string) -> bool {
	return os.exists(path)
}

os_realpath_proc :: proc(path: string, out: []u8) -> (string, bool) {
	if len(path) == 0 || len(out) < 2 do return "", false
	c_buf: [1024]u8
	c_len := copy(c_buf[:len(c_buf) - 1], path)
	c_buf[c_len] = 0
	rp := posix.realpath(cstring(raw_data(c_buf[:])), raw_data(out[:]))
	if rp == nil do return "", false
	real_len := 0
	for real_len < len(out) && out[real_len] != 0 do real_len += 1
	return string(out[:real_len]), true
}

resolve_project_key_custom :: proc(
	cwd: string,
	buf: []u8,
	exists_proc: Path_Exists_Proc,
	realpath_proc: Path_Realpath_Proc,
) -> (key: string, name: string, ok: bool) {
	if len(cwd) == 0 || len(buf) == 0 do return "", "", false
	real_buf: [1024]u8
	canonical, r_ok := realpath_proc(cwd, real_buf[:])
	if !r_ok || len(canonical) == 0 do return "", "", false

	curr := canonical
	git_root := ""
	for {
		git_path: string
		if curr == "/" {
			git_path = "/.git"
		} else {
			git_path = strings.concatenate({curr, "/.git"}, context.temp_allocator)
		}
		if exists_proc(git_path) {
			git_root = curr
			break
		}
		if curr == "/" || len(curr) <= 1 do break
		parent := filepath.dir(curr)
		if parent == curr || len(parent) >= len(curr) do break
		curr = parent
	}

	selected_key := git_root if len(git_root) > 0 else canonical
	if len(selected_key) > len(buf) do return "", "", false
	k_len := copy(buf, selected_key)
	key = string(buf[:k_len])
	name = filepath.base(key)
	if name == "/" || len(name) == 0 do name = "root"
	return key, name, true
}

resolve_project_key :: proc(cwd: string, buf: []u8) -> (key: string, name: string, ok: bool) {
	return resolve_project_key_custom(cwd, buf, os_exists_proc, os_realpath_proc)
}

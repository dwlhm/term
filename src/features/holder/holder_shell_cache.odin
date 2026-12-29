package feature_holder

// Embedded shell integration scripts and per-uid 0700 cache directory setup.

import "core:fmt"
import "core:os"
import "core:sys/posix"
import ipc "../../../packages/ipc"
import rt "../session_runtime"

@(private = "file")
SHELL_SCRIPT_ZSH :: #load("shell/zsh.zsh", string)
@(private = "file")
SHELL_SCRIPT_BASH :: #load("shell/bash.bash", string)
@(private = "file")
SHELL_SCRIPT_FISH :: #load("shell/fish.fish", string)

@(private = "file")
_Shell_Asset :: struct {
	rel_path: string,
	content:  string,
}

@(private = "file")
_SHELL_SUBDIRS := [?]string{
	"zsh",
	"bash",
	"fish",
	"fish/fish",
	"fish/fish/vendor_conf.d",
}

@(private = "file")
_SHELL_ASSETS := [?]_Shell_Asset{
	{"zsh/.zshenv", SHELL_SCRIPT_ZSH},
	{"bash/init.bash", SHELL_SCRIPT_BASH},
	{"fish/fish/vendor_conf.d/term-shell-integration.fish", SHELL_SCRIPT_FISH},
}

// shell_prepare_cache creates and validates "$TMPDIR/term-shell-<uid>" (0700)
// and writes the embedded shell integration scripts (0600, atomic rename).
shell_prepare_cache :: proc(dir_buf: []u8) -> (dir: string, ok: bool) {
	base, err := ipc.private_dir(dir_buf, "term-shell" + rt.BIN_SUFFIX)
	if err.kind != .None do return "", false
	for sub in _SHELL_SUBDIRS {
		p := fmt.tprintf("%s/%s", base, sub)
		if !_ensure_private_subdir(p) do return "", false
	}
	for asset in _SHELL_ASSETS {
		p := fmt.tprintf("%s/%s", base, asset.rel_path)
		if !_write_script_atomic(p, asset.content) do return "", false
	}
	return base, true
}

@(private = "file")
_ensure_private_subdir :: proc(path: string) -> bool {
	cbuf: [1024]u8
	cpath, ok := _cpath(cbuf[:], path)
	if !ok do return false
	if posix.mkdir(cpath, posix.S_IRWXU) != .OK && posix.errno() != .EEXIST do return false
	st: posix.stat_t
	if posix.lstat(cpath, &st) != .OK do return false
	if posix.S_ISLNK(st.st_mode) || !posix.S_ISDIR(st.st_mode) do return false
	if st.st_uid != posix.getuid() do return false
	if st.st_mode & (posix.S_IRWXG + posix.S_IRWXO) != {} do return false
	return true
}

@(private = "file")
_write_script_atomic :: proc(path, content: string) -> bool {
	cbuf, tbuf: [1024]u8
	cpath, ok1 := _cpath(cbuf[:], path)
	if !ok1 do return false
	if _script_matches(cpath, path, content) do return true

	tmp := fmt.tprintf("%s.tmp.%d", path, posix.getpid())
	ctmp, ok2 := _cpath(tbuf[:], tmp)
	if !ok2 do return false
	posix.unlink(ctmp)
	fd := posix.open(ctmp, {.WRONLY, .CREAT, .EXCL} | ipc.open_nofollow(), {.IRUSR, .IWUSR})
	if fd < 0 do return false
	wrote := _write_all(fd, transmute([]u8)content)
	posix.close(fd)
	if !wrote || posix.rename(ctmp, cpath) != 0 {
		posix.unlink(ctmp)
		return false
	}
	return true
}

@(private = "file")
_script_matches :: proc(cpath: cstring, path, content: string) -> bool {
	st: posix.stat_t
	if posix.lstat(cpath, &st) != .OK do return false
	if posix.S_ISLNK(st.st_mode) || !posix.S_ISREG(st.st_mode) do return false
	if st.st_uid != posix.getuid() || int(st.st_size) != len(content) do return false
	if st.st_mode & (posix.S_IRWXG + posix.S_IRWXO) != {} do return false
	data, err := os.read_entire_file(path, context.temp_allocator)
	return err == nil && string(data) == content
}

@(private = "file")
_write_all :: proc(fd: posix.FD, data: []u8) -> bool {
	off := 0
	for off < len(data) {
		rem := len(data) - off
		n := posix.write(fd, &data[off], uint(rem))
		if n > 0 {
			off += int(n)
			continue
		}
		if n < 0 && posix.errno() == .EINTR do continue
		return false
	}
	return true
}

@(private = "file")
_cpath :: proc(buf: []u8, path: string) -> (cstring, bool) {
	if len(path) == 0 || len(path) + 1 > len(buf) do return nil, false
	copy(buf, path)
	buf[len(path)] = 0
	return cstring(raw_data(buf)), true
}

package cli

// `termd grant pair` stores the owner's local keypair and the pinned remote
// public key next to the named grant: <grants>/<nama>.pair, 0600 and atomic.

import base64 "core:encoding/base64"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"

PAIR_FILE_VERSION :: "v1"
PAIR_PUBLIC_FIELD :: "local_public_b64="
PAIR_PRIVATE_FIELD :: "local_private_b64="
PAIR_REMOTE_FIELD :: "remote_public_b64="

Pair_File :: struct {
	local_public:  [32]u8,
	local_private: [32]u8,
	remote_public: [32]u8,
}

pair_path :: proc(name: string, allocator := context.temp_allocator) -> (path: string, ok: bool) {
	if grant_name_problem(name) != "" do return "", false
	dir := grant_dir(allocator)
	if len(dir) == 0 do return "", false
	return filepath.join({dir, fmt.tprintf("%s.pair", name)}, allocator) or_else "", true
}

pair_exists :: proc(name: string) -> bool {
	path, ok := pair_path(name)
	return ok && os.exists(path)
}

pair_write :: proc(name: string, entry: Pair_File) -> bool {
	path, ok := pair_path(name)
	if !ok do return false
	src := fmt.tprintf(
		"%s\n%s%s\n%s%s\n%s%s\n",
		PAIR_FILE_VERSION,
		PAIR_PUBLIC_FIELD, pair_b64(entry.local_public),
		PAIR_PRIVATE_FIELD, pair_b64(entry.local_private),
		PAIR_REMOTE_FIELD, pair_b64(entry.remote_public),
	)
	return grant_write(path, src)
}

pair_read :: proc(name: string, allocator := context.temp_allocator) -> (entry: Pair_File, ok: bool) {
	path, have := pair_path(name, allocator)
	if !have do return
	data, err := os.read_entire_file(path, allocator)
	if err != nil do return
	found_public, found_private, found_remote := false, false, false
	for raw in strings.split(string(data), "\n", allocator) {
		line := strings.trim_space(raw)
		switch {
		case line == PAIR_FILE_VERSION: continue
		case strings.has_prefix(line, PAIR_PUBLIC_FIELD):
			ok = _pair_key(strings.trim_prefix(line, PAIR_PUBLIC_FIELD), &entry.local_public)
			found_public = ok
		case strings.has_prefix(line, PAIR_PRIVATE_FIELD):
			ok = _pair_key(strings.trim_prefix(line, PAIR_PRIVATE_FIELD), &entry.local_private)
			found_private = ok
		case strings.has_prefix(line, PAIR_REMOTE_FIELD):
			ok = _pair_key(strings.trim_prefix(line, PAIR_REMOTE_FIELD), &entry.remote_public)
			found_remote = ok
		case len(line) == 0: continue
		case: return {}, false
		}
		if !ok do return {}, false
	}
	return entry, found_public && found_private && found_remote
}

pair_remote_key_text :: proc(public: [32]u8, allocator := context.temp_allocator) -> string {
	return pair_b64(public, allocator)
}

pair_remote_key_changed :: proc(name: string, remote_public: [32]u8, allocator := context.temp_allocator) -> bool {
	old, ok := pair_read(name, allocator)
	return ok && old.remote_public != remote_public
}

pair_remove :: proc(name: string) -> int {
	path, ok := pair_path(name)
	if !ok {
		fmt.eprintfln("termd grant unpair: %s", grant_name_problem(name))
		return EXIT_USAGE
	}
	if !os.exists(path) {
		fmt.eprintfln("termd grant unpair: %s: not paired", name)
		return EXIT_ERROR
	}
	if os.remove(path) != nil {
		fmt.eprintfln("termd grant unpair: cannot remove %s", path)
		return EXIT_ERROR
	}
	return EXIT_OK
}

pair_b64 :: proc(public: [32]u8, allocator := context.temp_allocator) -> string {
	key := public
	buf, err := base64.encode(key[:], base64.ENC_TABLE, allocator)
	if err != nil do return ""
	return string(buf)
}

@(private = "file")
_pair_key :: proc(value: string, out: ^[32]u8) -> bool {
	if base64.decoded_len(value) != len(out) do return false
	_, err := base64.decode_into_buf(out[:], value, options = {.Strict})
	return err == nil
}

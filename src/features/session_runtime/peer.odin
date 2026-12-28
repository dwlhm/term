package feature_session_runtime

// A peer link: term-bridge shows the core of a linked machine as
// $TERM_SESSION_DIR/peers/<name>.sock (docs/internal/PEER_SPEC.md §2, §5). A process aimed at
// a peer (termctl --peer) opens its session links there and speaks the same
// session link; it never starts a core for one (docs/internal/TERMCTL_SPEC.md §2).

import "core:fmt"
import "core:strings"
import "core:sys/posix"
import ipc "../../../packages/ipc"

PEER_ENV           :: "TERM_PEER" // the peer termctl reaches when no --peer is given
PEERS_DIR          :: "peers"     // in the session dir
PEER_SOCKET_SUFFIX :: ".sock"

@(private = "file")
_peer_buf: [_SUN_PATH]u8

// _peer_sock: "<name>.sock" in _peer_buf; "" = this session dir's core.sock.
@(private = "file")
_peer_sock: string

// session_link_peer aims every session link this process opens at peer
// name's socket instead of core.sock; "" aims them back. .Unsafe_Path, and
// nothing changes, when name is not one plain path element.
session_link_peer :: proc(name: string) -> ipc.Error {
	if name == "" {
		_peer_sock = ""
		return {}
	}
	if problem := peer_name_problem(name); problem != "" do return {kind = .Unsafe_Path, reason = problem}
	_peer_sock = fmt.bprintf(_peer_buf[:], "%s%s", name, PEER_SOCKET_SUFFIX)
	return {}
}

// peer_name_problem: why name cannot be a peer's ("" = it can): it must be
// one plain path element short enough for its socket name.
peer_name_problem :: proc(name: string) -> string {
	if name == "" || name == "." || name == ".." || strings.index_any(name, "/\x00") >= 0 || len(name) + len(PEER_SOCKET_SUFFIX) >= len(_peer_buf) {
		return fmt.tprintf("%q is not a peer name", name)
	}
	return ""
}

// session_peer: the peer this process links to ("" = none).
session_peer :: proc() -> string {
	return strings.trim_suffix(_peer_sock, PEER_SOCKET_SUFFIX)
}

// _peer_endpoint: peers/<peer>.sock in dir, which is buf's head; the peers
// path and the socket name go after it. .No_Server when no link has made the
// peers dir.
@(private)
_peer_endpoint :: proc(buf: []u8, dir, peer: string) -> (ipc.Endpoint, ipc.Error) {
	peers, ok := session_path(buf[len(dir):], dir, PEERS_DIR)
	if !ok do return {}, _too_long(dir)
	name := fmt.bprintf(buf[len(dir) + len(peers):], "%s%s", peer, PEER_SOCKET_SUFFIX)
	if len(name) != len(peer) + len(PEER_SOCKET_SUFFIX) do return {}, _too_long(peers)
	cbuf: [_SUN_PATH]u8
	cpath, _ := _cstr(cbuf[:], peers)
	st: posix.stat_t
	if posix.lstat(cpath, &st) != .OK && posix.errno() == .ENOENT {
		return {}, {kind = .No_Server, reason = fmt.tprintf("%s does not exist", peers)}
	}
	return {peers, name}, {}
}

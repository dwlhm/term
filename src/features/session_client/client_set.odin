package feature_session_client

// A viewer's clients, one per origin: this machine's core and each linked
// peer's (term attach --peer). A session belongs to the client that attached
// it. A peer's client is opened by the first attach there (the viewer never
// looks for peers) and stays while its link does, so the peer's background
// sessions keep coming (a LIST on each link, then its rows). It can be lost
// (its bridge ended) while the local one keeps going: it tries to link again
// every CLIENT_PEER_RETRY_MS, and its sessions come back attached when it
// does (client_reconnect). A lost peer that shows no session is closed.
//
// Closing or quitting never ends a peer's program: the set's provider
// releases a peer's session without killing it, whatever the caller asks.
// The program runs on another machine, maybe started by someone else there.

import "core:sync"
import "core:time"
import session "../session"
import pal "../../../packages/vt/palette"

CLIENT_SET_PEERS_MAX :: 16
// CLIENT_PEER_RETRY_MS: how often a lost peer's client tries to link again.
CLIENT_PEER_RETRY_MS :: 2000

Peer_Client :: struct {
	c:        Client,
	lost:     bool, // its core went away and linking again failed so far
	retry_ns: i64,  // tick of the next try while lost
}

Client_Set :: struct {
	local:     Client,
	peers:     [CLIENT_SET_PEERS_MAX]^Peer_Client, // heap: each IO thread holds its Client
	wake:      Client_Wake,
	wake_data: rawptr,
}

// Set_Event: one client's event and the peer it came from ("" = this
// machine's core).
Set_Event :: struct {
	using ev: Client_Event,
	peer:     string,
}

client_set_connect :: proc(s: ^Client_Set, wake: Client_Wake, wake_data: rawptr) -> bool {
	s.wake, s.wake_data = wake, wake_data
	return client_connect(&s.local, wake, wake_data)
}

client_set_disconnect :: proc(s: ^Client_Set) {
	for &p in s.peers do if p != nil do _close_peer(&p)
	client_disconnect(&s.local)
}

// client_set_owner: the client that shows sess (nil = none).
client_set_owner :: proc(s: ^Client_Set, sess: ^session.Terminal_Session) -> ^Client {
	if sess == nil do return nil
	if client_link_of(&s.local, sess) != nil do return &s.local
	if p := client_set_peer_of(s, sess); p != nil do return &p.c
	return nil
}

// client_set_peer_of: the peer client that shows sess (nil = none, or local).
client_set_peer_of :: proc(s: ^Client_Set, sess: ^session.Terminal_Session) -> ^Peer_Client {
	if sess == nil do return nil
	for p in s.peers do if p != nil && client_link_of(&p.c, sess) != nil do return p
	return nil
}

// client_set_session: sess's core id and the peer it lives on ("" = this
// machine); id 0 = no client shows it.
client_set_session :: proc(s: ^Client_Set, sess: ^session.Terminal_Session) -> (id: u32, peer: string) {
	c := client_set_owner(s, sess)
	if c == nil do return 0, ""
	return client_session_id(c, sess), client_peer(c)
}

// client_set_peer: peer name's client (nil = none open).
client_set_peer :: proc(s: ^Client_Set, name: string) -> ^Peer_Client {
	for p in s.peers do if p != nil && client_peer(&p.c) == name do return p
	return nil
}

// client_set_open_peer: peer name's client, linking it first when none is
// open; it draws with the local client's theme. nil = a bad name, no link to
// that peer (also while its client is lost: an attach there could not reach
// it), or CLIENT_SET_PEERS_MAX peers open.
client_set_open_peer :: proc(s: ^Client_Set, name: string) -> ^Client {
	if name == "" do return nil
	if p := client_set_peer(s, name); p != nil do return nil if p.lost else &p.c
	slot := -1
	for p, i in s.peers do if p == nil { slot = i; break }
	if slot < 0 do return nil
	p := new(Peer_Client)
	sync.mutex_lock(&s.local.mutex)
	p.c.theme, p.c.has_theme = s.local.theme, s.local.has_theme
	sync.mutex_unlock(&s.local.mutex)
	if !client_connect(&p.c, s.wake, s.wake_data, name) {
		free(p)
		return nil
	}
	s.peers[slot] = p
	_ = client_list(&p.c) // its background sessions
	return &p.c
}

// client_set_poll takes the next event of any client, the local one first.
// A peer's Core_Lost is answered here: one try to link again (its sessions
// are listed again), and if that fails the peer is lost (client_set_retry
// tries again later). The event is still given: the caller drops what it
// knew of that peer's sessions and redraws.
client_set_poll :: proc(s: ^Client_Set, ev: ^Set_Event) -> bool {
	if client_poll(&s.local, &ev.ev) {
		ev.peer = ""
		return true
	}
	for p in s.peers {
		if p == nil || p.lost || !client_poll(&p.c, &ev.ev) do continue
		ev.peer = client_peer(&p.c)
		if ev.kind == .Core_Lost {
			if client_reconnect(&p.c) {
				_ = client_list(&p.c)
			} else {
				p.lost = true
				p.retry_ns = time.tick_now()._nsec + CLIENT_PEER_RETRY_MS * 1_000_000
			}
		}
		return true
	}
	return false
}

// client_set_retry tries to link each lost peer again once its time came;
// true when one came back (its sessions are attached and listed again). A
// lost peer that shows no session any more is closed instead.
client_set_retry :: proc(s: ^Client_Set) -> (back: bool) {
	now := time.tick_now()._nsec
	for &p in s.peers {
		if p == nil || !p.lost || now < p.retry_ns do continue
		if !_shows_any(&p.c) {
			_close_peer(&p)
			continue
		}
		if client_reconnect(&p.c) {
			_ = client_list(&p.c)
			p.lost = false
			back = true
		} else {
			p.retry_ns = now + CLIENT_PEER_RETRY_MS * 1_000_000
		}
	}
	return
}

// client_set_retry_wait_ms: how long until the next lost peer's try (-1 =
// none is lost), for the caller's event wait.
client_set_retry_wait_ms :: proc(s: ^Client_Set) -> i32 {
	now := time.tick_now()._nsec
	wait := i64(-1)
	for p in s.peers {
		if p == nil || !p.lost do continue
		ms := max(0, (p.retry_ns - now + 999_999) / 1_000_000)
		if wait < 0 || ms < wait do wait = ms
	}
	return i32(wait)
}

// client_set_lost: sess lives on a peer whose client is lost.
client_set_lost :: proc(s: ^Client_Set, sess: ^session.Terminal_Session) -> bool {
	p := client_set_peer_of(s, sess)
	return p != nil && p.lost
}

// client_set_theme_all tells every client the colours this viewer draws.
client_set_theme_all :: proc(s: ^Client_Set, theme: pal.Palette) {
	client_set_theme(&s.local, theme)
	for p in s.peers do if p != nil do client_set_theme(&p.c, theme)
}

// client_set_provider runs new panes' programs on this machine's core and
// releases each session through the client that shows it; a peer's session
// is released without killing its program.
client_set_provider :: proc(s: ^Client_Set) -> session.Session_Provider {
	return {
		spawn = proc(user: rawptr, config: session.Session_Config) -> ^session.Terminal_Session {
			return client_spawn(&(^Client_Set)(user).local, config)
		},
		release = proc(user: rawptr, sess: ^session.Terminal_Session, kill: bool) {
			s := (^Client_Set)(user)
			if c := client_set_owner(s, sess); c != nil do client_release(c, sess, kill && c == &s.local)
		},
		user = s,
	}
}

@(private = "file")
_shows_any :: proc(c: ^Client) -> bool {
	for &l in c.links do if l.state != .Free do return true
	return false
}

@(private = "file")
_close_peer :: proc(p: ^^Peer_Client) {
	client_disconnect(&p^.c)
	free(p^)
	p^ = nil
}

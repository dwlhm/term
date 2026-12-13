//! termbridge: Term's one binary that talks across machines (docs/SPEC.md §4;
//! spec doc "Term core Spec v0", tab "termbridge riset"). It gives this node
//! an identity, pairs with peers so no one in the middle can stand in, and
//! carries many session links both ways over the single byte pipe of an
//! adapter (ssh, docker exec, ...). Each inbound stream is served by
//! `termd bridge-stream <name>`, which keeps the policy.
//!
//! Built so far: the node's identity and its peers' pins (slice R5), and
//! links: `link` runs the adapter, `accept` is what the adapter reaches
//! (slice R6), and pairing: `pair` runs the adapter, `pair-wait` waits in
//! the target's own terminal, `pair-accept` (what the adapter runs) joins
//! the two (slice R7), `adapter test`, which checks a command can carry a
//! link (slice R8), and `ls`, `status`, `unlink` through each link's control
//! socket; a pin removed or replaced ends the live link to it (slice R9).

use std::io::Write;
use std::process::ExitCode;

use termbridge_auth::{fingerprint, key_text, parse_key_text, public_key};

mod adapter;
mod ctl;
mod exit;
mod link;
mod name;
mod pairing;
mod probe;
mod session;
mod store;
mod tty;

use std::fs::File;
use std::os::fd::OwnedFd;
use std::path::PathBuf;

use store::Store;
use termbridge_auth::{Pin, Role, Trust};

/// The version every Term binary prints (`Term <version>`), from make's
/// TERM_VERSION (scripts/resolve_version.py); a build outside make says so.
const VERSION: &str = match option_env!("TERM_VERSION") {
    Some(v) => v,
    None => "0.0.0-dev",
};

const USAGE: &str = "usage: termbridge <id|peer|link|accept|ls|status|unlink|pair|unpair|pair-wait|pair-accept|adapter> … (termbridge --help)";
const PEER_USAGE: &str = "usage: termbridge peer add <name> <x25519:key> [--replace] | peer ls [--json] | peer rm <name>";
const HELP: &str = "termbridge — Term's peer link (identity, pairing, one pipe for many streams)

  termbridge id [--json]                               this node's public key and fingerprint
  termbridge peer add <name> <x25519:key> [--replace]  pin a peer's key (from its termbridge id)
  termbridge peer ls [--json]                          pinned peers
  termbridge peer rm <name>                            forget a peer's pin (and end a live link to it)
  termbridge link <name> -- <adapter cmd...>           link to a pinned peer through an adapter
  termbridge accept [--peer <name>]                    the other end, on stdin/stdout (what the adapter runs)
  termbridge ls [--json]                               the live links in this session dir
  termbridge status [<name>] [--json]                  one live link (every one without a name)
  termbridge unlink <name>                             end a live link in order (as SIGTERM to it does)
  termbridge pair <name> [--replace] [--timeout <s>] -- <adapter cmd...>
                                                       pin a peer after both humans compare a code
  termbridge pair-wait <name> [--replace] [--timeout <s>]
                                                       on the peer, in its own terminal: wait for that pairing
  termbridge pair-accept <name>                        what the adapter runs on the peer for pair
  termbridge unpair <name>                             forget a paired peer (peer rm)
  termbridge adapter test [--timeout <s>] -- <adapter cmd...>
                                                       whether a command can carry a link (no keys, no core)
  termbridge --version                                 print the version

Keys live in $XDG_CONFIG_HOME/term/bridge (0600; a file others may read or change is refused).
A link shows the peer as $TERM_SESSION_DIR/peers/<name>.sock (termctl --peer <name>); each stream
the peer opens is served by termd bridge-stream <name> under grants/<name>.lua.
Pairing (Matrix m.sas.v1): both humans see a code on their own terminals and say whether the two match;
only then is each side's key pinned (120 s unless --timeout). adapter test checks a command the way a
link uses it: nothing on its stdout but termbridge's bytes, the preamble, a PING answered, a clean exit.
Exit codes: 0 ok · 1 error · 2 bad arguments";

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let mut out = std::io::stdout().lock();
    let mut err = std::io::stderr().lock();
    ExitCode::from(run(&args, Store::from_env, &mut out, &mut err))
}

/// run handles one command line; store finds the key store when a verb
/// needs it. Output goes to out and err, the exit code comes back.
fn run(
    args: &[String],
    store: impl FnOnce() -> Result<Store, store::StoreError>,
    out: &mut dyn Write,
    err: &mut dyn Write,
) -> u8 {
    let rest = args.get(1..).unwrap_or(&[]);
    match args.first().map(String::as_str) {
        Some("-h" | "--help" | "help") => {
            let _ = writeln!(out, "{HELP}");
            exit::OK
        }
        Some("-v" | "--version") => {
            let _ = writeln!(out, "Term {VERSION}");
            exit::OK
        }
        Some("id") => with_store(store, err, |s, err| id(s, rest, out, err)),
        Some("peer") => with_store(store, err, |s, err| peer(s, rest, out, err)),
        Some("link") => with_store(store, err, |s, err| link_verb(s, rest, err)),
        Some("accept") => with_store(store, err, |s, err| accept_verb(s, rest, err)),
        Some("pair") => with_store(store, err, |s, err| pair_verb(s, rest, out, err)),
        Some("pair-wait") => with_store(store, err, |s, err| pair_wait_verb(s, rest, out, err)),
        Some("pair-accept") => with_store(store, err, |s, err| pair_accept_verb(s, rest, err)),
        Some("unpair") => with_store(store, err, |s, err| peer_rm(s, rest, out, err)),
        Some("adapter") => adapter_verb(rest, out, err),
        Some("ls") => ls_verb(rest, out, err),
        Some("status") => status_verb(rest, out, err),
        Some("unlink") => unlink_verb(rest, out, err),
        Some(verb) => {
            let _ = writeln!(err, "termbridge: unknown verb {verb:?}\n{USAGE}");
            exit::USAGE
        }
        None => {
            let _ = writeln!(err, "{USAGE}");
            exit::USAGE
        }
    }
}

fn with_store(
    store: impl FnOnce() -> Result<Store, store::StoreError>,
    err: &mut dyn Write,
    f: impl FnOnce(&Store, &mut dyn Write) -> u8,
) -> u8 {
    match store() {
        Ok(s) => f(&s, err),
        Err(e) => {
            let _ = writeln!(err, "termbridge: {e}");
            exit::ERROR
        }
    }
}

/// A JSON string (names hold no control characters).
fn json_str(s: &str) -> String {
    format!("\"{}\"", s.replace('\\', "\\\\").replace('"', "\\\""))
}

fn id(s: &Store, args: &[String], out: &mut dyn Write, err: &mut dyn Write) -> u8 {
    let json = match args {
        [] => false,
        [f] if f == "--json" => true,
        _ => {
            let _ = writeln!(err, "usage: termbridge id [--json]");
            return exit::USAGE;
        }
    };
    let (private, made) = match s.identity() {
        Ok(x) => x,
        Err(e) => {
            let _ = writeln!(err, "termbridge id: {e}");
            return exit::ERROR;
        }
    };
    if made {
        let _ = writeln!(err, "termbridge id: made this node's identity");
    }
    let key = public_key(&private);
    if json {
        let _ = writeln!(
            out,
            "{{\"key\":{},\"fingerprint\":{}}}",
            json_str(&key_text(&key)),
            json_str(&fingerprint(&key))
        );
    } else {
        let _ = writeln!(out, "{}\n{}", key_text(&key), fingerprint(&key));
    }
    exit::OK
}

/// The name, or a usage error said on err.
fn checked_name<'a>(n: &'a str, err: &mut dyn Write) -> Option<&'a str> {
    match name::problem(n) {
        Some(p) => {
            let _ = writeln!(err, "termbridge peer: {p}");
            None
        }
        None => Some(n),
    }
}

fn peer(s: &Store, args: &[String], out: &mut dyn Write, err: &mut dyn Write) -> u8 {
    match args.first().map(String::as_str) {
        Some("add") => peer_add(s, &args[1..], out, err),
        Some("ls") => peer_ls(s, &args[1..], out, err),
        Some("rm") => peer_rm(s, &args[1..], out, err),
        _ => {
            let _ = writeln!(err, "{PEER_USAGE}");
            exit::USAGE
        }
    }
}

fn peer_add(s: &Store, args: &[String], out: &mut dyn Write, err: &mut dyn Write) -> u8 {
    let (n, k, replace) = match args {
        [n, k] => (n, k, false),
        [n, k, f] if f == "--replace" => (n, k, true),
        _ => {
            let _ = writeln!(err, "{PEER_USAGE}");
            return exit::USAGE;
        }
    };
    let Some(n) = checked_name(n, err) else {
        return exit::USAGE;
    };
    let Some(key) = parse_key_text(k) else {
        let _ = writeln!(
            err,
            "termbridge peer add: {k:?} is not a key (x25519:<base64>, as termbridge id prints it)"
        );
        return exit::USAGE;
    };
    match s.add_pin(n, key, replace) {
        Ok(true) => {
            let _ = writeln!(out, "pinned {n} {}", fingerprint(&key));
            end_live_link(n, out, err)
        }
        Ok(false) => {
            let _ = writeln!(out, "{n} is pinned to this key already");
            exit::OK
        }
        Err(e) => {
            let _ = writeln!(err, "termbridge peer add: {e}");
            exit::ERROR
        }
    }
}

fn peer_ls(s: &Store, args: &[String], out: &mut dyn Write, err: &mut dyn Write) -> u8 {
    let json = match args {
        [] => false,
        [f] if f == "--json" => true,
        _ => {
            let _ = writeln!(err, "{PEER_USAGE}");
            return exit::USAGE;
        }
    };
    let pins = match s.pins() {
        Ok(p) => p,
        Err(e) => {
            let _ = writeln!(err, "termbridge peer ls: {e}");
            return exit::ERROR;
        }
    };
    if json {
        let rows: Vec<String> = pins
            .iter()
            .map(|p| match &p.key {
                Ok(k) => format!(
                    "{{\"name\":{},\"key\":{},\"fingerprint\":{}}}",
                    json_str(&p.name),
                    json_str(&key_text(k)),
                    json_str(&fingerprint(k))
                ),
                Err(e) => format!(
                    "{{\"name\":{},\"error\":{}}}",
                    json_str(&p.name),
                    json_str(e)
                ),
            })
            .collect();
        let _ = writeln!(out, "[{}]", rows.join(","));
    } else if pins.is_empty() {
        let _ = writeln!(out, "no pinned peers");
    } else {
        for p in &pins {
            let _ = match &p.key {
                Ok(k) => writeln!(out, "{}\t{}\t{}", p.name, key_text(k), fingerprint(k)),
                Err(e) => writeln!(out, "{}\terror: {e}", p.name),
            };
        }
    }
    // A pin file that cannot be used is the owner's to fix: say so in the code too.
    if pins.iter().any(|p| p.key.is_err()) {
        exit::ERROR
    } else {
        exit::OK
    }
}

fn peer_rm(s: &Store, args: &[String], out: &mut dyn Write, err: &mut dyn Write) -> u8 {
    let [n] = args else {
        let _ = writeln!(err, "{PEER_USAGE}");
        return exit::USAGE;
    };
    let Some(n) = checked_name(n, err) else {
        return exit::USAGE;
    };
    match s.remove_pin(n) {
        Ok(true) => {
            let _ = writeln!(out, "forgot {n}");
            end_live_link(n, out, err)
        }
        Ok(false) => {
            let _ = writeln!(err, "termbridge peer rm: no pin named {n:?}");
            exit::ERROR
        }
        Err(e) => {
            let _ = writeln!(err, "termbridge peer rm: {e}");
            exit::ERROR
        }
    }
}

/// The termd helper beside this binary (bin/), in Contents/Helpers/, or in
/// libexec/term/ / libexec/, else fallback to PATH.
fn termd_path() -> PathBuf {
    if let Ok(exe) = std::env::current_exe() {
        let real = std::fs::canonicalize(&exe).unwrap_or(exe);
        if let Some(dir) = real.parent() {
            let candidates = [
                dir.join("termd"),
                dir.join("../Helpers/termd"),
                dir.join("../libexec/term/termd"),
                dir.join("../libexec/termd"),
            ];
            if let Some(found) = candidates.into_iter().find(|p| p.is_file()) {
                return found;
            }
        }
    }
    PathBuf::from("termd")
}

/// The end of a link as an exit code, said on err when it is no orderly one.
fn link_exit(end: link::End) -> u8 {
    match end {
        link::End::Goaway => exit::OK,
        link::End::Lost(_) | link::End::Refused(_) => exit::ERROR,
    }
}

/// `termbridge link <name> -- <adapter cmd...>`.
fn link_verb(s: &Store, args: &[String], err: &mut dyn Write) -> u8 {
    let (name, cmd) = match args {
        [n, dash, cmd @ ..] if dash == "--" && !cmd.is_empty() => (n, cmd),
        _ => {
            let _ = writeln!(err, "usage: termbridge link <name> -- <adapter cmd...>");
            return exit::USAGE;
        }
    };
    let Some(name) = checked_name(name, err) else {
        return exit::USAGE;
    };
    let fail = |err: &mut dyn Write, why: String| {
        let _ = writeln!(err, "termbridge link {name}: {why}");
        exit::ERROR
    };
    let (identity, _) = match s.identity() {
        Ok(x) => x,
        Err(e) => return fail(err, e.to_string()),
    };
    let key = match s.pin(name) {
        Ok(Some(k)) => k,
        Ok(None) => {
            return fail(
                err,
                "not pinned (termbridge peer add, or termbridge pair)".into(),
            );
        }
        Err(e) => return fail(err, e.to_string()),
    };
    let session = match session::session_dir() {
        Ok(d) => d,
        Err(e) => return fail(err, e),
    };
    let lock = match session::lock(&session, name) {
        Ok(l) => l,
        Err(e) => return fail(err, e.to_string()),
    };
    let (adapter, to_peer, from_peer) = match adapter::spawn(cmd) {
        Ok(x) => x,
        Err(e) => return fail(err, format!("cannot run the adapter {:?}: {e}", cmd[0])),
    };
    let setup = link::Setup {
        role: Role::Dialer,
        identity,
        trust: Trust::Pin(Pin {
            name: name.to_owned(),
            key,
        }),
        session,
        termd: termd_path(),
        lock: Some(lock),
        peer_preamble: None,
        still_pinned: pinned_check(s),
    };
    let end = link::run(
        setup,
        File::from(OwnedFd::from(from_peer)),
        File::from(OwnedFd::from(to_peer)),
        err,
    );
    adapter.stop();
    link_exit(end)
}

/// `termbridge accept [--peer <name>]`: the link on this process's stdin
/// and stdout; nothing else is ever written to stdout.
fn accept_verb(s: &Store, args: &[String], err: &mut dyn Write) -> u8 {
    let only = match args {
        [] => None,
        [f, n] if f == "--peer" => match checked_name(n, err) {
            Some(n) => Some(n),
            None => return exit::USAGE,
        },
        _ => {
            let _ = writeln!(err, "usage: termbridge accept [--peer <name>]");
            return exit::USAGE;
        }
    };
    let fail = |err: &mut dyn Write, why: String| {
        let _ = writeln!(err, "termbridge accept: {why}");
        exit::ERROR
    };
    let dup = |fd: std::io::Result<OwnedFd>| fd.map(File::from);
    let (pipe_in, pipe_out) = match (
        dup(rustix::io::dup(std::io::stdin()).map_err(std::io::Error::from)),
        dup(rustix::io::dup(std::io::stdout()).map_err(std::io::Error::from)),
    ) {
        (Ok(i), Ok(o)) => (i, o),
        (Err(e), _) | (_, Err(e)) => return fail(err, format!("stdin/stdout: {e}")),
    };
    // The dialer speaks first; this side answers in the mode it asked for.
    let deadline = std::time::Instant::now() + link::HANDSHAKE_TIMEOUT;
    let mut pipe_in = pipe_in;
    let (mode, peer) = match probe::read_preamble(&mut pipe_in, deadline) {
        Ok(x) => x,
        Err(e) => return fail(err, e),
    };
    match mode {
        termbridge_auth::Mode::Probe => {
            return match probe::answer(peer.rest, pipe_in, pipe_out, deadline) {
                Ok(()) => exit::OK,
                Err(e) => fail(err, format!("probe: {e}")),
            };
        }
        termbridge_auth::Mode::Pair => {
            return fail(
                err,
                "a pairing goes to termbridge pair-accept <name>, not accept".into(),
            );
        }
        termbridge_auth::Mode::Link => {}
    }
    let (identity, _) = match s.identity() {
        Ok(x) => x,
        Err(e) => return fail(err, e.to_string()),
    };
    let session = match session::session_dir() {
        Ok(d) => d,
        Err(e) => return fail(err, e),
    };
    let (trust, lock) = match only {
        Some(name) => {
            let key = match s.pin(name) {
                Ok(Some(k)) => k,
                Ok(None) => return fail(err, format!("{name} is not pinned")),
                Err(e) => return fail(err, e.to_string()),
            };
            let lock = match session::lock(&session, name) {
                Ok(l) => l,
                Err(e) => return fail(err, format!("{name}: {e}")),
            };
            (
                Trust::Pin(Pin {
                    name: name.to_owned(),
                    key,
                }),
                Some(lock),
            )
        }
        None => {
            let pins: Vec<Pin> = match s.pins() {
                Ok(p) => p
                    .into_iter()
                    .filter_map(|e| e.key.ok().map(|key| Pin { name: e.name, key }))
                    .collect(),
                Err(e) => return fail(err, e.to_string()),
            };
            if pins.is_empty() {
                return fail(err, "no peer is pinned".into());
            }
            (Trust::AnyPin(pins), None)
        }
    };
    let setup = link::Setup {
        role: Role::Acceptor,
        identity,
        trust,
        session,
        termd: termd_path(),
        lock,
        peer_preamble: Some(peer),
        still_pinned: pinned_check(s),
    };
    link_exit(link::run(setup, pipe_in, pipe_out, err))
}

/// A pairing's options: name, --replace, --timeout, and what follows `--`.
struct PairArgs<'a> {
    name: &'a str,
    replace: bool,
    timeout: std::time::Duration,
    adapter: &'a [String],
}

fn pair_args<'a>(args: &'a [String], err: &mut dyn Write, usage: &str) -> Option<PairArgs<'a>> {
    let bad = |err: &mut dyn Write| {
        let _ = writeln!(err, "{usage}");
        None
    };
    let (name, mut rest) = match args.split_first() {
        Some((n, r)) => (n, r),
        None => return bad(err),
    };
    let name = checked_name(name, err)?;
    let mut a = PairArgs {
        name,
        replace: false,
        timeout: pairing::PAIR_TIMEOUT,
        adapter: &[],
    };
    while let Some((f, r)) = rest.split_first() {
        match f.as_str() {
            "--replace" => {
                a.replace = true;
                rest = r;
            }
            "--timeout" => match r
                .split_first()
                .and_then(|(v, r)| v.parse::<u64>().ok().filter(|s| *s > 0).map(|s| (s, r)))
            {
                Some((secs, r)) => {
                    a.timeout = std::time::Duration::from_secs(secs);
                    rest = r;
                }
                None => return bad(err),
            },
            "--" => {
                a.adapter = r;
                return Some(a);
            }
            _ => return bad(err),
        }
    }
    Some(a)
}

/// Pins key as name after a verified pairing, and says so.
fn pin_paired(
    s: &Store,
    name: &str,
    key: [u8; termbridge_auth::KEY_LEN],
    replace: bool,
    out: &mut dyn Write,
    err: &mut dyn Write,
) -> u8 {
    match s.add_pin(name, key, replace) {
        Ok(changed) => {
            let _ = writeln!(out, "pinned {name} {}", termbridge_auth::fingerprint(&key));
            if changed {
                end_live_link(name, out, err)
            } else {
                exit::OK
            }
        }
        Err(e) => {
            let _ = writeln!(
                err,
                "termbridge: the pairing checked, but the pin was not written: {e}"
            );
            exit::ERROR
        }
    }
}

/// A name may be paired only when it is not pinned yet, or with --replace.
fn may_pair(s: &Store, name: &str, replace: bool) -> Result<(), String> {
    match s.pin(name) {
        Ok(Some(_)) if !replace => Err(format!(
            "{name} is pinned already (--replace pins the key this pairing checks)"
        )),
        Ok(_) => Ok(()),
        Err(e) => Err(e.to_string()),
    }
}

/// `termbridge pair <name> [--replace] [--timeout <s>] -- <adapter cmd...>`.
fn pair_verb(s: &Store, args: &[String], out: &mut dyn Write, err: &mut dyn Write) -> u8 {
    const USAGE: &str =
        "usage: termbridge pair <name> [--replace] [--timeout <seconds>] -- <adapter cmd...>";
    let Some(a) = pair_args(args, err, USAGE) else {
        return exit::USAGE;
    };
    if a.adapter.is_empty() {
        let _ = writeln!(err, "{USAGE}");
        return exit::USAGE;
    }
    let deadline = std::time::Instant::now() + a.timeout;
    let fail = |err: &mut dyn Write, why: String| {
        let _ = writeln!(err, "termbridge pair {}: {why}", a.name);
        exit::ERROR
    };
    if let Err(e) = may_pair(s, a.name, a.replace) {
        return fail(err, e);
    }
    let (identity, _) = match s.identity() {
        Ok(x) => x,
        Err(e) => return fail(err, e.to_string()),
    };
    let (adapter, to_peer, from_peer) = match adapter::spawn(a.adapter) {
        Ok(x) => x,
        Err(e) => {
            return fail(
                err,
                format!("cannot run the adapter {:?}: {e}", a.adapter[0]),
            );
        }
    };
    let mut wire = pairing::Wire {
        from_peer: File::from(OwnedFd::from(from_peer)),
        to_peer: File::from(OwnedFd::from(to_peer)),
    };
    let r = pairing::run(Role::Dialer, &identity, a.name, &mut wire, deadline);
    if r.is_ok() {
        pairing::finish(wire, deadline);
    } else {
        drop(wire);
    }
    adapter.stop();
    match r {
        Ok(key) => pin_paired(s, a.name, key, a.replace, out, err),
        Err(e) => fail(err, e),
    }
}

/// `termbridge pair-wait <name> [--replace] [--timeout <s>]`: waits for one
/// `pair-accept <name>` to join, then pairs on this terminal.
fn pair_wait_verb(s: &Store, args: &[String], out: &mut dyn Write, err: &mut dyn Write) -> u8 {
    const USAGE: &str = "usage: termbridge pair-wait <name> [--replace] [--timeout <seconds>]";
    let Some(a) = pair_args(args, err, USAGE) else {
        return exit::USAGE;
    };
    if !a.adapter.is_empty() {
        let _ = writeln!(err, "{USAGE}");
        return exit::USAGE;
    }
    let deadline = std::time::Instant::now() + a.timeout;
    let fail = |err: &mut dyn Write, why: String| {
        let _ = writeln!(err, "termbridge pair-wait {}: {why}", a.name);
        exit::ERROR
    };
    if let Err(e) = may_pair(s, a.name, a.replace) {
        return fail(err, e);
    }
    let (identity, _) = match s.identity() {
        Ok(x) => x,
        Err(e) => return fail(err, e.to_string()),
    };
    let dir = match s.dir() {
        Ok(d) => d.to_path_buf(),
        Err(e) => return fail(err, e.to_string()),
    };
    let socket = match session::lock_at(&dir, &format!("pair-{}", a.name)).and_then(|l| l.bind()) {
        Ok(sock) => sock,
        Err(e) => return fail(err, e.to_string()),
    };
    let _ = tty::say(&format!(
        "waiting {} s for {} to pair (there: termbridge pair <this node's name> -- <adapter running termbridge pair-accept {}>)\n",
        a.timeout.as_secs(),
        a.name,
        a.name
    ));
    let conn = loop {
        match socket.listener.accept() {
            Ok((c, _)) => break c,
            Err(e) if e.kind() == std::io::ErrorKind::WouldBlock => {
                if std::time::Instant::now() >= deadline {
                    return fail(err, "nobody came to pair in time".into());
                }
                std::thread::sleep(std::time::Duration::from_millis(50));
            }
            Err(e) => return fail(err, e.to_string()),
        }
    };
    if let Err(e) = conn.set_nonblocking(false) {
        return fail(err, e.to_string());
    }
    let wire = conn.try_clone().map(|w| pairing::Wire {
        from_peer: File::from(OwnedFd::from(conn)),
        to_peer: File::from(OwnedFd::from(w)),
    });
    let mut wire = match wire {
        Ok(w) => w,
        Err(e) => return fail(err, e.to_string()),
    };
    let r = pairing::run(Role::Acceptor, &identity, a.name, &mut wire, deadline);
    drop(wire);
    drop(socket);
    match r {
        Ok(key) => pin_paired(s, a.name, key, a.replace, out, err),
        Err(e) => fail(err, e),
    }
}

/// `termbridge pair-accept <name>`: carries this process's stdin and stdout
/// to the `pair-wait <name>` waiting on this machine, and nothing else.
fn pair_accept_verb(s: &Store, args: &[String], err: &mut dyn Write) -> u8 {
    let [name] = args else {
        let _ = writeln!(err, "usage: termbridge pair-accept <name>");
        return exit::USAGE;
    };
    let Some(name) = checked_name(name, err) else {
        return exit::USAGE;
    };
    let fail = |err: &mut dyn Write, why: String| {
        let _ = writeln!(err, "termbridge pair-accept {name}: {why}");
        exit::ERROR
    };
    let dir = match s.dir() {
        Ok(d) => d.to_path_buf(),
        Err(e) => return fail(err, e.to_string()),
    };
    let path = dir.join(format!("pair-{name}.sock"));
    let sock = match std::os::unix::net::UnixStream::connect(&path) {
        Ok(c) => c,
        Err(e) => {
            return fail(
                err,
                format!(
                    "no termbridge pair-wait {name} is waiting here ({e}): run it in a terminal on this machine, or pin with termbridge peer add"
                ),
            );
        }
    };
    let stdin = match rustix::io::dup(std::io::stdin()) {
        Ok(fd) => File::from(fd),
        Err(e) => return fail(err, e.to_string()),
    };
    let stdout = match rustix::io::dup(std::io::stdout()) {
        Ok(fd) => File::from(fd),
        Err(e) => return fail(err, e.to_string()),
    };
    match relay(stdin, stdout, sock) {
        Ok(()) => exit::OK,
        Err(e) => fail(err, e),
    }
}

/// Copies input to sock and sock to output until sock ends.
fn relay(
    mut input: File,
    mut output: File,
    mut sock: std::os::unix::net::UnixStream,
) -> Result<(), String> {
    use rustix::event::{PollFd, PollFlags, poll};
    use std::io::Read;
    let mut buf = vec![0u8; 64 * 1024];
    let mut input_open = true;
    loop {
        let (in_ready, sock_ready) = {
            let mut fds = vec![PollFd::new(&sock, PollFlags::IN)];
            if input_open {
                fds.push(PollFd::new(&input, PollFlags::IN));
            }
            match poll(&mut fds, None) {
                Ok(_) => {}
                Err(rustix::io::Errno::INTR) => continue,
                Err(e) => return Err(format!("poll: {e}")),
            }
            let sock_ready = !fds[0].revents().is_empty();
            let in_ready = input_open && !fds[1].revents().is_empty();
            (in_ready, sock_ready)
        };
        if sock_ready {
            let n = sock.read(&mut buf).map_err(|e| format!("pair-wait: {e}"))?;
            if n == 0 {
                return Ok(());
            }
            output
                .write_all(&buf[..n])
                .and_then(|()| output.flush())
                .map_err(|e| format!("stdout: {e}"))?;
        }
        if in_ready {
            let n = input.read(&mut buf).map_err(|e| format!("stdin: {e}"))?;
            if n == 0 {
                input_open = false;
                let _ = sock.shutdown(std::net::Shutdown::Write);
            } else {
                sock.write_all(&buf[..n])
                    .map_err(|e| format!("pair-wait: {e}"))?;
            }
        }
    }
}

/// Reads the store again: whether name is still pinned to key.
fn pinned_check(s: &Store) -> link::PinCheck {
    let s = s.clone();
    Box::new(move |name, key| matches!(s.pin(name), Ok(Some(k)) if k == *key))
}

/// How long `unlink` waits for a link to be gone: its drain, its
/// children's grace, and a margin.
const UNLINK_WAIT: std::time::Duration = std::time::Duration::from_secs(6);

/// The control socket of the link to name, when the session dir has one.
fn ctl_path(name: &str) -> Result<Option<PathBuf>, String> {
    Ok(session::existing_peers_dir()?.map(|d| d.join(format!("{name}{}", session::CTL_SUFFIX))))
}

/// Asks the link to name to end, and waits until it is gone. Ok(false)
/// when there is no live link.
fn unlink(name: &str) -> Result<bool, String> {
    let Some(path) = ctl_path(name)? else {
        return Ok(false);
    };
    match ctl::call(&path, ctl::UNLINK) {
        Ok(_) => {}
        Err(ctl::CallError::NoLink) => return Ok(false),
        Err(ctl::CallError::Other(e)) => return Err(e),
    }
    let deadline = std::time::Instant::now() + UNLINK_WAIT;
    while path.exists() {
        if std::time::Instant::now() >= deadline {
            return Err(format!(
                "the link to {name} did not end within {} s",
                UNLINK_WAIT.as_secs()
            ));
        }
        std::thread::sleep(std::time::Duration::from_millis(20));
    }
    Ok(true)
}

/// After a pin of name was removed or changed: the live link to it, made
/// with the old key, ends.
fn end_live_link(name: &str, out: &mut dyn Write, err: &mut dyn Write) -> u8 {
    match unlink(name) {
        Ok(true) => {
            let _ = writeln!(out, "ended the live link to {name}");
            exit::OK
        }
        Ok(false) => exit::OK,
        Err(e) => {
            let _ = writeln!(
                err,
                "termbridge: the pin changed, but the live link to {name} was not ended: {e}"
            );
            exit::ERROR
        }
    }
}

/// The JSON flag and nothing else, or a usage error.
fn json_flag(args: &[String]) -> Option<bool> {
    match args {
        [] => Some(false),
        [f] if f == "--json" => Some(true),
        _ => None,
    }
}

/// The status of each live link in the session dir, by name.
fn live_links() -> Result<Vec<(String, String)>, String> {
    let Some(dir) = session::existing_peers_dir()? else {
        return Ok(Vec::new());
    };
    let mut names: Vec<String> = std::fs::read_dir(&dir)
        .map_err(|e| format!("{}: {e}", dir.display()))?
        .filter_map(|e| e.ok())
        .filter_map(|e| {
            e.file_name()
                .to_str()?
                .strip_suffix(session::CTL_SUFFIX)
                .map(str::to_owned)
        })
        .collect();
    names.sort();
    let mut rows = Vec::new();
    for n in names {
        match ctl::call(
            &dir.join(format!("{n}{}", session::CTL_SUFFIX)),
            ctl::STATUS,
        ) {
            Ok(json) => rows.push((n, json)),
            Err(ctl::CallError::NoLink) => {} // a socket a killed link left
            Err(ctl::CallError::Other(e)) => return Err(e),
        }
    }
    Ok(rows)
}

/// One field of a status line (the link's own JSON: flat, no nesting).
fn field<'a>(json: &'a str, key: &str) -> &'a str {
    let pat = format!("\"{key}\":");
    let Some(i) = json.find(&pat) else { return "" };
    let v = &json[i + pat.len()..];
    if let Some(v) = v.strip_prefix('"') {
        v.split('"').next().unwrap_or("")
    } else {
        v.split([',', '}']).next().unwrap_or("")
    }
}

fn status_line(name: &str, json: &str) -> String {
    let stopping = if field(json, "stopping") == "true" {
        " (ending)"
    } else {
        ""
    };
    format!(
        "{name}\t{}\t{} streams\tup {}s\tpid {}\t{}{stopping}",
        field(json, "role"),
        field(json, "streams"),
        field(json, "up_s"),
        field(json, "pid"),
        field(json, "fingerprint"),
    )
}

/// `termbridge ls [--json]`.
fn ls_verb(args: &[String], out: &mut dyn Write, err: &mut dyn Write) -> u8 {
    let Some(json) = json_flag(args) else {
        let _ = writeln!(err, "usage: termbridge ls [--json]");
        return exit::USAGE;
    };
    list_links(json, out, err)
}

/// Every live link, as `ls` and `status` without a name show them.
fn list_links(json: bool, out: &mut dyn Write, err: &mut dyn Write) -> u8 {
    let rows = match live_links() {
        Ok(r) => r,
        Err(e) => {
            let _ = writeln!(err, "termbridge: {e}");
            return exit::ERROR;
        }
    };
    if json {
        let all: Vec<&str> = rows.iter().map(|(_, j)| j.as_str()).collect();
        let _ = writeln!(out, "[{}]", all.join(","));
    } else if rows.is_empty() {
        let _ = writeln!(out, "no live links");
    } else {
        for (n, j) in &rows {
            let _ = writeln!(out, "{}", status_line(n, j));
        }
    }
    exit::OK
}

/// `termbridge status [<name>] [--json]`.
fn status_verb(args: &[String], out: &mut dyn Write, err: &mut dyn Write) -> u8 {
    if let Some(json) = json_flag(args) {
        return list_links(json, out, err);
    }
    let Some((name, Some(json))) = args.split_first().map(|(n, rest)| (n, json_flag(rest))) else {
        let _ = writeln!(err, "usage: termbridge status [<name>] [--json]");
        return exit::USAGE;
    };
    let Some(name) = checked_name(name, err) else {
        return exit::USAGE;
    };
    let answer = match ctl_path(name) {
        Ok(Some(p)) => ctl::call(&p, ctl::STATUS),
        Ok(None) => Err(ctl::CallError::NoLink),
        Err(e) => Err(ctl::CallError::Other(e)),
    };
    match answer {
        Ok(j) if json => {
            let _ = writeln!(out, "{j}");
            exit::OK
        }
        Ok(j) => {
            let _ = writeln!(out, "{}", status_line(name, &j));
            exit::OK
        }
        Err(ctl::CallError::NoLink) => {
            let _ = writeln!(err, "termbridge status: no live link to {name}");
            exit::ERROR
        }
        Err(ctl::CallError::Other(e)) => {
            let _ = writeln!(err, "termbridge status: {e}");
            exit::ERROR
        }
    }
}

/// `termbridge unlink <name>`.
fn unlink_verb(args: &[String], out: &mut dyn Write, err: &mut dyn Write) -> u8 {
    let [name] = args else {
        let _ = writeln!(err, "usage: termbridge unlink <name>");
        return exit::USAGE;
    };
    let Some(name) = checked_name(name, err) else {
        return exit::USAGE;
    };
    match unlink(name) {
        Ok(true) => {
            let _ = writeln!(out, "unlinked {name}");
            exit::OK
        }
        Ok(false) => {
            let _ = writeln!(err, "termbridge unlink: no live link to {name}");
            exit::ERROR
        }
        Err(e) => {
            let _ = writeln!(err, "termbridge unlink: {e}");
            exit::ERROR
        }
    }
}

/// `termbridge adapter test [--timeout <s>] -- <adapter cmd...>`.
fn adapter_verb(args: &[String], out: &mut dyn Write, err: &mut dyn Write) -> u8 {
    const USAGE: &str = "usage: termbridge adapter test [--timeout <seconds>] -- <adapter cmd...>";
    let usage = |err: &mut dyn Write| {
        let _ = writeln!(err, "{USAGE}");
        exit::USAGE
    };
    let Some((verb, mut rest)) = args.split_first() else {
        return usage(err);
    };
    if verb != "test" {
        return usage(err);
    }
    let mut step = probe::STEP_TIMEOUT;
    if let Some((f, r)) = rest.split_first()
        && f == "--timeout"
    {
        match r
            .split_first()
            .and_then(|(v, r)| v.parse::<u64>().ok().filter(|s| *s > 0).map(|s| (s, r)))
        {
            Some((secs, r)) => {
                step = std::time::Duration::from_secs(secs);
                rest = r;
            }
            None => return usage(err),
        }
    }
    let cmd = match rest.split_first() {
        Some((dash, cmd)) if dash == "--" && !cmd.is_empty() => cmd,
        _ => return usage(err),
    };
    match probe::test(cmd, step, out) {
        Ok(true) => exit::OK,
        Ok(false) => exit::ERROR,
        Err(e) => {
            let _ = writeln!(err, "termbridge adapter test: {e}");
            exit::ERROR
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn call(args: &[&str]) -> (u8, String, String) {
        let args: Vec<String> = args.iter().map(|s| (*s).to_owned()).collect();
        let (mut out, mut err) = (Vec::new(), Vec::new());
        let no_store = || Err(store::StoreError("no store in these tests".into()));
        let code = run(&args, no_store, &mut out, &mut err);
        (
            code,
            String::from_utf8(out).unwrap(),
            String::from_utf8(err).unwrap(),
        )
    }

    #[test]
    fn version_names_term_like_every_term_binary() {
        let (code, out, _) = call(&["--version"]);
        assert_eq!(code, exit::OK);
        assert_eq!(out, format!("Term {VERSION}\n"));
    }

    #[test]
    fn help_lists_the_verbs_built() {
        let (code, out, _) = call(&["--help"]);
        assert_eq!(code, exit::OK);
        for v in ["termbridge id", "peer add", "peer ls", "peer rm"] {
            assert!(out.contains(v), "{v}: {out}");
        }
    }

    #[test]
    fn pairing_options_parse_and_bad_ones_are_usage_errors() {
        let args = |v: &[&str]| v.iter().map(|s| (*s).to_owned()).collect::<Vec<String>>();
        let mut err = Vec::new();
        let a = args(&[
            "laptop",
            "--replace",
            "--timeout",
            "30",
            "--",
            "ssh",
            "host",
        ]);
        let p = pair_args(&a, &mut err, "usage").unwrap();
        assert_eq!(
            (p.name, p.replace, p.timeout.as_secs()),
            ("laptop", true, 30)
        );
        assert_eq!(p.adapter, ["ssh", "host"]);
        let a = args(&["laptop"]);
        let p = pair_args(&a, &mut err, "usage").unwrap();
        assert_eq!(
            (p.replace, p.timeout, p.adapter.len()),
            (false, pairing::PAIR_TIMEOUT, 0)
        );
        for bad in [
            &["laptop", "--timeout"][..],
            &["laptop", "--timeout", "0"],
            &["laptop", "--nope"],
            &["a/b"],
        ] {
            assert!(
                pair_args(&args(bad), &mut err, "usage").is_none(),
                "{bad:?}"
            );
        }
    }

    #[test]
    fn no_verb_or_an_unknown_one_is_a_usage_error() {
        let (code, _, err) = call(&[]);
        assert_eq!(code, exit::USAGE);
        assert!(err.starts_with("usage: termbridge"), "{err}");
        let (code, _, err) = call(&["frobnicate"]);
        assert_eq!(code, exit::USAGE);
        assert!(err.contains("unknown verb \"frobnicate\""), "{err}");
    }
}

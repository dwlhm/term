//! termbridge: Term's one binary that talks across machines (docs/SPEC.md §4;
//! spec doc "Term core Spec v0", tab "termbridge riset"). It gives this node
//! an identity, pairs with peers so no one in the middle can stand in, and
//! carries many session links both ways over the single byte pipe of an
//! adapter (ssh, docker exec, ...). Each inbound stream is served by
//! `termd bridge-stream <name>`, which keeps the policy.
//!
//! Built so far: the node's identity and its peers' pins (slice R5), and
//! links: `link` runs the adapter, `accept` is what the adapter reaches
//! (slice R6). Pairing and `adapter test` come in the slices after.

use std::io::Write;
use std::process::ExitCode;

use termbridge_auth::{fingerprint, key_text, parse_key_text, public_key};

mod adapter;
mod exit;
mod link;
mod name;
mod session;
mod store;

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

const USAGE: &str = "usage: termbridge <id|peer|link|accept> … (termbridge --help)";
const PEER_USAGE: &str = "usage: termbridge peer add <name> <x25519:key> [--replace] | peer ls [--json] | peer rm <name>";
const HELP: &str = "termbridge — Term's peer link (identity, pairing, one pipe for many streams)

  termbridge id [--json]                               this node's public key and fingerprint
  termbridge peer add <name> <x25519:key> [--replace]  pin a peer's key (from its termbridge id)
  termbridge peer ls [--json]                          pinned peers
  termbridge peer rm <name>                            forget a peer's pin
  termbridge link <name> -- <adapter cmd...>           link to a pinned peer through an adapter
  termbridge accept [--peer <name>]                    the other end, on stdin/stdout (what the adapter runs)
  termbridge --version                                 print the version

Keys live in $XDG_CONFIG_HOME/term/bridge (0600; a file others may read or change is refused).
A link shows the peer as $TERM_SESSION_DIR/peers/<name>.sock (termctl --peer <name>); each stream
the peer opens is served by termd bridge-stream <name> under grants/<name>.lua.
pair and adapter test come with the next slices of the termbridge plan.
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
            exit::OK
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
            exit::OK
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

/// The termd beside this binary (a bundle, bin/), else the one on PATH.
fn termd_path() -> PathBuf {
    std::env::current_exe()
        .ok()
        .and_then(|e| e.parent().map(|d| d.join("termd")))
        .filter(|p| p.is_file())
        .unwrap_or_else(|| PathBuf::from("termd"))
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
    let dup = |fd: std::io::Result<OwnedFd>| fd.map(File::from);
    let (pipe_in, pipe_out) = match (
        dup(rustix::io::dup(std::io::stdin()).map_err(std::io::Error::from)),
        dup(rustix::io::dup(std::io::stdout()).map_err(std::io::Error::from)),
    ) {
        (Ok(i), Ok(o)) => (i, o),
        (Err(e), _) | (_, Err(e)) => return fail(err, format!("stdin/stdout: {e}")),
    };
    let setup = link::Setup {
        role: Role::Acceptor,
        identity,
        trust,
        session,
        termd: termd_path(),
        lock,
    };
    link_exit(link::run(setup, pipe_in, pipe_out, err))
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
    fn no_verb_or_an_unknown_one_is_a_usage_error() {
        let (code, _, err) = call(&[]);
        assert_eq!(code, exit::USAGE);
        assert!(err.starts_with("usage: termbridge"), "{err}");
        let (code, _, err) = call(&["frobnicate"]);
        assert_eq!(code, exit::USAGE);
        assert!(err.contains("unknown verb \"frobnicate\""), "{err}");
    }
}

//! term-bridge: Term's internal peer bridge helper (docs/PEER_SPEC.md).
//! Not a user-facing CLI (off $PATH; lives in Helpers/ or libexec/term/).
//! Users manage peers through `termctl peer`.

use std::fs::File;
use std::io::Write;
use std::os::fd::OwnedFd;
use std::path::PathBuf;
use std::process::ExitCode;

use termbridge_auth::{Pin, Role, Trust, fingerprint, key_text, parse_key_text, public_key};

mod ctl;
mod exit;
mod link;
mod name;
mod osc;
mod session;
mod store;

use store::Store;

/// The version every Term binary prints (`Term <version>`), from make's
/// TERM_VERSION (scripts/resolve_version.py); a build outside make says so.
const VERSION: &str = match option_env!("TERM_VERSION") {
    Some(v) => v,
    None => "0.0.0-dev",
};

/// Build-time channel suffix ("" for release/default, "-dev" when built with DEV=1).
pub(crate) const BIN_SUFFIX: &str = match option_env!("TERM_BIN_SUFFIX") {
    Some(s) => s,
    None => "",
};

const USAGE: &str = "usage: term-bridge <id|peer|osc> … (internal helper; use termctl peer)";
const PEER_USAGE: &str = "usage: term-bridge peer add <name> <x25519:key> [--replace] | peer ls [--json] | peer rm <name>";
const OSC_USAGE: &str = "usage: term-bridge osc --role <dialer|acceptor> [--peer <name>]";
const HELP: &str =
    "term-bridge — Term's internal peer bridge helper (use `termctl peer` for CLI commands)

  term-bridge id [--json]                                      this node's public key and fingerprint
  term-bridge peer add <name> <x25519:key> [--replace]         pin a peer's key
  term-bridge peer ls [--json]                                 pinned peers
  term-bridge peer rm <name>                                   forget a peer's pin (and end a live link)
  term-bridge osc --role <dialer|acceptor> [--peer <name>]     in-band OSC 8402 bridge on stdin/stdout
  term-bridge --version                                        print the version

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
        Some("osc") => with_store(store, err, |s, err| osc_verb(s, rest, err)),
        Some(verb) => {
            let _ = writeln!(err, "term-bridge: unknown verb {verb:?}\n{USAGE}");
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
            let _ = writeln!(err, "term-bridge: {e}");
            exit::ERROR
        }
    }
}

/// A JSON string with control characters escaped (RFC 8259 §7).
fn json_str(s: &str) -> String {
    let mut out = String::with_capacity(s.len() + 2);
    out.push('"');
    for ch in s.chars() {
        match ch {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c if (c as u32) < 0x20 => {
                use std::fmt::Write as _;
                let _ = write!(out, "\\u{:04x}", c as u32);
            }
            c => out.push(c),
        }
    }
    out.push('"');
    out
}

fn id(s: &Store, args: &[String], out: &mut dyn Write, err: &mut dyn Write) -> u8 {
    let json = match args {
        [] => false,
        [f] if f == "--json" => true,
        _ => {
            let _ = writeln!(err, "usage: term-bridge id [--json]");
            return exit::USAGE;
        }
    };
    let (private, made) = match s.identity() {
        Ok(x) => x,
        Err(e) => {
            let _ = writeln!(err, "term-bridge id: {e}");
            return exit::ERROR;
        }
    };
    if made {
        let _ = writeln!(err, "term-bridge id: made this node's identity");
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
            let _ = writeln!(err, "term-bridge peer: {p}");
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
            "term-bridge peer add: {k:?} is not a key (x25519:<base64>, as term-bridge id prints it)"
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
            let _ = writeln!(err, "term-bridge peer add: {e}");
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
            let _ = writeln!(err, "term-bridge peer ls: {e}");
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
            let _ = writeln!(err, "term-bridge peer rm: no pin named {n:?}");
            exit::ERROR
        }
        Err(e) => {
            let _ = writeln!(err, "term-bridge peer rm: {e}");
            exit::ERROR
        }
    }
}

/// The termd helper beside this binary (bin/ or libexec/term/), in
/// Contents/MacOS/ (from Contents/Helpers/term-bridge), in Contents/Helpers/,
/// or in libexec/term/ / libexec/, else fallback to PATH.
fn termd_path() -> PathBuf {
    let termd_name = format!("termd{BIN_SUFFIX}");
    let app_name = format!("term{BIN_SUFFIX}");
    if let Ok(exe) = std::env::current_exe() {
        let real = std::fs::canonicalize(&exe).unwrap_or(exe);
        if let Some(dir) = real.parent() {
            let candidates = [
                dir.join(&termd_name),
                dir.join("../MacOS").join(&termd_name),
                dir.join("../Helpers").join(&termd_name),
                dir.join("../libexec").join(&app_name).join(&termd_name),
                dir.join("../libexec").join(&termd_name),
            ];
            if let Some(found) = candidates.into_iter().find(|p| p.is_file()) {
                return found;
            }
        }
    }
    PathBuf::from(termd_name)
}

/// The end of a link as an exit code, said on err when it is no orderly one.
fn link_exit(end: link::End) -> u8 {
    match end {
        link::End::Goaway => exit::OK,
        link::End::Lost(_) | link::End::Refused(_) => exit::ERROR,
    }
}

/// `term-bridge osc --role <dialer|acceptor> [--peer <name>]`:
/// runs an authenticated in-band OSC 8402 bridge over stdin/stdout pipes.
fn osc_verb(s: &Store, args: &[String], err: &mut dyn Write) -> u8 {
    let mut role: Option<Role> = None;
    let mut peer_name: Option<&str> = None;
    let mut i = 0;
    while i < args.len() {
        match args[i].as_str() {
            "--role" if i + 1 < args.len() => {
                role = match args[i + 1].as_str() {
                    "dialer" => Some(Role::Dialer),
                    "acceptor" => Some(Role::Acceptor),
                    _ => {
                        let _ = writeln!(err, "{OSC_USAGE}");
                        return exit::USAGE;
                    }
                };
                i += 2;
            }
            "--peer" if i + 1 < args.len() => {
                let Some(n) = checked_name(&args[i + 1], err) else {
                    return exit::USAGE;
                };
                peer_name = Some(n);
                i += 2;
            }
            _ => {
                let _ = writeln!(err, "{OSC_USAGE}");
                return exit::USAGE;
            }
        }
    }
    let Some(role) = role else {
        let _ = writeln!(err, "{OSC_USAGE}");
        return exit::USAGE;
    };
    let fail = |err: &mut dyn Write, why: String| {
        let _ = writeln!(err, "term-bridge osc: {why}");
        exit::ERROR
    };
    let dup = |fd: std::io::Result<OwnedFd>| fd.map(File::from);
    let (pipe_in, pipe_out) = match (
        dup(rustix::io::fcntl_dupfd_cloexec(std::io::stdin(), 0).map_err(std::io::Error::from)),
        dup(rustix::io::fcntl_dupfd_cloexec(std::io::stdout(), 0).map_err(std::io::Error::from)),
    ) {
        (Ok(i), Ok(o)) => (i, o),
        (Err(e), _) | (_, Err(e)) => return fail(err, format!("stdin/stdout: {e}")),
    };
    let (identity, _) = match s.identity() {
        Ok(x) => x,
        Err(e) => return fail(err, e.to_string()),
    };
    let session = match session::session_dir() {
        Ok(d) => d,
        Err(e) => return fail(err, e),
    };
    let (trust, lock) = match peer_name {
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
        role,
        identity,
        trust,
        session,
        termd: termd_path(),
        lock,
        still_pinned: pinned_check(s),
    };
    link_exit(link::run(setup, pipe_in, pipe_out, err))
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
                "term-bridge: the pin changed, but the live link to {name} was not ended: {e}"
            );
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
        for v in [
            "term-bridge id",
            "peer add",
            "peer ls",
            "peer rm",
            "term-bridge osc",
        ] {
            assert!(out.contains(v), "{v}: {out}");
        }
        for retired in [
            "pair-wait",
            "pair-accept",
            "unpair",
            "adapter test",
            "term-bridge link",
            "term-bridge accept",
            "term-bridge unlink",
        ] {
            assert!(!out.contains(retired), "{retired} should be retired: {out}");
        }
    }

    #[test]
    fn retired_verbs_are_usage_errors() {
        for v in [
            "pair",
            "pair-wait",
            "pair-accept",
            "unpair",
            "adapter",
            "link",
            "accept",
            "unlink",
            "ls",
            "status",
        ] {
            let (code, _, err) = call(&[v]);
            assert_eq!(code, exit::USAGE, "{v}: {err}");
            assert!(err.contains("unknown verb"), "{v}: {err}");
        }
    }

    #[test]
    fn no_verb_or_an_unknown_one_is_a_usage_error() {
        let (code, _, err) = call(&[]);
        assert_eq!(code, exit::USAGE);
        assert!(err.starts_with("usage: term-bridge"), "{err}");
        let (code, _, err) = call(&["frobnicate"]);
        assert_eq!(code, exit::USAGE);
        assert!(err.contains("unknown verb \"frobnicate\""), "{err}");
    }
}

//! termbridge: Term's one binary that talks across machines (docs/SPEC.md §4;
//! spec doc "Term core Spec v0", tab "termbridge riset"). It gives this node
//! an identity, pairs with peers so no one in the middle can stand in, and
//! carries many session links both ways over the single byte pipe of an
//! adapter (ssh, docker exec, ...). Each inbound stream is served by
//! `termd bridge-stream <name>`, which keeps the policy.
//!
//! Slice R1 builds the binary and wires it into make, the bundle and the
//! Linux check; its verbs come in the slices after (R5 onwards).

use std::io::Write;
use std::process::ExitCode;

mod exit;

/// The version every Term binary prints (`Term <version>`), from make's
/// TERM_VERSION (scripts/resolve_version.py); a build outside make says so.
const VERSION: &str = match option_env!("TERM_VERSION") {
    Some(v) => v,
    None => "0.0.0-dev",
};

const USAGE: &str = "usage: termbridge <verb> … (termbridge --help)";

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let mut out = std::io::stdout().lock();
    let mut err = std::io::stderr().lock();
    ExitCode::from(run(&args, &mut out, &mut err))
}

/// run handles one command line; output goes to out and err, the exit code
/// comes back.
fn run(args: &[String], out: &mut dyn Write, err: &mut dyn Write) -> u8 {
    match args.first().map(String::as_str) {
        Some("-h" | "--help" | "help") => {
            let _ = writeln!(
                out,
                "termbridge — Term's peer link (identity, pairing, one pipe for many streams)\n"
            );
            let _ = writeln!(out, "  termbridge --version   print the version");
            let _ = writeln!(
                out,
                "\nNo verb is built yet: id, peer, pair, link, accept and adapter test"
            );
            let _ = writeln!(
                out,
                "come with the slices of the termbridge plan (docs/SPEC.md §4.3)."
            );
            let _ = writeln!(out, "Exit codes: 0 ok · 2 bad arguments");
            exit::OK
        }
        Some("-v" | "--version") => {
            let _ = writeln!(out, "Term {VERSION}");
            exit::OK
        }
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

#[cfg(test)]
mod tests {
    use super::*;

    fn call(args: &[&str]) -> (u8, String, String) {
        let args: Vec<String> = args.iter().map(|s| (*s).to_owned()).collect();
        let (mut out, mut err) = (Vec::new(), Vec::new());
        let code = run(&args, &mut out, &mut err);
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
    fn help_says_which_verbs_exist() {
        let (code, out, _) = call(&["--help"]);
        assert_eq!(code, exit::OK);
        assert!(out.contains("No verb is built yet"), "{out}");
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

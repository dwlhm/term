//! Law R6 (spec doc "Term core Spec v0", tab termbridge): `termbridge adapter
//! test` fails an adapter that dirties stdout, speaks another preamble, does
//! not answer the PING, or does not shut down cleanly, and passes one that
//! does all of it right: `termbridge accept` itself, in probe mode.

use std::process::{Command, Output};

const BIN: &str = env!("CARGO_BIN_EXE_termbridge");
/// Seconds each step may take here: the fakes that hang should fail fast.
const STEP: &str = "2";

fn adapter_test(adapter: &[&str]) -> Output {
    let home = std::env::temp_dir().join(format!("tb-adapter-{}", std::process::id()));
    std::fs::create_dir_all(&home).unwrap();
    Command::new(BIN)
        .args(["adapter", "test", "--timeout", STEP, "--"])
        .args(adapter)
        .env("XDG_CONFIG_HOME", &home)
        .output()
        .unwrap()
}

fn report(o: &Output) -> String {
    String::from_utf8_lossy(&o.stdout).into_owned()
}

/// `sh -c script` with this termbridge as $0.
fn sh(script: &str) -> Vec<String> {
    vec!["/bin/sh".into(), "-c".into(), script.into(), BIN.into()]
}

fn run(script: &str) -> Output {
    let argv = sh(script);
    let refs: Vec<&str> = argv.iter().map(String::as_str).collect();
    adapter_test(&refs)
}

#[test]
fn r6_a_clean_adapter_passes_every_check() {
    let o = adapter_test(&[BIN, "accept"]);
    let r = report(&o);
    assert_eq!(
        o.status.code(),
        Some(0),
        "{r}{}",
        String::from_utf8_lossy(&o.stderr)
    );
    for check in ["stdout clean", "preamble", "PONG", "clean shutdown"] {
        assert!(r.contains(&format!("ok   {check}")), "{check}: {r}");
    }
}

#[test]
fn r6_a_banner_on_stdout_fails() {
    let o = run(r#"echo "Welcome to Ubuntu"; exec "$0" accept"#);
    let r = report(&o);
    assert_eq!(o.status.code(), Some(1), "{r}");
    assert!(
        r.contains("FAIL stdout clean") && r.contains("Welcome to Ubuntu"),
        "{r}"
    );
}

#[test]
fn r6_another_preamble_fails() {
    let o = run(r#"printf 'termbridge 2 probe\n'; cat >/dev/null"#);
    let r = report(&o);
    assert_eq!(o.status.code(), Some(1), "{r}");
    assert!(
        r.contains("ok   stdout clean") && r.contains("FAIL preamble"),
        "{r}"
    );
}

#[test]
fn r6_no_pong_fails() {
    let o = run(r#"printf 'termbridge 1 probe\n'; sleep 30"#);
    let r = report(&o);
    assert_eq!(o.status.code(), Some(1), "{r}");
    assert!(
        r.contains("ok   preamble") && r.contains("FAIL PONG"),
        "{r}"
    );
}

#[test]
fn r6_no_clean_shutdown_fails() {
    let o = run(r#""$0" accept; sleep 30"#);
    let r = report(&o);
    assert_eq!(o.status.code(), Some(1), "{r}");
    assert!(
        r.contains("ok   PONG") && r.contains("FAIL clean shutdown"),
        "{r}"
    );
}

#[test]
fn accept_refuses_a_pairing() {
    use std::io::Write;
    let mut child = Command::new(BIN)
        .arg("accept")
        .stdin(std::process::Stdio::piped())
        .stdout(std::process::Stdio::null())
        .stderr(std::process::Stdio::piped())
        .spawn()
        .unwrap();
    child
        .stdin
        .take()
        .unwrap()
        .write_all(b"termbridge 1 pair\n")
        .unwrap();
    let o = child.wait_with_output().unwrap();
    assert_eq!(o.status.code(), Some(1));
    assert!(
        String::from_utf8_lossy(&o.stderr).contains("pair-accept"),
        "{}",
        String::from_utf8_lossy(&o.stderr)
    );
}

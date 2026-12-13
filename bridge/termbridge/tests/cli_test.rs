//! The real termbridge binary's id and peer verbs (slice R5) against its key
//! store's rules (src/store.rs): files are made 0600 and whole, a file
//! others could read or change is refused and kept as it is, and pins name
//! one peer per key.

use std::fs;
use std::os::unix::fs::{PermissionsExt, symlink};
use std::path::{Path, PathBuf};
use std::process::{Command, Output};
use std::sync::atomic::{AtomicU32, Ordering};

const BIN: &str = env!("CARGO_BIN_EXE_term-bridge");
const EXIT_ERROR: i32 = 1;
const EXIT_USAGE: i32 = 2;

static SEQ: AtomicU32 = AtomicU32::new(0);

/// A config dir of its own (XDG_CONFIG_HOME), removed at the end.
struct Home(PathBuf);

impl Home {
    fn new(tag: &str) -> Home {
        let d = std::env::temp_dir().join(format!(
            "tb-cli-{}-{}-{tag}",
            std::process::id(),
            SEQ.fetch_add(1, Ordering::Relaxed)
        ));
        fs::create_dir_all(&d).unwrap();
        Home(d)
    }

    fn bridge(&self) -> PathBuf {
        self.0.join("term").join("bridge")
    }

    fn run(&self, args: &[&str]) -> Output {
        Command::new(BIN)
            .args(args)
            .env("XDG_CONFIG_HOME", &self.0)
            .output()
            .unwrap()
    }

    /// This node's public key line (making the identity if needed).
    fn key(&self) -> String {
        let o = self.run(&["id"]);
        assert!(o.status.success(), "{}", text(&o.stderr));
        text(&o.stdout).lines().next().unwrap().to_owned()
    }
}

impl Drop for Home {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

fn text(b: &[u8]) -> String {
    String::from_utf8_lossy(b).into_owned()
}

fn mode(p: &Path) -> u32 {
    fs::symlink_metadata(p).unwrap().permissions().mode() & 0o777
}

#[test]
fn id_makes_the_identity_once_private_and_whole() {
    let h = Home::new("id");
    let first = h.run(&["id"]);
    assert!(first.status.success());
    assert!(text(&first.stderr).contains("made this node's identity"));
    let out = text(&first.stdout);
    let mut lines = out.lines();
    let key = lines.next().unwrap();
    assert!(
        key.starts_with("x25519:") && key.len() == "x25519:".len() + 43,
        "{key}"
    );
    assert!(lines.next().unwrap().starts_with("SHA256:"));
    assert_eq!(mode(&h.bridge().join("identity.key")), 0o600);
    assert_eq!(mode(&h.bridge()), 0o700);
    let again = h.run(&["id"]);
    assert_eq!(text(&again.stdout), out, "the same key every time");
    assert!(text(&again.stderr).is_empty(), "made only once");
    let json = text(&h.run(&["id", "--json"]).stdout);
    assert_eq!(
        json.trim(),
        format!(
            "{{\"key\":\"{key}\",\"fingerprint\":\"{}\"}}",
            out.lines().nth(1).unwrap()
        )
    );
}

#[test]
fn an_identity_others_can_read_is_refused_and_kept() {
    let h = Home::new("mode");
    h.key();
    let path = h.bridge().join("identity.key");
    let before = fs::read(&path).unwrap();
    fs::set_permissions(&path, fs::Permissions::from_mode(0o644)).unwrap();
    let o = h.run(&["id"]);
    assert_eq!(o.status.code(), Some(EXIT_ERROR));
    assert!(text(&o.stderr).contains("mode 644"), "{}", text(&o.stderr));
    assert_eq!(fs::read(&path).unwrap(), before, "not remade");
}

#[test]
fn a_broken_or_linked_identity_is_refused_and_kept() {
    let h = Home::new("broken");
    h.key();
    let path = h.bridge().join("identity.key");
    fs::write(&path, "x25519-private:not-base64\n").unwrap();
    let o = h.run(&["id"]);
    assert_eq!(o.status.code(), Some(EXIT_ERROR));
    assert_eq!(
        fs::read_to_string(&path).unwrap(),
        "x25519-private:not-base64\n"
    );

    let h = Home::new("link");
    h.key();
    let path = h.bridge().join("identity.key");
    let real = h.bridge().join("real.key");
    fs::rename(&path, &real).unwrap();
    symlink(&real, &path).unwrap();
    let o = h.run(&["id"]);
    assert_eq!(o.status.code(), Some(EXIT_ERROR));
    assert!(
        text(&o.stderr).contains("not a regular file"),
        "{}",
        text(&o.stderr)
    );
}

#[test]
fn a_bridge_dir_others_can_write_is_refused() {
    let h = Home::new("dir");
    h.key();
    fs::set_permissions(h.bridge(), fs::Permissions::from_mode(0o777)).unwrap();
    let o = h.run(&["id"]);
    assert_eq!(o.status.code(), Some(EXIT_ERROR));
    assert!(text(&o.stderr).contains("chmod 700"), "{}", text(&o.stderr));
}

#[test]
fn many_termbridges_at_once_end_with_one_identity() {
    let h = Home::new("race");
    let kids: Vec<_> = (0..8)
        .map(|_| {
            Command::new(BIN)
                .arg("id")
                .env("XDG_CONFIG_HOME", &h.0)
                .stdout(std::process::Stdio::piped())
                .stderr(std::process::Stdio::piped())
                .spawn()
                .unwrap()
        })
        .collect();
    let outs: Vec<String> = kids
        .into_iter()
        .map(|k| {
            let o = k.wait_with_output().unwrap();
            assert!(o.status.success(), "{}", text(&o.stderr));
            text(&o.stdout)
        })
        .collect();
    assert!(
        outs.iter().all(|o| *o == outs[0]),
        "every one saw the one key: {outs:?}"
    );
    let leftovers: Vec<_> = fs::read_dir(h.bridge())
        .unwrap()
        .filter_map(|e| e.ok())
        .map(|e| e.file_name().to_string_lossy().into_owned())
        .filter(|n| n.contains(".tmp."))
        .collect();
    assert!(
        leftovers.is_empty(),
        "no temporary file left: {leftovers:?}"
    );
}

#[test]
fn peers_are_pinned_listed_replaced_and_forgotten() {
    let (h, a, b) = (Home::new("peer"), Home::new("a"), Home::new("b"));
    let (ka, kb) = (a.key(), b.key());
    let o = h.run(&["peer", "add", "server", &ka]);
    assert!(o.status.success(), "{}", text(&o.stderr));
    assert!(text(&o.stdout).starts_with("pinned server SHA256:"));
    let pin = h.bridge().join("peers").join("server.pub");
    assert_eq!(mode(&pin), 0o600);
    assert_eq!(mode(&h.bridge().join("peers")), 0o700);
    assert_eq!(fs::read_to_string(&pin).unwrap(), format!("{ka}\n"));

    let o = h.run(&["peer", "add", "server", &ka]);
    assert!(o.status.success() && text(&o.stdout).contains("already"));
    let o = h.run(&["peer", "add", "server", &kb]);
    assert_eq!(o.status.code(), Some(EXIT_ERROR));
    assert!(text(&o.stderr).contains("--replace"), "{}", text(&o.stderr));
    assert_eq!(
        fs::read_to_string(&pin).unwrap(),
        format!("{ka}\n"),
        "unchanged"
    );
    let o = h.run(&["peer", "add", "other", &ka]);
    assert_eq!(o.status.code(), Some(EXIT_ERROR), "one key, one name");
    let own = h.key();
    let o = h.run(&["peer", "add", "me", &own]);
    assert_eq!(
        o.status.code(),
        Some(EXIT_ERROR),
        "never this node's own key"
    );
    let o = h.run(&["peer", "add", "server", "x25519:short"]);
    assert_eq!(o.status.code(), Some(EXIT_USAGE));

    assert!(
        h.run(&["peer", "add", "server", &kb, "--replace"])
            .status
            .success()
    );
    assert_eq!(fs::read_to_string(&pin).unwrap(), format!("{kb}\n"));
    assert!(h.run(&["peer", "add", "ci", &ka]).status.success());

    let ls = text(&h.run(&["peer", "ls"]).stdout);
    let names: Vec<&str> = ls.lines().map(|l| l.split('\t').next().unwrap()).collect();
    assert_eq!(names, ["ci", "server"], "sorted: {ls}");
    let json = text(&h.run(&["peer", "ls", "--json"]).stdout);
    assert!(json.starts_with("[{\"name\":\"ci\",\"key\":\""), "{json}");

    assert!(h.run(&["peer", "rm", "server"]).status.success());
    assert!(!pin.exists());
    assert_eq!(
        h.run(&["peer", "rm", "server"]).status.code(),
        Some(EXIT_ERROR)
    );
}

#[test]
fn a_pin_others_can_change_is_shown_and_blocks_new_pins() {
    let (h, a, b) = (Home::new("badpin"), Home::new("a2"), Home::new("b2"));
    assert!(h.run(&["peer", "add", "server", &a.key()]).status.success());
    let pin = h.bridge().join("peers").join("server.pub");
    fs::set_permissions(&pin, fs::Permissions::from_mode(0o666)).unwrap();
    let ls = h.run(&["peer", "ls"]);
    assert_eq!(ls.status.code(), Some(EXIT_ERROR));
    assert!(
        text(&ls.stdout).contains("server\terror:"),
        "{}",
        text(&ls.stdout)
    );
    let add = h.run(&["peer", "add", "ci", &b.key()]);
    assert_eq!(add.status.code(), Some(EXIT_ERROR));
    assert!(
        text(&add.stderr).contains("\"server\""),
        "{}",
        text(&add.stderr)
    );
}

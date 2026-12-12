//! `termbridge adapter test` (docs/SPEC.md §4.7; spec doc tab "termbridge
//! riset", decision 12; law R6): whether a command can carry a link, with
//! no cryptography and no core.
//!
//! The tester runs the adapter and writes `termbridge 1 probe\n` then
//! `PING <nonce>\n`. The `termbridge accept` the adapter reaches answers
//! `termbridge 1 probe\n` then `PONG <nonce>\n` and exits. Four things must
//! hold, each reported: the adapter's stdout carries nothing before the
//! preamble (no login banner), the preamble is this version's, the PONG
//! answers the PING, and the adapter then ends its stdout and exits 0.

use std::fs::File;
use std::io::{Read, Write};
use std::os::fd::OwnedFd;
use std::process::Child;
use std::time::{Duration, Instant};

use rustix::event::{PollFd, PollFlags, Timespec, poll};
use termbridge_auth::{Mode, PeerPreamble, PreambleError, PreambleReader, preamble};

const PING: &str = "PING";
const PONG: &str = "PONG";
const LINE_MAX: usize = 64;
const READ_CHUNK: usize = 4096;
/// How long each step of `adapter test` may take, unless --timeout.
pub const STEP_TIMEOUT: Duration = Duration::from_secs(30);

/// Bytes from f by deadline; empty at its end, Err past the deadline.
fn read_some(f: &mut File, deadline: Instant) -> Result<Vec<u8>, ()> {
    loop {
        let left = deadline.saturating_duration_since(Instant::now());
        if left.is_zero() {
            return Err(());
        }
        let ts = Timespec {
            tv_sec: left.as_secs() as _,
            tv_nsec: left.subsec_nanos() as _,
        };
        let mut fds = [PollFd::new(&*f, PollFlags::IN)];
        match poll(&mut fds, Some(&ts)) {
            Ok(0) | Err(rustix::io::Errno::INTR) => continue,
            Ok(_) => {}
            Err(_) => return Err(()),
        }
        let mut buf = vec![0u8; READ_CHUNK];
        match f.read(&mut buf) {
            Ok(n) => {
                buf.truncate(n);
                return Ok(buf);
            }
            Err(e) if e.kind() == std::io::ErrorKind::Interrupted => {}
            Err(_) => return Err(()),
        }
    }
}

/// One line from have + f by deadline, without its newline; what came after
/// it stays in have.
fn read_line(f: &mut File, have: &mut Vec<u8>, deadline: Instant) -> Result<String, String> {
    loop {
        if let Some(nl) = have.iter().position(|&b| b == b'\n') {
            let line = String::from_utf8_lossy(&have[..nl]).into_owned();
            have.drain(..=nl);
            return Ok(line);
        }
        if have.len() > LINE_MAX {
            return Err("a line longer than a probe line".into());
        }
        match read_some(f, deadline) {
            Ok(b) if b.is_empty() => return Err("the pipe ended".into()),
            Ok(b) => have.extend_from_slice(&b),
            Err(()) => return Err("nothing came in time".into()),
        }
    }
}

/// The dialer's preamble from f by deadline, in whatever mode it asks for
/// (`accept` answers in that mode).
pub fn read_preamble(f: &mut File, deadline: Instant) -> Result<(Mode, PeerPreamble), String> {
    let mut reader = PreambleReader::default();
    loop {
        match read_some(f, deadline) {
            Ok(b) if b.is_empty() => return Err("the pipe ended before a preamble".into()),
            Ok(b) => {
                if let Some(x) = reader.feed_any(&b).map_err(|e| e.to_string())? {
                    return Ok(x);
                }
            }
            Err(()) => return Err("no preamble in time".into()),
        }
    }
}

/// `accept`'s side, once the dialer's probe preamble is read: answer it and
/// the PING, then end.
pub fn answer(
    rest: Vec<u8>,
    mut input: File,
    mut output: File,
    deadline: Instant,
) -> Result<(), String> {
    output
        .write_all(&preamble(Mode::Probe))
        .map_err(|e| e.to_string())?;
    let mut have = rest;
    let line = read_line(&mut input, &mut have, deadline)?;
    let nonce = line
        .strip_prefix(PING)
        .map(str::trim)
        .filter(|n| !n.is_empty())
        .ok_or_else(|| format!("expected {PING} <nonce>, got {line:?}"))?;
    writeln!(output, "{PONG} {nonce}")
        .and_then(|()| output.flush())
        .map_err(|e| e.to_string())
}

/// The outcome of one check.
struct Step {
    name: &'static str,
    result: Result<String, String>,
}

/// `adapter test`: runs argv as an adapter and reports each check on out;
/// true when all four hold.
pub fn test(argv: &[String], step: Duration, out: &mut dyn Write) -> Result<bool, String> {
    let (mut adapter, to_peer, from_peer) = crate::adapter::spawn(argv)
        .map_err(|e| format!("cannot run the adapter {:?}: {e}", argv[0]))?;
    let mut to_peer = File::from(OwnedFd::from(to_peer));
    let mut from_peer = File::from(OwnedFd::from(from_peer));
    let mut nonce = [0u8; 8];
    getrandom::fill(&mut nonce).map_err(|e| format!("no random bytes: {e}"))?;
    let nonce: String = nonce.iter().map(|b| format!("{b:02x}")).collect();
    let _ = to_peer.write_all(&preamble(Mode::Probe));
    let _ = writeln!(to_peer, "{PING} {nonce}");
    let _ = to_peer.flush();

    let mut steps = Vec::new();
    let mut reader = PreambleReader::default();
    let deadline = Instant::now() + step;
    let got = loop {
        match read_some(&mut from_peer, deadline) {
            Ok(b) if b.is_empty() => {
                break Err(Err(
                    "the adapter's stdout ended before a preamble".to_owned()
                ));
            }
            Ok(b) => match reader.feed_any(&b) {
                Ok(Some(x)) => break Ok(x),
                Ok(None) => {}
                Err(e) => break Err(Ok(e)),
            },
            Err(()) => break Err(Err("no preamble in time".to_owned())),
        }
    };
    match got {
        Err(Ok(PreambleError::NotClean(seen))) => steps.push(Step {
            name: "stdout clean",
            result: Err(format!(
                "the adapter's stdout began with {:?} (a banner or a log line: nothing may come before termbridge's bytes)",
                String::from_utf8_lossy(&seen)
            )),
        }),
        Err(Ok(e)) => {
            steps.push(Step { name: "stdout clean", result: Ok("nothing before the preamble".into()) });
            steps.push(Step { name: "preamble", result: Err(e.to_string()) });
        }
        Err(Err(why)) => steps.push(Step { name: "stdout clean", result: Err(why) }),
        Ok((mode, peer)) => {
            steps.push(Step { name: "stdout clean", result: Ok("nothing before the preamble".into()) });
            if mode != Mode::Probe {
                steps.push(Step {
                    name: "preamble",
                    result: Err(format!("the far end answered in mode {:?}, not probe", mode.word())),
                });
            } else {
                steps.push(Step {
                    name: "preamble",
                    result: Ok(String::from_utf8_lossy(&peer.line).trim().to_owned()),
                });
                let mut have = peer.rest;
                let deadline = Instant::now() + step;
                let pong = match read_line(&mut from_peer, &mut have, deadline) {
                    Ok(l) if l == format!("{PONG} {nonce}") => Ok(format!("{PONG} answered {PING}")),
                    Ok(l) => Err(format!("expected {PONG} {nonce}, got {l:?}")),
                    Err(e) => Err(format!("no {PONG}: {e}")),
                };
                let ponged = pong.is_ok();
                steps.push(Step { name: "PONG", result: pong });
                if ponged {
                    steps.push(Step { name: "clean shutdown", result: shutdown(&mut from_peer, have, adapter.child_mut(), step) });
                }
            }
        }
    }
    drop(to_peer);
    adapter.stop();
    let all = steps.len() == 4 && steps.iter().all(|s| s.result.is_ok());
    for s in &steps {
        let _ = match &s.result {
            Ok(what) => writeln!(out, "ok   {}: {what}", s.name),
            Err(why) => writeln!(out, "FAIL {}: {why}", s.name),
        };
    }
    Ok(all)
}

/// After the PONG: nothing more on stdout, then its end, then exit 0.
fn shutdown(
    from_peer: &mut File,
    have: Vec<u8>,
    child: &mut Child,
    step: Duration,
) -> Result<String, String> {
    if !have.is_empty() {
        return Err(format!(
            "more came after the PONG: {:?}",
            String::from_utf8_lossy(&have)
        ));
    }
    let deadline = Instant::now() + step;
    match read_some(from_peer, deadline) {
        Ok(b) if b.is_empty() => {}
        Ok(b) => {
            return Err(format!(
                "more came after the PONG: {:?}",
                String::from_utf8_lossy(&b)
            ));
        }
        Err(()) => return Err("the adapter's stdout stayed open after the PONG".into()),
    }
    loop {
        match child.try_wait() {
            Ok(Some(status)) if status.success() => {
                return Ok("stdout ended, the adapter exited 0".into());
            }
            Ok(Some(status)) => return Err(format!("the adapter exited with {status}")),
            Ok(None) if Instant::now() >= deadline => return Err("the adapter did not exit".into()),
            Ok(None) => std::thread::sleep(Duration::from_millis(10)),
            Err(e) => return Err(e.to_string()),
        }
    }
}

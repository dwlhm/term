//! A pairing over a pipe (docs/SPEC.md §4.4; spec doc tab "termbridge
//! riset", decisions 3, 7): preamble in pair mode, Noise XX with no pin
//! (it ends Unverified), then Matrix m.sas.v1 inside the Noise channel. The
//! code and the question go to this side's terminal. The peer's key comes
//! back only when the check is verified both ways: this human said yes, the
//! peer's MAC checked, the peer's DONE came. Everything happens by one
//! deadline ([`PAIR_TIMEOUT`] by default).
//!
//! One stream, nothing else on the pipe: plain blocking steps, each read
//! bounded by the deadline.

use std::fs::File;
use std::io::{Read, Write};
use std::time::{Duration, Instant};

use rustix::event::{PollFd, PollFlags, Timespec, poll};
use termbridge_auth::sas::{Sas, SasError, cancel_message};
use termbridge_auth::{
    Handshake, KEY_LEN, Mode, Outcome, PreambleReader, RecordReader, Role, Step, Transport, Trust,
    fingerprint, preamble, prologue, public_key,
};

use crate::tty;

/// How long a pairing may take, all of it (docs/SPEC.md §4.4).
pub const PAIR_TIMEOUT: Duration = Duration::from_secs(120);
/// After a verified pairing, how long this side's last messages have to
/// reach the peer before the adapter is stopped.
pub const FINISH_GRACE: Duration = Duration::from_secs(5);
const READ_CHUNK: usize = 64 * 1024;

/// The two ends of the pipe.
pub struct Wire {
    pub from_peer: File,
    pub to_peer: File,
}

/// Some bytes from the peer by deadline.
fn read_from(from_peer: &mut File, deadline: Instant) -> Result<Vec<u8>, String> {
    loop {
        let left = deadline.saturating_duration_since(Instant::now());
        if left.is_zero() {
            return Err("the pairing did not finish in time".into());
        }
        let ts = Timespec {
            tv_sec: left.as_secs() as _,
            tv_nsec: left.subsec_nanos() as _,
        };
        let mut fds = [PollFd::new(&*from_peer, PollFlags::IN)];
        match poll(&mut fds, Some(&ts)) {
            Ok(0) | Err(rustix::io::Errno::INTR) => continue,
            Ok(_) => {}
            Err(e) => return Err(format!("poll: {e}")),
        }
        let mut buf = vec![0u8; READ_CHUNK];
        match from_peer.read(&mut buf) {
            Ok(0) => return Err("the peer closed the pipe".into()),
            Ok(n) => {
                buf.truncate(n);
                return Ok(buf);
            }
            Err(e)
                if e.kind() == std::io::ErrorKind::Interrupted
                    || e.kind() == std::io::ErrorKind::WouldBlock => {}
            Err(e) => return Err(format!("the pipe from the peer broke: {e}")),
        }
    }
}

impl Wire {
    fn read_some(&mut self, deadline: Instant) -> Result<Vec<u8>, String> {
        read_from(&mut self.from_peer, deadline)
    }

    fn send(&mut self, bytes: &[u8]) -> Result<(), String> {
        self.to_peer
            .write_all(bytes)
            .and_then(|()| self.to_peer.flush())
            .map_err(|e| format!("the pipe to the peer ended: {e}"))
    }
}

/// The next record's message from the peer.
fn next_message(
    records: &mut RecordReader,
    wire: &mut Wire,
    deadline: Instant,
) -> Result<Vec<u8>, String> {
    loop {
        if let Some(m) = records.next_message().map_err(|e| e.to_string())? {
            return Ok(m);
        }
        records.push(&wire.read_some(deadline)?);
    }
}

/// Pairs as role with this node's identity; peer_name is what the human
/// knows the peer as. The peer's static key once verified.
pub fn run(
    role: Role,
    identity: &[u8; KEY_LEN],
    peer_name: &str,
    wire: &mut Wire,
    deadline: Instant,
) -> Result<[u8; KEY_LEN], String> {
    let own = preamble(Mode::Pair);
    wire.send(&own)?;
    let mut reader = PreambleReader::default();
    let peer = loop {
        let bytes = wire.read_some(deadline)?;
        if let Some(p) = reader.feed(&bytes, Mode::Pair).map_err(|e| e.to_string())? {
            break p;
        }
    };
    let p = match role {
        Role::Dialer => prologue(&own, &peer.line),
        Role::Acceptor => prologue(&peer.line, &own),
    };
    let mut records = RecordReader::default();
    records.push(&peer.rest);
    let (hs, first) =
        Handshake::start(role, identity, &p, Trust::Pair).map_err(|e| e.to_string())?;
    if let Some(rec) = first {
        wire.send(&rec)?;
    }
    let mut hs = Some(hs);
    let unverified = loop {
        let m = next_message(&mut records, wire, deadline)?;
        let h = hs.take().ok_or("a record after the handshake")?;
        let (next, step) = h.read(&m).map_err(|e| e.to_string())?;
        match step {
            Step::Send(rec) => {
                wire.send(&rec)?;
                hs = next;
            }
            Step::Done(rec, outcome) => {
                if let Some(rec) = rec {
                    wire.send(&rec)?;
                }
                match *outcome {
                    Outcome::Unverified(u) => break u,
                    Outcome::Linked(_) => return Err("a pairing linked without a SAS check".into()),
                }
            }
        }
    };
    let mut transport = unverified.transport;
    let peer_key = unverified.key;
    let mut secret = [0u8; KEY_LEN];
    getrandom::fill(&mut secret).map_err(|e| format!("the OS gave no random bytes: {e}"))?;
    let own_key = public_key(identity);
    let mut sas = match role {
        Role::Dialer => {
            let (sas, start) = Sas::alice(secret, own_key, peer_key, &unverified.hash);
            wire.send(&transport.seal(&start).map_err(|e| e.to_string())?)?;
            sas
        }
        Role::Acceptor => Sas::bob(secret, own_key, peer_key, &unverified.hash),
    };
    let mut asked = false;
    while !sas.verified() {
        let step = if let (Some(code), false) = (sas.code(), asked) {
            asked = true;
            let text = format!(
                "Pairing with {peer_name}\n  its key:  {}\n  this key: {}\n  code:     {code}\n",
                fingerprint(&peer_key),
                fingerprint(&own_key)
            );
            let yes = tty::ask(&text, "Does the other screen show the same code?", deadline)?;
            sas.confirm(yes)
        } else {
            let m = next_message(&mut records, wire, deadline)?;
            let plain = transport.open(&m).map_err(|e| e.to_string())?;
            sas.receive(&plain)
        };
        match step {
            Ok(out) => send_all(&mut transport, wire, out)?,
            Err(SasError::Cancel(c)) => {
                let _ = send_all(&mut transport, wire, vec![cancel_message(c)]);
                return Err(SasError::Cancel(c).to_string());
            }
            Err(e @ SasError::Cancelled(_)) => return Err(e.to_string()),
        }
    }
    Ok(peer_key)
}

/// After a verified pairing: this side's last message (its DONE) may still
/// be on its way through the adapter, and the peer is verified only once it
/// arrives. The pipe to the peer ends here; the adapter ends once the peer
/// has finished (it closes its end), by FINISH_GRACE at the latest.
pub fn finish(wire: Wire, deadline: Instant) {
    let Wire {
        mut from_peer,
        to_peer,
    } = wire;
    drop(to_peer);
    let by = deadline.min(Instant::now() + FINISH_GRACE);
    while read_from(&mut from_peer, by).is_ok() {}
}

fn send_all(transport: &mut Transport, wire: &mut Wire, msgs: Vec<Vec<u8>>) -> Result<(), String> {
    for m in msgs {
        wire.send(&transport.seal(&m).map_err(|e| e.to_string())?)?;
    }
    Ok(())
}

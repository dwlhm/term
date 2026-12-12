//! One link: the adapter's pipe from preamble to end (docs/SPEC.md §4.5,
//! §4.6; spec doc "Term core Spec v0", tab "termbridge riset").
//!
//! 1. The dialer writes its preamble, the acceptor answers with its own (in
//!    `accept`, which read the dialer's first); the dialer starts Noise XX.
//! 2. The peer's key must be the pinned one (law R1): until then no stream
//!    exists, no socket is made, no core is reached.
//! 3. Linked: `peers/<name>.sock` in this side's session dir carries this
//!    side's clients to the peer, each connection one stream; each stream
//!    the peer opens is served by `termd bridge-stream <name>`, which keeps
//!    the policy (laws R2, R3). `peers/<name>.ctl` answers `status` and
//!    `unlink` (src/ctl.rs). Once both are bound the pin is read again: a
//!    `peer rm` that ran while the handshake did either finds the control
//!    socket (and unlinks) or is seen here (and the link is refused).
//! 4. The link ends on an orderly GOAWAY both ways, or is lost: the pipe's
//!    end, a frame or record that breaks a rule, a failed decrypt, silence
//!    past the mux's timeout. Either way every stream's local end is closed,
//!    each `termd bridge-stream` gets the end of its input (and SIGKILL past
//!    [`CHILD_GRACE`]), and the socket is removed (law R5); the caller ends
//!    the adapter.
//! 5. SIGTERM, SIGINT, SIGHUP or an `unlink` asks for the orderly end: every stream is
//!    closed (CLOSE GoingAway), a GOAWAY goes out, and the link ends once
//!    the peer has answered, or after [`STOP_DRAIN`]. Before the link is up,
//!    or on a second signal, it ends at once.
//!
//! One thread, one poll. Flow control is end to end: a frame is taken from
//! the mux only while the pipe has room ([`PIPE_HIGH_WATER`]), a local
//! socket is read only while its stream has credit, and credit goes back
//! only for bytes written to the local end.

use std::collections::BTreeMap;
use std::fs::File;
use std::io::{ErrorKind, Read, Write};
use std::os::fd::AsFd;
use std::os::unix::net::UnixStream;
use std::path::PathBuf;
use std::process::{Child, ChildStdin, ChildStdout, Command, Stdio};
use std::time::{Duration, Instant};

use rustix::event::{PollFd, PollFlags, Timespec, poll};
use signal_hook::consts::{SIGHUP, SIGINT, SIGTERM};
use termbridge_auth::{
    Handshake, Mode, Outcome, PeerPreamble, PreambleReader, RecordReader, Role, Step, Transport,
    Trust, preamble, prologue,
};
use termbridge_mux::{CloseReason, Event, GoawayReason, Mux};

use crate::ctl;
use crate::session::{self, CtlSocket, PeerLock, PeerSocket};

/// A handshake not done by then fails the link.
pub const HANDSHAKE_TIMEOUT: Duration = Duration::from_secs(30);
/// How long a `termd bridge-stream` has after its input ends.
pub const CHILD_GRACE: Duration = Duration::from_secs(1);
/// Encrypted bytes that may wait for the pipe before the mux is asked for more.
pub const PIPE_HIGH_WATER: usize = 256 * 1024;
const READ_CHUNK: usize = 64 * 1024;
/// After a stop signal, how long the peer has to answer the GOAWAY.
pub const STOP_DRAIN: Duration = Duration::from_secs(2);
/// The signals that ask for the orderly end.
const STOP_SIGNALS: [i32; 3] = [SIGTERM, SIGINT, SIGHUP];
/// The longest poll wait: the mux's clock advances at least this often.
const TICK: Duration = Duration::from_millis(500);

/// Whether a name is still pinned to a key (reads the store).
pub type PinCheck = Box<dyn Fn(&str, &[u8; termbridge_auth::KEY_LEN]) -> bool>;

/// What a link needs.
pub struct Setup {
    pub role: Role,
    /// This node's static private key.
    pub identity: [u8; termbridge_auth::KEY_LEN],
    pub trust: Trust,
    pub session: PathBuf,
    /// The termd binary that serves inbound streams.
    pub termd: PathBuf,
    /// The peer name's lock, when the name is known before the handshake.
    pub lock: Option<PeerLock>,
    /// The acceptor's: the dialer's preamble, read already (the acceptor
    /// answers in the mode the dialer asked for).
    pub peer_preamble: Option<PeerPreamble>,
    /// Whether the peer's name is still pinned to its key (read from the
    /// store once the link's sockets are bound).
    pub still_pinned: PinCheck,
}

/// How a link ended.
#[derive(Debug, PartialEq, Eq)]
pub enum End {
    /// An orderly GOAWAY, both ways.
    Goaway,
    /// The pipe ended or broke a rule; the text says how.
    Lost(String),
    /// The link never came up (the peer's key, the session dir, ...).
    Refused(String),
}

enum Phase {
    Preamble(PreambleReader),
    Handshake(Option<Box<Handshake>>, RecordReader),
    Open(Box<Open>),
}

struct Open {
    transport: Transport,
    mux: Mux,
    records: RecordReader,
    // Dropped in this order: the control socket, then the socket and its lock.
    ctl: CtlSocket,
    socket: PeerSocket,
    peer: String,
    key: [u8; termbridge_auth::KEY_LEN],
    since: Instant,
    streams: BTreeMap<u32, Stream>,
    ctl_conns: BTreeMap<u32, ctl::Conn>,
    next_ctl: u32,
}

struct Stream {
    local: Local,
    /// Bytes from the peer, for the local end.
    to_local: Vec<u8>,
    /// Bytes from the local end the stream's credit has not taken yet.
    from_local: Vec<u8>,
    /// The local end will send nothing more.
    read_done: bool,
    /// The mux closed the stream (both CLOSEs).
    mux_closed: bool,
}

enum Local {
    /// One of this side's clients, through peers/<name>.sock.
    Client(UnixStream),
    /// `termd bridge-stream <name>` serving a stream the peer opened.
    Child {
        child: Child,
        stdin: Option<ChildStdin>,
        stdout: ChildStdout,
    },
}

#[derive(Clone, Copy)]
enum Key {
    Signal,
    PipeIn,
    PipeOut,
    Listener,
    CtlListener,
    Ctl(u32),
    Client(u32),
    Stdout(u32),
    Stdin(u32),
}

/// A child whose stream is over: it gets until the deadline to exit.
struct Ending(Child, Instant);

/// Runs a link over pipe_in and pipe_out (the adapter's stdout and stdin,
/// or this process's stdin and stdout); diagnostics go to err.
pub fn run(setup: Setup, pipe_in: File, pipe_out: File, err: &mut dyn Write) -> End {
    let (signals, signal_writer) = match UnixStream::pair() {
        Ok(p) => p,
        Err(e) => return End::Refused(format!("no socket pair for signals: {e}")),
    };
    for sig in STOP_SIGNALS {
        let w = match signal_writer.try_clone() {
            Ok(w) => w,
            Err(e) => return End::Refused(format!("signals: {e}")),
        };
        if let Err(e) = signal_hook::low_level::pipe::register(sig, w) {
            return End::Refused(format!("signal {sig}: {e}"));
        }
    }
    let mut link = Link {
        start: Instant::now(),
        signals,
        stop_by: None,
        role: setup.role,
        identity: setup.identity,
        trust: Some(setup.trust),
        session: setup.session,
        termd: setup.termd,
        lock: setup.lock,
        still_pinned: setup.still_pinned,
        pipe_in,
        pipe_out,
        out_buf: Vec::new(),
        phase: Phase::Preamble(PreambleReader::default()),
        ending: Vec::new(),
    };
    if let Err(e) = link.signals.set_nonblocking(true) {
        return End::Refused(format!("signals: {e}"));
    }
    for f in [&link.pipe_in, &link.pipe_out] {
        if let Err(e) = rustix::io::ioctl_fionbio(f, true) {
            return End::Refused(format!("the pipe cannot be made non-blocking: {e}"));
        }
    }
    let end = match setup.peer_preamble {
        // The acceptor answers the preamble it read, then the handshake starts.
        Some(peer) => match link.start_handshake(peer) {
            Ok(()) => link.serve(),
            Err(end) => end,
        },
        None => {
            link.out_buf = preamble(Mode::Link);
            link.serve()
        }
    };
    link.close_all();
    if let End::Lost(why) | End::Refused(why) = &end {
        let _ = writeln!(err, "termbridge: {why}");
    }
    end
}

struct Link {
    start: Instant,
    /// Readable once per stop signal.
    signals: UnixStream,
    /// A stop signal came: the link ends by then at the latest.
    stop_by: Option<Instant>,
    role: Role,
    identity: [u8; termbridge_auth::KEY_LEN],
    trust: Option<Trust>,
    session: PathBuf,
    termd: PathBuf,
    lock: Option<PeerLock>,
    still_pinned: PinCheck,
    pipe_in: File,
    pipe_out: File,
    out_buf: Vec<u8>,
    phase: Phase,
    ending: Vec<Ending>,
}

fn timespec(d: Duration) -> Timespec {
    Timespec {
        tv_sec: d.as_secs() as _,
        tv_nsec: d.subsec_nanos() as _,
    }
}

impl Link {
    fn now_ns(&self) -> u64 {
        self.start.elapsed().as_nanos() as u64
    }

    fn serve(&mut self) -> End {
        loop {
            if let Err(end) = self.pump() {
                return end;
            }
            if let Phase::Open(o) = &self.phase
                && o.mux.is_done()
                && self.out_buf.is_empty()
            {
                return End::Goaway;
            }
            if self.stop_by.is_some_and(|t| Instant::now() >= t) {
                return End::Goaway; // asked to stop; the peer did not finish in time
            }
            let timeout = match &self.phase {
                Phase::Open(_) => TICK,
                _ => match HANDSHAKE_TIMEOUT.checked_sub(self.start.elapsed()) {
                    Some(left) => left.min(TICK),
                    None => return End::Refused("the handshake did not finish in time".into()),
                },
            };
            let ready = match self.poll(timeout) {
                Ok(r) => r,
                Err(e) => return End::Lost(format!("poll: {e}")),
            };
            for (key, flags) in ready {
                if let Err(end) = self.on_ready(key, flags) {
                    return end;
                }
            }
            if let Phase::Open(o) = &mut self.phase {
                let now = self.start.elapsed().as_nanos() as u64;
                if let Err(e) = o.mux.tick(now) {
                    return End::Lost(format!("the link went silent ({e:?})"));
                }
                let now = Instant::now();
                o.ctl_conns.retain(|_, c| !c.expired(now));
            }
            self.reap(false);
        }
    }

    /// Mux events to the streams, mux frames to the pipe while it has room.
    fn pump(&mut self) -> Result<(), End> {
        let Phase::Open(o) = &mut self.phase else {
            return Ok(());
        };
        while let Some(ev) = o.mux.poll_event() {
            match ev {
                Event::Opened(id) => match spawn_bridge_stream(&self.termd, &o.peer) {
                    Ok(local) => {
                        o.streams.insert(id, Stream::new(local));
                    }
                    Err(e) => {
                        eprintln!("termbridge: termd bridge-stream for {}: {e}", o.peer);
                        let _ = o.mux.close(id, CloseReason::Unavailable);
                    }
                },
                Event::Data(id, d) => {
                    if let Some(s) = o.streams.get_mut(&id) {
                        s.to_local.extend_from_slice(&d);
                    }
                }
                Event::Writable(id) => send_pending(&mut o.mux, &mut o.streams, id),
                Event::Closed(id, _) => {
                    if let Some(s) = o.streams.get_mut(&id) {
                        s.mux_closed = true;
                        s.read_done = true;
                        s.from_local.clear();
                    }
                }
                Event::GoingAway(_) => {}
            }
        }
        let done: Vec<u32> = o
            .streams
            .iter()
            .filter(|(_, s)| s.mux_closed && s.to_local.is_empty())
            .map(|(id, _)| *id)
            .collect();
        for id in done {
            if let Some(s) = o.streams.remove(&id) {
                retire(s, &mut self.ending);
            }
        }
        while self.out_buf.len() < PIPE_HIGH_WATER {
            let Some(frame) = o.mux.poll_transmit() else {
                break;
            };
            let rec = o
                .transport
                .seal(&frame)
                .map_err(|e| End::Lost(format!("cannot encrypt: {e}")))?;
            self.out_buf.extend_from_slice(&rec);
        }
        Ok(())
    }

    fn poll(&self, timeout: Duration) -> std::io::Result<Vec<(Key, PollFlags)>> {
        let readable = PollFlags::IN;
        let writable = PollFlags::OUT;
        let mut keys = Vec::new();
        let mut fds = Vec::new();
        keys.push(Key::Signal);
        fds.push(PollFd::new(&self.signals, readable));
        keys.push(Key::PipeIn);
        fds.push(PollFd::new(&self.pipe_in, readable));
        if !self.out_buf.is_empty() {
            keys.push(Key::PipeOut);
            fds.push(PollFd::new(&self.pipe_out, writable));
        }
        if let Phase::Open(o) = &self.phase {
            keys.push(Key::Listener);
            fds.push(PollFd::new(&o.socket.listener, readable));
            if o.ctl_conns.len() < ctl::CONN_MAX {
                keys.push(Key::CtlListener);
                fds.push(PollFd::new(&o.ctl.listener, readable));
            }
            for (&id, c) in &o.ctl_conns {
                keys.push(Key::Ctl(id));
                fds.push(PollFd::new(&c.stream, readable));
            }
            for (&id, s) in &o.streams {
                let want_read = !s.read_done && s.from_local.is_empty();
                let want_write = !s.to_local.is_empty();
                match &s.local {
                    Local::Client(c) => {
                        let mut f = PollFlags::empty();
                        if want_read {
                            f |= readable;
                        }
                        if want_write {
                            f |= writable;
                        }
                        if !f.is_empty() {
                            keys.push(Key::Client(id));
                            fds.push(PollFd::new(c, f));
                        }
                    }
                    Local::Child { stdin, stdout, .. } => {
                        if want_read {
                            keys.push(Key::Stdout(id));
                            fds.push(PollFd::new(stdout, readable));
                        }
                        if let (true, Some(i)) = (want_write, stdin) {
                            keys.push(Key::Stdin(id));
                            fds.push(PollFd::new(i, writable));
                        }
                    }
                }
            }
        }
        match poll(&mut fds, Some(&timespec(timeout))) {
            Ok(_) => {}
            // A signal woke the poll: its byte is on the signal socket next time round.
            Err(rustix::io::Errno::INTR) => return Ok(Vec::new()),
            Err(e) => return Err(e.into()),
        }
        Ok(keys
            .into_iter()
            .zip(fds.iter().map(PollFd::revents))
            .filter(|(_, r)| !r.is_empty())
            .collect())
    }

    fn on_ready(&mut self, key: Key, flags: PollFlags) -> Result<(), End> {
        let ready_in = flags.intersects(PollFlags::IN | PollFlags::HUP | PollFlags::ERR);
        let ready_out = flags.intersects(PollFlags::OUT | PollFlags::HUP | PollFlags::ERR);
        match key {
            Key::Signal => self.on_signal(),
            Key::PipeOut => self.write_pipe(),
            Key::PipeIn => self.read_pipe(),
            Key::Listener => {
                self.accept_clients();
                Ok(())
            }
            Key::CtlListener => {
                self.accept_ctl();
                Ok(())
            }
            Key::Ctl(id) => self.serve_ctl(id),
            Key::Client(id) => {
                if ready_out {
                    self.write_local(id);
                }
                if ready_in {
                    self.read_local(id);
                }
                Ok(())
            }
            Key::Stdout(id) => {
                self.read_local(id);
                Ok(())
            }
            Key::Stdin(id) => {
                self.write_local(id);
                Ok(())
            }
        }
    }

    /// A stop signal: the orderly end once, at once the second time or
    /// before the link is up.
    fn on_signal(&mut self) -> Result<(), End> {
        let mut buf = [0u8; 16];
        loop {
            match self.signals.read(&mut buf) {
                Ok(0) => break,
                Ok(_) => {}
                Err(e)
                    if e.kind() == ErrorKind::WouldBlock || e.kind() == ErrorKind::Interrupted =>
                {
                    break;
                }
                Err(_) => break,
            }
        }
        if self.stop_by.is_some() {
            return Err(End::Lost("stopped at once by a second signal".into()));
        }
        if !matches!(self.phase, Phase::Open(_)) {
            return Err(End::Lost(
                "stopped by a signal before the link was up".into(),
            ));
        }
        self.begin_stop();
        Ok(())
    }

    /// The orderly end: every stream closes, a GOAWAY goes out, and the
    /// peer has STOP_DRAIN to answer. Once.
    fn begin_stop(&mut self) {
        let Phase::Open(o) = &mut self.phase else {
            return;
        };
        if self.stop_by.is_some() {
            return;
        }
        let ids: Vec<u32> = o.streams.keys().copied().collect();
        for id in ids {
            let _ = o.mux.close(id, CloseReason::GoingAway);
        }
        o.mux.goaway(GoawayReason::Normal);
        self.stop_by = Some(Instant::now() + STOP_DRAIN);
    }

    fn accept_ctl(&mut self) {
        let Phase::Open(o) = &mut self.phase else {
            return;
        };
        while o.ctl_conns.len() < ctl::CONN_MAX {
            match o.ctl.listener.accept() {
                Ok((c, _)) => {
                    if c.set_nonblocking(true).is_ok() {
                        o.next_ctl = o.next_ctl.wrapping_add(1);
                        o.ctl_conns.insert(o.next_ctl, ctl::Conn::new(c));
                    }
                }
                Err(e) if e.kind() == ErrorKind::Interrupted => {}
                Err(_) => return, // WouldBlock, or nothing to take
            }
        }
    }

    /// A control connection is readable: answer its request once it is in.
    fn serve_ctl(&mut self, id: u32) -> Result<(), End> {
        let Phase::Open(o) = &mut self.phase else {
            return Ok(());
        };
        let Some(conn) = o.ctl_conns.get_mut(&id) else {
            return Ok(());
        };
        let Some(request) = conn.read() else {
            return Ok(());
        };
        let Some(conn) = o.ctl_conns.remove(&id) else {
            return Ok(());
        };
        match request {
            ctl::Request::Status => {
                let status = ctl::Status {
                    peer: o.peer.clone(),
                    role: match self.role {
                        Role::Dialer => "dialer",
                        Role::Acceptor => "acceptor",
                    },
                    key: termbridge_auth::key_text(&o.key),
                    fingerprint: termbridge_auth::fingerprint(&o.key),
                    pid: std::process::id(),
                    up_s: o.since.elapsed().as_secs(),
                    streams: o.streams.len(),
                    stopping: self.stop_by.is_some(),
                };
                conn.answer(&status.json());
            }
            ctl::Request::Unlink => {
                conn.answer("{\"unlinking\":true}");
                self.begin_stop();
            }
            ctl::Request::Bad(why) => conn.answer(&ctl::error_json(&why)),
        }
        Ok(())
    }

    fn write_pipe(&mut self) -> Result<(), End> {
        match self.pipe_out.write(&self.out_buf) {
            Ok(n) => {
                self.out_buf.drain(..n);
                Ok(())
            }
            Err(e) if e.kind() == ErrorKind::WouldBlock || e.kind() == ErrorKind::Interrupted => {
                Ok(())
            }
            Err(e) => Err(End::Lost(format!("the pipe to the peer ended: {e}"))),
        }
    }

    fn read_pipe(&mut self) -> Result<(), End> {
        let mut buf = vec![0u8; READ_CHUNK];
        let n = match self.pipe_in.read(&mut buf) {
            Ok(0) => return Err(End::Lost("the pipe from the peer ended".into())),
            Ok(n) => n,
            Err(e) if e.kind() == ErrorKind::WouldBlock || e.kind() == ErrorKind::Interrupted => {
                return Ok(());
            }
            Err(e) => return Err(End::Lost(format!("the pipe from the peer broke: {e}"))),
        };
        self.feed(&buf[..n])
    }

    /// Bytes from the pipe, through the phases.
    fn feed(&mut self, bytes: &[u8]) -> Result<(), End> {
        let now = self.now_ns();
        match &mut self.phase {
            Phase::Preamble(reader) => {
                let got = reader
                    .feed(bytes, Mode::Link)
                    .map_err(|e| End::Refused(e.to_string()))?;
                match got {
                    Some(peer) => self.start_handshake(peer),
                    None => Ok(()),
                }
            }
            Phase::Handshake(hs, records) => {
                records.push(bytes);
                while let Some(m) = records
                    .next_message()
                    .map_err(|e| End::Refused(e.to_string()))?
                {
                    let h = hs
                        .take()
                        .ok_or_else(|| End::Refused("a record after the handshake".into()))?;
                    let (next, step) = h.read(&m).map_err(|e| End::Refused(e.to_string()))?;
                    match step {
                        Step::Send(rec) => {
                            self.out_buf.extend_from_slice(&rec);
                            *hs = next.map(Box::new);
                        }
                        Step::Done(rec, outcome) => {
                            if let Some(rec) = rec {
                                self.out_buf.extend_from_slice(&rec);
                            }
                            let rest = std::mem::take(records);
                            return self.linked(*outcome, rest);
                        }
                    }
                }
                Ok(())
            }
            Phase::Open(o) => {
                o.records.push(bytes);
                while let Some(m) = o
                    .records
                    .next_message()
                    .map_err(|e| End::Lost(e.to_string()))?
                {
                    let frame = o
                        .transport
                        .open(&m)
                        .map_err(|e| End::Lost(format!("a record failed to decrypt: {e}")))?;
                    o.mux.receive(&frame, now).map_err(|e| {
                        End::Lost(format!("the peer broke the stream protocol: {e:?}"))
                    })?;
                }
                Ok(())
            }
        }
    }

    /// The peer's preamble is in: this side's goes out if it has not yet
    /// (the acceptor's), and Noise XX starts on the prologue of the two.
    fn start_handshake(&mut self, peer: PeerPreamble) -> Result<(), End> {
        let own = preamble(Mode::Link);
        if self.role == Role::Acceptor {
            self.out_buf.extend_from_slice(&own);
        }
        let p = match self.role {
            Role::Dialer => prologue(&own, &peer.line),
            Role::Acceptor => prologue(&peer.line, &own),
        };
        let trust = self
            .trust
            .take()
            .ok_or_else(|| End::Refused("no trust".into()))?;
        let (hs, first) = Handshake::start(self.role, &self.identity, &p, trust)
            .map_err(|e| End::Refused(e.to_string()))?;
        if let Some(rec) = first {
            self.out_buf.extend_from_slice(&rec);
        }
        self.phase = Phase::Handshake(Some(Box::new(hs)), RecordReader::default());
        self.feed(&peer.rest)
    }

    /// The handshake is over: the pinned peer gets its socket and its mux.
    fn linked(&mut self, outcome: Outcome, rest: RecordReader) -> Result<(), End> {
        let Outcome::Linked(l) = outcome else {
            return Err(End::Refused(
                "the peer was not checked against a pin".into(),
            ));
        };
        let lock = match self.lock.take() {
            Some(lock) => lock,
            None => session::lock(&self.session, &l.peer)
                .map_err(|e| End::Refused(format!("{}: {e}", l.peer)))?,
        };
        let socket = lock.bind().map_err(|e| End::Refused(e.to_string()))?;
        let ctl = socket.bind_ctl().map_err(|e| End::Refused(e.to_string()))?;
        if !(self.still_pinned)(&l.peer, &l.key) {
            return Err(End::Refused(format!(
                "{} is no longer pinned to this key (peer rm or a new pin while the link came up)",
                l.peer
            )));
        }
        let role = match self.role {
            Role::Dialer => termbridge_mux::Role::Dialer,
            Role::Acceptor => termbridge_mux::Role::Acceptor,
        };
        self.phase = Phase::Open(Box::new(Open {
            transport: l.transport,
            mux: Mux::new(role, self.now_ns()),
            records: rest,
            ctl,
            socket,
            peer: l.peer,
            key: l.key,
            since: Instant::now(),
            streams: BTreeMap::new(),
            ctl_conns: BTreeMap::new(),
            next_ctl: 0,
        }));
        Ok(())
    }

    fn accept_clients(&mut self) {
        let Phase::Open(o) = &mut self.phase else {
            return;
        };
        loop {
            let conn = match o.socket.listener.accept() {
                Ok((c, _)) => c,
                Err(e)
                    if e.kind() == ErrorKind::WouldBlock || e.kind() == ErrorKind::Interrupted =>
                {
                    return;
                }
                Err(e) => {
                    eprintln!("termbridge: accepting a client: {e}");
                    return;
                }
            };
            if conn.set_nonblocking(true).is_err() {
                continue;
            }
            // A link going away opens nothing: the client just sees the end.
            if let Ok(id) = o.mux.open() {
                o.streams.insert(id, Stream::new(Local::Client(conn)));
            }
        }
    }

    fn read_local(&mut self, id: u32) {
        let Phase::Open(o) = &mut self.phase else {
            return;
        };
        let Some(s) = o.streams.get_mut(&id) else {
            return;
        };
        let mut buf = vec![0u8; READ_CHUNK];
        let r = match &mut s.local {
            Local::Client(c) => c.read(&mut buf),
            Local::Child { stdout, .. } => stdout.read(&mut buf),
        };
        match r {
            Ok(0) => {
                s.read_done = true;
                let _ = o.mux.close(id, CloseReason::Normal);
            }
            Ok(n) => {
                s.from_local.extend_from_slice(&buf[..n]);
                send_pending(&mut o.mux, &mut o.streams, id);
            }
            Err(e) if e.kind() == ErrorKind::WouldBlock || e.kind() == ErrorKind::Interrupted => {}
            Err(_) => {
                s.read_done = true;
                let _ = o.mux.close(id, CloseReason::Normal);
            }
        }
    }

    fn write_local(&mut self, id: u32) {
        let Phase::Open(o) = &mut self.phase else {
            return;
        };
        let Some(s) = o.streams.get_mut(&id) else {
            return;
        };
        let r = match &mut s.local {
            Local::Client(c) => c.write(&s.to_local),
            Local::Child { stdin: Some(i), .. } => i.write(&s.to_local),
            Local::Child { stdin: None, .. } => Ok(0),
        };
        match r {
            Ok(n) => {
                s.to_local.drain(..n);
                o.mux.consumed(id, n);
            }
            Err(e) if e.kind() == ErrorKind::WouldBlock || e.kind() == ErrorKind::Interrupted => {}
            Err(_) => {
                // The local end is gone: nothing more goes to it.
                s.to_local.clear();
                s.read_done = true;
                let _ = o.mux.close(id, CloseReason::Normal);
            }
        }
    }

    /// Children whose streams ended: reaped when they exit, killed past
    /// their grace (all of them, at once, when force).
    fn reap(&mut self, force: bool) {
        let now = Instant::now();
        self.ending.retain_mut(|Ending(child, deadline)| {
            if let Ok(Some(_)) = child.try_wait() {
                return false;
            }
            if force || now >= *deadline {
                let _ = child.kill();
                let _ = child.wait();
                return false;
            }
            true
        });
    }

    /// The link is over: every stream's local end closes (law R5).
    fn close_all(&mut self) {
        if let Phase::Open(o) = &mut self.phase {
            for (_, s) in std::mem::take(&mut o.streams) {
                retire(s, &mut self.ending);
            }
        }
        // Dropping the phase removes the socket (PeerSocket's drop).
        self.phase = Phase::Preamble(PreambleReader::default());
        let deadline = Instant::now() + CHILD_GRACE;
        while !self.ending.is_empty() && Instant::now() < deadline {
            self.reap(false);
            std::thread::sleep(Duration::from_millis(10));
        }
        self.reap(true);
    }
}

impl Stream {
    fn new(local: Local) -> Stream {
        Stream {
            local,
            to_local: Vec::new(),
            from_local: Vec::new(),
            read_done: false,
            mux_closed: false,
        }
    }
}

/// Sends what the stream's credit allows of its pending local bytes.
fn send_pending(mux: &mut Mux, streams: &mut BTreeMap<u32, Stream>, id: u32) {
    let Some(s) = streams.get_mut(&id) else {
        return;
    };
    if s.from_local.is_empty() {
        return;
    }
    match mux.send(id, &s.from_local) {
        Ok(k) => {
            s.from_local.drain(..k);
        }
        Err(_) => s.from_local.clear(),
    }
}

/// A stream's local end closes: a client's socket now, a child's input now
/// (it ends by itself, or is killed past its grace).
fn retire(s: Stream, ending: &mut Vec<Ending>) {
    if let Local::Child {
        child,
        stdin,
        stdout,
    } = s.local
    {
        drop(stdin);
        drop(stdout);
        ending.push(Ending(child, Instant::now() + CHILD_GRACE));
    }
}

/// `termd bridge-stream <peer>`, its stdin and stdout non-blocking pipes.
fn spawn_bridge_stream(termd: &PathBuf, peer: &str) -> std::io::Result<Local> {
    let mut child = Command::new(termd)
        .arg("bridge-stream")
        .arg(peer)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::inherit())
        .spawn()?;
    let stdin = child
        .stdin
        .take()
        .ok_or_else(|| std::io::Error::other("no stdin"))?;
    let stdout = child
        .stdout
        .take()
        .ok_or_else(|| std::io::Error::other("no stdout"))?;
    rustix::io::ioctl_fionbio(stdin.as_fd(), true)?;
    rustix::io::ioctl_fionbio(stdout.as_fd(), true)?;
    Ok(Local::Child {
        child,
        stdin: Some(stdin),
        stdout,
    })
}

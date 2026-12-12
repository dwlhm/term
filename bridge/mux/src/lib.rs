//! termbridge's stream multiplexer: many session links, both ways, over the
//! one encrypted link between two nodes (docs/SPEC.md §4.6; spec doc "Term
//! core Spec v0", tab "termbridge riset", decisions 4, 6, 8, 9). It does no
//! I/O and reads no clock: the caller hands it each frame it received and
//! the time, and sends the frames it returns.
//!
//! # Frames
//!
//! `[kind u8][stream u32][length u32][payload]`, little-endian, one frame per
//! Noise transport message, so a payload is at most [`MAX_PAYLOAD`] bytes
//! (65535, Noise's message bound, less its 16-byte tag and this 9-byte
//! header). Kinds and their payloads:
//!
//! | kind | stream | payload |
//! |---|---|---|
//! | 1 OPEN | new | empty |
//! | 2 DATA | open | 1..=MAX_PAYLOAD bytes of the stream |
//! | 3 CREDIT | open | u32 increment, at least 1 |
//! | 4 CLOSE | open | u8 [`CloseReason`] |
//! | 5 PING | 0 | 8 opaque bytes |
//! | 6 PONG | 0 | the 8 bytes of the PING it answers |
//! | 7 GOAWAY | 0 | u32 last peer-opened stream processed · u8 [`GoawayReason`] |
//!
//! # Rules
//!
//! - Stream ids: the dialer opens odd ones, the acceptor even ones, each
//!   greater than every id the same side opened before (RFC 9113 §5.1.1:
//!   "Stream identifiers cannot be reused"); 0 carries only PING, PONG and
//!   GOAWAY.
//! - Credit (RFC 4254 §5.2, yamux spec.md): each side may send a stream
//!   [`INITIAL_WINDOW`] bytes, and more as CREDIT arrives; data past the
//!   window is a protocol error. No window spans the whole link.
//! - Close (RFC 4254 §5.3): a CLOSE is answered with a CLOSE unless one was
//!   sent already; a stream is gone once each side has sent one. Data that
//!   arrives on a stream after our CLOSE, before the answer, is dropped.
//!   There is no half-close.
//! - At most [`MAX_INBOUND`] streams the peer opened are open at once; one
//!   more is answered CLOSE [`CloseReason::ResourceLimit`].
//! - GOAWAY (RFC 9113 §6.8): no stream opens after it, in either direction;
//!   the open ones finish, then the link is done ([`Mux::is_done`]).
//! - Keepalive: a PING after [`PING_INTERVAL_NS`] without one outstanding;
//!   nothing received for [`LINK_TIMEOUT_NS`] loses the link.
//! - Anything else is a protocol error: an unknown kind, a payload of the
//!   wrong length or over [`MAX_PAYLOAD`], a frame on a stream that was never
//!   opened or is gone, OPEN on the wrong parity or a used id, a credit of 0
//!   or past 2^32-1, a PONG nobody asked for, trailing bytes, more than
//!   [`REPLY_BACKLOG_MAX`] answers left unsent. The link then
//!   fails: a GOAWAY [`GoawayReason::Protocol`] goes out and nothing more is
//!   read (Noise §13: truncation and termination are the application's).

use std::collections::{BTreeMap, VecDeque};

/// The frame header: kind, stream id, payload length.
pub const HEADER: usize = 9;
/// Noise §3: "All Noise messages are less than or equal to 65535 bytes in
/// length"; a transport message carries a 16-byte tag and one frame.
pub const NOISE_MAX_MESSAGE: usize = 65_535;
/// Noise's AEAD tag on every transport message.
pub const NOISE_TAG: usize = 16;
/// The largest payload a frame carries.
pub const MAX_PAYLOAD: usize = NOISE_MAX_MESSAGE - NOISE_TAG - HEADER;
/// The bytes each side may send a stream before any CREDIT (yamux: 256 KiB).
pub const INITIAL_WINDOW: u32 = 256 * 1024;
/// Streams the peer opened that may be open at once (decision 6).
pub const MAX_INBOUND: usize = 8;
/// A PING goes out this long after the last one was answered.
pub const PING_INTERVAL_NS: u64 = 20 * NS_PER_S;
/// Nothing received for this long: the link is lost.
pub const LINK_TIMEOUT_NS: u64 = 60 * NS_PER_S;
/// Frames the mux sends only because the peer sent something (a PONG, a
/// CLOSE that answers or refuses) that may wait unsent at once. A peer that
/// keeps sending PINGs or opening and closing streams without reading the
/// answers would otherwise grow the queue without end; past this it fails.
pub const REPLY_BACKLOG_MAX: usize = 64;

const NS_PER_S: u64 = 1_000_000_000;
const CONTROL: u32 = 0;
const PING_LEN: usize = 8;
const CREDIT_LEN: usize = 4;
const CLOSE_LEN: usize = 1;
const GOAWAY_LEN: usize = 5;

/// A frame kind.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub enum Kind {
    Open = 1,
    Data = 2,
    Credit = 3,
    Close = 4,
    Ping = 5,
    Pong = 6,
    Goaway = 7,
}

impl Kind {
    fn from_u8(b: u8) -> Option<Kind> {
        Some(match b {
            1 => Kind::Open,
            2 => Kind::Data,
            3 => Kind::Credit,
            4 => Kind::Close,
            5 => Kind::Ping,
            6 => Kind::Pong,
            7 => Kind::Goaway,
            _ => return None,
        })
    }
}

/// Which end of the link this is: the one that ran the adapter, or the one
/// the adapter reached.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Role {
    /// Opens odd stream ids.
    Dialer,
    /// Opens even stream ids.
    Acceptor,
}

/// Why a stream closed.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub enum CloseReason {
    /// The stream's user ended it.
    Normal = 0,
    /// The receiver already has [`MAX_INBOUND`] streams open.
    ResourceLimit = 1,
    /// Opened after a GOAWAY.
    GoingAway = 2,
    /// What the stream leads to is not there (no core to connect to).
    Unavailable = 3,
}

impl CloseReason {
    fn from_u8(b: u8) -> Option<CloseReason> {
        Some(match b {
            0 => CloseReason::Normal,
            1 => CloseReason::ResourceLimit,
            2 => CloseReason::GoingAway,
            3 => CloseReason::Unavailable,
            _ => return None,
        })
    }
}

/// Why a link is going away.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub enum GoawayReason {
    /// An orderly end.
    Normal = 0,
    /// The peer broke a rule of this protocol.
    Protocol = 1,
}

impl GoawayReason {
    fn from_u8(b: u8) -> Option<GoawayReason> {
        Some(match b {
            0 => GoawayReason::Normal,
            1 => GoawayReason::Protocol,
            _ => return None,
        })
    }
}

/// Why the link failed. After one, the mux takes no more frames.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum LinkError {
    /// A frame broke a rule of the protocol; the text names it.
    Protocol(&'static str),
    /// Nothing was received for [`LINK_TIMEOUT_NS`].
    Timeout,
    /// The link failed earlier.
    Failed,
}

/// What the mux tells its user.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Event {
    /// The peer opened a stream.
    Opened(u32),
    /// Bytes of a stream, in order; hand [`Mux::consumed`] their length once
    /// they are delivered, so the peer may send more.
    Data(u32, Vec<u8>),
    /// A stream that had no credit left may send again.
    Writable(u32),
    /// A stream is gone; the reason is the one its closer gave.
    Closed(u32, CloseReason),
    /// The peer sent GOAWAY: no stream opens from now on.
    GoingAway(GoawayReason),
}

/// Why a stream operation was refused.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum StreamError {
    /// No such stream, or it is closing.
    Closed,
    /// A GOAWAY went out or came in.
    GoingAway,
    /// This side has used every stream id of its parity.
    Exhausted,
    /// The link failed.
    Failed,
}

#[derive(Debug)]
struct Stream {
    /// Bytes we may still send.
    send_credit: u32,
    /// Bytes the peer may still send.
    recv_window: u32,
    /// Bytes delivered to the user and not yet credited back.
    uncredited: u32,
    /// We sent CLOSE and wait for the peer's.
    close_sent: bool,
}

impl Stream {
    fn new() -> Stream {
        Stream {
            send_credit: INITIAL_WINDOW,
            recv_window: INITIAL_WINDOW,
            uncredited: 0,
            close_sent: false,
        }
    }
}

/// One side of a link's multiplexer.
#[derive(Debug)]
pub struct Mux {
    role: Role,
    streams: BTreeMap<u32, Stream>,
    /// The highest id this side opened (0: none yet).
    last_local: u32,
    /// The highest id the peer opened (0: none yet).
    last_remote: u32,
    /// Frames to send; true marks one sent only to answer the peer.
    out: VecDeque<(Vec<u8>, bool)>,
    /// How many of `out` are answers.
    replies: usize,
    events: VecDeque<Event>,
    goaway_sent: bool,
    goaway_received: bool,
    failed: bool,
    last_rx_ns: u64,
    last_ping_ns: u64,
    ping_outstanding: Option<[u8; PING_LEN]>,
    ping_seq: u64,
}

impl Mux {
    /// A mux for a link that came up at now_ns.
    pub fn new(role: Role, now_ns: u64) -> Mux {
        Mux {
            role,
            streams: BTreeMap::new(),
            last_local: 0,
            last_remote: 0,
            out: VecDeque::new(),
            replies: 0,
            events: VecDeque::new(),
            goaway_sent: false,
            goaway_received: false,
            failed: false,
            last_rx_ns: now_ns,
            last_ping_ns: now_ns,
            ping_outstanding: None,
            ping_seq: 0,
        }
    }

    /// The next frame to send, if any (each fits one Noise message). Take one
    /// only when the transport can take it: a peer that stops reading then
    /// shows as answers piling up here ([`REPLY_BACKLOG_MAX`]), not as a
    /// buffer growing outside.
    pub fn poll_transmit(&mut self) -> Option<Vec<u8>> {
        let (f, reply) = self.out.pop_front()?;
        if reply {
            self.replies -= 1;
        }
        Some(f)
    }

    /// The next event, if any.
    pub fn poll_event(&mut self) -> Option<Event> {
        self.events.pop_front()
    }

    /// Whether the link is over: it failed, or a GOAWAY went either way and
    /// no stream is left. What [`Mux::poll_transmit`] still holds goes out
    /// before the pipe closes.
    pub fn is_done(&self) -> bool {
        self.failed || ((self.goaway_sent || self.goaway_received) && self.streams.is_empty())
    }

    /// Streams open now (either side's, closing ones included).
    pub fn stream_count(&self) -> usize {
        self.streams.len()
    }

    /// Opens a stream to the peer; data may follow at once.
    pub fn open(&mut self) -> Result<u32, StreamError> {
        if self.failed {
            return Err(StreamError::Failed);
        }
        if self.goaway_sent || self.goaway_received {
            return Err(StreamError::GoingAway);
        }
        let first = match self.role {
            Role::Dialer => 1,
            Role::Acceptor => 2,
        };
        let id = if self.last_local == 0 {
            first
        } else {
            self.last_local
                .checked_add(2)
                .ok_or(StreamError::Exhausted)?
        };
        self.last_local = id;
        self.streams.insert(id, Stream::new());
        self.push(Kind::Open, id, &[]);
        Ok(id)
    }

    /// Sends what the stream's credit allows of data, in frames of at most
    /// [`MAX_PAYLOAD`] bytes; returns how many bytes went. Fewer than asked
    /// means the credit ran out: [`Event::Writable`] says when to go on.
    pub fn send(&mut self, id: u32, data: &[u8]) -> Result<usize, StreamError> {
        if self.failed {
            return Err(StreamError::Failed);
        }
        let s = match self.streams.get_mut(&id) {
            Some(s) if !s.close_sent => s,
            _ => return Err(StreamError::Closed),
        };
        let n = data.len().min(s.send_credit as usize);
        s.send_credit -= n as u32;
        for chunk in data[..n].chunks(MAX_PAYLOAD) {
            self.push(Kind::Data, id, chunk);
        }
        Ok(n)
    }

    /// The user delivered n bytes of the stream: once half a window is owed,
    /// the peer gets it back as CREDIT.
    pub fn consumed(&mut self, id: u32, n: usize) {
        if self.failed {
            return;
        }
        let Some(s) = self.streams.get_mut(&id) else {
            return;
        };
        if s.close_sent {
            return;
        }
        s.uncredited = s.uncredited.saturating_add(n.min(u32::MAX as usize) as u32);
        if s.uncredited >= INITIAL_WINDOW / 2 {
            let inc = s.uncredited;
            s.recv_window = s.recv_window.saturating_add(inc);
            s.uncredited = 0;
            self.push(Kind::Credit, id, &inc.to_le_bytes());
        }
    }

    /// Closes a stream; it is gone once the peer's CLOSE comes.
    pub fn close(&mut self, id: u32, reason: CloseReason) -> Result<(), StreamError> {
        if self.failed {
            return Err(StreamError::Failed);
        }
        match self.streams.get_mut(&id) {
            Some(s) if !s.close_sent => s.close_sent = true,
            _ => return Err(StreamError::Closed),
        }
        self.push(Kind::Close, id, &[reason as u8]);
        Ok(())
    }

    /// Starts an orderly end: no stream opens from now on, the open ones
    /// finish. A second call does nothing.
    pub fn goaway(&mut self, reason: GoawayReason) {
        if self.failed || self.goaway_sent {
            return;
        }
        self.goaway_sent = true;
        self.push_goaway(reason);
    }

    /// Advances the clock: PINGs when one is due, loses the link when nothing
    /// came for [`LINK_TIMEOUT_NS`].
    pub fn tick(&mut self, now_ns: u64) -> Result<(), LinkError> {
        if self.failed {
            return Err(LinkError::Failed);
        }
        if now_ns.saturating_sub(self.last_rx_ns) >= LINK_TIMEOUT_NS {
            self.failed = true;
            return Err(LinkError::Timeout);
        }
        if self.ping_outstanding.is_none()
            && now_ns.saturating_sub(self.last_ping_ns) >= PING_INTERVAL_NS
        {
            self.ping_seq += 1;
            let payload = self.ping_seq.to_le_bytes();
            self.ping_outstanding = Some(payload);
            self.last_ping_ns = now_ns;
            self.push(Kind::Ping, CONTROL, &payload);
        }
        Ok(())
    }

    /// Takes one frame the peer sent (one Noise message's plaintext) at
    /// now_ns. A frame that breaks a rule fails the link: a GOAWAY
    /// [`GoawayReason::Protocol`] is queued and the error comes back.
    pub fn receive(&mut self, frame: &[u8], now_ns: u64) -> Result<(), LinkError> {
        if self.failed {
            return Err(LinkError::Failed);
        }
        match self.take(frame) {
            Ok(()) => {
                self.last_rx_ns = now_ns;
                Ok(())
            }
            Err(why) => {
                self.push_goaway(GoawayReason::Protocol);
                self.failed = true;
                Err(LinkError::Protocol(why))
            }
        }
    }

    fn take(&mut self, frame: &[u8]) -> Result<(), &'static str> {
        if frame.len() < HEADER {
            return Err("a frame shorter than its header");
        }
        let kind = Kind::from_u8(frame[0]).ok_or("an unknown frame kind")?;
        let id = u32::from_le_bytes([frame[1], frame[2], frame[3], frame[4]]);
        let len = u32::from_le_bytes([frame[5], frame[6], frame[7], frame[8]]) as usize;
        if len > MAX_PAYLOAD {
            return Err("a payload over MAX_PAYLOAD");
        }
        if frame.len() != HEADER + len {
            return Err("a frame whose length is not its header's");
        }
        let payload = &frame[HEADER..];
        let control = matches!(kind, Kind::Ping | Kind::Pong | Kind::Goaway);
        if control != (id == CONTROL) {
            return Err("a control frame off stream 0, or a stream frame on it");
        }
        match kind {
            Kind::Open => self.take_open(id, payload),
            Kind::Data => self.take_data(id, payload),
            Kind::Credit => self.take_credit(id, payload),
            Kind::Close => self.take_close(id, payload),
            Kind::Ping => {
                if payload.len() != PING_LEN {
                    return Err("a PING not of 8 bytes");
                }
                self.reply(Kind::Pong, CONTROL, payload)
            }
            Kind::Pong => {
                if payload.len() != PING_LEN {
                    return Err("a PONG not of 8 bytes");
                }
                match self.ping_outstanding {
                    Some(p) if p[..] == payload[..] => {
                        self.ping_outstanding = None;
                        Ok(())
                    }
                    _ => Err("a PONG nobody asked for"),
                }
            }
            Kind::Goaway => {
                if payload.len() != GOAWAY_LEN {
                    return Err("a GOAWAY not of 5 bytes");
                }
                let reason = GoawayReason::from_u8(payload[4]).ok_or("an unknown GOAWAY reason")?;
                if !self.goaway_received {
                    self.goaway_received = true;
                    self.events.push_back(Event::GoingAway(reason));
                }
                Ok(())
            }
        }
    }

    /// Whether id is the peer's parity.
    fn remote_parity(&self, id: u32) -> bool {
        let odd = id % 2 == 1;
        match self.role {
            Role::Dialer => !odd,
            Role::Acceptor => odd,
        }
    }

    /// The live stream id names, or the rule a frame on it breaks.
    fn live(&mut self, id: u32) -> Result<&mut Stream, &'static str> {
        let opened = if self.remote_parity(id) {
            id <= self.last_remote
        } else {
            id <= self.last_local
        };
        if !opened {
            return Err("a frame on a stream that was never opened");
        }
        self.streams
            .get_mut(&id)
            .ok_or("a frame on a stream that is gone")
    }

    fn take_open(&mut self, id: u32, payload: &[u8]) -> Result<(), &'static str> {
        if !payload.is_empty() {
            return Err("an OPEN with a payload");
        }
        if !self.remote_parity(id) || id <= self.last_remote {
            return Err("an OPEN on a stream id the peer may not use");
        }
        if self.goaway_received {
            return Err("an OPEN after the peer's GOAWAY");
        }
        self.last_remote = id;
        let inbound = self
            .streams
            .iter()
            .filter(|(k, s)| self.remote_parity(**k) && !s.close_sent)
            .count();
        let refuse = if self.goaway_sent {
            Some(CloseReason::GoingAway)
        } else if inbound >= MAX_INBOUND {
            Some(CloseReason::ResourceLimit)
        } else {
            None
        };
        let mut s = Stream::new();
        if let Some(reason) = refuse {
            s.close_sent = true;
            self.streams.insert(id, s);
            self.reply(Kind::Close, id, &[reason as u8])?;
        } else {
            self.streams.insert(id, s);
            self.events.push_back(Event::Opened(id));
        }
        Ok(())
    }

    fn take_data(&mut self, id: u32, payload: &[u8]) -> Result<(), &'static str> {
        if payload.is_empty() {
            return Err("an empty DATA");
        }
        let s = self.live(id)?;
        let n = payload.len() as u32;
        if n > s.recv_window {
            return Err("DATA past the stream's window");
        }
        s.recv_window -= n;
        if !s.close_sent {
            self.events.push_back(Event::Data(id, payload.to_vec()));
        }
        Ok(())
    }

    fn take_credit(&mut self, id: u32, payload: &[u8]) -> Result<(), &'static str> {
        if payload.len() != CREDIT_LEN {
            return Err("a CREDIT not of 4 bytes");
        }
        let inc = u32::from_le_bytes([payload[0], payload[1], payload[2], payload[3]]);
        if inc == 0 {
            return Err("a CREDIT of 0");
        }
        let s = self.live(id)?;
        let was_empty = s.send_credit == 0;
        s.send_credit = s
            .send_credit
            .checked_add(inc)
            .ok_or("a CREDIT past 2^32-1")?;
        let closing = s.close_sent;
        if was_empty && !closing {
            self.events.push_back(Event::Writable(id));
        }
        Ok(())
    }

    fn take_close(&mut self, id: u32, payload: &[u8]) -> Result<(), &'static str> {
        if payload.len() != CLOSE_LEN {
            return Err("a CLOSE not of 1 byte");
        }
        let reason = CloseReason::from_u8(payload[0]).ok_or("an unknown CLOSE reason")?;
        let answered = self.live(id)?.close_sent;
        self.streams.remove(&id);
        if !answered {
            self.reply(Kind::Close, id, &[CloseReason::Normal as u8])?;
        }
        self.events.push_back(Event::Closed(id, reason));
        Ok(())
    }

    fn push_goaway(&mut self, reason: GoawayReason) {
        let mut p = [0u8; GOAWAY_LEN];
        p[..4].copy_from_slice(&self.last_remote.to_le_bytes());
        p[4] = reason as u8;
        self.push(Kind::Goaway, CONTROL, &p);
    }

    fn push(&mut self, kind: Kind, id: u32, payload: &[u8]) {
        self.out.push_back((frame(kind, id, payload), false));
    }

    /// Queues an answer to the peer, or the rule it breaks when too many wait.
    fn reply(&mut self, kind: Kind, id: u32, payload: &[u8]) -> Result<(), &'static str> {
        if self.replies >= REPLY_BACKLOG_MAX {
            return Err("more answers waiting than REPLY_BACKLOG_MAX: the peer does not read");
        }
        self.replies += 1;
        self.out.push_back((frame(kind, id, payload), true));
        Ok(())
    }
}

/// A frame's bytes: header and payload (payload at most [`MAX_PAYLOAD`]).
pub fn frame(kind: Kind, id: u32, payload: &[u8]) -> Vec<u8> {
    debug_assert!(payload.len() <= MAX_PAYLOAD);
    let mut f = Vec::with_capacity(HEADER + payload.len());
    f.push(kind as u8);
    f.extend_from_slice(&id.to_le_bytes());
    f.extend_from_slice(&(payload.len() as u32).to_le_bytes());
    f.extend_from_slice(payload);
    f
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Past the last id of its parity a side opens nothing more (RFC 9113
    /// §5.1.1: "Stream identifiers cannot be reused"); the user then ends the
    /// link with a GOAWAY. Walking 2^31 opens through the API would take too
    /// long, so the walk starts at the last id.
    #[test]
    fn ids_run_out_at_the_last_of_the_parity() {
        let mut dialer = Mux::new(Role::Dialer, 0);
        dialer.last_local = u32::MAX - 2;
        assert_eq!(dialer.open(), Ok(u32::MAX));
        assert_eq!(dialer.open(), Err(StreamError::Exhausted));
        let mut acceptor = Mux::new(Role::Acceptor, 0);
        acceptor.last_local = u32::MAX - 1;
        assert_eq!(acceptor.open(), Err(StreamError::Exhausted));
    }
}

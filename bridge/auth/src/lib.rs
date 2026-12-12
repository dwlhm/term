//! termbridge's handshake (spec doc "Term core Spec v0", tab "termbridge
//! riset"): the plain preamble, the length-framed records, Noise XX between
//! two nodes, the pin check of the peer's static key, and Matrix m.sas.v1
//! pairing inside the Noise channel ([`sas`]). It does no I/O: the
//! binary feeds it bytes and sends what it returns.
//!
//! The Noise implementation is snow (audited by Trail of Bits, tracking Noise
//! revision 34); tests/noise_vectors.rs pins it against two reference
//! implementations' vectors.
//!
//! # On the wire
//!
//! 1. Each side writes one line, `termbridge 1 <link|pair|probe>\n`
//!    ([`preamble`]): the dialer at once, the acceptor once it has read the
//!    dialer's, in the mode the dialer asked for ([`PreambleReader::feed_any`]).
//!    A peer's first bytes that are not that line mean its stdout carries
//!    something else (a login banner): the link ends
//!    ([`PreambleError::NotClean`]). Version and mode must match.
//! 2. Then records: `[length u16 big-endian][one Noise message]` (Noise §13:
//!    "applications are recommended to add a 16-bit big-endian length field
//!    prior to each message"; decision 16).
//! 3. The dialer is the Noise initiator. The prologue is the dialer's
//!    preamble line then the acceptor's (Noise §6: both must give identical
//!    prologue data, so a changed preamble fails the handshake; §14
//!    Rollback).
//!
//! # Trust
//!
//! A link checks the peer's static key against its pin as soon as it is
//! known (law R1): the dialer after the second message, before it sends the
//! third, so an unknown acceptor never learns the dialer's identity; the
//! acceptor after the third. A mismatch is [`AuthError::KeyMismatch`] and no
//! [`Linked`] exists. Pairing has no pin yet: its handshake ends in
//! [`Unverified`], which no link may use; the SAS check ([`sas`]) decides
//! whether its key becomes a pin.
//!
//! snow does not refuse low-order X25519 points (its default resolver
//! multiplies any 32 bytes). A peer cannot use one to pass as a pinned key:
//! the `se`/`ss` mixes need the pinned private key or the honest side's
//! fresh ephemeral one.

use std::fmt;

pub mod sas;

/// The one Noise protocol termbridge speaks, for links and pairing alike
/// (decision 1): the XX pattern (both static keys sent, encrypted), X25519,
/// ChaCha20-Poly1305, SHA-256.
pub const NOISE_PROTOCOL: &str = "Noise_XX_25519_ChaChaPoly_SHA256";
/// The preamble's version: both sides must write the same.
pub const PREAMBLE_VERSION: u32 = 1;
/// The longest preamble line taken, newline included.
pub const PREAMBLE_MAX: usize = 64;
/// Noise §3: "All Noise messages are less than or equal to 65535 bytes".
pub const NOISE_MAX_MESSAGE: usize = 65_535;
/// An X25519 key's length.
pub const KEY_LEN: usize = 32;
/// The record length field: u16, big-endian.
pub const RECORD_HEADER: usize = 2;

const PREAMBLE_WORD: &str = "termbridge";

/// What a link is for, named in the preamble.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Mode {
    /// Two pinned nodes carry streams.
    Link,
    /// Two nodes pin each other after a SAS check.
    Pair,
    /// `termbridge adapter test`: preambles only, no cryptography.
    Probe,
}

impl Mode {
    /// The mode's word in a preamble.
    pub fn word(self) -> &'static str {
        match self {
            Mode::Link => "link",
            Mode::Pair => "pair",
            Mode::Probe => "probe",
        }
    }
}

/// This side's preamble line.
pub fn preamble(mode: Mode) -> Vec<u8> {
    format!("{PREAMBLE_WORD} {PREAMBLE_VERSION} {}\n", mode.word()).into_bytes()
}

/// Why the peer's preamble was refused.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum PreambleError {
    /// The peer's first bytes are not a termbridge preamble: its stdout
    /// carries something else. The bytes seen so far come with it.
    NotClean(Vec<u8>),
    /// No newline within [`PREAMBLE_MAX`] bytes.
    TooLong,
    /// Another preamble version.
    Version(String),
    /// Another mode (or none this side knows).
    Mode(String),
}

impl fmt::Display for PreambleError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            PreambleError::NotClean(seen) => write!(
                f,
                "the adapter's stdout is not clean: it began with {:?}",
                String::from_utf8_lossy(seen)
            ),
            PreambleError::TooLong => write!(
                f,
                "the peer's preamble has no newline within {PREAMBLE_MAX} bytes"
            ),
            PreambleError::Version(v) => write!(
                f,
                "the peer speaks preamble version {v:?}, this side {PREAMBLE_VERSION}"
            ),
            PreambleError::Mode(m) => write!(f, "the peer asked for mode {m:?}"),
        }
    }
}

/// Reads the peer's preamble from the first bytes of the pipe.
#[derive(Debug, Default)]
pub struct PreambleReader {
    buf: Vec<u8>,
}

/// The peer's preamble, read whole.
#[derive(Debug, PartialEq, Eq)]
pub struct PeerPreamble {
    /// The line as it came, newline included (it goes into the prologue).
    pub line: Vec<u8>,
    /// The bytes that came after it: the first records.
    pub rest: Vec<u8>,
}

impl PreambleReader {
    /// Takes bytes from the pipe: Ok(None) while the line is not whole.
    /// `want` is this side's mode; the peer's must equal it.
    pub fn feed(
        &mut self,
        bytes: &[u8],
        want: Mode,
    ) -> Result<Option<PeerPreamble>, PreambleError> {
        match self.feed_any(bytes)? {
            Some((mode, p)) if mode == want => Ok(Some(p)),
            Some((mode, _)) => Err(PreambleError::Mode(mode.word().to_owned())),
            None => Ok(None),
        }
    }

    /// Like [`PreambleReader::feed`], for the acceptor, which answers in the
    /// mode the dialer asked for: the peer's mode comes with its preamble.
    pub fn feed_any(
        &mut self,
        bytes: &[u8],
    ) -> Result<Option<(Mode, PeerPreamble)>, PreambleError> {
        self.buf.extend_from_slice(bytes);
        let prefix = PREAMBLE_WORD.as_bytes();
        let n = self.buf.len().min(prefix.len());
        if self.buf[..n] != prefix[..n] {
            return Err(PreambleError::NotClean(
                self.buf[..self.buf.len().min(PREAMBLE_MAX)].to_vec(),
            ));
        }
        let Some(nl) = self.buf.iter().position(|&b| b == b'\n') else {
            if self.buf.len() >= PREAMBLE_MAX {
                return Err(PreambleError::TooLong);
            }
            return Ok(None);
        };
        if nl + 1 > PREAMBLE_MAX {
            return Err(PreambleError::TooLong);
        }
        let line = self.buf[..=nl].to_vec();
        let text = String::from_utf8_lossy(&line[..nl]).into_owned();
        let mut words = text.split(' ');
        if words.next() != Some(PREAMBLE_WORD) {
            return Err(PreambleError::NotClean(line));
        }
        let version = words.next().unwrap_or("");
        if version != PREAMBLE_VERSION.to_string() {
            return Err(PreambleError::Version(version.to_owned()));
        }
        let word = words.next().unwrap_or("");
        let mode = [Mode::Link, Mode::Pair, Mode::Probe]
            .into_iter()
            .find(|m| m.word() == word);
        let Some(mode) = mode.filter(|_| words.next().is_none()) else {
            return Err(PreambleError::Mode(
                text[PREAMBLE_WORD.len()..].trim().to_owned(),
            ));
        };
        let rest = self.buf[nl + 1..].to_vec();
        self.buf.clear();
        Ok(Some((mode, PeerPreamble { line, rest })))
    }
}

/// One Noise message framed as a record.
pub fn record(message: &[u8]) -> Vec<u8> {
    debug_assert!(!message.is_empty() && message.len() <= NOISE_MAX_MESSAGE);
    let mut r = Vec::with_capacity(RECORD_HEADER + message.len());
    r.extend_from_slice(&(message.len() as u16).to_be_bytes());
    r.extend_from_slice(message);
    r
}

/// Splits the pipe's bytes into records.
#[derive(Debug, Default)]
pub struct RecordReader {
    buf: Vec<u8>,
}

impl RecordReader {
    /// Takes bytes from the pipe.
    pub fn push(&mut self, bytes: &[u8]) {
        self.buf.extend_from_slice(bytes);
    }

    /// The next whole record's message, Ok(None) until one is whole; a
    /// record of length 0 is refused (no Noise message is empty).
    pub fn next_message(&mut self) -> Result<Option<Vec<u8>>, AuthError> {
        if self.buf.len() < RECORD_HEADER {
            return Ok(None);
        }
        let n = u16::from_be_bytes([self.buf[0], self.buf[1]]) as usize;
        if n == 0 {
            return Err(AuthError::EmptyRecord);
        }
        if self.buf.len() < RECORD_HEADER + n {
            return Ok(None);
        }
        let m = self.buf[RECORD_HEADER..RECORD_HEADER + n].to_vec();
        self.buf.drain(..RECORD_HEADER + n);
        Ok(Some(m))
    }
}

/// A pinned peer: the name it has here and its static public key.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Pin {
    pub name: String,
    pub key: [u8; KEY_LEN],
}

/// What the peer's static key must be.
#[derive(Clone, Debug)]
pub enum Trust {
    /// `termbridge link <name>`, `accept --peer <name>`: exactly this pin.
    Pin(Pin),
    /// `accept` without `--peer`: any of these, the key naming the peer. Two
    /// pins with one key are refused when the handshake starts.
    AnyPin(Vec<Pin>),
    /// Pairing: no pin yet; the handshake ends [`Unverified`].
    Pair,
}

/// Why a handshake failed.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum AuthError {
    /// The peer's static key is not the pinned one (law R1). Its key comes
    /// with it, for the message.
    KeyMismatch([u8; KEY_LEN]),
    /// Two pins with one key: which peer it is would be a guess.
    AmbiguousPins,
    /// A record of length 0.
    EmptyRecord,
    /// Noise refused a message or a key; the text is snow's.
    Noise(String),
}

impl fmt::Display for AuthError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            AuthError::KeyMismatch(k) => write!(
                f,
                "Key_Mismatch: the peer's key {} is not the pinned one",
                hex(k)
            ),
            AuthError::AmbiguousPins => write!(f, "two pinned peers have the same key"),
            AuthError::EmptyRecord => write!(f, "a record of length 0"),
            AuthError::Noise(e) => write!(f, "noise: {e}"),
        }
    }
}

fn noise(e: snow::Error) -> AuthError {
    AuthError::Noise(e.to_string())
}

fn hex(k: &[u8]) -> String {
    k.iter().map(|b| format!("{b:02x}")).collect()
}

/// How a static public key is written for humans and in pin files:
/// `x25519:` and its unpadded base64 (the key ID m.sas.v1 uses too).
pub const KEY_TEXT_PREFIX: &str = "x25519:";

/// The public key of a static private key (RFC 7748 X25519).
pub fn public_key(private: &[u8; KEY_LEN]) -> [u8; KEY_LEN] {
    x25519_dalek::PublicKey::from(&x25519_dalek::StaticSecret::from(*private)).to_bytes()
}

/// A public key as text: `x25519:<unpadded base64>`.
pub fn key_text(key: &[u8; KEY_LEN]) -> String {
    format!("{KEY_TEXT_PREFIX}{}", sas::b64(key))
}

/// The key a `x25519:<unpadded base64>` text names, if it names one.
pub fn parse_key_text(text: &str) -> Option<[u8; KEY_LEN]> {
    use base64::Engine;
    let b = text.strip_prefix(KEY_TEXT_PREFIX)?;
    base64::engine::general_purpose::STANDARD_NO_PAD
        .decode(b)
        .ok()?
        .try_into()
        .ok()
}

/// A key's fingerprint for humans, as ssh shows one: `SHA256:` and the
/// unpadded base64 of the key's SHA-256.
pub fn fingerprint(key: &[u8; KEY_LEN]) -> String {
    use sha2::Digest;
    format!("SHA256:{}", sas::b64(&sha2::Sha256::digest(key)))
}

/// Which end of the pipe this is.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Role {
    /// Ran the adapter: the Noise initiator.
    Dialer,
    /// Was reached through it: the Noise responder.
    Acceptor,
}

/// The prologue both sides hash: the dialer's preamble line, then the
/// acceptor's.
pub fn prologue(dialer_line: &[u8], acceptor_line: &[u8]) -> Vec<u8> {
    [dialer_line, acceptor_line].concat()
}

/// A Noise XX handshake under way.
pub struct Handshake {
    hs: snow::HandshakeState,
    trust: Trust,
}

/// What a handshake step gives.
pub enum Step {
    /// Send this record; more comes.
    Send(Vec<u8>),
    /// The handshake is over (and, when Some, send this record first).
    Done(Option<Vec<u8>>, Box<Outcome>),
}

/// How a handshake ended.
pub enum Outcome {
    /// The peer is the pinned one: streams may run.
    Linked(Linked),
    /// Pairing: the peer's key is known but not checked by a human yet.
    Unverified(Unverified),
}

/// A link to a pinned peer: the only thing a stream mux may be built on.
pub struct Linked {
    /// The peer's name here.
    pub peer: String,
    /// The peer's static public key.
    pub key: [u8; KEY_LEN],
    /// Noise's handshake hash h (§11.2: the channel binding).
    pub hash: Vec<u8>,
    pub transport: Transport,
}

/// A pairing channel: encrypted, the peer's key not yet trusted.
pub struct Unverified {
    pub key: [u8; KEY_LEN],
    pub hash: Vec<u8>,
    pub transport: Transport,
}

/// Noise transport messages, as records.
pub struct Transport {
    t: snow::TransportState,
}

impl Transport {
    /// Encrypts one plaintext (at most 65519 bytes) into a record.
    pub fn seal(&mut self, plain: &[u8]) -> Result<Vec<u8>, AuthError> {
        let mut out = vec![0u8; NOISE_MAX_MESSAGE];
        let n = self.t.write_message(plain, &mut out).map_err(noise)?;
        Ok(record(&out[..n]))
    }

    /// Decrypts one record's message. A failure ends the link (Noise §5:
    /// the CipherState is deleted, the session terminated).
    pub fn open(&mut self, message: &[u8]) -> Result<Vec<u8>, AuthError> {
        let mut out = vec![0u8; NOISE_MAX_MESSAGE];
        let n = self.t.read_message(message, &mut out).map_err(noise)?;
        out.truncate(n);
        Ok(out)
    }
}

impl Handshake {
    /// Starts a handshake as role with this node's static private key; the
    /// dialer's first record comes back with it.
    pub fn start(
        role: Role,
        identity: &[u8; KEY_LEN],
        prologue: &[u8],
        trust: Trust,
    ) -> Result<(Handshake, Option<Vec<u8>>), AuthError> {
        if let Trust::AnyPin(pins) = &trust {
            for (i, a) in pins.iter().enumerate() {
                if pins[i + 1..].iter().any(|b| b.key == a.key) {
                    return Err(AuthError::AmbiguousPins);
                }
            }
        }
        let b = snow::Builder::new(NOISE_PROTOCOL.parse().map_err(noise)?)
            .local_private_key(identity)
            .map_err(noise)?
            .prologue(prologue)
            .map_err(noise)?;
        let hs = match role {
            Role::Dialer => b.build_initiator(),
            Role::Acceptor => b.build_responder(),
        }
        .map_err(noise)?;
        let mut h = Handshake { hs, trust };
        let first = match role {
            Role::Dialer => Some(h.write()?),
            Role::Acceptor => None,
        };
        Ok((h, first))
    }

    /// Takes the peer's next handshake message.
    pub fn read(mut self, message: &[u8]) -> Result<(Option<Handshake>, Step), AuthError> {
        let mut payload = vec![0u8; NOISE_MAX_MESSAGE];
        self.hs.read_message(message, &mut payload).map_err(noise)?;
        // The peer's static key arrives with XX's second message (to the
        // dialer) or third (to the acceptor): check it before anything else.
        let checked = match self.hs.get_remote_static() {
            Some(k) => Some(self.check(k)?),
            None => None,
        };
        if self.hs.is_handshake_finished() {
            let outcome = self.finish(checked)?;
            return Ok((None, Step::Done(None, Box::new(outcome))));
        }
        let reply = self.write()?;
        if self.hs.is_handshake_finished() {
            let outcome = self.finish(checked)?;
            return Ok((None, Step::Done(Some(reply), Box::new(outcome))));
        }
        Ok((Some(self), Step::Send(reply)))
    }

    fn write(&mut self) -> Result<Vec<u8>, AuthError> {
        let mut out = vec![0u8; NOISE_MAX_MESSAGE];
        let n = self.hs.write_message(&[], &mut out).map_err(noise)?;
        Ok(record(&out[..n]))
    }

    /// The peer's name when its key passes the trust, or the mismatch.
    fn check(&self, key: &[u8]) -> Result<Option<String>, AuthError> {
        let key: [u8; KEY_LEN] = key
            .try_into()
            .map_err(|_| AuthError::Noise("a static key not of 32 bytes".into()))?;
        match &self.trust {
            Trust::Pin(p) if p.key == key => Ok(Some(p.name.clone())),
            Trust::AnyPin(pins) => pins
                .iter()
                .find(|p| p.key == key)
                .map(|p| Some(p.name.clone()))
                .ok_or(AuthError::KeyMismatch(key)),
            Trust::Pair => Ok(None),
            Trust::Pin(_) => Err(AuthError::KeyMismatch(key)),
        }
    }

    fn finish(self, checked: Option<Option<String>>) -> Result<Outcome, AuthError> {
        let key: [u8; KEY_LEN] = self
            .hs
            .get_remote_static()
            .and_then(|k| k.try_into().ok())
            .ok_or_else(|| AuthError::Noise("no peer static key at the end of XX".into()))?;
        let hash = self.hs.get_handshake_hash().to_vec();
        let transport = Transport {
            t: self.hs.into_transport_mode().map_err(noise)?,
        };
        Ok(match checked.flatten() {
            Some(peer) => Outcome::Linked(Linked {
                peer,
                key,
                hash,
                transport,
            }),
            None => Outcome::Unverified(Unverified {
                key,
                hash,
                transport,
            }),
        })
    }
}

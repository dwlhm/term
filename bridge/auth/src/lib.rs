//! term-bridge's handshake: Noise XX between two nodes and the pin check
//! of the peer's static key. It does no I/O: the binary feeds it messages
//! and sends what it returns.
//!
//! The Noise implementation is snow (audited by Trail of Bits, tracking Noise
//! revision 34); tests/noise_vectors.rs pins it against two reference
//! implementations' vectors.
//!
//! # On the wire
//!
//! Each message comes out as a record, `[length u16 big-endian][one Noise
//! message]` (Noise §13: "applications are recommended to add a 16-bit
//! big-endian length field prior to each message"; decision 16). The binary
//! carries the message after [`RECORD_HEADER`] in OSC 8402 frames
//! (docs/PROTOCOL.md). The dialer is the Noise initiator; the caller gives
//! the prologue, which both sides must give alike (Noise §6), so the binary
//! binds its framing version there.
//!
//! # Trust
//!
//! A link checks the peer's static key against its pin as soon as it is
//! known (law R1): the dialer after the second message, before it sends the
//! third, so an unknown acceptor never learns the dialer's identity; the
//! acceptor after the third. A mismatch is [`AuthError::KeyMismatch`] and no
//! [`Linked`] exists.
//!
//! snow does not refuse low-order X25519 points (its default resolver
//! multiplies any 32 bytes). A peer cannot use one to pass as a pinned key:
//! the `se`/`ss` mixes need the pinned private key or the honest side's
//! fresh ephemeral one.

use std::fmt;

/// The one Noise protocol termbridge speaks (decision 1): the XX pattern (both static keys sent, encrypted), X25519,
/// ChaCha20-Poly1305, SHA-256.
pub const NOISE_PROTOCOL: &str = "Noise_XX_25519_ChaChaPoly_SHA256";
/// Noise §3: "All Noise messages are less than or equal to 65535 bytes".
pub const NOISE_MAX_MESSAGE: usize = 65_535;
/// An X25519 key's length.
pub const KEY_LEN: usize = 32;
/// The record length field: u16, big-endian.
pub const RECORD_HEADER: usize = 2;

/// One Noise message framed as a record.
pub fn record(message: &[u8]) -> Vec<u8> {
    debug_assert!(!message.is_empty() && message.len() <= NOISE_MAX_MESSAGE);
    let mut r = Vec::with_capacity(RECORD_HEADER + message.len());
    r.extend_from_slice(&(message.len() as u16).to_be_bytes());
    r.extend_from_slice(message);
    r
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
    /// `term-bridge link <name>`, `accept --peer <name>`: exactly this pin.
    Pin(Pin),
    /// `accept` without `--peer`: any of these, the key naming the peer. Two
    /// pins with one key are refused when the handshake starts.
    AnyPin(Vec<Pin>),
}

/// Why a handshake failed.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum AuthError {
    /// The peer's static key is not the pinned one (law R1). Its key comes
    /// with it, for the message.
    KeyMismatch([u8; KEY_LEN]),
    /// Two pins with one key: which peer it is would be a guess.
    AmbiguousPins,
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

/// Standard base64 without padding.
pub fn b64(bytes: &[u8]) -> String {
    use base64::Engine;
    base64::engine::general_purpose::STANDARD_NO_PAD.encode(bytes)
}

/// Decodes standard unpadded base64.
pub fn b64_decode(s: &str) -> Option<Vec<u8>> {
    use base64::Engine;
    base64::engine::general_purpose::STANDARD_NO_PAD
        .decode(s)
        .ok()
}

/// How a static public key is written for humans and in pin files:
/// `x25519:` and its unpadded base64.
pub const KEY_TEXT_PREFIX: &str = "x25519:";

/// The public key of a static private key (RFC 7748 X25519).
pub fn public_key(private: &[u8; KEY_LEN]) -> [u8; KEY_LEN] {
    x25519_dalek::PublicKey::from(&x25519_dalek::StaticSecret::from(*private)).to_bytes()
}

/// A public key as text: `x25519:<unpadded base64>`.
pub fn key_text(key: &[u8; KEY_LEN]) -> String {
    format!("{KEY_TEXT_PREFIX}{}", b64(key))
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
    format!("SHA256:{}", b64(&sha2::Sha256::digest(key)))
}

/// Which end of the pipe this is.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Role {
    /// Ran the adapter: the Noise initiator.
    Dialer,
    /// Was reached through it: the Noise responder.
    Acceptor,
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
    Done(Option<Vec<u8>>, Box<Linked>),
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

    /// Decrypts one record's message. On AEAD failure `snow` leaves the
    /// receive nonce unchanged; over in-band OSC 8402 the caller drops
    /// spoofed/corrupt frames without tearing down the PTY or bridge.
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
    fn check(&self, key: &[u8]) -> Result<String, AuthError> {
        let key: [u8; KEY_LEN] = key
            .try_into()
            .map_err(|_| AuthError::Noise("a static key not of 32 bytes".into()))?;
        match &self.trust {
            Trust::Pin(p) if p.key == key => Ok(p.name.clone()),
            Trust::AnyPin(pins) => pins
                .iter()
                .find(|p| p.key == key)
                .map(|p| p.name.clone())
                .ok_or(AuthError::KeyMismatch(key)),
            Trust::Pin(_) => Err(AuthError::KeyMismatch(key)),
        }
    }

    fn finish(self, checked: Option<String>) -> Result<Linked, AuthError> {
        let peer =
            checked.ok_or_else(|| AuthError::Noise("peer was not checked against a pin".into()))?;
        let key: [u8; KEY_LEN] = self
            .hs
            .get_remote_static()
            .and_then(|k| k.try_into().ok())
            .ok_or_else(|| AuthError::Noise("no peer static key at the end of XX".into()))?;
        let hash = self.hs.get_handshake_hash().to_vec();
        let transport = Transport {
            t: self.hs.into_transport_mode().map_err(noise)?,
        };
        Ok(Linked {
            peer,
            key,
            hash,
            transport,
        })
    }
}

//! Matrix m.sas.v1 inside the Noise channel of a pairing (decision 3): the
//! two humans compare a short code, and each node then knows the other's
//! static key is the one the code covered.
//!
//! The protocol is Matrix spec v1.19, client-server API, "Short
//! Authentication String (SAS) verification" (matrix-spec
//! content/client-server-api/modules/end_to_end_encryption.md at 3ae935f;
//! data/event-schemas/schema/m.key.verification.*.yaml): the dialer is Alice,
//! the acceptor Bob.
//!
//! 1. Alice → START: the methods ([`START_CONTENT`]).
//! 2. Bob → ACCEPT: the commitment, "the hash ... of the concatenation of the
//!    device's ephemeral public key (encoded as unpadded base64) and the
//!    canonical JSON representation of the content object of the
//!    m.key.verification.start message".
//! 3. Alice → KEY: her ephemeral X25519 public key.
//! 4. Bob → KEY: his; Alice checks the commitment.
//! 5. Both: ECDH of the ephemeral keys, then 5 bytes of HKDF-SHA256 (no salt,
//!    info as "SAS HKDF calculation") as three numbers 1000..=9191 ("SAS
//!    method: decimal"). The humans compare them.
//! 6. After a match each sends MAC: hkdf-hmac-sha256.v2 of its static key and
//!    of its key id list ("MAC calculation"); each checks the other's.
//! 7. Each sends DONE ("m.key.verification.done").
//!
//! Where Matrix names its own things, termbridge puts its own: the Matrix ID
//! is `termbridge`, a device ID is that node's Noise static key in unpadded
//! base64, a key ID is `x25519:<device ID>`, the transaction ID is the Noise
//! handshake hash h in unpadded base64 (so the code covers this one Noise
//! session, Noise §11.2), START's content is [`START_CONTENT`] instead of
//! JSON, and messages are `[kind u8][payload]` with raw hashes and keys.
//! tests/sas_test.rs checks the HKDF and MAC against vodozemac, the audited
//! implementation Matrix clients use. An ephemeral key whose ECDH is not
//! contributory (a low-order point) is refused, as vodozemac refuses it.
//!
//! The machine does no I/O and reads no clock: the pairing's 120 s and the
//! human's answer belong to the binary.

use base64::Engine;
use base64::engine::general_purpose::STANDARD_NO_PAD as B64;
use hmac::{Hmac, KeyInit, Mac};
use sha2::{Digest, Sha256};
use std::fmt;
use x25519_dalek::{PublicKey, StaticSecret};

use crate::KEY_LEN;

/// START's content: the one key agreement, hash, MAC and SAS method
/// termbridge offers (the names Matrix gives them).
pub const START_CONTENT: &[u8] =
    b"m.sas.v1;curve25519-hkdf-sha256;sha256;hkdf-hmac-sha256.v2;decimal";
/// The Matrix ID every termbridge node takes.
pub const USER: &str = "termbridge";
const HASH_LEN: usize = 32;
const SAS_BYTES: usize = 5;
const DECIMAL_OFFSET: u16 = 1000;

/// A message kind on the SAS channel.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub enum Kind {
    Start = 1,
    Accept = 2,
    Key = 3,
    Mac = 4,
    Cancel = 5,
    Done = 6,
}

/// Why a SAS check ended without a pin (Matrix cancel codes).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub enum Cancel {
    /// m.user: a human said no, or gave up.
    User = 1,
    /// m.unexpected_message: a message out of order.
    UnexpectedMessage = 2,
    /// m.invalid_message: a message that does not parse.
    InvalidMessage = 3,
    /// m.unknown_method: START offered other methods.
    UnknownMethod = 4,
    /// m.mismatched_commitment: Bob's key is not the one he committed to.
    MismatchedCommitment = 5,
    /// m.mismatched_sas: the humans saw different codes.
    MismatchedSas = 6,
    /// m.key_mismatch: a MAC does not match the key.
    KeyMismatch = 7,
}

impl Cancel {
    fn from_u8(b: u8) -> Option<Cancel> {
        Some(match b {
            1 => Cancel::User,
            2 => Cancel::UnexpectedMessage,
            3 => Cancel::InvalidMessage,
            4 => Cancel::UnknownMethod,
            5 => Cancel::MismatchedCommitment,
            6 => Cancel::MismatchedSas,
            7 => Cancel::KeyMismatch,
            _ => return None,
        })
    }

    /// The Matrix name.
    pub fn matrix_code(self) -> &'static str {
        match self {
            Cancel::User => "m.user",
            Cancel::UnexpectedMessage => "m.unexpected_message",
            Cancel::InvalidMessage => "m.invalid_message",
            Cancel::UnknownMethod => "m.unknown_method",
            Cancel::MismatchedCommitment => "m.mismatched_commitment",
            Cancel::MismatchedSas => "m.mismatched_sas",
            Cancel::KeyMismatch => "m.key_mismatch",
        }
    }
}

/// How a SAS check ended badly: by this side (send [`cancel_message`] of it)
/// or by the peer's CANCEL.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SasError {
    /// This side stops; tell the peer with [`cancel_message`].
    Cancel(Cancel),
    /// The peer stopped.
    Cancelled(Cancel),
}

impl fmt::Display for SasError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            SasError::Cancel(c) => write!(f, "pairing cancelled here: {}", c.matrix_code()),
            SasError::Cancelled(c) => {
                write!(f, "the peer cancelled the pairing: {}", c.matrix_code())
            }
        }
    }
}

/// The CANCEL message for c.
pub fn cancel_message(c: Cancel) -> Vec<u8> {
    vec![Kind::Cancel as u8, c as u8]
}

/// The code the humans compare: three numbers, 1000..=9191 each.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Code(pub u16, pub u16, pub u16);

impl fmt::Display for Code {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{}-{}-{}", self.0, self.1, self.2)
    }
}

/// "SAS method: decimal": 13 bits at a time from 5 bytes, plus 1000.
pub fn decimal(b: [u8; SAS_BYTES]) -> Code {
    let b = b.map(u16::from);
    Code(
        ((b[0] << 5) | (b[1] >> 3)) + DECIMAL_OFFSET,
        (((b[1] & 0x7) << 10) | (b[2] << 2) | (b[3] >> 6)) + DECIMAL_OFFSET,
        (((b[3] & 0x3F) << 7) | (b[4] >> 1)) + DECIMAL_OFFSET,
    )
}

/// The code from the shared secret and the SAS info: 5 bytes of HKDF, as
/// decimals.
pub fn sas_code(shared: &[u8], info: &str) -> Code {
    let mut b = [0u8; SAS_BYTES];
    hkdf_expand(shared, info, &mut b);
    decimal(b)
}

/// Unpadded base64, as Matrix encodes keys and hashes in its strings.
pub fn b64(bytes: &[u8]) -> String {
    B64.encode(bytes)
}

/// "SAS HKDF calculation" with curve25519-hkdf-sha256: the info string. The
/// start sender (Alice) comes first.
pub fn sas_info(
    alice_static: &[u8],
    alice_eph: &[u8],
    bob_static: &[u8],
    bob_eph: &[u8],
    h: &[u8],
) -> String {
    format!(
        "MATRIX_KEY_VERIFICATION_SAS|{USER}|{}|{}|{USER}|{}|{}|{}",
        b64(alice_static),
        b64(alice_eph),
        b64(bob_static),
        b64(bob_eph),
        b64(h)
    )
}

/// "MAC calculation" hkdf-hmac-sha256.v2: the info string for a MAC the
/// owner of sender_static sends about item (a key ID, or `KEY_IDS`).
pub fn mac_info(sender_static: &[u8], receiver_static: &[u8], h: &[u8], item: &str) -> String {
    format!(
        "MATRIX_KEY_VERIFICATION_MAC{USER}{}{USER}{}{}{item}",
        b64(sender_static),
        b64(receiver_static),
        b64(h)
    )
}

/// A static key's key ID.
pub fn key_id(static_key: &[u8]) -> String {
    format!("x25519:{}", b64(static_key))
}

/// The item a KEY_IDS MAC covers: the sorted, comma-separated key IDs.
pub const KEY_IDS: &str = "KEY_IDS";

/// The commitment Bob sends: SHA-256 of his ephemeral key in unpadded base64
/// and START's content.
pub fn commitment(bob_eph: &[u8], start_content: &[u8]) -> [u8; HASH_LEN] {
    let mut d = Sha256::new();
    d.update(b64(bob_eph).as_bytes());
    d.update(start_content);
    d.finalize().into()
}

fn hkdf_expand(shared: &[u8], info: &str, out: &mut [u8]) {
    let hk = hkdf::Hkdf::<Sha256>::new(None, shared);
    // HKDF-SHA256 expands to 8160 bytes; callers ask for 5 or 32.
    hk.expand(info.as_bytes(), out)
        .unwrap_or_else(|_| unreachable!("HKDF-SHA256 expands up to 8160 bytes"));
}

/// hkdf-hmac-sha256.v2: HMAC-SHA256 of input under a key HKDF makes from the
/// shared secret and info.
pub fn mac(shared: &[u8], info: &str, input: &str) -> [u8; HASH_LEN] {
    let mut key = [0u8; HASH_LEN];
    hkdf_expand(shared, info, &mut key);
    let mut m = <Hmac<Sha256> as KeyInit>::new_from_slice(&key)
        .unwrap_or_else(|_| unreachable!("HMAC takes any key length"));
    m.update(input.as_bytes());
    m.finalize().into_bytes().into()
}

fn mac_ok(shared: &[u8], info: &str, input: &str, tag: &[u8]) -> bool {
    let mut key = [0u8; HASH_LEN];
    hkdf_expand(shared, info, &mut key);
    let mut m = <Hmac<Sha256> as KeyInit>::new_from_slice(&key)
        .unwrap_or_else(|_| unreachable!("HMAC takes any key length"));
    m.update(input.as_bytes());
    m.verify_slice(tag).is_ok() // constant time
}

#[derive(Debug, PartialEq, Eq)]
enum State {
    /// Alice: START sent.
    AliceSentStart,
    /// Alice: commitment in hand, KEY sent.
    AliceSentKey([u8; HASH_LEN]),
    /// Bob: waits for START.
    BobWaitsStart,
    /// Bob: ACCEPT sent, waits for Alice's KEY.
    BobSentAccept,
    /// Both keys known: the code is shown; MACs and DONEs remain.
    Compare,
    /// Ended (verified, or cancelled).
    Over,
}

/// One side of a SAS check.
pub struct Sas {
    state: State,
    alice: bool,
    secret: Option<StaticSecret>,
    own_eph: [u8; KEY_LEN],
    own_static: [u8; KEY_LEN],
    peer_static: [u8; KEY_LEN],
    h: Vec<u8>,
    shared: Option<[u8; KEY_LEN]>,
    code: Option<Code>,
    confirmed: bool,
    peer_mac: Option<[u8; 2 * HASH_LEN]>,
    peer_mac_ok: bool,
    done_sent: bool,
    peer_done: bool,
}

impl Sas {
    fn new(
        alice: bool,
        ephemeral_secret: [u8; KEY_LEN],
        own_static: [u8; KEY_LEN],
        peer_static: [u8; KEY_LEN],
        h: &[u8],
    ) -> Sas {
        let secret = StaticSecret::from(ephemeral_secret);
        let own_eph = PublicKey::from(&secret).to_bytes();
        Sas {
            state: if alice {
                State::AliceSentStart
            } else {
                State::BobWaitsStart
            },
            alice,
            secret: Some(secret),
            own_eph,
            own_static,
            peer_static,
            h: h.to_vec(),
            shared: None,
            code: None,
            confirmed: false,
            peer_mac: None,
            peer_mac_ok: false,
            done_sent: false,
            peer_done: false,
        }
    }

    /// Alice (the dialer) with a fresh ephemeral secret, the two static keys
    /// and the Noise handshake hash; her START comes back with it.
    pub fn alice(
        ephemeral_secret: [u8; KEY_LEN],
        own_static: [u8; KEY_LEN],
        peer_static: [u8; KEY_LEN],
        h: &[u8],
    ) -> (Sas, Vec<u8>) {
        let start = [&[Kind::Start as u8][..], START_CONTENT].concat();
        (
            Sas::new(true, ephemeral_secret, own_static, peer_static, h),
            start,
        )
    }

    /// Bob (the acceptor), the same way; he speaks when START comes.
    pub fn bob(
        ephemeral_secret: [u8; KEY_LEN],
        own_static: [u8; KEY_LEN],
        peer_static: [u8; KEY_LEN],
        h: &[u8],
    ) -> Sas {
        Sas::new(false, ephemeral_secret, own_static, peer_static, h)
    }

    /// The code to show, once both keys are known.
    pub fn code(&self) -> Option<Code> {
        self.code
    }

    /// Whether the peer's key is verified both ways: this side's human said
    /// the codes match, the peer's MAC checked, the peer sent DONE (so the
    /// peer verified this side too). Only then may the pin be written.
    pub fn verified(&self) -> bool {
        self.confirmed && self.peer_mac_ok && self.peer_done
    }

    /// Takes one message from the peer; returns the messages to send.
    pub fn receive(&mut self, msg: &[u8]) -> Result<Vec<Vec<u8>>, SasError> {
        let r = self.take(msg);
        if r.is_err() {
            self.state = State::Over;
            self.secret = None;
        }
        r
    }

    fn take(&mut self, msg: &[u8]) -> Result<Vec<Vec<u8>>, SasError> {
        let (&kind, body) = msg
            .split_first()
            .ok_or(SasError::Cancel(Cancel::InvalidMessage))?;
        if kind == Kind::Cancel as u8 {
            let c = match body {
                [b] => Cancel::from_u8(*b).ok_or(SasError::Cancel(Cancel::InvalidMessage))?,
                _ => return Err(SasError::Cancel(Cancel::InvalidMessage)),
            };
            return Err(SasError::Cancelled(c));
        }
        let unexpected = SasError::Cancel(Cancel::UnexpectedMessage);
        let invalid = SasError::Cancel(Cancel::InvalidMessage);
        match (&self.state, kind) {
            (State::BobWaitsStart, k) if k == Kind::Start as u8 => {
                if body != START_CONTENT {
                    return Err(SasError::Cancel(Cancel::UnknownMethod));
                }
                self.state = State::BobSentAccept;
                let c = commitment(&self.own_eph, START_CONTENT);
                Ok(vec![[&[Kind::Accept as u8][..], &c].concat()])
            }
            (State::AliceSentStart, k) if k == Kind::Accept as u8 => {
                let c: [u8; HASH_LEN] = body.try_into().map_err(|_| invalid)?;
                self.state = State::AliceSentKey(c);
                Ok(vec![self.key_message()])
            }
            (State::BobSentAccept, k) if k == Kind::Key as u8 => {
                let alice_eph: [u8; KEY_LEN] = body.try_into().map_err(|_| invalid)?;
                self.agree(alice_eph)?;
                Ok(vec![self.key_message()])
            }
            (State::AliceSentKey(c), k) if k == Kind::Key as u8 => {
                let bob_eph: [u8; KEY_LEN] = body.try_into().map_err(|_| invalid)?;
                if commitment(&bob_eph, START_CONTENT) != *c {
                    return Err(SasError::Cancel(Cancel::MismatchedCommitment));
                }
                self.agree(bob_eph)?;
                Ok(vec![])
            }
            (State::Compare, k) if k == Kind::Mac as u8 => {
                if self.peer_mac.is_some() {
                    return Err(unexpected);
                }
                let tag: [u8; 2 * HASH_LEN] = body.try_into().map_err(|_| invalid)?;
                self.peer_mac = Some(tag);
                self.settle()
            }
            (State::Compare, k) if k == Kind::Done as u8 => {
                if !body.is_empty() {
                    return Err(invalid);
                }
                if !self.peer_mac_ok || self.peer_done {
                    return Err(unexpected);
                }
                self.peer_done = true;
                if self.verified() {
                    self.state = State::Over;
                }
                Ok(vec![])
            }
            _ => Err(unexpected),
        }
    }

    /// The human's answer: whether the codes on both screens match. Yes
    /// sends this side's MAC (and DONE, if the peer's MAC is already in);
    /// no cancels with m.mismatched_sas.
    pub fn confirm(&mut self, matches: bool) -> Result<Vec<Vec<u8>>, SasError> {
        if self.state != State::Compare || self.confirmed {
            return Err(SasError::Cancel(Cancel::UnexpectedMessage));
        }
        if !matches {
            self.state = State::Over;
            return Err(SasError::Cancel(Cancel::MismatchedSas));
        }
        self.confirmed = true;
        let shared = self
            .shared
            .unwrap_or_else(|| unreachable!("Compare has the shared secret"));
        let own_id = key_id(&self.own_static);
        let key_mac = mac(
            &shared,
            &mac_info(&self.own_static, &self.peer_static, &self.h, &own_id),
            &b64(&self.own_static),
        );
        let ids_mac = mac(
            &shared,
            &mac_info(&self.own_static, &self.peer_static, &self.h, KEY_IDS),
            &own_id,
        );
        let mut out = vec![[&[Kind::Mac as u8][..], &key_mac, &ids_mac].concat()];
        out.extend(self.settle()?);
        Ok(out)
    }

    fn key_message(&self) -> Vec<u8> {
        [&[Kind::Key as u8][..], &self.own_eph].concat()
    }

    /// ECDH with the peer's ephemeral key and the code from it.
    fn agree(&mut self, peer_eph: [u8; KEY_LEN]) -> Result<(), SasError> {
        let secret = self
            .secret
            .take()
            .ok_or(SasError::Cancel(Cancel::UnexpectedMessage))?;
        let shared = secret.diffie_hellman(&PublicKey::from(peer_eph));
        if !shared.was_contributory() {
            return Err(SasError::Cancel(Cancel::InvalidMessage));
        }
        let shared = shared.to_bytes();
        let (alice_static, alice_eph, bob_static, bob_eph) = if self.alice {
            (self.own_static, self.own_eph, self.peer_static, peer_eph)
        } else {
            (self.peer_static, peer_eph, self.own_static, self.own_eph)
        };
        self.code = Some(sas_code(
            &shared,
            &sas_info(&alice_static, &alice_eph, &bob_static, &bob_eph, &self.h),
        ));
        self.shared = Some(shared);
        self.state = State::Compare;
        Ok(())
    }

    /// Once this side confirmed and the peer's MAC is in: check it, send
    /// DONE.
    fn settle(&mut self) -> Result<Vec<Vec<u8>>, SasError> {
        let (Some(tag), true) = (self.peer_mac, self.confirmed) else {
            return Ok(vec![]);
        };
        if self.peer_mac_ok {
            return Ok(vec![]);
        }
        let shared = self
            .shared
            .unwrap_or_else(|| unreachable!("Compare has the shared secret"));
        let peer_id = key_id(&self.peer_static);
        let key_ok = mac_ok(
            &shared,
            &mac_info(&self.peer_static, &self.own_static, &self.h, &peer_id),
            &b64(&self.peer_static),
            &tag[..HASH_LEN],
        );
        let ids_ok = mac_ok(
            &shared,
            &mac_info(&self.peer_static, &self.own_static, &self.h, KEY_IDS),
            &peer_id,
            &tag[HASH_LEN..],
        );
        if !(key_ok && ids_ok) {
            return Err(SasError::Cancel(Cancel::KeyMismatch));
        }
        self.peer_mac_ok = true;
        self.done_sent = true;
        Ok(vec![vec![Kind::Done as u8]])
    }
}

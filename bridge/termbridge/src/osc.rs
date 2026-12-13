//! Authenticated in-band OSC 8402 framing for `term-bridge` (docs/PROTOCOL.md).
//!
//! Wire format (strictly printable ASCII, ST-terminated `ESC \`, ≤ 4096 B per OSC):
//!   - Announce: `ESC ] 8402 ; 1 ; A ; x25519:<b64> ESC \`
//!   - Noise:    `ESC ] 8402 ; 1 ; N ; <seq> ; <idx> ; <total> ; <b64> ESC \`
//!   - Mux:      `ESC ] 8402 ; 1 ; M ; <seq> ; <idx> ; <total> ; <b64> ESC \`
//!
//! Every malformed, oversized, out-of-order, or corrupt OSC frame is discarded
//! cleanly without tearing down the user's PTY.

use termbridge_auth::{KEY_LEN, NOISE_MAX_MESSAGE, b64, b64_decode, key_text, parse_key_text};

/// Dedicated OSC number for Term's in-band auto-bridge.
pub const OSC_CODE: &str = "8402";
/// Wire version carried in the OSC envelope.
pub const OSC_VERSION: u8 = 1;
/// Hard ceiling on a single OSC sequence (header + base64 + terminator).
pub const MAX_OSC_BYTES: usize = 4096;
/// Maximum raw bytes per chunk: 2970 raw -> 3960 base64 chars, keeping the
/// full OSC sequence well below [`MAX_OSC_BYTES`].
pub const MAX_RAW_CHUNK: usize = 2970;
/// Maximum chunks in one logical message (65 535 / 2970 = 22.06 -> 23; cap 32).
pub const MAX_CHUNKS: usize = 32;
/// Hard ceiling on a reassembled Noise/Mux message.
pub const MAX_MESSAGE_BYTES: usize = NOISE_MAX_MESSAGE;
/// Noise prologue binding the OSC 8402 v1 framing layer.
pub const OSC_PROLOGUE: &[u8] = b"term-bridge-osc-8402-v1";

/// Logical record type carried over chunked OSC 8402 frames.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum RecordKind {
    Noise,
    Mux,
}

impl RecordKind {
    fn tag(self) -> &'static str {
        match self {
            RecordKind::Noise => "N",
            RecordKind::Mux => "M",
        }
    }

    fn parse(s: &str) -> Option<Self> {
        match s {
            "N" => Some(RecordKind::Noise),
            "M" => Some(RecordKind::Mux),
            _ => None,
        }
    }
}

/// A decoded logical OSC 8402 frame.
#[derive(Debug, PartialEq, Eq)]
pub enum OscFrame {
    Announce([u8; KEY_LEN]),
    Noise(Vec<u8>),
    Mux(Vec<u8>),
}

/// Encodes an `ANNOUNCE` envelope carrying this node's X25519 public key.
#[allow(dead_code)]
pub fn encode_announce(pubkey: &[u8; KEY_LEN]) -> Vec<u8> {
    format!("\x1b]{OSC_CODE};{OSC_VERSION};A;{}\x1b\\", key_text(pubkey)).into_bytes()
}

/// Encodes one Noise or Mux record (1..=65535 bytes) into one or more
/// `OSC 8402` sequences, each strictly ≤ [`MAX_OSC_BYTES`].
pub fn encode_record(kind: RecordKind, seq: u32, payload: &[u8]) -> Vec<u8> {
    debug_assert!(!payload.is_empty() && payload.len() <= MAX_MESSAGE_BYTES);
    let total = payload.len().div_ceil(MAX_RAW_CHUNK);
    debug_assert!((1..=MAX_CHUNKS).contains(&total));
    let mut out = Vec::with_capacity(payload.len() * 4 / 3 + total * 40);
    for (idx, chunk) in payload.chunks(MAX_RAW_CHUNK).enumerate() {
        let encoded = b64(chunk);
        let start = out.len();
        out.extend_from_slice(
            format!(
                "\x1b]{OSC_CODE};{OSC_VERSION};{};{seq};{idx};{total};{encoded}\x1b\\",
                kind.tag()
            )
            .as_bytes(),
        );
        debug_assert!(out.len() - start <= MAX_OSC_BYTES);
    }
    out
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum ScanState {
    Ground,
    Esc,
    Osc,
    OscEsc,
}

struct Reassembly {
    kind: RecordKind,
    seq: u32,
    total: usize,
    next_idx: usize,
    buf: Vec<u8>,
}

/// Streaming OSC 8402 decoder with bounded line and reassembly buffers.
pub struct OscDecoder {
    state: ScanState,
    osc_buf: Vec<u8>,
    osc_overflow: bool,
    reasm: Option<Reassembly>,
    dropped: u64,
}

impl Default for OscDecoder {
    fn default() -> Self {
        Self::new()
    }
}

impl OscDecoder {
    pub fn new() -> Self {
        Self {
            state: ScanState::Ground,
            osc_buf: Vec::with_capacity(MAX_OSC_BYTES),
            osc_overflow: false,
            reasm: None,
            dropped: 0,
        }
    }

    /// Number of malformed, oversized, or out-of-order OSC frames dropped.
    #[allow(dead_code)]
    pub fn dropped(&self) -> u64 {
        self.dropped
    }

    /// Feeds arbitrary bytes (including partial reads or interleaved noise)
    /// and returns every complete, valid [`OscFrame`] decoded.
    pub fn feed(&mut self, bytes: &[u8]) -> Vec<OscFrame> {
        let mut frames = Vec::new();
        for &b in bytes {
            match self.state {
                ScanState::Ground => {
                    if b == 0x1b {
                        self.state = ScanState::Esc;
                    }
                }
                ScanState::Esc => {
                    if b == b']' {
                        self.osc_buf.clear();
                        self.osc_overflow = false;
                        self.state = ScanState::Osc;
                    } else if b == 0x1b {
                        self.state = ScanState::Esc;
                    } else {
                        self.state = ScanState::Ground;
                    }
                }
                ScanState::Osc => {
                    if b == 0x07 {
                        self.finish_osc(&mut frames);
                        self.state = ScanState::Ground;
                    } else if b == 0x1b {
                        self.state = ScanState::OscEsc;
                    } else if !self.osc_overflow {
                        // Account for `ESC ]` (2) + `ESC \` (2) = 4 framing bytes.
                        if self.osc_buf.len() + 4 <= MAX_OSC_BYTES {
                            self.osc_buf.push(b);
                        } else {
                            self.osc_overflow = true;
                        }
                    }
                }
                ScanState::OscEsc => {
                    if b == b'\\' {
                        self.finish_osc(&mut frames);
                        self.state = ScanState::Ground;
                    } else if b == b']' {
                        // A new OSC interrupted an unterminated one: drop the old one.
                        if self.osc_buf.starts_with(b"8402;") {
                            self.dropped += 1;
                        }
                        self.osc_buf.clear();
                        self.osc_overflow = false;
                        self.state = ScanState::Osc;
                    } else if b == 0x1b {
                        self.state = ScanState::OscEsc;
                    } else {
                        // Malformed escape inside OSC: abandon sequence.
                        if self.osc_buf.starts_with(b"8402;") {
                            self.dropped += 1;
                        }
                        self.osc_buf.clear();
                        self.osc_overflow = false;
                        self.state = ScanState::Ground;
                    }
                }
            }
        }
        frames
    }

    fn finish_osc(&mut self, out: &mut Vec<OscFrame>) {
        if self.osc_overflow {
            if self.osc_buf.starts_with(b"8402;") {
                self.dropped += 1;
            }
            self.osc_buf.clear();
            self.osc_overflow = false;
            return;
        }
        let Ok(text) = std::str::from_utf8(&self.osc_buf) else {
            if self.osc_buf.starts_with(b"8402;") {
                self.dropped += 1;
            }
            self.osc_buf.clear();
            return;
        };
        let Some(rest) = text.strip_prefix("8402;") else {
            self.osc_buf.clear();
            return;
        };
        let owned = rest.to_owned();
        self.osc_buf.clear();
        match self.parse_and_collect(&owned) {
            ParseOutcome::Frame(frame) => out.push(frame),
            ParseOutcome::Buffered => {}
            ParseOutcome::Dropped => self.dropped += 1,
        }
    }

    fn parse_and_collect(&mut self, payload: &str) -> ParseOutcome {
        let mut parts = payload.split(';');
        let Some(ver) = parts.next().and_then(|s| s.parse::<u8>().ok()) else {
            return ParseOutcome::Dropped;
        };
        if ver != OSC_VERSION {
            return ParseOutcome::Dropped;
        }
        let Some(kind_str) = parts.next() else {
            return ParseOutcome::Dropped;
        };
        if kind_str == "A" {
            let Some(key_str) = parts.next() else {
                return ParseOutcome::Dropped;
            };
            if parts.next().is_some() {
                return ParseOutcome::Dropped;
            }
            return match parse_key_text(key_str) {
                Some(key) => ParseOutcome::Frame(OscFrame::Announce(key)),
                None => ParseOutcome::Dropped,
            };
        }

        let Some(kind) = RecordKind::parse(kind_str) else {
            return ParseOutcome::Dropped;
        };
        let (Some(seq), Some(idx), Some(total), Some(b64_chunk)) = (
            parts.next().and_then(|s| s.parse::<u32>().ok()),
            parts.next().and_then(|s| s.parse::<usize>().ok()),
            parts.next().and_then(|s| s.parse::<usize>().ok()),
            parts.next(),
        ) else {
            return ParseOutcome::Dropped;
        };
        if parts.next().is_some()
            || total == 0
            || total > MAX_CHUNKS
            || idx >= total
            || b64_chunk.is_empty()
        {
            return ParseOutcome::Dropped;
        }
        let Some(raw) = b64_decode(b64_chunk) else {
            return ParseOutcome::Dropped;
        };
        if raw.is_empty() || raw.len() > MAX_RAW_CHUNK {
            return ParseOutcome::Dropped;
        }

        if total == 1 {
            if idx != 0 || raw.len() > MAX_MESSAGE_BYTES {
                return ParseOutcome::Dropped;
            }
            self.reasm = None;
            return ParseOutcome::Frame(match kind {
                RecordKind::Noise => OscFrame::Noise(raw),
                RecordKind::Mux => OscFrame::Mux(raw),
            });
        }

        if idx == 0 {
            let mut buf = Vec::with_capacity((total * MAX_RAW_CHUNK).min(MAX_MESSAGE_BYTES));
            buf.extend_from_slice(&raw);
            self.reasm = Some(Reassembly {
                kind,
                seq,
                total,
                next_idx: 1,
                buf,
            });
            return ParseOutcome::Buffered;
        }

        let Some(r) = self.reasm.as_mut() else {
            return ParseOutcome::Dropped;
        };
        if r.kind != kind || r.seq != seq || r.total != total || r.next_idx != idx {
            self.reasm = None;
            return ParseOutcome::Dropped;
        }
        if r.buf.len() + raw.len() > MAX_MESSAGE_BYTES {
            self.reasm = None;
            return ParseOutcome::Dropped;
        }
        r.buf.extend_from_slice(&raw);
        r.next_idx += 1;
        if r.next_idx == r.total {
            let done = self.reasm.take().unwrap();
            return ParseOutcome::Frame(match done.kind {
                RecordKind::Noise => OscFrame::Noise(done.buf),
                RecordKind::Mux => OscFrame::Mux(done.buf),
            });
        }
        ParseOutcome::Buffered
    }
}

enum ParseOutcome {
    Frame(OscFrame),
    Buffered,
    Dropped,
}

#[cfg(test)]
mod tests {
    use super::*;
    use termbridge_auth::{Handshake, Pin, RECORD_HEADER, Role, Step, Trust, public_key};

    #[test]
    fn round_trip_announce_and_small_records() {
        let key = [0x42u8; KEY_LEN];
        let mut dec = OscDecoder::new();
        let wire = [
            encode_announce(&key),
            encode_record(RecordKind::Noise, 1, b"hello-noise"),
            encode_record(RecordKind::Mux, 2, b"hello-mux"),
        ]
        .concat();
        let frames = dec.feed(&wire);
        assert_eq!(dec.dropped(), 0);
        assert_eq!(
            frames,
            vec![
                OscFrame::Announce(key),
                OscFrame::Noise(b"hello-noise".to_vec()),
                OscFrame::Mux(b"hello-mux".to_vec()),
            ]
        );
    }

    #[test]
    fn chunking_max_mux_payload_65510_and_noise_max_65535() {
        for size in [65_510usize, NOISE_MAX_MESSAGE] {
            let payload: Vec<u8> = (0..size)
                .map(|i| (i.wrapping_mul(31) & 0xff) as u8)
                .collect();
            let wire = encode_record(RecordKind::Mux, 7, &payload);

            // Every individual OSC sequence must be <= MAX_OSC_BYTES (4096) and printable ASCII.
            let mut osc_count = 0usize;
            for part in wire.split(|&b| b == 0x1b).skip(1) {
                if part.starts_with(b"]8402;") {
                    osc_count += 1;
                    // +1 for leading ESC, +2 for trailing ESC \
                    assert!(
                        part.len() + 3 <= MAX_OSC_BYTES,
                        "OSC chunk exceeded 4096 bytes: {}",
                        part.len() + 3
                    );
                    assert!(
                        part.iter().all(|&b| (0x20..=0x7e).contains(&b)),
                        "OSC payload must be strictly printable ASCII"
                    );
                }
            }
            assert!(
                osc_count >= 22,
                "expected >=22 chunks for {size} bytes, got {osc_count}"
            );

            // Byte-by-byte fragmented PTY reads must reassemble identically.
            let mut dec = OscDecoder::new();
            let mut out = Vec::new();
            for chunk in wire.chunks(17) {
                out.extend(dec.feed(chunk));
            }
            assert_eq!(dec.dropped(), 0);
            assert_eq!(out, vec![OscFrame::Mux(payload)]);
        }
    }

    #[test]
    fn corrupt_oversized_and_spoofed_frames_are_dropped_cleanly() {
        let mut dec = OscDecoder::new();
        let mut bad = Vec::new();
        // Wrong version
        bad.extend_from_slice(b"\x1b]8402;99;M;1;0;1;AAAA\x1b\\");
        // Invalid base64
        bad.extend_from_slice(b"\x1b]8402;1;M;1;0;1;!!!not-b64!!!\x1b\\");
        // Oversized single OSC (> 4096 bytes)
        bad.extend_from_slice(b"\x1b]8402;1;M;1;0;1;");
        bad.extend_from_slice(&vec![b'A'; 5000]);
        bad.extend_from_slice(b"\x1b\\");
        // Out-of-order chunk (idx 1 without idx 0)
        bad.extend_from_slice(b"\x1b]8402;1;M;5;1;2;AAAA\x1b\\");
        // Excessive total chunks (> MAX_CHUNKS)
        bad.extend_from_slice(b"\x1b]8402;1;M;6;0;99;AAAA\x1b\\");
        // Unrelated OSC (ignored, not counted as dropped 8402)
        bad.extend_from_slice(b"\x1b]133;A\x07");

        // Followed by a valid frame: decoder must recover cleanly.
        let good = encode_record(RecordKind::Mux, 10, b"valid-after-junk");
        bad.extend_from_slice(&good);

        let frames = dec.feed(&bad);
        assert_eq!(frames, vec![OscFrame::Mux(b"valid-after-junk".to_vec())]);
        assert_eq!(dec.dropped(), 5);
    }

    #[test]
    fn aead_failure_from_spoofed_osc_does_not_corrupt_nonce_and_replay_is_rejected() {
        let da = [0x11u8; KEY_LEN];
        let db = [0x22u8; KEY_LEN];
        let pa = public_key(&da);
        let pb = public_key(&db);

        let (ha, msg1) = Handshake::start(
            Role::Dialer,
            &da,
            OSC_PROLOGUE,
            Trust::Pin(Pin {
                name: "b".into(),
                key: pb,
            }),
        )
        .unwrap();
        let (hb, _) = Handshake::start(
            Role::Acceptor,
            &db,
            OSC_PROLOGUE,
            Trust::Pin(Pin {
                name: "a".into(),
                key: pa,
            }),
        )
        .unwrap();

        let m1 = msg1.unwrap();
        let (hb, Step::Send(m2)) = hb.read(&m1[RECORD_HEADER..]).unwrap() else {
            panic!("expected Send");
        };
        let (_, Step::Done(Some(m3), mut la)) = ha.read(&m2[RECORD_HEADER..]).unwrap() else {
            panic!("expected Done");
        };
        let (_, Step::Done(None, mut lb)) = hb.unwrap().read(&m3[RECORD_HEADER..]).unwrap() else {
            panic!("expected Done");
        };

        // Dialer seals two legitimate frames.
        let f1 = la.transport.seal(b"legit-frame-1").unwrap();
        let f2 = la.transport.seal(b"legit-frame-2").unwrap();

        // Spoofed OSC frame injected before f1 fails AEAD.
        let mut spoofed = f1[RECORD_HEADER..].to_vec();
        spoofed[0] ^= 0xff;
        assert!(lb.transport.open(&spoofed).is_err());

        // Legitimate f1 still decrypts cleanly (nonce was NOT advanced by spoofed frame).
        assert_eq!(
            lb.transport.open(&f1[RECORD_HEADER..]).unwrap(),
            b"legit-frame-1"
        );

        // Replay of f1 is rejected.
        assert!(lb.transport.open(&f1[RECORD_HEADER..]).is_err());

        // Another spoofed frame before f2 is rejected, then f2 still succeeds.
        assert!(
            lb.transport
                .open(b"completely-bogus-ciphertext-1234567890")
                .is_err()
        );
        assert_eq!(
            lb.transport.open(&f2[RECORD_HEADER..]).unwrap(),
            b"legit-frame-2"
        );
    }
}

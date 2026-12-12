//! termbridge's handshake (spec doc "Term core Spec v0", tab "termbridge
//! riset"): Noise XX between two nodes, the pin check of the peer's static
//! key, and Matrix m.sas.v1 pairing inside the Noise channel. It does no I/O:
//! the binary feeds it bytes and sends what it returns.
//!
//! The Noise implementation is snow (audited by Trail of Bits, tracking Noise
//! revision 34); tests/noise_vectors.rs pins it against two reference
//! implementations' vectors. The handshake itself comes in slice R4.

/// The one Noise protocol termbridge speaks, for links and pairing alike
/// (decision 1): the XX pattern (both static keys sent, encrypted), X25519,
/// ChaCha20-Poly1305, SHA-256.
pub const NOISE_PROTOCOL: &str = "Noise_XX_25519_ChaChaPoly_SHA256";

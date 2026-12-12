//! Noise_XX_25519_ChaChaPoly_SHA256, the handshake termbridge links and pairs
//! with, checked against snow, the Noise implementation termbridge uses.
//!
//! The Noise Protocol Framework (https://noiseprotocol.org/noise.html, rev 34,
//! 2018-07-11) defines the pattern (section 7.5 "XX: -> e / <- e, ee, s, es /
//! -> s, se") but ships no vectors, so each case is one vector from a
//! reference implementation's suite, copied as it stands:
//!   cacophony  https://github.com/haskell-cryptography/cacophony
//!              vectors/cacophony.txt at 18b7348 (Unlicense)
//!   snow       https://github.com/mcginty/snow
//!              tests/vectors/snow.txt at d00b360 (Apache-2.0)
//! cacophony's is the independent one: snow passing its own vector alone
//! would prove little. Messages alternate initiator, responder, initiator,
//! ...; the first three are the handshake, the rest transport messages
//! (section 5).

use termbridge_auth::NOISE_PROTOCOL;

const XX_HANDSHAKE_MESSAGES: usize = 3;
/// Noise section 3: "All Noise messages are less than or equal to 65535 bytes".
const NOISE_MAX_MESSAGE: usize = 65535;

struct Message {
    payload: &'static str,
    ciphertext: &'static str,
}

struct Vector {
    source: &'static str,
    prologue: &'static str,
    init_static: &'static str,
    init_ephemeral: &'static str,
    resp_static: &'static str,
    resp_ephemeral: &'static str,
    /// "" when the source has none.
    handshake_hash: &'static str,
    messages: &'static [Message],
}

const CACOPHONY: Vector = Vector {
    source: "cacophony",
    prologue: "4a6f686e2047616c74",
    init_static: "e61ef9919cde45dd5f82166404bd08e38bceb5dfdfded0a34c8df7ed542214d1",
    init_ephemeral: "893e28b9dc6ca8d611ab664754b8ceb7bac5117349a4439a6b0569da977c464a",
    resp_static: "4a3acbfdb163dec651dfa3194dece676d437029c62a408b4c5ea9114246e4893",
    resp_ephemeral: "bbdb4cdbd309f1a1f2e1456967fe288cadd6f712d65dc7b7793d5e63da6b375b",
    handshake_hash: "c8e5f64e846193be2a834104c2a009868d6c9f3bd3c186299888b488b2f1f58e",
    messages: &[
        Message {
            payload: "4c756477696720766f6e204d69736573",
            ciphertext: "ca35def5ae56cec33dc2036731ab14896bc4c75dbb07a61f879f8e3afa4c79444c756477696720766f6e204d69736573",
        },
        Message {
            payload: "4d757272617920526f746862617264",
            ciphertext: "95ebc60d2b1fa672c1f46a8aa265ef51bfe38e7ccb39ec5be34069f14480884381cbad1f276e038c48378ffce2b65285e08d6b68aaa3629a5a8639392490e5b9bd5269c2f1e4f488ed8831161f19b7815528f8982ffe09be9b5c412f8a0db50f8814c7194e83f23dbd8d162c9326ad",
        },
        Message {
            payload: "462e20412e20486179656b",
            ciphertext: "c7195ffacac1307ff99046f219750fc47693e23c3cb08b89c2af808b444850a80ae475b9df0f169ae80a89be0865b57f58c9fea0d4ec82a286427402f113e4b6ae769a1d95941d49b25030",
        },
        Message {
            payload: "4361726c204d656e676572",
            ciphertext: "96763ed773f8e47bb3712f0e29b3060ffc956ffc146cee53d5e1df",
        },
        Message {
            payload: "4a65616e2d426170746973746520536179",
            ciphertext: "3e40f15f6f3a46ae446b253bf8b1d9ffb6ed9b174d272328ff91a7e2e5c79c07f5",
        },
        Message {
            payload: "457567656e2042f6686d20766f6e2042617765726b",
            ciphertext: "eb3f3515110702e047a6c9da4478b6ead94873c11c0f2d710ddb3f09fce024b3a58502ae3f",
        },
    ],
};

const SNOW: Vector = Vector {
    source: "snow",
    prologue: "5468657265206973206e6f20726967687420616e642077726f6e672e2054686572652773206f6e6c792066756e20616e6420626f72696e672e",
    init_static: "7dec208517a3b81a2861d7a71266d5d6dc944c5a8816634a86fe63198a0148ee",
    init_ephemeral: "a32daf21e93c0131495ce1d903181fde81cc46937daaeb990bae7c992709421e",
    resp_static: "4d0aed5098e3b4ef20357e9f686ce66204c792b358da2e475017d6c485304881",
    resp_ephemeral: "4eece0f195d026db035ff987597c429d3ad3bcc2944df37d649528951b2a27c5",
    handshake_hash: "",
    messages: &[
        Message {
            payload: "d03c489139e645d0711a3c9e810d776b46a84912463fafa87b884eebf242dc34",
            ciphertext: "f9fa868ba97ab8a2686deccfaad5a484ee10a5bb85e3d1dce015a84797f92818d03c489139e645d0711a3c9e810d776b46a84912463fafa87b884eebf242dc34",
        },
        Message {
            payload: "d8190a92f7dc0c93dbea9118ba8055751fb7c6590c416ffbd419964132b99a85",
            ciphertext: "8c4e6fdb7d09d501a86f7eca5c234522751706ed409182c05cdf5f827d4dae47b81c6c5f43b025692c24391eefee725c17d8cb0fbe3e4abb8aedf42c4fd2592d4ea48ac08989d6ae8b4adae08b2c34087c808c7aa55a63c02b0fab9e930612336bd43eaea04d3c670a0a146691aa9cc9d357872320dc735dbc48580cffb553db",
        },
        Message {
            payload: "77891b19dcb92ef7c055b672c4a5aa7fdf1c84146b8b303459022729473ce254",
            ciphertext: "933ca6b5ed60df3df66121f0ab49a09e49efa45c613a86a3cecbf4c535cef2f83f72b42837b18e3572f2fdc2b74c331e2368a545cef54bdca081678ab0e9dd5348122459e0c034c851984d88ce610963d43cde6cfe73a67fbd5a63e8bfca96d0",
        },
        Message {
            payload: "d7efdf988072881941db045a42882433817555128fbf5663e56081712ec7d212",
            ciphertext: "54ef0ff0629e1aaa7685a2806ab111cba76b52331f2642276736f415868eacb69ab2577f3bda0cbf72f879685f6ed25f",
        },
        Message {
            payload: "dd7bf01a588bafb52c6cfba952e5d8fe35cc2b3f92b4730ae2474615157345ce",
            ciphertext: "356be70f110306d5c699bb834bb9d58d909e325924dfbec972e406e6f294dc63e1daebefe8a62a334facc8048ab4ad66",
        },
    ],
};

fn unhex(s: &str) -> Vec<u8> {
    assert!(s.len().is_multiple_of(2), "odd hex length: {s}");
    (0..s.len())
        .step_by(2)
        .map(|i| u8::from_str_radix(&s[i..i + 2], 16).unwrap_or_else(|_| panic!("bad hex: {s}")))
        .collect()
}

fn hex(b: &[u8]) -> String {
    b.iter().map(|x| format!("{x:02x}")).collect()
}

/// The two parties' handshake states for v, with the vector's fixed keys.
fn parties(v: &Vector) -> (snow::HandshakeState, snow::HandshakeState) {
    let (prologue, is, ie, rs, re) = (
        unhex(v.prologue),
        unhex(v.init_static),
        unhex(v.init_ephemeral),
        unhex(v.resp_static),
        unhex(v.resp_ephemeral),
    );
    let build = |s: &[u8], e: &[u8], initiator: bool| {
        let b = snow::Builder::new(NOISE_PROTOCOL.parse().expect("the protocol name parses"))
            .local_private_key(s)
            .and_then(|b| b.prologue(&prologue))
            .expect("the vector's keys and prologue are accepted")
            .fixed_ephemeral_key_for_testing_only(e);
        if initiator {
            b.build_initiator()
        } else {
            b.build_responder()
        }
        .expect("the handshake state builds")
    };
    (build(&is, &ie, true), build(&rs, &re, false))
}

/// play runs v between the two parties; flip = Some(i) changes one byte of
/// message i on the wire. Ok(()) when every message matched and read back.
fn play(v: &Vector, flip: Option<usize>, check: bool) -> Result<(), String> {
    let (init, resp) = parties(v);
    let mut hs = [Some(init), Some(resp)];
    let mut ts: [Option<snow::TransportState>; 2] = [None, None];
    let mut wire = vec![0u8; NOISE_MAX_MESSAGE];
    let mut got = vec![0u8; NOISE_MAX_MESSAGE];
    for (i, m) in v.messages.iter().enumerate() {
        let (w, r) = (i % 2, 1 - i % 2);
        let payload = unhex(m.payload);
        let n = if i < XX_HANDSHAKE_MESSAGES {
            hs[w].as_mut().unwrap().write_message(&payload, &mut wire)
        } else {
            ts[w].as_mut().unwrap().write_message(&payload, &mut wire)
        }
        .map_err(|e| format!("{} message {i}: write {e}", v.source))?;
        if check && hex(&wire[..n]) != m.ciphertext {
            return Err(format!("{} message {i}: ciphertext differs", v.source));
        }
        if flip == Some(i) {
            wire[n / 2] ^= 0x01;
        }
        let k = if i < XX_HANDSHAKE_MESSAGES {
            hs[r].as_mut().unwrap().read_message(&wire[..n], &mut got)
        } else {
            ts[r].as_mut().unwrap().read_message(&wire[..n], &mut got)
        }
        .map_err(|e| format!("{} message {i}: read {e}", v.source))?;
        if check && got[..k] != payload[..] {
            return Err(format!("{} message {i}: payload differs", v.source));
        }
        if i == XX_HANDSHAKE_MESSAGES - 1 {
            for p in 0..2 {
                let h = hs[p].take().unwrap();
                // Section 11.2: both parties see the same handshake hash h.
                if check
                    && !v.handshake_hash.is_empty()
                    && hex(h.get_handshake_hash()) != v.handshake_hash
                {
                    return Err(format!("{}: handshake hash differs", v.source));
                }
                ts[p] = Some(
                    h.into_transport_mode()
                        .map_err(|e| format!("{}: split {e}", v.source))?,
                );
            }
        }
    }
    Ok(())
}

#[test]
fn xx_cacophony() {
    play(&CACOPHONY, None, true).unwrap();
}

#[test]
fn xx_snow() {
    play(&SNOW, None, true).unwrap();
}

/// Section 5.1 DecryptWithAd: "If an authentication failure occurs in
/// DECRYPT() then ... an error is signaled to the caller." One flipped byte in
/// any message ends the exchange. The first XX message (-> e) carries no key
/// yet, so its change shows one message later: it went into h, and the next
/// DECRYPT fails.
#[test]
fn xx_flipped_byte_refused() {
    for v in [&CACOPHONY, &SNOW] {
        for i in 0..v.messages.len() {
            assert!(
                play(v, Some(i), false).is_err(),
                "{}: message {i} with a flipped byte was accepted",
                v.source
            );
        }
    }
}

/// Sections 7.5 and 14 (Authentication): after the handshake each side holds
/// the other's static public key, which termbridge compares with its pin (R1).
#[test]
fn xx_peer_identity() {
    let v = &CACOPHONY;
    let (mut init, mut resp) = parties(v);
    let (mut wire, mut got) = (vec![0u8; NOISE_MAX_MESSAGE], vec![0u8; NOISE_MAX_MESSAGE]);
    let n = init.write_message(&[], &mut wire).unwrap();
    resp.read_message(&wire[..n], &mut got).unwrap();
    let n = resp.write_message(&[], &mut wire).unwrap();
    init.read_message(&wire[..n], &mut got).unwrap();
    let n = init.write_message(&[], &mut wire).unwrap();
    resp.read_message(&wire[..n], &mut got).unwrap();
    assert!(init.is_handshake_finished() && resp.is_handshake_finished());
    // X25519 public key of a private key (RFC 7748): the base point times the clamped scalar.
    let public = |private: &str| {
        let key: [u8; 32] = unhex(private).try_into().unwrap();
        curve25519_dalek::montgomery::MontgomeryPoint::mul_base_clamped(key).to_bytes()
    };
    assert_eq!(init.get_remote_static(), Some(&public(v.resp_static)[..]));
    assert_eq!(resp.get_remote_static(), Some(&public(v.init_static)[..]));
}

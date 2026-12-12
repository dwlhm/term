//! termbridge-auth's m.sas.v1 (src/sas.rs): the two sides agree on a code
//! only when no one stands between them, the pin waits for both humans and
//! both MACs, and the HKDF and MAC composition agrees with vodozemac, the
//! audited m.sas.v1 implementation Matrix clients use.

use termbridge_auth::KEY_LEN;
use termbridge_auth::sas::{
    self, Cancel, KEY_IDS, Kind, START_CONTENT, Sas, SasError, b64, cancel_message, key_id, mac,
    mac_info, sas_code, sas_info,
};
use x25519_dalek::{PublicKey, StaticSecret};

const ALICE_STATIC: [u8; KEY_LEN] = [0xA1; KEY_LEN];
const BOB_STATIC: [u8; KEY_LEN] = [0xB2; KEY_LEN];
const ALICE_EPH: [u8; KEY_LEN] = [0x0A; KEY_LEN];
const BOB_EPH: [u8; KEY_LEN] = [0x0B; KEY_LEN];
const MALLORY_EPH: [u8; KEY_LEN] = [0x0C; KEY_LEN];
const H: &[u8] = b"the noise handshake hash, 32 b..";

fn public(secret: [u8; KEY_LEN]) -> [u8; KEY_LEN] {
    PublicKey::from(&StaticSecret::from(secret)).to_bytes()
}

/// Sends each message in msgs to `to`, collecting what it answers.
fn pass(to: &mut Sas, msgs: Vec<Vec<u8>>) -> Result<Vec<Vec<u8>>, SasError> {
    let mut out = Vec::new();
    for m in msgs {
        out.extend(to.receive(&m)?);
    }
    Ok(out)
}

/// Alice and Bob up to the codes: (alice, bob).
fn to_codes() -> (Sas, Sas) {
    let (mut alice, start) = Sas::alice(ALICE_EPH, ALICE_STATIC, BOB_STATIC, H);
    let mut bob = Sas::bob(BOB_EPH, BOB_STATIC, ALICE_STATIC, H);
    let accept = pass(&mut bob, vec![start]).unwrap();
    let key_a = pass(&mut alice, accept).unwrap();
    let key_b = pass(&mut bob, key_a).unwrap();
    assert!(pass(&mut alice, key_b).unwrap().is_empty());
    (alice, bob)
}

#[test]
fn both_sides_show_one_code_and_verify_after_both_humans() {
    let (mut alice, mut bob) = to_codes();
    let code = alice.code().unwrap();
    assert_eq!(bob.code(), Some(code));
    for n in [code.0, code.1, code.2] {
        assert!((1000..=9191).contains(&n), "{code}");
    }
    let mac_a = alice.confirm(true).unwrap();
    assert!(!alice.verified(), "not before the peer's MAC and DONE");
    let from_bob = pass(&mut bob, mac_a).unwrap();
    assert!(from_bob.is_empty(), "Bob's human has not answered yet");
    let mut bob_out = bob.confirm(true).unwrap(); // his MAC, then DONE (Alice's MAC is in)
    assert_eq!(bob_out.len(), 2);
    assert!(!bob.verified(), "not before Alice's DONE");
    let alice_out = pass(&mut alice, std::mem::take(&mut bob_out)).unwrap(); // Alice checks, sends DONE
    assert!(alice.verified());
    assert!(pass(&mut bob, alice_out).unwrap().is_empty());
    assert!(bob.verified());
}

#[test]
fn a_man_in_the_middle_gets_two_codes() {
    // Mallory runs one SAS with Alice (as Bob) and one with Bob (as Alice).
    let (mut alice, start) = Sas::alice(ALICE_EPH, ALICE_STATIC, BOB_STATIC, H);
    let mut m_bob = Sas::bob(MALLORY_EPH, BOB_STATIC, ALICE_STATIC, H);
    let (mut m_alice, m_start) = Sas::alice(MALLORY_EPH, ALICE_STATIC, BOB_STATIC, H);
    let mut bob = Sas::bob(BOB_EPH, BOB_STATIC, ALICE_STATIC, H);
    let a_key = pass(&mut alice, pass(&mut m_bob, vec![start]).unwrap()).unwrap();
    let _ = pass(&mut alice, pass(&mut m_bob, a_key).unwrap()).unwrap();
    let b_accept = pass(&mut bob, vec![m_start]).unwrap();
    let b_key = pass(&mut bob, pass(&mut m_alice, b_accept).unwrap()).unwrap();
    let _ = pass(&mut m_alice, b_key).unwrap();
    assert_ne!(alice.code(), bob.code());
}

#[test]
fn a_key_that_is_not_the_committed_one_is_refused() {
    let (mut alice, start) = Sas::alice(ALICE_EPH, ALICE_STATIC, BOB_STATIC, H);
    let mut bob = Sas::bob(BOB_EPH, BOB_STATIC, ALICE_STATIC, H);
    let accept = pass(&mut bob, vec![start]).unwrap();
    let _key_a = pass(&mut alice, accept).unwrap();
    // Bob's KEY swapped for another key after the commitment
    let other = [&[Kind::Key as u8][..], &public(MALLORY_EPH)].concat();
    assert_eq!(
        alice.receive(&other),
        Err(SasError::Cancel(Cancel::MismatchedCommitment))
    );
}

#[test]
fn a_human_who_sees_another_code_cancels() {
    let (mut alice, _bob) = to_codes();
    assert_eq!(
        alice.confirm(false),
        Err(SasError::Cancel(Cancel::MismatchedSas))
    );
    assert!(!alice.verified());
    assert_eq!(
        alice.confirm(true),
        Err(SasError::Cancel(Cancel::UnexpectedMessage))
    );
}

#[test]
fn a_mac_that_is_not_the_key_is_refused() {
    let (mut alice, mut bob) = to_codes();
    let mut mac_a = alice.confirm(true).unwrap();
    mac_a[0][1] ^= 1;
    bob.confirm(true).unwrap();
    assert_eq!(
        pass(&mut bob, mac_a),
        Err(SasError::Cancel(Cancel::KeyMismatch))
    );
    assert!(!bob.verified());
}

#[test]
fn a_low_order_ephemeral_key_is_refused() {
    let (mut alice, start) = Sas::alice(ALICE_EPH, ALICE_STATIC, BOB_STATIC, H);
    let mut bob = Sas::bob(BOB_EPH, BOB_STATIC, ALICE_STATIC, H);
    let _ = pass(&mut alice, pass(&mut bob, vec![start]).unwrap()).unwrap();
    let zero = [&[Kind::Key as u8][..], &[0u8; KEY_LEN]].concat();
    assert_eq!(
        bob.receive(&zero),
        Err(SasError::Cancel(Cancel::InvalidMessage))
    );
}

#[test]
fn out_of_order_unknown_methods_and_peer_cancels() {
    let mut bob = Sas::bob(BOB_EPH, BOB_STATIC, ALICE_STATIC, H);
    assert_eq!(
        bob.receive(&[Kind::Key as u8; 33]),
        Err(SasError::Cancel(Cancel::UnexpectedMessage))
    );
    let mut bob = Sas::bob(BOB_EPH, BOB_STATIC, ALICE_STATIC, H);
    assert_eq!(
        bob.receive(&[&[Kind::Start as u8][..], b"m.sas.v1;other"].concat()),
        Err(SasError::Cancel(Cancel::UnknownMethod))
    );
    let mut bob = Sas::bob(BOB_EPH, BOB_STATIC, ALICE_STATIC, H);
    assert_eq!(
        bob.receive(&cancel_message(Cancel::User)),
        Err(SasError::Cancelled(Cancel::User))
    );
    let mut bob = Sas::bob(BOB_EPH, BOB_STATIC, ALICE_STATIC, H);
    assert_eq!(
        bob.receive(&[]),
        Err(SasError::Cancel(Cancel::InvalidMessage))
    );
    let (mut alice, _) = to_codes();
    assert_eq!(
        alice.receive(&[Kind::Done as u8]),
        Err(SasError::Cancel(Cancel::UnexpectedMessage)),
        "DONE before a checked MAC"
    );
}

/// The decimal method's bit layout ("SAS method: decimal").
#[test]
fn decimals_take_13_bits_at_a_time() {
    assert_eq!(sas::decimal([0; 5]), sas::Code(1000, 1000, 1000));
    assert_eq!(sas::decimal([0xFF; 5]), sas::Code(9191, 9191, 9191));
    assert_eq!(
        sas::decimal([0x80, 0, 0, 0, 0]),
        sas::Code(1000 + 4096, 1000, 1000)
    );
}

// ---- against vodozemac ----

/// vodozemac does its own ECDH with our public key; our code and MACs from
/// the same exchange must equal its bytes and MACs.
#[test]
fn hkdf_and_mac_agree_with_vodozemac() {
    use vodozemac::Curve25519PublicKey;
    for round in 0..16u8 {
        let ours = [round.wrapping_mul(29).wrapping_add(7); KEY_LEN];
        let our_pub = public(ours);
        let theirs = vodozemac::sas::Sas::new();
        let their_pub = theirs.public_key().to_bytes();
        let est = theirs
            .diffie_hellman(Curve25519PublicKey::from_bytes(our_pub))
            .unwrap();
        let shared = StaticSecret::from(ours)
            .diffie_hellman(&PublicKey::from(their_pub))
            .to_bytes();

        let info = sas_info(&ALICE_STATIC, &our_pub, &BOB_STATIC, &their_pub, H);
        let (a, b, c) = est.bytes(&info).decimals();
        assert_eq!(
            sas_code(&shared, &info),
            sas::Code(a, b, c),
            "round {round}"
        );

        let id = key_id(&ALICE_STATIC);
        for (item, input) in [(id.as_str(), b64(&ALICE_STATIC)), (KEY_IDS, id.clone())] {
            let info = mac_info(&ALICE_STATIC, &BOB_STATIC, H, item);
            assert_eq!(
                mac(&shared, &info, &input).as_slice(),
                est.calculate_mac(&input, &info).as_bytes(),
                "round {round}: MAC of {item}"
            );
        }
    }
}

#[test]
fn start_names_the_methods_matrix_names() {
    let s = std::str::from_utf8(START_CONTENT).unwrap();
    for m in [
        "m.sas.v1",
        "curve25519-hkdf-sha256",
        "sha256",
        "hkdf-hmac-sha256.v2",
        "decimal",
    ] {
        assert!(s.split(';').any(|x| x == m), "{m}");
    }
}

/// The info strings, field by field as the spec lists them ("SAS HKDF
/// calculation" with curve25519-hkdf-sha256: each field followed by `|`
/// but the last; "MAC calculation" hkdf-hmac-sha256.v2: fields joined as
/// they are), with termbridge's names for Matrix IDs, device IDs and the
/// transaction ID.
#[test]
fn info_strings_follow_the_spec_fields() {
    let (sa, ea, sb, eb) = ([1u8; 32], [2u8; 32], [3u8; 32], [4u8; 32]);
    let want = [
        "MATRIX_KEY_VERIFICATION_SAS|".to_string(),
        format!("termbridge|{}|{}|", b64(&sa), b64(&ea)),
        format!("termbridge|{}|{}|", b64(&sb), b64(&eb)),
        b64(H),
    ]
    .concat();
    assert_eq!(sas_info(&sa, &ea, &sb, &eb, H), want);
    let want = [
        "MATRIX_KEY_VERIFICATION_MAC".to_string(),
        "termbridge".into(),
        b64(&sa),
        "termbridge".into(),
        b64(&sb),
        b64(H),
        "KEY_IDS".into(),
    ]
    .concat();
    assert_eq!(mac_info(&sa, &sb, H, KEY_IDS), want);
    assert_eq!(b64(&[0xFF, 0xFF]), "//8", "unpadded base64");
}

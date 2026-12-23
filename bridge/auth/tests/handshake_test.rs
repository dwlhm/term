//! termbridge-auth's records and Noise XX handshake against its rules (src/lib.rs) and law R1 (spec doc "Term core Spec v0", tab
//! termbridge): a peer whose static key is not the pinned one ends the
//! handshake in Key_Mismatch, and no Linked comes out of it.

use termbridge_auth::{
    AuthError, Handshake, KEY_LEN, Linked, Pin, RECORD_HEADER, Role, Step, Trust, record,
};

fn public(private: &[u8; KEY_LEN]) -> [u8; KEY_LEN] {
    curve25519_dalek::montgomery::MontgomeryPoint::mul_base_clamped(*private).to_bytes()
}

const DIALER: [u8; KEY_LEN] = [0x11; KEY_LEN];
const ACCEPTOR: [u8; KEY_LEN] = [0x22; KEY_LEN];
const STRANGER: [u8; KEY_LEN] = [0x33; KEY_LEN];

fn pin(name: &str, private: &[u8; KEY_LEN]) -> Pin {
    Pin {
        name: name.into(),
        key: public(private),
    }
}

/// What both sides give as the prologue; the binary binds its framing here.
fn link_prologue() -> Vec<u8> {
    b"termbridge-auth test prologue v1".to_vec()
}

/// The message inside one record.
fn unwrap(rec: &[u8]) -> Vec<u8> {
    rec[RECORD_HEADER..].to_vec()
}

/// What each side ended with, and the records the dialer sent.
struct Run {
    dialer: Result<Linked, AuthError>,
    acceptor: Result<Linked, AuthError>,
    dialer_records: usize,
}

/// Runs XX between a dialer and an acceptor with these keys and trusts.
fn run(dk: &[u8; KEY_LEN], dt: Trust, ak: &[u8; KEY_LEN], at: Trust, dp: &[u8], ap: &[u8]) -> Run {
    let (d, m1) = Handshake::start(Role::Dialer, dk, dp, dt).unwrap();
    let (a, none) = Handshake::start(Role::Acceptor, ak, ap, at).unwrap();
    assert!(none.is_none(), "the acceptor speaks second");
    let mut dialer_records = 1;
    let (a, step) = match a.read(&unwrap(&m1.unwrap())) {
        Ok(x) => x,
        Err(e) => {
            return Run {
                dialer: Err(AuthError::Noise("not finished".into())),
                acceptor: Err(e),
                dialer_records,
            };
        }
    };
    let Step::Send(m2) = step else {
        panic!("the acceptor answers the first message")
    };
    let a = a.unwrap();
    let (none, step) = match d.read(&unwrap(&m2)) {
        Ok(x) => x,
        Err(e) => {
            return Run {
                dialer: Err(e),
                acceptor: Err(AuthError::Noise("no third message".into())),
                dialer_records,
            };
        }
    };
    assert!(none.is_none());
    let Step::Done(Some(m3), dialer) = step else {
        panic!("the dialer ends with the third message")
    };
    dialer_records += 1;
    let acceptor = match a.read(&unwrap(&m3)) {
        Ok((None, Step::Done(None, o))) => Ok(*o),
        Ok(_) => panic!("the acceptor ends after the third message"),
        Err(e) => Err(e),
    };
    Run {
        dialer: Ok(*dialer),
        acceptor,
        dialer_records,
    }
}

fn linked(o: Result<Linked, AuthError>) -> Linked {
    match o {
        Ok(l) => l,
        Err(e) => panic!("{e}"),
    }
}

#[test]
fn pinned_peers_link_and_carry_bytes_both_ways() {
    let p = link_prologue();
    let r = run(
        &DIALER,
        Trust::Pin(pin("server", &ACCEPTOR)),
        &ACCEPTOR,
        Trust::Pin(pin("laptop", &DIALER)),
        &p,
        &p,
    );
    let (mut d, mut a) = (linked(r.dialer), linked(r.acceptor));
    assert_eq!((d.peer.as_str(), a.peer.as_str()), ("server", "laptop"));
    assert_eq!((d.key, a.key), (public(&ACCEPTOR), public(&DIALER)));
    assert_eq!(
        d.hash, a.hash,
        "one channel binding on both sides (Noise §11.2)"
    );
    let rec = d.transport.seal(b"to the acceptor").unwrap();
    assert_eq!(a.transport.open(&unwrap(&rec)).unwrap(), b"to the acceptor");
    let rec = a.transport.seal(b"to the dialer").unwrap();
    assert_eq!(d.transport.open(&unwrap(&rec)).unwrap(), b"to the dialer");
}

#[test]
fn r1_an_acceptor_that_is_not_the_pin_never_learns_the_dialer() {
    let p = link_prologue();
    let r = run(
        &DIALER,
        Trust::Pin(pin("server", &STRANGER)),
        &ACCEPTOR,
        Trust::Pin(pin("laptop", &DIALER)),
        &p,
        &p,
    );
    assert_eq!(
        r.dialer.err(),
        Some(AuthError::KeyMismatch(public(&ACCEPTOR)))
    );
    assert_eq!(
        r.dialer_records, 1,
        "no third message: the dialer's key never went out"
    );
    assert!(r.acceptor.is_err());
}

#[test]
fn r1_a_dialer_that_is_not_the_pin_gets_no_link() {
    let p = link_prologue();
    let r = run(
        &DIALER,
        Trust::Pin(pin("server", &ACCEPTOR)),
        &ACCEPTOR,
        Trust::Pin(pin("laptop", &STRANGER)),
        &p,
        &p,
    );
    assert_eq!(
        r.acceptor.err(),
        Some(AuthError::KeyMismatch(public(&DIALER)))
    );
}

#[test]
fn r1_an_accept_without_peer_takes_only_pinned_keys() {
    let p = link_prologue();
    let pins = || Trust::AnyPin(vec![pin("laptop", &DIALER), pin("ci", &STRANGER)]);
    let r = run(
        &DIALER,
        Trust::Pin(pin("server", &ACCEPTOR)),
        &ACCEPTOR,
        pins(),
        &p,
        &p,
    );
    assert_eq!(linked(r.acceptor).peer, "laptop", "the key names the peer");
    let r = run(
        &ACCEPTOR,
        Trust::Pin(pin("server", &ACCEPTOR)),
        &ACCEPTOR,
        Trust::AnyPin(vec![pin("ci", &STRANGER)]),
        &p,
        &p,
    );
    assert_eq!(
        r.acceptor.err(),
        Some(AuthError::KeyMismatch(public(&ACCEPTOR)))
    );
}

#[test]
fn two_pins_with_one_key_are_refused() {
    let both = Trust::AnyPin(vec![pin("a", &DIALER), pin("b", &DIALER)]);
    assert_eq!(
        Handshake::start(Role::Acceptor, &ACCEPTOR, b"", both).err(),
        Some(AuthError::AmbiguousPins)
    );
}

#[test]
fn different_prologues_fail_the_handshake() {
    let r = run(
        &DIALER,
        Trust::Pin(pin("server", &ACCEPTOR)),
        &ACCEPTOR,
        Trust::Pin(pin("laptop", &DIALER)),
        &link_prologue(),
        b"termbridge-auth test prologue v2",
    );
    assert!(
        matches!(r.dialer, Err(AuthError::Noise(_))),
        "a changed prologue is caught (Noise §6)"
    );
}

#[test]
fn a_flipped_byte_in_transport_is_refused() {
    let p = link_prologue();
    let r = run(
        &DIALER,
        Trust::Pin(pin("server", &ACCEPTOR)),
        &ACCEPTOR,
        Trust::Pin(pin("laptop", &DIALER)),
        &p,
        &p,
    );
    let (mut d, mut a) = (linked(r.dialer), linked(r.acceptor));
    let mut m = unwrap(&d.transport.seal(b"x").unwrap());
    m[0] ^= 1;
    assert!(matches!(a.transport.open(&m), Err(AuthError::Noise(_))));
}

// ---- records ----

#[test]
fn a_record_is_its_length_big_endian_then_the_message() {
    assert_eq!(record(b"x"), [0, 1, b'x']);
    let big = record(&[7u8; 300]);
    assert_eq!(&big[..RECORD_HEADER], &300u16.to_be_bytes());
    assert_eq!(&big[RECORD_HEADER..], &[7u8; 300]);
}

//! termbridge-auth's preamble, records and Noise XX handshake against its
//! rules (src/lib.rs) and law R1 (spec doc "Term core Spec v0", tab
//! termbridge): a peer whose static key is not the pinned one ends the
//! handshake in Key_Mismatch, and no Linked comes out of it.

use termbridge_auth::{
    AuthError, Handshake, KEY_LEN, Mode, Outcome, PREAMBLE_MAX, PeerPreamble, Pin, PreambleError,
    PreambleReader, RecordReader, Role, Step, Trust, preamble, prologue, record,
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

fn link_prologue() -> Vec<u8> {
    prologue(&preamble(Mode::Link), &preamble(Mode::Link))
}

/// The message inside one record.
fn unwrap(rec: &[u8]) -> Vec<u8> {
    let mut r = RecordReader::default();
    r.push(rec);
    r.next_message().unwrap().unwrap()
}

/// What each side ended with, and the records the dialer sent.
struct Run {
    dialer: Result<Outcome, AuthError>,
    acceptor: Result<Outcome, AuthError>,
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

fn linked(o: Result<Outcome, AuthError>) -> termbridge_auth::Linked {
    match o {
        Ok(Outcome::Linked(l)) => l,
        Ok(Outcome::Unverified(_)) => panic!("unverified, wanted linked"),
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
fn pairing_ends_unverified_on_both_sides() {
    let p = prologue(&preamble(Mode::Pair), &preamble(Mode::Pair));
    let r = run(&DIALER, Trust::Pair, &ACCEPTOR, Trust::Pair, &p, &p);
    for (o, want) in [(r.dialer, public(&ACCEPTOR)), (r.acceptor, public(&DIALER))] {
        match o {
            Ok(Outcome::Unverified(u)) => assert_eq!(u.key, want),
            _ => panic!("pairing must not link"),
        }
    }
}

#[test]
fn different_prologues_fail_the_handshake() {
    let r = run(
        &DIALER,
        Trust::Pin(pin("server", &ACCEPTOR)),
        &ACCEPTOR,
        Trust::Pin(pin("laptop", &DIALER)),
        &link_prologue(),
        &prologue(&preamble(Mode::Link), &preamble(Mode::Pair)),
    );
    assert!(
        matches!(r.dialer, Err(AuthError::Noise(_))),
        "a changed preamble is caught (Noise §6)"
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

// ---- preamble ----

fn feed_all(chunks: &[&[u8]], want: Mode) -> Result<Option<PeerPreamble>, PreambleError> {
    let mut r = PreambleReader::default();
    let mut last = Ok(None);
    for c in chunks {
        last = r.feed(c, want);
        if !matches!(last, Ok(None)) {
            break;
        }
    }
    last
}

#[test]
fn a_preamble_reads_across_chunks_and_keeps_what_follows() {
    let got = feed_all(&[b"termbr", b"idge 1 li", b"nk\n\x00\x05hello"], Mode::Link)
        .unwrap()
        .unwrap();
    assert_eq!(got.line, b"termbridge 1 link\n");
    assert_eq!(got.rest, b"\x00\x05hello");
}

#[test]
fn a_banner_before_the_preamble_means_a_dirty_stdout() {
    let err = feed_all(&[b"Welcome to Ubuntu\n"], Mode::Link).unwrap_err();
    assert!(matches!(err, PreambleError::NotClean(_)), "{err:?}");
    assert!(err.to_string().contains("not clean"), "{err}");
    assert!(matches!(
        feed_all(&[b"t", b"x"], Mode::Link),
        Err(PreambleError::NotClean(_))
    ));
}

#[test]
fn another_version_or_mode_is_refused() {
    assert_eq!(
        feed_all(&[b"termbridge 2 link\n"], Mode::Link),
        Err(PreambleError::Version("2".into()))
    );
    assert!(matches!(
        feed_all(&[b"termbridge 1 pair\n"], Mode::Link),
        Err(PreambleError::Mode(_))
    ));
    assert!(matches!(
        feed_all(&[b"termbridge 1 link extra\n"], Mode::Link),
        Err(PreambleError::Mode(_))
    ));
}

#[test]
fn a_preamble_without_newline_in_bound_is_refused() {
    let long = [b"termbridge ".as_slice(), &[b'x'; PREAMBLE_MAX]].concat();
    assert_eq!(feed_all(&[&long], Mode::Link), Err(PreambleError::TooLong));
}

// ---- records ----

#[test]
fn records_split_and_join_across_reads() {
    let (a, b) = (record(b"first"), record(&[7u8; 300]));
    let all = [a, b].concat();
    let mut r = RecordReader::default();
    r.push(&all[..3]);
    assert_eq!(r.next_message().unwrap(), None);
    r.push(&all[3..]);
    assert_eq!(
        r.next_message().unwrap().as_deref(),
        Some(b"first".as_slice())
    );
    assert_eq!(r.next_message().unwrap(), Some(vec![7u8; 300]));
    assert_eq!(r.next_message().unwrap(), None);
    assert_eq!(&record(b"x")[..2], &[0, 1], "the length is big-endian");
}

#[test]
fn an_empty_record_is_refused() {
    let mut r = RecordReader::default();
    r.push(&[0, 0]);
    assert_eq!(r.next_message(), Err(AuthError::EmptyRecord));
}

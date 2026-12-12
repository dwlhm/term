//! termbridge-mux against its rules (src/lib.rs) and law R4 (spec doc "Term
//! core Spec v0", tab termbridge): a frame over MAX_PAYLOAD, a broken frame
//! or an unexpected stream id fails the link, and no input panics.

use std::collections::BTreeMap;
use termbridge_mux::{
    CloseReason, Event, GoawayReason, HEADER, INITIAL_WINDOW, Kind, LINK_TIMEOUT_NS, LinkError,
    MAX_INBOUND, MAX_PAYLOAD, Mux, PING_INTERVAL_NS, REPLY_BACKLOG_MAX, Role, StreamError, frame,
};

const T0: u64 = 1_000;

/// xorshift64: the same inputs every run.
struct Rng(u64);
impl Rng {
    fn next(&mut self) -> u64 {
        self.0 ^= self.0 << 13;
        self.0 ^= self.0 >> 7;
        self.0 ^= self.0 << 17;
        self.0
    }
    fn below(&mut self, n: u64) -> u64 {
        self.next() % n
    }
}

fn events(m: &mut Mux) -> Vec<Event> {
    std::iter::from_fn(|| m.poll_event()).collect()
}

fn sent(m: &mut Mux) -> Vec<Vec<u8>> {
    std::iter::from_fn(|| m.poll_transmit()).collect()
}

fn kind_of(f: &[u8]) -> u8 {
    f[0]
}

/// Delivers everything a sent to b, in order; Err on b's first failure.
fn deliver(a: &mut Mux, b: &mut Mux, now: u64) -> Result<(), LinkError> {
    while let Some(f) = a.poll_transmit() {
        b.receive(&f, now)?;
    }
    Ok(())
}

fn failed_with_goaway(m: &mut Mux) -> bool {
    let last = sent(m).pop();
    m.is_done()
        && last.is_some_and(|f| {
            kind_of(&f) == Kind::Goaway as u8 && f[HEADER + 4] == GoawayReason::Protocol as u8
        })
}

// ---- law R4 ----

#[test]
fn r4_a_payload_over_max_fails_the_link() {
    let mut a = Mux::new(Role::Acceptor, T0);
    let id = 1;
    a.receive(&frame(Kind::Open, id, &[]), T0).unwrap();
    let mut big = frame(Kind::Data, id, &[]);
    big[5..9].copy_from_slice(&((MAX_PAYLOAD + 1) as u32).to_le_bytes());
    big.resize(HEADER + MAX_PAYLOAD + 1, 0x41);
    assert_eq!(
        a.receive(&big, T0),
        Err(LinkError::Protocol("a payload over MAX_PAYLOAD"))
    );
    assert!(failed_with_goaway(&mut a));
    assert_eq!(
        a.receive(&frame(Kind::Ping, 0, &[0; 8]), T0),
        Err(LinkError::Failed)
    );
}

#[test]
fn r4_a_payload_of_exactly_max_is_taken() {
    let mut a = Mux::new(Role::Acceptor, T0);
    a.receive(&frame(Kind::Open, 1, &[]), T0).unwrap();
    let data = vec![7u8; MAX_PAYLOAD];
    a.receive(&frame(Kind::Data, 1, &data), T0).unwrap();
    assert!(events(&mut a).contains(&Event::Data(1, data)));
    assert_eq!(MAX_PAYLOAD + HEADER + termbridge_mux::NOISE_TAG, 65_535);
}

#[test]
fn r4_unexpected_stream_ids_fail_the_link() {
    let mut never = Mux::new(Role::Acceptor, T0);
    assert_eq!(
        never.receive(&frame(Kind::Data, 5, b"x"), T0),
        Err(LinkError::Protocol(
            "a frame on a stream that was never opened"
        ))
    );
    let cases: [(&str, Vec<Vec<u8>>); 6] = [
        (
            "DATA on a stream never opened",
            vec![frame(Kind::Data, 5, b"x")],
        ),
        (
            "OPEN on this side's parity",
            vec![frame(Kind::Open, 2, &[])],
        ),
        (
            "OPEN on a used id",
            vec![frame(Kind::Open, 3, &[]), frame(Kind::Open, 3, &[])],
        ),
        (
            "OPEN below the last id",
            vec![frame(Kind::Open, 5, &[]), frame(Kind::Open, 3, &[])],
        ),
        ("DATA on stream 0", vec![frame(Kind::Data, 0, b"x")]),
        ("PING off stream 0", vec![frame(Kind::Ping, 1, &[0; 8])]),
    ];
    for (name, frames) in cases {
        let mut a = Mux::new(Role::Acceptor, T0);
        let (last, before) = frames.split_last().unwrap();
        for f in before {
            a.receive(f, T0).unwrap();
        }
        assert!(
            matches!(a.receive(last, T0), Err(LinkError::Protocol(_))),
            "{name}"
        );
        assert!(failed_with_goaway(&mut a), "{name}");
    }
}

#[test]
fn r4_a_frame_on_a_stream_that_is_gone_fails_the_link() {
    let (mut a, mut b) = (Mux::new(Role::Dialer, T0), Mux::new(Role::Acceptor, T0));
    let id = a.open().unwrap();
    deliver(&mut a, &mut b, T0).unwrap();
    a.close(id, CloseReason::Normal).unwrap();
    deliver(&mut a, &mut b, T0).unwrap();
    deliver(&mut b, &mut a, T0).unwrap();
    assert_eq!(a.stream_count(), 0);
    assert!(matches!(
        a.receive(&frame(Kind::Data, id, b"late"), T0),
        Err(LinkError::Protocol("a frame on a stream that is gone"))
    ));
}

#[test]
fn r4_broken_frames_fail_the_link() {
    let mut bad_len = frame(Kind::Data, 1, b"ab");
    bad_len.push(0);
    let cases: [(&str, Vec<u8>); 9] = [
        ("shorter than a header", vec![2, 1, 0, 0]),
        (
            "unknown kind",
            frame(Kind::Ping, 0, &[0; 8])
                .into_iter()
                .enumerate()
                .map(|(i, b)| if i == 0 { 0x42 } else { b })
                .collect(),
        ),
        ("trailing byte", bad_len),
        ("empty DATA", frame(Kind::Data, 1, &[])),
        ("CREDIT of 0", frame(Kind::Credit, 1, &0u32.to_le_bytes())),
        ("CREDIT of 3 bytes", frame(Kind::Credit, 1, &[1, 0, 0])),
        ("unknown CLOSE reason", frame(Kind::Close, 1, &[0x99])),
        ("PONG nobody asked for", frame(Kind::Pong, 0, &[0; 8])),
        ("OPEN with a payload", frame(Kind::Open, 3, b"x")),
    ];
    for (name, f) in cases {
        let mut a = Mux::new(Role::Acceptor, T0);
        a.receive(&frame(Kind::Open, 1, &[]), T0).unwrap();
        assert!(
            matches!(a.receive(&f, T0), Err(LinkError::Protocol(_))),
            "{name}"
        );
        assert!(failed_with_goaway(&mut a), "{name}");
    }
}

/// Random frames, well formed and not, into a mux: none panics, and a link
/// that failed stays failed with a GOAWAY Protocol sent.
#[test]
fn r4_fuzz_never_panics_and_failure_sticks() {
    let mut rng = Rng(0x9e37_79b9_7f4a_7c15);
    let mut m = Mux::new(Role::Acceptor, T0);
    let mut failures = 0;
    for step in 0..200_000u64 {
        let now = T0 + step;
        let mut f = Vec::new();
        let kind = rng.below(10) as u8;
        let id = match rng.below(4) {
            0 => 0,
            1 => rng.below(12) as u32,
            2 => u32::MAX - rng.below(3) as u32,
            _ => rng.next() as u32,
        };
        let plen = match rng.below(20) {
            0 => MAX_PAYLOAD + 1 + rng.below(4) as usize,
            1 => MAX_PAYLOAD,
            _ => rng.below(12) as usize,
        };
        let declared = if rng.below(10) == 0 {
            rng.next() as u32
        } else {
            plen as u32
        };
        f.push(kind);
        f.extend_from_slice(&id.to_le_bytes());
        f.extend_from_slice(&declared.to_le_bytes());
        f.extend((0..plen).map(|_| rng.next() as u8));
        if rng.below(30) == 0 {
            f.truncate(rng.below(f.len() as u64 + 1) as usize);
        }
        match m.receive(&f, now) {
            Ok(()) => {
                let _ = events(&mut m);
                let _ = sent(&mut m);
            }
            Err(LinkError::Protocol(_)) => {
                failures += 1;
                assert!(failed_with_goaway(&mut m), "step {step}");
                assert_eq!(m.receive(&f, now), Err(LinkError::Failed));
                assert_eq!(m.open(), Err(StreamError::Failed));
                m = Mux::new(Role::Acceptor, now);
            }
            Err(e) => panic!("step {step}: {e:?}"),
        }
    }
    assert!(
        failures > 1000,
        "the fuzz reached failures only {failures} times"
    );
}

// ---- streams ----

#[test]
fn a_stream_carries_data_both_ways_and_closes() {
    let (mut a, mut b) = (Mux::new(Role::Dialer, T0), Mux::new(Role::Acceptor, T0));
    let id = a.open().unwrap();
    assert_eq!(id, 1);
    assert_eq!(a.send(id, b"hello").unwrap(), 5);
    deliver(&mut a, &mut b, T0).unwrap();
    assert_eq!(
        events(&mut b),
        vec![Event::Opened(1), Event::Data(1, b"hello".to_vec())]
    );
    assert_eq!(b.send(id, b"hi").unwrap(), 2);
    b.close(id, CloseReason::Normal).unwrap();
    assert_eq!(b.send(id, b"no"), Err(StreamError::Closed));
    deliver(&mut b, &mut a, T0).unwrap();
    assert_eq!(
        events(&mut a),
        vec![
            Event::Data(1, b"hi".to_vec()),
            Event::Closed(1, CloseReason::Normal)
        ]
    );
    deliver(&mut a, &mut b, T0).unwrap(); // the answering CLOSE
    assert_eq!(events(&mut b), vec![Event::Closed(1, CloseReason::Normal)]);
    assert_eq!((a.stream_count(), b.stream_count()), (0, 0));
    assert_eq!(b.open().unwrap(), 2, "the acceptor opens even ids");
}

#[test]
fn credit_bounds_what_is_sent_and_comes_back_when_consumed() {
    let (mut a, mut b) = (Mux::new(Role::Dialer, T0), Mux::new(Role::Acceptor, T0));
    let id = a.open().unwrap();
    let big = vec![1u8; 3 * INITIAL_WINDOW as usize];
    let first = a.send(id, &big).unwrap();
    assert_eq!(first, INITIAL_WINDOW as usize, "one window, no more");
    assert_eq!(a.send(id, &big[first..]).unwrap(), 0);
    assert!(sent_lengths_ok(&mut a, &mut b));
    let got: usize = events(&mut b)
        .iter()
        .map(|e| match e {
            Event::Data(_, d) => d.len(),
            _ => 0,
        })
        .sum();
    assert_eq!(got, first);
    b.consumed(id, got);
    deliver(&mut b, &mut a, T0).unwrap();
    assert_eq!(events(&mut a), vec![Event::Writable(id)]);
    assert_eq!(a.send(id, &big[first..]).unwrap(), INITIAL_WINDOW as usize);
}

/// Every DATA frame fits MAX_PAYLOAD; delivers a's frames to b.
fn sent_lengths_ok(a: &mut Mux, b: &mut Mux) -> bool {
    let mut ok = true;
    while let Some(f) = a.poll_transmit() {
        ok &= f.len() <= HEADER + MAX_PAYLOAD;
        b.receive(&f, T0).unwrap();
    }
    ok
}

#[test]
fn data_past_the_window_fails_the_link() {
    let mut a = Mux::new(Role::Acceptor, T0);
    a.receive(&frame(Kind::Open, 1, &[]), T0).unwrap();
    let chunk = vec![0u8; MAX_PAYLOAD];
    let mut taken = 0usize;
    while taken + MAX_PAYLOAD <= INITIAL_WINDOW as usize {
        a.receive(&frame(Kind::Data, 1, &chunk), T0).unwrap();
        taken += MAX_PAYLOAD;
    }
    let rest = INITIAL_WINDOW as usize - taken;
    a.receive(&frame(Kind::Data, 1, &chunk[..rest]), T0)
        .unwrap();
    assert_eq!(
        a.receive(&frame(Kind::Data, 1, b"x"), T0),
        Err(LinkError::Protocol("DATA past the stream's window"))
    );
}

#[test]
fn credit_past_u32_fails_the_link() {
    let mut a = Mux::new(Role::Acceptor, T0);
    a.receive(&frame(Kind::Open, 1, &[]), T0).unwrap();
    let inc = u32::MAX - INITIAL_WINDOW + 1;
    assert_eq!(
        a.receive(&frame(Kind::Credit, 1, &inc.to_le_bytes()), T0),
        Err(LinkError::Protocol("a CREDIT past 2^32-1"))
    );
}

#[test]
fn data_after_our_close_is_dropped_until_the_answer() {
    let (mut a, mut b) = (Mux::new(Role::Dialer, T0), Mux::new(Role::Acceptor, T0));
    let id = a.open().unwrap();
    deliver(&mut a, &mut b, T0).unwrap();
    let _ = events(&mut b);
    b.send(id, b"in flight").unwrap(); // crosses a's CLOSE
    a.close(id, CloseReason::Normal).unwrap();
    deliver(&mut b, &mut a, T0).unwrap();
    assert_eq!(events(&mut a), vec![], "dropped: a closed the stream");
    deliver(&mut a, &mut b, T0).unwrap();
    assert_eq!(events(&mut b), vec![Event::Closed(id, CloseReason::Normal)]);
    deliver(&mut b, &mut a, T0).unwrap();
    assert_eq!(events(&mut a), vec![Event::Closed(id, CloseReason::Normal)]);
    assert_eq!((a.stream_count(), b.stream_count()), (0, 0));
}

#[test]
fn both_sides_closing_at_once_end_the_stream_once() {
    let (mut a, mut b) = (Mux::new(Role::Dialer, T0), Mux::new(Role::Acceptor, T0));
    let id = a.open().unwrap();
    deliver(&mut a, &mut b, T0).unwrap();
    let _ = events(&mut b);
    a.close(id, CloseReason::Normal).unwrap();
    b.close(id, CloseReason::Unavailable).unwrap();
    let (fa, fb) = (sent(&mut a), sent(&mut b));
    for f in &fb {
        a.receive(f, T0).unwrap();
    }
    for f in &fa {
        b.receive(f, T0).unwrap();
    }
    assert!(
        sent(&mut a).is_empty() && sent(&mut b).is_empty(),
        "no third CLOSE"
    );
    assert_eq!(
        events(&mut a),
        vec![Event::Closed(id, CloseReason::Unavailable)]
    );
    assert_eq!(events(&mut b), vec![Event::Closed(id, CloseReason::Normal)]);
}

#[test]
fn past_max_inbound_streams_the_next_is_refused() {
    let (mut a, mut b) = (Mux::new(Role::Dialer, T0), Mux::new(Role::Acceptor, T0));
    let ids: Vec<u32> = (0..=MAX_INBOUND).map(|_| a.open().unwrap()).collect();
    deliver(&mut a, &mut b, T0).unwrap();
    let opened = events(&mut b)
        .iter()
        .filter(|e| matches!(e, Event::Opened(_)))
        .count();
    assert_eq!(opened, MAX_INBOUND);
    deliver(&mut b, &mut a, T0).unwrap();
    assert_eq!(
        events(&mut a),
        vec![Event::Closed(ids[MAX_INBOUND], CloseReason::ResourceLimit)]
    );
    // one closes: the next open is taken
    a.close(ids[0], CloseReason::Normal).unwrap();
    deliver(&mut a, &mut b, T0).unwrap();
    deliver(&mut b, &mut a, T0).unwrap();
    let next = a.open().unwrap();
    deliver(&mut a, &mut b, T0).unwrap();
    assert!(events(&mut b).contains(&Event::Opened(next)));
}

#[test]
fn ping_is_answered_and_silence_loses_the_link() {
    let (mut a, mut b) = (Mux::new(Role::Dialer, T0), Mux::new(Role::Acceptor, T0));
    a.tick(T0 + PING_INTERVAL_NS - 1).unwrap();
    assert!(sent(&mut a).is_empty(), "no PING before the interval");
    a.tick(T0 + PING_INTERVAL_NS).unwrap();
    deliver(&mut a, &mut b, T0 + PING_INTERVAL_NS).unwrap();
    deliver(&mut b, &mut a, T0 + PING_INTERVAL_NS).unwrap(); // the PONG
    a.tick(T0 + PING_INTERVAL_NS + LINK_TIMEOUT_NS - 1).unwrap();
    assert_eq!(
        a.tick(T0 + PING_INTERVAL_NS + LINK_TIMEOUT_NS),
        Err(LinkError::Timeout)
    );
    assert!(a.is_done());
}

#[test]
fn goaway_stops_new_streams_and_lets_open_ones_finish() {
    let (mut a, mut b) = (Mux::new(Role::Dialer, T0), Mux::new(Role::Acceptor, T0));
    let id = a.open().unwrap();
    deliver(&mut a, &mut b, T0).unwrap();
    let _ = events(&mut b);
    b.goaway(GoawayReason::Normal);
    deliver(&mut b, &mut a, T0).unwrap();
    assert_eq!(events(&mut a), vec![Event::GoingAway(GoawayReason::Normal)]);
    assert_eq!(a.open(), Err(StreamError::GoingAway));
    assert_eq!(b.open(), Err(StreamError::GoingAway));
    assert!(!a.is_done() && !b.is_done(), "a stream is still open");
    a.send(id, b"last").unwrap();
    a.close(id, CloseReason::Normal).unwrap();
    deliver(&mut a, &mut b, T0).unwrap();
    deliver(&mut b, &mut a, T0).unwrap();
    assert!(a.is_done() && b.is_done());
}

#[test]
fn an_open_that_crosses_our_goaway_is_refused() {
    let (mut a, mut b) = (Mux::new(Role::Dialer, T0), Mux::new(Role::Acceptor, T0));
    let id = a.open().unwrap();
    b.goaway(GoawayReason::Normal);
    deliver(&mut a, &mut b, T0).unwrap();
    assert_eq!(events(&mut b), vec![]);
    deliver(&mut b, &mut a, T0).unwrap();
    assert_eq!(
        events(&mut a),
        vec![
            Event::GoingAway(GoawayReason::Normal),
            Event::Closed(id, CloseReason::GoingAway)
        ]
    );
}

#[test]
fn a_peer_that_never_reads_its_answers_fails_the_link() {
    let mut a = Mux::new(Role::Acceptor, T0);
    for i in 0..REPLY_BACKLOG_MAX {
        a.receive(&frame(Kind::Ping, 0, &(i as u64).to_le_bytes()), T0)
            .unwrap();
    }
    assert!(matches!(
        a.receive(&frame(Kind::Ping, 0, &[9; 8]), T0),
        Err(LinkError::Protocol(_))
    ));
    // answers that went out free the backlog
    let mut b = Mux::new(Role::Acceptor, T0);
    for i in 0..3 * REPLY_BACKLOG_MAX {
        b.receive(&frame(Kind::Ping, 0, &(i as u64).to_le_bytes()), T0)
            .unwrap();
        let _ = sent(&mut b);
    }
}

#[test]
fn the_last_stream_id_opens_once() {
    let mut b = Mux::new(Role::Acceptor, T0);
    b.receive(&frame(Kind::Open, u32::MAX, &[]), T0).unwrap();
    assert!(matches!(
        b.receive(&frame(Kind::Open, u32::MAX, &[]), T0),
        Err(LinkError::Protocol(_))
    ));
}

// ---- two correct peers ----

/// Random opens, sends, consumes and closes on both sides. Each side hands
/// its frames to its pipe as soon as it has them (an I/O loop whose pipe is
/// writable); each pipe delivers in order at random moments. No protocol
/// error ever, and each stream's bytes arrive whole and in order.
#[test]
fn two_correct_peers_never_fail_and_keep_every_byte() {
    use std::collections::VecDeque;
    for seed in 1..=40u64 {
        let mut rng = Rng(seed.wrapping_mul(0x2545_f491_4f6c_dd1d));
        let mut side = [Mux::new(Role::Dialer, T0), Mux::new(Role::Acceptor, T0)];
        let mut pipe: [VecDeque<Vec<u8>>; 2] = [VecDeque::new(), VecDeque::new()];
        // per direction (sender), per stream: bytes sent, bytes received
        let mut sent_bytes: [BTreeMap<u32, Vec<u8>>; 2] = [BTreeMap::new(), BTreeMap::new()];
        let mut got_bytes: [BTreeMap<u32, Vec<u8>>; 2] = [BTreeMap::new(), BTreeMap::new()];
        let mut open: [Vec<u32>; 2] = [Vec::new(), Vec::new()];
        let mut counter = 0u8;
        for _ in 0..3000 {
            let s = rng.below(2) as usize;
            match rng.below(6) {
                0 => {
                    if let Ok(id) = side[s].open() {
                        open[s].push(id);
                    }
                }
                1 | 2 => {
                    if !open[s].is_empty() {
                        let id = open[s][rng.below(open[s].len() as u64) as usize];
                        let n = rng.below(3 * MAX_PAYLOAD as u64) as usize + 1;
                        let data: Vec<u8> = (0..n)
                            .map(|_| {
                                counter = counter.wrapping_add(1);
                                counter
                            })
                            .collect();
                        if let Ok(k) = side[s].send(id, &data) {
                            sent_bytes[s]
                                .entry(id)
                                .or_default()
                                .extend_from_slice(&data[..k]);
                        }
                    }
                }
                3 => {
                    if !open[s].is_empty() && rng.below(8) == 0 {
                        let i = rng.below(open[s].len() as u64) as usize;
                        let id = open[s].swap_remove(i);
                        let _ = side[s].close(id, CloseReason::Normal);
                    }
                }
                _ => {
                    // pipe s delivers up to k frames to the other side
                    let r = 1 - s;
                    for _ in 0..rng.below(8) {
                        let Some(f) = pipe[s].pop_front() else { break };
                        side[r]
                            .receive(&f, T0)
                            .unwrap_or_else(|e| panic!("seed {seed}: {e:?}"));
                    }
                    while let Some(e) = side[r].poll_event() {
                        match e {
                            Event::Opened(id) => open[r].push(id),
                            Event::Data(id, d) => {
                                side[r].consumed(id, d.len());
                                got_bytes[s].entry(id).or_default().extend_from_slice(&d);
                            }
                            Event::Closed(id, _) => open[r].retain(|x| *x != id),
                            Event::Writable(_) | Event::GoingAway(_) => {}
                        }
                    }
                }
            }
            for k in 0..2 {
                while let Some(f) = side[k].poll_transmit() {
                    pipe[k].push_back(f);
                }
            }
        }
        // what each side received of a stream is a prefix of what the other sent
        for d in 0..2 {
            for (id, got) in &got_bytes[d] {
                let want = sent_bytes[d].get(id).map(Vec::as_slice).unwrap_or(&[]);
                assert!(
                    want.starts_with(got),
                    "seed {seed}: stream {id} bytes out of order or lost"
                );
            }
        }
    }
}

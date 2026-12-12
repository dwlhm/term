//! A link's control socket, `peers/<name>.ctl` (docs/SPEC.md §4.5; spec doc
//! tab "termbridge riset": one process per link, ls/status/unlink through
//! it). Only this user reaches it (0600 in a 0700 dir).
//!
//! A client connects and writes one request line, `status` or `unlink`; the
//! link answers one JSON object on one line and closes the connection.
//! `status` describes the link; `unlink` answers, then ends the link in
//! order, as SIGTERM does.

use std::io::{ErrorKind, Read, Write};
use std::os::unix::net::UnixStream;
use std::path::Path;
use std::time::{Duration, Instant};

pub const STATUS: &str = "status";
pub const UNLINK: &str = "unlink";
/// A request longer than this is no request.
pub const REQUEST_MAX: usize = 64;
/// How long a client has to send its request, and the link to answer.
pub const IO_TIMEOUT: Duration = Duration::from_secs(2);
/// Connections a link serves at once; more wait in the listen backlog.
pub const CONN_MAX: usize = 8;

/// What `status` tells.
pub struct Status {
    pub peer: String,
    pub role: &'static str,
    pub key: String,
    pub fingerprint: String,
    pub pid: u32,
    pub up_s: u64,
    pub streams: usize,
    pub stopping: bool,
}

fn json_str(s: &str) -> String {
    let mut o = String::with_capacity(s.len() + 2);
    o.push('"');
    for c in s.chars() {
        match c {
            '"' => o.push_str("\\\""),
            '\\' => o.push_str("\\\\"),
            c if (c as u32) < 0x20 => o.push_str(&format!("\\u{:04x}", c as u32)),
            c => o.push(c),
        }
    }
    o.push('"');
    o
}

impl Status {
    pub fn json(&self) -> String {
        format!(
            "{{\"peer\":{},\"role\":{},\"key\":{},\"fingerprint\":{},\"pid\":{},\"up_s\":{},\"streams\":{},\"stopping\":{}}}",
            json_str(&self.peer),
            json_str(self.role),
            json_str(&self.key),
            json_str(&self.fingerprint),
            self.pid,
            self.up_s,
            self.streams,
            self.stopping
        )
    }
}

/// One connection to the control socket, being served.
pub struct Conn {
    pub stream: UnixStream,
    buf: Vec<u8>,
    deadline: Instant,
}

/// What a connection asked, once its line is in.
pub enum Request {
    Status,
    Unlink,
    Bad(String),
}

impl Conn {
    pub fn new(stream: UnixStream) -> Conn {
        Conn {
            stream,
            buf: Vec::new(),
            deadline: Instant::now() + IO_TIMEOUT,
        }
    }

    pub fn expired(&self, now: Instant) -> bool {
        now >= self.deadline
    }

    /// Reads what is there: Some once the line is in (or can never be).
    pub fn read(&mut self) -> Option<Request> {
        let mut chunk = [0u8; REQUEST_MAX];
        loop {
            match self.stream.read(&mut chunk) {
                Ok(0) => return Some(Request::Bad("no request".into())),
                Ok(n) => self.buf.extend_from_slice(&chunk[..n]),
                Err(e) if e.kind() == ErrorKind::WouldBlock => return None,
                Err(e) if e.kind() == ErrorKind::Interrupted => continue,
                Err(e) => return Some(Request::Bad(e.to_string())),
            }
            if let Some(nl) = self.buf.iter().position(|&b| b == b'\n') {
                return Some(match std::str::from_utf8(&self.buf[..nl]).map(str::trim) {
                    Ok(STATUS) => Request::Status,
                    Ok(UNLINK) => Request::Unlink,
                    _ => Request::Bad(format!("unknown request (expected {STATUS} or {UNLINK})")),
                });
            }
            if self.buf.len() > REQUEST_MAX {
                return Some(Request::Bad("request too long".into()));
            }
        }
    }

    /// Writes the one-line answer (small: it fits the socket's buffer) and
    /// ends the connection.
    pub fn answer(self, json: &str) {
        let _ = self.stream.set_nonblocking(false);
        let _ = self.stream.set_write_timeout(Some(IO_TIMEOUT));
        let mut s = self.stream;
        let _ = s
            .write_all(json.as_bytes())
            .and_then(|()| s.write_all(b"\n"));
    }
}

pub fn error_json(why: &str) -> String {
    format!("{{\"error\":{}}}", json_str(why))
}

/// Why a control socket gave no answer.
#[derive(Debug)]
pub enum CallError {
    /// No link there: no socket, or one nobody listens on any more.
    NoLink,
    Other(String),
}

/// Sends request to the control socket at path; its answer line.
pub fn call(path: &Path, request: &str) -> Result<String, CallError> {
    let mut s = match UnixStream::connect(path) {
        Ok(s) => s,
        Err(e) if matches!(e.kind(), ErrorKind::NotFound | ErrorKind::ConnectionRefused) => {
            return Err(CallError::NoLink);
        }
        Err(e) => return Err(CallError::Other(format!("{}: {e}", path.display()))),
    };
    let io = |e: std::io::Error| CallError::Other(format!("{}: {e}", path.display()));
    s.set_read_timeout(Some(IO_TIMEOUT)).map_err(io)?;
    s.set_write_timeout(Some(IO_TIMEOUT)).map_err(io)?;
    s.write_all(format!("{request}\n").as_bytes()).map_err(io)?;
    let mut answer = String::new();
    s.read_to_string(&mut answer).map_err(io)?;
    match answer.lines().next() {
        Some(line) if !line.is_empty() => Ok(line.to_owned()),
        // The link ended between connect and answer.
        _ => Err(CallError::NoLink),
    }
}

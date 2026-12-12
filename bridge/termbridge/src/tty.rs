//! The human's side of pairing: the code and the question on the terminal
//! (`/dev/tty`), never on the adapter's pipe, which someone in the middle
//! may hold (spec doc tab "termbridge riset", decision 7).

use std::fs::{File, OpenOptions};
use std::io::{Read, Write};
use std::time::Instant;

use rustix::event::{PollFd, PollFlags, Timespec, poll};

const TTY: &str = "/dev/tty";
const ANSWER_MAX: usize = 64;

fn open() -> Result<File, String> {
    OpenOptions::new()
        .read(true)
        .write(true)
        .open(TTY)
        .map_err(|e| {
            format!(
                "{TTY}: {e} (pairing needs a terminal; without one, pin with termbridge peer add)"
            )
        })
}

/// Writes text to the terminal.
pub fn say(text: &str) -> Result<(), String> {
    open()?
        .write_all(text.as_bytes())
        .map_err(|e| format!("{TTY}: {e}"))
}

/// Shows text, asks the question, and reads one line by deadline: true only
/// for y or yes.
pub fn ask(text: &str, question: &str, deadline: Instant) -> Result<bool, String> {
    let mut tty = open()?;
    write!(tty, "{text}{question} [y/N] ").map_err(|e| format!("{TTY}: {e}"))?;
    let _ = tty.flush();
    let mut line = Vec::new();
    loop {
        let left = deadline.saturating_duration_since(Instant::now());
        if left.is_zero() {
            let _ = writeln!(tty);
            return Err("no answer in time".into());
        }
        let ts = Timespec {
            tv_sec: left.as_secs() as _,
            tv_nsec: left.subsec_nanos() as _,
        };
        let mut fds = [PollFd::new(&tty, PollFlags::IN)];
        match poll(&mut fds, Some(&ts)) {
            Ok(0) | Err(rustix::io::Errno::INTR) => continue,
            Ok(_) => {}
            Err(e) => return Err(format!("{TTY}: {e}")),
        }
        let mut b = [0u8; 1];
        match tty.read(&mut b) {
            Ok(0) => break,
            Ok(_) if b[0] == b'\n' || b[0] == b'\r' => break,
            Ok(_) if line.len() < ANSWER_MAX => line.push(b[0]),
            Ok(_) => {}
            Err(e) if e.kind() == std::io::ErrorKind::Interrupted => {}
            Err(e) => return Err(format!("{TTY}: {e}")),
        }
    }
    let answer = String::from_utf8_lossy(&line).trim().to_ascii_lowercase();
    Ok(answer == "y" || answer == "yes")
}

//! The adapter (docs/SPEC.md §4.7): any command whose stdin and stdout reach
//! the peer's `termbridge accept`. Its stdin is the bytes termbridge sends,
//! its stdout the bytes it receives (nothing else may be written there), its
//! stderr goes to termbridge's (a password prompt, a diagnostic). It runs in
//! a process group of its own, so the whole group can be ended: SIGTERM,
//! then SIGKILL after [`STOP_GRACE`].

use std::process::{Child, ChildStdin, ChildStdout, Command, Stdio};
use std::time::{Duration, Instant};

use rustix::process::{Pid, Signal, kill_process_group, test_kill_process_group};

/// How long the adapter's group has after SIGTERM before SIGKILL.
pub const STOP_GRACE: Duration = Duration::from_secs(1);
const STOP_POLL: Duration = Duration::from_millis(10);

pub struct Adapter {
    child: Child,
    group: Pid,
}

/// Starts argv as the adapter; its stdin and stdout come back.
pub fn spawn(argv: &[String]) -> std::io::Result<(Adapter, ChildStdin, ChildStdout)> {
    use std::os::unix::process::CommandExt;
    let (prog, args) = argv.split_first().ok_or_else(|| {
        std::io::Error::new(std::io::ErrorKind::InvalidInput, "no adapter command")
    })?;
    let mut child = Command::new(prog)
        .args(args)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::inherit())
        .process_group(0)
        .spawn()?;
    let stdin = child
        .stdin
        .take()
        .ok_or_else(|| std::io::Error::other("no adapter stdin"))?;
    let stdout = child
        .stdout
        .take()
        .ok_or_else(|| std::io::Error::other("no adapter stdout"))?;
    let group = Pid::from_child(&child);
    Ok((Adapter { child, group }, stdin, stdout))
}

impl Adapter {
    /// The adapter's leader process (to see whether and how it exited).
    pub fn child_mut(&mut self) -> &mut Child {
        &mut self.child
    }

    /// Ends the adapter's process group: SIGTERM, then SIGKILL to whatever of
    /// the group is left after STOP_GRACE; reaps the leader.
    pub fn stop(mut self) {
        let _ = kill_process_group(self.group, Signal::TERM);
        let deadline = Instant::now() + STOP_GRACE;
        loop {
            let _ = self.child.try_wait(); // a leader that exited stops counting once reaped
            if test_kill_process_group(self.group).is_err() {
                return; // no process of the group is left
            }
            if Instant::now() >= deadline {
                let _ = kill_process_group(self.group, Signal::KILL);
                let _ = self.child.wait();
                return;
            }
            std::thread::sleep(STOP_POLL);
        }
    }
}

//! The session dir and a link's socket in it (docs/SPEC.md §4.1, §4.5):
//! `$TERM_SESSION_DIR/peers/<name>.sock`, where `termctl --peer <name>` and
//! `term attach --peer <name>` connect (src/features/session_runtime/
//! peer.odin).
//!
//! The session dir follows src/features/session_runtime/paths.odin
//! (session_dir) and packages/ipc/endpoint.odin (_private_dir):
//! `$TERM_SESSION_DIR` when set and not empty, else `$TMPDIR` (or `/tmp`)
//! `/term-<uid>`; made 0700 when absent, refused when it is not a directory
//! of this user closed to group and others. The peers dir is held the same
//! way, and each socket is 0600: only this user reaches a link.
//!
//! One link per name per session dir: `peers/<name>.lock` is flock-ed while
//! the link lives (the core.sock.lock pattern). The holder of the lock may
//! remove a socket a dead link left behind; the socket goes when the link
//! ends.

use std::fs::{self, File, OpenOptions};
use std::os::unix::fs::{FileTypeExt, MetadataExt, OpenOptionsExt, PermissionsExt};
use std::os::unix::net::UnixListener;
use std::path::{Path, PathBuf};

const SESSION_DIR_ENV: &str = "TERM_SESSION_DIR";
const PRIVATE_DIR_APP: &str = "term";
const PEERS_DIR: &str = "peers";
const SOCKET_SUFFIX: &str = ".sock";
const LOCK_SUFFIX: &str = ".lock";
const DIR_MODE: u32 = 0o700;
const SOCKET_MODE: u32 = 0o600;
/// sockaddr_un's sun_path, its NUL included.
#[cfg(target_os = "macos")]
pub const SUN_PATH: usize = 104;
/// sockaddr_un's sun_path, its NUL included.
#[cfg(not(target_os = "macos"))]
pub const SUN_PATH: usize = 108;

fn uid() -> u32 {
    rustix::process::getuid().as_raw()
}

/// The session dir, made if absent and checked.
pub fn session_dir() -> Result<PathBuf, String> {
    let dir = match std::env::var_os(SESSION_DIR_ENV).filter(|v| !v.is_empty()) {
        Some(d) => PathBuf::from(d),
        None => {
            let tmp = std::env::var("TMPDIR").unwrap_or_default();
            let tmp = tmp.trim_end_matches('/');
            let tmp = if tmp.is_empty() { "/tmp" } else { tmp };
            PathBuf::from(format!("{tmp}/{PRIVATE_DIR_APP}-{}", uid()))
        }
    };
    ensure_private_dir(&dir)?;
    Ok(dir)
}

/// Makes dir (one level, 0700) when absent; refuses one that is not a
/// directory of this user, or is open to group or others.
fn ensure_private_dir(dir: &Path) -> Result<(), String> {
    match fs::create_dir(dir) {
        Ok(()) => fs::set_permissions(dir, fs::Permissions::from_mode(DIR_MODE))
            .map_err(|e| format!("{}: {e}", dir.display()))?,
        Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => {}
        Err(e) => return Err(format!("{} cannot be created: {e}", dir.display())),
    }
    let meta =
        fs::symlink_metadata(dir).map_err(|e| format!("{} cannot be read: {e}", dir.display()))?;
    if !meta.file_type().is_dir() {
        return Err(format!("{} is not a directory", dir.display()));
    }
    if meta.uid() != uid() {
        return Err(format!("{} belongs to another user", dir.display()));
    }
    if meta.mode() & 0o077 != 0 {
        return Err(format!("{} is open to group or others", dir.display()));
    }
    Ok(())
}

/// The claim on a peer name in a session dir: the lock, then the socket.
pub struct PeerLock {
    socket: PathBuf,
    _lock: File,
}

/// A link's socket; it is removed when this is dropped, before the lock.
pub struct PeerSocket {
    pub listener: UnixListener,
    socket: PathBuf,
    _lock: File,
}

impl Drop for PeerSocket {
    fn drop(&mut self) {
        let _ = fs::remove_file(&self.socket);
    }
}

/// Why a peer name cannot be claimed.
#[derive(Debug)]
pub enum ClaimError {
    /// Another termbridge holds a link to this peer here.
    Busy,
    Other(String),
}

impl std::fmt::Display for ClaimError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            ClaimError::Busy => f.write_str(
                "another termbridge holds this name here already (a link, or a pair-wait)",
            ),
            ClaimError::Other(e) => f.write_str(e),
        }
    }
}

/// Takes the lock on name in session; the socket comes later ([`PeerLock::bind`]).
pub fn lock(session: &Path, name: &str) -> Result<PeerLock, ClaimError> {
    let peers = session.join(PEERS_DIR);
    ensure_private_dir(&peers).map_err(ClaimError::Other)?;
    lock_at(&peers, name)
}

/// Takes the lock `<dir>/<stem>.lock` for the socket `<dir>/<stem>.sock`;
/// dir must already be a private directory of this user.
pub fn lock_at(dir: &Path, stem: &str) -> Result<PeerLock, ClaimError> {
    let socket = dir.join(format!("{stem}{SOCKET_SUFFIX}"));
    let len = socket.as_os_str().len();
    if len + 1 > SUN_PATH {
        return Err(ClaimError::Other(format!(
            "{} is {len} bytes, more than a unix socket path holds ({})",
            socket.display(),
            SUN_PATH - 1
        )));
    }
    let lock_path = dir.join(format!("{stem}{LOCK_SUFFIX}"));
    let lock = OpenOptions::new()
        .create(true)
        .truncate(false)
        .write(true)
        .mode(SOCKET_MODE)
        .open(&lock_path)
        .map_err(|e| ClaimError::Other(format!("{}: {e}", lock_path.display())))?;
    match rustix::fs::flock(&lock, rustix::fs::FlockOperation::NonBlockingLockExclusive) {
        Ok(()) => Ok(PeerLock {
            socket,
            _lock: lock,
        }),
        Err(rustix::io::Errno::WOULDBLOCK) => Err(ClaimError::Busy),
        Err(e) => Err(ClaimError::Other(format!("{}: {e}", lock_path.display()))),
    }
}

impl PeerLock {
    /// Binds the socket (0600, non-blocking), removing one a dead link left.
    pub fn bind(self) -> Result<PeerSocket, ClaimError> {
        match fs::symlink_metadata(&self.socket) {
            Ok(m) if m.file_type().is_socket() => {
                fs::remove_file(&self.socket)
                    .map_err(|e| ClaimError::Other(format!("{}: {e}", self.socket.display())))?;
            }
            Ok(_) => {
                return Err(ClaimError::Other(format!(
                    "{} is there and is not a socket",
                    self.socket.display()
                )));
            }
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
            Err(e) => return Err(ClaimError::Other(format!("{}: {e}", self.socket.display()))),
        }
        let listener = UnixListener::bind(&self.socket)
            .map_err(|e| ClaimError::Other(format!("{}: {e}", self.socket.display())))?;
        fs::set_permissions(&self.socket, fs::Permissions::from_mode(SOCKET_MODE))
            .map_err(|e| ClaimError::Other(format!("{}: {e}", self.socket.display())))?;
        listener
            .set_nonblocking(true)
            .map_err(|e| ClaimError::Other(e.to_string()))?;
        Ok(PeerSocket {
            listener,
            socket: self.socket,
            _lock: self._lock,
        })
    }
}

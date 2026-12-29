//! The node's identity and its peers' pins on disk (docs/SPEC.md §4.1):
//! `$XDG_CONFIG_HOME/term/bridge/identity.key` and
//! `.../bridge/peers/<name>.pub` (`$HOME/.config` without XDG_CONFIG_HOME,
//! the rule src/app/cli/cli_grant_store.odin uses for grants/).
//!
//! Like ssh's StrictModes, a file that someone else could read or change is
//! refused, never repaired or remade: a key file must be a regular file (no
//! symlink), owned by this user, mode 0600; the directories may be written
//! by this user alone. Files are written whole or not at all: a temporary
//! file (0600) is filled, synced, then linked in place, which fails when
//! the name exists (no two writers both think they won), or renamed over it
//! for a replacement.

use std::fs::{self, File, OpenOptions};
use std::io::Write;
use std::os::unix::fs::{MetadataExt, OpenOptionsExt, PermissionsExt};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};

use termbridge_auth::{KEY_LEN, key_text, parse_key_text, public_key};

const IDENTITY_FILE: &str = "identity.key";
const PEERS_DIR: &str = "peers";
const PIN_SUFFIX: &str = ".pub";
const IDENTITY_PREFIX: &str = "x25519-private:";
const IDENTITY_HEADER: &str =
    "# termbridge node identity: the private key; never share this file\n";
const FILE_MODE: u32 = 0o600;
const DIR_MODE: u32 = 0o700;
/// Bits that let someone else read or write a key file.
const FILE_FOREIGN: u32 = 0o077;
/// Bits that let someone else write in a directory.
const DIR_FOREIGN: u32 = 0o022;

/// Where the bridge keeps its files.
#[derive(Clone, Debug)]
pub struct Store {
    bridge: PathBuf,
}

/// A file or directory the store refuses, or an I/O failure, with the path.
#[derive(Debug)]
pub struct StoreError(pub String);

impl std::fmt::Display for StoreError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.0)
    }
}

fn io(path: &Path, e: std::io::Error) -> StoreError {
    StoreError(format!("{}: {e}", path.display()))
}

/// A pinned peer as `peer ls` shows it.
#[derive(Debug)]
pub struct PinEntry {
    pub name: String,
    /// The key, or why the file cannot be used.
    pub key: Result<[u8; KEY_LEN], String>,
}

static TEMP_SEQ: AtomicU64 = AtomicU64::new(0);

impl Store {
    /// The store under the config dir the environment names.
    pub fn from_env() -> Result<Store, StoreError> {
        let config = match std::env::var_os("XDG_CONFIG_HOME").filter(|v| !v.is_empty()) {
            Some(d) => PathBuf::from(d),
            None => match std::env::var_os("HOME").filter(|v| !v.is_empty()) {
                Some(h) => PathBuf::from(h).join(".config"),
                None => return Err(StoreError("neither XDG_CONFIG_HOME nor HOME is set".into())),
            },
        };
        Ok(Store::at(
            config
                .join(format!("term{}", crate::BIN_SUFFIX))
                .join("bridge"),
        ))
    }

    /// The store at bridge (tests).
    pub fn at(bridge: PathBuf) -> Store {
        Store { bridge }
    }

    fn peers(&self) -> PathBuf {
        self.bridge.join(PEERS_DIR)
    }

    fn pin_path(&self, name: &str) -> PathBuf {
        self.peers().join(format!("{name}{PIN_SUFFIX}"))
    }

    /// This node's private key, made on first use. A file that is there but
    /// unsafe or unreadable is refused, never remade.
    pub fn identity(&self) -> Result<([u8; KEY_LEN], bool), StoreError> {
        let path = self.bridge.join(IDENTITY_FILE);
        if let Some(text) = read_key_file(&path)? {
            return Ok((parse_identity(&path, &text)?, false));
        }
        ensure_dir(&self.bridge)?;
        let mut private = [0u8; KEY_LEN];
        getrandom::fill(&mut private)
            .map_err(|e| StoreError(format!("the OS gave no random bytes: {e}")))?;
        let text = format!(
            "{IDENTITY_HEADER}{IDENTITY_PREFIX}{}\n",
            termbridge_auth::b64(&private)
        );
        match write_new(&path, text.as_bytes()) {
            Ok(()) => Ok((private, true)),
            // Another termbridge made one first: take that.
            Err(WriteNew::Exists) => {
                let text = read_key_file(&path)?
                    .ok_or_else(|| StoreError(format!("{}: vanished", path.display())))?;
                Ok((parse_identity(&path, &text)?, false))
            }
            Err(WriteNew::Io(e)) => Err(e),
        }
    }

    /// The pinned key of name, if pinned.
    pub fn pin(&self, name: &str) -> Result<Option<[u8; KEY_LEN]>, StoreError> {
        let path = self.pin_path(name);
        match read_key_file(&path)? {
            None => Ok(None),
            Some(text) => Ok(Some(parse_pin(&path, &text)?)),
        }
    }

    /// Every pin, sorted by name; a file that cannot be used says why.
    pub fn pins(&self) -> Result<Vec<PinEntry>, StoreError> {
        let dir = self.peers();
        let entries = match fs::read_dir(&dir) {
            Ok(e) => e,
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(Vec::new()),
            Err(e) => return Err(io(&dir, e)),
        };
        check_dir(&dir)?;
        let mut out = Vec::new();
        for e in entries {
            let e = e.map_err(|e| io(&dir, e))?;
            let file = e.file_name();
            let Some(name) = file.to_str().and_then(|f| f.strip_suffix(PIN_SUFFIX)) else {
                continue;
            };
            if name.starts_with('.') {
                continue; // a write in progress
            }
            let path = e.path();
            let key = match read_key_file(&path) {
                Ok(Some(text)) => parse_pin(&path, &text).map_err(|e| e.0),
                Ok(None) => continue,
                Err(e) => Err(e.0),
            };
            out.push(PinEntry {
                name: name.to_owned(),
                key,
            });
        }
        out.sort_by(|a, b| a.name.cmp(&b.name));
        Ok(out)
    }

    /// Pins key as name. An existing pin with another key needs replace; a
    /// key pinned under another name, or this node's own, is refused.
    /// Ok(false) when the same pin was there already.
    pub fn add_pin(
        &self,
        name: &str,
        key: [u8; KEY_LEN],
        replace: bool,
    ) -> Result<bool, StoreError> {
        let (own, _) = self.identity()?;
        if public_key(&own) == key {
            return Err(StoreError(
                "that key is this node's own (term-bridge id)".into(),
            ));
        }
        for p in self.pins()? {
            match p.key {
                Ok(k) if k == key && p.name != name => {
                    return Err(StoreError(format!(
                        "that key is pinned already as {:?}",
                        p.name
                    )));
                }
                Err(why) if p.name != name => {
                    return Err(StoreError(format!(
                        "peer {:?}: {why}; fix or remove it first",
                        p.name
                    )));
                }
                _ => {}
            }
        }
        match self.pin(name)? {
            Some(old) if old == key => return Ok(false),
            Some(_) if !replace => {
                return Err(StoreError(format!(
                    "peer {name:?} is pinned to another key (use --replace)"
                )));
            }
            _ => {}
        }
        ensure_dir(&self.bridge)?;
        ensure_dir(&self.peers())?;
        let path = self.pin_path(name);
        let text = format!("{}\n", key_text(&key));
        if replace {
            write_replace(&path, text.as_bytes())?;
        } else {
            match write_new(&path, text.as_bytes()) {
                Ok(()) => {}
                Err(WriteNew::Exists) => {
                    return Err(StoreError(format!(
                        "peer {name:?} was pinned meanwhile; run peer ls"
                    )));
                }
                Err(WriteNew::Io(e)) => return Err(e),
            }
        }
        Ok(true)
    }

    /// Forgets name's pin; Ok(false) when there was none.
    pub fn remove_pin(&self, name: &str) -> Result<bool, StoreError> {
        let path = self.pin_path(name);
        match fs::symlink_metadata(&path) {
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(false),
            Err(e) => return Err(io(&path, e)),
            Ok(_) => {}
        }
        check_dir(&self.peers())?;
        fs::remove_file(&path).map_err(|e| io(&path, e))?;
        sync_dir(&self.peers())?;
        Ok(true)
    }
}

fn uid() -> u32 {
    rustix::process::getuid().as_raw()
}

/// A key file's text, None when absent; refused when unsafe.
/// Opens with O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC and validates via fstat on
/// the opened FD to avoid check-then-open symlink/FIFO TOCTOU races.
fn read_key_file(path: &Path) -> Result<Option<String>, StoreError> {
    use rustix::fs::{Mode, OFlags};
    use std::io::Read as _;
    let fd = match rustix::fs::open(
        path,
        OFlags::RDONLY | OFlags::NOFOLLOW | OFlags::NONBLOCK | OFlags::CLOEXEC,
        Mode::empty(),
    ) {
        Ok(fd) => fd,
        Err(rustix::io::Errno::NOENT) => return Ok(None),
        Err(rustix::io::Errno::LOOP) => {
            return Err(StoreError(format!(
                "{}: not a regular file (a symlink?)",
                path.display()
            )));
        }
        Err(e) => return Err(io(path, std::io::Error::from(e))),
    };
    if let Some(dir) = path.parent() {
        check_dir(dir)?;
    }
    let mut file = File::from(fd);
    let meta = file.metadata().map_err(|e| io(path, e))?;
    if !meta.file_type().is_file() {
        return Err(StoreError(format!(
            "{}: not a regular file (a symlink?)",
            path.display()
        )));
    }
    if meta.uid() != uid() {
        return Err(StoreError(format!(
            "{}: owned by uid {}, not this user",
            path.display(),
            meta.uid()
        )));
    }
    let mode = meta.mode() & 0o777;
    if mode & FILE_FOREIGN != 0 {
        return Err(StoreError(format!(
            "{}: mode {mode:03o} lets others read or change it (chmod 600)",
            path.display()
        )));
    }
    let mut text = String::new();
    file.read_to_string(&mut text).map_err(|e| io(path, e))?;
    Ok(Some(text))
}

fn parse_identity(path: &Path, text: &str) -> Result<[u8; KEY_LEN], StoreError> {
    use termbridge_auth::b64;
    let mut keys = text
        .lines()
        .filter(|l| !l.starts_with('#') && !l.trim().is_empty());
    let line = keys.next().unwrap_or("");
    let parsed = line
        .strip_prefix(IDENTITY_PREFIX)
        .and_then(|b| parse_key_text(&format!("{}{b}", termbridge_auth::KEY_TEXT_PREFIX)));
    match (parsed, keys.next()) {
        (Some(k), None) if b64(&k) == line[IDENTITY_PREFIX.len()..] => Ok(k),
        _ => Err(StoreError(format!(
            "{}: not one {IDENTITY_PREFIX}<base64 of 32 bytes> line; it is kept as it is",
            path.display()
        ))),
    }
}

fn parse_pin(path: &Path, text: &str) -> Result<[u8; KEY_LEN], StoreError> {
    let mut lines = text.lines().filter(|l| !l.trim().is_empty());
    match (lines.next().and_then(parse_key_text), lines.next()) {
        (Some(k), None) => Ok(k),
        _ => Err(StoreError(format!(
            "{}: not one x25519:<base64 of 32 bytes> line",
            path.display()
        ))),
    }
}

/// Makes dir (0700) when absent; refuses one others may write in.
fn ensure_dir(dir: &Path) -> Result<(), StoreError> {
    match fs::symlink_metadata(dir) {
        Ok(_) => check_dir(dir),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => {
            fs::create_dir_all(dir).map_err(|e| io(dir, e))?;
            fs::set_permissions(dir, fs::Permissions::from_mode(DIR_MODE)).map_err(|e| io(dir, e))
        }
        Err(e) => Err(io(dir, e)),
    }
}

fn check_dir(dir: &Path) -> Result<(), StoreError> {
    let meta = fs::symlink_metadata(dir).map_err(|e| io(dir, e))?;
    if !meta.file_type().is_dir() {
        return Err(StoreError(format!(
            "{}: not a directory (a symlink?)",
            dir.display()
        )));
    }
    if meta.uid() != uid() {
        return Err(StoreError(format!(
            "{}: owned by uid {}, not this user",
            dir.display(),
            meta.uid()
        )));
    }
    let mode = meta.mode() & 0o777;
    if mode & DIR_FOREIGN != 0 {
        return Err(StoreError(format!(
            "{}: mode {mode:03o} lets others add or swap files (chmod 700)",
            dir.display()
        )));
    }
    Ok(())
}

enum WriteNew {
    Exists,
    Io(StoreError),
}

/// A synced temporary file (0600) beside path, holding bytes.
fn temp_beside(path: &Path, bytes: &[u8]) -> Result<PathBuf, StoreError> {
    let dir = path.parent().unwrap_or(Path::new("."));
    let name = path.file_name().and_then(|n| n.to_str()).unwrap_or("file");
    let tmp = dir.join(format!(
        ".{name}.tmp.{}.{}",
        std::process::id(),
        TEMP_SEQ.fetch_add(1, Ordering::Relaxed)
    ));
    let mut f: File = OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(FILE_MODE)
        .open(&tmp)
        .map_err(|e| io(&tmp, e))?;
    let r = f.write_all(bytes).and_then(|()| f.sync_all());
    if let Err(e) = r {
        let _ = fs::remove_file(&tmp);
        return Err(io(&tmp, e));
    }
    Ok(tmp)
}

/// Writes bytes to path only if path does not exist.
fn write_new(path: &Path, bytes: &[u8]) -> Result<(), WriteNew> {
    let tmp = temp_beside(path, bytes).map_err(WriteNew::Io)?;
    let linked = fs::hard_link(&tmp, path);
    let _ = fs::remove_file(&tmp);
    match linked {
        Ok(()) => sync_dir(path.parent().unwrap_or(Path::new("."))).map_err(WriteNew::Io),
        Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => Err(WriteNew::Exists),
        Err(e) => Err(WriteNew::Io(io(path, e))),
    }
}

/// Writes bytes to path, replacing what is there in one step.
fn write_replace(path: &Path, bytes: &[u8]) -> Result<(), StoreError> {
    let tmp = temp_beside(path, bytes)?;
    if let Err(e) = fs::rename(&tmp, path) {
        let _ = fs::remove_file(&tmp);
        return Err(io(path, e));
    }
    sync_dir(path.parent().unwrap_or(Path::new(".")))
}

fn sync_dir(dir: &Path) -> Result<(), StoreError> {
    File::open(dir)
        .and_then(|d| d.sync_all())
        .map_err(|e| io(dir, e))
}

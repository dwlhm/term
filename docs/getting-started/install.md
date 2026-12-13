# Installation

Term distributes two artifacts depending on your platform:
- **Linux Headless (`x86_64`, `aarch64`)** — `termctl` + internal helpers (`termd`, `term-bridge`) linked against standard system `glibc`. Zero GUI libraries, zero Nix required.
- **macOS (`arm64`)** — Standalone `Term.app` bundle containing both the Metal GPU viewer and the headless CLI stack.

---

## Linux Server / Headless (Prebuilt)

1. Download the tarball matching your architecture (`x86_64` or `aarch64`) from [GitHub Releases](https://github.com/dwlhm/term/releases):

   ```bash
   VER="<version>"   # e.g. 0.5.0
   ARCH="$(uname -m)"
   curl -fsSLO "https://github.com/dwlhm/term/releases/download/v${VER}/term-headless-${VER}-linux-${ARCH}.tar.gz"
   curl -fsSLO "https://github.com/dwlhm/term/releases/download/v${VER}/SHA256SUMS.txt"
   sha256sum -c --ignore-missing SHA256SUMS.txt
   ```

2. Extract and run the installer:

   ```bash
   tar -xzf "term-headless-${VER}-linux-${ARCH}.tar.gz"
   cd "term-headless-${VER}-linux-${ARCH}"

   # User-local install (recommended on shared servers)
   ./install.sh --headless --prefix "$HOME/.local"

   # Or system-wide install
   sudo ./install.sh --headless
   ```

3. Ensure `$HOME/.local/bin` (or `/usr/local/bin`) is on your `PATH`, then verify:

   ```bash
   termctl --version
   termctl status
   ```

### Uninstall (Linux)

```bash
./install.sh --uninstall --prefix "$HOME/.local"
```

---

## macOS (Apple Silicon)

### Option 1: Disk Image (`.dmg`) — Recommended
1. Download `Term.dmg` from [GitHub Releases](https://github.com/dwlhm/term/releases).
2. Open the `.dmg` and drag `Term.app` into `/Applications`.

### Option 2: Portable Archive (`.tar.gz` / `.zip`)
1. Download `term-macos-arm64.tar.gz` or `Term-portable.zip`.
2. Extract and move `Term.app` into `/Applications`.

### Putting `termctl` on your `PATH` (macOS)

```bash
ln -sf /Applications/Term.app/Contents/MacOS/termctl /usr/local/bin/termctl
```

> **Gatekeeper note:** Open-source releases use ad-hoc codesigning. If macOS warns about an unidentified developer on first launch, right-click `Term.app` → **Open**, or run:
> ```bash
> xattr -d com.apple.quarantine /Applications/Term.app
> ```

---

## Building from Source

### Linux Headless (No GUI Dependencies)

Prerequisites:
- `clang`, `make`, `libpam0g-dev`, `zlib1g-dev`, `python3`
- Rust toolchain (`rustc`, `cargo`)
- Odin compiler (`dev-2026-10`, pinned in `flake.lock`)

```bash
git clone https://github.com/dwlhm/term.git
cd term
CC=clang make headless
./scripts/install-linux.sh --headless --prefix "$HOME/.local"
```

### macOS (Apple Silicon)

Prerequisites: [Nix](https://nixos.org/download) with flakes enabled and Xcode Command Line Tools. `flake.nix` pins the full toolchain (Odin, wgpu-native, SDL3, FreeType, HarfBuzz, Rust).

```bash
git clone https://github.com/dwlhm/term.git
cd term
nix develop -c make bundle     # builds bin/Term.app
nix develop -c make install    # installs to /Applications/Term.app
```

---

## Next Steps

- [Quickstart](quickstart.md) — Create and drive your first session.
- [Linux Server Deployment](../guides/server.md) — Production tips for running Term on servers.

# Remote Peers & SSH Auto-Bridge

Term connects machines using a **symmetric WireGuard-style model**:
- There is no "server" vs. "client", no IP address, and no open listening port.
- Every node is identified solely by its static **X25519 public key** (`$XDG_CONFIG_HOME/term/bridge/identity.key`, mode `0600`).
- Transport is whatever PTY channel you already use (`ssh`, `docker exec`, `kubectl exec`, `mosh`, jumpboxes).
- When two pinned Term nodes meet over a PTY, they automatically perform a **Noise `XX_25519_ChaChaPoly_SHA256`** handshake inside in-band `OSC 8402` frames and expose `$TERM_SESSION_DIR/peers/<name>.sock` (`0600`).
- Every remote peer starts **default-deny**: inbound requests are rejected with `Forbidden` unless explicitly granted via a `term.define` contract.

---

## Prerequisites

- Term installed on both machines (e.g. macOS laptop + Linux server).
- SSH access from your laptop to the server.

---

## Step 1: Exchange Public Keys

On your **server**:

```bash
termctl peer id
# x25519:<SERVER_PUBLIC_KEY>
```

On your **laptop**:

```bash
termctl peer id
# x25519:<LAPTOP_PUBLIC_KEY>
```

---

## Step 2: Pin Keys and Grant Permissions

### On your laptop (outbound access only)
Pin the server's public key with default-deny for inbound requests (no OS auth required):

```bash
termctl peer add prod x25519:<SERVER_PUBLIC_KEY>
```

### On your server (allow your laptop to observe/control sessions)
Create a declarative contract file, e.g. `laptop.lua`:

```lua
-- laptop.lua
return term.define {
  name = "laptop",
  peer = {
    key = "x25519:<LAPTOP_PUBLIC_KEY>",
  },
  allow = {
    observe = { sessions = "any", expiry = "24h" },
    act     = { sessions = "own", expiry = "24h" },
    spawn   = { max = 4,          expiry = "24h" },
  },
}
```

Apply it on the server (prompts for OS authentication via PAM/Touch ID when `allow` is present):

```bash
termctl peer add laptop.lua
```

> See [Grants & `term.define`](../reference/grants.md) for all permission classes (`spawn`, `observe`, `act`, `shape`, `kill`) and session selectors.

---

## Step 3: Trigger Auto-Bridge Over SSH

There is no manual `link` command. The bridge runs while a `termctl attach` client on the server is shown inside a local Term session: the server's `termctl` announces itself over the SSH terminal and the local core answers. `termctl new -a` creates a server session and attaches to it in one step:

```bash
# On your laptop: open a local Term session that runs SSH into a new server session
termctl new --name prod-link -- ssh user@server -t termctl new -a

# Or attach to a server session that already exists (here one named "shell")
termctl new --name prod-link -- ssh user@server -t termctl shell attach
```

The bridge lasts as long as that attach: detaching (`~.`), the server session ending, or SSH dropping closes it. Run the same command again to bring it back. A Term session on the server is not enough by itself: only the attach client reads the SSH terminal and forwards to the server's core.

Within a moment, both nodes complete the Noise `XX` handshake over `OSC 8402` and expose `$TERM_SESSION_DIR/peers/<name>.sock`. Verify on either side:

```bash
termctl peer ls
```

Non-Term terminals (e.g. plain Ghostty/iTerm without a local Term session wrapping SSH) silently ignore `OSC 8402` without corrupting display output.

---

## Step 4: Use `termctl --peer <name>`

Once bridged, target the remote node using `--peer <name>` (or `TERM_PEER=<name>`):

```bash
termctl --peer prod ls
termctl --peer prod shell read --last
termctl --peer prod new --name deploy -- ./deploy.sh
termctl --peer prod deploy read --until finish -t 5m
```

To show a server session in a tab of Term.app, the same way, use `term --peer` ([`term` reference](../reference/term.md)):

```bash
term --peer prod shell attach              # session "shell" of prod, in a tab here
term --peer prod tab new -- htop           # runs on prod, shown here
```

The tab is titled `prod: …`. Once a session of prod is shown, prod's other sessions also show in Background Sessions (⌥⌘A) while the bridge lasts. When the bridge drops, the tab reads `prod (lost): …` and comes back by itself when the bridge returns. Closing the tab never ends the program on prod.

---

## Step 5: Audit & Instant Revocation

Inspect inbound authorization decisions on the server:

```bash
termctl grant log --client laptop -n 20
```

Revoke access immediately (never requires OS auth):

```bash
# Drop grant & cut active streams, but keep the pinned key
termctl peer revoke laptop

# Or remove pin, grant, and tear down the bridge immediately
termctl peer rm laptop
```

When the underlying SSH session ends (`termctl prod-link kill` or network drop), `term-bridge` closes all streams, removes `$TERM_SESSION_DIR/peers/<name>.sock`, and exits cleanly.

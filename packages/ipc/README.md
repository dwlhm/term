# IPC Package (`packages/ipc`)

The `packages/ipc` package provides a standalone, robust, zero-allocation Unix domain socket communication foundation for the `term` architecture.

It is strictly decoupled from `term` feature semantics: it imports only `base:` and `core:` stdlib packages, linking OS primitives via system libc where necessary.

---

## 1. Core Abstractions

The package exposes three primary communication models and an asynchronous poll loop:

```
+--------------------------------------------------------------------------+
|                               Poll_Set                                   |
|             (kqueue on Darwin / poll on Linux, wake pipe)                |
+---------------------+-------------------------------+--------------------+
                      |                               |
              +-------v-------+               +-------v-------+
              |    Server     |               |     Link      |
              | (1-to-N, RPC) |               | (1-to-1, P2P) |
              +-------^-------+               +---------------+
                      |
              +-------+-------+
              |    Client     |
              |  (Request/    |
              |   Response)   |
              +---------------+
```

### `Server` & `Client` (1-to-N Multiplexed RPC)
- **`Server`**: Listens on a Unix socket, manages a fixed preallocated pool of peer slots (`Server_Opts.max_peers`). Dispatches requests strictly matched against a declarative `Protocol` message catalog.
- **`Client`**: Synchronous or event-driven RPC client with automatic server startup (`start` argv options) and per-request timeout. Channels and 32-bit request IDs (`req`) ensure replies never cross-talk.
- **Wire Framing**: 9-byte header `[kind u8][channel u32][length u32]`, followed by payload up to 1 MiB.

### `Link` (1-to-1 Streaming Duplex Connection)
- Designed for continuous streaming and lifecycle handoffs (e.g. terminal multiplexer core ↔ holder).
- Automatic reconnection absorption: the caller can queue data immediately after dialing without waiting for the internal two-way `HELLO` handshake to settle.
- Buffered control channel and bulk data channel separation with credit-based flow control.

### `Poll_Set` (High-Performance Event Loop)
- Wraps OS event multiplexing (`kqueue` on macOS/Darwin, `poll` on Linux).
- `poll_set_watch` reports `Readable`, `Writable` and, once, `Ended` with its reason (`Hangup`, `Error`, `Invalid`); a watch may also carry a deadline (`poll_set_due`).
- Supports async-signal-safe waking (`poll_set_wake_fd` + `poll_set_poke_fd`; see `api_poll.odin` for the block/clear/restore/unblock teardown contract).

---

## 2. Security & Invariants (K2 Boundary)

1. **Strict Peer Identity (`_peer_uid`)**:
   - Darwin: `getpeereid`. Linux: `SO_PEERCRED`.
   - Connections from any effective UID different from the process UID are rejected immediately at `accept()` / `dial()`.
2. **Endpoint Validation (`private_dir`, `_endpoint_path`)**:
   - Socket directories must be owned by the caller's UID and have strict permissions (`0700`, no group/other access).
   - Symlinks in the socket directory path are rejected.
3. **Stale Socket Healing (`_bind_listener`)**:
   - Safely differentiates between live listeners and dead processes left behind.
   - Probes existing sockets 3 times with 50 ms backoff before considering them stale, preventing unlinking during temporary listen backlog congestion.
4. **Inode-Guarded Cleanup (`_unlink_if_ours`)**:
   - Unlinks socket paths on shutdown only if the target file's inode still matches the inode recorded at bind time, preventing accidental unlinking if replaced.
5. **File Descriptor Passing (`stream_fd.odin`, P42–P45)**:
   - `server_stream_fd` sends one fd (a dup; the caller keeps its own) with a message on a stream channel via `SCM_RIGHTS`, as transport kind `STREAM_FD` (255, reserved like 0..2 for every protocol).
   - Only a client opened with `Client_Opts.accept_fds` takes it (`Stream_Fd` event; the receiver owns and closes the fd). Every other connection — the server side included — closes any fd that arrives and treats the peer as a protocol error, so no peer can make a process hold an fd.
   - At most `STREAM_MAX_FDS` (8) wait on either side; queued fds are closed when a connection detaches or is freed; received fds are made close-on-exec.
   - Fd messages are ordered among themselves but travel with control frames, ahead of a channel's DATA: pair an fd with what it belongs to by an id in its body.

---

## 3. Allocation & Performance Characteristics

- **Zero-Allocation Steady State**: Buffer pools and connection slots are allocated during initialization (`server_open`, `client_open`, `link_dial`, `poll_set_init`). Routine message processing, event polling, and framing perform zero heap allocations.
- **Flow Control & Backpressure**: Sockets apply windowed buffering (`STREAM_WINDOW`) preventing slow readers from consuming unbounded server memory.

---

## 4. Verification

The package boundary and contracts are verified continuously:
- **Unit & Property Tests**: `make test-ipc` (runs `packages/ipc`, `packages/ipc/tests`, and `packages/ipc/contract`).
- **Boundary Import Check (P38)**: Enforced in `make check` via `packages/ipc/tests/imports_test.odin`.

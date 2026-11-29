#!/usr/bin/env python3
"""Real-run sandbox test for live command block stitching (W3-4a).

Exercises:
1. `seq 1 5` -> block {cmd: "seq 1 5", output: 5 lines, exit: 0}
2. `printf '%0300d\\n' 0` -> 1 logical line on 80 cols
3. `false` -> exit 1
4. `nvim -u NONE` then `:q` -> alt-screen marker block
4b. One 1.5 MB soft-wrapped line -> partials + complete reassemble to 1500000 bytes
5. Memory budget check: Core RSS before and after `seq 1 200000` (ps -o rss)
"""
import os
import shutil
import struct
import subprocess
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import session_wire

MSG_BLOCK = 120

def read_str(b, off):
    (n,) = struct.unpack_from("<I", b, off)
    off += 4
    s = b[off:off+n].decode("utf-8", errors="replace")
    return s, off + n

def decode_block_event(p):
    off = 4  # Channel 0 frame header has u32 req (0 for notices)
    sid, bid, kind, src = struct.unpack_from("<IIBB", p, off)
    off += 10
    cmd, off = read_str(p, off)
    has_code, exit_code, status = struct.unpack_from("<?ib", p, off)
    off += 6
    cwd, off = read_str(p, off)
    started_ns, ended_ns, alt, cont_head, cont_tail = struct.unpack_from("<qq???", p, off)
    off += 19
    (lines_len,) = struct.unpack_from("<I", p, off)
    off += 4
    lines = []
    for _ in range(lines_len):
        l, off = read_str(p, off)
        lines.append(l)
    return {
        "session_id": sid,
        "block_id": bid,
        "kind": kind,
        "source": src,
        "command": cmd,
        "has_exit_code": has_code,
        "exit_code": exit_code,
        "status": status,
        "cwd": cwd,
        "started_ns": started_ns,
        "ended_ns": ended_ns,
        "alt": alt,
        "cont_head": cont_head,
        "cont_tail": cont_tail,
        "lines": lines,
    }

def drain_blocks(link, duration=1.0):
    deadline = time.time() + duration
    drained = []
    while time.time() < deadline:
        f = link.next(timeout=0.1)
        if f is not None and f[0] == MSG_BLOCK:
            drained.append(decode_block_event(f[2]))
    return drained

def wait_for_block(link, timeout=15.0):
    deadline = time.time() + timeout
    while time.time() < deadline:
        f = link.next(timeout=1.0)
        if f is None:
            continue
        kind, channel, payload = f
        if kind == MSG_BLOCK:
            return decode_block_event(payload)
    raise TimeoutError("timed out waiting for MSG_BLOCK")

def wait_for_complete(link, timeout=60.0):
    parts = []
    deadline = time.time() + timeout
    while time.time() < deadline:
        f = link.next(timeout=1.0)
        if f is None or f[0] != MSG_BLOCK:
            continue
        ev = decode_block_event(f[2])
        parts.append(ev)
        if ev["kind"] == 1:
            return parts
    raise TimeoutError("timed out waiting for the Complete block")

def get_core_pid(sbx_dir):
    lock_file = os.path.join(sbx_dir, "core.sock.lock")
    res = subprocess.run(["lsof", "-t", lock_file], capture_output=True, text=True)
    out = res.stdout.strip()
    return int(out.split()[0]) if out else None

def get_rss_kb(pid):
    res = subprocess.run(["ps", "-o", "rss=", "-p", str(pid)], capture_output=True, text=True)
    out = res.stdout.strip()
    return int(out) if out else 0

def main():
    root = os.path.abspath(os.path.join(os.path.dirname(__file__), "../.."))
    if len(sys.argv) > 1 and sys.argv[1]:
        arg_path = sys.argv[1]
        if not os.path.isabs(arg_path):
            arg_path = os.path.abspath(arg_path)
        if arg_path.endswith("term"):
            termctl = os.path.join(os.path.dirname(arg_path), "termctl")
        else:
            termctl = arg_path
    else:
        termctl = os.path.join(root, "bin/termctl")

    custom_sbx = "TERM_SESSION_DIR" in os.environ
    sbx_dir = os.environ.get("TERM_SESSION_DIR", f"/tmp/w34-{os.getpid()}")
    os.makedirs(sbx_dir, mode=0o700, exist_ok=True)
    os.chmod(sbx_dir, 0o700)
    env = dict(os.environ, TERM_SESSION_DIR=sbx_dir)

    print(f"=== Starting sandbox in {sbx_dir} ===")
    print(f"Using termctl binary: {termctl}")
    try:
        # Start new interactive session zsh -l
        res = subprocess.run([termctl, "new", "--", "zsh", "-l"], env=env, capture_output=True, text=True, check=True)
        sid = res.stdout.strip()
        print(f"Started session ID: {sid}")

        sock_path = os.path.join(sbx_dir, "core.sock")
        link = session_wire.Link(sock_path, timeout=5.0)
        print("Connected wire link to core.sock")
        link.block_sub(int(sid), True)
        print(f"Subscribed to blocks for session {sid}")

        # Allow shell integration to finish initial prompt and drain startup block
        init_blocks = drain_blocks(link, duration=1.5)
        print(f"Drained {len(init_blocks)} startup block(s)")

        core_pid = get_core_pid(sbx_dir)
        print(f"Core process PID: {core_pid}")

        # 1. seq 1 5
        print("\n--- Test 1: seq 1 5 ---")
        subprocess.run([termctl, "send", sid, "seq 1 5\n"], env=env, check=True)
        b1 = wait_for_block(link)
        print(f"Block 1: id={b1['block_id']}, cmd={b1['command']!r}, exit={b1['exit_code']}, status={b1['status']}, alt={b1['alt']}")
        print(f"Lines count: {len(b1['lines'])}")
        for idx, line in enumerate(b1['lines']):
            print(f"  [{idx}]: {line!r}")
        assert "seq 1 5" in b1["command"] or b1["command"] == "seq 1 5", f"unexpected cmd: {b1['command']}"
        assert b1["exit_code"] == 0, f"unexpected exit: {b1['exit_code']}"
        assert b1["lines"] == ["1", "2", "3", "4", "5"], f"unexpected lines: {b1['lines']}"
        print("Test 1 PASS!")

        # 2. printf '%0300d\n' 0
        print("\n--- Test 2: printf '%0300d\\n' 0 ---")
        subprocess.run([termctl, "send", sid, "printf '%0300d\\n' 0\n"], env=env, check=True)
        b2 = wait_for_block(link)
        print(f"Block 2: id={b2['block_id']}, cmd={b2['command']!r}, exit={b2['exit_code']}, status={b2['status']}, alt={b2['alt']}")
        print(f"Lines count: {len(b2['lines'])}")
        assert len(b2["lines"]) == 1, f"expected 1 logical line, got {len(b2['lines'])}"
        assert len(b2["lines"][0]) == 300, f"expected 300 chars, got {len(b2['lines'][0])}"
        assert b2["exit_code"] == 0, f"unexpected exit: {b2['exit_code']}"
        print(f"  Line length: {len(b2['lines'][0])} (soft-wrap properly joined into 1 logical line)")
        print("Test 2 PASS!")

        # 3. false
        print("\n--- Test 3: false ---")
        subprocess.run([termctl, "send", sid, "false\n"], env=env, check=True)
        b3 = wait_for_block(link)
        print(f"Block 3: id={b3['block_id']}, cmd={b3['command']!r}, exit={b3['exit_code']}, status={b3['status']}, alt={b3['alt']}")
        print(f"Lines count: {len(b3['lines'])}")
        assert b3["exit_code"] == 1, f"expected exit 1, got {b3['exit_code']}"
        assert b3["status"] == 1, f"expected status 1 (Error), got {b3['status']}"
        print("Test 3 PASS!")

        # 4. nvim -u NONE then :q
        print("\n--- Test 4: nvim -u NONE then :q ---")
        subprocess.run([termctl, "send", sid, "nvim -u NONE\n"], env=env, check=True)
        time.sleep(1.0)
        subprocess.run([termctl, "send", sid, ":q\n"], env=env, check=True)
        b4 = wait_for_block(link)
        print(f"Block 4: id={b4['block_id']}, cmd={b4['command']!r}, exit={b4['exit_code']}, status={b4['status']}, alt={b4['alt']}")
        print(f"Lines count: {len(b4['lines'])}")
        assert b4["alt"] == True, f"expected alt=True, got {b4['alt']}"
        assert len(b4["lines"]) == 0, f"expected 0 lines for alt-screen marker, got {len(b4['lines'])}"
        print("Test 4 PASS!")

        # 4b. One 1.5 MB soft-wrapped line: every byte arrives, split across partials (R19)
        print("\n--- Test 4b: head -c 1500000 /dev/zero | tr '\\0' a; echo ---")
        subprocess.run([termctl, "send", sid, "head -c 1500000 /dev/zero | tr '\\0' a; echo\n"], env=env, check=True)
        parts = wait_for_complete(link)
        reassembled = "".join("".join(ev["lines"]) for ev in parts)
        print(f"Events: {[(ev['kind'], len(ev['lines'])) for ev in parts]}, reassembled length: {len(reassembled)}")
        assert parts[-1]["exit_code"] == 0, f"unexpected exit: {parts[-1]['exit_code']}"
        assert len(reassembled) == 1500000, f"reassembled length {len(reassembled)} != 1500000"
        assert set(reassembled) <= {"a"}, "reassembled line has foreign bytes"
        assert len(parts) > 1 and parts[0]["cont_tail"] and parts[1]["cont_head"], "the line was not split across partials"
        assert all(ev["cont_tail"] for ev in parts[:-1]) and not parts[-1]["cont_tail"], "cont_tail flags"
        assert not parts[0]["cont_head"], "first event must not continue a line"
        print("Test 4b PASS!")

        # 5. Memory budget check: Core RSS before and after 3 runs of `seq 1 200000`
        print("\n--- Test 5: Core RSS over 3 runs of seq 1 200000 ---")
        assert core_pid, "core_pid must be available for RSS checks"
        rss_idle = get_rss_kb(core_pid)
        print(f"Core RSS idle before seq: {rss_idle} KB ({rss_idle / 1024:.2f} MB)")

        rss_runs = []
        for run_idx in range(1, 4):
            subprocess.run([termctl, "send", sid, "seq 1 200000\n"], env=env, check=True)
            partial_count = 0
            final_block = None
            while True:
                b = wait_for_block(link, timeout=30.0)
                if b["kind"] == 2:  # Partial
                    partial_count += 1
                elif b["kind"] == 1:  # Complete
                    final_block = b
                    break
            assert final_block is not None
            assert final_block["exit_code"] == 0
            time.sleep(1.0)
            cur_rss = get_rss_kb(core_pid)
            rss_runs.append(cur_rss)
            print(f"Run {run_idx}: received {partial_count} partials, Complete block id={final_block['block_id']}, RSS={cur_rss} KB")

        rss1, rss2, rss3 = rss_runs[0], rss_runs[1], rss_runs[2]
        delta2 = rss2 - rss1
        delta3 = rss3 - rss1
        print(f"RSS run 1: {rss1} KB | run 2: {rss2} KB (delta: {delta2:+d} KB) | run 3: {rss3} KB (delta: {delta3:+d} KB)")
        assert delta2 <= 512, f"Run 2 RSS increased by {delta2} KB > 512 KB threshold"
        assert delta3 <= 512, f"Run 3 RSS increased by {delta3} KB > 512 KB threshold"
        print("Memory budget check PASS: RSS is stable across consecutive large runs (delta <= 512 KB)!")

        print("\nALL REAL-RUN SANDBOX TESTS PASSED SUCCESSFULLY!")

        subprocess.run([termctl, "kill", sid], env=env, check=True)
        link.close()
    finally:
        if not custom_sbx:
            shutil.rmtree(sbx_dir, ignore_errors=True)

if __name__ == "__main__":
    main()

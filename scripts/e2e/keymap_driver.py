#!/usr/bin/env python3
"""Linux SDL3 keymap e2e driver (X11 via Xvfb+xdotool, Wayland via sway+wtype)."""

import json
import os
import select
import shutil
import subprocess
import sys
import tempfile
import time
from dataclasses import dataclass, field
from typing import Any, Optional


@dataclass
class CaseResult:
    case_id: str
    backend: str
    layout: str
    status: str  # "PASS", "FAIL", "SKIP"
    sdl_summary: str
    km_summary: str
    detail: str = ""
    events: list[dict[str, Any]] = field(default_factory=list)


class ProbeSession:
    def __init__(self, proc: subprocess.Popen[bytes]):
        self.proc = proc
        self.raw_buf = b""

    def read_event(self, timeout: float = 5.0) -> Optional[dict[str, Any]]:
        assert self.proc.stdout is not None
        fd = self.proc.stdout.fileno()
        deadline = time.monotonic() + timeout
        while True:
            nl = self.raw_buf.find(b"\n")
            if nl != -1:
                line = self.raw_buf[:nl].decode("utf-8", errors="replace").strip()
                self.raw_buf = self.raw_buf[nl + 1 :]
                if line:
                    return json.loads(line)
                continue
            rem = deadline - time.monotonic()
            if rem <= 0:
                return None
            r, _, _ = select.select([fd], [], [], rem)
            if not r:
                return None
            chunk = os.read(fd, 4096)
            if not chunk:
                return None
            self.raw_buf += chunk

    def wait_for(self, predicate, timeout: float = 5.0) -> tuple[Optional[dict[str, Any]], list[dict[str, Any]]]:
        collected: list[dict[str, Any]] = []
        deadline = time.monotonic() + timeout
        while True:
            rem = deadline - time.monotonic()
            if rem <= 0:
                return None, collected
            ev = self.read_event(timeout=rem)
            if ev is None:
                return None, collected
            if predicate(ev):
                return ev, collected
            collected.append(ev)

    def drain(self, wait: float = 0.05) -> list[dict[str, Any]]:
        out: list[dict[str, Any]] = []
        while True:
            ev = self.read_event(timeout=wait)
            if ev is None:
                break
            out.append(ev)
        return out


def run_cmd(cmd: list[str], env: Optional[dict[str, str]] = None, check: bool = True) -> subprocess.CompletedProcess[str]:
    return subprocess.run(cmd, env=env, text=True, capture_output=True, check=check)


def summarize_events(events: list[dict[str, Any]], target_scancode: str) -> tuple[Optional[dict[str, Any]], list[str]]:
    key_down = None
    texts: list[str] = []
    for ev in events:
        if ev.get("event") == "key_down" and ev.get("scancode_name") == target_scancode:
            key_down = ev
        elif ev.get("event") == "text_input":
            texts.append(ev.get("text", ""))
    return key_down, texts


def format_sdl_summary(kd: Optional[dict[str, Any]], texts: list[str]) -> str:
    if kd is None:
        return f"no key_down; text={texts!r}"
    mods = "+".join(kd.get("mods_sdl", [])) or "NONE"
    txt = "".join(texts)
    return f"key={kd['key_name']}({kd['key_hex']}) sc={kd['scancode_name']} mod={mods}({kd['mod_hex']}) text={txt!r}"


def format_km_summary(kd: Optional[dict[str, Any]]) -> str:
    if kd is None:
        return "-"
    ke = kd["km_event"]
    kr = kd["km_result"]
    mods = "+".join(ke.get("mods", [])) or "NONE"
    cmd = kr.get("command_name") or ""
    if cmd:
        return f"{kr['kind']}({cmd}) [ev:{ke['key_hex']}+{mods}]"
    return f"{kr['kind']} [ev:{ke['key_hex']}+{mods}]"


def check_case(
    case_id: str,
    backend: str,
    layout: str,
    events: list[dict[str, Any]],
) -> CaseResult:
    if case_id == "altgr_q_de":
        kd, texts = summarize_events(events, "Q")
        sdl_s = format_sdl_summary(kd, texts)
        km_s = format_km_summary(kd)
        errs = []
        if kd is None:
            errs.append("missing key_down for scancode Q")
        else:
            mods_sdl = set(kd["mods_sdl"])
            if "MODE" not in mods_sdl:
                errs.append(f"expected SDL_KMOD_MODE, got {sorted(mods_sdl)}")
            if mods_sdl & {"LCTRL", "RCTRL", "LALT", "RALT"}:
                errs.append(f"unexpected Ctrl/Alt in AltGr mods: {sorted(mods_sdl)}")
            if kd["km_event"]["mods"] != []:
                errs.append(f"expected empty km mods, got {kd['km_event']['mods']}")
            if kd["km_result"]["kind"] != "Unhandled":
                errs.append(f"expected Unhandled, got {kd['km_result']}")
        if "".join(texts) != "@":
            errs.append(f"expected text '@', got {''.join(texts)!r}")
        return CaseResult(case_id, backend, layout, "PASS" if not errs else "FAIL", sdl_s, km_s, "; ".join(errs), events)

    if case_id == "ctrl_shift_z_us":
        kd, texts = summarize_events(events, "Z")
        sdl_s = format_sdl_summary(kd, texts)
        km_s = format_km_summary(kd)
        errs = []
        if kd is None:
            errs.append("missing key_down for scancode Z")
        else:
            if kd["key"] != ord("z"):
                errs.append(f"expected unmodified key 'z' (0x7a), got {kd['key_hex']}")
            if set(kd["km_event"]["mods"]) != {"Shift", "Ctrl"}:
                errs.append(f"expected Shift+Ctrl, got {kd['km_event']['mods']}")
            if kd["km_result"]["kind"] != "Command" or kd["km_result"]["command_name"] != "edit.redo":
                errs.append(f"expected Command(edit.redo), got {kd['km_result']}")
        return CaseResult(case_id, backend, layout, "PASS" if not errs else "FAIL", sdl_s, km_s, "; ".join(errs), events)

    if case_id == "ctrl_c_ru":
        kd, texts = summarize_events(events, "C")
        sdl_s = format_sdl_summary(kd, texts)
        km_s = format_km_summary(kd)
        errs = []
        if kd is None:
            errs.append("missing key_down for scancode C")
        else:
            if kd["key"] != ord("c"):
                errs.append(f"expected latin_letters key 'c' (0x63), got {kd['key_hex']} ({kd['key_name']})")
            if set(kd["km_event"]["mods"]) != {"Ctrl"}:
                errs.append(f"expected Ctrl, got {kd['km_event']['mods']}")
            if kd["km_result"]["kind"] != "Command" or kd["km_result"]["command_name"] != "edit.copy":
                errs.append(f"expected Command(edit.copy), got {kd['km_result']}")
        return CaseResult(case_id, backend, layout, "PASS" if not errs else "FAIL", sdl_s, km_s, "; ".join(errs), events)

    if case_id == "alt_f_us":
        kd, texts = summarize_events(events, "F")
        sdl_s = format_sdl_summary(kd, texts)
        km_s = format_km_summary(kd)
        errs = []
        if kd is None:
            errs.append("missing key_down for scancode F")
        else:
            if kd["key"] != ord("f"):
                errs.append(f"expected key 'f' (0x66), got {kd['key_hex']}")
            if set(kd["km_event"]["mods"]) != {"Alt"}:
                errs.append(f"expected Alt, got {kd['km_event']['mods']}")
            if kd["km_result"]["kind"] != "Command" or kd["km_result"]["command_name"] != "test.alt_f":
                errs.append(f"expected Command(test.alt_f), got {kd['km_result']}")
        return CaseResult(case_id, backend, layout, "PASS" if not errs else "FAIL", sdl_s, km_s, "; ".join(errs), events)

    if case_id == "shift_a_us":
        kd, texts = summarize_events(events, "A")
        sdl_s = format_sdl_summary(kd, texts)
        km_s = format_km_summary(kd)
        errs = []
        if kd is None:
            errs.append("missing key_down for scancode A")
        else:
            if kd["key"] != ord("a"):
                errs.append(f"expected unmodified key 'a' (0x61), got {kd['key_hex']}")
            if set(kd["km_event"]["mods"]) != {"Shift"}:
                errs.append(f"expected Shift, got {kd['km_event']['mods']}")
            if kd["km_result"]["kind"] != "Unhandled":
                errs.append(f"expected Unhandled, got {kd['km_result']}")
        if "".join(texts) != "A":
            errs.append(f"expected text 'A', got {''.join(texts)!r}")
        return CaseResult(case_id, backend, layout, "PASS" if not errs else "FAIL", sdl_s, km_s, "; ".join(errs), events)

    raise ValueError(f"unknown case {case_id}")


def run_x11(probe_bin: str, xkb_root: str) -> list[CaseResult]:
    display = ":99"
    xkb_out_dir = tempfile.mkdtemp(prefix="xkb-out-")
    xvfb = subprocess.Popen(
        [
            "Xvfb",
            display,
            "-screen",
            "0",
            "800x600x24",
            "-nolisten",
            "tcp",
            "-xkbdir",
            xkb_root,
        ],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    env = os.environ.copy()
    env["DISPLAY"] = display
    env["SDL_VIDEO_DRIVER"] = "x11"
    env.pop("WAYLAND_DISPLAY", None)

    probe = None
    results: list[CaseResult] = []
    try:
        # Wait for Xvfb socket to accept connections
        for _ in range(50):
            if os.path.exists("/tmp/.X11-unix/X99"):
                break
            time.sleep(0.05)
        else:
            raise RuntimeError("Xvfb did not start in time")

        run_cmd(["setxkbmap", "-rules", "evdev", "-model", "pc105", "-layout", "us"], env=env)

        probe = subprocess.Popen(
            [probe_bin],
            env=env,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            bufsize=0,
        )
        sess = ProbeSession(probe)
        ready, _ = sess.wait_for(lambda e: e.get("event") == "ready", timeout=5.0)
        if not ready or ready.get("video_driver") != "x11":
            raise RuntimeError(f"X11 probe failed to start with x11 driver: {ready}")

        # Focus probe window via xdotool (retry until probe reports focus_gained)
        wid_out = run_cmd(["xdotool", "search", "--sync", "--onlyvisible", "--name", "keymap-probe"], env=env).stdout.strip()
        wid = wid_out.splitlines()[-1]
        for _ in range(10):
            run_cmd(["xdotool", "windowfocus", "--sync", wid], env=env)
            fg, _ = sess.wait_for(lambda e: e.get("event") == "focus_gained", timeout=0.5)
            if fg is not None:
                break
            time.sleep(0.05)
        else:
            raise RuntimeError(f"X11 probe never received focus_gained (wid={wid}, all={wid_out!r})")
        sess.drain(0.1)

        def set_layout(layout: str) -> None:
            run_cmd(["setxkbmap", "-rules", "evdev", "-model", "pc105", "-layout", layout], env=env)
            # Wait briefly for SDL_EVENT_KEYMAP_CHANGED (or drain if already updated)
            sess.wait_for(lambda e: e.get("event") == "keymap_changed", timeout=1.0)
            sess.drain(0.05)

        def send_and_collect(xdotool_args: list[str]) -> list[dict[str, Any]]:
            run_cmd(["xdotool"] + xdotool_args, env=env)
            run_cmd(["xdotool", "key", "F11"], env=env)
            marker, evs = sess.wait_for(lambda e: e.get("event") == "marker" and e.get("key") == "F11", timeout=3.0)
            if marker is None:
                raise RuntimeError(f"X11 marker F11 timed out after {xdotool_args}; got {evs}")
            return evs

        # 1. AltGr+Q on de (ISO_Level3_Shift + q)
        set_layout("de")
        evs = send_and_collect(["keydown", "ISO_Level3_Shift", "key", "q", "keyup", "ISO_Level3_Shift"])
        results.append(check_case("altgr_q_de", "x11", "de", evs))

        # 2. Ctrl+Shift+Z on us
        set_layout("us")
        evs = send_and_collect(["keydown", "Control_L", "keydown", "Shift_L", "key", "z", "keyup", "Shift_L", "keyup", "Control_L"])
        results.append(check_case("ctrl_shift_z_us", "x11", "us", evs))

        # 3. Ctrl+C on ru (physical C key produces Cyrillic_es on ru layout)
        set_layout("ru")
        evs = send_and_collect(["keydown", "Control_L", "key", "Cyrillic_es", "keyup", "Control_L"])
        results.append(check_case("ctrl_c_ru", "x11", "ru", evs))

        # 4. Alt+F on us
        set_layout("us")
        evs = send_and_collect(["keydown", "Alt_L", "key", "f", "keyup", "Alt_L"])
        results.append(check_case("alt_f_us", "x11", "us", evs))

        # 5. Shift+A on us
        evs = send_and_collect(["keydown", "Shift_L", "key", "a", "keyup", "Shift_L"])
        results.append(check_case("shift_a_us", "x11", "us", evs))

        # Clean exit via F12 marker
        run_cmd(["xdotool", "key", "F12"], env=env)
        probe.wait(timeout=3.0)
    finally:
        if probe is not None and probe.poll() is None:
            probe.terminate()
            try:
                probe.wait(timeout=2.0)
            except subprocess.TimeoutExpired:
                probe.kill()
        xvfb.terminate()
        try:
            xvfb.wait(timeout=2.0)
        except subprocess.TimeoutExpired:
            xvfb.kill()
        shutil.rmtree(xkb_out_dir, ignore_errors=True)

    return results


# Linux evdev keycodes (<linux/input-event-codes.h>)
EV_KEY_Q = 16
EV_KEY_LEFTCTRL = 29
EV_KEY_A = 30
EV_KEY_F = 33
EV_KEY_LEFTSHIFT = 42
EV_KEY_Z = 44
EV_KEY_C = 46
EV_KEY_LEFTALT = 56
EV_KEY_F11 = 87
EV_KEY_F12 = 88
EV_KEY_RIGHTALT = 100


def run_wayland(probe_bin: str, xkb_root: str, vkbd_bin: str) -> list[CaseResult]:
    runtime_dir = tempfile.mkdtemp(prefix="wl-run-")
    os.chmod(runtime_dir, 0o700)
    sway_cfg = os.path.join(runtime_dir, "sway.conf")
    with open(sway_cfg, "w") as f:
        f.write(
            "xwayland disable\n"
            "output HEADLESS-1 resolution 800x600\n"
            "input type:keyboard {\n"
            "    xkb_rules evdev\n"
            "    xkb_model pc105\n"
            "    xkb_layout us\n"
            "}\n"
        )

    env = os.environ.copy()
    env["XDG_RUNTIME_DIR"] = runtime_dir
    env["WLR_BACKENDS"] = "headless"
    env["WLR_LIBINPUT_NO_DEVICES"] = "1"
    env["WLR_RENDERER"] = "pixman"
    env["XKB_CONFIG_ROOT"] = xkb_root
    env.pop("DISPLAY", None)

    sway = subprocess.Popen(
        ["sway", "-c", sway_cfg],
        env=env,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    probe = None
    vkbd = None
    results: list[CaseResult] = []
    try:
        wl_sock = None
        for _ in range(100):
            if sway.poll() is not None:
                stderr = sway.stderr.read() if sway.stderr else ""
                raise RuntimeError(f"sway exited early ({sway.returncode}): {stderr}")
            for name in os.listdir(runtime_dir):
                if name.startswith("wayland-") and not name.endswith(".lock"):
                    wl_sock = name
                    break
            if wl_sock:
                break
            time.sleep(0.05)
        else:
            raise RuntimeError("sway did not create a Wayland socket in time")

        env["WAYLAND_DISPLAY"] = wl_sock
        env["SDL_VIDEO_DRIVER"] = "wayland"

        probe = subprocess.Popen(
            [probe_bin],
            env=env,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            bufsize=0,
        )
        sess = ProbeSession(probe)
        ready, _ = sess.wait_for(lambda e: e.get("event") == "ready", timeout=5.0)
        if not ready or ready.get("video_driver") != "wayland":
            stderr = probe.stderr.read() if probe.stderr else b""
            raise RuntimeError(f"Wayland probe failed to start with wayland driver: {ready}; stderr={stderr!r}")

        # Start virtual keyboard BEFORE waiting for focus_gained: with WLR_LIBINPUT_NO_DEVICES=1,
        # sway has no wl_seat keyboard capability (and thus sends no wl_keyboard.enter / focus_gained)
        # until a keyboard device exists.
        vkbd = subprocess.Popen(
            [vkbd_bin],
            env=env,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            bufsize=1,
        )
        assert vkbd.stdin is not None and vkbd.stdout is not None

        def vkbd_cmd(line: str) -> None:
            vkbd.stdin.write(line + "\n")
            vkbd.stdin.flush()
            reply = vkbd.stdout.readline().strip()
            if reply != "ok":
                err = vkbd.stderr.read() if vkbd.stderr else ""
                raise RuntimeError(f"wl_vkbd failed on {line!r}: reply={reply!r} stderr={err!r}")

        vkbd_cmd("layout us")

        fg, _ = sess.wait_for(lambda e: e.get("event") == "focus_gained", timeout=5.0)
        if fg is None:
            raise RuntimeError("Wayland probe never received focus_gained")
        sess.drain(0.1)

        def set_layout(layout: str) -> None:
            vkbd_cmd(f"layout {layout}")
            sess.wait_for(lambda e: e.get("event") == "keymap_changed", timeout=1.0)
            sess.drain(0.05)

        def send_seq(cmds: list[str]) -> list[dict[str, Any]]:
            for c in cmds:
                vkbd_cmd(c)
            vkbd_cmd(f"tap {EV_KEY_F11}")
            marker, evs = sess.wait_for(lambda e: e.get("event") == "marker" and e.get("key") == "F11", timeout=3.0)
            if marker is None:
                raise RuntimeError(f"Wayland marker F11 timed out after {cmds}; got {evs}")
            return evs

        # 1. AltGr+Q on de (Right Alt = ISO_Level3_Shift + Q)
        set_layout("de")
        evs = send_seq([f"down {EV_KEY_RIGHTALT}", f"tap {EV_KEY_Q}", f"up {EV_KEY_RIGHTALT}"])
        results.append(check_case("altgr_q_de", "wayland", "de", evs))

        # 2. Ctrl+Shift+Z on us
        set_layout("us")
        evs = send_seq([f"down {EV_KEY_LEFTCTRL}", f"down {EV_KEY_LEFTSHIFT}", f"tap {EV_KEY_Z}", f"up {EV_KEY_LEFTSHIFT}", f"up {EV_KEY_LEFTCTRL}"])
        results.append(check_case("ctrl_shift_z_us", "wayland", "us", evs))

        # 3. Ctrl+C on ru (physical C key = EV_KEY_C -> Cyrillic_es on ru layout)
        set_layout("ru")
        evs = send_seq([f"down {EV_KEY_LEFTCTRL}", f"tap {EV_KEY_C}", f"up {EV_KEY_LEFTCTRL}"])
        results.append(check_case("ctrl_c_ru", "wayland", "ru", evs))

        # 4. Alt+F on us
        set_layout("us")
        evs = send_seq([f"down {EV_KEY_LEFTALT}", f"tap {EV_KEY_F}", f"up {EV_KEY_LEFTALT}"])
        results.append(check_case("alt_f_us", "wayland", "us", evs))

        # 5. Shift+A on us
        evs = send_seq([f"down {EV_KEY_LEFTSHIFT}", f"tap {EV_KEY_A}", f"up {EV_KEY_LEFTSHIFT}"])
        results.append(check_case("shift_a_us", "wayland", "us", evs))

        vkbd_cmd(f"tap {EV_KEY_F12}")
        vkbd.stdin.write("quit\n")
        vkbd.stdin.flush()
        vkbd.wait(timeout=3.0)
        probe.wait(timeout=3.0)
    finally:
        if vkbd is not None and vkbd.poll() is None:
            vkbd.terminate()
            try:
                vkbd.wait(timeout=2.0)
            except subprocess.TimeoutExpired:
                vkbd.kill()
        if probe is not None and probe.poll() is None:
            probe.terminate()
            try:
                probe.wait(timeout=2.0)
            except subprocess.TimeoutExpired:
                probe.kill()
        sway.terminate()
        try:
            sway.wait(timeout=2.0)
        except subprocess.TimeoutExpired:
            sway.kill()
        shutil.rmtree(runtime_dir, ignore_errors=True)

    return results


def print_table(results: list[CaseResult]) -> None:
    headers = ["Case", "Backend", "Layout", "Status", "SDL key/mod/text", "keymap result"]
    rows = [
        [r.case_id, r.backend, r.layout, r.status, r.sdl_summary, r.km_summary]
        for r in results
    ]
    widths = [max(len(h), *(len(row[i]) for row in rows)) for i, h in enumerate(headers)]
    sep = "+-" + "-+-".join("-" * w for w in widths) + "-+"
    fmt = "| " + " | ".join(f"{{:<{w}}}" for w in widths) + " |"
    print(sep)
    print(fmt.format(*headers))
    print(sep)
    for row in rows:
        print(fmt.format(*row))
    print(sep)
    for r in results:
        if r.status == "FAIL":
            print(f"FAIL {r.case_id} [{r.backend}]: {r.detail}")
            print(f"  raw events: {json.dumps(r.events)}")


def main() -> int:
    if len(sys.argv) < 4:
        print(f"usage: {sys.argv[0]} <probe_bin> <xkb_config_root> <vkbd_bin>", file=sys.stderr)
        return 2
    probe_bin = sys.argv[1]
    xkb_root = sys.argv[2]
    vkbd_bin = sys.argv[3]

    all_results: list[CaseResult] = []
    all_results.extend(run_x11(probe_bin, xkb_root))
    all_results.extend(run_wayland(probe_bin, xkb_root, vkbd_bin))

    print_table(all_results)
    failed = [r for r in all_results if r.status == "FAIL"]
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())

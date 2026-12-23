"""Live data synchronization between the Linux panel and running Proton game/server.

Channels:
1. Direct mmap() of <game_dir>/bf1bot_panel.shm (T5Panel seqlock + 64-bit action mailbox)
2. Linux /proc process inspection for bf1_no_drm.exe (solo / server / client / bootstrap)
3. Real-time telemetry parser for bf1bot_test5.log and bf1_proxy[_server].log
4. config.txt external modification mtime tracking
"""

from __future__ import annotations

import mmap
import os
from pathlib import Path
import re
import socket
import struct
import subprocess
import time

SHM_NAME = "bf1bot_panel.shm"
SHM_SIZE = 4096
SHM_SIGNATURE = 0x354B534D  # "MSK5"

HEADER_STRUCT = struct.Struct("<iIIIQ")  # seq, tick, flags, sig, request (24 bytes)
SLOT_STRUCT = struct.Struct("<II")       # ticket, state (8 bytes)
TAIL_STRUCT = struct.Struct("<QIIq")     # shortcut, player_elites, server_pid, unix_ms (24 bytes)

SLOTS_OFFSET = 0x18
TAIL_OFFSET = 0x810


def scan_running_processes() -> list[dict]:
    """Scan Linux /proc for running BF1/MSK processes under Wine/Proton."""
    procs: list[dict] = []
    proc_root = Path("/proc")
    if not proc_root.is_dir():
        return procs
    for entry in proc_root.iterdir():
        if not entry.name.isdigit():
            continue
        try:
            raw = (entry / "cmdline").read_bytes()
        except OSError:
            continue
        if not raw:
            continue
        parts = [p.decode("utf-8", errors="ignore") for p in raw.split(b"\x00") if p]
        joined = " ".join(parts)
        low = joined.lower()
        if "bf1_no_drm.exe" not in low and "bf1offline.exe" not in low:
            continue
        # Skip wineserver/python/shell wrappers if they merely mention the exe in another cmd
        exe_token = parts[0].lower() if parts else ""
        if "bf1_no_drm.exe" not in exe_token and "bf1offline.exe" not in exe_token:
            continue
        if " -server" in low or low.endswith("-server"):
            role = "server"
        elif "-client.serverip" in low:
            role = "client"
        elif "-online.backend" in low or "-server.outgoingfrequency" in low:
            role = "solo"
        else:
            role = "bootstrap"
        procs.append({"pid": int(entry.name), "role": role, "cmd": joined[:320]})
    return procs


def read_live_panel(game_dir: Path) -> dict:
    """Read T5Panel from <game_dir>/bf1bot_panel.shm via seqlock protocol."""
    shm_path = game_dir / SHM_NAME
    if not shm_path.is_file():
        return {"online": False, "reason": "no_shm", "players": [], "flags": {}}
    try:
        if shm_path.stat().st_size < SHM_SIZE:
            return {"online": False, "reason": "short_shm", "players": [], "flags": {}}
        with shm_path.open("rb") as f:
            with mmap.mmap(f.fileno(), SHM_SIZE, access=mmap.ACCESS_READ) as mm:
                for _ in range(10):
                    seq1, tick, flags, sig, _ = HEADER_STRUCT.unpack_from(mm, 0)
                    if (seq1 & 1) or sig != SHM_SIGNATURE:
                        time.sleep(0.001)
                        continue
                    slots_raw = mm[SLOTS_OFFSET:TAIL_OFFSET]
                    _, player_elites, server_pid, unix_ms = TAIL_STRUCT.unpack_from(mm, TAIL_OFFSET)
                    seq2 = struct.unpack_from("<i", mm, 0)[0]
                    if seq1 == seq2:
                        now_ms = int(time.time() * 1000)
                        age_ms = now_ms - unix_ms if unix_ms else 999999
                        if age_ms < -5000 or age_ms > 4500:
                            return {
                                "online": False,
                                "reason": "stale",
                                "age_ms": age_ms,
                                "players": [],
                                "flags": {},
                            }
                        players = []
                        for slot_idx in range(255):
                            ticket, state = SLOT_STRUCT.unpack_from(slots_raw, slot_idx * 8)
                            if not ticket:
                                continue
                            team = state & 3
                            if team not in (1, 2):
                                continue
                            players.append({
                                "slot": slot_idx,
                                "ticket": ticket,
                                "team": team,
                                "deployed": bool(state & 4),
                                "mounted": bool(state & 8),
                                "behemoth": bool(state & 16),
                                "controls": bool(state & 32),
                            })
                        return {
                            "online": True,
                            "tick": tick,
                            "server_pid": server_pid,
                            "age_ms": max(0, age_ms),
                            "player_elites": bool(player_elites),
                            "flags": {
                                "seats": bool(flags & 1),
                                "teams": bool(flags & 2),
                                "fixed_yield": bool(flags & 4),
                                "behemoth": bool(flags & 8),
                                "live_teams": bool(flags & 16),
                            },
                            "players": players,
                        }
                    time.sleep(0.001)
    except OSError as exc:
        return {"online": False, "reason": str(exc), "players": [], "flags": {}}
    return {"online": False, "reason": "busy", "players": [], "flags": {}}


def send_panel_action(game_dir: Path, *, slot: int, ticket: int, action: int) -> dict:
    """Write an atomic 64-bit command to T5Panel.request in bf1bot_panel.shm."""
    if not (0 <= slot < 255):
        raise ValueError("非法玩家槽位")
    if not (1 <= ticket <= 0xFFFFF):
        raise ValueError("非法会话票据")
    if not (1 <= action <= 13):
        raise ValueError("非法操作指令")

    shm_path = game_dir / SHM_NAME
    if not shm_path.is_file():
        raise ValueError("独立服控制共享内存不存在（独立服未运行）")

    with shm_path.open("r+b") as f:
        with mmap.mmap(f.fileno(), SHM_SIZE, access=mmap.ACCESS_WRITE) as mm:
            seq1, tick, _, sig, pending = HEADER_STRUCT.unpack_from(mm, 0)
            _, _, _, unix_ms = TAIL_STRUCT.unpack_from(mm, TAIL_OFFSET)
            now_ms = int(time.time() * 1000)
            if sig != SHM_SIGNATURE or not unix_ms or abs(now_ms - unix_ms) > 4500:
                raise ValueError("独立服未响应或已退出")
            cur_ticket, _ = SLOT_STRUCT.unpack_from(mm, SLOTS_OFFSET + slot * 8)
            if cur_ticket != ticket:
                raise ValueError("玩家状态已变化，请刷新后再试")
            if pending != 0:
                raise ValueError("上一条指令正在处理中，请稍候")
            # Echo server's own GetTickCount() so Wine clock offset never causes expiry
            msg = ((tick & 0xFFFFFFFF) << 32) | ((ticket & 0xFFFFF) << 12) | ((slot & 0xFF) << 4) | (action & 0xF)
            struct.pack_into("<Q", mm, 0x10, msg)
    return {"ok": True, "slot": slot, "action": action}


def _kv_pairs(line: str) -> dict[str, str]:
    return dict(re.findall(r"([A-Za-z0-9_]+)=([^\s]+)", line))


def parse_runtime_telemetry(game_dir: Path) -> dict:
    """Parse bf1bot_test5.log and bf1_proxy[_server].log into structured live status cards."""
    test5_log = game_dir / "bf1bot_test5.log"
    telemetry: dict = {
        "has_log": False,
        "version": None,
        "mode": None,
        "hooks": {},
        "rules": {},
        "combat": {},
        "sight": {},
        "cavalry": {},
        "elites": {"active": None, "total": None, "player_ready": None, "recent": []},
        "loadout": {},
        "team_switches": [],
        "perf": {},
        "linux_compat": {"has_log": False, "xca_calls": 0, "cpuset_eat": [], "wvt_redirects": 0, "datapath_injects": 0},
    }

    if test5_log.is_file():
        telemetry["has_log"] = True
        try:
            text = test5_log.read_text(encoding="utf-8", errors="replace")
        except OSError:
            text = ""
        lines = text.splitlines()
        # Focus on the last run (after the last "test5 AI start" or "Alpha v0.5")
        start_idx = 0
        for idx, ln in enumerate(lines):
            if "test5 AI start " in ln or "Alpha v0.5 " in ln and "verified" in ln:
                start_idx = idx
        recent_lines = lines[start_idx:]

        for ln in recent_lines:
            if "test5 AI start " in ln:
                telemetry["version"] = ln.split("test5 AI start ", 1)[1].strip()
            elif "alpha5 host " in ln:
                telemetry["hooks"] = _kv_pairs(ln.split("alpha5 host ", 1)[1])
            elif "alpha5 rules " in ln:
                telemetry["rules"] = _kv_pairs(ln.split("alpha5 rules ", 1)[1])
            elif "test5 elite mode=" in ln:
                telemetry["mode"] = _kv_pairs(ln).get("mode")
            elif "test5 elite count " in ln:
                kv = _kv_pairs(ln)
                telemetry["elites"]["active"] = kv.get("active")
                telemetry["elites"]["total"] = kv.get("total")
            elif "alpha5 player_elite " in ln:
                kv = _kv_pairs(ln)
                if kv.get("ready"):
                    telemetry["elites"]["player_ready"] = kv.get("ready")
            elif "test5 elite " in ln and "stage=spawned" in ln:
                telemetry["elites"]["recent"].append(ln[-120:])
                telemetry["elites"]["recent"] = telemetry["elites"]["recent"][-8:]
            elif "test5 loadout v3:" in ln:
                telemetry["loadout"] = _kv_pairs(ln.split("test5 loadout v3:", 1)[1])
            elif "solo applied " in ln:
                telemetry["combat"] = _kv_pairs(ln.split("solo applied ", 1)[1])
            elif "alpha5 sight " in ln:
                telemetry["sight"] = _kv_pairs(ln.split("alpha5 sight ", 1)[1])
            elif "solo rider " in ln:
                telemetry["cavalry"] = _kv_pairs(ln.split("solo rider ", 1)[1])
            elif "test5 team " in ln:
                telemetry["team_switches"].append(ln[-140:])
                telemetry["team_switches"] = telemetry["team_switches"][-6:]
            elif "test5 perf roster " in ln:
                telemetry["perf"] = _kv_pairs(ln.split("test5 perf roster ", 1)[1])

    # Parse Linux compat log (bf1_proxy.log / bf1_proxy_server.log)
    for name in ("bf1_proxy.log", "bf1_proxy_server.log"):
        lp = game_dir / name
        if not lp.is_file():
            continue
        telemetry["linux_compat"]["has_log"] = True
        try:
            text = lp.read_text(encoding="utf-8", errors="replace")
        except OSError:
            continue
        for ln in text.splitlines()[-500:]:
            if "[XCA]" in ln:
                telemetry["linux_compat"]["xca_calls"] += 1
            elif "[EAT] extended " in ln:
                mod = ln.split("[EAT] extended ", 1)[1].strip()
                if mod not in telemetry["linux_compat"]["cpuset_eat"]:
                    telemetry["linux_compat"]["cpuset_eat"].append(mod)
            elif "[WVT] redirected" in ln:
                telemetry["linux_compat"]["wvt_redirects"] += 1
            elif " inject cmd=" in ln:
                telemetry["linux_compat"]["datapath_injects"] += 1

    return telemetry


def read_raw_logs(game_dir: Path, max_lines: int = 200) -> dict[str, str]:
    out: dict[str, str] = {}
    for name in ("bf1bot_test5.log", "bf1_proxy.log", "bf1_proxy_server.log", "dedicated.log"):
        p = game_dir / name
        if p.is_file():
            try:
                lines = p.read_text(encoding="utf-8", errors="replace").splitlines()
                out[name] = "\n".join(lines[-max_lines:])
            except OSError:
                out[name] = ""
    return out


def list_local_ipv4() -> list[str]:
    ips: list[str] = []
    try:
        res = subprocess.run(["ip", "-4", "-o", "addr", "show", "scope", "global"], capture_output=True, text=True, timeout=2)
        if res.returncode == 0:
            for ln in res.stdout.splitlines():
                m = re.search(r"inet\s+(\d+\.\d+\.\d+\.\d+)/", ln)
                if m and m.group(1) not in ips:
                    ips.append(m.group(1))
    except (OSError, subprocess.SubprocessError):
        pass
    if not ips:
        try:
            s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
            s.connect(("8.8.8.8", 80))
            ip = s.getsockname()[0]
            s.close()
            if ip and not ip.startswith("127."):
                ips.append(ip)
        except OSError:
            pass
    return ips

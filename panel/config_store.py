"""Comment/BOM/credential-preserving config.txt, MapList.txt, bf1bot_names.txt & backup store."""

from __future__ import annotations

from datetime import datetime
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import tempfile

from . import schema

USER_CONFIG_DIR = Path(os.environ.get("XDG_CONFIG_HOME") or (Path.home() / ".config")) / "bf1-linux-panel"
STATE_FILE = USER_CONFIG_DIR / "state.json"
PRESETS_DIR = USER_CONFIG_DIR / "presets"
BACKUP_DIR_NAME = ".bf1_panel_backups"

SECTION_RE = re.compile(r"^\s*\[([^\]]+)\]\s*(?:[;#].*)?$")
KV_RE = re.compile(r"^(\s*)([A-Za-z0-9_.-]+)(\s*=\s*)([^;#\r\n]*)(.*)$")


def atomic_write_bytes(path: Path, data: bytes) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(prefix=f".{path.name}.", suffix=".tmp", dir=str(path.parent))
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(data)
            f.flush()
            os.fsync(f.fileno())
        os.replace(tmp_name, path)
    except Exception:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise


def sha256_file(path: Path) -> str | None:
    if not path.is_file():
        return None
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def detect_steam_bf1_dirs() -> list[str]:
    found: list[str] = []
    seen: set[str] = set()

    def try_add(p: Path):
        try:
            rp = str(p.resolve())
        except OSError:
            return
        if rp not in seen and p.is_dir() and ((p / "bf1.exe").exists() or (p / "bf1_no_drm.exe").exists()):
            seen.add(rp)
            found.append(rp)

    steam_roots = [
        Path.home() / ".local/share/Steam",
        Path.home() / ".steam/steam",
        Path.home() / ".steam/root",
        Path.home() / ".var/app/com.valvesoftware.Steam/.local/share/Steam",
    ]
    lib_roots: list[Path] = []
    for root in steam_roots:
        if not root.is_dir():
            continue
        lib_roots.append(root)
        vdf = root / "steamapps/libraryfolders.vdf"
        if vdf.is_file():
            try:
                text = vdf.read_text(encoding="utf-8", errors="ignore")
                for m in re.finditer(r'"path"\s+"([^"]+)"', text):
                    lib_roots.append(Path(m.group(1)))
            except OSError:
                pass

    for lib in lib_roots:
        try_add(lib / "steamapps/common/Battlefield 1")
        try_add(lib / "steamapps/common/Battlefield 1/BF1BOT_Alpha_Solo")
        try_add(lib / "steamapps/common/Battlefield 1/BF1BOT_Alpha_Server")

    return found


def load_saved_state() -> dict:
    if not STATE_FILE.is_file():
        return {}
    try:
        data = json.loads(STATE_FILE.read_text(encoding="utf-8"))
        return data if isinstance(data, dict) else {}
    except (OSError, ValueError):
        return {}


def save_state(state: dict) -> None:
    atomic_write_bytes(STATE_FILE, (json.dumps(state, ensure_ascii=False, indent=2) + "\n").encode("utf-8"))


def inspect_game_dir(game_dir: Path) -> dict:
    d = Path(game_dir)
    if not d.is_dir():
        return {"exists": False, "path": str(d), "issues": ["目录不存在"]}

    dinput_path = d / "dinput8.dll"
    bf1bot_path = d / "bf1bot.dll"
    misaka_path = d / "dinput8_misaka.dll"
    msk_path = bf1bot_path if bf1bot_path.is_file() else (misaka_path if misaka_path.is_file() else None)

    dinput_kind = "missing"
    dinput_linux_compat = False
    if dinput_path.is_file():
        raw = dinput_path.read_bytes()
        if b"=== linux compat attach ===" in raw and b"Alpha v0.5 solo verified" in raw:
            dinput_kind = "linux_merged_proxy"
            dinput_linux_compat = True
        elif b"dinput8 proxy attach" in raw:
            dinput_kind = "windows_proxy_only"
        else:
            sha = hashlib.sha256(raw).hexdigest()
            dinput_kind = schema.KNOWN_DLLS.get(sha, "unknown_dll")

    msk_info = {"name": None, "version": "missing", "sha256": None}
    if msk_path:
        sha = sha256_file(msk_path)
        msk_info = {
            "name": msk_path.name,
            "version": schema.KNOWN_DLLS.get(sha, "未知版本 MSK DLL"),
            "sha256": sha,
        }

    host_path = d / "bf1_no_drm.exe"
    host_sha = sha256_file(host_path)
    host_info = {
        "exists": host_path.is_file(),
        "version": schema.KNOWN_HOSTS.get(host_sha, "未知 bf1_no_drm.exe") if host_sha else "missing",
    }

    has_cabinet = (d / "cabinet.dll").is_file()
    has_lsx = (d / "2042LSX.dll").is_file()
    has_nav = (d / "navigation.bf1pack").is_file()
    has_config = (d / "config.txt").is_file()

    issues = []
    if dinput_kind == "missing":
        issues.append("缺少合并后的 dinput8.dll，请将 proxy/dinput8.dll 复制到游戏目录")
    elif not dinput_linux_compat:
        issues.append(f"当前 dinput8.dll ({dinput_kind}) 未包含 Linux 补丁，请替换为本仓库编译的 proxy/dinput8.dll")
    if not msk_path:
        issues.append("未找到原版 MSK DLL（请将原版 dinput8.dll 重命名为 bf1bot.dll 或 dinput8_misaka.dll）")
    if not host_info["exists"]:
        issues.append("缺少 bf1_no_drm.exe")
    if not has_cabinet:
        issues.append("缺少 64 位原生 Windows cabinet.dll（Linux/Proton 运行 MSK 解压必需）")
    if not has_lsx:
        issues.append("缺少 2042LSX.dll")
    if not has_nav:
        issues.append("缺少 navigation.bf1pack")

    return {
        "exists": True,
        "path": str(d),
        "dinput8": {"kind": dinput_kind, "linux_compat": dinput_linux_compat},
        "msk_dll": msk_info,
        "host": host_info,
        "cabinet_dll": has_cabinet,
        "lsx_dll": has_lsx,
        "nav_pack": has_nav,
        "config_txt": has_config,
        "server_port": read_server_port(d),
        "issues": issues,
        "ready": len(issues) == 0,
    }


def read_server_port(game_dir: Path) -> int:
    p = game_dir / "ServerSettings.txt"
    if not p.is_file():
        return 25200
    try:
        text = p.read_text(encoding="utf-8", errors="ignore")
        m = re.search(r"^\s*Network\.ServerPort\s+(\d+)", text, re.M)
        if m:
            port = int(m.group(1))
            if 1 <= port <= 65535:
                return port
    except OSError:
        pass
    return 25200


def _decode_ini_bytes(raw: bytes) -> tuple[str, str, str]:
    """Return (text, encoding, newline). Always writes UTF-8 without BOM for Wine compatibility."""
    if raw.startswith(b"\xff\xfe"):
        text = raw[2:].decode("utf-16-le", errors="replace")
    elif raw.startswith(b"\xfe\xff"):
        text = raw[2:].decode("utf-16-be", errors="replace")
    elif raw.startswith(b"\xef\xbb\xbf"):
        text = raw[3:].decode("utf-8", errors="replace")
    else:
        text = raw.decode("utf-8", errors="replace")
    nl = "\r\n" if "\r\n" in text else "\n"
    return text, "utf-8", nl


def _parse_ini_sections(text: str) -> dict[str, dict[str, str]]:
    sections: dict[str, dict[str, str]] = {}
    cur = ""
    for line in text.splitlines():
        ms = SECTION_RE.match(line)
        if ms:
            cur = ms.group(1).strip()
            sections.setdefault(cur, {})
            continue
        mk = KV_RE.match(line)
        if mk and cur:
            sections.setdefault(cur, {})[mk.group(2).strip()] = mk.group(4).strip()
    return sections


def _parse_bool(val: str, default: bool) -> bool:
    low = val.strip().lower()
    if low in ("1", "true", "yes", "on"):
        return True
    if low in ("0", "false", "no", "off"):
        return False
    return default


def _parse_int(val: str, default: int) -> int:
    try:
        return int(round(float(val.strip())))
    except ValueError:
        return default


def load_config(game_dir: Path) -> tuple[dict, float]:
    cfg = schema.default_config()
    path = game_dir / "config.txt"
    if not path.is_file():
        return cfg, 0.0
    st = path.stat()
    text, _, _ = _decode_ini_bytes(path.read_bytes())
    sec = _parse_ini_sections(text)

    # Match / Bots / Player / Network
    for spec in schema.MATCH_FIELDS:
        s_map = sec.get(spec["section"], {})
        raw_v = _ci_get(s_map, spec["key"])
        if raw_v is None:
            continue
        if spec["type"] == "bool":
            cfg["match"][spec["key"]] = _parse_bool(raw_v, spec["default"])
        elif spec["type"] == "int":
            val = _parse_int(raw_v, spec["default"])
            if spec["min"] <= val <= spec["max"]:
                cfg["match"][spec["key"]] = val
        elif spec["type"] == "enum":
            if raw_v in spec["choices"]:
                cfg["match"][spec["key"]] = raw_v

    # Bot switches
    bots_sec = sec.get("Bots", {})
    for sw in schema.BOT_SWITCHES:
        raw_v = _ci_get(bots_sec, sw["key"])
        if raw_v is not None:
            cfg["switches"][sw["key"]] = _parse_bool(raw_v, sw["default"])

    # Operations
    ops_sec = sec.get("Operations", {})
    for spec in schema.OPERATIONS_FIELDS:
        raw_v = _ci_get(ops_sec, spec["key"])
        if raw_v is not None:
            val = _parse_int(raw_v, spec["default"])
            if val == -1 or spec["min"] <= val <= spec["max"]:
                cfg["operations"][spec["key"]] = val

    # OfflineAI
    ai_sec = sec.get("OfflineAI", {})
    for spec in schema.OFFLINE_AI_FIELDS:
        raw_v = _ci_get(ai_sec, spec["key"])
        if raw_v is None:
            continue
        t = spec["type"]
        if t == "bool":
            cfg["offline"][spec["key"]] = _parse_bool(raw_v, spec["default"])
        elif t == "int":
            val = _parse_int(raw_v, spec["default"])
            if spec["min"] <= val <= spec["max"]:
                cfg["offline"][spec["key"]] = val
        elif t == "enum":
            low = raw_v.lower()
            for c in spec["choices"]:
                if c.lower() == low:
                    cfg["offline"][spec["key"]] = c
                    break
        elif t in ("weapon_ids", "gadget_ids"):
            try:
                cfg["offline"][spec["key"]] = schema.parse_id_list(raw_v, 256 if t == "weapon_ids" else 64)
            except ValueError:
                pass

    return cfg, st.st_mtime


def _ci_get(mapping: dict[str, str], key: str) -> str | None:
    if key in mapping:
        return mapping[key]
    low = key.lower()
    for k, v in mapping.items():
        if k.lower() == low:
            return v
    return None


def _format_ini_val(spec_type: str, value) -> str:
    if spec_type == "bool":
        return "1" if value else "0"
    return str(value)


def render_config_txt(game_dir: Path, cfg: dict) -> str:
    """Update config.txt in-place while preserving unknown keys, comments, and credentials."""
    path = game_dir / "config.txt"
    if path.is_file():
        text, _, nl = _decode_ini_bytes(path.read_bytes())
        lines = text.splitlines()
    else:
        nl = "\n"
        lines = []

    desired: dict[str, dict[str, str]] = {
        "Match": {},
        "Bots": {},
        "Player": {},
        "Network": {},
        "Operations": {},
        "OfflineAI": {},
    }
    for spec in schema.MATCH_FIELDS:
        desired[spec["section"]][spec["key"]] = _format_ini_val(spec["type"], cfg["match"][spec["key"]])
    for sw in schema.BOT_SWITCHES:
        desired["Bots"][sw["key"]] = "1" if cfg["switches"][sw["key"]] else "0"
    for spec in schema.OPERATIONS_FIELDS:
        desired["Operations"][spec["key"]] = str(cfg["operations"][spec["key"]])
    for spec in schema.OFFLINE_AI_FIELDS:
        desired["OfflineAI"][spec["key"]] = _format_ini_val(spec["type"], cfg["offline"][spec["key"]])

    # Track written keys per section (case-insensitive)
    written: dict[str, set[str]] = {s: set() for s in desired}
    out_lines: list[str] = []
    cur_sec: str | None = None
    cur_canonical: str | None = None
    canonical_map = {s.lower(): s for s in desired}

    def flush_missing(sec_name: str | None):
        if not sec_name or sec_name not in desired:
            return
        for k, v in desired[sec_name].items():
            if k.lower() not in written[sec_name]:
                out_lines.append(f"{k}={v}")
                written[sec_name].add(k.lower())

    for line in lines:
        ms = SECTION_RE.match(line)
        if ms:
            flush_missing(cur_canonical)
            cur_sec = ms.group(1).strip()
            cur_canonical = canonical_map.get(cur_sec.lower())
            out_lines.append(line)
            continue
        if cur_canonical:
            mk = KV_RE.match(line)
            if mk:
                indent, key, sep, _, tail = mk.groups()
                target_map = desired[cur_canonical]
                matched_key = next((tk for tk in target_map if tk.lower() == key.lower()), None)
                if matched_key is not None:
                    if matched_key.lower() in written[cur_canonical]:
                        continue  # drop duplicate
                    out_lines.append(f"{indent}{matched_key}{sep}{target_map[matched_key]}{tail}")
                    written[cur_canonical].add(matched_key.lower())
                    continue
        out_lines.append(line)

    flush_missing(cur_canonical)

    # Append any sections that were completely absent
    for sec_name, kv_map in desired.items():
        remaining = [(k, v) for k, v in kv_map.items() if k.lower() not in written[sec_name]]
        if remaining:
            if out_lines and out_lines[-1].strip():
                out_lines.append("")
            out_lines.append(f"[{sec_name}]")
            for k, v in remaining:
                out_lines.append(f"{k}={v}")

    return nl.join(out_lines) + nl


def load_map_list(game_dir: Path) -> dict:
    path = game_dir / "MapList.txt"
    if not path.is_file():
        return {"exists": False, "entries": [], "raw": ""}
    raw = path.read_text(encoding="utf-8", errors="replace")
    entries = []
    for line in raw.splitlines():
        s = line.strip()
        if not s or s.startswith("#") or s.startswith(";"):
            continue
        parts = s.split()
        if len(parts) >= 2:
            entries.append({"map": parts[0], "mode": parts[1], "rounds": parts[2] if len(parts) > 2 else "1"})
    return {"exists": True, "entries": entries, "raw": raw}


def rewrite_map_list_mode(game_dir: Path, mode: str) -> str | None:
    path = game_dir / "MapList.txt"
    if not path.is_file() or mode not in schema.GAME_MODE_IDS:
        return None
    raw = path.read_text(encoding="utf-8", errors="replace")
    nl = "\r\n" if "\r\n" in raw else "\n"
    out = []
    for line in raw.splitlines():
        s = line.strip()
        if not s or s.startswith("#") or s.startswith(";"):
            out.append(line)
            continue
        parts = s.split()
        if len(parts) >= 2:
            parts[1] = mode
            out.append(" ".join(parts))
        else:
            out.append(line)
    return nl.join(out) + nl


def load_bot_names(game_dir: Path) -> list[str]:
    path = game_dir / "bf1bot_names.txt"
    if not path.is_file():
        return schema.load_default_names()
    raw = path.read_bytes()
    for enc in ("utf-8-sig", "gbk"):
        try:
            text = raw.decode(enc)
            break
        except UnicodeDecodeError:
            continue
    else:
        text = raw.decode("utf-8", errors="replace")
    return [line.strip() for line in text.splitlines() if line.strip()]


def validate_bot_names(names: list[str]) -> list[str]:
    cleaned: list[str] = []
    seen: set[str] = set()
    for raw in names:
        s = str(raw).strip()
        if not s:
            continue
        if len(s.encode("utf-8")) > 23:
            raise ValueError(f"人机名称超过 23 字节 UTF-8 上限: {s!r}")
        if any(ord(ch) < 32 for ch in s):
            raise ValueError(f"人机名称包含控制字符: {s!r}")
        low = s.lower()
        if low not in seen:
            seen.add(low)
            cleaned.append(s)
    if len(cleaned) > 255:
        raise ValueError("自定义人机名称最多 255 个")
    return cleaned


def compute_diff(old_cfg: dict, new_cfg: dict) -> list[dict]:
    diffs: list[dict] = []

    def add(section: str, key: str, label: str, sync: str, old_v, new_v):
        if old_v != new_v:
            diffs.append({"section": section, "key": key, "label": label, "sync": sync, "old": old_v, "new": new_v})

    for spec in schema.MATCH_FIELDS:
        k = spec["key"]
        add(spec["section"], k, spec["label"], spec["sync"], old_cfg["match"][k], new_cfg["match"][k])
    for sw in schema.BOT_SWITCHES:
        k = sw["key"]
        add("Bots", k, sw["label"], "restart", old_cfg["switches"][k], new_cfg["switches"][k])
    for spec in schema.OPERATIONS_FIELDS:
        k = spec["key"]
        add("Operations", k, spec["label"], spec["sync"], old_cfg["operations"][k], new_cfg["operations"][k])
    for spec in schema.OFFLINE_AI_FIELDS:
        k = spec["key"]
        add("OfflineAI", k, spec["label"], spec["sync"], old_cfg["offline"][k], new_cfg["offline"][k])
    return diffs


def create_backup(game_dir: Path, reason: str = "save") -> str | None:
    files = [name for name in ("config.txt", "MapList.txt", "bf1bot_names.txt") if (game_dir / name).is_file()]
    if not files:
        return None
    stamp = datetime.now().strftime("%Y%m%d_%H%M%S")
    bdir = game_dir / BACKUP_DIR_NAME / f"{stamp}_{reason}"
    bdir.mkdir(parents=True, exist_ok=True)
    for name in files:
        shutil.copy2(game_dir / name, bdir / name)
    # Keep last 20 backups
    root = game_dir / BACKUP_DIR_NAME
    entries = sorted([p for p in root.iterdir() if p.is_dir()], reverse=True)
    for old in entries[20:]:
        shutil.rmtree(old, ignore_errors=True)
    return bdir.name


def list_backups(game_dir: Path) -> list[dict]:
    root = game_dir / BACKUP_DIR_NAME
    if not root.is_dir():
        return []
    result = []
    for p in sorted(root.iterdir(), reverse=True):
        if not p.is_dir():
            continue
        files = sorted(f.name for f in p.iterdir() if f.is_file())
        result.append({"id": p.name, "files": files, "mtime": p.stat().st_mtime})
    return result


def restore_backup(game_dir: Path, backup_id: str) -> list[str]:
    if not re.fullmatch(r"[A-Za-z0-9_.-]+", backup_id):
        raise ValueError("非法备份 ID")
    bdir = game_dir / BACKUP_DIR_NAME / backup_id
    if not bdir.is_dir():
        raise ValueError("备份不存在")
    create_backup(game_dir, reason="pre_rollback")
    restored = []
    for name in ("config.txt", "MapList.txt", "bf1bot_names.txt"):
        src = bdir / name
        if src.is_file():
            atomic_write_bytes(game_dir / name, src.read_bytes())
            restored.append(name)
    return restored


def build_launch_commands(game_dir: Path, cfg: dict, *, server_ip: str = "", data_path: str = "", proton_path: str = "/usr/share/steam/compatibilitytools.d/proton-cachyos-slr") -> dict:
    extra_args: list[str] = []
    if cfg["offline"].get("RespawnEnabled"):
        sec = cfg["offline"].get("RespawnSeconds", 15)
        scale = f"{sec / 15.0:.4f}".rstrip("0").rstrip(".")
        mandown = f"{min(1.0, sec / 29.0):.4f}".rstrip("0").rstrip(".")
        extra_args += ["-Server.SoldierRespawnTimeScale", scale, "-SyncedGame.ManDownTimeModifier", mandown]
    procs = cfg["offline"].get("EngineProcessors", 0)
    if procs in (4, 8, 12, 16, 20, 24):
        extra_args += [
            "-Thread.ProcessorCount", str(procs),
            "-Thread.MaxProcessorCount", str(procs),
            "-Thread.MinFreeProcessorCount", "0",
        ]
    if data_path.strip():
        dp = data_path.strip().strip('"')
        extra_args += ["-dataPath", f'"{dp}"']

    extra_str = (" " + " ".join(extra_args)) if extra_args else ""
    overrides = 'WINEDLLOVERRIDES="dinput8=n,b;cabinet=n,b"'
    steam_solo = f'{overrides} %command%{extra_str}'
    umu_solo = f'PROTONPATH="{proton_path}" {overrides} umu-run "{game_dir}/bf1_no_drm.exe"{extra_str}'
    umu_server = f'PROTONPATH="{proton_path}" {overrides} umu-run "{game_dir}/bf1_no_drm.exe" -server{extra_str}'
    join_target = server_ip.strip() or f"127.0.0.1:{read_server_port(game_dir)}"
    umu_join = f'PROTONPATH="{proton_path}" {overrides} umu-run "{game_dir}/bf1_no_drm.exe" -Client.ServerIp {join_target}{extra_str}'
    return {
        "extra_args": extra_args,
        "steam_launch_options": steam_solo,
        "umu_solo": umu_solo,
        "umu_server": umu_server,
        "umu_join": umu_join,
    }


def list_user_presets() -> list[dict]:
    if not PRESETS_DIR.is_dir():
        return []
    items = []
    for p in sorted(PRESETS_DIR.glob("*.json")):
        try:
            data = json.loads(p.read_text(encoding="utf-8"))
            if isinstance(data, dict) and "config" in data:
                items.append({
                    "id": p.stem,
                    "name": data.get("name") or p.stem,
                    "description": data.get("description") or "",
                    "config": data["config"],
                    "custom": True,
                })
        except (OSError, ValueError):
            continue
    return items


def save_user_preset(name: str, description: str, cfg: dict) -> dict:
    clean_name = name.strip()
    if not clean_name or len(clean_name) > 48:
        raise ValueError("预设名称不能为空且不超过 48 字符")
    slug = re.sub(r"[^A-Za-z0-9_\u4e00-\u9fff-]+", "_", clean_name).strip("_") or "preset"
    PRESETS_DIR.mkdir(parents=True, exist_ok=True)
    payload = {"name": clean_name, "description": description.strip()[:160], "config": schema.validate_config(cfg)}
    atomic_write_bytes(PRESETS_DIR / f"{slug}.json", (json.dumps(payload, ensure_ascii=False, indent=2) + "\n").encode("utf-8"))
    return {"id": slug, "name": clean_name, "description": payload["description"], "custom": True}


def delete_user_preset(preset_id: str) -> None:
    if not re.fullmatch(r"[A-Za-z0-9_\u4e00-\u9fff-]+", preset_id):
        raise ValueError("非法预设 ID")
    p = PRESETS_DIR / f"{preset_id}.json"
    if p.is_file():
        p.unlink()

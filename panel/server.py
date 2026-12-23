#!/usr/bin/env python3
"""Minimal standalone HTTP management panel for BF1BOT on Linux/Proton.

Zero third-party dependencies. Runs on 127.0.0.1:18765 by default.
"""

from __future__ import annotations

import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import mimetypes
from pathlib import Path
import sys
import threading
from urllib.parse import unquote, urlparse
import webbrowser

if not __package__:
    sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from panel import config_store, live_sync, schema

HOST = "127.0.0.1"
DEFAULT_PORT = 18765
STATIC_DIR = Path(__file__).resolve().parent / "static"
MAX_BODY = 512 * 1024
WRITE_LOCK = threading.Lock()


class PanelServer(ThreadingHTTPServer):
    allow_reuse_address = True
    daemon_threads = True

    def __init__(self, port: int, game_dir: str | None = None):
        self.state = config_store.load_saved_state()
        if game_dir:
            self.game_dir = str(Path(game_dir).expanduser().resolve())
            self._persist_state()
        else:
            saved = self.state.get("game_dir")
            if saved and Path(saved).is_dir():
                self.game_dir = saved
            else:
                detected = config_store.detect_steam_bf1_dirs()
                self.game_dir = detected[0] if detected else ""
        self.catalog = schema.load_equipment_catalog()
        super().__init__((HOST, port), PanelHandler)

    def _persist_state(self):
        self.state["game_dir"] = self.game_dir
        config_store.save_state(self.state)

    def set_game_dir(self, path_str: str) -> dict:
        p = Path(path_str).expanduser()
        if not p.is_dir():
            raise ValueError(f"目录不存在: {path_str}")
        self.game_dir = str(p.resolve())
        self._persist_state()
        return self.build_state()

    def build_state(self) -> dict:
        if not self.game_dir or not Path(self.game_dir).is_dir():
            return {
                "game_dir": self.game_dir,
                "health": {"exists": False, "issues": ["请先选择《战地 1》游戏目录"]},
                "config": schema.default_config(),
                "config_mtime": 0.0,
                "map_list": {"exists": False, "entries": [], "raw": ""},
                "bot_names": schema.load_default_names(),
                "backups": [],
                "launch": None,
                "local_ips": live_sync.list_local_ipv4(),
            }
        gd = Path(self.game_dir)
        cfg, mtime = config_store.load_config(gd)
        return {
            "game_dir": self.game_dir,
            "health": config_store.inspect_game_dir(gd),
            "config": cfg,
            "config_mtime": mtime,
            "map_list": config_store.load_map_list(gd),
            "bot_names": config_store.load_bot_names(gd),
            "backups": config_store.list_backups(gd),
            "launch": config_store.build_launch_commands(gd, cfg),
            "local_ips": live_sync.list_local_ipv4(),
        }


class PanelHandler(BaseHTTPRequestHandler):
    server: PanelServer

    def log_message(self, fmt, *args):
        # Quiet normal static polling logs; only print errors
        if args and len(args) >= 2 and str(args[1]).startswith(("4", "5")):
            super().log_message(fmt, *args)

    def _send_json(self, payload: dict, status: int = 200):
        body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def _read_json(self) -> dict:
        length = int(self.headers.get("Content-Length") or 0)
        if length > MAX_BODY:
            raise ValueError("请求体过大")
        raw = self.rfile.read(length) if length > 0 else b"{}"
        data = json.loads(raw.decode("utf-8"))
        if not isinstance(data, dict):
            raise ValueError("请求体必须是 JSON 对象")
        return data

    def _serve_static(self, rel_path: str):
        if rel_path in ("", "/"):
            rel_path = "index.html"
        else:
            rel_path = rel_path.lstrip("/")
        target = (STATIC_DIR / rel_path).resolve()
        if not str(target).startswith(str(STATIC_DIR.resolve())) or not target.is_file():
            self._send_json({"error": "Not found"}, 404)
            return
        ctype, _ = mimetypes.guess_type(str(target))
        if not ctype:
            ctype = "application/octet-stream"
        if ctype.startswith("text/") or ctype in ("application/javascript", "application/json"):
            ctype += "; charset=utf-8"
        data = target.read_bytes()
        self.send_response(200)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-cache")
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        path = urlparse(self.path).path
        try:
            if path == "/api/bootstrap":
                self._send_json({
                    "schema": schema.schema_payload(),
                    "catalog": self.server.catalog,
                    "detected_dirs": config_store.detect_steam_bf1_dirs(),
                    "user_presets": config_store.list_user_presets(),
                    "state": self.server.build_state(),
                })
            elif path == "/api/state":
                self._send_json(self.server.build_state())
            elif path == "/api/live":
                gd = Path(self.server.game_dir) if self.server.game_dir else None
                cfg_mtime = 0.0
                if gd and (gd / "config.txt").is_file():
                    cfg_mtime = (gd / "config.txt").stat().st_mtime
                self._send_json({
                    "processes": live_sync.scan_running_processes(),
                    "panel": live_sync.read_live_panel(gd) if gd and gd.is_dir() else {"online": False, "players": [], "flags": {}},
                    "telemetry": live_sync.parse_runtime_telemetry(gd) if gd and gd.is_dir() else {"has_log": False},
                    "config_mtime": cfg_mtime,
                })
            elif path == "/api/logs":
                gd = Path(self.server.game_dir) if self.server.game_dir else None
                logs = live_sync.read_raw_logs(gd) if gd and gd.is_dir() else {}
                self._send_json({"logs": logs})
            elif path == "/api/names/default":
                self._send_json({"names": schema.load_default_names()})
            elif path == "/api/presets":
                self._send_json({"builtin": schema.BUILTIN_PRESETS, "custom": config_store.list_user_presets()})
            elif not path.startswith("/api/"):
                self._serve_static(path)
            else:
                self._send_json({"error": "Unknown endpoint"}, 404)
        except Exception as exc:
            self._send_json({"error": str(exc)}, 500)

    def do_POST(self):
        path = urlparse(self.path).path
        try:
            body = self._read_json()
            if path == "/api/game-dir":
                with WRITE_LOCK:
                    state = self.server.set_game_dir(str(body.get("path") or ""))
                self._send_json(state)
            elif path == "/api/preview":
                if not self.server.game_dir:
                    raise ValueError("请先选择游戏目录")
                gd = Path(self.server.game_dir)
                old_cfg, _ = config_store.load_config(gd)
                new_cfg = schema.validate_config(body.get("config", {}))
                diffs = config_store.compute_diff(old_cfg, new_cfg)
                config_preview = config_store.render_config_txt(gd, new_cfg)
                launch = config_store.build_launch_commands(
                    gd,
                    new_cfg,
                    server_ip=str(body.get("server_ip") or ""),
                    data_path=str(body.get("data_path") or ""),
                    proton_path=str(body.get("proton_path") or "/usr/share/steam/compatibilitytools.d/proton-cachyos-slr"),
                )
                self._send_json({"diffs": diffs, "config_txt": config_preview, "launch": launch})
            elif path == "/api/save":
                if not self.server.game_dir:
                    raise ValueError("请先选择游戏目录")
                gd = Path(self.server.game_dir)
                with WRITE_LOCK:
                    old_cfg, _ = config_store.load_config(gd)
                    new_cfg = schema.validate_config(body.get("config", {}))
                    diffs = config_store.compute_diff(old_cfg, new_cfg)
                    backup_id = config_store.create_backup(gd, reason="save")
                    written_files: list[str] = []

                    rendered = config_store.render_config_txt(gd, new_cfg)
                    config_store.atomic_write_bytes(gd / "config.txt", rendered.encode("utf-8"))
                    written_files.append("config.txt")

                    if body.get("sync_map_list"):
                        ml = config_store.rewrite_map_list_mode(gd, new_cfg["match"]["Mode"])
                        if ml is not None:
                            config_store.atomic_write_bytes(gd / "MapList.txt", ml.encode("utf-8"))
                            written_files.append("MapList.txt")

                    if "bot_names" in body and isinstance(body["bot_names"], list):
                        names = config_store.validate_bot_names(body["bot_names"])
                        config_store.atomic_write_bytes(
                            gd / "bf1bot_names.txt", ("\n".join(names) + "\n").encode("utf-8")
                        )
                        written_files.append("bf1bot_names.txt")

                    live_count = sum(1 for d in diffs if d["sync"] == "live")
                    respawn_count = sum(1 for d in diffs if d["sync"] == "respawn")
                    restart_count = sum(1 for d in diffs if d["sync"] == "restart")
                    self._send_json({
                        "ok": True,
                        "backup_id": backup_id,
                        "written_files": written_files,
                        "diffs": diffs,
                        "summary": {"live": live_count, "respawn": respawn_count, "restart": restart_count},
                        "state": self.server.build_state(),
                    })
            elif path == "/api/live/action":
                if not self.server.game_dir:
                    raise ValueError("未设置游戏目录")
                res = live_sync.send_panel_action(
                    Path(self.server.game_dir),
                    slot=int(body["slot"]),
                    ticket=int(body["ticket"]),
                    action=int(body["action"]),
                )
                self._send_json(res)
            elif path == "/api/rollback":
                if not self.server.game_dir:
                    raise ValueError("未设置游戏目录")
                with WRITE_LOCK:
                    restored = config_store.restore_backup(Path(self.server.game_dir), str(body.get("backup_id") or ""))
                self._send_json({"ok": True, "restored": restored, "state": self.server.build_state()})
            elif path == "/api/presets":
                with WRITE_LOCK:
                    item = config_store.save_user_preset(
                        str(body.get("name") or ""),
                        str(body.get("description") or ""),
                        body.get("config", {}),
                    )
                self._send_json({"ok": True, "preset": item, "custom": config_store.list_user_presets()})
            else:
                self._send_json({"error": "Unknown endpoint"}, 404)
        except ValueError as exc:
            self._send_json({"error": str(exc)}, 400)
        except Exception as exc:
            self._send_json({"error": str(exc)}, 500)

    def do_DELETE(self):
        path = urlparse(self.path).path
        try:
            if path.startswith("/api/presets/"):
                preset_id = unquote(path.split("/api/presets/", 1)[1])
                with WRITE_LOCK:
                    config_store.delete_user_preset(preset_id)
                self._send_json({"ok": True, "custom": config_store.list_user_presets()})
            else:
                self._send_json({"error": "Unknown endpoint"}, 404)
        except ValueError as exc:
            self._send_json({"error": str(exc)}, 400)
        except Exception as exc:
            self._send_json({"error": str(exc)}, 500)


def main():
    parser = argparse.ArgumentParser(description="BF1BOT Linux/Proton 极简管理面板")
    parser.add_argument("--port", type=int, default=DEFAULT_PORT, help=f"监听端口（默认 {DEFAULT_PORT}）")
    parser.add_argument("--game-dir", type=str, default=None, help="指定《战地 1》游戏目录")
    parser.add_argument("--no-browser", action="store_true", help="启动时不自动打开浏览器")
    args = parser.parse_args()

    srv = PanelServer(args.port, game_dir=args.game_dir)
    url = f"http://{HOST}:{args.port}"
    print(f"BF1BOT Linux 管理面板已启动: {url}")
    if srv.game_dir:
        print(f"当前游戏目录: {srv.game_dir}")
    if not args.no_browser:
        threading.Timer(0.4, lambda: webbrowser.open(url)).start()
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        print("\n已停止。")
    finally:
        srv.server_close()


if __name__ == "__main__":
    main()

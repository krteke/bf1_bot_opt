# AGENTS.md

## Scope & Target Environment

- **Platform**: Linux only via Proton (`proton-cachyos-slr` at `/usr/share/steam/compatibilitytools.d/proton-cachyos-slr`). Windows host compatibility is explicitly out of scope.
- **Target Binaries**:
  - Host: `bf1_no_drm.exe` (BF1 build `5161504`, SHA-256 `9191665b7e8221e9ffd759a5474ab75f68d5e421c8ad3f7a03b574e92cee3373`).
  - Mod DLL: MSK Alpha `v0.5` (`55bba39c8d76a5278f3f5536874038725fbd435aec51bbf4e14e31430f007e4d`) and `v0.5.1` (`bd896005008ddb8208ebb9294497e5da8b7edde101de45e9aa87d03d54635fa5`), loaded from adjacent `bf1bot.dll` or `dinput8_misaka.dll`.
- **Deliverables**:
  - Single merged proxy DLL: `proxy/dinput8.dll`
  - Standalone zero-dependency management panel: `panel/`

## Architecture

### `proxy/` (C + x86-64 GAS, built with `x86_64-w64-mingw32-gcc`)
- `proxy/linux/` + `proxy/minhook/`: Linux/Proton compatibility layer installed on `DLL_PROCESS_ATTACH` before loading the MSK DLL (XCA decompression bridge for native `cabinet.dll`, `kernelbase`/`kernel32` CpuSet EAT extension, `WinVerifyTrust` redirect `bf1_no_drm.exe` -> `bf1.exe`, `-dataPath` injection into child processes).
- `proxy/alpha5_mod.inc`: Dual-version `A5ModLayout` tables (`a5_mod_v05`, `a5_mod_v051`, active pointer `a5m`) containing all 44 verified code anchors, 8 MSK helper function RVAs, and 14 data/BSS global RVAs. Never hardcode single-version MSK RVAs outside `alpha5_mod.inc`.
- `proxy/proxy.c`: Entry point, SHA-256 verification, `detect_alpha_phase()` (distinguishing bootstrap vs active solo/client/dedicated-server processes), memory/page primitives, `gameplay_install()`, and 6 `dinput8` export forwarders.
- `proxy/repair.S`: 15 x86-64 RIP-local veneers (`a5_horse_report`, `a5_host_tick`, `a5_host_hit`, `a5_host_hp`, `a5_host_smoke`, `a5_host_kit`, `a5_host_permission`, `a5_host_deploy`, `a5_host_name`, `a5_host_driver`, `a5_team_a`, `a5_team_b`, `a5_team_c`, `a5_team_request`, `p1_call`).
- `proxy/alpha5_server.inc`: File-backed 4096-byte shared memory (`bf1bot_panel.shm`) with seqlock + 64-bit action/shortcut mailboxes so both the Linux web panel (`mmap`) and Wine client (`a5_local_keys` thread) communicate with the dedicated server.

### `panel/` (Python 3 stdlib + vanilla HTML/CSS/JS)
- `panel/server.py`: Local HTTP server (`127.0.0.1:18765`).
- `panel/schema.py`: Supported hashes, `[Match]`/`[Bots]`/`[Player]`/`[Network]`/`[Operations]`/`[OfflineAI]` schema, weapon/gadget catalogs, built-in presets, and validators.
- `panel/config_store.py`: Comment- and credential-preserving INI read/write, `MapList.txt` sync, `bf1bot_names.txt`, atomic writes, backups/rollback, and Proton launch command generation.
- `panel/live_sync.py`: `/proc` scanning for `bf1_no_drm.exe`, `bf1bot_panel.shm` seqlock reader & action writer, and log telemetry parser (`bf1bot_test5.log`, `bf1_proxy.log`, `bf1_proxy_server.log`).

## Build & Verification Commands

```bash
# Clean build (must produce 0 errors, 0 warnings)
make clean dll

# Verify frontend JS syntax
node --check panel/static/app.js

# Verify Python syntax
python3 -m py_compile panel/server.py panel/schema.py panel/config_store.py panel/live_sync.py
```

## Rules

1. Any Win32/NT API imported by `proxy/dinput8.dll` MUST exist in `/usr/share/steam/compatibilitytools.d/proton-cachyos-slr/files/lib/wine/x86_64-windows/`.
2. Never commit binaries (`*.dll`, `*.exe`, `*.o`), logs (`*.log`), or runtime files (`bf1bot_panel.shm`).
3. Keep `proxy/dinput8.dll` fingerprint strings (`=== linux compat attach ===` and `Alpha %s solo verified` / `alpha5 host roster=`) aligned with `panel/config_store.py:inspect_game_dir()`.
4. Keep `detect_alpha_phase()` returning `ALPHA_BOOT` for MSK's short-lived bootstrap processes (both client and `-server` without `-Server.OutgoingFrequency`/`-Online.Backend`) so they never race or zero `bf1bot_panel.shm`.

# Repository Instructions

## Scope & Target Platform
- **Target environment**: Linux running Battlefield 1 (`bf1_no_drm.exe`, build `5161504`) under Proton (tested with `proton-cachyos-slr`), paired with MSK Alpha `v0.5` or `v0.5.1` (`bf1bot.dll` / `dinput8_misaka.dll`).
- **Windows host compatibility is out of scope.** Do not add Windows launcher/GUI code or legacy v0.3/v0.4/bf1offline compatibility layers.

## Architecture
- **Unified Zig 0.17+ workspace** (`build.zig` + `build.zig.zon`).
- **`shared/shm.zig`**: Single source of truth for the 4096-byte `bf1bot_panel.shm` (`T5Panel`) layout with `comptime` `@offsetOf`/`@sizeOf` checks, imported by both `dinput8.dll` and `bf1-panel`.
- **`proxy/`** -> `zig-out/bin/dinput8.dll` (`x86_64-windows-gnu`, `dinput8.def` ordinals `@1..@6`, `dll_export_fns = false`):
  - `proxy/src/linux/`: Proton compatibility layer (`xca.zig`, `cpuset.zig`, `datapath.zig`, `compat.zig`, `log.zig`, `util.zig`, `mod.zig`), installed before loading the MSK DLL.
  - `proxy/src/mod_layout.zig`: Dual-version `A5ModLayout` (`v05` + `v051`) centralizing all MSK RVAs and anchor bytes.
  - `proxy/src/gameplay/`: Modular gameplay hooks (`state`, `vehicles`, `elites`, `loadout`, `cavalry`, `sight`, `priority`, `server`, `rules`, `host`).
  - `proxy/repair.S` & `proxy/minhook/`: Compiled directly into `dinput8.dll` by `build.zig`.
- **`panel/`** -> `zig-out/bin/bf1-panel` (statically linked native Linux ELF):
  - `panel/assets.zig`: Embeds `panel/static/*` and `panel/data/*` via `@embedFile`.
  - `panel/src/`: `main.zig` (HTTP server), `schema.zig`, `config_store.zig`, `live_sync.zig`.

## Build & Verification
1. Build everything, run fmt and tests:
   ```bash
   zig fmt . && zig build && zig build test
   ```
2. Verify any new Win32/NT API imports in `zig-out/bin/dinput8.dll` against `/usr/share/steam/compatibilitytools.d/proton-cachyos-slr/files/lib/wine/x86_64-windows/` (ensure only `kernel32.dll` + standard Wine API-sets are imported, and exact 6 exports `@1..@6` remain intact).
3. When updating MSK RVAs or hooks, keep `proxy/src/mod_layout.zig` in sync for both `v0.5` and `v0.5.1`.
4. Maintain `bf1bot_panel.shm` ABI compatibility in `shared/shm.zig` (`T5Panel` seqlock, 64-bit `request`/`shortcut` mailboxes, `player_elites`, `server_pid`, `unix_ms`).

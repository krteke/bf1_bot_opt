# Repository Instructions

## Scope & Target Platform
- **Target environment**: Linux running Battlefield 1 (`bf1_no_drm.exe`, build `5161504`) under Proton (e.g. `proton-cachyos-slr`), paired with MSK Alpha `v0.5` or `v0.5.1` (`bf1bot.dll` / `dinput8_misaka.dll`).
- **Windows host compatibility is out of scope.** Do not add Windows launcher/GUI code or legacy v0.3/v0.4/bf1offline compatibility layers.
- **Never hardcode any Proton installation path** in code, build scripts, or UI defaults.

## Architecture
- **Unified Zig 0.17+ workspace** (`build.zig` + `build.zig.zon`).
- **`shared/`**: Single source of truth imported by both `dinput8.dll` and `bf1-panel`:
  - `shared/shm.zig`: 4096-byte `bf1bot_panel.shm` (`T5Panel`) ABI with `comptime` `@offsetOf`/`@sizeOf` checks.
  - `shared/protocol.zig`: Known binary SHA-256 hashes, 22 vehicle claim keys, tuning channel ranges/roots/limits, and SHM TTL constants.
- **`proxy/`** → `zig-out/bin/dinput8.dll` (`x86_64-windows-gnu`, `dinput8.def` ordinals `@1..@6`, `dll_export_fns = false`):
  - `proxy/src/linux/`: Proton compatibility layer (`xca.zig`, `cpuset.zig`, `datapath.zig`, `compat.zig`, `log.zig`, `util.zig`, `mod.zig`), installed before loading the MSK DLL.
  - `proxy/src/mod_layout.zig`: Dual-version `A5ModLayout` (`v05` + `v051`) centralizing all MSK RVAs and anchor bytes.
  - `proxy/src/gameplay/`: Modular gameplay hooks & runtime tuning (`state`, `vehicles`, `elites`, `loadout`, `cavalry`, `sight`, `priority`, `server`, `rules`, `host`, `tuning`, `tuning_reflect`).
  - `proxy/repair.S` & `proxy/minhook/`: Compiled directly into `dinput8.dll` by `build.zig`.
- **`panel/`** → `zig-out/bin/bf1-panel` (standalone native Linux ELF):
  - `panel/ui/`: Svelte 5 + Tailwind CSS v4 + TypeScript + Vite frontend managed by `pnpm` (built on demand via `zig build ui` into gitignored `panel/ui/dist/`).
  - `panel/data_assets.zig` & `panel/ui_assets.zig`: Embed `panel/data/*` and `panel/ui/dist/*` via `@embedFile`.
  - `panel/src/`: `main.zig` (HTTP server), `schema.zig`, `config_store.zig`, `tuning_store.zig`, `live_sync.zig`.
- **`tools/check_pe.zig`**: Automated PE gatekeeper run by `zig build check`.
- **`docs/`**: `BF1_5161504_OFFSETS.md` (Frostbite TypeInfo & RVA reference) and `RUNTIME_TUNING_DESIGN.md` (runtime tuning architecture & Phase 2/3 roadmap).

## Build & Verification
1. Frontend check + Zig fmt + full build + PE gatekeeper + host unit tests:
   ```bash
   pnpm --dir panel/ui check
   zig fmt
   zig build
   zig build check            # optional: -Dproton-dir=/path/to/proton
   zig build test --summary all
   ```
   Use `zig build panel -Dskip-ui` when iterating on Zig backend code only, or `zig build dll` when touching only `proxy/`.
2. `zig build check` automatically verifies `dinput8.dll` has exact 6 exports `@1..@6`, imports only `kernel32.dll` APIs present in Proton Wine (+ CRT heap), valid TLS directory, and panel fingerprint string.
3. When updating MSK RVAs or hooks, keep `proxy/src/mod_layout.zig` in sync for both `v0.5` and `v0.5.1`.
4. Maintain `bf1bot_panel.shm` ABI compatibility in `shared/shm.zig` (`T5Panel` seqlock, 64-bit `request`/`shortcut` mailboxes, `player_elites`, `server_pid`, `unix_ms`, and `0x828+` tuning telemetry tail).

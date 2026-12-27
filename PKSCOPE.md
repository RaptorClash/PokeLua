# PKScope Integration Guide (`RaptorClash/PokeLua`)

This guide covers all configuration, in-game setup, controls, multi-instance hunting, and troubleshooting for the **PKScope Shiny Bot** Lua scripts in this fork of [Real96/PokeLua](https://github.com/Real96/PokeLua).

> **Note:** PKScope Lua automation runs on **desktop emulators** (Windows / macOS / Linux). The scripts talk to [PKScope](https://github.com/RaptorClash/pkscope) exclusively via its local HTTP API (`127.0.0.1:59123`) or the optional offline CLI (`pkscope.exe --offline`).

---

## Prerequisites

- **PKScope Desktop** running locally (recommended for live sync & auto-discovery via `server_session.json`).
  - Alternatively, keep PKScope closed and use the **Offline CLI Fallback** (`pkscope.exe --offline`).
- **Gen 3:** Latest development build of **mGBA** (supports Lua scripting).
- **Gen 4 & Gen 5:** **DeSmuME** with Lua 5.1 support (`lua51.dll` on Windows; see the original emulator notes in [`README.md`](./README.md)).

---

## Available Scripts & In-Game Save Setup

### Gen 3 — Pokémon Emerald (`mGBA`)

All Gen 3 bots automatically detect game language (`DE`, `EUR`, `USA`, `JPN`) and disable unused RNG tabs/polling for maximum multi-instance stability and fast-forward speed.

> **Emerald Broken RNG Fix:** Emerald always resets its initial seed to `0x00000000` on soft reset. All Gen 3 bots enable `USE_RANDOM_SEED_FIX = true` by default to advance the RNG seed after reboot so repeated resets do not produce identical frames.

| Script | In-Game Save Setup | Extra Console Commands |
| --- | --- | --- |
| `Gen 3/mGBA/E_RNG_mGBA_StaticShinyBot_PKScope.lua` | Save directly in front of a static encounter (e.g. Rayquaza, Regi trio, starters). | `toggleBot()`, `listHunts()`, `setHunt(n)`, `nextHunt()` |
| `Gen 3/mGBA/E_RNG_mGBA_StepShinyBot_PKScope.lua` | Save one step away from a step-trigger encounter (e.g. Kyogre in Marine Cave, Groudon in Terra Cave). | `setDirection("UP"/"DOWN"/"LEFT"/"RIGHT")` |
| `Gen 3/mGBA/E_RNG_mGBA_BreedingShinyBot_PKScope.lua` | Leave 2 parents in the Route 117 Day Care and save on a straight path shortly before the 255-step egg check (live step counter is displayed in the tab). | `setWalkAxis("HORIZONTAL"/"VERTICAL")` |

### Gen 4 — Pokémon Platinum (`DeSmuME`)

All Gen 4 bots automatically detect game language (including German `0x44` / `GER`).

| Script | In-Game Save Setup | Controls |
| --- | --- | --- |
| `Gen 4/DeSmuMe/Pt_RNG_DeSmuMe_StaticShinyBot_PKScope.lua` | Save directly in front of a static encounter (e.g. Giratina, Darkrai, Shaymin). Includes optional `USE_RANDOM_LCRNG_STEPS` (simulates 0–15 journal flips after reboot). | `9`/`Numpad 9` (Bot), `H` (Hunt), `R` (Reload), `1`–`8` (RNG HUD) |
| `Gen 4/DeSmuMe/Pt_RNG_DeSmuMe_BreedingShinyBot_PKScope.lua` | Leave 2 parents in the Solaceon Town Day Care and save shortly before the 255-step check on the vertical road. Check `DAYCARE_EGG_PID_OFFSET` (default `0x1794`) on first run. | `9`/`Numpad 9` (Bot), `H` (Hunt), `R` (Reload), `X` (Axis) |

### Gen 5 — Black / White & Black 2 / White 2 (`DeSmuME`)

All Gen 5 bots automatically detect game language (including German `0x44` / `GER`).

| Script | In-Game Save Setup | Controls |
| --- | --- | --- |
| `Gen 5/DeSmuMe/BW_RNG_DeSmuMe_StaticShinyBot_PKScope.lua` | Save directly in front of a static encounter (e.g. Kyurem, Cobalion, Terrakion). | `9`/`Numpad 9` (Bot), `H` (Hunt), `R` (Reload), `1`–`8` (RNG HUD) |
| `Gen 5/DeSmuMe/BW_RNG_DeSmuMe_BreedingShinyBot_PKScope.lua` | Save on Route 3 directly in front of the Day-Care Man **once he holds an egg**, with at least 1 free party slot (max 5/6 Pokémon). Supports Masuda Method. | `9`/`Numpad 9` (Bot), `H` (Hunt), `R` (Reload) |
| `Gen 5/DeSmuMe/B2W2_RNG_DeSmuMe_StaticShinyBot_PKScope.lua` | Save directly in front of a static encounter. | `9`/`Numpad 9` (Bot), `H` (Hunt), `R` (Reload), `1`–`8` (RNG HUD) |
| `Gen 5/DeSmuMe/B2W2_RNG_DeSmuMe_BreedingShinyBot_PKScope.lua` | Save on Route 3 directly in front of the Day-Care Man **once he holds an egg**, with at least 1 free party slot (max 5/6 Pokémon). Supports Masuda Method & Shiny Charm. | `9`/`Numpad 9` (Bot), `H` (Hunt), `R` (Reload) |

---

## `PKSCOPE_CONFIG` Reference

Every `*_PKScope.lua` script exposes a `PKSCOPE_CONFIG` table at the top of the file:

| Key | Default | Description |
| --- | --- | --- |
| `ENABLED` | `true` | Enable/disable PKScope communication. |
| `API_HOST` | `"127.0.0.1"` | Local PKScope API host (overridden by `server_session.json`). |
| `API_PORT` | `59123` | Local PKScope API port (overridden by `server_session.json`). |
| `SESSION_FILE` | `""` | Explicit path to `server_session.json`. Leave empty for auto-discovery. |
| `AUTH_TOKEN` | `""` | Manual Bearer token fallback (only needed for LAN mode or without session file). |
| `OFFLINE_CLI_FALLBACK` | `true` | Automatically invoke `pkscope.exe --offline` when PKScope Desktop is closed. |
| `CLI_PATH` | `""` | Explicit path to `pkscope.exe` (empty = auto-discovery). |
| `DB_DIR` | `""` | Explicit path to PKScope `database/` folder (empty = auto-discovery). |
| `INSTANCE_ID` | `"emu_1"` | Unique emulator window ID for multi-instance hunting (`"emu_1"` .. `"emu_4"`). |
| `HUNT_ID` | `""` | Optional fixed hunt ID (empty = `AUTO`, uses the single active hunt or UI selection). |
| `DEX_ID` | `""` | Optional Pokédex ID for automatic caught-state sync (e.g. `"dex_hoenn"`, `"dex_sinnoh"`, `"dex_unova"`). |
| `AUTO_MARK_CAUGHT` | `true` | Mark caught Pokémon in PKScope when party count increases *(where supported)*. |
| `AUTO_LOG_PHASE` | `true` | Log a phase automatically if a shiny differs from `TARGET_SPECIES_ID` *(where supported)*. |
| `AUTO_PAUSE_ON_SHINY` | `true` | Automatically pause the active PKScope hunt when a shiny is found. |
| `STOP_ALL_INSTANCES_ON_SHINY` | `true` | Write a shared signal file so all other running emulator windows stop when one finds a shiny. |
| `TARGET_SPECIES_ID` | `0` | National Dex ID of your target Pokémon (e.g. `384` Rayquaza, `487` Giratina, `646` Kyurem). `0` disables phase distinction. |

---

## `BOT_CONFIG` Reference

Common timing and reset settings (values vary slightly per generation/script):

- `BATTLE_WAIT_FRAMES` — Frames to wait after battle start before reading RAM (60 frames ≈ 1 s).
- `RESET_DELAY_FRAMES` — Short pause after confirming non-shiny before triggering a reset.
- `MAX_RANDOM_BOOT_DELAY` — Maximum random frame delay on the title screen to vary initial seeds.
- `MAX_PHASE_FRAMES` — Safety timeout per state before performing an automatic recovery reset.
- `USE_HARD_RESET` — `true` uses `emu:reset()` / `emu.reset()`; `false` holds the classic soft-reset button combination (`A+B+Start+Select` on GBA, `L+R+Start+Select` on NDS).
- `RESET_ON_SCRIPT_LOAD` — Keep `false` so loading the script in front of a target Pokémon never resets immediately.
- `DEBOUNCE_FRAMES` — Minimum frames between two passive (manual reset) encounter detections.
- `USE_RANDOM_SEED_FIX` *(Gen 3)* / `USE_RANDOM_LCRNG_STEPS` *(Gen 4)* — Randomizes RNG state after soft reset.
- `SKIP_CGEAR` *(Gen 5 Static)* — Optional automatic C-Gear popup skip after reboot.

---

## Auto-Discovery & Offline Fallback

### Session Auto-Discovery (`server_session.json`)
Scripts check the following locations in order:
1. `PKSCOPE_CONFIG.SESSION_FILE` (if set)
2. `%PKSCOPE_DB_DIR%/.runtime/server_session.json`
3. Common portable/project paths (e.g. `C:/Portable/PKScope/database/.runtime/server_session.json`) and relative `database/.runtime/server_session.json` directories.

### HTTP Transport (DeSmuME)
1. **LuaSocket** (if installed in your DeSmuME Lua environment)
2. **`curl.exe` fallback** (`C:\Windows\System32\curl.exe` or `PATH`)

### Offline CLI Fallback
If no running PKScope Desktop API is reachable (no token or connection refused) and `OFFLINE_CLI_FALLBACK = true`, scripts fall back to:

```text
pkscope.exe --offline --db-dir "<database_dir>" shiny inc ...
pkscope.exe --offline --db-dir "<database_dir>" shiny list --json
pkscope.exe --offline --db-dir "<database_dir>" shiny phase ...
pkscope.exe --offline --db-dir "<database_dir>" mark --dex ... --caught --json
```

---

## Multi-Instance Hunting

1. Copy/configure each emulator instance with its own unique `INSTANCE_ID` (e.g. `"emu_1"`, `"emu_2"`, `"emu_3"`, `"emu_4"`).
2. Keep `STOP_ALL_INSTANCES_ON_SHINY = true`.
3. Select the same hunt in all instances (either `AUTO` if only one hunt is active, or explicitly via `H` / `setHunt(n)`).
4. When any instance finds a shiny, it:
   - Reports the encounter to PKScope and pauses the active hunt (if `AUTO_PAUSE_ON_SHINY = true`).
   - Writes `%TEMP%\pkscope_shiny_found_<huntKey>.txt`.
   - Every other instance detects the signal, stops resetting, displays `STOPP (...)`, and pauses emulation.

---

## Troubleshooting

- **`NO TOKEN` / `server_session.json not gefunden`:** Start PKScope Desktop, or set `SESSION_FILE` / `AUTH_TOKEN` explicitly, or configure `CLI_PATH` and `DB_DIR` for offline mode.
- **Multiple active hunts (`AUTO (!N aktiv->H)`):** Press **`H`** (DeSmuME) or run **`listHunts()` / `setHunt(n)`** (mGBA) to pin a specific hunt.
- **Gen 4 Platinum Breeding Bot egg PID not updating:** Verify `DAYCARE_EGG_PID_OFFSET` (default `0x1794`) against your ROM region.
- **mGBA performance / flickering:** Enlarge the Lua console window; the Gen 3 bots already throttle HUD updates via `UI_UPDATE_INTERVAL_FRAMES = 30`.
- **Passive encounter tracking:** Leave the bot turned **OFF** (`IDLE`). Manual soft-resets are still detected and synced to PKScope automatically (debounced by `DEBOUNCE_FRAMES`).

---

## License & Credits

This fork and all `*_PKScope.lua` scripts are distributed under the **GNU General Public License v3.0 (GPL v3)** — see [`LICENSE`](./LICENSE). Original RNG scripts and credits belong to **[Real96/PokeLua](https://github.com/Real96/PokeLua)** and all contributors listed in [`README.md`](./README.md).

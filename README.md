# PokeLua — PKScope Fork

This repository is a fork of [Real96/PokeLua](https://github.com/Real96/PokeLua) that keeps all original scripts **100% unmodified** and adds automated **Gen 3–5 Shiny Hunting Bots** with live integration for **[PKScope](https://github.com/RaptorClash/pkscope)** (desktop emulator support on Windows, macOS, and Linux).

> Full configuration, in-game save setup, multi-instance hunting, and offline CLI fallback are documented in **[`PKSCOPE.md`](./PKSCOPE.md)**.

## PKScope Bot Scripts

| Gen | Emulator | Game | Type | Script |
| --- | --- | --- | --- | --- |
| Gen 3 | mGBA | Emerald | Static Soft-Reset | [`Gen 3/mGBA/E_RNG_mGBA_StaticShinyBot_PKScope.lua`](Gen%203/mGBA/E_RNG_mGBA_StaticShinyBot_PKScope.lua) |
| Gen 3 | mGBA | Emerald | Step-Trigger (Kyogre / Groudon) | [`Gen 3/mGBA/E_RNG_mGBA_StepShinyBot_PKScope.lua`](Gen%203/mGBA/E_RNG_mGBA_StepShinyBot_PKScope.lua) |
| Gen 3 | mGBA | Emerald | Day-Care Breeding | [`Gen 3/mGBA/E_RNG_mGBA_BreedingShinyBot_PKScope.lua`](Gen%203/mGBA/E_RNG_mGBA_BreedingShinyBot_PKScope.lua) |
| Gen 4 | DeSmuME | Platinum | Static Soft-Reset | [`Gen 4/DeSmuMe/Pt_RNG_DeSmuMe_StaticShinyBot_PKScope.lua`](Gen%204/DeSmuMe/Pt_RNG_DeSmuMe_StaticShinyBot_PKScope.lua) |
| Gen 4 | DeSmuME | Platinum | Day-Care Breeding | [`Gen 4/DeSmuMe/Pt_RNG_DeSmuMe_BreedingShinyBot_PKScope.lua`](Gen%204/DeSmuMe/Pt_RNG_DeSmuMe_BreedingShinyBot_PKScope.lua) |
| Gen 5 | DeSmuME | Black / White | Static Soft-Reset | [`Gen 5/DeSmuMe/BW_RNG_DeSmuMe_StaticShinyBot_PKScope.lua`](Gen%205/DeSmuMe/BW_RNG_DeSmuMe_StaticShinyBot_PKScope.lua) |
| Gen 5 | DeSmuME | Black / White | Day-Care Breeding | [`Gen 5/DeSmuMe/BW_RNG_DeSmuMe_BreedingShinyBot_PKScope.lua`](Gen%205/DeSmuMe/BW_RNG_DeSmuMe_BreedingShinyBot_PKScope.lua) |
| Gen 5 | DeSmuME | Black 2 / White 2 | Static Soft-Reset | [`Gen 5/DeSmuMe/B2W2_RNG_DeSmuMe_StaticShinyBot_PKScope.lua`](Gen%205/DeSmuMe/B2W2_RNG_DeSmuMe_StaticShinyBot_PKScope.lua) |
| Gen 5 | DeSmuME | Black 2 / White 2 | Day-Care Breeding | [`Gen 5/DeSmuMe/B2W2_RNG_DeSmuMe_BreedingShinyBot_PKScope.lua`](Gen%205/DeSmuMe/B2W2_RNG_DeSmuMe_BreedingShinyBot_PKScope.lua) |

## Quick Start & Controls

1. Start **[PKScope Desktop](https://github.com/RaptorClash/pkscope)** (or configure `CLI_PATH` / `DB_DIR` for offline fallback via `pkscope.exe --offline`).
2. Start the Pokémon ROM in **mGBA** or **DeSmuME**, then load the matching `*_PKScope.lua` script.
3. The script auto-discovers `server_session.json` (`127.0.0.1:59123`) and syncs encounters, shinies, and optional phases automatically.

| Emulator | Input / Command | Action |
| --- | --- | --- |
| **mGBA** (Gen 3) | Key `0` or `toggleBot()` | Start / stop Shiny Bot |
| **mGBA** (Gen 3) | `listHunts()` | Reload & print PKScope hunts |
| **mGBA** (Gen 3) | `setHunt(n)` / `setHunt(0)` / `nextHunt()` | Select hunt (`0` = AUTO) or cycle hunts |
| **mGBA** (Gen 3) | `setDirection("UP"/"DOWN"/"LEFT"/"RIGHT")` | Step direction *(Step Bot)* |
| **mGBA** (Gen 3) | `setWalkAxis("HORIZONTAL"/"VERTICAL")` | Walking axis *(Breeding Bot)* |
| **DeSmuME** (Gen 4–5) | Key `9` / `Numpad 9` | Start / stop Shiny Bot |
| **DeSmuME** (Gen 4–5) | Key `H` | Cycle target hunt (`AUTO` / Hunt `1..N`) |
| **DeSmuME** (Gen 4–5) | Key `R` | Reload hunt list from PKScope |
| **DeSmuME** (Gen 4–5) | Key `X` | Toggle walking axis *(Platinum Breeding Bot)* |
| **DeSmuME** (Gen 4–5) | Keys `1`–`8` | Original PokeLua RNG HUD *(Static Bots)* |

**License:** GNU GPL v3 (see [`LICENSE`](./LICENSE)). All `*_PKScope.lua` scripts are derivative works based on `Real96/PokeLua` and communicate with PKScope strictly as separate processes over localhost HTTP / CLI.

---

# PokeLua
Useful lua scripts for RNG abusing in Pokémon games.

Join [Pokemon RNG](https://www.pokemonrng.com) or [Devon Studios](https://devonstudios.it) discord servers to talk about RNG or for assistance!

[![PokemonRNG](https://discordapp.com/assets/07dca80a102d4149e9736d4b162cff6f.ico)](https://discord.gg/d8JuAvg)
[![Devon Studios](https://discordapp.com/assets/07dca80a102d4149e9736d4b162cff6f.ico)](https://discord.gg/7gNVdkdBwA)

## Gen 1 features
### RBG/Y
* Gift Bot
* Stationary Bot
* Fishing Bot
* In-Game Trade Bot
* TID Bot
* Party Pokémon Info checking

## Gen 2 features - _soon_
### GS/C

## Gen 3 features
### RS/FRLG/E
* Rng info checking
* Wild Pokémon info checking
* Breeding info checking
* Roamer Pokémon info checking
* Trainer info checking
* Initial Seed Bot (FRLG only)
* TID Bot (FRLG/E only)
* Party Pokémon info checking
* Box Pokémon info checking
* Checksums info checking (USA/EUR RS only)
  
### C/XD
* Rng info checking
* Enemy Pokémon info checking
* Party Pokémon info checking
* Box Pokémon info checking
* Trainer info checking

## Gen 4 features
### DP/Pt/HGSS
* Rng info checking
* Wild Pokémon info checking
* Breeding info checking
* Roamer Pokémon info checking
* Trainer info checking
* Party Pokémon info checking
* Box Pokémon info checking

## Gen 5 features
### BW/B2W2
* Rng info checking
* Wild Pokémon info checking
* Breeding info checking
* Roamer Pokémon info checking (BW)
* C-Gear Pokémon info checking
* Trainer info checking
* Party Pokémon info checking
* Box Pokémon info checking

## Supported emulators
### mGBA
Use latest development build: [link](https://mgba.io/downloads.html#desktop-os-1)

### Dolphin
Use this build which supports lua scripting: [link](https://github.com/Real96/dolphin/releases)

### DeSmuMe
Use version `0.9.11_x86_dev+`: [link](https://sourceforge.net/projects/desmume/files/desmume/0.9.11/desmume-0.9.11-win32-dev.zip/download)

1) Download the file [lua5.1.dll](https://sourceforge.net/projects/luabinaries/files/5.1.5/Windows%20Libraries/Dynamic/lua-5.1.5_Win32_dll17_lib.zip/download)
2) Move it in DeSmuMe folder
3) Rename it as `lua51.dll`

#### Final folder:
![image](https://github.com/Real96/PokeLua/assets/20956021/e6a21f63-ba96-4cc6-82fa-e9fba93537c6)

### BizHawk
Use latest release: [link](https://github.com/TASEmulators/BizHawk/releases)

## Notes
Be sure to start the game first and only then load the script, regardless of the emulator or game you’re using

## Notes for mGBA scripts
* Be sure to enlarge enough the lua window to avoid text flickering or emulation lagging
* Every time you need to save or load a state, hold `Shift` + `(n)`/`(n)` (ex. `Shift` + `1` to save a state in slot 1 or `1` to load the state in slot 1) with game unpaused

## Notes for DeSmuMe scripts
* Everytime you need to restart the game, press the button `Restart` in the lua window
* Every time you need to save or load a state, pause the game and hold `Shift` + `F(n)`/`F(n)` (ex. `Shift` + `F1` to save a state in slot 1 or `F1` to load the state in slot 1) for some seconds, until you see the message `Saved State (n)`/`Loaded State (n)` appearing on the lower screen for less than a second


## Credits:
* [Kaphotics](https://github.com/kwsch) for the research and for his [gen3](https://projectpokemon.org/home/forums/topic/15187-gen-3-lua-scripts) and [gen5](https://projectpokemon.org/home/forums/topic/15140-pokemon-bw-lua-scripts) scripts
* [Admiral_Fish](https://github.com/Admiral-Fish), [bumba](https://github.com/pkmnbumba), and [EzPzStreamz](https://github.com/SteveCookTU) for the research and for their great app [PokeFinder](https://github.com/Admiral-Fish/PokeFinder) always up to date
* [zep715](https://github.com/zep715) for his [gen1](https://github.com/zep715/rbylua) scripts
* [wwwwwwzx](https://github.com/wwwwwwzx) for his [gen2](https://github.com/wwwwwwzx/gsclua) scripts
* [zaksabeast](https://github.com/zaksabeast) for his Jirachi Wishmaker [script](https://www.reddit.com/r/pokemonrng/comments/5ny1el/scripts_and_guide_to_help_automate_rnging_a_shiny) and for his [wishmaker calculator](https://gist.github.com/zaksabeast/600fdd9579aaa4dde5b93f7207ea6550) 
* [SciresM](https://github.com/SciresM), Zari, [amab](https://github.com/AskMeAboutBirds), [OmegaDonut](https://github.com/OmegaDonut), [Bond697](https://github.com/Bond697), [Lincoln-LM](https://github.com/Lincoln-LM), [StarfBerry](https://github.com/StarfBerry), [Shao](https://github.com/c-poole) and all the other Pokémon researchers!
* [MKDasher](https://github.com/mkdasher) for his [gen4/gen5](https://www.dropbox.com/s/qx2fo1zc44p1jr7/Pokemon%20Gen%204-5%20Lua%20script.rar) scripts
* [BizHawk](https://github.com/TASEmulators/BizHawk), [DeSmuMe](https://github.com/TASEmulators/desmume), [mGBA](https://github.com/mgba-emu/mgba), [VBA-ReRecording](https://github.com/TASEmulators/vba-rerecording) devs
* [SwareJonge](https://github.com/SwareJonge) for his [Dolphin version](https://github.com/SwareJonge/Dolphin-Lua-Core) with lua scripts support

# DMC Style for Leon

A Devil May Cry-inspired style rank (D to SSS) for Leon's combat in **Resident Evil Requiem**, built on
[REFramework](https://github.com/praydog/REFramework). Work in progress.

This repository holds the complete source of everything the mod ships:

| Folder | What it is |
|---|---|
| `mod/` | The installable mod: `reframework/autorun/dmc_style.lua` (the script) and the rank art in `reframework/data/dmc_style/img/`. The release adds the built `dmc_style.dll` in `reframework/plugins/`. |
| `plugin/` | Source of `dmc_style.dll`, a small REFramework plugin that draws the HUD (Dear ImGui on the game's DirectX 12 swapchain) and plays audio (XAudio2) for the Lua script. |
| `importer/` | Source of `DMC5 Audio Importer.exe`, an optional tool for players who own Devil May Cry 5. |
| `art/` | Scripts that generate the rank art from the Pirata One font (SIL OFL). |

Build instructions: [BUILDING.md](BUILDING.md).

## No Devil May Cry 5 files

Neither the mod nor this repository contains any file from Devil May Cry 5. The optional importer builds the DMC5
announcer voice and the Devil Trigger music **from the player's own installed copy**:

- the player selects their Devil May Cry 5 folder in a folder dialog; the tool never searches the drive;
- it refuses to run unless that folder contains `DevilMayCry5.exe` and the game archive `re_chunk_000.pak`;
- it reads only that installation's archives (`importer/repak.py`) and writes only to
  `<Resident Evil Requiem>/reframework/data/dmc_style/snd/`; nothing is downloaded.

## AI disclosure

The code in this repository was written with an AI assistant (Claude, by Anthropic). The design, direction and
in-game testing are by the author.

Not affiliated with or endorsed by Capcom.

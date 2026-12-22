# Things to do
- Tutorial/hints to learn how to play
- SFX and Music
- Deploy server and set IP

# Ideas
- Minimap we must think about it
- Speed control for singleplater

# Bugs

# Corrections

# Things to check

## Build script

From the repository root:

```
./build.sh  <release|demo> [options]
./build.ps1 <release|demo> [options]
```

Running a script with no arguments prints the short flag guide.

- `release` builds the full game and `demo` builds the Steam demo (singleplayer only, era 2 content cap). Both compile with `-o:aggressive` unless `-fast_comp` is passed, which switches to `-o:minimal` for faster iteration.
- Platform is optional: `build.sh` defaults to `-linux` and `build.ps1` defaults to `-windows`. The chosen platform must match the host; Odin cannot cross-link the game executable. `build.ps1` loads `C:\BuildTools\devcmd.ps1` when it exists.
- Options (single dash): `-multiplayer` / `-no-multiplayer` (default on for release, off for demo), `-steam` / `-no-steam` (default on; copies `steam_api64.dll` or `libsteam_api.so` beside the executable), `-profiler` (default off; release only), `-fast_comp` (use `-o:minimal` instead of `-o:aggressive`), `-ip_address <host|url>` (bakes default server addresses into a multiplayer build), `-models <dir>` (release policy folder, default `models/release`), `-demo_policies <dir>` (demo policy folder, default `models/demo`), `-help`.
- `-ip_address` accepts a bare host (`http://host:8080`, `ws://host:7777`) or an `http(s)://` URL (master URL plus its `ws(s)://` relay). Runtime `--master`, `--relay` and `--advertise` still override the baked defaults.
- Outputs: `companiaReal.exe` / `companiaReal` for release and `companiaReal_demo.exe` / `companiaReal_demo` for demo.

## Clarifications and reminders
- Weather is tuned to hurt a settlement, not delete it. Environment damage is a share of each body's maximum health, so one wildfire no longer executes the labour force and spares the army; fire does the same; and a realm only receives the severity its own era can survive (Minor in era 0, Moderate from era 1, Major from era 2, Cataclysm from era 3), falling back to the strongest weather somebody is ready for. That is why an early town can be hurt by a drought or a flood but is never erased by a cataclysm it had no way to prepare for.
- A field needs soil, not a lawn. Farmland used to require ground worth half the food scale, which excluded forest, steppe, marsh, hill and desert: a capital ringed by forest could not place a single field and starved at 100 % for the whole match while it grew. Any arable tile (25 % food) now holds a field, and Land Reclamation also reclaims sand and ash. On the fixed seed block this cut the share of samples at 90 %+ food shortage from 58 % to 22 % and raised peak population from 179 to 197.
- A war is not one skirmish. Peace is unilateral, so a cautious realm used to sue for peace the moment its commit window closed; wars lasted about ninety seconds, shorter than a column needs to reach and storm a hall, and a match churned through twenty-two of them without deciding anything. A war now runs at least `AI_WAR_MIN_SECONDS` (240 s) with a commit window of 150 s and a 180 s truce, which makes wars rare enough to matter: 5 per match, and 82 % of matches decide. Dedicated siege damage (`UnitSiegeDamageMultiplier`: catapult 2.5x, giant 2x, mage 1.5x, turtle 1.25x against buildings) is what a walled town has to answer.
- Towns rest at night instead of stopping: growth slows to `GROWTH_NIGHT_SPEED_PERCENT` rather than freezing for the whole dark half of the cycle, which used to eat a third of every match.
- The AI staffs its fields before it pays for comfort. Job conversions no longer reserve half the town, extra farmers are not hired when there is no field for them, and housing is held back while the realm is saving for its next charter. Expansion needs a town that can spare the settlers, because two towns of three citizens are weaker than one town of eight.
- Raiding independents is what a realm does while it is alone. Once it has met a neighbour the army is kept for a real war, and a leftover raid order is dropped before the war march is issued: a town holds one order at a time, and counting the neutral quarry as a war used to fill the only war slot the brain allows.
- Milestone tiers are chosen by what they open, not by how many warrior kinds they list. Unlocks are weighted (a bridge counts more than a wall, an order source more than a fence), and a stranded realm takes the bridge option every time. Before this, tiers with the same warrior count were a coin flip, so a realm that lost the flip never built a bridge, a wall or a cannon in its life, and never fired the orders those buildings unlock.
- Damage orders aim at the largest hostile cluster within `AI_ORDER_CLUSTER_SPAN` tiles, and only fall back to the middle of the nearest enemy town when the enemy has nothing in the field. Bombing a thousand-hit-point hall while the defending army stands outside was the reason barrages changed nothing.
- The learned contract now gives the policy every tool a player has: raise a bridge, a wall or a work, spend a Crown Insight in any of the five branches, fire either order family, defend another town or call the guards back, and fuse two halls into a district. A learned realm is therefore no longer propped up by the scripted brain researching for it or firing its abilities; only the non-capital towns and the brain's timers stay scripted. The action dimension is reserved at `RL_ACTION_SLOTS` (64) so adding a tool later changes only the legal mask, while the observation set (`Walls`, `Bridges`, `Works`, `CombatSites`, `OrderSources`, five `Tech*` flags) is what pins a policy's input width, so models trained before this change must be retrained rather than reused.
- A model only becomes an opponent through `tools/gate.sh` (Recommendation 3): positive `win-delta` on the real undeveloped start, non-negative on the developed curriculum, no loss in the both-seat duels against the incumbent, and an unchanged scripted control. The first three are measured by two benchmark passes over every chunk candidate, the fourth by rerunning the 40-seed scripted block and diffing it against the current balance snapshot (`tools/logs/balance/final.csv`). When the pool is empty the duel criterion is recorded as `n/a` rather than passed silently; the gate writes `tools/logs/gate/GATE_REPORT.md` and promotes only per-profile winners into `models/release/`.
- Balance is measured, not argued. The first pass on the scripted control (seeds 1000-1039, before/after in `tools/logs/balance/`, notes in `tools/logs/balance/CHANGES.md`) moved decided matches 62 % -> 82 % and the share of samples spent at 90 %+ food shortage 58 % -> 22 %: any arable soil can now hold a field instead of only rich soil, wars last long enough to storm a hall instead of churning through twenty-two a peace per match, siege engines hit masonry harder than bodies, and a second charter outranks the last field. The remaining development ceiling (era 3+ fell with the longer wars) is the next item in that file.
- `./tools/balance.sh` runs `cmd/balance` over a fixed seed block (40 seeds, 256 map, 2 kingdoms, 20000 ticks) with the scripted brain in every seat — no policy involved — and writes `tools/logs/balance/<label>.csv` with one row per match: winner, end tick, contact tick, wars started/ended, orders fired, eras, damage deaths by kind, and per-kingdom towns/population/food shortage/walls/bridges/works/techs. The counters behind it are read-outs only: nothing in the simulation reads them and they are not hashed, so adding them cannot change a match. Compare runs with `tools/balance_report.py before.csv after.csv`, always on the same seed block; `removals_other` is units consumed rather than killed (settlers spent on a founding, mostly).
- Profiling is opt-in at compile time: `odin build . -define:PROFILING=true` enables instrumentation, `profiler.log` and the periodic `WORLD HASH` (which costs a few ms on a large map). It is disabled by default.
- Multiplayer is enabled by default and can be opted out at compile time: `odin build . -define:MULTIPLAYER=false` builds the stripped singleplayer-only executable, with the multiplayer menu, lobby, hosting/joining, master-server client and relay networking compiled out. Local achievements and Steam integration (when `STEAM` is enabled) stay compiled in. Default server endpoints are compile-time defines (`MASTER_URL`, `RELAY_URL`, `ADVERTISE_ADDRESS`; the build script's `-ip_address` fills them); the runtime `--master`, `--relay` and `--advertise` flags still override them.
- Demo builds are enabled at compile time with `odin build . -define:DEMO=true` (default false). See the Demo content register below for what is included, what is reserved for the full game, and how demo policies and saves behave.
- Achievements are local-first and saved in `achievements.cfg` by stable plan key, independent of match saves. The main-menu Achievements screen shows all planned achievements with locked/unlocked state, title and description, and unlocks slide up from the bottom-right as a toast. The menu and local achievements are available in every build, including when `MULTIPLAYER` is enabled and during online matches; only the online-specific achievements are gated by `MULTIPLAYER`.
- Steam integration is enabled by default and can be opted out at compile time: `odin build . -define:STEAM=false` compiles out the Steamworks dependency. When `STEAM` is on and Steam is running, local achievements mirror to Steam (Steam achievement API names match the plan keys) and merge back when stats arrive; the platform Steam library (`steam_api64.dll` on Windows, `libsteam_api.so` on Linux) must sit next to the executable. On Linux the loader only finds it when the build sets an `$ORIGIN` rpath or `LD_LIBRARY_PATH` includes the executable directory; the Steamworks package links the x86-64 `redistributable_bin/linux64/libsteam_api.so` (SONAME `libsteam_api.so`). The host lobby lists online Steam friends and can invite them directly or through the Steam invite overlay; invites use the connect string `compania-real:join:<matchId>:<relayUrl>`, which is also published as the `connect` rich presence, and accepting one from a menu joins that match. Steam avatars are shown in the HUD (the local player in singleplayer, every human kingdom in multiplayer), the host lobby and player rows; seat Steam IDs travel in the session config and roster (session protocol version 9). Steam Deck is Linux x86-64: build the Linux executable on a Linux machine and ship `libsteam_api.so` beside it with an `$ORIGIN` rpath or a launch wrapper, built against a glibc compatible with the Steam Linux Runtime; launches through Steam supply the app id, while `steam_appid.txt` is only needed for local runs outside Steam.
- Save files are versioned at three levels: the save header (`SAVE_VERSION`, now 3), the snapshot format (`SNAPSHOT_FORMAT_VERSION`, 3), and the world state (`WORLD_STATE_VERSION`, now 9). Save v1 and v2 headers are migrated on load; format-3 snapshots with state versions 7 or 8 (which share the layout before the state-9 combat counters) are accepted and have those counters zeroed. Saves from newer versions or unsupported snapshot versions are rejected and labelled `NEWER VERSION`, `INCOMPATIBLE`, or `DAMAGED` in the load menu.

## Demo content register

A demo build is compiled with `odin build . -define:DEMO=true` (default false). The content definitions, save format and all 13 languages stay in the build; the caps live in `demo.odin` (`DEMO_MAX_ERA`, `DEMO_MAX_MILESTONES`, `DEMO_MAX_CROWN_TECH_TIER`, `DEMO_MAX_PLAYERS`, `DEMO_MAP_SIZE_COUNT`, `DEMO_ALLOWED_UNITS`, `DEMO_ALLOWED_BUILDINGS`, `DEMO_ACHIEVEMENTS`). A demo build is always singleplayer and never profiles; `MULTIPLAYER` and `PROFILING` are forced off, and `-crazy_world` and `-hash_trace` are ignored.

### Included in the demo

- **Eras:** eras 0–2 (two of the five milestone tiers; no population cap, growth continues at the era-2 rate).
- **Milestone paths (4 of 10):** `Rangers`, `Mystics`, `Beasts`, `Siege`.
- **Units (11 of 13):** `Villager`, `Builder`, `CombatBuilder`, `WaterCollector`, `Farmer`, `Knight`, `Archer`, `Mage`, `Giant`, `Catapult`, `Explorer`.
- **Buildings (16 of 21):** `TownHall`, `Home`, `Farmland`, `Wall`, `Bridge`, `Cannon`, `Watchtower`, `ArcheryRange`, `MagicSchool`, `GiantPen`, `SiegeWorkshop`, `Path`, `GiantMortar`, `Granary`, `AlchemistWorkshop`, `FireworksGuild`.
- **Crown technologies (tiers 1–3, 15 of 25):** `CoastalBoats`, `FishingFlotillas`, `SeaPower`, `CropRotation`, `Irrigation`, `Granary`, `Carpentry`, `Masonry`, `Roadworks`, `Charters`, `Census`, `Bureaucracy`, `Drill`, `Armory`, `Fortification`.
- **Orders (5 of 8):** `GiantMortar`, `GlacierShell`, `SiegeTremor`, `MiasmaBarrage`, `NapalmBarrage`.
- **Weather and environment:** all seasons and weather kinds; environment events up to Major severity — `Flood`, `Drought`, `Locusts`, `Wildfire`, `Blizzard`, `Earthquake`.
- **World setup:** 2 realms, `SMALL` and `STANDARD` maps, all three generation kinds (`Continents`, `Archipelago`, `Pangaea`).
- **Languages, options and saves:** all 13 languages, all option screens, save slots and autosaves.

### Reserved for the full game

- **Eras 3–5** and the last three milestone tiers.
- **Milestone paths (6 of 10):** `Tide`, `Shadows`, `Bastion`, `Logistics`, `Conquest`, `Dominion`.
- **Units (2 of 13):** `Turtle`, `Rogue`.
- **Buildings (5 of 21):** `TurtlePen`, `ThievesGuild`, `DistrictHall`, `Harbor`, `StarfallSpire`; town fusion (era 5).
- **Crown technologies (tiers 4–5, 10 of 25):** `Harbor`, `Blockade`, `LandReclamation`, `Metropolis`, `Bridgeworks`, `BridgeProject`, `Surveyors`, `HighCouncil`, `Siegecraft`, `Muster`.
- **Orders (3 of 8):** `Blockade`, `WaterBomber`, `Starfall`.
- **Environment:** Cataclysm severity and the events only it can roll (`Eruption`, `Hurricane`, `MeteorShower`).
- **World setup:** 3–4 realms, `LARGE` maps, spectator mode and post-match continue watching.
- **Achievements (6 of 19):** `fuse_towns`, `all_tech`, `final_era`, `weather_the_storm`, `online_match`, `online_host`.
- **Multiplayer:** host/join, lobby, master/relay servers, Steam invites/friends and online play (forced off in demo builds).
- **Attract backdrop:** late-game units and buildings in the menu backdrop (filtered out in demo builds).
- **Debug and tooling:** `-crazy_world`, `-hash_trace` and `PROFILING` (disabled in demo builds).

### Demo rules and compatibility

- **Achievements (13 of 19):** local and Steam expose the same keys — `found_town`, `five_towns`, `first_milestone`, `first_tech`, `all_branches`, `first_war`, `first_peace`, `first_order`, `siege_breaker`, `town_hall_fallen`, `win_match`, `untouched_crown`, `hundred_hearths`; the reserved six are hidden from the list and never synced.
- **Learned AI:** demo builds embed every file in `models/demo/` at compile time (override with `-define:DEMO_POLICY_DIR=...` or `-demo_policies`); release builds embed `models/release/` the same way (`-define:RL_POLICY_DIR=...` or `-models`). Neither needs a `models/` folder beside the executable. Only `.policy` files belong in those folders.
- **Saves:** demo saves load in the full game. Saves containing content or settings outside the demo cap (spectator or more than two realms, a map larger than `STANDARD`, era beyond 2, tech tier beyond 3, or non-demo units/buildings) are rejected by the demo.

## Languages
- Bundled languages: English, Español, Français, Deutsch, Italiano, Português, Polski, Українська, Türkçe, Nederlands, Svenska, Dansk, Norsk.
- The bundled Pixelify Sans fonts include Latin Extended-A and Cyrillic glyphs, so these languages render without extra fonts.
- Language files are tab-separated UTF-8 text files in `lang/`.
- Every `.tsv` file in `lang/` is embedded into the executable at build time (`#load_directory`), so rebuild the game after editing or adding a language. The `lang/` folder is not needed next to the built executable.
- Each file is one selectable language: name the file with its short code (`en.tsv`, `es.tsv`, `fr.tsv`, ...).
- The first line sets the name shown in the language picker: `#name=Español`.
- Every other non-comment line is `English source text<TAB>translated text`. The first column must match the English text used by the game exactly.
- Format placeholders (`%s`, `%d`, `%.1f`, etc.) must be kept in the translation with the same count and order.
- Empty or absent entries fall back to the English source text.
- To add a language, copy `es.tsv`, translate the second column and save it as `lang/<code>.tsv`, then rebuild.
- On first launch, if no language is stored in `options.cfg`, the game asks the player to choose one. Changing it later in Options → Language applies immediately.

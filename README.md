# Things to do
- Tutorial/hints to learn how to play
- SFX and Music
- Demo layer, content cap, feedback link and wishlist page for steam link, discord, YouTube, etc
- Deploy server and set IP
- Build script with a mandatory flag release or demo; another mandatory flag for the platform Linux and Windows; and some optional flags no_multiplayer, no_steam, profiler, IP address and might be there some other that I don't remember 
- Archivements, inivitation, etc for steam. Archivements should be also local, native of the game

# Ideas
- Minimap we must think about it
- Speed control for singleplater

# Bugs

# Corrections
- Remove this text of the multiplayer pause menu. It is overunderstand that it does not actually pause "the war continues while this menu is open."

# Things to check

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
- A model only becomes an opponent through `tools/gate.sh` (Recommendation 3): positive `win-delta` on the real undeveloped start, non-negative on the developed curriculum, no loss in the both-seat duels against the incumbent, and an unchanged scripted control. The first three are measured by two benchmark passes over every chunk candidate, the fourth by rerunning the 40-seed scripted block and diffing it against the current balance snapshot (`tools/logs/balance/final.csv`). When the pool is empty the duel criterion is recorded as `n/a` rather than passed silently; the gate writes `tools/logs/gate/GATE_REPORT.md` and promotes only per-profile winners into `models/`.
- Balance is measured, not argued. The first pass on the scripted control (seeds 1000-1039, before/after in `tools/logs/balance/`, notes in `tools/logs/balance/CHANGES.md`) moved decided matches 62 % -> 82 % and the share of samples spent at 90 %+ food shortage 58 % -> 22 %: any arable soil can now hold a field instead of only rich soil, wars last long enough to storm a hall instead of churning through twenty-two a peace per match, siege engines hit masonry harder than bodies, and a second charter outranks the last field. The remaining development ceiling (era 3+ fell with the longer wars) is the next item in that file.
- `./tools/balance.sh` runs `cmd/balance` over a fixed seed block (40 seeds, 256 map, 2 kingdoms, 20000 ticks) with the scripted brain in every seat — no policy involved — and writes `tools/logs/balance/<label>.csv` with one row per match: winner, end tick, contact tick, wars started/ended, orders fired, eras, damage deaths by kind, and per-kingdom towns/population/food shortage/walls/bridges/works/techs. The counters behind it are read-outs only: nothing in the simulation reads them and they are not hashed, so adding them cannot change a match. Compare runs with `tools/balance_report.py before.csv after.csv`, always on the same seed block; `removals_other` is units consumed rather than killed (settlers spent on a founding, mostly).
- Profiling is opt-in at compile time: `odin build . -define:PROFILING=true` enables instrumentation, `profiler.log` and the periodic `WORLD HASH` (which costs a few ms on a large map). It is disabled by default.
- Online play is opt-out at compile time: `odin build . -define:ONLINE=false` builds the stripped singleplayer-only executable, with the multiplayer menu, lobby, hosting/joining, master-server client and relay networking compiled out. Online play is enabled by default.
- Save files are versioned at three levels: the save header (`SAVE_VERSION`, now 3), the snapshot format (`SNAPSHOT_FORMAT_VERSION`, 3), and the world state (`WORLD_STATE_VERSION`, now 9). Save v1 and v2 headers are migrated on load; format-3 snapshots with state versions 7 or 8 (which share the layout before the state-9 combat counters) are accepted and have those counters zeroed. Saves from newer versions or unsupported snapshot versions are rejected and labelled `NEWER VERSION`, `INCOMPATIBLE`, or `DAMAGED` in the load menu.

## Languages
- Language files are tab-separated UTF-8 text files in `lang/`.
- Every `.tsv` file in `lang/` is embedded into the executable at build time (`#load_directory`), so rebuild the game after editing or adding a language. The `lang/` folder is not needed next to the built executable.
- Each file is one selectable language: name the file with its short code (`en.tsv`, `es.tsv`, `fr.tsv`, ...).
- The first line sets the name shown in the language picker: `#name=Español`.
- Every other non-comment line is `English source text<TAB>translated text`. The first column must match the English text used by the game exactly.
- Format placeholders (`%s`, `%d`, `%.1f`, etc.) must be kept in the translation with the same count and order.
- Empty or absent entries fall back to the English source text.
- To add a language, copy `es.tsv`, translate the second column and save it as `lang/<code>.tsv`, then rebuild.
- On first launch, if no language is stored in `options.cfg`, the game asks the player to choose one. Changing it later in Options → Language applies immediately.

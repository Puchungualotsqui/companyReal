# PPO trainer

From the repository root, with a working Odin installation and platform toolchain:

```sh
odin run cmd/train -- --help
odin run cmd/train -- --updates 1 --rollout 8 --max-ticks 128 --map-size 128 --seed 1 --policy training.policy
```

On Windows, initialize the build environment and explicitly link the dynamic Microsoft C runtime, matching the one used by raylib:

```powershell
. C:\BuildTools\devcmd.ps1
odin run cmd/train -extra-linker-flags:msvcrt.lib -- --help
odin run cmd/train -extra-linker-flags:msvcrt.lib -- --updates 1 --rollout 8 --max-ticks 128 --policy training.policy
```

Add `-extra-linker-flags:msvcrt.lib` before `--` to the other `odin run` examples below when using this Windows toolchain. Do not substitute the static `libcmt.lib`, which conflicts with raylib's dynamic CRT and can cause linker errors. The resulting executable requires the Microsoft Visual C++ runtime on the target machine.

This is headless, single-process training of kingdom 0 against the existing scripted kingdom 1 (`--kingdoms 2`) or against several scripted kingdoms (`--kingdoms 3` or `4`). It uses a stochastic masked categorical PPO actor and a scalar critic. The defaults are a small smoke run, not a claim that the resulting policy will be competent. Game-world allocation, generation, and simulation can still be expensive; runtime depends on the machine and map.

## Options

Options accept either `--name value` or `--name=value`. Numeric values must be decimal integers in the indicated ranges. Paths are relative to the current working directory; their parent directories must already exist.

| Option | Default | Meaning |
| --- | --- | --- |
| `--updates N` | `1` | Maximum PPO fits, 1–100000. |
| `--rollout N` | `8` | Maximum transitions collected per fit, 1–65536. A rollout can cross episode boundaries. |
| `--envs N` | `1` | Worlds stepped in parallel while training, 2–33. `1` uses the single-world collector. Must not exceed `--rollout`; rejected with `--eval`, `--duel`, and `--benchmark`. |
| `--start-mix N` | `0` | Percent of the `--envs` worlds that start with the developed curriculum; the rest start undeveloped. Needs `--envs` greater than 1. |
| `--kingdoms N` | `2` | Maximum kingdoms per match, 2–4. Kingdom 0 is the learner; every other kingdom runs the scripted AI. With three or more kingdoms the action set targets the learner's nearest living rival and the shaping averages over all rivals. |
| `--league-policy PATH` | none | Drive kingdom 1 with this policy instead of the scripted AI (training only, two kingdoms). The league seat gets the same command path, cadence and scripted tech/combat-building passes as the learner and no scripted economy, so matches are policy against policy. |
| `--multi-mix N` | `0` | Percent of the `--envs` worlds that use the full `--kingdoms` count; the rest stay at two kingdoms. Needs `--kingdoms` greater than 2 and `--envs` greater than 1. |
| `--max-ticks N` | `128` | Episode time limit in **simulation ticks**, 1–1000000. One policy decision advances up to 16 ticks, stopping earlier at an episode boundary. |
| `--map-size N` | `128` | Width and height of the square generated map, 64–1024. Generation can still fail for particular settings or seeds. |
| `--seed N` | `1` | Unsigned 64-bit decimal base seed for the first world and learner RNG initialization. |
| `--steps N` | unlimited | Maximum **policy transitions** in this run, 1–1000000000. Collection stops at this limit even if fewer than `--updates` fits have run; the final nonempty partial rollout is fitted. |
| `--policy PATH` | `training.policy` | Inference-only policy export written after the last successful fit. In `--eval` and `--duel` modes this is the first policy to load. |
| `--checkpoint PATH` | none | Also write a resumable PPO checkpoint after the last successful fit. |
| `--resume PATH` | none | Restore the learner from a checkpoint before collecting new transitions. |
| `--profile NAME` | `balanced` | Reward-shaping and learner preset: `balanced`, `aggressive`, `economic`, or `defensive`. |
| `--eval` | off | Load `--policy` through `nn.PolicyRuntime` and benchmark it instead of training. |
| `--eval-episodes N` | `10` | Number of evaluation or duel episodes, 1–100000. |
| `--duel` | off | Run a two-policy headless duel instead of training. Requires `--opponent-policy`. |
| `--opponent-policy PATH` | none | Second policy for `--duel`. |
| `--benchmark` | off | Evaluate every `*.policy` in `--benchmark-dir` plus a scripted-AI baseline across `--eval-episodes` seeded episodes. |
| `--benchmark-dir PATH` | `models/release` | Directory scanned by `--benchmark`. |
| `--developed-start` | off | Trainer-only curriculum: start every episode with developed towns, all buildings and units unlocked, extra resources, and a short scripted pre-roll. |
| `-h`, `--help` | | Print usage and exit. |

A one-transition rollout has zero normalized advantage, so its policy update comes only from the entropy bonus; use longer rollouts for reward-driven policy learning.

For example, this runs at most three fits (8, 8, and 3 transitions) and saves both artifacts:

```sh
odin run cmd/train -- --updates 4 --rollout 8 --steps 19 --seed 42 --policy policy.bin --checkpoint trainer.ckpt
```

To continue training, use a different policy path and optionally replace the checkpoint:

```sh
odin run cmd/train -- --updates 4 --rollout 8 --seed 42 --resume trainer.ckpt --checkpoint trainer.ckpt --policy policy-next.bin
```

### League training

`--league-policy` swaps the scripted opponent for a policy. Both seats are then policy-only: the league kingdom's controller is inert, exactly like the learner's, and both receive the same `AITechUpdate` and `AITryCombatBuilding`-style passes. Use it to train against a pool member instead of the scripted brain:

```sh
odin run cmd/train -- --profile balanced --updates 30 --rollout 1536 --envs 2 \
  --start-mix 50 --kingdoms 2 --max-ticks 6000 --developed-start \
  --league-policy models/release/aggressive.policy \
  --resume models/next/balanced.ckpt --checkpoint models/next/league-balanced.ckpt \
  --policy models/next/league-balanced.policy
```

Policy-against-policy matches only resolve because of the peace lock; with it in place a mirror match finishes in about 280 decisions with a near 50/50 seat split. The league seat has no scripted economy, so it is weaker than the scripted AI: benchmark a league candidate against `models/release/` before promoting it, and expect its head-to-head strength to differ from its strength versus scripted.

### Making matches decisive

Elimination is the only win condition, so a training signal that does not pay for finishing trains sprawling, inconclusive play. Three knobs fix that, all profile-driven except the peace lock:

- `winSpeed` pays the win more the earlier it lands; `truncation` charges for a stalemate; `stepCost` charges every decision. Together they make "attack until the capital falls" strictly better than "trade units until the timer runs out".
- `RL_PEACE_LOCK_TICKS` in `rl_contract.odin` stops the learned seat from signing a peace that would cancel its own siege. Measured against the deployed pool, 300 ticks (75 s) beat 600 and 1200 for every profile — 0.78/0.57/0.62 versus 0.72/0.45/0.53 — so a learned seat trained with free peace needs the escape hatch back. Override with `-define:RL_PEACE_LOCK_TICKS=N` to re-measure.
- The learner seat also receives the same scripted assist the game's `LearnedBrain` runs: timer-driven ability orders, technology, non-capital town economy and the capital's combat building (`LearnedAssistOrders` / `LearnedAssistDecision`). Without it the trainer optimised a strictly poorer kingdom than the one the game deploys, so expansion never paid and late-game strength could not be learned.
- `--kingdoms 3`/`4` with `--multi-mix` trains a share of free-for-all matches, so the policy learns to commit to one rival while others are still alive without losing the duel signal from the remaining worlds.

### Training different models

Profiles change reward shaping and learner hyperparameters while keeping the same observation and action contract, so every exported policy is loadable by the same runtime. Train each variant into its own file:

```sh
odin run cmd/train -- --updates 20000 --rollout 2048 --profile aggressive --policy models/release/aggressive.policy --checkpoint models/aggressive.ckpt
odin run cmd/train -- --updates 20000 --rollout 2048 --profile economic --policy models/release/economic.policy --checkpoint models/economic.ckpt
odin run cmd/train -- --updates 20000 --rollout 2048 --profile defensive --policy models/release/defensive.policy --checkpoint models/defensive.ckpt
```

Each profile is a different training signal, not a different architecture. Profiles also set an `opponent` weight for denying enemy potential, a `towns` weight for expansion, the terminal shaping (`winSpeed`, `truncation`, `stepCost`) and the time horizon (`gamma`). The aggressive profile pays the most for a fast win and the least for a stalemate. Use different `--seed` values as well if you want independently initialized variants of the same profile. A model file carries no profile metadata; pass the matching `--profile` to `--eval`/`--benchmark` when you want returns computed with the same shaping.

Benchmark a model headlessly with the inference path the game will use:

```sh
odin run cmd/train -- --eval --profile aggressive --policy models/release/aggressive.policy --eval-episodes 20 --max-ticks 2000
```

### Demo policies

Both release and demo builds embed their policy folder at compile time with `#load_directory`: release embeds `models/release/`, demo embeds `models/demo/` (override with `-define:RL_POLICY_DIR=...` / `-define:DEMO_POLICY_DIR=...`, or the build scripts' `--models` / `--demo_policies`). Only `.policy` files should sit in those folders — keep checkpoints in `models/` so they are not embedded. Train demo candidates into `models/demo/` and benchmark them with `--benchmark-dir models/demo` before rebuilding the demo.

Build the trainer with `-define:DEMO=true` and `--kingdoms 2` so its worlds and legal actions match the demo slice (era 2, technology tier 3, demo units/buildings/orders). Do not combine that build with `--developed-start`: the curriculum deliberately unlocks full-game units and buildings, which the demo masks out.

### Parallel collection

Simulation, not the network, is the cost of a training step: one decision advances 16 ticks, and a fit of 2048 transitions is ~32,000 ticks. One world per process leaves most cores idle, so `--envs N` runs N independent worlds on N threads:

- The learner samples every action first, then all worlds step in parallel, then the learner appends the N transitions in environment order to a `BatchedRolloutBuffer` and computes per-environment GAE. Actions are sampled serially, so the RNG stream and the resulting policy bytes are reproducible run to run.
- Each world gets its own seed derived from the base `--seed`, environment index, and episode index, so the worlds diverge instead of replaying one trajectory.
- Environment 0 runs on the learner thread; workers claim navigation/A* scratch slots through `game.ParallelWorkerBind`. Construction work is staged per world, so threads cannot mix unit slots.
- Samples per fit are `rounds × N`, so a `--rollout` that is not a multiple of `--envs` leaves a few slots unused. `--steps` stops on a round boundary.
- Each world costs about as much memory as a normal episode (~130 MB at `--map-size 128`); budget `N × that` when choosing `--envs`.
- Scaling is limited by the slowest world in each round and by memory bandwidth. On a 16-core machine, 8 worlds measured ~3.7× and 12 worlds ~4× the single-world throughput for the same transitions, including world generation.

```sh
odin run cmd/train -- --developed-start --envs 12 --updates 100 --rollout 2048 \
  --max-ticks 4096 --map-size 128 --profile balanced \
  --policy models/release/balanced.policy --checkpoint models/balanced.ckpt
```

### Developed-start curriculum

A full-size generated map at `--map-size 128` has enough islands, rivers, and lakes that an undeveloped kingdom reaches only a handful of citizens within a 4096-tick episode. Advanced actions (advanced unit conversions, milestone choices, declared wars) never become legal, so a policy trained from scratch on that start sees almost no signal for them. `--developed-start` is a trainer-only curriculum that fixes the starting point:

- Every used kingdom gets max insight and 500 wood in every town.
- All towns unlock every `BuildingKind` and `UnitKind`, and all milestone tiers are already earned.
- The capital is seeded with builders, villagers, archers, a mage, giant, turtle, catapult, rogue, and combat builders.
- A short pre-roll (up to 256 ticks, a quarter of `--max-ticks`) runs the scripted AI for both kingdoms, so placed buildings and combat buildings exist when the first decision is made.

The pre-roll drives the RL kingdom with the scripted AI and only then hands it back, so the opponent gets no free development head start. `--developed-start` applies to training, `--eval`, `--duel`, and `--benchmark`; use it consistently when training and evaluating. It makes advanced actions reachable, but it is **not** the in-game start: models trained this way see a developed world at tick 0 and can behave poorly on a normal undeveloped start. Benchmark both with and without the flag before trusting a deployment.

`--start-mix N` anneals the curriculum instead of switching it off. With `--envs 8 --start-mix 50`, four worlds use the developed start and four use the real start in every round, so one fit contains both kinds of experience. This is the intended way to adapt a curriculum-trained policy to real matches: fine-tuning on undeveloped worlds alone gives very few legal advanced actions, while a fully developed pool never sees the opening the game actually presents.

`TrainingScriptedStart` is the other half of the scripted baseline: `WorldInit` makes kingdom 0 the local `Human` observer, so without it a scripted baseline episode would have a passive player kingdom. `TrainingScriptedStart` swaps that controller to `game.AIBrain` and calls `game.AIStateInit`, exactly like an AI kingdom in the game. `TrainingScriptedStep` then advances the world in `RL_DECISION_TICKS` slices and computes the same shaped reward as `TrainingStep`, but issues no RL commands.

### Headless two-policy duels

`--duel` runs kingdom 0 and kingdom 1 under two different policies, with the same observation/action contract for both sides, and is intended only as a development comparison tool:

```sh
odin run cmd/train -- --duel --policy models/release/aggressive.policy \
  --opponent-policy models/release/economic.policy --eval-episodes 20 --max-ticks 2000
```

Output includes the winner, both returns, and separate action histograms. The duel reuses `--eval-episodes`, `--seed`, `--max-ticks`, `--map-size`, and `--profile`.

Both seats are policy-only: `TrainingDuelNeutralize` replaces the scripted `AIBrain` that `WorldInit` installs on kingdom 1 with an inert `Human` controller, because a scripted opponent would otherwise play a full economy, tech, expansion and diplomacy game on top of its policy while the RL kingdom gets none of that. Mirror matches (the same policy in both seats) confirmed the contamination: with the scripted brain on kingdom 1, kingdom 1 won 10–35% and kingdom 0 0–10%; after the fix, both seats stay within 0–5% and games truncate. `TrainingDuelStep` still runs the same scripted tech and combat-building pass for both kingdoms.

Duels are also a weak measurement of policy strength: at `--max-ticks 4096` (17 game-minutes) 82–100% of games truncate, and even 16000 ticks (67 game-minutes) leaves ~88% truncated when neither side has a scripted economy. Treat single-digit win-rate differences as noise.

### Benchmark the model pool

`--benchmark` evaluates every `.policy` file in `--benchmark-dir` (default `models/release`) on the same set of episode seeds. It first runs the scripted AI as a baseline on those same seeds, then prints one summary line per policy:

```sh
odin run cmd/train -- --benchmark --benchmark-dir models/release \
  --eval-episodes 20 --seed 1000 --max-ticks 4096 --profile balanced
```

The first line is always `scripted: win=… loss=… trunc=… return=… steps=…`, followed by one line per policy with `win-delta` (model win rate minus scripted win rate). A positive delta means the model wins more often than the scripted AI on the same seeds; `+0.00` with mostly truncations means neither side converts. Win/loss/truncation rates and mean steps are directly comparable across policies. Mean return depends on the selected `--profile` shaping, so use one profile for the whole comparison table. A policy that fails to load is reported and skipped; the command exits nonzero if any policy failed. Keep `--benchmark-dir` clean: unrelated or outdated `.policy` files in the directory (for example `/tmp`) will fail the shape check or distort the table.

`--eval` selects greedy actions every 16 simulation ticks, resets the world between episodes, and reports win/loss/truncation rates, mean return, mean length, and an action histogram. Use held-out `--seed` values and a longer `--max-ticks` than the smoke defaults; the 128-tick default mostly measures the opening build order.

`--duel` uses the same cadence and resets but drives both kingdoms with `PolicyRuntime`. It reports both action histograms so you can see whether two policies actually diverge.

### Scripted opponent behaviour

The scripted brain is not frozen, and benchmarks are only comparable within one build. Realm-level behaviour that changes how fast an AI opponent grows, expands or marches also changes what a benchmark measures. Recent changes worth knowing before comparing numbers:

- The founding hall grants the first Crown Insight (`CROWN_INSIGHT_START`), so a coastal realm buys `Coastal Boats` within seconds instead of after its first milestone.
- `AITechUpdate` puts Seafaring first when no rival can be reached on foot (`AIStranded`, cached and refreshed every 1200 ticks), and `Sea Power` is now the third Seafaring unlock instead of the fourth.
- A realm that can cross water trains one explorer (`AI_EXPLORER_MIN_CITIZENS`), searches up to `AI_SEA_FOUNDING_SPAN` tiles for the next charter, and gives explorers a larger path budget at sea (`EXPLORER_SEA_PATH_EXPANSIONS`).
- A kingdom with at least `AI_RAID_MIN_WARRIORS` and no war sends its army at the nearest independent town. That raid is the first thing that takes an AI army away from its capital, which is what makes contact between separated kingdoms possible.
- Feeding the town comes before arming it: while the town has no farmer or no water collector the army stops at a token garrison.

#### Balance pass after the island work

The batch that follows these notes trains on a changed world, so numbers from earlier stages are not comparable:

- Environment damage is proportional to maximum health (`EnvironmentDamageArea` takes a ratio, `FIRE_BURN_RATIO_PER_SECOND` for burning), and event severity is capped by the target realm's own era (`EnvironmentSeverityMinEra`), so early towns are no longer erased.
- Growth continues at night at `GROWTH_NIGHT_SPEED_PERCENT` of its daytime speed, and the era intervals are shorter (18/45/100 s), so a match reaches its second and third era instead of stalling in the first.
- Job reserves are a quarter of the town instead of half (`AITownEconomy`), farmers are not hired without a field, and housing is held back while the realm saves for a charter. The scripted realm now founds second and third towns, which is what finally puts two kingdoms in the same place.
- Raiding independents stops once a rival has been met, the neutral quarry no longer counts as a war, and a standing raid order is dropped before a war march, so declared wars actually move armies.
- `--start-mix` matters more than before: the real undeveloped start now reaches era 1 in a normal episode horizon, so both curricula are worth training on.

#### The whole player tool set moved into the contract

The action space now covers everything a player can press, and the scripted fallback is down to bookkeeping:

- Every combat construction kind has its own action: `BuildBridge`, `BuildWall`, and the five works (`BuildWatchtower`, `BuildCannon`, `BuildGiantMortar`, `BuildFireworksGuild`, `BuildStarfallSpire`). `BuildWork` remains as the older auto-choice alias. Placement asks the same helpers the scripted AI uses, so the policy chooses the kind and timing while the helper chooses the tile; legality still requires a combat builder at the capital.
- Every unit kind can be trained and recalled (`Train…` / `Recall…` for all 13 kinds). The conversion actions mirror the player's plus/minus toggle: if the opposite job is queued, the action cancels it with `CommandRemoveConversion` instead of stacking another queue entry.
- `AdvanceTechSeafaring` … `AdvanceTechWarfare` spend one Crown Insight in a named branch through `CommandAdvanceTech`, which is now part of the command log, the wire format (tag 13) and the world hash.
- `FireSiegeOrder` and `FireWeatherOrder` remain as family actions, and every exact `OrderKind` also has its own action (`FireGiantMortarOrder`, `FireBlockadeOrder`, `FireGlacierOrder`, `FireSiegeTremorOrder`, `FireStarfallOrder`, `FireWaterBomberOrder`, `FireMiasmaOrder`, `FireNapalmOrder`). The target still comes from the scripted targeting helper (largest hostile cluster, or the enemy hall as a fallback).
- `DefendTown` posts the capital's garrison on another own town that is under attack; `CancelDefend` calls it back. `FuseTown` now considers any touching pair of own halls, not only a pair involving the capital. The scripted half manages non-capital towns' economy, construction, milestones and wartime attack pressure; the policy owns the capital's choices.
- The scripted half no longer researches or fires orders for a learned capital (`LearnedAssistDecision` dropped `AITechUpdate`, `LearnedAssistOrders` dropped `AIUseOrders`); it only keeps the brain timers and the non-capital towns. A learned realm now has to choose to research and to bombard, exactly like a human.
- The action dimension is reserved: `RL_ACTION_SLOTS` is `64` and `RL_ACTION_COUNT` is that constant, so a later tool only changes the legal mask, never the tensor shapes. `RL_MODEL_WIDTH` is `max(32, RL_OBSERVATION_WIDTH, RL_ACTION_COUNT)`, which is now `64`.
- The observation gained the realm's own real estate and research (`Walls`, `Bridges`, `Works`, `CombatSites`, `OrderSources` and five `Tech*` flags), moving `RL_OBSERVATION_WIDTH` from `41` to `51`. Because the policy's input width is pinned to the observation set, a policy trained before this change is rejected at load; retrain instead of resuming. A policy trained after it but with a shorter action vector still loads in-game, with the unlearned actions masked out.
- Combat works now need a claim: placement must be within `COMBAT_CLAIM_RADIUS` of a building the realm already holds. Bridges chain the claim, so a crossing can still creep. The AI walls ring the town, join what stands and stop at a budget, and a second combat builder is kept while a chain is running. Combat builders no longer accept field orders, which is what used to leave every placed work unfinished.

`odin build cmd/diag` produces a headless probe (`--map-size`, `--kingdoms`, `--islands`, `--seed`, `--ticks`, `--every`) that reports capitals, land connectivity, contact, wars, technology, population and spawn/death counts, which is the fastest way to check these behaviours on a real map instead of inside a training loop.

### Deployment parity checklist

A successful `--eval` run is necessary but not sufficient for an in-game controller:

- **Time horizon.** `Elapsed` is `WorldCurrentTick / RL_OBSERVATION_HORIZON_TICKS` (4096). That constant is shared by training, evaluation, benchmarks and the in-game `LearnedBrain`, so `--max-ticks` changes when an episode truncates and does not change the observation.
- **Starting state.** `--developed-start` is a curriculum, not the in-game start. In-game matches begin undeveloped, so a curriculum-trained model must also be benchmarked without `--developed-start`; expect the advanced-unit and expansion behaviour to transfer poorly until it has been fine-tuned on undeveloped starts.
- **Command path.** The trainer queues commands through `WorldQueueCommand` (local-input path, `SESSION_INPUT_DELAY_TICKS`, source `.Human`). The in-game learned controller issues commands immediately with source `.AI`. The two-tick delay remains the main timing difference.
- **Action coverage.** The in-game controller is a hybrid, but every player tool kind now has an action: training and recalling every unit kind with toggle cancellation, every combat construction kind, both ability-order families and every exact order kind, research in all five branches, milestones, diplomacy, attacks, expansion, defending another own town, and fusing any touching pair of halls. Placement/target/source-town coordinates are chosen by the same deterministic helpers the scripted AI uses; the policy chooses the action kind and timing. The scripted half keeps the brain timers and non-capital town economy/construction/milestones/wartime attack pressure. Known limits: the policy observes only the capital and the nearest opponent (not non-capital towns or other rivals), attack/defend/cancel actions originate at the capital and target the nearest valid town, diplomacy is with the nearest opponent, and combat construction legality requires a combat builder at the capital. See `tools/PARITY.md` for the full audit.
- **Opponent model.** The in-game controller uses `RLNearestOpponent` to pick the nearest other kingdom as the single-opponent feature source. A larger observation schema would be needed to model several opponents at once.
- **Determinism.** Greedy inference is deterministic for identical policy bytes and platform. The in-game assignment is derived from the match seed and sorted model paths. Keep one runtime per controller; never share one across kingdoms or threads.

Output files may replace existing files. The trainer writes each artifact to a temporary file in the destination directory, syncs and closes it, then renames it into place; rename atomicity and crash durability depend on the OS and filesystem. Policy output must be a different path from the checkpoint and resume paths. The check normalizes paths lexically, but does not resolve symlinks or hard links; do not use aliases for the same file. Nonzero exit status indicates a CLI, environment, training, allocation, or file-I/O failure. A failed late PPO fit may already have applied some minibatches; the trainer stops rather than retrying or exporting that fit.

## Environment and training semantics

`rl_contract.odin` defines the shared observation/action contract used by both training and the in-game controller. `environment.odin` owns the headless world and stepping. It exposes fixed-width `RL_OBSERVATION_WIDTH` features, including the controlled capital's economy, population, military, contact and currently visible targets, and an `RL_ACTION_COUNT` legal-action mask. Actions include waiting, selected unit conversions, milestone choices, diplomacy, attack/cancel commands, combat construction, per-branch research, both ability-order families, defence orders and town fusion. `Wait` remains legal. The selected action is mapped to a game command where applicable; a queued command may later be rejected or remain unapplied at a boundary.

The learner is a hybrid exactly like the deployed controller: the policy owns capital conversions, milestones, diplomacy, attacks, expansion, the capital's combat works (bridges, walls, towers), research in every branch, both ability-order families, defending other towns and fusing halls, while the scripted half owns only the brain timers and the non-capital town economy. `--scripted` baselines still run the full scripted brain.

`TrainingStep` returns a reward and separate `terminated` and `truncated` flags. Terminal rewards make finishing the match the dominant objective:

- a win pays `1 + profile.winSpeed * (remaining time fraction)`, so an early elimination is worth strictly more than a late one and the maximum is `1 + winSpeed`;
- a loss pays `-1`;
- running out of time keeps no winner and pays `-profile.truncation`, so a stalemate is worse than a loss only if the profile makes it so, and always worse than a win;
- every decision costs `profile.stepCost`, so idling and re-deciding burn value.

Changes in a bounded economy/military/health potential shape the reward, including a symmetric opponent term: `profile.opponent * (enemy potential before - average rival potential after)`. That rewards denying enemy economy, military, and hall health instead of only holding an attack order. An illegal action receives a small penalty.

A win means the learner is the last kingdom standing; with `--kingdoms 4` the episode ends when the learner dies or every rival is gone, so matches resolve to a single winner instead of ending on the tick limit.

The RL contract also locks peace: `MakePeace` is illegal for `RL_PEACE_LOCK_TICKS` (300 ticks by default, roughly a minute of game time) after the war starts, mirroring the scripted AI's truce timer; override it with `-define:RL_PEACE_LOCK_TICKS=N`. Without the lock the policy declares war, attacks, and immediately sues for peace, and `KingdomMakePeace` cancels the standing attack orders of both sides, so every siege disbands and two learned kingdoms cannot finish a match. Command acceptance is not itself rewarded. The trainer records the **final observation before reset** for a time-limit truncation so the critic can bootstrap; true termination does not bootstrap. Episodes can end inside a rollout, and an unfinished episode can continue across fits. The `episodes`, `terminated`, `truncated`, and mean completed-episode return in progress output are training-collection statistics for that fit, not evaluation results. `minibatches` counts optimizer updates inside the fit.

The first world uses `--seed`; subsequent episode seeds are the base seed XOR the zero-based episode index. Policy-sampling and minibatch-shuffle seeds are deterministically derived from the base seed. A checkpoint restores the policy, critic, Adam state, PPO fit configuration, counters, and learner RNG streams. It does **not** save the world, pending rollout, episode index, or game RNG/state: resume starts a fresh world from `--seed`, so it is not an exact continuation of an interrupted episode or of the original environment-seed sequence. Checkpoints must have compatible model capacities and observation/action widths; the format cannot verify that feature or action meanings are unchanged. Resume input is limited to 16 MiB.

## Evaluation and deployment

The `--eval` mode is a headless benchmark, not a strength guarantee. It uses `nn.PolicyRuntime`, the same inference facade as the in-game `LearnedBrain`, and reports aggregate outcomes plus an action histogram. A policy can still fail in-game if its decision cadence, observation ordering, legal-action mapping, or block/truncation semantics differ from `rl_contract.odin`.

At build time the game embeds the `*.policy` files from `models/release/` (or `models/demo/` in a demo build), sorts them, and deterministically assigns a model to each AI kingdom from the match seed. The pool is the scripted AI at index 0 followed by the sorted models, so a kingdom assigned index 0 plays the scripted AI even when models exist; incompatible files are skipped and the kingdom falls back to its scripted `AIBrain`. The learned controller is a hybrid: it covers the capital's conversions (including advanced units), milestones, diplomacy, attacks, expansion, the capital's real estate, research, and both order families, while the scripted brain keeps the brain timers and non-capital town economy. `Elapsed` uses the shared `RL_OBSERVATION_HORIZON_TICKS` constant, so any training horizon matches deployment.

The policy file is Poseidon's inference-only export, not a resumable checkpoint. The actor and critic each have a 32-unit tanh hidden layer; the actor ends in raw action logits and the critic in one value. The policy's compiled capacities are `3` layers, `RL_MODEL_WIDTH` maximum width, and batch capacity `16`. The in-game controller loads it with a matching `nn.PolicyRuntime` and `nn.PolicyRuntimeInit`, then chooses greedy actions with `nn.PolicyRuntimeAction`. Use a separate runtime per controller because inference mutates runtime scratch. See `poseidon/README.md` and `poseidon/example/ppo_agent/ppo_agent_navigation.odin` for the Poseidon APIs.

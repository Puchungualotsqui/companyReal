# Models

Runtime policies and their resumable training checkpoints. Both game variants
embed their policy folder at compile time with `#load_directory`: release builds
embed `release/` and demo builds embed `demo/`, sorting each folder's `*.policy`
files by name. The folders can be changed at compile time with
`-define:RL_POLICY_DIR=...` (release) or `-define:DEMO_POLICY_DIR=...` (demo); the
build scripts expose these as `--models <dir>` and `--demo_policies <dir>`.

Only `.policy` files should live in `release/` and `demo/`: every file in the
chosen folder is embedded in the executable. Keep checkpoints and other workspace
files outside those folders. Neither build needs a `models/` folder beside the
executable.

The pool is not a distribution unit: only the game package ships. This folder is
workspace state that the trainer and the benchmark mode read and write.

## Layout

```
models/
  release/         release policies embedded into the game at compile time
  demo/            demo policies embedded into demo builds at compile time
  next/            candidate policies awaiting a benchmark before promotion
  <name>.ckpt      PPO checkpoint for --resume, never embedded or loaded by the game
```

One file per profile name keeps the ranking readable: `balanced`, `economic`,
`defensive` (`aggressive` was retired for losing to everything, and the whole
41-wide pool was deleted when the action and observation contract grew — a
policy from before that change cannot be loaded, so the pool is rebuilt from the
first batch trained on the current contract). `next/` is staging only — a
candidate benchmarked against the current pool is either promoted into `release/`
or dropped.

Current pool, from stage 10 (`tools/logs/stage10/RESULTS.md`): `balanced` and
`defensive` only. Both cleared Recommendation 3 and neither is a finished
opponent: they beat the scripted AI from a developed start (0.75 and 0.69 against
0.44) but are at parity at 8 000 ticks and behind at 16 000 from the real start,
because that batch trained on a 4 096-tick horizon where 88 % of episodes
truncate. `economic` did not pass and has no incumbent. The pool is therefore a
floor for the next gate's duels, not a release: stage 11 retrains at 12 000 ticks
so a policy is asked to run a whole match before it is asked to win one.

## Release and demo pools

`release/` holds the full-game pool and `demo/` starts with copies of it. Each
build embeds every file in its folder at compile time, so only `.policy` files
belong there; keep checkpoints in this directory (ignored by `models/*.ckpt`).
Train a release candidate into `next/` (or `release/`) and benchmark it with
`--benchmark-dir models/release`; do the same for demo candidates in `demo/`
with `--benchmark-dir models/demo`.

Building the trainer with `-define:DEMO=true` caps its worlds and legal actions
to the demo content; use `--kingdoms 2` and do not combine that build with
`--developed-start`, which deliberately unlocks full-game units and buildings.

## How the pool is used in game

Both builds prepend the scripted AI, so pool index 0 is the scripted `AIBrain`,
and index `1..N` are the embedded `*.policy` files from `release/` (or `demo/`
in a demo build) in sorted name order. Each kingdom picks its entry from
`WorldNoiseHashInt(kingdom, 73, w.seed)`, so a match mixes scripted and learned
kingdoms deterministically. `LearnedModelPaths` remains for the trainer's
`--benchmark` mode, which scans a folder at runtime.

A learned kingdom runs `LearnedBrain`, a hybrid whose scripted half is only
bookkeeping: the policy owns capital conversions (including advanced units and
combat builders), milestones, war and peace, attacks, cancels, `FoundTown`, the
capital's real estate — bridge tiles, walls and combat works — and now also
research (one action per branch), both ability-order families, `DefendTown`,
`CancelDefend` and `FuseTown`. The scripted brain keeps the decision timers and
the non-capital town economy. Everything the policy does is expressed as ordinary
`KingdomCommand`s, identical to player input.

A policy file records how many action kinds it was trained with, and its input
width is fixed by the observation set. A policy from before the real-estate and
research observation features is rejected at load: retrain it. A policy trained
after them with a shorter action vector still loads and plays, with the kinds it
never learned masked out; a policy with more action kinds than the running build
is rejected. The action dimension is reserved at 64 slots, so adding a tool later
only changes the legal mask and never invalidates a checkpoint.

`--developed-start` is a trainer-only curriculum. Policies trained with it see
developed towns and unlocked advanced units at tick 0 and can behave poorly from
the real undeveloped start, so both variants belong in a benchmark before
promotion.

## Training a candidate

```sh
odin run cmd/train -- \
  --profile balanced --updates 200 --rollout 2048 --envs 4 --start-mix 50 \
  --kingdoms 3 --max-ticks 4096 --map-size 128 --developed-start \
  --resume models/balanced.ckpt \
  --policy models/next/balanced.policy --checkpoint models/next/balanced.ckpt
```

`--kingdoms 3` trains free-for-all matches: the learner holds kingdom 0 and
every other kingdom is scripted. `--envs` steps several worlds in parallel;
`--start-mix` keeps a share of them on the real undeveloped start.

## Keeping the best chunk

Long runs are chunked and each chunk writes its own `next/<profile>-c<N>.policy`
and checkpoint. A later chunk can regress, so promote the measured best chunk,
never simply the last one. `tools/gate.sh` does both steps automatically after a
batch: it benchmarks every chunk of every profile on the real and the developed
start, picks the best real-start chunk that does not regress the curriculum,
duels it against the incumbent in both seat orders, reruns the scripted control,
and only then copies a passing candidate into `release/`. The verdict is
written to `tools/logs/gate/GATE_REPORT.md`.

## Comparing candidates

```sh
odin run cmd/train -- --benchmark --benchmark-dir models/next \
  --eval-episodes 40 --max-ticks 4096 --map-size 128 --profile balanced \
  --developed-start
```

Benchmark mode plays each policy as kingdom 0 against the scripted AI in
kingdom 1 and prints one line per policy plus a scripted baseline for the same
seeds. The reported win rate is the share of episodes where the opponent kingdom
was eliminated, `trunc` counts episodes that hit the tick limit with both
kingdoms alive, and `win-delta` subtracts the scripted baseline. A positive
`win-delta` means the policy beats the scripted AI more often than the scripted
AI beats itself.

Two-policy duels measure something else:

```sh
odin run cmd/train -- --duel --policy models/next/balanced-c3.policy \
  --opponent-policy models/next/defensive-c3.policy --eval-episodes 24 \
  --max-ticks 16000 --map-size 128 --profile balanced --developed-start
```

Both seats are policy-only: the scripted controller is stripped from kingdom 1,
because otherwise it would add a full scripted economy, tech and diplomacy game
on top of that seat's policy. Run both seat orders before reading anything into a
duel — a single order cannot separate policy strength from map position.

## League candidates

`--league-policy` trains against a policy instead of the scripted AI, and both
seats are then policy-only. League candidates belong in `next/` under a distinct
name such as `league-balanced.policy`, because they usually trade some scripted
match strength for head-to-head strength. Benchmark them against `models/release/` and
against the policy that trained them, in both seat orders, before promotion.

## Reading results

Elimination is the only win condition, and a match ends when a capital is razed.
Win rates depend on the seed set, episode count, tick limit, map size and start
curriculum, so numbers are only comparable within one benchmark run. Keep the
runs identical when comparing policies, rerun on a second seed set before
promoting, and prefer wider episodes over longer runs: a benchmark where most
episodes truncate says almost nothing about which policy is stronger.

A policy that wins by elimination still has to survive the real game economy.
The learned seat spends its own Crown Insights and does not assign jobs in its
non-capital towns, so a policy that never chooses research can stall at a fixed
economic ceiling; that is now a policy failure the reward can punish rather than
a missing action. What the policy owns at the capital is real estate and the
spending of insights: it decides when a bridge or a wall is worth an engineer and
which branch is worth a crown.

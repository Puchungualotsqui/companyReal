# Models

Each `*.policy` file is an inference-only Poseidon export. It contains the actor
network and, when present, its observation normalizer; it does not contain the
critic, optimizer, rollout, or training counters. A `*.ckpt` beside it is the
resumable PPO checkpoint for continuing training.

The trainer does not write a manifest or profile metadata into the policy, so use
a stable name and record the training command that produced it:

```
models/
  balanced.policy      balanced.ckpt
  aggressive.policy    aggressive.ckpt
  economic.policy      economic.ckpt
  defensive.policy     defensive.ckpt
```

Model files are ordinary project files and may be committed or ignored as you
prefer. The `--policy` parent directory must already exist. The trainer's default
`training.policy` at the repository root is not part of the in-game pool; export
in-game models under `models/`. `.ckpt` files are only needed to resume training;
commit the `.policy` files if you want the shipped model pool to be reproducible
and ignore the checkpoints.

## Train a variant

```sh
odin run cmd/train -- --envs 12 --updates 20000 --rollout 2048 --profile aggressive \
  --max-ticks 4096 --policy models/aggressive.policy --checkpoint models/aggressive.ckpt
```

`--envs 12` steps twelve independent worlds in parallel instead of one. Use roughly
one world per free core; each costs about as much memory as a normal episode.

Use a different `--seed` to get an independently initialized model of the same
profile, and a different `--profile` to change reward shaping and learner
hyperparameters. The observation and action contract is unchanged, so all
variants load through the same runtime capacities. Train in-game models with
`--max-ticks 4096` so the policy's `Elapsed` feature matches `RL_DEPLOY_MAX_TICKS`
in the game.

### Developed-start curriculum

On a full-size map an undeveloped kingdom cannot reach advanced unit conversions,
milestones, or wars within a 4096-tick episode, so a fresh policy gets almost no
signal for them. Add the trainer-only curriculum flag:

```sh
odin run cmd/train -- --developed-start --updates 40 --rollout 1024 \
  --max-ticks 4096 --map-size 128 --seed 1001 --profile balanced \
  --policy models/balanced.policy --checkpoint models/balanced.ckpt
```

`--developed-start` gives every kingdom developed towns, all buildings and units
unlocked, max insight, extra wood, and a short scripted pre-roll before the first
decision. The pre-roll drives the trained kingdom with the scripted AI and hands
it back, so the opponent gets no free head start. This is **not** the in-game
start: an in-game match begins undeveloped, so also benchmark curriculum models
without the flag and fine-tune on undeveloped starts before judging them.

## Compare headlessly

```sh
odin run cmd/train -- --eval --profile aggressive \
  --policy models/aggressive.policy --eval-episodes 20 \
  --seed 1000 --max-ticks 2000
```

Use several held-out seeds and a longer time limit than the smoke defaults. The
eval output includes win/loss/truncation rates and an action histogram, which
makes degenerate policies visible before they reach the game.

Benchmark the whole pool on the same episode seeds:

```sh
odin run cmd/train -- --benchmark --benchmark-dir models \
  --eval-episodes 20 --seed 1000 --max-ticks 4096 --profile balanced
```

The command first prints a `scripted:` baseline line (the scripted AI evaluated
on the same seeds), then one line per policy with `win-delta` = model win rate
minus scripted win rate. That is the direct answer to "does this model beat the
scripted AI": a positive delta does, `+0.00` mostly means both sides truncate.
Win/loss/truncation rates and mean steps are comparable across policies. Mean
return depends on the `--profile` shaping, so use one profile for a table, and
add `--developed-start` to reproduce the training curriculum's starting state.

## In-game model pool

At match start the game scans `models/` for `*.policy` files and sorts the paths
for deterministic selection. `models/` is resolved relative to the process working
directory. The pool is the scripted AI at index 0 plus the sorted models, so some
AI kingdoms still play the scripted AI even when the directory has models; the
choice is derived from the match seed. Incompatible files are skipped and the
kingdom falls back to its scripted `AIBrain`. The same seed and the same model
set produce the same assignment on every peer.

Each AI kingdom owns its own `nn.PolicyRuntime`. Do not share a runtime between
kingdoms or threads: inference mutates its own scratch. The model file name is
not stored in the policy, so keep names stable and record the training command.

## In-game controller scope

The learned controller is a hybrid. The policy controls the capital's unit
conversions (including advanced units), milestone choices, war/peace, attacks on
the nearest opponent and independent town, attack cancellation, and expansion
via a deterministic `FoundTown` action. The embedded scripted brain keeps
handling technology, warrior orders, and the economy, milestones, and
combat-building placement of non-capital towns. The policy does not observe or
control non-capital towns, and general building placement remains scripted.

It uses the shared contract in `rl_contract.odin`:

1. `RL_OBSERVATION_WIDTH` features with the same order and scaling as training.
2. `RL_ACTION_COUNT` legal actions with the same mask and command mapping.
3. `RL_DECISION_TICKS` (16) simulation ticks between decisions.
4. Policy capacities `3` layers, width `RL_MODEL_WIDTH`, batch capacity `16`.

Inference is greedy, so identical policy bytes and platform produce identical
actions. The policy content hash is included in the world state hash; peers must
use the same model files. Train with `--max-ticks 4096` to match
`RL_DEPLOY_MAX_TICKS`; shorter-horizon models see the `Elapsed` feature saturate
sooner.

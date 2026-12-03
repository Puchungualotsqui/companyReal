# Models

Each `*.policy` file is an inference-only Poseidon export. It contains the actor
network and, when present, its observation normalizer; it does not contain the
critic, optimizer, rollout, or training counters. A `*.ckpt` beside it is the
resumable PPO checkpoint for continuing training.

The trainer does not write a manifest or profile metadata into the policy, so use
a stable name and record the training command that produced it:

```
models/
  balanced.policy      balanced.policy.ckpt
  aggressive.policy    aggressive.policy.ckpt
  economic.policy      economic.policy.ckpt
  defensive.policy     defensive.policy.ckpt
```

Model files are ordinary project files and may be committed or ignored as you
prefer. The `--policy` parent directory must already exist. The trainer's default
`training.policy` at the repository root is not part of the in-game pool; export
in-game models under `models/`.

## Train a variant

```sh
odin run cmd/train -- --updates 20000 --rollout 2048 --profile aggressive \
  --max-ticks 4096 --policy models/aggressive.policy --checkpoint models/aggressive.policy.ckpt
```

Use a different `--seed` to get an independently initialized model of the same
profile, and a different `--profile` to change reward shaping and learner
hyperparameters. The observation and action contract is unchanged, so all
variants load through the same runtime capacities. Train in-game models with
`--max-ticks 4096` so the policy's `Elapsed` feature matches `RL_DEPLOY_MAX_TICKS`
in the game.

## Compare headlessly

```sh
odin run cmd/train -- --eval --profile aggressive \
  --policy models/aggressive.policy --eval-episodes 20 \
  --seed 1000 --max-ticks 2000
```

Use several held-out seeds and a longer time limit than the smoke defaults. The
eval output includes win/loss/truncation rates and an action histogram, which
makes degenerate policies visible before they reach the game.

## In-game model pool

At match start the game scans `models/` for `*.policy` files and sorts the paths
for deterministic selection. `models/` is resolved relative to the process working
directory. Every AI kingdom receives a model chosen from the match seed;
incompatible files are skipped, and a kingdom keeps its scripted `AIBrain` if no
model loads. The same seed and the same model set produce the same assignment on
every peer.

Each AI kingdom owns its own `nn.PolicyRuntime`. Do not share a runtime between
kingdoms or threads: inference mutates its own scratch. The model file name is
not stored in the policy, so keep names stable and record the training command.

## In-game controller scope

The learned controller is a hybrid. The policy controls the capital's unit
conversions, milestone choices, war/peace, attacks on the nearest opponent and
independent town, and attack cancellation. The embedded scripted brain keeps
handling technology, expansion, warrior orders, and the economy, milestones, and
combat-building placement of non-capital towns. The policy does not observe or
control non-capital towns, town founding, or general building placement.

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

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
prefer. The `--policy` parent directory must already exist.

## Train a variant

```sh
odin run cmd/train -- --updates 20000 --rollout 2048 --profile aggressive \
  --policy models/aggressive.policy --checkpoint models/aggressive.policy.ckpt
```

Use a different `--seed` to get an independently initialized model of the same
profile, and a different `--profile` to change reward shaping and learner
hyperparameters. The observation and action contract is unchanged, so all
variants load through the same runtime capacities.

## Compare headlessly

```sh
odin run cmd/train -- --eval --profile aggressive \
  --policy models/aggressive.policy --eval-episodes 20 \
  --seed 1000 --max-ticks 2000
```

Use several held-out seeds and a longer time limit than the smoke defaults. The
eval output includes win/loss/truncation rates and an action histogram, which
makes degenerate policies visible before they reach the game.

## Intended in-game use

A learned controller must reproduce four things exactly:

1. The observation order and scaling in `cmd/train/environment.odin`.
2. The legal-action mask and the action-to-command mapping.
3. The decision cadence (`TRAIN_DECISION_TICKS`, currently 16 simulation ticks).
4. The policy capacities: `3` layers, maximum width
   `max(32, TRAIN_OBSERVATION_WIDTH, TRAIN_ACTION_COUNT)`, batch capacity `16`.

Load one `nn.PolicyRuntime` per controller with the `*.policy` bytes and
`PolicyRuntimeOptionsDefault(TRAIN_OBSERVATION_WIDTH)`, then call
`nn.PolicyRuntimeAction` with the current observation and legal mask. Do not share
a runtime between kingdoms or threads: inference mutates its own scratch.

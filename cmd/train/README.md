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

This is headless, single-process, single-threaded training of kingdom 0 against the existing scripted kingdom 1. It uses a stochastic masked categorical PPO actor and a scalar critic. The defaults are a small smoke run, not a claim that the resulting policy will be competent. Game-world allocation, generation, and simulation can still be expensive; runtime depends on the machine and map.

## Options

Options accept either `--name value` or `--name=value`. Numeric values must be decimal integers in the indicated ranges. Paths are relative to the current working directory; their parent directories must already exist.

| Option | Default | Meaning |
| --- | --- | --- |
| `--updates N` | `1` | Maximum PPO fits, 1–100000. |
| `--rollout N` | `8` | Maximum transitions collected per fit, 1–65536. A rollout can cross episode boundaries. |
| `--max-ticks N` | `128` | Episode time limit in **simulation ticks**, 1–1000000. One policy decision advances up to 16 ticks, stopping earlier at an episode boundary. |
| `--map-size N` | `128` | Width and height of the square generated map, 64–1024. Generation can still fail for particular settings or seeds. |
| `--seed N` | `1` | Unsigned 64-bit decimal base seed for the first world and learner RNG initialization. |
| `--steps N` | unlimited | Maximum **policy transitions** in this run, 1–1000000000. Collection stops at this limit even if fewer than `--updates` fits have run; the final nonempty partial rollout is fitted. |
| `--policy PATH` | `training.policy` | Inference-only policy export written after the last successful fit. In `--eval` mode this is the policy to load. |
| `--checkpoint PATH` | none | Also write a resumable PPO checkpoint after the last successful fit. |
| `--resume PATH` | none | Restore the learner from a checkpoint before collecting new transitions. |
| `--profile NAME` | `balanced` | Reward-shaping and learner preset: `balanced`, `aggressive`, `economic`, or `defensive`. |
| `--eval` | off | Load `--policy` through `nn.PolicyRuntime` and benchmark it instead of training. |
| `--eval-episodes N` | `10` | Number of evaluation episodes, 1–100000. |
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

### Training different models

Profiles change reward shaping and learner hyperparameters while keeping the same observation and action contract, so every exported policy is loadable by the same runtime. Train each variant into its own file:

```sh
odin run cmd/train -- --updates 20000 --rollout 2048 --profile aggressive --policy models/aggressive.policy --checkpoint models/aggressive.ckpt
odin run cmd/train -- --updates 20000 --rollout 2048 --profile economic --policy models/economic.policy --checkpoint models/economic.ckpt
odin run cmd/train -- --updates 20000 --rollout 2048 --profile defensive --policy models/defensive.policy --checkpoint models/defensive.ckpt
```

Each profile is a different training signal, not a different architecture. Use different `--seed` values as well if you want independently initialized variants of the same profile. A model file carries no profile metadata; pass the matching `--profile` to `--eval` when you want returns computed with the same shaping.

Benchmark a model headlessly with the inference path the game will use:

```sh
odin run cmd/train -- --eval --profile aggressive --policy models/aggressive.policy --eval-episodes 20 --max-ticks 2000
```

`--eval` selects greedy actions every 16 simulation ticks, resets the world between episodes, and reports win/loss/truncation rates, mean return, mean length, and an action histogram. Use held-out `--seed` values and a longer `--max-ticks` than the smoke defaults; the 128-tick default mostly measures the opening build order.

### Deployment parity checklist

A successful `--eval` run is necessary but not sufficient for an in-game controller:

- **Time horizon.** `Elapsed` is `WorldCurrentTick / maxTicks`. A controller playing an endless game must either use a fixed scenario horizon, retrain without this feature, or supply the same `maxTicks` the policy saw.
- **Command path.** The trainer queues commands through `WorldQueueCommand` (local-input path, `SESSION_INPUT_DELAY_TICKS`, source `.Human`). The scripted AI calls `KingdomIssueCommand` immediately with source `.AI`. Pick one convention for the learned controller and match it during training; `.AI` is the natural choice for deterministic multiplayer.
- **Action coverage.** The current contract manages the capital's unit conversions, milestones, diplomacy, and attacks only. Expansion, building, technology, and orders remain scripted. A learned port is a hybrid controller until the contract grows.
- **Opponent model.** Features assume one scripted opponent (`TRAIN_OPPONENT`) plus the independent faction. A multi-kingdom game needs a nearest-opponent rule or a larger observation schema.
- **Determinism.** Greedy inference is deterministic for identical policy bytes and platform. Stochastic inference needs a deterministic per-kingdom/per-tick seed. Keep one runtime per controller; never share one across kingdoms or threads.

Output files may replace existing files. The trainer writes each artifact to a temporary file in the destination directory, syncs and closes it, then renames it into place; rename atomicity and crash durability depend on the OS and filesystem. Policy output must be a different path from the checkpoint and resume paths. The check normalizes paths lexically, but does not resolve symlinks or hard links; do not use aliases for the same file. Nonzero exit status indicates a CLI, environment, training, allocation, or file-I/O failure. A failed late PPO fit may already have applied some minibatches; the trainer stops rather than retrying or exporting that fit.

## Environment and training semantics

`environment.odin` defines the actual observation/action contract. It exposes fixed-width `TRAIN_OBSERVATION_WIDTH` features, including the controlled capital's economy, population, military, contact and currently visible targets, and a `TRAIN_ACTION_COUNT` legal-action mask. Actions include waiting, selected unit conversions, milestone choices, diplomacy and limited attack/cancel commands. `Wait` remains legal. The selected action is mapped to a game command where applicable; a queued command may later be rejected or remain unapplied at a boundary.

`TrainingStep` returns a reward and separate `terminated` and `truncated` flags. In the current environment, victory/defeat contributes +1/-1, and changes in a bounded economy/military/health potential shape the reward; an illegal action receives a small penalty. Command acceptance is not itself rewarded. The trainer records the **final observation before reset** for a time-limit truncation so the critic can bootstrap; true termination does not bootstrap. Episodes can end inside a rollout, and an unfinished episode can continue across fits. The `episodes`, `terminated`, `truncated`, and mean completed-episode return in progress output are training-collection statistics for that fit, not evaluation results. `minibatches` counts optimizer updates inside the fit.

The first world uses `--seed`; subsequent episode seeds are the base seed XOR the zero-based episode index. Policy-sampling and minibatch-shuffle seeds are deterministically derived from the base seed. A checkpoint restores the policy, critic, Adam state, PPO fit configuration, counters, and learner RNG streams. It does **not** save the world, pending rollout, episode index, or game RNG/state: resume starts a fresh world from `--seed`, so it is not an exact continuation of an interrupted episode or of the original environment-seed sequence. Checkpoints must have compatible model capacities and observation/action widths; the format cannot verify that feature or action meanings are unchanged. Resume input is limited to 16 MiB.

## Evaluation and deployment

The `--eval` mode is a headless benchmark, not a strength guarantee. It uses `nn.PolicyRuntime`, the same inference facade intended for the game controller, and reports aggregate outcomes plus an action histogram. A policy can still fail in-game if its decision cadence, observation ordering, legal-action mapping, or block/truncation semantics differ from `environment.odin`.

The policy file is Poseidon's inference-only export, not a resumable checkpoint. The actor and critic each have a 32-unit tanh hidden layer; the actor ends in raw action logits and the critic in one value. The policy's compiled capacities are `3` layers, `max(32, TRAIN_OBSERVATION_WIDTH, TRAIN_ACTION_COUNT)` maximum width, and batch capacity `16`. A future controller can load it using a matching `nn.PolicyRuntime` and `nn.PolicyRuntimeInit`, then choose actions with `nn.PolicyRuntimeAction`, but it must also use the same observation ordering, legal-mask/action mapping, and decision cadence. This trainer does not export an observation normalizer or history. Use a separate runtime per controller because inference mutates runtime scratch. See `poseidon/README.md` and `poseidon/example/ppo_agent/ppo_agent_navigation.odin` for the Poseidon APIs.

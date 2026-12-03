# Training the AI

A headless Poseidon PPO training command is available in `cmd/train`. See [the trainer documentation](cmd/train/README.md) for setup, options, checkpoints, and current limitations. Training profiles produce distinct policy variants, and `--eval` benchmarks an exported policy through the same inference runtime the game will use. The exported policy is not yet connected to an in-game controller; see [the model directory](models/README.md) for the intended naming and next integration step.

# Things to do
- RL AI implementation
- Menu improvement, more similar to the civ VI menu
- save and load
- Multiplayer, ENet could be used
 
# Ideas

# Bugs
- Shadow of home/house is a bit lower. I think we should recheck all building shadows. Also shadows of units jumping is not excellent.
- We need to stress test defense of towns, I have seen attacking indenpendent towns that they don't defend it completly. The attacking units are in the area of the town and even atacking the townhall and the I don't know if get stuck on the back of the townhall or not even detect him. Because I have seen that they are even idle most of the time.

# Corrections

# Things to check
- Easy to see what kingdom is from the town defended or attacked in the townhall options and by arrows color when town selected

## Clarifications and reminders
- With 2 slices, AI decisions happen every 0.5 s and rendering lags the simulation by up to one slice window. If that feels sluggish, changing UNIT_UPDATE_SLICES is the single knob; 1 restores old responsiveness, 3+ scales further.
- Profiling is opt-in at compile time: `odin build . -define:PROFILING=true` enables instrumentation, `profiler.log` and the periodic `WORLD HASH` (which costs a few ms on a large map). It is disabled by default.

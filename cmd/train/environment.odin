package train

import game "../.."

TRAIN_KINGDOM :: 0
TRAIN_OPPONENT :: 1
TRAIN_KINGDOM_COUNT :: 2
TRAIN_DECISION_TICKS :: game.RL_DECISION_TICKS

TrainingEnvironment :: struct {
	world: ^game.World,
	mapSize, maxTicks: int,
	seed: u64,
	profile: game.RLProfile,
	terminated, truncated: bool,
	lastAction: int,
	// A queued command can fail or never reach its application tick.
	lastCommandQueued, lastCommandApplied, lastCommandAccepted: bool,
}

// env must initially be zero-valued. A successful init owns one world and does
// not start the game's worker pool. Failed initialization releases its world.
TrainingEnvironmentInit :: proc(env: ^TrainingEnvironment, seed: u64, mapSize, maxTicks: int, profile: game.RLProfile) -> bool {
	if env == nil || mapSize <= 0 || mapSize > game.WORLD_MAX_DIMENSION || maxTicks <= 0 {
		return false
	}
	if u64(mapSize)*u64(mapSize) > game.WORLD_MAX_TILES || game.ParallelAvailable() {
		return false
	}
	TrainingEnvironmentDeinit(env)
	env.mapSize = mapSize
	env.maxTicks = maxTicks
	env.profile = profile
	if !TrainingEnvironmentReset(env, seed) {
		TrainingEnvironmentDeinit(env)
		return false
	}
	return true
}

// Reset destroys the old episode first; on failure the configuration remains
// available for another reset, but there is no live world.
TrainingEnvironmentReset :: proc(env: ^TrainingEnvironment, seed: u64) -> bool {
	if env == nil || env.mapSize <= 0 || env.maxTicks <= 0 || game.ParallelAvailable() do return false
	if env.world != nil {
		game.WorldDeinit(env.world)
		free(env.world)
		env.world = nil
	}
	env.terminated = false
	env.truncated = false
	env.lastAction = int(game.RLAction.Wait)
	env.lastCommandQueued = false
	env.lastCommandApplied = false
	env.lastCommandAccepted = false

	w := new(game.World)
	if w == nil {
		game.AStarScratchDeinit()
		return false
	}
	settings := game.WorldGenerationSettingsDefault()
	settings.seed = seed
	if !game.WorldInit(w, uint(env.mapSize), uint(env.mapSize), uint(TRAIN_KINGDOM_COUNT), settings) {
		game.WorldDeinit(w)
		free(w)
		game.AStarScratchDeinit()
		return false
	}
	// WorldInit configures kingdom 0 as the human observer and the rest as AI.
	env.world = w
	env.seed = seed
	return true
}

TrainingEnvironmentDeinit :: proc(env: ^TrainingEnvironment) {
	if env == nil do return
	if env.world != nil {
		game.WorldDeinit(env.world)
		free(env.world)
	}
	// The serial game path retains process-global A* scratch between worlds.
	game.AStarScratchDeinit()
	env^ = {}
}

TrainingStep :: proc(env: ^TrainingEnvironment, action, kingdom, opponentKingdom: int) -> (reward: f32, terminated, truncated: bool) {
	if env == nil || env.world == nil do return 0, false, true
	if env.terminated || env.truncated do return 0, env.terminated, env.truncated
	w := env.world
	before := game.RLCollect(w, kingdom, opponentKingdom)
	observation: [game.RL_OBSERVATION_WIDTH]f32
	game.RLEncode(w, &before, &observation, env.maxTicks)
	potentialBefore := game.RLPotential(&observation, env.profile)
	legal, commands := game.RLCandidates(w, kingdom, opponentKingdom, &before)
	env.lastAction = action
	env.lastCommandQueued = false
	env.lastCommandApplied = false
	env.lastCommandAccepted = false
	origin: u32
	startTick := game.WorldCurrentTick(w)
	if action < 0 || action >= game.RL_ACTION_COUNT || !legal[action] {
		reward -= 0.01
	} else if action != int(game.RLAction.Wait) {
		origin = w.localCommandOrigin[kingdom]
		env.lastCommandQueued = game.WorldQueueCommand(w, kingdom, commands[action])
	}

	for _ in 0..<TRAIN_DECISION_TICKS {
		if game.WorldCurrentTick(w) >= u64(env.maxTicks) do break
		game.WorldTick(w)
		if !w.kingdomUsed[kingdom] {
			env.terminated = true
			reward -= 1
			break
		}
		if !w.kingdomUsed[opponentKingdom] {
			env.terminated = true
			reward += 1
			break
		}
	}
	if !env.terminated && game.WorldCurrentTick(w) >= u64(env.maxTicks) do env.truncated = true

	if env.lastCommandQueued {
		for index := len(w.commandLog); index > 0; index -= 1 {
			entry := w.commandLog[index-1]
			if entry.tick < startTick do break
			if entry.kingdom == kingdom && entry.source == .Human && entry.origin == origin {
				env.lastCommandApplied = true
				env.lastCommandAccepted = entry.accepted
				break
			}
		}
	}
	after := game.RLCollect(w, kingdom, opponentKingdom)
	game.RLEncode(w, &after, &observation, env.maxTicks)
	reward += game.RLPotential(&observation, env.profile)-potentialBefore
	return reward, env.terminated, env.truncated
}

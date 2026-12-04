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
	developedStart: bool,
	terminated, truncated: bool,
	lastAction: int,
	// A queued command can fail or never reach its application tick.
	lastCommandQueued, lastCommandApplied, lastCommandAccepted: bool,
}

// env must initially be zero-valued. A successful init owns one world and does
// not start the game's worker pool. Failed initialization releases its world.
TrainingEnvironmentInit :: proc(env: ^TrainingEnvironment, seed: u64, mapSize, maxTicks: int, profile: game.RLProfile, developedStart := false) -> bool {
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
	env.developedStart = developedStart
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
	scale := f32(env.mapSize)/1024.0
	settings.islandCount = max(8, int(f32(settings.islandCount)*scale*scale))
	settings.riverCount = max(4, int(f32(settings.riverCount)*scale*scale))
	settings.lakeCount = max(4, int(f32(settings.lakeCount)*scale*scale))
	settings.biomeSize = max(8, int(f32(settings.biomeSize)*scale))
	if !game.WorldInit(w, uint(env.mapSize), uint(env.mapSize), uint(TRAIN_KINGDOM_COUNT), settings) {
		game.WorldDeinit(w)
		free(w)
		game.AStarScratchDeinit()
		return false
	}
	// WorldInit configures kingdom 0 as the human observer and the rest as AI.
	env.world = w
	env.seed = seed
	if env.developedStart do TrainingDevelopedStart(env)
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

// Trainer-only curriculum: developed towns with all units/buildings unlocked,
// resources and units, plus a short pre-roll so training buildings appear. The
// RL kingdom is driven by the scripted AI during the pre-roll and handed back
// afterwards, so the opponent gets no free development head start.
TrainingDevelopedStart :: proc(env: ^TrainingEnvironment) {
	w := env.world
	if w == nil do return
	for kingdom in 0..<TRAIN_KINGDOM_COUNT {
		if !w.kingdomUsed[kingdom] do continue
		w.kingdoms[kingdom].insight = 500
		for townSlot in 0..<game.TOWN_CAPACITY {
			if !w.kingdoms[kingdom].townUsed[townSlot] do continue
			town := &w.kingdoms[kingdom].towns[townSlot]
			town.wood = game.PositionFromF32(500)
			town.milestonesEarned = game.TOWN_MILESTONE_TIER_COUNT
			for kind in game.BuildingKind do town.unlockedBuildings |= {kind}
			for kind in game.UnitKind do town.unlockedUnits |= {kind}
		}
		capital := w.kingdoms[kingdom].capitalSlot
		if capital < 0 do continue
		for _ in 0..<6 do _ = game.TownSpawnCitizen(w, kingdom, capital, game.Builder{})
		for _ in 0..<24 do _ = game.TownSpawnCitizen(w, kingdom, capital, game.Villager{})
		for _ in 0..<4 do _ = game.TownSpawnCitizen(w, kingdom, capital, game.Archer{})
		_ = game.TownSpawnCitizen(w, kingdom, capital, game.Mage{})
		_ = game.TownSpawnCitizen(w, kingdom, capital, game.Giant{})
		_ = game.TownSpawnCitizen(w, kingdom, capital, game.Turtle{})
		_ = game.TownSpawnCitizen(w, kingdom, capital, game.Catapult{})
		_ = game.TownSpawnCitizen(w, kingdom, capital, game.Rogue{})
		for _ in 0..<2 do _ = game.TownSpawnCitizen(w, kingdom, capital, game.CombatBuilder{})
	}
	preRoll := min(256, env.maxTicks/4)
	rlKingdomHuman := game.WorldKingdomHuman(w, TRAIN_KINGDOM)
	if rlKingdomHuman {
		w.controllers[TRAIN_KINGDOM] = game.AIBrain{}
		game.AIStateInit(w, TRAIN_KINGDOM)
	}
	for _ in 0..<preRoll {
		if game.WorldCurrentTick(w) >= u64(env.maxTicks) do break
		game.WorldTick(w)
	}
	if rlKingdomHuman do w.controllers[TRAIN_KINGDOM] = game.Human{}
}

// The scripted baseline drives the RL kingdom with the same AIBrain the game
// uses; WorldInit starts it as the local human observer instead.
TrainingScriptedStart :: proc(env: ^TrainingEnvironment) {
	w := env.world
	if w == nil do return
	scripted := false
	switch &controller in w.controllers[TRAIN_KINGDOM] {
	case game.Human, game.LearnedBrain:
		scripted = true
	case game.AIBrain:
	}
	if !scripted do return
	w.controllers[TRAIN_KINGDOM] = game.AIBrain{}
	game.AIStateInit(w, TRAIN_KINGDOM)
}

// Scripted-baseline step: both controllers are AI, and the reward uses the same
// potential shaping as TrainingStep without issuing RL commands.
TrainingScriptedStep :: proc(env: ^TrainingEnvironment) -> (reward: f32, terminated, truncated: bool) {
	if env == nil || env.world == nil do return 0, false, true
	if env.terminated || env.truncated do return 0, env.terminated, env.truncated
	w := env.world
	before := game.RLCollect(w, TRAIN_KINGDOM, TRAIN_OPPONENT)
	enemyBefore := game.RLCollect(w, TRAIN_OPPONENT, TRAIN_KINGDOM)
	observation, enemyObservation: [game.RL_OBSERVATION_WIDTH]f32
	game.RLEncode(w, &before, &observation, env.maxTicks)
	game.RLEncode(w, &enemyBefore, &enemyObservation, env.maxTicks)
	potentialBefore := game.RLPotential(&observation, env.profile)
	enemyPotentialBefore := game.RLPotential(&enemyObservation, env.profile)
	for _ in 0..<TRAIN_DECISION_TICKS {
		if game.WorldCurrentTick(w) >= u64(env.maxTicks) do break
		game.WorldTick(w)
		if !w.kingdomUsed[TRAIN_KINGDOM] {
			env.terminated = true
			reward -= 1
			break
		}
		if !w.kingdomUsed[TRAIN_OPPONENT] {
			env.terminated = true
			reward += 1
			break
		}
	}
	if !env.terminated && game.WorldCurrentTick(w) >= u64(env.maxTicks) do env.truncated = true
	after := game.RLCollect(w, TRAIN_KINGDOM, TRAIN_OPPONENT)
	enemyAfter := game.RLCollect(w, TRAIN_OPPONENT, TRAIN_KINGDOM)
	game.RLEncode(w, &after, &observation, env.maxTicks)
	game.RLEncode(w, &enemyAfter, &enemyObservation, env.maxTicks)
	reward += (game.RLPotential(&observation, env.profile)-potentialBefore) +
		env.profile.opponent*(enemyPotentialBefore-game.RLPotential(&enemyObservation, env.profile))
	return reward, env.terminated, env.truncated
}

TrainingStep :: proc(env: ^TrainingEnvironment, action, kingdom, opponentKingdom: int) -> (reward: f32, terminated, truncated: bool) {
	if env == nil || env.world == nil do return 0, false, true
	if env.terminated || env.truncated do return 0, env.terminated, env.truncated
	w := env.world
	before := game.RLCollect(w, kingdom, opponentKingdom)
	game.AITechUpdate(w, kingdom)
	if before.capital >= 0 {
		game.AITryCombatBuilding(w, kingdom, before.capital, &before.counts)
	}
	observation: [game.RL_OBSERVATION_WIDTH]f32
	game.RLEncode(w, &before, &observation, env.maxTicks)
	potentialBefore := game.RLPotential(&observation, env.profile)
	enemyBefore := game.RLCollect(w, opponentKingdom, kingdom)
	enemyObservation: [game.RL_OBSERVATION_WIDTH]f32
	game.RLEncode(w, &enemyBefore, &enemyObservation, env.maxTicks)
	enemyPotentialBefore := game.RLPotential(&enemyObservation, env.profile)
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
	enemyAfter := game.RLCollect(w, opponentKingdom, kingdom)
	game.RLEncode(w, &enemyAfter, &enemyObservation, env.maxTicks)
	enemyPotentialAfter := game.RLPotential(&enemyObservation, env.profile)
	reward += game.RLPotential(&observation, env.profile)-potentialBefore
	reward += env.profile.opponent*(enemyPotentialBefore-enemyPotentialAfter)
	return reward, env.terminated, env.truncated
}

package train

import nn "../../poseidon/nn"
import game "../.."
import "core:fmt"

TRAIN_KINGDOM :: 0
TRAIN_OPPONENT :: 1
TRAIN_KINGDOM_COUNT :: 2
TRAIN_KINGDOMS_MIN :: 2
TRAIN_KINGDOMS_MAX :: 4
TRAIN_DECISION_TICKS :: game.RL_DECISION_TICKS
// World generation can reject a seed. Retry with the next episode seed instead of
// aborting a multi-hour run.
TRAIN_RESET_ATTEMPTS :: 8
// One decision advances TRAIN_DECISION_TICKS simulation ticks.
TRAIN_DECISION_SECONDS :: f32(TRAIN_DECISION_TICKS)*f32(game.TOWN_SIMULATION_STEP)

// Optional league opponent: a policy drives kingdom 1 instead of the scripted
// AI, so the learner trains against another learned policy rather than only
// against the scripted brain.
TrainerLeague :: struct {
	runtime: TrainerRuntime,
	loaded:  bool,
}

TrainingEnvironment :: struct {
	world: ^game.World,
	mapSize, maxTicks, kingdomCount: int,
	seed: u64,
	profile: game.RLProfile,
	developedStart: bool,
	league: TrainerLeague,
	// Scripted assist for the learner seat, matching the deployed hybrid.
	assist, assistOpponent: game.AIBrain,
	terminated, truncated: bool,
	lastAction: int,
	// A queued command can fail or never reach its application tick.
	lastCommandQueued, lastCommandApplied, lastCommandAccepted: bool,
}

// env must initially be zero-valued. A successful init owns one world and does
// not start the game's worker pool. Failed initialization releases its world.
TrainingEnvironmentInit :: proc(
	env: ^TrainingEnvironment,
	seed: u64,
	mapSize, maxTicks: int,
	profile: game.RLProfile,
	developedStart := false,
	kingdomCount := TRAIN_KINGDOM_COUNT,
	leaguePolicy := "",
) -> bool {
	if env == nil || mapSize <= 0 || mapSize > game.WORLD_MAX_DIMENSION || maxTicks <= 0 {
		return false
	}
	if kingdomCount < TRAIN_KINGDOMS_MIN || kingdomCount > game.KINGDOMS_CAPACITY {
		return false
	}
	if u64(mapSize)*u64(mapSize) > game.WORLD_MAX_TILES || game.ParallelAvailable() {
		return false
	}
	TrainingEnvironmentDeinit(env)
	env.mapSize = mapSize
	env.maxTicks = maxTicks
	env.kingdomCount = kingdomCount
	env.profile = profile
	env.developedStart = developedStart
	if leaguePolicy != "" && !TrainingLeagueLoad(env, leaguePolicy) {
		TrainingEnvironmentDeinit(env)
		return false
	}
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
	// The learned kingdom is deployed as a hybrid: the policy owns the capital's
	// conversions, diplomacy, attacks and expansion, while the scripted half
	// handles ability orders, technology, non-capital town economy and the
	// capital's combat building. The trainer mirrors that exactly.
	env.assist = game.AIBrain{aggression = 620_000, truceKingdom = -1}
	env.assistOpponent = game.AIBrain{aggression = 620_000, truceKingdom = -1}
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
	if !game.WorldInit(w, uint(env.mapSize), uint(env.mapSize), uint(env.kingdomCount), settings) {
		game.WorldDeinit(w)
		free(w)
		game.AStarScratchDeinit()
		return false
	}
	// WorldInit configures kingdom 0 as the human observer and the rest as AI.
	env.world = w
	env.seed = seed
	if env.league.loaded {
		if !nn.PolicyRuntimeResetEpisode(&env.league.runtime) {
			TrainingEnvironmentDeinit(env)
			return false
		}
		// The league seat must not keep the scripted brain that WorldInit
		// installs on every non-local kingdom.
		if w.kingdomUsed[TRAIN_OPPONENT] do w.controllers[TRAIN_OPPONENT] = game.Human{}
		w.humanKingdoms += {TRAIN_OPPONENT}
	}
	if env.developedStart do TrainingDevelopedStart(env)
	return true
}

TrainingEnvironmentDeinit :: proc(env: ^TrainingEnvironment) {
	if env == nil do return
	if env.league.loaded {
		_ = nn.PolicyRuntimeDestroy(&env.league.runtime)
		env.league = {}
	}
	if env.world != nil {
		game.WorldDeinit(env.world)
		free(env.world)
	}
	// The serial game path retains process-global A* scratch between worlds.
	game.AStarScratchDeinit()
	env^ = {}
}

TrainingLeagueLoad :: proc(env: ^TrainingEnvironment, path: string) -> bool {
	bytes, readOk := TrainerReadFile(path, TRAIN_POLICY_LIMIT)
	if !readOk {
		fmt.eprintf("error: reading the league policy %q failed\n", path)
		return false
	}
	defer delete(bytes)
	options := nn.PolicyRuntimeOptionsDefault(TRAIN_OBSERVATION_WIDTH)
	options.randomSeed = env.seed ~ u64(0x9e3779b97f4a7c15)
	if options.randomSeed == 0 do options.randomSeed = 1
	runtimeError := nn.PolicyRuntimeInit(&env.league.runtime, bytes, options)
	if runtimeError != .None {
		fmt.eprintf("error: loading the league policy %q failed: %v\n", path, runtimeError)
		return false
	}
	if nn.PolicyRuntimeActionCount(&env.league.runtime) != TRAIN_ACTION_COUNT {
		fmt.eprintf("error: league policy %q must declare %d actions\n", path, TRAIN_ACTION_COUNT)
		_ = nn.PolicyRuntimeDestroy(&env.league.runtime)
		return false
	}
	env.league.loaded = true
	return true
}

// The league seat acts through the same command path and cadence as the learner:
// the same scripted tech and combat-building passes, then at most one queued
// command per decision. Its controller is inert, exactly like the learner's, so
// neither seat gets a scripted economy.
TrainingLeagueAct :: proc(env: ^TrainingEnvironment) {
	if env == nil || env.world == nil || !env.league.loaded do return
	w := env.world
	if !w.kingdomUsed[TRAIN_OPPONENT] do return
	before := game.RLCollect(w, TRAIN_OPPONENT, TrainingPrimaryOpponent(env, TRAIN_OPPONENT))
	game.LearnedAssistOrders(w, TRAIN_OPPONENT, &env.assistOpponent, TRAIN_DECISION_SECONDS)
	game.LearnedAssistDecision(
		w, TRAIN_OPPONENT, &env.assistOpponent, before.capital, &before.counts)
	observation: [game.RL_OBSERVATION_WIDTH]f32
	game.RLEncode(w, &before, &observation, env.maxTicks)
	legal, commands := game.RLCandidates(
		w, TRAIN_OPPONENT, TrainingPrimaryOpponent(env, TRAIN_OPPONENT), &before)
	action, _, actionError := nn.PolicyRuntimeAction(
		&env.league.runtime, observation[:], legal[:], .Stochastic)
	if actionError != .None do return
	if action < 0 || action >= game.RL_ACTION_COUNT || !legal[action] do return
	if action == int(game.RLAction.Wait) do return
	_ = game.WorldQueueCommand(w, TRAIN_OPPONENT, commands[action])
}

// Trainer-only curriculum: developed towns with all units/buildings unlocked,
// resources and units, plus a short pre-roll so training buildings appear. The
// RL kingdom is driven by the scripted AI during the pre-roll and handed back
// afterwards, so the opponent gets no free development head start.
TrainingDevelopedStart :: proc(env: ^TrainingEnvironment) {
	w := env.world
	if w == nil do return
	for kingdom in 0..<env.kingdomCount {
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
	// A league seat is policy-only during play, so drive it with the scripted AI
	// for the pre-roll too; otherwise only the learner would arrive developed.
	leaguePrelude := env.league.loaded && w.kingdomUsed[TRAIN_OPPONENT]
	if leaguePrelude {
		w.controllers[TRAIN_OPPONENT] = game.AIBrain{}
		game.AIStateInit(w, TRAIN_OPPONENT)
	}
	for _ in 0..<preRoll {
		if game.WorldCurrentTick(w) >= u64(env.maxTicks) do break
		game.WorldTick(w)
	}
	if rlKingdomHuman do w.controllers[TRAIN_KINGDOM] = game.Human{}
	if leaguePrelude do w.controllers[TRAIN_OPPONENT] = game.Human{}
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
	case game.AIBrain, game.NetworkAI:
	}
	if !scripted do return
	w.controllers[TRAIN_KINGDOM] = game.AIBrain{}
	game.AIStateInit(w, TRAIN_KINGDOM)
}


// The RL contract is pairwise: one snapshot describes one rival. With three or
// four kingdoms the learner keeps a single action set aimed at its nearest
// living rival, and every rival still contributes to the shaping sum.
TrainingPrimaryOpponent :: proc(env: ^TrainingEnvironment, kingdom: int) -> int {
	if env == nil || env.world == nil do return TRAIN_OPPONENT
	other := game.RLNearestOpponent(env.world, kingdom)
	if other < 0 do return TRAIN_OPPONENT
	return other
}

// Mean potential over every living rival, so the shaping weight keeps the same
// scale whether the match has two kingdoms or four.
TrainingRivalPotential :: proc(env: ^TrainingEnvironment, kingdom: int) -> f32 {
	if env == nil || env.world == nil do return 0
	w := env.world
	total: f32
	count := 0
	for other in 0..<env.kingdomCount {
		if other == kingdom || !w.kingdomUsed[other] do continue
		snapshot := game.RLCollect(w, other, kingdom)
		observation: [game.RL_OBSERVATION_WIDTH]f32
		game.RLEncode(w, &snapshot, &observation, env.maxTicks)
		total += game.RLPotential(&observation, env.profile)
		count += 1
	}
	if count == 0 do return 0
	return total/f32(count)
}

TrainingAliveCount :: proc(env: ^TrainingEnvironment) -> int {
	if env == nil || env.world == nil do return 0
	alive := 0
	for kingdom in 0..<env.kingdomCount {
		if env.world.kingdomUsed[kingdom] do alive += 1
	}
	return alive
}

// A win pays more the earlier it lands, a loss always pays -1, and running out
// of time pays no winner and a fixed penalty. Together with the per-decision
// step cost this makes stalling strictly worse than finishing.
TrainingWinReward :: proc(env: ^TrainingEnvironment) -> f32 {
	remaining := 1-f32(game.WorldCurrentTick(env.world))/f32(env.maxTicks)
	return 1+env.profile.winSpeed*clamp(remaining, 0, 1)
}

// Applied once by whichever branch ends the episode inside a decision.
TrainingFinish :: proc(env: ^TrainingEnvironment, reward: ^f32, learnerDead, onlyLearnerLeft: bool, terminated: ^bool) {
	if learnerDead {
		terminated^ = true
		reward^ -= 1
		env.terminated = true
		return
	}
	if onlyLearnerLeft {
		terminated^ = true
		reward^ += TrainingWinReward(env)
		env.terminated = true
	}
}

// Scripted-baseline step: every kingdom is AI-driven, and the reward uses the
// same shaping and terminal rules as TrainingStep without issuing RL commands.
TrainingScriptedStep :: proc(env: ^TrainingEnvironment) -> (reward: f32, terminated, truncated: bool) {
	if env == nil || env.world == nil do return 0, false, true
	if env.terminated || env.truncated do return 0, env.terminated, env.truncated
	w := env.world
	potentialBefore := TrainingRivalPotential(env, TRAIN_KINGDOM)
	ownBefore := game.RLCollect(w, TRAIN_KINGDOM, TrainingPrimaryOpponent(env, TRAIN_KINGDOM))
	ownObservation: [game.RL_OBSERVATION_WIDTH]f32
	game.RLEncode(w, &ownBefore, &ownObservation, env.maxTicks)
	ownPotentialBefore := game.RLPotential(&ownObservation, env.profile)
	for _ in 0..<TRAIN_DECISION_TICKS {
		if game.WorldCurrentTick(w) >= u64(env.maxTicks) do break
		game.WorldTick(w)
		learnerDead := !w.kingdomUsed[TRAIN_KINGDOM]
		onlyLearnerLeft := TrainingAliveCount(env) == 1
		if learnerDead || onlyLearnerLeft {
			TrainingFinish(env, &reward, learnerDead, onlyLearnerLeft, &terminated)
			break
		}
	}
	if !env.terminated && game.WorldCurrentTick(w) >= u64(env.maxTicks) do env.truncated = true
	if env.truncated do reward -= env.profile.truncation
	potentialAfter := TrainingRivalPotential(env, TRAIN_KINGDOM)
	ownAfter := game.RLCollect(w, TRAIN_KINGDOM, TrainingPrimaryOpponent(env, TRAIN_KINGDOM))
	game.RLEncode(w, &ownAfter, &ownObservation, env.maxTicks)
	reward += game.RLPotential(&ownObservation, env.profile)-ownPotentialBefore
	reward += env.profile.opponent*(potentialBefore-potentialAfter)
	return reward, env.terminated, env.truncated
}

TrainingStep :: proc(env: ^TrainingEnvironment, action, kingdom: int) -> (reward: f32, terminated, truncated: bool) {
	if env == nil || env.world == nil do return 0, false, true
	if env.terminated || env.truncated do return 0, env.terminated, env.truncated
	w := env.world
	opponentKingdom := TrainingPrimaryOpponent(env, kingdom)
	before := game.RLCollect(w, kingdom, opponentKingdom)
	game.LearnedAssistOrders(w, kingdom, &env.assist, TRAIN_DECISION_SECONDS)
	game.LearnedAssistDecision(w, kingdom, &env.assist, before.capital, &before.counts)
	observation: [game.RL_OBSERVATION_WIDTH]f32
	game.RLEncode(w, &before, &observation, env.maxTicks)
	potentialBefore := game.RLPotential(&observation, env.profile)
	rivalPotentialBefore := TrainingRivalPotential(env, kingdom)
	legal, commands := game.RLCandidates(w, kingdom, opponentKingdom, &before)
	env.lastAction = action
	env.lastCommandQueued = false
	env.lastCommandApplied = false
	env.lastCommandAccepted = false
	origin: u32
	startTick := game.WorldCurrentTick(w)
	reward -= env.profile.stepCost
	if action < 0 || action >= game.RL_ACTION_COUNT || !legal[action] {
		reward -= 0.01
	} else if action != int(game.RLAction.Wait) {
		origin = w.localCommandOrigin[kingdom]
		env.lastCommandQueued = game.WorldQueueCommand(w, kingdom, commands[action])
	}
	TrainingLeagueAct(env)

	for _ in 0..<TRAIN_DECISION_TICKS {
		if game.WorldCurrentTick(w) >= u64(env.maxTicks) do break
		game.WorldTick(w)
		learnerDead := !w.kingdomUsed[kingdom]
		onlyLearnerLeft := TrainingAliveCount(env) == 1
		if learnerDead || onlyLearnerLeft {
			TrainingFinish(env, &reward, learnerDead, onlyLearnerLeft, &terminated)
			break
		}
	}
	if !env.terminated && game.WorldCurrentTick(w) >= u64(env.maxTicks) do env.truncated = true
	if env.truncated do reward -= env.profile.truncation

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
	after := game.RLCollect(w, kingdom, TrainingPrimaryOpponent(env, kingdom))
	game.RLEncode(w, &after, &observation, env.maxTicks)
	rivalPotentialAfter := TrainingRivalPotential(env, kingdom)
	reward += game.RLPotential(&observation, env.profile)-potentialBefore
	reward += env.profile.opponent*(rivalPotentialBefore-rivalPotentialAfter)
	return reward, env.terminated, env.truncated
}

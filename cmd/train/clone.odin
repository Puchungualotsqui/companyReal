package train

// Behavior cloning from the scripted AI.
//
// The scripted AI is the benchmark every learned policy must clear, and it
// carries a competent opening that PPO has not discovered in the sample budget
// the Raspberry Pi can afford: in every earlier stage the learned capital
// converted nearly all its villagers into one warrior kind, which starved the
// town and lost long matches. Cloning the scripted capital's own commands gives
// the policy a sensible starting point; PPO then fine-tunes it against the full
// reward. The teacher is the scripted AI driving the same kingdom through the
// same command layer, so every label is a command the policy itself could issue.

import "core:fmt"
import "core:math"
import nn "../../poseidon/nn"
import game "../.."

CloneSample :: struct {
	observation: [TRAIN_OBSERVATION_WIDTH]f32,
	action:      int,
	valueTarget: f32,
}

// Maps one command from the scripted teacher to the policy action that issues
// the same thing. Only actions the policy owns are kept: the capital's
// conversions and milestones, kingdom-wide diplomacy, expansion, research,
// possession works and orders. Non-capital town management is supplied to the
// deployed hybrid by the scripted assist, so those commands are not imitated.
CloneActionForCommand :: proc(
	command: game.KingdomCommand,
	capital: int,
) -> (action: int, ok: bool) {
	switch c in command {
	case game.CommandQueueConversion:
		if c.town != capital do return 0, false
		if c.from == .Villager {
			for conversion in game.RL_CONVERSIONS {
				if conversion.from == c.from && conversion.to == c.to {
					return int(conversion.action), true
				}
			}
		} else if c.to == .Villager {
			for conversion in game.RL_CONVERSIONS {
				if conversion.from == c.from && conversion.to == c.to {
					return int(conversion.action), true
				}
			}
		}
	case game.CommandChooseMilestone:
		if c.town != capital do return 0, false
		return c.option == 0 ? int(game.RLAction.MilestoneFirst) : int(game.RLAction.MilestoneSecond), true
	case game.CommandFoundTown:
		return int(game.RLAction.FoundTown), true
	case game.CommandFuseTown:
		return int(game.RLAction.FuseTown), true
	case game.CommandBuildCombat:
		if c.town != capital do return 0, false
		switch c.kind {
		case .Bridge:         return int(game.RLAction.BuildBridge), true
		case .Wall:           return int(game.RLAction.BuildWall), true
		case .Watchtower:     return int(game.RLAction.BuildWatchtower), true
		case .Cannon:         return int(game.RLAction.BuildCannon), true
		case .GiantMortar:    return int(game.RLAction.BuildGiantMortar), true
		case .FireworksGuild: return int(game.RLAction.BuildFireworksGuild), true
		case .StarfallSpire:  return int(game.RLAction.BuildStarfallSpire), true
		case .TownHall, .Home, .Farmland, .ArcheryRange, .MagicSchool, .GiantPen,
			.SiegeWorkshop, .TurtlePen, .ThievesGuild, .Path, .DistrictHall, .Harbor,
			.Granary, .AlchemistWorkshop:
		}
	case game.CommandAttackTown:
		if c.town != capital do return 0, false
		if c.targetKingdom == TRAIN_OPPONENT do return int(game.RLAction.AttackOpponent), true
		if c.targetKingdom == game.NEUTRAL_KINGDOM do return int(game.RLAction.AttackIndependent), true
	case game.CommandStopAttack:
		if c.town != capital do return 0, false
		if c.targetKingdom == TRAIN_OPPONENT do return int(game.RLAction.CancelOpponentAttack), true
		if c.targetKingdom == game.NEUTRAL_KINGDOM do return int(game.RLAction.CancelIndependentAttack), true
	case game.CommandDefendTown:
		if c.town != capital do return 0, false
		return int(game.RLAction.DefendTown), true
	case game.CommandStopDefend:
		if c.town != capital do return 0, false
		return int(game.RLAction.CancelDefend), true
	case game.CommandDeclareWar:
		return int(game.RLAction.DeclareWar), true
	case game.CommandMakePeace:
		return int(game.RLAction.MakePeace), true
	case game.CommandAdvanceTech:
		for entry in game.RL_TECH_ACTIONS {
			if entry.branch == c.branch do return int(entry.action), true
		}
	case game.CommandUseOrder:
		for entry in game.RL_ORDER_ACTIONS {
			if entry.kind == c.kind do return int(entry.action), true
		}
	case game.CommandRemoveConversion:
		// The scripted economy does not cancel work; a cancel is only useful
		// against the player-facing toggle, so there is nothing to imitate.
	}
	return 0, false
}

CloneTeacherActionName :: proc(action: int) -> string {
	if action >= 0 && action <= int(game.RLAction.FireNapalmOrder) {
		return fmt.tprintf("%v", game.RLAction(action))
	}
	return "Wait"
}

CloneCollectEpisode :: proc(
	config: TrainerConfig,
	seed: u64,
	developed: bool,
	samples: ^[dynamic]CloneSample,
	counts: ^[TRAIN_ACTION_COUNT]int,
) -> (ok: bool) {
	env: TrainingEnvironment
	defer TrainingEnvironmentDeinit(&env)
	if !TrainingEnvironmentInit(
		&env, seed, config.mapSize, config.maxTicks, config.profile, developed,
		TRAIN_KINGDOM_COUNT, "",
	) {
		fmt.eprintf("clone: environment initialization failed (seed=%d)\n", seed)
		return false
	}
	// Drive kingdom 0 with the scripted AI, the same brain that is the gate
	// baseline, and record the commands it issues for the capital.
	TrainingScriptedStart(&env)
	w := env.world
	ended := false
	for !ended && game.WorldCurrentTick(w) < u64(config.maxTicks) {
		opponent := TrainingPrimaryOpponent(&env, TRAIN_KINGDOM)
		before := game.RLCollect(w, TRAIN_KINGDOM, opponent)
		if before.capital < 0 do break
		observation: [TRAIN_OBSERVATION_WIDTH]f32
		game.RLEncode(w, &before, &observation)
		valueTarget := game.RLPotential(&observation, config.profile)
		legal: [TRAIN_ACTION_COUNT]bool
		game.RLLegalActions(w, TRAIN_KINGDOM, opponent, &legal)
		startSequence := w.commandSequence
		for _ in 0..<TRAIN_DECISION_TICKS {
			if game.WorldCurrentTick(w) >= u64(config.maxTicks) do break
			game.WorldTick(w)
			if !w.kingdomUsed[TRAIN_KINGDOM] || TrainingAliveCount(&env) == 1 {
				ended = true
				break
			}
		}
		mapped: [TRAIN_ACTION_COUNT]bool
		for entry in w.commandLog {
			if entry.sequence < startSequence do continue
			if entry.kingdom != TRAIN_KINGDOM || entry.source != .AI || !entry.accepted do continue
			action, mappedOk := CloneActionForCommand(entry.command, before.capital)
			if !mappedOk || !legal[action] do continue
			mapped[action] = true
		}
		mappedAny := false
		for action in 0..<TRAIN_ACTION_COUNT {
			if !mapped[action] do continue
			mappedAny = true
			append(samples, CloneSample{
				observation = observation, action = action, valueTarget = valueTarget,
			})
			counts[action] += 1
		}
		if !mappedAny {
			append(samples, CloneSample{
				observation = observation,
				action = int(game.RLAction.Wait),
				valueTarget = valueTarget,
			})
			counts[int(game.RLAction.Wait)] += 1
		}
	}
	return true
}

TrainerClone :: proc(config: TrainerConfig) -> (status: int) {
	policySpecs := []nn.SequentialLayerSpec{
		nn.SequentialDenseSpec{TRAIN_HIDDEN_WIDTH}, nn.SequentialActivationSpec{.Tanh},
		nn.SequentialDenseSpec{TRAIN_ACTION_COUNT},
	}
	valueSpecs := []nn.SequentialLayerSpec{
		nn.SequentialDenseSpec{TRAIN_HIDDEN_WIDTH}, nn.SequentialActivationSpec{.Tanh},
		nn.SequentialDenseSpec{1},
	}
	options := nn.PPOAgentOptionsDefault(TRAIN_OBSERVATION_WIDTH, TRAIN_ACTION_COUNT, config.rollout)
	options.policySpecs, options.valueSpecs = policySpecs, valueSpecs
	options.trainer.fit.batchSize = TRAIN_BATCH_CAPACITY
	options.trainer.policySeed = config.seed ~ u64(0x9e3779b97f4a7c15)
	if options.trainer.policySeed == 0 do options.trainer.policySeed = 1
	options.trainer.shuffleSeed = config.seed ~ u64(0xbf58476d1ce4e5b9)
	options.gamma = config.profile.gamma
	options.lambda = config.profile.lambda
	options.trainer.learningRate = config.profile.learningRate
	options.trainer.objective.entropyCoefficient = config.profile.entropy

	agent: TrainerAgent
	defer {
		if destroyError := nn.PPOAgentDestroy(&agent); destroyError != .None {
			fmt.eprintf("error: destroying PPO agent failed: %v\n", destroyError)
			status = 1
		}
	}
	if initError := nn.PPOAgentInit(&agent, options); initError != .None {
		fmt.eprintf("error: initializing PPO agent failed: %v\n", initError)
		return 1
	}
	if config.resumePath != "" && !TrainerLoadCheckpoint(&agent, config.resumePath) do return 1

	samples: [dynamic]CloneSample
	defer delete(samples)
	counts: [TRAIN_ACTION_COUNT]int
	fmt.printf("Clone: episodes=%d epochs=%d mix=%d max-ticks=%d map-size=%d seed=%d profile=%s\n",
		config.cloneEpisodes, config.cloneEpochs, config.cloneMix, config.maxTicks,
		config.mapSize, config.seed, config.profile.name)
	for episode in 0..<config.cloneEpisodes {
		seed := config.seed ~ (u64(episode+1)*0x9E3779B97F4A7C15)
		if seed == 0 do seed = 0xD1B54A32D192ED03
		developed := episode*100 < config.cloneEpisodes*config.cloneMix
		if !CloneCollectEpisode(config, seed, developed, &samples, &counts) do return 1
	}
	if len(samples) == 0 {
		fmt.eprintln("clone: no samples were collected")
		return 1
	}
	rows := len(samples)
	fmt.printf("Clone: samples=%d\n", rows)
	fmt.printf("Clone teacher actions:")
	for count, index in counts {
		if count == 0 do continue
		fmt.printf(" %s=%d", CloneTeacherActionName(index), count)
	}
	fmt.println()

	inputs := make([]f32, rows*TRAIN_OBSERVATION_WIDTH)
	defer delete(inputs)
	targets := make([]f32, rows*TRAIN_ACTION_COUNT)
	defer delete(targets)
	valueTargets := make([]f32, rows)
	defer delete(valueTargets)
	for &sample, row in samples {
		copy(inputs[row*TRAIN_OBSERVATION_WIDTH:(row+1)*TRAIN_OBSERVATION_WIDTH], sample.observation[:])
		targets[row*TRAIN_ACTION_COUNT+sample.action] = 1
		valueTargets[row] = sample.valueTarget
	}

	// Policy: cross-entropy against the teacher action. The model's batch
	// capacity is TRAIN_BATCH_CAPACITY, so the fit runs that size at a time.
	policyAdam: nn.SequentialOwnedAdam
	if !nn.SequentialOwnedAdamInit(agent.policy.model, &policyAdam, 0.001) {
		fmt.eprintln("clone: policy Adam initialization failed")
		return 1
	}
	defer if !nn.SequentialOwnedAdamDestroy(&policyAdam) {
		fmt.eprintln("clone: policy Adam destroy failed")
		status = 1
	}
	indices := make([]int, rows)
	defer delete(indices)
	for row in 0..<rows do indices[row] = row
	shuffleState: u64 = config.seed ~ 0x9E3779B97F4A7C15
	if shuffleState == 0 do shuffleState = 1
	policyLoss: f32
	if config.cloneEpochs > 0 {
		loss, fitOk := nn.SequentialFitBatches(
			agent.policy.model, inputs[:], targets[:], indices[:], &shuffleState,
			batchSize = TRAIN_BATCH_CAPACITY, loss = nn.CCEWithLogits{},
			epochs = config.cloneEpochs, optimizer = nn.SequentialOwnedAdamOptimizer(&policyAdam),
			shuffle = true,
		)
		if !fitOk {
			fmt.eprintln("clone: policy fit failed")
			return 1
		}
		policyLoss = loss
	}
	fmt.printf("Clone: policy loss=%.5f\n", policyLoss)

	// Critic: fit the shaping potential so PPO starts with a reasonable value
	// baseline instead of an untrained critic on a long-horizon task.
	valueAdam: nn.SequentialOwnedAdam
	if !nn.SequentialOwnedAdamInit(agent.value.model, &valueAdam, 0.001) {
		fmt.eprintln("clone: value Adam initialization failed")
		return 1
	}
	defer if !nn.SequentialOwnedAdamDestroy(&valueAdam) {
		fmt.eprintln("clone: value Adam destroy failed")
		status = 1
	}
	valueLoss: f32
	if config.cloneEpochs > 0 {
		loss, fitOk := nn.SequentialFitBatches(
			agent.value.model, inputs[:], valueTargets[:], indices[:], &shuffleState,
			batchSize = TRAIN_BATCH_CAPACITY, loss = nn.Huber{1},
			epochs = config.cloneEpochs, optimizer = nn.SequentialOwnedAdamOptimizer(&valueAdam),
			shuffle = true,
		)
		if !fitOk {
			fmt.eprintln("clone: value fit failed")
			return 1
		}
		valueLoss = loss
	}
	fmt.printf("Clone: value loss=%.5f\n", valueLoss)

	if config.checkpointPath != "" && !TrainerSaveCheckpoint(&agent, config.checkpointPath) do return 1
	if !TrainerSavePolicy(&agent, config.policyPath) do return 1
	if math.is_nan(f64(policyLoss)) do return 1
	return 0
}

package train

import game "../.."
import nn "../../poseidon/nn"
import "core:fmt"

// Duel seats must be structurally symmetric. WorldInit leaves every kingdom
// except the local one under the scripted AIBrain, so kingdom 1 would run a full
// scripted game (economy buildings, worker assignment, tech, expansion,
// diplomacy, milestones) on top of its policy while the RL kingdom gets none of
// that; measured mirror matches showed kingdom 1 winning 10-35% against an
// identical policy. Dropping the scripted controller leaves both seats
// policy-only. TrainingDuelStep still applies the same scripted tech and
// combat-building pass to both kingdoms, so neither side loses the shared parts.
TrainingDuelNeutralize :: proc(env: ^TrainingEnvironment) {
	w := env.world
	if w == nil do return
	switch &controller in w.controllers[TRAIN_OPPONENT] {
	case game.LearnedBrain:
		game.LearnedBrainDestroy(&controller)
	case game.Human, game.AIBrain, game.NetworkAI:
	}
	w.controllers[TRAIN_OPPONENT] = game.Human{}
	w.humanKingdoms += {TRAIN_OPPONENT}
}

// Headless two-policy duel. Both kingdoms use the same contract and no scripted
// controller plays either seat. Development tool only.
TrainingDuelStep :: proc(env: ^TrainingEnvironment, action0, action1: int) -> (
	reward0, reward1: f32, terminated, truncated: bool,
) {
	if env == nil || env.world == nil do return 0, 0, false, true
	if env.terminated || env.truncated do return 0, 0, env.terminated, env.truncated
	w := env.world
	before0 := game.RLCollect(w, TRAIN_KINGDOM, TRAIN_OPPONENT)
	before1 := game.RLCollect(w, TRAIN_OPPONENT, TRAIN_KINGDOM)
	game.LearnedAssistOrders(w, TRAIN_KINGDOM, &env.assist, TRAIN_DECISION_SECONDS)
	game.LearnedAssistOrders(w, TRAIN_OPPONENT, &env.assistOpponent, TRAIN_DECISION_SECONDS)
	game.LearnedAssistDecision(w, TRAIN_KINGDOM, &env.assist, before0.capital, &before0.counts)
	game.LearnedAssistDecision(w, TRAIN_OPPONENT, &env.assistOpponent, before1.capital, &before1.counts)
	observation0, observation1: [TRAIN_OBSERVATION_WIDTH]f32
	game.RLEncode(w, &before0, &observation0, env.maxTicks)
	game.RLEncode(w, &before1, &observation1, env.maxTicks)
	potential0Before := game.RLPotential(&observation0, env.profile)
	potential1Before := game.RLPotential(&observation1, env.profile)
	legal0, commands0 := game.RLCandidates(w, TRAIN_KINGDOM, TRAIN_OPPONENT, &before0)
	legal1, commands1 := game.RLCandidates(w, TRAIN_OPPONENT, TRAIN_KINGDOM, &before1)
	if action0 < 0 || action0 >= TRAIN_ACTION_COUNT || !legal0[action0] {
		reward0 -= 0.01
	} else if action0 != int(TrainingAction.Wait) {
		_ = game.WorldQueueCommand(w, TRAIN_KINGDOM, commands0[action0])
	}
	if action1 < 0 || action1 >= TRAIN_ACTION_COUNT || !legal1[action1] {
		reward1 -= 0.01
	} else if action1 != int(TrainingAction.Wait) {
		_ = game.WorldQueueCommand(w, TRAIN_OPPONENT, commands1[action1])
	}

	for _ in 0..<TRAIN_DECISION_TICKS {
		if game.WorldCurrentTick(w) >= u64(env.maxTicks) do break
		game.WorldTick(w)
		alive0, alive1 := w.kingdomUsed[TRAIN_KINGDOM], w.kingdomUsed[TRAIN_OPPONENT]
		if !alive0 || !alive1 {
			env.terminated = true
			if alive0 {
				reward0 += TrainingWinReward(env)
			} else {
				reward0 -= 1
			}
			if alive1 {
				reward1 += TrainingWinReward(env)
			} else {
				reward1 -= 1
			}
			break
		}
	}
	if !env.terminated && game.WorldCurrentTick(w) >= u64(env.maxTicks) do env.truncated = true
	if env.truncated {
		reward0 -= env.profile.truncation
		reward1 -= env.profile.truncation
	}
	reward0 -= env.profile.stepCost
	reward1 -= env.profile.stepCost

	after0 := game.RLCollect(w, TRAIN_KINGDOM, TRAIN_OPPONENT)
	after1 := game.RLCollect(w, TRAIN_OPPONENT, TRAIN_KINGDOM)
	game.RLEncode(w, &after0, &observation0, env.maxTicks)
	game.RLEncode(w, &after1, &observation1, env.maxTicks)
	potential0After := game.RLPotential(&observation0, env.profile)
	potential1After := game.RLPotential(&observation1, env.profile)
	reward0 += (potential0After-potential0Before)+env.profile.opponent*(potential1Before-potential1After)
	reward1 += (potential1After-potential1Before)+env.profile.opponent*(potential0Before-potential0After)
	return reward0, reward1, env.terminated, env.truncated
}

TrainerDuel :: proc(config: TrainerConfig) -> (status: int) {
	bytes0, read0 := TrainerReadFile(config.policyPath, TRAIN_POLICY_LIMIT)
	if !read0 do return 1
	defer delete(bytes0)
	bytes1, read1 := TrainerReadFile(config.opponentPolicyPath, TRAIN_POLICY_LIMIT)
	if !read1 do return 1
	defer delete(bytes1)

	runtime0, runtime1: TrainerRuntime
	options := nn.PolicyRuntimeOptionsDefault(TRAIN_OBSERVATION_WIDTH)
	options.randomSeed = config.seed ~ u64(0x9e3779b97f4a7c15)
	if options.randomSeed == 0 do options.randomSeed = 1
	error0 := nn.PolicyRuntimeInit(&runtime0, bytes0, options)
	if error0 != .None {
		fmt.eprintf("error: loading policy %q failed: %v\n", config.policyPath, error0)
		return 1
	}
	defer {
		if destroyError := nn.PolicyRuntimeDestroy(&runtime0); destroyError != .None {
			fmt.eprintf("error: destroying policy runtime 0 failed: %v\n", destroyError)
			status = 1
		}
	}
	error1 := nn.PolicyRuntimeInit(&runtime1, bytes1, options)
	if error1 != .None {
		fmt.eprintf("error: loading policy %q failed: %v\n", config.opponentPolicyPath, error1)
		return 1
	}
	defer {
		if destroyError := nn.PolicyRuntimeDestroy(&runtime1); destroyError != .None {
			fmt.eprintf("error: destroying policy runtime 1 failed: %v\n", destroyError)
			status = 1
		}
	}
	if nn.PolicyRuntimeActionCount(&runtime0) != TRAIN_ACTION_COUNT ||
		nn.PolicyRuntimeActionCount(&runtime1) != TRAIN_ACTION_COUNT {
		fmt.eprintf("error: duel policies must have %d actions\n", TRAIN_ACTION_COUNT)
		return 1
	}

	environment: TrainingEnvironment
	if !TrainingEnvironmentInit(&environment, config.seed, config.mapSize, config.maxTicks, config.profile, config.developedStart) {
		fmt.eprintf("error: environment initialization failed (seed=%d, map-size=%d, max-ticks=%d, profile=%s)\n",
			config.seed, config.mapSize, config.maxTicks, config.profile.name)
		return 1
	}
	defer TrainingEnvironmentDeinit(&environment)
	TrainingDuelNeutralize(&environment)

	fmt.printf("Duel: policy0=%s policy1=%s episodes=%d max-ticks=%d map-size=%d seed=%d profile=%s seats=policy-only\n",
		config.policyPath, config.opponentPolicyPath, config.evalEpisodes, config.maxTicks,
		config.mapSize, config.seed, config.profile.name)
	wins0, wins1, draws, truncations := 0, 0, 0, 0
	totalReturn0, totalReturn1: f64
	totalSteps: int
	actions0, actions1: [TRAIN_ACTION_COUNT]int
	for episode in 0..<config.evalEpisodes {
		if episode > 0 {
			episodeSeed := config.seed ~ u64(episode)
			if !TrainingEnvironmentReset(&environment, episodeSeed) {
				fmt.eprintf("error: resetting environment for episode %d (seed=%d) failed\n", episode+1, episodeSeed)
				return 1
			}
			TrainingDuelNeutralize(&environment)
		}
		if !nn.PolicyRuntimeResetEpisode(&runtime0) || !nn.PolicyRuntimeResetEpisode(&runtime1) {
			fmt.eprintf("error: resetting policy runtime for episode %d failed\n", episode+1)
			return 1
		}
		episodeReturn0, episodeReturn1: f64
		episodeSteps := 0
		terminated, truncated := false, false
		for !terminated && !truncated {
			observation0, observation1: [TRAIN_OBSERVATION_WIDTH]f32
			legal0, legal1: [TRAIN_ACTION_COUNT]bool
			game.RLObserve(environment.world, TRAIN_KINGDOM, TRAIN_OPPONENT, &observation0, environment.maxTicks)
			game.RLLegalActions(environment.world, TRAIN_KINGDOM, TRAIN_OPPONENT, &legal0)
			game.RLObserve(environment.world, TRAIN_OPPONENT, TRAIN_KINGDOM, &observation1, environment.maxTicks)
			game.RLLegalActions(environment.world, TRAIN_OPPONENT, TRAIN_KINGDOM, &legal1)
			action0, _, actionError0 := nn.PolicyRuntimeAction(&runtime0, observation0[:], legal0[:], .Greedy)
			if actionError0 != .None {
				fmt.eprintf("error: policy0 action selection failed in episode %d at tick %d: %v\n",
					episode+1, game.WorldCurrentTick(environment.world), actionError0)
				return 1
			}
			action1, _, actionError1 := nn.PolicyRuntimeAction(&runtime1, observation1[:], legal1[:], .Greedy)
			if actionError1 != .None {
				fmt.eprintf("error: policy1 action selection failed in episode %d at tick %d: %v\n",
					episode+1, game.WorldCurrentTick(environment.world), actionError1)
				return 1
			}
			reward0, reward1, stepTerminated, stepTruncated := TrainingDuelStep(&environment, action0, action1)
			episodeReturn0 += f64(reward0)
			episodeReturn1 += f64(reward1)
			episodeSteps += 1
			actions0[action0] += 1
			actions1[action1] += 1
			terminated, truncated = stepTerminated, stepTruncated
		}
		outcome := "truncated"
		if terminated {
			alive0, alive1 := environment.world.kingdomUsed[TRAIN_KINGDOM], environment.world.kingdomUsed[TRAIN_OPPONENT]
			switch {
			case !alive0 && !alive1:
				outcome = "draw"
				draws += 1
			case !alive1:
				outcome = "kingdom-0"
				wins0 += 1
			case !alive0:
				outcome = "kingdom-1"
				wins1 += 1
			}
		} else if truncated {
			truncations += 1
		}
		totalReturn0 += episodeReturn0
		totalReturn1 += episodeReturn1
		totalSteps += episodeSteps
		fmt.printf("Episode %d/%d: winner=%s return0=%.5f return1=%.5f steps=%d tick=%d\n",
			episode+1, config.evalEpisodes, outcome, episodeReturn0, episodeReturn1, episodeSteps,
			game.WorldCurrentTick(environment.world))
	}
	if config.evalEpisodes > 0 {
		episodes := f64(config.evalEpisodes)
		fmt.printf("Summary: kingdom-0=%.2f kingdom-1=%.2f draws=%.2f truncated=%.2f mean-return0=%.5f mean-return1=%.5f mean-steps=%.1f\n",
			f64(wins0)/episodes, f64(wins1)/episodes, f64(draws)/episodes, f64(truncations)/episodes,
			totalReturn0/episodes, totalReturn1/episodes, f64(totalSteps)/episodes)
	}
	fmt.printf("Actions0:")
	for count, index in actions0 {
		if count == 0 do continue
		fmt.printf(" %v=%d", TrainingAction(index), count)
	}
	fmt.printf("\nActions1:")
	for count, index in actions1 {
		if count == 0 do continue
		fmt.printf(" %v=%d", TrainingAction(index), count)
	}
	fmt.println()
	return status
}

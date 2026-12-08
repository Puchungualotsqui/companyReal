package train

import "core:fmt"
import "base:intrinsics"
import "base:runtime"
import "core:thread"
import "core:time"
import nn "../../poseidon/nn"
import rl "../../poseidon/rl"
import game "../.."

// Vectorized collection: several independent worlds step in parallel threads
// while one learner samples actions, appends transitions, and fits. Each world
// owns its own state; the only cross-thread structures are the two barrier
// phases and the per-environment result structs, which the owning thread writes
// and the learner reads after the step barrier.
// The learner thread owns navigation slot 0, so one slot per worker remains.
TRAIN_VECTOR_ENVS_MAX :: game.PARALLEL_MAX_THREADS-1

// Sense-reversing barrier. The learner (slot 0) and every collector worker meet
// here twice per round: once before stepping, once after.
TrainerVectorBarrier :: struct {
	participants: int,
	arrived:      i32,
	generation:   i32,
}

TrainerVectorBarrierInit :: proc(barrier: ^TrainerVectorBarrier, participants: int) {
	barrier.participants = participants
	barrier.arrived = 0
	barrier.generation = 0
}

TrainerVectorBarrierAwait :: proc(barrier: ^TrainerVectorBarrier) {
	generation := intrinsics.atomic_load_explicit(&barrier.generation, .Acquire)
	arrived := intrinsics.atomic_add(&barrier.arrived, i32(1))+1
	if arrived == i32(barrier.participants) {
		intrinsics.atomic_store(&barrier.arrived, 0)
		intrinsics.atomic_store_explicit(&barrier.generation, generation+1, .Release)
		return
	}
	// Worlds of different episodes take different times, so a fast collector
	// waits here for the slowest. Spin briefly, then sleep with backoff instead
	// of burning a core for the whole round.
	spins := 0
	backoff := 20*time.Microsecond
	for intrinsics.atomic_load_explicit(&barrier.generation, .Acquire) == generation {
		if spins < 64 {
			intrinsics.cpu_relax()
			spins += 1
			continue
		}
		time.sleep(backoff)
		if backoff < 500*time.Microsecond do backoff *= 2
	}
}

TrainerVectorEnv :: struct {
	environment: TrainingEnvironment,
	// Observation, legal mask, and action of the transition being collected.
	observation:    [TRAIN_OBSERVATION_WIDTH]f32,
	legal:          [TRAIN_ACTION_COUNT]bool,
	nextObservation: [TRAIN_OBSERVATION_WIDTH]f32,
	nextLegal:      [TRAIN_ACTION_COUNT]bool,
	action:         int,
	value:          f32,
	logProbability: f64,
	// Filled by the owning thread during the step phase.
	reward:    f32,
	terminated, truncated: bool,
	resetNeeded: bool,
	// Written only by the owning thread; the learner reads them after the
	// step barrier.
	episodeIndex: u64,
	episodeReturn: f64,
	episodeLength: int,
	episodes, wins, losses, truncations: int,
	completedReturn: f64,
}

TrainerVectorPool :: struct {
	config:  TrainerConfig,
	agent:   ^TrainerAgent,
	envs:    []TrainerVectorEnv,
	threads: []^thread.Thread,
	contexts: []TrainerVectorThread,
	start, done: TrainerVectorBarrier,
	buffer:  rl.BatchedRolloutBuffer,
	returns: rl.BatchedRolloutReturnScratch,
	stop:    bool,
}

TrainerVectorThread :: struct {
	pool:           ^TrainerVectorPool,
	index:          int,
	runtimeContext: runtime.Context,
}

// The learner builds every input for the coming round, so the parallel phase is
// pure simulation with no shared model access.
TrainerVectorPrepare :: proc(pool: ^TrainerVectorPool) -> bool {
	policy := nn.PPOAgentPolicy(pool.agent)
	value := nn.PPOAgentValue(pool.agent)
	state := nn.PPOAgentState(pool.agent)
	if policy == nil || value == nil || state == nil do return false
	for index in 0..<len(pool.envs) {
		env := &pool.envs[index]
		if env.resetNeeded {
			resetOk := false
			for _ in 0..<TRAIN_RESET_ATTEMPTS {
				env.episodeIndex += 1
				seed := TrainerVectorEpisodeSeed(pool.config, index, env.episodeIndex)
				if TrainingEnvironmentReset(&env.environment, seed) {
					resetOk = true
					break
				}
				fmt.eprintf("warning: environment %d could not generate seed=%d; trying the next episode seed\n",
					index, seed)
			}
			if !resetOk {
				fmt.eprintf("error: environment %d failed to reset after %d attempts\n",
					index, TRAIN_RESET_ATTEMPTS)
				return false
			}
			env.resetNeeded = false
			opponent := TrainingPrimaryOpponent(&env.environment, TRAIN_KINGDOM)
			game.RLObserve(env.environment.world, TRAIN_KINGDOM, opponent,
				&env.observation, env.environment.maxTicks)
			game.RLLegalActions(env.environment.world, TRAIN_KINGDOM, opponent, &env.legal)
		} else {
			env.observation = env.nextObservation
			env.legal = env.nextLegal
		}
		action, logProbability, actionOk := nn.SequentialPolicyAction(
			policy, env.observation[:], env.legal[:], .Stochastic, &state.policyRandomState)
		if !actionOk {
			fmt.eprintf("error: selecting an action for environment %d failed\n", index)
			return false
		}
		currentValue, valueOk := nn.SequentialPredictScalar(value, env.observation[:])
		if !valueOk {
			fmt.eprintf("error: predicting the value for environment %d failed\n", index)
			return false
		}
		env.action, env.logProbability, env.value = action, logProbability, currentValue
	}
	return true
}

TrainerVectorStep :: proc(pool: ^TrainerVectorPool, index: int) {
	env := &pool.envs[index]
	reward, terminated, truncated := TrainingStep(&env.environment, env.action, TRAIN_KINGDOM)
	env.reward, env.terminated, env.truncated = reward, terminated, truncated
	env.episodeReturn += f64(reward)
	env.episodeLength += 1
	if terminated || truncated {
		env.episodes += 1
		if terminated {
			if TrainingAliveCount(&env.environment) == 1 &&
				env.environment.world.kingdomUsed[TRAIN_KINGDOM] {
				env.wins += 1
			} else {
				env.losses += 1
			}
		} else {
			env.truncations += 1
		}
		env.completedReturn += env.episodeReturn
		env.episodeReturn, env.episodeLength = 0, 0
		env.resetNeeded = true
		return
	}
	w := env.environment.world
	opponent := TrainingPrimaryOpponent(&env.environment, TRAIN_KINGDOM)
	game.RLObserve(w, TRAIN_KINGDOM, opponent, &env.nextObservation, env.environment.maxTicks)
	game.RLLegalActions(w, TRAIN_KINGDOM, opponent, &env.nextLegal)
}

TrainerVectorWorkerLoop :: proc(t: ^thread.Thread) {
	threadCtx := cast(^TrainerVectorThread)t.data
	context = threadCtx.runtimeContext
	// Slot 0 belongs to the learner thread that also owns environment 0.
	game.ParallelWorkerBind(threadCtx.index+1)
	pool := threadCtx.pool
	for {
		TrainerVectorBarrierAwait(&pool.start)
		if pool.stop do break
		TrainerVectorStep(pool, threadCtx.index)
		TrainerVectorBarrierAwait(&pool.done)
	}
}

TrainerVectorEpisodeSeed :: proc(config: TrainerConfig, envIndex: int, episodeIndex: u64) -> u64 {
	mixed := u64(envIndex+1)*0x9E3779B97F4A7C15 ~ episodeIndex*0xBF58476D1CE4E5B9
	seed := config.seed ~ mixed
	if seed == 0 do seed = 0xD1B54A32D192ED03
	return seed
}

TrainerVectorAppend :: proc(pool: ^TrainerVectorPool) -> bool {
	value := nn.PPOAgentValue(pool.agent)
	if value == nil do return false
	for index in 0..<len(pool.envs) {
		env := &pool.envs[index]
		nextValue: f32
		if !env.terminated {
			prediction, ok := nn.SequentialPredictScalar(value, env.nextObservation[:])
			if !ok {
				fmt.eprintf("error: predicting the next value for environment %d failed\n", index)
				return false
			}
			nextValue = prediction
		}
		if !rl.BatchedRolloutBufferAppend(&pool.buffer, index, rl.RolloutTransition{
			observation = env.observation[:],
			action = env.action,
			reward = env.reward,
			value = env.value,
			nextValue = nextValue,
			oldLogProbability = env.logProbability,
			legalActions = env.legal[:],
			terminated = env.terminated,
			truncated = env.truncated,
		}) {
			fmt.eprintf("error: recording the transition for environment %d failed\n", index)
			return false
		}
	}
	return true
}

TrainerVectorStorageDestroy :: proc(buffer: ^rl.BatchedRolloutBuffer) {
	storage := buffer.rollout.storage
	delete(storage.observations)
	delete(storage.actions)
	delete(storage.rewards)
	delete(storage.values)
	delete(storage.nextValues)
	delete(storage.oldLogProbabilities)
	delete(storage.legalActions)
	delete(storage.terminated)
	delete(storage.truncated)
	delete(storage.advantages)
	delete(storage.returns)
	delete(buffer.environmentIndices)
	buffer^ = {}
}

TrainerVectorStorageInit :: proc(pool: ^TrainerVectorPool, envCount, capacity: int) -> bool {
	storage := rl.RolloutStorage {
		observations = make([]f32, capacity*TRAIN_OBSERVATION_WIDTH),
		actions = make([]int, capacity),
		rewards = make([]f32, capacity),
		values = make([]f32, capacity),
		nextValues = make([]f32, capacity),
		oldLogProbabilities = make([]f64, capacity),
		legalActions = make([]bool, capacity*TRAIN_ACTION_COUNT),
		terminated = make([]bool, capacity),
		truncated = make([]bool, capacity),
		advantages = make([]f32, capacity),
		returns = make([]f32, capacity),
	}
	indices := make([]int, capacity)
	ok := rl.BatchedRolloutBufferInit(&pool.buffer, rl.BatchedRolloutStorage{
		transitions = storage,
		environmentIndices = indices,
	}, capacity, envCount, TRAIN_OBSERVATION_WIDTH, TRAIN_ACTION_COUNT)
	if !ok do return false
	pool.returns = rl.BatchedRolloutReturnScratch{
		followingValues = make([]f64, envCount),
		hasFollowing = make([]bool, envCount),
	}
	return true
}

// Runs the whole training loop for config.envs > 1. The caller owns the agent
// and has already restored any checkpoint.
TrainerVectorCollect :: proc(config: TrainerConfig, agent: ^TrainerAgent) -> (status: int) {
	envCount := clamp(config.envs, 2, TRAIN_VECTOR_ENVS_MAX)
	pool := new(TrainerVectorPool)
	if pool == nil do return 1
	pool^ = TrainerVectorPool{config = config, agent = agent}
	defer {
		TrainerVectorStorageDestroy(&pool.buffer)
		delete(pool.returns.followingValues)
		delete(pool.returns.hasFollowing)
		delete(pool.envs)
		delete(pool.threads)
		delete(pool.contexts)
		free(pool)
	}
	pool.envs = make([]TrainerVectorEnv, envCount)
	pool.threads = make([]^thread.Thread, envCount-1)
	pool.contexts = make([]TrainerVectorThread, envCount-1)
	TrainerVectorBarrierInit(&pool.start, envCount)
	TrainerVectorBarrierInit(&pool.done, envCount)
	if !TrainerVectorStorageInit(pool, envCount, config.rollout) {
		fmt.eprintln("error: allocating the batched rollout failed")
		return 1
	}
	defer {
		// Workers are joined before any world is released: TrainingEnvironmentDeinit
		// tears down the process-global A* scratch that every thread shares.
		for threadPtr in pool.threads {
			if threadPtr != nil do thread.join(threadPtr)
		}
		for index in 0..<envCount do TrainingEnvironmentDeinit(&pool.envs[index].environment)
	}
	// Every world is created on this thread before any worker touches one.
	for index in 0..<envCount {
		env := &pool.envs[index]
		seed := TrainerVectorEpisodeSeed(config, index, 0)
		// A mixed curriculum keeps the advanced-action signal from developed
		// worlds while the other worlds train from the real, undeveloped start.
		developed := config.developedStart || index*100 < envCount*config.startMix
		// A free-for-all world is much harder than a duel, so only the requested
		// share of worlds grows extra scripted kingdoms.
		kingdoms := TRAIN_KINGDOM_COUNT
		if config.kingdoms > TRAIN_KINGDOM_COUNT && index*100 < envCount*config.multiMix {
			kingdoms = config.kingdoms
		}
		if !TrainingEnvironmentInit(&env.environment, seed, config.mapSize, config.maxTicks,
			config.profile, developed, kingdoms, config.leaguePolicy) {
			fmt.eprintf("error: environment %d initialization failed (seed=%d, map-size=%d, max-ticks=%d)\n",
				index, seed, config.mapSize, config.maxTicks)
			return 1
		}
		opponent := TrainingPrimaryOpponent(&env.environment, TRAIN_KINGDOM)
		game.RLObserve(env.environment.world, TRAIN_KINGDOM, opponent,
			&env.observation, env.environment.maxTicks)
		game.RLLegalActions(env.environment.world, TRAIN_KINGDOM, opponent, &env.legal)
		// The first prepare consumes the "next" slot; seed it with the initial state.
		env.nextObservation = env.observation
		env.nextLegal = env.legal
	}
	game.ParallelWorkerBind(0)
	for index in 0..<(envCount-1) {
		pool.contexts[index] = TrainerVectorThread{pool = pool, index = index+1, runtimeContext = context}
		threadPtr := thread.create(TrainerVectorWorkerLoop)
		if threadPtr == nil {
			fmt.eprintln("error: creating a collector thread failed")
			return 1
		}
		threadPtr.data = &pool.contexts[index]
		pool.threads[index] = threadPtr
		thread.start(threadPtr)
	}
	defer {
		pool.stop = true
		TrainerVectorBarrierAwait(&pool.start)
	}

	fmt.printf("Training: updates=%d rollout=%d envs=%d start-mix=%d kingdoms=%d multi-mix=%d max-ticks=%d map-size=%d seed=%d profile=%s developed-start=%v league=%q steps-limit=%d\n",
		config.updates, config.rollout, envCount, config.startMix, config.kingdoms, config.multiMix,
		config.maxTicks, config.mapSize, config.seed, config.profile.name, config.developedStart,
		config.leaguePolicy, config.maxSteps)

	transitions: u64
	fits := 0
	for update in 1..=config.updates {
		beforeEpisodes, beforeWins, beforeLosses, beforeTruncations: int
		beforeReturn: f64
		for index in 0..<envCount {
			env := &pool.envs[index]
			beforeEpisodes += env.episodes
			beforeWins += env.wins
			beforeLosses += env.losses
			beforeTruncations += env.truncations
			beforeReturn += env.completedReturn
		}
		capacity := pool.buffer.rollout.capacity
		for pool.buffer.rollout.count+envCount <= capacity {
			if config.maxSteps != 0 && transitions+u64(envCount) > config.maxSteps do break
			if !TrainerVectorPrepare(pool) do return 1
			TrainerVectorBarrierAwait(&pool.start)
			TrainerVectorStep(pool, 0)
			TrainerVectorBarrierAwait(&pool.done)
			if !TrainerVectorAppend(pool) do return 1
			transitions += u64(envCount)
		}
		if pool.buffer.rollout.count == 0 do break
		samples := pool.buffer.rollout.count
		if samples == 1 {
			fmt.eprintln("warning: a one-transition rollout has zero normalized advantage; its policy update comes only from entropy")
		}
		view, viewOk := rl.BatchedRolloutBufferTrainingView(&pool.buffer)
		if !viewOk {
			fmt.eprintln("error: the batched rollout is invalid")
			return 1
		}
		if !rl.BatchedRolloutComputeGAE(&pool.buffer, agent.gamma, agent.lambda, pool.returns) {
			fmt.eprintln("error: computing per-environment advantages failed")
			return 1
		}
		if agent.normalizeAdvantages && !rl.RolloutNormalizeAdvantages(view) {
			fmt.eprintln("error: normalizing advantages failed")
			return 1
		}
		if recordError := nn.PPOTrainingContextRecordRollout(&agent.trainer); recordError != .None {
			fmt.eprintf("error: recording the rollout failed: %v\n", recordError)
			return 1
		}
		stats, trainError := nn.PPOTrainingContextFit(&agent.trainer, view)
		if trainError != .None {
			fmt.eprintf("error: PPO fit %d failed after %d transitions: %v; some minibatches may have committed\n",
				update, transitions, trainError)
			return 1
		}
		if !rl.BatchedRolloutBufferReset(&pool.buffer) {
			fmt.eprintln("error: resetting the batched rollout failed")
			return 1
		}
		afterEpisodes, afterWins, afterLosses, afterTruncations: int
		afterReturn: f64
		episodeLength := 0
		for index in 0..<envCount {
			env := &pool.envs[index]
			afterEpisodes += env.episodes
			afterWins += env.wins
			afterLosses += env.losses
			afterTruncations += env.truncations
			afterReturn += env.completedReturn
			episodeLength += env.episodeLength
		}
		completed := afterEpisodes-beforeEpisodes
		wins := afterWins-beforeWins
		losses := afterLosses-beforeLosses
		terminals := wins+losses
		truncations := afterTruncations-beforeTruncations
		completedReturn := afterReturn-beforeReturn
		fits += 1
		fmt.printf("Fit %d/%d: samples=%d transitions=%d minibatches=%d policy=%.5f value=%.5f entropy=%.5f KL=%.5f EV=%.5f episodes=%d terminated=%d truncated=%d",
			update, config.updates, samples, transitions, stats.updates, stats.policyLoss, stats.valueLoss,
			stats.entropy, stats.approximateKL, stats.explainedVariance, completed, terminals, truncations)
		if completed > 0 do fmt.printf(" wins=%d losses=%d win-rate=%.2f", wins, losses, f64(wins)/f64(completed))
		if completed > 0 do fmt.printf(" mean-episode-return=%.5f", completedReturn/f64(completed))
		fmt.printf(" ongoing-episode-steps=%d\n", episodeLength)
		if config.maxSteps != 0 && transitions >= config.maxSteps do break
	}
	if fits == 0 {
		fmt.eprintln("error: no rollout was trained; no files were written")
		return 1
	}
	if !TrainerSavePolicy(agent, config.policyPath) do return 1
	if config.checkpointPath != "" && !TrainerSaveCheckpoint(agent, config.checkpointPath) do return 1
	return 0
}

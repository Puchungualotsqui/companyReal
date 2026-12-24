package train

import "core:fmt"
import "core:os"
import "core:strings"
import nn "../../poseidon/nn"
import game "../.."
import d32 "../../d32"


TRAIN_HIDDEN_WIDTH :: game.RL_HIDDEN_WIDTH
TRAIN_BATCH_CAPACITY :: game.RL_MODEL_BATCH_CAPACITY
TRAIN_MODEL_WIDTH :: game.RL_MODEL_WIDTH
TRAIN_OBSERVATION_WIDTH :: game.RL_OBSERVATION_WIDTH
TRAIN_ACTION_COUNT :: game.RL_ACTION_COUNT
TrainingAction :: game.RLAction
TrainingProfile :: game.RLProfile
TRAINING_PROFILES :: game.RL_PROFILES
TRAIN_CHECKPOINT_LIMIT :: 16 * 1024 * 1024
TRAIN_POLICY_LIMIT :: 64 * 1024 * 1024

TrainerAgent :: nn.PPOAgent(3, TRAIN_MODEL_WIDTH, TRAIN_BATCH_CAPACITY, 3, TRAIN_MODEL_WIDTH, TRAIN_BATCH_CAPACITY)
TrainerRuntime :: nn.PolicyRuntime(3, TRAIN_MODEL_WIDTH, TRAIN_BATCH_CAPACITY)

TrainerConfig :: struct {
	updates:    int,
	rollout:    int,
	maxTicks:   int,
	mapSize:    int,
	maxSteps:   u64, // Zero means no additional step limit.
	seed:       u64,
	policyPath: string,
	checkpointPath: string,
	resumePath: string,
	profile: TrainingProfile,
	evalMode: bool,
	evalEpisodes: int,
	duelMode: bool,
	opponentPolicyPath: string,
	benchmarkMode: bool,
	benchmarkDir: string,
	developedStart: bool,
	kingdoms: int, // Maximum kingdoms per match; the learner always holds kingdom 0.
	multiMix: int, // Percent of worlds that use the full --kingdoms count.
	leaguePolicy: string, // Optional policy driving kingdom 1 instead of the scripted AI.
	envs: int, // Parallel collection worlds; 1 keeps the single-world loop.
	startMix: int, // Percent of worlds that start developed; 0 means none.
	traceEvery: int, // Print a world snapshot every N ticks during --eval; 0 disables.
	cloneMode: bool, // Behavior-clone the scripted capital instead of training PPO.
	cloneEpisodes: int, // Scripted episodes collected for --clone.
	cloneEpochs: int, // Supervised epochs fitted for --clone.
	cloneMix: int, // Percent of --clone episodes that use the developed start.
}

TrainerUsage :: proc() {
	fmt.println(`Usage: odin run cmd/train -- [options]

  --updates N       Maximum PPO fits (1..100000; default 1)
  --rollout N       Transitions per fit (1..65536; default 8)
  --envs N          Worlds stepped in parallel while training (1..33; default 1)
  --start-mix N     Percent of those worlds started developed (0..100; needs --envs > 1)
  --kingdoms N      Maximum kingdoms per match, 2..4 (default 2); kingdom 0 is the
                    learner and every other kingdom is run by the scripted AI
  --multi-mix N     Percent of worlds that use the full --kingdoms count, the rest
                    stay at two kingdoms (0..100; needs --kingdoms > 2 and --envs > 1)
  --league-policy PATH  Train against this policy in kingdom 1 instead of the
                    scripted AI (training only)
  --max-ticks N     Episode time limit in simulation ticks (1..1000000; default 128)
  --map-size N      Square map dimension (64..1024; default 128)
  --seed N          Unsigned decimal world and learner seed (default 1)
  --steps N         Maximum transitions this run (1..1000000000; default unlimited)
  --policy PATH     Policy export path (default training.policy)
  --checkpoint PATH Write a resumable PPO checkpoint after training
  --resume PATH     Restore a PPO checkpoint before training
  --profile NAME    Reward/learner preset: balanced, aggressive, economic, defensive
                    (default balanced)
  --eval            Evaluate --policy instead of training
  --eval-episodes N Episodes per evaluation run (1..100000; default 10)
  --duel            Run a two-policy headless duel instead of training
  --opponent-policy PATH Second policy for --duel
	  --benchmark       Evaluate every .policy in --benchmark-dir plus a scripted baseline
	  --benchmark-dir PATH Directory scanned by --benchmark (default models/release)
	  --trace N         Print a world snapshot every N ticks during --eval (0 disables; default 0)
	  --developed-start Start episodes with developed towns and all units unlocked
	  --clone           Behavior-clone the scripted capital into --policy/--checkpoint
	  --clone-episodes N Scripted episodes collected for --clone (default 32)
	  --clone-epochs N  Supervised epochs fitted for --clone (default 120)
	  --clone-mix N     Percent of --clone episodes started developed (default 0)
  -h, --help        Show this help

Options also accept --name=value. Paths are relative to the current directory.`)
}

TrainerParseUnsigned :: proc(text: string, limit: u64) -> (u64, bool) {
	if len(text) == 0 do return 0, false
	value: u64
	for character in text {
		if character < '0' || character > '9' do return 0, false
		digit := u64(character-'0')
		if digit > limit || value > (limit-digit)/10 do return 0, false
		value = value*10+digit
	}
	return value, true
}

TrainerAbsolutePath :: proc(path: string) -> (string, bool) {
	when ODIN_OS == .Windows {
		if len(path) >= 2 && path[1] == ':' && !os.is_absolute_path(path) {
			fmt.eprintf("error: drive-relative path is unsupported: %q\n", path)
			return "", false
		}
	}
	if os.is_absolute_path(path) {
		cleaned, err := os.clean_path(path, context.allocator)
		if err != nil {
			fmt.eprintf("error: cannot normalize path %q: %v\n", path, err)
			return "", false
		}
		return cleaned, true
	}
	workingDirectory, directoryError := os.get_working_directory(context.allocator)
	if directoryError != nil {
		fmt.eprintf("error: cannot determine working directory: %v\n", directoryError)
		return "", false
	}
	defer delete(workingDirectory)
	parts := [2]string{workingDirectory, path}
	absolute, joinError := os.join_path(parts[:], context.allocator)
	if joinError != nil {
		fmt.eprintf("error: cannot normalize path %q: %v\n", path, joinError)
		return "", false
	}
	return absolute, true
}

TrainerParseArgs :: proc(args: []string) -> (config: TrainerConfig, run, ok: bool) {
	config = {
		updates = 1, rollout = 8, maxTicks = 128, mapSize = 128,
		seed = 1, policyPath = "training.policy", profile = TRAINING_PROFILES[0],
		evalEpisodes = 10, benchmarkDir = "models/release", envs = 1, kingdoms = TRAIN_KINGDOM_COUNT,
		cloneEpisodes = 32, cloneEpochs = 120,
	}
	index := 0
	for index < len(args) {
		argument := args[index]
		if argument == "--help" || argument == "-h" {
			TrainerUsage()
			return config, false, true
		}
		if argument == "--eval" {
			config.evalMode = true
			index += 1
			continue
		}
		if argument == "--duel" {
			config.duelMode = true
			index += 1
			continue
		}
		if argument == "--benchmark" {
			config.benchmarkMode = true
			index += 1
			continue
		}
		if argument == "--developed-start" {
			config.developedStart = true
			index += 1
			continue
		}
		if argument == "--clone" {
			config.cloneMode = true
			index += 1
			continue
		}
		name := argument
		value: string
		separator := strings.index(argument, "=")
		if separator >= 0 {
			name, value = argument[:separator], argument[separator+1:]
		} else {
			if index+1 >= len(args) || strings.has_prefix(args[index+1], "--") {
				fmt.eprintf("error: option %q requires a value\n", argument)
				return config, false, false
			}
			index += 1
			value = args[index]
		}
		if len(value) == 0 {
			fmt.eprintf("error: option %q requires a nonempty value\n", name)
			return config, false, false
		}
		switch name {
		case "--updates", "--rollout", "--max-ticks", "--map-size", "--seed", "--steps", "--eval-episodes", "--envs", "--start-mix", "--kingdoms", "--multi-mix", "--trace", "--clone-episodes", "--clone-epochs", "--clone-mix":
			limit := max(u64)
			minimum: u64 = 1
			switch name {
			case "--updates":       limit = 100_000
			case "--rollout":       limit = 65_536
			case "--max-ticks":     limit = 1_000_000
			case "--map-size":      minimum, limit = 64, 1_024
			case "--seed":          minimum = 0
			case "--steps":         limit = 1_000_000_000
			case "--eval-episodes": limit = 100_000
			case "--envs":          limit = TRAIN_VECTOR_ENVS_MAX
			case "--start-mix", "--multi-mix": minimum, limit = 0, 100
			case "--kingdoms":      minimum, limit = TRAIN_KINGDOMS_MIN, TRAIN_KINGDOMS_MAX
			case "--trace":         minimum, limit = 0, 1_000_000
			case "--clone-episodes": limit = 100_000
			case "--clone-epochs":  limit = 100_000
			case "--clone-mix":     minimum, limit = 0, 100
			}
			number, valid := TrainerParseUnsigned(value, limit)
			if !valid || number < minimum {
				fmt.eprintf("error: %s must be a decimal integer in %d..%d, got %q\n", name, minimum, limit, value)
				return config, false, false
			}
			switch name {
			case "--updates":       config.updates = int(number)
			case "--rollout":       config.rollout = int(number)
			case "--max-ticks":     config.maxTicks = int(number)
			case "--map-size":      config.mapSize = int(number)
			case "--seed":          config.seed = number
			case "--steps":         config.maxSteps = number
			case "--eval-episodes": config.evalEpisodes = int(number)
			case "--envs":          config.envs = int(number)
			case "--start-mix":     config.startMix = int(number)
			case "--multi-mix":     config.multiMix = int(number)
			case "--kingdoms":      config.kingdoms = int(number)
			case "--trace":         config.traceEvery = int(number)
			case "--clone-episodes": config.cloneEpisodes = int(number)
			case "--clone-epochs":  config.cloneEpochs = int(number)
			case "--clone-mix":     config.cloneMix = int(number)
			}
		case "--policy":
			config.policyPath = value
		case "--checkpoint":
			config.checkpointPath = value
		case "--resume":
			config.resumePath = value
		case "--opponent-policy":
			config.opponentPolicyPath = value
		case "--benchmark-dir":
			config.benchmarkDir = value
		case "--league-policy":
			config.leaguePolicy = value
		case "--profile":
			profile, profileOk := game.RLProfileFind(value)
			if !profileOk {
				fmt.eprintf("error: unknown profile %q (choose balanced, aggressive, economic or defensive)\n", value)
				return config, false, false
			}
			config.profile = profile
		case:
			fmt.eprintf("error: unknown option %q\n", name)
			return config, false, false
		}
		index += 1
	}
	policyAbsolute, policyPathOk := TrainerAbsolutePath(config.policyPath)
	if !policyPathOk do return config, false, false
	defer delete(policyAbsolute)
	if config.duelMode && config.evalMode {
		fmt.eprintln("error: --duel and --eval are mutually exclusive")
		return config, false, false
	}
	if config.benchmarkMode && (config.duelMode || config.evalMode) {
		fmt.eprintln("error: --benchmark is mutually exclusive with --duel and --eval")
		return config, false, false
	}
	if config.cloneMode && (config.benchmarkMode || config.duelMode || config.evalMode) {
		fmt.eprintln("error: --clone is mutually exclusive with --benchmark, --duel and --eval")
		return config, false, false
	}
	if config.duelMode && config.opponentPolicyPath == "" {
		fmt.eprintln("error: --duel requires --opponent-policy")
		return config, false, false
	}
	if config.envs > 1 {
		if config.evalMode || config.duelMode || config.benchmarkMode {
			fmt.eprintln("error: --envs is only valid while training")
			return config, false, false
		}
		if config.envs > config.rollout {
			fmt.eprintln("error: --envs cannot exceed --rollout")
			return config, false, false
		}
	}
	if config.leaguePolicy != "" {
		if config.evalMode || config.duelMode || config.benchmarkMode {
			fmt.eprintln("error: --league-policy is only valid while training")
			return config, false, false
		}
		if config.kingdoms > TRAIN_KINGDOM_COUNT {
			fmt.eprintln("error: --league-policy supports two kingdoms; drop --kingdoms")
			return config, false, false
		}
	}
	if config.multiMix > 0 {
		if config.envs <= 1 {
			fmt.eprintln("error: --multi-mix needs --envs greater than 1")
			return config, false, false
		}
		if config.kingdoms <= TRAIN_KINGDOM_COUNT {
			fmt.eprintln("error: --multi-mix needs --kingdoms greater than 2")
			return config, false, false
		}
	}
	if config.startMix > 0 && config.envs <= 1 {
		fmt.eprintln("error: --start-mix needs --envs greater than 1")
		return config, false, false
	}
	for path in ([2]string{config.checkpointPath, config.resumePath}) {
		if path == "" do continue
		absolute, pathOk := TrainerAbsolutePath(path)
		if !pathOk do return config, false, false
		same := os.are_paths_identical(policyAbsolute, absolute)
		delete(absolute)
		if same {
			fmt.eprintln("error: policy output must differ from checkpoint and resume paths")
			return config, false, false
		}
	}
	return config, true, true
}

TrainerWriteFile :: proc(path: string, data: []u8) -> bool {
	if len(path) == 0 || len(path) > 32_000 {
		fmt.eprintln("error: invalid output path")
		return false
	}
	for character in path {
		if character == 0 {
			fmt.eprintln("error: output path contains a NUL")
			return false
		}
	}
	directory := "."
	lastSeparator := -1
	for _, index in path {
		if os.is_path_separator(path[index]) do lastSeparator = index
	}
	if lastSeparator >= 0 do directory = path[:lastSeparator+1]
	when ODIN_OS == .Windows {
		if lastSeparator < 0 && len(path) >= 2 && path[1] == ':' {
			fmt.eprintf("error: drive-relative output path is unsupported: %q\n", path)
			return false
		}
	}
	file, createError := os.create_temp_file(directory, ".train-ppo-*")
	if createError != nil {
		fmt.eprintf("error: cannot create temporary file for %q: %v\n", path, createError)
		return false
	}
	nameBuffer: [32768]u8
	name := os.name(file)
	if len(name) > len(nameBuffer) {
		_ = os.remove(name)
		_ = os.close(file)
		fmt.eprintf("error: temporary path for %q is too long\n", path)
		return false
	}
	copy(nameBuffer[:], name)
	temporaryPath := string(nameBuffer[:len(name)])
	renamed := false
	defer if !renamed { _ = os.remove(temporaryPath) }
	written, writeError := os.write(file, data)
	syncError: os.Error
	if writeError == nil && written == len(data) do syncError = os.sync(file)
	closeError := os.close(file)
	if writeError != nil || written != len(data) || syncError != nil || closeError != nil {
		fmt.eprintf("error: writing %q failed (written=%d/%d, write=%v, sync=%v, close=%v)\n",
			path, written, len(data), writeError, syncError, closeError)
		return false
	}
	if renameError := os.rename(temporaryPath, path); renameError != nil {
		fmt.eprintf("error: replacing %q failed: %v\n", path, renameError)
		return false
	}
	renamed = true
	return true
}

TrainerSavePolicy :: proc(agent: ^TrainerAgent, path: string) -> bool {
	outputSize, scratchSize, measureError := nn.PPOAgentPolicyExportMeasure(agent)
	if measureError != .None {
		fmt.eprintf("error: measuring policy export failed: %v\n", measureError)
		return false
	}
	output, outputError := make([]u8, outputSize)
	if outputError != nil {
		fmt.eprintf("error: allocating policy export failed: %v\n", outputError)
		return false
	}
	defer delete(output)
	scratch, scratchError := make([]u8, scratchSize)
	if scratchError != nil {
		fmt.eprintf("error: allocating policy scratch failed: %v\n", scratchError)
		return false
	}
	defer delete(scratch)
	size, exportError := nn.PPOAgentPolicyExportWrite(agent, output, scratch)
	if exportError != .None {
		fmt.eprintf("error: exporting policy failed: %v\n", exportError)
		return false
	}
	if !TrainerWriteFile(path, output[:size]) do return false
	fmt.printf("Policy: %s (%d bytes)\n", path, size)
	return true
}

TrainerSaveCheckpoint :: proc(agent: ^TrainerAgent, path: string) -> bool {
	sizes, measureError := nn.PPOAgentCheckpointMeasure(agent)
	if measureError != .None {
		fmt.eprintf("error: measuring PPO checkpoint failed: %v\n", measureError)
		return false
	}
	output, outputError := make([]u8, sizes.output)
	if outputError != nil {
		fmt.eprintf("error: allocating checkpoint failed: %v\n", outputError)
		return false
	}
	defer delete(output)
	policyScratch, policyError := make([]u8, sizes.policyScratch)
	if policyError != nil {
		fmt.eprintf("error: allocating checkpoint policy scratch failed: %v\n", policyError)
		return false
	}
	defer delete(policyScratch)
	valueScratch, valueError := make([]u8, sizes.valueScratch)
	if valueError != nil {
		fmt.eprintf("error: allocating checkpoint value scratch failed: %v\n", valueError)
		return false
	}
	defer delete(valueScratch)
	size, writeError := nn.PPOAgentCheckpointWrite(agent, output, policyScratch, valueScratch)
	if writeError != .None {
		fmt.eprintf("error: serializing PPO checkpoint failed: %v\n", writeError)
		return false
	}
	if !TrainerWriteFile(path, output[:size]) do return false
	fmt.printf("Checkpoint: %s (%d bytes)\n", path, size)
	return true
}

TrainerLoadCheckpoint :: proc(agent: ^TrainerAgent, path: string) -> bool {
	file, openError := os.open(path)
	if openError != nil {
		fmt.eprintf("error: cannot open checkpoint %q: %v\n", path, openError)
		return false
	}
	defer if file != nil { _ = os.close(file) }
	fileSize, sizeError := os.file_size(file)
	if sizeError != nil || fileSize <= 0 || fileSize > TRAIN_CHECKPOINT_LIMIT {
		fmt.eprintf("error: checkpoint %q has invalid size %d (limit %d): %v\n", path, fileSize, TRAIN_CHECKPOINT_LIMIT, sizeError)
		return false
	}
	bytes, allocationError := make([]u8, int(fileSize))
	if allocationError != nil {
		fmt.eprintf("error: allocating checkpoint input failed: %v\n", allocationError)
		return false
	}
	defer delete(bytes)
	count, readError := os.read_full(file, bytes)
	if readError != nil || count != len(bytes) {
		fmt.eprintf("error: reading checkpoint %q failed (%d/%d bytes): %v\n", path, count, len(bytes), readError)
		return false
	}
	probe: [1]u8
	extra, endError := os.read(file, probe[:])
	if extra != 0 || endError != .EOF {
		fmt.eprintf("error: checkpoint %q changed while being read or could not be read to EOF: %v\n", path, endError)
		return false
	}
	closeError := os.close(file)
	file = nil
	if closeError != nil {
		fmt.eprintf("error: closing checkpoint %q failed: %v\n", path, closeError)
		return false
	}
	readCheckpointError := nn.PPOAgentCheckpointRead(agent, bytes)
	if readCheckpointError != .None {
		fmt.eprintf("error: checkpoint %q is invalid or incompatible with this trainer: %v\n", path, readCheckpointError)
		return false
	}
	fmt.printf("Resumed learner from %s; starting a fresh environment\n", path)
	return true
}

TrainerReadFile :: proc(path: string, limit: int) -> (bytes: []u8, ok: bool) {
	file, openError := os.open(path)
	if openError != nil {
		fmt.eprintf("error: cannot open %q: %v\n", path, openError)
		return nil, false
	}
	defer if file != nil { _ = os.close(file) }
	fileSize, sizeError := os.file_size(file)
	if sizeError != nil || fileSize <= 0 || fileSize > i64(limit) {
		fmt.eprintf("error: %q has invalid size %d (limit %d): %v\n", path, fileSize, limit, sizeError)
		return nil, false
	}
	data, allocationError := make([]u8, int(fileSize))
	if allocationError != nil {
		fmt.eprintf("error: allocating input for %q failed: %v\n", path, allocationError)
		return nil, false
	}
	count, readError := os.read_full(file, data)
	if readError != nil || count != len(data) {
		delete(data)
		fmt.eprintf("error: reading %q failed (%d/%d bytes): %v\n", path, count, len(data), readError)
		return nil, false
	}
	probe: [1]u8
	extra, endError := os.read(file, probe[:])
	if extra != 0 || endError != .EOF {
		delete(data)
		fmt.eprintf("error: %q changed while being read or could not be read to EOF: %v\n", path, endError)
		return nil, false
	}
	closeError := os.close(file)
	file = nil
	if closeError != nil {
		delete(data)
		fmt.eprintf("error: closing %q failed: %v\n", path, closeError)
		return nil, false
	}
	return data, true
}

TrainerEvalStats :: struct {
	episodes, wins, losses, truncations: int,
	totalReturn: f64,
	totalSteps: int,
	actionCounts: [TRAIN_ACTION_COUNT]int,
}

TrainerPrintEvalSummary :: proc(stats: ^TrainerEvalStats) {
	if stats.episodes > 0 {
		episodes := f64(stats.episodes)
		fmt.printf("Summary: win-rate=%.2f loss-rate=%.2f truncated-rate=%.2f mean-return=%.5f mean-steps=%.1f\n",
			f64(stats.wins)/episodes, f64(stats.losses)/episodes, f64(stats.truncations)/episodes,
			stats.totalReturn/episodes, f64(stats.totalSteps)/episodes)
	}
	fmt.printf("Actions:")
	for count, index in stats.actionCounts {
		if count == 0 do continue
		fmt.printf(" %v=%d", TrainingAction(index), count)
	}
	fmt.println()
}

// Compact world snapshot for --trace: one line per living kingdom every N ticks,
// so a learned match can be compared directly against a scripted one.
TrainerTraceWorld :: proc(w: ^game.World, tick: int) {
	fmt.printf("  trace tick=%d\n", tick)
	for kingdom in 0..<game.KINGDOMS_CAPACITY {
		if !w.kingdomUsed[kingdom] do continue
		towns := game.KingdomTownCount(w, kingdom)
		counts: [game.UnitKind]int
		for slot in 0..<w.unitHighWater {
			if !w.unitUsed[slot] || w.units.type[slot] == nil do continue
			if w.units.kingdome[slot] != kingdom do continue
			counts[game.UnitKindOf(w.units.type[slot])] += 1
		}
		town := &w.kingdoms[kingdom].towns[w.kingdoms[kingdom].capitalSlot]
		walls, bridges, works, techs := 0, 0, 0, 0
		for tech in game.CrownTech {
			if tech in w.kingdoms[kingdom].techs do techs += 1
		}
		for townSlot in 0..<game.TOWN_CAPACITY {
			if !w.kingdoms[kingdom].townUsed[townSlot] do continue
			held := &w.kingdoms[kingdom].towns[townSlot]
			walls += held.buildingCounts[.Wall]
			bridges += held.buildingCounts[.Bridge]
			works += held.buildingCounts[.Watchtower]+held.buildingCounts[.Cannon]+
				held.buildingCounts[.GiantMortar]+held.buildingCounts[.FireworksGuild]+
				held.buildingCounts[.StarfallSpire]
		}
		hallHealth := 100
		if hall := game.TownHallSlot(w, kingdom, w.kingdoms[kingdom].capitalSlot); hall >= 0 {
			if maximum := d32.ToInt(game.BuildingMaxHealth(w, hall)); maximum > 0 {
				hallHealth = int(d32.ToInt(w.buildings.health[hall]))*100/int(maximum)
			}
		}
		wars := 0
		for other in 0..<game.KINGDOMS_CAPACITY {
			if other != kingdom && w.kingdomUsed[other] && game.KingdomAtWar(w, kingdom, other) do wars += 1
		}
		fmt.printf(
			"    k%d towns=%d pop=%d wood=%d food=%d%% water=%d%% homes=%d fields=%d era=%d "+
			"mil=%d/%d hall=%d%% walls=%d bridges=%d works=%d insight=%d techs=%d wars=%d",
			kingdom, towns, town.citizens, d32.ToInt(town.wood),
			d32.ToInt(d32.Mul(town.foodShortage, d32.FromInt(100))),
			d32.ToInt(d32.Mul(town.waterShortage, d32.FromInt(100))),
			town.homes, town.farmlands, game.TownEra(w, kingdom, w.kingdoms[kingdom].capitalSlot),
			town.milestonesChosen, town.milestonesEarned, hallHealth, walls, bridges, works,
			game.KingdomInsight(w, kingdom), techs, wars,
		)
		for kind in game.UnitKind {
			if counts[kind] > 0 do fmt.printf(" %v=%d", kind, counts[kind])
		}
		fmt.println()
	}
}

// Accepted-command breakdown per kingdom, so a policy match shows whether it
// built an economy or only converted and cancelled units.
TrainerTraceTallies :: proc(w: ^game.World) {
	for kingdom in 0..<game.KINGDOMS_CAPACITY {
		tally := &w.commandTally[kingdom]
		if tally.conversions+tally.removals+tally.builds+tally.orders+tally.research+
			tally.wars+tally.peaces+tally.attacks == 0 {
			continue
		}
		fmt.printf(
			"  tally k%d: conv=%d removals=%d found=%d milestones=%d wars=%d peaces=%d "+
			"attacks=%d stops=%d builds=%d orders=%d research=%d\n",
			kingdom, tally.conversions, tally.removals, tally.founded, tally.milestones,
			tally.wars, tally.peaces, tally.attacks, tally.stopAttacks+tally.stopDefends,
			tally.builds, tally.orders, tally.research,
		)
		fmt.printf("    train:")
		for kind in game.UnitKind {
			if tally.trainTargets[kind] > 0 do fmt.printf(" %v=%d", kind, tally.trainTargets[kind])
		}
		fmt.printf(" | recall:")
		for kind in game.UnitKind {
			if tally.recallSources[kind] > 0 do fmt.printf(" %v=%d", kind, tally.recallSources[kind])
		}
		fmt.println()
		fmt.printf("    build:")
		for kind in game.BuildingKind {
			if tally.buildsByKind[kind] > 0 do fmt.printf(" %v=%d", kind, tally.buildsByKind[kind])
		}
		fmt.printf(" | orders:")
		for kind in game.OrderKind {
			if tally.ordersByKind[kind] > 0 do fmt.printf(" %v=%d", kind, tally.ordersByKind[kind])
		}
		fmt.printf(" | research:")
		for branch in game.CrownBranch {
			if tally.researchBranches[branch] > 0 do fmt.printf(" %v=%d", branch, tally.researchBranches[branch])
		}
		fmt.println()
	}
}

// Runs seeded episodes against the scripted opponent. With a runtime, kingdom 0
// is policy-driven; without one both kingdoms are scripted, which is the
// benchmark baseline. Evaluation is greedy and uses fresh worlds per episode.
TrainerEvaluateEpisodes :: proc(config: TrainerConfig, environment: ^TrainingEnvironment, runtime: ^TrainerRuntime, stats: ^TrainerEvalStats, verbose: bool) -> (ok: bool) {
	ok = true
	stats^ = {}
	for episode in 0..<config.evalEpisodes {
		if episode > 0 {
			episodeSeed := config.seed ~ u64(episode)
			if !TrainingEnvironmentReset(environment, episodeSeed) {
				fmt.eprintf("error: resetting environment for episode %d (seed=%d) failed\n", episode+1, episodeSeed)
				return false
			}
		}
		if runtime == nil {
			TrainingScriptedStart(environment)
		} else if !nn.PolicyRuntimeResetEpisode(runtime) {
			fmt.eprintf("error: resetting policy runtime for episode %d failed\n", episode+1)
			return false
		}
		episodeReturn: f64
		episodeSteps := 0
		nextTrace := config.traceEvery
		if config.traceEvery > 0 && verbose {
			TrainerTraceWorld(environment.world, int(game.WorldCurrentTick(environment.world)))
		}
		terminated, truncated := false, false
		for !terminated && !truncated {
			if runtime == nil {
				reward, stepTerminated, stepTruncated := TrainingScriptedStep(environment)
				episodeReturn += f64(reward)
				episodeSteps += 1
				terminated, truncated = stepTerminated, stepTruncated
				if config.traceEvery > 0 && verbose {
					for int(game.WorldCurrentTick(environment.world)) >= nextTrace {
						TrainerTraceWorld(environment.world, nextTrace)
						nextTrace += config.traceEvery
					}
				}
				continue
			}
			observation: [TRAIN_OBSERVATION_WIDTH]f32
			legal: [TRAIN_ACTION_COUNT]bool
			opponent := TrainingPrimaryOpponent(environment, TRAIN_KINGDOM)
			game.RLObserve(environment.world, TRAIN_KINGDOM, opponent, &observation)
			game.RLLegalActions(environment.world, TRAIN_KINGDOM, opponent, &legal)
			action, _, actionError := nn.PolicyRuntimeAction(runtime, observation[:], legal[:], .Greedy)
			if actionError != .None {
				fmt.eprintf("error: action selection failed in episode %d at tick %d: %v\n",
					episode+1, game.WorldCurrentTick(environment.world), actionError)
				return false
			}
			reward, stepTerminated, stepTruncated := TrainingStep(environment, action, TRAIN_KINGDOM)
			episodeReturn += f64(reward)
			episodeSteps += 1
			stats.actionCounts[action] += 1
			terminated, truncated = stepTerminated, stepTruncated
			if config.traceEvery > 0 && verbose {
				for int(game.WorldCurrentTick(environment.world)) >= nextTrace {
					TrainerTraceWorld(environment.world, nextTrace)
					nextTrace += config.traceEvery
				}
			}
		}
		stats.episodes += 1
		outcome := "truncated"
		if terminated {
			if TrainingAliveCount(environment) == 1 &&
				environment.world.kingdomUsed[TRAIN_KINGDOM] {
				outcome = "win"
				stats.wins += 1
			} else {
				outcome = "loss"
				stats.losses += 1
			}
		} else if truncated {
			stats.truncations += 1
		}
		stats.totalReturn += episodeReturn
		stats.totalSteps += episodeSteps
		if verbose {
			fmt.printf("Episode %d/%d: outcome=%s return=%.5f steps=%d tick=%d\n",
				episode+1, config.evalEpisodes, outcome, episodeReturn, episodeSteps,
				game.WorldCurrentTick(environment.world))
			if config.traceEvery > 0 {
				TrainerTraceWorld(environment.world, int(game.WorldCurrentTick(environment.world)))
				TrainerTraceTallies(environment.world)
			}
		}
	}
	return
}

// Loads an inference-only policy through PolicyRuntime, the same facade the game
// controller uses.
TrainerEvaluatePolicy :: proc(config: TrainerConfig, policyPath: string, stats: ^TrainerEvalStats, verbose: bool) -> (ok: bool) {
	ok = true
	bytes, readOk := TrainerReadFile(policyPath, TRAIN_POLICY_LIMIT)
	if !readOk do return false
	defer delete(bytes)

	runtime: TrainerRuntime
	options := nn.PolicyRuntimeOptionsDefault(TRAIN_OBSERVATION_WIDTH)
	options.randomSeed = config.seed ~ u64(0x9e3779b97f4a7c15)
	if options.randomSeed == 0 do options.randomSeed = 1
	runtimeError := nn.PolicyRuntimeInit(&runtime, bytes, options)
	if runtimeError != .None {
		fmt.eprintf("error: loading policy %q failed: %v\n", policyPath, runtimeError)
		return false
	}
	defer {
		if destroyError := nn.PolicyRuntimeDestroy(&runtime); destroyError != .None {
			fmt.eprintf("error: destroying policy runtime %q failed: %v\n", policyPath, destroyError)
			ok = false
		}
	}
	if nn.PolicyRuntimeActionCount(&runtime) != TRAIN_ACTION_COUNT {
		fmt.eprintf("error: policy %q has %d actions, expected %d\n",
			policyPath, nn.PolicyRuntimeActionCount(&runtime), TRAIN_ACTION_COUNT)
		return false
	}

	environment: TrainingEnvironment
	if !TrainingEnvironmentInit(&environment, config.seed, config.mapSize, config.maxTicks, config.profile, config.developedStart, config.kingdoms, config.leaguePolicy) {
		fmt.eprintf("error: environment initialization failed (seed=%d, map-size=%d, max-ticks=%d, profile=%s)\n",
			config.seed, config.mapSize, config.maxTicks, config.profile.name)
		return false
	}
	defer TrainingEnvironmentDeinit(&environment)
	return TrainerEvaluateEpisodes(config, &environment, &runtime, stats, verbose)
}

TrainerEvaluateScripted :: proc(config: TrainerConfig, stats: ^TrainerEvalStats, verbose: bool) -> (ok: bool) {
	environment: TrainingEnvironment
	if !TrainingEnvironmentInit(&environment, config.seed, config.mapSize, config.maxTicks, config.profile, config.developedStart, config.kingdoms, config.leaguePolicy) {
		fmt.eprintf("error: environment initialization failed (seed=%d, map-size=%d, max-ticks=%d, profile=%s)\n",
			config.seed, config.mapSize, config.maxTicks, config.profile.name)
		return false
	}
	defer TrainingEnvironmentDeinit(&environment)
	return TrainerEvaluateEpisodes(config, &environment, nil, stats, verbose)
}

TrainerEvaluate :: proc(config: TrainerConfig) -> (status: int) {
	fmt.printf("Evaluation: policy=%s profile=%s episodes=%d max-ticks=%d map-size=%d seed=%d\n",
		config.policyPath, config.profile.name, config.evalEpisodes, config.maxTicks, config.mapSize, config.seed)
	stats: TrainerEvalStats
	if !TrainerEvaluatePolicy(config, config.policyPath, &stats, true) do return 1
	TrainerPrintEvalSummary(&stats)
	return 0
}

TrainerBenchmark :: proc(config: TrainerConfig) -> (status: int) {
	paths, ok := game.LearnedModelPaths(config.benchmarkDir)
	defer game.LearnedModelPathsDestroy(&paths)
	if !ok {
		fmt.eprintf("error: no .policy files found in %q\n", config.benchmarkDir)
		return 1
	}
	fmt.printf("Benchmark: dir=%s policies=%d episodes=%d max-ticks=%d map-size=%d seed=%d profile=%s developed-start=%v kingdoms=%d\n",
		config.benchmarkDir, len(paths), config.evalEpisodes, config.maxTicks, config.mapSize,
		config.seed, config.profile.name, config.developedStart, config.kingdoms)
	baseline: TrainerEvalStats
	if !TrainerEvaluateScripted(config, &baseline, false) {
		fmt.eprintln("error: scripted baseline evaluation failed")
		return 1
	}
	if baseline.episodes <= 0 do return 1
	baselineEpisodes := f64(baseline.episodes)
	baselineWinRate := f64(baseline.wins)/baselineEpisodes
	fmt.printf("scripted: win=%.2f loss=%.2f trunc=%.2f return=%.5f steps=%.1f\n",
		baselineWinRate, f64(baseline.losses)/baselineEpisodes, f64(baseline.truncations)/baselineEpisodes,
		baseline.totalReturn/baselineEpisodes, f64(baseline.totalSteps)/baselineEpisodes)
	failures := 0
	for path in paths {
		stats: TrainerEvalStats
		if !TrainerEvaluatePolicy(config, path, &stats, false) {
			failures += 1
			continue
		}
		if stats.episodes <= 0 do continue
		episodes := f64(stats.episodes)
		_, name := os.split_path(path)
		fmt.printf("%s: win=%.2f loss=%.2f trunc=%.2f return=%.5f steps=%.1f win-delta=%+.2f\n",
			name, f64(stats.wins)/episodes, f64(stats.losses)/episodes, f64(stats.truncations)/episodes,
			stats.totalReturn/episodes, f64(stats.totalSteps)/episodes,
			f64(stats.wins)/episodes-baselineWinRate)
	}
	if failures > 0 {
		fmt.eprintf("error: %d policy file(s) failed to load or evaluate\n", failures)
		return 1
	}
	return 0
}

TrainerRun :: proc(config: TrainerConfig) -> (status: int) {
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
	initError := nn.PPOAgentInit(&agent, options)
	if initError != .None {
		fmt.eprintf("error: initializing PPO agent failed: %v\n", initError)
		return 1
	}
	if config.resumePath != "" && !TrainerLoadCheckpoint(&agent, config.resumePath) do return 1
	if config.envs > 1 do return TrainerVectorCollect(config, &agent)

	environment: TrainingEnvironment
	if !TrainingEnvironmentInit(&environment, config.seed, config.mapSize, config.maxTicks, config.profile, config.developedStart, config.kingdoms, config.leaguePolicy) {
		fmt.eprintf("error: environment initialization failed (seed=%d, map-size=%d, max-ticks=%d, profile=%s)\n",
			config.seed, config.mapSize, config.maxTicks, config.profile.name)
		return 1
	}
	defer TrainingEnvironmentDeinit(&environment)

	buffer := nn.PPOAgentRollout(&agent)
	if buffer == nil {
		fmt.eprintln("error: PPO rollout is unavailable")
		return 1
	}
	fmt.printf("Training: updates=%d rollout=%d max-ticks=%d map-size=%d seed=%d profile=%s developed-start=%v kingdoms=%d multi-mix=%d league=%q steps-limit=%d\n",
		config.updates, config.rollout, config.maxTicks, config.mapSize, config.seed,
		config.profile.name, config.developedStart, config.kingdoms, config.multiMix,
		config.leaguePolicy, config.maxSteps)

	transitions: u64
	episodeIndex: u64
	episodeReturn: f64
	episodeLength: int
	resetNeeded := false
	fits := 0
	for update in 1..=config.updates {
		completed, terminals, truncations := 0, 0, 0
		completedReturn: f64
		for !nn.PPOAgentRolloutFull(&agent) && (config.maxSteps == 0 || transitions < config.maxSteps) {
			if resetNeeded {
				resetOk := false
				for _ in 0..<TRAIN_RESET_ATTEMPTS {
					episodeIndex += 1
					episodeSeed := config.seed ~ episodeIndex
					if TrainingEnvironmentReset(&environment, episodeSeed) {
						resetOk = true
						break
					}
					fmt.eprintf("warning: environment could not generate seed=%d; trying the next episode seed\n", episodeSeed)
				}
				if !resetOk {
					fmt.eprintf("error: environment failed to reset after %d attempts\n", TRAIN_RESET_ATTEMPTS)
					return 1
				}
				resetNeeded = false
			}
			observation: [TRAIN_OBSERVATION_WIDTH]f32
			legal: [TRAIN_ACTION_COUNT]bool
			opponent := TrainingPrimaryOpponent(&environment, TRAIN_KINGDOM)
			game.RLObserve(environment.world, TRAIN_KINGDOM, opponent, &observation)
			game.RLLegalActions(environment.world, TRAIN_KINGDOM, opponent, &legal)
			action := nn.PPOAgentAct(&agent, observation[:], legal[:], .Stochastic)
			if action.error != .None {
				fmt.eprintf("error: selecting an action at transition %d failed: %v\n", transitions+1, action.error)
				return 1
			}
			reward, terminated, truncated := TrainingStep(&environment, action.action, TRAIN_KINGDOM)
			nextObservation: [TRAIN_OBSERVATION_WIDTH]f32
			next: []f32
			if !terminated {
				game.RLObserve(environment.world, TRAIN_KINGDOM, opponent, &nextObservation)
				next = nextObservation[:]
			}
			observeError := nn.PPOAgentObserve(&agent, reward, terminated, truncated, next)
			if observeError != .None {
				fmt.eprintf("error: recording transition %d failed (terminated=%v truncated=%v): %v\n",
					transitions+1, terminated, truncated, observeError)
				return 1
			}
			transitions += 1
			episodeLength += 1
			episodeReturn += f64(reward)
			if terminated || truncated {
				completed += 1
				if terminated do terminals += 1
				if truncated do truncations += 1
				completedReturn += episodeReturn
				episodeReturn, episodeLength = 0, 0
				resetNeeded = true
			}
		}
		if buffer.count == 0 do break
		samples := buffer.count
		if samples == 1 {
			fmt.eprintln("warning: a one-transition rollout has zero normalized advantage; its policy update comes only from entropy")
		}
		stats, trainError := nn.PPOAgentTrain(&agent)
		if trainError != .None {
			fmt.eprintf("error: PPO fit %d failed after %d transitions: %v; some minibatches may have committed\n",
				update, transitions, trainError)
			return 1
		}
		fits += 1
		fmt.printf("Fit %d/%d: samples=%d transitions=%d minibatches=%d policy=%.5f value=%.5f entropy=%.5f KL=%.5f EV=%.5f episodes=%d terminated=%d truncated=%d",
			update, config.updates, samples, transitions, stats.updates, stats.policyLoss, stats.valueLoss,
			stats.entropy, stats.approximateKL, stats.explainedVariance, completed, terminals, truncations)
		if completed > 0 do fmt.printf(" mean-episode-return=%.5f", completedReturn/f64(completed))
		fmt.printf(" ongoing-episode-steps=%d\n", episodeLength)
		if config.maxSteps != 0 && transitions >= config.maxSteps do break
	}
	if fits == 0 {
		fmt.eprintln("error: no rollout was trained; no files were written")
		return 1
	}
	if !TrainerSavePolicy(&agent, config.policyPath) do return 1
	if config.checkpointPath != "" && !TrainerSaveCheckpoint(&agent, config.checkpointPath) do return 1
	return 0
}

main :: proc() {
	config, run, ok := TrainerParseArgs(os.args[1:])
	if !ok {
		fmt.eprintln("Use --help for usage.")
		os.exit(2)
	}
	if !run do return
	status: int
	if config.benchmarkMode {
		status = TrainerBenchmark(config)
	} else if config.duelMode {
		status = TrainerDuel(config)
	} else if config.evalMode {
		status = TrainerEvaluate(config)
	} else if config.cloneMode {
		status = TrainerClone(config)
	} else {
		status = TrainerRun(config)
	}
	if status != 0 do os.exit(status)
}

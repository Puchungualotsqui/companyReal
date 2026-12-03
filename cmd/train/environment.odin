package train

import game "../.."

TRAIN_KINGDOM :: 0
TRAIN_OPPONENT :: 1
TRAIN_KINGDOM_COUNT :: 2
TRAIN_DECISION_TICKS :: 16

// Action indices are stable. Attack actions select the nearest currently visible,
// unordered town of the indicated faction; cancellation uses an existing order.
TrainingAction :: enum {
	Wait,
	TrainBuilder,
	TrainFarmer,
	TrainWaterCollector,
	TrainKnight,
	TrainExplorer,
	RecallBuilder,
	RecallFarmer,
	RecallWaterCollector,
	RecallKnight,
	RecallExplorer,
	MilestoneFirst,
	MilestoneSecond,
	DeclareWar,
	MakePeace,
	AttackOpponent,
	AttackIndependent,
	CancelOpponentAttack,
	CancelIndependentAttack,
	Count,
}

TRAIN_ACTION_COUNT :: int(TrainingAction.Count)

// Counts and resources are clipped to [0, 1]; target offsets are in [-1, 1].
// Enemy town features describe visible, not merely remembered, attack candidates.
TrainingFeature :: enum {
	Elapsed,
	CapitalAlive,
	Population,
	Villagers,
	Builders,
	Farmers,
	WaterCollectors,
	Knights,
	Explorers,
	OtherWarriors,
	Wood,
	Homes,
	Farmlands,
	FoodShortage,
	WaterShortage,
	GrowthSpeed,
	MilestonesEarned,
	MilestonesChosen,
	PendingFromVillager,
	PendingToVillager,
	HallHealth,
	Alarm,
	Contact,
	AtWar,
	OpponentTarget,
	OpponentDX,
	OpponentDY,
	IndependentTarget,
	IndependentDX,
	IndependentDY,
	TownCount,
	MilestonePending,
	AttackingOpponent,
	AttackingIndependent,
	Count,
}

TRAIN_OBSERVATION_WIDTH :: int(TrainingFeature.Count)

// A profile changes reward shaping and learner hyperparameters, not the
// observation/action contract. Policies trained with different profiles stay
// compatible with the same runtime.
TrainingProfile :: struct {
	name: string,
	population, military, food, water, hall, milestones: f32,
	war, attack: f32, // Signed shaping for AtWar and active attacks.
	gamma, lambda, learningRate, entropy: f32,
}

TRAINING_PROFILES := [?]TrainingProfile{
	{
		name = "balanced",
		population = 0.25, military = 0.10, food = 0.05, water = 0.05,
		hall = 0.05, milestones = 0.05, war = 0, attack = 0,
		gamma = 0.99, lambda = 0.95, learningRate = 0.001, entropy = 0.01,
	},
	{
		name = "aggressive",
		population = 0.15, military = 0.25, food = 0.02, water = 0.02,
		hall = 0.03, milestones = 0.03, war = 0.05, attack = 0.08,
		gamma = 0.95, lambda = 0.90, learningRate = 0.001, entropy = 0.02,
	},
	{
		name = "economic",
		population = 0.35, military = 0.05, food = 0.12, water = 0.12,
		hall = 0.03, milestones = 0.10, war = -0.03, attack = -0.03,
		gamma = 0.995, lambda = 0.97, learningRate = 0.001, entropy = 0.01,
	},
	{
		name = "defensive",
		population = 0.20, military = 0.15, food = 0.10, water = 0.10,
		hall = 0.15, milestones = 0.05, war = -0.05, attack = -0.02,
		gamma = 0.99, lambda = 0.95, learningRate = 0.001, entropy = 0.01,
	},
}

TrainingProfileFind :: proc(name: string) -> (profile: TrainingProfile, ok: bool) {
	for candidate in TRAINING_PROFILES {
		if candidate.name == name do return candidate, true
	}
	return {}, false
}

TrainingEnvironment :: struct {
	world: ^game.World,
	mapSize, maxTicks: int,
	seed: u64,
	profile: TrainingProfile,
	terminated, truncated: bool,
	lastAction: int,
	// A queued command can fail or never reach its application tick.
	lastCommandQueued, lastCommandApplied, lastCommandAccepted: bool,
}

TrainingTarget :: struct {
	town: int,
	dx, dy: int,
}

TrainingSnapshot :: struct {
	capital: int,
	counts, available: [game.UnitKind]int,
	pendingFromVillager, pendingToVillager: int,
	opponent, independent: TrainingTarget,
	opponentOrder, independentOrder: int,
}

// env must initially be zero-valued. A successful init owns one world and does
// not start the game's worker pool. Failed initialization releases its world.
TrainingEnvironmentInit :: proc(env: ^TrainingEnvironment, seed: u64, mapSize, maxTicks: int, profile: TrainingProfile) -> bool {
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
	env.lastAction = int(TrainingAction.Wait)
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

TrainingWrappedDelta :: proc(from, to, size: int) -> int {
	delta := to-from
	if delta > size/2 do delta -= size
	if delta < -size/2 do delta += size
	return delta
}

TrainingVisibleTarget :: proc(w: ^game.World, capital, kingdom: int) -> TrainingTarget {
	best := TrainingTarget{town = -1}
	if !w.kingdomUsed[kingdom] do return best
	if kingdom != game.NEUTRAL_KINGDOM && !game.KingdomsMet(w, TRAIN_KINGDOM, kingdom) {
		return best
	}
	own := &w.kingdoms[TRAIN_KINGDOM].towns[capital]
	bestDistance: i64
	for townSlot in 0..<game.TOWN_CAPACITY {
		if !w.kingdoms[kingdom].townUsed[townSlot] || own.attackOrders[kingdom][townSlot] do continue
		if !game.FogTownVisible(w, kingdom, townSlot) do continue
		target := &w.kingdoms[kingdom].towns[townSlot]
		dx := TrainingWrappedDelta(own.x, target.x, int(w.maxX))
		dy := TrainingWrappedDelta(own.y, target.y, int(w.maxY))
		distance := i64(dx)*i64(dx)+i64(dy)*i64(dy)
		if best.town < 0 || distance < bestDistance {
			best = {town = townSlot, dx = dx, dy = dy}
			bestDistance = distance
		}
	}
	return best
}

TrainingFirstAttackOrder :: proc(w: ^game.World, capital, kingdom: int) -> int {
	for townSlot in 0..<game.TOWN_CAPACITY {
		if w.kingdoms[TRAIN_KINGDOM].towns[capital].attackOrders[kingdom][townSlot] do return townSlot
	}
	return -1
}

TrainingCollect :: proc(w: ^game.World) -> TrainingSnapshot {
	snapshot := TrainingSnapshot{
		capital = -1,
		opponent = {town = -1}, independent = {town = -1},
		opponentOrder = -1, independentOrder = -1,
	}
	if w == nil || !w.kingdomUsed[TRAIN_KINGDOM] do return snapshot
	capital := w.kingdoms[TRAIN_KINGDOM].capitalSlot
	if !game.WorldTownExists(w, TRAIN_KINGDOM, capital) do return snapshot
	snapshot.capital = capital
	for unitSlot in 0..<game.UNIT_CAPACITY {
		if !w.unitUsed[unitSlot] || w.units.type[unitSlot] == nil do continue
		if w.units.kingdome[unitSlot] != TRAIN_KINGDOM || w.units.town[unitSlot] != capital do continue
		kind := game.UnitKindOf(w.units.type[unitSlot])
		snapshot.counts[kind] += 1
	}
	snapshot.available = snapshot.counts
	town := &w.kingdoms[TRAIN_KINGDOM].towns[capital]
	for index in 0..<town.conversionCount {
		job := town.conversions[index]
		snapshot.available[job.from] -= job.remaining
		if job.from == .Villager do snapshot.pendingFromVillager += job.remaining
		if job.to == .Villager do snapshot.pendingToVillager += job.remaining
	}
	snapshot.opponent = TrainingVisibleTarget(w, capital, TRAIN_OPPONENT)
	snapshot.independent = TrainingVisibleTarget(w, capital, game.NEUTRAL_KINGDOM)
	snapshot.opponentOrder = TrainingFirstAttackOrder(w, capital, TRAIN_OPPONENT)
	snapshot.independentOrder = TrainingFirstAttackOrder(w, capital, game.NEUTRAL_KINGDOM)
	return snapshot
}

TrainingConversion :: struct {
	action: TrainingAction,
	from, to: game.UnitKind,
}

TRAIN_CONVERSIONS := [10]TrainingConversion{
	{.TrainBuilder, .Villager, .Builder},
	{.TrainFarmer, .Villager, .Farmer},
	{.TrainWaterCollector, .Villager, .WaterCollector},
	{.TrainKnight, .Villager, .Knight},
	{.TrainExplorer, .Villager, .Explorer},
	{.RecallBuilder, .Builder, .Villager},
	{.RecallFarmer, .Farmer, .Villager},
	{.RecallWaterCollector, .WaterCollector, .Villager},
	{.RecallKnight, .Knight, .Villager},
	{.RecallExplorer, .Explorer, .Villager},
}

TrainingCanConvert :: proc(w: ^game.World, snapshot: ^TrainingSnapshot, from, to: game.UnitKind) -> bool {
	if snapshot.capital < 0 || snapshot.available[from] <= 0 do return false
	if !game.TownUnitAvailable(w, TRAIN_KINGDOM, snapshot.capital, to) do return false
	town := &w.kingdoms[TRAIN_KINGDOM].towns[snapshot.capital]
	if town.conversionCount < game.MAX_CONVERSION_JOBS do return true
	for index in 0..<town.conversionCount {
		job := town.conversions[index]
		if job.from == from && job.to == to do return true
	}
	return false
}

// The same candidate construction is used for the mask and for dispatch, so a
// policy index never becomes an unchecked target or enum value.
TrainingCandidates :: proc(env: ^TrainingEnvironment, snapshot: ^TrainingSnapshot) -> (
	legal: [TRAIN_ACTION_COUNT]bool, commands: [TRAIN_ACTION_COUNT]game.KingdomCommand,
) {
	legal[int(TrainingAction.Wait)] = true
	if env == nil || env.world == nil || env.terminated || env.truncated || snapshot.capital < 0 do return
	w := env.world
	capital := snapshot.capital
	for conversion in TRAIN_CONVERSIONS {
		if !TrainingCanConvert(w, snapshot, conversion.from, conversion.to) do continue
		index := int(conversion.action)
		legal[index] = true
		commands[index] = game.CommandQueueConversion{
			town = capital, from = conversion.from, to = conversion.to, count = 1,
		}
	}
	town := &w.kingdoms[TRAIN_KINGDOM].towns[capital]
	if town.milestonesChosen < game.TOWN_MILESTONE_TIER_COUNT && town.milestonesChosen < town.milestonesEarned {
		legal[int(TrainingAction.MilestoneFirst)] = true
		legal[int(TrainingAction.MilestoneSecond)] = true
		commands[int(TrainingAction.MilestoneFirst)] = game.CommandChooseMilestone{town = capital, option = 0}
		commands[int(TrainingAction.MilestoneSecond)] = game.CommandChooseMilestone{town = capital, option = 1}
	}
	if game.KingdomCanDeclareWar(w, TRAIN_KINGDOM, TRAIN_OPPONENT) {
		legal[int(TrainingAction.DeclareWar)] = true
		commands[int(TrainingAction.DeclareWar)] = game.CommandDeclareWar{other = TRAIN_OPPONENT}
	}
	if game.KingdomAtWar(w, TRAIN_KINGDOM, TRAIN_OPPONENT) {
		legal[int(TrainingAction.MakePeace)] = true
		commands[int(TrainingAction.MakePeace)] = game.CommandMakePeace{other = TRAIN_OPPONENT}
	}
	if snapshot.opponent.town >= 0 {
		legal[int(TrainingAction.AttackOpponent)] = true
		commands[int(TrainingAction.AttackOpponent)] = game.CommandAttackTown{
			town = capital, targetKingdom = TRAIN_OPPONENT, targetTown = snapshot.opponent.town,
		}
	}
	if snapshot.independent.town >= 0 {
		legal[int(TrainingAction.AttackIndependent)] = true
		commands[int(TrainingAction.AttackIndependent)] = game.CommandAttackTown{
			town = capital, targetKingdom = game.NEUTRAL_KINGDOM, targetTown = snapshot.independent.town,
		}
	}
	if snapshot.opponentOrder >= 0 {
		legal[int(TrainingAction.CancelOpponentAttack)] = true
		commands[int(TrainingAction.CancelOpponentAttack)] = game.CommandStopAttack{
			town = capital, targetKingdom = TRAIN_OPPONENT, targetTown = snapshot.opponentOrder,
		}
	}
	if snapshot.independentOrder >= 0 {
		legal[int(TrainingAction.CancelIndependentAttack)] = true
		commands[int(TrainingAction.CancelIndependentAttack)] = game.CommandStopAttack{
			town = capital, targetKingdom = game.NEUTRAL_KINGDOM, targetTown = snapshot.independentOrder,
		}
	}
	return
}

TrainingScale :: proc(value, scale: f32) -> f32 {
	return clamp(value/scale, 0, 1)
}

TrainingFlag :: proc(value: bool) -> f32 {
	return value ? 1 : 0
}

TrainingEncode :: proc(env: ^TrainingEnvironment, snapshot: ^TrainingSnapshot, observation: ^[TRAIN_OBSERVATION_WIDTH]f32) {
	observation^ = {}
	if env == nil || env.world == nil do return
	w := env.world
	observation[int(TrainingFeature.Elapsed)] = TrainingScale(f32(game.WorldCurrentTick(w)), f32(env.maxTicks))
	if snapshot.capital < 0 do return
	capital := snapshot.capital
	town := &w.kingdoms[TRAIN_KINGDOM].towns[capital]
	observation[int(TrainingFeature.CapitalAlive)] = 1
	observation[int(TrainingFeature.Population)] = TrainingScale(f32(town.citizens), 100)
	observation[int(TrainingFeature.Villagers)] = TrainingScale(f32(snapshot.counts[.Villager]), 100)
	observation[int(TrainingFeature.Builders)] = TrainingScale(f32(snapshot.counts[.Builder]), 20)
	observation[int(TrainingFeature.Farmers)] = TrainingScale(f32(snapshot.counts[.Farmer]), 20)
	observation[int(TrainingFeature.WaterCollectors)] = TrainingScale(f32(snapshot.counts[.WaterCollector]), 20)
	observation[int(TrainingFeature.Knights)] = TrainingScale(f32(snapshot.counts[.Knight]), 20)
	observation[int(TrainingFeature.Explorers)] = TrainingScale(f32(snapshot.counts[.Explorer]), 10)
	otherWarriors := 0
	for kind in game.ALL_UNIT_KINDS {
		if kind != .Knight && game.AIKindIsWarrior(kind) do otherWarriors += snapshot.counts[kind]
	}
	observation[int(TrainingFeature.OtherWarriors)] = TrainingScale(f32(otherWarriors), 20)
	observation[int(TrainingFeature.Wood)] = TrainingScale(game.PositionToF32(town.wood), 250)
	observation[int(TrainingFeature.Homes)] = TrainingScale(f32(town.homes), 30)
	observation[int(TrainingFeature.Farmlands)] = TrainingScale(f32(town.farmlands), 30)
	observation[int(TrainingFeature.FoodShortage)] = TrainingScale(game.PositionToF32(town.foodShortage), 1)
	observation[int(TrainingFeature.WaterShortage)] = TrainingScale(game.PositionToF32(town.waterShortage), 1)
	observation[int(TrainingFeature.GrowthSpeed)] = TrainingScale(game.PositionToF32(town.growthSpeed), 2)
	observation[int(TrainingFeature.MilestonesEarned)] = TrainingScale(f32(town.milestonesEarned), f32(game.TOWN_MILESTONE_TIER_COUNT))
	observation[int(TrainingFeature.MilestonesChosen)] = TrainingScale(f32(town.milestonesChosen), f32(game.TOWN_MILESTONE_TIER_COUNT))
	observation[int(TrainingFeature.PendingFromVillager)] = TrainingScale(f32(snapshot.pendingFromVillager), 20)
	observation[int(TrainingFeature.PendingToVillager)] = TrainingScale(f32(snapshot.pendingToVillager), 20)
	hall := game.TownHallSlot(w, TRAIN_KINGDOM, capital)
	if hall >= 0 {
		maximum := game.PositionToF32(game.BuildingMaxHealth(w, hall))
		if maximum > 0 {
			observation[int(TrainingFeature.HallHealth)] = TrainingScale(game.PositionToF32(w.buildings.health[hall]), maximum)
		}
	}
	observation[int(TrainingFeature.Alarm)] = TrainingFlag(town.alarmActive)
	observation[int(TrainingFeature.Contact)] = TrainingFlag(game.KingdomsMet(w, TRAIN_KINGDOM, TRAIN_OPPONENT))
	observation[int(TrainingFeature.AtWar)] = TrainingFlag(game.KingdomAtWar(w, TRAIN_KINGDOM, TRAIN_OPPONENT))
	if snapshot.opponent.town >= 0 {
		observation[int(TrainingFeature.OpponentTarget)] = 1
		observation[int(TrainingFeature.OpponentDX)] = clamp(2*f32(snapshot.opponent.dx)/f32(w.maxX), -1, 1)
		observation[int(TrainingFeature.OpponentDY)] = clamp(2*f32(snapshot.opponent.dy)/f32(w.maxY), -1, 1)
	}
	if snapshot.independent.town >= 0 {
		observation[int(TrainingFeature.IndependentTarget)] = 1
		observation[int(TrainingFeature.IndependentDX)] = clamp(2*f32(snapshot.independent.dx)/f32(w.maxX), -1, 1)
		observation[int(TrainingFeature.IndependentDY)] = clamp(2*f32(snapshot.independent.dy)/f32(w.maxY), -1, 1)
	}
	observation[int(TrainingFeature.TownCount)] = TrainingScale(f32(game.KingdomTownCount(w, TRAIN_KINGDOM)), 10)
	observation[int(TrainingFeature.MilestonePending)] = TrainingFlag(town.milestonePending)
	observation[int(TrainingFeature.AttackingOpponent)] = TrainingFlag(snapshot.opponentOrder >= 0)
	observation[int(TrainingFeature.AttackingIndependent)] = TrainingFlag(snapshot.independentOrder >= 0)
}

TrainingObserve :: proc(env: ^TrainingEnvironment, observation: ^[TRAIN_OBSERVATION_WIDTH]f32) {
	if observation == nil do return
	observation^ = {}
	if env == nil || env.world == nil do return
	snapshot := TrainingCollect(env.world)
	TrainingEncode(env, &snapshot, observation)
}

TrainingLegalActions :: proc(env: ^TrainingEnvironment, legal: ^[TRAIN_ACTION_COUNT]bool) {
	if legal == nil do return
	legal^ = {}
	legal[int(TrainingAction.Wait)] = true
	if env == nil || env.world == nil do return
	snapshot := TrainingCollect(env.world)
	legal^, _ = TrainingCandidates(env, &snapshot)
}

// Potential differences reward actual changes, not the acceptance or completion
// of an order. Terminal victory/defeat remains the dominant outcome reward.
TrainingPotential :: proc(observation: ^[TRAIN_OBSERVATION_WIDTH]f32, profile: TrainingProfile) -> f32 {
	if observation[int(TrainingFeature.CapitalAlive)] == 0 do return 0
	military := min(1, observation[int(TrainingFeature.Knights)]+observation[int(TrainingFeature.OtherWarriors)])
	war := observation[int(TrainingFeature.AtWar)]
	attack := 0.5*(observation[int(TrainingFeature.AttackingOpponent)]+
		observation[int(TrainingFeature.AttackingIndependent)])
	return profile.population*observation[int(TrainingFeature.Population)]+
		profile.military*military+
		profile.food*(1-observation[int(TrainingFeature.FoodShortage)])+
		profile.water*(1-observation[int(TrainingFeature.WaterShortage)])+
		profile.hall*observation[int(TrainingFeature.HallHealth)]+
		profile.milestones*observation[int(TrainingFeature.MilestonesChosen)]+
		profile.war*war+profile.attack*attack
}

TrainingStep :: proc(env: ^TrainingEnvironment, action: int) -> (reward: f32, terminated, truncated: bool) {
	if env == nil || env.world == nil do return 0, false, true
	if env.terminated || env.truncated do return 0, env.terminated, env.truncated
	w := env.world
	before := TrainingCollect(w)
	observation: [TRAIN_OBSERVATION_WIDTH]f32
	TrainingEncode(env, &before, &observation)
	potentialBefore := TrainingPotential(&observation, env.profile)
	legal, commands := TrainingCandidates(env, &before)
	env.lastAction = action
	env.lastCommandQueued = false
	env.lastCommandApplied = false
	env.lastCommandAccepted = false
	origin: u32
	startTick := game.WorldCurrentTick(w)
	if action < 0 || action >= TRAIN_ACTION_COUNT || !legal[action] {
		reward -= 0.01
	} else if action != int(TrainingAction.Wait) {
		origin = w.localCommandOrigin[TRAIN_KINGDOM]
		env.lastCommandQueued = game.WorldQueueCommand(w, TRAIN_KINGDOM, commands[action])
	}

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

	if env.lastCommandQueued {
		for index := len(w.commandLog); index > 0; index -= 1 {
			entry := w.commandLog[index-1]
			if entry.tick < startTick do break
			if entry.kingdom == TRAIN_KINGDOM && entry.source == .Human && entry.origin == origin {
				env.lastCommandApplied = true
				env.lastCommandAccepted = entry.accepted
				break
			}
		}
	}
	after := TrainingCollect(w)
	TrainingEncode(env, &after, &observation)
	reward += TrainingPotential(&observation, env.profile)-potentialBefore
	return reward, env.terminated, env.truncated
}

package main

import "d32"

// Shared observation/action contract for PPO training and in-game inference.
// Action indices are stable. Attack actions select the nearest currently visible,
// unordered town of the indicated faction; cancellation uses an existing order.
RLAction :: enum {
	Wait,
	TrainBuilder,
	TrainFarmer,
	TrainWaterCollector,
	TrainKnight,
	TrainExplorer,
	TrainCombatBuilder,
	TrainArcher,
	TrainMage,
	TrainGiant,
	TrainTurtle,
	TrainCatapult,
	TrainRogue,
	RecallBuilder,
	RecallFarmer,
	RecallWaterCollector,
	RecallKnight,
	RecallExplorer,
	FoundTown,
	MilestoneFirst,
	MilestoneSecond,
	DeclareWar,
	MakePeace,
	AttackOpponent,
	AttackIndependent,
	CancelOpponentAttack,
	CancelIndependentAttack,
	BuildBridge,
	BuildWall,
	BuildWork,
	AdvanceTechSeafaring,
	AdvanceTechProvisioning,
	AdvanceTechIndustry,
	AdvanceTechStatecraft,
	AdvanceTechWarfare,
	FireSiegeOrder,
	FireWeatherOrder,
	DefendTown,
	CancelDefend,
	FuseTown,
	// Every remaining player tool, so policy, scripted AI and player share one
	// feature set: recalls for advanced units, each buildable combat work kind,
	// and each ability order kind.
	RecallCombatBuilder,
	RecallArcher,
	RecallMage,
	RecallGiant,
	RecallTurtle,
	RecallCatapult,
	RecallRogue,
	BuildWatchtower,
	BuildCannon,
	BuildGiantMortar,
	BuildFireworksGuild,
	BuildStarfallSpire,
	FireGiantMortarOrder,
	FireBlockadeOrder,
	FireGlacierOrder,
	FireSiegeTremorOrder,
	FireStarfallOrder,
	FireWaterBomberOrder,
	FireMiasmaOrder,
	FireNapalmOrder,
	// No Count member: the enum names the actions this build implements, and the
	// slot budget below is what the policy's output layer is sized from.
}

// The contract reserves more slots than it names. The policy's last layer is
// RL_ACTION_COUNT wide, so adding a tool inside the reserved range changes only
// the legal mask, never the tensor shapes, and a checkpoint keeps resuming
// across contract growth. A named action past RL_ACTION_COUNT is a build error
// in the mask loop, not a silently mis-sized model.
RL_ACTION_SLOTS :: 64
RL_ACTION_COUNT :: RL_ACTION_SLOTS
#assert(int(RLAction.FireNapalmOrder) < RL_ACTION_COUNT)
RL_DECISION_TICKS :: 16
// The Elapsed feature is normalized by a fixed horizon shared by training,
// evaluation, benchmarks and the in-game controller. Tying it to --max-ticks
// created a deployment mismatch: a policy trained with 12000 ticks saw
// Elapsed=tick/12000 in the gate, while LearnedBrain saw tick/4096 in a real
// match. Keep this independent of a run's truncation horizon.
RL_OBSERVATION_HORIZON_TICKS :: 4096
// A learned kingdom commits to a war for this long before it may offer peace,
// mirroring the scripted AI's truce timer. Without it the policy declares war,
// attacks, and immediately sues for peace, and KingdomMakePeace cancels the
// standing attack orders of both sides, so every siege is disbanded and two
// learned kingdoms can never finish a match.
// 75 s by default, close to the scripted AI's 90 s truce. Measured against the
// deployed pool, 300 ticks beat 600 and 1200 for every profile (0.78/0.57/0.62
// versus 0.72/0.45/0.53 at 1200), because a learned seat trained with free peace
// needs its escape hatch back. Override with -define:RL_PEACE_LOCK_TICKS=N.
RL_PEACE_LOCK_TICKS :: #config(RL_PEACE_LOCK_TICKS, 300)

// Counts and resources are clipped to [0, 1]; target offsets are in [-1, 1].
// Enemy town features describe visible, not merely remembered, attack candidates.
RLFeature :: enum {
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
	CombatBuilders,
	Archers,
	Mages,
	Giants,
	Turtles,
	Catapults,
	Rogues,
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
	// Real estate and research, so the policy can see what its own tools did.
	Walls,
	Bridges,
	Works,
	CombatSites,
	OrderSources,
	TechSeafaring,
	TechProvisioning,
	TechIndustry,
	TechStatecraft,
	TechWarfare,
	Count,
}

RL_OBSERVATION_WIDTH :: int(RLFeature.Count)

// The exported policy's compile-time capacities. The trainer uses the same
// values, so an exported policy loads into the in-game runtime unchanged.
RL_HIDDEN_WIDTH :: 32
RL_MODEL_LAYERS :: 3
RL_MODEL_BATCH_CAPACITY :: 16
RL_MODEL_WIDTH :: max(RL_HIDDEN_WIDTH, max(RL_OBSERVATION_WIDTH, RL_ACTION_COUNT))

// A profile changes reward shaping and learner hyperparameters, not the
// observation/action contract. Policies trained with different profiles stay
// compatible with the same runtime.
RLProfile :: struct {
	name: string,
	population, military, food, water, hall, milestones: f32,
	opponent: f32, // Weight for denying enemy potential.
	towns: f32, // Weight for controlled town count.
	growth: f32, // Weight for the town's current growth speed (food/water coverage).
	builders: f32, // Weight for builders, who gather wood and raise the town's buildings.
	war, attack: f32, // Signed shaping for AtWar and active attacks.
	// Terminal shaping: a win pays 1 + winSpeed*(time left fraction), a loss
	// pays -1, and running out of time keeps no winner and pays -truncation.
	// stepCost is charged per decision, so idling or re-deciding loses value.
	winSpeed, truncation, stepCost: f32,
	gamma, lambda, learningRate, entropy: f32,
}

RL_PROFILES :: [?]RLProfile{
	{
		name = "balanced",
		population = 0.30, military = 0.0, food = 0.10, water = 0.10,
		hall = 0.05, milestones = 0.08, opponent = 0.5, towns = 0.15,
		growth = 0.30, builders = 0.05, war = 0, attack = 0,
		winSpeed = 0.5, truncation = 0.5, stepCost = 0.0005,
		// A real undeveloped match runs ~500-750 decisions; gamma 0.99 made the
		// terminal win invisible there while developed episodes (100-150 steps)
		// learned quickly. 0.998 keeps the terminal reward in range for a full match.
		gamma = 0.998, lambda = 0.97, learningRate = 0.001, entropy = 0.01,
	},
	{
		name = "aggressive",
		population = 0.15, military = 0.15, food = 0.04, water = 0.04,
		hall = 0.03, milestones = 0.03, opponent = 1.5, towns = 0.10,
		growth = 0.10, builders = 0.02, war = 0.05, attack = 0.10,
		winSpeed = 1.0, truncation = 1.0, stepCost = 0.001,
		gamma = 0.97, lambda = 0.92, learningRate = 0.001, entropy = 0.02,
	},
	{
		name = "economic",
		population = 0.35, military = 0.0, food = 0.12, water = 0.12,
		hall = 0.03, milestones = 0.12, opponent = 0.5, towns = 0.25,
		growth = 0.35, builders = 0.05, war = 0, attack = 0,
		winSpeed = 0.5, truncation = 0.5, stepCost = 0.0005,
		gamma = 0.998, lambda = 0.97, learningRate = 0.001, entropy = 0.01,
	},
	{
		name = "defensive",
		population = 0.20, military = 0.08, food = 0.10, water = 0.10,
		hall = 0.15, milestones = 0.05, opponent = 1.0, towns = 0.10,
		growth = 0.25, builders = 0.05, war = -0.02, attack = 0,
		winSpeed = 0.5, truncation = 0.75, stepCost = 0.0005,
		gamma = 0.998, lambda = 0.97, learningRate = 0.001, entropy = 0.01,
	},
}

RLProfileFind :: proc(name: string) -> (profile: RLProfile, ok: bool) {
	for candidate in RL_PROFILES {
		if candidate.name == name do return candidate, true
	}
	return {}, false
}

RLTarget :: struct {
	town: int,
	dx, dy: int,
}

RLSnapshot :: struct {
	kingdom, opponentKingdom: int,
	capital: int,
	counts, available: [UnitKind]int,
	pendingFromVillager, pendingToVillager: int,
	opponentTarget, independentTarget: RLTarget,
	opponentOrder, independentOrder: int,
}

RLWrappedDelta :: proc(from, to, size: int) -> int {
	delta := to-from
	if delta > size/2 do delta -= size
	if delta < -size/2 do delta += size
	return delta
}

RLVisibleTarget :: proc(w: ^World, kingdom, targetKingdom, capital: int) -> RLTarget {
	best := RLTarget{town = -1}
	if kingdom < 0 || kingdom >= KINGDOMS_CAPACITY ||
		targetKingdom < 0 || targetKingdom >= KINGDOM_SLOTS {
		return best
	}
	if !w.kingdomUsed[kingdom] || !w.kingdomUsed[targetKingdom] do return best
	if targetKingdom != NEUTRAL_KINGDOM && !KingdomsMet(w, kingdom, targetKingdom) {
		return best
	}
	own := &w.kingdoms[kingdom].towns[capital]
	bestDistance: i64
	for townSlot in 0..<TOWN_CAPACITY {
		if !w.kingdoms[targetKingdom].townUsed[townSlot] || own.attackOrders[targetKingdom][townSlot] do continue
		if !FogTownVisible(w, targetKingdom, townSlot) do continue
		target := &w.kingdoms[targetKingdom].towns[townSlot]
		dx := RLWrappedDelta(own.x, target.x, int(w.maxX))
		dy := RLWrappedDelta(own.y, target.y, int(w.maxY))
		distance := i64(dx)*i64(dx)+i64(dy)*i64(dy)
		if best.town < 0 || distance < bestDistance {
			best = {town = townSlot, dx = dx, dy = dy}
			bestDistance = distance
		}
	}
	return best
}

RLFirstAttackOrder :: proc(w: ^World, kingdom, targetKingdom, capital: int) -> int {
	if kingdom < 0 || kingdom >= KINGDOMS_CAPACITY ||
		targetKingdom < 0 || targetKingdom >= KINGDOM_SLOTS {
		return -1
	}
	for townSlot in 0..<TOWN_CAPACITY {
		if w.kingdoms[kingdom].towns[capital].attackOrders[targetKingdom][townSlot] do return townSlot
	}
	return -1
}

RLCollect :: proc(w: ^World, kingdom, opponentKingdom: int) -> RLSnapshot {
	snapshot := RLSnapshot{
		kingdom = kingdom, opponentKingdom = opponentKingdom, capital = -1,
		opponentTarget = {town = -1}, independentTarget = {town = -1},
		opponentOrder = -1, independentOrder = -1,
	}
	if w == nil || kingdom < 0 || kingdom >= KINGDOMS_CAPACITY || !w.kingdomUsed[kingdom] {
		return snapshot
	}
	capital := w.kingdoms[kingdom].capitalSlot
	if !WorldTownExists(w, kingdom, capital) do return snapshot
	snapshot.capital = capital
	for unitSlot in 0..<w.unitHighWater {
		if !w.unitUsed[unitSlot] || w.units.type[unitSlot] == nil do continue
		if w.units.kingdome[unitSlot] != kingdom || w.units.town[unitSlot] != capital do continue
		kind := UnitKindOf(w.units.type[unitSlot])
		snapshot.counts[kind] += 1
	}
	snapshot.available = snapshot.counts
	town := &w.kingdoms[kingdom].towns[capital]
	for index in 0..<town.conversionCount {
		job := town.conversions[index]
		snapshot.available[job.from] -= job.remaining
		if job.from == .Villager do snapshot.pendingFromVillager += job.remaining
		if job.to == .Villager do snapshot.pendingToVillager += job.remaining
	}
	snapshot.opponentTarget = RLVisibleTarget(w, kingdom, opponentKingdom, capital)
	snapshot.independentTarget = RLVisibleTarget(w, kingdom, NEUTRAL_KINGDOM, capital)
	snapshot.opponentOrder = RLFirstAttackOrder(w, kingdom, opponentKingdom, capital)
	snapshot.independentOrder = RLFirstAttackOrder(w, kingdom, NEUTRAL_KINGDOM, capital)
	return snapshot
}

RLConversion :: struct {
	action: RLAction,
	from, to: UnitKind,
}

RL_CONVERSIONS := [24]RLConversion{
	{.TrainBuilder, .Villager, .Builder},
	{.TrainFarmer, .Villager, .Farmer},
	{.TrainWaterCollector, .Villager, .WaterCollector},
	{.TrainKnight, .Villager, .Knight},
	{.TrainExplorer, .Villager, .Explorer},
	{.TrainCombatBuilder, .Villager, .CombatBuilder},
	{.TrainArcher, .Villager, .Archer},
	{.TrainMage, .Villager, .Mage},
	{.TrainGiant, .Villager, .Giant},
	{.TrainTurtle, .Villager, .Turtle},
	{.TrainCatapult, .Villager, .Catapult},
	{.TrainRogue, .Villager, .Rogue},
	{.RecallBuilder, .Builder, .Villager},
	{.RecallFarmer, .Farmer, .Villager},
	{.RecallWaterCollector, .WaterCollector, .Villager},
	{.RecallKnight, .Knight, .Villager},
	{.RecallExplorer, .Explorer, .Villager},
	{.RecallCombatBuilder, .CombatBuilder, .Villager},
	{.RecallArcher, .Archer, .Villager},
	{.RecallMage, .Mage, .Villager},
	{.RecallGiant, .Giant, .Villager},
	{.RecallTurtle, .Turtle, .Villager},
	{.RecallCatapult, .Catapult, .Villager},
	{.RecallRogue, .Rogue, .Villager},
}

RLWorkAction :: struct {
	action: RLAction,
	kind:   BuildingKind,
}

RL_WORK_ACTIONS := [5]RLWorkAction{
	{.BuildWatchtower, .Watchtower},
	{.BuildCannon, .Cannon},
	{.BuildGiantMortar, .GiantMortar},
	{.BuildFireworksGuild, .FireworksGuild},
	{.BuildStarfallSpire, .StarfallSpire},
}

RLOrderAction :: struct {
	action: RLAction,
	kind:   OrderKind,
}

RL_ORDER_ACTIONS := [8]RLOrderAction{
	{.FireGiantMortarOrder, .GiantMortar},
	{.FireBlockadeOrder, .Blockade},
	{.FireGlacierOrder, .GlacierShell},
	{.FireSiegeTremorOrder, .SiegeTremor},
	{.FireStarfallOrder, .Starfall},
	{.FireWaterBomberOrder, .WaterBomber},
	{.FireMiasmaOrder, .MiasmaBarrage},
	{.FireNapalmOrder, .NapalmBarrage},
}

RLTechAction :: struct {
	action: RLAction,
	branch: CrownBranch,
}

RL_TECH_ACTIONS := [5]RLTechAction{
	{.AdvanceTechSeafaring, .Seafaring},
	{.AdvanceTechProvisioning, .Provisioning},
	{.AdvanceTechIndustry, .Industry},
	{.AdvanceTechStatecraft, .Statecraft},
	{.AdvanceTechWarfare, .Warfare},
}

// Coverage checks: every player tool kind must have an RL mapping. If a unit,
// combat work, order or tech branch is added, these fail at compile time until
// the RL contract is extended too.
#assert(len(RL_CONVERSIONS) == (len(ALL_UNIT_KINDS)-1)*2)
#assert(len(RL_WORK_ACTIONS) == len(AI_COMBAT_WORK_KINDS))
#assert(len(RL_ORDER_ACTIONS) == len(ALL_ORDER_KINDS))
#assert(len(RL_TECH_ACTIONS) == len(CROWN_BRANCH_TECHS))

RLConversionPending :: proc(w: ^World, kingdom, town: int, from, to: UnitKind) -> int {
	if !WorldTownExists(w, kingdom, town) do return 0
	t := &w.kingdoms[kingdom].towns[town]
	for index in 0..<t.conversionCount {
		job := t.conversions[index]
		if job.from == from && job.to == to do return job.remaining
	}
	return 0
}

RLCanConvert :: proc(w: ^World, kingdom: int, snapshot: ^RLSnapshot, from, to: UnitKind) -> bool {
	if snapshot.capital < 0 || snapshot.available[from] <= 0 do return false
	if !TownUnitAvailable(w, kingdom, snapshot.capital, to) do return false
	town := &w.kingdoms[kingdom].towns[snapshot.capital]
	if town.conversionCount < MAX_CONVERSION_JOBS do return true
	for index in 0..<town.conversionCount {
		job := town.conversions[index]
		if job.from == from && job.to == to do return true
	}
	return false
}

// Deterministic target search for the single FoundTown action. It mirrors the
// scripted founding checks and returns the first reachable site.
RLFoundTownAt :: proc(w: ^World, kingdom, townSlot: int) -> (x, y: int, ok: bool) {
	if w == nil || !WorldTownExists(w, kingdom, townSlot) do return 0, 0, false
	town := &w.kingdoms[kingdom].towns[townSlot]
	if town.citizens < TOWN_FOUNDING_MIN_CITIZENS do return 0, 0, false
	if town.wood < TownFoundingWoodCost(w, kingdom) do return 0, 0, false
	if TownUnitCount(w, kingdom, townSlot, .Villager) < TownFoundingSettlers(w, kingdom) {
		return 0, 0, false
	}
	if TownUnitCount(w, kingdom, townSlot, .Builder) <= 0 do return 0, 0, false
	if TownConstructionKindCount(w, kingdom, townSlot, .TownHall) > 0 do return 0, 0, false
	if KingdomFreeTownSlot(w, kingdom) < 0 do return 0, 0, false
	if TownConstructionFreeSlot(w, kingdom, townSlot) < 0 do return 0, 0, false
	for attempt in 0..<32 {
		angle := d32.FromRatio(i32(WorldNoiseHashInt(kingdom*31+townSlot, attempt, w.seed+0xF0D)), AI_RANDOM_Q)
		distance := d32.Add(d32.FromInt(TOWN_FOUNDING_MIN_DISTANCE+2), d32.FromRatio(i32(WorldNoiseHashInt(attempt, kingdom, w.seed+0xF0E))*28, AI_RANDOM_Q))
		sine, cosine := d32.SinCos(angle)
		candidateX := WorldWrapCoordinate(int((i64(town.x+2)*d32.SCALE+i64(d32.Raw(d32.Mul(cosine, distance))))/d32.SCALE)-2, int(w.maxX))
		candidateY := WorldWrapCoordinate(int((i64(town.y+2)*d32.SCALE+i64(d32.Raw(d32.Mul(sine, distance))))/d32.SCALE)-2, int(w.maxY))
		if TownFoundingFailure(w, kingdom, townSlot, candidateX, candidateY) != .None do continue
		width, height := BuildingTileSize(TownHall{})
		if WorldScarInRect(w, candidateX, candidateY, width, height, {.Scorched, .Volcanic, .Cleft}) do continue
		if !TownFoundingReachable(w, kingdom, townSlot, candidateX, candidateY) do continue
		return candidateX, candidateY, true
	}
	return 0, 0, false
}

RLFoundTownTarget :: proc(w: ^World, kingdom: int) -> (townSlot, x, y: int, ok: bool) {
	for slot in 0..<TOWN_CAPACITY {
		if !w.kingdoms[kingdom].townUsed[slot] do continue
		foundX, foundY, foundOk := RLFoundTownAt(w, kingdom, slot)
		if foundOk do return slot, foundX, foundY, true
	}
	return -1, 0, 0, false
}

// The placement half of the mask is the expensive half: a bridge asks for a
// breadth-first search over the coastline, a wall asks for the threat direction
// and a ring, and a founding site asks for reachability. Both the sampler and
// the dispatcher build the same mask inside one decision, on the same tick, so
// the searches are cached per tick and kingdom: the second caller pays nothing
// and sees exactly the state the first one judged.
RLCandidateCache :: struct {
	tick:     u64,
	kingdom:  int,
	town:     int,
	valid:    bool,
	bridgeX,  bridgeY: int,
	bridgeOk: bool,
	wallX,    wallY: int,
	wallOk:   bool,
	workKind: BuildingKind,
	workX,    workY: int,
	workOk:   bool,
	kindWorkX, kindWorkY: [5]int,
	kindWorkOk: [5]bool,
	foundTown, foundX, foundY: int,
	foundOk: bool,
}

RLCandidateCacheFresh :: proc(cache: ^RLCandidateCache, w: ^World, kingdom, town: int) -> bool {
	if cache == nil || !cache.valid do return false
	return cache.tick == WorldCurrentTick(w) && cache.kingdom == kingdom && cache.town == town
}

RLCandidateCacheFill :: proc(cache: ^RLCandidateCache, w: ^World, kingdom, town: int, snapshot: ^RLSnapshot) {
	cache^ = RLCandidateCache{tick = WorldCurrentTick(w), kingdom = kingdom, town = town, valid = true}
	cache.foundTown, cache.foundX, cache.foundY, cache.foundOk = RLFoundTownTarget(w, kingdom)
	if snapshot.counts[.CombatBuilder] > 0 {
		cache.bridgeX, cache.bridgeY, cache.bridgeOk = AIBridgePlacement(w, kingdom, town)
		cache.wallX, cache.wallY, cache.wallOk = AIWallTarget(w, kingdom, town)
		if kind, wanted := AICombatBuildingChoice(w, kingdom, town); wanted {
			cache.workKind = kind
			cache.workX, cache.workY, cache.workOk = AICombatWorkSite(w, kingdom, town, kind)
		}
		for kind, index in AI_COMBAT_WORK_KINDS {
			cache.kindWorkX[index], cache.kindWorkY[index], cache.kindWorkOk[index] =
				AICombatWorkSite(w, kingdom, town, kind)
		}
	}
}

// The same candidate construction is used for the mask and for dispatch, so a
// policy index never becomes an unchecked target or enum value.
RLCandidates :: proc(w: ^World, kingdom, opponentKingdom: int, snapshot: ^RLSnapshot) -> (
	legal: [RL_ACTION_COUNT]bool, commands: [RL_ACTION_COUNT]KingdomCommand,
) {
	legal[int(RLAction.Wait)] = true
	if w == nil || snapshot == nil || snapshot.capital < 0 do return
	capital := snapshot.capital
	for conversion in RL_CONVERSIONS {
		index := int(conversion.action)
		// Mirror the player's plus/minus toggle: if the opposite job is queued,
		// the action cancels it; otherwise it queues a conversion.
		if RLConversionPending(w, kingdom, capital, conversion.to, conversion.from) > 0 {
			legal[index] = true
			commands[index] = CommandRemoveConversion{
				town = capital, from = conversion.to, to = conversion.from, count = 1,
			}
			continue
		}
		if !RLCanConvert(w, kingdom, snapshot, conversion.from, conversion.to) do continue
		legal[index] = true
		commands[index] = CommandQueueConversion{
			town = capital, from = conversion.from, to = conversion.to, count = 1,
		}
	}
	cache := &w.rlCache
	if !RLCandidateCacheFresh(cache, w, kingdom, capital) {
		RLCandidateCacheFill(cache, w, kingdom, capital, snapshot)
	}
	foundTown, foundX, foundY, foundOk := cache.foundTown, cache.foundX, cache.foundY, cache.foundOk
	if foundOk {
		legal[int(RLAction.FoundTown)] = true
		commands[int(RLAction.FoundTown)] = CommandFoundTown{town = foundTown, x = foundX, y = foundY}
	}
	town := &w.kingdoms[kingdom].towns[capital]
	if town.milestonesChosen < TOWN_MILESTONE_LIMIT && town.milestonesChosen < town.milestonesEarned {
		legal[int(RLAction.MilestoneFirst)] = true
		legal[int(RLAction.MilestoneSecond)] = true
		commands[int(RLAction.MilestoneFirst)] = CommandChooseMilestone{town = capital, option = 0}
		commands[int(RLAction.MilestoneSecond)] = CommandChooseMilestone{town = capital, option = 1}
	}
	if KingdomCanDeclareWar(w, kingdom, opponentKingdom) {
		legal[int(RLAction.DeclareWar)] = true
		commands[int(RLAction.DeclareWar)] = CommandDeclareWar{other = opponentKingdom}
	}
	if KingdomAtWar(w, kingdom, opponentKingdom) &&
		WorldCurrentTick(w) >= w.kingdoms[kingdom].warStartTick[opponentKingdom]+RL_PEACE_LOCK_TICKS {
		legal[int(RLAction.MakePeace)] = true
		commands[int(RLAction.MakePeace)] = CommandMakePeace{other = opponentKingdom}
	}
	if snapshot.opponentTarget.town >= 0 {
		legal[int(RLAction.AttackOpponent)] = true
		commands[int(RLAction.AttackOpponent)] = CommandAttackTown{
			town = capital, targetKingdom = opponentKingdom, targetTown = snapshot.opponentTarget.town,
		}
	}
	if snapshot.independentTarget.town >= 0 {
		legal[int(RLAction.AttackIndependent)] = true
		commands[int(RLAction.AttackIndependent)] = CommandAttackTown{
			town = capital, targetKingdom = NEUTRAL_KINGDOM, targetTown = snapshot.independentTarget.town,
		}
	}
	if snapshot.opponentOrder >= 0 {
		legal[int(RLAction.CancelOpponentAttack)] = true
		commands[int(RLAction.CancelOpponentAttack)] = CommandStopAttack{
			town = capital, targetKingdom = opponentKingdom, targetTown = snapshot.opponentOrder,
		}
	}
	if snapshot.independentOrder >= 0 {
		legal[int(RLAction.CancelIndependentAttack)] = true
		commands[int(RLAction.CancelIndependentAttack)] = CommandStopAttack{
			town = capital, targetKingdom = NEUTRAL_KINGDOM, targetTown = snapshot.independentOrder,
		}
	}
	// Real estate is part of the policy's half of the kingdom. Every one of these
	// asks a placement helper the scripted AI also uses, so a learned realm builds
	// bridges, walls and works the way the game means them to be built: the policy
	// chooses the kind and the moment, the helper chooses the tile.
	if snapshot.counts[.CombatBuilder] > 0 {
		if bridgeX, bridgeY, bridgeOk := cache.bridgeX, cache.bridgeY, cache.bridgeOk; bridgeOk {
			legal[int(RLAction.BuildBridge)] = true
			commands[int(RLAction.BuildBridge)] = CommandBuildCombat{
				town = capital, kind = .Bridge, x = bridgeX, y = bridgeY,
			}
		}
		if wallX, wallY, wallOk := cache.wallX, cache.wallY, cache.wallOk; wallOk {
			legal[int(RLAction.BuildWall)] = true
			commands[int(RLAction.BuildWall)] = CommandBuildCombat{
				town = capital, kind = .Wall, x = wallX, y = wallY,
			}
		}
		if cache.workOk {
			legal[int(RLAction.BuildWork)] = true
			commands[int(RLAction.BuildWork)] = CommandBuildCombat{
				town = capital, kind = cache.workKind, x = cache.workX, y = cache.workY,
			}
		}
		for entry, index in RL_WORK_ACTIONS {
			if !cache.kindWorkOk[index] do continue
			legal[int(entry.action)] = true
			commands[int(entry.action)] = CommandBuildCombat{
				town = capital, kind = entry.kind, x = cache.kindWorkX[index], y = cache.kindWorkY[index],
			}
		}
	}
	// Research: one action per branch. Spending is never mistimed, so the action
	// is legal whenever a point can be spent somewhere in that branch.
	for entry in RL_TECH_ACTIONS {
		if !AITechBranchAvailable(w, kingdom, entry.branch) do continue
		legal[int(entry.action)] = true
		commands[int(entry.action)] = CommandAdvanceTech{branch = entry.branch}
	}
	// Ability orders: the policy decides when a cooldown is worth spending. The
	// target inside the family is still the scripted one.
	if KingdomHasWar(w, kingdom) {
		if orderKind, orderX, orderY, orderOk := AIOrderGroupTarget(w, kingdom, .Siege); orderOk {
			legal[int(RLAction.FireSiegeOrder)] = true
			commands[int(RLAction.FireSiegeOrder)] = CommandUseOrder{
				kind = orderKind, x = orderX, y = orderY,
			}
		}
		if orderKind, orderX, orderY, orderOk := AIOrderGroupTarget(w, kingdom, .Weather); orderOk {
			legal[int(RLAction.FireWeatherOrder)] = true
			commands[int(RLAction.FireWeatherOrder)] = CommandUseOrder{
				kind = orderKind, x = orderX, y = orderY,
			}
		}
	}
	// Every exact ability-order kind is a separate action, not only the two
	// families above. The helper still picks the target, as with placement.
	for entry in RL_ORDER_ACTIONS {
		if orderX, orderY, orderOk := AIOrderTarget(w, kingdom, entry.kind); orderOk {
			legal[int(entry.action)] = true
			commands[int(entry.action)] = CommandUseOrder{kind = entry.kind, x = orderX, y = orderY}
		}
	}
	// Defend another own town, or call the guards back.
	if defendTarget := AIDefendTarget(w, kingdom, capital); defendTarget >= 0 {
		legal[int(RLAction.DefendTown)] = true
		commands[int(RLAction.DefendTown)] = CommandDefendTown{
			town = capital, targetKingdom = kingdom, targetTown = defendTarget,
		}
	}
	if defendTarget := AIExistingDefendTarget(w, kingdom, capital); defendTarget >= 0 {
		legal[int(RLAction.CancelDefend)] = true
		commands[int(RLAction.CancelDefend)] = CommandStopDefend{
			town = capital, targetKingdom = kingdom, targetTown = defendTarget,
		}
	}
	// Fuse any neighbouring pair of own halls, not only the capital's pair.
	fuseFound := false
	for host in 0..<TOWN_CAPACITY {
		if !w.kingdoms[kingdom].townUsed[host] do continue
		for guest in 0..<TOWN_CAPACITY {
			if guest == host || !w.kingdoms[kingdom].townUsed[guest] do continue
			if TownFusionFailure(w, kingdom, host, kingdom, guest) != .None do continue
			legal[int(RLAction.FuseTown)] = true
			commands[int(RLAction.FuseTown)] = CommandFuseTown{
				town = host, targetKingdom = kingdom, targetTown = guest,
			}
			fuseFound = true
			break
		}
		if fuseFound do break
	}
	return
}

RLScale :: proc(value, scale: f32) -> f32 {
	return clamp(value/scale, 0, 1)
}

RLFlag :: proc(value: bool) -> f32 {
	return value ? 1 : 0
}

RLEncode :: proc(w: ^World, snapshot: ^RLSnapshot, observation: ^[RL_OBSERVATION_WIDTH]f32) {
	observation^ = {}
	if w == nil do return
	observation[int(RLFeature.Elapsed)] = RLScale(f32(WorldCurrentTick(w)), f32(RL_OBSERVATION_HORIZON_TICKS))
	if snapshot.capital < 0 do return
	capital := snapshot.capital
	town := &w.kingdoms[snapshot.kingdom].towns[capital]
	observation[int(RLFeature.CapitalAlive)] = 1
	observation[int(RLFeature.Population)] = RLScale(f32(town.citizens), 100)
	observation[int(RLFeature.Villagers)] = RLScale(f32(snapshot.counts[.Villager]), 100)
	observation[int(RLFeature.Builders)] = RLScale(f32(snapshot.counts[.Builder]), 20)
	observation[int(RLFeature.Farmers)] = RLScale(f32(snapshot.counts[.Farmer]), 20)
	observation[int(RLFeature.WaterCollectors)] = RLScale(f32(snapshot.counts[.WaterCollector]), 20)
	observation[int(RLFeature.Knights)] = RLScale(f32(snapshot.counts[.Knight]), 20)
	observation[int(RLFeature.Explorers)] = RLScale(f32(snapshot.counts[.Explorer]), 10)
	otherWarriors := 0
	for kind in ALL_UNIT_KINDS {
		if kind != .Knight && AIKindIsWarrior(kind) do otherWarriors += snapshot.counts[kind]
	}
	observation[int(RLFeature.OtherWarriors)] = RLScale(f32(otherWarriors), 20)
	observation[int(RLFeature.CombatBuilders)] = RLScale(f32(snapshot.counts[.CombatBuilder]), 10)
	observation[int(RLFeature.Archers)] = RLScale(f32(snapshot.counts[.Archer]), 20)
	observation[int(RLFeature.Mages)] = RLScale(f32(snapshot.counts[.Mage]), 20)
	observation[int(RLFeature.Giants)] = RLScale(f32(snapshot.counts[.Giant]), 20)
	observation[int(RLFeature.Turtles)] = RLScale(f32(snapshot.counts[.Turtle]), 20)
	observation[int(RLFeature.Catapults)] = RLScale(f32(snapshot.counts[.Catapult]), 20)
	observation[int(RLFeature.Rogues)] = RLScale(f32(snapshot.counts[.Rogue]), 20)
	observation[int(RLFeature.Wood)] = RLScale(PositionToF32(town.wood), 250)
	observation[int(RLFeature.Homes)] = RLScale(f32(town.homes), 30)
	observation[int(RLFeature.Farmlands)] = RLScale(f32(town.farmlands), 30)
	observation[int(RLFeature.FoodShortage)] = RLScale(PositionToF32(town.foodShortage), 1)
	observation[int(RLFeature.WaterShortage)] = RLScale(PositionToF32(town.waterShortage), 1)
	observation[int(RLFeature.GrowthSpeed)] = RLScale(PositionToF32(town.growthSpeed), 2)
	observation[int(RLFeature.MilestonesEarned)] = RLScale(f32(town.milestonesEarned), f32(TOWN_MILESTONE_TIER_COUNT))
	observation[int(RLFeature.MilestonesChosen)] = RLScale(f32(town.milestonesChosen), f32(TOWN_MILESTONE_TIER_COUNT))
	observation[int(RLFeature.PendingFromVillager)] = RLScale(f32(snapshot.pendingFromVillager), 20)
	observation[int(RLFeature.PendingToVillager)] = RLScale(f32(snapshot.pendingToVillager), 20)
	hall := TownHallSlot(w, snapshot.kingdom, capital)
	if hall >= 0 {
		maximum := PositionToF32(BuildingMaxHealth(w, hall))
		if maximum > 0 {
			observation[int(RLFeature.HallHealth)] = RLScale(PositionToF32(w.buildings.health[hall]), maximum)
		}
	}
	observation[int(RLFeature.Alarm)] = RLFlag(town.alarmActive)
	observation[int(RLFeature.Contact)] = RLFlag(KingdomsMet(w, snapshot.kingdom, snapshot.opponentKingdom))
	observation[int(RLFeature.AtWar)] = RLFlag(KingdomAtWar(w, snapshot.kingdom, snapshot.opponentKingdom))
	if snapshot.opponentTarget.town >= 0 {
		observation[int(RLFeature.OpponentTarget)] = 1
		observation[int(RLFeature.OpponentDX)] = clamp(2*f32(snapshot.opponentTarget.dx)/f32(w.maxX), -1, 1)
		observation[int(RLFeature.OpponentDY)] = clamp(2*f32(snapshot.opponentTarget.dy)/f32(w.maxY), -1, 1)
	}
	if snapshot.independentTarget.town >= 0 {
		observation[int(RLFeature.IndependentTarget)] = 1
		observation[int(RLFeature.IndependentDX)] = clamp(2*f32(snapshot.independentTarget.dx)/f32(w.maxX), -1, 1)
		observation[int(RLFeature.IndependentDY)] = clamp(2*f32(snapshot.independentTarget.dy)/f32(w.maxY), -1, 1)
	}
	observation[int(RLFeature.TownCount)] = RLScale(f32(KingdomTownCount(w, snapshot.kingdom)), 10)
	observation[int(RLFeature.MilestonePending)] = RLFlag(town.milestonePending)
	observation[int(RLFeature.AttackingOpponent)] = RLFlag(snapshot.opponentOrder >= 0)
	observation[int(RLFeature.AttackingIndependent)] = RLFlag(snapshot.independentOrder >= 0)
	walls, bridges, works, orderSources := 0, 0, 0, 0
	for townSlot in 0..<TOWN_CAPACITY {
		if !w.kingdoms[snapshot.kingdom].townUsed[townSlot] do continue
		held := &w.kingdoms[snapshot.kingdom].towns[townSlot]
		walls += held.buildingCounts[.Wall]
		bridges += held.buildingCounts[.Bridge]
		works += held.buildingCounts[.Watchtower]+held.buildingCounts[.Cannon]+
			held.buildingCounts[.GiantMortar]+held.buildingCounts[.FireworksGuild]+
			held.buildingCounts[.StarfallSpire]
		orderSources += held.buildingCounts[.MagicSchool]+held.buildingCounts[.SiegeWorkshop]+
			held.buildingCounts[.StarfallSpire]+held.buildingCounts[.FireworksGuild]+
			held.buildingCounts[.AlchemistWorkshop]+held.buildingCounts[.GiantMortar]+
			held.buildingCounts[.Harbor]
	}
	observation[int(RLFeature.Walls)] = RLScale(f32(walls), 24)
	observation[int(RLFeature.Bridges)] = RLScale(f32(bridges), 24)
	observation[int(RLFeature.Works)] = RLScale(f32(works), 8)
	observation[int(RLFeature.OrderSources)] = RLScale(f32(orderSources), 8)
	pendingSites := 0
	for siteSlot in 0..<COMBAT_SITE_CAPACITY {
		if w.combatSiteUsed[siteSlot] && w.combatSites.kingdom[siteSlot] == snapshot.kingdom do pendingSites += 1
	}
	observation[int(RLFeature.CombatSites)] = RLScale(f32(pendingSites), 8)
	observation[int(RLFeature.TechSeafaring)] = RLFlag(KingdomHasTech(w, snapshot.kingdom, .SeaPower))
	observation[int(RLFeature.TechProvisioning)] = RLFlag(KingdomHasTech(w, snapshot.kingdom, .CropRotation))
	observation[int(RLFeature.TechIndustry)] = RLFlag(KingdomHasTech(w, snapshot.kingdom, .Carpentry))
	observation[int(RLFeature.TechStatecraft)] = RLFlag(KingdomHasTech(w, snapshot.kingdom, .Charters))
	observation[int(RLFeature.TechWarfare)] = RLFlag(KingdomHasTech(w, snapshot.kingdom, .Drill))
}

RLObserve :: proc(w: ^World, kingdom, opponentKingdom: int, observation: ^[RL_OBSERVATION_WIDTH]f32) {
	if observation == nil do return
	observation^ = {}
	if w == nil do return
	snapshot := RLCollect(w, kingdom, opponentKingdom)
	RLEncode(w, &snapshot, observation)
}

RLLegalActions :: proc(w: ^World, kingdom, opponentKingdom: int, legal: ^[RL_ACTION_COUNT]bool) {
	if legal == nil do return
	legal^ = {}
	legal[int(RLAction.Wait)] = true
	if w == nil do return
	snapshot := RLCollect(w, kingdom, opponentKingdom)
	legal^, _ = RLCandidates(w, kingdom, opponentKingdom, &snapshot)
}

// Potential differences reward actual changes, not the acceptance or completion
// of an order. Terminal victory/defeat remains the dominant outcome reward.
RLPotential :: proc(observation: ^[RL_OBSERVATION_WIDTH]f32, profile: RLProfile) -> f32 {
	if observation[int(RLFeature.CapitalAlive)] == 0 do return 0
	military := min(1, observation[int(RLFeature.Knights)]+observation[int(RLFeature.OtherWarriors)])
	// A builder measures the town's capacity to gather wood and raise homes,
	// farms and training buildings. Farmers and water collectors only pay off
	// once a builder exists to build the fields they work and the growth speed
	// term below measures that output directly.
	builders := observation[int(RLFeature.Builders)]
	war := observation[int(RLFeature.AtWar)]
	attack := 0.5*(observation[int(RLFeature.AttackingOpponent)]+
		observation[int(RLFeature.AttackingIndependent)])
	return profile.population*observation[int(RLFeature.Population)]+
		profile.military*military+
		profile.food*(1-observation[int(RLFeature.FoodShortage)])+
		profile.water*(1-observation[int(RLFeature.WaterShortage)])+
		profile.growth*observation[int(RLFeature.GrowthSpeed)]+
		profile.builders*builders+
		profile.hall*observation[int(RLFeature.HallHealth)]+
		profile.milestones*observation[int(RLFeature.MilestonesChosen)]+
		profile.towns*observation[int(RLFeature.TownCount)]+
		profile.war*war+profile.attack*attack
}

// Nearest other playable kingdom, used as the single-opponent feature source.
RLNearestOpponent :: proc(w: ^World, kingdom: int) -> int {
	if w == nil || kingdom < 0 || kingdom >= KINGDOMS_CAPACITY || !w.kingdomUsed[kingdom] {
		return -1
	}
	own := &w.kingdoms[kingdom]
	if own.capitalSlot < 0 || !own.townUsed[own.capitalSlot] do return -1
	ownTown := &own.towns[own.capitalSlot]
	best := -1
	bestDistance: i64
	for other in 0..<KINGDOMS_CAPACITY {
		if other == kingdom || !w.kingdomUsed[other] do continue
		otherTownSlot := -1
		for townSlot in 0..<TOWN_CAPACITY {
			if w.kingdoms[other].townUsed[townSlot] {
				otherTownSlot = townSlot
				break
			}
		}
		if otherTownSlot < 0 do continue
		otherTown := &w.kingdoms[other].towns[otherTownSlot]
		dx := RLWrappedDelta(ownTown.x, otherTown.x, int(w.maxX))
		dy := RLWrappedDelta(ownTown.y, otherTown.y, int(w.maxY))
		distance := i64(dx)*i64(dx)+i64(dy)*i64(dy)
		if best < 0 || distance < bestDistance {
			best = other
			bestDistance = distance
		}
	}
	return best
}

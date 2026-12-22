package main

import "d32"

// The AI is intentionally built from the same orders a human uses. It never
// touches unit state directly, so swapping in an RL policy or a network
// controller later only means producing the same KingdomCommands.

// AI timer ranges in Q16.16 seconds.
AI_DECISION_MIN :: d32.Value(28*d32.SCALE/10) // 2.8
AI_DECISION_MAX :: d32.Value(54*d32.SCALE/10) // 5.4
AI_ORDER_MIN :: d32.Value(12*d32.SCALE)
AI_ORDER_MAX :: d32.Value(22*d32.SCALE)
AI_DIPLOMACY_MIN :: d32.Value(22*d32.SCALE)
AI_DIPLOMACY_MAX :: d32.Value(46*d32.SCALE)
AI_EXPAND_MIN :: d32.Value(9*d32.SCALE)
AI_EXPAND_MAX :: d32.Value(20*d32.SCALE)
// A realm gets a stretch of quiet to raise its first halls and fields before the
// map turns hostile. Ninety seconds of grace let the first war land while the
// capitals were still villages, so most matches were decided before any realm
// reached its third era.
AI_ATTACK_GRACE_SECONDS :: 150
AI_WAR_COMMIT_SECONDS :: 150
AI_TRUCE_SECONDS :: 180
// A war is not a single skirmish. Without a floor, a cautious realm sues for
// peace as soon as the commit window closes, so wars lasted about ninety
// seconds, fewer than the time a column needs to reach and storm a hall. Every
// match then churned through thirty wars and none of them decided anything.
AI_WAR_MIN_SECONDS :: 240
// An explorer only leaves once the town can spare the hands. Below this the
// scouts would starve the food and wood economy they are meant to protect.
AI_EXPLORER_MIN_CITIZENS :: 8
// How far a water-crossing realm searches for the next town site. Big islands
// put the nearest shore well beyond the old land-only radius of 46 tiles.
AI_SEA_FOUNDING_SPAN :: 140
// A raid party small enough to keep the town working but large enough to clear
// an independent town. Also the smallest army that is worth sending anywhere.
AI_RAID_MIN_WARRIORS :: 3


AIStateInit :: proc(w: ^World, kingdom: int) {
	seed := w.seed+u64(kingdom+1)*0x9E3779B97F4A7C15
	brain: AIBrain
	brain.aggression = WorldNoiseHashInt(kingdom, 3, seed)
	brain.expansion = WorldNoiseHashInt(kingdom, 11, seed)
	brain.decisionTimer = d32.Add(
		d32.FromRatio(8, 10),
		d32.Mul(PositionFromF32(WorldNoiseHash(kingdom, 17, seed)), d32.FromInt(2)),
	)
	brain.orderTimer = d32.Add(
		d32.FromInt(6),
		d32.Mul(PositionFromF32(WorldNoiseHash(kingdom, 29, seed)), d32.FromInt(8)),
	)
	brain.diplomacyTimer = d32.Add(
		d32.FromInt(8),
		d32.Mul(PositionFromF32(WorldNoiseHash(kingdom, 19, seed)), d32.FromInt(18)),
	)
	brain.expandTimer = d32.Add(
		d32.FromInt(5),
		d32.Mul(PositionFromF32(WorldNoiseHash(kingdom, 23, seed)), d32.FromInt(10)),
	)
	brain.warCommitUntilTick = 0
	brain.truceUntilTick = 0
	brain.truceKingdom = -1
	w.controllers[kingdom] = brain
}

// Random values use a Q scale of one million, matching the original float rolls.
AI_RANDOM_Q :: 1_000_000

AIRandomQ :: proc(w: ^World, kingdom, salt: int) -> u64 {
	#assert(TOWN_SIMULATION_STEP*4 == 1)
	value := u64(kingdom)*0x9E3779B97F4A7C15 ~
		(u64(salt)+WorldCurrentTick(w))*0xBF58476D1CE4E5B9 ~
		(w.seed+0xA1C0DE)
	value = (value ~ (value >> 30))*0xBF58476D1CE4E5B9
	value = (value ~ (value >> 27))*0x94D049BB133111EB
	value = value ~ (value >> 31)
	return value % AI_RANDOM_Q
}

AIRandom :: proc(w: ^World, kingdom, salt: int) -> d32.Value {
	return d32.FromRatio(i32(AIRandomQ(w, kingdom, salt)), i32(AI_RANDOM_Q))
}

AIBrainTimersUpdate :: proc(w: ^World, kingdom: int, deltaTime: f32, brain: ^AIBrain) -> (
	decide, orders, diplomacy, expand: bool,
) {
	if brain == nil do return

	step := PositionFromF32(deltaTime)
	brain.decisionTimer = max(d32.Sub(brain.decisionTimer, step), d32.ZERO)
	brain.orderTimer = max(d32.Sub(brain.orderTimer, step), d32.ZERO)
	brain.diplomacyTimer = max(d32.Sub(brain.diplomacyTimer, step), d32.ZERO)
	brain.expandTimer = max(d32.Sub(brain.expandTimer, step), d32.ZERO)

	if brain.decisionTimer <= d32.ZERO {
		brain.decisionTimer = d32.Add(
			AI_DECISION_MIN,
			d32.Mul(AIRandom(w, kingdom, 31), d32.Sub(AI_DECISION_MAX, AI_DECISION_MIN)),
		)
		decide = true
	}
	if brain.orderTimer <= d32.ZERO {
		brain.orderTimer = d32.Add(
			AI_ORDER_MIN,
			d32.Mul(AIRandom(w, kingdom, 43), d32.Sub(AI_ORDER_MAX, AI_ORDER_MIN)),
		)
		orders = true
	}
	if brain.diplomacyTimer <= d32.ZERO {
		brain.diplomacyTimer = d32.Add(
			AI_DIPLOMACY_MIN,
			d32.Mul(AIRandom(w, kingdom, 37), d32.Sub(AI_DIPLOMACY_MAX, AI_DIPLOMACY_MIN)),
		)
		diplomacy = true
	}
	if brain.expandTimer <= d32.ZERO {
		brain.expandTimer = d32.Add(
			AI_EXPAND_MIN,
			d32.Mul(AIRandom(w, kingdom, 41), d32.Sub(AI_EXPAND_MAX, AI_EXPAND_MIN)),
		)
		expand = true
	}
	return
}

AIControllerUpdate :: proc(w: ^World, kingdom: int, deltaTime: f32, brain: ^AIBrain) {
	decide, orders, diplomacy, expand := AIBrainTimersUpdate(w, kingdom, deltaTime, brain)
	if decide do AIDecide(w, kingdom, brain)
	if orders do AIUseOrders(w, kingdom)
	if diplomacy do AIDiplomacy(w, kingdom, brain)
	if expand do AIExpand(w, kingdom, brain)
}

AIDecide :: proc(w: ^World, kingdom: int, brain: ^AIBrain) {
	counts: [TOWN_CAPACITY][UnitKind]int
	for unitSlot in 0 ..< w.unitHighWater {
		if !w.unitUsed[unitSlot] || w.units[unitSlot].type == nil do continue
		if w.units[unitSlot].kingdome != kingdom do continue
		townSlot := w.units[unitSlot].town
		if townSlot < 0 || townSlot >= TOWN_CAPACITY do continue
		counts[townSlot][UnitKindOf(w.units[unitSlot].type)] += 1
	}

	for townSlot in 0 ..< TOWN_CAPACITY {
		if !w.kingdoms[kingdom].townUsed[townSlot] do continue
		town := &w.kingdoms[kingdom].towns[townSlot]

		if town.milestonePending {
			option := AIChooseMilestoneOption(w, kingdom, townSlot, brain)
			KingdomIssueCommand(
				w,
				kingdom,
				CommandChooseMilestone{town = townSlot, option = option},
			)
		}

		AITownEconomy(w, kingdom, townSlot, &counts[townSlot], brain)
		AITryCombatBuilding(w, kingdom, townSlot, &counts[townSlot], brain)
	}
	AITechUpdate(w, kingdom, brain)
}

AITechUpdate :: proc(w: ^World, kingdom: int, brain: ^AIBrain) {
	if KingdomInsight(w, kingdom) <= 0 do return
	priorities: [5]CrownBranch = {.Warfare, .Provisioning, .Industry, .Statecraft, .Seafaring}
	if KingdomHasWar(w, kingdom) {
		priorities = {.Warfare, .Industry, .Statecraft, .Provisioning, .Seafaring}
	}
	// A coastal people lives off the water, and a people nobody can walk to
	// needs it to ever meet anyone at all. Both put Seafaring first.
	if w.kingdoms[kingdom].coastalTownCount > 0 || AIStranded(w, kingdom, brain) {
		priorities = {.Seafaring, .Warfare, .Provisioning, .Industry, .Statecraft}
	}

	for _ in 0..<3 {
		unlockedAny := false
		for branch in priorities {
			if !AITechBranchAvailable(w, kingdom, branch) do continue
			if KingdomIssueCommand(w, kingdom, CommandAdvanceTech{branch = branch}) {
				unlockedAny = true
				break
			}
		}
		if !unlockedAny do break
	}
}

// One Crown Insight in the branch the caller picked. The scripted brain spends
// by its own priority list and the policy spends by action; both end up here, so
// a learned realm researches exactly the way a player does.
AIAdvanceTech :: proc(w: ^World, kingdom: int, branch: CrownBranch) -> bool {
	for tech in CROWN_BRANCH_TECHS[branch] {
		if !KingdomCanUnlockTech(w, kingdom, tech) do continue
		return KingdomUnlockTech(w, kingdom, tech)
	}
	return false
}

// Would spending a point in this branch do anything? Used for the legal mask, so
// it must not mutate the world.
AITechBranchAvailable :: proc(w: ^World, kingdom: int, branch: CrownBranch) -> bool {
	for tech in CROWN_BRANCH_TECHS[branch] {
		if KingdomCanUnlockTech(w, kingdom, tech) do return true
	}
	return false
}

// An own town that is being attacked and is not already covered by the capital's
// warriors, or -1. A town holds one order, so this is also how a defender decides
// between marching out and holding the wall.
AIDefendTarget :: proc(w: ^World, kingdom, fromTown: int) -> int {
	if !WorldTownExists(w, kingdom, fromTown) do return -1
	from := &w.kingdoms[kingdom].towns[fromTown]
	best := -1
	bestThreats := 0
	for townSlot in 0 ..< TOWN_CAPACITY {
		if !w.kingdoms[kingdom].townUsed[townSlot] || townSlot == fromTown do continue
		town := &w.kingdoms[kingdom].towns[townSlot]
		if from.defendOrders[kingdom][townSlot] do continue
		threats := 0
		for other in 0 ..< KINGDOM_SLOTS {
			if other == kingdom do continue
			for attackerTown in 0 ..< TOWN_CAPACITY {
				if town.attackedBy[other][attackerTown] do threats += 1
			}
		}
		if threats == 0 && town.alarmActive do threats = 1
		if threats <= bestThreats do continue
		best = townSlot
		bestThreats = threats
	}
	return best
}

// An existing defend order the capital can withdraw, or -1.
AIExistingDefendTarget :: proc(w: ^World, kingdom, fromTown: int) -> int {
	if !WorldTownExists(w, kingdom, fromTown) do return -1
	from := &w.kingdoms[kingdom].towns[fromTown]
	for townSlot in 0 ..< TOWN_CAPACITY {
		if from.defendOrders[kingdom][townSlot] do return townSlot
	}
	return -1
}

// How often the stranded probe reruns. Terrain and holdings change slowly, and
// the probe walks the whole landmass, so five minutes is plenty.
AI_LAND_ROUTE_INTERVAL :: u64(1200)

// True when the capital can still walk to a living rival's town. A kingdom with
// no rivals is not stranded; it simply has nothing to reach yet.
AIKingdomLandRoute :: proc(w: ^World, kingdom: int) -> bool {
	capital := w.kingdoms[kingdom].capitalSlot
	if capital < 0 || !w.kingdoms[kingdom].townUsed[capital] do return true
	startX, startY, startFound := UnitFindTownReturnPoint(w, kingdom, capital)
	if !startFound do return true
	path: [dynamic]int
	defer delete(path)
	for other in 0..<KINGDOMS_CAPACITY {
		if other == kingdom || other == NEUTRAL_KINGDOM || !w.kingdomUsed[other] do continue
		for townSlot in 0..<TOWN_CAPACITY {
			if !w.kingdoms[other].townUsed[townSlot] do continue
			goalX, goalY, goalFound := UnitFindTownReturnPoint(w, other, townSlot)
			if !goalFound do continue
			clear(&path)
			// Knights are the reference land unit: they cross water only with
			// Sea Power, so this is exactly the "can we march there" question.
			if AStar(w, Knight{}, kingdom, startX, startY, goalX, goalY, &path) {
				return true
			}
		}
	}
	return false
}

// A stranded kingdom cannot reach any rival on foot. Water crossing is then a
// precondition for the whole match, not a luxury, so it is researched first.
AIStranded :: proc(w: ^World, kingdom: int, brain: ^AIBrain) -> bool {
	if brain == nil do return false
	if KingdomHasTech(w, kingdom, .SeaPower) do return false
	now := WorldCurrentTick(w)
	if brain.landRouteValid && now < brain.landRouteTick+AI_LAND_ROUTE_INTERVAL {
		return !brain.landRouteOpen
	}
	brain.landRouteValid = true
	brain.landRouteTick = now
	brain.landRouteOpen = AIKingdomLandRoute(w, kingdom)
	return !brain.landRouteOpen
}

// Strongest first. Every source fires once per cooldown, so the AI spends its
// rare orders before falling back to mortars and naval utility.
AI_ORDER_PRIORITY := [len(ALL_ORDER_KINDS)]OrderKind{
	.Starfall,
	.NapalmBarrage,
	.SiegeTremor,
	.WaterBomber,
	.MiasmaBarrage,
	.GlacierShell,
	.GiantMortar,
	.Blockade,
}

AIUseOrders :: proc(w: ^World, kingdom: int) {
	if !KingdomHasWar(w, kingdom) do return
	for kind in AI_ORDER_PRIORITY {
		x, y, targetOk := AIOrderTarget(w, kingdom, kind)
		if !targetOk do continue
		if KingdomIssueCommand(
			w,
			kingdom,
			CommandUseOrder{kind = kind, x = x, y = y},
		) {
			return
		}
	}
}

// Orders fall into two families that a player also thinks of separately: siege
// works that only damage enemies, and weather that damages everything standing
// in the circle. The learned contract offers one action per family, the scripted
// brain walks its own priority list, and both ask this table for targets.
AIOrderGroup :: enum {
	Siege,
	Weather,
}

AI_ORDER_GROUP_SIEGE := [3]OrderKind{.Starfall, .SiegeTremor, .GiantMortar}
AI_ORDER_GROUP_WEATHER := [4]OrderKind{.NapalmBarrage, .MiasmaBarrage, .GlacierShell, .WaterBomber}

AIOrderGroupKinds :: proc(group: AIOrderGroup) -> []OrderKind {
	switch group {
	case .Siege:
		return AI_ORDER_GROUP_SIEGE[:]
	case .Weather:
		return AI_ORDER_GROUP_WEATHER[:]
	}
	unreachable()
}

// The first ready order of a family and where it should land.
AIOrderGroupTarget :: proc(
	w: ^World,
	kingdom: int,
	group: AIOrderGroup,
) -> (kind: OrderKind, x, y: d32.Value, ok: bool) {
	for candidate in AIOrderGroupKinds(group) {
		targetX, targetY, targetOk := AIOrderTarget(w, kingdom, candidate)
		if !targetOk do continue
		return candidate, targetX, targetY, true
	}
	return .Starfall, 0, 0, false
}

// Where one order kind should land, or false when it has no business firing.
AIOrderTarget :: proc(w: ^World, kingdom: int, kind: OrderKind) -> (x, y: d32.Value, ok: bool) {
	if OrderSourceReadyCount(w, kingdom, kind) <= 0 do return 0, 0, false
	if kind == .Blockade do return AIBlockadeTarget(w, kingdom)
	if kind == .NapalmBarrage && WorldWeatherEffects(w).fireSpread < d32.HALF do return 0, 0, false
	hazard := kind == .GlacierShell || kind == .WaterBomber ||
		kind == .MiasmaBarrage || kind == .NapalmBarrage

	// Bombs used to fall on the middle of the nearest enemy town: a thousand hit
	// points of hall, while the army that would defend it stood outside. Damage
	// orders now look for the largest hostile cluster first and only fall back to
	// the town when the enemy has nothing in the field.
	clusterX, clusterY, clusterFound := AIHostileCluster(w, kingdom)
	if clusterFound && AIOrderAwayFromOwnTowns(w, kingdom, clusterX, clusterY) &&
		(!hazard || AIOrderHazardClear(w, kingdom, clusterX, clusterY, OrderRadius(kind))) {
		return clusterX, clusterY, true
	}
	for other in 0 ..< KINGDOMS_CAPACITY {
		if !KingdomAtWar(w, kingdom, other) do continue
		targetTown := AINearestTownOf(w, other, kingdom)
		if targetTown < 0 do continue
		town := &w.kingdoms[other].towns[targetTown]
		townX := d32.FromInt(i32(town.x+2))
		townY := d32.FromInt(i32(town.y+2))
		if hazard && !AIOrderHazardClear(w, kingdom, townX, townY, OrderRadius(kind)) do continue
		return townX, townY, true
	}
	return 0, 0, false
}

// Damage orders are only worth their cooldown when they land on troops. Find the
// densest knot of rival warriors: for each enemy warrior, count its neighbours
// inside a short span and keep the biggest group.
AI_ORDER_CLUSTER_MIN :: 3
AI_ORDER_CLUSTER_SPAN :: 4

AIHostileCluster :: proc(w: ^World, kingdom: int) -> (x, y: d32.Value, found: bool) {
	worldWidthRaw := i64(w.maxX)*d32.SCALE
	worldHeightRaw := i64(w.maxY)*d32.SCALE
	spanRaw := i64(AI_ORDER_CLUSTER_SPAN)*d32.SCALE
	spanSquared := u64(spanRaw) * u64(spanRaw)
	best := 0
	for unitSlot in 0 ..< w.unitHighWater {
		if !w.unitUsed[unitSlot] || w.units[unitSlot].type == nil do continue
		other := w.units[unitSlot].kingdome
		if other == kingdom || other == NEUTRAL_KINGDOM do continue
		if !KingdomAtWar(w, kingdom, other) do continue
		if UnitHiddenInside(w, unitSlot) do continue
		if !AIKindIsWarrior(UnitKindOf(w.units[unitSlot].type)) do continue
		count := 0
		for neighbour in 0 ..< w.unitHighWater {
			if !w.unitUsed[neighbour] || w.units[neighbour].type == nil do continue
			if w.units[neighbour].kingdome != other do continue
			if UnitHiddenInside(w, neighbour) do continue
			if !AIKindIsWarrior(UnitKindOf(w.units[neighbour].type)) do continue
			distanceSquared, valid := d32.WrappedDistanceSquared(
				w.units[unitSlot].x,
				w.units[unitSlot].y,
				w.units[neighbour].x,
				w.units[neighbour].y,
				worldWidthRaw,
				worldHeightRaw,
			)
			if !valid do continue
			if distanceSquared <= spanSquared do count += 1
		}
		if count >= AI_ORDER_CLUSTER_MIN && count > best {
			best = count
			x = w.units[unitSlot].x
			y = w.units[unitSlot].y
			found = true
		}
	}
	return x, y, found
}

// Never drop a barrage on our own rooftops.
AI_ORDER_OWN_TOWN_CLEARANCE :: 12

AIOrderAwayFromOwnTowns :: proc(w: ^World, kingdom: int, x, y: d32.Value) -> bool {
	worldWidthRaw := i64(w.maxX)*d32.SCALE
	worldHeightRaw := i64(w.maxY)*d32.SCALE
	clearanceRaw := i64(AI_ORDER_OWN_TOWN_CLEARANCE)*d32.SCALE
	clearanceSquared := u64(clearanceRaw) * u64(clearanceRaw)
	for townSlot in 0 ..< TOWN_CAPACITY {
		if !w.kingdoms[kingdom].townUsed[townSlot] do continue
		town := &w.kingdoms[kingdom].towns[townSlot]
		townX := d32.FromInt(i32(town.x+2))
		townY := d32.FromInt(i32(town.y+2))
		distanceSquared, valid := d32.WrappedDistanceSquared(
			townX,
			townY,
			x,
			y,
			worldWidthRaw,
			worldHeightRaw,
		)
		if !valid do continue
		if distanceSquared <= clearanceSquared do return false
	}
	return true
}

// Flood, gas, fire and ice ignore kingdoms. Do not drop one on the assault.
// Mortars, tremors and starfall are exempt: those only damage enemies.
AIOrderHazardClear :: proc(w: ^World, kingdom: int, x, y: d32.Value, radius: d32.Value) -> bool {
	worldWidthRaw := i64(w.maxX)*d32.SCALE
	worldHeightRaw := i64(w.maxY)*d32.SCALE
	radiusRaw := i64(d32.Raw(radius))
	radiusSquared := u64(radiusRaw)*u64(radiusRaw)
	for unitSlot in 0 ..< w.unitHighWater {
		if !w.unitUsed[unitSlot] || w.units[unitSlot].type == nil do continue
		if w.units[unitSlot].kingdome != kingdom do continue
		if UnitHiddenInside(w, unitSlot) do continue
		distanceSquared, valid := d32.WrappedDistanceSquared(
			w.units[unitSlot].x,
			w.units[unitSlot].y,
			x,
			y,
			worldWidthRaw,
			worldHeightRaw,
		)
		if !valid do continue
		if distanceSquared <= radiusSquared do return false
	}
	return true
}

// Blockades only matter on coastal towns that are not already cut off.
AIBlockadeTarget :: proc(w: ^World, kingdom: int) -> (x, y: d32.Value, ok: bool) {
	for other in 0 ..< KINGDOMS_CAPACITY {
		if !KingdomAtWar(w, kingdom, other) do continue
		targetTown := AINearestTownOf(w, other, kingdom, coastalOnly = true)
		if targetTown < 0 do continue
		town := &w.kingdoms[other].towns[targetTown]
		if town.blockadeUntilTick > WorldCurrentTick(w) do continue
		return d32.FromInt(i32(town.x+2)), d32.FromInt(i32(town.y+2)), true
	}
	return 0, 0, false
}

AIKindIsWarrior :: proc(kind: UnitKind) -> bool {
	switch kind {
	case .Knight, .Archer, .Mage, .Giant, .Turtle, .Catapult, .Rogue:
		return true
	case .Villager, .Builder, .CombatBuilder, .WaterCollector, .Farmer, .Explorer:
		return false
	}
	return false
}

AIPendingTo :: proc(w: ^World, kingdom, townSlot: int, to: UnitKind) -> int {
	town := &w.kingdoms[kingdom].towns[townSlot]
	pending := 0
	for job in town.conversions {
		if job.from == .Villager && job.to == to do pending += job.remaining
	}
	return pending
}

AIPendingMilitary :: proc(w: ^World, kingdom, townSlot: int) -> int {
	town := &w.kingdoms[kingdom].towns[townSlot]
	pending := 0
	for job in town.conversions {
		if job.from == .Villager && AIKindIsWarrior(job.to) do pending += job.remaining
	}
	return pending
}

AIQueueConversion :: proc(w: ^World, kingdom, townSlot: int, kind: UnitKind) -> bool {
	if !TownUnitAvailable(w, kingdom, townSlot, kind) do return false
	return KingdomIssueCommand(
		w,
		kingdom,
		CommandQueueConversion{town = townSlot, from = .Villager, to = kind, count = 1},
	)
}

AIWaterCollectorTarget :: proc(w: ^World, kingdom, townSlot: int) -> int {
	town := &w.kingdoms[kingdom].towns[townSlot]
	output := TownWaterCollectorOutput(TownWaterAccess(w, kingdom, townSlot))
	// The output is already Q16.16, so the workload stays an exact rational.
	outputRaw := i64(d32.Raw(output))
	if outputRaw <= 0 do return 0
	// ceil(citizens*0.025/output) becomes ceil(citizens/(40*output)), scaled by SCALE.
	numerator := i64(town.citizens)*d32.SCALE
	denominator := 40*outputRaw
	target := int((numerator+denominator-1)/denominator)
	return clamp(target, 1, max(1, town.citizens/4))
}

AIFarmerTarget :: proc(w: ^World, kingdom, townSlot: int) -> int {
	town := &w.kingdoms[kingdom].towns[townSlot]
	target := town.citizens/4
	if town.citizens%4 > 0 do target += 1
	if town.foodShortage > d32.HALF do target += 1
	// The old ten-farmer ceiling cannot feed the late growth eras. Let the
	// target scale with population while keeping the early-game floor.
	return clamp(target, 1, max(10, town.citizens/4))
}

AIMilitaryTarget :: proc(w: ^World, kingdom, townSlot: int, brain: ^AIBrain) -> int {
	town := &w.kingdoms[kingdom].towns[townSlot]
	economy := clamp(1+town.citizens/12, 1, 3)+
		AIFarmerTarget(w, kingdom, townSlot)+
		AIWaterCollectorTarget(w, kingdom, townSlot)
	target := max(3, town.citizens-economy)
	if brain.aggression > 650_000 do target += max(1, town.citizens/8)
	if KingdomHasWar(w, kingdom) do target += 3
	target = min(target, max(3, town.citizens*2/5))
	return clamp(target, 3, 24)
}

AIChooseWarriorKind :: proc(w: ^World, kingdom, townSlot: int) -> (UnitKind, bool) {
	candidates: [len(UnitKind)]UnitKind
	count := 0
	for kind in ALL_UNIT_KINDS {
		if !AIKindIsWarrior(kind) do continue
		if !TownUnitAvailable(w, kingdom, townSlot, kind) do continue
		candidates[count] = kind
		count += 1
	}
	if count == 0 do return .Villager, false
	roll := AIRandomQ(w, kingdom, 100+townSlot*7)
	return candidates[int(roll*u64(count)/AI_RANDOM_Q)], true
}

AITownEconomy :: proc(
	w: ^World,
	kingdom, townSlot: int,
	counts: ^[UnitKind]int,
	brain: ^AIBrain,
) {
	town := &w.kingdoms[kingdom].towns[townSlot]
	if town.citizens <= 0 do return

	committed := 0
	for job in town.conversions {
		if job.from == .Villager do committed += job.remaining
	}
	available := counts[.Villager]-committed
	// Villagers drive growth, so the economy only spends the part above a
	// reserve. The reserve used to be half the town, which a small town could
	// never pay: with three villagers nobody could become a farmer, so food
	// stalled, growth stalled and the town never left its first era. A quarter
	// reserves enough for growth while letting a young town staff itself.
	economyReserve := max(1, town.citizens/4)
	militaryReserve := max(1, town.citizens/4)
	// Keep a full settler party at home so the town can still pay the next
	// charter instead of converting every villager into a job.
	if KingdomFreeTownSlot(w, kingdom) >= 0 {
		economyReserve = max(economyReserve, TOWN_FOUNDING_SETTLERS)
		militaryReserve = max(militaryReserve, TOWN_FOUNDING_SETTLERS)
	}
	economyAllowed := available > economyReserve
	militaryAllowed := available > militaryReserve
	if !economyAllowed && !militaryAllowed do return

	buildersTarget := clamp(1+town.citizens/12, 1, 3)
	farmerTarget := AIFarmerTarget(w, kingdom, townSlot)
	waterTarget := AIWaterCollectorTarget(w, kingdom, townSlot)
	// A farmer without a field brings home no food. Until the town can place
	// another farmland, extra farmers only take villagers away from the builders
	// who would dig the field, so cap the target by the fields that exist or are
	// on the way, and lend the freed hands to construction.
	pendingFarmlands := TownConstructionKindCount(w, kingdom, townSlot, .Farmland)
	if fields := town.farmlands+pendingFarmlands+1; farmerTarget > fields {
		farmerTarget = fields
		buildersTarget = clamp(buildersTarget+1, 1, 4)
	}
	military := 0
	for kind in ALL_UNIT_KINDS {
		if AIKindIsWarrior(kind) do military += counts[kind]
	}
	militaryTarget := AIMilitaryTarget(w, kingdom, townSlot, brain)

	// Early essentials first, then a small army, then the rest of the economy.
	builderCount := counts[.Builder]+AIPendingTo(w, kingdom, townSlot, .Builder)
	if economyAllowed && builderCount < 1 {
		if AIQueueConversion(w, kingdom, townSlot, .Builder) do return
	}
	farmerCount := counts[.Farmer]+AIPendingTo(w, kingdom, townSlot, .Farmer)
	if economyAllowed && farmerCount < 1 {
		if AIQueueConversion(w, kingdom, townSlot, .Farmer) do return
	}
	waterCount := counts[.WaterCollector]+AIPendingTo(w, kingdom, townSlot, .WaterCollector)
	if economyAllowed && waterTarget > 0 && waterCount < 1 {
		if AIQueueConversion(w, kingdom, townSlot, .WaterCollector) do return
	}

	// A people that has learned to cross water sends one explorer out. Sailing
	// to the next island is the only way this kingdom ever learns where its
	// neighbours live, and contact is what makes war possible at all.
	explorerCount := counts[.Explorer]+AIPendingTo(w, kingdom, townSlot, .Explorer)
	explorerLimit := 1
	if UnitCanCrossWater(w, Explorer{}, kingdom) {
		// A realm that can sail needs more than one pair of eyes: the second
		// boat roughly doubles the chance of meeting a neighbour in a match.
		explorerLimit = 2
	}
	if economyAllowed && explorerCount < explorerLimit && town.citizens >= AI_EXPLORER_MIN_CITIZENS &&
		UnitCanCrossWater(w, Explorer{}, kingdom) {
		if AIQueueConversion(w, kingdom, townSlot, .Explorer) do return
	}

	earlyMilitary := 2
	if brain.aggression > 650_000 do earlyMilitary = 3
	// Feed the town before arming it. A town that has no farmer and no water
	// collector grows at the minimum speed, and a town that grows that slowly
	// never earns a milestone, so it never buys a technology either. The army
	// waits at a token garrison instead of disappearing.
	if farmerCount < 1 || waterCount < 1 {
		militaryTarget = min(militaryTarget, earlyMilitary)
	}
	if militaryAllowed && military+AIPendingMilitary(w, kingdom, townSlot) < earlyMilitary {
		if kind, ok := AIChooseWarriorKind(w, kingdom, townSlot); ok {
			if AIQueueConversion(w, kingdom, townSlot, kind) do return
		}
	}

	if economyAllowed && builderCount < buildersTarget {
		if AIQueueConversion(w, kingdom, townSlot, .Builder) do return
	}
	if economyAllowed && farmerCount < farmerTarget {
		if AIQueueConversion(w, kingdom, townSlot, .Farmer) do return
	}
	if economyAllowed && waterTarget > 0 && waterCount < waterTarget {
		if AIQueueConversion(w, kingdom, townSlot, .WaterCollector) do return
	}

	// Fill whichever role is furthest behind its target. This keeps a growing
	// army from being starved by the constantly growing economy targets.
	bestPriority: f32 = 0
	bestRole: UnitKind = .Villager
	bestMilitary := false

	if buildersTarget > 0 && builderCount < buildersTarget && economyAllowed {
		priority := f32(buildersTarget-builderCount)/f32(buildersTarget)
		if priority > bestPriority {
			bestPriority = priority
			bestRole = .Builder
		}
	}
	if farmerTarget > 0 && farmerCount < farmerTarget && economyAllowed {
		priority := f32(farmerTarget-farmerCount)/f32(farmerTarget)
		if priority > bestPriority {
			bestPriority = priority
			bestRole = .Farmer
		}
	}
	if waterTarget > 0 && waterCount < waterTarget && economyAllowed {
		priority := f32(waterTarget-waterCount)/f32(waterTarget)
		if priority > bestPriority {
			bestPriority = priority
			bestRole = .WaterCollector
		}
	}
	militaryCount := military+AIPendingMilitary(w, kingdom, townSlot)
	if militaryAllowed && militaryCount < militaryTarget {
		priority := f32(militaryTarget-militaryCount)/f32(militaryTarget)
		if priority > bestPriority {
			bestPriority = priority
			bestMilitary = true
		}
	}

	if bestMilitary {
		if kind, ok := AIChooseWarriorKind(w, kingdom, townSlot); ok {
			if AIQueueConversion(w, kingdom, townSlot, kind) do return
		}
	} else if bestRole != .Villager {
		if AIQueueConversion(w, kingdom, townSlot, bestRole) do return
	}

	if AIWantsCombatBuilder(w, kingdom, townSlot, brain) {
		target := AICombatBuilderTarget(w, kingdom, townSlot, brain)
		active := counts[.CombatBuilder]+AIPendingTo(w, kingdom, townSlot, .CombatBuilder)
		if active < target {
			_ = AIQueueConversion(w, kingdom, townSlot, .CombatBuilder)
		}
	}
}

// What an unlock opens, not how many unit kinds the tier happens to list.
// Order sources are the only way the high orders reach the field, movement
// decides whether a realm can leave its island at all, and fortifications
// change what an army can do to a town. Weighting units alone made every tier
// with the same warrior count a coin flip, so a realm that won the flip for
// Rangers never built a bridge, a wall or a cannon in its life.
AIUnlockValue :: proc(kind: BuildingKind) -> int {
	switch kind {
	case .Bridge:
		return 3
	case .MagicSchool, .AlchemistWorkshop, .SiegeWorkshop, .FireworksGuild, .StarfallSpire, .Harbor, .GiantMortar:
		return 2
	case .Wall, .Cannon, .Watchtower, .ArcheryRange, .GiantPen, .TurtlePen, .ThievesGuild:
		return 1
	case .Path, .Granary, .TownHall, .Home, .Farmland, .DistrictHall:
		return 0
	}
	unreachable()
}

MilestoneOptionWeight :: proc(option: MilestoneOption) -> int {
	weight := 0
	for kind in UnitKind {
		if kind in option.units && AIKindIsWarrior(kind) do weight += 2
	}
	for kind in BuildingKind {
		if kind in option.unlocks do weight += AIUnlockValue(kind)
	}
	return weight
}

AIChooseMilestoneOption :: proc(
	w: ^World,
	kingdom, townSlot: int,
	brain: ^AIBrain,
) -> int {
	town := &w.kingdoms[kingdom].towns[townSlot]
	if town.milestonesChosen >= TOWN_MILESTONE_TIER_COUNT do return 0

	optionA := TOWN_ERA_REWARDS[town.milestonesChosen][0]
	optionB := TOWN_ERA_REWARDS[town.milestonesChosen][1]
	// A realm that cannot walk to anyone takes the bridge every time: in that
	// match no other reward in the tier changes anything as much as the ability
	// to leave home, and it is the difference between a rival that can be met
	// and one that is never seen again.
	if AIStranded(w, kingdom, brain) {
		bridgeA := .Bridge in optionA.unlocks
		bridgeB := .Bridge in optionB.unlocks
		if bridgeA && !bridgeB do return 0
		if bridgeB && !bridgeA do return 1
	}
	weightA := MilestoneOptionWeight(optionA)
	weightB := MilestoneOptionWeight(optionB)

	prefer := 0
	if brain.aggression > 550_000 {
		if weightB > weightA do prefer = 1
	} else {
		if weightA > weightB do prefer = 1
	}
	if AIRandomQ(w, kingdom, 211+townSlot*13) < 180_000 do prefer = 1-prefer
	return prefer
}

AI_COMBAT_WORK_KINDS := [5]BuildingKind{.Watchtower, .Cannon, .GiantMortar, .FireworksGuild, .StarfallSpire}

AICombatBuildingChoice :: proc(w: ^World, kingdom, townSlot: int) -> (BuildingKind, bool) {
	town := &w.kingdoms[kingdom].towns[townSlot]
	for kind in AI_COMBAT_WORK_KINDS {
		if !(kind in town.unlockedBuildings) do continue
		if town.buildingCounts[kind] > 0 do continue
		if AICombatSitePending(w, kingdom, townSlot, kind) do continue
		return kind, true
	}
	return .Wall, false
}

// Engineers are villagers too, so the town only converts another one when there
// is real work queued. A chain and a tower at the same time need two pairs of
// hands; one engineer would starve the other work for the length of a crossing.
AICombatBuilderTarget :: proc(w: ^World, kingdom, townSlot: int, brain: ^AIBrain) -> int {
	target := 1
	if AIBridgeNeeded(w, kingdom, townSlot, brain) do target = 2
	pending := 0
	for slot in 0 ..< COMBAT_SITE_CAPACITY {
		if !w.combatSiteUsed[slot] || w.combatSites.kingdom[slot] != kingdom do continue
		pending += 1
	}
	if pending >= 2 do target = 2
	return target
}

AIWantsCombatBuilder :: proc(w: ^World, kingdom, townSlot: int, brain: ^AIBrain) -> bool {
	if AIBridgeNeeded(w, kingdom, townSlot, brain) do return true
	if _, _, wallOk := AIWallTarget(w, kingdom, townSlot); wallOk do return true
	if _, wanted := AICombatBuildingChoice(w, kingdom, townSlot); wanted do return true
	return false
}

AICombatSitePending :: proc(w: ^World, kingdom, townSlot: int, kind: BuildingKind) -> bool {
	for slot in 0 ..< COMBAT_SITE_CAPACITY {
		if !w.combatSiteUsed[slot] do continue
		if w.combatSites.kingdom[slot] != kingdom || w.combatSites.town[slot] != townSlot {
			continue
		}
		if w.combatSites.kind[slot] == kind do return true
	}
	return false
}

// ---------------------------------------------------------------------------
// Bridges
// ---------------------------------------------------------------------------

// A bridge chain is the only way a realm that cannot sail reaches a neighbour
// across water, and the game raises bridges one tile at a time because a
// builder has to stand beside the site. The planner therefore runs a short
// breadth-first search over water: it walks out from the shore (or from the end
// of a chain already standing), stops when it touches land that is closer to
// the goal, and returns the first water tile of that crossing.
AI_BRIDGE_TILES :: 48
AI_BRIDGE_PLAN_TICKS :: u64(24)
AI_BRIDGE_GIVE_UP_TICKS :: u64(4800)
AI_BRIDGE_PROGRESS :: 6
AI_BRIDGE_LEADING_MARGIN :: 6
AI_BRIDGE_SHORE_SCAN :: 10
AI_BRIDGE_SEARCH_NODES :: 640
AI_BRIDGE_SEEDS :: 128
AI_BRIDGE_DIRECTIONS := [4][2]int{{1, 0}, {-1, 0}, {0, 1}, {0, -1}}

AIBridgeStep :: struct {
	index:  int,
	parent: int,
	depth:  int,
	// The walkable tile this stretch of water starts from. The landing test
	// needs it: a shore you can already walk to is not the far side of a
	// crossing, it is your own coast.
	anchorX, anchorY: int,
}

// True when a land unit can already walk from one tile to the other. Bridges,
// own walls and paths all count, which is exactly the question being asked:
// would this bridge connect two places, or pave a coast that is already joined.
AIBridgeWalkReaches :: proc(w: ^World, kingdom, fromX, fromY, toX, toY: int) -> bool {
	if fromX == toX && fromY == toY do return true
	path: [dynamic]int
	defer delete(path)
	return AStar(w, Knight{}, kingdom, fromX, fromY, toX, toY, &path)
}

AIWrappedDelta :: proc(from, to, size: int) -> int {
	delta := to-from
	if delta > size/2 do delta -= size
	if delta < -size/2 do delta += size
	return delta
}

AIBridgeMark :: proc(bits: []u8, index: int) -> bool {
	byte := index/8
	mask := u8(1) << u8(index%8)
	if bits[byte] & mask != 0 do return true
	bits[byte] |= mask
	return false
}

// The nearest rival town is the goal. The chain is not scenery: it exists so
// that the army has somewhere to march.
AIBridgeGoal :: proc(w: ^World, kingdom: int) -> (x, y: int, ok: bool) {
	capital := w.kingdoms[kingdom].capitalSlot
	if capital < 0 || !w.kingdoms[kingdom].townUsed[capital] do return 0, 0, false
	originX, originY, originOk := UnitFindTownReturnPoint(w, kingdom, capital)
	if !originOk do return 0, 0, false
	bestDistance: i64
	for other in 0 ..< KINGDOMS_CAPACITY {
		if other == kingdom || other == NEUTRAL_KINGDOM || !w.kingdomUsed[other] do continue
		for townSlot in 0 ..< TOWN_CAPACITY {
			if !w.kingdoms[other].townUsed[townSlot] do continue
			townX, townY, townOk := UnitFindTownReturnPoint(w, other, townSlot)
			if !townOk do continue
			dx := i64(AIWrappedDelta(originX, townX, int(w.maxX)))
			dy := i64(AIWrappedDelta(originY, townY, int(w.maxY)))
			distance := dx*dx+dy*dy
			if ok && distance >= bestDistance do continue
			x, y, bestDistance, ok = townX, townY, distance, true
		}
	}
	return
}

// True when this realm needs a chain and has not just failed to find one.
AIBridgeNeeded :: proc(w: ^World, kingdom, townSlot: int, brain: ^AIBrain) -> bool {
	if brain == nil do return false
	town := &w.kingdoms[kingdom].towns[townSlot]
	if ! (.Bridge in town.unlockedBuildings) do return false
	// A realm that can sail, or that can already march to a rival, does not
	// pave the sea. Water crossing is a precondition, not a hobby. This is
	// cached, so it is also the cheapest reason to stop looking.
	if !AIStranded(w, kingdom, brain) do return false
	if brain.bridgeTiles >= AI_BRIDGE_TILES do return false
	if WorldCurrentTick(w) < brain.bridgeGaveUp+AI_BRIDGE_GIVE_UP_TICKS do return false
	capital := w.kingdoms[kingdom].capitalSlot
	if capital < 0 || !w.kingdoms[kingdom].townUsed[capital] do return false
	_, _, goalOk := AIBridgeGoal(w, kingdom)
	return goalOk
}

// The next tile of the crossing, the water still to cover, or false when no
// crossing is worth building.
AIBridgeNextTile :: proc(w: ^World, kingdom, townSlot: int) -> (x, y: int, span: int, ok: bool) {
	worldWidth, worldHeight := int(w.maxX), int(w.maxY)
	if worldWidth <= 0 || worldHeight <= 0 do return 0, 0, 0, false
	goalX, goalY, goalOk := AIBridgeGoal(w, kingdom)
	if !goalOk do return 0, 0, 0, false

	seeds: [AI_BRIDGE_SEEDS]int
	anchorX: [AI_BRIDGE_SEEDS]int
	anchorY: [AI_BRIDGE_SEEDS]int
	seedCount := 0
	// A standing chain seeds the search, so the realm extends one crossing
	// instead of paving every coastline it owns.
	for buildingSlot in 0 ..< BUILDING_CAPACITY {
		if !w.buildingUsed[buildingSlot] do continue
		if w.buildings.kingdom[buildingSlot] != kingdom do continue
		if BuildingKindOf(w.buildings[buildingSlot].type) != .Bridge do continue
		for dir in AI_BRIDGE_DIRECTIONS {
			if seedCount >= AI_BRIDGE_SEEDS do break
			nx := WorldWrapCoordinate(w.buildings.x[buildingSlot]+dir[0], worldWidth)
			ny := WorldWrapCoordinate(w.buildings.y[buildingSlot]+dir[1], worldHeight)
			if !TileIsWater(WorldTileAt(w, nx, ny).type) do continue
			if TownCombatConstructionFailure(w, kingdom, townSlot, .Bridge, nx, ny) != .None do continue
			seeds[seedCount] = nx*worldHeight+ny
			anchorX[seedCount] = w.buildings.x[buildingSlot]
			anchorY[seedCount] = w.buildings.y[buildingSlot]
			seedCount += 1
		}
	}
	if seedCount == 0 {
		town := &w.kingdoms[kingdom].towns[townSlot]
		for offsetY in -AI_BRIDGE_SHORE_SCAN ..< AI_BRIDGE_SHORE_SCAN {
			for offsetX in -AI_BRIDGE_SHORE_SCAN ..< AI_BRIDGE_SHORE_SCAN {
				if seedCount >= AI_BRIDGE_SEEDS do break
				nx := WorldWrapCoordinate(town.x+offsetX, worldWidth)
				ny := WorldWrapCoordinate(town.y+offsetY, worldHeight)
				if !TileIsWater(WorldTileAt(w, nx, ny).type) do continue
				shoreX, shoreY := 0, 0
				shore := false
				for dir in AI_BRIDGE_DIRECTIONS {
					sx := WorldWrapCoordinate(nx+dir[0], worldWidth)
					sy := WorldWrapCoordinate(ny+dir[1], worldHeight)
					if WorldTileWalkable(w, sx, sy, Knight{}, kingdom) {
						shore = true
						shoreX, shoreY = sx, sy
					}
				}
				if !shore do continue
				if TownCombatConstructionFailure(w, kingdom, townSlot, .Bridge, nx, ny) != .None do continue
				seeds[seedCount] = nx*worldHeight+ny
				anchorX[seedCount] = shoreX
				anchorY[seedCount] = shoreY
				seedCount += 1
			}
		}
	}
	if seedCount == 0 do return 0, 0, 0, false

	// Keep only the seeds on the leading edge: the shore, or the end of the
	// chain, that is already nearest the goal. Without this the search starts
	// from every water tile along the coast in turn, and the realm paves its
	// whole shoreline instead of building one road across.
	bestSeedDistance: i64
	seedDistances: [AI_BRIDGE_SEEDS]i64
	for seed, index in seeds[:seedCount] {
		dx := i64(AIWrappedDelta(seed/worldHeight, goalX, worldWidth))
		dy := i64(AIWrappedDelta(seed%worldHeight, goalY, worldHeight))
		seedDistances[index] = dx*dx+dy*dy
		if bestSeedDistance == 0 || seedDistances[index] < bestSeedDistance {
			bestSeedDistance = seedDistances[index]
		}
	}
	if bestSeedDistance == 0 do return 0, 0, 0, false
	leading: [AI_BRIDGE_SEEDS]int
	leadingCount := 0
	leadingMargin := i64(AI_BRIDGE_LEADING_MARGIN)*i64(AI_BRIDGE_LEADING_MARGIN)
	for seed, index in seeds[:seedCount] {
		if seedDistances[index] > bestSeedDistance+leadingMargin do continue
		leading[leadingCount] = seed
		leadingCount += 1
	}
	if leadingCount == 0 do return 0, 0, 0, false

	bits, allocationError := make([]u8, (worldWidth*worldHeight+7)/8)
	if allocationError != nil do return 0, 0, 0, false
	defer delete(bits)

	steps: [AI_BRIDGE_SEARCH_NODES]AIBridgeStep
	count := 0
	for seed, index in leading[:leadingCount] {
		if AIBridgeMark(bits, seed) do continue
		if count >= AI_BRIDGE_SEARCH_NODES do break
		anchorIndex := index
		for candidate, candidateIndex in seeds[:seedCount] {
			if candidate == seed {
				anchorIndex = candidateIndex
				break
			}
		}
		steps[count] = AIBridgeStep{
			index = seed, parent = -1, depth = 0,
			anchorX = anchorX[anchorIndex], anchorY = anchorY[anchorIndex],
		}
		count += 1
	}

	head := 0
	for head < count {
		step := steps[head]
		head += 1
		tileX := step.index/worldHeight
		tileY := step.index%worldHeight

		// Landing: water that touches walkable ground the realm cannot already
		// reach on foot, and closer to the goal than the shore the chain left.
		// Both tests matter. Without the reach test the chain hugs its own
		// coast, bridging parallel to a shore it could walk along; without the
		// progress test it bridges in a circle around its own island.
		for dir in AI_BRIDGE_DIRECTIONS {
			nx := WorldWrapCoordinate(tileX+dir[0], worldWidth)
			ny := WorldWrapCoordinate(tileY+dir[1], worldHeight)
			if !WorldTileWalkable(w, nx, ny, Knight{}, kingdom) do continue
			root := step
			for root.parent >= 0 do root = steps[root.parent]
			rootX := root.index/worldHeight
			rootY := root.index%worldHeight
			rootDX := i64(AIWrappedDelta(rootX, goalX, worldWidth))
			rootDY := i64(AIWrappedDelta(rootY, goalY, worldHeight))
			landDX := i64(AIWrappedDelta(nx, goalX, worldWidth))
			landDY := i64(AIWrappedDelta(ny, goalY, worldHeight))
			rootDistance := i64(AIIntegerSqrt(u64(rootDX*rootDX+rootDY*rootDY)))
			landDistance := i64(AIIntegerSqrt(u64(landDX*landDX+landDY*landDY)))
			if landDistance+AI_BRIDGE_PROGRESS > rootDistance do continue
			if AIBridgeWalkReaches(w, kingdom, step.anchorX, step.anchorY, nx, ny) do continue
			return rootX, rootY, step.depth+1, true
		}

		if step.depth+1 >= AI_BRIDGE_TILES do continue
		for dir in AI_BRIDGE_DIRECTIONS {
			if count >= AI_BRIDGE_SEARCH_NODES do break
			nx := WorldWrapCoordinate(tileX+dir[0], worldWidth)
			ny := WorldWrapCoordinate(tileY+dir[1], worldHeight)
			if !TileIsWater(WorldTileAt(w, nx, ny).type) do continue
			index := nx*worldHeight+ny
			if AIBridgeMark(bits, index) do continue
			steps[count] = AIBridgeStep{
				index = index, parent = head-1, depth = step.depth+1,
				anchorX = step.anchorX, anchorY = step.anchorY,
			}
			count += 1
		}
	}
	return 0, 0, 0, false
}

// ---------------------------------------------------------------------------
// Walls
// ---------------------------------------------------------------------------

// A wall ring is the cheapest thing in the game: one tile, two seconds, no
// wood. It also stops an army dead, so the AI grows one only where an army is
// already coming and only up to a budget, which turns into a screen on the
// threatened side and, after enough visits, most of a ring.
AI_WALL_RING_MIN :: 5
AI_WALL_RING_MAX :: 6
AI_WALL_TOWN_MAX :: 18
AI_WALL_THREAT_RADIUS :: 26

AIWallAdjacentOwn :: proc(w: ^World, kingdom, x, y: int) -> bool {
	worldWidth, worldHeight := int(w.maxX), int(w.maxY)
	for dir in AI_BRIDGE_DIRECTIONS {
		nx := WorldWrapCoordinate(x+dir[0], worldWidth)
		ny := WorldWrapCoordinate(y+dir[1], worldHeight)
		slot := w.tileBuilding[nx*worldHeight+ny]
		if slot < 0 || slot >= BUILDING_CAPACITY || !w.buildingUsed[slot] do continue
		if w.buildings.kingdom[slot] != kingdom do continue
		if BuildingKindOf(w.buildings[slot].type) == .Wall do return true
	}
	return false
}

AIWallTarget :: proc(w: ^World, kingdom, townSlot: int) -> (x, y: int, ok: bool) {
	if !WorldTownExists(w, kingdom, townSlot) do return 0, 0, false
	town := &w.kingdoms[kingdom].towns[townSlot]
	if town.buildingCounts[.Wall] >= AI_WALL_TOWN_MAX do return 0, 0, false
	worldWidth, worldHeight := int(w.maxX), int(w.maxY)

	// Which way is the threat? The wall goes between the hall and the army.
	threatX, threatY := 0, 0
	threatSquared: i64
	threatFound := false
	for unitSlot in 0 ..< w.unitHighWater {
		if !w.unitUsed[unitSlot] || w.units[unitSlot].type == nil do continue
		other := w.units[unitSlot].kingdome
		if other == kingdom || other == NEUTRAL_KINGDOM do continue
		if !KingdomAtWar(w, kingdom, other) do continue
		if !AIKindIsWarrior(UnitKindOf(w.units[unitSlot].type)) do continue
		if UnitHiddenInside(w, unitSlot) do continue
		dx := AIWrappedDelta(town.x, UnitTileX(w, unitSlot), worldWidth)
		dy := AIWrappedDelta(town.y, UnitTileY(w, unitSlot), worldHeight)
		if abs(dx) > AI_WALL_THREAT_RADIUS || abs(dy) > AI_WALL_THREAT_RADIUS do continue
		distance := i64(dx)*i64(dx)+i64(dy)*i64(dy)
		if threatFound && distance >= threatSquared do continue
		threatX, threatY, threatSquared = dx, dy, distance
		threatFound = true
	}
	if !threatFound do return 0, 0, false

	bestScore: i64
	for ring in AI_WALL_RING_MIN ..= AI_WALL_RING_MAX {
		for offsetY in -ring ..= ring {
			for offsetX in -ring ..= ring {
				if max(abs(offsetX), abs(offsetY)) != ring do continue
				score := i64(offsetX)*i64(threatX)+i64(offsetY)*i64(threatY)
				if score <= 0 do continue
				nx := WorldWrapCoordinate(town.x+offsetX, worldWidth)
				ny := WorldWrapCoordinate(town.y+offsetY, worldHeight)
				if TownCombatConstructionFailure(w, kingdom, townSlot, .Wall, nx, ny) != .None do continue
				// A screen, not a picket: join what stands, then face the army.
				if AIWallAdjacentOwn(w, kingdom, nx, ny) do score += 100_000
				if ok && score <= bestScore do continue
				bestScore = score
				x, y, ok = nx, ny, true
			}
		}
	}
	return
}

AITryCombatBuilding :: proc(
	w: ^World,
	kingdom, townSlot: int,
	counts: ^[UnitKind]int,
	brain: ^AIBrain,
) {
	if counts[.CombatBuilder] <= 0 do return
	now := WorldCurrentTick(w)

	// A bridge comes first: a chain is the one work that changes what the war is
	// about, and it must not queue behind a tower that can wait.
	if AIBridgeNeeded(w, kingdom, townSlot, brain) &&
		now >= brain.bridgeTick+AI_BRIDGE_PLAN_TICKS &&
		!AICombatSitePending(w, kingdom, townSlot, .Bridge) {
		brain.bridgeTick = now
		bridgeX, bridgeY, bridgeSpan, bridgeOk := AIBridgeNextTile(w, kingdom, townSlot)
		// Every hop is also a survey. A crossing wider than the budget that is
		// left is an ocean, not a strait, and no amount of engineering will
		// finish it: stop on the last islet instead of walking into the sea.
		if bridgeOk && bridgeSpan > AI_BRIDGE_TILES-brain.bridgeTiles do bridgeOk = false
		if bridgeOk {
			brain.bridgeTiles += 1
			if KingdomIssueCommand(
				w,
				kingdom,
				CommandBuildCombat{town = townSlot, kind = .Bridge, x = bridgeX, y = bridgeY},
			) {
				return
			}
		} else {
			// The water is too wide, or the far shore is not where we think.
			// Rest the plan instead of retrying the same search every pass.
			brain.bridgeTiles = 0
			brain.bridgeGaveUp = now
		}
	}

	if wallX, wallY, wallOk := AIWallTarget(w, kingdom, townSlot); wallOk {
		if KingdomIssueCommand(
			w,
			kingdom,
			CommandBuildCombat{town = townSlot, kind = .Wall, x = wallX, y = wallY},
		) {
			return
		}
	}

	kind, wanted := AICombatBuildingChoice(w, kingdom, townSlot)
	if !wanted do return
	if x, y, placed := AICombatWorkSite(w, kingdom, townSlot, kind); placed {
		_ = KingdomIssueCommand(
			w,
			kingdom,
			CommandBuildCombat{town = townSlot, kind = kind, x = x, y = y},
		)
	}
}

// The ring search a standing work uses: the first valid tile within a short
// radius of the hall, seeded from the world hash so it stays deterministic.
AICombatWorkSite :: proc(w: ^World, kingdom, townSlot: int, kind: BuildingKind) -> (x, y: int, ok: bool) {
	town := &w.kingdoms[kingdom].towns[townSlot]
	width, height := BuildingTileSize(BuildingTypeFromKind(kind))
	for attempt in 0 ..< 12 {
		angle := d32.FromRatio(i32(WorldNoiseHashInt(kingdom*17+townSlot, attempt, w.seed+0xC0B1)), AI_RANDOM_Q)
		distance := d32.Add(d32.FromInt(6), d32.FromRatio(i32(WorldNoiseHashInt(attempt, kingdom, w.seed+0xC0B2))*7, AI_RANDOM_Q))
		sine, cosine := d32.SinCos(angle)
		candidateX := WorldWrapCoordinate(int((i64(town.x+2)*d32.SCALE+i64(d32.Raw(d32.Mul(cosine, distance))))/d32.SCALE)-width/2, int(w.maxX))
		candidateY := WorldWrapCoordinate(int((i64(town.y+2)*d32.SCALE+i64(d32.Raw(d32.Mul(sine, distance))))/d32.SCALE)-height/2, int(w.maxY))
		if TownCombatConstructionFailure(w, kingdom, townSlot, kind, candidateX, candidateY) != .None do continue
		return candidateX, candidateY, true
	}
	return 0, 0, false
}

// One bridge tile, if this realm can reach one and has the engineer to raise it.
// Shared by the scripted planner and the learned contract so both place their
// crossings the same way.
AIBridgePlacement :: proc(w: ^World, kingdom, townSlot: int) -> (x, y: int, ok: bool) {
	if !WorldTownExists(w, kingdom, townSlot) do return 0, 0, false
	town := &w.kingdoms[kingdom].towns[townSlot]
	if ! (.Bridge in town.unlockedBuildings) do return 0, 0, false
	if AICombatSitePending(w, kingdom, townSlot, .Bridge) do return 0, 0, false
	bridgeX, bridgeY, _, bridgeOk := AIBridgeNextTile(w, kingdom, townSlot)
	return bridgeX, bridgeY, bridgeOk
}

AITownCount :: proc(w: ^World, kingdom: int) -> int {
	count := 0
	for townSlot in 0 ..< TOWN_CAPACITY {
		if w.kingdoms[kingdom].townUsed[townSlot] do count += 1
	}
	return count
}

AIMilitaryCount :: proc(w: ^World, kingdom: int) -> int {
	count := 0
	for unitSlot in 0 ..< w.unitHighWater {
		if !w.unitUsed[unitSlot] || w.units[unitSlot].type == nil do continue
		if w.units[unitSlot].kingdome != kingdom do continue
		if AIKindIsWarrior(UnitKindOf(w.units[unitSlot].type)) do count += 1
	}
	return count
}

KingdomHasWar :: proc(w: ^World, kingdom: int) -> bool {
	for other in 0 ..< KINGDOMS_CAPACITY {
		if KingdomAtWar(w, kingdom, other) do return true
	}
	return false
}

AINearestTownOf :: proc(w: ^World, kingdom, fromKingdom: int, coastalOnly := false) -> int {
	if !w.kingdomUsed[fromKingdom] do return -1
	centerTown := w.kingdoms[fromKingdom].capitalSlot
	if centerTown < 0 || !w.kingdoms[fromKingdom].townUsed[centerTown] {
		centerTown = -1
		for townSlot in 0 ..< TOWN_CAPACITY {
			if w.kingdoms[fromKingdom].townUsed[townSlot] {
				centerTown = townSlot
				break
			}
		}
	}
	if centerTown < 0 do return -1
	center := &w.kingdoms[fromKingdom].towns[centerTown]
	width := i64(w.maxX)*d32.SCALE
	height := i64(w.maxY)*d32.SCALE
	// Both town centers have the same offset, which cancels in the distance.
	centerX := d32.FromInt(i32(WorldWrapCoordinate(center.x, int(w.maxX))))
	centerY := d32.FromInt(i32(WorldWrapCoordinate(center.y, int(w.maxY))))
	best := -1
	bestDistance: u64 = 0
	for townSlot in 0 ..< TOWN_CAPACITY {
		if !w.kingdoms[kingdom].townUsed[townSlot] do continue
		if coastalOnly && !TownIsCoastal(w, kingdom, townSlot) do continue
		town := &w.kingdoms[kingdom].towns[townSlot]
		townX := d32.FromInt(i32(WorldWrapCoordinate(town.x, int(w.maxX))))
		townY := d32.FromInt(i32(WorldWrapCoordinate(town.y, int(w.maxY))))
		distance, valid := d32.WrappedDistanceSquared(centerX, centerY, townX, townY, width, height)
		assert(valid)
		if best < 0 || distance < bestDistance {
			best = townSlot
			bestDistance = distance
		}
	}
	return best
}

AIIntegerSqrt :: proc(value: u64) -> u64 {
	if value == 0 do return 0
	root := value
	next := (root+1)/2
	for next < root {
		root = next
		next = (root+value/root)/2
	}
	return root
}

AIPickWarTarget :: proc(
	w: ^World,
	kingdom, ownMilitary: int,
	ownCapitalX, ownCapitalY: int,
	brain: ^AIBrain,
) -> int {
	best := -1
	bestScore: i64 = 0
	capitalX := d32.FromInt(i32(WorldWrapCoordinate(ownCapitalX, int(w.maxX))))
	capitalY := d32.FromInt(i32(WorldWrapCoordinate(ownCapitalY, int(w.maxY))))
	for other in 0 ..< KINGDOMS_CAPACITY {
		if !KingdomCanDeclareWar(w, kingdom, other) do continue
		if other == brain.truceKingdom && WorldCurrentTick(w) < brain.truceUntilTick do continue
		targetTown := AINearestTownOf(w, other, kingdom)
		if targetTown < 0 do continue

		town := &w.kingdoms[other].towns[targetTown]
		townX := d32.FromInt(i32(WorldWrapCoordinate(town.x, int(w.maxX))))
		townY := d32.FromInt(i32(WorldWrapCoordinate(town.y, int(w.maxY))))
		distanceSquared, valid := d32.WrappedDistanceSquared(capitalX, capitalY, townX, townY, i64(w.maxX)*d32.SCALE, i64(w.maxY)*d32.SCALE)
		assert(valid)
		distance := AIIntegerSqrt(distanceSquared)
		score := i64(ownMilitary)*AI_RANDOM_Q-i64(AIMilitaryCount(w, other))*1_100_000-
			i64(AITownCount(w, other))*4*AI_RANDOM_Q-i64(distance)*180_000/d32.SCALE+
			i64(WorldNoiseHashInt(kingdom, other, w.seed+0xA17))*4
		if best < 0 || score > bestScore {
			bestScore = score
			best = other
		}
	}
	return best
}

AIDiplomacy :: proc(w: ^World, kingdom: int, brain: ^AIBrain) {
	// Require whole-tick durations rather than silently truncating a deadline.
	#assert(f64(u64(AI_TRUCE_SECONDS/TOWN_SIMULATION_STEP)) == AI_TRUCE_SECONDS/TOWN_SIMULATION_STEP)
	#assert(f64(u64(AI_WAR_COMMIT_SECONDS/TOWN_SIMULATION_STEP)) == AI_WAR_COMMIT_SECONDS/TOWN_SIMULATION_STEP)
	#assert(f64(u64(AI_ATTACK_GRACE_SECONDS/TOWN_SIMULATION_STEP)) == AI_ATTACK_GRACE_SECONDS/TOWN_SIMULATION_STEP)
	if WorldCurrentTick(w) < u64(AI_ATTACK_GRACE_SECONDS/TOWN_SIMULATION_STEP) do return

	ownMilitary := AIMilitaryCount(w, kingdom)
	ownTowns := AITownCount(w, kingdom)
	if ownTowns <= 0 do return

	// Raiding an independent town sets the neutral war flag, but that is a
	// quarry, not a war. Counting it filled the one war slot a cautious brain
	// allows, so a realm that had cleared its independents never declared war on
	// a rival again and no match ever ended with an eliminated kingdom.
	warCount := 0
	bestWarEnemy := -1
	for other in 0 ..< KINGDOMS_CAPACITY {
		if other == NEUTRAL_KINGDOM do continue
		if !KingdomAtWar(w, kingdom, other) do continue
		warCount += 1
		if bestWarEnemy < 0 do bestWarEnemy = other
	}

	// Keep pressure on current enemies: each town sends its share of warriors
	// toward the nearest surviving enemy town.
	for other in 0 ..< KINGDOMS_CAPACITY {
		if other == NEUTRAL_KINGDOM do continue
		if !KingdomAtWar(w, kingdom, other) do continue
		targetTown := AINearestTownOf(w, other, kingdom)
		if targetTown < 0 do continue
		for townSlot in 0 ..< TOWN_CAPACITY {
			if !w.kingdoms[kingdom].townUsed[townSlot] do continue
			town := &w.kingdoms[kingdom].towns[townSlot]
			if town.orderCount >= 3 do continue
			KingdomIssueCommand(
				w,
				kingdom,
				CommandAttackTown{
					town = townSlot,
					targetKingdom = other,
					targetTown = targetTown,
				},
			)
		}
	}

	// Independents are every realm's first quarry. They sit close to a capital,
	// they never march out, and clearing one is how a young realm grows. Sending
	// the army out is also how a realm on its own island finally meets its
	// neighbours: contact needs two kingdoms in the same place, and before this
	// nobody ever left home unless a war had already been declared. Raiding is
	// what a realm does while it is alone: once it has met a rival the army is
	// needed for a real war, and a standing raid would occupy its only order.
	rivalMet := false
	for other in 0 ..< KINGDOMS_CAPACITY {
		if other == kingdom || other == NEUTRAL_KINGDOM || !w.kingdomUsed[other] do continue
		if KingdomsMet(w, kingdom, other) {
			rivalMet = true
			break
		}
	}
	if warCount == 0 && !rivalMet && ownMilitary >= AI_RAID_MIN_WARRIORS &&
		WorldCurrentTick(w) > brain.warCommitUntilTick {
		raidTown := AINearestTownOf(w, NEUTRAL_KINGDOM, kingdom)
		if raidTown >= 0 {
			for townSlot in 0 ..< TOWN_CAPACITY {
				if !w.kingdoms[kingdom].townUsed[townSlot] do continue
				town := &w.kingdoms[kingdom].towns[townSlot]
				if town.orderCount >= 1 do continue
				if KingdomIssueCommand(
					w,
					kingdom,
					CommandAttackTown{
						town = townSlot,
						targetKingdom = NEUTRAL_KINGDOM,
						targetTown = raidTown,
					},
				) {
					brain.warCommitUntilTick = WorldCurrentTick(w)+u64(AI_WAR_COMMIT_SECONDS/TOWN_SIMULATION_STEP)
				}
			}
		}
	}

	// A losing or cautious kingdom sues for peace, but only once the war has had
	// time to mean something and the attacker has had its march.
	if warCount > 0 && bestWarEnemy >= 0 && WorldCurrentTick(w) > brain.warCommitUntilTick &&
		WorldCurrentTick(w) >= w.kingdoms[kingdom].warStartTick[bestWarEnemy]+
			u64(AI_WAR_MIN_SECONDS/TOWN_SIMULATION_STEP) &&
		(brain.aggression < 550_000 || ownMilitary*2 < AIMilitaryCount(w, bestWarEnemy)) {
		roll := AIRandomQ(w, kingdom, 307)
		if roll < 350_000 {
			KingdomIssueCommand(w, kingdom, CommandMakePeace{other = bestWarEnemy})
			brain.truceKingdom = bestWarEnemy
			brain.truceUntilTick = WorldCurrentTick(w)+u64(AI_TRUCE_SECONDS/TOWN_SIMULATION_STEP)
			return
		}
	}

	maxWars := 1
	if brain.aggression > 650_000 do maxWars = 2
	if warCount >= maxWars do return
	if WorldCurrentTick(w) < brain.truceUntilTick do return

	capitalTown := w.kingdoms[kingdom].capitalSlot
	if capitalTown < 0 || !w.kingdoms[kingdom].townUsed[capitalTown] do return
	capital := &w.kingdoms[kingdom].towns[capitalTown]
	target := AIPickWarTarget(w, kingdom, ownMilitary, capital.x, capital.y, brain)
	if target < 0 do return
	minAttack := 3+ownTowns
	if brain.aggression > 650_000 do minAttack = 2+ownTowns
	if ownMilitary < minAttack do return
	roll := AIRandomQ(w, kingdom, 311)
	if roll*100 > 30*AI_RANDOM_Q+u64(brain.aggression)*55 do return

	targetTown := AINearestTownOf(w, target, kingdom)
	if targetTown < 0 do return
	// A town holds one order at a time. A leftover raid on an independent town
	// would keep the army at home through the whole war, so drop it first and
	// issue the war march on the next diplomacy pass.
	for townSlot in 0 ..< TOWN_CAPACITY {
		if !w.kingdoms[kingdom].townUsed[townSlot] do continue
		town := &w.kingdoms[kingdom].towns[townSlot]
		cleared := false
		for neutralSlot in 0 ..< TOWN_CAPACITY {
			if !town.attackOrders[NEUTRAL_KINGDOM][neutralSlot] do continue
			if KingdomIssueCommand(
				w,
				kingdom,
				CommandStopAttack{
					town = townSlot,
					targetKingdom = NEUTRAL_KINGDOM,
					targetTown = neutralSlot,
				},
			) {
				cleared = true
			}
		}
		if cleared do return
	}
	attacked := false
	for townSlot in 0 ..< TOWN_CAPACITY {
		if !w.kingdoms[kingdom].townUsed[townSlot] do continue
		if w.kingdoms[kingdom].towns[townSlot].orderCount >= 1 do continue
		if KingdomIssueCommand(
			w,
			kingdom,
			CommandAttackTown{town = townSlot, targetKingdom = target, targetTown = targetTown},
		) {
			attacked = true
		}
	}
	if attacked do brain.warCommitUntilTick = WorldCurrentTick(w)+u64(AI_WAR_COMMIT_SECONDS/TOWN_SIMULATION_STEP)
}

AIExpand :: proc(w: ^World, kingdom: int, brain: ^AIBrain) {
	maxTowns := 6+int(u64(brain.expansion)*6/AI_RANDOM_Q)
	if AITownCount(w, kingdom) >= maxTowns do return

	for townSlot in 0 ..< TOWN_CAPACITY {
		if !w.kingdoms[kingdom].townUsed[townSlot] do continue
		town := &w.kingdoms[kingdom].towns[townSlot]
		// A charter takes settlers, and a town that sends its people away before
		// it can spare them collapses: two towns of three citizens are weaker
		// than one town of eight. Found only when the mother keeps a full
		// settlement behind.
		if town.citizens < TOWN_FOUNDING_MIN_CITIZENS+TOWN_FOUNDING_SETTLERS do continue
		if town.wood < TownFoundingWoodCost(w, kingdom) do continue
		if TownUnitCount(w, kingdom, townSlot, .Villager) < TownFoundingSettlers(w, kingdom) do continue
		if TownConstructionKindCount(w, kingdom, townSlot, .TownHall) > 0 do continue
		if TownUnitCount(w, kingdom, townSlot, .Builder) <= 0 do continue
		if KingdomFreeTownSlot(w, kingdom) < 0 do continue
		if AIFoundTownAt(w, kingdom, townSlot) do return
	}
}

AIFoundTownAt :: proc(w: ^World, kingdom, townSlot: int) -> bool {
	town := &w.kingdoms[kingdom].towns[townSlot]
	// A realm that can cross water looks further than its own shore for the next
	// charter; a land-bound one would only pay for path searches it cannot use.
	searchSpan := 28
	if UnitCanCrossWater(w, Builder{}, kingdom) do searchSpan = AI_SEA_FOUNDING_SPAN
	for attempt in 0 ..< 32 {
		angle := d32.FromRatio(i32(WorldNoiseHashInt(kingdom*31+townSlot, attempt, w.seed+0xF0D)), AI_RANDOM_Q)
		distance := d32.Add(d32.FromInt(TOWN_FOUNDING_MIN_DISTANCE+2), d32.FromRatio(i32(WorldNoiseHashInt(attempt, kingdom, w.seed+0xF0E))*i32(searchSpan), AI_RANDOM_Q))
		sine, cosine := d32.SinCos(angle)
		x := WorldWrapCoordinate(int((i64(town.x+2)*d32.SCALE+i64(d32.Raw(d32.Mul(cosine, distance))))/d32.SCALE)-2, int(w.maxX))
		y := WorldWrapCoordinate(int((i64(town.y+2)*d32.SCALE+i64(d32.Raw(d32.Mul(sine, distance))))/d32.SCALE)-2, int(w.maxY))
		if TownFoundingFailure(w, kingdom, townSlot, x, y) != .None do continue
		width, height := BuildingTileSize(TownHall{})
		if WorldScarInRect(w, x, y, width, height, {.Scorched, .Volcanic, .Cleft}) do continue
		if KingdomIssueCommand(w, kingdom, CommandFoundTown{town = townSlot, x = x, y = y}) {
			return true
		}
	}
	return false
}

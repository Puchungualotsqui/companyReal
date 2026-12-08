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
AI_ATTACK_GRACE_SECONDS :: 45
AI_WAR_COMMIT_SECONDS :: 75
AI_TRUCE_SECONDS :: 90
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
	for unitSlot in 0 ..< UNIT_CAPACITY {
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
		AITryCombatBuilding(w, kingdom, townSlot, &counts[townSlot])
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
			for tech in CROWN_BRANCH_TECHS[branch] {
				if !KingdomCanUnlockTech(w, kingdom, tech) do continue
				if KingdomUnlockTech(w, kingdom, tech) {
					unlockedAny = true
					break
				}
			}
		}
		if !unlockedAny do break
	}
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
		if OrderSourceReadyCount(w, kingdom, kind) <= 0 do continue
		if kind == .Blockade {
			if AIUseBlockade(w, kingdom) do return
			continue
		}
		hazard := kind == .GlacierShell || kind == .WaterBomber ||
			kind == .MiasmaBarrage || kind == .NapalmBarrage
		if kind == .NapalmBarrage && WorldWeatherEffects(w).fireSpread < d32.HALF do continue
		for other in 0 ..< KINGDOMS_CAPACITY {
			if !KingdomAtWar(w, kingdom, other) do continue
			targetTown := AINearestTownOf(w, other, kingdom)
			if targetTown < 0 do continue
			town := &w.kingdoms[other].towns[targetTown]
			x := d32.FromInt(i32(town.x+2))
			y := d32.FromInt(i32(town.y+2))
			if hazard && !AIOrderHazardClear(w, kingdom, x, y, OrderRadius(kind)) do continue
			if KingdomIssueCommand(
				w,
				kingdom,
				CommandUseOrder{kind = kind, x = x, y = y},
			) {
				return
			}
		}
	}
}

// Flood, gas, fire and ice ignore kingdoms. Do not drop one on the assault.
// Mortars, tremors and starfall are exempt: those only damage enemies.
AIOrderHazardClear :: proc(w: ^World, kingdom: int, x, y: d32.Value, radius: d32.Value) -> bool {
	worldWidthRaw := i64(w.maxX)*d32.SCALE
	worldHeightRaw := i64(w.maxY)*d32.SCALE
	radiusRaw := i64(d32.Raw(radius))
	radiusSquared := u64(radiusRaw)*u64(radiusRaw)
	for unitSlot in 0 ..< UNIT_CAPACITY {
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
AIUseBlockade :: proc(w: ^World, kingdom: int) -> bool {
	for other in 0 ..< KINGDOMS_CAPACITY {
		if !KingdomAtWar(w, kingdom, other) do continue
		targetTown := AINearestTownOf(w, other, kingdom, coastalOnly = true)
		if targetTown < 0 do continue
		town := &w.kingdoms[other].towns[targetTown]
		if town.blockadeUntilTick > WorldCurrentTick(w) do continue
		if KingdomIssueCommand(
			w,
			kingdom,
			CommandUseOrder{kind = .Blockade, x = d32.FromInt(i32(town.x+2)), y = d32.FromInt(i32(town.y+2))},
		) {
			return true
		}
	}
	return false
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

	if _, wanted := AICombatBuildingChoice(w, kingdom, townSlot); wanted {
		if counts[.CombatBuilder]+AIPendingTo(w, kingdom, townSlot, .CombatBuilder) < 1 {
			_ = AIQueueConversion(w, kingdom, townSlot, .CombatBuilder)
		}
	}
}

MilestoneOptionWarriorWeight :: proc(option: MilestoneOption) -> int {
	weight := 0
	for kind in UnitKind {
		if kind in option.units && AIKindIsWarrior(kind) do weight += 1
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
	weightA := MilestoneOptionWarriorWeight(optionA)
	weightB := MilestoneOptionWarriorWeight(optionB)

	prefer := 0
	if brain.aggression > 550_000 {
		if weightB > weightA do prefer = 1
	} else {
		if weightA > weightB do prefer = 1
	}
	if AIRandomQ(w, kingdom, 211+townSlot*13) < 180_000 do prefer = 1-prefer
	return prefer
}

AICombatBuildingChoice :: proc(w: ^World, kingdom, townSlot: int) -> (BuildingKind, bool) {
	town := &w.kingdoms[kingdom].towns[townSlot]
	kinds := [5]BuildingKind{.Watchtower, .Cannon, .GiantMortar, .FireworksGuild, .StarfallSpire}
	for kind in kinds {
		if !(kind in town.unlockedBuildings) do continue
		if town.buildingCounts[kind] > 0 do continue
		if AICombatSitePending(w, kingdom, townSlot, kind) do continue
		return kind, true
	}
	return .Wall, false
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

AITryCombatBuilding :: proc(
	w: ^World,
	kingdom, townSlot: int,
	counts: ^[UnitKind]int,
) {
	if counts[.CombatBuilder] <= 0 do return
	kind, wanted := AICombatBuildingChoice(w, kingdom, townSlot)
	if !wanted do return

	town := &w.kingdoms[kingdom].towns[townSlot]

	width, height := BuildingTileSize(BuildingTypeFromKind(kind))
	for attempt in 0 ..< 12 {
		angle := d32.FromRatio(i32(WorldNoiseHashInt(kingdom*17+townSlot, attempt, w.seed+0xC0B1)), AI_RANDOM_Q)
		distance := d32.Add(d32.FromInt(6), d32.FromRatio(i32(WorldNoiseHashInt(attempt, kingdom, w.seed+0xC0B2))*7, AI_RANDOM_Q))
		sine, cosine := d32.SinCos(angle)
		x := WorldWrapCoordinate(int((i64(town.x+2)*d32.SCALE+i64(d32.Raw(d32.Mul(cosine, distance))))/d32.SCALE)-width/2, int(w.maxX))
		y := WorldWrapCoordinate(int((i64(town.y+2)*d32.SCALE+i64(d32.Raw(d32.Mul(sine, distance))))/d32.SCALE)-height/2, int(w.maxY))
		if TownCombatConstructionFailure(w, kingdom, townSlot, kind, x, y) != .None do continue
		if KingdomIssueCommand(
			w,
			kingdom,
			CommandBuildCombat{town = townSlot, kind = kind, x = x, y = y},
		) {
			return
		}
	}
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
	for unitSlot in 0 ..< UNIT_CAPACITY {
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

	// A losing or cautious kingdom sues for peace.
	if warCount > 0 && bestWarEnemy >= 0 && WorldCurrentTick(w) > brain.warCommitUntilTick &&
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

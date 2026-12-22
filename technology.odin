package main

import "d32"

CROWN_INSIGHT_PER_MILESTONE :: 1
CROWN_INSIGHT_PER_TOWN :: 1
CROWN_INSIGHT_PER_FUSION :: 1
// A realm's first hall already counts as a holding, so every kingdom opens with
// one Crown Insight. Milestones need 18 citizens, which an island with no room
// for farmland may take a long time to reach, and without a first insight such
// a realm can never buy the boats that would let it leave. The starting insight
// also gives the player an immediate first technology choice.
CROWN_INSIGHT_START :: 1

CrownBranch :: enum {
	Seafaring,
	Provisioning,
	Industry,
	Statecraft,
	Warfare,
}

CrownTech :: enum {
	CoastalBoats,
	FishingFlotillas,
	Harbor,
	SeaPower,
	Blockade,

	CropRotation,
	Irrigation,
	Granary,
	LandReclamation,
	Metropolis,

	Carpentry,
	Masonry,
	Roadworks,
	Bridgeworks,
	BridgeProject,

	Charters,
	Census,
	Bureaucracy,
	Surveyors,
	HighCouncil,

	Drill,
	Armory,
	Fortification,
	Siegecraft,
	Muster,
}

CrownTechDef :: struct {
	branch: CrownBranch,
	tier: int,
	cost: int,
	name: cstring,
	description: cstring,
}

CROWN_TECH_DEFS := [CrownTech]CrownTechDef{
	.CoastalBoats = {.Seafaring, 1, 1, "Coastal Boats", "Civilians and explorers learn the water's road, and may cross open water."},
	.FishingFlotillas = {.Seafaring, 2, 1, "Fishing Flotillas", "Patient nets return full: coastal food +20%, water +15%."},
	// Sea Power comes before Harbor: a realm that starts on its own island has
	// to be able to reach its neighbours before it can profit from a coast.
	.SeaPower = {.Seafaring, 3, 2, "Sea Power", "War learns to swim; military units may cross water."},
	.Harbor = {.Seafaring, 4, 2, "Harbor", "A harbor opens the coast: wood, far sight and cheaper charters."},
	.Blockade = {.Seafaring, 5, 3, "Blockade", "Harbors can close a rival coast and starve it into silence."},

	.CropRotation = {.Provisioning, 1, 1, "Crop Rotation", "The field is taught to rest. Farmland yields +20%."},
	.Irrigation = {.Provisioning, 2, 1, "Irrigation", "Old channels wake; water collectors bring home +20% more."},
	.Granary = {.Provisioning, 3, 2, "Granary", "A granary rises: +10% town growth and +10% food."},
	.LandReclamation = {.Provisioning, 4, 2, "Land Reclamation", "Stone and sand are made to bear seed: farmland on hills and desert."},
	.Metropolis = {.Provisioning, 5, 3, "Metropolis", "The town's reach grows by one, and its people multiply 10% faster."},

	.Carpentry = {.Industry, 1, 1, "Carpentry", "Straight grain, true joints: builders gather +20% wood."},
	.Masonry = {.Industry, 2, 1, "Masonry", "The guild's old secrets: buildings cost 15% less and rise 20% faster."},
	.Roadworks = {.Industry, 3, 2, "Roadworks", "Every path remembers the footfall: +10% speed, 30% faster paths."},
	.Bridgeworks = {.Industry, 4, 2, "Bridgeworks", "Bridges rise 50% faster and stand with 50% more health."},
	.BridgeProject = {.Industry, 5, 3, "Bridge Project", "A realm bound by road and span: bridges and paths give +10% speed."},

	.Charters = {.Statecraft, 1, 1, "Charters", "Old rights, new towns: founding costs 20% less and one fewer settler."},
	.Census = {.Statecraft, 2, 1, "Census", "Every name written twice: conversions complete 20% faster."},
	.Bureaucracy = {.Statecraft, 3, 2, "Bureaucracy", "Quiet clerks win wars: the garrison demand falls from 10% to 5%."},
	.Surveyors = {.Statecraft, 4, 2, "Surveyors", "The land is measured and made legible; unlock the Survey overlay."},
	.HighCouncil = {.Statecraft, 5, 3, "High Council", "Wise voices at the table: milestones grant 2 Crown Insight."},

	.Drill = {.Warfare, 1, 1, "Drill", "The same step, ten thousand times: warrior conversions 20% faster."},
	.Armory = {.Warfare, 2, 1, "Armory", "Oil, iron and care: warriors gain +15% health and +10% damage."},
	.Fortification = {.Warfare, 3, 2, "Fortification", "Walls learn patience: walls, towers and cannons gain +25% health."},
	.Siegecraft = {.Warfare, 4, 2, "Siegecraft", "The mathematics of ruin: siege units deal +25% damage to buildings."},
	.Muster = {.Warfare, 5, 3, "Muster", "Every hand called at once: CombatBuilder conversions 50% faster."},
}

CROWN_BRANCH_TECHS := [CrownBranch][5]CrownTech{
	.Seafaring = {.CoastalBoats, .FishingFlotillas, .SeaPower, .Harbor, .Blockade},
	.Provisioning = {.CropRotation, .Irrigation, .Granary, .LandReclamation, .Metropolis},
	.Industry = {.Carpentry, .Masonry, .Roadworks, .Bridgeworks, .BridgeProject},
	.Statecraft = {.Charters, .Census, .Bureaucracy, .Surveyors, .HighCouncil},
	.Warfare = {.Drill, .Armory, .Fortification, .Siegecraft, .Muster},
}

CrownBranchName :: proc(branch: CrownBranch) -> cstring {
	switch branch {
	case .Seafaring:
		return "SEAFARING"
	case .Provisioning:
		return "PROVISIONING"
	case .Industry:
		return "INDUSTRY"
	case .Statecraft:
		return "STATECRAFT"
	case .Warfare:
		return "WARFARE"
	}
	unreachable()
}

CrownTechName :: proc(tech: CrownTech) -> cstring {
	return CROWN_TECH_DEFS[tech].name
}

CrownTechDescription :: proc(tech: CrownTech) -> cstring {
	return CROWN_TECH_DEFS[tech].description
}

CrownTechBranch :: proc(tech: CrownTech) -> CrownBranch {
	return CROWN_TECH_DEFS[tech].branch
}

CrownTechTier :: proc(tech: CrownTech) -> int {
	return CROWN_TECH_DEFS[tech].tier
}

// Demo builds cap research at the tech tier that matches their era cap.
CrownTechAllowed :: proc(tech: CrownTech) -> bool {
	when DEMO {
		return CrownTechTier(tech) <= DEMO_MAX_CROWN_TECH_TIER
	}
	return true
}

CrownTechCost :: proc(tech: CrownTech) -> int {
	return CROWN_TECH_DEFS[tech].cost
}

CrownTechPrevious :: proc(tech: CrownTech) -> (CrownTech, bool) {
	chain := CROWN_BRANCH_TECHS[CrownTechBranch(tech)]
	index := CrownTechTier(tech)-2
	if index < 0 || index >= len(chain) do return .CoastalBoats, false
	return chain[index], true
}

KingdomHasTech :: proc(w: ^World, kingdom: int, tech: CrownTech) -> bool {
	if kingdom < 0 || kingdom >= KINGDOMS_CAPACITY || !w.kingdomUsed[kingdom] do return false
	return tech in w.kingdoms[kingdom].techs
}

KingdomInsight :: proc(w: ^World, kingdom: int) -> int {
	if kingdom < 0 || kingdom >= KINGDOMS_CAPACITY do return 0
	return w.kingdoms[kingdom].insight
}

KingdomAddInsight :: proc(w: ^World, kingdom: int, amount: int) {
	if kingdom < 0 || kingdom >= KINGDOMS_CAPACITY || amount <= 0 do return
	w.kingdoms[kingdom].insight += amount
}

TECH_BUILDINGS := [2]BuildingKind{.Harbor, .Granary}

TownApplyTechUnlocks :: proc(w: ^World, kingdom, townSlot: int) {
	if kingdom < 0 || kingdom >= KINGDOMS_CAPACITY || townSlot < 0 || townSlot >= TOWN_CAPACITY {
		return
	}
	town := &w.kingdoms[kingdom].towns[townSlot]
	if KingdomHasTech(w, kingdom, .Harbor) do town.unlockedBuildings |= {.Harbor}
	if KingdomHasTech(w, kingdom, .Granary) do town.unlockedBuildings |= {.Granary}
}

KingdomApplyTechBuildingUnlocks :: proc(w: ^World, kingdom: int) {
	for townSlot in 0..<TOWN_CAPACITY {
		if !w.kingdoms[kingdom].townUsed[townSlot] do continue
		TownApplyTechUnlocks(w, kingdom, townSlot)
	}
}

KingdomUnlockTech :: proc(w: ^World, kingdom: int, tech: CrownTech) -> bool {
	if !KingdomCanUnlockTech(w, kingdom, tech) do return false
	w.kingdoms[kingdom].insight -= CrownTechCost(tech)
	w.kingdoms[kingdom].techs |= {tech}
	if tech == .Harbor || tech == .Granary do KingdomApplyTechBuildingUnlocks(w, kingdom)
	if tech == .Metropolis {
		for townSlot in 0..<TOWN_CAPACITY {
			if w.kingdoms[kingdom].townUsed[townSlot] do TownAreaExpand(w, kingdom, townSlot, 1)
		}
	}

	switch tech {
	case .Armory:
		for slot in 0..<w.unitHighWater {
			if !w.unitUsed[slot] || w.units.kingdome[slot] != kingdom do continue
			if UnitIsWarrior(w.units.type[slot]) {
				w.units.health[slot] = d32.Mul(w.units.health[slot], d32.FromRatio(115, 100))
			}
		}
	case .Fortification:
		for slot in 0..<BUILDING_CAPACITY {
			if !w.buildingUsed[slot] || w.buildings.kingdom[slot] != kingdom do continue
			kind := BuildingKindOf(w.buildings.type[slot])
			if kind == .Wall || kind == .Watchtower || kind == .Cannon {
				w.buildings.health[slot] = d32.Mul(w.buildings.health[slot], d32.FromRatio(125, 100))
			}
		}
	case .Bridgeworks:
		for slot in 0..<BUILDING_CAPACITY {
			if !w.buildingUsed[slot] || w.buildings.kingdom[slot] != kingdom do continue
			if BuildingKindOf(w.buildings.type[slot]) == .Bridge {
				w.buildings.health[slot] = d32.Mul(w.buildings.health[slot], d32.FromRatio(150, 100))
			}
		}
	case .CoastalBoats, .FishingFlotillas, .SeaPower, .Blockade,
		.CropRotation, .Irrigation, .LandReclamation,
		.Carpentry, .Masonry, .Roadworks, .BridgeProject,
		.Charters, .Census, .Bureaucracy, .Surveyors, .HighCouncil,
		.Drill, .Siegecraft, .Muster, .Harbor, .Granary, .Metropolis:
	}
	return true
}

KingdomCanUnlockTech :: proc(w: ^World, kingdom: int, tech: CrownTech) -> bool {
	if kingdom < 0 || kingdom >= KINGDOMS_CAPACITY || !w.kingdomUsed[kingdom] do return false
	if !CrownTechAllowed(tech) do return false
	if KingdomHasTech(w, kingdom, tech) do return false
	if previous, hasPrevious := CrownTechPrevious(tech); hasPrevious {
		if !KingdomHasTech(w, kingdom, previous) do return false
	}
	return w.kingdoms[kingdom].insight >= CrownTechCost(tech)
}

KingdomTechFoodMultiplier :: proc(w: ^World, kingdom, townSlot: int) -> d32.Value {
	multiplier := d32.ONE
	if KingdomHasTech(w, kingdom, .CropRotation) {
		multiplier = d32.Mul(multiplier, d32.FromRatio(120, 100))
	}
	if KingdomHasTech(w, kingdom, .FishingFlotillas) && TownIsCoastal(w, kingdom, townSlot) {
		multiplier = d32.Mul(multiplier, d32.FromRatio(120, 100))
	}
	if TownFindBuilding(w, kingdom, townSlot, .Granary) >= 0 {
		multiplier = d32.Mul(multiplier, d32.FromRatio(110, 100))
	}
	return multiplier
}

KingdomTechWaterMultiplier :: proc(w: ^World, kingdom, townSlot: int) -> d32.Value {
	multiplier := d32.ONE
	if KingdomHasTech(w, kingdom, .Irrigation) {
		multiplier = d32.Mul(multiplier, d32.FromRatio(120, 100))
	}
	if KingdomHasTech(w, kingdom, .FishingFlotillas) && TownIsCoastal(w, kingdom, townSlot) {
		multiplier = d32.Mul(multiplier, d32.FromRatio(115, 100))
	}
	return multiplier
}

KingdomTechGrowthRatio :: proc(w: ^World, kingdom, townSlot: int) -> (i64, i64) {
	numerator: i64 = 1
	denominator: i64 = 1
	if TownFindBuilding(w, kingdom, townSlot, .Granary) >= 0 {
		numerator *= 11
		denominator *= 10
	}
	if KingdomHasTech(w, kingdom, .Metropolis) {
		numerator *= 11
		denominator *= 10
	}
	return numerator, denominator
}

KingdomTechWoodMultiplier :: proc(w: ^World, kingdom: int) -> d32.Value {
	if KingdomHasTech(w, kingdom, .Carpentry) do return d32.FromRatio(120, 100)
	return d32.ONE
}

KingdomTechBuildingCostMultiplier :: proc(w: ^World, kingdom: int) -> d32.Value {
	if KingdomHasTech(w, kingdom, .Masonry) do return d32.FromRatio(85, 100)
	return d32.ONE
}

KingdomTechBuildSpeedMultiplier :: proc(w: ^World, kingdom: int) -> d32.Value {
	if KingdomHasTech(w, kingdom, .Masonry) do return d32.FromRatio(120, 100)
	return d32.ONE
}

KingdomTechPathSpeedMultiplier :: proc(w: ^World, kingdom: int) -> d32.Value {
	multiplier := d32.ONE
	if KingdomHasTech(w, kingdom, .Roadworks) do multiplier = d32.Mul(multiplier, d32.FromRatio(110, 100))
	if KingdomHasTech(w, kingdom, .BridgeProject) do multiplier = d32.Mul(multiplier, d32.FromRatio(110, 100))
	return multiplier
}

KingdomTechBridgeBuildMultiplier :: proc(w: ^World, kingdom: int) -> d32.Value {
	multiplier := d32.ONE
	if KingdomHasTech(w, kingdom, .Bridgeworks) {
		multiplier = d32.Mul(multiplier, d32.FromRatio(150, 100))
	}
	return multiplier
}

KingdomTechFoundingCostMultiplier :: proc(w: ^World, kingdom: int) -> d32.Value {
	if KingdomHasTech(w, kingdom, .Charters) do return d32.FromRatio(80, 100)
	return d32.ONE
}

KingdomTechFoundingSettlerReduction :: proc(w: ^World, kingdom: int) -> int {
	if KingdomHasTech(w, kingdom, .Charters) do return 1
	return 0
}

KingdomTechConversionSpeedMultiplier :: proc(w: ^World, kingdom: int, kind: UnitKind) -> d32.Value {
	multiplier := d32.ONE
	if KingdomHasTech(w, kingdom, .Census) {
		multiplier = d32.Mul(multiplier, d32.FromRatio(120, 100))
	}
	if KingdomHasTech(w, kingdom, .Drill) && UnitIsWarrior(UnitTypeFromKind(kind)) {
		multiplier = d32.Mul(multiplier, d32.FromRatio(120, 100))
	}
	if KingdomHasTech(w, kingdom, .Muster) && kind == .CombatBuilder {
		multiplier = d32.Mul(multiplier, d32.FromRatio(150, 100))
	}
	return multiplier
}

KingdomTechWarriorDamageMultiplier :: proc(w: ^World, kingdom: int, kind: UnitKind) -> d32.Value {
	if KingdomHasTech(w, kingdom, .Armory) && UnitIsWarrior(UnitTypeFromKind(kind)) {
		return d32.FromRatio(110, 100)
	}
	return d32.ONE
}

KingdomTechSiegeDamageMultiplier :: proc(w: ^World, kingdom: int, kind: UnitKind) -> d32.Value {
	if KingdomHasTech(w, kingdom, .Siegecraft) &&
		(kind == .Catapult || kind == .Giant || kind == .Mage) {
		return d32.FromRatio(125, 100)
	}
	return d32.ONE
}

KingdomTechBuildingHealthMultiplier :: proc(w: ^World, kingdom: int, kind: BuildingKind) -> d32.Value {
	multiplier := d32.ONE
	if KingdomHasTech(w, kingdom, .Fortification) &&
		(kind == .Wall || kind == .Watchtower || kind == .Cannon) {
		multiplier = d32.Mul(multiplier, d32.FromRatio(125, 100))
	}
	if KingdomHasTech(w, kingdom, .Bridgeworks) && kind == .Bridge {
		multiplier = d32.Mul(multiplier, d32.FromRatio(150, 100))
	}
	return multiplier
}

KingdomTechBuildingKindCostMultiplier :: proc(w: ^World, kingdom: int, kind: BuildingKind) -> d32.Value {
	multiplier := KingdomTechBuildingCostMultiplier(w, kingdom)
	if KingdomHasTech(w, kingdom, .Fortification) &&
		(kind == .Wall || kind == .Watchtower || kind == .Cannon) {
		multiplier = d32.Mul(multiplier, d32.FromRatio(80, 100))
	}
	return multiplier
}

KingdomTechGarrisonRatio :: proc(w: ^World, kingdom: int) -> d32.Value {
	if KingdomHasTech(w, kingdom, .Bureaucracy) do return d32.FromRatio(5, 100)
	return TOWN_GARRISON_RATIO
}

UnitMaxHealthFor :: proc(w: ^World, kingdom: int, type: UnitType) -> d32.Value {
	base := UnitDefaultHealth(type)
	if UnitIsWarrior(type) && KingdomHasTech(w, kingdom, .Armory) {
		base = d32.Mul(base, d32.FromRatio(115, 100))
	}
	return base
}

UnitMaxHealth :: proc(w: ^World, slot: int) -> d32.Value {
	if slot < 0 || slot >= UNIT_CAPACITY || !w.unitUsed[slot] || w.units.type[slot] == nil {
		return d32.ZERO
	}
	return UnitMaxHealthFor(w, w.units.kingdome[slot], w.units.type[slot])
}

BuildingMaxHealthFor :: proc(w: ^World, kingdom: int, type: BuildingType) -> d32.Value {
	return d32.Mul(BuildingDefaultHealth(type), KingdomTechBuildingHealthMultiplier(w, kingdom, BuildingKindOf(type)))
}

BuildingMaxHealth :: proc(w: ^World, slot: int) -> d32.Value {
	if slot < 0 || slot >= BUILDING_CAPACITY || !w.buildingUsed[slot] do return d32.ZERO
	return BuildingMaxHealthFor(w, w.buildings.kingdom[slot], w.buildings.type[slot])
}

UnitCanCrossWater :: proc(w: ^World, unitType: UnitType, kingdom: int) -> bool {
	switch _ in unitType {
	case Turtle:
		return true
	case Knight, Archer, Mage, Giant, Catapult, Rogue:
		return KingdomHasTech(w, kingdom, .SeaPower)
	case Villager, Builder, CombatBuilder, WaterCollector, Farmer, Explorer:
		if !KingdomHasTech(w, kingdom, .CoastalBoats) do return false
		return w.kingdoms[kingdom].coastalTownCount > 0
	}
	unreachable()
}

UnitOnWaterTile :: proc(w: ^World, unitSlot: int) -> bool {
	if unitSlot < 0 || unitSlot >= UNIT_CAPACITY || !w.unitUsed[unitSlot] do return false
	tileX := UnitTileX(w, unitSlot)
	tileY := UnitTileY(w, unitSlot)
	index := tileX*int(w.maxY)+tileY
	if slot := w.tileBuilding[index]; slot >= 0 && w.buildingUsed[slot] {
		if BuildingKindOf(w.buildings.type[slot]) == .Bridge do return false
	}
	if hazardKind, hasHazard := WorldHazardKindAt(w, tileX, tileY); hasHazard {
		switch hazardKind {
		case .Ice:
			return false
		case .Flood:
			return true
		case .None:
		}
	}
	tile := WorldTileAt(w, tileX, tileY).type
	return TileIsDeepWater(tile)
}

UnitSeaSpeedMultiplier :: proc(w: ^World, unitSlot: int) -> d32.Value {
	unit := &w.units[unitSlot]
	if !UnitOnWaterTile(w, unitSlot) do return d32.ONE
	if UnitKindOf(unit.type) == .Turtle do return d32.ONE
	if !UnitCanCrossWater(w, unit.type, unit.kingdome) do return d32.ONE
	return d32.FromRatio(60, 100)
}

TownIsCoastal :: proc(w: ^World, kingdom, townSlot: int) -> bool {
	if !WorldTownExists(w, kingdom, townSlot) do return false
	town := &w.kingdoms[kingdom].towns[townSlot]
	if town.coastalCached &&
		town.coastalTerrainRevision == w.terrainRevision &&
		town.coastalAreaRadius == town.areaRadius &&
		town.coastalDistricts == town.districtCount {
		return town.coastal
	}

	minX, maxX, minY, maxY := TownAreaBounds(w, kingdom, townSlot)
	coastal := false
	for x in max(minX, 0)..=min(maxX, int(w.maxX)-1) {
		for y in max(minY, 0)..=min(maxY, int(w.maxY)-1) {
			if !TownPointInArea(w, kingdom, townSlot, x, y) do continue
			tile := WorldTileAt(w, x, y).type
			if TileIsDeepWater(tile) {
				coastal = true
				break
			}
		}
		if coastal do break
	}

	town.coastal = coastal
	town.coastalCached = true
	town.coastalTerrainRevision = w.terrainRevision
	town.coastalAreaRadius = town.areaRadius
	town.coastalDistricts = town.districtCount
	return coastal
}

KingdomCoastalTownCount :: proc(w: ^World, kingdom: int) -> int {
	if kingdom < 0 || kingdom >= KINGDOMS_CAPACITY || !w.kingdomUsed[kingdom] do return 0
	count := 0
	for townSlot in 0..<TOWN_CAPACITY {
		if !w.kingdoms[kingdom].townUsed[townSlot] do continue
		if TownIsCoastal(w, kingdom, townSlot) do count += 1
	}
	return count
}

KingdomHasHarbor :: proc(w: ^World, kingdom: int) -> bool {
	if kingdom < 0 || kingdom >= KINGDOMS_CAPACITY || !w.kingdomUsed[kingdom] do return false
	for slot in 0..<BUILDING_CAPACITY {
		if !w.buildingUsed[slot] || w.buildings.kingdom[slot] != kingdom do continue
		if BuildingKindOf(w.buildings.type[slot]) == .Harbor do return true
	}
	return false
}

KingdomCoastalWoodRate :: proc(w: ^World, kingdom: int) -> d32.Value {
	if !KingdomHasTech(w, kingdom, .Harbor) do return d32.ZERO
	rate := d32.ZERO
	for townSlot in 0..<TOWN_CAPACITY {
		if !w.kingdoms[kingdom].townUsed[townSlot] do continue
		if !TownIsCoastal(w, kingdom, townSlot) do continue
		if TownFindBuilding(w, kingdom, townSlot, .Harbor) >= 0 {
			rate = d32.Add(rate, d32.FromRatio(5, 100))
		}
	}
	return rate
}

KingdomTechBlockadeDamage :: proc(w: ^World, kingdom, townSlot: int) -> d32.Value {
	town := &w.kingdoms[kingdom].towns[townSlot]
	if town.blockadeUntilTick <= WorldCurrentTick(w) do return d32.ZERO
	return d32.HALF
}

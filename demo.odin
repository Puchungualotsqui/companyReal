package main

// Compile-time switch. Demo builds are enabled with -define:DEMO=true.
// The demo gates full-game content without removing definitions: the
// simulation, save format and languages stay unchanged so demo saves load in
// the full game.
DEMO :: #config(DEMO, false)

when DEMO {
	#assert(!MULTIPLAYER)
	#assert(!PROFILING_ENABLED)

	DEMO_MAX_ERA :: 2 // Eras 0..2, two milestone choices
	DEMO_MAX_MILESTONES :: 2
	DEMO_MAX_CROWN_TECH_TIER :: 3
	DEMO_MAX_PLAYERS :: 2
	DEMO_MAP_SIZE_COUNT :: 2

	// Units and buildings reachable through eras 0..2, milestone tiers 1..2
	// and technology tiers 1..3.
	DEMO_ALLOWED_UNITS :: bit_set[UnitKind]{
		.Villager,
		.Builder,
		.CombatBuilder,
		.WaterCollector,
		.Farmer,
		.Knight,
		.Archer,
		.Mage,
		.Giant,
		.Catapult,
		.Explorer,
	}
	DEMO_ALLOWED_BUILDINGS :: bit_set[BuildingKind]{
		.TownHall,
		.Home,
		.Farmland,
		.Wall,
		.Bridge,
		.Cannon,
		.Watchtower,
		.ArcheryRange,
		.MagicSchool,
		.GiantPen,
		.SiegeWorkshop,
		.Path,
		.GiantMortar,
		.Granary,
		.AlchemistWorkshop,
		.FireworksGuild,
	}

	// Local achievements and Steam achievements must expose the same set.
	DEMO_ACHIEVEMENTS := [13]AchievementID{
		.FirstTown,
		.FiveTowns,
		.FirstMilestone,
		.FirstTech,
		.AllBranches,
		.FirstWar,
		.FirstPeace,
		.FirstOrder,
		.SiegeBreaker,
		.TownHallFallen,
		.WinMatch,
		.UntouchedCrown,
		.HundredHearths,
	}
}

UnitDemoAllowed :: proc(kind: UnitKind) -> bool {
	when DEMO {
		return kind in DEMO_ALLOWED_UNITS
	}
	return true
}

BuildingDemoAllowed :: proc(kind: BuildingKind) -> bool {
	when DEMO {
		return kind in DEMO_ALLOWED_BUILDINGS
	}
	return true
}

when DEMO {
	// Rejects saves made outside the demo's content cap.
	DemoWorldAllowed :: proc(w: ^World) -> bool {
		if w == nil do return false
		if w.playerKingdom < 0 do return false
		maxMapTiles := APP_MAP_SIZES[len(APP_MAP_SIZES)-1].tiles
		if int(w.maxX) > maxMapTiles || int(w.maxY) > maxMapTiles do return false
		kingdoms := 0
		for kingdomSlot in 0..<KINGDOMS_CAPACITY {
			if w.kingdomUsed[kingdomSlot] do kingdoms += 1
		}
		if kingdoms > DEMO_MAX_PLAYERS do return false
		for kingdomSlot in 0..<KINGDOM_SLOTS {
			if !w.kingdomUsed[kingdomSlot] do continue
			kingdom := &w.kingdoms[kingdomSlot]
			for tech in CrownTech {
				if !(tech in kingdom.techs) do continue
				if !CrownTechAllowed(tech) do return false
			}
			for townSlot in 0..<TOWN_CAPACITY {
				if !kingdom.townUsed[townSlot] do continue
				town := &kingdom.towns[townSlot]
				if town.milestonesEarned > DEMO_MAX_MILESTONES do return false
				if town.milestonesChosen > DEMO_MAX_MILESTONES do return false
				for kind in UnitKind {
					if !(kind in town.unlockedUnits) do continue
					if !UnitDemoAllowed(kind) do return false
				}
				for kind in BuildingKind {
					if kind in town.unlockedBuildings && !BuildingDemoAllowed(kind) do return false
					if town.buildingCounts[kind] > 0 && !BuildingDemoAllowed(kind) do return false
				}
				for index in 0..<town.conversionCount {
					job := town.conversions[index]
					if !UnitDemoAllowed(job.from) || !UnitDemoAllowed(job.to) do return false
				}
			}
		}
		for slot in 0..<min(w.unitHighWater, UNIT_CAPACITY) {
			if !w.unitUsed[slot] || w.units.type[slot] == nil do continue
			if !UnitDemoAllowed(UnitKindOf(w.units.type[slot])) do return false
		}
		for slot in 0..<BUILDING_CAPACITY {
			if !w.buildingUsed[slot] do continue
			if !BuildingDemoAllowed(BuildingKindOf(w.buildings.type[slot])) do return false
		}
		return true
	}
}

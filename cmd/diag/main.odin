// Headless world diagnostics.
//
// Generates a world exactly like the game does for a given map size and runs it
// with scripted AI brains on every kingdom, then reports what the map and the
// kingdoms look like over time. Used to answer structural questions about the
// simulation (are the capitals land-connected? did anyone meet? did anyone
// unlock boats? did anyone die?) without opening the window.
//
// Usage:
//   odin run cmd/diag -- --map-size 1024 --kingdoms 2 --seed 1 --ticks 16000
//   ... --islands 8            # override the generated island count
//   ... --every 4000           # report every N ticks
//   ... --sites                # dump combat sites and every bridge coordinate
package diag

import game "../.."
import d32 "../../d32"
import "core:fmt"
import "core:os"
import "core:strconv"

WORLD_WIDE :: -1

Options :: struct {
	mapSize:   int,
	kingdoms:  int,
	seed:      u64,
	ticks:     int,
	reportEvery: int,
	learned:   bool,
	islands:   int,
	humanFirst: bool,
	siteDebug: bool,
}

main :: proc() {
	options := Options{mapSize = 1024, kingdoms = 2, seed = 1, ticks = 16000, reportEvery = 4000}
	args := os.args[1:]
	for index := 0; index < len(args); index += 1 {
		name := args[index]
		value := ""
		if index+1 < len(args) do value = args[index+1]
		switch name {
		case "--map-size":
			if parsed, ok := strconv.parse_int(value); ok do options.mapSize = parsed
			index += 1
		case "--kingdoms":
			if parsed, ok := strconv.parse_int(value); ok do options.kingdoms = parsed
			index += 1
		case "--seed":
			if parsed, ok := strconv.parse_u64(value); ok do options.seed = parsed
			index += 1
		case "--ticks":
			if parsed, ok := strconv.parse_int(value); ok do options.ticks = parsed
			index += 1
		case "--islands":
			if parsed, ok := strconv.parse_int(value); ok do options.islands = parsed
			index += 1
		case "--human-first":
			options.humanFirst = true
		case "--sites":
			options.siteDebug = true
		case "--every":
			if parsed, ok := strconv.parse_int(value); ok do options.reportEvery = parsed
			index += 1
		case:
			fmt.eprintf("unknown option %q\n", name)
			os.exit(2)
		}
	}
	if options.mapSize <= 0 || options.kingdoms < 2 || options.kingdoms > game.KINGDOMS_CAPACITY ||
		options.ticks <= 0 || options.reportEvery <= 0 {
		fmt.eprintln("bad options")
		os.exit(2)
	}

	settings := game.WorldGenerationSettingsDefault()
	settings.seed = options.seed
	scale := f32(options.mapSize)/1024.0
	settings.islandCount = max(8, int(f32(settings.islandCount)*scale*scale))
	settings.riverCount = max(4, int(f32(settings.riverCount)*scale*scale))
	settings.lakeCount = max(4, int(f32(settings.lakeCount)*scale*scale))
	settings.biomeSize = max(8, int(f32(settings.biomeSize)*scale))
	if options.islands > 0 do settings.islandCount = options.islands

	w := new(game.World)
	defer {
		game.WorldDeinit(w)
		free(w)
	}
	if !game.WorldInit(w, uint(options.mapSize), uint(options.mapSize), uint(options.kingdoms), settings) {
		fmt.printf("seed=%d map=%d kingdoms=%d generation FAILED\n", options.seed, options.mapSize, options.kingdoms)
		os.exit(1)
	}
	// Every kingdom is an AI: this measures the scripted brain, not a human.
	if options.humanFirst {
		game.WorldConfigureGame(w, {0}, 0, false)
	} else {
		game.WorldConfigureGame(w, {}, -1, true)
	}
	if options.learned do game.WorldInstallLearnedBrains(w)

	lastKingdom := make([]int, game.UNIT_CAPACITY)
	defer delete(lastKingdom)
	for slot in 0..<game.UNIT_CAPACITY do lastKingdom[slot] = w.units.kingdome[slot]
	printMapSummary(w, options)
	// Shadow occupancy: a slot that was used and is no longer used is a death.
	wasUsed := make([]bool, game.UNIT_CAPACITY)
	defer delete(wasUsed)
	deaths: [game.KINGDOMS_CAPACITY]int
	spawns: [game.KINGDOMS_CAPACITY]int
	for tick in 0..<options.ticks {
		game.WorldTick(w)
		for slot in 0..<game.UNIT_CAPACITY {
			used := w.unitUsed[slot]
			if used && !wasUsed[slot] {
				if kingdom := w.units.kingdome[slot]; kingdom >= 0 && kingdom < game.KINGDOMS_CAPACITY {
					spawns[kingdom] += 1
				}
			} else if !used && wasUsed[slot] {
				if kingdom := lastKingdom[slot]; kingdom >= 0 && kingdom < game.KINGDOMS_CAPACITY {
					deaths[kingdom] += 1
					if deaths[kingdom] <= 12 {
						kind := game.UnitKindOf(w.units.type[slot])
						crosses := game.UnitCanCrossWater(w, w.units.type[slot], kingdom)
						coastal := w.kingdoms[kingdom].coastalTownCount
						tileKind := game.WorldTileAt(w, game.UnitTileX(w, slot), game.UnitTileY(w, slot)).type
						tileX := game.UnitTileX(w, slot)
						tileY := game.UnitTileY(w, slot)
						land := game.WorldTileWalkable(w, tileX, tileY, game.Builder{}, kingdom)
						deep := !game.WorldTileWalkable(w, tileX, tileY, game.Builder{}, -1)
						fmt.printf(
							"    death tick=%d k%d kind=%v tile=(%d,%d) tileKind=%v event=%v/%v crosses=%v coastalTowns=%d\n",
							tick+1,
							kingdom,
							kind,
							tileX,
							tileY,
							tileKind,
							w.environment.kind,
							w.environment.phase,
							crosses,
							coastal,
						)
					}
				}
			}
			wasUsed[slot] = used
			lastKingdom[slot] = w.units.kingdome[slot]
		}
		if (tick+1)%options.reportEvery == 0 {
			printState(w, tick+1, options.siteDebug)
			fmt.printf(
				"  spawns/deaths: k0=%d/%d k1=%d/%d k2=%d/%d k3=%d/%d\n",
				spawns[0],
				deaths[0],
				spawns[1],
				deaths[1],
				spawns[2],
				deaths[2],
				spawns[3],
				deaths[3],
			)
		}
	}
	printState(w, options.ticks, options.siteDebug)
	printFinal(w)
}

// A capital's landmass, measured the way a land unit sees it: Builder-walkable
// tiles, ignoring every water-crossing technology.
LandComponentArea :: proc(w: ^game.World, startX, startY: int, stopX, stopY: int) -> (area: int, reached: bool) {
	worldWidth, worldHeight := int(w.maxX), int(w.maxY)
	if worldWidth <= 0 || worldHeight <= 0 do return 0, false
	if !game.WorldTileWalkable(w, startX, startY, game.Builder{}, WORLD_WIDE) do return 0, false
	visited := make([]bool, worldWidth*worldHeight)
	defer delete(visited)
	stack := make([dynamic]int, 0, 4096)
	defer delete(stack)
	start := game.WorldWrapCoordinate(startX, worldWidth)*worldHeight+
		game.WorldWrapCoordinate(startY, worldHeight)
	visited[start] = true
	append(&stack, start)
	for len(stack) > 0 {
		index := pop(&stack)
		x := index/worldHeight
		y := index%worldHeight
		area += 1
		if x == stopX && y == stopY do reached = true
		for offset in ([4][2]int{{1, 0}, {-1, 0}, {0, 1}, {0, -1}}) {
			nextX := game.WorldWrapCoordinate(x+offset[0], worldWidth)
			nextY := game.WorldWrapCoordinate(y+offset[1], worldHeight)
			next := nextX*worldHeight+nextY
			if visited[next] do continue
			if !game.WorldTileWalkable(w, nextX, nextY, game.Builder{}, WORLD_WIDE) do continue
			visited[next] = true
			append(&stack, next)
		}
	}
	return area, reached
}

CapitalOf :: proc(w: ^game.World, kingdom: int) -> (x, y: int, ok: bool) {
	townSlot := w.kingdoms[kingdom].capitalSlot
	if townSlot < 0 || townSlot >= game.TOWN_CAPACITY || !w.kingdoms[kingdom].townUsed[townSlot] {
		return 0, 0, false
	}
	town := &w.kingdoms[kingdom].towns[townSlot]
	return town.x, town.y, true
}

// The hall tiles themselves are not walkable, so the landmass probe starts on
// the nearest walkable tile around the hall.
LandProbe :: proc(w: ^game.World, x, y: int) -> (int, int) {
	for radius in 0..<10 {
		for offsetX in -radius..=radius {
			for offsetY in -radius..=radius {
				probeX := game.WorldWrapCoordinate(x+offsetX, int(w.maxX))
				probeY := game.WorldWrapCoordinate(y+offsetY, int(w.maxY))
				if game.WorldTileWalkable(w, probeX, probeY, game.Builder{}, WORLD_WIDE) {
					return probeX, probeY
				}
			}
		}
	}
	return x, y
}

printMapSummary :: proc(w: ^game.World, options: Options) {
	fmt.printf(
		"seed=%d map=%d kingdoms=%d ticks=%d\n",
		options.seed,
		options.mapSize,
		options.kingdoms,
		options.ticks,
	)
	for kingdom in 0..<options.kingdoms {
		x, y, ok := CapitalOf(w, kingdom)
		if !ok {
			fmt.printf("  kingdom %d: no capital\n", kingdom)
			continue
		}
		probeX, probeY := LandProbe(w, x, y)
		area: int
		for other in 0..<options.kingdoms {
			if other == kingdom do continue
			otherX, otherY, otherOk := CapitalOf(w, other)
			if !otherOk do continue
			otherProbeX, otherProbeY := LandProbe(w, otherX, otherY)
			otherArea, reached := LandComponentArea(w, probeX, probeY, otherProbeX, otherProbeY)
			area = otherArea
			fmt.printf(
				"  kingdom %d capital (%d,%d) land=%d shared_land_with_%d=%v\n",
				kingdom,
				x,
				y,
				area,
				other,
				reached,
			)
		}
	}
}

printState :: proc(w: ^game.World, tick: int, siteDebug: bool) {
	fmt.printf("tick=%d day=%.1f gameOver=%v\n", tick, game.WorldTimeOfDay(w), w.gameOver)
	for kingdom in 0..<game.KINGDOMS_CAPACITY {
		if !w.kingdomUsed[kingdom] do continue
		snapshot := game.RLCollect(w, kingdom, WORLD_WIDE)
		military := 0
		for kind in game.UnitKind {
			switch kind {
			case .Knight, .Archer, .Mage, .Giant, .Turtle, .Catapult, .Rogue:
				military += snapshot.counts[kind]
			case .Villager, .Builder, .CombatBuilder, .WaterCollector, .Farmer, .Explorer:
			}
		}
		turtlePen := 0
		for townSlot in 0..<game.TOWN_CAPACITY {
			if !w.kingdoms[kingdom].townUsed[townSlot] do continue
			if game.TownFindBuilding(w, kingdom, townSlot, .TurtlePen) >= 0 do turtlePen += 1
		}
		contacts := 0
		wars := 0
		for other in 0..<game.KINGDOMS_CAPACITY {
			if other == kingdom || !w.kingdomUsed[other] do continue
			if game.KingdomsMet(w, kingdom, other) do contacts += 1
			if game.KingdomAtWar(w, kingdom, other) do wars += 1
		}
		walls := 0
		bridges := 0
		works := 0
		for buildingSlot in 0..<game.BUILDING_CAPACITY {
			if !w.buildingUsed[buildingSlot] do continue
			if w.buildings.kingdom[buildingSlot] != kingdom do continue
			switch game.BuildingKindOf(w.buildings[buildingSlot].type) {
			case .Wall:
				walls += 1
			case .Bridge:
				bridges += 1
				if siteDebug {
					bx, by := w.buildings.x[buildingSlot], w.buildings.y[buildingSlot]
					shore := false
					for oy in -1..=1 do for ox in -1..=1 {
						sx := game.WorldWrapCoordinate(bx+ox, int(w.maxX))
						sy := game.WorldWrapCoordinate(by+oy, int(w.maxY))
						if !game.TileIsWater(w.ground[sx][sy].type) do shore = true
					}
					fmt.printf("    bridge k%d at (%d,%d) shore=%v\n", kingdom, bx, by, shore)
				}
			case .Cannon, .Watchtower, .GiantMortar, .FireworksGuild, .StarfallSpire:
				works += 1
			case .TownHall, .Home, .Farmland, .ArcheryRange, .MagicSchool, .GiantPen, .SiegeWorkshop, .TurtlePen, .ThievesGuild, .Path, .DistrictHall, .Harbor, .Granary, .AlchemistWorkshop:
			}
		}
		combatSites := 0
		for siteSlot in 0..<game.COMBAT_SITE_CAPACITY {
			if !w.combatSiteUsed[siteSlot] do continue
			if w.combatSites.kingdom[siteSlot] == kingdom do combatSites += 1
		}
		if siteDebug {
			for siteSlot in 0..<game.COMBAT_SITE_CAPACITY {
				if !w.combatSiteUsed[siteSlot] do continue
				if w.combatSites.kingdom[siteSlot] != kingdom do continue
				fmt.printf(
					"    site k%d town=%d kind=%v at (%d,%d) work=%d townExists=%v\n",
					kingdom,
					w.combatSites.town[siteSlot],
					w.combatSites.kind[siteSlot],
					w.combatSites.x[siteSlot],
					w.combatSites.y[siteSlot],
					d32.ToInt(w.combatSites.work[siteSlot]),
					game.WorldTownExists(w, kingdom, w.combatSites.town[siteSlot]),
				)
			}
		}
		hall := ""
		capitalSlot := w.kingdoms[kingdom].capitalSlot
		if capitalSlot >= 0 && capitalSlot < game.TOWN_CAPACITY &&
			w.kingdoms[kingdom].townUsed[capitalSlot] {
			town := &w.kingdoms[kingdom].towns[capitalSlot]
			active := 0
			for site in town.constructions {
				if site.active do active += 1
			}
			hall = fmt.tprintf(
				" [capital citizens=%d villagers=%d builders=%d farmers=%d water=%d wood=%d foodShort=%%%d waterShort=%%%d homes=%d farmlands=%d area=%d milestones=%d/%d pending=%v sites=%d archery=%d turtlePen=%d growth cd=%d/%d speed=%d pendingN=%d era=%d]",
				town.citizens,
				town.villagers,
				town.builders,
				town.farmers,
				town.waterCollectors,
				d32.ToInt(town.wood),
				// Shortage is a fraction of demand, so print it as a percentage:
				// truncating to an integer showed 0 for every shortage under 100%.
				d32.ToInt(d32.Mul(town.foodShortage, d32.FromInt(100))),
				d32.ToInt(d32.Mul(town.waterShortage, d32.FromInt(100))),
				town.homes,
				town.farmlands,
				town.areaRadius,
				town.milestonesChosen,
				town.milestonesEarned,
				town.milestonePending,
				active,
				town.buildingCounts[.ArcheryRange],
				town.buildingCounts[.TurtlePen],
				d32.ToInt(town.growthCooldown),
				d32.ToInt(town.growthInterval),
				d32.ToInt(town.growthSpeed),
				town.growthPending,
				game.TownEra(w, kingdom, capitalSlot),
			)
		}
		fmt.printf(
			"  k%d towns=%d coastal=%d citizens=%d insight=%d contacts=%d wars=%d"+
			" military=%d villagers=%d explorers=%d turtles=%d turtlePens=%d"+
			" boats=%v seaPower=%v walls=%d bridges=%d works=%d combatSites=%d engineers=%d\n",
			kingdom,
			game.KingdomTownCount(w, kingdom),
			w.kingdoms[kingdom].coastalTownCount,
			snapshot.counts[.Villager],
			game.KingdomInsight(w, kingdom),
			contacts,
			wars,
			military,
			snapshot.counts[.Villager],
			snapshot.counts[.Explorer],
			snapshot.counts[.Turtle],
			turtlePen,
			game.KingdomHasTech(w, kingdom, .CoastalBoats),
			game.KingdomHasTech(w, kingdom, .SeaPower),
			walls,
			bridges,
			works,
			combatSites,
			snapshot.counts[.CombatBuilder],
		)
		fmt.println(hall)
	}
}

printFinal :: proc(w: ^game.World) {
	alive := 0
	for kingdom in 0..<game.KINGDOMS_CAPACITY {
		if w.kingdomUsed[kingdom] do alive += 1
	}
	fmt.printf("final: alive=%d gameOver=%v winner=%d\n", alive, w.gameOver, w.winnerKingdom)
}

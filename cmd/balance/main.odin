// Headless balance harness.
//
// Runs whole matches with every kingdom on the scripted brain and prints one CSV
// row per match, so a tuning change can be measured against the same seeds
// instead of argued about. This is the control group for balance work: the
// scripted AI plays every seat, no policy is involved, and the numbers describe
// the game rather than a model.
//
// Usage:
//   odin run cmd/balance -- --seeds 40 --map-size 256 --kingdoms 2 --ticks 20000
//   ... --seed-start 12001   # first seed; seeds run consecutively from here
//   ... --islands 8          # override the generated island count
//   ... --sample 32          # telemetry sampling interval in ticks
//   ... --label before       # echoed in every row, for joining runs
//
// The row is wide on purpose: one row per match, per-kingdom 0..3 columns in a
// fixed order, match totals afterwards, so `tools/balance_report.py` can
// aggregate runs without guessing a schema. Columns are written through `Row`
// rather than a printf list so adding one cannot silently shift the rest.
package balance

import game "../.."
import "../../d32"
import "core:fmt"
import "core:os"
import "core:strconv"

WORLD_WIDE :: -1
KINGDOM_COLUMNS :: 23

Options :: struct {
	mapSize:      int,
	kingdoms:     int,
	ticks:        int,
	seeds:        int,
	seedStart:    u64,
	islands:      int,
	sample:       int,
	label:        string,
	series:       string,
	quiet:        bool,
	kingdomColumns: int,
}

// A CSV line under construction. Every value gets exactly one comma before it
// except the first, which is why the row cannot drift out of alignment when a
// column is added.
Row :: struct {
	buf:    [dynamic]u8,
	first:  bool,
	fields: int,
}

row_init :: proc(row: ^Row) {
	row.first = true
	row.fields = 0
}

row_separator :: proc(row: ^Row) {
	row.fields += 1
	if row.first {
		row.first = false
		return
	}
	append(&row.buf, ',')
}

row_int :: proc(row: ^Row, value: int) {
	row_separator(row)
	buffer: [32]u8
	text := fmt.bprintf(buffer[:], "%d", value)
	append(&row.buf, text)
}

row_uint :: proc(row: ^Row, value: u64) {
	row_separator(row)
	buffer: [32]u8
	text := fmt.bprintf(buffer[:], "%d", value)
	append(&row.buf, text)
}

row_text :: proc(row: ^Row, text: string) {
	row_separator(row)
	append(&row.buf, text)
}

row_float :: proc(row: ^Row, value: f64, digits: int) {
	row_separator(row)
	buffer: [32]u8
	text :=
		digits == 1 ? fmt.bprintf(buffer[:], "%.1f", value) : fmt.bprintf(buffer[:], "%.2f", value)
	append(&row.buf, text)
}

row_bool :: proc(row: ^Row, value: bool) {
	row_text(row, value ? "true" : "false")
}

row_empty :: proc(row: ^Row, count: int) {
	for _ in 0 ..< count do row_separator(row)
}

row_flush :: proc(row: ^Row) {
	append(&row.buf, '\n')
	fmt.print(string(row.buf[:]))
	clear(&row.buf)
	row.first = true
	row.fields = 0
}

row_append_to :: proc(row: ^Row, out: ^[dynamic]u8) {
	for byte in row.buf do append(out, byte)
	append(out, '\n')
	clear(&row.buf)
	row.first = true
	row.fields = 0
}

main :: proc() {
	options := Options {
		mapSize   = 256,
		kingdoms  = 2,
		ticks     = 20000,
		seeds     = 40,
		seedStart = 1,
		sample    = 32,
		label     = "control",
	}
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
		case "--ticks":
			if parsed, ok := strconv.parse_int(value); ok do options.ticks = parsed
			index += 1
		case "--seeds":
			if parsed, ok := strconv.parse_int(value); ok do options.seeds = parsed
			index += 1
		case "--seed-start":
			if parsed, ok := strconv.parse_u64(value); ok do options.seedStart = parsed
			index += 1
		case "--islands":
			if parsed, ok := strconv.parse_int(value); ok do options.islands = parsed
			index += 1
		case "--sample":
			if parsed, ok := strconv.parse_int(value); ok do options.sample = parsed
			index += 1
		case "--label":
			options.label = value
			index += 1
		case "--series":
			options.series = value
			index += 1
		case "--quiet":
			options.quiet = true
		case:
			fmt.eprintf("unknown option %q\n", name)
			os.exit(2)
		}
	}
	if options.mapSize <= 0 || options.kingdoms < 2 ||
		options.kingdoms > game.KINGDOMS_CAPACITY ||
		options.ticks <= 0 || options.seeds <= 0 || options.sample <= 0 {
		fmt.eprintln("bad options")
		os.exit(2)
	}

	options.kingdomColumns = kingdom_columns_count()
	if !options.quiet do print_header()
	series: [dynamic]u8
	defer delete(series)
	seriesRow: Row
	defer delete(seriesRow.buf)
	row_init(&seriesRow)
	if options.series != "" {
		for name in ([]string{
			"label", "seed", "tick", "kingdom", "alive", "towns", "population", "military",
			"military_share", "era", "food_shortage", "water_shortage", "hall_worst", "wood",
			"farmlands", "homes", "walls", "bridges", "works", "sites",
		}) {
			row_text(&seriesRow, name)
		}
		row_append_to(&seriesRow, &series)
	}
	for index in 0 ..< options.seeds {
		seed := options.seedStart+u64(index)
		run_match(options, seed, &series, &seriesRow)
	}
	if options.series != "" {
		if writeError := os.write_entire_file(options.series, series[:]); writeError != nil {
			fmt.eprintf("series write failed: %v\n", writeError)
			os.exit(1)
		}
	}
}

unit_key :: proc(kind: game.UnitKind) -> string {
	switch kind {
	case .Villager: return "villager"
	case .Builder: return "builder"
	case .CombatBuilder: return "combat_builder"
	case .WaterCollector: return "water_collector"
	case .Farmer: return "farmer"
	case .Knight: return "knight"
	case .Archer: return "archer"
	case .Mage: return "mage"
	case .Giant: return "giant"
	case .Turtle: return "turtle"
	case .Catapult: return "catapult"
	case .Rogue: return "rogue"
	case .Explorer: return "explorer"
	}
	unreachable()
}

building_key :: proc(kind: game.BuildingKind) -> string {
	switch kind {
	case .TownHall: return "town_hall"
	case .Home: return "home"
	case .Farmland: return "farmland"
	case .Wall: return "wall"
	case .Bridge: return "bridge"
	case .Cannon: return "cannon"
	case .Watchtower: return "watchtower"
	case .ArcheryRange: return "archery_range"
	case .MagicSchool: return "magic_school"
	case .GiantPen: return "giant_pen"
	case .SiegeWorkshop: return "siege_workshop"
	case .TurtlePen: return "turtle_pen"
	case .ThievesGuild: return "thieves_guild"
	case .Path: return "path"
	case .DistrictHall: return "district_hall"
	case .GiantMortar: return "giant_mortar"
	case .Harbor: return "harbor"
	case .Granary: return "granary"
	case .AlchemistWorkshop: return "alchemist_workshop"
	case .FireworksGuild: return "fireworks_guild"
	case .StarfallSpire: return "starfall_spire"
	}
	unreachable()
}

tech_key :: proc(tech: game.CrownTech) -> string {
	switch tech {
	case .CoastalBoats: return "coastal_boats"
	case .FishingFlotillas: return "fishing_flotillas"
	case .Harbor: return "harbor"
	case .SeaPower: return "sea_power"
	case .Blockade: return "blockade"
	case .CropRotation: return "crop_rotation"
	case .Irrigation: return "irrigation"
	case .Granary: return "granary"
	case .LandReclamation: return "land_reclamation"
	case .Metropolis: return "metropolis"
	case .Carpentry: return "carpentry"
	case .Masonry: return "masonry"
	case .Roadworks: return "roadworks"
	case .Bridgeworks: return "bridgeworks"
	case .BridgeProject: return "bridge_project"
	case .Charters: return "charters"
	case .Census: return "census"
	case .Bureaucracy: return "bureaucracy"
	case .Surveyors: return "surveyors"
	case .HighCouncil: return "high_council"
	case .Drill: return "drill"
	case .Armory: return "armory"
	case .Fortification: return "fortification"
	case .Siegecraft: return "siegecraft"
	case .Muster: return "muster"
	}
	unreachable()
}

order_key :: proc(kind: game.OrderKind) -> string {
	switch kind {
	case .GiantMortar: return "giant_mortar"
	case .Blockade: return "blockade"
	case .GlacierShell: return "glacier_shell"
	case .SiegeTremor: return "siege_tremor"
	case .Starfall: return "starfall"
	case .WaterBomber: return "water_bomber"
	case .MiasmaBarrage: return "miasma_barrage"
	case .NapalmBarrage: return "napalm_barrage"
	}
	unreachable()
}

branch_key :: proc(branch: game.CrownBranch) -> string {
	switch branch {
	case .Seafaring: return "seafaring"
	case .Provisioning: return "provisioning"
	case .Industry: return "industry"
	case .Statecraft: return "statecraft"
	case .Warfare: return "warfare"
	}
	unreachable()
}

damage_key :: proc(kind: game.DamageKind) -> string {
	switch kind {
	case .Melee: return "melee"
	case .Projectile: return "projectile"
	case .Area: return "area"
	case .Ranged: return "ranged"
	case .Fire: return "fire"
	case .Drowning: return "drown"
	case .Poison: return "poison"
	case .Weather: return "weather"
	}
	unreachable()
}

write_kingdom_field :: proc(row: ^Row, kingdom: int, name: string) {
	buffer: [160]u8
	row_text(row, fmt.bprintf(buffer[:], "k%d_%s", kingdom, name))
}

write_kingdom_header_fields :: proc(row: ^Row, kingdom: int) {
	for name in ([]string {
		"alive", "elim_tick", "towns_peak", "towns_final", "pop_peak", "pop_final",
		"era", "food_peak", "walls", "bridges", "works", "sites", "orders", "techs",
		"war_decl", "founded", "builds", "units_final", "hall_worst", "wars_active",
		"food_mean", "food_starved", "deaths",
		"military_peak", "military_final", "military_share_peak",
	}) {
		write_kingdom_field(row, kingdom, name)
	}
	buf: [160]u8
	for kind in game.UnitKind {
		row_text(row, fmt.bprintf(buf[:], "k%d_unit_peak_%s", kingdom, unit_key(kind)))
		row_text(row, fmt.bprintf(buf[:], "k%d_unit_final_%s", kingdom, unit_key(kind)))
	}
	for kind in game.BuildingKind {
		row_text(row, fmt.bprintf(buf[:], "k%d_building_peak_%s", kingdom, building_key(kind)))
		row_text(row, fmt.bprintf(buf[:], "k%d_building_final_%s", kingdom, building_key(kind)))
	}
	for tech in game.CrownTech do row_text(row, fmt.bprintf(buf[:], "k%d_tech_%s", kingdom, tech_key(tech)))
	for kind in game.UnitKind {
		row_text(row, fmt.bprintf(buf[:], "k%d_train_%s", kingdom, unit_key(kind)))
		row_text(row, fmt.bprintf(buf[:], "k%d_recall_%s", kingdom, unit_key(kind)))
	}
	for kind in game.BuildingKind do row_text(row, fmt.bprintf(buf[:], "k%d_build_%s", kingdom, building_key(kind)))
	for kind in game.OrderKind do row_text(row, fmt.bprintf(buf[:], "k%d_order_%s", kingdom, order_key(kind)))
	for branch in game.CrownBranch do row_text(row, fmt.bprintf(buf[:], "k%d_research_%s", kingdom, branch_key(branch)))
	for kind in game.UnitKind {
		row_text(row, fmt.bprintf(buf[:], "k%d_kills_by_unit_%s", kingdom, unit_key(kind)))
		row_text(row, fmt.bprintf(buf[:], "k%d_damage_by_unit_%s", kingdom, unit_key(kind)))
	}
	for kind in game.BuildingKind {
		row_text(row, fmt.bprintf(buf[:], "k%d_kills_by_building_%s", kingdom, building_key(kind)))
		row_text(row, fmt.bprintf(buf[:], "k%d_damage_by_building_%s", kingdom, building_key(kind)))
	}
	for kind in game.OrderKind {
		row_text(row, fmt.bprintf(buf[:], "k%d_kills_by_order_%s", kingdom, order_key(kind)))
		row_text(row, fmt.bprintf(buf[:], "k%d_damage_by_order_%s", kingdom, order_key(kind)))
	}
	for kind in game.DamageKind {
		row_text(row, fmt.bprintf(buf[:], "k%d_deaths_%s", kingdom, damage_key(kind)))
		row_text(row, fmt.bprintf(buf[:], "k%d_damage_taken_%s", kingdom, damage_key(kind)))
	}
	for slot in 0 ..< game.KINGDOMS_CAPACITY {
		row_text(row, fmt.bprintf(buf[:], "k%d_killed_by_k%d", kingdom, slot))
	}
	for slot in 0 ..< game.KINGDOMS_CAPACITY {
		row_text(row, fmt.bprintf(buf[:], "k%d_kills_of_k%d", kingdom, slot))
	}
}

kingdom_columns_count :: proc() -> int {
	row: Row
	defer delete(row.buf)
	row_init(&row)
	write_kingdom_header_fields(&row, 0)
	return row.fields
}

print_header :: proc() {
	row: Row
	defer delete(row.buf)
	row_init(&row)
	for name in ([]string {
		"label", "seed", "map", "kingdoms", "tick_limit", "end_tick", "game_over", "winner",
		"eliminations", "contact_tick", "wars_declared", "peaces", "orders_fired", "max_era",
		"deaths_damage", "deaths_melee", "deaths_ranged", "deaths_projectile", "deaths_area",
		"deaths_fire", "deaths_weather", "deaths_drown", "deaths_poison", "removals_other",
	}) {
		row_text(&row, name)
	}
	for kingdom in 0 ..< game.KINGDOMS_CAPACITY do write_kingdom_header_fields(&row, kingdom)
	row_flush(&row)
}

KingdomPeak :: struct {
	elimTick:    int,
	townsPeak:   int,
	popPeak:     int,
	eraPeak:     int,
	foodPeak:    f32,
	// Exposure, not just the peak: a realm that touches 100 % shortage for one
	// sample at the founding is not the same as one that starves for a third of
	// the match, and the peak alone cannot tell them apart.
	foodSum:     f64,
	foodSamples: int,
	foodStarved: int,
	// Lowest town-hall health fraction seen in any sample. 1 means no siege
	// ever landed on a hall; the fraction says how close a war came.
	hallWorst:   f32,
	unitPeak:    [game.UnitKind]int,
	buildingPeak: [game.BuildingKind]int,
	militaryPeak: int,
	militarySharePeak: f32,
}

run_match :: proc(options: Options, seed: u64, series: ^[dynamic]u8, seriesRow: ^Row) {
	settings := game.WorldGenerationSettingsDefault()
	settings.seed = seed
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
		fmt.eprintf("seed=%d generation failed\n", seed)
		os.exit(1)
	}
	game.WorldConfigureGame(w, {}, -1, true)

	peak: [game.KINGDOMS_CAPACITY]KingdomPeak
	alive: [game.KINGDOMS_CAPACITY]bool
	for kingdom in 0 ..< game.KINGDOMS_CAPACITY {
		peak[kingdom].eraPeak = -1
		peak[kingdom].hallWorst = 1
		alive[kingdom] = w.kingdomUsed[kingdom]
	}
	contactTick := -1
	endTick := 0
	for tick in 0 ..< options.ticks {
		game.WorldTick(w)
		endTick = tick+1
		if contactTick < 0 && first_contact(w, options.kingdoms) {
			contactTick = endTick
		}
		if endTick%options.sample == 0 || w.gameOver {
			sample_world(w, options, seed, &peak, &alive, endTick, series, seriesRow)
		}
		if w.gameOver do break
	}

	eliminations := 0
	for kingdom in 0 ..< options.kingdoms {
		if alive[kingdom] && !w.kingdomUsed[kingdom] do eliminations += 1
		if !w.kingdomUsed[kingdom] && peak[kingdom].elimTick < 0 do peak[kingdom].elimTick = endTick
	}

	finalUnits: [game.KINGDOMS_CAPACITY][game.UnitKind]int
	for slot in 0 ..< w.unitHighWater {
		if !w.unitUsed[slot] || w.units.type[slot] == nil do continue
		kingdom := w.units.kingdome[slot]
		if kingdom < 0 || kingdom >= options.kingdoms do continue
		finalUnits[kingdom][game.UnitKindOf(w.units.type[slot])] += 1
	}
	finalMilitary: [game.KINGDOMS_CAPACITY]int
	for kingdom in 0 ..< options.kingdoms {
		for kind in game.UnitKind {
			if game.AIKindIsWarrior(kind) do finalMilitary[kingdom] += finalUnits[kingdom][kind]
		}
	}
	finalBuildings: [game.KINGDOMS_CAPACITY][game.BuildingKind]int
	for kingdom in 0 ..< options.kingdoms {
		for townSlot in 0 ..< game.TOWN_CAPACITY {
			if !w.kingdoms[kingdom].townUsed[townSlot] do continue
			town := &w.kingdoms[kingdom].towns[townSlot]
			for kind in game.BuildingKind do finalBuildings[kingdom][kind] += town.buildingCounts[kind]
		}
	}

	deaths := [game.DamageKind]u64{}
	removals: u64 = 0
	ordersFired: u64 = 0
	for kingdom in 0 ..< game.KINGDOMS_CAPACITY {
		for kind in game.DamageKind do deaths[kind] += w.unitDeaths[kingdom][kind]
		removals += w.unitRemovals[kingdom]
		ordersFired += w.commandTally[kingdom].orders
	}
	damageTotal: u64 = 0
	for kind in game.DamageKind do damageTotal += deaths[kind]
	removalsOther := removals > damageTotal ? removals-damageTotal : 0

	maxEra := 0
	for kingdom in 0 ..< options.kingdoms {
		maxEra = max(maxEra, peak[kingdom].eraPeak)
	}

	row: Row
	defer delete(row.buf)
	row_init(&row)
	row_text(&row, options.label)
	row_uint(&row, seed)
	row_int(&row, options.mapSize)
	row_int(&row, options.kingdoms)
	row_int(&row, options.ticks)
	row_int(&row, endTick)
	row_bool(&row, w.gameOver)
	row_int(&row, w.winnerKingdom)
	row_int(&row, eliminations)
	row_int(&row, contactTick)
	row_uint(&row, w.warsStarted)
	row_uint(&row, w.warsEnded)
	row_uint(&row, ordersFired)
	row_int(&row, maxEra)
	row_uint(&row, damageTotal)
	row_uint(&row, deaths[.Melee])
	row_uint(&row, deaths[.Ranged])
	row_uint(&row, deaths[.Projectile])
	row_uint(&row, deaths[.Area])
	row_uint(&row, deaths[.Fire])
	row_uint(&row, deaths[.Weather])
	row_uint(&row, deaths[.Drowning])
	row_uint(&row, deaths[.Poison])
	row_uint(&row, removalsOther)

	for kingdom in 0 ..< game.KINGDOMS_CAPACITY {
		if kingdom >= options.kingdoms {
			row_empty(&row, options.kingdomColumns)
			continue
		}
		townsFinal, popFinal, walls, bridges, works, sites := final_state(w, kingdom)
		tally := &w.commandTally[kingdom]
		aliveFlag := 0
		if w.kingdomUsed[kingdom] do aliveFlag = 1
		// A surviving kingdom never gets an elimination tick; 0 would read as
		// "eliminated at tick zero".
		elimTick := -1
		if aliveFlag == 0 do elimTick = peak[kingdom].elimTick
		samples := max(peak[kingdom].foodSamples, 1)
		row_int(&row, aliveFlag)
		row_int(&row, elimTick)
		row_int(&row, peak[kingdom].townsPeak)
		row_int(&row, townsFinal)
		row_int(&row, peak[kingdom].popPeak)
		row_int(&row, popFinal)
		row_int(&row, peak[kingdom].eraPeak)
		row_int(&row, int(peak[kingdom].foodPeak*100))
		row_int(&row, walls)
		row_int(&row, bridges)
		row_int(&row, works)
		row_int(&row, sites)
		row_uint(&row, tally.orders)
		row_int(&row, card(w.kingdoms[kingdom].techs))
		row_uint(&row, tally.wars)
		row_uint(&row, tally.founded)
		row_uint(&row, tally.builds)
		row_int(&row, final_units(w, kingdom))
		row_int(&row, int(peak[kingdom].hallWorst*100))
		row_int(&row, active_wars(w, kingdom, options.kingdoms))
		row_float(&row, peak[kingdom].foodSum/f64(samples), 1)
		row_float(&row, 100*f64(peak[kingdom].foodStarved)/f64(samples), 1)
		row_int(&row, kingdom_deaths(w, kingdom))
		row_int(&row, peak[kingdom].militaryPeak)
		row_int(&row, finalMilitary[kingdom])
		row_float(&row, f64(peak[kingdom].militarySharePeak), 2)
		for kind in game.UnitKind {
			row_int(&row, peak[kingdom].unitPeak[kind])
			row_int(&row, finalUnits[kingdom][kind])
		}
		for kind in game.BuildingKind {
			row_int(&row, peak[kingdom].buildingPeak[kind])
			row_int(&row, finalBuildings[kingdom][kind])
		}
		for tech in game.CrownTech do row_int(&row, tech in w.kingdoms[kingdom].techs ? 1 : 0)
		for kind in game.UnitKind {
			row_uint(&row, tally.trainTargets[kind])
			row_uint(&row, tally.recallSources[kind])
		}
		for kind in game.BuildingKind do row_uint(&row, tally.buildsByKind[kind])
		for kind in game.OrderKind do row_uint(&row, tally.ordersByKind[kind])
		for branch in game.CrownBranch do row_uint(&row, tally.researchBranches[branch])
		for kind in game.UnitKind {
			row_uint(&row, w.killsByUnit[kingdom][kind])
			row_uint(&row, damage_points(w.damageByUnit[kingdom][kind]))
		}
		for kind in game.BuildingKind {
			row_uint(&row, w.killsByBuilding[kingdom][kind])
			row_uint(&row, damage_points(w.damageByBuilding[kingdom][kind]))
		}
		for kind in game.OrderKind {
			row_uint(&row, w.killsByOrder[kingdom][kind])
			row_uint(&row, damage_points(w.damageByOrder[kingdom][kind]))
		}
		for kind in game.DamageKind {
			row_uint(&row, w.unitDeaths[kingdom][kind])
			row_uint(&row, damage_points(w.unitDamageTaken[kingdom][kind]))
		}
		for attacker in 0 ..< game.KINGDOMS_CAPACITY {
			row_uint(&row, w.killsByAttacker[kingdom][attacker])
		}
		for victim in 0 ..< game.KINGDOMS_CAPACITY {
			row_uint(&row, w.killsByAttacker[victim][kingdom])
		}
	}
	row_flush(&row)
}

first_contact :: proc(w: ^game.World, kingdoms: int) -> bool {
	for a in 0 ..< kingdoms {
		for b in a+1 ..< kingdoms {
			if game.KingdomsMet(w, a, b) do return true
		}
	}
	return false
}

write_series_line :: proc(
	row: ^Row,
	series: ^[dynamic]u8,
	label: string,
	seed: u64,
	tick, kingdom: int,
	alive: bool,
	towns, population, military: int,
	share: f32,
	era: int,
	food, water, hall, wood: f32,
	farmlands, homes, walls, bridges, works, sites: int,
) {
	row_init(row)
	row_text(row, label)
	row_uint(row, seed)
	row_int(row, tick)
	row_int(row, kingdom)
	row_int(row, alive ? 1 : 0)
	row_int(row, towns)
	row_int(row, population)
	row_int(row, military)
	row_float(row, f64(share), 2)
	row_int(row, era)
	row_float(row, f64(food), 2)
	row_float(row, f64(water), 2)
	row_float(row, f64(hall), 2)
	row_float(row, f64(wood), 1)
	row_int(row, farmlands)
	row_int(row, homes)
	row_int(row, walls)
	row_int(row, bridges)
	row_int(row, works)
	row_int(row, sites)
	row_append_to(row, series)
}

damage_points :: proc(raw: u64) -> u64 {
	return raw / u64(d32.SCALE)
}

sample_world :: proc(
	w: ^game.World,
	options: Options,
	seed: u64,
	peak: ^[game.KINGDOMS_CAPACITY]KingdomPeak,
	alive: ^[game.KINGDOMS_CAPACITY]bool,
	tick: int,
	series: ^[dynamic]u8,
	seriesRow: ^Row,
) {
	unitCounts: [game.KINGDOMS_CAPACITY][game.UnitKind]int
	for slot in 0 ..< w.unitHighWater {
		if !w.unitUsed[slot] || w.units.type[slot] == nil do continue
		kingdom := w.units.kingdome[slot]
		if kingdom < 0 || kingdom >= options.kingdoms do continue
		unitCounts[kingdom][game.UnitKindOf(w.units.type[slot])] += 1
	}
	for kingdom in 0 ..< game.KINGDOMS_CAPACITY {
		if kingdom >= options.kingdoms do break
		if !w.kingdomUsed[kingdom] {
			if alive[kingdom] && peak[kingdom].elimTick < 0 do peak[kingdom].elimTick = tick
			if options.series != "" {
				write_series_line(seriesRow, series, options.label, seed, tick, kingdom, false,
					0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
			}
			continue
		}
		towns := 0
		population := 0
		food := f32(0)
		water := f32(0)
		eraMax := 0
		hallWorst := f32(1)
		wood := f32(0)
		farmlands := 0
		homes := 0
		sites := 0
		buildings: [game.BuildingKind]int
		for townSlot in 0 ..< game.TOWN_CAPACITY {
			if !w.kingdoms[kingdom].townUsed[townSlot] do continue
			town := &w.kingdoms[kingdom].towns[townSlot]
			towns += 1
			population += town.citizens
			era := game.TownEra(w, kingdom, townSlot)
			eraMax = max(eraMax, era)
			peak[kingdom].eraPeak = max(peak[kingdom].eraPeak, era)
			food = max(food, game.PositionToF32(town.foodShortage))
			water = max(water, game.PositionToF32(town.waterShortage))
			wood += game.PositionToF32(town.wood)
			farmlands += town.farmlands
			homes += town.homes
			for kind in game.BuildingKind do buildings[kind] += town.buildingCounts[kind]
			hallSlot := town.hallSlot
			if hallSlot >= 0 && hallSlot < game.BUILDING_CAPACITY && w.buildingUsed[hallSlot] {
				maximum := game.BuildingMaxHealth(w, hallSlot)
				if maximum > 0 {
					share := f32(w.buildings.health[hallSlot])/f32(maximum)
					hallWorst = min(hallWorst, share)
					peak[kingdom].hallWorst = min(peak[kingdom].hallWorst, share)
				}
			}
		}
		for siteSlot in 0 ..< game.COMBAT_SITE_CAPACITY {
			if w.combatSiteUsed[siteSlot] && w.combatSites.kingdom[siteSlot] == kingdom do sites += 1
		}
		military := 0
		for kind in game.UnitKind {
			count := unitCounts[kingdom][kind]
			peak[kingdom].unitPeak[kind] = max(peak[kingdom].unitPeak[kind], count)
			if game.AIKindIsWarrior(kind) do military += count
		}
		for kind in game.BuildingKind {
			peak[kingdom].buildingPeak[kind] = max(peak[kingdom].buildingPeak[kind], buildings[kind])
		}
		share := f32(0)
		if population > 0 do share = f32(military)/f32(population)
		peak[kingdom].militaryPeak = max(peak[kingdom].militaryPeak, military)
		peak[kingdom].militarySharePeak = max(peak[kingdom].militarySharePeak, share)
		peak[kingdom].townsPeak = max(peak[kingdom].townsPeak, towns)
		peak[kingdom].popPeak = max(peak[kingdom].popPeak, population)
		peak[kingdom].foodPeak = max(peak[kingdom].foodPeak, food)
		peak[kingdom].foodSum += f64(food)
		peak[kingdom].foodSamples += 1
		if food >= 0.9 do peak[kingdom].foodStarved += 1
		if options.series != "" {
			walls := buildings[.Wall]
			bridges := buildings[.Bridge]
			works := buildings[.Watchtower]+buildings[.Cannon]+buildings[.GiantMortar]+
				buildings[.FireworksGuild]+buildings[.StarfallSpire]
			write_series_line(seriesRow, series, options.label, seed, tick, kingdom, true,
				towns, population, military, share, eraMax, food, water, hallWorst, wood,
				farmlands, homes, walls, bridges, works, sites)
		}
	}
}

final_state :: proc(w: ^game.World, kingdom: int) -> (towns, population, walls, bridges, works, sites: int) {
	for townSlot in 0 ..< game.TOWN_CAPACITY {
		if !w.kingdoms[kingdom].townUsed[townSlot] do continue
		town := &w.kingdoms[kingdom].towns[townSlot]
		towns += 1
		population += town.citizens
		walls += town.buildingCounts[.Wall]
		bridges += town.buildingCounts[.Bridge]
		works +=
			town.buildingCounts[.Watchtower]+
			town.buildingCounts[.Cannon]+
			town.buildingCounts[.GiantMortar]+
			town.buildingCounts[.FireworksGuild]+
			town.buildingCounts[.StarfallSpire]
	}
	for siteSlot in 0 ..< game.COMBAT_SITE_CAPACITY {
		if w.combatSiteUsed[siteSlot] && w.combatSites.kingdom[siteSlot] == kingdom do sites += 1
	}
	return
}

// Killed units, by kingdom, summed over the damage kinds.
kingdom_deaths :: proc(w: ^game.World, kingdom: int) -> int {
	total := 0
	for kind in game.DamageKind do total += int(w.unitDeaths[kingdom][kind])
	return total
}

// Wars standing at the final tick. The command tally only sees declarations
// issued as commands, while the scripted brain declares through
// `KingdomDeclareWar` directly, so this is the honest per-kingdom number.
active_wars :: proc(w: ^game.World, kingdom: int, kingdoms: int) -> int {
	count := 0
	for other in 0 ..< kingdoms {
		if other == kingdom do continue
		if game.KingdomAtWar(w, kingdom, other) do count += 1
	}
	return count
}

final_units :: proc(w: ^game.World, kingdom: int) -> int {
	count := 0
	for slot in 0 ..< game.UNIT_CAPACITY {
		if !w.unitUsed[slot] do continue
		if w.units.kingdome[slot] == kingdom do count += 1
	}
	return count
}

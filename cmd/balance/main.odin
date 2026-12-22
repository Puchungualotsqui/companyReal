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
import "core:fmt"
import "core:os"
import "core:strconv"

WORLD_WIDE :: -1
KINGDOM_COLUMNS :: 23

Options :: struct {
	mapSize:   int,
	kingdoms:  int,
	ticks:     int,
	seeds:     int,
	seedStart: u64,
	islands:   int,
	sample:    int,
	label:     string,
	quiet:     bool,
}

// A CSV line under construction. Every value gets exactly one comma before it
// except the first, which is why the row cannot drift out of alignment when a
// column is added.
Row :: struct {
	buf:   [dynamic]u8,
	first: bool,
}

row_init :: proc(row: ^Row) {
	row.first = true
}

row_separator :: proc(row: ^Row) {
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

	if !options.quiet do print_header()
	for index in 0 ..< options.seeds {
		seed := options.seedStart+u64(index)
		run_match(options, seed)
	}
}

print_header :: proc() {
	row: Row
	defer delete(row.buf)
	row_init(&row)
	for name in ([]string {
		"label",
		"seed",
		"map",
		"kingdoms",
		"tick_limit",
		"end_tick",
		"game_over",
		"winner",
		"eliminations",
		"contact_tick",
		"wars_declared",
		"peaces",
		"orders_fired",
		"max_era",
		"deaths_damage",
		"deaths_melee",
		"deaths_ranged",
		"deaths_projectile",
		"deaths_area",
		"deaths_fire",
		"deaths_weather",
		"deaths_drown",
		"deaths_poison",
		"removals_other",
	}) {
		row_text(&row, name)
	}
	kingdom_names := []string {
		"alive",
		"elim_tick",
		"towns_peak",
		"towns_final",
		"pop_peak",
		"pop_final",
		"era",
		"food_peak",
		"walls",
		"bridges",
		"works",
		"sites",
		"orders",
		"techs",
		"war_decl",
		"founded",
		"builds",
		"units_final",
		"hall_worst",
		"wars_active",
		"food_mean",
		"food_starved",
		"deaths",
	}
	for kingdom in 0 ..< game.KINGDOMS_CAPACITY {
		for name in kingdom_names {
			buffer: [32]u8
			row_text(&row, fmt.bprintf(buffer[:], "k%d_%s", kingdom, name))
		}
	}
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
}

run_match :: proc(options: Options, seed: u64) {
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
			sample_world(w, options.kingdoms, &peak, &alive, endTick)
		}
		if w.gameOver do break
	}

	eliminations := 0
	for kingdom in 0 ..< options.kingdoms {
		if alive[kingdom] && !w.kingdomUsed[kingdom] do eliminations += 1
		if !w.kingdomUsed[kingdom] && peak[kingdom].elimTick < 0 do peak[kingdom].elimTick = endTick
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
			row_empty(&row, KINGDOM_COLUMNS)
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

sample_world :: proc(
	w: ^game.World,
	kingdoms: int,
	peak: ^[game.KINGDOMS_CAPACITY]KingdomPeak,
	alive: ^[game.KINGDOMS_CAPACITY]bool,
	tick: int,
) {
	for kingdom in 0 ..< game.KINGDOMS_CAPACITY {
		if kingdom >= kingdoms do break
		if !w.kingdomUsed[kingdom] {
			if alive[kingdom] && peak[kingdom].elimTick < 0 do peak[kingdom].elimTick = tick
			continue
		}
		towns := 0
		population := 0
		food := f32(0)
		for townSlot in 0 ..< game.TOWN_CAPACITY {
			if !w.kingdoms[kingdom].townUsed[townSlot] do continue
			town := &w.kingdoms[kingdom].towns[townSlot]
			towns += 1
			population += town.citizens
			era := game.TownEra(w, kingdom, townSlot)
			peak[kingdom].eraPeak = max(peak[kingdom].eraPeak, era)
			food = max(food, game.PositionToF32(town.foodShortage))
			hallSlot := town.hallSlot
			if hallSlot >= 0 && hallSlot < game.BUILDING_CAPACITY && w.buildingUsed[hallSlot] {
				maximum := game.BuildingMaxHealth(w, hallSlot)
				if maximum > 0 {
					share := f32(w.buildings.health[hallSlot])/f32(maximum)
					peak[kingdom].hallWorst = min(peak[kingdom].hallWorst, share)
				}
			}
		}
		peak[kingdom].townsPeak = max(peak[kingdom].townsPeak, towns)
		peak[kingdom].popPeak = max(peak[kingdom].popPeak, population)
		peak[kingdom].foodPeak = max(peak[kingdom].foodPeak, food)
		peak[kingdom].foodSum += f64(food)
		peak[kingdom].foodSamples += 1
		if food >= 0.9 do peak[kingdom].foodStarved += 1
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

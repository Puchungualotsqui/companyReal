package main

import "base:intrinsics"
import "d32"
import rl "vendor:raylib"

UNIT_CAPACITY :: 500_000
BUILDING_CAPACITY :: 60_000
KINGDOMS_CAPACITY :: 5
// Zero-origin Q16.16 coordinates support dimensions up to 32768 tiles.
WORLD_MAX_DIMENSION :: 32768
WORLD_MAX_TILES :: 1 << 28
// Playable kingdoms plus the dedicated independent-town faction. Independent
// towns live in the last slot but never get a controller, AI, diplomacy or
// victory count.
KINGDOM_SLOTS :: KINGDOMS_CAPACITY+1
NEUTRAL_KINGDOM :: KINGDOMS_CAPACITY

World :: struct {
	units: #soa [UNIT_CAPACITY]Unit,
	unitUsed: [UNIT_CAPACITY]bool,
	unitCount: int,
	unitFreeHint: int,
	// Highest slot ever handed out, so a scan of live units costs what the
	// realm owns instead of the 500 000-slot capacity. Slots are only ever
	// freed by despawn, so every used slot stays below this mark.
	unitHighWater: int,
	// Per-tick cache for the learned contract's placement searches. Derived
	// state: recomputed from the world, never hashed, never saved.
	rlCache: RLCandidateCache,
	// One tick of unit simulation can run on every core. These guard the few
	// shared mutations that cannot be split by unit slot.
	unitMutex:    RecursiveLock, // Damage, construction work, type changes
	spatialMutex: RecursiveLock, // Spatial bucket links
	effectsMutex: RecursiveLock, // Particles
	fireMutex:    RecursiveLock, // Live fire list
	deferDespawn: bool, // Despawn requests are queued during the unit loop
	pendingDespawns: [dynamic]int,
	// Construction work staged by the unit pass, merged by TownConstructionMerge.
	// Owned by the world so separate worlds can tick on separate threads.
	constructionPending: [UNIT_CAPACITY]PendingConstruction,
	constructionPendingMask: [(UNIT_CAPACITY+CONSTRUCTION_MASK_BITS-1)/CONSTRUCTION_MASK_BITS]u64,
	buildings: #soa [BUILDING_CAPACITY]Building,
	buildingUsed: [BUILDING_CAPACITY]bool,
	buildingFreeHint: int, // First slot likely to be free
	decorations: #soa [DECORATION_CAPACITY]Decoration,
	decorationUsed: [DECORATION_CAPACITY]bool,
	decorationCursor: int,
	decorationStumps: int,
	fires: #soa [FIRE_CAPACITY]Fire,
	fireUsed: [FIRE_CAPACITY]bool,
	fireActive: [FIRE_CAPACITY]int, // Compact list of live fire slots
	fireActivePosition: [FIRE_CAPACITY]int, // Index of a slot inside fireActive
	fireCursor: int,
	fireCount: int,
	unitsBurning: int,
	hazardCells: #soa [HAZARD_CAPACITY]HazardCell,
	hazardUsed: [HAZARD_CAPACITY]bool,
	hazardCursor: int,
	hazardTile: []i32,
	gasClouds: #soa [GAS_CLOUD_CAPACITY]GasCloud,
	gasCloudUsed: [GAS_CLOUD_CAPACITY]bool,
	gasCloudCursor: int,
	blood: BloodField,
	particles: #soa [PARTICLE_CAPACITY]Particle,
	particleUsed: [PARTICLE_CAPACITY]bool,
	particleCursor: int,
	particleCount: int,
	particleRandom: u64,
	kingdoms: #soa [KINGDOM_SLOTS]Kingdom,
	kingdomUsed: [KINGDOM_SLOTS]bool,
	kingdomColors: [KINGDOMS_CAPACITY]rl.Color,
	controllers: [KINGDOMS_CAPACITY]Controller,
	humanKingdoms: bit_set[0..<KINGDOMS_CAPACITY], // Shared ownership; peers must agree on it
	playerKingdom: int, // Local player, never part of the simulation
	playerSteamIDs: [KINGDOMS_CAPACITY]u64, // Local Steam identity per human seat, never hashed
	observerKingdom: int, // Local camera/fog owner, never part of the simulation
	gameOver: bool,
	winnerKingdom: int,
	usedTownName: [len(TownCulture)][TOWN_NAME_POOL_MAX]bool,
	seed: u64,
	generationHash: u64, // Fingerprint of the settings used to build the world
	generationKind: WorldGenerationKind, // Named generator preset behind the world
	replayTick: u64, // History cutoff where a loaded host lands
	replayHumans: bit_set[0..<KINGDOMS_CAPACITY], // Human seats during AI history
	replayAI: bool, // Replays recompute AI controllers before replayTick
	maxX, maxY: uint,
	navigationRevision: u64,
	pathRevision: u64,
	simulationTime: f32, // Derived presentation and legacy clock
	simulationTick: u64, // Completed ticks; advances at the end of WorldTick
	simulationInTick: bool,
	simulationAccumulator: f32,
	dayTime: f32,
	dayNumber: int,
	weather: WeatherState,
	environment: EnvironmentEvent,
	eventMinorTimer: d32.Value,
	eventModerateTimer: d32.Value,
	eventMajorTimer: d32.Value,
	eventCataclysmTimer: d32.Value,
	eventGap: d32.Value,
	eventDebt: [KINGDOMS_CAPACITY]d32.Value,
	eventLastMajorKingdom: int,
	eventCataclysmCount: int,
	eventSequence: u32,
	eventBag: bit_set[EnvironmentEventKind],
	terrainRevision: u64,
	scarTiles: [dynamic]i32,
	ground: [dynamic][]Tile, // Column views into groundStorage
	groundStorage: []Tile, // Flat x-major tile storage
	terrainChunkRevisions: []u64,
	terrainChunkCountX, terrainChunkCountY: int,
	spatial: SpatialIndex,
	tileBuilding: []int,
	tileConstructionBlocked: []bool,
	tileSiteBlocked: []u8, // Town construction-site reservations per tile
	constructionBlockedTiles: [dynamic]int, // Tiles currently reserved by combat sites
	constructionBlockers: [CONSTRUCTION_BLOCKER_CAPACITY]ConstructionBlocker,
	constructionBlockerOrder: [CONSTRUCTION_BLOCKER_CAPACITY]int, // Compact list of blockers
	constructionBlockerPosition: [CONSTRUCTION_BLOCKER_CAPACITY]int, // Index in the compact list
	constructionBlockerCount: int,
	navigationCameFrom: []int,
	navigationQueue: []int,
	navigationStamp: []u32,
	navigationSearchId: u32,
	flowQueue: []int,
	flowFields: [FLOW_FIELD_CAPACITY]FlowField,
	flowFieldStamp: u64,
	flowBuildQueue: [FLOW_FIELD_CAPACITY]int,
	flowBuildHead: int,
	flowBuildCount: int,
	combatSites: #soa [COMBAT_SITE_CAPACITY]CombatSite,
	combatSiteUsed: [COMBAT_SITE_CAPACITY]bool,
	fog: FogOfWar,
	alerts: AlertFeed,
	achievementEvents: [WORLD_ACHIEVEMENT_EVENT_CAPACITY]WorldAchievementEvent,
	achievementEventCount: int,
	pendingCommands: [dynamic]QueuedCommand, // Applied at the next tick boundary
	outgoingCommands: [dynamic]LoggedCommand, // Local scheduled commands awaiting send
	commandLog: [dynamic]LoggedCommand, // Applied commands, for replay and desync checks
	commandSequence: u32, // Canonical apply order across the whole log
	networkActive: bool, // Lockstep match shared with remote peers
	networkHost: bool, // This peer executes AI controllers and broadcasts their commands
	networkTickAllowed: bool, // Network clock gate for the next tick
	localCommandOrigin: [KINGDOMS_CAPACITY]u32, // Next origin to stamp on local input
	peerConfig: SessionConfig, // Remote config, for handshake validation
	peerConfigSeen: bool,
	peerHashTick: u64,
	peerHash: u64,
	peerHashSeen: bool,
	desyncDetected: bool,
	// Balance instrumentation. These are pure read-outs for cmd/balance:
	// nothing in the simulation reads them, and they are not hashed, so they
	// cannot influence a match or a replay.
	commandTally:     [KINGDOMS_CAPACITY]KingdomTally,
	unitDeaths:       [KINGDOMS_CAPACITY][DamageKind]u64,
	unitRemovals:     [KINGDOMS_CAPACITY]u64,
	unitDamageTaken:  [KINGDOMS_CAPACITY][DamageKind]u64,
	damageByUnit:     [KINGDOMS_CAPACITY][UnitKind]u64,
	killsByUnit:      [KINGDOMS_CAPACITY][UnitKind]u64,
	damageByBuilding: [KINGDOMS_CAPACITY][BuildingKind]u64,
	killsByBuilding:  [KINGDOMS_CAPACITY][BuildingKind]u64,
	damageByOrder:    [KINGDOMS_CAPACITY][OrderKind]u64,
	killsByOrder:     [KINGDOMS_CAPACITY][OrderKind]u64,
	// [victim kingdom][attacker kingdom] unit kills, for who-killed-whom.
	killsByAttacker:  [KINGDOMS_CAPACITY][KINGDOMS_CAPACITY]u64,
	warsStarted:      u64,
	warsEnded:        u64,
}

WorldInit :: proc(w: ^World, maxX, maxY, kingdoms: uint, settings: WorldGenerationSettings) -> bool {
	if maxX == 0 || maxY == 0 || maxX > WORLD_MAX_DIMENSION || maxY > WORLD_MAX_DIMENSION ||
		u64(maxX)*u64(maxY) > WORLD_MAX_TILES || kingdoms == 0 || kingdoms > uint(KINGDOMS_CAPACITY) {
		return false
	}

	w.maxX = maxX
	w.maxY = maxY
	w.seed = settings.seed
	w.generationHash = WorldGenerationHash(settings)
	w.generationKind = settings.kind
	w.unitCount = 0
	w.unitFreeHint = 0
	w.unitHighWater = 0
	w.rlCache = {}
	w.commandTally = {}
	w.unitDeaths = {}
	w.unitRemovals = {}
	w.unitDamageTaken = {}
	w.damageByUnit = {}
	w.killsByUnit = {}
	w.damageByBuilding = {}
	w.killsByBuilding = {}
	w.damageByOrder = {}
	w.killsByOrder = {}
	w.killsByAttacker = {}
	w.warsStarted = 0
	w.warsEnded = 0
	w.achievementEventCount = 0
	w.pendingDespawns = make([dynamic]int, 0, UNIT_CAPACITY)
	w.pendingCommands = make([dynamic]QueuedCommand, 0, 16)
	w.outgoingCommands = make([dynamic]LoggedCommand, 0, 64)
	w.commandLog = make([dynamic]LoggedCommand, 0, 64)
	w.dayTime = f32(WORLD_DAY_LENGTH_SECONDS)*6/24
	WorldWeatherTransition(w, .Clear)
	w.environment.phase = .None
	w.environment.kingdom = -1
	w.environment.town = -1
	w.eventLastMajorKingdom = -1
	w.eventMinorTimer = d32.FromInt(185)
	w.eventModerateTimer = d32.FromInt(280)
	w.eventMajorTimer = d32.FromInt(450)
	w.eventCataclysmTimer = d32.FromInt(900)
	if !FogInit(w) do return false
	nodeCount := int(maxX)*int(maxY)
	w.groundStorage = make([]Tile, nodeCount)
	w.ground = make([dynamic][]Tile, maxX)
	for x in 0..<int(maxX) {
		w.ground[x] = w.groundStorage[x*int(maxY):(x+1)*int(maxY)]
	}
	w.terrainChunkCountX = (int(maxX)+TERRAIN_CHUNK_TILES-1)/TERRAIN_CHUNK_TILES
	w.terrainChunkCountY = (int(maxY)+TERRAIN_CHUNK_TILES-1)/TERRAIN_CHUNK_TILES
	w.terrainChunkRevisions = make(
		[]u64,
		w.terrainChunkCountX*w.terrainChunkCountY,
	)
	w.scarTiles = make([dynamic]i32, 0, 256)
	if !BloodInit(w) do return false
	w.particleRandom = settings.seed*0x9E3779B97F4A7C15+0x9E37
	if !SpatialIndexInit(w) do return false
	if !WorldNavigationInit(w) do return false
	w.tileBuilding = make([]int, nodeCount)
	for i in 0..<nodeCount {
		w.tileBuilding[i] = -1
	}
	w.hazardTile = make([]i32, nodeCount)
	for i in 0..<nodeCount {
		w.hazardTile[i] = -1
	}
	for i in 0..<FLOW_FIELD_CAPACITY {
		w.flowFields[i].targetKingdom = -1
		w.flowFields[i].targetTown = -1
		w.flowFields[i].unitKingdom = -1
	}
	for &position in w.constructionBlockerPosition do position = -1
	w.constructionBlockerCount = 0
	WorldGenerate(w, settings)
	ok := WorldSpawnInitialKingdoms(w, int(kingdoms), settings.seed)
	if ok {
		AssignKingdomColors(0, KINGDOM_COLOR_PALETTE[0], &w.kingdomColors)
		WorldConfigureGame(w, {0}, 0, false)
		FogUpdate(w)
	}
	return ok
}

WorldDeinit :: proc(w: ^World) {
	WorldControllersDeinit(w)
	for i in 0..<UNIT_CAPACITY {
		if w.unitUsed[i] {
			UnitDespawn(w, i)
		}
	}
	for i in 0..<DECORATION_CAPACITY {
		if w.decorationUsed[i] {
			WorldDecorationDespawn(w, i)
		}
	}
	SpatialIndexDeinit(w)
	delete(w.tileBuilding)
	delete(w.hazardTile)
	WorldNavigationDeinit(w)
	delete(w.scarTiles)
	delete(w.terrainChunkRevisions)
	delete(w.pendingDespawns)
	delete(w.pendingCommands)
	delete(w.outgoingCommands)
	delete(w.commandLog)
	delete(w.groundStorage)
	delete(w.ground)
	FogDeinit(w)
	BloodDeinit(w)
}

Tile :: struct {
	type:      TileType,
	climate:   ClimateKind,
	scar:      TerrainScar,
	scarFrom:  TileType,
	scarTimer: d32.Value,
}

TileType :: enum u8 {
	Ocean,
	Lake,
	River,
	Ice,
	Marsh,
	Sand,
	Grassland,
	Plains,
	Forest,
	Taiga,
	Steppe,
	Hill,
	Mountain,
	Desert,
	Tundra,
	Ash,
	Lava,
}

ClimateKind :: enum u8 {
	Temperate,
	Coastal,
	Arid,
	Boreal,
	Tropical,
	Steppe,
	Volcanic,
}

WorldTileAt :: #force_inline proc(w: ^World, x, y: int) -> ^Tile {
	return &w.groundStorage[x*int(w.maxY)+y]
}

WorldTileSet :: proc(w: ^World, x, y: int, tileType: TileType) -> bool {
	worldWidth := int(w.maxX)
	worldHeight := int(w.maxY)
	if worldWidth <= 0 || worldHeight <= 0 do return false

	wrappedX := WorldWrapCoordinate(x, worldWidth)
	wrappedY := WorldWrapCoordinate(y, worldHeight)
	tile := WorldTileAt(w, wrappedX, wrappedY)
	if tile.type != tileType {
		tile.type = tileType
		w.navigationRevision += 1
		w.pathRevision += 1
		w.terrainRevision += 1
		FlowMaskRepairTile(w, wrappedX*worldHeight+wrappedY)
		if len(w.terrainChunkRevisions) > 0 {
			chunkIndex := (wrappedX/TERRAIN_CHUNK_TILES)*w.terrainChunkCountY+
				wrappedY/TERRAIN_CHUNK_TILES
			if chunkIndex >= 0 && chunkIndex < len(w.terrainChunkRevisions) {
				w.terrainChunkRevisions[chunkIndex] += 1
			}
		}
	}
	return true
}

WorldTerrainChunkRevision :: proc(w: ^World, chunkX, chunkY: int) -> u64 {
	if chunkX < 0 || chunkY < 0 || chunkX >= w.terrainChunkCountX ||
		chunkY >= w.terrainChunkCountY {
		return 0
	}
	return w.terrainChunkRevisions[chunkX*w.terrainChunkCountY+chunkY]
}

UnitSpawn :: proc(w: ^World, type: UnitType, x, y: d32.Value, kingdomSlot, townSlot: int) -> (int, bool) {
	if w.unitCount >= UNIT_CAPACITY do return 0, false
	i := -1
	for slot in w.unitFreeHint..<UNIT_CAPACITY {
		if !w.unitUsed[slot] {
			i = slot
			break
		}
	}
	if i < 0 {
		for slot in 0..<w.unitFreeHint {
			if !w.unitUsed[slot] {
				i = slot
				break
			}
		}
	}
	if i < 0 {
		return 0, false
	}
	w.unitCount += 1
	w.unitFreeHint = i+1
	if i+1 > w.unitHighWater do w.unitHighWater = i+1
	w.units.x[i] = x
	w.units.y[i] = y
	w.units.previousX[i] = x
	w.units.previousY[i] = y
	w.units.kingdome[i] = kingdomSlot
	w.units.town[i] = townSlot
	w.units.homeSlot[i] = -1
	w.units.sleepInside[i] = false
	w.units.walkPhase[i] = 0
	w.units.animX[i] = PositionToF32(x)
	w.units.animY[i] = PositionToF32(y)
	w.units.actionStarted[i] = -1e9
	w.units.actionDirX[i] = 0
	w.units.actionDirY[i] = 0
	// UnitTypeInit requires the slot to be marked used.
	w.unitUsed[i] = true
	UnitTypeInit(w, i, type)
	w.units[i].sleepOffsetHours = WorldNoiseHash(i, kingdomSlot+townSlot*101, u64(i)+401)-0.5
	w.units[i].decisionTimer = d32.Mul(
		PositionFromF32(WorldNoiseHash(i, 7, 0xD3C1)),
		CIVILIAN_DECISION_INTERVAL,
	)
	w.units[i].decisionReady = false
	w.units[i].updateStride = 1
	w.units[i].updateTime = w.simulationTime
	w.units[i].updateInterval = TOWN_SIMULATION_STEP*f32(UNIT_UPDATE_SLICES)
	w.units[i].burning = d32.ZERO
	w.units[i].effects = [UnitEffects]bool{
		.NoHome = false,
		.NoWater = false,
		.NoFood = false,
		.Poisoned = false,
		.Wet = false,
		.Chilled = false,
		.HeatStressed = false,
	}

	// Short initial capacity: at half a million units the old 250-slot buffer
	// alone would be a gigabyte. Paths grow when a search needs more.
	w.units[i].path = make([dynamic]int, 0, 32)
	w.units[i].pathTargetX = 0
	w.units[i].pathTargetY = 0
	w.units[i].pathRevision = 0
	w.units[i].pathIndex = 0
	w.units[i].pathReady = false
	w.units[i].pathFound = false

	w.kingdoms[kingdomSlot].towns[townSlot].citizens += 1
	if UnitIsWarrior(type) || UnitKindOf(type) == .CombatBuilder {
		w.kingdoms[kingdomSlot].towns[townSlot].orderRevision += 1
	}

	SpatialUnitInsert(w, i)

	return i, true
}

UnitGet :: proc(w: ^World, slot: int) -> (int, bool) {
	if slot < 0 || slot >= UNIT_CAPACITY || !w.unitUsed[slot] {
		return 0, false
	}
	return slot, true
}

UnitDespawn :: proc(w: ^World, slot: int) -> bool {
	if slot < 0 || slot >= UNIT_CAPACITY || !w.unitUsed[slot] {
		return false
	}
	kingdomSlot := w.units[slot].kingdome
	townSlot := w.units[slot].town
	if kingdomSlot >= 0 && kingdomSlot < KINGDOMS_CAPACITY {
		w.unitRemovals[kingdomSlot] += 1
	}
	UnitConversionCancel(w, slot)
	UnitReleaseHome(w, slot)
	if WorldTownExists(w, kingdomSlot, townSlot) &&
		w.kingdoms[kingdomSlot].towns[townSlot].citizens > 0 {
		w.kingdoms[kingdomSlot].towns[townSlot].citizens -= 1
	}
	delete(w.units[slot].path)
	if w.units[slot].burning > 0 {
		intrinsics.atomic_sub(&w.unitsBurning, 1)
		w.units[slot].burning = 0
	}
	SpatialUnitRemove(w, slot)
	if WorldTownExists(w, kingdomSlot, townSlot) &&
		(UnitIsWarrior(w.units[slot].type) || UnitKindOf(w.units[slot].type) == .CombatBuilder) {
		w.kingdoms[kingdomSlot].towns[townSlot].orderRevision += 1
	}
	w.unitUsed[slot] = false
	w.unitCount -= 1
	if slot < w.unitFreeHint do w.unitFreeHint = slot
	return true
}

BuildingSpawn :: proc(w: ^World, x, y: int, type: BuildingType, kingdomSlot, townSlot: int) -> (int, bool) {
	if !WorldBuildingValid(w, x, y, type) do return 0, false
	if !BuildingClearUnits(w, x, y, type, false) do return 0, false
	i := -1
	for slot in w.buildingFreeHint..<BUILDING_CAPACITY {
		if !w.buildingUsed[slot] {
			i = slot
			break
		}
	}
	if i < 0 {
		for slot in 0..<w.buildingFreeHint {
			if !w.buildingUsed[slot] {
				i = slot
				break
			}
		}
	}
	if i < 0 do return 0, false
	w.buildingFreeHint = i+1
	BuildingClearUnits(w, x, y, type, true)

	w.buildings.x[i] = x
	w.buildings.y[i] = y
	w.buildings.health[i] = BuildingMaxHealthFor(w, kingdomSlot, type)
	w.buildings.cooldown[i] = d32.ZERO
	w.buildings.type[i] = type
	w.buildings.kingdom[i] = kingdomSlot
	w.buildings.town[i] = townSlot
	w.buildings.homeResident[i] = 0
	w.buildings.output[i] = d32.ZERO
	w.buildings.outputRevision[i] = 0

	width, height := BuildingTileSize(type)
	clearedWood := WorldDecorationClearRect(w, x, y, width, height)
	worldHeight := int(w.maxY)
	for tileX in x ..< x+width {
		for tileY in y ..< y+height {
			w.tileBuilding[tileX*worldHeight+tileY] = i
		}
	}

	w.buildingUsed[i] = true
	SpatialBuildingInsert(w, i)
	if WorldTownExists(w, kingdomSlot, townSlot) {
		town := &w.kingdoms[kingdomSlot].towns[townSlot]
		kind := BuildingKindOf(type)
		town.buildingCounts[kind] += 1
		if town.buildingSlots[kind] < 0 do town.buildingSlots[kind] = i
		// Trees felled to clear the site are not wasted.
		town.wood = d32.Add(town.wood, clearedWood)
	}
	// A finished building stands where construction already reserved the
	// footprint, so existing paths were planned around it. Bumping pathRevision
	// here would invalidate every unit path in the world on each completion;
	// UnitMove validates its next waypoint instead and replans locally.
	w.navigationRevision += 1
	for tileX in x..<x+width {
		for tileY in y..<y+height {
			FlowMaskRepairTile(w, tileX*worldHeight+tileY)
		}
	}
	if BuildingKindOf(type) == .Path do WorldSpawnStreetLamp(w, x, y)
	return i, true
}

BuildingGet :: proc(w: ^World, slot: int) -> (int, bool) {
	if slot < 0 || slot >= BUILDING_CAPACITY || !w.buildingUsed[slot] {
		return 0, false
	}
	return slot, true
}

BuildingDespawn :: proc(w: ^World, slot: int, destroyerKingdom: int) -> bool {
	if slot < 0 || slot >= BUILDING_CAPACITY || !w.buildingUsed[slot] {
		return false
	}
	formerKind := BuildingKindOf(w.buildings[slot].type)
	formerKingdom := w.buildings[slot].kingdom

	switch _ in w.buildings[slot].type {
	case TownHall:
		kingdomSlot := w.buildings[slot].kingdom
		townSlot := w.buildings[slot].town
		if kingdomSlot < 0 || kingdomSlot >= KINGDOM_SLOTS ||
			townSlot < 0 || townSlot >= TOWN_CAPACITY ||
			!w.kingdomUsed[kingdomSlot] || !w.kingdoms[kingdomSlot].townUsed[townSlot] {
			return false
		}
		if kingdomSlot == NEUTRAL_KINGDOM {
			IndependentTownDefeat(w, townSlot, destroyerKingdom)
			break
		}
		if kingdomSlot == w.observerKingdom {
			WorldAlertAdd(
				w,
				.TownLost,
				kingdomSlot,
				townSlot,
				-1,
				f32(w.buildings[slot].x),
				f32(w.buildings[slot].y),
			)
		}

		if w.kingdoms[kingdomSlot].capitalSlot == townSlot {
			if !KingdomAbsorb(w, kingdomSlot, destroyerKingdom, townSlot, slot) do return false
		} else {
			TownOrdersClear(w, kingdomSlot, townSlot)
			TownConversionsClear(w, kingdomSlot, townSlot)
			TownConstructionBlockersClear(w, kingdomSlot, townSlot)
			w.kingdoms[kingdomSlot].townUsed[townSlot] = false
			WorldConstructionChanged(w)
			CombatSiteClear(w, kingdomSlot, townSlot)
			for unitSlot in 0..<UNIT_CAPACITY {
				if !w.unitUsed[unitSlot] || w.units[unitSlot].kingdome != kingdomSlot ||
					w.units[unitSlot].town != townSlot {
					continue
				}

				UnitResetState(w, unitSlot)
				newTown := KingdomChooseTownForUnit(w, kingdomSlot, unitSlot, slot)
				w.units[unitSlot].town = newTown
				if newTown >= 0 {
					w.kingdoms[kingdomSlot].towns[newTown].citizens += 1
				}
			}
			w.kingdoms[kingdomSlot].towns[townSlot].citizens = 0
			for buildingSlot in 0..<BUILDING_CAPACITY {
				if buildingSlot != slot && w.buildingUsed[buildingSlot] &&
					w.buildings[buildingSlot].kingdom == kingdomSlot &&
					w.buildings[buildingSlot].town == townSlot {
					w.buildings[buildingSlot].town = -1
				}
			}
		}
	case Bridge, Cannon, Watchtower, ArcheryRange, MagicSchool, GiantPen, SiegeWorkshop, TurtlePen, ThievesGuild, Wall, Home, Farmland, Path, DistrictHall, Granary, BuildingOrder:
	}

	resident := w.buildings.homeResident[slot]-1
	if resident >= 0 && resident < UNIT_CAPACITY && w.unitUsed[resident] &&
		w.units.homeSlot[resident] == slot {
		UnitReleaseHome(w, resident)
	}
	w.buildings.homeResident[slot] = 0

	width, height := BuildingTileSize(w.buildings[slot].type)
	worldHeight := int(w.maxY)
	for tileX in w.buildings.x[slot] ..< w.buildings.x[slot]+width {
		for tileY in w.buildings.y[slot] ..< w.buildings.y[slot]+height {
			w.tileBuilding[tileX*worldHeight+tileY] = -1
		}
	}
	SpatialBuildingRemove(w, slot)
	FogBuildingDespawn(w, slot)
	w.buildingUsed[slot] = false
	if slot < w.buildingFreeHint do w.buildingFreeHint = slot
	w.navigationRevision += 1
	w.pathRevision += 1
	for tileX in w.buildings.x[slot]..<w.buildings.x[slot]+width {
		for tileY in w.buildings.y[slot]..<w.buildings.y[slot]+height {
			FlowMaskRepairTile(w, tileX*worldHeight+tileY)
		}
	}
	if formerKind == .TownHall {
		if destroyerKingdom >= 0 && destroyerKingdom < KINGDOMS_CAPACITY &&
			destroyerKingdom != formerKingdom && formerKingdom != NEUTRAL_KINGDOM {
			WorldAchievementEventPush(w, .TownHallDestroyed, destroyerKingdom, formerKingdom)
		}
		if formerKingdom == w.playerKingdom && destroyerKingdom != formerKingdom {
			WorldAchievementEventPush(w, .TownLost, destroyerKingdom, formerKingdom)
		}
	}
	return true
}

KingdomSpawn :: proc(w: ^World, x, y: int) -> (int, bool) {
	i := -1
	for slot in 0..<KINGDOMS_CAPACITY {
		if !w.kingdomUsed[slot] {
			i = slot
			break
		}
	}
	if i < 0 do return 0, false

	w.kingdoms[i].culture = NameKingdomCulture(w, i)
	NameKingdomAssign(w, i)

	if capital, ok := TownStart(w, x, y, i); ok {
		w.kingdoms[i].capitalSlot = capital
		w.kingdomUsed[i] = true
		// The founding hall itself is a holding, so it grants the first insight
		// at once. See CROWN_INSIGHT_START.
		KingdomAddInsight(w, i, CROWN_INSIGHT_START)
		return i, true
	}

	return 0, false
}

KingdomGet :: proc(w: ^World, slot: int) -> (int, bool) {
	if slot < 0 || slot >= KINGDOMS_CAPACITY || !w.kingdomUsed[slot] {
		return 0, false
	}
	return slot, true
}

KingdomDespawn :: proc(w: ^World, slot: int) -> bool {
	if slot < 0 || slot >= KINGDOMS_CAPACITY || !w.kingdomUsed[slot] {
		return false
	}
	KingdomEndWar(w, slot)
	CombatSiteKingdomClear(w, slot)
	w.kingdomUsed[slot] = false
	WorldConstructionChanged(w)
	return true
}

WorldTileOccupied :: proc(w: ^World, x, y: int) -> bool {
	worldWidth := int(w.maxX)
	worldHeight := int(w.maxY)
	if worldWidth <= 0 || worldHeight <= 0 do return false
	wrappedX := WorldWrapCoordinate(x, worldWidth)
	wrappedY := WorldWrapCoordinate(y, worldHeight)
	index := wrappedX*worldHeight+wrappedY
	return w.tileBuilding[index] >= 0 || w.tileConstructionBlocked[index]
}

WorldBuildingOverTile :: proc(w: ^World, x, y: int, bType: BuildingType) -> bool {
	width, height := BuildingTileSize(bType)
	if x < 0 || y < 0 || width <= 0 || height <= 0 ||
		x + width > int(w.maxX) || y + height > int(w.maxY) {
		return false
	}

	for tileX in x ..< x + width {
		for tileY in y ..< y + height {
			if !BuildingValidTileType(bType, w.ground[tileX][tileY].type) {
				return false
			}
		}
	}
	return true
}

WorldBuildingCollides :: proc(w: ^World, x, y: int, type: BuildingType) -> bool {
	width, height := BuildingTileSize(type)
	if x < 0 || y < 0 || width <= 0 || height <= 0 ||
		x + width > int(w.maxX) || y + height > int(w.maxY) {
		return true
	}

	worldHeight := int(w.maxY)
	for tileX in x ..< x+width {
		for tileY in y ..< y+height {
			if w.tileBuilding[tileX*worldHeight+tileY] >= 0 do return true
		}
	}
	return false
}

WorldBuildingValid :: proc(w: ^World, x, y: int, type: BuildingType) -> bool {
	return !WorldBuildingCollides(w, x, y, type) && WorldBuildingOverTile(w, x, y, type)
}

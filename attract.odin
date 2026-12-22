package main

import rl "vendor:raylib"
import "base:intrinsics"
import "core:math"
import "d32"

// Live-match backdrop for the menus: AI realms at war, with a director that
// cuts between fights.

ATTRACT_MAP_SIZE :: 384
ATTRACT_KINGDOM_COUNT :: 3
ATTRACT_EXTRA_TOWNS :: 1
ATTRACT_ERA :: 2
ATTRACT_START_DAY :: 30
ATTRACT_INITIAL_WOOD :: 1200
ATTRACT_INITIAL_INSIGHT :: 120
ATTRACT_SPEED :: 1.0
ATTRACT_SCENE_SECONDS :: 12
ATTRACT_SCENE_JITTER :: 5
ATTRACT_FADE_IN_SECONDS :: 1.4
ATTRACT_FADE_OUT_SECONDS :: 0.55
ATTRACT_WORLD_SECONDS :: 260
ATTRACT_FOCUS_REFRESH :: 1.0
ATTRACT_FOCUS_RADIUS :: 26
ATTRACT_FOCUS_LOST :: 3.0
ATTRACT_FOCUS_DEADZONE :: f32(2.0)
ATTRACT_FOCUS_STEP :: f32(5.0)
ATTRACT_FOCUS_SPRING :: f32(1.5)
ATTRACT_GRID_CELL :: 12
ATTRACT_GRID_SIZE :: (ATTRACT_MAP_SIZE+ATTRACT_GRID_CELL-1)/ATTRACT_GRID_CELL
ATTRACT_ZOOM_MIN :: 12
ATTRACT_ZOOM_MAX :: 18
ATTRACT_PAN_SWING :: 6
ATTRACT_AVOID_RADIUS :: 30
ATTRACT_MIN_SCORE :: 4

AttractPhase :: enum {
	Inactive,
	FadeIn,
	Hold,
	FadeOut,
}

AttractUnitPlan :: struct {
	kind:  UnitKind,
	count: int,
}

AttractHotspot :: struct {
	x, y:  f32,
	score: f32,
}

AttractMode :: struct {
	phase:        AttractPhase,
	disabled:     bool,
	phaseTime:    f32,
	fade:         f32, // 0 clear .. 1 black
	world:        ^World,
	hasWorld:     bool,
	renderer:     WorldRenderer,
	camera:       rl.Camera2D,
	focus:        rl.Vector2,
	focusTarget:  rl.Vector2,
	focusVel:     rl.Vector2,
	panX, panY:   f32,
	zoomFrom:     f32,
	zoomTo:       f32,
	sceneTime:    f32,
	sceneLength:  f32,
	sceneIndex:   int,
	actionCount:  int,
	refreshTimer: f32,
	lostTime:     f32,
	worldAge:     f32,
}

ATTRACT_BUILDING_PLAN := [?]CrazyWorldBuilding{
	{.Home, 2},
	{.Farmland, 3},
	{.ArcheryRange, 1},
	{.MagicSchool, 1},
	{.GiantPen, 1},
	{.SiegeWorkshop, 1},
	{.TurtlePen, 1},
	{.Watchtower, 2},
	{.Cannon, 2},
	{.GiantMortar, 1},
	{.Wall, 5},
	{.Granary, 1},
	{.AlchemistWorkshop, 1},
	{.FireworksGuild, 1},
	{.StarfallSpire, 1},
	{.Path, 6},
}

ATTRACT_UNIT_PLAN := [?]AttractUnitPlan{
	{.Villager, 6},
	{.Builder, 1},
	{.Farmer, 3},
	{.WaterCollector, 1},
	{.Knight, 6},
	{.Archer, 4},
	{.Mage, 2},
	{.Giant, 1},
	{.Catapult, 1},
	{.Rogue, 1},
	{.Turtle, 1},
}

ATTRACT_VANGUARD_PLAN := [?]AttractUnitPlan{
	{.Knight, 3},
	{.Archer, 2},
	{.Mage, 1},
	{.Rogue, 1},
	{.Catapult, 1},
}

// --- lifecycle ---------------------------------------------------------------

AttractEnsure :: proc(mode: ^AttractMode) {
	if mode.phase != .Inactive || mode.disabled do return
	if !AttractSpawnWorld(mode) {
		mode.disabled = true
		return
	}
	mode.phase = .FadeIn
	mode.phaseTime = 0
	mode.fade = 1
	mode.sceneIndex = 0
	mode.focus = rl.Vector2{-1000, -1000}
	AttractBeginScene(mode)
}

AttractRelease :: proc(mode: ^AttractMode) {
	if mode.hasWorld {
		WorldRendererDeinit(&mode.renderer)
		WorldDeinit(mode.world)
		free(mode.world)
		mode.world = nil
	}
	mode^ = {}
}

AttractSpawnWorld :: proc(mode: ^AttractMode) -> bool {
	world := new(World)
	settings := WorldGenerationSettingsForKind(AppNewSeed(), ATTRACT_MAP_SIZE, .Continents)
	if !WorldInit(world, ATTRACT_MAP_SIZE, ATTRACT_MAP_SIZE, ATTRACT_KINGDOM_COUNT, settings) {
		WorldDeinit(world)
		free(world)
		return false
	}
	WorldConfigureGame(world, {}, -1, true)
	AttractPopulateWorld(world)
	FogUpdate(world)
	view := WorldViewInit(world)
	mode.world = world
	mode.hasWorld = true
	mode.renderer = view.renderer
	mode.camera = rl.Camera2D{
		offset = rl.Vector2{f32(rl.GetScreenWidth())*0.5, f32(rl.GetScreenHeight())*0.5},
		zoom   = ATTRACT_ZOOM_MIN,
	}
	mode.worldAge = 0
	return true
}

AttractNextWorld :: proc(mode: ^AttractMode) {
	if mode.hasWorld {
		WorldRendererDeinit(&mode.renderer)
		WorldDeinit(mode.world)
		free(mode.world)
		mode.world = nil
		mode.hasWorld = false
	}
	if !AttractSpawnWorld(mode) {
		mode.phase = .Inactive
		mode.disabled = true
		return
	}
	mode.sceneIndex = 0
	mode.focus = rl.Vector2{-1000, -1000}
	AttractBeginScene(mode)
}

// --- world staging -----------------------------------------------------------

AttractDevelopTown :: proc(w: ^World, kingdom, townSlot: int) {
	town := &w.kingdoms[kingdom].towns[townSlot]
	town.wood = d32.FromInt(ATTRACT_INITIAL_WOOD)
	town.milestonesEarned = ATTRACT_ERA
	for town.milestonesChosen < ATTRACT_ERA {
		option := (townSlot+town.milestonesChosen)%2
		_ = TownChooseMilestone(w, kingdom, townSlot, option)
	}
	when DEMO {
		town.unlockedBuildings = DEMO_ALLOWED_BUILDINGS
		town.unlockedUnits = DEMO_ALLOWED_UNITS
	} else {
		for kind in BuildingKind do town.unlockedBuildings |= {kind}
		for kind in UnitKind do town.unlockedUnits |= {kind}
	}
	town.waterAccessCached = false
	town.coastalCached = false
	sequence := kingdom*TOWN_CAPACITY*97+townSlot*37
	for plan in ATTRACT_BUILDING_PLAN {
		if !BuildingDemoAllowed(plan.kind) do continue
		for _ in 0..<plan.count {
			CrazyWorldPlaceBuilding(w, kingdom, townSlot, plan.kind, &sequence)
		}
	}
	for plan in ATTRACT_UNIT_PLAN {
		if !UnitDemoAllowed(plan.kind) do continue
		CrazyWorldSpawnUnitKind(w, kingdom, townSlot, plan.kind, plan.count)
	}
}

AttractFoundTown :: proc(w: ^World, kingdom: int) {
	capital := w.kingdoms[kingdom].capitalSlot
	if capital < 0 do return
	town := &w.kingdoms[kingdom].towns[capital]
	anchorX := town.x+2
	anchorY := town.y+2
	worldWidth := int(w.maxX)
	worldHeight := int(w.maxY)
	for attempt in 0..<128 {
		angle := WorldNoiseHash(attempt, kingdom+101, w.seed+0x70A1)*2*math.PI
		distance := 28+WorldNoiseHash(attempt, kingdom+201, w.seed+0x70A2)*30
		x := WorldWrapCoordinate(anchorX+int(math.cos(angle)*distance), worldWidth)
		y := WorldWrapCoordinate(anchorY+int(math.sin(angle)*distance), worldHeight)
		if !WorldBuildingValid(w, x, y, TownHall{}) do continue
		if !CrazyWorldTownSiteFree(w, x, y) do continue
		slot := KingdomFreeTownSlot(w, kingdom)
		if slot < 0 do return
		if !TownFound(w, kingdom, x, y, TOWN_FOUNDING_SETTLERS) do continue
		AttractDevelopTown(w, kingdom, slot)
		return
	}
}

AttractPopulateWorld :: proc(w: ^World) {
	for kingdom in 0..<ATTRACT_KINGDOM_COUNT {
		if !w.kingdomUsed[kingdom] do continue
		w.kingdoms[kingdom].insight = ATTRACT_INITIAL_INSIGHT
		for townSlot in 0..<TOWN_CAPACITY {
			if !w.kingdoms[kingdom].townUsed[townSlot] do continue
			AttractDevelopTown(w, kingdom, townSlot)
		}
		for _ in 0..<ATTRACT_EXTRA_TOWNS {
			AttractFoundTown(w, kingdom)
		}
	}
	for a in 0..<ATTRACT_KINGDOM_COUNT {
		for b in a+1..<ATTRACT_KINGDOM_COUNT {
			KingdomMeet(w, a, b)
		}
	}
	for kingdom in 0..<ATTRACT_KINGDOM_COUNT {
		next := (kingdom+1)%ATTRACT_KINGDOM_COUNT
		_ = KingdomDeclareWar(w, kingdom, next)
		capital := w.kingdoms[kingdom].capitalSlot
		other := w.kingdoms[next].capitalSlot
		if capital >= 0 && other >= 0 {
			_ = TownStartAttack(w, kingdom, capital, next, other)
		}
	}
	for kingdom in 0..<ATTRACT_KINGDOM_COUNT {
		next := (kingdom+1)%ATTRACT_KINGDOM_COUNT
		attackerTown := w.kingdoms[kingdom].capitalSlot
		defenderTown := w.kingdoms[next].capitalSlot
		if attackerTown < 0 || defenderTown < 0 do continue
		town := &w.kingdoms[next].towns[defenderTown]
		AttractSpawnWarband(
			w,
			kingdom,
			attackerTown,
			f32(town.x)+2,
			f32(town.y)+2,
			8,
			15,
		)
	}
	w.dayNumber = ATTRACT_START_DAY
	w.simulationTick = u64(ATTRACT_START_DAY*WORLD_DAY_LENGTH_SECONDS/TOWN_SIMULATION_STEP)
	w.simulationTime = f32(f64(w.simulationTick)*TOWN_SIMULATION_STEP)
	w.dayTime = f32(WORLD_DAY_LENGTH_SECONDS)*10.5/24
	WorldConstructionChanged(w)
}

AttractSpawnWarband :: proc(
	w: ^World,
	kingdom, townSlot: int,
	centerX, centerY, minRadius, maxRadius: f32,
) {
	for plan in ATTRACT_VANGUARD_PLAN {
		if !UnitDemoAllowed(plan.kind) do continue
		AttractSpawnUnitsAround(
			w,
			kingdom,
			townSlot,
			plan.kind,
			plan.count,
			centerX,
			centerY,
			minRadius,
			maxRadius,
		)
	}
}

AttractSpawnUnitsAround :: proc(
	w: ^World,
	kingdom, townSlot: int,
	kind: UnitKind,
	count: int,
	centerX, centerY, minRadius, maxRadius: f32,
) {
	role := UnitTypeFromKind(kind)
	worldWidth := int(w.maxX)
	worldHeight := int(w.maxY)
	seed := w.seed ~
		u64(kingdom*131+townSlot*7+1)*0x9E3779B97F4A7C15 ~
		(u64(kind)+1)*0xBF58476D1CE4E5B9
	for index in 0..<count {
		for attempt in 0..<32 {
			seq := index*32+attempt
			angle := WorldNoiseHash(seq, 1, seed)*2*math.PI
			distance := minRadius+(maxRadius-minRadius)*WorldNoiseHash(seq, 2, seed)
			x := WorldWrapCoordinate(int(centerX+math.cos(angle)*distance), worldWidth)
			y := WorldWrapCoordinate(int(centerY+math.sin(angle)*distance), worldHeight)
			if !UnitValidTileType(role, w.ground[x][y].type) do continue
			if WorldTileOccupied(w, x, y) do continue
			if WorldUnitAtTile(w, x, y) do continue
			if _, ok := UnitSpawn(
				w,
				role,
				TileCenterPosition(x),
				TileCenterPosition(y),
				kingdom,
				townSlot,
			); ok {
				break
			}
		}
	}
}

// --- director ----------------------------------------------------------------

AttractWrappedDelta :: proc(delta, size: f32) -> f32 {
	if size <= 0 do return delta
	return delta-math.round(delta/size)*size
}

AttractWrapPosition :: proc(value, size: f32) -> f32 {
	if size <= 0 do return value
	wrapped := value-math.floor(value/size)*size
	if wrapped < 0 do wrapped += size
	return wrapped
}

AttractUnitMilitary :: proc(type: UnitType) -> bool {
	switch _ in type {
	case Villager, Builder, CombatBuilder, WaterCollector, Farmer, Explorer:
		return false
	case Knight, Archer, Mage, Giant, Turtle, Catapult, Rogue:
		return true
	}
	unreachable()
}

AttractGridCell :: struct {
	mask:  u8,
	count: int,
	fires: int,
	sumX:  f64,
	sumY:  f64,
	fireX: f64,
	fireY: f64,
}

AttractHotspotAt :: proc(
	cells: ^[ATTRACT_GRID_SIZE*ATTRACT_GRID_SIZE]AttractGridCell,
	cellX, cellY: int,
	worldWidth, worldHeight: f32,
) -> (hotspot: AttractHotspot, found: bool) {
	baseX := (f32(cellX)+0.5)*ATTRACT_GRID_CELL
	baseY := (f32(cellY)+0.5)*ATTRACT_GRID_CELL
	weight: f32
	offsetX, offsetY: f32
	mask: u8
	count, fires := 0, 0
	for deltaY in -1..=1 {
		for deltaX in -1..=1 {
			neighborX := (cellX+deltaX+ATTRACT_GRID_SIZE)%ATTRACT_GRID_SIZE
			neighborY := (cellY+deltaY+ATTRACT_GRID_SIZE)%ATTRACT_GRID_SIZE
			cell := cells[neighborX*ATTRACT_GRID_SIZE+neighborY]
			mask |= cell.mask
			count += cell.count
			fires += cell.fires
			if cell.count > 0 {
				meanX := f32(cell.sumX/f64(cell.count))
				meanY := f32(cell.sumY/f64(cell.count))
				cellWeight := f32(cell.count)
				offsetX += AttractWrappedDelta(meanX-baseX, worldWidth)*cellWeight
				offsetY += AttractWrappedDelta(meanY-baseY, worldHeight)*cellWeight
				weight += cellWeight
			}
			if cell.fires > 0 {
				meanX := f32(cell.fireX/f64(cell.fires))
				meanY := f32(cell.fireY/f64(cell.fires))
				cellWeight := f32(cell.fires)*3
				offsetX += AttractWrappedDelta(meanX-baseX, worldWidth)*cellWeight
				offsetY += AttractWrappedDelta(meanY-baseY, worldHeight)*cellWeight
				weight += cellWeight
			}
		}
	}
	if weight <= 0 do return {}, false
	factions := intrinsics.count_ones(u32(mask))
	battle := factions >= 2 && count >= 2
	blaze := fires >= 2 || (fires > 0 && count >= 4)
	if !battle && !blaze do return {}, false
	score := f32(count)*f32(max(factions-1, 1))+f32(fires)*3
	if score < ATTRACT_MIN_SCORE do return {}, false
	hotspot = AttractHotspot{
		x     = AttractWrapPosition(baseX+offsetX/weight, worldWidth),
		y     = AttractWrapPosition(baseY+offsetY/weight, worldHeight),
		score = score,
	}
	return hotspot, true
}

AttractFindHotspot :: proc(
	w: ^World,
	avoid: rl.Vector2,
	hasAvoid: bool,
) -> (AttractHotspot, bool) {
	cells: [ATTRACT_GRID_SIZE*ATTRACT_GRID_SIZE]AttractGridCell
	worldWidth := f32(w.maxX)
	worldHeight := f32(w.maxY)
	for slot in 0..<UNIT_CAPACITY {
		if !w.unitUsed[slot] do continue
		if !AttractUnitMilitary(w.units.type[slot]) do continue
		x := f32(UnitTileX(w, slot))
		y := f32(UnitTileY(w, slot))
		cellX := clamp(int(x)/ATTRACT_GRID_CELL, 0, ATTRACT_GRID_SIZE-1)
		cellY := clamp(int(y)/ATTRACT_GRID_CELL, 0, ATTRACT_GRID_SIZE-1)
		cell := &cells[cellX*ATTRACT_GRID_SIZE+cellY]
		kingdom := w.units.kingdome[slot]
		if kingdom >= 0 && kingdom < KINGDOMS_CAPACITY {
			cell.mask |= u8(1)<<u8(kingdom)
		} else if kingdom == NEUTRAL_KINGDOM {
			cell.mask |= u8(1)<<u8(KINGDOMS_CAPACITY)
		}
		cell.count += 1
		cell.sumX += f64(x)
		cell.sumY += f64(y)
	}
	for index in 0..<w.fireCount {
		slot := w.fireActive[index]
		x := f32(d32.ToInt(w.fires.x[slot]))
		y := f32(d32.ToInt(w.fires.y[slot]))
		cellX := clamp(int(x)/ATTRACT_GRID_CELL, 0, ATTRACT_GRID_SIZE-1)
		cellY := clamp(int(y)/ATTRACT_GRID_CELL, 0, ATTRACT_GRID_SIZE-1)
		cell := &cells[cellX*ATTRACT_GRID_SIZE+cellY]
		cell.fires += 1
		cell.fireX += f64(x)
		cell.fireY += f64(y)
	}
	best: AttractHotspot
	found := false
	for cellX in 0..<ATTRACT_GRID_SIZE {
		for cellY in 0..<ATTRACT_GRID_SIZE {
			cell := cells[cellX*ATTRACT_GRID_SIZE+cellY]
			if cell.mask == 0 && cell.fires == 0 do continue
			hotspot, ok := AttractHotspotAt(&cells, cellX, cellY, worldWidth, worldHeight)
			if !ok do continue
			if hasAvoid {
				deltaX := AttractWrappedDelta(hotspot.x-avoid.x, worldWidth)
				deltaY := AttractWrappedDelta(hotspot.y-avoid.y, worldHeight)
				if deltaX*deltaX+deltaY*deltaY < ATTRACT_AVOID_RADIUS*ATTRACT_AVOID_RADIUS {
					hotspot.score *= 0.3
				}
			}
			if !found || hotspot.score > best.score {
				best = hotspot
				found = true
			}
		}
	}
	if !found || best.score < ATTRACT_MIN_SCORE do return {}, false
	return best, true
}

AttractLocalFocus :: proc(w: ^World, center: rl.Vector2, radius: f32) -> (rl.Vector2, int) {
	worldWidth := f32(w.maxX)
	worldHeight := f32(w.maxY)
	offsetX, offsetY: f32
	weight: f32
	for slot in 0..<UNIT_CAPACITY {
		if !w.unitUsed[slot] do continue
		if !AttractUnitMilitary(w.units.type[slot]) do continue
		deltaX := AttractWrappedDelta(f32(UnitTileX(w, slot))+0.5-center.x, worldWidth)
		deltaY := AttractWrappedDelta(f32(UnitTileY(w, slot))+0.5-center.y, worldHeight)
		if deltaX*deltaX+deltaY*deltaY > radius*radius do continue
		offsetX += deltaX
		offsetY += deltaY
		weight += 1
	}
	for index in 0..<w.fireCount {
		slot := w.fireActive[index]
		deltaX := AttractWrappedDelta(
			f32(d32.ToInt(w.fires.x[slot]))+0.5-center.x,
			worldWidth,
		)
		deltaY := AttractWrappedDelta(
			f32(d32.ToInt(w.fires.y[slot]))+0.5-center.y,
			worldHeight,
		)
		if deltaX*deltaX+deltaY*deltaY > radius*radius do continue
		offsetX += deltaX*3
		offsetY += deltaY*3
		weight += 3
	}
	if weight <= 0 do return center, 0
	return rl.Vector2{center.x+offsetX/weight, center.y+offsetY/weight}, int(weight)
}

AttractTownFocus :: proc(w: ^World) -> (rl.Vector2, bool) {
	centers: [KINGDOM_SLOTS*TOWN_CAPACITY]rl.Vector2
	count := 0
	for kingdom in 0..<KINGDOM_SLOTS {
		if !w.kingdomUsed[kingdom] do continue
		for townSlot in 0..<TOWN_CAPACITY {
			if !w.kingdoms[kingdom].townUsed[townSlot] do continue
			town := &w.kingdoms[kingdom].towns[townSlot]
			centers[count] = rl.Vector2{f32(town.x)+2.5, f32(town.y)+2.5}
			count += 1
		}
	}
	if count <= 0 do return {}, false
	index := clamp(int(rl.GetRandomValue(0, i32(count-1))), 0, count-1)
	return centers[index], true
}

AttractStageWar :: proc(w: ^World, salt: int) {
	alive: [ATTRACT_KINGDOM_COUNT]int
	aliveCount := 0
	for kingdom in 0..<ATTRACT_KINGDOM_COUNT {
		if !w.kingdomUsed[kingdom] do continue
		capital := w.kingdoms[kingdom].capitalSlot
		if capital < 0 || !w.kingdoms[kingdom].townUsed[capital] do continue
		alive[aliveCount] = kingdom
		aliveCount += 1
	}
	if aliveCount < 2 do return
	anyWar := false
	for a in 0..<aliveCount {
		for b in a+1..<aliveCount {
			if KingdomAtWar(w, alive[a], alive[b]) {
				anyWar = true
				break
			}
		}
		if anyWar do break
	}
	if !anyWar {
		first := int(WorldNoiseHash(salt, 5, w.seed)*f32(aliveCount))
		first = clamp(first, 0, aliveCount-1)
		second := (first+1+int(WorldNoiseHash(salt, 6, w.seed)*f32(aliveCount-1)))%aliveCount
		KingdomMeet(w, alive[first], alive[second])
		_ = KingdomDeclareWar(w, alive[first], alive[second])
	}
	for index in 0..<aliveCount {
		kingdom := alive[index]
		enemy := alive[(index+1)%aliveCount]
		if !KingdomAtWar(w, kingdom, enemy) do continue
		attacker := w.kingdoms[kingdom].capitalSlot
		defender := w.kingdoms[enemy].capitalSlot
		if attacker < 0 || defender < 0 do continue
		_ = TownStartAttack(w, kingdom, attacker, enemy, defender)
	}
}

AttractBeginScene :: proc(mode: ^AttractMode) {
	w := mode.world
	mode.sceneIndex += 1
	mode.sceneTime = 0
	mode.lostTime = 0
	mode.actionCount = 0
	mode.refreshTimer = 0
	seed := w.seed+u64(mode.sceneIndex)*0x9E3779B97F4A7C15
	mode.sceneLength = ATTRACT_SCENE_SECONDS+
		WorldNoiseHash(mode.sceneIndex, 1, seed)*ATTRACT_SCENE_JITTER
	mode.zoomFrom = ATTRACT_ZOOM_MIN+WorldNoiseHash(mode.sceneIndex, 2, seed)*2
	mode.zoomTo = ATTRACT_ZOOM_MAX-1-WorldNoiseHash(mode.sceneIndex, 3, seed)*2
	angle := WorldNoiseHash(mode.sceneIndex, 4, seed)*2*math.PI
	mode.panX = math.cos(angle)
	mode.panY = math.sin(angle)

	AttractStageWar(w, mode.sceneIndex)
	position: rl.Vector2
	if hotspot, found := AttractFindHotspot(w, mode.focus, mode.sceneIndex > 1); found {
		position = rl.Vector2{hotspot.x, hotspot.y}
	} else if fallback, ok := AttractTownFocus(w); ok {
		position = fallback
	} else {
		position = rl.Vector2{f32(w.maxX)*0.5, f32(w.maxY)*0.5}
	}
	mode.focus = position
	mode.focusTarget = position
	mode.focusVel = {}
}

// --- per-frame ---------------------------------------------------------------

AttractUpdate :: proc(mode: ^AttractMode, deltaTime: f32) {
	if mode.phase == .Inactive || !mode.hasWorld do return
	w := mode.world
	dt := min(deltaTime, WORLD_MAX_FRAME_DELTA)
	mode.worldAge += dt
	WorldUpdate(w, dt*ATTRACT_SPEED)
	WorldRendererUpdate(w, &mode.renderer)
	halfWidth := f32(rl.GetScreenWidth())/(2*mode.camera.zoom)
	halfHeight := f32(rl.GetScreenHeight())/(2*mode.camera.zoom)
	WorldUnitAnimationUpdate(
		w,
		dt,
		mode.camera.target.x-halfWidth-4,
		mode.camera.target.x+halfWidth+4,
		mode.camera.target.y-halfHeight-4,
		mode.camera.target.y+halfHeight+4,
	)

	mode.phaseTime += deltaTime
	switch mode.phase {
	case .Inactive:
	case .FadeIn:
		mode.fade = 1-clamp(mode.phaseTime/ATTRACT_FADE_IN_SECONDS, 0, 1)
		if mode.phaseTime >= ATTRACT_FADE_IN_SECONDS {
			mode.phase = .Hold
			mode.phaseTime = 0
			mode.fade = 0
			mode.refreshTimer = 0
		}
	case .Hold:
		mode.fade = 0
		mode.sceneTime += deltaTime
		mode.refreshTimer -= deltaTime
		if mode.refreshTimer <= 0 {
			mode.refreshTimer = ATTRACT_FOCUS_REFRESH
			centroid, count := AttractLocalFocus(w, mode.focus, ATTRACT_FOCUS_RADIUS)
			mode.actionCount = count
			if count >= 2 {
				deltaX := AttractWrappedDelta(centroid.x-mode.focusTarget.x, f32(w.maxX))
				deltaY := AttractWrappedDelta(centroid.y-mode.focusTarget.y, f32(w.maxY))
				distance := math.sqrt(deltaX*deltaX+deltaY*deltaY)
				if distance > ATTRACT_FOCUS_DEADZONE {
					scale := min(1, ATTRACT_FOCUS_STEP/distance)
					mode.focusTarget.x += deltaX*scale
					mode.focusTarget.y += deltaY*scale
				}
			}
		}
		if mode.actionCount < 2 {
			mode.lostTime += deltaTime
		} else {
			mode.lostTime = 0
		}
		if mode.sceneTime >= mode.sceneLength ||
			mode.lostTime >= ATTRACT_FOCUS_LOST ||
			w.gameOver {
			mode.phase = .FadeOut
			mode.phaseTime = 0
		}
	case .FadeOut:
		progress := clamp(mode.phaseTime/ATTRACT_FADE_OUT_SECONDS, 0, 1)
		mode.fade = progress
		if progress >= 1 {
			if w.gameOver || mode.worldAge >= ATTRACT_WORLD_SECONDS {
				AttractNextWorld(mode)
				if mode.phase == .Inactive do return
			} else {
				AttractBeginScene(mode)
			}
			mode.phase = .FadeIn
			mode.phaseTime = 0
			mode.fade = 1
		}
	}
	AttractCameraUpdate(mode, deltaTime)
}

AttractCameraUpdate :: proc(mode: ^AttractMode, deltaTime: f32) {
	if mode.world == nil do return
	screenWidth := f32(rl.GetScreenWidth())
	screenHeight := f32(rl.GetScreenHeight())
	mode.camera.offset = rl.Vector2{screenWidth*0.5, screenHeight*0.5}
	// Critically damped spring: the camera glides toward the fight instead of chasing it.
	omega := ATTRACT_FOCUS_SPRING
	step := min(deltaTime, WORLD_MAX_FRAME_DELTA)
	deltaX := AttractWrappedDelta(mode.focusTarget.x-mode.focus.x, f32(mode.world.maxX))
	deltaY := AttractWrappedDelta(mode.focusTarget.y-mode.focus.y, f32(mode.world.maxY))
	mode.focusVel.x += (omega*omega*deltaX-2*omega*mode.focusVel.x)*step
	mode.focusVel.y += (omega*omega*deltaY-2*omega*mode.focusVel.y)*step
	mode.focus.x += mode.focusVel.x*step
	mode.focus.y += mode.focusVel.y*step
	progress := clamp(mode.sceneTime/max(mode.sceneLength, 1), 0, 1)
	eased := progress*progress*(3-2*progress)
	drift := (eased-0.5)*ATTRACT_PAN_SWING*2
	mode.camera.target = rl.Vector2{
		mode.focus.x+mode.panX*drift,
		mode.focus.y+mode.panY*drift,
	}
	mode.camera.zoom = mode.zoomFrom+(mode.zoomTo-mode.zoomFrom)*eased
}

AttractDraw :: proc(mode: ^AttractMode) {
	if !mode.hasWorld || mode.phase == .Inactive do return
	WorldRender(mode.world, &mode.renderer, mode.camera)
	if mode.fade > 0 {
		alpha := u8(clamp(mode.fade, 0, 1)*255)
		rl.DrawRectangle(
			0,
			0,
			rl.GetScreenWidth(),
			rl.GetScreenHeight(),
			rl.Color{10, 9, 12, alpha},
		)
	}
}

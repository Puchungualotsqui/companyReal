package main

import "d32"

SNAPSHOT_MAGIC :: u32(0x4352534E)
SNAPSHOT_FORMAT_VERSION :: u32(3)
SNAPSHOT_MIN_STATE_VERSION :: u32(7)
// State 9 added combat-stat counters; states 7 and 8 share the same layout.
SNAPSHOT_COMBAT_STATS_STATE_VERSION :: u32(9)
#assert(size_of(FlowDirection) == 1)

when MULTIPLAYER {
	SNAPSHOT_INTERVAL_TICKS :: u64(512)
	SNAPSHOT_RING_CAPACITY :: 2

	WorldSnapshot :: struct {
		tick: u64,
		data: [dynamic]u8,
	}

	SnapshotRing :: struct {
		entries: [SNAPSHOT_RING_CAPACITY]WorldSnapshot,
		next:    int,
		count:   int,
	}

	SnapshotRingDeinit :: proc(ring: ^SnapshotRing) {
		if ring == nil do return
		for &entry in ring.entries {
			delete(entry.data)
		}
		ring^ = {}
	}

	SnapshotRingLatestAtOrBefore :: proc(ring: ^SnapshotRing, maxTick, belowTick: u64) -> (index: int, found: bool) {
		if ring == nil do return -1, false
		bestTick: u64 = 0
		index = -1
		for entry, entryIndex in ring.entries {
			if entry.tick == 0 || entry.tick > maxTick || entry.tick >= belowTick do continue
			if index < 0 || entry.tick > bestTick {
				bestTick = entry.tick
				index = entryIndex
			}
		}
		return index, index >= 0
	}
} else {
	SnapshotRing :: struct {}
}

SnapshotWriter :: struct {
	out: ^[dynamic]u8,
}

SnapshotReader :: struct {
	data: []u8,
	pos:  int,
	ok:   bool,
}

SnapshotPutRaw :: proc(sw: ^SnapshotWriter, ptr: rawptr, size: int) {
	if size <= 0 do return
	out := sw.out
	old := len(out^)
	resize(out, old+size)
	target := (out^)[old:old+size]
	source := ([^]u8)(ptr)[:size]
	copy(target, source)
}

SnapshotGetRaw :: proc(sr: ^SnapshotReader, ptr: rawptr, size: int) -> bool {
	if !sr.ok || size < 0 || sr.pos+size > len(sr.data) {
		sr.ok = false
		return false
	}
	if size > 0 {
		target := ([^]u8)(ptr)[:size]
		copy(target, sr.data[sr.pos:sr.pos+size])
	}
	sr.pos += size
	return true
}

SnapshotPut :: proc(sw: ^SnapshotWriter, value: $T) {
	copyValue := value
	SnapshotPutRaw(sw, &copyValue, size_of(T))
}

SnapshotGet :: proc(sr: ^SnapshotReader, dst: ^$T) -> bool {
	return SnapshotGetRaw(sr, dst, size_of(T))
}

SnapshotPutBytes :: proc(sw: ^SnapshotWriter, data: []u8) {
	SnapshotPut(sw, u32(len(data)))
	if len(data) > 0 do SnapshotPutRaw(sw, raw_data(data), len(data))
}

SnapshotGetBytes :: proc(sr: ^SnapshotReader, dst: ^[]u8) -> bool {
	count: u32
	if !SnapshotGet(sr, &count) do return false
	countInt := int(count)
	if len(dst^) != countInt {
		if dst^ != nil do delete(dst^)
		dst^ = make([]u8, countInt)
	}
	return SnapshotGetRaw(sr, raw_data(dst^), countInt)
}

SnapshotPutFlowDirections :: proc(sw: ^SnapshotWriter, data: []FlowDirection) {
	SnapshotPut(sw, u32(len(data)))
	if len(data) > 0 do SnapshotPutRaw(sw, raw_data(data), len(data))
}

SnapshotGetFlowDirections :: proc(sr: ^SnapshotReader, dst: ^[]FlowDirection) -> bool {
	count: u32
	if !SnapshotGet(sr, &count) do return false
	countInt := int(count)
	if countInt < 0 || sr.pos+countInt > len(sr.data) {
		sr.ok = false
		return false
	}
	if len(dst^) != countInt {
		if dst^ != nil do delete(dst^)
		dst^ = make([]FlowDirection, countInt)
	}
	return SnapshotGetRaw(sr, raw_data(dst^), countInt)
}

SnapshotPutBools :: proc(sw: ^SnapshotWriter, data: []bool) {
	SnapshotPut(sw, u32(len(data)))
	if len(data) == 0 do return
	out := sw.out
	old := len(out^)
	resize(out, old+len(data))
	for index in 0 ..< len(data) {
		(out^)[old+index] = data[index] ? 1 : 0
	}
}

SnapshotGetBools :: proc(sr: ^SnapshotReader, dst: ^[]bool) -> bool {
	count: u32
	if !SnapshotGet(sr, &count) do return false
	countInt := int(count)
	if countInt < 0 || sr.pos+countInt > len(sr.data) {
		sr.ok = false
		return false
	}
	if len(dst^) != countInt {
		if dst^ != nil do delete(dst^)
		dst^ = make([]bool, countInt)
	}
	for index in 0 ..< countInt {
		dst^[index] = sr.data[sr.pos+index] != 0
	}
	sr.pos += countInt
	return true
}

SnapshotPutInts :: proc(sw: ^SnapshotWriter, values: []int) {
	SnapshotPut(sw, u32(len(values)))
	if len(values) == 0 do return
	out := sw.out
	old := len(out^)
	resize(out, old+len(values)*4)
	for value, index in values {
		raw := u32(i32(value))
		base := old+index*4
		(out^)[base] = u8(raw)
		(out^)[base+1] = u8(raw >> 8)
		(out^)[base+2] = u8(raw >> 16)
		(out^)[base+3] = u8(raw >> 24)
	}
}

SnapshotGetIntsInto :: proc(sr: ^SnapshotReader, dst: []int) -> bool {
	count: u32
	if !SnapshotGet(sr, &count) do return false
	if int(count) != len(dst) || sr.pos+int(count)*4 > len(sr.data) {
		sr.ok = false
		return false
	}
	for index in 0 ..< len(dst) {
		base := sr.pos+index*4
		raw := u32(sr.data[base]) |
			u32(sr.data[base+1])<<8 |
			u32(sr.data[base+2])<<16 |
			u32(sr.data[base+3])<<24
		dst[index] = int(i32(raw))
	}
	sr.pos += len(dst)*4
	return true
}

SnapshotGetInts :: proc(sr: ^SnapshotReader, dst: ^[]int) -> bool {
	count: u32
	if !SnapshotGet(sr, &count) do return false
	countInt := int(count)
	if countInt < 0 || sr.pos+countInt*4 > len(sr.data) {
		sr.ok = false
		return false
	}
	if len(dst^) != countInt {
		if dst^ != nil do delete(dst^)
		dst^ = make([]int, countInt)
	}
	for index in 0 ..< countInt {
		base := sr.pos+index*4
		raw := u32(sr.data[base]) |
			u32(sr.data[base+1])<<8 |
			u32(sr.data[base+2])<<16 |
			u32(sr.data[base+3])<<24
		dst^[index] = int(i32(raw))
	}
	sr.pos += countInt*4
	return true
}

SnapshotGetIntsDynamic :: proc(sr: ^SnapshotReader, dst: ^[dynamic]int) -> bool {
	count: u32
	if !SnapshotGet(sr, &count) do return false
	countInt := int(count)
	if countInt < 0 || sr.pos+countInt*4 > len(sr.data) {
		sr.ok = false
		return false
	}
	if cap(dst^) == 0 {
		if countInt > 0 do dst^ = make([dynamic]int, countInt)
	} else {
		resize(dst, countInt)
	}
	for index in 0 ..< countInt {
		base := sr.pos+index*4
		raw := u32(sr.data[base]) |
			u32(sr.data[base+1])<<8 |
			u32(sr.data[base+2])<<16 |
			u32(sr.data[base+3])<<24
		dst^[index] = int(i32(raw))
	}
	sr.pos += countInt*4
	return true
}

SnapshotGetI32Dynamic :: proc(sr: ^SnapshotReader, dst: ^[dynamic]i32) -> bool {
	count: u32
	if !SnapshotGet(sr, &count) do return false
	countInt := int(count)
	if countInt < 0 || sr.pos+countInt*4 > len(sr.data) {
		sr.ok = false
		return false
	}
	if cap(dst^) == 0 {
		if countInt > 0 do dst^ = make([dynamic]i32, countInt)
	} else {
		resize(dst, countInt)
	}
	if countInt == 0 do return true
	return SnapshotGetRaw(sr, raw_data(dst^[:]), countInt*4)
}

SnapshotPutI32s :: proc(sw: ^SnapshotWriter, values: []i32) {
	SnapshotPut(sw, u32(len(values)))
	if len(values) == 0 do return
	SnapshotPutRaw(sw, raw_data(values), len(values)*4)
}

SnapshotGetI32s :: proc(sr: ^SnapshotReader, dst: ^[]i32) -> bool {
	count: u32
	if !SnapshotGet(sr, &count) do return false
	countInt := int(count)
	if countInt < 0 || sr.pos+countInt*4 > len(sr.data) {
		sr.ok = false
		return false
	}
	if len(dst^) != countInt {
		if dst^ != nil do delete(dst^)
		dst^ = make([]i32, countInt)
	}
	return SnapshotGetRaw(sr, raw_data(dst^), countInt*4)
}

SnapshotPutU64s :: proc(sw: ^SnapshotWriter, values: []u64) {
	SnapshotPut(sw, u32(len(values)))
	if len(values) == 0 do return
	SnapshotPutRaw(sw, raw_data(values), len(values)*8)
}

SnapshotGetU64s :: proc(sr: ^SnapshotReader, dst: ^[]u64) -> bool {
	count: u32
	if !SnapshotGet(sr, &count) do return false
	countInt := int(count)
	if countInt < 0 || sr.pos+countInt*8 > len(sr.data) {
		sr.ok = false
		return false
	}
	if len(dst^) != countInt {
		if dst^ != nil do delete(dst^)
		dst^ = make([]u64, countInt)
	}
	return SnapshotGetRaw(sr, raw_data(dst^), countInt*8)
}

SnapshotPutPodSlice :: proc(sw: ^SnapshotWriter, data: []$T) {
	SnapshotPut(sw, u32(len(data)))
	if len(data) > 0 do SnapshotPutRaw(sw, raw_data(data), len(data)*size_of(T))
}

SnapshotGetPodSlice :: proc(sr: ^SnapshotReader, dst: ^[]$T) -> bool {
	count: u32
	if !SnapshotGet(sr, &count) do return false
	countInt := int(count)
	size := countInt*size_of(T)
	if countInt < 0 || sr.pos+size > len(sr.data) {
		sr.ok = false
		return false
	}
	if len(dst^) != countInt {
		if dst^ != nil do delete(dst^)
		dst^ = make([]T, countInt)
	}
	return SnapshotGetRaw(sr, raw_data(dst^), size)
}

SnapshotPutGround :: proc(sw: ^SnapshotWriter, tiles: []Tile) {
	SnapshotPut(sw, u32(len(tiles)))
	out := sw.out
	old := len(out^)
	resize(out, old+len(tiles)*8)
	for tile, index in tiles {
		packed := u64(tile.type) |
			u64(tile.climate)<<8 |
			u64(tile.scar)<<16 |
			u64(tile.scarFrom)<<24 |
			u64(u32(d32.Raw(tile.scarTimer)))<<32
		base := old+index*8
		for byteIndex in 0 ..< 8 {
			(out^)[base+byteIndex] = u8(packed >> (8*u32(byteIndex)))
		}
	}
}

SnapshotGetGround :: proc(sr: ^SnapshotReader, out: ^[]Tile, expected: int) -> bool {
	count: u32
	if !SnapshotGet(sr, &count) do return false
	countInt := int(count)
	if countInt != expected || sr.pos+countInt*8 > len(sr.data) {
		sr.ok = false
		return false
	}
	tiles := make([]Tile, countInt)
	for index in 0 ..< countInt {
		base := sr.pos+index*8
		packed: u64
		for byteIndex in 0 ..< 8 {
			packed |= u64(sr.data[base+byteIndex]) << (8*u32(byteIndex))
		}
		tiles[index] = Tile {
			type      = TileType(packed & 0xff),
			climate   = ClimateKind((packed >> 8) & 0xff),
			scar      = TerrainScar((packed >> 16) & 0xff),
			scarFrom  = TileType((packed >> 24) & 0xff),
			scarTimer = transmute(d32.Value)u32(packed >> 32),
		}
	}
	sr.pos += countInt*8
	out^ = tiles
	return true
}

WorldSerialize :: proc(w: ^World, out: ^[dynamic]u8) -> bool {
	if w == nil || out == nil do return false
	resize(out, 0)
	sw := SnapshotWriter{out = out}
	SnapshotPut(&sw, SNAPSHOT_MAGIC)
	SnapshotPut(&sw, SNAPSHOT_FORMAT_VERSION)
	SnapshotPut(&sw, WORLD_STATE_VERSION)
	SnapshotPut(&sw, u32(w.maxX))
	SnapshotPut(&sw, u32(w.maxY))
	SnapshotPut(&sw, w.seed)
	SnapshotPut(&sw, w.generationHash)
	SnapshotPut(&sw, w.generationKind)
	SnapshotPut(&sw, w.replayTick)
	SnapshotPut(&sw, w.replayHumans)
	SnapshotPut(&sw, w.replayAI)

	SnapshotPut(&sw, w.unitCount)
	SnapshotPut(&sw, w.unitFreeHint)
	SnapshotPut(&sw, w.buildingFreeHint)
	SnapshotPut(&sw, w.decorationCursor)
	SnapshotPut(&sw, w.decorationStumps)
	SnapshotPut(&sw, w.fireCursor)
	SnapshotPut(&sw, w.fireCount)
	SnapshotPut(&sw, w.unitsBurning)
	SnapshotPut(&sw, w.hazardCursor)
	SnapshotPut(&sw, w.gasCloudCursor)
	SnapshotPut(&sw, w.navigationRevision)
	SnapshotPut(&sw, w.pathRevision)
	SnapshotPut(&sw, w.terrainRevision)
	SnapshotPut(&sw, w.simulationTime)
	SnapshotPut(&sw, w.simulationTick)
	SnapshotPut(&sw, w.simulationInTick)
	SnapshotPut(&sw, w.simulationAccumulator)
	SnapshotPut(&sw, w.dayTime)
	SnapshotPut(&sw, w.dayNumber)
	SnapshotPut(&sw, w.weather)
	SnapshotPut(&sw, w.environment)
	SnapshotPut(&sw, w.eventMinorTimer)
	SnapshotPut(&sw, w.eventModerateTimer)
	SnapshotPut(&sw, w.eventMajorTimer)
	SnapshotPut(&sw, w.eventCataclysmTimer)
	SnapshotPut(&sw, w.eventGap)
	SnapshotPutRaw(&sw, &w.eventDebt, size_of(w.eventDebt))
	SnapshotPut(&sw, w.eventLastMajorKingdom)
	SnapshotPut(&sw, w.eventCataclysmCount)
	SnapshotPut(&sw, w.eventSequence)
	SnapshotPut(&sw, w.eventBag)
	SnapshotPut(&sw, w.gameOver)
	SnapshotPut(&sw, w.winnerKingdom)
	SnapshotPut(&sw, w.playerKingdom)
	SnapshotPut(&sw, w.observerKingdom)
	SnapshotPutRaw(&sw, &w.usedTownName, size_of(w.usedTownName))
	SnapshotPut(&sw, w.humanKingdoms)
	SnapshotPutRaw(&sw, &w.localCommandOrigin, size_of(w.localCommandOrigin))
	SnapshotPut(&sw, w.kingdomColors)
	SnapshotPut(&sw, w.terrainChunkCountX)
	SnapshotPut(&sw, w.terrainChunkCountY)
	SnapshotPutRaw(&sw, &w.fireActive, size_of(w.fireActive))
	SnapshotPutRaw(&sw, &w.fireActivePosition, size_of(w.fireActivePosition))

	SnapshotPutRaw(&sw, &w.fog.contacts, size_of(w.fog.contacts))
	SnapshotPutRaw(&sw, &w.fog.enemyAlerted, size_of(w.fog.enemyAlerted))
	SnapshotPut(&sw, w.fog.allVisible)
	SnapshotPutBools(&sw, w.fog.visible)
	SnapshotPutBools(&sw, w.fog.explored)
	SnapshotPutBytes(&sw, w.fog.buildingKind)
	SnapshotPutBytes(&sw, w.fog.buildingFlags)
	SnapshotPutBytes(&sw, w.fog.buildingKingdom)
	SnapshotPutBytes(&sw, w.fog.buildingTown)
	SnapshotPutInts(&sw, w.fog.buildingAnchor)
	SnapshotPutInts(&sw, w.fog.buildingGhostIndex)
	SnapshotPutInts(&sw, w.fog.ghosts[:])
	SnapshotPutBytes(&sw, w.fog.decorationKind)
	SnapshotPutBytes(&sw, w.fog.decorationVariant)
	SnapshotPutBytes(&sw, w.fog.decorationOffsetX)
	SnapshotPutBytes(&sw, w.fog.decorationOffsetY)
	SnapshotPut(&sw, w.fog.dirtyChunkCountY)
	SnapshotPutInts(&sw, w.fog.visibleTiles[:])
	SnapshotPutBools(&sw, w.fog.dirtyChunkFlags)
	SnapshotPutInts(&sw, w.fog.dirtyChunks[:])

	SnapshotPutBytes(&sw, w.blood.amount)
	SnapshotPutBytes(&sw, w.blood.tint)
	SnapshotPutBools(&sw, w.blood.wet)
	SnapshotPutInts(&sw, w.blood.active[:])
	SnapshotPutInts(&sw, w.blood.pending[:])
	SnapshotPutPodSlice(&sw, w.blood.decals)
	SnapshotPut(&sw, w.blood.decalCursor)
	SnapshotPut(&sw, w.blood.decalCount)
	SnapshotPutBools(&sw, w.blood.dirtyMarker)
	SnapshotPutInts(&sw, w.blood.dirtyList[:])
	SnapshotPutRaw(&sw, &w.alerts, size_of(w.alerts))

	SnapshotPutI32s(&sw, w.scarTiles[:])
	SnapshotPutGround(&sw, w.groundStorage)
	SnapshotPutU64s(&sw, w.terrainChunkRevisions)
	SnapshotPutInts(&sw, w.tileBuilding)
	SnapshotPutBools(&sw, w.tileConstructionBlocked)
	SnapshotPutBytes(&sw, w.tileSiteBlocked)
	SnapshotPutI32s(&sw, w.hazardTile)
	SnapshotPutInts(&sw, w.constructionBlockedTiles[:])
	SnapshotPutRaw(&sw, &w.constructionBlockers, size_of(w.constructionBlockers))
	SnapshotPutRaw(&sw, &w.constructionBlockerOrder, size_of(w.constructionBlockerOrder))
	SnapshotPutRaw(&sw, &w.constructionBlockerPosition, size_of(w.constructionBlockerPosition))
	SnapshotPut(&sw, w.constructionBlockerCount)

	SnapshotPut(&sw, w.particleCursor)
	SnapshotPut(&sw, w.particleCount)
	SnapshotPut(&sw, w.particleRandom)
	particleUsedCount: u32 = 0
	for slot in 0 ..< PARTICLE_CAPACITY {
		if w.particleUsed[slot] do particleUsedCount += 1
	}
	SnapshotPut(&sw, particleUsedCount)
	for slot in 0 ..< PARTICLE_CAPACITY {
		if !w.particleUsed[slot] do continue
		SnapshotPut(&sw, u32(slot))
		particle := w.particles[slot]
		SnapshotPutRaw(&sw, &particle, size_of(Particle))
	}

	unitCount := 0
	for slot in 0 ..< UNIT_CAPACITY {
		if w.unitUsed[slot] do unitCount += 1
	}
	SnapshotPut(&sw, u32(unitCount))
	for slot in 0 ..< UNIT_CAPACITY {
		if !w.unitUsed[slot] do continue
		SnapshotPut(&sw, u32(slot))
		unit := w.units[slot]
		path := unit.path
		unit.path = nil
		SnapshotPutRaw(&sw, &unit, size_of(Unit))
		SnapshotPutInts(&sw, path[:])
	}

	buildingCount := 0
	for slot in 0 ..< BUILDING_CAPACITY {
		if w.buildingUsed[slot] do buildingCount += 1
	}
	SnapshotPut(&sw, u32(buildingCount))
	for slot in 0 ..< BUILDING_CAPACITY {
		if !w.buildingUsed[slot] do continue
		SnapshotPut(&sw, u32(slot))
		building := w.buildings[slot]
		SnapshotPutRaw(&sw, &building, size_of(Building))
	}

	decorationCount := 0
	for slot in 0 ..< DECORATION_CAPACITY {
		if w.decorationUsed[slot] do decorationCount += 1
	}
	SnapshotPut(&sw, u32(decorationCount))
	for slot in 0 ..< DECORATION_CAPACITY {
		if !w.decorationUsed[slot] do continue
		SnapshotPut(&sw, u32(slot))
		decoration := w.decorations[slot]
		SnapshotPutRaw(&sw, &decoration, size_of(Decoration))
	}

	fireCount := 0
	for slot in 0 ..< FIRE_CAPACITY {
		if w.fireUsed[slot] do fireCount += 1
	}
	SnapshotPut(&sw, u32(fireCount))
	for slot in 0 ..< FIRE_CAPACITY {
		if !w.fireUsed[slot] do continue
		SnapshotPut(&sw, u32(slot))
		fire := w.fires[slot]
		SnapshotPutRaw(&sw, &fire, size_of(Fire))
	}

	hazardCount := 0
	for slot in 0 ..< HAZARD_CAPACITY {
		if w.hazardUsed[slot] do hazardCount += 1
	}
	SnapshotPut(&sw, u32(hazardCount))
	for slot in 0 ..< HAZARD_CAPACITY {
		if !w.hazardUsed[slot] do continue
		SnapshotPut(&sw, u32(slot))
		cell := w.hazardCells[slot]
		SnapshotPutRaw(&sw, &cell, size_of(HazardCell))
	}

	gasCount := 0
	for slot in 0 ..< GAS_CLOUD_CAPACITY {
		if w.gasCloudUsed[slot] do gasCount += 1
	}
	SnapshotPut(&sw, u32(gasCount))
	for slot in 0 ..< GAS_CLOUD_CAPACITY {
		if !w.gasCloudUsed[slot] do continue
		SnapshotPut(&sw, u32(slot))
		cloud := w.gasClouds[slot]
		SnapshotPutRaw(&sw, &cloud, size_of(GasCloud))
	}

	combatCount := 0
	for slot in 0 ..< COMBAT_SITE_CAPACITY {
		if w.combatSiteUsed[slot] do combatCount += 1
	}
	SnapshotPut(&sw, u32(combatCount))
	for slot in 0 ..< COMBAT_SITE_CAPACITY {
		if !w.combatSiteUsed[slot] do continue
		SnapshotPut(&sw, u32(slot))
		site := w.combatSites[slot]
		SnapshotPutRaw(&sw, &site, size_of(CombatSite))
	}

	SnapshotPutRaw(&sw, &w.kingdomUsed, size_of(w.kingdomUsed))
	for kingdomSlot in 0 ..< KINGDOM_SLOTS {
		if !w.kingdomUsed[kingdomSlot] do continue
		name := w.kingdoms[kingdomSlot].name
		SnapshotPut(&sw, name)
		SnapshotPut(&sw, w.kingdoms[kingdomSlot].culture)
		SnapshotPut(&sw, w.kingdoms[kingdomSlot].capitalSlot)
		SnapshotPutRaw(
			&sw,
			&w.kingdoms[kingdomSlot].kingdomWar,
			size_of(w.kingdoms[kingdomSlot].kingdomWar),
		)
		SnapshotPutRaw(
			&sw,
			&w.kingdoms[kingdomSlot].warStartTick,
			size_of(w.kingdoms[kingdomSlot].warStartTick),
		)
		SnapshotPut(&sw, w.kingdoms[kingdomSlot].techs)
		SnapshotPut(&sw, w.kingdoms[kingdomSlot].insight)
		SnapshotPut(&sw, w.kingdoms[kingdomSlot].coastalTownCount)
		SnapshotPutRaw(
			&sw,
			&w.kingdoms[kingdomSlot].townUsed,
			size_of(w.kingdoms[kingdomSlot].townUsed),
		)
		for townSlot in 0 ..< TOWN_CAPACITY {
			if !w.kingdoms[kingdomSlot].townUsed[townSlot] do continue
			town := w.kingdoms[kingdomSlot].towns[townSlot]
			SnapshotPutRaw(&sw, &town, size_of(Town))
		}
	}

	SnapshotPut(&sw, w.flowFieldStamp)
	SnapshotPut(&sw, w.flowBuildCount)
	SnapshotPut(&sw, w.flowBuildHead)
	SnapshotPutRaw(&sw, &w.flowBuildQueue, size_of(w.flowBuildQueue))
	flowQueueSerialized := w.flowBuildCount > 0
	SnapshotPut(&sw, flowQueueSerialized)
	if flowQueueSerialized do SnapshotPutInts(&sw, w.flowQueue)
	for field, fieldIndex in w.flowFields {
		SnapshotPut(&sw, field.targetKingdom)
		SnapshotPut(&sw, field.targetTown)
		SnapshotPut(&sw, field.unitKingdom)
		SnapshotPut(&sw, field.hallX)
		SnapshotPut(&sw, field.hallY)
		SnapshotPut(&sw, field.walkWater)
		SnapshotPut(&sw, field.valid)
		SnapshotPut(&sw, field.stamp)
		SnapshotPut(&sw, field.builtAtTick)
		SnapshotPut(&sw, field.building)
		SnapshotPut(&sw, field.queued)
		SnapshotPut(&sw, field.buildMask)
		SnapshotPut(&sw, field.maskIndex)
		SnapshotPut(&sw, field.maskX)
		SnapshotPut(&sw, field.maskY)
		SnapshotPut(&sw, field.buildHead)
		SnapshotPut(&sw, field.buildTail)
		SnapshotPut(&sw, field.seeded)
		SnapshotPut(&sw, field.maskKingdom)
		SnapshotPut(&sw, field.maskWater)
		SnapshotPut(&sw, field.maskRevision)
		SnapshotPut(&sw, field.maskComplete)
		writeDirection := field.valid || field.building
		SnapshotPut(&sw, writeDirection)
		if writeDirection do SnapshotPutFlowDirections(&sw, field.direction)
		SnapshotPutBytes(&sw, field.walkMask)
	}

	SnapshotPutInts(&sw, w.spatial.buildingHead)
	SnapshotPutInts(&sw, w.spatial.decorationHead)
	SnapshotPutInts(&sw, w.spatial.fireHead)
	SnapshotPutRaw(&sw, &w.spatial.buildingNext, size_of(w.spatial.buildingNext))
	SnapshotPutRaw(&sw, &w.spatial.decorationNext, size_of(w.spatial.decorationNext))
	SnapshotPutRaw(&sw, &w.spatial.fireNext, size_of(w.spatial.fireNext))

	SnapshotPut(&sw, w.commandSequence)
	SnapshotPut(&sw, u32(len(w.commandLog)))
	if len(w.commandLog) > 0 {
		SnapshotPutRaw(&sw, raw_data(w.commandLog), len(w.commandLog)*size_of(LoggedCommand))
	}
	SnapshotPut(&sw, u32(len(w.pendingCommands)))
	if len(w.pendingCommands) > 0 {
		SnapshotPutRaw(
			&sw,
			raw_data(w.pendingCommands),
			len(w.pendingCommands)*size_of(QueuedCommand),
		)
	}
	SnapshotPut(&sw, u32(len(w.outgoingCommands)))
	if len(w.outgoingCommands) > 0 {
		SnapshotPutRaw(
			&sw,
			raw_data(w.outgoingCommands),
			len(w.outgoingCommands)*size_of(LoggedCommand),
		)
	}
	SnapshotPutRaw(&sw, &w.commandTally, size_of(w.commandTally))
	SnapshotPutRaw(&sw, &w.unitDeaths, size_of(w.unitDeaths))
	SnapshotPutRaw(&sw, &w.unitRemovals, size_of(w.unitRemovals))
	SnapshotPutRaw(&sw, &w.unitDamageTaken, size_of(w.unitDamageTaken))
	SnapshotPutRaw(&sw, &w.damageByUnit, size_of(w.damageByUnit))
	SnapshotPutRaw(&sw, &w.killsByUnit, size_of(w.killsByUnit))
	SnapshotPutRaw(&sw, &w.damageByBuilding, size_of(w.damageByBuilding))
	SnapshotPutRaw(&sw, &w.killsByBuilding, size_of(w.killsByBuilding))
	SnapshotPutRaw(&sw, &w.damageByOrder, size_of(w.damageByOrder))
	SnapshotPutRaw(&sw, &w.killsByOrder, size_of(w.killsByOrder))
	SnapshotPutRaw(&sw, &w.killsByAttacker, size_of(w.killsByAttacker))
	SnapshotPut(&sw, w.warsStarted)
	SnapshotPut(&sw, w.warsEnded)
	return true
}

WorldDeserialize :: proc(w: ^World, data: []u8) -> bool {
	if w == nil || w.maxX != 0 || w.maxY != 0 do return false
	sr := SnapshotReader{data = data, ok = true}
	magic: u32
	formatVersion: u32
	stateVersion: u32
	if !SnapshotGet(&sr, &magic) || magic != SNAPSHOT_MAGIC do return false
	if !SnapshotGet(&sr, &formatVersion) || formatVersion != SNAPSHOT_FORMAT_VERSION do return false
	if !SnapshotGet(&sr, &stateVersion) || stateVersion < SNAPSHOT_MIN_STATE_VERSION ||
		stateVersion > WORLD_STATE_VERSION {
		return false
	}
	maxX32, maxY32: u32
	if !SnapshotGet(&sr, &maxX32) || !SnapshotGet(&sr, &maxY32) do return false
	if maxX32 == 0 || maxY32 == 0 || maxX32 > WORLD_MAX_DIMENSION || maxY32 > WORLD_MAX_DIMENSION {
		return false
	}
	if u64(maxX32)*u64(maxY32) > WORLD_MAX_TILES do return false
	w.maxX = uint(maxX32)
	w.maxY = uint(maxY32)
	if !SnapshotGet(&sr, &w.seed) || !SnapshotGet(&sr, &w.generationHash) do return false
	if !SnapshotGet(&sr, &w.generationKind) do return false
	if !SnapshotGet(&sr, &w.replayTick) || !SnapshotGet(&sr, &w.replayHumans) ||
		!SnapshotGet(&sr, &w.replayAI) {
		return false
	}
	nodeCount := int(w.maxX)*int(w.maxY)
	if !FogInit(w) || !BloodInit(w) || !SpatialIndexInit(w) || !WorldNavigationInit(w) {
		return false
	}

	if !SnapshotGet(&sr, &w.unitCount) ||
		!SnapshotGet(&sr, &w.unitFreeHint) ||
		!SnapshotGet(&sr, &w.buildingFreeHint) ||
		!SnapshotGet(&sr, &w.decorationCursor) ||
		!SnapshotGet(&sr, &w.decorationStumps) ||
		!SnapshotGet(&sr, &w.fireCursor) ||
		!SnapshotGet(&sr, &w.fireCount) ||
		!SnapshotGet(&sr, &w.unitsBurning) ||
		!SnapshotGet(&sr, &w.hazardCursor) ||
		!SnapshotGet(&sr, &w.gasCloudCursor) ||
		!SnapshotGet(&sr, &w.navigationRevision) ||
		!SnapshotGet(&sr, &w.pathRevision) ||
		!SnapshotGet(&sr, &w.terrainRevision) ||
		!SnapshotGet(&sr, &w.simulationTime) ||
		!SnapshotGet(&sr, &w.simulationTick) ||
		!SnapshotGet(&sr, &w.simulationInTick) ||
		!SnapshotGet(&sr, &w.simulationAccumulator) ||
		!SnapshotGet(&sr, &w.dayTime) ||
		!SnapshotGet(&sr, &w.dayNumber) ||
		!SnapshotGet(&sr, &w.weather) ||
		!SnapshotGet(&sr, &w.environment) ||
		!SnapshotGet(&sr, &w.eventMinorTimer) ||
		!SnapshotGet(&sr, &w.eventModerateTimer) ||
		!SnapshotGet(&sr, &w.eventMajorTimer) ||
		!SnapshotGet(&sr, &w.eventCataclysmTimer) ||
		!SnapshotGet(&sr, &w.eventGap) {
		return false
	}
	if !SnapshotGetRaw(&sr, &w.eventDebt, size_of(w.eventDebt)) do return false
	if !SnapshotGet(&sr, &w.eventLastMajorKingdom) ||
		!SnapshotGet(&sr, &w.eventCataclysmCount) ||
		!SnapshotGet(&sr, &w.eventSequence) ||
		!SnapshotGet(&sr, &w.eventBag) ||
		!SnapshotGet(&sr, &w.gameOver) ||
		!SnapshotGet(&sr, &w.winnerKingdom) ||
		!SnapshotGet(&sr, &w.playerKingdom) ||
		!SnapshotGet(&sr, &w.observerKingdom) {
		return false
	}
	if !SnapshotGetRaw(&sr, &w.usedTownName, size_of(w.usedTownName)) do return false
	if !SnapshotGet(&sr, &w.humanKingdoms) do return false
	if !SnapshotGetRaw(&sr, &w.localCommandOrigin, size_of(w.localCommandOrigin)) do return false
	if !SnapshotGet(&sr, &w.kingdomColors) do return false
	if !SnapshotGet(&sr, &w.terrainChunkCountX) ||
		!SnapshotGet(&sr, &w.terrainChunkCountY) ||
		!SnapshotGetRaw(&sr, &w.fireActive, size_of(w.fireActive)) ||
		!SnapshotGetRaw(&sr, &w.fireActivePosition, size_of(w.fireActivePosition)) {
		return false
	}

	if !SnapshotGetRaw(&sr, &w.fog.contacts, size_of(w.fog.contacts)) ||
		!SnapshotGetRaw(&sr, &w.fog.enemyAlerted, size_of(w.fog.enemyAlerted)) ||
		!SnapshotGet(&sr, &w.fog.allVisible) ||
		!SnapshotGetBools(&sr, &w.fog.visible) ||
		!SnapshotGetBools(&sr, &w.fog.explored) ||
		!SnapshotGetBytes(&sr, &w.fog.buildingKind) ||
		!SnapshotGetBytes(&sr, &w.fog.buildingFlags) ||
		!SnapshotGetBytes(&sr, &w.fog.buildingKingdom) ||
		!SnapshotGetBytes(&sr, &w.fog.buildingTown) ||
		!SnapshotGetIntsInto(&sr, w.fog.buildingAnchor) ||
		!SnapshotGetIntsInto(&sr, w.fog.buildingGhostIndex) ||
		!SnapshotGetIntsDynamic(&sr, &w.fog.ghosts) ||
		!SnapshotGetBytes(&sr, &w.fog.decorationKind) ||
		!SnapshotGetBytes(&sr, &w.fog.decorationVariant) ||
		!SnapshotGetBytes(&sr, &w.fog.decorationOffsetX) ||
		!SnapshotGetBytes(&sr, &w.fog.decorationOffsetY) ||
		!SnapshotGet(&sr, &w.fog.dirtyChunkCountY) ||
		!SnapshotGetIntsDynamic(&sr, &w.fog.visibleTiles) ||
		!SnapshotGetBools(&sr, &w.fog.dirtyChunkFlags) ||
		!SnapshotGetIntsDynamic(&sr, &w.fog.dirtyChunks) {
		return false
	}

	if !SnapshotGetBytes(&sr, &w.blood.amount) ||
		!SnapshotGetBytes(&sr, &w.blood.tint) ||
		!SnapshotGetBools(&sr, &w.blood.wet) ||
		!SnapshotGetIntsDynamic(&sr, &w.blood.active) ||
		!SnapshotGetIntsDynamic(&sr, &w.blood.pending) ||
		!SnapshotGetPodSlice(&sr, &w.blood.decals) ||
		!SnapshotGet(&sr, &w.blood.decalCursor) ||
		!SnapshotGet(&sr, &w.blood.decalCount) ||
		!SnapshotGetBools(&sr, &w.blood.dirtyMarker) ||
		!SnapshotGetIntsDynamic(&sr, &w.blood.dirtyList) ||
		!SnapshotGetRaw(&sr, &w.alerts, size_of(w.alerts)) {
		return false
	}

	if !SnapshotGetI32Dynamic(&sr, &w.scarTiles) do return false
	if !SnapshotGetGround(&sr, &w.groundStorage, nodeCount) do return false
	w.ground = make([dynamic][]Tile, int(w.maxX))
	for x in 0 ..< int(w.maxX) {
		w.ground[x] = w.groundStorage[x*int(w.maxY):(x+1)*int(w.maxY)]
	}
	if !SnapshotGetU64s(&sr, &w.terrainChunkRevisions) ||
		!SnapshotGetInts(&sr, &w.tileBuilding) ||
		!SnapshotGetBools(&sr, &w.tileConstructionBlocked) ||
		!SnapshotGetBytes(&sr, &w.tileSiteBlocked) ||
		!SnapshotGetI32s(&sr, &w.hazardTile) ||
		!SnapshotGetIntsDynamic(&sr, &w.constructionBlockedTiles) ||
		!SnapshotGetRaw(&sr, &w.constructionBlockers, size_of(w.constructionBlockers)) ||
		!SnapshotGetRaw(&sr, &w.constructionBlockerOrder, size_of(w.constructionBlockerOrder)) ||
		!SnapshotGetRaw(&sr, &w.constructionBlockerPosition, size_of(w.constructionBlockerPosition)) ||
		!SnapshotGet(&sr, &w.constructionBlockerCount) {
		return false
	}

	if !SnapshotGet(&sr, &w.particleCursor) ||
		!SnapshotGet(&sr, &w.particleCount) ||
		!SnapshotGet(&sr, &w.particleRandom) {
		return false
	}
	particleCount: u32
	if !SnapshotGet(&sr, &particleCount) do return false
	for _ in 0 ..< particleCount {
		slot32: u32
		if !SnapshotGet(&sr, &slot32) do return false
		slot := int(slot32)
		if slot < 0 || slot >= PARTICLE_CAPACITY do return false
		particle: Particle
		if !SnapshotGetRaw(&sr, &particle, size_of(Particle)) do return false
		w.particles[slot] = particle
		w.particleUsed[slot] = true
	}

	unitSlots: u32
	if !SnapshotGet(&sr, &unitSlots) do return false
	// Derived scan bound: rebuild it from the loaded unit slots.
	w.unitHighWater = 0
	for _ in 0 ..< unitSlots {
		slot32: u32
		if !SnapshotGet(&sr, &slot32) do return false
		slot := int(slot32)
		if slot < 0 || slot >= UNIT_CAPACITY do return false
		unit: Unit
		if !SnapshotGetRaw(&sr, &unit, size_of(Unit)) do return false
		path: [dynamic]int
		if !SnapshotGetIntsDynamic(&sr, &path) do return false
		unit.path = path
		w.units[slot] = unit
		w.unitUsed[slot] = true
		if slot+1 > w.unitHighWater do w.unitHighWater = slot+1
	}

	buildingSlots: u32
	if !SnapshotGet(&sr, &buildingSlots) do return false
	for _ in 0 ..< buildingSlots {
		slot32: u32
		if !SnapshotGet(&sr, &slot32) do return false
		slot := int(slot32)
		if slot < 0 || slot >= BUILDING_CAPACITY do return false
		building: Building
		if !SnapshotGetRaw(&sr, &building, size_of(Building)) do return false
		w.buildings[slot] = building
		w.buildingUsed[slot] = true
	}

	decorationSlots: u32
	if !SnapshotGet(&sr, &decorationSlots) do return false
	for _ in 0 ..< decorationSlots {
		slot32: u32
		if !SnapshotGet(&sr, &slot32) do return false
		slot := int(slot32)
		if slot < 0 || slot >= DECORATION_CAPACITY do return false
		decoration: Decoration
		if !SnapshotGetRaw(&sr, &decoration, size_of(Decoration)) do return false
		w.decorations[slot] = decoration
		w.decorationUsed[slot] = true
	}

	fireSlots: u32
	if !SnapshotGet(&sr, &fireSlots) do return false
	for _ in 0 ..< fireSlots {
		slot32: u32
		if !SnapshotGet(&sr, &slot32) do return false
		slot := int(slot32)
		if slot < 0 || slot >= FIRE_CAPACITY do return false
		fire: Fire
		if !SnapshotGetRaw(&sr, &fire, size_of(Fire)) do return false
		w.fires[slot] = fire
		w.fireUsed[slot] = true
	}

	hazardSlots: u32
	if !SnapshotGet(&sr, &hazardSlots) do return false
	for _ in 0 ..< hazardSlots {
		slot32: u32
		if !SnapshotGet(&sr, &slot32) do return false
		slot := int(slot32)
		if slot < 0 || slot >= HAZARD_CAPACITY do return false
		cell: HazardCell
		if !SnapshotGetRaw(&sr, &cell, size_of(HazardCell)) do return false
		w.hazardCells[slot] = cell
		w.hazardUsed[slot] = true
	}

	gasSlots: u32
	if !SnapshotGet(&sr, &gasSlots) do return false
	for _ in 0 ..< gasSlots {
		slot32: u32
		if !SnapshotGet(&sr, &slot32) do return false
		slot := int(slot32)
		if slot < 0 || slot >= GAS_CLOUD_CAPACITY do return false
		cloud: GasCloud
		if !SnapshotGetRaw(&sr, &cloud, size_of(GasCloud)) do return false
		w.gasClouds[slot] = cloud
		w.gasCloudUsed[slot] = true
	}

	combatSlots: u32
	if !SnapshotGet(&sr, &combatSlots) do return false
	for _ in 0 ..< combatSlots {
		slot32: u32
		if !SnapshotGet(&sr, &slot32) do return false
		slot := int(slot32)
		if slot < 0 || slot >= COMBAT_SITE_CAPACITY do return false
		site: CombatSite
		if !SnapshotGetRaw(&sr, &site, size_of(CombatSite)) do return false
		w.combatSites[slot] = site
		w.combatSiteUsed[slot] = true
	}

	if !SnapshotGetRaw(&sr, &w.kingdomUsed, size_of(w.kingdomUsed)) do return false
	for kingdomSlot in 0 ..< KINGDOM_SLOTS {
		if !w.kingdomUsed[kingdomSlot] do continue
		name: Name
		if !SnapshotGet(&sr, &name) ||
			!SnapshotGet(&sr, &w.kingdoms[kingdomSlot].culture) ||
			!SnapshotGet(&sr, &w.kingdoms[kingdomSlot].capitalSlot) ||
			!SnapshotGetRaw(
				&sr,
				&w.kingdoms[kingdomSlot].kingdomWar,
				size_of(w.kingdoms[kingdomSlot].kingdomWar),
			) ||
			!SnapshotGetRaw(
				&sr,
				&w.kingdoms[kingdomSlot].warStartTick,
				size_of(w.kingdoms[kingdomSlot].warStartTick),
			) ||
			!SnapshotGet(&sr, &w.kingdoms[kingdomSlot].techs) ||
			!SnapshotGet(&sr, &w.kingdoms[kingdomSlot].insight) ||
			!SnapshotGet(&sr, &w.kingdoms[kingdomSlot].coastalTownCount) ||
			!SnapshotGetRaw(
				&sr,
				&w.kingdoms[kingdomSlot].townUsed,
				size_of(w.kingdoms[kingdomSlot].townUsed),
			) {
			return false
		}
		w.kingdoms[kingdomSlot].name = name
		for townSlot in 0 ..< TOWN_CAPACITY {
			if !w.kingdoms[kingdomSlot].townUsed[townSlot] do continue
			town: Town
			if !SnapshotGetRaw(&sr, &town, size_of(Town)) do return false
			w.kingdoms[kingdomSlot].towns[townSlot] = town
		}
	}

	if !SnapshotGet(&sr, &w.flowFieldStamp) ||
		!SnapshotGet(&sr, &w.flowBuildCount) ||
		!SnapshotGet(&sr, &w.flowBuildHead) ||
		!SnapshotGetRaw(&sr, &w.flowBuildQueue, size_of(w.flowBuildQueue)) {
		return false
	}
	flowQueueSerialized := false
	if !SnapshotGet(&sr, &flowQueueSerialized) do return false
	if flowQueueSerialized {
		if !SnapshotGetIntsInto(&sr, w.flowQueue) do return false
	}
	for &field in w.flowFields {
		writeDirection := false
		if !SnapshotGet(&sr, &field.targetKingdom) ||
			!SnapshotGet(&sr, &field.targetTown) ||
			!SnapshotGet(&sr, &field.unitKingdom) ||
			!SnapshotGet(&sr, &field.hallX) ||
			!SnapshotGet(&sr, &field.hallY) ||
			!SnapshotGet(&sr, &field.walkWater) ||
			!SnapshotGet(&sr, &field.valid) ||
			!SnapshotGet(&sr, &field.stamp) ||
			!SnapshotGet(&sr, &field.builtAtTick) ||
			!SnapshotGet(&sr, &field.building) ||
			!SnapshotGet(&sr, &field.queued) ||
			!SnapshotGet(&sr, &field.buildMask) ||
			!SnapshotGet(&sr, &field.maskIndex) ||
			!SnapshotGet(&sr, &field.maskX) ||
			!SnapshotGet(&sr, &field.maskY) ||
			!SnapshotGet(&sr, &field.buildHead) ||
			!SnapshotGet(&sr, &field.buildTail) ||
			!SnapshotGet(&sr, &field.seeded) ||
			!SnapshotGet(&sr, &field.maskKingdom) ||
			!SnapshotGet(&sr, &field.maskWater) ||
			!SnapshotGet(&sr, &field.maskRevision) ||
			!SnapshotGet(&sr, &field.maskComplete) ||
			!SnapshotGet(&sr, &writeDirection) {
			return false
		}
		if writeDirection && !SnapshotGetFlowDirections(&sr, &field.direction) do return false
		if !SnapshotGetBytes(&sr, &field.walkMask) do return false
	}

	if !SnapshotGetIntsInto(&sr, w.spatial.buildingHead) ||
		!SnapshotGetIntsInto(&sr, w.spatial.decorationHead) ||
		!SnapshotGetIntsInto(&sr, w.spatial.fireHead) ||
		!SnapshotGetRaw(&sr, &w.spatial.buildingNext, size_of(w.spatial.buildingNext)) ||
		!SnapshotGetRaw(&sr, &w.spatial.decorationNext, size_of(w.spatial.decorationNext)) ||
		!SnapshotGetRaw(&sr, &w.spatial.fireNext, size_of(w.spatial.fireNext)) {
		return false
	}

	if !SnapshotGet(&sr, &w.commandSequence) do return false
	commandCount: u32
	if !SnapshotGet(&sr, &commandCount) do return false
	w.commandLog = make([dynamic]LoggedCommand, int(commandCount))
	if int(commandCount) > 0 &&
		!SnapshotGetRaw(&sr, raw_data(w.commandLog[:]), int(commandCount)*size_of(LoggedCommand)) {
		return false
	}
	pendingCount: u32
	if !SnapshotGet(&sr, &pendingCount) do return false
	w.pendingCommands = make([dynamic]QueuedCommand, int(pendingCount))
	if int(pendingCount) > 0 &&
		!SnapshotGetRaw(
			&sr,
			raw_data(w.pendingCommands[:]),
			int(pendingCount)*size_of(QueuedCommand),
		) {
		return false
	}
	outgoingCount: u32
	if !SnapshotGet(&sr, &outgoingCount) do return false
	w.outgoingCommands = make([dynamic]LoggedCommand, int(outgoingCount))
	if int(outgoingCount) > 0 &&
		!SnapshotGetRaw(
			&sr,
			raw_data(w.outgoingCommands[:]),
			int(outgoingCount)*size_of(LoggedCommand),
		) {
		return false
	}
	if !SnapshotGetRaw(&sr, &w.commandTally, size_of(w.commandTally)) ||
		!SnapshotGetRaw(&sr, &w.unitDeaths, size_of(w.unitDeaths)) ||
		!SnapshotGetRaw(&sr, &w.unitRemovals, size_of(w.unitRemovals)) {
		return false
	}
	if stateVersion >= SNAPSHOT_COMBAT_STATS_STATE_VERSION {
		if !SnapshotGetRaw(&sr, &w.unitDamageTaken, size_of(w.unitDamageTaken)) ||
			!SnapshotGetRaw(&sr, &w.damageByUnit, size_of(w.damageByUnit)) ||
			!SnapshotGetRaw(&sr, &w.killsByUnit, size_of(w.killsByUnit)) ||
			!SnapshotGetRaw(&sr, &w.damageByBuilding, size_of(w.damageByBuilding)) ||
			!SnapshotGetRaw(&sr, &w.killsByBuilding, size_of(w.killsByBuilding)) ||
			!SnapshotGetRaw(&sr, &w.damageByOrder, size_of(w.damageByOrder)) ||
			!SnapshotGetRaw(&sr, &w.killsByOrder, size_of(w.killsByOrder)) ||
			!SnapshotGetRaw(&sr, &w.killsByAttacker, size_of(w.killsByAttacker)) {
			return false
		}
	} else {
		w.unitDamageTaken = {}
		w.damageByUnit = {}
		w.killsByUnit = {}
		w.damageByBuilding = {}
		w.killsByBuilding = {}
		w.damageByOrder = {}
		w.killsByOrder = {}
		w.killsByAttacker = {}
	}
	if !SnapshotGet(&sr, &w.warsStarted) || !SnapshotGet(&sr, &w.warsEnded) {
		return false
	}
	if !sr.ok || sr.pos != len(sr.data) do return false

	w.pendingDespawns = make([dynamic]int, 0, 16)
	w.achievementEventCount = 0
	w.deferDespawn = false
	w.networkTickAllowed = false
	w.desyncDetected = false

	for slot in 0 ..< UNIT_CAPACITY {
		if w.unitUsed[slot] do SpatialUnitInsert(w, slot)
	}
	for chunk in 0 ..< len(w.spatial.buildingHead) {
		slot := w.spatial.buildingHead[chunk]
		previous := -1
		for slot >= 0 {
			next := w.spatial.buildingNext[slot]
			w.spatial.buildingChunk[slot] = chunk
			w.spatial.buildingNext[slot] = next
			previous = slot
			slot = next
		}
		_ = previous
	}
	for chunk in 0 ..< len(w.spatial.decorationHead) {
		slot := w.spatial.decorationHead[chunk]
		previous := -1
		for slot >= 0 {
			next := w.spatial.decorationNext[slot]
			w.spatial.decorationChunk[slot] = chunk
			w.spatial.decorationPrev[slot] = previous
			previous = slot
			slot = next
		}
	}
	for chunk in 0 ..< len(w.spatial.fireHead) {
		slot := w.spatial.fireHead[chunk]
		previous := -1
		for slot >= 0 {
			next := w.spatial.fireNext[slot]
			w.spatial.fireChunk[slot] = chunk
			w.spatial.firePrev[slot] = previous
			previous = slot
			slot = next
		}
	}
	return true
}

WorldDeserializeDiscard :: proc(w: ^World) {
	if w == nil do return
	for slot in 0 ..< UNIT_CAPACITY {
		if w.unitUsed[slot] do delete(w.units[slot].path)
		w.unitUsed[slot] = false
	}
	for slot in 0 ..< DECORATION_CAPACITY do w.decorationUsed[slot] = false
	WorldDeinit(w)
}

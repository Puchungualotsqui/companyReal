package main

import "core:fmt"
import "core:os"
import "core:time"

SAVE_DIR :: "saves"
SAVE_SLOT_COUNT :: 6
SAVE_MAGIC :: u32(0x43525356)
SAVE_VERSION :: u32(2)
SAVE_PATH_MAX :: 64

SaveControllerKind :: enum u8 {
	None,
	Human,
	AIBrain,
	LearnedBrain,
	NetworkAI,
}

SaveController :: struct {
	kind:  SaveControllerKind,
	brain: AIBrain, // AI timers and diplomacy state
}

SaveHeader :: struct {
	magic:          u32,
	version:        u32,
	snapshotBytes:  u64,
	seed:           u64,
	generationHash: u64,
	mapWidth:       u32,
	generationKind: WorldGenerationKind,
	kingdomCount:   u8,
	colorIndex:     u8,
	localKingdom:   i8,
	spectator:      bool,
	hosted:         bool,
	humanKingdoms:  bit_set[0..<KINGDOMS_CAPACITY],
	dayNumber:      i32,
	simulationTick: u64,
	savedUnix:      i64,
	controllers:    [KINGDOMS_CAPACITY]SaveController,
	seatNames:      [KINGDOMS_CAPACITY]PlayerName,
	seatNameLens:   [KINGDOMS_CAPACITY]u8,
}

SaveSlotPath :: proc(slot: int, buffer: []u8) -> string {
	return fmt.bprintf(buffer, "%s/slot%d.crs", SAVE_DIR, slot+1)
}

SaveEnsureDirectory :: proc() {
	if !os.exists(SAVE_DIR) do _ = os.make_directory(SAVE_DIR)
}

SaveSlotWrite :: proc(
	w: ^World,
	colorIndex, slot: int,
	seatNames: [KINGDOMS_CAPACITY]PlayerName,
	seatNameLens: [KINGDOMS_CAPACITY]u8,
) -> bool {
	if w == nil || slot < 0 || slot >= SAVE_SLOT_COUNT do return false
	snapshot: [dynamic]u8
	defer delete(snapshot)
	if !WorldSerialize(w, &snapshot) do return false

	kingdomCount := 0
	for kingdom in 0..<KINGDOMS_CAPACITY {
		if w.kingdomUsed[kingdom] do kingdomCount += 1
	}
	header := SaveHeader {
		magic          = SAVE_MAGIC,
		version        = SAVE_VERSION,
		snapshotBytes  = u64(len(snapshot)),
		seed           = w.seed,
		generationHash = w.generationHash,
		mapWidth       = u32(w.maxX),
		generationKind = w.generationKind,
		kingdomCount   = u8(kingdomCount),
		colorIndex     = u8(clamp(colorIndex, 0, 255)),
		localKingdom   = i8(w.playerKingdom),
		spectator      = w.playerKingdom < 0,
		hosted         = w.networkActive && w.networkHost,
		humanKingdoms  = w.humanKingdoms,
		dayNumber      = i32(w.dayNumber),
		simulationTick = w.simulationTick,
		savedUnix      = time.to_unix_seconds(time.now()),
		seatNames      = seatNames,
		seatNameLens   = seatNameLens,
	}
	for kingdom in 0..<KINGDOMS_CAPACITY {
		switch &controller in w.controllers[kingdom] {
		case Human:
			header.controllers[kingdom].kind = .Human
		case AIBrain:
			header.controllers[kingdom].kind = .AIBrain
			header.controllers[kingdom].brain = controller
		case LearnedBrain:
			header.controllers[kingdom].kind = .LearnedBrain
			header.controllers[kingdom].brain = controller.brain
		case NetworkAI:
			header.controllers[kingdom].kind = .NetworkAI
		}
	}

	SaveEnsureDirectory()
	pathBuffer: [SAVE_PATH_MAX]u8
	path := SaveSlotPath(slot, pathBuffer[:])
	file, openErr := os.open(path, {.Write, .Create, .Trunc})
	if openErr != nil do return false
	defer os.close(file)
	headerBytes := (cast([^]u8)rawptr(&header))[:size_of(SaveHeader)]
	if _, writeErr := os.write(file, headerBytes); writeErr != nil do return false
	if len(snapshot) > 0 {
		if _, writeErr := os.write(file, snapshot[:]); writeErr != nil do return false
	}
	return true
}

SaveSlotReadHeader :: proc(slot: int) -> (header: SaveHeader, ok: bool) {
	if slot < 0 || slot >= SAVE_SLOT_COUNT do return
	pathBuffer: [SAVE_PATH_MAX]u8
	path := SaveSlotPath(slot, pathBuffer[:])
	file, openErr := os.open(path)
	if openErr != nil do return
	defer os.close(file)
	headerBytes := (cast([^]u8)rawptr(&header))[:size_of(SaveHeader)]
	count, readErr := os.read(file, headerBytes)
	if (readErr != nil && readErr != .EOF) || count != size_of(SaveHeader) do return {}, false
	if header.magic != SAVE_MAGIC || header.version != SAVE_VERSION do return {}, false
	return header, true
}

SaveSlotLoad :: proc(slot: int) -> (world: ^World, header: SaveHeader, ok: bool) {
	if slot < 0 || slot >= SAVE_SLOT_COUNT do return
	pathBuffer: [SAVE_PATH_MAX]u8
	path := SaveSlotPath(slot, pathBuffer[:])
	data, readErr := os.read_entire_file(path, context.allocator)
	if readErr != nil do return
	defer delete(data)
	if len(data) <= size_of(SaveHeader) do return nil, {}, false
	copy((cast([^]u8)rawptr(&header))[:size_of(SaveHeader)], data[:size_of(SaveHeader)])
	if header.magic != SAVE_MAGIC || header.version != SAVE_VERSION do return nil, {}, false
	if header.snapshotBytes != u64(len(data)-size_of(SaveHeader)) do return nil, {}, false
	world = new(World)
	if !WorldDeserialize(world, data[size_of(SaveHeader):]) {
		WorldDeserializeDiscard(world)
		free(world)
		world = nil
		return nil, {}, false
	}
	return world, header, true
}

SaveSlotExists :: proc(slot: int) -> bool {
	if slot < 0 || slot >= SAVE_SLOT_COUNT do return false
	pathBuffer: [SAVE_PATH_MAX]u8
	return os.exists(SaveSlotPath(slot, pathBuffer[:]))
}

SaveSlotDelete :: proc(slot: int) -> bool {
	if slot < 0 || slot >= SAVE_SLOT_COUNT do return false
	pathBuffer: [SAVE_PATH_MAX]u8
	return os.remove(SaveSlotPath(slot, pathBuffer[:])) == nil
}

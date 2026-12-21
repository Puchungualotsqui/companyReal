package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"

SAVE_DIR :: "saves"
SAVE_SLOT_COUNT :: 6
SAVE_MAGIC :: u32(0x43525356)
SAVE_VERSION :: u32(2)
SAVE_PATH_MAX :: 64
SAVE_AUTOSAVE_PREFIX :: "autosave_"
SAVE_AUTOSAVE_SUFFIX :: ".crs"
SAVE_AUTOSAVE_LIST_MAX :: 5
// Seconds of real time between automatic per-seed saves while a match runs.
SAVE_AUTOSAVE_INTERVAL_SECONDS :: 120.0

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

SaveAutosaveEntry :: struct {
	header: SaveHeader,
	seed:   u64,
}

SaveSlotPath :: proc(slot: int, buffer: []u8) -> string {
	return fmt.bprintf(buffer, "%s/slot%d.crs", SAVE_DIR, slot+1)
}

SaveAutosavePath :: proc(seed: u64, buffer: []u8) -> string {
	return fmt.bprintf(buffer, "%s/autosave_%d.crs", SAVE_DIR, seed)
}

SaveEnsureDirectory :: proc() {
	if !os.exists(SAVE_DIR) do _ = os.make_directory(SAVE_DIR)
}

// A networked save is either the host's own save or a client save. Client
// worlds apply every command the host broadcasts (including AI commands, which
// the host queues as .Human entries), so their command log is complete and a
// resync replay must not run AI controllers on top of it. A local singleplayer
// save keeps only .Human entries after AI trimming; hosting one repeats the AI
// decision history instead. NetworkAI seats only exist in a client world, so
// their presence marks a networked client save.
SaveHeaderNetworked :: proc(header: SaveHeader) -> bool {
	if header.hosted do return true
	for kingdom in 0..<KINGDOMS_CAPACITY {
		if header.controllers[kingdom].kind == .NetworkAI do return true
	}
	return false
}

SaveBuildHeader :: proc(
	w: ^World,
	colorIndex: int,
	seatNames: [KINGDOMS_CAPACITY]PlayerName,
	seatNameLens: [KINGDOMS_CAPACITY]u8,
	snapshotBytes: int,
) -> SaveHeader {
	kingdomCount := 0
	for kingdom in 0..<KINGDOMS_CAPACITY {
		if w.kingdomUsed[kingdom] do kingdomCount += 1
	}
	header := SaveHeader {
		magic          = SAVE_MAGIC,
		version        = SAVE_VERSION,
		snapshotBytes  = u64(snapshotBytes),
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
	return header
}

// Writes to a temporary file first so an interrupted save cannot destroy the
// previous copy.
SaveWritePath :: proc(
	w: ^World,
	colorIndex: int,
	path: string,
	seatNames: [KINGDOMS_CAPACITY]PlayerName,
	seatNameLens: [KINGDOMS_CAPACITY]u8,
) -> bool {
	snapshot: [dynamic]u8
	defer delete(snapshot)
	if !WorldSerialize(w, &snapshot) do return false
	header := SaveBuildHeader(w, colorIndex, seatNames, seatNameLens, len(snapshot))

	SaveEnsureDirectory()
	tempPathBuffer: [SAVE_PATH_MAX]u8
	tempPath := fmt.bprintf(tempPathBuffer[:], "%s.tmp", path)
	file, openErr := os.open(tempPath, {.Write, .Create, .Trunc})
	if openErr != nil do return false
	headerBytes := (cast([^]u8)rawptr(&header))[:size_of(SaveHeader)]
	writeErr: os.Error
	if len(headerBytes) > 0 {
		_, writeErr = os.write(file, headerBytes)
	}
	if writeErr == nil && len(snapshot) > 0 {
		_, writeErr = os.write(file, snapshot[:])
	}
	closeErr := os.close(file)
	if writeErr != nil || closeErr != nil {
		_ = os.remove(tempPath)
		return false
	}
	if os.rename(tempPath, path) != nil {
		_ = os.remove(tempPath)
		return false
	}
	return true
}

SaveSlotWrite :: proc(
	w: ^World,
	colorIndex, slot: int,
	seatNames: [KINGDOMS_CAPACITY]PlayerName,
	seatNameLens: [KINGDOMS_CAPACITY]u8,
) -> bool {
	if w == nil || slot < 0 || slot >= SAVE_SLOT_COUNT do return false
	pathBuffer: [SAVE_PATH_MAX]u8
	path := SaveSlotPath(slot, pathBuffer[:])
	return SaveWritePath(w, colorIndex, path, seatNames, seatNameLens)
}

SaveAutosaveWrite :: proc(
	w: ^World,
	colorIndex: int,
	seatNames: [KINGDOMS_CAPACITY]PlayerName,
	seatNameLens: [KINGDOMS_CAPACITY]u8,
) -> bool {
	if w == nil do return false
	pathBuffer: [SAVE_PATH_MAX]u8
	path := SaveAutosavePath(w.seed, pathBuffer[:])
	return SaveWritePath(w, colorIndex, path, seatNames, seatNameLens)
}

SaveReadHeaderPath :: proc(path: string) -> (header: SaveHeader, ok: bool) {
	file, openErr := os.open(path)
	if openErr != nil do return
	defer os.close(file)
	headerBytes := (cast([^]u8)rawptr(&header))[:size_of(SaveHeader)]
	count, readErr := os.read(file, headerBytes)
	if (readErr != nil && readErr != .EOF) || count != size_of(SaveHeader) do return {}, false
	if header.magic != SAVE_MAGIC || header.version != SAVE_VERSION do return {}, false
	return header, true
}

SaveSlotReadHeader :: proc(slot: int) -> (header: SaveHeader, ok: bool) {
	if slot < 0 || slot >= SAVE_SLOT_COUNT do return
	pathBuffer: [SAVE_PATH_MAX]u8
	path := SaveSlotPath(slot, pathBuffer[:])
	return SaveReadHeaderPath(path)
}

SaveAutosaveReadHeader :: proc(seed: u64) -> (header: SaveHeader, ok: bool) {
	pathBuffer: [SAVE_PATH_MAX]u8
	path := SaveAutosavePath(seed, pathBuffer[:])
	return SaveReadHeaderPath(path)
}

SaveLoadPath :: proc(path: string) -> (world: ^World, header: SaveHeader, ok: bool) {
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

SaveSlotLoad :: proc(slot: int) -> (world: ^World, header: SaveHeader, ok: bool) {
	if slot < 0 || slot >= SAVE_SLOT_COUNT do return
	pathBuffer: [SAVE_PATH_MAX]u8
	path := SaveSlotPath(slot, pathBuffer[:])
	return SaveLoadPath(path)
}

SaveAutosaveLoad :: proc(seed: u64) -> (world: ^World, header: SaveHeader, ok: bool) {
	pathBuffer: [SAVE_PATH_MAX]u8
	path := SaveAutosavePath(seed, pathBuffer[:])
	return SaveLoadPath(path)
}

SaveSlotExists :: proc(slot: int) -> bool {
	if slot < 0 || slot >= SAVE_SLOT_COUNT do return false
	pathBuffer: [SAVE_PATH_MAX]u8
	return os.exists(SaveSlotPath(slot, pathBuffer[:]))
}

SaveAutosaveExists :: proc(seed: u64) -> bool {
	pathBuffer: [SAVE_PATH_MAX]u8
	return os.exists(SaveAutosavePath(seed, pathBuffer[:]))
}

SaveSlotDelete :: proc(slot: int) -> bool {
	if slot < 0 || slot >= SAVE_SLOT_COUNT do return false
	pathBuffer: [SAVE_PATH_MAX]u8
	return os.remove(SaveSlotPath(slot, pathBuffer[:])) == nil
}

SaveAutosaveDelete :: proc(seed: u64) -> bool {
	pathBuffer: [SAVE_PATH_MAX]u8
	return os.remove(SaveAutosavePath(seed, pathBuffer[:])) == nil
}

// Collects the newest per-seed autosaves, most recent first.
SaveAutosaveList :: proc(out: []SaveAutosaveEntry) -> int {
	if len(out) == 0 do return 0
	infos, dirErr := os.read_all_directory_by_path(SAVE_DIR, context.allocator)
	if dirErr != nil do return 0
	defer os.file_info_slice_delete(infos, context.allocator)
	count := 0
	for info in infos {
		if info.type != .Regular do continue
		if !strings.has_prefix(info.name, SAVE_AUTOSAVE_PREFIX) do continue
		if !strings.has_suffix(info.name, SAVE_AUTOSAVE_SUFFIX) do continue
		header, ok := SaveReadHeaderPath(info.fullpath)
		if !ok do continue
		entry := SaveAutosaveEntry{header = header, seed = header.seed}
		slot := count
		for index in 0..<count {
			if header.savedUnix > out[index].header.savedUnix {
				slot = index
				break
			}
		}
		if slot >= len(out) do continue
		if count < len(out) do count += 1
		for index := count-1; index > slot; index -= 1 {
			out[index] = out[index-1]
		}
		out[slot] = entry
	}
	return count
}

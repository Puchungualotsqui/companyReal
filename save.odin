package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"

SAVE_DIR :: "saves"
SAVE_SLOT_COUNT :: 6
SAVE_MAGIC :: u32(0x43525356)
SAVE_VERSION :: u32(3)
SAVE_MIN_SUPPORTED_VERSION :: u32(1)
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

SaveStatus :: enum {
	Ok,
	NotFound,
	ReadError,
	Corrupt,
	TooNew,
	UnsupportedVersion,
	IncompatibleSnapshot,
}

SaveHeaderPrefix :: struct {
	magic:   u32,
	version: u32,
}

// Legacy v1 header, before seat names were added.
SaveHeaderV1 :: struct {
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
}

// Legacy v2 header, with seat names but without snapshot metadata.
SaveHeaderV2 :: struct {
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

SaveSnapshotInfo :: struct {
	magic:         u32,
	formatVersion: u32,
	stateVersion:  u32,
}

SaveHeader :: struct {
	magic:                 u32,
	version:               u32,
	headerBytes:           u32,
	snapshotFormatVersion: u32,
	snapshotStateVersion:  u32,
	reserved:              u32,
	snapshotBytes:         u64,
	seed:                  u64,
	generationHash:        u64,
	mapWidth:              u32,
	generationKind:        WorldGenerationKind,
	kingdomCount:          u8,
	colorIndex:            u8,
	localKingdom:          i8,
	spectator:             bool,
	hosted:                bool,
	humanKingdoms:         bit_set[0..<KINGDOMS_CAPACITY],
	dayNumber:             i32,
	simulationTick:        u64,
	savedUnix:             i64,
	controllers:           [KINGDOMS_CAPACITY]SaveController,
	seatNames:             [KINGDOMS_CAPACITY]PlayerName,
	seatNameLens:          [KINGDOMS_CAPACITY]u8,
}

SaveAutosaveEntry :: struct {
	header: SaveHeader,
	seed:   u64,
}

SaveStatusMessage :: proc(status: SaveStatus) -> string {
	switch status {
	case .Ok:
		return ""
	case .NotFound, .ReadError:
		return "Could not load that save."
	case .Corrupt:
		return "That save file is damaged."
	case .TooNew:
		return "That save was made by a newer version of the game."
	case .UnsupportedVersion:
		return "That save is from an older, unsupported version."
	case .IncompatibleSnapshot:
		return "That save is from an incompatible version."
	}
	return "Could not load that save."
}

SaveHeaderFromV1 :: proc(old: SaveHeaderV1) -> SaveHeader {
	return SaveHeader {
		magic = old.magic,
		version = old.version,
		headerBytes = u32(size_of(SaveHeaderV1)),
		snapshotBytes = old.snapshotBytes,
		seed = old.seed,
		generationHash = old.generationHash,
		mapWidth = old.mapWidth,
		generationKind = old.generationKind,
		kingdomCount = old.kingdomCount,
		colorIndex = old.colorIndex,
		localKingdom = old.localKingdom,
		spectator = old.spectator,
		hosted = old.hosted,
		humanKingdoms = old.humanKingdoms,
		dayNumber = old.dayNumber,
		simulationTick = old.simulationTick,
		savedUnix = old.savedUnix,
		controllers = old.controllers,
	}
}

SaveHeaderFromV2 :: proc(old: SaveHeaderV2) -> SaveHeader {
	return SaveHeader {
		magic = old.magic,
		version = old.version,
		headerBytes = u32(size_of(SaveHeaderV2)),
		snapshotBytes = old.snapshotBytes,
		seed = old.seed,
		generationHash = old.generationHash,
		mapWidth = old.mapWidth,
		generationKind = old.generationKind,
		kingdomCount = old.kingdomCount,
		colorIndex = old.colorIndex,
		localKingdom = old.localKingdom,
		spectator = old.spectator,
		hosted = old.hosted,
		humanKingdoms = old.humanKingdoms,
		dayNumber = old.dayNumber,
		simulationTick = old.simulationTick,
		savedUnix = old.savedUnix,
		controllers = old.controllers,
		seatNames = old.seatNames,
		seatNameLens = old.seatNameLens,
	}
}

SaveDecodeHeaderBytes :: proc(data: []u8) -> (
	header: SaveHeader,
	headerSize: int,
	version: u32,
	status: SaveStatus,
) {
	if len(data) < size_of(SaveHeaderPrefix) do return {}, 0, 0, .Corrupt
	prefix: SaveHeaderPrefix
	copy(
		(cast([^]u8)rawptr(&prefix))[:size_of(SaveHeaderPrefix)],
		data[:size_of(SaveHeaderPrefix)],
	)
	if prefix.magic != SAVE_MAGIC do return {}, 0, 0, .Corrupt
	if prefix.version < SAVE_MIN_SUPPORTED_VERSION do return {}, 0, 0, .UnsupportedVersion
	if prefix.version > SAVE_VERSION do return {}, 0, prefix.version, .TooNew
	switch prefix.version {
	case 1:
		if len(data) < size_of(SaveHeaderV1) do return {}, 0, prefix.version, .Corrupt
		old: SaveHeaderV1
		copy((cast([^]u8)rawptr(&old))[:size_of(SaveHeaderV1)], data[:size_of(SaveHeaderV1)])
		if old.magic != SAVE_MAGIC || old.version != prefix.version {
			return {}, 0, prefix.version, .Corrupt
		}
		return SaveHeaderFromV1(old), size_of(SaveHeaderV1), prefix.version, .Ok
	case 2:
		if len(data) < size_of(SaveHeaderV2) do return {}, 0, prefix.version, .Corrupt
		old: SaveHeaderV2
		copy((cast([^]u8)rawptr(&old))[:size_of(SaveHeaderV2)], data[:size_of(SaveHeaderV2)])
		if old.magic != SAVE_MAGIC || old.version != prefix.version {
			return {}, 0, prefix.version, .Corrupt
		}
		return SaveHeaderFromV2(old), size_of(SaveHeaderV2), prefix.version, .Ok
	case 3:
		if len(data) < size_of(SaveHeader) do return {}, 0, prefix.version, .Corrupt
		current: SaveHeader
		copy(
			(cast([^]u8)rawptr(&current))[:size_of(SaveHeader)],
			data[:size_of(SaveHeader)],
		)
		if current.magic != SAVE_MAGIC || current.version != prefix.version ||
			current.headerBytes != u32(size_of(SaveHeader)) {
			return {}, 0, prefix.version, .Corrupt
		}
		return current, size_of(SaveHeader), prefix.version, .Ok
	case:
		return {}, 0, prefix.version, .UnsupportedVersion
	}
}

SaveDecodeSnapshotInfo :: proc(data: []u8) -> (info: SaveSnapshotInfo, ok: bool) {
	if len(data) < size_of(SaveSnapshotInfo) do return {}, false
	copy(
		(cast([^]u8)rawptr(&info))[:size_of(SaveSnapshotInfo)],
		data[:size_of(SaveSnapshotInfo)],
	)
	return info, true
}

SaveSnapshotCompatible :: proc(info: SaveSnapshotInfo) -> bool {
	if info.magic != SNAPSHOT_MAGIC do return false
	if info.formatVersion != SNAPSHOT_FORMAT_VERSION do return false
	if info.stateVersion < SNAPSHOT_MIN_STATE_VERSION do return false
	if info.stateVersion > WORLD_STATE_VERSION do return false
	return true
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
		magic                 = SAVE_MAGIC,
		version               = SAVE_VERSION,
		headerBytes           = u32(size_of(SaveHeader)),
		snapshotFormatVersion = SNAPSHOT_FORMAT_VERSION,
		snapshotStateVersion  = WORLD_STATE_VERSION,
		snapshotBytes         = u64(snapshotBytes),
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

SaveReadHeaderPathDetailed :: proc(path: string) -> (SaveHeader, SaveStatus) {
	file, openErr := os.open(path)
	if openErr != nil do return {}, .NotFound
	defer os.close(file)
	buffer: [size_of(SaveHeader)+size_of(SaveSnapshotInfo)]u8
	count := 0
	for count < len(buffer) {
		n, readErr := os.read(file, buffer[count:])
		if readErr != nil && readErr != .EOF do return {}, .ReadError
		if n <= 0 do break
		count += n
	}
	header, headerSize, version, headerStatus := SaveDecodeHeaderBytes(buffer[:count])
	if headerStatus != .Ok do return {}, headerStatus
	if count < headerSize+size_of(SaveSnapshotInfo) do return {}, .Corrupt
	info, infoOk := SaveDecodeSnapshotInfo(
		buffer[headerSize:headerSize+size_of(SaveSnapshotInfo)],
	)
	if !infoOk do return {}, .Corrupt
	if version >= 3 {
		if header.snapshotFormatVersion != info.formatVersion ||
			header.snapshotStateVersion != info.stateVersion {
			return {}, .Corrupt
		}
	} else {
		header.snapshotFormatVersion = info.formatVersion
		header.snapshotStateVersion = info.stateVersion
	}
	if !SaveSnapshotCompatible(info) do return {}, .IncompatibleSnapshot
	return header, .Ok
}

SaveReadHeaderPath :: proc(path: string) -> (SaveHeader, bool) {
	header, status := SaveReadHeaderPathDetailed(path)
	return header, status == .Ok
}

SaveSlotReadHeaderDetailed :: proc(slot: int) -> (SaveHeader, SaveStatus) {
	if slot < 0 || slot >= SAVE_SLOT_COUNT do return {}, .NotFound
	pathBuffer: [SAVE_PATH_MAX]u8
	path := SaveSlotPath(slot, pathBuffer[:])
	return SaveReadHeaderPathDetailed(path)
}

SaveSlotReadHeader :: proc(slot: int) -> (SaveHeader, bool) {
	header, status := SaveSlotReadHeaderDetailed(slot)
	return header, status == .Ok
}

SaveAutosaveReadHeader :: proc(seed: u64) -> (SaveHeader, bool) {
	pathBuffer: [SAVE_PATH_MAX]u8
	path := SaveAutosavePath(seed, pathBuffer[:])
	return SaveReadHeaderPath(path)
}

SaveLoadPathDetailed :: proc(path: string) -> (^World, SaveHeader, SaveStatus) {
	data, readErr := os.read_entire_file(path, context.allocator)
	if readErr != nil do return nil, {}, .NotFound
	defer delete(data)
	header, headerSize, version, headerStatus := SaveDecodeHeaderBytes(data)
	if headerStatus != .Ok do return nil, {}, headerStatus
	if len(data) < headerSize+size_of(SaveSnapshotInfo) do return nil, {}, .Corrupt
	info, infoOk := SaveDecodeSnapshotInfo(data[headerSize:headerSize+size_of(SaveSnapshotInfo)])
	if !infoOk do return nil, {}, .Corrupt
	if version >= 3 {
		if header.snapshotFormatVersion != info.formatVersion ||
			header.snapshotStateVersion != info.stateVersion {
			return nil, {}, .Corrupt
		}
	} else {
		header.snapshotFormatVersion = info.formatVersion
		header.snapshotStateVersion = info.stateVersion
	}
	if !SaveSnapshotCompatible(info) do return nil, {}, .IncompatibleSnapshot
	if header.snapshotBytes != u64(len(data)-headerSize) do return nil, {}, .Corrupt
	world := new(World)
	if !WorldDeserialize(world, data[headerSize:]) {
		WorldDeserializeDiscard(world)
		free(world)
		world = nil
		return nil, {}, .Corrupt
	}
	return world, header, .Ok
}

SaveLoadPath :: proc(path: string) -> (^World, SaveHeader, bool) {
	world, header, status := SaveLoadPathDetailed(path)
	return world, header, status == .Ok
}

SaveSlotLoadDetailed :: proc(slot: int) -> (^World, SaveHeader, SaveStatus) {
	if slot < 0 || slot >= SAVE_SLOT_COUNT do return nil, {}, .NotFound
	pathBuffer: [SAVE_PATH_MAX]u8
	path := SaveSlotPath(slot, pathBuffer[:])
	return SaveLoadPathDetailed(path)
}

SaveSlotLoad :: proc(slot: int) -> (^World, SaveHeader, bool) {
	world, header, status := SaveSlotLoadDetailed(slot)
	return world, header, status == .Ok
}

SaveAutosaveLoadDetailed :: proc(seed: u64) -> (^World, SaveHeader, SaveStatus) {
	pathBuffer: [SAVE_PATH_MAX]u8
	path := SaveAutosavePath(seed, pathBuffer[:])
	return SaveLoadPathDetailed(path)
}

SaveAutosaveLoad :: proc(seed: u64) -> (^World, SaveHeader, bool) {
	world, header, status := SaveAutosaveLoadDetailed(seed)
	return world, header, status == .Ok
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

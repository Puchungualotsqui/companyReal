package main

import rl "vendor:raylib"
import "core:fmt"
import "core:sync"
import "core:thread"
import "core:time"
import wsserver "wsServer"

GAME_ICON_PNG :: #load("assets/icons/game_icon_64.png")

ApplyWindowIcon :: proc() {
	if len(GAME_ICON_PNG) == 0 do return
	image := rl.LoadImageFromMemory(".png", raw_data(GAME_ICON_PNG), i32(len(GAME_ICON_PNG)))
	if image.data == nil do return
	defer rl.UnloadImage(image)
	rl.ImageFormat(&image, .UNCOMPRESSED_R8G8B8A8)
	rl.SetWindowIcon(image)
}

AppState :: enum {
	LanguageSelect,
	MainMenu,
	Singleplayer,
	Multiplayer,
	Achievements,
	HostGame,
	NewGame,
	LoadGame,
	JoinGame,
	Options,
	OptionsGraphics,
	OptionsAudio,
	OptionsControls,
	OptionsGameplay,
	OptionsLanguage,
	HostStarting,
	HostLobby,
	Connecting,
	Playing,
}

AppOverlay :: enum {
	None,
	Result,
	Pause,
	SpectatorPause,
	ConnectionLost,
	SaveSlots,
	MatchMenu,
}

GameResult :: enum {
	None,
	Victory,
	Defeat,
	OtherWinner,
}

AIPlayer :: struct {}
LocalPlayer :: struct {}

when MULTIPLAYER {
	RemotePlayer :: struct {}

	PlayerSlot :: union {
		AIPlayer,
		RemotePlayer,
		LocalPlayer,
	}
} else {
	PlayerSlot :: union {
		AIPlayer,
		LocalPlayer,
	}
}

NewGameConfig :: struct {
	playerCount:    int,
	slots:          [KINGDOMS_CAPACITY]PlayerSlot,
	colorIndex:     int,
	spectator:      bool,
	mapSizeIndex:   int,
	generationKind: WorldGenerationKind,
	seed:           u64,
}

AppMapSize :: struct {
	label: cstring,
	tiles: int,
}

when DEMO {
	APP_MAP_SIZES := [DEMO_MAP_SIZE_COUNT]AppMapSize {
		{"SMALL", 512},
		{"STANDARD", 768},
	}
	APP_MAX_PLAYERS :: DEMO_MAX_PLAYERS
	APP_DEFAULT_PLAYERS :: DEMO_MAX_PLAYERS
	APP_DEFAULT_MAP_SIZE_INDEX :: 1
} else {
	APP_MAP_SIZES := [3]AppMapSize {
		{"SMALL", 512},
		{"STANDARD", 768},
		{"LARGE", 1024},
	}
	APP_MAX_PLAYERS :: 4
	APP_DEFAULT_PLAYERS :: 3
	APP_DEFAULT_MAP_SIZE_INDEX :: 2
}

when MULTIPLAYER {
	RESYNC_JOB_BUDGET_NS :: u64(6_000_000)
	RESYNC_JOB_PROGRESS_NS :: u64(1_000_000_000)
	RESYNC_WORKER_SLOT :: PARALLEL_MAX_THREADS-1

	ResyncJobKind :: enum {
		None,
		Full,
		Incremental,
	}

	ResyncJobStage :: enum {
		None,
		Initializing,
		Replaying,
		Hashing,
	}

	ResyncJob :: struct {
		active:             bool,
		kind:               ResyncJobKind,
		stage:              ResyncJobStage,
		world:              ^World, // New world for Full, existing world for Incremental
		target:             u64,
		expectedHash:       u64,
		tick:               u64,
		entryIndex:         int,
		baseTick:           u64,
		progressNs:         u64,
		config:             SessionConfig,
		localKingdom:       int,
		localCommandOrigin: [KINGDOMS_CAPACITY]u32,
		replaySwitched:     bool,
		workerThread:       ^thread.Thread,
		workerMutex:        sync.Mutex,
		workerDone:         bool,
		workerOk:           bool,
		workerHash:         u64,
		snapshotTick:       u64,
		snapshot:           []u8,
	}

	ResyncStepResult :: enum {
		Idle,
		Running,
		Completed,
		RetryFull,
		Failed,
	}
} else {
	ResyncJob :: struct {}
}

App :: struct {
	state:           AppState,
	overlay:         AppOverlay,
	result:          GameResult,
	resultHandled:   bool,
	quitRequested:   bool,
	config:                     NewGameConfig,
	options:                    Options,
	achievements:               AchievementState,
	achievementToast:           AchievementToast,
	achievementCommandSequence: u32,
	matchTownLost:              bool,
	achievementCataclysmArmed:  bool,
	hints:                      HintsState,
	menu:                       MenuState,
	attract:         AttractMode,
	hostSetup:       bool,
	hostLoad:        bool,
	lobbyDragPeer:   int,
	lobbySeatPeer:   int,
	saveSlots:       [SAVE_SLOT_COUNT]SaveHeader,
	saveSlotValid:   [SAVE_SLOT_COUNT]bool,
	saveSlotStatus:  [SAVE_SLOT_COUNT]SaveStatus,
	autosaves:       [SAVE_AUTOSAVE_LIST_MAX]SaveAutosaveEntry,
	autosaveCount:   int,
	autosaveTimer:   f32,
	displayName:     string,
	joinSpectator:   bool,
	world:           ^World,
	view:            WorldView,
	hasGame:         bool,
	crazyWorld:      bool,
	menuTime:        f32,
	net:              Network,
	statusMessage:    [160]u8,
	statusLen:        int,
	masterUrl:        string,
	relayUrl:         string,
	advertiseAddress: string,
	tlsCaCertPath:    string,
	matchId:          i64,
	matchReported:    bool,
	hostKey:          [wsserver.RELAY_TOKEN_BYTES]u8,
	hostKeyLen:       int,
	lobbies:          [REST_MAX_LOBBIES]RestLobby,
	lobbyCount:       int,
	noticeMessage:    [160]u8,
	noticeLen:        int,
	noticeUntil:      f32,
	wasDesynced:      bool,
	restWorker:        ^RestWorker,
	startRequested:    bool,
	startRetryAt:      f32,
	lobbyFetchPending: bool,
	lobbyFetchQuiet:   bool,
	lobbyRefreshAt:    f32,
	resyncJob:         ResyncJob,
	snapshots:         SnapshotRing,
}

AppInit :: proc() -> App {
	options := OptionsLoad()
	selected := OptionsLanguageCode(&options)
	LocInit(selected)
	if len(selected) > 0 && LocFind(selected) < 0 {
		OptionsSetLanguage(&options, LocActiveCode())
		OptionsSave(options)
	}
	state := AppState.MainMenu
	if len(selected) == 0 do state = .LanguageSelect
	OptionsApplyGraphics(options)
	AudioInit(options)
	SteamInit()
	app := App{
		state = state,
		options = options,
		hints = HintsLoad(),
		config = NewGameConfig{
			playerCount = APP_DEFAULT_PLAYERS,
			colorIndex = 0,
			mapSizeIndex = APP_DEFAULT_MAP_SIZE_INDEX,
			generationKind = .Continents,
			seed = AppNewSeed(),
		},
	}
	for index in 0 ..< KINGDOMS_CAPACITY {
		app.config.slots[index] = AIPlayer{}
	}
	app.config.slots[0] = LocalPlayer{}
	app.lobbyDragPeer = -1
	app.lobbySeatPeer = -1
	app.achievements = AchievementsLoad()
	if SteamAchievementsMerge(&app.achievements) do _ = AchievementsSave(app.achievements)
	AchievementIconsLoad()
	when MULTIPLAYER {
		app.masterUrl, app.relayUrl, app.advertiseAddress, app.tlsCaCertPath, app.displayName, app.joinSpectator = RestConfigFromArgs()
		if app.displayName == "Player" {
			if persona := SteamPersonaName(); len(persona) > 0 {
				length := min(len(persona), PLAYER_NAME_MAX)
				app.displayName = persona[:length]
			}
		}
		TlsClientConfigure(app.tlsCaCertPath)
		app.restWorker = new(RestWorker)
		if !RestWorkerInit(app.restWorker) {
			free(app.restWorker)
			app.restWorker = nil
		}
		NetworkInit(&app.net)
		app.net.localNameLen = u8(len(app.displayName))
		copy(app.net.localName[:int(app.net.localNameLen)], app.displayName[:int(app.net.localNameLen)])
		app.net.localSteamId = SteamLocalSteamID()
		app.net.localSpectator = app.joinSpectator
	}
	if len(app.displayName) == 0 do app.displayName = "Player"
	if len(app.displayName) > PLAYER_NAME_MAX do app.displayName = app.displayName[:PLAYER_NAME_MAX]
	return app
}

AppSetStatus :: proc(app: ^App, message: string) {
	localized := LocString(message)
	length := min(len(localized), len(app.statusMessage))
	copy(app.statusMessage[:], localized[:length])
	app.statusLen = length
}

AppStatusString :: proc(app: ^App) -> string {
	return string(app.statusMessage[:app.statusLen])
}

AppSetNotice :: proc(app: ^App, message: string, duration: f32) {
	localized := LocString(message)
	length := min(len(localized), len(app.noticeMessage))
	copy(app.noticeMessage[:], localized[:length])
	app.noticeLen = length
	app.noticeUntil = app.menuTime+duration
}

AppNewSeed :: proc() -> u64 {
	now := time.to_unix_nanoseconds(time.now())
	salt := rl.GetRandomValue(0, max(i32))
	return u64(now) ~ (u64(salt) << 32)+0x9E3779B97F4A7C15
}

AppDeinit :: proc(app: ^App) {
	AttractRelease(&app.attract)
	AudioDeinit()
	AchievementIconsUnload()
	SteamDeinit()
	when MULTIPLAYER {
		if app.restWorker != nil {
			RestWorkerDeinit(app.restWorker)
			free(app.restWorker)
			app.restWorker = nil
		}
	}
	AppEndGame(app)
	when MULTIPLAYER {
		NetworkDeinit(&app.net)
	}
	if app.hints.dirty do HintsSave(&app.hints)
	WorldUIDeinit()
}

AppEndGame :: proc(app: ^App) {
	SteamClearLobbyConnect()
	when MULTIPLAYER {
		AppResyncJobCancel(app)
		SnapshotRingDeinit(&app.snapshots)
		NetworkStop(&app.net)
	}
	app.matchId = 0
	app.matchReported = false
	app.hostKey = {}
	app.hostKeyLen = 0
	app.lobbyCount = 0
	app.noticeLen = 0
	app.wasDesynced = false
	app.startRequested = false
	app.startRetryAt = 0
	app.autosaveTimer = 0
	if !app.hasGame do return
	WorldRendererDeinit(&app.view.renderer)
	if app.world != nil {
		WorldDeinit(app.world)
		free(app.world)
		app.world = nil
	}
	app.view = {}
	app.hasGame = false
	app.overlay = .None
}

AppLeaveMatch :: proc(app: ^App) {
	if app.world == nil do return
	when MULTIPLAYER {
		if app.net.role == .Host && app.matchId > 0 && !app.matchReported &&
			app.hostKeyLen == wsserver.RELAY_TOKEN_BYTES {
			app.matchReported = true
			_ = RestWorkerEnqueueReport(
				app.restWorker,
				app.masterUrl,
				app.matchId,
				app.hostKey[:app.hostKeyLen],
				-1,
				0,
			)
		}
	}
	AppEndGame(app)
	app.state = .MainMenu
	app.menu.focus = 0
	app.menu.pausePage = .Root
}

when MULTIPLAYER {
	AppWorldUsedMask :: proc(w: ^World) -> (mask, count: int) {
		if w == nil do return
		for kingdom in 0..<KINGDOMS_CAPACITY {
			if !w.kingdomUsed[kingdom] || kingdom >= APP_MAX_PLAYERS do continue
			mask |= 1 << uint(kingdom)
			count += 1
		}
		return
	}
}

AppCollectSeatNames :: proc(app: ^App) -> (
	names: [KINGDOMS_CAPACITY]PlayerName,
	lens: [KINGDOMS_CAPACITY]u8,
) {
	if app.world == nil do return
	local := app.world.playerKingdom
	if local >= 0 && local < KINGDOMS_CAPACITY {
		length := min(len(app.displayName), PLAYER_NAME_MAX)
		if length > 0 {
			copy(names[local][:length], app.displayName[:length])
			lens[local] = u8(length)
		}
	}
	when MULTIPLAYER {
		if app.world.networkActive && app.net.role == .Host {
			for peer in app.net.peers {
				if !peer.connected || !peer.assigned || peer.spectator do continue
				if peer.kingdom < 0 || peer.kingdom >= KINGDOMS_CAPACITY do continue
				names[peer.kingdom] = peer.name
				lens[peer.kingdom] = peer.nameLen
			}
		} else if app.world.networkActive {
			// Clients receive the roster instead of hosting the peer table.
			for index in 0..<app.net.rosterCount {
				entry := app.net.roster[index]
				if entry.kingdom < 0 || entry.kingdom >= KINGDOMS_CAPACITY do continue
				if entry.nameLen == 0 do continue
				names[entry.kingdom] = entry.name
				lens[entry.kingdom] = entry.nameLen
			}
		}
	}
	return
}

AppSyncSteamSeats :: proc(app: ^App) {
	w := app.world
	if w == nil do return
	w.playerSteamIDs = {}
	when MULTIPLAYER {
		if w.networkActive {
			if app.net.role == .Host {
				for peer in app.net.peers {
					if !peer.connected || !peer.assigned || peer.spectator do continue
					if peer.kingdom < 0 || peer.kingdom >= KINGDOMS_CAPACITY do continue
					if peer.steamId != 0 do w.playerSteamIDs[peer.kingdom] = peer.steamId
				}
			} else {
				for index in 0..<app.net.rosterCount {
					entry := app.net.roster[index]
					if entry.kingdom < 0 || entry.kingdom >= KINGDOMS_CAPACITY do continue
					if entry.steamId != 0 do w.playerSteamIDs[entry.kingdom] = entry.steamId
				}
			}
		}
	}
	local := w.playerKingdom
	if local >= 0 && local < KINGDOMS_CAPACITY {
		w.playerSteamIDs[local] = SteamLocalSteamID()
	}
}

AppStartGame :: proc(app: ^App) -> bool {
	if app.config.playerCount < 2 do return false
	AppEndGame(app)

	size := APP_MAP_SIZES[clamp(app.config.mapSizeIndex, 0, len(APP_MAP_SIZES)-1)].tiles
	if app.crazyWorld do size = CRAZY_WORLD_MAP_SIZE
	settings := WorldGenerationSettingsForKind(app.config.seed, size, app.config.generationKind)

	world := new(World)
	kingdomCount := clamp(app.config.playerCount, 2, APP_MAX_PLAYERS)
	remoteKingdoms := 0
	when MULTIPLAYER {
		for slot in 0 ..< kingdomCount {
			if _, isRemote := app.config.slots[slot].(RemotePlayer); isRemote {
				remoteKingdoms += 1
			}
		}
	}
	hostNetworked := remoteKingdoms > 0
	if hostNetworked && app.crazyWorld {
		free(world)
		return false
	}
	if !WorldInit(world, uint(size), uint(size), uint(kingdomCount), settings) {
		WorldDeinit(world)
		free(world)
		return false
	}
	if app.crazyWorld {
		WorldCrazyWorldPopulate(world)
	}

	spectator := app.config.spectator
	when DEMO {
		spectator = false
	}
	localKingdom := spectator ? -1 : 0
	// Remote seats are only filled once players join the host lobby.
	localMask: bit_set[0..<KINGDOMS_CAPACITY]
	if localKingdom >= 0 do localMask += {localKingdom}
	localColor := KINGDOM_COLOR_PALETTE[
		clamp(app.config.colorIndex, 0, len(KINGDOM_COLOR_PALETTE)-1)
	]
	AssignKingdomColors(localKingdom, localColor, &world.kingdomColors)
	// Non-human kingdoms get a random AI brain from the match seed.
	WorldConfigureGame(world, localMask, localKingdom, spectator)
	// The host owns every AI brain, including learned policies.
	WorldInstallLearnedBrains(world)
	FogUpdate(world)
	SessionLog(world)

	when MULTIPLAYER {
		if hostNetworked {
			if len(app.masterUrl) == 0 || len(app.relayUrl) == 0 {
				WorldDeinit(world)
				free(world)
				AppSetStatus(app, "Master and relay servers are required to host.")
				return false
			}
			humanMask, humanCount := AppWorldUsedMask(world)
			if app.restWorker == nil || !RestWorkerEnqueueRegister(
				app.restWorker,
				app.masterUrl,
				app.displayName,
				app.advertiseAddress,
				wsserver.RELAY_DEFAULT_PORT,
				app.config.seed,
				size,
				humanCount,
				humanMask,
				localKingdom >= 0,
			) {
				WorldDeinit(world)
				free(world)
				AppSetStatus(app, "Could not query the master server.")
				return false
			}
			world.networkActive = true
			world.networkHost = true
			world.networkTickAllowed = false
			app.world = world
			AchievementsResetMatch(app)
			app.view = WorldViewInit(world)
			HintsResetMatch(&app.hints)
			app.hasGame = true
			app.matchId = 0
			app.matchReported = false
			app.hostKey = {}
			app.hostKeyLen = 0
			app.state = .HostStarting
			app.overlay = .None
			app.result = .None
			app.resultHandled = false
			app.hostSetup = true
			app.hostLoad = false
			AppSetStatus(app, "Registering match with the master server...")
			AttractRelease(&app.attract)
			return true
		}
	}

	app.world = world
	AchievementsResetMatch(app)
	app.view = WorldViewInit(world)
	HintsResetMatch(&app.hints)
	app.hasGame = true
	app.state = .Playing
	app.overlay = .None
	app.result = .None
	app.resultHandled = false
	app.hostSetup = false
	app.hostLoad = false
	AttractRelease(&app.attract)
	return true
}

when MULTIPLAYER {
	AppStartNetworkClient :: proc(app: ^App) -> bool {
		config := app.net.clientConfig
		if config.protocolVersion != SESSION_PROTOCOL_VERSION do return false
		if config.width == 0 || config.width != config.height do return false
		size := int(config.width)
		settings := WorldGenerationSettingsForKind(config.seed, size, config.generationKind)
		if WorldGenerationHash(settings) != config.generationHash do return false
		kingdomCount := int(config.kingdomCount)
		if kingdomCount < 2 || kingdomCount > KINGDOMS_CAPACITY do return false
		spectator := config.spectator
		localKingdom := spectator ? -1 : int(config.localKingdom)
		if !spectator {
			if localKingdom < 0 || localKingdom >= KINGDOMS_CAPACITY do return false
			if !(localKingdom in config.humanKingdoms) do return false
		}

		SnapshotRingDeinit(&app.snapshots)
		world := new(World)
		if !WorldInit(world, uint(config.width), uint(config.height), uint(kingdomCount), settings) {
			WorldDeinit(world)
			free(world)
			return false
		}
		world.replayTick = config.replayTick
		world.replayHumans = config.replayHumans
		world.replayAI = config.replayAI
		world.kingdomColors = config.kingdomColors
		WorldConfigureRemoteGame(world, config.humanKingdoms, localKingdom, spectator)
		FogUpdate(world)
		world.networkActive = true
		world.networkHost = false
		world.networkTickAllowed = false

		app.world = world
		AchievementsResetMatch(app)
		app.view = WorldViewInit(world)
		HintsResetMatch(&app.hints)
		app.hasGame = true
		app.state = .Playing
		app.overlay = .None
		app.result = .None
		app.resultHandled = false
		app.autosaveTimer = 0
		app.net.clientPhase = .World
		AttractRelease(&app.attract)
		SessionLog(world)
		if config.replayTick > 0 {
			_ = NetworkClientSendReport(&app.net, world)
		}
		return true
	}

	AppQueueHeldCommands :: proc(app: ^App, afterTick: u64) {
		if app.world == nil do return
		for entry in app.net.heldCommands {
			if entry.tick <= afterTick || !entry.accepted || entry.source != .Human do continue
			_ = WorldQueueCommandScheduled(app.world, entry.kingdom, entry.command, entry.tick, entry.origin)
		}
		resize(&app.net.heldCommands, 0)
	}

	AppQueueResyncTail :: proc(app: ^App, log: []LoggedCommand, afterTick: u64) {
		if app.world == nil do return
		for entry in log {
			if entry.tick <= afterTick || !entry.accepted || entry.source != .Human do continue
			_ = WorldQueueCommandScheduled(app.world, entry.kingdom, entry.command, entry.tick, entry.origin)
		}
		AppQueueHeldCommands(app, afterTick)
	}

	AppCompleteHostResync :: proc(app: ^App, target: u64) {
		app.net.hostResyncActive = false
		app.net.hostResyncComplete = false
		app.net.hostResyncExpected = 0
		app.net.hostResyncTarget = 0
		app.net.hostResyncHash = 0
		app.net.hostResyncBase = 0
		app.net.resyncApplying = false
		resize(&app.net.hostResyncLog, 0)
		app.net.migrationHold = false
		app.net.holdSinceNs = 0
		app.net.hostTickSeen = false
		app.net.hostLastTickNs = 0
		app.net.clientTickSent = false
		app.net.lastClientTickSent = 0
		app.net.clientPhase = .World
		app.net.resyncRequested = false
		app.net.resyncTick = 0
		app.net.resyncHash = 0
		app.net.resyncAwaitingHost = false
		app.net.hostHashes = {}
		app.net.localHashes = {}
		app.net.lastHashTick = 0
		if app.world != nil do app.world.desyncDetected = false
		app.wasDesynced = false
		_ = NetworkClientSendResyncDone(&app.net, target)
		SnapshotRingDeinit(&app.snapshots)
		AppSetNotice(app, "State resynchronized.", 4.0)
	}

	ResyncWorkerCompleted :: proc(job: ^ResyncJob) -> bool {
		sync.lock(&job.workerMutex)
		done := job.workerDone
		sync.unlock(&job.workerMutex)
		return done
	}

	ResyncWorkerJoin :: proc(job: ^ResyncJob) -> (ok: bool, hash: u64) {
		if job.workerThread != nil {
			thread.join(job.workerThread)
			thread.destroy(job.workerThread)
			job.workerThread = nil
		}
		sync.lock(&job.workerMutex)
		ok = job.workerOk
		hash = job.workerHash
		sync.unlock(&job.workerMutex)
		return
	}

	ResyncJobSendProgress :: proc(app: ^App) {
		job := &app.resyncJob
		now := NetworkNowNs()
		if now-job.progressNs < RESYNC_JOB_PROGRESS_NS do return
		job.progressNs = now
		_ = NetworkClientSendResyncProgress(&app.net)
	}

	ResyncInitWorker :: proc(data: rawptr) {
		job := cast(^ResyncJob)data
		ParallelWorkerBind(RESYNC_WORKER_SLOT)
		newWorld := new(World)
		ok := false
		if job.snapshotTick > 0 && len(job.snapshot) > 0 {
			ok = WorldDeserialize(newWorld, job.snapshot)
		} else {
			settings := WorldGenerationSettingsForKind(
				job.config.seed,
				int(job.config.width),
				job.config.generationKind,
			)
			ok = WorldInit(
				newWorld,
				uint(job.config.width),
				uint(job.config.height),
				uint(job.config.kingdomCount),
				settings,
			)
		}
		if ok {
			savedGameOver := newWorld.gameOver
			savedWinner := newWorld.winnerKingdom
			replayAI := job.snapshotTick == 0 && job.config.replayAI && job.config.replayTick > 0
			if replayAI {
				WorldConfigureGame(
					newWorld,
					job.config.replayHumans,
					job.localKingdom,
					job.config.spectator,
				)
				WorldInstallLearnedBrains(newWorld)
			} else {
				WorldConfigureRemoteGame(
					newWorld,
					job.config.humanKingdoms,
					job.localKingdom,
					job.config.spectator,
				)
			}
			newWorld.replayTick = job.config.replayTick
			newWorld.replayHumans = job.config.replayHumans
			newWorld.replayAI = job.config.replayAI
			newWorld.kingdomColors = job.config.kingdomColors
			if job.snapshotTick > 0 {
				newWorld.gameOver = savedGameOver
				newWorld.winnerKingdom = savedWinner
				resize(&newWorld.pendingCommands, 0)
				resize(&newWorld.outgoingCommands, 0)
			} else {
				FogUpdate(newWorld)
			}
			newWorld.networkActive = true
			newWorld.networkHost = false
			newWorld.networkTickAllowed = false
			newWorld.localCommandOrigin = job.localCommandOrigin
		}
		if !ok {
			if job.snapshotTick > 0 && len(job.snapshot) > 0 {
				WorldDeserializeDiscard(newWorld)
			} else {
				WorldDeinit(newWorld)
			}
			free(newWorld)
			newWorld = nil
		}
		sync.lock(&job.workerMutex)
		job.world = newWorld
		job.workerOk = ok
		job.workerDone = true
		sync.unlock(&job.workerMutex)
	}

	ResyncHashWorker :: proc(data: rawptr) {
		job := cast(^ResyncJob)data
		hash := SessionHashWithState(job.world, WorldStateHash(job.world, false))
		sync.lock(&job.workerMutex)
		job.workerHash = hash
		job.workerOk = true
		job.workerDone = true
		sync.unlock(&job.workerMutex)
	}

	AppTakeSnapshot :: proc(app: ^App) {
		w := app.world
		if w == nil do return
		ring := &app.snapshots
		entry := &ring.entries[ring.next]
		resize(&entry.data, 0)
		entry.tick = 0
		if !WorldSerialize(w, &entry.data) do return
		entry.tick = w.simulationTick
		ring.next = (ring.next+1)%SNAPSHOT_RING_CAPACITY
		if ring.count < SNAPSHOT_RING_CAPACITY do ring.count += 1
	}

	AppMaybeSnapshotWorld :: proc(app: ^App) {
		w := app.world
		if w == nil || !w.networkActive || w.networkHost || app.resyncJob.active do return
		if w.simulationInTick do return
		tick := w.simulationTick
		if tick == 0 do return
		latestTick: u64 = 0
		for entry in app.snapshots.entries {
			if entry.tick > latestTick do latestTick = entry.tick
		}
		if latestTick == 0 {
			if tick < SNAPSHOT_INTERVAL_TICKS do return
		} else if tick < latestTick+SNAPSHOT_INTERVAL_TICKS {
			return
		}
		AppTakeSnapshot(app)
	}

	AppResyncJobCancel :: proc(app: ^App) {
		job := &app.resyncJob
		if job.workerThread != nil {
			thread.join(job.workerThread)
			thread.destroy(job.workerThread)
			job.workerThread = nil
		}
		if job.kind == .Full && job.world != nil {
			WorldDeinit(job.world)
			free(job.world)
		}
		job^ = {}
		app.net.resyncApplying = false
	}

	AppResyncHandOverToNetwork :: proc(job: ^ResyncJob) {
		savedGameOver := job.world.gameOver
		savedWinner := job.world.winnerKingdom
		WorldConfigureRemoteGame(
			job.world,
			job.config.humanKingdoms,
			job.localKingdom,
			job.config.spectator,
		)
		job.world.gameOver = savedGameOver
		job.world.winnerKingdom = savedWinner
		job.world.kingdomColors = job.config.kingdomColors
		job.world.networkActive = true
		job.world.networkHost = false
		job.world.networkTickAllowed = false
		job.world.localCommandOrigin = job.localCommandOrigin
		job.replaySwitched = true
	}

	AppStepResyncJob :: proc(app: ^App) -> ResyncStepResult {
		job := &app.resyncJob
		if !job.active do return .Idle
		if job.stage == .Initializing {
			if !ResyncWorkerCompleted(job) {
				ResyncJobSendProgress(app)
				return .Running
			}
			initOk, _ := ResyncWorkerJoin(job)
			if !initOk {
				failedSnapshotTick := job.snapshotTick
				target := job.target
				expectedHash := job.expectedHash
				AppResyncJobCancel(app)
				if failedSnapshotTick > 0 {
					return ResyncStartFullJob(app, target, expectedHash, failedSnapshotTick)
				}
				return .Failed
			}
			job.stage = .Replaying
		}
		if job.stage == .Replaying {
			if job.world == nil {
				AppResyncJobCancel(app)
				return .Failed
			}
			startNs := NetworkNowNs()
			log := app.net.hostResyncLog[:]
			replayingAI := job.config.replayAI && job.config.replayTick > 0
			for job.tick <= job.target {
				if replayingAI && !job.replaySwitched && job.tick > job.config.replayTick {
					AppResyncHandOverToNetwork(job)
				}
				for job.entryIndex < len(log) {
					entry := log[job.entryIndex]
					if entry.tick > job.tick do break
					if entry.tick == job.tick && entry.source == .Human {
						_ = WorldQueueCommandScheduled(job.world, entry.kingdom, entry.command, entry.tick, entry.origin)
					}
					job.entryIndex += 1
				}
				WorldTick(job.world)
				job.tick += 1
				if NetworkNowNs()-startNs >= RESYNC_JOB_BUDGET_NS do break
			}
			if replayingAI && !job.replaySwitched && job.tick > job.config.replayTick {
				AppResyncHandOverToNetwork(job)
			}
			if job.tick <= job.target {
				ResyncJobSendProgress(app)
				return .Running
			}
			job.stage = .Hashing
			job.workerDone = false
			job.workerOk = false
			job.workerHash = 0
			job.workerThread = thread.create_and_start_with_data(rawptr(job), ResyncHashWorker)
			if job.workerThread == nil {
				job.workerHash = SessionHashWithState(job.world, WorldStateHash(job.world, false))
				job.workerOk = true
				job.workerDone = true
			}
			ResyncJobSendProgress(app)
			return .Running
		}
		if job.stage == .Hashing {
			if !ResyncWorkerCompleted(job) {
				ResyncJobSendProgress(app)
				return .Running
			}
			hashOk, localHash := ResyncWorkerJoin(job)
			target := job.target
			expectedHash := job.expectedHash
			kind := job.kind
			log := app.net.hostResyncLog[:]
			if !hashOk || job.world == nil || job.world.simulationTick != target ||
				localHash != expectedHash {
				if kind == .Full {
					failedSnapshotTick := job.snapshotTick
					AppResyncJobCancel(app)
					if failedSnapshotTick > 0 {
						return ResyncStartFullJob(app, target, expectedHash, failedSnapshotTick)
					}
					return .Failed
				}
				job^ = {}
				NetworkClientRequestResync(&app.net)
				return .RetryFull
			}
			if kind == .Full {
				old := app.world
				newWorld := job.world
				job.world = nil
				job^ = {}
				WorldRendererDeinit(&app.view.renderer)
				if old != nil {
					WorldDeinit(old)
					free(old)
				}
				app.world = newWorld
				app.view = WorldViewInit(newWorld)
			}
			AppQueueResyncTail(app, log, target)
			AppCompleteHostResync(app, target)
			app.resyncJob = {}
			return .Completed
		}
		return .Idle
	}

	ResyncStartFullJob :: proc(app: ^App, target, expectedHash, belowSnapshotTick: u64) -> ResyncStepResult {
		if app.resyncJob.active do AppResyncJobCancel(app)
		old := app.world
		if old == nil do return .Failed
		config := app.net.clientConfig
		settings := WorldGenerationSettingsForKind(config.seed, int(config.width), config.generationKind)
		if WorldGenerationHash(settings) != config.generationHash do return .Failed
		local := config.spectator ? -1 : int(config.localKingdom)
		snapshotTick: u64 = 0
		snapshotData: []u8 = nil
		if index, found := SnapshotRingLatestAtOrBefore(&app.snapshots, target, belowSnapshotTick); found {
			entry := &app.snapshots.entries[index]
			snapshotTick = entry.tick
			snapshotData = entry.data[:]
		}
		startTick: u64 = 1
		entryIndex := 0
		if snapshotTick > 0 {
			startTick = snapshotTick+1
			log := app.net.hostResyncLog[:]
			for entryIndex < len(log) && log[entryIndex].tick <= snapshotTick do entryIndex += 1
		}
		app.net.resyncApplying = true
		app.resyncJob = ResyncJob {
			active             = true,
			kind               = .Full,
			stage              = .Initializing,
			world              = nil,
			target             = target,
			expectedHash       = expectedHash,
			tick               = startTick,
			entryIndex         = entryIndex,
			baseTick            = 0,
			progressNs         = NetworkNowNs(),
			config             = config,
			localKingdom       = local,
			localCommandOrigin = old.localCommandOrigin,
			replaySwitched     = snapshotTick > 0 || !(config.replayAI && config.replayTick > 0),
			snapshotTick       = snapshotTick,
			snapshot           = snapshotData,
		}
		job := &app.resyncJob
		job.workerThread = thread.create_and_start_with_data(rawptr(job), ResyncInitWorker)
		if job.workerThread == nil {
			app.resyncJob = {}
			app.net.resyncApplying = false
			return .Failed
		}
		return AppStepResyncJob(app)
	}

	AppStartHostResyncJob :: proc(app: ^App) -> ResyncStepResult {
		if app.resyncJob.active do return AppStepResyncJob(app)
		old := app.world
		if old == nil do return .Failed
		target := app.net.hostResyncTarget
		expectedHash := app.net.hostResyncHash
		baseTick := app.net.hostResyncBase
		if baseTick > 0 && old.simulationTick != baseTick {
			NetworkClientRequestResync(&app.net)
			return .RetryFull
		}
		if baseTick > 0 {
			resize(&old.pendingCommands, 0)
			resize(&old.outgoingCommands, 0)
			app.net.resyncApplying = true
			app.resyncJob = ResyncJob {
				active       = true,
				kind         = .Incremental,
				stage        = .Replaying,
				world        = old,
				target       = target,
				expectedHash = expectedHash,
				tick         = baseTick+1,
				entryIndex   = 0,
				baseTick     = baseTick,
				progressNs   = NetworkNowNs(),
				replaySwitched = true,
			}
			return AppStepResyncJob(app)
		}
		return ResyncStartFullJob(app, target, expectedHash, target+1)
	}

	AppHostFinishMigration :: proc(app: ^App) -> bool {
		old := app.world
		if old == nil do return false
		for index in 0 ..< len(app.net.peers) {
			peer := &app.net.peers[index]
			if peer.connected && !(peer.assigned && peer.tickSeen) {
				NetworkHostKick(&app.net, old, index)
			}
		}
		target := old.simulationTick
		claimed: bit_set[0..<KINGDOMS_CAPACITY]
		local := app.net.clientConfig.spectator ? -1 : int(app.net.clientConfig.localKingdom)
		if local >= 0 && local < KINGDOMS_CAPACITY do claimed += {local}
		for peer in app.net.peers {
			if !peer.connected || !peer.assigned || !peer.tickSeen do continue
			if peer.completedTick > target do target = peer.completedTick
			if peer.kingdom >= 0 && peer.kingdom < KINGDOMS_CAPACITY do claimed += {peer.kingdom}
		}
		for old.simulationTick < target do WorldTick(old)
		WorldConfigureMigrationHost(old, claimed)
		if local >= 0 && local < KINGDOMS_CAPACITY {
			old.playerKingdom = local
			old.observerKingdom = local
		} else {
			old.playerKingdom = -1
			old.observerKingdom = -1
		}
		FogUpdate(old)
		world := old
		resize(&world.outgoingCommands, 0)
		world.networkActive = true
		world.networkHost = true
		world.networkTickAllowed = false
		world.desyncDetected = false

		app.matchId = app.net.matchId
		app.hostKey = app.net.migrationHostKey
		app.hostKeyLen = app.net.migrationHostKeyLen
		app.matchReported = false
		app.net.role = .Host
		app.net.matchStarted = true
		app.net.baseConfig = WorldSessionConfig(world)
		app.net.baseConfig.steamId = app.net.localSteamId
		app.net.remoteMask = world.humanKingdoms
		if local >= 0 do app.net.remoteMask -= {local}
		if app.net.migrationHostKeyLen == wsserver.RELAY_TOKEN_BYTES {
			copy(app.net.token[:], app.net.migrationHostKey[:])
		} else {
			app.net.token = {}
		}
		app.net.reconnectTokenSet = false
		app.net.migrationNewHost = false
		app.net.migrationExpectedPeers = 0
		app.net.migrationStartNs = 0
		app.net.migrationHold = false
		app.net.holdSinceNs = 0
		app.net.hostTickSent = false
		app.net.lastHostTickSent = 0
		app.net.lastHashTick = 0
		app.net.lastClientTickSent = 0
		app.net.clientTickSent = false
		app.net.hostTickSeen = false
		app.net.hostLastTickNs = 0
		app.net.localHashes = {}
		app.net.hostHashes = {}
		app.net.resyncRequested = false
		app.net.resyncTick = 0
		app.net.resyncHash = 0
		app.net.resyncAwaitingHost = false
		app.net.hostResyncActive = false
		app.net.hostResyncComplete = false
		app.net.hostResyncBase = 0
		app.net.hostResyncExpected = 0
		resize(&app.net.hostResyncLog, 0)
		app.net.clientPhase = .World
		for index in 0 ..< len(app.net.peers) {
			peer := &app.net.peers[index]
			if !peer.connected || !peer.assigned do continue
			peer.ready = true
			baseTick := peer.completedTick
			if baseTick > target do baseTick = 0
			_ = NetworkHostStartResync(&app.net, world, index, baseTick)
		}
		NetworkHostBroadcastRoster(&app.net)
		app.wasDesynced = false
		SnapshotRingDeinit(&app.snapshots)
		AppSetNotice(app, "You are now the host.", 4.0)
		return true
	}
}

AppContinueSpectating :: proc(app: ^App) {
	if app.world == nil do return
	WorldEnterSpectator(app.world)
	app.view.ui = {}
	app.overlay = .None
	app.result = .None
}

AppResultFromWorld :: proc(w: ^World) -> GameResult {
	if w.playerKingdom >= 0 && !w.kingdomUsed[w.playerKingdom] do return .Defeat
	if w.playerKingdom >= 0 && w.winnerKingdom == w.playerKingdom do return .Victory
	return .OtherWinner
}

when MULTIPLAYER {
	AppSteamJoinAllowed :: proc(state: AppState) -> bool {
		switch state {
		case .MainMenu, .Multiplayer, .JoinGame, .Singleplayer, .HostGame, .NewGame, .LoadGame,
			.Achievements, .Options, .OptionsGraphics, .OptionsAudio, .OptionsControls, .OptionsGameplay,
			.OptionsLanguage:
			return true
		case .LanguageSelect, .HostStarting, .HostLobby, .Connecting, .Playing:
			return false
		}
		return false
	}

	AppSteamJoinFromInvite :: proc(app: ^App, matchId: i64, relayUrl: string) {
		if !AppSteamJoinAllowed(app.state) || len(relayUrl) == 0 do return
		if NetworkClientStart(&app.net, matchId, relayUrl) {
			MenuGo(app, .Connecting)
			AppSetStatus(app, "Joining through Steam...")
		} else {
			AppSetStatus(app, "Could not open the relay connection.")
		}
	}

	AppSyncSteamPresence :: proc(app: ^App) {
		if app.net.role == .Host && app.matchId > 0 && app.state == .HostLobby {
			SteamSetLobbyConnect(app.matchId, app.relayUrl)
		} else {
			SteamClearLobbyConnect()
		}
	}

	AppPollRestWorker :: proc(app: ^App) {
		if app.restWorker == nil do return
		registerId: i64
		registerKey: [wsserver.RELAY_TOKEN_BYTES]u8
		registerOk, registerDone := RestWorkerTakeRegister(app.restWorker, &registerId, registerKey[:])
		if registerDone && app.state == .HostStarting {
			if !registerOk {
				AppEndGame(app)
				app.state = app.hostLoad ? .LoadGame : .NewGame
				AppSetStatus(app, "Master server unreachable.")
				return
			}
			app.matchId = registerId
			app.hostKey = registerKey
			app.hostKeyLen = wsserver.RELAY_TOKEN_BYTES
			app.matchReported = false
			if app.world == nil || !NetworkHostStart(
				&app.net,
				app.world,
				app.matchId,
				app.relayUrl,
				app.hostKey[:app.hostKeyLen],
			) {
				app.matchReported = true
				_ = RestWorkerEnqueueReport(
					app.restWorker,
					app.masterUrl,
					app.matchId,
					app.hostKey[:app.hostKeyLen],
					-1,
					0,
				)
				AppEndGame(app)
				app.state = app.hostLoad ? .LoadGame : .NewGame
				AppSetStatus(app, "Could not reach the relay server.")
				return
			}
			NetworkHostApplySeats(&app.net, app.world)
			app.lobbyDragPeer = -1
			app.lobbySeatPeer = -1
			app.state = .HostLobby
			if app.world.replayTick > 0 {
				AppSetStatus(app, "Loaded match. Assign seats, then start.")
			} else {
				AppSetStatus(app, "Waiting for remote players...")
			}
			return
		}
		startOk, startDone := RestWorkerTakeStart(app.restWorker)
		if startDone && app.state == .HostLobby && app.startRequested {
			app.startRequested = false
			if startOk {
				app.startRetryAt = 0
				NetworkHostBeginMatch(&app.net)
				AchievementUnlock(app, .OnlineHost)
				if app.world != nil && app.world.replayTick > 0 {
					for index in 0 ..< len(app.net.peers) {
						peer := &app.net.peers[index]
						if !peer.connected || !peer.assigned || !peer.ready do continue
						_ = NetworkHostStartResync(&app.net, app.world, index, 0)
					}
				}
				AppSetStatus(app, "")
				app.state = .Playing
			} else {
				app.startRetryAt = app.menuTime+2.0
				AppSetStatus(app, "The master server rejected the match start; retrying...")
			}
		}
		lobbies: [REST_MAX_LOBBIES]RestLobby
		count, fetchOk, fetchDone := RestWorkerTakeFetch(app.restWorker, lobbies[:])
		if fetchDone {
			app.lobbyFetchPending = false
			if app.state == .JoinGame {
				if fetchOk {
					app.lobbies = lobbies
					app.lobbyCount = count
					if !app.lobbyFetchQuiet {
						if count == 0 {
							AppSetStatus(app, "No open games.")
						} else {
							AppSetStatus(app, "")
						}
					}
				} else if !app.lobbyFetchQuiet {
					app.lobbyCount = 0
					AppSetStatus(app, "Master server unreachable.")
				}
			}
		}
	}
}

AppUpdate :: proc(app: ^App, deltaTime: f32) {
	app.menuTime += deltaTime
	AchievementToastUpdate(&app.achievementToast, deltaTime)
	SteamUpdate()
	if SteamTakeStatsReady() {
		if SteamAchievementsMerge(&app.achievements) do _ = AchievementsSave(app.achievements)
	}
	when MULTIPLAYER {
		AppPollRestWorker(app)
		if matchId, relayUrl, ok := SteamTakeJoinRequest(); ok {
			AppSteamJoinFromInvite(app, matchId, relayUrl)
		}
		AppSyncSteamPresence(app)
	}
	AppSyncSteamSeats(app)

	switch app.state {
	case .LanguageSelect, .MainMenu, .Singleplayer, .Multiplayer, .Achievements, .HostGame, .NewGame,
		.LoadGame, .JoinGame, .Options, .OptionsGraphics, .OptionsAudio, .OptionsControls, .OptionsGameplay,
		.OptionsLanguage:
		AttractEnsure(&app.attract)
		AttractUpdate(&app.attract, deltaTime)
		MenuUpdate(app)
	case .HostStarting:
	case .HostLobby:
		when MULTIPLAYER {
			AppHostLobbyUpdate(app)
		}
	case .Connecting:
		when MULTIPLAYER {
			AttractUpdate(&app.attract, deltaTime)
			AppConnectingUpdate(app)
		}
	case .Playing:
		if !app.hasGame do return
		if app.overlay == .Result {
			AppResultOverlayUpdate(app)
			return
		}
		if app.overlay == .Pause || app.overlay == .SpectatorPause {
			AppPauseOverlayUpdate(app)
			return
		}
		when MULTIPLAYER {
			if app.overlay == .ConnectionLost {
				AppConnectionLostOverlayUpdate(app)
				return
			}
		}
		// A singleplayer save overlay pauses the world; an online one must not.
		if app.overlay == .SaveSlots && !app.world.networkActive {
			MenuUpdateSaveOverlay(app)
			return
		}
		wasSaveSlots := app.overlay == .SaveSlots
		wasMatchMenu := app.overlay == .MatchMenu
		overlayConsumedBack := false
		if wasSaveSlots {
			MenuUpdateSaveOverlay(app)
		} else if wasMatchMenu {
			action, consumedBack := MenuOverlayUpdate(app, true)
			overlayConsumedBack = consumedBack
			switch action {
			case .None:
			case .Resume:
				app.overlay = .None
				app.menu.focus = 0
				app.menu.pausePage = .Root
			case .Save:
				AppRefreshSaveSlots(app)
				app.menu.focus = 0
				app.menu.confirm = .None
				AppSetStatus(app, "")
				app.overlay = .SaveSlots
			case .Leave:
				AppLeaveMatch(app)
				return
			}
		}
		// Closing the menu must not also click the world or cancel a selection.
		suppressUI := wasMatchMenu && app.overlay == .None
		when MULTIPLAYER {
			if app.world.networkActive {
				connectionLost := false
				if app.net.role == .Host && (app.net.relayErrorSet || !NetworkHostRunning(&app.net)) {
					connectionLost = true
				}
				if app.net.role == .Client &&
					(app.net.clientPhase == .Disconnected || app.net.clientPhase == .Failed) {
					connectionLost = true
				}
				if connectionLost {
					AppSetStatus(app, "Connection to the match was lost.")
					if app.net.role == .Client && app.net.clientPhase == .Failed {
						switch app.net.rejectReason {
						case .Kicked:
							AppSetStatus(app, "You were removed from the match.")
						case .Full:
							AppSetStatus(app, "The match is full.")
						case .ConfigMismatch:
							AppSetStatus(app, "Session config mismatch.")
						case .Protocol:
							AppSetStatus(app, "Version mismatch or host unreachable.")
						case .InvalidMessage:
							AppSetStatus(app, "The host rejected the session.")
						case .None:
						}
					}
					app.overlay = .ConnectionLost
					return
				}
			}
		}

		if InputKeyPressed(.ESCAPE) && !wasSaveSlots && !overlayConsumedBack {
			if app.overlay == .None {
				if app.world.networkActive {
					// Online ESC first cancels open orders/panels through WorldUIUpdate.
					if app.view.ui.command == .Inspect && app.view.ui.selection.kind == .None &&
						app.view.ui.panel == .None {
						app.overlay = .MatchMenu
						app.menu.focus = 0
						app.menu.pausePage = .Root
					}
				} else if WorldIsSpectating(app.world) {
					app.overlay = .SpectatorPause
					app.menu.focus = 0
					app.menu.pausePage = .Root
					return
				} else if app.view.ui.command == .Inspect && app.view.ui.selection.kind == .None &&
					app.view.ui.panel == .None {
					app.overlay = .Pause
					app.menu.focus = 0
					app.menu.pausePage = .Root
					return
				}
			}
		}

		when MULTIPLAYER {
			if app.world.networkActive {
				if app.net.role == .Client && app.resyncJob.active {
					NetworkProcessInbox(&app.net, app.world)
					if app.net.role != .Client || !app.net.hostResyncActive {
						AppResyncJobCancel(app)
						if app.net.role == .Client &&
							(app.net.clientPhase == .Disconnected || app.net.clientPhase == .Failed) {
							AppSetStatus(app, "Connection to the match was lost.")
							if app.net.rejectReason == .Kicked do AppSetStatus(app, "You were removed from the match.")
							app.overlay = .ConnectionLost
							return
						}
					} else {
						switch AppStepResyncJob(app) {
						case .Running, .Completed, .RetryFull:
							return
						case .Failed:
							NetworkClientClearRecovery(&app.net)
							app.net.clientPhase = .Failed
							AppSetStatus(app, "Could not resynchronize with the host.")
							app.overlay = .ConnectionLost
							return
						case .Idle:
						}
					}
				}
				NetworkProcessInbox(&app.net, app.world)
				if app.net.migrationNewHost && NetworkMigrationReady(&app.net) {
					if !AppHostFinishMigration(app) {
						AppSetStatus(app, "Host migration failed.")
						app.overlay = .ConnectionLost
						return
					}
				}
				if app.net.role == .Client && app.net.hostResyncComplete && !app.resyncJob.active {
					switch AppStartHostResyncJob(app) {
					case .Running, .Completed, .RetryFull:
						return
					case .Failed:
						NetworkClientClearRecovery(&app.net)
						app.net.clientPhase = .Failed
						AppSetStatus(app, "Could not resynchronize with the host.")
						app.overlay = .ConnectionLost
						return
					case .Idle:
					}
				}
				if app.net.role == .Client && app.net.resyncRequested && !app.net.migrationHold &&
					!app.net.resyncAwaitingHost {
					NetworkClientRequestResync(&app.net)
				}
				NetworkComputeTickGate(&app.net, app.world)
			}
		}
		if HintsUpdate(app, deltaTime) do suppressUI = true
		worldStamp := ProfilerBegin("World")
		when MULTIPLAYER {
			if app.net.localSeatChanged {
				app.net.localSeatChanged = false
				app.view.ui = {}
				FogUpdate(app.world)
			}
		}
		WorldUpdate(app.world, deltaTime)
		ProfilerEnd(worldStamp)
		AchievementsProcessAfterWorldUpdate(app)
		if app.world.networkActive && app.world.playerKingdom >= 0 &&
			app.world.observerKingdom >= 0 && !app.world.kingdomUsed[app.world.playerKingdom] {
			app.world.observerKingdom = -1
			FogUpdate(app.world)
		}
		if app.world.gameOver && !app.resultHandled {
			app.resultHandled = true
			app.result = AppResultFromWorld(app.world)
			AchievementsProcessMatchEnd(app)
			app.overlay = .Result
			app.menu.focus = 0
			when MULTIPLAYER {
				AppReportMatchResult(app)
			}
			return
		}
		viewStamp := ProfilerBegin("View")
		clientWaiting := false
		when MULTIPLAYER {
			clientWaiting = app.world.networkActive && app.net.role == .Client && !app.net.hostTickSeen
		}
		WorldViewUpdate(
			app.world,
			&app.view,
			deltaTime,
			(!app.world.networkActive || app.overlay == .None) && !suppressUI && !clientWaiting,
		)
		ProfilerEnd(viewStamp)
		when MULTIPLAYER {
			if app.world.networkActive {
				NetworkFlush(&app.net, app.world)
				desynced := app.world.desyncDetected
				if desynced && !app.wasDesynced {
					AppSetNotice(app, "Desync detected; resynchronizing...", 6.0)
				}
				if !desynced && app.wasDesynced {
					AppSetNotice(app, "State resynchronized.", 4.0)
				}
				app.wasDesynced = desynced
			}
			AppMaybeSnapshotWorld(app)
		}
		AppMaybeAutosave(app, deltaTime)
	}
}

AppDraw :: proc(app: ^App) {
	switch app.state {
	case .LanguageSelect, .MainMenu, .Singleplayer, .Multiplayer, .Achievements, .HostGame, .NewGame,
		.LoadGame, .JoinGame, .Options, .OptionsGraphics, .OptionsAudio, .OptionsControls, .OptionsGameplay,
		.OptionsLanguage:
		MenuDraw(app)
	case .HostStarting:
		when MULTIPLAYER {
			AppDrawHostStarting(app)
		}
	case .HostLobby:
		when MULTIPLAYER {
			AppDrawHostLobby(app)
		}
	case .Connecting:
		when MULTIPLAYER {
			AppDrawConnecting(app)
		}
	case .Playing:
		if !app.hasGame do return
		renderStamp := ProfilerBegin("Render")
		WorldRender(app.world, &app.view.renderer, app.view.camera)
		ProfilerEnd(renderStamp)
		uiStamp := ProfilerBegin("UI")
		WorldUIDraw(app.world, &app.view.renderer, app.view.camera, &app.view.ui)
		ProfilerEnd(uiStamp)
		if app.noticeLen > 0 && app.menuTime < app.noticeUntil {
			UIText(
				fmt.ctprintf("%s", string(app.noticeMessage[:app.noticeLen])),
				24,
				24,
				UI_COLOR_GOLD,
			)
		}
		HintsDraw(app)
		switch app.overlay {
		case .Result:
			AppDrawResultOverlay(app)
		case .Pause:
			MenuOverlayDraw(
				app,
				"PAUSED",
				"The realm waits.",
				"RESUME",
				"MAIN MENU",
				app.world != nil && !app.world.networkActive,
			)
		case .SpectatorPause:
			MenuOverlayDraw(
				app,
				"SPECTATING",
				"The simulation continues without you.",
				"RESUME WATCHING",
				"MAIN MENU",
				app.world != nil && !app.world.networkActive,
			)
		case .ConnectionLost:
			when MULTIPLAYER {
				AppDrawConnectionLostOverlay(app)
			}
		case .SaveSlots:
			MenuDrawSaveOverlay(app)
		case .MatchMenu:
			when MULTIPLAYER {
				MenuOverlayDraw(
					app,
					"MATCH MENU",
					"",
					"RESUME",
					"LEAVE MATCH",
					app.world != nil,
				)
			}
		case .None:
			when MULTIPLAYER {
				if app.world.networkActive && app.net.role == .Client && !app.net.hostTickSeen {
					MenuDrawDim(120)
					s := MenuScale()
					centerX := f32(rl.GetScreenWidth())*0.5
					title: cstring = "WAITING FOR HOST"
					detail: cstring = "The match begins when the host starts it."
					if app.net.hostResyncActive || app.net.hostResyncComplete ||
						app.resyncJob.active || app.net.migrationHold {
						title = "CATCHING UP"
						detail = "Replaying the match history..."
					}
					MenuDrawTitleCentered(
						title,
						centerX,
						f32(rl.GetScreenHeight())*0.5-44*s,
						36*s,
						UI_COLOR_GOLD,
					)
					MenuTextCentered(
						detail,
						centerX,
						f32(rl.GetScreenHeight())*0.5+18*s,
						18*s,
						UI_COLOR_DIM,
					)
				}
			}
		}
	}
}

// --- dialog layout ----------------------------------------------------------

when MULTIPLAYER {
	AppDialogPanelRect :: proc() -> rl.Rectangle {
		screenWidth := f32(rl.GetScreenWidth())
		screenHeight := f32(rl.GetScreenHeight())
		width: f32 = 640
		height: f32 = 540
		return rl.Rectangle{(screenWidth-width)*0.5, (screenHeight-height)*0.5, width, height}
	}

	AppJoinBackRect :: proc(panel: rl.Rectangle) -> rl.Rectangle {
		return rl.Rectangle{panel.x+40, panel.y+panel.height-76, 160, 48}
	}

	AppHostCancelRect :: proc(panel: rl.Rectangle) -> rl.Rectangle {
		return rl.Rectangle{panel.x+40, panel.y+panel.height-76, 200, 48}
	}
}

// --- save / load -------------------------------------------------------------

AppRefreshSaveSlots :: proc(app: ^App) {
	for index in 0..<SAVE_SLOT_COUNT {
		header, status := SaveSlotReadHeaderDetailed(index)
		app.saveSlots[index] = header
		app.saveSlotValid[index] = status == .Ok
		app.saveSlotStatus[index] = status
	}
	app.autosaveCount = SaveAutosaveList(app.autosaves[:])
}

AppMaybeAutosave :: proc(app: ^App, deltaTime: f32) {
	w := app.world
	if w == nil || !app.hasGame || w.simulationInTick || w.gameOver || w.simulationTick == 0 do return
	when MULTIPLAYER {
		if app.resyncJob.active || app.net.migrationHold do return
	}
	app.autosaveTimer += deltaTime
	if app.autosaveTimer < SAVE_AUTOSAVE_INTERVAL_SECONDS do return
	app.autosaveTimer = 0
	seatNames, seatNameLens := AppCollectSeatNames(app)
	if SaveAutosaveWrite(w, app.config.colorIndex, seatNames, seatNameLens) {
		AppSetNotice(app, "Autosaved.", 2.5)
	} else {
		AppSetNotice(app, "Autosave failed.", 3.0)
	}
}

AppMapSizeIndex :: proc(tiles: int) -> int {
	for size, index in APP_MAP_SIZES {
		if size.tiles == tiles do return index
	}
	return 1
}

AppRestoreControllers :: proc(w: ^World, header: SaveHeader) {
	for kingdom in 0..<KINGDOMS_CAPACITY {
		saved := header.controllers[kingdom]
		isLearned := false
		switch &controller in w.controllers[kingdom] {
		case LearnedBrain:
			isLearned = true
			if saved.kind == .LearnedBrain do controller.brain = saved.brain
		case AIBrain:
			if saved.kind == .AIBrain || saved.kind == .LearnedBrain do controller = saved.brain
		case Human, NetworkAI:
		}
		if isLearned && saved.kind == .AIBrain {
			switch &controller in w.controllers[kingdom] {
			case LearnedBrain:
				LearnedBrainDestroy(&controller)
			case AIBrain, Human, NetworkAI:
			}
			w.controllers[kingdom] = saved.brain
		}
	}
}

AppAdoptWorld :: proc(app: ^App, world: ^World, header: SaveHeader) {
	savedLocal := world.playerKingdom
	savedObserver := world.observerKingdom
	savedGameOver := world.gameOver
	savedWinner := world.winnerKingdom
	spectator := savedLocal < 0
	// Other seats from a hosted save become AI in singleplayer.
	localMask: bit_set[0..<KINGDOMS_CAPACITY]
	if !spectator && savedLocal >= 0 && savedLocal < KINGDOMS_CAPACITY do localMask += {savedLocal}
	WorldConfigureGame(world, localMask, savedLocal, spectator)
	world.gameOver = savedGameOver
	world.winnerKingdom = savedWinner
	world.playerKingdom = savedLocal
	world.observerKingdom = savedObserver
	WorldInstallLearnedBrains(world)
	AppRestoreControllers(world, header)
	world.replayTick = 0
	world.replayHumans = {}
	world.replayAI = false
	resize(&world.outgoingCommands, 0)
	world.networkActive = false
	world.networkHost = false
	world.networkTickAllowed = false
	FogUpdate(world)

	AppEndGame(app)
	app.world = world
	AchievementsResetMatch(app, true)
	app.view = WorldViewInit(world)
	HintsResetMatch(&app.hints)
	app.hasGame = true
	app.state = .Playing
	app.overlay = .None
	app.result = .None
	app.resultHandled = false
	app.hostLoad = false
	app.config.seed = header.seed
	app.config.generationKind = header.generationKind
	app.config.mapSizeIndex = AppMapSizeIndex(int(header.mapWidth))
	app.config.colorIndex = int(header.colorIndex)
	app.config.playerCount = max(int(header.kingdomCount), 2)
	app.config.spectator = spectator
	for slot in 0..<KINGDOMS_CAPACITY do app.config.slots[slot] = AIPlayer{}
	if !spectator do app.config.slots[0] = LocalPlayer{}
	AttractRelease(&app.attract)
	SessionLog(world)
}

AppLoadSave :: proc(app: ^App, slot: int) {
	world, header, status := SaveSlotLoadDetailed(slot)
	if status != .Ok {
		AppSetStatus(app, SaveStatusMessage(status))
		return
	}
	when DEMO {
		if !DemoWorldAllowed(world) {
			WorldDeinit(world)
			free(world)
			AppSetStatus(app, "This save was made with the full game.")
			return
		}
	}
	AppAdoptWorld(app, world, header)
	AppSetNotice(app, "Game loaded.", 3.0)
}

AppLoadAutosave :: proc(app: ^App, seed: u64) {
	world, header, status := SaveAutosaveLoadDetailed(seed)
	if status != .Ok {
		AppSetStatus(app, SaveStatusMessage(status))
		return
	}
	when DEMO {
		if !DemoWorldAllowed(world) {
			WorldDeinit(world)
			free(world)
			AppSetStatus(app, "This save was made with the full game.")
			return
		}
	}
	AppAdoptWorld(app, world, header)
	AppSetNotice(app, "Game loaded.", 3.0)
}

when MULTIPLAYER {
	AppHostLoadedWorld :: proc(app: ^App, world: ^World, header: SaveHeader) {
		if len(app.masterUrl) == 0 || len(app.relayUrl) == 0 {
			WorldDeinit(world)
			free(world)
			AppSetStatus(app, "Master and relay servers are required to host.")
			return
		}
		savedHuman := world.humanKingdoms
		savedLocal := world.playerKingdom
		savedObserver := world.observerKingdom
		savedGameOver := world.gameOver
		savedWinner := world.winnerKingdom
		spectator := savedLocal < 0
		localMask: bit_set[0..<KINGDOMS_CAPACITY]
		if !spectator && savedLocal >= 0 && savedLocal < KINGDOMS_CAPACITY do localMask += {savedLocal}
		WorldConfigureGame(world, localMask, savedLocal, spectator)
		world.gameOver = savedGameOver
		world.winnerKingdom = savedWinner
		world.playerKingdom = savedLocal
		world.observerKingdom = savedObserver
		WorldInstallLearnedBrains(world)
		AppRestoreControllers(world, header)
		if world.replayTick == 0 {
			world.replayTick = world.simulationTick
			world.replayHumans = savedHuman
			// Host and client saves from a networked match already carry every
			// applied command in their log; only local saves need AI history replayed.
			world.replayAI = !SaveHeaderNetworked(header)
		}
		resize(&world.outgoingCommands, 0)
		world.networkActive = true
		world.networkHost = true
		world.networkTickAllowed = false
		FogUpdate(world)

		humanMask, humanCount := AppWorldUsedMask(world)
		if app.restWorker == nil || !RestWorkerEnqueueRegister(
			app.restWorker,
			app.masterUrl,
			app.displayName,
			app.advertiseAddress,
			wsserver.RELAY_DEFAULT_PORT,
			world.seed,
			int(world.maxX),
			humanCount,
			humanMask,
			savedLocal >= 0,
		) {
			WorldDeinit(world)
			free(world)
			AppSetStatus(app, "Could not query the master server.")
			return
		}
		AppEndGame(app)
		app.net.seatNames = header.seatNames
		app.net.seatNameLens = header.seatNameLens
		app.lobbyDragPeer = -1
		app.lobbySeatPeer = -1
		app.world = world
		AchievementsResetMatch(app, true)
		app.view = WorldViewInit(world)
		HintsResetMatch(&app.hints)
		app.hasGame = true
		app.state = .HostStarting
		app.overlay = .None
		app.result = .None
		app.resultHandled = false
		app.matchId = 0
		app.matchReported = false
		app.hostKey = {}
		app.hostKeyLen = 0
		AppSetStatus(app, "Registering match with the master server...")
		AttractRelease(&app.attract)
	}

	AppHostLoadedSave :: proc(app: ^App, slot: int) {
		world, header, status := SaveSlotLoadDetailed(slot)
		if status != .Ok {
			AppSetStatus(app, SaveStatusMessage(status))
			return
		}
		AppHostLoadedWorld(app, world, header)
	}

	AppHostLoadedAutosave :: proc(app: ^App, seed: u64) {
		world, header, status := SaveAutosaveLoadDetailed(seed)
		if status != .Ok {
			AppSetStatus(app, SaveStatusMessage(status))
			return
		}
		AppHostLoadedWorld(app, world, header)
	}
}


// --- menu input -------------------------------------------------------------

AppSetupCanStart :: proc(config: NewGameConfig) -> bool {
	return config.playerCount >= 2
}

AppSetupToggleSpectator :: proc(config: ^NewGameConfig) {
	when DEMO {
		return
	}
	config.spectator = !config.spectator
	if config.playerCount < 1 do config.playerCount = 1
	if config.spectator {
		if _, isLocal := config.slots[0].(LocalPlayer); isLocal {
			config.slots[0] = AIPlayer{}
		}
	} else {
		config.slots[0] = LocalPlayer{}
	}
}

AppSetupRemoveSlot :: proc(config: ^NewGameConfig, index: int) {
	if config.playerCount <= 1 || index < 0 || index >= config.playerCount do return
	for slot := index; slot+1 < config.playerCount; slot += 1 {
		config.slots[slot] = config.slots[slot+1]
	}
	config.playerCount -= 1
}

when MULTIPLAYER {
	LobbyLayout :: struct {
		panel:      rl.Rectangle,
		scale:      f32,
		leftX:      f32,
		rightX:     f32,
		rightWidth: f32,
		top:        f32,
	}

	AppLobbyLayout :: proc() -> LobbyLayout {
		s := MenuScale()
		screenWidth := f32(rl.GetScreenWidth())
		screenHeight := f32(rl.GetScreenHeight())
		width := min(920*s, screenWidth-40*s)
		height := min(560*s+SteamLobbyExtraHeight(s), screenHeight-40*s)
		panel := rl.Rectangle{(screenWidth-width)*0.5, (screenHeight-height)*0.5, width, height}
		pad := 36*s
		rightWidth := 300*s
		return LobbyLayout {
			panel = panel,
			scale = s,
			leftX = panel.x+pad,
			rightX = panel.x+panel.width-pad-rightWidth,
			rightWidth = rightWidth,
			top = panel.y+132*s,
		}
	}

	AppLobbySeatRect :: proc(layout: LobbyLayout, ordinal: int) -> rl.Rectangle {
		s := layout.scale
		return rl.Rectangle{
			layout.leftX,
			layout.top+f32(ordinal)*54*s,
			layout.rightX-layout.leftX-24*s,
			48*s,
		}
	}

	AppLobbyPlayerRect :: proc(layout: LobbyLayout, ordinal: int) -> rl.Rectangle {
		s := layout.scale
		return rl.Rectangle{
			layout.rightX,
			layout.top+f32(ordinal)*52*s,
			layout.rightWidth,
			44*s,
		}
	}

	AppLobbyFriendsTop :: proc(layout: LobbyLayout) -> f32 {
		return layout.top+f32(NET_MAX_PLAYERS)*52*layout.scale+36*layout.scale
	}

	AppLobbyFriendRect :: proc(layout: LobbyLayout, ordinal: int) -> rl.Rectangle {
		s := layout.scale
		return rl.Rectangle{
			layout.rightX,
			AppLobbyFriendsTop(layout)+f32(ordinal)*38*s,
			layout.rightWidth,
			34*s,
		}
	}

	AppLobbyInviteRect :: proc(layout: LobbyLayout) -> rl.Rectangle {
		s := layout.scale
		top := AppLobbyFriendsTop(layout)+f32(STEAM_LOBBY_FRIEND_ROWS)*38*s+4*s
		return rl.Rectangle{layout.rightX, top, layout.rightWidth, 30*s}
	}

	AppLobbyStartRect :: proc(panel: rl.Rectangle) -> rl.Rectangle {
		s := MenuScale()
		return rl.Rectangle{panel.x+36*s, panel.y+panel.height-68*s, 220*s, 44*s}
	}

	AppLobbyCancelRect :: proc(panel: rl.Rectangle) -> rl.Rectangle {
		s := MenuScale()
		return rl.Rectangle{panel.x+272*s, panel.y+panel.height-68*s, 150*s, 44*s}
	}

	AppLobbySeatCount :: proc(app: ^App) -> int {
		if app.world == nil do return 0
		count := 0
		for kingdom in 0..<KINGDOMS_CAPACITY {
			if app.world.kingdomUsed[kingdom] do count += 1
		}
		return count
	}

	AppLobbySeatKingdom :: proc(app: ^App, ordinal: int) -> int {
		if app.world == nil do return -1
		index := 0
		for kingdom in 0..<KINGDOMS_CAPACITY {
			if !app.world.kingdomUsed[kingdom] do continue
			if index == ordinal do return kingdom
			index += 1
		}
		return -1
	}

	AppLobbyHostSeat :: proc(app: ^App) -> int {
		if app.net.baseConfig.spectator do return -1
		host := int(app.net.baseConfig.localKingdom)
		if host < 0 || host >= KINGDOMS_CAPACITY do return -1
		return host
	}

	AppLobbyOccupantPeer :: proc(app: ^App, kingdom: int) -> int {
		if app.net.role != .Host do return -1
		for index in 0..<len(app.net.peers) {
			peer := app.net.peers[index]
			if peer.connected && peer.assigned && !peer.spectator && peer.kingdom == kingdom {
				return index
			}
		}
		return -1
	}

	AppLobbyPlayers :: proc(app: ^App) -> (indices: [NET_MAX_PLAYERS]int, count: int) {
		for index in 0..<len(app.net.peers) {
			peer := app.net.peers[index]
			if !peer.connected || !peer.assigned do continue
			if count >= len(indices) do break
			indices[count] = index
			count += 1
		}
		return
	}

	AppLobbySeatTargetCount :: proc(app: ^App) -> int {
		if app.world == nil do return 0
		host := AppLobbyHostSeat(app)
		count := 0
		for kingdom in 0..<KINGDOMS_CAPACITY {
			if !app.world.kingdomUsed[kingdom] do continue
			if kingdom == host do continue
			count += 1
		}
		return count
	}

	AppLobbySeatTargetKingdom :: proc(app: ^App, ordinal: int) -> int {
		if app.world == nil do return -1
		host := AppLobbyHostSeat(app)
		index := 0
		for kingdom in 0..<KINGDOMS_CAPACITY {
			if !app.world.kingdomUsed[kingdom] do continue
			if kingdom == host do continue
			if index == ordinal do return kingdom
			index += 1
		}
		return -1
	}

	AppLobbyCanStart :: proc(app: ^App) -> bool {
		if app.world == nil || app.net.role != .Host || app.net.matchId <= 0 do return false
		if app.startRequested || !NetworkHostRunning(&app.net) do return false
		remoteReady := 0
		for peer in app.net.peers {
			if !peer.connected || !peer.assigned || peer.spectator do continue
			if !peer.ready do return false
			remoteReady += 1
		}
		return remoteReady > 0
	}

	AppLobbyRequestStart :: proc(app: ^App) {
		if app.startRequested || !AppLobbyCanStart(app) do return
		if app.restWorker == nil || !RestWorkerEnqueueStart(
			app.restWorker,
			app.masterUrl,
			app.matchId,
			app.hostKey[:app.hostKeyLen],
		) {
			app.startRequested = false
			app.startRetryAt = app.menuTime+2.0
			AppSetStatus(app, "Could not reach the master server.")
			return
		}
		app.startRequested = true
		AppSetStatus(app, "Starting match...")
	}

	AppLobbySeatDropValid :: proc(app: ^App, peerIndex, kingdom: int) -> bool {
		if app.world == nil || app.net.role != .Host || app.net.matchStarted do return false
		if peerIndex < 0 || peerIndex >= len(app.net.peers) do return false
		peer := app.net.peers[peerIndex]
		if !peer.connected || !peer.assigned || peer.spectator do return false
		if peer.kingdom == kingdom do return false
		if kingdom < 0 || kingdom >= KINGDOMS_CAPACITY || !app.world.kingdomUsed[kingdom] {
			return false
		}
		host := AppLobbyHostSeat(app)
		if host >= 0 && kingdom == host do return false
		return true
	}

	AppHostMovePlayerToSeat :: proc(app: ^App, peerIndex, kingdom: int) -> bool {
		if !AppLobbySeatDropValid(app, peerIndex, kingdom) do return false
		peer := &app.net.peers[peerIndex]
		old := peer.kingdom
		other := -1
		for index in 0..<len(app.net.peers) {
			if index == peerIndex do continue
			otherPeer := &app.net.peers[index]
			if otherPeer.connected && otherPeer.assigned && !otherPeer.spectator &&
				otherPeer.kingdom == kingdom {
				other = index
				break
			}
		}
		peer.kingdom = kingdom
		NetworkSeatSetName(&app.net, kingdom, peer.name[:int(peer.nameLen)], int(peer.nameLen))
		if other >= 0 {
			otherPeer := &app.net.peers[other]
			otherPeer.kingdom = old
			NetworkSeatSetName(
				&app.net,
				old,
				otherPeer.name[:int(otherPeer.nameLen)],
				int(otherPeer.nameLen),
			)
		} else {
			NetworkSeatSetName(&app.net, old, nil, 0)
		}
		NetworkHostSyncSeats(&app.net, app.world)
		return true
	}

	AppLobbySeatUnderMouseAt :: proc(
		app: ^App,
		layout: LobbyLayout,
		mouse: rl.Vector2,
		peerIndex: int,
	) -> int {
		count := AppLobbySeatCount(app)
		for ordinal in 0..<count {
			if !rl.CheckCollisionPointRec(mouse, AppLobbySeatRect(layout, ordinal)) do continue
			kingdom := AppLobbySeatKingdom(app, ordinal)
			if AppLobbySeatDropValid(app, peerIndex, kingdom) do return kingdom
			return -1
		}
		return -1
	}

	AppLobbySeatMenuUpdate :: proc(app: ^App) {
		if MenuBackPressed() {
			app.lobbySeatPeer = -1
			return
		}
		targetCount := AppLobbySeatTargetCount(app)
		count := targetCount + 1
		panel := MenuOverlayPanelRect(count, MENU_OVERLAY_BACK_GAP)
		for index in 0..<targetCount {
			if AppMenuClicked(MenuOverlayItemRect(panel, index), true) {
				kingdom := AppLobbySeatTargetKingdom(app, index)
				if kingdom >= 0 && AppHostMovePlayerToSeat(app, app.lobbySeatPeer, kingdom) {
					AudioPlayClick()
					app.lobbySeatPeer = -1
				}
				return
			}
		}
		if AppMenuClicked(MenuOverlayItemRect(panel, targetCount, true), true) {
			AudioPlayClick()
			app.lobbySeatPeer = -1
		}
	}

	AppHostLobbyUpdate :: proc(app: ^App) {
		if app.world == nil do return
		NetworkProcessInbox(&app.net, app.world)
		NetworkHostUpdateLobby(&app.net, app.world)

		if app.lobbyDragPeer >= 0 {
			peerOk := false
			if app.lobbyDragPeer < len(app.net.peers) {
				peer := app.net.peers[app.lobbyDragPeer]
				peerOk = peer.connected && peer.assigned && !peer.spectator
			}
			if !peerOk do app.lobbyDragPeer = -1
		}
		if app.lobbySeatPeer >= 0 {
			peerOk := false
			if app.lobbySeatPeer < len(app.net.peers) {
				peer := app.net.peers[app.lobbySeatPeer]
				peerOk = peer.connected && peer.assigned && !peer.spectator
			}
			if !peerOk do app.lobbySeatPeer = -1
		}

		if app.net.relayErrorSet {
			AppSetStatus(app, "The relay rejected this match.")
		} else if app.net.role == .Host && !NetworkHostRunning(&app.net) {
			AppSetStatus(app, "Relay connection failed.")
		}

		if app.lobbySeatPeer >= 0 {
			AppLobbySeatMenuUpdate(app)
			return
		}

		layout := AppLobbyLayout()
		panel := layout.panel
		players, playerCount := AppLobbyPlayers(app)
		mouse := InputMousePosition()

		if app.lobbyDragPeer >= 0 {
			if InputMouseDown(.LEFT) do return
			peerIndex := app.lobbyDragPeer
			app.lobbyDragPeer = -1
			target := AppLobbySeatUnderMouseAt(app, layout, mouse, peerIndex)
			if target >= 0 {
				if AppHostMovePlayerToSeat(app, peerIndex, target) do AudioPlayClick()
				return
			}
			for ordinal in 0..<playerCount {
				if players[ordinal] == peerIndex &&
					rl.CheckCollisionPointRec(mouse, AppLobbyPlayerRect(layout, ordinal)) {
					app.lobbySeatPeer = peerIndex
					AudioPlayClick()
					break
				}
			}
			return
		}

		if InputMousePressed(.LEFT) {
			for ordinal in 0..<playerCount {
				peerIndex := players[ordinal]
				peer := app.net.peers[peerIndex]
				if peer.spectator do continue
				if rl.CheckCollisionPointRec(mouse, AppLobbyPlayerRect(layout, ordinal)) {
					app.lobbyDragPeer = peerIndex
					return
				}
			}
			seatCount := AppLobbySeatCount(app)
			for ordinal in 0..<seatCount {
				if !rl.CheckCollisionPointRec(mouse, AppLobbySeatRect(layout, ordinal)) do continue
				kingdom := AppLobbySeatKingdom(app, ordinal)
				peerIndex := AppLobbyOccupantPeer(app, kingdom)
				if peerIndex >= 0 {
					app.lobbySeatPeer = peerIndex
					AudioPlayClick()
					return
				}
			}
		}

		if SteamReady() {
			friends := SteamOnlineFriends()
			visible := min(len(friends), STEAM_LOBBY_FRIEND_ROWS)
			for ordinal in 0..<visible {
				if !AppMenuClicked(AppLobbyFriendRect(layout, ordinal), true) do continue
				friend := friends[ordinal]
				if SteamInviteFriend(friend.steamId) {
					AudioPlayClick()
					AppSetStatus(app, "Invitation sent.")
				}
				return
			}
			if AppMenuClicked(AppLobbyInviteRect(layout), true) {
				AudioPlayClick()
				if SteamInviteOverlay() {
					AppSetStatus(app, "Steam invite dialog opened.")
				}
				return
			}
		}

		if AppMenuClicked(AppLobbyStartRect(panel), AppLobbyCanStart(app)) ||
			(AppLobbyCanStart(app) && InputKeyPressedRaw(.ENTER)) {
			AudioPlayClick()
			AppLobbyRequestStart(app)
			return
		}
		if AppMenuClicked(AppLobbyCancelRect(panel), true) || InputKeyPressed(.ESCAPE) {
			if app.matchId > 0 && !app.matchReported && app.hostKeyLen == wsserver.RELAY_TOKEN_BYTES {
				app.matchReported = true
				_ = RestWorkerEnqueueReport(
					app.restWorker,
					app.masterUrl,
					app.matchId,
					app.hostKey[:app.hostKeyLen],
					-1,
					0,
				)
			}
			app.lobbyDragPeer = -1
			app.lobbySeatPeer = -1
			AppEndGame(app)
			app.state = app.hostLoad ? .LoadGame : .NewGame
		}
	}

	AppConnectingUpdate :: proc(app: ^App) {
		NetworkProcessInbox(&app.net, nil)
		if app.net.welcomeReady {
			if AppStartNetworkClient(app) do return
			AppSetStatus(app, "Could not match the host session config.")
			app.net.clientPhase = .Failed
		}
		panel := AppDialogPanelRect()
		if AppMenuClicked(AppJoinBackRect(panel), true) || InputKeyPressed(.ESCAPE) {
			NetworkStop(&app.net)
			app.state = .JoinGame
		}
	}

	AppRefreshLobbies :: proc(app: ^App, quiet: bool) {
		app.lobbyRefreshAt = app.menuTime+3.0
		if !quiet {
			app.lobbyCount = 0
			AppSetStatus(app, "Searching for open games...")
		}
		if len(app.masterUrl) == 0 {
			if !quiet do AppSetStatus(app, "No master server configured.")
			return
		}
		if app.restWorker == nil {
			if !quiet do AppSetStatus(app, "Could not query the master server.")
			return
		}
		if app.lobbyFetchPending {
			if !quiet do app.lobbyFetchQuiet = false
			return
		}
		if !RestWorkerEnqueueFetchLobbies(app.restWorker, app.masterUrl) {
			if !quiet do AppSetStatus(app, "Could not query the master server.")
			return
		}
		app.lobbyFetchPending = true
		app.lobbyFetchQuiet = quiet
	}

	AppReportMatchResult :: proc(app: ^App) {
		if app.world == nil || app.net.role != .Host || app.matchId <= 0 || app.matchReported do return
		if app.hostKeyLen != wsserver.RELAY_TOKEN_BYTES do return
		app.matchReported = true
		_ = NetworkHostSendMatchOver(&app.net)
		_ = RestWorkerEnqueueReport(
			app.restWorker,
			app.masterUrl,
			app.matchId,
			app.hostKey[:app.hostKeyLen],
			app.world.winnerKingdom,
			i64(app.world.simulationTick),
		)
	}

	AppConnectingStatusText :: proc(app: ^App) -> cstring {
		if app.statusLen > 0 do return fmt.ctprintf("%s", AppStatusString(app))
		switch app.net.clientPhase {
		case .Connecting:
			return "Reaching the host..."
		case .Joining:
			return "Joining the match..."
		case .World:
			return "Preparing the world..."
		case .Failed:
			switch app.net.rejectReason {
			case .Full:
				return "The match is full."
			case .ConfigMismatch:
				return "Session config mismatch."
			case .Protocol:
				return "Version mismatch or host unreachable."
			case .InvalidMessage:
				return "The host rejected the session."
			case .Kicked:
				return "You were removed from the match."
			case .None:
				return "Connection failed."
			}
		case .Disconnected:
			return "The host disconnected."
		case .None:
		}
		return ""
	}
}

AppMenuClicked :: proc(rect: rl.Rectangle, enabled: bool) -> bool {
	if !enabled do return false
	if !rl.CheckCollisionPointRec(InputMousePosition(), rect) do return false
	return InputMousePressed(.LEFT)
}

// --- result / spectator overlays -------------------------------------------

when DEMO {
	APP_RESULT_PANEL_EXTRA :: f32(0)
	APP_RESULT_LABELS := [2]cstring{"NEW GAME", "MAIN MENU"}
} else {
	APP_RESULT_PANEL_EXTRA :: f32(54)
	APP_RESULT_LABELS := [3]cstring{"CONTINUE WATCHING", "NEW GAME", "MAIN MENU"}
}

AppResultOverlayUpdate :: proc(app: ^App) {
	count := len(APP_RESULT_LABELS)
	panel := MenuOverlayPanelRect(count, APP_RESULT_PANEL_EXTRA)
	if app.menu.focus < 0 || app.menu.focus >= count do app.menu.focus = 0
	MenuNavVertical(&app.menu.focus, count)
	for index in 0..<count {
		MenuHoverFocus(MenuOverlayItemRect(panel, index), index, &app.menu.focus)
	}
	choice := -1
	for index in 0..<count {
		if AppMenuClicked(MenuOverlayItemRect(panel, index), true) do choice = index
	}
	if choice < 0 && MenuConfirmPressed() do choice = app.menu.focus
	if choice < 0 do return
	AudioPlayClick()
	app.menu.focus = 0
	when DEMO {
		AppEndGame(app)
		if choice == 0 {
			app.state = .NewGame
		} else {
			app.state = .MainMenu
		}
	} else {
		switch choice {
		case 0:
			AppContinueSpectating(app)
		case 1:
			AppEndGame(app)
			app.state = .NewGame
		case 2:
			AppEndGame(app)
			app.state = .MainMenu
		}
	}
}

AppPauseOverlayUpdate :: proc(app: ^App) {
	showSave := app.world != nil && !app.world.networkActive
	action, _ := MenuOverlayUpdate(app, showSave)
	switch action {
	case .None:
	case .Resume:
		app.overlay = .None
		app.menu.focus = 0
		app.menu.pausePage = .Root
	case .Save:
		AppRefreshSaveSlots(app)
		app.menu.focus = 0
		app.menu.confirm = .None
		AppSetStatus(app, "")
		app.overlay = .SaveSlots
	case .Leave:
		AppLeaveMatch(app)
	}
}

when MULTIPLAYER {
	AppConnectionLostOverlayUpdate :: proc(app: ^App) {
		attempting := app.net.resuming || app.net.migrationHold || app.net.hostResyncActive ||
			app.net.hostResyncComplete || app.resyncJob.active
		wasAttempting := attempting
		specificFailure := false
		if app.world != nil && app.world.networkActive && app.net.role != .None {
			if app.net.role == .Client && app.resyncJob.active {
				NetworkProcessInbox(&app.net, app.world)
				if app.net.role != .Client || !app.net.hostResyncActive {
					AppResyncJobCancel(app)
				} else {
					switch AppStepResyncJob(app) {
					case .Completed:
						app.overlay = .None
						AppSetStatus(app, "")
						return
					case .Failed:
						NetworkClientClearRecovery(&app.net)
						app.net.clientPhase = .Failed
						AppSetStatus(app, "Could not resynchronize with the host.")
						specificFailure = true
					case .Running, .RetryFull, .Idle:
					}
				}
			} else {
				NetworkProcessInbox(&app.net, app.world)
				if app.net.role == .Host && app.net.migrationNewHost && NetworkMigrationReady(&app.net) {
					if AppHostFinishMigration(app) {
						app.overlay = .None
						AppSetStatus(app, "")
						return
					}
					AppSetStatus(app, "Host migration failed.")
				}
				if app.net.role == .Client {
					if app.net.migrationHold && app.net.holdSinceNs != 0 &&
						NetworkNowNs()-app.net.holdSinceNs >= NETWORK_RESYNC_TIMEOUT_NS {
						NetworkClientClearRecovery(&app.net)
						app.net.clientPhase = .Disconnected
						AppSetStatus(app, "Reconnect failed.")
					} else if app.net.hostResyncComplete && !app.resyncJob.active {
						switch AppStartHostResyncJob(app) {
						case .Completed:
							app.overlay = .None
							AppSetStatus(app, "")
							return
						case .Failed:
							NetworkClientClearRecovery(&app.net)
							app.net.clientPhase = .Failed
							AppSetStatus(app, "Could not resynchronize with the host.")
							specificFailure = true
						case .Running, .RetryFull, .Idle:
						}
					}
				}
			}
			attempting = app.net.resuming || app.net.migrationHold || app.net.hostResyncActive ||
				app.net.hostResyncComplete || app.resyncJob.active
			if wasAttempting && !attempting && !specificFailure && app.net.role == .Client &&
				app.net.clientPhase == .World {
				app.overlay = .None
				AppSetStatus(app, "")
				return
			}
			if wasAttempting && !attempting && !specificFailure && app.net.role == .Client &&
				(app.net.clientPhase == .Failed || app.net.clientPhase == .Disconnected) {
				if app.net.rejectReason == .Kicked {
					AppSetStatus(app, "You were removed from the match.")
				} else {
					AppSetStatus(app, "Reconnect failed.")
				}
			}
		}
		canReconnect := app.world != nil && app.net.role == .Client && app.net.matchId > 0 &&
			app.net.reconnectTokenSet && !attempting
		count := 2
		panel := MenuOverlayPanelRect(count)
		if app.menu.focus < 0 || app.menu.focus >= count do app.menu.focus = 0
		MenuNavVertical(&app.menu.focus, count)
		if !canReconnect && app.menu.focus == 0 do app.menu.focus = 1
		if canReconnect do MenuHoverFocus(MenuOverlayItemRect(panel, 0), 0, &app.menu.focus)
		MenuHoverFocus(MenuOverlayItemRect(panel, 1), 1, &app.menu.focus)
		choice := -1
		for index in 0..<count {
			if AppMenuClicked(MenuOverlayItemRect(panel, index), index == 1 || canReconnect) {
				choice = index
			}
		}
		if choice < 0 && MenuConfirmPressed() {
			choice = app.menu.focus
			if choice == 0 && !canReconnect do choice = -1
		}
		if choice < 0 && canReconnect && InputKeyPressed(.R) do choice = 0
		if choice < 0 && InputKeyPressed(.ESCAPE) do choice = 1
		if choice < 0 do return
		AudioPlayClick()
		switch choice {
		case 0:
			if NetworkClientResume(&app.net, app.relayUrl) {
				AppSetStatus(app, "Reconnecting...")
			} else {
				AppSetStatus(app, "Could not reconnect.")
			}
		case 1:
			AppEndGame(app)
			app.state = .MainMenu
			app.menu.focus = 0
		}
	}

	AppDrawConnectionLostOverlay :: proc(app: ^App) {
		panel := MenuOverlayPanelRect(2)
		MenuDrawCenteredOverlay(
			panel,
			"CONNECTION LOST",
			fmt.ctprintf("%s", AppStatusString(app)),
			UI_COLOR_ATTACK,
		)
		canReconnect := app.world != nil && app.net.role == .Client && app.net.matchId > 0 &&
			app.net.reconnectTokenSet
		MenuButton(MenuOverlayItemRect(panel, 0), "RECONNECT", app.menu.focus == 0, canReconnect)
		MenuButton(MenuOverlayItemRect(panel, 1), "MAIN MENU", app.menu.focus == 1)
	}

	// --- dialog drawing ----------------------------------------------------------

	AppDrawDialogPanel :: proc(panel: rl.Rectangle, title, subtitle: cstring) {
		rl.DrawRectangleRec(panel, UI_COLOR_BG)
		rl.DrawRectangleLinesEx(panel, 2, UI_COLOR_BORDER)
		rl.DrawRectangleLinesEx(
			rl.Rectangle{panel.x+3, panel.y+3, panel.width-6, panel.height-6},
			1,
			UI_COLOR_BORDER_INNER,
		)
		UITitle(title, panel.x+40, panel.y+18, UI_COLOR_GOLD)
		UIText(subtitle, panel.x+40, panel.y+56, UI_COLOR_DIM)
	}

	AppDrawHostStarting :: proc(app: ^App) {
		MenuDrawBackdrop(app)
		panel := AppDialogPanelRect()
		AppDrawDialogPanel(panel, "HOSTING MATCH", "Registering the match with the master server.")
		UIText(
			fmt.ctprintf("MASTER  %s", app.masterUrl),
			panel.x+40,
			panel.y+116,
			UI_COLOR_DIM,
		)
		if app.statusLen > 0 {
			UIText(fmt.ctprintf("%s", AppStatusString(app)), panel.x+40, panel.y+164, UI_COLOR_GOLD)
		}
	}

	AppDrawLobbySeatMenu :: proc(app: ^App) {
		targetCount := AppLobbySeatTargetCount(app)
		count := targetCount + 1
		panel := MenuOverlayPanelRect(count, MENU_OVERLAY_BACK_GAP)
		peerName: cstring = "PLAYER"
		if app.lobbySeatPeer >= 0 && app.lobbySeatPeer < len(app.net.peers) {
			peer := &app.net.peers[app.lobbySeatPeer]
			peerName = fmt.ctprintf("%s", string(peer.name[:int(peer.nameLen)]))
		}
		MenuDrawCenteredOverlay(panel, "MOVE PLAYER", peerName, UI_COLOR_GOLD)
		s := MenuScale()
		mouse := InputMousePosition()
		currentKingdom := -1
		if app.lobbySeatPeer >= 0 && app.lobbySeatPeer < len(app.net.peers) {
			currentKingdom = app.net.peers[app.lobbySeatPeer].kingdom
		}
		for index in 0..<targetCount {
			kingdom := AppLobbySeatTargetKingdom(app, index)
			if kingdom < 0 do continue
			row := MenuOverlayItemRect(panel, index)
			hovered := rl.CheckCollisionPointRec(mouse, row)
			MenuRowBackground(row, hovered)
			swatch := rl.Rectangle{row.x+14*s, row.y+(row.height-24*s)*0.5, 24*s, 24*s}
			if app.world != nil {
				rl.DrawRectangleRec(swatch, app.world.kingdomColors[kingdom])
			}
			rl.DrawRectangleLinesEx(swatch, 1, UI_COLOR_BORDER)
			label := fmt.ctprintf("SEAT %d", kingdom+1)
			UIDrawTextLocalized(
				UITitleFont(),
				label,
				rl.Vector2{row.x+50*s, row.y+(row.height-20*s)*0.5-1*s},
				20*s,
				1,
				hovered ? UI_COLOR_GOLD : UI_COLOR_TEXT,
			)
			tag: cstring
			tagColor := UI_COLOR_DIM
			if kingdom == currentKingdom {
				tag = "CURRENT"
				tagColor = UI_COLOR_GOLD
			} else if AppLobbyOccupantPeer(app, kingdom) >= 0 {
				tag = "SWAP"
			} else {
				tag = "AI"
			}
			MenuTextRight(
				tag,
				row.x+row.width-16*s,
				row.y+(row.height-18*s)*0.5,
				16*s,
				tagColor,
			)
		}
		MenuDrawOverlayBackDivider(panel, count)
		backRow := MenuOverlayItemRect(panel, targetCount, true)
		MenuButton(backRow, "BACK", rl.CheckCollisionPointRec(mouse, backRow), true, true)
	}

	AppDrawHostLobby :: proc(app: ^App) {
		MenuDrawBackdrop(app)
		MenuDrawDim(140)
		layout := AppLobbyLayout()
		s := layout.scale
		panel := layout.panel
		MenuDrawPanelFrame(panel)
		MenuDrawPanelTitle("HOSTING MATCH", panel)
		subtitle: cstring = "Drag players onto seats or click a player to move them."
		if app.hostLoad {
			subtitle = "Loaded match: colours are locked. Drag players or click to move them."
		}
		MenuText(subtitle, layout.leftX, panel.y+74*s, 16*s, UI_COLOR_DIM)
		MenuText("SEATS", layout.leftX, layout.top-26*s, 18*s, UI_COLOR_GOLD)
		MenuText("PLAYERS", layout.rightX, layout.top-26*s, 18*s, UI_COLOR_GOLD)

		hostKingdom := AppLobbyHostSeat(app)
		seatCount := AppLobbySeatCount(app)
		mouse := InputMousePosition()
		for ordinal in 0..<seatCount {
			kingdom := AppLobbySeatKingdom(app, ordinal)
			row := AppLobbySeatRect(layout, ordinal)
			highlight := false
			if app.lobbyDragPeer >= 0 && AppLobbySeatDropValid(app, app.lobbyDragPeer, kingdom) {
				highlight = rl.CheckCollisionPointRec(mouse, row)
			}
			MenuRowBackground(row, highlight)
			swatch := rl.Rectangle{row.x+12*s, row.y+(row.height-28*s)*0.5, 28*s, 28*s}
			if app.world != nil {
				rl.DrawRectangleRec(swatch, app.world.kingdomColors[kingdom])
			}
			rl.DrawRectangleLinesEx(swatch, 1, UI_COLOR_BORDER)
			occupant := AppLobbyOccupantPeer(app, kingdom)
			avatarSteamId: u64
			if kingdom == hostKingdom {
				avatarSteamId = app.net.localSteamId
			} else if occupant >= 0 {
				avatarSteamId = app.net.peers[occupant].steamId
			}
			avatarSize := 28*s
			avatar := rl.Rectangle{row.x+46*s, row.y+(row.height-avatarSize)*0.5, avatarSize, avatarSize}
			if avatarSteamId != 0 {
				rl.DrawRectangleRec(avatar, UI_COLOR_BUTTON_OFF)
				UIDrawTexture(SteamAvatarTexture(avatarSteamId), avatar, rl.WHITE)
				rl.DrawRectangleLinesEx(avatar, 1, UI_COLOR_BORDER)
			}
			label := fmt.ctprintf("SEAT %d", kingdom+1)
			UIDrawTextLocalized(
				UITitleFont(),
				label,
				rl.Vector2{row.x+84*s, row.y+(row.height-20*s)*0.5-1*s},
				20*s,
				1,
				UI_COLOR_TEXT,
			)
			if kingdom == hostKingdom {
				MenuTextRight(
					"YOU",
					row.x+row.width-16*s,
					row.y+(row.height-18*s)*0.5,
					18*s,
					UI_COLOR_GOLD,
				)
			} else if occupant >= 0 {
				peer := &app.net.peers[occupant]
				name := fmt.ctprintf("%s", string(peer.name[:int(peer.nameLen)]))
				MenuTextRight(
					name,
					row.x+row.width-16*s,
					row.y+(row.height-18*s)*0.5,
					18*s,
					peer.ready ? UI_COLOR_TEXT : UI_COLOR_DIM,
				)
			} else {
				length := int(app.net.seatNameLens[kingdom])
				if length > 0 {
					reserved := fmt.ctprintf(
						"%s  OPEN",
						string(app.net.seatNames[kingdom][:length]),
					)
					MenuTextRight(
						reserved,
						row.x+row.width-16*s,
						row.y+(row.height-18*s)*0.5,
						18*s,
						UI_COLOR_DIM,
					)
				} else {
					MenuTextRight(
						"AI",
						row.x+row.width-16*s,
						row.y+(row.height-18*s)*0.5,
						18*s,
						UI_COLOR_DIM,
					)
				}
			}
		}

		players, playerCount := AppLobbyPlayers(app)
		if playerCount == 0 {
			MenuText("No remote players yet.", layout.rightX, layout.top+8*s, 18*s, UI_COLOR_DIM)
		}
		for ordinal in 0..<playerCount {
			peerIndex := players[ordinal]
			peer := &app.net.peers[peerIndex]
			row := AppLobbyPlayerRect(layout, ordinal)
			dragging := app.lobbyDragPeer == peerIndex && InputMouseDown(.LEFT)
			hovered := !peer.spectator && app.lobbySeatPeer < 0 &&
				rl.CheckCollisionPointRec(mouse, row)
			MenuRowBackground(row, dragging || hovered)
			name := fmt.ctprintf("%s", string(peer.name[:int(peer.nameLen)]))
			playerAvatarSize := 28*s
			playerAvatar := rl.Rectangle{
				row.x+8*s,
				row.y+(row.height-playerAvatarSize)*0.5,
				playerAvatarSize,
				playerAvatarSize,
			}
			if peer.steamId != 0 {
				rl.DrawRectangleRec(playerAvatar, UI_COLOR_BUTTON_OFF)
				UIDrawTexture(SteamAvatarTexture(peer.steamId), playerAvatar, rl.WHITE)
				rl.DrawRectangleLinesEx(playerAvatar, 1, UI_COLOR_BORDER)
			}
			UIDrawTextLocalized(
				UITitleFont(),
				name,
				rl.Vector2{row.x+44*s, row.y+(row.height-18*s)*0.5-1*s},
				18*s,
				1,
				dragging || hovered ? UI_COLOR_GOLD : UI_COLOR_TEXT,
			)
			tag: cstring
			if peer.spectator {
				tag = "SPECTATOR"
			} else {
				tag = fmt.ctprintf("SEAT %d", peer.kingdom+1)
			}
			MenuTextRight(
				tag,
				row.x+row.width-14*s,
				row.y+(row.height-16*s)*0.5,
				16*s,
				UI_COLOR_DIM,
			)
		}

		if SteamReady() {
			friendsTop := AppLobbyFriendsTop(layout)
			MenuText("STEAM FRIENDS", layout.rightX, friendsTop-26*s, 18*s, UI_COLOR_GOLD)
			friends := SteamOnlineFriends()
			visible := min(len(friends), STEAM_LOBBY_FRIEND_ROWS)
			if visible == 0 {
				MenuText("No online friends.", layout.rightX, friendsTop+8*s, 16*s, UI_COLOR_DIM)
			}
			for ordinal in 0..<visible {
				friend := friends[ordinal]
				row := AppLobbyFriendRect(layout, ordinal)
				hovered := rl.CheckCollisionPointRec(mouse, row)
				MenuRowBackground(row, hovered)
				friendAvatarSize := 26*s
				avatar := rl.Rectangle{
					row.x+6*s,
					row.y+(row.height-friendAvatarSize)*0.5,
					friendAvatarSize,
					friendAvatarSize,
				}
				rl.DrawRectangleRec(avatar, UI_COLOR_BUTTON_OFF)
				UIDrawTexture(SteamAvatarTexture(friend.steamId), avatar, rl.WHITE)
				rl.DrawRectangleLinesEx(avatar, 1, UI_COLOR_BORDER)
				MenuText(
					cstring(&friend.name[0]),
					row.x+friendAvatarSize+14*s,
					row.y+(row.height-16*s)*0.5,
					16*s,
					hovered ? UI_COLOR_GOLD : UI_COLOR_TEXT,
				)
				MenuTextRight(
					SteamFriendStatusLabel(friend.status),
					row.x+row.width-10*s,
					row.y+(row.height-14*s)*0.5,
					14*s,
					hovered ? UI_COLOR_GOLD : UI_COLOR_DIM,
				)
			}
			MenuSmallButton(AppLobbyInviteRect(layout), "INVITE FRIENDS", false, true)
		}

		if app.lobbyDragPeer >= 0 && app.lobbyDragPeer < len(app.net.peers) &&
			InputMouseDown(.LEFT) {
			peer := &app.net.peers[app.lobbyDragPeer]
			name := fmt.ctprintf("%s", string(peer.name[:int(peer.nameLen)]))
			MenuText(name, mouse.x+12*s, mouse.y-12*s, 18*s, UI_COLOR_GOLD)
		}

		if app.statusLen > 0 {
			MenuText(
				fmt.ctprintf("%s", AppStatusString(app)),
				layout.leftX,
				panel.y+panel.height-94*s,
				16*s,
				UI_COLOR_DIM,
			)
		}
		startReady := AppLobbyCanStart(app)
		MenuActionButton(AppLobbyStartRect(panel), "START MATCH", true, startReady)
		MenuActionButton(AppLobbyCancelRect(panel), "CANCEL", false, true)
		if !startReady && !app.startRequested {
			cancel := AppLobbyCancelRect(panel)
			MenuText(
				"At least one ready remote player is required.",
				cancel.x+cancel.width+18*s,
				panel.y+panel.height-56*s,
				16*s,
				UI_COLOR_DIM,
			)
		}
		if app.lobbySeatPeer >= 0 {
			AppDrawLobbySeatMenu(app)
		}
	}

	AppDrawConnecting :: proc(app: ^App) {
		MenuDrawBackdrop(app)
		panel := AppDialogPanelRect()
		AppDrawDialogPanel(panel, "CONNECTING", "Joining through the relay.")
		UIText(
			fmt.ctprintf("MATCH #%d", app.net.matchId),
			panel.x+40,
			panel.y+116,
			UI_COLOR_TEXT,
		)
		UIText(
			fmt.ctprintf("RELAY  %s", app.relayUrl),
			panel.x+40,
			panel.y+152,
			UI_COLOR_DIM,
		)
		UIText(AppConnectingStatusText(app), panel.x+40, panel.y+200, UI_COLOR_GOLD)
		AppDrawMenuButton(AppJoinBackRect(panel), "BACK", true, false, false)
	}

	AppDrawMenuButton :: proc(
		rect: rl.Rectangle,
		label: cstring,
		enabled: bool,
		selected: bool,
		primary: bool,
	) {
		mouse := InputMousePosition()
		hovered := enabled && rl.CheckCollisionPointRec(mouse, rect)
		background := UI_COLOR_BUTTON
		if hovered do background = UI_COLOR_BUTTON_HOVER
		if selected do background = UI_COLOR_HEADER
		if !enabled do background = UI_COLOR_BUTTON_OFF

		rl.DrawRectangleRec(rect, background)
		border := UI_COLOR_BORDER
		if selected || (hovered && primary) do border = UI_COLOR_GOLD
		rl.DrawRectangleLinesEx(rect, 2, border)
		if primary {
			rl.DrawRectangleRec(
				rl.Rectangle{rect.x+4, rect.y+rect.height-4, rect.width-8, 2},
				selected || hovered ? UI_COLOR_GOLD : UI_COLOR_DIVIDER,
			)
		}

		color := enabled ? UI_COLOR_TEXT : UI_COLOR_DISABLED_TEXT
		if selected do color = UI_COLOR_GOLD
		AppDrawTextCentered(
			UIFont(),
			UI_TEXT_SIZE,
			1,
			label,
			rect.x+rect.width*0.5,
			rect.y+(rect.height-UI_TEXT_SIZE)*0.5,
			color,
		)
	}

	AppDrawTextCentered :: proc(
		font: rl.Font,
		size: f32,
		spacing: f32,
		text: cstring,
		centerX, y: f32,
		color: rl.Color,
	) {
		text := Loc(text)
		width := rl.MeasureTextEx(font, text, size, spacing).x
		UIDrawTextLocalized(font, text, rl.Vector2{centerX-width*0.5, y}, size, spacing, color)
	}
}

// --- result overlay ---------------------------------------------------------

AppDrawResultOverlay :: proc(app: ^App) {
	title: cstring
	subtitle: cstring
	accent := UI_COLOR_GOLD
	winner := app.world.winnerKingdom
	winnerName: cstring = "No kingdom remains"
	if winner >= 0 && app.world.kingdomUsed[winner] {
		winnerName = NameKingdomCString(app.world, winner)
	}

	switch app.result {
	case .Victory:
		title = "VICTORY"
		subtitle = "The realm is yours."
	case .Defeat:
		title = "DEFEAT"
		subtitle = "Your kingdom has fallen."
		accent = UI_COLOR_ATTACK
	case .OtherWinner:
		title = "A KINGDOM PREVAILS"
		subtitle = fmt.ctprintf("%s rules what remains.", winnerName)
	case .None:
		title = "THE WAR ENDS"
		subtitle = winnerName
	}

	s := MenuScale()
	panel := MenuOverlayPanelRect(len(APP_RESULT_LABELS), APP_RESULT_PANEL_EXTRA)
	MenuDrawCenteredOverlay(panel, title, subtitle, accent)
	for label, index in APP_RESULT_LABELS {
		MenuButton(MenuOverlayItemRect(panel, index), label, app.menu.focus == index)
	}
	when !DEMO {
		MenuTextCentered(
			"Continue watching hands every kingdom",
			panel.x+panel.width*0.5,
			panel.y+316*s,
			16*s,
			UI_COLOR_DIM,
		)
		MenuTextCentered(
			"to the AI and reveals the map.",
			panel.x+panel.width*0.5,
			panel.y+336*s,
			16*s,
			UI_COLOR_DIM,
		)
	}
}


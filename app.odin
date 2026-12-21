package main

import rl "vendor:raylib"
import "core:fmt"
import "core:sync"
import "core:thread"
import "core:time"
import wsserver "wsServer"

AppState :: enum {
	MainMenu,
	NewGame,
	JoinGame,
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
}

GameResult :: enum {
	None,
	Victory,
	Defeat,
	OtherWinner,
}

AIPlayer :: struct {}
RemotePlayer :: struct {}
LocalPlayer :: struct {}

PlayerSlot :: union {
	AIPlayer,
	RemotePlayer,
	LocalPlayer,
}

NewGameConfig :: struct {
	playerCount:  int,
	slots:        [KINGDOMS_CAPACITY]PlayerSlot,
	colorIndex:   int,
	spectator:    bool,
	mapSizeIndex: int,
	seed:         u64,
}

AppMapSize :: struct {
	label: cstring,
	tiles: int,
}

APP_MAP_SIZES := [3]AppMapSize {
	{"SMALL", 512},
	{"STANDARD", 768},
	{"LARGE", 1024},
}

APP_MAX_PLAYERS :: NET_MAX_PLAYERS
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

App :: struct {
	state:           AppState,
	overlay:         AppOverlay,
	result:          GameResult,
	resultHandled:   bool,
	quitRequested:   bool,
	config:          NewGameConfig,
	displayName:     string,
	joinSpectator:   bool,
	world:           ^World,
	view:            WorldView,
	hasGame:         bool,
	crazyWorld:      bool,
	menuTime:        f32,
	net:              Network,
	joinAddress:      [64]u8,
	joinAddressLen:   int,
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
	app := App{
		state = .MainMenu,
		config = NewGameConfig{
			playerCount = 1,
			colorIndex = 0,
			mapSizeIndex = 2,
			seed = AppNewSeed(),
		},
	}
	for index in 0 ..< KINGDOMS_CAPACITY {
		app.config.slots[index] = AIPlayer{}
	}
	app.config.slots[0] = LocalPlayer{}
	defaultAddress := "1"
	copy(app.joinAddress[:], defaultAddress)
	app.joinAddressLen = len(defaultAddress)
	app.masterUrl, app.relayUrl, app.advertiseAddress, app.tlsCaCertPath, app.displayName, app.joinSpectator = RestConfigFromArgs()
	if len(app.displayName) == 0 do app.displayName = "Player"
	if len(app.displayName) > PLAYER_NAME_MAX do app.displayName = app.displayName[:PLAYER_NAME_MAX]
	TlsClientConfigure(app.tlsCaCertPath)
	app.restWorker = new(RestWorker)
	if !RestWorkerInit(app.restWorker) {
		free(app.restWorker)
		app.restWorker = nil
	}
	NetworkInit(&app.net)
	app.net.localNameLen = u8(len(app.displayName))
	copy(app.net.localName[:int(app.net.localNameLen)], app.displayName[:int(app.net.localNameLen)])
	app.net.localSpectator = app.joinSpectator
	return app
}

AppSetStatus :: proc(app: ^App, message: string) {
	length := min(len(message), len(app.statusMessage))
	copy(app.statusMessage[:], message[:length])
	app.statusLen = length
}

AppStatusString :: proc(app: ^App) -> string {
	return string(app.statusMessage[:app.statusLen])
}

AppSetNotice :: proc(app: ^App, message: string, duration: f32) {
	length := min(len(message), len(app.noticeMessage))
	copy(app.noticeMessage[:], message[:length])
	app.noticeLen = length
	app.noticeUntil = app.menuTime+duration
}

AppNewSeed :: proc() -> u64 {
	now := time.to_unix_nanoseconds(time.now())
	salt := rl.GetRandomValue(0, max(i32))
	return u64(now) ~ (u64(salt) << 32)+0x9E3779B97F4A7C15
}

AppDeinit :: proc(app: ^App) {
	if app.restWorker != nil {
		RestWorkerDeinit(app.restWorker)
		free(app.restWorker)
		app.restWorker = nil
	}
	AppEndGame(app)
	NetworkDeinit(&app.net)
	WorldUIDeinit()
}

AppEndGame :: proc(app: ^App) {
	AppResyncJobCancel(app)
	SnapshotRingDeinit(&app.snapshots)
	NetworkStop(&app.net)
	app.matchId = 0
	app.matchReported = false
	app.hostKey = {}
	app.hostKeyLen = 0
	app.lobbyCount = 0
	app.noticeLen = 0
	app.wasDesynced = false
	app.startRequested = false
	app.startRetryAt = 0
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

AppStartGame :: proc(app: ^App) -> bool {
	if app.config.playerCount < 2 do return false
	AppEndGame(app)

	size := APP_MAP_SIZES[clamp(app.config.mapSizeIndex, 0, len(APP_MAP_SIZES)-1)].tiles
	if app.crazyWorld do size = CRAZY_WORLD_MAP_SIZE
	settings := WorldGenerationSettingsForMatch(app.config.seed, size)

	world := new(World)
	kingdomCount := clamp(app.config.playerCount, 2, APP_MAX_PLAYERS)
	remoteKingdoms := 0
	for slot in 0 ..< kingdomCount {
		if _, isRemote := app.config.slots[slot].(RemotePlayer); isRemote {
			remoteKingdoms += 1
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

	localKingdom := app.config.spectator ? -1 : 0
	humanKingdoms: bit_set[0..<KINGDOMS_CAPACITY]
	if localKingdom >= 0 do humanKingdoms += {localKingdom}
	for slot in 0 ..< kingdomCount {
		if _, isRemote := app.config.slots[slot].(RemotePlayer); isRemote {
			humanKingdoms += {slot}
		}
	}
	localColor := KINGDOM_COLOR_PALETTE[
		clamp(app.config.colorIndex, 0, len(KINGDOM_COLOR_PALETTE)-1)
	]
	AssignKingdomColors(localKingdom, localColor, &world.kingdomColors)
	// Non-human kingdoms get a random AI brain from the match seed.
	WorldConfigureGame(world, humanKingdoms, localKingdom, app.config.spectator)
	// The host owns every AI brain, including learned policies.
	WorldInstallLearnedBrains(world)
	FogUpdate(world)
	SessionLog(world)

	if hostNetworked {
		if len(app.masterUrl) == 0 || len(app.relayUrl) == 0 {
			WorldDeinit(world)
			free(world)
			AppSetStatus(app, "Master and relay servers are required to host.")
			return false
		}
		humanMask := 0
		humanCount := 0
		for kingdom in 0 ..< KINGDOMS_CAPACITY {
			if kingdom in humanKingdoms {
				humanMask |= 1 << uint(kingdom)
				humanCount += 1
			}
		}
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
		app.view = WorldViewInit(world)
		app.hasGame = true
		app.matchId = 0
		app.matchReported = false
		app.hostKey = {}
		app.hostKeyLen = 0
		app.state = .HostStarting
		app.overlay = .None
		app.result = .None
		app.resultHandled = false
		AppSetStatus(app, "Registering match with the master server...")
		return true
	}

	app.world = world
	app.view = WorldViewInit(world)
	app.hasGame = true
	app.state = .Playing
	app.overlay = .None
	app.result = .None
	app.resultHandled = false
	return true
}

AppStartNetworkClient :: proc(app: ^App) -> bool {
	config := app.net.clientConfig
	if config.protocolVersion != SESSION_PROTOCOL_VERSION do return false
	if config.width == 0 || config.width != config.height do return false
	size := int(config.width)
	settings := WorldGenerationSettingsForMatch(config.seed, size)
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
	WorldConfigureRemoteGame(world, config.humanKingdoms, localKingdom, spectator)
	FogUpdate(world)
	world.networkActive = true
	world.networkHost = false
	world.networkTickAllowed = false

	app.world = world
	app.view = WorldViewInit(world)
	app.hasGame = true
	app.state = .Playing
	app.overlay = .None
	app.result = .None
	app.resultHandled = false
	app.net.clientPhase = .World
	SessionLog(world)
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
		settings := WorldGenerationSettingsForMatch(job.config.seed, int(job.config.width))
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
		WorldConfigureRemoteGame(
			newWorld,
			job.config.humanKingdoms,
			job.localKingdom,
			job.config.spectator,
		)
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
		for job.tick <= job.target {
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
	settings := WorldGenerationSettingsForMatch(config.seed, int(config.width))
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

AppPollRestWorker :: proc(app: ^App) {
	if app.restWorker == nil do return
	registerId: i64
	registerKey: [wsserver.RELAY_TOKEN_BYTES]u8
	registerOk, registerDone := RestWorkerTakeRegister(app.restWorker, &registerId, registerKey[:])
	if registerDone && app.state == .HostStarting {
		if !registerOk {
			AppEndGame(app)
			app.state = .NewGame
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
			app.state = .NewGame
			AppSetStatus(app, "Could not reach the relay server.")
			return
		}
		app.state = .HostLobby
		AppSetStatus(app, "Waiting for remote players...")
		return
	}
	startOk, startDone := RestWorkerTakeStart(app.restWorker)
	if startDone && app.state == .HostLobby && app.startRequested {
		app.startRequested = false
		if startOk {
			app.startRetryAt = 0
			NetworkHostBeginMatch(&app.net)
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
						AppSetStatus(app, "No open matches.")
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

AppUpdate :: proc(app: ^App, deltaTime: f32) {
	app.menuTime += deltaTime
	AppPollRestWorker(app)

	switch app.state {
	case .MainMenu, .NewGame:
		AppMenuUpdate(app)
	case .JoinGame:
		AppJoinUpdate(app)
	case .HostStarting:
	case .HostLobby:
		AppHostLobbyUpdate(app)
	case .Connecting:
		AppConnectingUpdate(app)
	case .Playing:
		if !app.hasGame do return
		if app.overlay == .Result {
			AppResultOverlayUpdate(app)
			return
		}
		if app.overlay == .Pause {
			AppPauseOverlayUpdate(app)
			return
		}
		if app.overlay == .SpectatorPause {
			AppPauseOverlayUpdate(app)
			return
		}
		if app.overlay == .ConnectionLost {
			AppConnectionLostOverlayUpdate(app)
			return
		}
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

		if !app.world.networkActive && rl.IsKeyPressed(.ESCAPE) {
			if WorldIsSpectating(app.world) {
				app.overlay = .SpectatorPause
				return
			}
			if app.view.ui.command == .Inspect && app.view.ui.selection.kind == .None &&
				app.view.ui.panel == .None {
				app.overlay = .Pause
				return
			}
		}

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
		worldStamp := ProfilerBegin("World")
		WorldUpdate(app.world, deltaTime)
		ProfilerEnd(worldStamp)
		if app.world.networkActive && app.world.playerKingdom >= 0 &&
			app.world.observerKingdom >= 0 && !app.world.kingdomUsed[app.world.playerKingdom] {
			app.world.observerKingdom = -1
			FogUpdate(app.world)
		}
		if app.world.gameOver && !app.resultHandled {
			app.resultHandled = true
			app.result = AppResultFromWorld(app.world)
			app.overlay = .Result
			AppReportMatchResult(app)
			return
		}
		viewStamp := ProfilerBegin("View")
		WorldViewUpdate(app.world, &app.view, deltaTime)
		ProfilerEnd(viewStamp)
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
}

AppDraw :: proc(app: ^App) {
	switch app.state {
	case .MainMenu, .NewGame:
		AppMenuDraw(app)
	case .JoinGame:
		AppDrawJoin(app)
	case .HostStarting:
		AppDrawHostStarting(app)
	case .HostLobby:
		AppDrawHostLobby(app)
	case .Connecting:
		AppDrawConnecting(app)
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
		switch app.overlay {
		case .Result:
			AppDrawResultOverlay(app)
		case .Pause:
			AppDrawPausePanel("PAUSED", "The realm waits.", "RESUME")
		case .SpectatorPause:
			AppDrawPausePanel("SPECTATING", "The simulation continues without you.", "RESUME WATCHING")
		case .ConnectionLost:
			AppDrawConnectionLostOverlay(app)
		case .None:
		}
	}
}

// --- menu layout ------------------------------------------------------------

AppMainMenuButtonRects :: proc() -> (newGame, joinGame, quit: rl.Rectangle) {
	screenWidth := f32(rl.GetScreenWidth())
	screenHeight := f32(rl.GetScreenHeight())
	width: f32 = 360
	height: f32 = 58
	x := (screenWidth-width)*0.5
	newGame = rl.Rectangle{x, screenHeight*0.50, width, height}
	joinGame = rl.Rectangle{x, screenHeight*0.50+height+16, width, height}
	quit = rl.Rectangle{x, screenHeight*0.50+2*(height+16), width, height}
	return
}

AppDialogPanelRect :: proc() -> rl.Rectangle {
	screenWidth := f32(rl.GetScreenWidth())
	screenHeight := f32(rl.GetScreenHeight())
	width: f32 = 640
	height: f32 = 540
	return rl.Rectangle{(screenWidth-width)*0.5, (screenHeight-height)*0.5, width, height}
}

AppJoinAddressRect :: proc(panel: rl.Rectangle) -> rl.Rectangle {
	return rl.Rectangle{panel.x+40, panel.y+144, panel.width-80, 46}
}

AppJoinConnectRect :: proc(panel: rl.Rectangle) -> rl.Rectangle {
	return rl.Rectangle{panel.x+40, panel.y+206, 190, 44}
}

AppJoinFindRect :: proc(panel: rl.Rectangle) -> rl.Rectangle {
	return rl.Rectangle{panel.x+250, panel.y+206, 220, 44}
}

AppJoinBackRect :: proc(panel: rl.Rectangle) -> rl.Rectangle {
	return rl.Rectangle{panel.x+40, panel.y+panel.height-76, 160, 48}
}

AppJoinLobbyRowRect :: proc(panel: rl.Rectangle, index: int) -> rl.Rectangle {
	return rl.Rectangle{panel.x+40, panel.y+312+f32(index)*36, panel.width-80, 30}
}

AppHostCancelRect :: proc(panel: rl.Rectangle) -> rl.Rectangle {
	return rl.Rectangle{panel.x+40, panel.y+panel.height-76, 200, 48}
}

AppSetupPanelRect :: proc() -> rl.Rectangle {
	screenWidth := f32(rl.GetScreenWidth())
	screenHeight := f32(rl.GetScreenHeight())
	width := min(1040, screenWidth-80)
	height := min(680, screenHeight-60)
	return rl.Rectangle{(screenWidth-width)*0.5, (screenHeight-height)*0.5, width, height}
}

AppSetupMapRect :: proc(panel: rl.Rectangle, index: int) -> rl.Rectangle {
	return rl.Rectangle{panel.x+40+f32(index)*128, panel.y+140, 118, 42}
}

AppSetupSeedButtonRect :: proc(panel: rl.Rectangle) -> rl.Rectangle {
	return rl.Rectangle{panel.x+260, panel.y+224, 150, 38}
}

AppSetupColorRect :: proc(panel: rl.Rectangle, index: int) -> rl.Rectangle {
	return rl.Rectangle{panel.x+40+f32(index)*46, panel.y+312, 40, 40}
}

AppSetupSpectateRect :: proc(panel: rl.Rectangle) -> rl.Rectangle {
	return rl.Rectangle{panel.x+40, panel.y+380, 150, 38}
}

AppSetupPlayerRowRect :: proc(panel: rl.Rectangle, index: int) -> rl.Rectangle {
	return rl.Rectangle{panel.x+panel.width-500, panel.y+148+f32(index)*60, 460, 52}
}

AppSetupPlayerToggleRect :: proc(row: rl.Rectangle) -> rl.Rectangle {
	return rl.Rectangle{row.x+250, row.y+9, 110, 34}
}

AppSetupPlayerRemoveRect :: proc(row: rl.Rectangle) -> rl.Rectangle {
	return rl.Rectangle{row.x+row.width-44, row.y+9, 34, 34}
}

AppSetupAddRect :: proc(panel: rl.Rectangle) -> rl.Rectangle {
	return rl.Rectangle{panel.x+panel.width-500, panel.y+448, 180, 40}
}

AppSetupStartRect :: proc(panel: rl.Rectangle) -> rl.Rectangle {
	return rl.Rectangle{panel.x+40, panel.y+panel.height-72, 280, 50}
}

AppSetupBackRect :: proc(panel: rl.Rectangle) -> rl.Rectangle {
	return rl.Rectangle{panel.x+340, panel.y+panel.height-72, 150, 50}
}

AppResultButtonRects :: proc(panel: rl.Rectangle) -> [3]rl.Rectangle {
	width: f32 = (panel.width-2*24-2*12)/3
	y := panel.y+panel.height-78
	return [3]rl.Rectangle{
		{panel.x+24, y, width, 50},
		{panel.x+24+width+12, y, width, 50},
		{panel.x+24+2*(width+12), y, width, 50},
	}
}

AppResultPanelRect :: proc() -> rl.Rectangle {
	screenWidth := f32(rl.GetScreenWidth())
	screenHeight := f32(rl.GetScreenHeight())
	width: f32 = 760
	height: f32 = 430
	return rl.Rectangle{(screenWidth-width)*0.5, (screenHeight-height)*0.5, width, height}
}

AppSpectatorPanelRect :: proc() -> rl.Rectangle {
	screenWidth := f32(rl.GetScreenWidth())
	screenHeight := f32(rl.GetScreenHeight())
	width: f32 = 540
	height: f32 = 300
	return rl.Rectangle{(screenWidth-width)*0.5, (screenHeight-height)*0.5, width, height}
}

// --- menu input -------------------------------------------------------------

AppSetupCanStart :: proc(config: NewGameConfig) -> bool {
	return config.playerCount >= 2
}

AppSetupToggleSpectator :: proc(config: ^NewGameConfig) {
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

AppMenuUpdate :: proc(app: ^App) {
	if app.state == .MainMenu {
		newGame, joinGame, quit := AppMainMenuButtonRects()
		if AppMenuClicked(newGame, true) {
			AppSetStatus(app, "")
			app.state = .NewGame
			return
		}
		if AppMenuClicked(joinGame, true) {
			app.lobbyCount = 0
			AppSetStatus(app, "")
			AppRefreshLobbies(app, false)
			app.state = .JoinGame
			return
		}
		if AppMenuClicked(quit, true) do app.quitRequested = true
		return
	}

	if rl.IsKeyPressed(.ESCAPE) {
		app.state = .MainMenu
		return
	}

	panel := AppSetupPanelRect()
	for index in 0 ..< len(APP_MAP_SIZES) {
		if AppMenuClicked(AppSetupMapRect(panel, index), true) {
			app.config.mapSizeIndex = index
			return
		}
	}
	if AppMenuClicked(AppSetupSeedButtonRect(panel), true) {
		app.config.seed = AppNewSeed()
		return
	}
	if !app.config.spectator {
		for index in 0 ..< len(KINGDOM_COLOR_PALETTE) {
			if AppMenuClicked(AppSetupColorRect(panel, index), true) {
				app.config.colorIndex = index
				return
			}
		}
	}
	if AppMenuClicked(AppSetupSpectateRect(panel), true) {
		AppSetupToggleSpectator(&app.config)
		return
	}
	if AppMenuClicked(AppSetupAddRect(panel), app.config.playerCount < APP_MAX_PLAYERS) {
		app.config.slots[app.config.playerCount] = AIPlayer{}
		app.config.playerCount += 1
		return
	}
	for index in 0 ..< app.config.playerCount {
		row := AppSetupPlayerRowRect(panel, index)
		localSlot := !app.config.spectator && index == 0
		if localSlot do continue
		if AppMenuClicked(AppSetupPlayerToggleRect(row), true) {
			if _, isAI := app.config.slots[index].(AIPlayer); isAI {
				app.config.slots[index] = RemotePlayer{}
			} else {
				app.config.slots[index] = AIPlayer{}
			}
			return
		}
		if AppMenuClicked(AppSetupPlayerRemoveRect(row), app.config.playerCount > 1) {
			AppSetupRemoveSlot(&app.config, index)
			return
		}
	}
	if AppMenuClicked(AppSetupStartRect(panel), AppSetupCanStart(app.config)) {
		_ = AppStartGame(app)
		return
	}
	if AppMenuClicked(AppSetupBackRect(panel), true) {
		app.state = .MainMenu
	}
}

AppJoinUpdate :: proc(app: ^App) {
	if rl.IsKeyPressed(.ESCAPE) {
		app.state = .MainMenu
		return
	}
	if !app.lobbyFetchPending && app.menuTime >= app.lobbyRefreshAt {
		AppRefreshLobbies(app, true)
	}
	for {
		character := rl.GetCharPressed()
		if character <= 0 do break
		if character >= '0' && character <= '9' && app.joinAddressLen < len(app.joinAddress) {
			app.joinAddress[app.joinAddressLen] = u8(character)
			app.joinAddressLen += 1
		}
	}
	if rl.IsKeyPressed(.BACKSPACE) && app.joinAddressLen > 0 {
		app.joinAddressLen -= 1
	}
	panel := AppDialogPanelRect()
	connectPressed := rl.IsKeyPressed(.ENTER) ||
		AppMenuClicked(AppJoinConnectRect(panel), app.joinAddressLen > 0)
	if connectPressed && app.joinAddressLen > 0 {
		AppSetStatus(app, "")
		matchId, valid := RestParseMatchId(string(app.joinAddress[:app.joinAddressLen]))
		if !valid {
			AppSetStatus(app, "Enter a valid match id.")
			return
		}
		if len(app.relayUrl) == 0 {
			AppSetStatus(app, "Relay server is not configured.")
			return
		}
		if NetworkClientStart(&app.net, matchId, app.relayUrl) {
			app.state = .Connecting
		} else {
			AppSetStatus(app, "Could not open the relay connection.")
		}
		return
	}
	if AppMenuClicked(AppJoinFindRect(panel), true) {
		AppRefreshLobbies(app, false)
		return
	}
	for index in 0 ..< app.lobbyCount {
		if AppMenuClicked(AppJoinLobbyRowRect(panel, index), true) {
			lobby := &app.lobbies[index]
			text := fmt.bprintf(app.joinAddress[:], "%d", lobby.id)
			app.joinAddressLen = len(text)
			AppSetStatus(app, "Game selected. Press JOIN.")
			return
		}
	}
	if AppMenuClicked(AppJoinBackRect(panel), true) {
		app.state = .MainMenu
	}
}

AppHostLobbyUpdate :: proc(app: ^App) {
	if app.world == nil do return
	NetworkProcessInbox(&app.net, app.world)
	NetworkHostUpdateLobby(&app.net, app.world)
	if NetworkHostAllReady(&app.net) {
		if !app.startRequested && app.menuTime >= app.startRetryAt {
			app.startRequested = true
			if !RestWorkerEnqueueStart(
				app.restWorker,
				app.masterUrl,
				app.matchId,
				app.hostKey[:app.hostKeyLen],
			) {
				app.startRequested = false
				app.startRetryAt = app.menuTime+2.0
				AppSetStatus(app, "Could not reach the master server.")
			} else {
				AppSetStatus(app, "Starting match...")
			}
		}
		if app.startRequested do return
	}
	if app.net.relayErrorSet {
		AppSetStatus(app, "The relay rejected this match.")
	} else if app.net.role == .Host && !NetworkHostRunning(&app.net) {
		AppSetStatus(app, "Relay connection failed.")
	}
	panel := AppDialogPanelRect()
	if AppMenuClicked(AppHostCancelRect(panel), true) || rl.IsKeyPressed(.ESCAPE) {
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
		AppEndGame(app)
		app.state = .NewGame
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
	if AppMenuClicked(AppJoinBackRect(panel), true) || rl.IsKeyPressed(.ESCAPE) {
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

AppMenuClicked :: proc(rect: rl.Rectangle, enabled: bool) -> bool {
	if !enabled do return false
	if !rl.CheckCollisionPointRec(rl.GetMousePosition(), rect) do return false
	return rl.IsMouseButtonPressed(.LEFT)
}

// --- result / spectator overlays -------------------------------------------

AppResultOverlayUpdate :: proc(app: ^App) {
	panel := AppResultPanelRect()
	buttons := AppResultButtonRects(panel)
	if AppMenuClicked(buttons[0], true) {
		AppContinueSpectating(app)
		return
	}
	if AppMenuClicked(buttons[1], true) {
		AppEndGame(app)
		app.state = .NewGame
		return
	}
	if AppMenuClicked(buttons[2], true) {
		AppEndGame(app)
		app.state = .MainMenu
	}
}

AppPauseOverlayUpdate :: proc(app: ^App) {
	panel := AppSpectatorPanelRect()
	resume := rl.Rectangle{panel.x+24, panel.y+panel.height-78, (panel.width-60)*0.5, 50}
	menu := rl.Rectangle{
		panel.x+36+(panel.width-60)*0.5,
		panel.y+panel.height-78,
		(panel.width-60)*0.5,
		50,
	}
	if AppMenuClicked(resume, true) {
		app.overlay = .None
		return
	}
	if AppMenuClicked(menu, true) {
		AppEndGame(app)
		app.state = .MainMenu
		return
	}
	if rl.IsKeyPressed(.ESCAPE) {
		app.overlay = .None
	}
}

AppConnectionLostButtonRects :: proc(panel: rl.Rectangle) -> (reconnect, menu: rl.Rectangle) {
	width := (panel.width-60)*0.5
	y := panel.y+panel.height-78
	reconnect = rl.Rectangle{panel.x+24, y, width, 50}
	menu = rl.Rectangle{panel.x+36+width, y, width, 50}
	return
}

AppConnectionLostOverlayUpdate :: proc(app: ^App) {
	panel := AppSpectatorPanelRect()
	reconnectRect, menuRect := AppConnectionLostButtonRects(panel)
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
	if AppMenuClicked(reconnectRect, canReconnect) ||
		(canReconnect && rl.IsKeyPressed(.R)) {
		if NetworkClientResume(&app.net, app.relayUrl) {
			AppSetStatus(app, "Reconnecting...")
		} else {
			AppSetStatus(app, "Could not reconnect.")
		}
		return
	}
	if AppMenuClicked(menuRect, true) || rl.IsKeyPressed(.ESCAPE) {
		AppEndGame(app)
		app.state = .MainMenu
	}
}

AppDrawConnectionLostOverlay :: proc(app: ^App) {
	rl.DrawRectangle(0, 0, rl.GetScreenWidth(), rl.GetScreenHeight(), rl.Color{0, 0, 0, 180})
	panel := AppSpectatorPanelRect()
	rl.DrawRectangleRec(panel, UI_COLOR_BG)
	rl.DrawRectangleLinesEx(panel, 2, UI_COLOR_BORDER)
	rl.DrawRectangleLinesEx(
		rl.Rectangle{panel.x+3, panel.y+3, panel.width-6, panel.height-6},
		1,
		UI_COLOR_BORDER_INNER,
	)
	AppDrawTextCentered(
		UIMenuFont(),
		42,
		2,
		"CONNECTION LOST",
		panel.x+panel.width*0.5,
		panel.y+42,
		UI_COLOR_ATTACK,
	)
	AppDrawTextCentered(
		UIFont(),
		UI_TEXT_SIZE,
		1,
		fmt.ctprintf("%s", AppStatusString(app)),
		panel.x+panel.width*0.5,
		panel.y+104,
		UI_COLOR_DIM,
	)
	reconnectRect, menuRect := AppConnectionLostButtonRects(panel)
	canReconnect := app.world != nil && app.net.role == .Client && app.net.matchId > 0 &&
		app.net.reconnectTokenSet
	AppDrawMenuButton(reconnectRect, "RECONNECT", canReconnect, false, true)
	AppDrawMenuButton(menuRect, "MAIN MENU", true, false, false)
}

// --- menu drawing -----------------------------------------------------------

AppDrawBackdrop :: proc() {
	screenWidth := f32(rl.GetScreenWidth())
	screenHeight := f32(rl.GetScreenHeight())
	rl.DrawRectangleGradientV(
		0,
		0,
		rl.GetScreenWidth(),
		rl.GetScreenHeight(),
		rl.Color{17, 20, 28, 255},
		rl.Color{35, 27, 30, 255},
	)

	barWidth: f32 = 12
	for color, index in KINGDOM_COLOR_PALETTE {
		alpha := u8(32+index*3)
		x := screenWidth-28-f32(index)*18
		rl.DrawRectangleRec(
			rl.Rectangle{x, 0, barWidth, screenHeight},
			rl.Color{color.r, color.g, color.b, alpha},
		)
	}
	rl.DrawRectangleRec(
		rl.Rectangle{0, screenHeight-3, screenWidth, 3},
		rl.Color{UI_COLOR_GOLD.r, UI_COLOR_GOLD.g, UI_COLOR_GOLD.b, 90},
	)
}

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

AppMenuDraw :: proc(app: ^App) {
	AppDrawBackdrop()
	if app.state == .MainMenu {
		AppDrawMainMenu(app)
	} else {
		AppDrawSetup(app)
	}
}

AppDrawJoin :: proc(app: ^App) {
	AppDrawBackdrop()
	panel := AppDialogPanelRect()
	AppDrawDialogPanel(panel, "GAME EXPLORER", "Browse open games or enter a match id.")
	UIText("MATCH ID", panel.x+40, panel.y+118, UI_COLOR_GOLD)
	addressRect := AppJoinAddressRect(panel)
	rl.DrawRectangleRec(addressRect, UI_COLOR_BUTTON_OFF)
	rl.DrawRectangleLinesEx(addressRect, 2, UI_COLOR_GOLD)
	UIText(
		fmt.ctprintf("%s", string(app.joinAddress[:app.joinAddressLen])),
		addressRect.x+14,
		addressRect.y+14,
		UI_COLOR_TEXT,
	)
	AppDrawMenuButton(AppJoinConnectRect(panel), "JOIN", app.joinAddressLen > 0, false, true)
	AppDrawMenuButton(AppJoinFindRect(panel), "REFRESH", true, false, false)
	if app.statusLen > 0 {
		UIText(fmt.ctprintf("%s", AppStatusString(app)), panel.x+40, panel.y+258, UI_COLOR_ATTACK)
	}
	UIText("OPEN GAMES", panel.x+40, panel.y+284, UI_COLOR_GOLD)
	for index in 0 ..< app.lobbyCount {
		lobby := &app.lobbies[index]
		AppDrawMenuButton(
			AppJoinLobbyRowRect(panel, index),
			fmt.ctprintf(
				"#%d  %s  %dx  %d/%d",
				lobby.id,
				string(lobby.name[:lobby.nameLen]),
				lobby.mapSize,
				lobby.players,
				lobby.playerCount,
			),
			true,
			false,
			false,
		)
	}
	AppDrawMenuButton(AppJoinBackRect(panel), "BACK", true, false, false)
}

AppDrawHostStarting :: proc(app: ^App) {
	AppDrawBackdrop()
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

AppDrawHostLobby :: proc(app: ^App) {
	AppDrawBackdrop()
	panel := AppDialogPanelRect()
	AppDrawDialogPanel(panel, "HOSTING MATCH", "Waiting for remote players through the relay.")
	UIText(
		fmt.ctprintf("MATCH #%d", app.matchId),
		panel.x+40,
		panel.y+116,
		UI_COLOR_GOLD,
	)
	UIText(
		fmt.ctprintf("RELAY  %s", app.relayUrl),
		panel.x+40,
		panel.y+156,
		UI_COLOR_TEXT,
	)
	UIText(
		fmt.ctprintf(
			"REMOTE PLAYERS  %d / %d",
			NetworkHostReadyCount(&app.net),
			NetworkHostExpectedCount(&app.net),
		),
		panel.x+40,
		panel.y+200,
		UI_COLOR_GOLD,
	)
	UIText(
		"Other players pick this game in the Game Explorer. AI runs on this host.",
		panel.x+40,
		panel.y+248,
		UI_COLOR_DIM,
	)
	if app.statusLen > 0 {
		UIText(fmt.ctprintf("%s", AppStatusString(app)), panel.x+40, panel.y+292, UI_COLOR_DIM)
	}
	AppDrawMenuButton(AppHostCancelRect(panel), "CANCEL", true, false, false)
}

AppDrawConnecting :: proc(app: ^App) {
	AppDrawBackdrop()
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

AppDrawMainMenu :: proc(app: ^App) {
	screenWidth := f32(rl.GetScreenWidth())
	screenHeight := f32(rl.GetScreenHeight())

	AppDrawTextCentered(
		UIMenuFont(),
		56,
		2,
		"COMPANIA REAL",
		screenWidth*0.5,
		screenHeight*0.24,
		UI_COLOR_GOLD,
	)
	AppDrawTextCentered(
		UIFont(),
		UI_TEXT_SIZE,
		1,
		"A living world of crowns, colonies and carnage.",
		screenWidth*0.5,
		screenHeight*0.24+82,
		UI_COLOR_DIM,
	)
	rl.DrawRectangleRec(
		rl.Rectangle{screenWidth*0.5-220, screenHeight*0.24+122, 440, 2},
		UI_COLOR_DIVIDER,
	)

	newGame, joinGame, quit := AppMainMenuButtonRects()
	AppDrawMenuButton(newGame, "NEW GAME", true, false, true)
	AppDrawMenuButton(joinGame, "JOIN GAME", true, false, true)
	AppDrawMenuButton(quit, "QUIT", true, false, false)

	AppDrawTextCentered(
		UIFont(),
		UI_TEXT_SIZE,
		1,
		"Blood remembers.",
		screenWidth*0.5,
		screenHeight-44,
		UI_COLOR_DISABLED_TEXT,
	)
}

AppDrawSetup :: proc(app: ^App) {
	panel := AppSetupPanelRect()
	rl.DrawRectangleRec(panel, UI_COLOR_BG)
	rl.DrawRectangleLinesEx(panel, 2, UI_COLOR_BORDER)
	rl.DrawRectangleLinesEx(
		rl.Rectangle{panel.x+3, panel.y+3, panel.width-6, panel.height-6},
		1,
		UI_COLOR_BORDER_INNER,
	)

	UITitle("NEW GAME", panel.x+40, panel.y+18, UI_COLOR_GOLD)
	UIText("Shape the war and choose who fights it.", panel.x+40, panel.y+56, UI_COLOR_DIM)

	UIText("MAP", panel.x+40, panel.y+112, UI_COLOR_GOLD)
	for index in 0 ..< len(APP_MAP_SIZES) {
		AppDrawMenuButton(
			AppSetupMapRect(panel, index),
			fmt.ctprintf("%s  %d", APP_MAP_SIZES[index].label, APP_MAP_SIZES[index].tiles),
			true,
			app.config.mapSizeIndex == index,
			false,
		)
	}

	UIText("SEED", panel.x+40, panel.y+206, UI_COLOR_GOLD)
	UIText(
		fmt.ctprintf("%08X", u32(app.config.seed & 0xFFFFFFFF)),
		panel.x+40,
		panel.y+234,
		UI_COLOR_TEXT,
	)
	AppDrawMenuButton(AppSetupSeedButtonRect(panel), "NEW SEED", true, false, false)

	UIText("YOUR COLOUR", panel.x+40, panel.y+282, UI_COLOR_GOLD)
	if app.config.spectator {
		UIText("Observer mode: no local colour.", panel.x+40, panel.y+316, UI_COLOR_DIM)
	} else {
		for color, index in KINGDOM_COLOR_PALETTE {
			rect := AppSetupColorRect(panel, index)
			hovered := rl.CheckCollisionPointRec(rl.GetMousePosition(), rect)
			rl.DrawRectangleRec(rect, color)
			rl.DrawRectangleLinesEx(rect, hovered || app.config.colorIndex == index ? 3 : 1, UI_COLOR_BORDER)
			if app.config.colorIndex == index {
				rl.DrawRectangleLinesEx(
					rl.Rectangle{rect.x-3, rect.y-3, rect.width+6, rect.height+6},
					1,
					UI_COLOR_GOLD,
				)
			}
		}
	}

	AppDrawMenuButton(
		AppSetupSpectateRect(panel),
		app.config.spectator ? "SPECTATING" : "SPECTATE",
		true,
		app.config.spectator,
		false,
	)
	UIText("AI brains are random at match start.", panel.x+40, panel.y+438, UI_COLOR_DIM)

	AppDrawSetupPlayers(app, panel)
	if app.statusLen > 0 {
		UIText(
			fmt.ctprintf("%s", AppStatusString(app)),
			panel.x+40,
			panel.y+panel.height-112,
			UI_COLOR_ATTACK,
		)
	}

	AppDrawMenuButton(AppSetupStartRect(panel), "START GAME", AppSetupCanStart(app.config), false, true)
	AppDrawMenuButton(AppSetupBackRect(panel), "BACK", true, false, false)
}

AppDrawSetupPlayers :: proc(app: ^App, panel: rl.Rectangle) {
	x := panel.x+panel.width-500
	UIText("PLAYERS", x, panel.y+112, UI_COLOR_GOLD)

	colors: [KINGDOMS_CAPACITY]rl.Color
	local := app.config.spectator ? -1 : 0
	localColor := KINGDOM_COLOR_PALETTE[
		clamp(app.config.colorIndex, 0, len(KINGDOM_COLOR_PALETTE)-1)
	]
	AssignKingdomColors(local, localColor, &colors)

	humans, ai := 0, 0
	for index in 0 ..< app.config.playerCount {
		row := AppSetupPlayerRowRect(panel, index)
		rl.DrawRectangleRec(row, UI_COLOR_BUTTON_OFF)
		rl.DrawRectangleLinesEx(row, 1, UI_COLOR_BORDER)

		swatch := rl.Rectangle{row.x+12, row.y+14, 24, 24}
		rl.DrawRectangleRec(swatch, colors[index])
		rl.DrawRectangleLinesEx(swatch, 1, UI_COLOR_BORDER)

		localSlot := !app.config.spectator && index == 0
		label := fmt.ctprintf("PLAYER %d", index+1)
		if localSlot do label = "YOU"
		UIText(label, row.x+48, row.y+16, localSlot ? UI_COLOR_GOLD : UI_COLOR_TEXT)

		role: cstring = "AI"
		switch _ in app.config.slots[index] {
		case AIPlayer:
			ai += 1
		case RemotePlayer:
			role = "REMOTE"
			humans += 1
		case LocalPlayer:
			role = "LOCAL"
			humans += 1
		}
		AppDrawMenuButton(AppSetupPlayerToggleRect(row), role, !localSlot, false, false)
		if !localSlot {
			AppDrawMenuButton(
				AppSetupPlayerRemoveRect(row),
				"X",
				app.config.playerCount > 1,
				false,
				false,
			)
		}
	}

	AppDrawMenuButton(
		AppSetupAddRect(panel),
		"ADD PLAYER",
		app.config.playerCount < APP_MAX_PLAYERS,
		false,
		true,
	)
	if app.config.playerCount < 2 {
		UIText("Add at least one more player to start.", x, panel.y+500, UI_COLOR_ATTACK)
	} else {
		UIText("AI brains are assigned at match start.", x, panel.y+500, UI_COLOR_DIM)
	}
	UIText(fmt.ctprintf("%d human  +  %d AI", humans, ai), x, panel.y+528, UI_COLOR_DIM)
}

AppDrawMenuButton :: proc(
	rect: rl.Rectangle,
	label: cstring,
	enabled: bool,
	selected: bool,
	primary: bool,
) {
	mouse := rl.GetMousePosition()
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
	width := rl.MeasureTextEx(font, text, size, spacing).x
	rl.DrawTextEx(font, text, rl.Vector2{centerX-width*0.5, y}, size, spacing, color)
}

// --- result overlay ---------------------------------------------------------

AppDrawResultOverlay :: proc(app: ^App) {
	rl.DrawRectangle(0, 0, rl.GetScreenWidth(), rl.GetScreenHeight(), rl.Color{0, 0, 0, 190})
	panel := AppResultPanelRect()
	rl.DrawRectangleRec(panel, UI_COLOR_BG)
	rl.DrawRectangleLinesEx(panel, 2, UI_COLOR_BORDER)
	rl.DrawRectangleLinesEx(
		rl.Rectangle{panel.x+3, panel.y+3, panel.width-6, panel.height-6},
		1,
		UI_COLOR_BORDER_INNER,
	)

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

	AppDrawTextCentered(
		UIMenuFont(),
		56,
		2,
		title,
		panel.x+panel.width*0.5,
		panel.y+48,
		accent,
	)
	AppDrawTextCentered(
		UIFont(),
		UI_TEXT_SIZE,
		1,
		subtitle,
		panel.x+panel.width*0.5,
		panel.y+132,
		UI_COLOR_TEXT,
	)

	if app.result == .Defeat {
		AppDrawTextCentered(
			UIFont(),
			UI_TEXT_SIZE,
			1,
			"The war continues without you.",
			panel.x+panel.width*0.5,
			panel.y+174,
			UI_COLOR_DIM,
		)
	} else if app.result == .OtherWinner {
		AppDrawTextCentered(
			UIFont(),
			UI_TEXT_SIZE,
			1,
			fmt.ctprintf("Last crown standing: %s", winnerName),
			panel.x+panel.width*0.5,
			panel.y+174,
			UI_COLOR_DIM,
		)
	}

	buttons := AppResultButtonRects(panel)
	AppDrawMenuButton(buttons[0], "CONTINUE WATCHING", true, false, true)
	AppDrawMenuButton(buttons[1], "NEW GAME", true, false, false)
	AppDrawMenuButton(buttons[2], "MAIN MENU", true, false, false)

	UIText(
		"Continue watching hands every kingdom to the AI and reveals the map.",
		panel.x+24,
		panel.y+panel.height-112,
		UI_COLOR_DIM,
	)
}

AppDrawPausePanel :: proc(title: cstring, subtitle: cstring, resumeLabel: cstring) {
	rl.DrawRectangle(0, 0, rl.GetScreenWidth(), rl.GetScreenHeight(), rl.Color{0, 0, 0, 180})
	panel := AppSpectatorPanelRect()
	rl.DrawRectangleRec(panel, UI_COLOR_BG)
	rl.DrawRectangleLinesEx(panel, 2, UI_COLOR_BORDER)
	rl.DrawRectangleLinesEx(
		rl.Rectangle{panel.x+3, panel.y+3, panel.width-6, panel.height-6},
		1,
		UI_COLOR_BORDER_INNER,
	)

	AppDrawTextCentered(
		UIMenuFont(),
		42,
		2,
		title,
		panel.x+panel.width*0.5,
		panel.y+42,
		UI_COLOR_GOLD,
	)
	AppDrawTextCentered(
		UIFont(),
		UI_TEXT_SIZE,
		1,
		subtitle,
		panel.x+panel.width*0.5,
		panel.y+104,
		UI_COLOR_DIM,
	)

	resume := rl.Rectangle{panel.x+24, panel.y+panel.height-78, (panel.width-60)*0.5, 50}
	menu := rl.Rectangle{
		panel.x+36+(panel.width-60)*0.5,
		panel.y+panel.height-78,
		(panel.width-60)*0.5,
		50,
	}
	AppDrawMenuButton(resume, resumeLabel, true, false, true)
	AppDrawMenuButton(menu, "MAIN MENU", true, false, false)
}

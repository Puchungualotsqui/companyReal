package main

import "core:net"
import "core:sync"
import "core:thread"
import "core:time"
import wsserver "../../wsServer"

RELAY_PING_INTERVAL_NS :: i64(10_000_000_000)
RELAY_PING_THRESHOLD :: 2
RELAY_EXPIRE_INTERVAL_NS :: i64(60_000_000_000)
RELAY_START_TIMEOUT_NS :: i64(1_000_000_000)
RELAY_SEND_TIMEOUT :: 2 * time.Second
RELAY_RECONNECT_TTL_NS :: i64(15 * 60 * 1_000_000_000)
RELAY_LOBBY_RECONNECT_TTL_NS :: i64(30 * 1_000_000_000)
RELAY_HELLO_WINDOW_NS :: i64(10_000_000_000)
RELAY_HELLO_MAX_ATTEMPTS :: 16
RELAY_MAX_CONNECTIONS :: 256
RELAY_MAX_CONNECTIONS_PER_IP :: 8
RELAY_MAX_IP_GUARDS :: RELAY_MAX_CONNECTIONS
RELAY_IP_HELLO_FAIL_WINDOW_NS :: i64(60_000_000_000)
RELAY_IP_HELLO_FAIL_LIMIT :: 8
RELAY_IP_BACKOFF_SECONDS :: 60
RELAY_SHUTDOWN_TIMEOUT :: 2 * time.Second

RelayClientConn :: struct {
	client:        wsserver.ClientID,
	peerId:        wsserver.RelayPeerID,
	token:         [wsserver.RELAY_TOKEN_BYTES]u8,
	windowStartNs: i64,
	messageCount:  int,
	byteCount:     int,
}

RelayReconnectSlot :: struct {
	active:    bool,
	peerId:    wsserver.RelayPeerID,
	token:     [wsserver.RELAY_TOKEN_BYTES]u8,
	expiresNs: i64,
	spectator: bool, // Relay spectator seat
	reserved:  bool, // Player slot still reserved in SQLite
}

RelayHelloGuard :: struct {
	client:        wsserver.ClientID,
	windowStartNs: i64,
	attempts:      int,
}

RelayIPKey :: struct {
	version: u8,
	bytes:   [16]u8,
}

RelayIPGuard :: struct {
	key:            RelayIPKey,
	active:         int,
	helloFailures:  int,
	windowStartNs:  i64,
	backoffUntilNs: i64,
	lastSeenNs:     i64,
}

RelayClientOwner :: struct {
	client:  wsserver.ClientID,
	counted: bool,
	key:     RelayIPKey,
}

RelayRoom :: struct {
	matchId:           i64,
	hostClient:        wsserver.ClientID,
	hostWindowStartNs: i64,
	hostMessageCount:  int,
	hostByteCount:     int,
	clients:           [wsserver.RELAY_MAX_CLIENTS]RelayClientConn,
	clientCount:       int,
	spectators:        [wsserver.RELAY_MAX_SPECTATORS]RelayClientConn,
	spectatorCount:    int,
	reconnects:        [wsserver.RELAY_MAX_PEERS+1]RelayReconnectSlot,
	finished:          bool,
}

RelayState :: struct {
	server:       wsserver.Server,
	serverThread: ^thread.Thread,
	pingThread:   ^thread.Thread,
	mutex:        sync.Mutex,
	rooms:                 [dynamic]RelayRoom,
	preAuth:               [RELAY_MAX_CONNECTIONS]RelayHelloGuard,
	ipGuards:              [RELAY_MAX_IP_GUARDS]RelayIPGuard,
	clients:               [RELAY_MAX_CONNECTIONS]RelayClientOwner,
	maxConnectionsPerIP:   int,
	ipBackoffSeconds:      int,
	stopping:              bool,
}

RelayNowNano :: proc() -> i64 {
	return time.to_unix_nanoseconds(time.now())
}

RelayRateAllow :: proc(windowStart: ^i64, messageCount, byteCount: ^int, size: int, now: i64) -> bool {
	if now-windowStart^ >= 1_000_000_000 {
		windowStart^ = now
		messageCount^ = 0
		byteCount^ = 0
	}
	messageCount^ += 1
	byteCount^ += size
	return messageCount^ <= wsserver.RELAY_MAX_MESSAGES_PER_SECOND &&
		byteCount^ <= wsserver.RELAY_MAX_BYTES_PER_SECOND
}

RelayPingThread :: proc(data: rawptr) {
	state := cast(^RelayState)data
	elapsedPing: i64 = 0
	elapsedExpire: i64 = 0
	for !sync.atomic_load(&state.stopping) {
		time.sleep(100 * time.Millisecond)
		if sync.atomic_load(&state.stopping) do break
		elapsedPing += 100_000_000
		elapsedExpire += 100_000_000
		if elapsedPing >= RELAY_PING_INTERVAL_NS {
			elapsedPing = 0
			_ = wsserver.ServerPingAll(&state.server, RELAY_PING_THRESHOLD)
			RelayCleanupReconnects(state, RelayNowNano())
		}
		if elapsedExpire >= RELAY_EXPIRE_INTERVAL_NS {
			elapsedExpire = 0
			DbExpireStaleMatches(&serverState.db, ApiNowSeconds())
		}
	}
}

RelayInit :: proc(state: ^RelayState, bindAddress: net.IP4_Address, port: int, maxConnectionsPerIP: int, ipBackoffSeconds: int) -> bool {
	state^ = {}
	state.rooms = make([dynamic]RelayRoom, 0, 32)
	state.maxConnectionsPerIP = maxConnectionsPerIP
	state.ipBackoffSeconds = ipBackoffSeconds
	events := wsserver.Events {
		onOpen    = RelayOnOpen,
		onClose   = RelayOnClose,
		onMessage = RelayOnMessage,
	}
	initError := wsserver.ServerInit(
		&state.server,
		net.Endpoint{address = bindAddress, port = port},
		events,
		maxConnections = RELAY_MAX_CONNECTIONS,
		maxMessageSize = wsserver.RELAY_MAX_MESSAGE_BYTES,
		closeTimeout = 500 * time.Millisecond,
		sendTimeout = RELAY_SEND_TIMEOUT,
		userContext = rawptr(state),
		maxConnectionsPerIP = maxConnectionsPerIP,
	)
	if initError != .None {
		delete(state.rooms)
		state.rooms = {}
		return false
	}
	state.serverThread = thread.create_and_start_with_data(
		rawptr(&state.server),
		proc(data: rawptr) {
			_ = wsserver.ServerRun(cast(^wsserver.Server)data)
		},
	)
	if state.serverThread == nil {
		wsserver.ServerDeinit(&state.server)
		delete(state.rooms)
		state.rooms = {}
		return false
	}
	deadline := RelayNowNano()+RELAY_START_TIMEOUT_NS
	listening := false
	for RelayNowNano() < deadline {
		_, listening = wsserver.ServerIsListening(&state.server)
		if listening || thread.is_done(state.serverThread) do break
		time.sleep(5 * time.Millisecond)
	}
	if !listening {
		wsserver.ServerStop(&state.server)
		thread.join(state.serverThread)
		thread.destroy(state.serverThread)
		state.serverThread = nil
		wsserver.ServerDeinit(&state.server)
		delete(state.rooms)
		state.rooms = {}
		return false
	}
	sync.atomic_store(&state.stopping, false)
	state.pingThread = thread.create_and_start_with_data(rawptr(state), RelayPingThread)
	if state.pingThread == nil {
		wsserver.ServerStop(&state.server)
		thread.join(state.serverThread)
		thread.destroy(state.serverThread)
		state.serverThread = nil
		wsserver.ServerDeinit(&state.server)
		delete(state.rooms)
		state.rooms = {}
		return false
	}
	return true
}

RelayDrainRooms :: proc(state: ^RelayState) {
	sync.lock(&state.mutex)
	roomCount := len(state.rooms)
	for room in state.rooms {
		if room.matchId > 0 && !room.finished do DbAbortMatch(&serverState.db, room.matchId)
	}
	if roomCount > 0 {
		resize(&state.rooms, 0)
		sync.atomic_add(&serverState.metrics.roomsClosed, u64(roomCount))
	}
	sync.unlock(&state.mutex)
	if roomCount > 0 do ServerLogEvent("shutdown", 0, "rooms_drained")
}

RelayDeinit :: proc(state: ^RelayState) {
	if state.pingThread != nil {
		sync.atomic_store(&state.stopping, true)
		thread.join(state.pingThread)
		thread.destroy(state.pingThread)
		state.pingThread = nil
	}
	RelayDrainRooms(state)
	if state.serverThread != nil {
		wsserver.ServerStopGraceful(&state.server, RELAY_SHUTDOWN_TIMEOUT)
		thread.join(state.serverThread)
		thread.destroy(state.serverThread)
		state.serverThread = nil
		wsserver.ServerDeinit(&state.server)
	}
	delete(state.rooms)
	state.rooms = {}
}

RelayIPKeyFromEndpoint :: proc(endpoint: net.Endpoint) -> RelayIPKey {
	key: RelayIPKey
	switch address in endpoint.address {
	case net.IP4_Address:
		key.version = 4
		for value, index in address do key.bytes[index] = value
	case net.IP6_Address:
		key.version = 6
		for value, index in address {
			bits := u16(value)
			key.bytes[index*2] = u8(bits)
			key.bytes[index*2+1] = u8(bits >> 8)
		}
	}
	return key
}

RelayIPKeyEqual :: proc(a, b: RelayIPKey) -> bool {
	if a.version != b.version do return false
	for index in 0 ..< len(a.bytes) {
		if a.bytes[index] != b.bytes[index] do return false
	}
	return true
}

RelayIPGuardFindLocked :: proc(state: ^RelayState, key: RelayIPKey) -> ^RelayIPGuard {
	for &guard in state.ipGuards {
		if RelayIPKeyEqual(guard.key, key) do return &guard
	}
	return nil
}

RelayIPGuardAcquireLocked :: proc(state: ^RelayState, key: RelayIPKey, now: i64) -> ^RelayIPGuard {
	freeEntry: ^RelayIPGuard = nil
	reusable: ^RelayIPGuard = nil
	for &guard in state.ipGuards {
		if RelayIPKeyEqual(guard.key, key) do return &guard
		if guard.key.version == 0 && freeEntry == nil do freeEntry = &guard
		if guard.active == 0 && guard.backoffUntilNs <= now {
			if reusable == nil || guard.lastSeenNs < reusable.lastSeenNs do reusable = &guard
		}
	}
	if freeEntry != nil {
		freeEntry^ = RelayIPGuard{key = key, lastSeenNs = now}
		return freeEntry
	}
	if reusable != nil {
		reusable^ = RelayIPGuard{key = key, lastSeenNs = now}
		return reusable
	}
	return nil
}

RelayClientOwnerFindLocked :: proc(state: ^RelayState, client: wsserver.ClientID) -> ^RelayClientOwner {
	for &owner in state.clients {
		if owner.client == client do return &owner
	}
	return nil
}

RelayClientOwnerAddLocked :: proc(state: ^RelayState, client: wsserver.ClientID, key: RelayIPKey) -> ^RelayClientOwner {
	for &owner in state.clients {
		if owner.client != 0 do continue
		owner.client = client
		owner.counted = true
		owner.key = key
		return &owner
	}
	return nil
}

RelayOnClientClosedLocked :: proc(state: ^RelayState, client: wsserver.ClientID) {
	for &owner in state.clients {
		if owner.client != client do continue
		if owner.counted {
			guard := RelayIPGuardFindLocked(state, owner.key)
			if guard != nil && guard.active > 0 do guard.active -= 1
		}
		owner = {}
		return
	}
}

RelayOnOpen :: proc(server: ^wsserver.Server, client: wsserver.ClientID) {
	state := cast(^RelayState)wsserver.ServerGetContext(server)
	if state == nil do return
	endpoint, found := wsserver.ServerGetClientEndpoint(server, client)
	if !found do return
	key := RelayIPKeyFromEndpoint(endpoint)
	now := RelayNowNano()
	reason := ""
	sync.lock(&state.mutex)
	if state.maxConnectionsPerIP > 0 || state.ipBackoffSeconds > 0 {
		guard := RelayIPGuardAcquireLocked(state, key, now)
		if guard == nil {
			reason = "ip_table_full"
		} else if state.ipBackoffSeconds > 0 && guard.backoffUntilNs > now {
			reason = "backoff"
		} else if state.maxConnectionsPerIP > 0 && guard.active >= state.maxConnectionsPerIP {
			reason = "per_ip_limit"
		} else {
			owner := RelayClientOwnerAddLocked(state, client, key)
			if owner == nil {
				reason = "owner_table_full"
			} else {
				guard.active += 1
				guard.lastSeenNs = now
			}
		}
	}
	sync.unlock(&state.mutex)
	if len(reason) > 0 {
		if reason == "backoff" {
			sync.atomic_add(&serverState.metrics.connectionsRejectedBackoff, u64(1))
		} else {
			sync.atomic_add(&serverState.metrics.connectionsRejectedPerIP, u64(1))
		}
		ServerLogEvent("connection_rejected", 0, reason)
		_ = wsserver.ServerCloseClient(server, client, 1008)
	}
}

RelayNoteHelloFailureLocked :: proc(state: ^RelayState, client: wsserver.ClientID, now: i64) {
	owner := RelayClientOwnerFindLocked(state, client)
	if owner == nil do return
	guard := RelayIPGuardAcquireLocked(state, owner.key, now)
	if guard == nil do return
	guard.lastSeenNs = now
	if guard.windowStartNs == 0 || now-guard.windowStartNs >= RELAY_IP_HELLO_FAIL_WINDOW_NS {
		guard.windowStartNs = now
		guard.helloFailures = 0
	}
	guard.helloFailures += 1
	if state.ipBackoffSeconds > 0 && guard.helloFailures >= RELAY_IP_HELLO_FAIL_LIMIT &&
		guard.backoffUntilNs <= now {
		guard.backoffUntilNs = now+i64(state.ipBackoffSeconds)*1_000_000_000
		guard.windowStartNs = now
		guard.helloFailures = 0
		sync.atomic_add(&serverState.metrics.helloBackoffTriggered, u64(1))
		ServerLogEvent("ip_backoff", 0, "unauthorized_hello")
	}
}

RelayHelloDeny :: proc(state: ^RelayState, client: wsserver.ClientID, code: wsserver.RelayErrorCode) {
	if code == .BadMessage || code == .Version || code == .BadMatch {
		sync.atomic_add(&serverState.metrics.helloUnauthorized, u64(1))
		RelayNoteHelloFailureLocked(state, client, RelayNowNano())
	}
	ServerLogEvent("hello_denied", 0, RelayErrorCodeName(code))
	RelaySendError(state, client, code)
}

RelayRemoveRoomLocked :: proc(state: ^RelayState, index: int) {
	last := len(state.rooms)-1
	state.rooms[index] = state.rooms[last]
	resize(&state.rooms, last)
	sync.atomic_add(&serverState.metrics.roomsClosed, u64(1))
}

RelayFindRoom :: proc(state: ^RelayState, matchId: i64) -> int {
	for room, index in state.rooms {
		if room.matchId == matchId do return index
	}
	return -1
}

RelayFindConnection :: proc(state: ^RelayState, client: wsserver.ClientID) -> (roomIndex: int, isHost: bool, isSpectator: bool, clientIndex: int, found: bool) {
	for room, index in state.rooms {
		if room.hostClient == client do return index, true, false, -1, true
		for clientIndex in 0 ..< room.clientCount {
			if room.clients[clientIndex].client == client {
				return index, false, false, clientIndex, true
			}
		}
		for clientIndex in 0 ..< room.spectatorCount {
			if room.spectators[clientIndex].client == client {
				return index, false, true, clientIndex, true
			}
		}
	}
	return -1, false, false, -1, false
}

RelayFindFreePeerId :: proc(room: ^RelayRoom, spectator: bool) -> wsserver.RelayPeerID {
	now := RelayNowNano()
	first := spectator ? wsserver.RELAY_SPECTATOR_PEER_BASE+1 : 1
	last := spectator ? wsserver.RELAY_MAX_PEERS : wsserver.RELAY_MAX_CLIENTS
	for id in first ..= last {
		peerId := wsserver.RelayPeerID(id)
		used := false
		if spectator {
			for index in 0 ..< room.spectatorCount {
				if room.spectators[index].peerId == peerId {
					used = true
					break
				}
			}
		} else {
			for index in 0 ..< room.clientCount {
				if room.clients[index].peerId == peerId {
					used = true
					break
				}
			}
		}
		if used do continue
		slot := &room.reconnects[peerId]
		if slot.active {
			if slot.expiresNs == 0 || now <= slot.expiresNs do continue
			if slot.reserved do DbReleaseClientSlot(&serverState.db, room.matchId)
			slot^ = {}
		}
		return peerId
	}
	return 0
}

RelayFindReconnectSlot :: proc(room: ^RelayRoom, token: []u8, now: i64) -> int {
	if len(token) != wsserver.RELAY_TOKEN_BYTES do return 0
	for id in 1 ..= wsserver.RELAY_MAX_PEERS {
		slot := &room.reconnects[id]
		if !slot.active do continue
		if slot.expiresNs != 0 && now > slot.expiresNs {
			if slot.reserved do DbReleaseClientSlot(&serverState.db, room.matchId)
			slot^ = {}
			continue
		}
		matches := true
		for index in 0 ..< wsserver.RELAY_TOKEN_BYTES {
			if slot.token[index] != token[index] {
				matches = false
				break
			}
		}
		if matches do return id
	}
	return 0
}

RelayCleanupReconnects :: proc(state: ^RelayState, now: i64) {
	sync.lock(&state.mutex)
	for &room in state.rooms {
		for id in 1 ..= wsserver.RELAY_MAX_PEERS {
			slot := &room.reconnects[id]
			if !slot.active || slot.expiresNs == 0 || now <= slot.expiresNs do continue
			if slot.reserved do DbReleaseClientSlot(&serverState.db, room.matchId)
			slot^ = {}
		}
	}
	sync.unlock(&state.mutex)
}

RelayHelloGuardAllow :: proc(state: ^RelayState, client: wsserver.ClientID, now: i64) -> bool {
	entry: ^RelayHelloGuard = nil
	freeEntry: ^RelayHelloGuard = nil
	oldest: ^RelayHelloGuard = nil
	for &slot in state.preAuth {
		if slot.client == client {
			entry = &slot
			break
		}
		if slot.client == 0 && freeEntry == nil do freeEntry = &slot
		if oldest == nil || slot.windowStartNs < oldest.windowStartNs do oldest = &slot
	}
	if entry == nil {
		if freeEntry != nil do entry = freeEntry
		else do entry = oldest
	}
	if entry == nil do return false
	if entry.client != client || now-entry.windowStartNs >= RELAY_HELLO_WINDOW_NS {
		entry.client = client
		entry.windowStartNs = now
		entry.attempts = 0
	}
	entry.attempts += 1
	return entry.attempts <= RELAY_HELLO_MAX_ATTEMPTS
}

RelayHelloGuardClearLocked :: proc(state: ^RelayState, client: wsserver.ClientID) {
	for &slot in state.preAuth {
		if slot.client == client {
			slot = {}
			return
		}
	}
}

RelaySendError :: proc(state: ^RelayState, client: wsserver.ClientID, code: wsserver.RelayErrorCode) {
	buffer: [2]u8
	used, ok := wsserver.RelayEncodeError(buffer[:], code)
	if ok do _ = wsserver.ServerSendFrame(&state.server, client, .Binary, buffer[:used])
	_ = wsserver.ServerCloseClient(&state.server, client)
}

RelaySendWelcome :: proc(state: ^RelayState, client: wsserver.ClientID, peerId: wsserver.RelayPeerID, role: wsserver.RelayRole, token: []u8) {
	buffer: [6+wsserver.RELAY_TOKEN_BYTES]u8
	used, ok := wsserver.RelayEncodeWelcome(buffer[:], peerId, role, token)
	if ok do _ = wsserver.ServerSendFrame(&state.server, client, .Binary, buffer[:used])
}

RelaySendPeerEvent :: proc(state: ^RelayState, client: wsserver.ClientID, kind: wsserver.RelayKind, peerId: wsserver.RelayPeerID) {
	buffer: [5]u8
	used, ok := wsserver.RelayEncodePeerEvent(buffer[:], kind, peerId)
	if ok do _ = wsserver.ServerSendFrame(&state.server, client, .Binary, buffer[:used])
}

RelayHandleHello :: proc(state: ^RelayState, server: ^wsserver.Server, client: wsserver.ClientID, payload: []u8) {
	if !wsserver.RelayIsEnvelope(payload) || wsserver.RelayKind(payload[0]) != .Hello {
		RelayHelloDeny(state, client, .BadMessage)
		return
	}
	matchId, role, version, token, ok := wsserver.RelayDecodeHello(payload)
	if !ok {
		RelayHelloDeny(state, client, .BadMessage)
		return
	}
	if version != wsserver.RELAY_PROTOCOL_VERSION {
		RelayHelloDeny(state, client, .Version)
		return
	}
	if matchId <= 0 {
		RelayHelloDeny(state, client, .BadMatch)
		return
	}
	if role == .Host && !DbValidateHostKey(&serverState.db, matchId, string(token)) {
		RelayHelloDeny(state, client, .BadMatch)
		return
	}
	matchActive := DbMatchActive(&serverState.db, matchId)
	matchStarted := DbMatchStarted(&serverState.db, matchId)
	if !matchActive && !matchStarted {
		RelayHelloDeny(state, client, .BadMatch)
		return
	}
	if role == .Host && matchStarted {
		RelayHelloDeny(state, client, .BadMatch)
		return
	}
	if role == .Client && matchStarted && wsserver.RelayTokenIsZero(token) {
		RelayHelloDeny(state, client, .BadMatch)
		return
	}
	spectator := role == .Spectator
	roomIndex := RelayFindRoom(state, matchId)
	if role != .Host && roomIndex < 0 {
		RelayHelloDeny(state, client, .NoHost)
		return
	}
	if roomIndex < 0 {
		if len(state.rooms) >= wsserver.RELAY_MAX_ROOMS {
			RelayHelloDeny(state, client, .ServerUnavailable)
			return
		}
		append(&state.rooms, RelayRoom{matchId = matchId})
		roomIndex = len(state.rooms)-1
		sync.atomic_add(&serverState.metrics.roomsCreated, u64(1))
	}
	room := &state.rooms[roomIndex]
	if role == .Host {
		if room.hostClient != 0 {
			RelayHelloDeny(state, client, .HostAlreadyConnected)
			return
		}
		room.hostClient = client
		room.hostWindowStartNs = RelayNowNano()
		RelaySendWelcome(state, client, 0, .Host, nil)
		for index in 0 ..< room.clientCount {
			RelaySendPeerEvent(state, client, .PeerJoined, room.clients[index].peerId)
		}
		for index in 0 ..< room.spectatorCount {
			RelaySendPeerEvent(state, client, .PeerJoined, room.spectators[index].peerId)
		}
		return
	}
	if room.hostClient == 0 {
		RelayHelloDeny(state, client, .NoHost)
		return
	}
	if room.finished {
		RelayHelloDeny(state, client, .BadMatch)
		return
	}
	now := RelayNowNano()
	if !wsserver.RelayTokenIsZero(token) {
		slotPeerId := RelayFindReconnectSlot(room, token, now)
		if slotPeerId == 0 {
			RelayHelloDeny(state, client, .BadMatch)
			return
		}
		peerId := wsserver.RelayPeerID(slotPeerId)
		slot := &room.reconnects[peerId]
		if slot.spectator != spectator {
			RelayHelloDeny(state, client, .BadMatch)
			return
		}
		oldClient: wsserver.ClientID = 0
		replaced := false
		if spectator {
			for index in 0 ..< room.spectatorCount {
				if room.spectators[index].peerId != peerId do continue
				oldClient = room.spectators[index].client
				room.spectators[index].client = client
				room.spectators[index].windowStartNs = now
				room.spectators[index].messageCount = 0
				room.spectators[index].byteCount = 0
				replaced = true
				break
			}
			if !replaced {
				if room.spectatorCount >= wsserver.RELAY_MAX_SPECTATORS {
					RelayHelloDeny(state, client, .RoomFull)
					return
				}
				room.spectators[room.spectatorCount] = RelayClientConn {
					client        = client,
					peerId        = peerId,
					token         = slot.token,
					windowStartNs = now,
				}
				room.spectatorCount += 1
			}
			slot.expiresNs = 0
			RelaySendWelcome(state, client, peerId, .Spectator, slot.token[:])
		} else {
			for index in 0 ..< room.clientCount {
				if room.clients[index].peerId != peerId do continue
				oldClient = room.clients[index].client
				room.clients[index].client = client
				room.clients[index].windowStartNs = now
				room.clients[index].messageCount = 0
				room.clients[index].byteCount = 0
				replaced = true
				break
			}
			if !replaced {
				if room.clientCount >= wsserver.RELAY_MAX_CLIENTS {
					RelayHelloDeny(state, client, .RoomFull)
					return
				}
				room.clients[room.clientCount] = RelayClientConn {
					client        = client,
					peerId        = peerId,
					token         = slot.token,
					windowStartNs = now,
				}
				room.clientCount += 1
			}
			slot.expiresNs = 0
			RelaySendWelcome(state, client, peerId, .Client, slot.token[:])
		}
		RelaySendPeerEvent(state, room.hostClient, .PeerRejoined, peerId)
		if oldClient != 0 && oldClient != client do _ = wsserver.ServerCloseClient(server, oldClient)
		return
	}
	if spectator {
		if room.spectatorCount >= wsserver.RELAY_MAX_SPECTATORS {
			RelayHelloDeny(state, client, .RoomFull)
			return
		}
		peerId := RelayFindFreePeerId(room, true)
		if peerId == 0 {
			RelayHelloDeny(state, client, .RoomFull)
			return
		}
		tokenBuffer: [wsserver.RELAY_TOKEN_BYTES]u8
		ApiGenerateToken(tokenBuffer[:])
		slot := &room.reconnects[peerId]
		slot.active = true
		slot.peerId = peerId
		slot.expiresNs = 0
		slot.spectator = true
		slot.reserved = false
		copy(slot.token[:], tokenBuffer[:])
		room.spectators[room.spectatorCount] = RelayClientConn {
			client        = client,
			peerId        = peerId,
			token         = tokenBuffer,
			windowStartNs = now,
		}
		room.spectatorCount += 1
		RelaySendWelcome(state, client, peerId, .Spectator, tokenBuffer[:])
		RelaySendPeerEvent(state, room.hostClient, .PeerJoined, peerId)
		return
	}
	peerId := RelayFindFreePeerId(room, false)
	if peerId == 0 || room.clientCount >= wsserver.RELAY_MAX_CLIENTS {
		RelayHelloDeny(state, client, .RoomFull)
		return
	}
	reserveError := DbReserveClientSlot(&serverState.db, matchId)
	if reserveError != .None {
		switch reserveError {
		case .Full:
			RelayHelloDeny(state, client, .RoomFull)
		case .NotFound, .Finished, .Forbidden:
			RelayHelloDeny(state, client, .BadMatch)
		case .None, .Database:
			RelayHelloDeny(state, client, .ServerUnavailable)
		}
		return
	}
	tokenBuffer: [wsserver.RELAY_TOKEN_BYTES]u8
	ApiGenerateToken(tokenBuffer[:])
	slot := &room.reconnects[peerId]
	slot.active = true
	slot.peerId = peerId
	slot.expiresNs = 0
	slot.spectator = false
	slot.reserved = true
	copy(slot.token[:], tokenBuffer[:])
	room.clients[room.clientCount] = RelayClientConn {
		client        = client,
		peerId        = peerId,
		token         = tokenBuffer,
		windowStartNs = now,
	}
	room.clientCount += 1
	RelaySendWelcome(state, client, peerId, .Client, tokenBuffer[:])
	RelaySendPeerEvent(state, room.hostClient, .PeerJoined, peerId)
}

RelayOnMessage :: proc(server: ^wsserver.Server, client: wsserver.ClientID, opcode: wsserver.Opcode, payload: []byte) {
	if opcode != .Binary do return
	state := cast(^RelayState)wsserver.ServerGetContext(server)
	if state == nil do return
	now := RelayNowNano()
	sync.lock(&state.mutex)
	roomIndex, isHost, isSpectator, clientIndex, found := RelayFindConnection(state, client)
	if !found {
		owner := RelayClientOwnerFindLocked(state, client)
		if owner != nil && state.ipBackoffSeconds > 0 {
			guard := RelayIPGuardAcquireLocked(state, owner.key, now)
			if guard != nil && guard.backoffUntilNs > now {
				sync.atomic_add(&serverState.metrics.helloRateLimited, u64(1))
				sync.atomic_add(&serverState.metrics.rateLimitRejects, u64(1))
				ServerLogEvent("rate_limit", 0, "hello_backoff")
				RelaySendError(state, client, .BadMessage)
				sync.unlock(&state.mutex)
				return
			}
		}
		if !RelayHelloGuardAllow(state, client, now) {
			sync.atomic_add(&serverState.metrics.helloRateLimited, u64(1))
			sync.atomic_add(&serverState.metrics.rateLimitRejects, u64(1))
			ServerLogEvent("rate_limit", 0, "hello_guard")
			if owner != nil do RelayNoteHelloFailureLocked(state, client, now)
			RelaySendError(state, client, .BadMessage)
			sync.unlock(&state.mutex)
			return
		}
		RelayHandleHello(state, server, client, payload)
		sync.unlock(&state.mutex)
		return
	}
	room := &state.rooms[roomIndex]
	if isHost {
		if !RelayRateAllow(&room.hostWindowStartNs, &room.hostMessageCount, &room.hostByteCount, len(payload), now) {
			sync.atomic_add(&serverState.metrics.rateLimitRejects, u64(1))
			ServerLogEvent("rate_limit", room.matchId, "host")
			sync.unlock(&state.mutex)
			return
		}
		if len(payload) > 0 && wsserver.RelayKind(payload[0]) == .Kick {
			targetPeerId, ok := wsserver.RelayDecodeKick(payload)
			if !ok {
				sync.unlock(&state.mutex)
				return
			}
			kickedClient: wsserver.ClientID = 0
			kickedPeer: wsserver.RelayPeerID = 0
			kickedSpectator := false
			for index in 0 ..< room.clientCount {
				if room.clients[index].peerId != targetPeerId do continue
				kickedClient = room.clients[index].client
				kickedPeer = room.clients[index].peerId
				room.clientCount -= 1
				room.clients[index] = room.clients[room.clientCount]
				room.clients[room.clientCount] = {}
				break
			}
			if kickedClient == 0 {
				for index in 0 ..< room.spectatorCount {
					if room.spectators[index].peerId != targetPeerId do continue
					kickedClient = room.spectators[index].client
					kickedPeer = room.spectators[index].peerId
					kickedSpectator = true
					room.spectatorCount -= 1
					room.spectators[index] = room.spectators[room.spectatorCount]
					room.spectators[room.spectatorCount] = {}
					break
				}
			}
			if kickedPeer != 0 && kickedPeer <= wsserver.RELAY_MAX_PEERS {
				room.reconnects[kickedPeer] = {}
			}
			matchId := room.matchId
			sync.unlock(&state.mutex)
			if kickedClient != 0 {
				sync.atomic_add(&serverState.metrics.kicks, u64(1))
				ServerLogEvent("kick", matchId, kickedSpectator ? "spectator" : "player")
				if !kickedSpectator do DbReleaseClientSlot(&serverState.db, matchId)
				_ = wsserver.ServerCloseClient(server, kickedClient)
			}
			return
		}
		if wsserver.RelayDecodeMatchOver(payload) {
			room.finished = true
			sync.unlock(&state.mutex)
			return
		}
		target, exclude, hostPayload, ok := wsserver.RelayDecodeHostSend(payload)
		if !ok {
			sync.unlock(&state.mutex)
			return
		}
		targets: [wsserver.RELAY_MAX_PEERS]wsserver.ClientID
		targetCount := 0
		for index in 0 ..< room.clientCount {
			connection := room.clients[index]
			if target != 0 && connection.peerId != target do continue
			if exclude != 0 && connection.peerId == exclude do continue
			targets[targetCount] = connection.client
			targetCount += 1
		}
		for index in 0 ..< room.spectatorCount {
			connection := room.spectators[index]
			if target != 0 && connection.peerId != target do continue
			if exclude != 0 && connection.peerId == exclude do continue
			targets[targetCount] = connection.client
			targetCount += 1
		}
		sync.unlock(&state.mutex)
		for index in 0 ..< targetCount {
			_ = wsserver.ServerSendFrame(server, targets[index], .Binary, hostPayload)
		}
		return
	}
	connection: ^RelayClientConn
	if isSpectator {
		connection = &room.spectators[clientIndex]
	} else {
		connection = &room.clients[clientIndex]
	}
	if !RelayRateAllow(&connection.windowStartNs, &connection.messageCount, &connection.byteCount, len(payload), now) {
		sync.atomic_add(&serverState.metrics.rateLimitRejects, u64(1))
		ServerLogEvent("rate_limit", room.matchId, isSpectator ? "spectator" : "client")
		sync.unlock(&state.mutex)
		return
	}
	if wsserver.RelayIsEnvelope(payload) || len(payload) > wsserver.RELAY_CLIENT_PACKET_MAX {
		sync.unlock(&state.mutex)
		return
	}
	if room.hostClient == 0 {
		sync.unlock(&state.mutex)
		return
	}
	hostClient := room.hostClient
	peerId := connection.peerId
	buffer: [wsserver.RELAY_MAX_MESSAGE_BYTES]u8
	used, ok := wsserver.RelayEncodeClientPacket(buffer[:], peerId, payload)
	sync.unlock(&state.mutex)
	if ok do _ = wsserver.ServerSendFrame(server, hostClient, .Binary, buffer[:used])
}

RelayOnClose :: proc(server: ^wsserver.Server, client: wsserver.ClientID) {
	state := cast(^RelayState)wsserver.ServerGetContext(server)
	if state == nil do return
	toClose: [wsserver.RELAY_MAX_PEERS]wsserver.ClientID
	closeCount := 0
	hostChangedTargets: [wsserver.RELAY_MAX_PEERS]wsserver.ClientID
	hostChangedTargetCount := 0
	peerJoinTargets: [wsserver.RELAY_MAX_PEERS]wsserver.RelayPeerID
	peerJoinCount := 0
	newHostClient: wsserver.ClientID = 0
	newHostChangedData: [9+wsserver.RELAY_TOKEN_BYTES]u8
	newHostChangedUsed := 0
	notifyHost: wsserver.ClientID = 0
	leftPeer: wsserver.RelayPeerID = 0
	matchId: i64 = 0
	hostLeft := false
	newHostSpectator := false
	releasePlayerSlot := false
	now := RelayNowNano()
	sync.lock(&state.mutex)
	RelayHelloGuardClearLocked(state, client)
	RelayOnClientClosedLocked(state, client)
	closeLoop: for roomIndex in 0 ..< len(state.rooms) {
		room := &state.rooms[roomIndex]
		if room.hostClient == client {
			matchId = room.matchId
			if room.finished {
				room.hostClient = 0
				if room.clientCount == 0 && room.spectatorCount == 0 {
					RelayRemoveRoomLocked(state, roomIndex)
				}
				matchId = 0
				break closeLoop
			}
			hostLeft = true
			if DbMatchStarted(&serverState.db, matchId) &&
				(room.clientCount > 0 || room.spectatorCount > 0) {
				newHost: RelayClientConn
				if room.clientCount > 0 {
					newHostIndex := 0
					for index in 1 ..< room.clientCount {
						if room.clients[index].peerId < room.clients[newHostIndex].peerId {
							newHostIndex = index
						}
					}
					newHost = room.clients[newHostIndex]
					room.clientCount -= 1
					room.clients[newHostIndex] = room.clients[room.clientCount]
					room.clients[room.clientCount] = {}
				} else {
					newHostSpectator = true
					newHostIndex := 0
					for index in 1 ..< room.spectatorCount {
						if room.spectators[index].peerId < room.spectators[newHostIndex].peerId {
							newHostIndex = index
						}
					}
					newHost = room.spectators[newHostIndex]
					room.spectatorCount -= 1
					room.spectators[newHostIndex] = room.spectators[room.spectatorCount]
					room.spectators[room.spectatorCount] = {}
				}
				newHostClient = newHost.client
				room.hostClient = newHost.client
				room.hostWindowStartNs = now
				room.hostMessageCount = 0
				room.hostByteCount = 0
				if newHost.peerId <= wsserver.RELAY_MAX_PEERS {
					room.reconnects[newHost.peerId] = {}
				}
				newHostKey: [wsserver.RELAY_TOKEN_BYTES]u8
				ApiGenerateToken(newHostKey[:])
				DbSetHostKey(&serverState.db, matchId, string(newHostKey[:]))
				used, encoded := wsserver.RelayEncodeHostChanged(
					newHostChangedData[:],
					newHost.peerId,
					u32(room.clientCount+room.spectatorCount),
					newHostKey[:],
				)
				if encoded {
					newHostChangedUsed = used
					hostChangedTargets[hostChangedTargetCount] = newHost.client
					hostChangedTargetCount += 1
					for index in 0 ..< room.clientCount {
						hostChangedTargets[hostChangedTargetCount] = room.clients[index].client
						hostChangedTargetCount += 1
						peerJoinTargets[peerJoinCount] = room.clients[index].peerId
						peerJoinCount += 1
					}
					for index in 0 ..< room.spectatorCount {
						hostChangedTargets[hostChangedTargetCount] = room.spectators[index].client
						hostChangedTargetCount += 1
						peerJoinTargets[peerJoinCount] = room.spectators[index].peerId
						peerJoinCount += 1
					}
				}
				break closeLoop
			}
			for index in 0 ..< room.clientCount {
				toClose[closeCount] = room.clients[index].client
				closeCount += 1
			}
			for index in 0 ..< room.spectatorCount {
				toClose[closeCount] = room.spectators[index].client
				closeCount += 1
			}
			RelayRemoveRoomLocked(state, roomIndex)
			break closeLoop
		}
		for clientIndex in 0 ..< room.clientCount {
			if room.clients[clientIndex].client != client do continue
			matchId = room.matchId
			notifyHost = room.hostClient
			leftPeer = room.clients[clientIndex].peerId
			room.clientCount -= 1
			room.clients[clientIndex] = room.clients[room.clientCount]
			room.clients[room.clientCount] = {}
			if leftPeer <= wsserver.RELAY_MAX_PEERS {
				slot := &room.reconnects[leftPeer]
				if slot.active {
					if DbMatchStarted(&serverState.db, matchId) {
						if slot.reserved {
							slot.reserved = false
							releasePlayerSlot = true
						}
						slot.expiresNs = now+RELAY_RECONNECT_TTL_NS
					} else {
						slot.expiresNs = now+RELAY_LOBBY_RECONNECT_TTL_NS
					}
				}
			}
			if room.hostClient == 0 && room.clientCount == 0 && room.spectatorCount == 0 {
				RelayRemoveRoomLocked(state, roomIndex)
			}
			break closeLoop
		}
		for spectatorIndex in 0 ..< room.spectatorCount {
			if room.spectators[spectatorIndex].client != client do continue
			matchId = room.matchId
			notifyHost = room.hostClient
			leftPeer = room.spectators[spectatorIndex].peerId
			room.spectatorCount -= 1
			room.spectators[spectatorIndex] = room.spectators[room.spectatorCount]
			room.spectators[room.spectatorCount] = {}
			if leftPeer <= wsserver.RELAY_MAX_PEERS {
				slot := &room.reconnects[leftPeer]
				if slot.active {
					if DbMatchStarted(&serverState.db, matchId) {
						slot.expiresNs = now+RELAY_RECONNECT_TTL_NS
					} else {
						slot.expiresNs = now+RELAY_LOBBY_RECONNECT_TTL_NS
					}
				}
			}
			if room.hostClient == 0 && room.clientCount == 0 && room.spectatorCount == 0 {
				RelayRemoveRoomLocked(state, roomIndex)
			}
			break closeLoop
		}
	}
	sync.unlock(&state.mutex)
	if hostLeft {
		if newHostChangedUsed > 0 {
			sync.atomic_add(&serverState.metrics.hostPromotions, u64(1))
			ServerLogEvent("host_promoted", matchId, newHostSpectator ? "spectator" : "player")
			if newHostClient != 0 {
				_ = wsserver.ServerSendFrame(server, newHostClient, .Binary, newHostChangedData[:newHostChangedUsed])
				for index in 0 ..< peerJoinCount {
					buffer: [5]u8
					used, ok := wsserver.RelayEncodePeerEvent(buffer[:], .PeerJoined, peerJoinTargets[index])
					if ok do _ = wsserver.ServerSendFrame(server, newHostClient, .Binary, buffer[:used])
				}
			}
			for index in 0 ..< hostChangedTargetCount {
				if hostChangedTargets[index] == newHostClient do continue
				_ = wsserver.ServerSendFrame(server, hostChangedTargets[index], .Binary, newHostChangedData[:newHostChangedUsed])
			}
			return
		}
		ServerLogEvent("room_aborted", matchId, "host_left")
		DbAbortMatch(&serverState.db, matchId)
		for index in 0 ..< closeCount {
			_ = wsserver.ServerCloseClient(server, toClose[index])
		}
		return
	}
	if notifyHost != 0 {
		buffer: [5]u8
		used, ok := wsserver.RelayEncodePeerEvent(buffer[:], .PeerLeft, leftPeer)
		if ok do _ = wsserver.ServerSendFrame(server, notifyHost, .Binary, buffer[:used])
	}
	if releasePlayerSlot && matchId > 0 do DbReleaseClientSlot(&serverState.db, matchId)
}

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
RELAY_HELLO_WINDOW_NS :: i64(10_000_000_000)
RELAY_HELLO_MAX_ATTEMPTS :: 16
RELAY_MAX_CONNECTIONS :: 256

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
}

RelayHelloGuard :: struct {
	client:        wsserver.ClientID,
	windowStartNs: i64,
	attempts:      int,
}

RelayRoom :: struct {
	matchId:           i64,
	hostClient:        wsserver.ClientID,
	hostWindowStartNs: i64,
	hostMessageCount:  int,
	hostByteCount:     int,
	clients:           [wsserver.RELAY_MAX_CLIENTS]RelayClientConn,
	clientCount:       int,
	reconnects:        [wsserver.RELAY_MAX_CLIENTS+1]RelayReconnectSlot,
}

RelayState :: struct {
	server:       wsserver.Server,
	serverThread: ^thread.Thread,
	pingThread:   ^thread.Thread,
	mutex:        sync.Mutex,
	rooms:        [dynamic]RelayRoom,
	preAuth:      [RELAY_MAX_CONNECTIONS]RelayHelloGuard,
	stopping:     bool,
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

RelayInit :: proc(state: ^RelayState, port: int) -> bool {
	state^ = {}
	state.rooms = make([dynamic]RelayRoom, 0, 32)
	events := wsserver.Events {
		onClose   = RelayOnClose,
		onMessage = RelayOnMessage,
	}
	initError := wsserver.ServerInit(
		&state.server,
		net.Endpoint{address = net.IP4_Any, port = port},
		events,
		maxConnections = 256,
		maxMessageSize = wsserver.RELAY_MAX_MESSAGE_BYTES,
		closeTimeout = 500 * time.Millisecond,
		sendTimeout = RELAY_SEND_TIMEOUT,
		userContext = rawptr(state),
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

RelayDeinit :: proc(state: ^RelayState) {
	if state.pingThread != nil {
		sync.atomic_store(&state.stopping, true)
		thread.join(state.pingThread)
		thread.destroy(state.pingThread)
		state.pingThread = nil
	}
	if state.serverThread != nil {
		wsserver.ServerStop(&state.server)
		thread.join(state.serverThread)
		thread.destroy(state.serverThread)
		state.serverThread = nil
		wsserver.ServerDeinit(&state.server)
	}
	delete(state.rooms)
	state.rooms = {}
}

RelayFindRoom :: proc(state: ^RelayState, matchId: i64) -> int {
	for room, index in state.rooms {
		if room.matchId == matchId do return index
	}
	return -1
}

RelayFindConnection :: proc(state: ^RelayState, client: wsserver.ClientID) -> (roomIndex: int, isHost: bool, clientIndex: int, found: bool) {
	for room, index in state.rooms {
		if room.hostClient == client do return index, true, -1, true
		for clientIndex in 0 ..< room.clientCount {
			if room.clients[clientIndex].client == client {
				return index, false, clientIndex, true
			}
		}
	}
	return -1, false, -1, false
}

RelayFindFreePeerId :: proc(room: ^RelayRoom) -> wsserver.RelayPeerID {
	for id in 1 ..= wsserver.RELAY_MAX_CLIENTS {
		peerId := wsserver.RelayPeerID(id)
		used := false
		for index in 0 ..< room.clientCount {
			if room.clients[index].peerId == peerId {
				used = true
				break
			}
		}
		if used do continue
		if room.reconnects[peerId].active do continue
		return peerId
	}
	return 0
}

RelayFindReconnectSlot :: proc(room: ^RelayRoom, token: []u8, now: i64) -> int {
	if len(token) != wsserver.RELAY_TOKEN_BYTES do return 0
	for id in 1 ..= wsserver.RELAY_MAX_CLIENTS {
		slot := &room.reconnects[id]
		if !slot.active do continue
		if slot.expiresNs != 0 && now > slot.expiresNs {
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
		for id in 1 ..= wsserver.RELAY_MAX_CLIENTS {
			slot := &room.reconnects[id]
			if slot.active && slot.expiresNs != 0 && now > slot.expiresNs do slot^ = {}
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
	if !wsserver.RelayIsEnvelope(payload) || wsserver.RelayKind(payload[0]) != .Hello do return
	matchId, role, version, token, ok := wsserver.RelayDecodeHello(payload)
	if !ok {
		RelaySendError(state, client, .BadMessage)
		return
	}
	if version != wsserver.RELAY_PROTOCOL_VERSION {
		RelaySendError(state, client, .Version)
		return
	}
	if matchId <= 0 {
		RelaySendError(state, client, .BadMatch)
		return
	}
	if role == .Host && !DbValidateHostKey(&serverState.db, matchId, string(token)) {
		RelaySendError(state, client, .BadMatch)
		return
	}
	matchActive := DbMatchActive(&serverState.db, matchId)
	matchStarted := DbMatchStarted(&serverState.db, matchId)
	if !matchActive && !matchStarted {
		RelaySendError(state, client, .BadMatch)
		return
	}
	if role == .Host && matchStarted {
		RelaySendError(state, client, .BadMatch)
		return
	}
	if role == .Client && matchStarted && wsserver.RelayTokenIsZero(token) {
		RelaySendError(state, client, .BadMatch)
		return
	}
	roomIndex := RelayFindRoom(state, matchId)
	if role == .Client && roomIndex < 0 {
		RelaySendError(state, client, .NoHost)
		return
	}
	if roomIndex < 0 {
		if len(state.rooms) >= wsserver.RELAY_MAX_ROOMS {
			RelaySendError(state, client, .ServerUnavailable)
			return
		}
		append(&state.rooms, RelayRoom{matchId = matchId})
		roomIndex = len(state.rooms)-1
	}
	room := &state.rooms[roomIndex]
	if role == .Host {
		if room.hostClient != 0 {
			RelaySendError(state, client, .HostAlreadyConnected)
			return
		}
		room.hostClient = client
		room.hostWindowStartNs = RelayNowNano()
		RelaySendWelcome(state, client, 0, .Host, nil)
		for index in 0 ..< room.clientCount {
			RelaySendPeerEvent(state, client, .PeerJoined, room.clients[index].peerId)
		}
		return
	}
	if room.hostClient == 0 {
		RelaySendError(state, client, .NoHost)
		return
	}
	if !wsserver.RelayTokenIsZero(token) {
		slotPeerId := RelayFindReconnectSlot(room, token, RelayNowNano())
		if slotPeerId == 0 {
			RelaySendError(state, client, .BadMatch)
			return
		}
		peerId := wsserver.RelayPeerID(slotPeerId)
		slot := &room.reconnects[peerId]
		oldClient: wsserver.ClientID = 0
		replaced := false
		for index in 0 ..< room.clientCount {
			if room.clients[index].peerId != peerId do continue
			oldClient = room.clients[index].client
			room.clients[index].client = client
			room.clients[index].windowStartNs = RelayNowNano()
			room.clients[index].messageCount = 0
			room.clients[index].byteCount = 0
			replaced = true
			break
		}
		if !replaced {
			if room.clientCount >= wsserver.RELAY_MAX_CLIENTS {
				RelaySendError(state, client, .RoomFull)
				return
			}
			room.clients[room.clientCount] = RelayClientConn {
				client        = client,
				peerId        = peerId,
				token         = slot.token,
				windowStartNs = RelayNowNano(),
			}
			room.clientCount += 1
		}
		slot.expiresNs = 0
		RelaySendWelcome(state, client, peerId, .Client, slot.token[:])
		RelaySendPeerEvent(state, room.hostClient, .PeerRejoined, peerId)
		if oldClient != 0 && oldClient != client do _ = wsserver.ServerCloseClient(server, oldClient)
		return
	}
	peerId := RelayFindFreePeerId(room)
	if peerId == 0 || room.clientCount >= wsserver.RELAY_MAX_CLIENTS {
		RelaySendError(state, client, .RoomFull)
		return
	}
	reserveError := DbReserveClientSlot(&serverState.db, matchId)
	if reserveError != .None {
		switch reserveError {
		case .Full:
			RelaySendError(state, client, .RoomFull)
		case .NotFound, .Finished, .Forbidden:
			RelaySendError(state, client, .BadMatch)
		case .None, .Database:
			RelaySendError(state, client, .ServerUnavailable)
		}
		return
	}
	tokenBuffer: [wsserver.RELAY_TOKEN_BYTES]u8
	ApiGenerateToken(tokenBuffer[:])
	slot := &room.reconnects[peerId]
	slot.active = true
	slot.peerId = peerId
	slot.expiresNs = 0
	copy(slot.token[:], tokenBuffer[:])
	room.clients[room.clientCount] = RelayClientConn {
		client        = client,
		peerId        = peerId,
		token         = tokenBuffer,
		windowStartNs = RelayNowNano(),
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
	roomIndex, isHost, clientIndex, found := RelayFindConnection(state, client)
	if !found {
		if !RelayHelloGuardAllow(state, client, now) {
			sync.unlock(&state.mutex)
			RelaySendError(state, client, .BadMessage)
			return
		}
		RelayHandleHello(state, server, client, payload)
		sync.unlock(&state.mutex)
		return
	}
	room := &state.rooms[roomIndex]
	if isHost {
		if !RelayRateAllow(&room.hostWindowStartNs, &room.hostMessageCount, &room.hostByteCount, len(payload), now) {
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
			for index in 0 ..< room.clientCount {
				if room.clients[index].peerId != targetPeerId do continue
				kickedClient = room.clients[index].client
				kickedPeer := room.clients[index].peerId
				room.clientCount -= 1
				room.clients[index] = room.clients[room.clientCount]
				room.clients[room.clientCount] = {}
				if kickedPeer <= wsserver.RELAY_MAX_CLIENTS {
					room.reconnects[kickedPeer] = {}
				}
				break
			}
			matchId := room.matchId
			sync.unlock(&state.mutex)
			if kickedClient != 0 {
				DbReleaseClientSlot(&serverState.db, matchId)
				_ = wsserver.ServerCloseClient(server, kickedClient)
			}
			return
		}
		target, exclude, hostPayload, ok := wsserver.RelayDecodeHostSend(payload)
		if !ok {
			sync.unlock(&state.mutex)
			return
		}
		targets: [wsserver.RELAY_MAX_CLIENTS]wsserver.ClientID
		targetCount := 0
		for index in 0 ..< room.clientCount {
			connection := room.clients[index]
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
	connection := &room.clients[clientIndex]
	if !RelayRateAllow(&connection.windowStartNs, &connection.messageCount, &connection.byteCount, len(payload), now) {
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
	toClose: [wsserver.RELAY_MAX_CLIENTS]wsserver.ClientID
	closeCount := 0
	hostChangedTargets: [wsserver.RELAY_MAX_CLIENTS+1]wsserver.ClientID
	hostChangedTargetCount := 0
	peerJoinTargets: [wsserver.RELAY_MAX_CLIENTS]wsserver.RelayPeerID
	peerJoinCount := 0
	newHostClient: wsserver.ClientID = 0
	newHostChangedData: [9+wsserver.RELAY_TOKEN_BYTES]u8
	newHostChangedUsed := 0
	notifyHost: wsserver.ClientID = 0
	leftPeer: wsserver.RelayPeerID = 0
	matchId: i64 = 0
	hostLeft := false
	clientLeftPeerId: wsserver.RelayPeerID = 0
	sync.lock(&state.mutex)
	RelayHelloGuardClearLocked(state, client)
	closeLoop: for roomIndex in 0 ..< len(state.rooms) {
		room := &state.rooms[roomIndex]
		if room.hostClient == client {
			matchId = room.matchId
			hostLeft = true
			if DbMatchStarted(&serverState.db, matchId) && room.clientCount > 0 {
				newHostIndex := 0
				for index in 1 ..< room.clientCount {
					if room.clients[index].peerId < room.clients[newHostIndex].peerId {
						newHostIndex = index
					}
				}
				newHost := room.clients[newHostIndex]
				newHostClient = newHost.client
				room.clientCount -= 1
				room.clients[newHostIndex] = room.clients[room.clientCount]
				room.clients[room.clientCount] = {}
				room.hostClient = newHost.client
				room.hostWindowStartNs = RelayNowNano()
				room.hostMessageCount = 0
				room.hostByteCount = 0
				if newHost.peerId <= wsserver.RELAY_MAX_CLIENTS {
					room.reconnects[newHost.peerId] = {}
				}
				newHostKey: [wsserver.RELAY_TOKEN_BYTES]u8
				ApiGenerateToken(newHostKey[:])
				DbSetHostKey(&serverState.db, matchId, string(newHostKey[:]))
				used, encoded := wsserver.RelayEncodeHostChanged(
					newHostChangedData[:],
					newHost.peerId,
					u32(room.clientCount),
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
				}
				break closeLoop
			}
			for index in 0 ..< room.clientCount {
				toClose[closeCount] = room.clients[index].client
				closeCount += 1
			}
			last := len(state.rooms)-1
			state.rooms[roomIndex] = state.rooms[last]
			resize(&state.rooms, last)
			break closeLoop
		}
		for clientIndex in 0 ..< room.clientCount {
			if room.clients[clientIndex].client != client do continue
			matchId = room.matchId
			notifyHost = room.hostClient
			leftPeer = room.clients[clientIndex].peerId
			clientLeftPeerId = room.clients[clientIndex].peerId
			room.clientCount -= 1
			room.clients[clientIndex] = room.clients[room.clientCount]
			room.clients[room.clientCount] = {}
			if clientLeftPeerId <= wsserver.RELAY_MAX_CLIENTS {
				if !DbMatchStarted(&serverState.db, matchId) {
					room.reconnects[clientLeftPeerId] = {}
				} else {
					slot := &room.reconnects[clientLeftPeerId]
					if slot.active do slot.expiresNs = RelayNowNano()+RELAY_RECONNECT_TTL_NS
				}
			}
			break closeLoop
		}
	}
	sync.unlock(&state.mutex)
	if hostLeft {
		if newHostChangedUsed > 0 {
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
	if matchId > 0 do DbReleaseClientSlot(&serverState.db, matchId)
}

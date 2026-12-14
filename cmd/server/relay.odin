package main

import "core:net"
import "core:sync"
import "core:thread"
import wsserver "../../wsServer"

RelayClientConn :: struct {
	client: wsserver.ClientID,
	peerId: wsserver.RelayPeerID,
}

RelayRoom :: struct {
	matchId:     i64,
	hostClient:  wsserver.ClientID,
	clients:     [wsserver.RELAY_MAX_CLIENTS]RelayClientConn,
	clientCount: int,
	nextPeerId:  wsserver.RelayPeerID,
}

RelayState :: struct {
	server: wsserver.Server,
	thread: ^thread.Thread,
	mutex:  sync.Mutex,
	rooms:  [dynamic]RelayRoom,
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
		userContext = rawptr(state),
	)
	if initError != .None {
		delete(state.rooms)
		state.rooms = {}
		return false
	}
	state.thread = thread.create_and_start_with_data(
		rawptr(&state.server),
		proc(data: rawptr) {
			_ = wsserver.ServerRun(cast(^wsserver.Server)data)
		},
	)
	if state.thread == nil {
		wsserver.ServerDeinit(&state.server)
		delete(state.rooms)
		state.rooms = {}
		return false
	}
	return true
}

RelayDeinit :: proc(state: ^RelayState) {
	if state.thread != nil {
		wsserver.ServerStop(&state.server)
		thread.join(state.thread)
		thread.destroy(state.thread)
		state.thread = nil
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

RelaySendError :: proc(state: ^RelayState, client: wsserver.ClientID, code: wsserver.RelayErrorCode) {
	buffer: [2]u8
	used, ok := wsserver.RelayEncodeError(buffer[:], code)
	if ok do _ = wsserver.ServerSendFrame(&state.server, client, .Binary, buffer[:used])
}

RelaySendWelcome :: proc(state: ^RelayState, client: wsserver.ClientID, peerId: wsserver.RelayPeerID, role: wsserver.RelayRole) {
	buffer: [6]u8
	used, ok := wsserver.RelayEncodeWelcome(buffer[:], peerId, role)
	if ok do _ = wsserver.ServerSendFrame(&state.server, client, .Binary, buffer[:used])
}

RelaySendPeerEvent :: proc(state: ^RelayState, client: wsserver.ClientID, kind: wsserver.RelayKind, peerId: wsserver.RelayPeerID) {
	buffer: [5]u8
	used, ok := wsserver.RelayEncodePeerEvent(buffer[:], kind, peerId)
	if ok do _ = wsserver.ServerSendFrame(&state.server, client, .Binary, buffer[:used])
}

RelayHandleHello :: proc(state: ^RelayState, client: wsserver.ClientID, payload: []u8) {
	if !wsserver.RelayIsEnvelope(payload) || wsserver.RelayKind(payload[0]) != .Hello do return
	matchId, role, version, ok := wsserver.RelayDecodeHello(payload)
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
	info, exists := DbGetMatch(&serverState.db, matchId)
	if !exists {
		RelaySendError(state, client, .BadMatch)
		return
	}
	finished := info.status == "finished"
	DbMatchInfoDestroy(&info)
	if finished {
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
		append(&state.rooms, RelayRoom{matchId = matchId, nextPeerId = 1})
		roomIndex = len(state.rooms)-1
	}
	room := &state.rooms[roomIndex]
	if role == .Host {
		if room.hostClient != 0 {
			RelaySendError(state, client, .HostAlreadyConnected)
			return
		}
		room.hostClient = client
		RelaySendWelcome(state, client, 0, .Host)
		for index in 0 ..< room.clientCount {
			RelaySendPeerEvent(state, client, .PeerJoined, room.clients[index].peerId)
		}
		return
	}
	if room.hostClient == 0 {
		RelaySendError(state, client, .NoHost)
		return
	}
	if room.clientCount >= wsserver.RELAY_MAX_CLIENTS {
		RelaySendError(state, client, .RoomFull)
		return
	}
	peerId := room.nextPeerId
	room.nextPeerId += 1
	if room.nextPeerId == 0 do room.nextPeerId = 1
	room.clients[room.clientCount] = RelayClientConn{client = client, peerId = peerId}
	room.clientCount += 1
	RelaySendWelcome(state, client, peerId, .Client)
	RelaySendPeerEvent(state, room.hostClient, .PeerJoined, peerId)
}

RelayOnMessage :: proc(server: ^wsserver.Server, client: wsserver.ClientID, opcode: wsserver.Opcode, payload: []byte) {
	if opcode != .Binary do return
	state := cast(^RelayState)wsserver.ServerGetContext(server)
	if state == nil do return
	sync.lock(&state.mutex)
	defer sync.unlock(&state.mutex)

	roomIndex, isHost, clientIndex, found := RelayFindConnection(state, client)
	if !found {
		RelayHandleHello(state, client, payload)
		return
	}
	room := &state.rooms[roomIndex]
	if isHost {
		target, exclude, hostPayload, ok := wsserver.RelayDecodeHostSend(payload)
		if !ok do return
		for index in 0 ..< room.clientCount {
			connection := room.clients[index]
			if target != 0 && connection.peerId != target do continue
			if exclude != 0 && connection.peerId == exclude do continue
			_ = wsserver.ServerSendFrame(server, connection.client, .Binary, hostPayload)
		}
		return
	}
	if room.hostClient == 0 do return
	buffer: [wsserver.RELAY_MAX_MESSAGE_BYTES]u8
	used, ok := wsserver.RelayEncodeClientPacket(
		buffer[:],
		room.clients[clientIndex].peerId,
		payload,
	)
	if ok {
		_ = wsserver.ServerSendFrame(server, room.hostClient, .Binary, buffer[:used])
	}
}

RelayOnClose :: proc(server: ^wsserver.Server, client: wsserver.ClientID) {
	state := cast(^RelayState)wsserver.ServerGetContext(server)
	if state == nil do return
	toClose: [wsserver.RELAY_MAX_CLIENTS]wsserver.ClientID
	closeCount := 0
	sync.lock(&state.mutex)
	closeLoop: for roomIndex in 0 ..< len(state.rooms) {
		room := &state.rooms[roomIndex]
		if room.hostClient == client {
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
			peerId := room.clients[clientIndex].peerId
			room.clientCount -= 1
			room.clients[clientIndex] = room.clients[room.clientCount]
			room.clients[room.clientCount] = {}
			if room.hostClient != 0 {
				buffer: [5]u8
				used, ok := wsserver.RelayEncodePeerEvent(buffer[:], .PeerLeft, peerId)
				if ok {
					_ = wsserver.ServerSendFrame(server, room.hostClient, .Binary, buffer[:used])
				}
			}
			break closeLoop
		}
	}
	sync.unlock(&state.mutex)
	for index in 0 ..< closeCount {
		_ = wsserver.ServerCloseClient(server, toClose[index])
	}
}

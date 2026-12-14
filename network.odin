package main

import "base:runtime"
import "core:fmt"
import "core:net"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import wsserver "wsServer"

NET_COMMAND_DECODE_MAX :: 64

NetworkRole :: enum {
	None,
	Host,
	Client,
}

NetClientPhase :: enum {
	None,
	Connecting,
	Joining,
	World,
	Failed,
	Disconnected,
}

NetInboxKind :: enum {
	Message,
	Connected,
	ConnectFailed,
	Disconnected,
}

NET_INBOX_CAPACITY :: 128

NetInboxEntry :: struct {
	kind: NetInboxKind,
	size: int,
	data: [NET_MAX_MESSAGE_BYTES]u8,
}

NetInbox :: struct {
	mutex:   sync.Mutex,
	entries: [NET_INBOX_CAPACITY]NetInboxEntry,
	head:    int,
	tail:    int,
	count:   int,
}

NetPeer :: struct {
	client:        wsserver.RelayPeerID,
	connected:     bool,
	assigned:      bool, // Welcome sent, waiting for config ack
	ready:         bool, // Config accepted, slot is live
	kingdom:       int,
	completedTick: u64,
	tickSeen:      bool,
}

Network :: struct {
	role:               NetworkRole,
	allocator:          runtime.Allocator,
	inbox:              ^NetInbox,
	linkThread:         ^thread.Thread,
	linkSocket:         net.TCP_Socket,
	linkSendMutex:      sync.Mutex,
	linkStop:           bool,
	linkMaskState:      u64,
	linkAddress:        [128]u8,
	linkAddressLen:     int,
	matchId:            i64,
	relayErrorCode:     wsserver.RelayErrorCode,
	relayErrorSet:      bool,
	baseConfig:         SessionConfig,
	remoteMask:         bit_set[0..<KINGDOMS_CAPACITY],
	peers:              [NET_MAX_PLAYERS]NetPeer,
	matchStarted:       bool,
	lastHostTickSent:   u64,
	hostTickSent:       bool,
	lastHashTick:       u64,
	clientPhase:        NetClientPhase,
	clientConfig:       SessionConfig,
	welcomeReady:       bool,
	rejectReason:       NetRejectReason,
	hostTick:           u64,
	hostTickSeen:       bool,
	lastClientTickSent: u64,
	clientTickSent:     bool,
	desyncCount:        int,
}

NetworkInit :: proc(n: ^Network) {
	n^ = {}
	n.allocator = context.allocator
	n.inbox = new(NetInbox, n.allocator)
	for &peer in n.peers do peer.kingdom = -1
}

NetworkDeinit :: proc(n: ^Network) {
	NetworkStop(n)
	if n.inbox != nil do free(n.inbox, n.allocator)
	n.inbox = nil
}

NetInboxPush :: proc(n: ^Network, kind: NetInboxKind, data: []u8) {
	inbox := n.inbox
	if inbox == nil do return
	sync.lock(&inbox.mutex)
	if inbox.count < NET_INBOX_CAPACITY {
		entry := &inbox.entries[inbox.tail]
		entry.kind = kind
		entry.size = min(len(data), len(entry.data))
		if entry.size > 0 do copy(entry.data[:entry.size], data[:entry.size])
		inbox.tail = (inbox.tail+1)%NET_INBOX_CAPACITY
		inbox.count += 1
	}
	sync.unlock(&inbox.mutex)
}

NetInboxPop :: proc(n: ^Network, buffer: []u8) -> (kind: NetInboxKind, size: int, found: bool) {
	inbox := n.inbox
	if inbox == nil do return
	sync.lock(&inbox.mutex)
	if inbox.count > 0 {
		entry := &inbox.entries[inbox.head]
		kind = entry.kind
		size = min(entry.size, len(buffer))
		if size > 0 do copy(buffer[:size], entry.data[:size])
		inbox.head = (inbox.head+1)%NET_INBOX_CAPACITY
		inbox.count -= 1
		found = true
	}
	sync.unlock(&inbox.mutex)
	return
}

NetInboxClear :: proc(n: ^Network) {
	inbox := n.inbox
	if inbox == nil do return
	sync.lock(&inbox.mutex)
	inbox.head = 0
	inbox.tail = 0
	inbox.count = 0
	sync.unlock(&inbox.mutex)
}

// --- relay link --------------------------------------------------------------

NetworkLinkOpen :: proc(n: ^Network, relayUrl: string) -> bool {
	address := relayUrl
	if strings.has_prefix(address, "ws://") {
		address = address[len("ws://"):]
	} else if strings.has_prefix(address, "http://") {
		address = address[len("http://"):]
	} else if strings.has_prefix(address, "wss://") || strings.has_prefix(address, "https://") {
		return false
	}
	if slash := strings.index_byte(address, '/'); slash >= 0 do address = address[:slash]
	if len(address) == 0 do return false
	if strings.index_byte(address, ':') < 0 {
		if len(address)+6 > len(n.linkAddress) do return false
		n.linkAddressLen = len(
			fmt.bprintf(n.linkAddress[:], "%s:%d", address, wsserver.RELAY_DEFAULT_PORT),
		)
	} else {
		if len(address) > len(n.linkAddress) do return false
		copy(n.linkAddress[:], address)
		n.linkAddressLen = len(address)
	}
	sync.atomic_store(&n.linkStop, false)
	n.linkMaskState = u64(time.to_unix_nanoseconds(time.now())) ~ 0x9E3779B97F4A7C15
	n.linkThread = thread.create_and_start_with_data(rawptr(n), WsClientThreadMain)
	return n.linkThread != nil
}

NetworkStopLink :: proc(n: ^Network) {
	if n.linkThread != nil {
		sync.atomic_store(&n.linkStop, true)
		sync.lock(&n.linkSendMutex)
		if n.linkSocket != 0 do _ = net.shutdown(n.linkSocket, .Both)
		sync.unlock(&n.linkSendMutex)
		thread.join(n.linkThread)
		thread.destroy(n.linkThread)
		n.linkThread = nil
	}
	sync.lock(&n.linkSendMutex)
	n.linkSocket = 0
	sync.unlock(&n.linkSendMutex)
}

// --- host state --------------------------------------------------------------

NetworkHostStart :: proc(n: ^Network, w: ^World, matchId: i64, relayUrl: string) -> bool {
	if n.role != .None || w == nil || matchId <= 0 do return false
	n.role = .Host
	n.matchId = matchId
	n.baseConfig = WorldSessionConfig(w)
	n.remoteMask = w.humanKingdoms
	if w.playerKingdom >= 0 do n.remoteMask -= {w.playerKingdom}
	if NetworkHostExpectedCount(n) > NET_MAX_PLAYERS {
		n.role = .None
		return false
	}
	for &peer in n.peers do peer = NetPeer{kingdom = -1}
	n.relayErrorSet = false
	n.relayErrorCode = .None
	if !NetworkLinkOpen(n, relayUrl) {
		n.role = .None
		return false
	}
	return true
}

NetworkHostExpectedCount :: proc(n: ^Network) -> int {
	count := 0
	for kingdom in 0 ..< KINGDOMS_CAPACITY {
		if kingdom in n.remoteMask do count += 1
	}
	return count
}

NetworkHostReadyCount :: proc(n: ^Network) -> int {
	count := 0
	for peer in n.peers {
		if peer.connected && peer.assigned && peer.ready do count += 1
	}
	return count
}

NetworkHostAllReady :: proc(n: ^Network) -> bool {
	expected := NetworkHostExpectedCount(n)
	return expected > 0 && NetworkHostReadyCount(n) >= expected
}

NetworkHostBeginMatch :: proc(n: ^Network) {
	n.matchStarted = true
	n.hostTickSent = false
	n.lastHashTick = 0
}

NetworkHostRunning :: proc(n: ^Network) -> bool {
	return n.role == .Host && n.linkThread != nil && !thread.is_done(n.linkThread) &&
		!n.relayErrorSet && !sync.atomic_load(&n.linkStop)
}

NetworkHostSendRaw :: proc(n: ^Network, target, exclude: wsserver.RelayPeerID, payload: []u8) -> bool {
	if n.role != .Host do return false
	buffer: [wsserver.RELAY_MAX_MESSAGE_BYTES]u8
	used, ok := wsserver.RelayEncodeHostSend(buffer[:], target, exclude, payload)
	if !ok do return false
	return WsClientSendFrame(n, .Binary, buffer[:used])
}

NetworkHostReject :: proc(n: ^Network, client: wsserver.RelayPeerID, reason: NetRejectReason) {
	buffer: [SESSION_PACKET_HEADER_BYTES+1]u8
	used, ok := NetEncodeRejectPacket(buffer[:], reason)
	if ok do _ = NetworkHostSendRaw(n, client, 0, buffer[:used])
}

// --- client state ------------------------------------------------------------

NetworkClientStart :: proc(n: ^Network, matchId: i64, relayUrl: string) -> bool {
	if matchId <= 0 do return false
	NetworkStop(n)
	n.role = .Client
	n.matchId = matchId
	n.clientPhase = .Connecting
	n.welcomeReady = false
	n.hostTickSeen = false
	n.clientTickSent = false
	n.rejectReason = .None
	n.desyncCount = 0
	n.relayErrorSet = false
	n.relayErrorCode = .None
	if !NetworkLinkOpen(n, relayUrl) {
		n.clientPhase = .Failed
		n.role = .None
		return false
	}
	return true
}

NetworkSendRelayHello :: proc(n: ^Network, role: wsserver.RelayRole) -> bool {
	buffer: [32]u8
	used, ok := wsserver.RelayEncodeHello(buffer[:], n.matchId, role)
	if !ok do return false
	return WsClientSendFrame(n, .Binary, buffer[:used])
}

// --- lifecycle ---------------------------------------------------------------

NetworkStop :: proc(n: ^Network) {
	NetworkStopLink(n)
	NetInboxClear(n)
	n.role = .None
	n.matchStarted = false
	n.clientPhase = .None
	n.matchId = 0
	n.relayErrorSet = false
	n.relayErrorCode = .None
	n.welcomeReady = false
	n.hostTickSeen = false
	n.clientTickSent = false
	n.hostTickSent = false
	n.lastHostTickSent = 0
	n.lastClientTickSent = 0
	n.lastHashTick = 0
	n.rejectReason = .None
	for &peer in n.peers do peer = NetPeer{kingdom = -1}
}

// --- message decoding --------------------------------------------------------

NetDecodeCommands :: proc(data: []u8, entries: []LoggedCommand) -> (count: int, ok: bool) {
	kind, payload, _, packetOk := SessionDecodePacket(data)
	if !packetOk || kind != .Commands do return 0, false
	reader := WireRead{buf = payload, ok = true}
	count = int(WireGetU32(&reader))
	if !reader.ok || count < 0 || count > len(entries) do return 0, false
	for index in 0 ..< count {
		entry, used, entryOk := LoggedCommandDecode(payload[reader.pos:])
		if !entryOk do return 0, false
		reader.pos += used
		entries[index] = entry
	}
	return count, true
}

NetClientConfigValid :: proc(config: SessionConfig) -> bool {
	if config.protocolVersion != SESSION_PROTOCOL_VERSION do return false
	if config.width < 64 || config.width != config.height do return false
	if int(config.width) > WORLD_MAX_DIMENSION do return false
	if config.kingdomCount < 2 || int(config.kingdomCount) > KINGDOMS_CAPACITY do return false
	if !config.spectator {
		local := int(config.localKingdom)
		if local < 0 || local >= KINGDOMS_CAPACITY do return false
		if !(local in config.humanKingdoms) do return false
	}
	settings := WorldGenerationSettingsForMatch(config.seed, int(config.width))
	return WorldGenerationHash(settings) == config.generationHash
}

NetVerifyHash :: proc(n: ^Network, w: ^World, tick, peerHash: u64) {
	if w == nil || tick != w.simulationTick do return
	localHash := SessionHashWithState(w, WorldStateHash(w, false))
	if localHash == peerHash do return
	w.desyncDetected = true
	n.desyncCount += 1
	if n.desyncCount == 1 {
		fmt.eprintf(
			"DESYNC tick=%d local=%016x peer=%016x\n",
			tick,
			localHash,
			peerHash,
		)
	}
}

// --- peer table --------------------------------------------------------------

NetworkFindPeer :: proc(n: ^Network, client: wsserver.RelayPeerID) -> int {
	for index in 0 ..< len(n.peers) {
		if n.peers[index].client == client && n.peers[index].connected do return index
	}
	return -1
}

NetworkFindFreeSlot :: proc(n: ^Network) -> int {
	for kingdom in 0 ..< KINGDOMS_CAPACITY {
		if !(kingdom in n.remoteMask) do continue
		used := false
		for peer in n.peers {
			if peer.connected && peer.assigned && peer.kingdom == kingdom {
				used = true
				break
			}
		}
		if !used do return kingdom
	}
	return -1
}

NetworkHostPeerOpen :: proc(n: ^Network, peer: wsserver.RelayPeerID) {
	if NetworkFindPeer(n, peer) >= 0 do return
	for peerIndex in 0 ..< len(n.peers) {
		if n.peers[peerIndex].connected do continue
		n.peers[peerIndex] = NetPeer{client = peer, connected = true, kingdom = -1}
		return
	}
}

NetworkPeerDisconnect :: proc(n: ^Network, client: wsserver.RelayPeerID) {
	for &peer in n.peers {
		if peer.client != client || !peer.connected do continue
		peer.connected = false
		peer.ready = false
		if !n.matchStarted {
			peer.assigned = false
			peer.kingdom = -1
			peer.client = 0
		}
		return
	}
}

// --- session messages --------------------------------------------------------

NetworkHostHandleMessage :: proc(n: ^Network, w: ^World, client: wsserver.RelayPeerID, data: []u8) {
	peerIndex := NetworkFindPeer(n, client)
	if peerIndex < 0 do return
	peer := &n.peers[peerIndex]
	kind, payload, _, ok := SessionDecodePacket(data)
	if !ok {
		NetworkHostReject(n, client, .InvalidMessage)
		return
	}
	switch kind {
	case .Join:
		if peer.assigned {
			config := n.baseConfig
			config.localKingdom = i8(peer.kingdom)
			config.spectator = false
			buffer: [SESSION_PACKET_HEADER_BYTES+128]u8
			used, encoded := NetEncodeWelcomePacket(buffer[:], config)
			if encoded do _ = NetworkHostSendRaw(n, client, 0, buffer[:used])
			return
		}
		slot := NetworkFindFreeSlot(n)
		if slot < 0 {
			NetworkHostReject(n, client, .Full)
			return
		}
		peer.assigned = true
		peer.ready = false
		peer.kingdom = slot
		peer.completedTick = 0
		peer.tickSeen = false
		config := n.baseConfig
		config.localKingdom = i8(slot)
		config.spectator = false
		buffer: [SESSION_PACKET_HEADER_BYTES+128]u8
		used, encoded := NetEncodeWelcomePacket(buffer[:], config)
		if encoded do _ = NetworkHostSendRaw(n, client, 0, buffer[:used])
	case .Config:
		if !peer.assigned {
			NetworkHostReject(n, client, .InvalidMessage)
			return
		}
		config, _, decoded := SessionConfigDecode(payload)
		if !decoded || !SessionConfigCompatible(n.baseConfig, config) {
			NetworkHostReject(n, client, .ConfigMismatch)
			return
		}
		peer.ready = true
	case .Commands:
		if w == nil || !peer.ready {
			NetworkHostReject(n, client, .InvalidMessage)
			return
		}
		entries: [NET_COMMAND_DECODE_MAX]LoggedCommand
		count, decoded := NetDecodeCommands(data, entries[:])
		if !decoded {
			NetworkHostReject(n, client, .InvalidMessage)
			return
		}
		for index in 0 ..< count {
			entry := entries[index]
			if !entry.accepted || entry.source != .Human || entry.kingdom != peer.kingdom {
				NetworkHostReject(n, client, .InvalidMessage)
				return
			}
		}
		for index in 0 ..< count {
			entry := entries[index]
			_ = WorldQueueCommandScheduled(w, entry.kingdom, entry.command, entry.tick, entry.origin)
		}
		_ = NetworkHostSendRaw(n, 0, client, data)
	case .Hash:
		if w == nil || len(payload) < 16 do return
		reader := WireRead{buf = payload, ok = true}
		tick := WireGetU64(&reader)
		hash := WireGetU64(&reader)
		NetVerifyHash(n, w, tick, hash)
	case .Tick:
		if len(payload) < 8 do return
		reader := WireRead{buf = payload, ok = true}
		tick := WireGetU64(&reader)
		if w != nil && tick > w.simulationTick+SESSION_INPUT_DELAY_TICKS do return
		peer.completedTick = tick
		peer.tickSeen = true
	case .Welcome, .Reject:
	}
}

NetworkClientHandleMessage :: proc(n: ^Network, w: ^World, data: []u8) {
	kind, payload, _, ok := SessionDecodePacket(data)
	if !ok do return
	switch kind {
	case .Welcome:
		if n.welcomeReady do return
		config, _, decoded := SessionConfigDecode(payload)
		if !decoded || !NetClientConfigValid(config) {
			n.clientPhase = .Failed
			n.rejectReason = .ConfigMismatch
			return
		}
		n.clientConfig = config
		n.welcomeReady = true
		buffer: [SESSION_PACKET_HEADER_BYTES+128]u8
		used, encoded := SessionEncodeConfigPacket(buffer[:], config)
		if encoded do _ = WsClientSendFrame(n, .Binary, buffer[:used])
	case .Reject:
		n.clientPhase = .Failed
		if len(payload) >= 1 do n.rejectReason = NetRejectReason(payload[0])
	case .Commands:
		if w == nil do return
		entries: [NET_COMMAND_DECODE_MAX]LoggedCommand
		count, decoded := NetDecodeCommands(data, entries[:])
		if !decoded do return
		for index in 0 ..< count {
			entry := entries[index]
			if !entry.accepted || entry.source != .Human do continue
			_ = WorldQueueCommandScheduled(w, entry.kingdom, entry.command, entry.tick, entry.origin)
		}
	case .Hash:
		if w == nil || len(payload) < 16 do return
		reader := WireRead{buf = payload, ok = true}
		tick := WireGetU64(&reader)
		hash := WireGetU64(&reader)
		NetVerifyHash(n, w, tick, hash)
	case .Tick:
		if len(payload) < 8 do return
		reader := WireRead{buf = payload, ok = true}
		tick := WireGetU64(&reader)
		n.hostTick = tick
		n.hostTickSeen = true
	case .Join, .Config:
	}
}

NetworkHostHandleRelayMessage :: proc(n: ^Network, w: ^World, data: []u8) {
	if len(data) == 0 do return
	kind := wsserver.RelayKind(data[0])
	switch kind {
	case .PeerJoined:
		eventKind, peerId, ok := wsserver.RelayDecodePeerEvent(data)
		if ok && eventKind == .PeerJoined do NetworkHostPeerOpen(n, peerId)
	case .PeerLeft:
		eventKind, peerId, ok := wsserver.RelayDecodePeerEvent(data)
		if ok && eventKind == .PeerLeft do NetworkPeerDisconnect(n, peerId)
	case .ClientPacket:
		sender, payload, ok := wsserver.RelayDecodeClientPacket(data)
		if ok do NetworkHostHandleMessage(n, w, sender, payload)
	case .Welcome:
	case .Error:
		code, ok := wsserver.RelayDecodeError(data)
		if ok {
			n.relayErrorSet = true
			n.relayErrorCode = code
		}
	case .Hello, .HostSend:
	}
}

NetworkClientHandleEnvelope :: proc(n: ^Network, data: []u8) {
	kind := wsserver.RelayKind(data[0])
	switch kind {
	case .Welcome:
	case .Error:
		code, ok := wsserver.RelayDecodeError(data)
		n.clientPhase = .Failed
		if ok {
			switch code {
			case .Version:
				n.rejectReason = .Protocol
			case .RoomFull:
				n.rejectReason = .Full
			case .None, .BadMessage, .BadMatch, .HostAlreadyConnected, .ServerUnavailable, .NoHost:
				n.rejectReason = .InvalidMessage
			}
		} else {
			n.rejectReason = .InvalidMessage
		}
	case .PeerJoined, .PeerLeft, .ClientPacket, .HostSend, .Hello:
	}
}

NetworkProcessInbox :: proc(n: ^Network, w: ^World) {
	buffer: [NET_MAX_MESSAGE_BYTES]u8
	for {
		kind, size, found := NetInboxPop(n, buffer[:])
		if !found do break
		data := buffer[:size]
		switch kind {
		case .Message:
			if n.role == .Host {
				NetworkHostHandleRelayMessage(n, w, data)
			} else if n.role == .Client {
				if wsserver.RelayIsEnvelope(data) {
					NetworkClientHandleEnvelope(n, data)
				} else {
					NetworkClientHandleMessage(n, w, data)
				}
			}
		case .Connected:
			if n.role == .Host {
				_ = NetworkSendRelayHello(n, .Host)
			} else if n.role == .Client {
				n.clientPhase = .Joining
				_ = NetworkSendRelayHello(n, .Client)
				packetBuffer: [SESSION_PACKET_HEADER_BYTES]u8
				used, encoded := NetEncodeJoinPacket(packetBuffer[:])
				if encoded do _ = WsClientSendFrame(n, .Binary, packetBuffer[:used])
			}
		case .ConnectFailed:
			if n.role == .Client {
				n.clientPhase = .Failed
				if n.rejectReason == .None do n.rejectReason = .Protocol
			} else if n.role == .Host {
				n.relayErrorSet = true
				n.relayErrorCode = .ServerUnavailable
			}
		case .Disconnected:
			if n.role == .Client {
				if n.clientPhase != .Failed do n.clientPhase = .Disconnected
			} else if n.role == .Host {
				n.relayErrorSet = true
				if n.relayErrorCode == .None do n.relayErrorCode = .ServerUnavailable
			}
		}
	}
}

// --- session data exchange ---------------------------------------------------

NetworkFlushOutgoing :: proc(n: ^Network, w: ^World) {
	if len(w.outgoingCommands) == 0 do return
	buffer: [NET_MAX_MESSAGE_BYTES]u8
	batch: [NET_COMMAND_BATCH_MAX]LoggedCommand
	index := 0
	for index < len(w.outgoingCommands) {
		count := min(NET_COMMAND_BATCH_MAX, len(w.outgoingCommands)-index)
		for batchIndex in 0 ..< count do batch[batchIndex] = w.outgoingCommands[index+batchIndex]
		used, encoded := SessionEncodeCommandsPacket(buffer[:], batch[:count])
		if encoded {
			if n.role == .Host {
				_ = NetworkHostSendRaw(n, 0, 0, buffer[:used])
			} else if n.role == .Client {
				_ = WsClientSendFrame(n, .Binary, buffer[:used])
			}
		}
		index += count
	}
	resize(&w.outgoingCommands, 0)
}

NetworkSendHash :: proc(n: ^Network, w: ^World) {
	tick := w.simulationTick
	if tick == 0 || tick%NET_HASH_INTERVAL != 0 || tick == n.lastHashTick do return
	n.lastHashTick = tick
	buffer: [SESSION_PACKET_HEADER_BYTES+16]u8
	used, encoded := SessionEncodeHashPacket(
		buffer[:],
		tick,
		SessionHashWithState(w, WorldStateHash(w, false)),
	)
	if !encoded do return
	if n.role == .Host {
		_ = NetworkHostSendRaw(n, 0, 0, buffer[:used])
	} else if n.role == .Client {
		_ = WsClientSendFrame(n, .Binary, buffer[:used])
	}
}

NetworkFlush :: proc(n: ^Network, w: ^World) {
	if w == nil do return
	if n.role == .Host {
		if !n.matchStarted do return
		NetworkFlushOutgoing(n, w)
		if !n.hostTickSent || w.simulationTick != n.lastHostTickSent {
			n.hostTickSent = true
			n.lastHostTickSent = w.simulationTick
			buffer: [SESSION_PACKET_HEADER_BYTES+8]u8
			used, encoded := NetEncodeTickPacket(buffer[:], w.simulationTick)
			if encoded do _ = NetworkHostSendRaw(n, 0, 0, buffer[:used])
		}
		NetworkSendHash(n, w)
	} else if n.role == .Client {
		NetworkFlushOutgoing(n, w)
		if !n.clientTickSent || w.simulationTick != n.lastClientTickSent {
			n.clientTickSent = true
			n.lastClientTickSent = w.simulationTick
			buffer: [SESSION_PACKET_HEADER_BYTES+8]u8
			used, encoded := NetEncodeTickPacket(buffer[:], w.simulationTick)
			if encoded do _ = WsClientSendFrame(n, .Binary, buffer[:used])
		}
		NetworkSendHash(n, w)
	}
}

// Only advance tick T once every peer has sent everything it could queue for T.
NetworkComputeTickGate :: proc(n: ^Network, w: ^World) {
	if w == nil do return
	if !w.networkActive {
		w.networkTickAllowed = true
		return
	}
	nextTick := w.simulationTick+1
	allowed := false
	switch n.role {
	case .Host:
		if n.matchStarted {
			allowed = true
			for peer in n.peers {
				if !peer.connected || !peer.assigned do continue
				if !peer.tickSeen ||
					nextTick > peer.completedTick+SESSION_INPUT_DELAY_TICKS-1 {
					allowed = false
					break
				}
			}
		}
	case .Client:
		allowed = n.hostTickSeen && nextTick <= n.hostTick+SESSION_INPUT_DELAY_TICKS-1
	case .None:
	}
	w.networkTickAllowed = allowed
}

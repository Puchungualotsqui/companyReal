package main

import "base:runtime"
import "core:fmt"
import "core:net"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import wsserver "wsServer"

// Compile-time switch. Multiplayer is enabled by default; opt out with -define:MULTIPLAYER=false.
// Demo builds are always singleplayer.
MULTIPLAYER :: #config(MULTIPLAYER, true) && !DEMO

when MULTIPLAYER {
	NET_COMMAND_DECODE_MAX :: 64
	NET_HASH_HISTORY :: 8
	NET_HELD_COMMANDS_MAX :: 1024
	NET_RESYNC_BATCH_MAX :: 128
	NET_RESYNC_CHUNK_MAX :: NET_MAX_MESSAGE_BYTES-9
	NETWORK_STALL_TIMEOUT_NS :: u64(8_000_000_000)
	NETWORK_JOIN_TIMEOUT_NS :: u64(20_000_000_000)
	NETWORK_HOST_STALL_TIMEOUT_NS :: u64(10_000_000_000)
	NETWORK_RESYNC_TIMEOUT_NS :: u64(60_000_000_000)
	NETWORK_LOBBY_TIMEOUT_NS :: u64(10_000_000_000)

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

	NetHashSample :: struct {
		tick: u64,
		hash: u64,
		used: bool,
	}

	NetHashRing :: struct {
		samples: [NET_HASH_HISTORY]NetHashSample,
		next:    int,
		count:   int,
	}

	NetPeer :: struct {
		client:            wsserver.RelayPeerID,
		connected:         bool,
		assigned:          bool, // Welcome sent, waiting for config ack
		ready:             bool, // Config accepted, slot is live
		kingdom:           int,
		spectator:         bool, // Host-side observer seat
		name:              PlayerName,
		nameLen:           u8,
		steamId:           u64,
		completedTick:     u64,
		tickSeen:          bool,
		hashes:            NetHashRing,
		resyncing:         bool,
		resyncTick:        u64,
		resyncSince:       u64,
		stallSince:        u64,
		connectSince:      u64,
		resyncSending:       bool,
		resyncSendIndex:     int,
		resyncSendCursor:    int,
		resyncSendPending:   int,
		resyncSendPace:      u8,
		resyncEntryCount:    int,
		resyncPendingCount:  int,
		reportHash:          u64,
		reportHashSet:       bool,
		rejoinAwaiting:      bool,
	}

	Network :: struct {
		role:                   NetworkRole,
		allocator:              runtime.Allocator,
		inbox:                  ^NetInbox,
		linkThread:             ^thread.Thread,
		linkSocket:             net.TCP_Socket,
		linkSecure:             bool,
		linkTlsReady:           bool,
		linkTls:                TlsClient,
		linkHost:               [256]u8,
		linkHostLen:            int,
		linkSendMutex:          sync.Mutex,
		linkStop:               bool,
		linkMaskState:          u64,
		linkAddress:            [128]u8,
		linkAddressLen:         int,
		matchId:                i64,
		token:                  [wsserver.RELAY_TOKEN_BYTES]u8,
		clientPeerId:           wsserver.RelayPeerID,
		reconnectTokenSet:      bool,
		resuming:               bool,
		migrationHold:          bool, // Pause sim for migration or resync
		holdSinceNs:            u64,
		migrationNewHost:       bool,
		migrationExpectedPeers: int,
		migrationStartNs:       u64,
		migrationHostKey:       [wsserver.RELAY_TOKEN_BYTES]u8,
		migrationHostKeyLen:    int,
		hostResyncLog:          [dynamic]LoggedCommand,
		hostResyncActive:       bool,
		hostResyncComplete:     bool,
		hostResyncTarget:       u64,
		hostResyncHash:         u64,
		hostResyncBase:         u64,
		hostResyncExpected:     int,
		resyncAwaitingHost:     bool,
		resyncApplying:         bool,
		heldCommands:           [dynamic]LoggedCommand,
		localHashes:            NetHashRing,
		hostHashes:             NetHashRing,
		resyncRequested:        bool,
		resyncTick:             u64,
		resyncHash:             u64,
		hostLastTickNs:         u64,
		relayErrorCode:         wsserver.RelayErrorCode,
		relayErrorSet:          bool,
		baseConfig:             SessionConfig,
		remoteMask:             bit_set[0..<KINGDOMS_CAPACITY],
		seatNames:              [KINGDOMS_CAPACITY]PlayerName,
		seatNameLens:           [KINGDOMS_CAPACITY]u8,
		localSeatChanged:       bool,
		peers:                  [NET_MAX_PLAYERS]NetPeer,
		matchStarted:           bool,
		lastHostTickSent:       u64,
		hostTickSent:           bool,
		lastHashTick:           u64,
		clientPhase:            NetClientPhase,
		clientConfig:           SessionConfig,
		localName:              PlayerName,
		localNameLen:           u8,
		localSteamId:           u64,
		localSpectator:         bool, // Requested relay role for client joins
		roster:                 [NET_ROSTER_CAPACITY]RosterEntry,
		rosterCount:            int,
		welcomeReady:           bool,
		rejectReason:           NetRejectReason,
		hostTick:               u64,
		hostTickSeen:           bool,
		lastClientTickSent:     u64,
		clientTickSent:         bool,
		desyncCount:            int,
	}

	NetworkInit :: proc(n: ^Network) {
		n^ = {}
		n.allocator = context.allocator
		n.inbox = new(NetInbox, n.allocator)
		n.hostResyncLog = make([dynamic]LoggedCommand, 0, 64)
		n.heldCommands = make([dynamic]LoggedCommand, 0, 64)
		for &peer in n.peers do peer.kingdom = -1
	}

	NetworkDeinit :: proc(n: ^Network) {
		NetworkStop(n)
		delete(n.hostResyncLog)
		n.hostResyncLog = {}
		delete(n.heldCommands)
		n.heldCommands = {}
		if n.inbox != nil do free(n.inbox, n.allocator)
		n.inbox = nil
	}

	NetInboxPush :: proc(n: ^Network, kind: NetInboxKind, data: []u8) {
		inbox := n.inbox
		if inbox == nil do return
		for {
			sync.lock(&inbox.mutex)
			if inbox.count < NET_INBOX_CAPACITY {
				entry := &inbox.entries[inbox.tail]
				entry.kind = kind
				entry.size = min(len(data), len(entry.data))
				if entry.size > 0 do copy(entry.data[:entry.size], data[:entry.size])
				inbox.tail = (inbox.tail+1)%NET_INBOX_CAPACITY
				inbox.count += 1
				sync.unlock(&inbox.mutex)
				return
			}
			sync.unlock(&inbox.mutex)
			if sync.atomic_load(&n.linkStop) do return
			time.sleep(1 * time.Millisecond)
		}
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

	NetworkNowNs :: proc() -> u64 {
		return u64(time.to_unix_nanoseconds(time.now()))
	}

	NetworkBeginHold :: proc(n: ^Network) {
		n.migrationHold = true
		n.holdSinceNs = NetworkNowNs()
	}

	NetworkQueueHeldCommand :: proc(n: ^Network, entry: LoggedCommand) {
		if !entry.accepted || entry.source != .Human do return
		if len(n.heldCommands) >= NET_HELD_COMMANDS_MAX do return
		entryHash := CommandHash(entry.command)
		for existing in n.heldCommands {
			if existing.tick != entry.tick || existing.kingdom != entry.kingdom ||
				existing.origin != entry.origin {
				continue
			}
			if CommandHash(existing.command) == entryHash do return
		}
		append(&n.heldCommands, entry)
	}

	NetHashRingStore :: proc(ring: ^NetHashRing, tick, hash: u64) {
		ring.samples[ring.next] = NetHashSample{tick = tick, hash = hash}
		ring.next = (ring.next+1)%NET_HASH_HISTORY
		if ring.count < NET_HASH_HISTORY do ring.count += 1
	}

	NetHashRingFind :: proc(ring: ^NetHashRing, tick: u64) -> (hash: u64, found: bool) {
		for index in 0 ..< ring.count {
			sample := ring.samples[index]
			if sample.tick == tick do return sample.hash, true
		}
		return 0, false
	}

	// --- relay link --------------------------------------------------------------

	NetworkLinkOpen :: proc(n: ^Network, relayUrl: string) -> bool {
		address := relayUrl
		secure := false
		if strings.has_prefix(address, "ws://") {
			address = address[len("ws://"):]
		} else if strings.has_prefix(address, "wss://") {
			secure = true
			address = address[len("wss://"):]
		} else if strings.has_prefix(address, "http://") {
			address = address[len("http://"):]
		} else if strings.has_prefix(address, "https://") {
			secure = true
			address = address[len("https://"):]
		} else if strings.index(address, "://") >= 0 {
			return false
		}
		if slash := strings.index_byte(address, '/'); slash >= 0 do address = address[:slash]
		if len(address) == 0 do return false
		hostName := TlsHostNameFromAuthority(address)
		n.linkHostLen = min(len(hostName), len(n.linkHost))
		if n.linkHostLen > 0 do copy(n.linkHost[:], hostName[:n.linkHostLen])
		defaultPort := secure ? 443 : wsserver.RELAY_DEFAULT_PORT
		if strings.index_byte(address, ':') < 0 {
			if len(address)+6 > len(n.linkAddress) do return false
			n.linkAddressLen = len(
				fmt.bprintf(n.linkAddress[:], "%s:%d", address, defaultPort),
			)
		} else {
			if len(address) > len(n.linkAddress) do return false
			copy(n.linkAddress[:], address)
			n.linkAddressLen = len(address)
		}
		n.linkSecure = secure
		n.linkTlsReady = false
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
		if n.linkTls.ssl != nil do TlsClientCloseLocked(&n.linkTls)
		n.linkTlsReady = false
		n.linkSecure = false
		n.linkSocket = 0
		sync.unlock(&n.linkSendMutex)
	}

	// --- host state --------------------------------------------------------------

	NetworkHostStart :: proc(n: ^Network, w: ^World, matchId: i64, relayUrl: string, token: []u8) -> bool {
		if n.role != .None || w == nil || matchId <= 0 || len(token) != wsserver.RELAY_TOKEN_BYTES do return false
		n.role = .Host
		n.matchId = matchId
		copy(n.token[:], token)
		n.reconnectTokenSet = false
		n.baseConfig = WorldSessionConfig(w)
		n.baseConfig.steamId = n.localSteamId
		// Every non-host realm can be claimed by a remote player in the lobby.
		n.remoteMask = {}
		for kingdom in 0 ..< KINGDOMS_CAPACITY {
			if w.kingdomUsed[kingdom] do n.remoteMask += {kingdom}
		}
		if !n.baseConfig.spectator && w.playerKingdom >= 0 do n.remoteMask -= {w.playerKingdom}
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
			if peer.connected && peer.assigned && peer.ready && !peer.spectator do count += 1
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

	NetworkPeerSetName :: proc(peer: ^NetPeer, name: []u8) {
		length := min(len(name), PLAYER_NAME_MAX)
		peer.name = {}
		if length > 0 do copy(peer.name[:length], name[:length])
		peer.nameLen = u8(length)
	}

	NetworkNameEqual :: proc(a, b: []u8) -> bool {
		if len(a) != len(b) do return false
		for index in 0..<len(a) {
			ca := a[index]
			cb := b[index]
			if ca >= 'A' && ca <= 'Z' do ca += 32
			if cb >= 'A' && cb <= 'Z' do cb += 32
			if ca != cb do return false
		}
		return true
	}

	NetworkSeatSetName :: proc(n: ^Network, kingdom: int, name: []u8, length: int) {
		if kingdom < 0 || kingdom >= KINGDOMS_CAPACITY do return
		count := clamp(length, 0, PLAYER_NAME_MAX)
		n.seatNames[kingdom] = {}
		n.seatNameLens[kingdom] = u8(count)
		if count > 0 && len(name) >= count {
			copy(n.seatNames[kingdom][:count], name[:count])
		}
	}

	NetworkHostSeatOccupied :: proc(n: ^Network, kingdom: int) -> bool {
		for peer in n.peers {
			if peer.connected && peer.assigned && !peer.spectator && peer.kingdom == kingdom {
				return true
			}
		}
		return false
	}

	NetworkHostPickJoinSeat :: proc(n: ^Network, name: []u8) -> int {
		matched := -1
		aiSeat := -1
		reservedSeat := -1
		anySeat := -1
		for kingdom in 0..<KINGDOMS_CAPACITY {
			if !(kingdom in n.remoteMask) do continue
			if NetworkHostSeatOccupied(n, kingdom) do continue
			length := int(n.seatNameLens[kingdom])
			if length > 0 {
				if NetworkNameEqual(n.seatNames[kingdom][:length], name) do matched = kingdom
				if reservedSeat < 0 do reservedSeat = kingdom
			} else if aiSeat < 0 {
				aiSeat = kingdom
			}
			if anySeat < 0 do anySeat = kingdom
		}
		if matched >= 0 do return matched
		if aiSeat >= 0 do return aiSeat
		if reservedSeat >= 0 do return reservedSeat
		return anySeat
	}

	NetworkHostSeatMask :: proc(n: ^Network, w: ^World) -> bit_set[0..<KINGDOMS_CAPACITY] {
		mask: bit_set[0..<KINGDOMS_CAPACITY]
		if n == nil || w == nil do return mask
		host := int(n.baseConfig.localKingdom)
		if !n.baseConfig.spectator && host >= 0 && host < KINGDOMS_CAPACITY && w.kingdomUsed[host] {
			mask += {host}
		}
		for peer in n.peers {
			if !peer.connected || !peer.assigned || peer.spectator do continue
			if peer.kingdom < 0 || peer.kingdom >= KINGDOMS_CAPACITY do continue
			if !w.kingdomUsed[peer.kingdom] do continue
			mask += {peer.kingdom}
		}
		return mask
	}

	NetworkHostApplySeats :: proc(n: ^Network, w: ^World) {
		if n == nil || n.role != .Host do return
		mask := NetworkHostSeatMask(n, w)
		n.baseConfig.humanKingdoms = mask
		if w == nil do return
		w.humanKingdoms = mask
		n.remoteMask = {}
		for kingdom in 0..<KINGDOMS_CAPACITY {
			if w.kingdomUsed[kingdom] do n.remoteMask += {kingdom}
		}
		host := int(n.baseConfig.localKingdom)
		if !n.baseConfig.spectator && host >= 0 && host < KINGDOMS_CAPACITY do n.remoteMask -= {host}
		for kingdom in 0..<KINGDOMS_CAPACITY {
			if !w.kingdomUsed[kingdom] do continue
			if kingdom in mask {
				WorldReturnKingdomToHuman(w, kingdom)
			} else {
				keepAI := false
				switch &controller in w.controllers[kingdom] {
				case AIBrain:
					keepAI = true
				case LearnedBrain:
					keepAI = true
				case Human, NetworkAI:
				}
				if !keepAI {
					w.controllers[kingdom] = AIBrain{}
					AIStateInit(w, kingdom)
				}
			}
		}
	}

	NetworkHostSendSeatAssign :: proc(n: ^Network, client: wsserver.RelayPeerID, peer: ^NetPeer) {
		config := n.baseConfig
		config.localKingdom = peer.spectator ? -1 : i8(peer.kingdom)
		config.spectator = peer.spectator
		config.displayName = n.localName
		config.displayNameLen = n.localNameLen
		config.steamId = n.localSteamId
		buffer: [SESSION_PACKET_HEADER_BYTES+128]u8
		used, encoded := SessionEncodeSeatAssignPacket(buffer[:], config)
		if encoded do _ = NetworkHostSendRaw(n, client, 0, buffer[:used])
	}

	NetworkHostBroadcastSeatConfigs :: proc(n: ^Network) {
		if n == nil || n.role != .Host do return
		for peerIndex in 0..<len(n.peers) {
			peer := &n.peers[peerIndex]
			if !peer.connected || !peer.assigned || !peer.ready do continue
			NetworkHostSendSeatAssign(n, peer.client, peer)
		}
	}

	NetworkHostSyncSeats :: proc(n: ^Network, w: ^World) {
		if n == nil || n.role != .Host do return
		NetworkHostApplySeats(n, w)
		NetworkHostBroadcastSeatConfigs(n)
		NetworkHostBroadcastRoster(n)
	}

	NetworkHostSendSessionWelcome :: proc(n: ^Network, client: wsserver.RelayPeerID, peer: ^NetPeer) {
		config := n.baseConfig
		config.localKingdom = peer.spectator ? -1 : i8(peer.kingdom)
		config.spectator = peer.spectator
		config.displayName = n.localName
		config.displayNameLen = n.localNameLen
		config.steamId = n.localSteamId
		buffer: [SESSION_PACKET_HEADER_BYTES+128]u8
		used, encoded := NetEncodeWelcomePacket(buffer[:], config)
		if encoded do _ = NetworkHostSendRaw(n, client, 0, buffer[:used])
	}

	NetworkHostBroadcastRoster :: proc(n: ^Network) {
		if n.role != .Host do return
		entries: [NET_ROSTER_CAPACITY]RosterEntry
		count := 0
		hostKingdom: i8 = -1
		if !n.baseConfig.spectator && n.baseConfig.localKingdom >= 0 {
			hostKingdom = n.baseConfig.localKingdom
		}
		hostFlags := u8(ROSTER_FLAG_HOST)
		if n.baseConfig.spectator do hostFlags |= ROSTER_FLAG_SPECTATOR
		entries[count] = RosterEntry {
			kingdom = hostKingdom,
			flags   = hostFlags,
			nameLen = n.localNameLen,
			name    = n.localName,
			steamId = n.localSteamId,
		}
		count += 1
		for peer in n.peers {
			if !peer.connected || !peer.assigned || count >= len(entries) do continue
			flags: u8
			if peer.spectator do flags = ROSTER_FLAG_SPECTATOR
			entries[count] = RosterEntry {
				kingdom = peer.spectator ? -1 : i8(peer.kingdom),
				flags   = flags,
				nameLen = peer.nameLen,
				name    = peer.name,
				steamId = peer.steamId,
			}
			count += 1
		}
		n.rosterCount = count
		for index in 0 ..< count do n.roster[index] = entries[index]
		buffer: [SESSION_PACKET_HEADER_BYTES+1+NET_ROSTER_CAPACITY*(14+PLAYER_NAME_MAX)]u8
		used, encoded := SessionEncodeRosterPacket(buffer[:], entries[:count])
		if encoded do _ = NetworkHostSendRaw(n, 0, 0, buffer[:used])
	}

	NetworkHostSendMatchOver :: proc(n: ^Network) -> bool {
		if n.role != .Host do return false
		buffer: [1]u8
		used, ok := wsserver.RelayEncodeMatchOver(buffer[:])
		if !ok do return false
		return WsClientSendFrame(n, .Binary, buffer[:used])
	}

	NetworkHostReject :: proc(n: ^Network, client: wsserver.RelayPeerID, reason: NetRejectReason) {
		buffer: [SESSION_PACKET_HEADER_BYTES+1]u8
		used, ok := NetEncodeRejectPacket(buffer[:], reason)
		if ok do _ = NetworkHostSendRaw(n, client, 0, buffer[:used])
	}

	NetworkHostKick :: proc(n: ^Network, w: ^World, peerIndex: int) {
		if peerIndex < 0 || peerIndex >= len(n.peers) do return
		peer := &n.peers[peerIndex]
		if !peer.connected do return
		client := peer.client
		NetworkHostReject(n, client, .Kicked)
		envelope: [5]u8
		used, ok := wsserver.RelayEncodeKick(envelope[:], client)
		if ok do _ = WsClientSendFrame(n, .Binary, envelope[:used])
		NetworkPeerDisconnect(n, w, client)
	}

	NetworkHostUpdateLobby :: proc(n: ^Network, w: ^World) {
		if n.role != .Host || n.matchStarted do return
		now := NetworkNowNs()
		for index in 0 ..< len(n.peers) {
			peer := &n.peers[index]
			if !peer.connected || peer.ready do continue
			if peer.connectSince == 0 do peer.connectSince = now
			if now-peer.connectSince >= NETWORK_LOBBY_TIMEOUT_NS {
				NetworkHostKick(n, w, index)
			}
		}
	}

	NetworkMigrationReady :: proc(n: ^Network) -> bool {
		if !n.migrationNewHost do return false
		if n.migrationExpectedPeers <= 0 do return true
		ready := 0
		for peer in n.peers {
			if peer.connected && peer.assigned && peer.tickSeen do ready += 1
		}
		if ready >= n.migrationExpectedPeers do return true
		if n.migrationStartNs != 0 && NetworkNowNs()-n.migrationStartNs >= NETWORK_JOIN_TIMEOUT_NS {
			return true
		}
		return false
	}

	// --- client state ------------------------------------------------------------

	NetworkClientStart :: proc(n: ^Network, matchId: i64, relayUrl: string) -> bool {
		if matchId <= 0 do return false
		NetworkStop(n)
		n.role = .Client
		n.matchId = matchId
		n.token = {}
		n.clientPeerId = 0
		n.reconnectTokenSet = false
		n.resuming = false
		n.localSeatChanged = false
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

	NetworkClientResume :: proc(n: ^Network, relayUrl: string) -> bool {
		if n.role != .Client || n.matchId <= 0 || !n.reconnectTokenSet do return false
		NetworkStopLink(n)
		NetInboxClear(n)
		resize(&n.heldCommands, 0)
		resize(&n.hostResyncLog, 0)
		n.resuming = true
		NetworkBeginHold(n)
		n.migrationNewHost = false
		n.migrationExpectedPeers = 0
		n.migrationStartNs = 0
		n.hostResyncActive = false
		n.hostResyncComplete = false
		n.hostResyncTarget = 0
		n.hostResyncHash = 0
		n.hostResyncBase = 0
		n.hostResyncExpected = 0
		n.resyncAwaitingHost = false
		n.resyncRequested = false
		n.resyncApplying = false
		n.resyncTick = 0
		n.resyncHash = 0
		n.hostTickSeen = false
		n.hostLastTickNs = 0
		n.clientTickSent = false
		n.welcomeReady = false
		n.rejectReason = .None
		n.relayErrorSet = false
		n.relayErrorCode = .None
		n.clientPhase = .Connecting
		n.hostHashes = {}
		n.localHashes = {}
		n.lastHashTick = 0
		if !NetworkLinkOpen(n, relayUrl) {
			n.clientPhase = .Failed
			n.resuming = false
			return false
		}
		return true
	}

	NetworkSendRelayHello :: proc(n: ^Network, role: wsserver.RelayRole) -> bool {
		buffer: [16+wsserver.RELAY_TOKEN_BYTES]u8
		used, ok := wsserver.RelayEncodeHello(buffer[:], n.matchId, role, n.token[:])
		if !ok do return false
		return WsClientSendFrame(n, .Binary, buffer[:used])
	}

	NetworkClientSendConfig :: proc(n: ^Network, config: SessionConfig) -> bool {
		buffer: [SESSION_PACKET_HEADER_BYTES+128]u8
		used, ok := SessionEncodeConfigPacket(buffer[:], config)
		if !ok do return false
		return WsClientSendFrame(n, .Binary, buffer[:used])
	}

	NetworkClientSendReport :: proc(n: ^Network, w: ^World) -> bool {
		if w == nil do return false
		tick := w.simulationTick
		hash := SessionHashWithState(w, WorldStateHash(w, false))
		buffer: [SESSION_PACKET_HEADER_BYTES+16]u8
		used, ok := NetEncodeReportPacket(buffer[:], tick, hash)
		if !ok do return false
		return WsClientSendFrame(n, .Binary, buffer[:used])
	}

	NetworkClientSendResyncDone :: proc(n: ^Network, tick: u64) -> bool {
		buffer: [SESSION_PACKET_HEADER_BYTES+8]u8
		used, ok := NetEncodeResyncDonePacket(buffer[:], tick)
		if !ok do return false
		return WsClientSendFrame(n, .Binary, buffer[:used])
	}

	NetworkClientSendResyncProgress :: proc(n: ^Network) -> bool {
		buffer: [SESSION_PACKET_HEADER_BYTES]u8
		used, ok := NetEncodeResyncProgressPacket(buffer[:])
		if !ok do return false
		return WsClientSendFrame(n, .Binary, buffer[:used])
	}

	NetworkClientClearRecovery :: proc(n: ^Network) {
		n.resuming = false
		n.migrationHold = false
		n.holdSinceNs = 0
		n.hostResyncActive = false
		n.hostResyncComplete = false
		n.hostResyncExpected = 0
		n.hostResyncTarget = 0
		n.hostResyncHash = 0
		n.hostResyncBase = 0
		n.resyncAwaitingHost = false
		n.resyncRequested = false
		resize(&n.hostResyncLog, 0)
		resize(&n.heldCommands, 0)
	}

	NetworkClientRequestResync :: proc(n: ^Network) {
		buffer: [SESSION_PACKET_HEADER_BYTES]u8
		used, ok := NetEncodeResyncRequestPacket(buffer[:])
		if ok do _ = WsClientSendFrame(n, .Binary, buffer[:used])
		NetworkBeginHold(n)
		n.resyncAwaitingHost = false
		n.resyncRequested = false
		n.resyncApplying = false
		n.resyncTick = 0
		n.resyncHash = 0
		n.hostResyncActive = false
		n.hostResyncComplete = false
		n.hostResyncExpected = 0
		n.hostResyncTarget = 0
		n.hostResyncHash = 0
		n.hostResyncBase = 0
		resize(&n.hostResyncLog, 0)
		n.hostHashes = {}
		n.clientTickSent = false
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
		n.token = {}
		n.clientPeerId = 0
		n.reconnectTokenSet = false
		n.resuming = false
		n.migrationHold = false
		n.holdSinceNs = 0
		n.migrationNewHost = false
		n.migrationExpectedPeers = 0
		n.migrationStartNs = 0
		n.migrationHostKey = {}
		n.migrationHostKeyLen = 0
		n.hostResyncActive = false
		n.hostResyncComplete = false
		n.hostResyncTarget = 0
		n.hostResyncHash = 0
		n.hostResyncBase = 0
		n.hostResyncExpected = 0
		n.resyncAwaitingHost = false
		n.resyncApplying = false
		resize(&n.hostResyncLog, 0)
		resize(&n.heldCommands, 0)
		n.localHashes = {}
		n.hostHashes = {}
		n.resyncRequested = false
		n.resyncTick = 0
		n.resyncHash = 0
		n.hostLastTickNs = 0
		n.desyncCount = 0
		n.roster = {}
		n.rosterCount = 0
		n.seatNames = {}
		n.seatNameLens = {}
		n.localSeatChanged = false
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
		if config.spectator {
			if int(config.localKingdom) != -1 do return false
		} else {
			local := int(config.localKingdom)
			if local < 0 || local >= KINGDOMS_CAPACITY do return false
			if !(local in config.humanKingdoms) do return false
		}
		settings := WorldGenerationSettingsForKind(
			config.seed,
			int(config.width),
			config.generationKind,
		)
		return WorldGenerationHash(settings) == config.generationHash
	}

	NetworkRecordDesync :: proc(n: ^Network, w: ^World, tick, localHash, peerHash: u64) {
		if w == nil do return
		w.desyncDetected = true
		n.desyncCount += 1
		if n.desyncCount <= 4 {
			fmt.eprintf(
				"DESYNC tick=%d local=%016x peer=%016x role=%v\n",
				tick,
				localHash,
				peerHash,
				n.role,
			)
		}
	}

	NetworkCheckHashes :: proc(n: ^Network, w: ^World) {
		if w == nil do return
		if n.role == .Host {
			for peerIndex in 0 ..< len(n.peers) {
				peer := &n.peers[peerIndex]
				if !peer.connected do continue
				for sampleIndex in 0 ..< peer.hashes.count {
					sample := &peer.hashes.samples[sampleIndex]
					if sample.used do continue
					localHash, found := NetHashRingFind(&n.localHashes, sample.tick)
					if !found do continue
					sample.used = true
					if sample.hash == localHash do continue
					NetworkRecordDesync(n, w, sample.tick, localHash, sample.hash)
					if !peer.resyncing do _ = NetworkHostStartResync(n, w, peerIndex, 0)
					break
				}
			}
		} else if n.role == .Client {
			if n.migrationHold || n.hostResyncActive || n.resyncAwaitingHost do return
			for sampleIndex in 0 ..< n.hostHashes.count {
				sample := &n.hostHashes.samples[sampleIndex]
				if sample.used do continue
				localHash, found := NetHashRingFind(&n.localHashes, sample.tick)
				if !found do continue
				sample.used = true
				if sample.hash == localHash do continue
				if !n.resyncRequested {
					n.resyncRequested = true
					n.resyncTick = sample.tick
					n.resyncHash = sample.hash
				}
				NetworkRecordDesync(n, w, sample.tick, localHash, sample.hash)
			}
		}
	}

	// --- peer table --------------------------------------------------------------

	NetworkFindPeer :: proc(n: ^Network, client: wsserver.RelayPeerID) -> int {
		for index in 0 ..< len(n.peers) {
			if n.peers[index].client == client && n.peers[index].connected do return index
		}
		return -1
	}

	NetworkFindPeerSlot :: proc(n: ^Network, client: wsserver.RelayPeerID) -> int {
		for index in 0 ..< len(n.peers) {
			peer := n.peers[index]
			if peer.client == client && (peer.connected || peer.assigned) do return index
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
			n.peers[peerIndex] = NetPeer {
				client       = peer,
				connected    = true,
				kingdom      = -1,
				connectSince = NetworkNowNs(),
			}
			return
		}
	}

	NetworkPeerClearResync :: proc(peer: ^NetPeer) {
		peer.resyncing = false
		peer.resyncTick = 0
		peer.resyncSince = 0
		peer.resyncSending = false
		peer.resyncSendIndex = 0
		peer.resyncSendCursor = 0
		peer.resyncSendPending = 0
		peer.resyncSendPace = 0
		peer.resyncEntryCount = 0
		peer.resyncPendingCount = 0
		peer.hashes = {}
	}

	NetworkHostPeerRejoin :: proc(n: ^Network, w: ^World, peerId: wsserver.RelayPeerID) {
		index := NetworkFindPeerSlot(n, peerId)
		if index < 0 {
			NetworkHostPeerOpen(n, peerId)
			index = NetworkFindPeer(n, peerId)
			if index < 0 do return
		}
		peer := &n.peers[index]
		peer.connected = true
		peer.ready = false
		peer.tickSeen = false
		peer.stallSince = 0
		peer.reportHashSet = false
		peer.reportHash = 0
		NetworkPeerClearResync(peer)
		if n.migrationNewHost {
			n.migrationExpectedPeers += 1
			peer.assigned = false
			peer.kingdom = -1
			peer.rejoinAwaiting = false
			return
		}
		peer.rejoinAwaiting = true
		if peer.assigned {
			if w != nil && peer.kingdom >= 0 do WorldReturnKingdomToHuman(w, peer.kingdom)
		} else {
			peer.kingdom = -1
		}
	}

	NetworkHostStartRejoinResync :: proc(n: ^Network, w: ^World, peerIndex: int) {
		if w == nil do return
		if peerIndex < 0 || peerIndex >= len(n.peers) do return
		peer := &n.peers[peerIndex]
		target := w.simulationTick
		baseTick: u64 = 0
		if peer.reportHashSet && peer.completedTick <= target do baseTick = peer.completedTick
		peer.rejoinAwaiting = false
		_ = NetworkHostStartResync(n, w, peerIndex, baseTick)
	}

	NetworkPeerDisconnect :: proc(n: ^Network, w: ^World, client: wsserver.RelayPeerID) {
		for &peer in n.peers {
			if peer.client != client || !peer.connected do continue
			peer.connected = false
			peer.ready = false
			peer.tickSeen = false
			peer.stallSince = 0
			peer.rejoinAwaiting = false
			peer.reportHashSet = false
			peer.reportHash = 0
			NetworkPeerClearResync(&peer)
			if n.matchStarted && n.role == .Host && w != nil && peer.kingdom >= 0 {
				WorldTakeoverByAI(w, peer.kingdom)
			}
			if !n.matchStarted {
				peer.assigned = false
				peer.kingdom = -1
				peer.spectator = false
				peer.name = {}
				peer.nameLen = 0
				peer.client = 0
				peer.connectSince = 0
			}
			if n.role == .Host && !n.matchStarted {
				NetworkHostApplySeats(n, w)
				NetworkHostBroadcastSeatConfigs(n)
			}
			if n.role == .Host do NetworkHostBroadcastRoster(n)
			return
		}
	}

	// --- resync ------------------------------------------------------------------

	NetworkHostStartResync :: proc(n: ^Network, w: ^World, peerIndex: int, baseTick: u64) -> bool {
		if w == nil do return false
		if peerIndex < 0 || peerIndex >= len(n.peers) do return false
		peer := &n.peers[peerIndex]
		if !peer.connected || !peer.assigned do return false
		target := w.simulationTick
		base := baseTick
		if base > target do base = 0
		expectedHash := SessionHashWithState(w, WorldStateHash(w, false))
		startCursor := 0
		if base > 0 && base < target {
			for startCursor < len(w.commandLog) && w.commandLog[startCursor].tick <= base {
				startCursor += 1
			}
		} else if base == target && base > 0 {
			startCursor = len(w.commandLog)
		}
		pendingCount := len(w.pendingCommands)
		entryCount := len(w.commandLog)-startCursor+pendingCount
		beginBuffer: [SESSION_PACKET_HEADER_BYTES+28]u8
		used, encoded := NetEncodeResyncBeginPacket(
			beginBuffer[:],
			target,
			expectedHash,
			u32(entryCount),
			base,
		)
		if !encoded do return false
		if !NetworkHostSendRaw(n, peer.client, 0, beginBuffer[:used]) do return false
		peer.resyncing = true
		peer.resyncTick = target
		peer.resyncSince = NetworkNowNs()
		peer.resyncSending = entryCount > 0
		peer.resyncSendIndex = 0
		peer.resyncSendCursor = startCursor
		peer.resyncSendPending = 0
		peer.resyncSendPace = 0
		peer.resyncEntryCount = entryCount
		peer.resyncPendingCount = pendingCount
		peer.tickSeen = false
		peer.completedTick = target
		peer.stallSince = 0
		peer.hashes = {}
		peer.rejoinAwaiting = false
		return true
	}

	NetworkHostSendResyncChunks :: proc(n: ^Network, w: ^World) {
		if n.role != .Host || w == nil do return
		buffer: [NET_RESYNC_CHUNK_MAX]u8
		batch: [NET_RESYNC_BATCH_MAX]LoggedCommand
		for peerIndex in 0 ..< len(n.peers) {
			peer := &n.peers[peerIndex]
			if !peer.connected || !peer.resyncing || !peer.resyncSending do continue
			if peer.resyncSendPace > 0 {
				peer.resyncSendPace -= 1
				continue
			}
			if peer.resyncSendIndex >= peer.resyncEntryCount {
				peer.resyncSending = false
				continue
			}
			count := 0
			logTaken := 0
			pendingTaken := 0
			for peer.resyncSendCursor+logTaken < len(w.commandLog) && count < len(batch) {
				batch[count] = w.commandLog[peer.resyncSendCursor+logTaken]
				count += 1
				logTaken += 1
			}
			pendingLimit := min(peer.resyncPendingCount, len(w.pendingCommands))
			for peer.resyncSendPending+pendingTaken < pendingLimit && count < len(batch) {
				queued := w.pendingCommands[peer.resyncSendPending+pendingTaken]
				batch[count] = LoggedCommand {
					tick     = queued.targetTick,
					kingdom  = queued.kingdom,
					command  = queued.command,
					accepted = true,
					source   = .Human,
					origin   = queued.origin,
				}
				count += 1
				pendingTaken += 1
			}
			if count <= 0 {
				peer.resyncSending = false
				continue
			}
			used, encodedCount, encoded := NetEncodeResyncChunkPacket(buffer[:], batch[:count])
			if !encoded || encodedCount <= 0 {
				peer.resyncSending = false
				continue
			}
			if NetworkHostSendRaw(n, peer.client, 0, buffer[:used]) {
				peer.resyncSendCursor += logTaken
				peer.resyncSendPending += pendingTaken
				peer.resyncSendIndex += encodedCount
				peer.resyncSince = NetworkNowNs()
			}
			peer.resyncSendPace = 1
			if peer.resyncSendIndex >= peer.resyncEntryCount {
				peer.resyncSending = false
			}
		}
	}

	// --- session messages --------------------------------------------------------

	NetworkHostConfigAssignKingdom :: proc(n: ^Network, peer: ^NetPeer, peerIndex: int, config: SessionConfig) -> (kingdom: int, ok: bool) {
		if !SessionConfigCoreCompatible(n.baseConfig, config) do return -1, false
		if config.spectator || peer.spectator do return -1, false
		kingdom = int(config.localKingdom)
		if kingdom < 0 || kingdom >= KINGDOMS_CAPACITY do return -1, false
		allowed := kingdom in n.baseConfig.humanKingdoms
		if !n.matchStarted && (kingdom in n.remoteMask) do allowed = true
		if !allowed do return -1, false
		if kingdom == int(n.baseConfig.localKingdom) do return -1, false
		if peer.assigned {
			if peer.kingdom != kingdom do return -1, false
			return kingdom, true
		}
		for otherIndex in 0 ..< len(n.peers) {
			if otherIndex == peerIndex do continue
			other := n.peers[otherIndex]
			if other.connected && other.assigned && other.kingdom == kingdom do return -1, false
		}
		return kingdom, true
	}

	NetworkHostHandleMessage :: proc(n: ^Network, w: ^World, client: wsserver.RelayPeerID, data: []u8) {
		peerIndex := NetworkFindPeer(n, client)
		if peerIndex < 0 && n.migrationNewHost {
			NetworkHostPeerOpen(n, client)
			peerIndex = NetworkFindPeer(n, client)
		}
		if peerIndex < 0 do return
		peer := &n.peers[peerIndex]
		kind, payload, _, ok := SessionDecodePacket(data)
		if !ok {
			if !n.migrationNewHost do NetworkHostReject(n, client, .InvalidMessage)
			return
		}
		switch kind {
		case .Join:
			spectator, name, joinOk := NetDecodeJoinPacket(payload)
			if !joinOk {
				NetworkHostReject(n, client, .InvalidMessage)
				return
			}
			if n.migrationNewHost {
				NetworkHostReject(n, client, .Full)
				return
			}
			if peer.assigned {
				NetworkHostSendSessionWelcome(n, client, peer)
				return
			}
			if n.matchStarted && !spectator {
				NetworkHostReject(n, client, .Full)
				return
			}
			peer.spectator = spectator
			NetworkPeerSetName(peer, name)
			if spectator {
				peer.assigned = true
				peer.ready = false
				peer.kingdom = -1
				peer.completedTick = 0
				peer.tickSeen = false
				peer.resyncing = false
				NetworkHostSendSessionWelcome(n, client, peer)
				NetworkHostBroadcastRoster(n)
				return
			}
			slot := NetworkHostPickJoinSeat(n, name)
			if slot < 0 {
				NetworkHostReject(n, client, .Full)
				return
			}
			peer.assigned = true
			peer.ready = false
			peer.kingdom = slot
			peer.completedTick = 0
			peer.tickSeen = false
			peer.resyncing = false
			NetworkSeatSetName(n, slot, peer.name[:int(peer.nameLen)], int(peer.nameLen))
			NetworkHostApplySeats(n, w)
			NetworkHostSendSessionWelcome(n, client, peer)
			NetworkHostBroadcastSeatConfigs(n)
			NetworkHostBroadcastRoster(n)
		case .Config:
			config, _, decoded := SessionConfigDecode(payload)
			if !decoded do return
			peer.steamId = config.steamId
			name := config.displayName[:int(config.displayNameLen)]
			if n.migrationNewHost {
				NetworkPeerSetName(peer, name)
				if config.spectator {
					peer.spectator = true
					peer.kingdom = -1
					peer.assigned = true
					peer.ready = true
					return
				}
				kingdom, valid := NetworkHostConfigAssignKingdom(n, peer, peerIndex, config)
				if !valid do return
				peer.assigned = true
				peer.ready = true
				peer.kingdom = kingdom
				return
			}
			if peer.rejoinAwaiting {
				NetworkPeerSetName(peer, name)
				if config.spectator {
					peer.spectator = true
					peer.kingdom = -1
					peer.assigned = true
					peer.ready = true
					NetworkHostBroadcastRoster(n)
					if n.matchStarted {
						if w != nil && peer.reportHashSet do NetworkHostStartRejoinResync(n, w, peerIndex)
					} else {
						peer.rejoinAwaiting = false
						NetworkHostSendSessionWelcome(n, client, peer)
					}
					return
				}
				kingdom, valid := NetworkHostConfigAssignKingdom(n, peer, peerIndex, config)
				if !valid {
					NetworkHostReject(n, client, .ConfigMismatch)
					return
				}
				peer.assigned = true
				peer.kingdom = kingdom
				peer.ready = true
				if kingdom >= 0 {
					NetworkSeatSetName(n, kingdom, peer.name[:int(peer.nameLen)], int(peer.nameLen))
				}
				NetworkHostApplySeats(n, w)
				NetworkHostBroadcastSeatConfigs(n)
				NetworkHostBroadcastRoster(n)
				if n.matchStarted {
					if w != nil && peer.reportHashSet do NetworkHostStartRejoinResync(n, w, peerIndex)
				} else {
					peer.rejoinAwaiting = false
					NetworkHostSendSessionWelcome(n, client, peer)
				}
				return
			}
			if !peer.assigned {
				NetworkHostReject(n, client, .InvalidMessage)
				return
			}
			if config.spectator != peer.spectator {
				NetworkHostReject(n, client, .ConfigMismatch)
				return
			}
			expectedLocal := peer.spectator ? -1 : peer.kingdom
			localOk := int(config.localKingdom) == expectedLocal
			if !localOk && !n.matchStarted && !peer.spectator {
				// A seat change can race the client's original welcome ack.
				stale := int(config.localKingdom)
				if stale >= 0 && stale < KINGDOMS_CAPACITY && (stale in n.remoteMask) {
					localOk = true
				}
			}
			if !localOk {
				NetworkHostReject(n, client, .ConfigMismatch)
				return
			}
			if !SessionConfigCoreCompatible(n.baseConfig, config) {
				NetworkHostReject(n, client, .ConfigMismatch)
				return
			}
			peer.ready = true
			NetworkPeerSetName(peer, name)
			if !n.matchStarted && !peer.spectator &&
				(int(config.localKingdom) != peer.kingdom ||
					config.humanKingdoms != n.baseConfig.humanKingdoms) {
				NetworkHostSendSeatAssign(n, client, peer)
			}
			NetworkHostBroadcastRoster(n)
			if peer.spectator && n.matchStarted && w != nil {
				_ = NetworkHostStartResync(n, w, peerIndex, 0)
			}
		case .Commands:
			if w == nil || n.migrationNewHost || peer.resyncing do return
			if !peer.ready || peer.spectator {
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
			if n.migrationNewHost || peer.resyncing do return
			if len(payload) < 16 do return
			reader := WireRead{buf = payload, ok = true}
			tick := WireGetU64(&reader)
			hash := WireGetU64(&reader)
			NetHashRingStore(&peer.hashes, tick, hash)
		case .Tick:
			if len(payload) < 8 do return
			reader := WireRead{buf = payload, ok = true}
			tick := WireGetU64(&reader)
			if n.migrationNewHost {
				peer.completedTick = tick
				peer.tickSeen = true
				peer.stallSince = 0
				return
			}
			if peer.resyncing do return
			if w != nil && tick > w.simulationTick+SESSION_INPUT_DELAY_TICKS do return
			peer.completedTick = tick
			peer.tickSeen = true
			peer.stallSince = 0
		case .Report:
			if len(payload) < 16 do return
			reader := WireRead{buf = payload, ok = true}
			tick := WireGetU64(&reader)
			hash := WireGetU64(&reader)
			if !reader.ok do return
			peer.completedTick = tick
			peer.tickSeen = true
			peer.reportHash = hash
			peer.reportHashSet = true
			peer.stallSince = 0
			if n.migrationNewHost do return
			if n.matchStarted && peer.rejoinAwaiting && peer.ready && w != nil {
				NetworkHostStartRejoinResync(n, w, peerIndex)
			}
		case .ResyncRequest:
			if n.migrationNewHost || w == nil || !peer.ready do return
			_ = NetworkHostStartResync(n, w, peerIndex, 0)
		case .ResyncProgress:
			if peer.resyncing do peer.resyncSince = NetworkNowNs()
		case .ResyncDone:
			if len(payload) < 8 do return
			reader := WireRead{buf = payload, ok = true}
			tick := WireGetU64(&reader)
			peer.completedTick = tick
			peer.tickSeen = true
			peer.stallSince = 0
			peer.rejoinAwaiting = false
			NetworkPeerClearResync(peer)
			if w != nil do w.desyncDetected = false
		case .Welcome, .Reject, .ResyncBegin, .ResyncChunk, .Roster, .SeatAssign:
		}
	}

	NetworkClientHandleMessage :: proc(n: ^Network, w: ^World, data: []u8) {
		kind, payload, _, ok := SessionDecodePacket(data)
		if !ok do return
		switch kind {
		case .Welcome:
			if n.resuming || n.welcomeReady do return
			config, _, decoded := SessionConfigDecode(payload)
			if !decoded || !NetClientConfigValid(config) {
				n.clientPhase = .Failed
				n.rejectReason = .ConfigMismatch
				return
			}
			config.displayName = n.localName
			config.displayNameLen = n.localNameLen
			config.steamId = n.localSteamId
			n.clientConfig = config
			n.welcomeReady = true
			n.resuming = false
			n.migrationHold = false
			n.holdSinceNs = 0
			n.clientPhase = .World
			buffer: [SESSION_PACKET_HEADER_BYTES+128]u8
			used, encoded := SessionEncodeConfigPacket(buffer[:], config)
			if encoded do _ = WsClientSendFrame(n, .Binary, buffer[:used])
		case .Reject:
			n.clientPhase = .Failed
			NetworkClientClearRecovery(n)
			if len(payload) >= 1 do n.rejectReason = NetRejectReason(payload[0])
			if n.rejectReason == .Kicked do n.reconnectTokenSet = false
		case .Commands:
			if w == nil do return
			entries: [NET_COMMAND_DECODE_MAX]LoggedCommand
			count, decoded := NetDecodeCommands(data, entries[:])
			if !decoded do return
			if n.migrationHold {
				for index in 0 ..< count {
					NetworkQueueHeldCommand(n, entries[index])
				}
				return
			}
			for index in 0 ..< count {
				entry := entries[index]
				if !entry.accepted || entry.source != .Human do continue
				_ = WorldQueueCommandScheduled(w, entry.kingdom, entry.command, entry.tick, entry.origin)
			}
		case .Hash:
			if n.migrationHold || n.resyncAwaitingHost do return
			if len(payload) < 16 do return
			reader := WireRead{buf = payload, ok = true}
			tick := WireGetU64(&reader)
			hash := WireGetU64(&reader)
			NetHashRingStore(&n.hostHashes, tick, hash)
		case .Tick:
			if len(payload) < 8 do return
			reader := WireRead{buf = payload, ok = true}
			tick := WireGetU64(&reader)
			n.hostTick = tick
			n.hostTickSeen = true
			n.hostLastTickNs = NetworkNowNs()
		case .ResyncBegin:
			if n.resyncApplying do return
			if len(payload) < 28 do return
			reader := WireRead{buf = payload, ok = true}
			target := WireGetU64(&reader)
			expectedHash := WireGetU64(&reader)
			entryCount := WireGetU32(&reader)
			baseTick := WireGetU64(&reader)
			if !reader.ok do return
			resize(&n.hostResyncLog, 0)
			resize(&n.heldCommands, 0)
			n.hostResyncActive = true
			n.hostResyncTarget = target
			n.hostResyncHash = expectedHash
			n.hostResyncBase = baseTick
			n.hostResyncExpected = int(entryCount)
			n.hostResyncComplete = entryCount == 0
			NetworkBeginHold(n)
			n.resyncRequested = false
			n.resyncTick = 0
			n.resyncHash = 0
			n.resyncAwaitingHost = false
			n.clientTickSent = false
		case .ResyncChunk:
			if n.resyncApplying || !n.hostResyncActive do return
			reader := WireRead{buf = payload, ok = true}
			count := int(WireGetU32(&reader))
			if !reader.ok || count <= 0 do return
			for _ in 0 ..< count {
				if len(n.hostResyncLog) >= n.hostResyncExpected {
					n.hostResyncComplete = true
					break
				}
				if reader.pos >= len(payload) do return
				entry, used, entryOk := LoggedCommandDecode(payload[reader.pos:])
				if !entryOk do return
				reader.pos += used
				append(&n.hostResyncLog, entry)
			}
			if len(n.hostResyncLog) >= n.hostResyncExpected do n.hostResyncComplete = true
		case .Roster:
			entries: [NET_ROSTER_CAPACITY]RosterEntry
			count, decoded := SessionDecodeRosterPacket(payload, entries[:])
			if !decoded do return
			n.rosterCount = count
			for index in 0 ..< count do n.roster[index] = entries[index]
		case .SeatAssign:
			config, _, decoded := SessionConfigDecode(payload)
			if !decoded || !NetClientConfigValid(config) do return
			if !SessionConfigCoreCompatible(n.clientConfig, config) do return
			config.displayName = n.localName
			config.displayNameLen = n.localNameLen
			config.steamId = n.localSteamId
			n.clientConfig = config
			n.baseConfig = config
			if w != nil && n.welcomeReady {
				savedGameOver := w.gameOver
				savedWinner := w.winnerKingdom
				WorldConfigureRemoteGame(
					w,
					config.humanKingdoms,
					int(config.localKingdom),
					config.spectator,
				)
				w.gameOver = savedGameOver
				w.winnerKingdom = savedWinner
				w.kingdomColors = config.kingdomColors
				FogUpdate(w)
				n.localSeatChanged = true
			}
		case .Join, .Config, .Report, .ResyncDone, .ResyncRequest, .ResyncProgress:
		}
	}

	NetworkHostHandleRelayMessage :: proc(n: ^Network, w: ^World, data: []u8) {
		if len(data) == 0 do return
		kind := wsserver.RelayKind(data[0])
		switch kind {
		case .PeerJoined:
			eventKind, peerId, ok := wsserver.RelayDecodePeerEvent(data)
			if ok && eventKind == .PeerJoined do NetworkHostPeerOpen(n, peerId)
		case .PeerRejoined:
			eventKind, peerId, ok := wsserver.RelayDecodePeerEvent(data)
			if ok && eventKind == .PeerRejoined do NetworkHostPeerRejoin(n, w, peerId)
		case .PeerLeft:
			eventKind, peerId, ok := wsserver.RelayDecodePeerEvent(data)
			if ok && eventKind == .PeerLeft {
				if n.migrationNewHost {
					index := NetworkFindPeerSlot(n, peerId)
					if index >= 0 && n.peers[index].connected && n.migrationExpectedPeers > 0 {
						n.migrationExpectedPeers -= 1
					}
				}
				NetworkPeerDisconnect(n, w, peerId)
			}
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
		case .Hello, .HostSend, .HostChanged, .Kick, .MatchOver:
		}
	}

	NetworkClientHandleEnvelope :: proc(n: ^Network, w: ^World, data: []u8) {
		if len(data) == 0 do return
		kind := wsserver.RelayKind(data[0])
		switch kind {
		case .Welcome:
			peerId, role, token, ok := wsserver.RelayDecodeWelcome(data)
			if !ok || (role != .Client && role != .Spectator) do return
			n.clientPeerId = peerId
			if len(token) == wsserver.RELAY_TOKEN_BYTES {
				copy(n.token[:], token)
				n.reconnectTokenSet = true
			}
			if n.resuming {
				n.resuming = false
				_ = NetworkClientSendConfig(n, n.clientConfig)
				if w != nil do _ = NetworkClientSendReport(n, w)
				NetworkBeginHold(n)
			}
		case .Error:
			code, ok := wsserver.RelayDecodeError(data)
			n.clientPhase = .Failed
			NetworkClientClearRecovery(n)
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
		case .HostChanged:
			newHostPeerId, otherCount, hostKey, ok := wsserver.RelayDecodeHostChanged(data)
			if !ok || n.role != .Client do return
			if newHostPeerId == n.clientPeerId && n.clientPeerId != 0 {
				n.role = .Host
				n.migrationNewHost = true
				n.migrationExpectedPeers = int(otherCount)
				n.migrationStartNs = NetworkNowNs()
				NetworkBeginHold(n)
				n.migrationHostKey = {}
				n.migrationHostKeyLen = 0
				if len(hostKey) == wsserver.RELAY_TOKEN_BYTES {
					copy(n.migrationHostKey[:], hostKey)
					n.migrationHostKeyLen = wsserver.RELAY_TOKEN_BYTES
				}
				n.baseConfig = n.clientConfig
				n.matchStarted = false
				n.hostTickSent = false
				n.lastHostTickSent = 0
				n.lastHashTick = 0
				n.hostTickSeen = false
				n.hostLastTickNs = 0
				n.clientTickSent = false
				n.resuming = false
				n.reconnectTokenSet = false
				n.resyncRequested = false
				n.resyncAwaitingHost = false
				n.hostResyncActive = false
				n.hostResyncComplete = false
				n.hostResyncBase = 0
				resize(&n.hostResyncLog, 0)
				resize(&n.heldCommands, 0)
				n.localHashes = {}
				n.hostHashes = {}
				n.relayErrorSet = false
				n.relayErrorCode = .None
				n.roster = {}
				n.rosterCount = 0
				for &peer in n.peers do peer = NetPeer{kingdom = -1}
			} else {
				NetworkBeginHold(n)
				n.migrationNewHost = false
				n.migrationExpectedPeers = 0
				n.migrationStartNs = 0
				n.hostTickSeen = false
				n.hostLastTickNs = 0
				n.clientTickSent = false
				n.resyncRequested = false
				n.resyncTick = 0
				n.resyncHash = 0
				n.resyncAwaitingHost = false
				n.hostResyncActive = false
				n.hostResyncComplete = false
				n.hostResyncBase = 0
				resize(&n.hostResyncLog, 0)
				resize(&n.heldCommands, 0)
				n.hostHashes = {}
				n.localHashes = {}
				n.lastHashTick = 0
				_ = NetworkClientSendConfig(n, n.clientConfig)
				if w != nil do _ = NetworkClientSendReport(n, w)
			}
		case .Kick:
			n.clientPhase = .Failed
			NetworkClientClearRecovery(n)
			n.rejectReason = .Kicked
			n.reconnectTokenSet = false
		case .PeerJoined, .PeerRejoined, .PeerLeft, .ClientPacket, .HostSend, .Hello, .MatchOver:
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
						NetworkClientHandleEnvelope(n, w, data)
					} else if n.clientPhase != .Failed && n.clientPhase != .Disconnected {
						NetworkClientHandleMessage(n, w, data)
					}
				}
			case .Connected:
				if n.role == .Host {
					_ = NetworkSendRelayHello(n, .Host)
				} else if n.role == .Client {
					n.clientPhase = .Joining
					role := n.localSpectator ? wsserver.RelayRole.Spectator : wsserver.RelayRole.Client
					_ = NetworkSendRelayHello(n, role)
					if !n.resuming {
						packetBuffer: [NET_JOIN_PACKET_MAX_BYTES]u8
						used, encoded := NetEncodeJoinPacket(
							packetBuffer[:],
							n.localSpectator,
							n.localName[:int(n.localNameLen)],
						)
						if encoded do _ = WsClientSendFrame(n, .Binary, packetBuffer[:used])
					}
				}
			case .ConnectFailed:
				if n.role == .Client {
					n.clientPhase = .Failed
					NetworkClientClearRecovery(n)
					if n.rejectReason == .None do n.rejectReason = .Protocol
				} else if n.role == .Host {
					n.relayErrorSet = true
					n.relayErrorCode = .ServerUnavailable
				}
			case .Disconnected:
				if n.role == .Client {
					if n.clientPhase != .Failed do n.clientPhase = .Disconnected
					NetworkClientClearRecovery(n)
				} else if n.role == .Host {
					n.relayErrorSet = true
					if n.relayErrorCode == .None do n.relayErrorCode = .ServerUnavailable
				}
			}
		}
		if !n.migrationHold do NetworkCheckHashes(n, w)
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
		localHash := SessionHashWithState(w, WorldStateHash(w, false))
		NetHashRingStore(&n.localHashes, tick, localHash)
		buffer: [SESSION_PACKET_HEADER_BYTES+16]u8
		used, encoded := SessionEncodeHashPacket(buffer[:], tick, localHash)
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
			NetworkHostSendResyncChunks(n, w)
			if !n.hostTickSent || w.simulationTick != n.lastHostTickSent {
				n.hostTickSent = true
				n.lastHostTickSent = w.simulationTick
				buffer: [SESSION_PACKET_HEADER_BYTES+8]u8
				used, encoded := NetEncodeTickPacket(buffer[:], w.simulationTick)
				if encoded do _ = NetworkHostSendRaw(n, 0, 0, buffer[:used])
			}
			NetworkSendHash(n, w)
		} else if n.role == .Client {
			if n.migrationHold do return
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
		now := NetworkNowNs()
		if n.migrationHold {
			if n.role == .Client && !n.hostResyncActive && n.holdSinceNs != 0 &&
				now-n.holdSinceNs >= NETWORK_RESYNC_TIMEOUT_NS {
				n.clientPhase = .Disconnected
			}
			w.networkTickAllowed = false
			return
		}
		nextTick := w.simulationTick+1
		allowed := false
		switch n.role {
		case .Host:
			if n.matchStarted {
				allowed = true
				for &peer in n.peers {
					if !peer.connected || !peer.assigned do continue
					if peer.spectator {
						if peer.resyncing && peer.resyncSince != 0 &&
							now-peer.resyncSince >= NETWORK_RESYNC_TIMEOUT_NS {
							peer.resyncing = false
							peer.resyncTick = 0
							peer.resyncSince = 0
							peer.resyncSending = false
						}
						continue
					}
					if peer.resyncing && peer.resyncSince != 0 &&
						now-peer.resyncSince >= NETWORK_RESYNC_TIMEOUT_NS {
						peer.connected = false
						peer.ready = false
						peer.resyncing = false
						peer.resyncTick = 0
						peer.resyncSince = 0
						peer.stallSince = 0
						peer.resyncSending = false
						if peer.kingdom >= 0 do WorldTakeoverByAI(w, peer.kingdom)
						continue
					}
					waiting := !peer.tickSeen ||
						nextTick > peer.completedTick+SESSION_INPUT_DELAY_TICKS-1
					if !waiting {
						peer.stallSince = 0
						continue
					}
					allowed = false
					if peer.resyncing do continue
					if peer.stallSince == 0 do peer.stallSince = now
					timeout := peer.tickSeen ? NETWORK_STALL_TIMEOUT_NS : NETWORK_JOIN_TIMEOUT_NS
					if now-peer.stallSince >= timeout {
						peer.connected = false
						peer.ready = false
						peer.stallSince = 0
						if peer.kingdom >= 0 do WorldTakeoverByAI(w, peer.kingdom)
					}
				}
			}
		case .Client:
			allowed = n.hostTickSeen && nextTick <= n.hostTick+SESSION_INPUT_DELAY_TICKS-1
			if n.hostTickSeen && now-n.hostLastTickNs >= NETWORK_HOST_STALL_TIMEOUT_NS {
				n.clientPhase = .Disconnected
			}
		case .None:
		}
		w.networkTickAllowed = allowed
	}
} else {
	Network :: struct {}
}

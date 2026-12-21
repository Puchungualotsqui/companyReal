package wsserver

RELAY_PROTOCOL_VERSION :: u32(3)
RELAY_DEFAULT_PORT :: 7777
RELAY_TOKEN_BYTES :: 32
RELAY_MAX_CLIENTS :: 4
RELAY_MAX_SPECTATORS :: 4
RELAY_MAX_PEERS :: RELAY_MAX_CLIENTS+RELAY_MAX_SPECTATORS
RELAY_SPECTATOR_PEER_BASE :: RELAY_MAX_CLIENTS
RELAY_MAX_ROOMS :: 128
RELAY_MAX_MESSAGE_BYTES :: 16 * 1024
RELAY_CLIENT_PACKET_MAX :: 8 * 1024
RELAY_MAX_MESSAGES_PER_SECOND :: 1024
RELAY_MAX_BYTES_PER_SECOND :: 512 * 1024
RELAY_KIND_MIN :: u8(0x80)

RelayPeerID :: u32

RelayKind :: enum u8 {
	Hello        = 0x80,
	Welcome      = 0x81,
	PeerJoined   = 0x82,
	PeerLeft     = 0x83,
	ClientPacket = 0x84,
	HostSend     = 0x85,
	Error        = 0x86,
	HostChanged  = 0x87,
	PeerRejoined = 0x88,
	Kick         = 0x89,
	MatchOver    = 0x8a,
}

RelayRole :: enum u8 {
	Host      = 0,
	Client    = 1,
	Spectator = 2,
}

RelayErrorCode :: enum u8 {
	None = 0,
	BadMessage,
	Version,
	BadMatch,
	RoomFull,
	HostAlreadyConnected,
	ServerUnavailable,
	NoHost,
}

RelayIsEnvelope :: proc(data: []u8) -> bool {
	return len(data) > 0 && data[0] >= RELAY_KIND_MIN
}

RelayPutU32 :: proc(dst: []u8, offset: int, value: u32) {
	for index in 0 ..< 4 do dst[offset+index] = u8(value >> (8*u32(index)))
}

RelayPutI64 :: proc(dst: []u8, offset: int, value: i64) {
	raw := transmute(u64)value
	for index in 0 ..< 8 do dst[offset+index] = u8(raw >> (8*u32(index)))
}

RelayGetU32 :: proc(src: []u8, offset: int) -> u32 {
	value: u32 = 0
	for index in 0 ..< 4 do value |= u32(src[offset+index]) << (8*u32(index))
	return value
}

RelayGetI64 :: proc(src: []u8, offset: int) -> i64 {
	raw: u64 = 0
	for index in 0 ..< 8 do raw |= u64(src[offset+index]) << (8*u32(index))
	return transmute(i64)raw
}

RelayEncodeHello :: proc(dst: []u8, matchId: i64, role: RelayRole, token: []u8) -> (used: int, ok: bool) {
	if len(dst) < 14+RELAY_TOKEN_BYTES do return 0, false
	dst[0] = u8(RelayKind.Hello)
	RelayPutU32(dst, 1, RELAY_PROTOCOL_VERSION)
	RelayPutI64(dst, 5, matchId)
	dst[13] = u8(role)
	for index in 14 ..< 14+RELAY_TOKEN_BYTES do dst[index] = 0
	if len(token) > 0 do copy(dst[14:14+RELAY_TOKEN_BYTES], token[:min(len(token), RELAY_TOKEN_BYTES)])
	return 14+RELAY_TOKEN_BYTES, true
}

RelayDecodeHello :: proc(data: []u8) -> (matchId: i64, role: RelayRole, version: u32, token: []u8, ok: bool) {
	if len(data) < 14+RELAY_TOKEN_BYTES || RelayKind(data[0]) != .Hello do return 0, .Host, 0, nil, false
	version = RelayGetU32(data, 1)
	matchId = RelayGetI64(data, 5)
	roleByte := data[13]
	if roleByte > u8(RelayRole.Spectator) do return 0, .Host, 0, nil, false
	return matchId, RelayRole(roleByte), version, data[14:14+RELAY_TOKEN_BYTES], true
}

RelayEncodeWelcome :: proc(dst: []u8, peerId: RelayPeerID, role: RelayRole, token: []u8) -> (used: int, ok: bool) {
	if len(dst) < 6+RELAY_TOKEN_BYTES do return 0, false
	dst[0] = u8(RelayKind.Welcome)
	RelayPutU32(dst, 1, u32(peerId))
	dst[5] = u8(role)
	for index in 6 ..< 6+RELAY_TOKEN_BYTES do dst[index] = 0
	if len(token) > 0 do copy(dst[6:6+RELAY_TOKEN_BYTES], token[:min(len(token), RELAY_TOKEN_BYTES)])
	return 6+RELAY_TOKEN_BYTES, true
}

RelayDecodeWelcome :: proc(data: []u8) -> (peerId: RelayPeerID, role: RelayRole, token: []u8, ok: bool) {
	if len(data) < 6+RELAY_TOKEN_BYTES || RelayKind(data[0]) != .Welcome do return 0, .Host, nil, false
	roleByte := data[5]
	if roleByte > u8(RelayRole.Spectator) do return 0, .Host, nil, false
	return RelayPeerID(RelayGetU32(data, 1)), RelayRole(roleByte), data[6:6+RELAY_TOKEN_BYTES], true
}

RelayEncodePeerEvent :: proc(dst: []u8, kind: RelayKind, peerId: RelayPeerID) -> (used: int, ok: bool) {
	if len(dst) < 5 || (kind != .PeerJoined && kind != .PeerLeft && kind != .PeerRejoined) do return 0, false
	dst[0] = u8(kind)
	RelayPutU32(dst, 1, u32(peerId))
	return 5, true
}

RelayDecodePeerEvent :: proc(data: []u8) -> (kind: RelayKind, peerId: RelayPeerID, ok: bool) {
	if len(data) < 5 do return .Hello, 0, false
	kind = RelayKind(data[0])
	if kind != .PeerJoined && kind != .PeerLeft && kind != .PeerRejoined do return .Hello, 0, false
	return kind, RelayPeerID(RelayGetU32(data, 1)), true
}

RelayEncodeClientPacket :: proc(dst: []u8, sender: RelayPeerID, payload: []u8) -> (used: int, ok: bool) {
	if len(dst) < 5+len(payload) do return 0, false
	dst[0] = u8(RelayKind.ClientPacket)
	RelayPutU32(dst, 1, u32(sender))
	copy(dst[5:], payload)
	return 5+len(payload), true
}

RelayDecodeClientPacket :: proc(data: []u8) -> (sender: RelayPeerID, payload: []u8, ok: bool) {
	if len(data) < 5 || RelayKind(data[0]) != .ClientPacket do return 0, nil, false
	return RelayPeerID(RelayGetU32(data, 1)), data[5:], true
}

RelayEncodeHostSend :: proc(dst: []u8, target, exclude: RelayPeerID, payload: []u8) -> (used: int, ok: bool) {
	if len(dst) < 9+len(payload) do return 0, false
	dst[0] = u8(RelayKind.HostSend)
	RelayPutU32(dst, 1, u32(target))
	RelayPutU32(dst, 5, u32(exclude))
	copy(dst[9:], payload)
	return 9+len(payload), true
}

RelayDecodeHostSend :: proc(data: []u8) -> (target, exclude: RelayPeerID, payload: []u8, ok: bool) {
	if len(data) < 9 || RelayKind(data[0]) != .HostSend do return 0, 0, nil, false
	return RelayPeerID(RelayGetU32(data, 1)), RelayPeerID(RelayGetU32(data, 5)), data[9:], true
}

RelayEncodeError :: proc(dst: []u8, code: RelayErrorCode) -> (used: int, ok: bool) {
	if len(dst) < 2 do return 0, false
	dst[0] = u8(RelayKind.Error)
	dst[1] = u8(code)
	return 2, true
}

RelayDecodeError :: proc(data: []u8) -> (code: RelayErrorCode, ok: bool) {
	if len(data) < 2 || RelayKind(data[0]) != .Error do return .None, false
	return RelayErrorCode(data[1]), true
}

RelayEncodeHostChanged :: proc(dst: []u8, newHostPeerId: RelayPeerID, otherCount: u32, hostKey: []u8) -> (used: int, ok: bool) {
	if len(dst) < 9+RELAY_TOKEN_BYTES do return 0, false
	dst[0] = u8(RelayKind.HostChanged)
	RelayPutU32(dst, 1, u32(newHostPeerId))
	RelayPutU32(dst, 5, otherCount)
	for index in 9 ..< 9+RELAY_TOKEN_BYTES do dst[index] = 0
	if len(hostKey) > 0 do copy(dst[9:9+RELAY_TOKEN_BYTES], hostKey[:min(len(hostKey), RELAY_TOKEN_BYTES)])
	return 9+RELAY_TOKEN_BYTES, true
}

RelayDecodeHostChanged :: proc(data: []u8) -> (newHostPeerId: RelayPeerID, otherCount: u32, hostKey: []u8, ok: bool) {
	if len(data) < 9+RELAY_TOKEN_BYTES || RelayKind(data[0]) != .HostChanged do return 0, 0, nil, false
	return RelayPeerID(RelayGetU32(data, 1)), RelayGetU32(data, 5), data[9:9+RELAY_TOKEN_BYTES], true
}

RelayEncodeKick :: proc(dst: []u8, peerId: RelayPeerID) -> (used: int, ok: bool) {
	if len(dst) < 5 do return 0, false
	dst[0] = u8(RelayKind.Kick)
	RelayPutU32(dst, 1, u32(peerId))
	return 5, true
}

RelayDecodeKick :: proc(data: []u8) -> (peerId: RelayPeerID, ok: bool) {
	if len(data) < 5 || RelayKind(data[0]) != .Kick do return 0, false
	return RelayPeerID(RelayGetU32(data, 1)), true
}

RelayEncodeMatchOver :: proc(dst: []u8) -> (used: int, ok: bool) {
	if len(dst) < 1 do return 0, false
	dst[0] = u8(RelayKind.MatchOver)
	return 1, true
}

RelayDecodeMatchOver :: proc(data: []u8) -> bool {
	return len(data) >= 1 && RelayKind(data[0]) == .MatchOver
}

RelayTokenIsZero :: proc(token: []u8) -> bool {
	if len(token) == 0 do return true
	for value in token {
		if value != 0 do return false
	}
	return true
}

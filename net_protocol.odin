package main

// Fixed-size multiplayer transport limits.
NET_MAX_PLAYERS :: 4
NET_MAX_MESSAGE_BYTES :: 8 * 1024
NET_COMMAND_BATCH_MAX :: 32
NET_HASH_INTERVAL :: WORLD_HASH_INTERVAL

NetRejectReason :: enum u8 {
	None = 0,
	Protocol,
	Full,
	ConfigMismatch,
	InvalidMessage,
}

NetWritePacketHeader :: proc(w: ^WireWrite, kind: SessionPacketKind, length: u32) {
	WirePutU8(w, u8(kind))
	WirePutU32(w, SESSION_PROTOCOL_VERSION)
	WirePutU32(w, length)
}

NetEncodeJoinPacket :: proc(buf: []u8) -> (used: int, ok: bool) {
	if len(buf) < SESSION_PACKET_HEADER_BYTES do return 0, false
	w := WireWrite{buf = buf, ok = true}
	NetWritePacketHeader(&w, .Join, 0)
	return w.pos, w.ok
}

NetEncodeWelcomePacket :: proc(buf: []u8, config: SessionConfig) -> (used: int, ok: bool) {
	if len(buf) < SESSION_PACKET_HEADER_BYTES do return 0, false
	payloadUsed, payloadOk := SessionConfigEncode(buf[SESSION_PACKET_HEADER_BYTES:], config)
	if !payloadOk do return 0, false
	w := WireWrite{buf = buf, ok = true}
	NetWritePacketHeader(&w, .Welcome, u32(payloadUsed))
	if !w.ok do return 0, false
	return SESSION_PACKET_HEADER_BYTES+payloadUsed, true
}

NetEncodeTickPacket :: proc(buf: []u8, tick: u64) -> (used: int, ok: bool) {
	if len(buf) < SESSION_PACKET_HEADER_BYTES+8 do return 0, false
	w := WireWrite{buf = buf, ok = true}
	NetWritePacketHeader(&w, .Tick, 8)
	WirePutU64(&w, tick)
	return w.pos, w.ok
}

NetEncodeRejectPacket :: proc(buf: []u8, reason: NetRejectReason) -> (used: int, ok: bool) {
	if len(buf) < SESSION_PACKET_HEADER_BYTES+1 do return 0, false
	w := WireWrite{buf = buf, ok = true}
	NetWritePacketHeader(&w, .Reject, 1)
	WirePutU8(&w, u8(reason))
	return w.pos, w.ok
}

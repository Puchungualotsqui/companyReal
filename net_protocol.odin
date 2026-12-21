package main

when ONLINE_ENABLED {
	// Fixed-size multiplayer transport limits.
	NET_MAX_PLAYERS :: APP_MAX_PLAYERS
	NET_MAX_SPECTATORS :: 4
	NET_MAX_PEERS :: NET_MAX_PLAYERS+NET_MAX_SPECTATORS
	NET_ROSTER_CAPACITY :: NET_MAX_PLAYERS+NET_MAX_SPECTATORS+1
	NET_MAX_MESSAGE_BYTES :: 8 * 1024
	NET_COMMAND_BATCH_MAX :: 32
	NET_HASH_INTERVAL :: WORLD_HASH_INTERVAL
	NET_JOIN_PACKET_MAX_BYTES :: SESSION_PACKET_HEADER_BYTES+2+PLAYER_NAME_MAX

	NetRejectReason :: enum u8 {
		None = 0,
		Protocol,
		Full,
		ConfigMismatch,
		InvalidMessage,
		Kicked,
	}

	NetWritePacketHeader :: proc(w: ^WireWrite, kind: SessionPacketKind, length: u32) {
		WirePutU8(w, u8(kind))
		WirePutU32(w, SESSION_PROTOCOL_VERSION)
		WirePutU32(w, length)
	}

	NetEncodeJoinPacket :: proc(buf: []u8, spectator: bool, name: []u8) -> (used: int, ok: bool) {
		nameLen := min(len(name), PLAYER_NAME_MAX)
		payloadLength := 2+nameLen
		if len(buf) < SESSION_PACKET_HEADER_BYTES+payloadLength do return 0, false
		w := WireWrite{buf = buf, ok = true}
		NetWritePacketHeader(&w, .Join, u32(payloadLength))
		WirePutBool(&w, spectator)
		WirePutU8(&w, u8(nameLen))
		for index in 0 ..< nameLen do WirePutU8(&w, name[index])
		return w.pos, w.ok
	}

	NetDecodeJoinPacket :: proc(payload: []u8) -> (spectator: bool, name: []u8, ok: bool) {
		reader := WireRead{buf = payload, ok = true}
		spectator = WireGetBool(&reader)
		nameLen := int(WireGetU8(&reader))
		if !reader.ok || nameLen > PLAYER_NAME_MAX || reader.pos+nameLen > len(payload) {
			return false, nil, false
		}
		name = payload[reader.pos:reader.pos+nameLen]
		return spectator, name, true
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

	NetEncodeResyncRequestPacket :: proc(buf: []u8) -> (used: int, ok: bool) {
		if len(buf) < SESSION_PACKET_HEADER_BYTES do return 0, false
		w := WireWrite{buf = buf, ok = true}
		NetWritePacketHeader(&w, .ResyncRequest, 0)
		return w.pos, w.ok
	}

	NetEncodeResyncBeginPacket :: proc(
		buf: []u8,
		targetTick, expectedHash: u64,
		entryCount: u32,
		baseTick: u64,
	) -> (used: int, ok: bool) {
		if len(buf) < SESSION_PACKET_HEADER_BYTES+28 do return 0, false
		w := WireWrite{buf = buf, ok = true}
		NetWritePacketHeader(&w, .ResyncBegin, 28)
		WirePutU64(&w, targetTick)
		WirePutU64(&w, expectedHash)
		WirePutU32(&w, entryCount)
		WirePutU64(&w, baseTick)
		return w.pos, w.ok
	}

	NetEncodeReportPacket :: proc(buf: []u8, tick, hash: u64) -> (used: int, ok: bool) {
		if len(buf) < SESSION_PACKET_HEADER_BYTES+16 do return 0, false
		w := WireWrite{buf = buf, ok = true}
		NetWritePacketHeader(&w, .Report, 16)
		WirePutU64(&w, tick)
		WirePutU64(&w, hash)
		return w.pos, w.ok
	}

	NetEncodeResyncDonePacket :: proc(buf: []u8, tick: u64) -> (used: int, ok: bool) {
		if len(buf) < SESSION_PACKET_HEADER_BYTES+8 do return 0, false
		w := WireWrite{buf = buf, ok = true}
		NetWritePacketHeader(&w, .ResyncDone, 8)
		WirePutU64(&w, tick)
		return w.pos, w.ok
	}

	NetEncodeResyncProgressPacket :: proc(buf: []u8) -> (used: int, ok: bool) {
		if len(buf) < SESSION_PACKET_HEADER_BYTES do return 0, false
		w := WireWrite{buf = buf, ok = true}
		NetWritePacketHeader(&w, .ResyncProgress, 0)
		return w.pos, w.ok
	}

	NetEncodeResyncChunkPacket :: proc(buf: []u8, entries: []LoggedCommand) -> (used: int, count: int, ok: bool) {
		if len(buf) < SESSION_PACKET_HEADER_BYTES+4 do return 0, 0, false
		w := WireWrite{buf = buf, ok = true}
		NetWritePacketHeader(&w, .ResyncChunk, 0)
		WirePutU32(&w, 0)
		count = 0
		for entry in entries {
			if w.pos+SESSION_COMMAND_MAX_BYTES > len(buf) do break
			entryUsed, entryOk := LoggedCommandEncode(buf[w.pos:], entry)
			if !entryOk do break
			w.pos += entryUsed
			count += 1
		}
		if count == 0 do return 0, 0, false
		payloadLength := u32(w.pos-SESSION_PACKET_HEADER_BYTES)
		for index in 0 ..< 4 {
			buf[5+index] = u8(payloadLength >> (8*u32(index)))
			buf[9+index] = u8(u32(count) >> (8*u32(index)))
		}
		return w.pos, count, true
	}
}

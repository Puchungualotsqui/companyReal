package main

import "core:crypto"
import "core:fmt"
import "core:net"
import "core:strings"
import "core:sync"
import "core:time"
import wsserver "wsServer"

when ONLINE_ENABLED {
	// Minimal masked WebSocket client used for the VPS relay link.
	WS_CLIENT_HANDSHAKE_TIMEOUT_NS :: u64(5_000_000_000)
	WS_CLIENT_POLL_TIMEOUT :: 100 * time.Millisecond

	WsClientGenerateKey :: proc(out: []u8) {
		assert(len(out) >= 24)
		key: [16]u8
		crypto.rand_bytes(key[:])
		alphabet := "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
		index := 0
		i := 0
		for i+3 <= len(key) {
			value := u32(key[i])<<16 | u32(key[i+1])<<8 | u32(key[i+2])
			out[index] = alphabet[(value >> 18) & 63]
			out[index+1] = alphabet[(value >> 12) & 63]
			out[index+2] = alphabet[(value >> 6) & 63]
			out[index+3] = alphabet[value & 63]
			index += 4
			i += 3
		}
		if i < len(key) {
			value := u32(key[i]) << 16
			out[index] = alphabet[(value >> 18) & 63]
			out[index+1] = alphabet[(value >> 12) & 63]
			out[index+2] = '='
			out[index+3] = '='
		}
	}

	WsClientFrameEncode :: proc(payload: []u8, opcode: wsserver.Opcode, dest: []u8, maskSeed: u64) -> (written: int, ok: bool) {
		if len(payload) > NET_MAX_MESSAGE_BYTES do return 0, false
		if wsserver.IsControlOpcode(opcode) && len(payload) > 125 do return 0, false
		payloadSize := len(payload)
		headerSize := 2
		if payloadSize >= 126 && payloadSize <= 0xffff {
			headerSize = 4
		} else if payloadSize > 0xffff {
			headerSize = 10
		}
		total := headerSize+4+payloadSize
		if len(dest) < total do return 0, false
		dest[0] = 0x80 | u8(opcode)
		if payloadSize < 126 {
			dest[1] = 0x80 | byte(payloadSize)
		} else if payloadSize <= 0xffff {
			dest[1] = 0x80 | 126
			dest[2] = byte(payloadSize >> 8)
			dest[3] = byte(payloadSize)
		} else {
			dest[1] = 0x80 | 127
			for i in 0 ..< 8 do dest[2+i] = byte(u64(payloadSize) >> u64(56-8*i))
		}
		seed := maskSeed
		if seed == 0 do seed = 0x9E3779B97F4A7C15
		for i in 0 ..< 4 {
			seed = seed*6364136223846793005+1442695040888963407
			dest[headerSize+i] = byte(seed >> 56)
		}
		for i in 0 ..< payloadSize {
			dest[headerSize+4+i] = payload[i] ~ dest[headerSize+(i & 3)]
		}
		return total, true
	}

	WsClientSendAll :: proc(socket: net.TCP_Socket, data: []u8) -> bool {
		sent := 0
		for sent < len(data) {
			count, err := net.send_tcp(socket, data[sent:])
			if err != nil || count <= 0 do return false
			sent += count
		}
		return true
	}

	WsClientSendFrame :: proc(n: ^Network, opcode: wsserver.Opcode, payload: []u8) -> bool {
		frame: [NET_MAX_MESSAGE_BYTES+14]u8
		sync.lock(&n.linkSendMutex)
		socket := n.linkSocket
		if socket == 0 || sync.atomic_load(&n.linkStop) || (n.linkSecure && !n.linkTlsReady) {
			sync.unlock(&n.linkSendMutex)
			return false
		}
		n.linkMaskState = n.linkMaskState*6364136223846793005+1442695040888963407
		written, ok := WsClientFrameEncode(payload, opcode, frame[:], n.linkMaskState)
		if !ok {
			sync.unlock(&n.linkSendMutex)
			return false
		}
		sent := false
		if n.linkSecure {
			sent = TlsClientWriteLocked(&n.linkTls, frame[:written])
		} else {
			sent = WsClientSendAll(socket, frame[:written])
		}
		sync.unlock(&n.linkSendMutex)
		return sent
	}

	// Reads exactly len(dst) bytes across receive timeouts.
	WsClientRecvExact :: proc(n: ^Network, socket: net.TCP_Socket, dst: []u8) -> bool {
		if n.linkSecure {
			received := 0
			for received < len(dst) {
				if sync.atomic_load(&n.linkStop) do return false
				sync.lock(&n.linkSendMutex)
				count, wantRead, closed, failed := 0, false, false, false
				if n.linkTls.ssl != nil {
					count, wantRead, closed, failed = TlsClientReadLocked(&n.linkTls, dst[received:])
				} else {
					closed = true
				}
				sync.unlock(&n.linkSendMutex)
				if count > 0 {
					received += count
					continue
				}
				if closed || failed do return false
				if wantRead {
					time.sleep(2 * time.Millisecond)
					continue
				}
				return false
			}
			return true
		}
		received := 0
		for received < len(dst) {
			if sync.atomic_load(&n.linkStop) do return false
			count, err := net.recv_tcp(socket, dst[received:])
			if err == .Timeout || err == .Would_Block || err == .Interrupted {
				continue
			}
			if err != nil || count <= 0 do return false
			received += count
		}
		return true
	}

	WsClientHandshake :: proc(n: ^Network, socket: net.TCP_Socket, address: string) -> bool {
		key: [24]u8
		WsClientGenerateKey(key[:])
		requestBuffer: [512]u8
		request := fmt.bprintf(
			requestBuffer[:],
			"GET / HTTP/1.1\r\nHost: %s\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: %s\r\nSec-WebSocket-Version: 13\r\n\r\n",
			address,
			string(key[:]),
		)
		if n.linkSecure {
			sync.lock(&n.linkSendMutex)
			requestOk := false
			if n.linkTls.ssl != nil {
				requestOk = TlsClientWriteLocked(&n.linkTls, transmute([]u8)request)
			}
			sync.unlock(&n.linkSendMutex)
			if !requestOk do return false
		} else if !WsClientSendAll(socket, transmute([]u8)request) do return false

		response: [1024]u8
		used := 0
		start := u64(time.to_unix_nanoseconds(time.now()))
		for used < len(response) {
			if u64(time.to_unix_nanoseconds(time.now()))-start > WS_CLIENT_HANDSHAKE_TIMEOUT_NS {
				return false
			}
			if !WsClientRecvExact(n, socket, response[used:used+1]) do return false
			used += 1
			if used >= 4 && response[used-4] == '\r' && response[used-3] == '\n' &&
				response[used-2] == '\r' && response[used-1] == '\n' {
				break
			}
		}
		if used < 4 do return false
		responseText := string(response[:used])
		if !strings.has_prefix(responseText, "HTTP/1.1 101") do return false
		accept, acceptOk := wsserver.WebSocketAcceptKey(string(key[:]))
		if !acceptOk do return false
		return strings.index(responseText, string(accept[:])) >= 0
	}

	WsClientCloseSocketLocked :: proc(n: ^Network) {
		if n.linkTls.ssl != nil do TlsClientCloseLocked(&n.linkTls)
		n.linkTlsReady = false
		if n.linkSocket != 0 {
			net.close(n.linkSocket)
			n.linkSocket = 0
		}
	}

	WsClientThreadMain :: proc(data: rawptr) {
		n := cast(^Network)data
		address := string(n.linkAddress[:n.linkAddressLen])
		socket, dialError := net.dial_tcp_from_hostname_and_port_string(address)
		if dialError != nil {
			NetInboxPush(n, .ConnectFailed, nil)
			return
		}
		if sync.atomic_load(&n.linkStop) {
			net.close(socket)
			return
		}
		if n.linkSecure do _ = net.set_blocking(socket, false)
		sync.lock(&n.linkSendMutex)
		n.linkSocket = socket
		sync.unlock(&n.linkSendMutex)
		if n.linkSecure {
			host := string(n.linkHost[:n.linkHostLen])
			if !TlsClientConnect(&n.linkTls, socket, host, &n.linkStop) {
				sync.lock(&n.linkSendMutex)
				WsClientCloseSocketLocked(n)
				sync.unlock(&n.linkSendMutex)
				if !sync.atomic_load(&n.linkStop) do NetInboxPush(n, .ConnectFailed, nil)
				return
			}
		} else {
			_ = net.set_option(socket, .Receive_Timeout, WS_CLIENT_POLL_TIMEOUT)
		}

		if !WsClientHandshake(n, socket, address) {
			sync.lock(&n.linkSendMutex)
			WsClientCloseSocketLocked(n)
			sync.unlock(&n.linkSendMutex)
			if !sync.atomic_load(&n.linkStop) do NetInboxPush(n, .ConnectFailed, nil)
			return
		}
		if n.linkSecure {
			sync.lock(&n.linkSendMutex)
			n.linkTlsReady = true
			sync.unlock(&n.linkSendMutex)
		}
		NetInboxPush(n, .Connected, nil)

		payload: [NET_MAX_MESSAGE_BYTES]u8
		readLoop: for {
			if sync.atomic_load(&n.linkStop) do break
			header: [2]u8
			if !WsClientRecvExact(n, socket, header[:]) do break
			first, second := header[0], header[1]
			if first & 0x70 != 0 do break
			final := first & 0x80 != 0
			opcode, opcodeOk := wsserver.DecodeOpcode(first & 0x0f)
			if !opcodeOk do break
			masked := second & 0x80 != 0
			length := u64(second & 0x7f)
			if length == 126 {
				extended: [2]u8
				if !WsClientRecvExact(n, socket, extended[:]) do break
				length = u64(extended[0]) << 8 | u64(extended[1])
			} else if length == 127 {
				extended: [8]u8
				if !WsClientRecvExact(n, socket, extended[:]) do break
				if extended[0] & 0x80 != 0 do break
				length = 0
				for value in extended do length = (length << 8) | u64(value)
			}
			maskKey: [4]u8
			if masked && !WsClientRecvExact(n, socket, maskKey[:]) do break
			if length > NET_MAX_MESSAGE_BYTES do break
			if wsserver.IsControlOpcode(opcode) && (!final || length > 125) do break
			count := int(length)
			if count > 0 && !WsClientRecvExact(n, socket, payload[:count]) do break
			if masked {
				for index in 0 ..< count do payload[index] ~= maskKey[index & 3]
			}
			switch opcode {
			case .Text, .Binary:
				if !final do break readLoop
				NetInboxPush(n, .Message, payload[:count])
			case .Ping:
				_ = WsClientSendFrame(n, .Pong, payload[:count])
			case .Pong:
			case .Close:
				closePayload := payload[:count]
				if count == 1 do closePayload = nil
				_ = WsClientSendFrame(n, .Close, closePayload)
				break readLoop
			case .Continuation:
				break readLoop
			}
		}

		sync.lock(&n.linkSendMutex)
		WsClientCloseSocketLocked(n)
		sync.unlock(&n.linkSendMutex)
		if !sync.atomic_load(&n.linkStop) do NetInboxPush(n, .Disconnected, nil)
	}
}

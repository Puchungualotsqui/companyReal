package main

import "core:c"
import "core:net"
import "core:strings"
import "core:sync"
import "core:time"

when ONLINE_ENABLED {
	TLS_OPENSSL_SHARED :: #config(OPENSSL_SHARED, false)

	when ODIN_OS == .Windows {
		when TLS_OPENSSL_SHARED {
			foreign import tlsOpenSSL {
				"./odin-http/openssl/includes/windows/libssl.lib",
				"./odin-http/openssl/includes/windows/libcrypto.lib",
			}
		} else {
			foreign import tlsOpenSSL {
				"./odin-http/openssl/includes/windows/libssl_static.lib",
				"./odin-http/openssl/includes/windows/libcrypto_static.lib",
				"system:ws2_32.lib",
				"system:gdi32.lib",
				"system:advapi32.lib",
				"system:crypt32.lib",
			}
		}
	} else when ODIN_OS == .Darwin {
		foreign import tlsOpenSSL {
			"system:ssl.3",
			"system:crypto.3",
		}
	} else {
		foreign import tlsOpenSSL {
			"system:ssl",
			"system:crypto",
		}
	}

	TlsSslMethod :: struct {}
	TlsSslContext :: struct {}
	TlsSsl :: struct {}
	TlsBio :: struct {}
	TlsBioMethod :: struct {}
	TlsVerifyParam :: struct {}

	TLS_CTRL_SET_TLSEXT_HOSTNAME :: 55
	TLS_EXT_NAMETYPE_HOST_NAME :: 0

	SSL_VERIFY_PEER :: 0x01
	SSL_ERROR_WANT_READ :: 2
	SSL_ERROR_WANT_WRITE :: 3
	SSL_ERROR_ZERO_RETURN :: 6
	BIO_CTRL_PENDING :: 10

	foreign tlsOpenSSL {
		TLS_client_method :: proc() -> ^TlsSslMethod ---
		SSL_CTX_new :: proc(method: ^TlsSslMethod) -> ^TlsSslContext ---
		SSL_new :: proc(ctx: ^TlsSslContext) -> ^TlsSsl ---
		SSL_set_bio :: proc(ssl: ^TlsSsl, rbio, wbio: ^TlsBio) ---
		SSL_connect :: proc(ssl: ^TlsSsl) -> c.int ---
		SSL_get_error :: proc(ssl: ^TlsSsl, ret: c.int) -> c.int ---
		SSL_read :: proc(ssl: ^TlsSsl, buf: [^]byte, num: c.int) -> c.int ---
		SSL_write :: proc(ssl: ^TlsSsl, buf: [^]byte, num: c.int) -> c.int ---
		SSL_free :: proc(ssl: ^TlsSsl) ---
		SSL_CTX_free :: proc(ctx: ^TlsSslContext) ---
		SSL_CTX_set_verify :: proc(ctx: ^TlsSslContext, mode: c.int, callback: rawptr) ---
		SSL_CTX_load_verify_locations :: proc(ctx: ^TlsSslContext, caFile, caPath: cstring) -> c.int ---
		SSL_CTX_set_default_verify_paths :: proc(ctx: ^TlsSslContext) -> c.int ---
		SSL_get0_param :: proc(ssl: ^TlsSsl) -> ^TlsVerifyParam ---
		X509_VERIFY_PARAM_set1_host :: proc(param: ^TlsVerifyParam, name: cstring, nameLen: c.size_t) -> c.int ---
		X509_VERIFY_PARAM_set1_ip_asc :: proc(param: ^TlsVerifyParam, ipAsc: cstring) -> c.int ---
		BIO_new :: proc(method: ^TlsBioMethod) -> ^TlsBio ---
		BIO_s_mem :: proc() -> ^TlsBioMethod ---
		BIO_read :: proc(bio: ^TlsBio, buf: [^]byte, num: c.int) -> c.int ---
		BIO_write :: proc(bio: ^TlsBio, buf: [^]byte, num: c.int) -> c.int ---
		BIO_ctrl :: proc(bio: ^TlsBio, cmd: c.int, larg: c.long, parg: rawptr) -> c.long ---
		BIO_free :: proc(bio: ^TlsBio) -> c.int ---
		SSL_ctrl :: proc(ssl: ^TlsSsl, cmd: c.int, larg: c.long, parg: rawptr) -> c.long ---
	}

	SSL_set_tlsext_host_name :: proc(ssl: ^TlsSsl, name: cstring) -> c.int {
		return c.int(SSL_ctrl(ssl, TLS_CTRL_SET_TLSEXT_HOSTNAME, TLS_EXT_NAMETYPE_HOST_NAME, rawptr(name)))
	}

	TLS_HANDSHAKE_TIMEOUT_NS :: u64(5_000_000_000)
	TLS_READ_CHUNK :: 16 * 1024
	TLS_PENDING_CAPACITY :: 64 * 1024

	tlsClientCaCertPath: string

	TlsClient :: struct {
		socket:       net.TCP_Socket,
		ctx:          ^TlsSslContext,
		ssl:          ^TlsSsl,
		rbio:         ^TlsBio,
		wbio:         ^TlsBio,
		pendingOut:   [TLS_PENDING_CAPACITY]u8,
		pendingLen:   int,
		writeClosed:  bool,
	}

	TlsClientConfigure :: proc(caCertPath: string) {
		tlsClientCaCertPath = caCertPath
	}

	TlsNowNs :: proc() -> u64 {
		return u64(time.to_unix_nanoseconds(time.now()))
	}

	TlsHostIsIp :: proc(host: string) -> bool {
		if len(host) == 0 do return false
		if strings.index_byte(host, ':') >= 0 do return true
		for index in 0 ..< len(host) {
			ch := host[index]
			if ch == '.' do continue
			if ch < '0' || ch > '9' do return false
		}
		return true
	}

	TlsHostNameFromAuthority :: proc(authority: string) -> string {
		if len(authority) == 0 do return authority
		if authority[0] == '[' {
			if close := strings.index_byte(authority, ']'); close > 1 do return authority[1:close]
			return authority
		}
		colon := strings.last_index_byte(authority, ':')
		if colon > 0 && strings.index_byte(authority, ':') == colon do return authority[:colon]
		return authority
	}

	TlsClientCloseLocked :: proc(client: ^TlsClient) {
		if client == nil do return
		if client.ssl != nil {
			SSL_free(client.ssl)
			client.ssl = nil
		}
		client.rbio = nil
		client.wbio = nil
		if client.ctx != nil {
			SSL_CTX_free(client.ctx)
			client.ctx = nil
		}
		client.pendingLen = 0
		client.writeClosed = false
	}

	TlsClientFlushLocked :: proc(client: ^TlsClient) -> (settled: bool, failed: bool) {
		if client.ssl == nil do return false, true
		for {
			if client.pendingLen > 0 {
				sent, sendError := net.send_tcp(client.socket, client.pendingOut[:client.pendingLen])
				if sent > 0 {
					remaining := client.pendingLen-sent
					if remaining > 0 {
						copy(client.pendingOut[:remaining], client.pendingOut[sent:client.pendingLen])
					}
					client.pendingLen = remaining
				}
				if sendError != nil {
					if sendError == .Would_Block || sendError == .Timeout || sendError == .Interrupted {
						return false, false
					}
					client.writeClosed = true
					return false, true
				}
				if sent <= 0 do return false, false
				if client.pendingLen > 0 do continue
			}
			if client.wbio == nil do return true, false
			pending := int(BIO_ctrl(client.wbio, BIO_CTRL_PENDING, 0, nil))
			if pending <= 0 do return true, false
			space := len(client.pendingOut)-client.pendingLen
			if space <= 0 do return false, false
			toRead := min(pending, space)
			read := int(
				BIO_read(
					client.wbio,
					raw_data(client.pendingOut[client.pendingLen:]),
					c.int(toRead),
				),
			)
			if read <= 0 do return true, false
			client.pendingLen += read
		}
	}

	TlsClientFlushWaitLocked :: proc(client: ^TlsClient, deadlineNs: u64) -> bool {
		for {
			settled, failed := TlsClientFlushLocked(client)
			if failed do return false
			if settled do return true
			if TlsNowNs() >= deadlineNs do return false
			time.sleep(1 * time.Millisecond)
		}
	}

	TlsClientWriteLocked :: proc(client: ^TlsClient, data: []u8) -> bool {
		if client.ssl == nil || client.writeClosed do return false
		_, failed := TlsClientFlushLocked(client)
		if failed do return false
		sent := 0
		for sent < len(data) {
			written := SSL_write(
				client.ssl,
				raw_data(data[sent:]),
				c.int(len(data)-sent),
			)
			if written > 0 {
				sent += int(written)
				continue
			}
			err := SSL_get_error(client.ssl, written)
			if err == SSL_ERROR_WANT_READ || err == SSL_ERROR_WANT_WRITE {
				_, flushFailed := TlsClientFlushLocked(client)
				if flushFailed do return false
				if sent > 0 do client.writeClosed = true
				return false
			}
			client.writeClosed = true
			return false
		}
		_, failed = TlsClientFlushLocked(client)
		return !failed
	}

	TlsClientWriteAll :: proc(client: ^TlsClient, data: []u8, deadlineNs: u64) -> bool {
		if client.ssl == nil do return false
		sent := 0
		for sent < len(data) {
			written := SSL_write(
				client.ssl,
				raw_data(data[sent:]),
				c.int(len(data)-sent),
			)
			if written > 0 {
				sent += int(written)
				continue
			}
			err := SSL_get_error(client.ssl, written)
			if err == SSL_ERROR_WANT_READ || err == SSL_ERROR_WANT_WRITE {
				if !TlsClientFlushWaitLocked(client, deadlineNs) do return false
				if TlsNowNs() >= deadlineNs do return false
				time.sleep(1 * time.Millisecond)
				continue
			}
			return false
		}
		return TlsClientFlushWaitLocked(client, deadlineNs)
	}

	TlsClientReadLocked :: proc(client: ^TlsClient, dst: []u8) -> (n: int, wantRead: bool, closed: bool, failed: bool) {
		if client.ssl == nil do return 0, false, true, false
		if len(dst) == 0 do return 0, false, false, false
		buffer: [TLS_READ_CHUNK]u8
		for {
			ret := SSL_read(client.ssl, raw_data(dst), c.int(len(dst)))
			if ret > 0 {
				_, _ = TlsClientFlushLocked(client)
				return int(ret), false, false, false
			}
			err := SSL_get_error(client.ssl, ret)
			if err == SSL_ERROR_ZERO_RETURN do return 0, false, true, false
			if err != SSL_ERROR_WANT_READ && err != SSL_ERROR_WANT_WRITE {
				return 0, false, false, true
			}
			_, flushFailed := TlsClientFlushLocked(client)
			if flushFailed do return 0, false, false, true
			count, recvError := net.recv_tcp(client.socket, buffer[:])
			if count > 0 {
				if BIO_write(client.rbio, raw_data(buffer[:count]), c.int(count)) <= 0 {
					return 0, false, false, true
				}
				continue
			}
			if recvError == nil && count == 0 do return 0, false, true, false
			if recvError == .Would_Block || recvError == .Timeout || recvError == .Interrupted {
				return 0, true, false, false
			}
			return 0, false, true, false
		}
	}

	TlsClientConnect :: proc(client: ^TlsClient, socket: net.TCP_Socket, host: string, cancel: ^bool) -> bool {
		if len(host) == 0 do return false
		client^ = TlsClient{socket = socket}
		client.ctx = SSL_CTX_new(TLS_client_method())
		if client.ctx == nil do return false
		SSL_CTX_set_verify(client.ctx, SSL_VERIFY_PEER, nil)
		caOk := false
		if len(tlsClientCaCertPath) > 0 {
			caCString := strings.clone_to_cstring(tlsClientCaCertPath, context.allocator)
			defer delete(caCString)
			caOk = SSL_CTX_load_verify_locations(client.ctx, caCString, nil) == 1
		} else {
			caOk = SSL_CTX_set_default_verify_paths(client.ctx) == 1
		}
		if !caOk {
			TlsClientCloseLocked(client)
			return false
		}
		client.ssl = SSL_new(client.ctx)
		if client.ssl == nil {
			TlsClientCloseLocked(client)
			return false
		}
		hostCString := strings.clone_to_cstring(host, context.allocator)
		defer delete(hostCString)
		hostIsIp := TlsHostIsIp(host)
		if !hostIsIp {
			if SSL_set_tlsext_host_name(client.ssl, hostCString) != 1 {
				TlsClientCloseLocked(client)
				return false
			}
		}
		param := SSL_get0_param(client.ssl)
		if param == nil {
			TlsClientCloseLocked(client)
			return false
		}
		verifyOk := false
		if hostIsIp {
			verifyOk = X509_VERIFY_PARAM_set1_ip_asc(param, hostCString) == 1
		} else {
			verifyOk = X509_VERIFY_PARAM_set1_host(param, hostCString, 0) == 1
		}
		if !verifyOk {
			TlsClientCloseLocked(client)
			return false
		}
		rbio := BIO_new(BIO_s_mem())
		wbio := BIO_new(BIO_s_mem())
		if rbio == nil || wbio == nil {
			if rbio != nil do _ = BIO_free(rbio)
			if wbio != nil do _ = BIO_free(wbio)
			TlsClientCloseLocked(client)
			return false
		}
		client.rbio = rbio
		client.wbio = wbio
		SSL_set_bio(client.ssl, rbio, wbio)
		deadlineNs := TlsNowNs()+TLS_HANDSHAKE_TIMEOUT_NS
		for {
			if cancel != nil && sync.atomic_load(cancel) {
				TlsClientCloseLocked(client)
				return false
			}
			ret := SSL_connect(client.ssl)
			if ret == 1 do break
			err := SSL_get_error(client.ssl, ret)
			if err != SSL_ERROR_WANT_READ && err != SSL_ERROR_WANT_WRITE {
				TlsClientCloseLocked(client)
				return false
			}
			_, failed := TlsClientFlushLocked(client)
			if failed {
				TlsClientCloseLocked(client)
				return false
			}
			buffer: [TLS_READ_CHUNK]u8
			count, recvError := net.recv_tcp(client.socket, buffer[:])
			if count > 0 {
				if BIO_write(client.rbio, raw_data(buffer[:count]), c.int(count)) <= 0 {
					TlsClientCloseLocked(client)
					return false
				}
				continue
			}
			if recvError == nil && count == 0 {
				TlsClientCloseLocked(client)
				return false
			}
			if recvError != nil && recvError != .Would_Block && recvError != .Timeout &&
				recvError != .Interrupted {
				TlsClientCloseLocked(client)
				return false
			}
			if TlsNowNs() >= deadlineNs {
				TlsClientCloseLocked(client)
				return false
			}
			time.sleep(1 * time.Millisecond)
		}
		if !TlsClientFlushWaitLocked(client, deadlineNs) {
			TlsClientCloseLocked(client)
			return false
		}
		return true
	}
}

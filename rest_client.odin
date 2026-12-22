package main

import "core:encoding/json"
import "core:fmt"
import "core:net"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import wsserver "wsServer"

when MULTIPLAYER {
	REST_DEFAULT_MASTER_URL :: #config(MASTER_URL, "http://127.0.0.1:8080")
	REST_DEFAULT_RELAY_URL :: #config(RELAY_URL, "ws://127.0.0.1:7777")
	REST_DEFAULT_ADVERTISE :: #config(ADVERTISE_ADDRESS, "127.0.0.1")
	REST_HTTP_MAX_RESPONSE :: 32 * 1024
	REST_MAX_LOBBIES :: 4

	RestCreateMatchBody :: struct {
		hostName:     string,
		hostAddress:  string,
		hostPort:     int,
		seed:         u64,
		mapSize:      int,
		playerCount:  int,
		humanMask:    int,
		hostIsPlayer: bool,
	}

	RestCreateResponse :: struct {
		id:      i64,
		status:  string,
		hostKey: string,
	}

	RestMatchInfo :: struct {
		id:            i64,
		hostName:      string,
		hostAddress:   string,
		hostPort:      int,
		seed:          u64,
		mapSize:       int,
		playerCount:   int,
		humanMask:     int,
		status:        string,
		joinedPlayers: int,
	}

	RestListResponse :: struct {
		matches: []RestMatchInfo,
	}

	RestStartBody :: struct {
		hostKey: string,
	}

	RestResultBody :: struct {
		hostKey:       string,
		winnerKingdom: int,
		endTick:       i64,
	}

	RestLobby :: struct {
		id:          i64,
		name:        [32]u8,
		nameLen:     int,
		mapSize:     int,
		players:     int,
		playerCount: int,
	}

	RestConfigFromArgs :: proc() -> (
		masterUrl, relayUrl, advertiseAddress, caCertPath, displayName: string,
		spectator: bool,
	) {
		masterUrl = REST_DEFAULT_MASTER_URL
		relayUrl = REST_DEFAULT_RELAY_URL
		advertiseAddress = REST_DEFAULT_ADVERTISE
		caCertPath = ""
		displayName = "Player"
		for index := 1; index < len(os.args); index += 1 {
			argument := os.args[index]
			if argument == "--master" && index+1 < len(os.args) {
				index += 1
				masterUrl = os.args[index]
			} else if strings.has_prefix(argument, "--master=") {
				masterUrl = argument[len("--master="):]
			} else if argument == "--relay" && index+1 < len(os.args) {
				index += 1
				relayUrl = os.args[index]
			} else if strings.has_prefix(argument, "--relay=") {
				relayUrl = argument[len("--relay="):]
			} else if argument == "--advertise" && index+1 < len(os.args) {
				index += 1
				advertiseAddress = os.args[index]
			} else if strings.has_prefix(argument, "--advertise=") {
				advertiseAddress = argument[len("--advertise="):]
			} else if argument == "--ca" && index+1 < len(os.args) {
				index += 1
				caCertPath = os.args[index]
			} else if strings.has_prefix(argument, "--ca=") {
				caCertPath = argument[len("--ca="):]
			} else if argument == "--name" && index+1 < len(os.args) {
				index += 1
				displayName = os.args[index]
			} else if strings.has_prefix(argument, "--name=") {
				displayName = argument[len("--name="):]
			} else if argument == "--spectate" {
				spectator = true
			}
		}
		if masterUrl == "none" || masterUrl == "off" do masterUrl = ""
		if relayUrl == "none" || relayUrl == "off" do relayUrl = ""
		return
	}

	RestParseMatchId :: proc(text: string) -> (matchId: i64, ok: bool) {
		value, parsed := strconv.parse_int(text, 10)
		if !parsed || value <= 0 do return 0, false
		return i64(value), true
	}

	RestSocketSendAll :: proc(socket: net.TCP_Socket, data: []u8) -> bool {
		sent := 0
		for sent < len(data) {
			count, err := net.send_tcp(socket, data[sent:])
			if err != nil || count <= 0 do return false
			sent += count
		}
		return true
	}

	RestHttpRequest :: proc(masterUrl, method, path, body: string, response: []u8) -> (status: int, responseBody: []u8, ok: bool) {
		url := masterUrl
		secure := false
		if strings.has_prefix(url, "http://") {
			url = url[len("http://"):]
		} else if strings.has_prefix(url, "https://") {
			secure = true
			url = url[len("https://"):]
		} else if strings.index(url, "://") >= 0 {
			return 0, nil, false
		}
		authority := url
		pathPrefix := ""
		if slash := strings.index_byte(url, '/'); slash >= 0 {
			authority = url[:slash]
			pathPrefix = url[slash:]
		}
		if len(authority) == 0 do return 0, nil, false
		for len(pathPrefix) > 0 && pathPrefix[len(pathPrefix)-1] == '/' {
			pathPrefix = pathPrefix[:len(pathPrefix)-1]
		}

		hostPortBuffer: [128]u8
		hostPort := authority
		if strings.index_byte(authority, ':') < 0 {
			defaultPort := secure ? 443 : 80
			hostPort = fmt.bprintf(hostPortBuffer[:], "%s:%d", authority, defaultPort)
		}
		socket, dialError := net.dial_tcp_from_hostname_and_port_string(hostPort)
		if dialError != nil do return 0, nil, false
		defer net.close(socket)
		tls: TlsClient
		defer TlsClientCloseLocked(&tls)
		if secure {
			_ = net.set_blocking(socket, false)
			hostName := TlsHostNameFromAuthority(authority)
			if !TlsClientConnect(&tls, socket, hostName, nil) do return 0, nil, false
		} else {
			_ = net.set_option(socket, .Send_Timeout, 2*time.Second)
			_ = net.set_option(socket, .Receive_Timeout, 2*time.Second)
		}

		fullPathBuffer: [512]u8
		fullPath := fmt.bprintf(fullPathBuffer[:], "%s%s", pathPrefix, path)
		requestBuffer: [4096]u8
		head := fmt.bprintf(
			requestBuffer[:],
			"%s %s HTTP/1.1\r\nHost: %s\r\nConnection: close\r\nContent-Length: %d\r\n",
			method,
			fullPath,
			authority,
			len(body),
		)
		position := len(head)
		if len(body) > 0 {
			extra := fmt.bprintf(requestBuffer[position:], "Content-Type: application/json\r\n")
			position += len(extra)
		}
		if position+2+len(body) > len(requestBuffer) do return 0, nil, false
		requestBuffer[position] = '\r'
		requestBuffer[position+1] = '\n'
		position += 2
		if len(body) > 0 {
			copy(requestBuffer[position:], body)
			position += len(body)
		}
		if secure {
			if !TlsClientWriteAll(&tls, requestBuffer[:position], TlsNowNs()+2_000_000_000) {
				return 0, nil, false
			}
		} else if !RestSocketSendAll(socket, requestBuffer[:position]) {
			return 0, nil, false
		}

		raw: [REST_HTTP_MAX_RESPONSE]u8
		used := 0
		if secure {
			deadline := TlsNowNs()+2_000_000_000
			for used < len(raw) {
				count, wantRead, closed, failed := TlsClientReadLocked(&tls, raw[used:])
				if count > 0 {
					used += count
					deadline = TlsNowNs()+2_000_000_000
					continue
				}
				if closed || failed do break
				if wantRead {
					if TlsNowNs() >= deadline do break
					time.sleep(1 * time.Millisecond)
					continue
				}
				break
			}
		} else {
			for used < len(raw) {
				count, err := net.recv_tcp(socket, raw[used:])
				if err == .Timeout do break
				if err != nil do break
				if count <= 0 do break
				used += count
			}
		}
		rawText := string(raw[:used])
		headerEnd := strings.index(rawText, "\r\n\r\n")
		if headerEnd < 0 do return 0, nil, false
		statusEnd := strings.index_byte(rawText, '\r')
		statusLine := rawText
		if statusEnd >= 0 do statusLine = rawText[:statusEnd]
		firstSpace := strings.index_byte(statusLine, ' ')
		if firstSpace < 0 do return 0, nil, false
		codeText := statusLine[firstSpace+1:]
		codeEnd := strings.index_byte(codeText, ' ')
		if codeEnd >= 0 do codeText = codeText[:codeEnd]
		code, codeOk := strconv.parse_int(codeText, 10)
		if !codeOk do return 0, nil, false
		headers := rawText[:headerEnd]
		bodyStart := headerEnd+4
		if strings.index(headers, "chunked") >= 0 {
			source := raw[bodyStart:used]
			written := 0
			for {
				lineEnd := strings.index(string(source), "\r\n")
				if lineEnd < 0 do break
				chunkSize, sizeOk := strconv.parse_int(string(source[:lineEnd]), 16)
				if !sizeOk || chunkSize < 0 do break
				source = source[lineEnd+2:]
				if chunkSize == 0 do break
				if len(source) < chunkSize || written+chunkSize > len(response) do return 0, nil, false
				copy(response[written:], source[:chunkSize])
				written += chunkSize
				if len(source) < chunkSize+2 do break
				source = source[chunkSize+2:]
			}
			return code, response[:written], true
		}
		bodyLength := used-bodyStart
		if bodyLength < 0 || bodyLength > len(response) do return 0, nil, false
		copy(response, raw[bodyStart:used])
		return code, response[:bodyLength], true
	}

	RestDestroyList :: proc(list: ^RestListResponse) {
		for &match in list.matches {
			if len(match.hostName) > 0 do delete(match.hostName)
			if len(match.hostAddress) > 0 do delete(match.hostAddress)
			if len(match.status) > 0 do delete(match.status)
		}
		if list.matches != nil do delete(list.matches)
		list^ = {}
	}

	RestRegisterMatch :: proc(masterUrl: string, request: RestCreateMatchBody, hostKey: []u8) -> (id: i64, ok: bool) {
		if len(masterUrl) == 0 || len(hostKey) == 0 do return 0, false
		payload, marshalError := json.marshal(request)
		if marshalError != nil do return 0, false
		defer delete(payload)
		responseBuffer: [REST_HTTP_MAX_RESPONSE]u8
		status, body, requestOk := RestHttpRequest(
			masterUrl,
			"POST",
			"/api/v1/matches",
			string(payload),
			responseBuffer[:],
		)
		if !requestOk || status != 201 do return 0, false
		parsed: RestCreateResponse
		defer {
			if len(parsed.status) > 0 do delete(parsed.status)
			if len(parsed.hostKey) > 0 do delete(parsed.hostKey)
		}
		if json.unmarshal_string(string(body), &parsed) != nil do return 0, false
		if len(parsed.hostKey) != len(hostKey) do return 0, false
		copy(hostKey, parsed.hostKey)
		return parsed.id, parsed.id > 0
	}

	RestStartMatch :: proc(masterUrl: string, matchId: i64, hostKey: string) -> bool {
		if len(masterUrl) == 0 || matchId <= 0 || len(hostKey) == 0 do return false
		payload, marshalError := json.marshal(RestStartBody{hostKey = hostKey})
		if marshalError != nil do return false
		defer delete(payload)
		pathBuffer: [128]u8
		path := fmt.bprintf(pathBuffer[:], "/api/v1/matches/%d/start", matchId)
		responseBuffer: [256]u8
		status, _, requestOk := RestHttpRequest(
			masterUrl,
			"POST",
			path,
			string(payload),
			responseBuffer[:],
		)
		return requestOk && status == 200
	}

	RestFetchOpenMatches :: proc(masterUrl: string, out: []RestLobby) -> (count: int, ok: bool) {
		if len(masterUrl) == 0 do return 0, false
		responseBuffer: [REST_HTTP_MAX_RESPONSE]u8
		status, body, requestOk := RestHttpRequest(
			masterUrl,
			"GET",
			"/api/v1/matches?status=open",
			"",
			responseBuffer[:],
		)
		if !requestOk || status != 200 do return 0, false
		parsed: RestListResponse
		defer RestDestroyList(&parsed)
		if json.unmarshal_string(string(body), &parsed) != nil do return 0, false
		count = min(len(parsed.matches), len(out))
		for index in 0 ..< count {
			match := parsed.matches[index]
			entry := &out[index]
			entry.id = match.id
			entry.nameLen = min(len(match.hostName), len(entry.name))
			copy(entry.name[:], match.hostName[:entry.nameLen])
			entry.mapSize = match.mapSize
			entry.players = match.joinedPlayers
			entry.playerCount = match.playerCount
		}
		return count, true
	}

	RestTaskKind :: enum {
		None,
		Register,
		Start,
		Report,
		FetchLobbies,
	}

	RestTask :: struct {
		kind:           RestTaskKind,
		masterUrl:      [160]u8,
		masterUrlLen:   int,
		hostName:       [64]u8,
		hostNameLen:    int,
		hostAddress:    [128]u8,
		hostAddressLen: int,
		hostPort:       int,
		seed:           u64,
		mapSize:        int,
		playerCount:    int,
		humanMask:      int,
		hostIsPlayer:   bool,
		hostKey:        [wsserver.RELAY_TOKEN_BYTES]u8,
		matchId:        i64,
		winnerKingdom:  int,
		endTick:        i64,
		attempts:       u8,
		readyAtNs:      i64,
	}

	REST_WORKER_TASK_CAPACITY :: 16

	RestWorker :: struct {
		mutex:        sync.Mutex,
		thread:       ^thread.Thread,
		stopping:     bool,
		tasks:        [REST_WORKER_TASK_CAPACITY]RestTask,
		head:         int,
		tail:         int,
		count:        int,
		registerDone: bool,
		registerOk:   bool,
		registerId:   i64,
		registerKey:  [wsserver.RELAY_TOKEN_BYTES]u8,
		startDone:    bool,
		startOk:      bool,
		fetchDone:    bool,
		fetchOk:      bool,
		lobbyCount:   int,
		lobbies:      [REST_MAX_LOBBIES]RestLobby,
	}

	RestTaskSetText :: proc(dst: []u8, text: string) -> int {
		length := min(len(text), len(dst))
		if length > 0 do copy(dst[:length], text[:length])
		return length
	}

	RestWorkerPushLocked :: proc(worker: ^RestWorker, task: RestTask) -> bool {
		if worker.count >= REST_WORKER_TASK_CAPACITY do return false
		worker.tasks[worker.tail] = task
		worker.tail = (worker.tail+1)%REST_WORKER_TASK_CAPACITY
		worker.count += 1
		return true
	}

	RestWorkerRunTask :: proc(worker: ^RestWorker, task: ^RestTask) {
		masterUrl := string(task.masterUrl[:task.masterUrlLen])
		switch task.kind {
		case .Register:
			key: [wsserver.RELAY_TOKEN_BYTES]u8
			id, ok := RestRegisterMatch(
				masterUrl,
				RestCreateMatchBody {
					hostName     = string(task.hostName[:task.hostNameLen]),
					hostAddress  = string(task.hostAddress[:task.hostAddressLen]),
					hostPort     = task.hostPort,
					seed         = task.seed,
					mapSize      = task.mapSize,
					playerCount  = task.playerCount,
					humanMask    = task.humanMask,
					hostIsPlayer = task.hostIsPlayer,
				},
				key[:],
			)
			sync.lock(&worker.mutex)
			worker.registerDone = true
			worker.registerOk = ok
			worker.registerId = id
			worker.registerKey = key
			sync.unlock(&worker.mutex)
		case .Start:
			ok := RestStartMatch(masterUrl, task.matchId, string(task.hostKey[:]))
			sync.lock(&worker.mutex)
			worker.startDone = true
			worker.startOk = ok
			sync.unlock(&worker.mutex)
		case .Report:
			outcome := RestReportResult(
				masterUrl,
				task.matchId,
				string(task.hostKey[:]),
				task.winnerKingdom,
				task.endTick,
			)
			if outcome == .Retry && !sync.atomic_load(&worker.stopping) {
				task.attempts += 1
				delaySteps := min(i64(task.attempts), 10)
				task.readyAtNs = RestWorkerNowNs()+delaySteps*500_000_000
				sync.lock(&worker.mutex)
				_ = RestWorkerPushLocked(worker, task^)
				sync.unlock(&worker.mutex)
			}
		case .FetchLobbies:
			lobbies: [REST_MAX_LOBBIES]RestLobby
			count, ok := RestFetchOpenMatches(masterUrl, lobbies[:])
			sync.lock(&worker.mutex)
			worker.fetchDone = true
			worker.fetchOk = ok
			worker.lobbyCount = count
			worker.lobbies = lobbies
			sync.unlock(&worker.mutex)
		case .None:
		}
	}

	RestWorkerNowNs :: proc() -> i64 {
		return i64(time.to_unix_nanoseconds(time.now()))
	}

	RestWorkerThread :: proc(data: rawptr) {
		worker := cast(^RestWorker)data
		for {
			task: RestTask
			hasTask := false
			now := RestWorkerNowNs()
			stopping := sync.atomic_load(&worker.stopping)
			sync.lock(&worker.mutex)
			countOld := worker.count
			for offset in 0 ..< countOld {
				index := (worker.head+offset)%REST_WORKER_TASK_CAPACITY
				candidate := worker.tasks[index]
				if !stopping && candidate.readyAtNs > now do continue
				task = candidate
				for shift in offset ..< countOld-1 {
					dst := (worker.head+shift)%REST_WORKER_TASK_CAPACITY
					src := (worker.head+shift+1)%REST_WORKER_TASK_CAPACITY
					worker.tasks[dst] = worker.tasks[src]
				}
				worker.count -= 1
				freeSlot := (worker.head+worker.count)%REST_WORKER_TASK_CAPACITY
				worker.tasks[freeSlot] = {}
				worker.tail = freeSlot
				hasTask = true
				break
			}
			sync.unlock(&worker.mutex)
			if !hasTask {
				if stopping do break
				time.sleep(5 * time.Millisecond)
				continue
			}
			RestWorkerRunTask(worker, &task)
		}
	}

	RestWorkerInit :: proc(worker: ^RestWorker) -> bool {
		worker^ = {}
		sync.atomic_store(&worker.stopping, false)
		worker.thread = thread.create_and_start_with_data(rawptr(worker), RestWorkerThread)
		return worker.thread != nil
	}

	RestWorkerDeinit :: proc(worker: ^RestWorker) {
		if worker == nil do return
		if worker.thread != nil {
			sync.atomic_store(&worker.stopping, true)
			thread.join(worker.thread)
			thread.destroy(worker.thread)
			worker.thread = nil
		}
	}

	RestWorkerEnqueueRegister :: proc(
		worker: ^RestWorker,
		masterUrl, hostName, hostAddress: string,
		hostPort: int,
		seed: u64,
		mapSize, playerCount, humanMask: int,
		hostIsPlayer: bool,
	) -> bool {
		if worker == nil || worker.thread == nil do return false
		task := RestTask {
			kind         = .Register,
			hostPort     = hostPort,
			seed         = seed,
			mapSize      = mapSize,
			playerCount  = playerCount,
			humanMask    = humanMask,
			hostIsPlayer = hostIsPlayer,
		}
		task.masterUrlLen = RestTaskSetText(task.masterUrl[:], masterUrl)
		task.hostNameLen = RestTaskSetText(task.hostName[:], hostName)
		task.hostAddressLen = RestTaskSetText(task.hostAddress[:], hostAddress)
		sync.lock(&worker.mutex)
		worker.registerDone = false
		pushed := RestWorkerPushLocked(worker, task)
		sync.unlock(&worker.mutex)
		return pushed
	}

	RestWorkerEnqueueStart :: proc(worker: ^RestWorker, masterUrl: string, matchId: i64, hostKey: []u8) -> bool {
		if worker == nil || worker.thread == nil || matchId <= 0 do return false
		if len(hostKey) != wsserver.RELAY_TOKEN_BYTES do return false
		task := RestTask{kind = .Start, matchId = matchId}
		task.masterUrlLen = RestTaskSetText(task.masterUrl[:], masterUrl)
		RestTaskSetText(task.hostKey[:], string(hostKey))
		sync.lock(&worker.mutex)
		worker.startDone = false
		pushed := RestWorkerPushLocked(worker, task)
		sync.unlock(&worker.mutex)
		return pushed
	}

	RestWorkerTakeStart :: proc(worker: ^RestWorker) -> (ok: bool, done: bool) {
		if worker == nil do return false, false
		sync.lock(&worker.mutex)
		defer sync.unlock(&worker.mutex)
		if !worker.startDone do return false, false
		worker.startDone = false
		return worker.startOk, true
	}

	RestWorkerEnqueueReport :: proc(
		worker: ^RestWorker,
		masterUrl: string,
		matchId: i64,
		hostKey: []u8,
		winnerKingdom: int,
		endTick: i64,
	) -> bool {
		if worker == nil || worker.thread == nil || matchId <= 0 do return false
		if len(hostKey) != wsserver.RELAY_TOKEN_BYTES do return false
		task := RestTask {
			kind          = .Report,
			matchId       = matchId,
			winnerKingdom = winnerKingdom,
			endTick       = endTick,
		}
		task.masterUrlLen = RestTaskSetText(task.masterUrl[:], masterUrl)
		RestTaskSetText(task.hostKey[:], string(hostKey))
		sync.lock(&worker.mutex)
		pushed := RestWorkerPushLocked(worker, task)
		sync.unlock(&worker.mutex)
		return pushed
	}

	RestWorkerEnqueueFetchLobbies :: proc(worker: ^RestWorker, masterUrl: string) -> bool {
		if worker == nil || worker.thread == nil do return false
		task := RestTask{kind = .FetchLobbies}
		task.masterUrlLen = RestTaskSetText(task.masterUrl[:], masterUrl)
		sync.lock(&worker.mutex)
		worker.fetchDone = false
		pushed := RestWorkerPushLocked(worker, task)
		sync.unlock(&worker.mutex)
		return pushed
	}

	RestWorkerTakeRegister :: proc(worker: ^RestWorker, outId: ^i64, outKey: []u8) -> (ok: bool, done: bool) {
		if worker == nil do return false, false
		sync.lock(&worker.mutex)
		defer sync.unlock(&worker.mutex)
		if !worker.registerDone do return false, false
		worker.registerDone = false
		if outId != nil do outId^ = worker.registerId
		RestTaskSetText(outKey, string(worker.registerKey[:]))
		return worker.registerOk, true
	}

	RestWorkerTakeFetch :: proc(worker: ^RestWorker, out: []RestLobby) -> (count: int, ok: bool, done: bool) {
		if worker == nil do return 0, false, false
		sync.lock(&worker.mutex)
		defer sync.unlock(&worker.mutex)
		if !worker.fetchDone do return 0, false, false
		worker.fetchDone = false
		count = min(worker.lobbyCount, len(out))
		for index in 0 ..< count do out[index] = worker.lobbies[index]
		return count, worker.fetchOk, true
	}

	RestReportOutcome :: enum {
		Acked,
		Retry,
		Rejected,
	}

	RestReportResult :: proc(masterUrl: string, matchId: i64, hostKey: string, winnerKingdom: int, endTick: i64) -> RestReportOutcome {
		if len(masterUrl) == 0 || matchId <= 0 || len(hostKey) == 0 do return .Rejected
		payload, marshalError := json.marshal(RestResultBody{
			hostKey = hostKey,
			winnerKingdom = winnerKingdom,
			endTick = endTick,
		})
		if marshalError != nil do return .Rejected
		defer delete(payload)
		pathBuffer: [128]u8
		path := fmt.bprintf(pathBuffer[:], "/api/v1/matches/%d/result", matchId)
		responseBuffer: [256]u8
		status, _, requestOk := RestHttpRequest(
			masterUrl,
			"POST",
			path,
			string(payload),
			responseBuffer[:],
		)
		if !requestOk do return .Retry
		switch status {
		case 200:
			return .Acked
		case 403, 404, 409, 422:
			return .Rejected
		case:
			return .Retry
		}
	}
} else {
	REST_MAX_LOBBIES :: 4
	RestLobby :: struct {}
	RestWorker :: struct {}
}

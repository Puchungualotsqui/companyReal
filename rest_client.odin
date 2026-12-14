package main

import "core:encoding/json"
import "core:fmt"
import "core:net"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:time"

REST_DEFAULT_MASTER_URL :: "http://127.0.0.1:8080"
REST_DEFAULT_RELAY_URL :: "ws://127.0.0.1:7777"
REST_DEFAULT_ADVERTISE :: "127.0.0.1"
REST_HTTP_MAX_RESPONSE :: 32 * 1024
REST_MAX_LOBBIES :: 4

RestCreateMatchBody :: struct {
	hostName:    string,
	hostAddress: string,
	hostPort:    int,
	seed:        u64,
	mapSize:     int,
	playerCount: int,
	humanMask:   int,
}

RestCreateResponse :: struct {
	id:     i64,
	status: string,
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

RestResultBody :: struct {
	winnerKingdom: int,
	endTick:       i64,
}

RestResultResponse :: struct {
	ok: bool,
}

RestLobby :: struct {
	id:          i64,
	name:        [32]u8,
	nameLen:     int,
	address:     [80]u8,
	addressLen:  int,
	players:     int,
	playerCount: int,
}

RestConfigFromArgs :: proc() -> (masterUrl, relayUrl, advertiseAddress: string) {
	masterUrl = REST_DEFAULT_MASTER_URL
	relayUrl = REST_DEFAULT_RELAY_URL
	advertiseAddress = REST_DEFAULT_ADVERTISE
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
	if strings.has_prefix(url, "http://") {
		url = url[len("http://"):]
	} else if strings.has_prefix(url, "https://") {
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
		hostPort = fmt.bprintf(hostPortBuffer[:], "%s:80", authority)
	}
	socket, dialError := net.dial_tcp_from_hostname_and_port_string(hostPort)
	if dialError != nil do return 0, nil, false
	defer net.close(socket)
	_ = net.set_option(socket, .Send_Timeout, 2*time.Second)
	_ = net.set_option(socket, .Receive_Timeout, 2*time.Second)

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
	if !RestSocketSendAll(socket, requestBuffer[:position]) do return 0, nil, false

	raw: [REST_HTTP_MAX_RESPONSE]u8
	used := 0
	for used < len(raw) {
		count, err := net.recv_tcp(socket, raw[used:])
		if err == .Timeout do break
		if err != nil do break
		if count <= 0 do break
		used += count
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

RestRegisterMatch :: proc(masterUrl: string, request: RestCreateMatchBody) -> (id: i64, ok: bool) {
	if len(masterUrl) == 0 do return 0, false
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
	defer if len(parsed.status) > 0 {delete(parsed.status)}
	if json.unmarshal_string(string(body), &parsed) != nil do return 0, false
	return parsed.id, parsed.id > 0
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
		addressBuffer: [80]u8
		address := fmt.bprintf(addressBuffer[:], "%s:%d", match.hostAddress, match.hostPort)
		entry.addressLen = min(len(address), len(entry.address))
		copy(entry.address[:], address[:entry.addressLen])
		entry.players = match.joinedPlayers
		entry.playerCount = match.playerCount
	}
	return count, true
}

RestReportResult :: proc(masterUrl: string, matchId: i64, winnerKingdom: int, endTick: i64) -> bool {
	if len(masterUrl) == 0 || matchId <= 0 do return false
	payload, marshalError := json.marshal(RestResultBody{
		winnerKingdom = winnerKingdom,
		endTick = endTick,
	})
	if marshalError != nil do return false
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
	return requestOk && status == 200
}

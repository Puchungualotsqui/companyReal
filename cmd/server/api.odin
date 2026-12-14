package main

import "core:encoding/json"
import "core:net"
import "core:strconv"
import "core:sync"
import "core:time"
import http "../../odin-http"

SERVER_MAX_PLAYERS :: 4
SERVER_MAX_KINGDOMS :: 5
API_MAX_BODY_BYTES :: 64 * 1024
API_TOKEN_CHARS :: 32

ApiContext :: struct {
	active:  bool,
	res:     ^http.Response,
	matchId: i64,
}

ServerState :: struct {
	db:           Db,
	contexts:     [32]ApiContext,
	contextMutex: sync.Mutex,
}

CreateMatchResponse :: struct {
	id:      i64,
	status:  string,
	hostKey: string,
}

ListMatchesResponse :: struct {
	matches: []MatchInfo,
}

ResultRequest :: struct {
	hostKey:       string,
	winnerKingdom: int,
	endTick:       i64,
}

StartMatchRequest :: struct {
	hostKey: string,
}

StartMatchResponse :: struct {
	ok: bool,
}

ResultResponse :: struct {
	ok: bool,
}

ErrorResponse :: struct {
	error: string,
}

HealthResponse :: struct {
	status:     string,
	service:    string,
	maxPlayers: int,
}

serverState: ServerState
apiTokenSequence: u32

ApiNowSeconds :: proc() -> i64 {
	return i64(time.to_unix_nanoseconds(time.now())/1_000_000_000)
}

ApiGenerateToken :: proc(out: []u8) {
	if len(out) < API_TOKEN_CHARS do return
	sequence := sync.atomic_add(&apiTokenSequence, 1)
	seed := u64(time.to_unix_nanoseconds(time.now())) ~ u64(sequence)*0x9E3779B97F4A7C15
	seed ~= 0xD1B54A32D192ED03
	if seed == 0 do seed = 1
	alphabet := "0123456789abcdef"
	for index in 0 ..< API_TOKEN_CHARS/2 {
		seed = seed*6364136223846793005+1442695040888963407
		value := u8(seed >> 56)
		out[index*2] = alphabet[value >> 4]
		out[index*2+1] = alphabet[value & 0x0f]
	}
}

ApiContextAcquire :: proc(res: ^http.Response, matchId: i64) -> ^ApiContext {
	sync.lock(&serverState.contextMutex)
	defer sync.unlock(&serverState.contextMutex)
	for index in 0 ..< len(serverState.contexts) {
		ctx := &serverState.contexts[index]
		if ctx.active do continue
		ctx.active = true
		ctx.res = res
		ctx.matchId = matchId
		return ctx
	}
	return nil
}

ApiContextRelease :: proc(ctx: ^ApiContext) {
	sync.lock(&serverState.contextMutex)
	ctx.active = false
	ctx.res = nil
	ctx.matchId = 0
	sync.unlock(&serverState.contextMutex)
}

ApiRespondError :: proc(res: ^http.Response, status: http.Status, message: string) {
	_ = http.respond_json(res, ErrorResponse{error = message}, status)
}

ApiRespondMatchError :: proc(res: ^http.Response, err: DbMatchError) {
	switch err {
	case .None:
	case .NotFound:
		ApiRespondError(res, .Not_Found, "match not found")
	case .Full:
		ApiRespondError(res, .Conflict, "match is full")
	case .Finished:
		ApiRespondError(res, .Conflict, "match is already finished")
	case .Forbidden:
		ApiRespondError(res, .Forbidden, "invalid host key")
	case .Database:
		ApiRespondError(res, .Internal_Server_Error, "database error")
	}
}

ApiParseMatchId :: proc(req: ^http.Request) -> (matchId: i64, ok: bool) {
	if len(req.url_params) == 0 do return 0, false
	value, parsed := strconv.parse_int(req.url_params[0], 10)
	if !parsed || value <= 0 do return 0, false
	return i64(value), true
}

ApiValidateCreateMatch :: proc(request: CreateMatchRequest) -> string {
	if len(request.hostName) == 0 || len(request.hostName) > 64 {
		return "hostName must be 1..64 characters"
	}
	if len(request.hostAddress) == 0 || len(request.hostAddress) > 128 {
		return "hostAddress is required"
	}
	if request.hostPort < 1 || request.hostPort > 65535 {
		return "hostPort must be 1..65535"
	}
	if request.mapSize < 64 || request.mapSize > 4096 {
		return "mapSize is out of range"
	}
	if request.playerCount < 1 || request.playerCount > SERVER_MAX_PLAYERS {
		return "playerCount must be 1..4"
	}
	if request.humanMask < 0 || request.humanMask >= (1 << uint(SERVER_MAX_PLAYERS)) {
		return "humanMask is out of range"
	}
	return ""
}

ApiCreateMatchBody :: proc(userData: rawptr, body: http.Body, err: http.Body_Error) {
	res := cast(^http.Response)userData
	if err != nil {
		http.respond(res, http.body_error_status(err))
		return
	}
	request: CreateMatchRequest
	defer {
		if len(request.hostName) > 0 do delete(request.hostName)
		if len(request.hostAddress) > 0 do delete(request.hostAddress)
	}
	if json.unmarshal_string(body, &request) != nil {
		ApiRespondError(res, .Unprocessable_Content, "invalid JSON body")
		return
	}
	if problem := ApiValidateCreateMatch(request); len(problem) > 0 {
		ApiRespondError(res, .Unprocessable_Content, problem)
		return
	}
	hostKey: [API_TOKEN_CHARS]u8
	ApiGenerateToken(hostKey[:])
	id, ok := DbCreateMatch(&serverState.db, request, ApiNowSeconds(), string(hostKey[:]))
	if !ok {
		ApiRespondError(res, .Internal_Server_Error, "could not store match")
		return
	}
	_ = http.respond_json(
		res,
		CreateMatchResponse{id = id, status = "open", hostKey = string(hostKey[:])},
		.Created,
	)
}

ApiListMatches :: proc(req: ^http.Request, res: ^http.Response) {
	statusFilter, _ := http.query_get(req.url, "status")
	rows: [dynamic]MatchInfo
	if !DbListMatches(&serverState.db, statusFilter, &rows) {
		ApiRespondError(res, .Internal_Server_Error, "could not list matches")
		return
	}
	defer {
		for &row in rows do DbMatchInfoDestroy(&row)
		delete(rows)
	}
	_ = http.respond_json(res, ListMatchesResponse{matches = rows[:]})
}

ApiGetMatch :: proc(req: ^http.Request, res: ^http.Response) {
	matchId, ok := ApiParseMatchId(req)
	if !ok {
		ApiRespondError(res, .Bad_Request, "invalid match id")
		return
	}
	info, found := DbGetMatch(&serverState.db, matchId)
	if !found {
		ApiRespondError(res, .Not_Found, "match not found")
		return
	}
	defer DbMatchInfoDestroy(&info)
	_ = http.respond_json(res, info)
}

ApiStartMatch :: proc(req: ^http.Request, res: ^http.Response) {
	matchId, ok := ApiParseMatchId(req)
	if !ok {
		ApiRespondError(res, .Bad_Request, "invalid match id")
		return
	}
	ctx := ApiContextAcquire(res, matchId)
	if ctx == nil {
		ApiRespondError(res, .Service_Unavailable, "server is busy")
		return
	}
	http.body(req, API_MAX_BODY_BYTES, rawptr(ctx), ApiStartMatchBody)
}

ApiStartMatchBody :: proc(userData: rawptr, body: http.Body, err: http.Body_Error) {
	ctx := cast(^ApiContext)userData
	defer ApiContextRelease(ctx)
	res := ctx.res
	if err != nil {
		http.respond(res, http.body_error_status(err))
		return
	}
	request: StartMatchRequest
	defer if len(request.hostKey) > 0 {delete(request.hostKey)}
	if json.unmarshal_string(body, &request) != nil {
		ApiRespondError(res, .Unprocessable_Content, "invalid JSON body")
		return
	}
	if len(request.hostKey) != API_TOKEN_CHARS {
		ApiRespondError(res, .Unprocessable_Content, "hostKey must be 32 characters")
		return
	}
	dbErr := DbStartMatch(&serverState.db, ctx.matchId, request.hostKey)
	if dbErr != .None {
		ApiRespondMatchError(res, dbErr)
		return
	}
	_ = http.respond_json(res, StartMatchResponse{ok = true})
}

ApiFinishMatch :: proc(req: ^http.Request, res: ^http.Response) {
	matchId, ok := ApiParseMatchId(req)
	if !ok {
		ApiRespondError(res, .Bad_Request, "invalid match id")
		return
	}
	ctx := ApiContextAcquire(res, matchId)
	if ctx == nil {
		ApiRespondError(res, .Service_Unavailable, "server is busy")
		return
	}
	http.body(req, API_MAX_BODY_BYTES, rawptr(ctx), ApiFinishMatchBody)
}

ApiFinishMatchBody :: proc(userData: rawptr, body: http.Body, err: http.Body_Error) {
	ctx := cast(^ApiContext)userData
	defer ApiContextRelease(ctx)
	res := ctx.res
	if err != nil {
		http.respond(res, http.body_error_status(err))
		return
	}
	request: ResultRequest
	defer if len(request.hostKey) > 0 {delete(request.hostKey)}
	if json.unmarshal_string(body, &request) != nil {
		ApiRespondError(res, .Unprocessable_Content, "invalid JSON body")
		return
	}
	if len(request.hostKey) != API_TOKEN_CHARS {
		ApiRespondError(res, .Unprocessable_Content, "hostKey must be 32 characters")
		return
	}
	if request.winnerKingdom < -1 || request.winnerKingdom > SERVER_MAX_KINGDOMS-1 {
		ApiRespondError(res, .Unprocessable_Content, "winnerKingdom is out of range")
		return
	}
	if request.endTick < 0 {
		ApiRespondError(res, .Unprocessable_Content, "endTick must not be negative")
		return
	}
	dbErr := DbFinishMatch(
		&serverState.db,
		ctx.matchId,
		request.hostKey,
		request.winnerKingdom,
		request.endTick,
	)
	if dbErr != .None {
		ApiRespondMatchError(res, dbErr)
		return
	}
	_ = http.respond_json(res, ResultResponse{ok = true})
}

ApiHealth :: proc(_: ^http.Request, res: ^http.Response) {
	_ = http.respond_json(
		res,
		HealthResponse{
			status = "ok",
			service = "compania-real-server",
			maxPlayers = SERVER_MAX_PLAYERS,
		},
	)
}

ApiSetupRoutes :: proc(router: ^http.Router) {
	http.route_get(router, "/", http.handler(ApiHealth))
	http.route_get(router, "/health", http.handler(ApiHealth))
	http.route_get(router, "/api/v1/matches", http.handler(ApiListMatches))
	http.route_post(
		router,
		"/api/v1/matches",
		http.handler(proc(req: ^http.Request, res: ^http.Response) {
			http.body(req, API_MAX_BODY_BYTES, rawptr(res), ApiCreateMatchBody)
		}),
	)
	http.route_get(router, "/api/v1/matches/(%d+)", http.handler(ApiGetMatch))
	http.route_post(router, "/api/v1/matches/(%d+)/start", http.handler(ApiStartMatch))
	http.route_post(router, "/api/v1/matches/(%d+)/result", http.handler(ApiFinishMatch))
	http.route_all(
		router,
		"(.*)",
		http.handler(proc(_: ^http.Request, res: ^http.Response) {
			ApiRespondError(res, .Not_Found, "unknown endpoint")
		}),
	)
}

ApiEndpointFromPort :: proc(port: int) -> net.Endpoint {
	return net.Endpoint{address = net.IP4_Any, port = port}
}

package main

import "core:c"
import "core:strings"
import "core:sync"
import sqlite3 "../../odin-sqlite3"

Db :: struct {
	conn:  ^sqlite3.Connection,
	mutex: sync.Mutex,
}

CreateMatchRequest :: struct {
	hostName:    string,
	hostAddress: string,
	hostPort:    int,
	seed:        u64,
	mapSize:     int,
	playerCount: int,
	humanMask:   int,
}

MatchInfo :: struct {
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
	createdAt:     i64,
	winnerKingdom: int,
	endTick:       i64,
}

MatchJoinResult :: struct {
	kingdom:     int,
	hostAddress: string,
	hostPort:    int,
	seed:        u64,
	mapSize:     int,
}

DbMatchError :: enum {
	None,
	NotFound,
	Full,
	Finished,
	Database,
}

DB_MATCH_COLUMNS :: "id, host_name, host_address, host_port, seed, map_size, player_count, human_mask, status, joined_players, created_at, winner_kingdom, end_tick"

DbOpen :: proc(db: ^Db, path: string) -> bool {
	if db == nil do return false
	db^ = {}
	cpath := strings.clone_to_cstring(path, context.allocator)
	defer delete(cpath)
	if sqlite3.open(cpath, &db.conn) != .Ok {
		db.conn = nil
		return false
	}
	_ = sqlite3.busy_timeout(db.conn, 2000)
	if !DbExecSql(db, "PRAGMA journal_mode = WAL;") {
		DbClose(db)
		return false
	}
	if !DbExecSql(db, "PRAGMA foreign_keys = ON;") {
		DbClose(db)
		return false
	}
	schema := `
CREATE TABLE IF NOT EXISTS matches (
	id INTEGER PRIMARY KEY AUTOINCREMENT,
	host_name TEXT NOT NULL,
	host_address TEXT NOT NULL,
	host_port INTEGER NOT NULL,
	seed INTEGER NOT NULL,
	map_size INTEGER NOT NULL,
	player_count INTEGER NOT NULL,
	human_mask INTEGER NOT NULL,
	status TEXT NOT NULL,
	joined_players INTEGER NOT NULL,
	created_at INTEGER NOT NULL,
	winner_kingdom INTEGER NOT NULL DEFAULT -1,
	end_tick INTEGER NOT NULL DEFAULT 0
);
CREATE TABLE IF NOT EXISTS match_players (
	match_id INTEGER NOT NULL,
	kingdom INTEGER NOT NULL,
	name TEXT NOT NULL,
	PRIMARY KEY (match_id, kingdom)
);
`
	if !DbExecSql(db, schema) {
		DbClose(db)
		return false
	}
	return true
}

DbClose :: proc(db: ^Db) {
	if db == nil || db.conn == nil do return
	_ = sqlite3.close(db.conn)
	db.conn = nil
}

DbExecSql :: proc(db: ^Db, sql: string) -> bool {
	if db == nil || db.conn == nil do return false
	cstr := strings.clone_to_cstring(sql, context.allocator)
	defer delete(cstr)
	return sqlite3.exec(db.conn, cstr, nil, nil, nil) == .Ok
}

DbPrepareLocked :: proc(db: ^Db, sql: string) -> ^sqlite3.Statement {
	cstr := strings.clone_to_cstring(sql, context.allocator)
	defer delete(cstr)
	stmt: ^sqlite3.Statement
	if sqlite3.prepare_v2(db.conn, cstr, c.int(len(sql)), &stmt, nil) != .Ok {
		return nil
	}
	return stmt
}

DbBindText :: proc(stmt: ^sqlite3.Statement, index: int, value: string) -> bool {
	cstr := strings.clone_to_cstring(value, context.allocator)
	defer delete(cstr)
	return sqlite3.bind_text(
		stmt,
		c.int(index),
		cstr,
		c.int(len(value)),
		sqlite3.Destructor{behaviour = .Transient},
	) == .Ok
}

DbBindInt :: proc(stmt: ^sqlite3.Statement, index, value: int) -> bool {
	return sqlite3.bind_int(stmt, c.int(index), c.int(value)) == .Ok
}

DbBindInt64 :: proc(stmt: ^sqlite3.Statement, index: int, value: i64) -> bool {
	return sqlite3.bind_int64(stmt, c.int(index), c.int64_t(value)) == .Ok
}

DbColumnTextClone :: proc(stmt: ^sqlite3.Statement, index: int) -> string {
	text := sqlite3.column_text(stmt, c.int(index))
	if text == nil do return ""
	return strings.clone_from_cstring(text)
}

DbReadMatchRow :: proc(stmt: ^sqlite3.Statement) -> MatchInfo {
	return MatchInfo{
		id = i64(sqlite3.column_int64(stmt, 0)),
		hostName = DbColumnTextClone(stmt, 1),
		hostAddress = DbColumnTextClone(stmt, 2),
		hostPort = int(sqlite3.column_int(stmt, 3)),
		seed = u64(sqlite3.column_int64(stmt, 4)),
		mapSize = int(sqlite3.column_int(stmt, 5)),
		playerCount = int(sqlite3.column_int(stmt, 6)),
		humanMask = int(sqlite3.column_int(stmt, 7)),
		status = DbColumnTextClone(stmt, 8),
		joinedPlayers = int(sqlite3.column_int(stmt, 9)),
		createdAt = i64(sqlite3.column_int64(stmt, 10)),
		winnerKingdom = int(sqlite3.column_int(stmt, 11)),
		endTick = i64(sqlite3.column_int64(stmt, 12)),
	}
}

DbMatchInfoDestroy :: proc(info: ^MatchInfo) {
	delete(info.hostName)
	delete(info.hostAddress)
	delete(info.status)
	info^ = {}
}

DbMatchJoinDestroy :: proc(result: ^MatchJoinResult) {
	delete(result.hostAddress)
	result^ = {}
}

DbCreateMatch :: proc(db: ^Db, request: CreateMatchRequest, now: i64) -> (id: i64, ok: bool) {
	sync.lock(&db.mutex)
	defer sync.unlock(&db.mutex)
	stmt := DbPrepareLocked(
		db,
		"INSERT INTO matches (host_name, host_address, host_port, seed, map_size, player_count, human_mask, status, joined_players, created_at, winner_kingdom, end_tick) VALUES (?, ?, ?, ?, ?, ?, ?, 'open', 1, ?, -1, 0);",
	)
	if stmt == nil do return 0, false
	defer sqlite3.finalize(stmt)
	bound := DbBindText(stmt, 1, request.hostName) &&
		DbBindText(stmt, 2, request.hostAddress) &&
		DbBindInt(stmt, 3, request.hostPort) &&
		DbBindInt64(stmt, 4, i64(request.seed)) &&
		DbBindInt(stmt, 5, request.mapSize) &&
		DbBindInt(stmt, 6, request.playerCount) &&
		DbBindInt(stmt, 7, request.humanMask) &&
		DbBindInt64(stmt, 8, now)
	if !bound do return 0, false
	if sqlite3.step(stmt) != .Done do return 0, false

	rowQuery := DbPrepareLocked(db, "SELECT last_insert_rowid();")
	if rowQuery == nil do return 0, false
	if sqlite3.step(rowQuery) == .Row {
		id = i64(sqlite3.column_int64(rowQuery, 0))
	} else {
		_ = sqlite3.finalize(rowQuery)
		return 0, false
	}
	_ = sqlite3.finalize(rowQuery)

	hostRow := DbPrepareLocked(
		db,
		"INSERT INTO match_players (match_id, kingdom, name) VALUES (?, 0, ?);",
	)
	if hostRow == nil do return 0, false
	defer sqlite3.finalize(hostRow)
	if !DbBindInt64(hostRow, 1, id) || !DbBindText(hostRow, 2, request.hostName) do return 0, false
	if sqlite3.step(hostRow) != .Done do return 0, false
	return id, true
}

DbListMatches :: proc(db: ^Db, statusFilter: string, out: ^[dynamic]MatchInfo) -> bool {
	sync.lock(&db.mutex)
	defer sync.unlock(&db.mutex)
	out^ = make([dynamic]MatchInfo, 0, 16)
	sql := "SELECT " + DB_MATCH_COLUMNS + " FROM matches ORDER BY id DESC LIMIT 100;"
	if len(statusFilter) > 0 {
		sql = "SELECT " + DB_MATCH_COLUMNS + " FROM matches WHERE status = ? ORDER BY id DESC LIMIT 100;"
	}
	stmt := DbPrepareLocked(db, sql)
	if stmt == nil {
		delete(out^)
		out^ = {}
		return false
	}
	defer sqlite3.finalize(stmt)
	if len(statusFilter) > 0 {
		if !DbBindText(stmt, 1, statusFilter) {
			delete(out^)
			out^ = {}
			return false
		}
	}
	for sqlite3.step(stmt) == .Row {
		append(&out^, DbReadMatchRow(stmt))
	}
	return true
}

DbGetMatch :: proc(db: ^Db, id: i64) -> (info: MatchInfo, found: bool) {
	sync.lock(&db.mutex)
	defer sync.unlock(&db.mutex)
	stmt := DbPrepareLocked(db, "SELECT "+DB_MATCH_COLUMNS+" FROM matches WHERE id = ?;")
	if stmt == nil do return {}, false
	defer sqlite3.finalize(stmt)
	if !DbBindInt64(stmt, 1, id) do return {}, false
	if sqlite3.step(stmt) != .Row do return {}, false
	return DbReadMatchRow(stmt), true
}

DbJoinMatch :: proc(db: ^Db, matchId: i64, name: string) -> (result: MatchJoinResult, err: DbMatchError) {
	sync.lock(&db.mutex)
	defer sync.unlock(&db.mutex)
	stmt := DbPrepareLocked(
		db,
		"SELECT status, player_count, joined_players, host_address, host_port, seed, map_size FROM matches WHERE id = ?;",
	)
	if stmt == nil do return {}, .Database
	if !DbBindInt64(stmt, 1, matchId) {
		_ = sqlite3.finalize(stmt)
		return {}, .Database
	}
	if sqlite3.step(stmt) != .Row {
		_ = sqlite3.finalize(stmt)
		return {}, .NotFound
	}
	status := DbColumnTextClone(stmt, 0)
	playerCount := int(sqlite3.column_int(stmt, 1))
	joinedPlayers := int(sqlite3.column_int(stmt, 2))
	hostAddress := DbColumnTextClone(stmt, 3)
	hostPort := int(sqlite3.column_int(stmt, 4))
	seed := u64(sqlite3.column_int64(stmt, 5))
	mapSize := int(sqlite3.column_int(stmt, 6))
	_ = sqlite3.finalize(stmt)

	if status == "finished" {
		delete(status)
		delete(hostAddress)
		return {}, .Finished
	}
	delete(status)
	if joinedPlayers >= playerCount {
		delete(hostAddress)
		return {}, .Full
	}
	kingdom := joinedPlayers

	insert := DbPrepareLocked(
		db,
		"INSERT INTO match_players (match_id, kingdom, name) VALUES (?, ?, ?);",
	)
	if insert == nil {
		delete(hostAddress)
		return {}, .Database
	}
	bound := DbBindInt64(insert, 1, matchId) &&
		DbBindInt(insert, 2, kingdom) &&
		DbBindText(insert, 3, name)
	inserted := bound && sqlite3.step(insert) == .Done
	_ = sqlite3.finalize(insert)
	if !inserted {
		delete(hostAddress)
		return {}, .Database
	}

	update := DbPrepareLocked(
		db,
		"UPDATE matches SET joined_players = joined_players + 1, status = CASE WHEN joined_players + 1 >= player_count THEN 'full' ELSE status END WHERE id = ?;",
	)
	if update == nil || !DbBindInt64(update, 1, matchId) || sqlite3.step(update) != .Done {
		if update != nil do _ = sqlite3.finalize(update)
		delete(hostAddress)
		return {}, .Database
	}
	_ = sqlite3.finalize(update)

	result = MatchJoinResult{
		kingdom = kingdom,
		hostAddress = hostAddress,
		hostPort = hostPort,
		seed = seed,
		mapSize = mapSize,
	}
	return result, .None
}

DbFinishMatch :: proc(db: ^Db, matchId: i64, winnerKingdom: int, endTick: i64) -> DbMatchError {
	sync.lock(&db.mutex)
	defer sync.unlock(&db.mutex)
	stmt := DbPrepareLocked(
		db,
		"UPDATE matches SET status = 'finished', winner_kingdom = ?, end_tick = ? WHERE id = ? AND status != 'finished';",
	)
	if stmt == nil do return .Database
	bound := DbBindInt(stmt, 1, winnerKingdom) &&
		DbBindInt64(stmt, 2, endTick) &&
		DbBindInt64(stmt, 3, matchId)
	if !bound || sqlite3.step(stmt) != .Done {
		_ = sqlite3.finalize(stmt)
		return .Database
	}
	_ = sqlite3.finalize(stmt)
	if sqlite3.changes(db.conn) > 0 do return .None

	exists := DbPrepareLocked(db, "SELECT 1 FROM matches WHERE id = ?;")
	if exists == nil do return .Database
	defer sqlite3.finalize(exists)
	if !DbBindInt64(exists, 1, matchId) do return .Database
	if sqlite3.step(exists) == .Row do return .Finished
	return .NotFound
}

package main

import "core:c"
import "core:fmt"
import "core:strings"
import "core:sync"
import sqlite3 "../../odin-sqlite3"

MATCH_STALE_SECONDS :: i64(6 * 60 * 60)
MATCH_PLAYING_STALE_SECONDS :: i64(7 * 24 * 60 * 60)

DB_SCHEMA_VERSION :: 1

DB_MIGRATIONS := [DB_SCHEMA_VERSION]string {
	`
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
CREATE TABLE IF NOT EXISTS match_keys (
	match_id INTEGER PRIMARY KEY,
	host_key TEXT NOT NULL
);
`,
}

Db :: struct {
	conn:  ^sqlite3.Connection,
	mutex: sync.Mutex,
}

CreateMatchRequest :: struct {
	hostName:     string,
	hostAddress:  string,
	hostPort:     int,
	seed:         u64,
	mapSize:      int,
	playerCount:  int,
	humanMask:    int,
	hostIsPlayer: bool,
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

DbMatchError :: enum {
	None,
	NotFound,
	Full,
	Finished,
	Forbidden,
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
	version, versionOk := DbReadUserVersion(db)
	if !versionOk || version > DB_SCHEMA_VERSION {
		DbClose(db)
		return false
	}
	for index := version; index < DB_SCHEMA_VERSION; index += 1 {
		if !DbApplyMigration(db, index+1, DB_MIGRATIONS[index]) {
			DbClose(db)
			return false
		}
	}
	return true
}

DbReadUserVersion :: proc(db: ^Db) -> (version: int, ok: bool) {
	stmt := DbPrepareLocked(db, "PRAGMA user_version;")
	if stmt == nil do return 0, false
	defer sqlite3.finalize(stmt)
	if sqlite3.step(stmt) != .Row do return 0, false
	return int(sqlite3.column_int(stmt, 0)), true
}

DbApplyMigration :: proc(db: ^Db, version: int, sql: string) -> bool {
	if !DbExecSql(db, "BEGIN IMMEDIATE;") do return false
	applied := DbExecSql(db, sql)
	if applied {
		versionSql: [64]u8
		text := fmt.bprintf(versionSql[:], "PRAGMA user_version = %d;", version)
		applied = DbExecSql(db, text)
	}
	if !applied {
		_ = DbExecSql(db, "ROLLBACK;")
		return false
	}
	if !DbExecSql(db, "COMMIT;") {
		_ = DbExecSql(db, "ROLLBACK;")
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

DbValidateHostKeyLocked :: proc(db: ^Db, matchId: i64, hostKey: string) -> bool {
	stmt := DbPrepareLocked(db, "SELECT 1 FROM match_keys WHERE match_id = ? AND host_key = ?;")
	if stmt == nil do return false
	defer sqlite3.finalize(stmt)
	if !DbBindInt64(stmt, 1, matchId) || !DbBindText(stmt, 2, hostKey) do return false
	return sqlite3.step(stmt) == .Row
}

DbValidateHostKey :: proc(db: ^Db, matchId: i64, hostKey: string) -> bool {
	sync.lock(&db.mutex)
	defer sync.unlock(&db.mutex)
	return DbValidateHostKeyLocked(db, matchId, hostKey)
}

DbMatchStarted :: proc(db: ^Db, matchId: i64) -> bool {
	sync.lock(&db.mutex)
	defer sync.unlock(&db.mutex)
	stmt := DbPrepareLocked(db, "SELECT 1 FROM matches WHERE id = ? AND status = 'playing';")
	if stmt == nil do return false
	defer sqlite3.finalize(stmt)
	if !DbBindInt64(stmt, 1, matchId) do return false
	return sqlite3.step(stmt) == .Row
}

DbSetHostKey :: proc(db: ^Db, matchId: i64, hostKey: string) {
	sync.lock(&db.mutex)
	defer sync.unlock(&db.mutex)
	stmt := DbPrepareLocked(
		db,
		"INSERT OR REPLACE INTO match_keys (match_id, host_key) VALUES (?, ?);",
	)
	if stmt == nil do return
	defer sqlite3.finalize(stmt)
	if !DbBindInt64(stmt, 1, matchId) || !DbBindText(stmt, 2, hostKey) do return
	_ = sqlite3.step(stmt)
}

DbMatchActive :: proc(db: ^Db, matchId: i64) -> bool {
	sync.lock(&db.mutex)
	defer sync.unlock(&db.mutex)
	stmt := DbPrepareLocked(
		db,
		"SELECT 1 FROM matches WHERE id = ? AND status IN ('open', 'full');",
	)
	if stmt == nil do return false
	defer sqlite3.finalize(stmt)
	if !DbBindInt64(stmt, 1, matchId) do return false
	return sqlite3.step(stmt) == .Row
}

DbCreateMatch :: proc(db: ^Db, request: CreateMatchRequest, now: i64, hostKey: string) -> (id: i64, ok: bool) {
	sync.lock(&db.mutex)
	defer sync.unlock(&db.mutex)
	if !DbExecSql(db, "BEGIN IMMEDIATE;") do return 0, false
	committed := false
	defer {
		if !committed do _ = DbExecSql(db, "ROLLBACK;")
	}
	joined := 0
	if request.hostIsPlayer do joined = 1
	stmt := DbPrepareLocked(
		db,
		"INSERT INTO matches (host_name, host_address, host_port, seed, map_size, player_count, human_mask, status, joined_players, created_at, winner_kingdom, end_tick) VALUES (?, ?, ?, ?, ?, ?, ?, 'open', ?, ?, -1, 0);",
	)
	if stmt == nil do return 0, false
	bound := DbBindText(stmt, 1, request.hostName) &&
		DbBindText(stmt, 2, request.hostAddress) &&
		DbBindInt(stmt, 3, request.hostPort) &&
		DbBindInt64(stmt, 4, i64(request.seed)) &&
		DbBindInt(stmt, 5, request.mapSize) &&
		DbBindInt(stmt, 6, request.playerCount) &&
		DbBindInt(stmt, 7, request.humanMask) &&
		DbBindInt(stmt, 8, joined) &&
		DbBindInt64(stmt, 9, now)
	if !bound {
		_ = sqlite3.finalize(stmt)
		return 0, false
	}
	insertResult := sqlite3.step(stmt)
	_ = sqlite3.finalize(stmt)
	if insertResult != .Done do return 0, false

	rowQuery := DbPrepareLocked(db, "SELECT last_insert_rowid();")
	if rowQuery == nil do return 0, false
	if sqlite3.step(rowQuery) == .Row {
		id = i64(sqlite3.column_int64(rowQuery, 0))
	} else {
		_ = sqlite3.finalize(rowQuery)
		return 0, false
	}
	_ = sqlite3.finalize(rowQuery)

	keyStmt := DbPrepareLocked(
		db,
		"INSERT INTO match_keys (match_id, host_key) VALUES (?, ?);",
	)
	if keyStmt == nil do return 0, false
	if !DbBindInt64(keyStmt, 1, id) || !DbBindText(keyStmt, 2, hostKey) {
		_ = sqlite3.finalize(keyStmt)
		return 0, false
	}
	keyResult := sqlite3.step(keyStmt)
	_ = sqlite3.finalize(keyStmt)
	if keyResult != .Done do return 0, false
	if !DbExecSql(db, "COMMIT;") do return 0, false
	committed = true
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

DbReserveClientSlot :: proc(db: ^Db, matchId: i64) -> DbMatchError {
	sync.lock(&db.mutex)
	defer sync.unlock(&db.mutex)
	stmt := DbPrepareLocked(
		db,
		"SELECT status, player_count, joined_players FROM matches WHERE id = ?;",
	)
	if stmt == nil do return .Database
	if !DbBindInt64(stmt, 1, matchId) {
		_ = sqlite3.finalize(stmt)
		return .Database
	}
	if sqlite3.step(stmt) != .Row {
		_ = sqlite3.finalize(stmt)
		return .NotFound
	}
	status := DbColumnTextClone(stmt, 0)
	playerCount := int(sqlite3.column_int(stmt, 1))
	joinedPlayers := int(sqlite3.column_int(stmt, 2))
	_ = sqlite3.finalize(stmt)
	active := status == "open" || status == "full"
	delete(status)
	if !active do return .Finished
	if joinedPlayers >= playerCount do return .Full

	update := DbPrepareLocked(
		db,
		"UPDATE matches SET joined_players = joined_players + 1, status = CASE WHEN joined_players + 1 >= player_count THEN 'full' ELSE status END WHERE id = ?;",
	)
	if update == nil || !DbBindInt64(update, 1, matchId) || sqlite3.step(update) != .Done {
		if update != nil do _ = sqlite3.finalize(update)
		return .Database
	}
	_ = sqlite3.finalize(update)
	return .None
}

DbReleaseClientSlot :: proc(db: ^Db, matchId: i64) {
	sync.lock(&db.mutex)
	defer sync.unlock(&db.mutex)
	stmt := DbPrepareLocked(
		db,
		"UPDATE matches SET joined_players = CASE WHEN joined_players > 0 THEN joined_players - 1 ELSE 0 END, status = CASE WHEN status IN ('open', 'full') AND joined_players - 1 < player_count THEN 'open' ELSE status END WHERE id = ? AND status IN ('open', 'full');",
	)
	if stmt == nil do return
	defer sqlite3.finalize(stmt)
	if !DbBindInt64(stmt, 1, matchId) do return
	_ = sqlite3.step(stmt)
}

DbStartMatch :: proc(db: ^Db, matchId: i64, hostKey: string) -> DbMatchError {
	sync.lock(&db.mutex)
	defer sync.unlock(&db.mutex)
	stmt := DbPrepareLocked(db, "SELECT status FROM matches WHERE id = ?;")
	if stmt == nil do return .Database
	if !DbBindInt64(stmt, 1, matchId) {
		_ = sqlite3.finalize(stmt)
		return .Database
	}
	if sqlite3.step(stmt) != .Row {
		_ = sqlite3.finalize(stmt)
		return .NotFound
	}
	status := DbColumnTextClone(stmt, 0)
	_ = sqlite3.finalize(stmt)
	defer delete(status)
	if !DbValidateHostKeyLocked(db, matchId, hostKey) do return .Forbidden
	if status == "playing" do return .None
	if status != "open" && status != "full" do return .Finished

	update := DbPrepareLocked(db, "UPDATE matches SET status = 'playing' WHERE id = ?;")
	if update == nil || !DbBindInt64(update, 1, matchId) || sqlite3.step(update) != .Done {
		if update != nil do _ = sqlite3.finalize(update)
		return .Database
	}
	_ = sqlite3.finalize(update)
	return .None
}

DbFinishMatch :: proc(db: ^Db, matchId: i64, hostKey: string, winnerKingdom: int, endTick: i64) -> DbMatchError {
	sync.lock(&db.mutex)
	defer sync.unlock(&db.mutex)
	stmt := DbPrepareLocked(db, "SELECT status FROM matches WHERE id = ?;")
	if stmt == nil do return .Database
	if !DbBindInt64(stmt, 1, matchId) {
		_ = sqlite3.finalize(stmt)
		return .Database
	}
	if sqlite3.step(stmt) != .Row {
		_ = sqlite3.finalize(stmt)
		return .NotFound
	}
	status := DbColumnTextClone(stmt, 0)
	_ = sqlite3.finalize(stmt)
	defer delete(status)
	if !DbValidateHostKeyLocked(db, matchId, hostKey) do return .Forbidden
	if status == "finished" || status == "expired" do return .Finished

	update := DbPrepareLocked(
		db,
		"UPDATE matches SET status = 'finished', winner_kingdom = ?, end_tick = ? WHERE id = ?;",
	)
	if update == nil ||
		!DbBindInt(update, 1, winnerKingdom) ||
		!DbBindInt64(update, 2, endTick) ||
		!DbBindInt64(update, 3, matchId) ||
		sqlite3.step(update) != .Done {
		if update != nil do _ = sqlite3.finalize(update)
		return .Database
	}
	_ = sqlite3.finalize(update)
	return .None
}

DbAbortMatch :: proc(db: ^Db, matchId: i64) {
	sync.lock(&db.mutex)
	defer sync.unlock(&db.mutex)
	stmt := DbPrepareLocked(
		db,
		"UPDATE matches SET status = 'finished', winner_kingdom = -1, end_tick = 0 WHERE id = ? AND status != 'finished';",
	)
	if stmt == nil do return
	defer sqlite3.finalize(stmt)
	if !DbBindInt64(stmt, 1, matchId) do return
	_ = sqlite3.step(stmt)
}

DbExpireOrphanedPlaying :: proc(db: ^Db) {
	sync.lock(&db.mutex)
	defer sync.unlock(&db.mutex)
	stmt := DbPrepareLocked(db, "UPDATE matches SET status = 'expired' WHERE status = 'playing';")
	if stmt != nil {
		defer sqlite3.finalize(stmt)
		_ = sqlite3.step(stmt)
	}
	cleanup := DbPrepareLocked(
		db,
		"DELETE FROM match_keys WHERE match_id IN (SELECT id FROM matches WHERE status = 'expired');",
	)
	if cleanup != nil {
		defer sqlite3.finalize(cleanup)
		_ = sqlite3.step(cleanup)
	}
}

DbExpireStaleMatches :: proc(db: ^Db, now: i64) {
	sync.lock(&db.mutex)
	defer sync.unlock(&db.mutex)
	stmt := DbPrepareLocked(
		db,
		"UPDATE matches SET status = 'expired' WHERE (status IN ('open', 'full') AND created_at < ?) OR (status = 'playing' AND created_at < ?);",
	)
	if stmt != nil {
		defer sqlite3.finalize(stmt)
		if DbBindInt64(stmt, 1, now-MATCH_STALE_SECONDS) &&
			DbBindInt64(stmt, 2, now-MATCH_PLAYING_STALE_SECONDS) {
			_ = sqlite3.step(stmt)
		}
	}
	cleanup := DbPrepareLocked(
		db,
		"DELETE FROM match_keys WHERE match_id IN (SELECT id FROM matches WHERE status = 'expired');",
	)
	if cleanup != nil {
		defer sqlite3.finalize(cleanup)
		_ = sqlite3.step(cleanup)
	}
}

package main

import "core:fmt"
import "core:sync"
import wsserver "../../wsServer"

ServerMetrics :: struct {
	connectionsRejectedPerIP:   u64,
	connectionsRejectedBackoff: u64,
	helloUnauthorized:          u64,
	helloRateLimited:           u64,
	helloBackoffTriggered:      u64,
	roomsCreated:               u64,
	roomsClosed:                u64,
	hostPromotions:             u64,
	kicks:                      u64,
	rateLimitRejects:           u64,
	matchesCreated:             u64,
	matchesStarted:             u64,
	matchesFinished:            u64,
}

ServerMetricsSnapshot :: struct {
	connectionsActive:         int,
	connectionsAccepted:       u64,
	connectionsRejected:       u64,
	connectionsRejectedPerIP:  u64,
	connectionsRejectedBackoff: u64,
	helloUnauthorized:         u64,
	helloRateLimited:          u64,
	helloBackoffTriggered:     u64,
	roomsActive:               int,
	roomsCreated:              u64,
	roomsClosed:               u64,
	hostPromotions:            u64,
	kicks:                     u64,
	rateLimitRejects:          u64,
	matchesCreated:            u64,
	matchesStarted:            u64,
	matchesFinished:           u64,
}

// Key=value structured line for ops log collectors.
ServerLogEvent :: proc(event: string, matchId: i64, detail: string) {
	fmt.eprintfln("ts=%d event=%s matchId=%d detail=%s", ApiNowSeconds(), event, matchId, detail)
}

RelayErrorCodeName :: proc(code: wsserver.RelayErrorCode) -> string {
	switch code {
	case .None:
		return "none"
	case .BadMessage:
		return "bad_message"
	case .Version:
		return "version"
	case .BadMatch:
		return "bad_match"
	case .RoomFull:
		return "room_full"
	case .HostAlreadyConnected:
		return "host_already_connected"
	case .ServerUnavailable:
		return "server_unavailable"
	case .NoHost:
		return "no_host"
	}
	return "unknown"
}

DbMatchErrorName :: proc(err: DbMatchError) -> string {
	switch err {
	case .None:
		return "none"
	case .NotFound:
		return "not_found"
	case .Full:
		return "full"
	case .Finished:
		return "finished"
	case .Forbidden:
		return "forbidden"
	case .Database:
		return "database"
	}
	return "unknown"
}

ServerMetricsSnapshotNow :: proc() -> ServerMetricsSnapshot {
	counts := wsserver.ServerGetCounts(&relayState.server)
	sync.lock(&relayState.mutex)
	rooms := len(relayState.rooms)
	sync.unlock(&relayState.mutex)
	metrics := &serverState.metrics
	return ServerMetricsSnapshot {
		connectionsActive = counts.connections,
		connectionsAccepted = counts.accepted,
		connectionsRejected = counts.rejected,
		connectionsRejectedPerIP = sync.atomic_load(&metrics.connectionsRejectedPerIP),
		connectionsRejectedBackoff = sync.atomic_load(&metrics.connectionsRejectedBackoff),
		helloUnauthorized = sync.atomic_load(&metrics.helloUnauthorized),
		helloRateLimited = sync.atomic_load(&metrics.helloRateLimited),
		helloBackoffTriggered = sync.atomic_load(&metrics.helloBackoffTriggered),
		roomsActive = rooms,
		roomsCreated = sync.atomic_load(&metrics.roomsCreated),
		roomsClosed = sync.atomic_load(&metrics.roomsClosed),
		hostPromotions = sync.atomic_load(&metrics.hostPromotions),
		kicks = sync.atomic_load(&metrics.kicks),
		rateLimitRejects = sync.atomic_load(&metrics.rateLimitRejects),
		matchesCreated = sync.atomic_load(&metrics.matchesCreated),
		matchesStarted = sync.atomic_load(&metrics.matchesStarted),
		matchesFinished = sync.atomic_load(&metrics.matchesFinished),
	}
}

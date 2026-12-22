package main

import rl "vendor:raylib"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"

import steam "odin-steamworks/steamworks"

// Compile-time switch. Steam integration is enabled by default; opt out with -define:STEAM=false.
STEAM :: #config(STEAM, true)

STEAM_FRIENDS_CAPACITY :: 32
STEAM_FRIEND_NAME_MAX :: 32
STEAM_FRIENDS_REFRESH_SECONDS :: 2.0
STEAM_AVATAR_CACHE_CAPACITY :: 16
STEAM_CONNECT_MAX :: 256
STEAM_RELAY_URL_MAX :: 200
STEAM_LOBBY_FRIEND_ROWS :: 5
STEAM_LOBBY_EXTRA_HEIGHT :: 160
STEAM_ACHIEVEMENT_NAME_MAX :: 64
STEAM_CONNECT_PREFIX :: "compania-real:join:"
STEAM_RICH_PRESENCE_CONNECT :: "connect"

SteamFriendStatus :: enum u8 {
	Online,
	Away,
	Busy,
	Snooze,
	LookingToTrade,
	LookingToPlay,
	InGame,
}

SteamFriend :: struct {
	steamId: u64,
	name:    [STEAM_FRIEND_NAME_MAX]u8,
	status:  SteamFriendStatus,
}

SteamFriendStatusLabel :: proc(status: SteamFriendStatus) -> cstring {
	switch status {
	case .Online:
		return "ONLINE"
	case .Away:
		return "AWAY"
	case .Busy:
		return "BUSY"
	case .Snooze:
		return "SNOOZE"
	case .LookingToTrade:
		return "TRADING"
	case .LookingToPlay:
		return "LOOKING TO PLAY"
	case .InGame:
		return "IN GAME"
	}
	return ""
}

when STEAM {
	SteamAvatarEntry :: struct {
		steamId: u64,
		texture: rl.Texture2D,
	}

	SteamState :: struct {
		ready:            bool,
		pipe:             steam.HSteamPipe,
		steamId:          u64,
		personaName:      [STEAM_FRIEND_NAME_MAX]u8,
		personaNameLen:   int,
		friends:          [STEAM_FRIENDS_CAPACITY]SteamFriend,
		friendCount:      int,
		friendsRefreshAt: f64,
		avatars:          [STEAM_AVATAR_CACHE_CAPACITY]SteamAvatarEntry,
		avatarCursor:     int,
		connect:          [STEAM_CONNECT_MAX]u8,
		connectLen:       int,
		joinPending:      bool,
		joinMatchId:      i64,
		joinRelay:        [STEAM_RELAY_URL_MAX]u8,
		joinRelayLen:     int,
		statsReady:       bool,
	}

	@(private = "file")
	steamState: SteamState

	SteamLocalSteamID :: proc() -> u64 {
		if !steamState.ready do return 0
		return steamState.steamId
	}

	SteamInit :: proc() {
		steamState = {}
		errMsg: steam.SteamErrMsg
		if steam.InitFlat(&errMsg) != .OK {
			fmt.println("Steam init failed; Steam features disabled.")
			return
		}
		steam.ManualDispatch_Init()
		steamState.pipe = steam.GetHSteamPipe()
		if !steam.User_BLoggedOn(steam.User()) {
			fmt.println("Steam user is not logged on; Steam features disabled.")
			steam.Shutdown()
			return
		}
		steamState.steamId = u64(steam.User_GetSteamID(steam.User()))
		name := LocCStringToStr(steam.Friends_GetPersonaName(steam.Friends()))
		nameLen := min(len(name), len(steamState.personaName))
		if nameLen > 0 do copy(steamState.personaName[:nameLen], name[:nameLen])
		steamState.personaNameLen = nameLen
		steamState.ready = true
		steamState.friendsRefreshAt = 0
		SteamFriendsRefresh()
		for index in 1..<len(os.args) {
			arg := os.args[index]
			start := strings.index(arg, STEAM_CONNECT_PREFIX)
			if start < 0 do continue
			connect := arg[start:]
			end := len(connect)
			for end > 0 && (connect[end-1] == '"' || connect[end-1] == '\'') do end -= 1
			SteamHandleJoinConnect(connect[:end])
			break
		}
	}

	SteamPersonaName :: proc() -> string {
		if !steamState.ready do return ""
		return string(steamState.personaName[:steamState.personaNameLen])
	}

	SteamDeinit :: proc() {
		if !steamState.ready do return
		for &entry in steamState.avatars {
			if entry.texture.id != 0 do rl.UnloadTexture(entry.texture)
		}
		steam.Shutdown()
		steamState = {}
	}

	SteamAvatarTexture :: proc(steamId: u64) -> rl.Texture2D {
		if !steamState.ready || steamId == 0 do return {}
		for entry in steamState.avatars {
			if entry.steamId == steamId do return entry.texture
		}
		texture := SteamAvatarLoad(steamId)
		if texture.id == 0 do return {}
		slot := -1
		for index in 0..<len(steamState.avatars) {
			if steamState.avatars[index].steamId == 0 {
				slot = index
				break
			}
		}
		if slot < 0 {
			slot = steamState.avatarCursor%len(steamState.avatars)
			steamState.avatarCursor = (steamState.avatarCursor+1)%len(steamState.avatars)
			if steamState.avatars[slot].texture.id != 0 {
				rl.UnloadTexture(steamState.avatars[slot].texture)
			}
		}
		steamState.avatars[slot] = SteamAvatarEntry{steamId = steamId, texture = texture}
		return texture
	}

	SteamAvatarLoad :: proc(steamId: u64) -> rl.Texture2D {
		friends := steam.Friends()
		id := steam.CSteamID(steamId)
		imageId := steam.Friends_GetMediumFriendAvatar(friends, id)
		if imageId <= 0 {
			imageId = steam.Friends_GetLargeFriendAvatar(friends, id)
			if imageId <= 0 do return {}
		}
		width, height: u32
		if !steam.Utils_GetImageSize(steam.Utils(), imageId, &width, &height) do return {}
		if width == 0 || height == 0 || width > 512 || height > 512 do return {}
		pixelCount := int(width)*int(height)*4
		pixels := make([]u8, pixelCount)
		defer delete(pixels)
		if !steam.Utils_GetImageRGBA(steam.Utils(), imageId, raw_data(pixels), i32(pixelCount)) {
			return {}
		}
		image := rl.Image {
			data    = raw_data(pixels),
			width   = i32(width),
			height  = i32(height),
			mipmaps = 1,
			format  = .UNCOMPRESSED_R8G8B8A8,
		}
		texture := rl.LoadTextureFromImage(image)
		if texture.id == 0 do return {}
		rl.SetTextureFilter(texture, .BILINEAR)
		return texture
	}

	SteamFriendStatusFromPersona :: proc(state: steam.EPersonaState, playing: bool) -> SteamFriendStatus {
		if playing do return .InGame
		switch state {
		case .Offline, .Invisible:
			return .Online
		case .Online:
			return .Online
		case .Away:
			return .Away
		case .Busy:
			return .Busy
		case .Snooze:
			return .Snooze
		case .LookingToTrade:
			return .LookingToTrade
		case .LookingToPlay:
			return .LookingToPlay
		case .Max:
			return .Online
		}
		return .Online
	}

	SteamFriendsRefresh :: proc() {
		if !steamState.ready do return
		friends := steam.Friends()
		steamState.friendCount = 0
		count := steam.Friends_GetFriendCount(friends, i32(steam.EFriendFlags.Immediate))
		if count <= 0 do return
		for index in 0 ..< count {
			if steamState.friendCount >= len(steamState.friends) do break
			id := steam.Friends_GetFriendByIndex(
				friends,
				i32(index),
				i32(steam.EFriendFlags.Immediate),
			)
			if id == 0 do continue
			personaState := steam.Friends_GetFriendPersonaState(friends, id)
			if personaState == .Offline do continue
			entry := &steamState.friends[steamState.friendCount]
			entry^ = {}
			entry.steamId = u64(id)
			name := LocCStringToStr(steam.Friends_GetFriendPersonaName(friends, id))
			nameLen := min(len(name), len(entry.name)-1)
			if nameLen > 0 do copy(entry.name[:nameLen], name[:nameLen])
			gameInfo: steam.FriendGameInfo
			playing := steam.Friends_GetFriendGamePlayed(friends, id, &gameInfo)
			entry.status = SteamFriendStatusFromPersona(personaState, playing)
			steamState.friendCount += 1
		}
	}

	SteamOnlineFriends :: proc() -> []SteamFriend {
		if !steamState.ready do return nil
		return steamState.friends[:steamState.friendCount]
	}

	SteamUpdate :: proc() {
		if !steamState.ready do return
		pipe := steamState.pipe
		steam.ManualDispatch_RunFrame(pipe)
		callback: steam.CallbackMsg
		for steam.ManualDispatch_GetNextCallback(pipe, &callback) {
			if callback.iCallback == .GameRichPresenceJoinRequested {
				data := transmute(^steam.GameRichPresenceJoinRequested)callback.pubParam
				SteamHandleJoinConnect(LocCStringToStr(cstring(&data.rgchConnect[0])))
			} else if callback.iCallback == .PersonaStateChange {
				steamState.friendsRefreshAt = 0
			} else if callback.iCallback == .UserStatsReceived {
				steamState.statsReady = true
			}
			steam.ManualDispatch_FreeLastCallback(pipe)
		}
		now := rl.GetTime()
		if now >= steamState.friendsRefreshAt {
			SteamFriendsRefresh()
			steamState.friendsRefreshAt = now+STEAM_FRIENDS_REFRESH_SECONDS
		}
	}

	SteamHandleJoinConnect :: proc(connect: string) {
		matchId, relayUrl, ok := SteamParseConnect(connect)
		if !ok || len(relayUrl) == 0 || len(relayUrl) >= len(steamState.joinRelay) do return
		steamState.joinPending = true
		steamState.joinMatchId = matchId
		steamState.joinRelayLen = len(relayUrl)
		copy(steamState.joinRelay[:len(relayUrl)], relayUrl[:])
	}

	SteamParseConnect :: proc(text: string) -> (matchId: i64, relayUrl: string, ok: bool) {
		if !strings.has_prefix(text, STEAM_CONNECT_PREFIX) do return 0, "", false
		rest := text[len(STEAM_CONNECT_PREFIX):]
		colon := strings.index_byte(rest, ':')
		if colon <= 0 do return 0, "", false
		value, parsed := strconv.parse_int(rest[:colon], 10)
		if !parsed || value <= 0 do return 0, "", false
		relay := rest[colon+1:]
		if len(relay) == 0 do return 0, "", false
		return i64(value), relay, true
	}

	SteamTakeJoinRequest :: proc() -> (matchId: i64, relayUrl: string, ok: bool) {
		if !steamState.joinPending do return 0, "", false
		steamState.joinPending = false
		return steamState.joinMatchId, string(steamState.joinRelay[:steamState.joinRelayLen]), true
	}

	SteamTakeStatsReady :: proc() -> bool {
		if !steamState.statsReady do return false
		steamState.statsReady = false
		return true
	}

	SteamSetLobbyConnect :: proc(matchId: i64, relayUrl: string) {
		if !steamState.ready do return
		if matchId <= 0 || len(relayUrl) == 0 do return
		buffer: [STEAM_CONNECT_MAX]u8
		written := fmt.bprintf(buffer[:], "%s%d:%s", STEAM_CONNECT_PREFIX, matchId, relayUrl)
		length := len(written)
		if length == 0 || length+1 > len(buffer) do return
		buffer[length] = 0
		if steamState.connectLen == length &&
			string(steamState.connect[:length]) == string(buffer[:length]) {
			return
		}
		steamState.connect = {}
		copy(steamState.connect[:length], buffer[:length])
		steamState.connectLen = length
		steam.Friends_SetRichPresence(
			steam.Friends(),
			STEAM_RICH_PRESENCE_CONNECT,
			cstring(&steamState.connect[0]),
		)
	}

	SteamClearLobbyConnect :: proc() {
		if !steamState.ready do return
		if steamState.connectLen == 0 do return
		steam.Friends_ClearRichPresence(steam.Friends())
		steamState.connect = {}
		steamState.connectLen = 0
	}

	SteamInviteFriend :: proc(steamId: u64) -> bool {
		if !steamState.ready || steamId == 0 || steamState.connectLen == 0 do return false
		return steam.Friends_InviteUserToGame(
			steam.Friends(),
			steam.CSteamID(steamId),
			cstring(&steamState.connect[0]),
		)
	}

	SteamInviteOverlay :: proc() -> bool {
		if !steamState.ready || steamState.connectLen == 0 do return false
		steam.Friends_ActivateGameOverlayInviteDialogConnectString(
			steam.Friends(),
			cstring(&steamState.connect[0]),
		)
		return true
	}

	SteamAchievementKey :: proc(id: AchievementID, buffer: []u8) -> cstring {
		key := ACHIEVEMENT_PLAN[id].key
		length := min(len(key), len(buffer)-1)
		copy(buffer[:length], key[:length])
		buffer[length] = 0
		return cstring(&buffer[0])
	}

	SteamAchievementUnlock :: proc(id: AchievementID) {
		if !AchievementAvailable(id) do return
		if !steamState.ready do return
		buffer: [STEAM_ACHIEVEMENT_NAME_MAX]u8
		key := SteamAchievementKey(id, buffer[:])
		stats := steam.UserStats()
		if steam.UserStats_SetAchievement(stats, key) {
			_ = steam.UserStats_StoreStats(stats)
		}
	}

	SteamAchievementsMerge :: proc(state: ^AchievementState) -> bool {
		if !steamState.ready || state == nil do return false
		stats := steam.UserStats()
		changed := false
		store := false
		buffer: [STEAM_ACHIEVEMENT_NAME_MAX]u8
		for id in AchievementID {
			if !AchievementAvailable(id) do continue
			key := SteamAchievementKey(id, buffer[:])
			achieved: bool
			if !steam.UserStats_GetAchievement(stats, key, &achieved) do continue
			if achieved && !state.unlocked[id] {
				state.unlocked[id] = true
				changed = true
			} else if !achieved && state.unlocked[id] {
				if steam.UserStats_SetAchievement(stats, key) do store = true
			}
		}
		if store do _ = steam.UserStats_StoreStats(stats)
		return changed
	}

	SteamLobbyExtraHeight :: proc(scale: f32) -> f32 {
		if !steamState.ready do return 0
		return f32(STEAM_LOBBY_EXTRA_HEIGHT)*scale
	}

	SteamReady :: proc() -> bool {
		return steamState.ready
	}
} else {
	SteamLocalSteamID :: proc() -> u64 {
		return 0
	}

	SteamPersonaName :: proc() -> string {
		return ""
	}

	SteamInit :: proc() {
	}

	SteamDeinit :: proc() {
	}

	SteamAvatarTexture :: proc(_: u64) -> rl.Texture2D {
		return {}
	}

	SteamOnlineFriends :: proc() -> []SteamFriend {
		return nil
	}

	SteamUpdate :: proc() {
	}

	SteamTakeJoinRequest :: proc() -> (matchId: i64, relayUrl: string, ok: bool) {
		return 0, "", false
	}

	SteamTakeStatsReady :: proc() -> bool {
		return false
	}

	SteamSetLobbyConnect :: proc(_: i64, _: string) {
	}

	SteamClearLobbyConnect :: proc() {
	}

	SteamInviteFriend :: proc(_: u64) -> bool {
		return false
	}

	SteamInviteOverlay :: proc() -> bool {
		return false
	}

	SteamAchievementUnlock :: proc(_: AchievementID) {
	}

	SteamAchievementsMerge :: proc(_: ^AchievementState) -> bool {
		return false
	}

	SteamLobbyExtraHeight :: proc(_: f32) -> f32 {
		return 0
	}

	SteamReady :: proc() -> bool {
		return false
	}
}

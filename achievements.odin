package main

import rl "vendor:raylib"
import "core:fmt"
import "core:os"
import "core:strings"

AchievementCategory :: enum {
	Growth,
	Crown,
	War,
	Diplomacy,
	World,
	Mastery,
	Online,
}

AchievementID :: enum {
	FirstTown,
	FiveTowns,
	FuseTowns,
	FirstMilestone,
	FirstTech,
	AllBranches,
	AllTech,
	FinalEra,
	FirstWar,
	FirstPeace,
	FirstOrder,
	SiegeBreaker,
	TownHallFallen,
	WinMatch,
	UntouchedCrown,
	WeatherTheStorm,
	HundredHearths,
	OnlineMatch,
	OnlineHost,
}

AchievementPlan :: struct {
	key:         string,
	name:        string,
	description: string,
	category:    AchievementCategory,
}

ACHIEVEMENT_PLAN := [AchievementID]AchievementPlan{
	.FirstTown = {
		key = "found_town",
		name = "A Second Crown",
		description = "Found a new town.",
		category = .Growth,
	},
	.FiveTowns = {
		key = "five_towns",
		name = "Petty King",
		description = "Control five towns at once.",
		category = .Growth,
	},
	.FuseTowns = {
		key = "fuse_towns",
		name = "One Realm, One Crown",
		description = "Fuse two era 5 towns into a district.",
		category = .Growth,
	},
	.FirstMilestone = {
		key = "first_milestone",
		name = "Marked by History",
		description = "Choose a reward at a town milestone.",
		category = .Growth,
	},
	.FirstTech = {
		key = "first_tech",
		name = "Crown Scholar",
		description = "Unlock a Crown technology.",
		category = .Crown,
	},
	.AllBranches = {
		key = "all_branches",
		name = "Five Pillars",
		description = "Unlock a technology in every Crown branch.",
		category = .Crown,
	},
	.AllTech = {
		key = "all_tech",
		name = "Crown Complete",
		description = "Research every Crown technology.",
		category = .Crown,
	},
	.FinalEra = {
		key = "final_era",
		name = "Crown of Ages",
		description = "Lead a town to the final era.",
		category = .Growth,
	},
	.FirstWar = {
		key = "first_war",
		name = "Cry Havoc",
		description = "Declare war on another realm.",
		category = .War,
	},
	.FirstPeace = {
		key = "first_peace",
		name = "A Quiet Crown",
		description = "Make peace with a rival realm.",
		category = .Diplomacy,
	},
	.FirstOrder = {
		key = "first_order",
		name = "By Royal Decree",
		description = "Fire an Order ability.",
		category = .War,
	},
	.SiegeBreaker = {
		key = "siege_breaker",
		name = "Breaking Stone",
		description = "Destroy an enemy building with a siege unit.",
		category = .War,
	},
	.TownHallFallen = {
		key = "town_hall_fallen",
		name = "Heads Will Roll",
		description = "Destroy an enemy town hall.",
		category = .War,
	},
	.WinMatch = {
		key = "win_match",
		name = "Compania Real",
		description = "Win a match.",
		category = .Mastery,
	},
	.UntouchedCrown = {
		key = "untouched_crown",
		name = "Untouched Crown",
		description = "Win a match without losing a town.",
		category = .Mastery,
	},
	.WeatherTheStorm = {
		key = "weather_the_storm",
		name = "Weather the Storm",
		description = "Survive a Cataclysm with your capital standing.",
		category = .World,
	},
	.HundredHearths = {
		key = "hundred_hearths",
		name = "A Hundred Hearths",
		description = "Reach 100 citizens in one town.",
		category = .Growth,
	},
	.OnlineMatch = {
		key = "online_match",
		name = "Two Crowns",
		description = "Finish an online match.",
		category = .Online,
	},
	.OnlineHost = {
		key = "online_host",
		name = "Seat of Power",
		description = "Host an online match.",
		category = .Online,
	},
}

ACHIEVEMENTS_PATH :: "achievements.cfg"
ACHIEVEMENTS_FILE_VERSION :: 1

// The demo exposes only the achievements it can actually unlock, and Steam
// mirrors exactly the same set.
AchievementAvailable :: proc(id: AchievementID) -> bool {
	when DEMO {
		for allowed in DEMO_ACHIEVEMENTS {
			if allowed == id do return true
		}
		return false
	}
	return true
}

AchievementCount :: proc() -> int {
	when DEMO {
		return len(DEMO_ACHIEVEMENTS)
	}
	return len(AchievementID)
}

AchievementAt :: proc(index: int) -> AchievementID {
	when DEMO {
		return DEMO_ACHIEVEMENTS[clamp(index, 0, len(DEMO_ACHIEVEMENTS)-1)]
	}
	return AchievementID(index)
}

ACHIEVEMENT_TOAST_DURATION :: f32(4.6)
ACHIEVEMENT_TOAST_SLIDE :: f32(0.38)
ACHIEVEMENT_MENU_COLUMNS :: 2
ACHIEVEMENT_MENU_VISIBLE_ROWS :: 4
WORLD_ACHIEVEMENT_EVENT_CAPACITY :: 16

AchievementCategoryName :: proc(category: AchievementCategory) -> string {
	switch category {
	case .Growth:
		return "GROWTH"
	case .Crown:
		return "CROWN"
	case .War:
		return "WAR"
	case .Diplomacy:
		return "DIPLOMACY"
	case .World:
		return "WORLD"
	case .Mastery:
		return "MASTERY"
	case .Online:
		return "ONLINE"
	}
	return ""
}

AchievementState :: struct {
	unlocked: [AchievementID]bool,
}

AchievementToast :: struct {
	active:  bool,
	current: AchievementID,
	elapsed: f32,
	queue:   [len(AchievementID)]AchievementID,
	head:    int,
	count:   int,
}

AchievementsLoad :: proc() -> AchievementState {
	state: AchievementState
	data, readErr := os.read_entire_file(ACHIEVEMENTS_PATH, context.allocator)
	if readErr != nil do return state
	defer delete(data)
	remaining := string(data)
	for len(remaining) > 0 {
		lineEnd := len(remaining)
		for index in 0..<len(remaining) {
			if remaining[index] == '\n' {
				lineEnd = index
				break
			}
		}
		line := remaining[:lineEnd]
		if lineEnd < len(remaining) {
			remaining = remaining[lineEnd+1:]
		} else {
			remaining = remaining[lineEnd:]
		}
		if len(line) > 0 && line[len(line)-1] == '\r' do line = line[:len(line)-1]
		eq := -1
		for index in 0..<len(line) {
			if line[index] == '=' {
				eq = index
				break
			}
		}
		if eq <= 0 do continue
		key := line[:eq]
		value := line[eq+1:]
		if key == "version" || value != "1" do continue
		for id in AchievementID {
			if ACHIEVEMENT_PLAN[id].key == key {
				if AchievementAvailable(id) do state.unlocked[id] = true
				break
			}
		}
	}
	return state
}

AchievementsSave :: proc(state: AchievementState) -> bool {
	buffer: [2048]u8
	pos := 0
	written := fmt.bprintf(buffer[pos:], "version=%d\n", ACHIEVEMENTS_FILE_VERSION)
	pos += len(written)
	for id in AchievementID {
		if !state.unlocked[id] || !AchievementAvailable(id) do continue
		written = fmt.bprintf(buffer[pos:], "%s=1\n", ACHIEVEMENT_PLAN[id].key)
		pos += len(written)
	}
	return os.write_entire_file(ACHIEVEMENTS_PATH, string(buffer[:pos])) == nil
}

AchievementsResetMatch :: proc(app: ^App, skip_history := false) {
	app.achievementCommandSequence = 0
	app.matchTownLost = false
	app.achievementCataclysmArmed = false
	if skip_history && app.world != nil do app.achievementCommandSequence = app.world.commandSequence
}

AchievementToastEnqueue :: proc(toast: ^AchievementToast, id: AchievementID) {
	if !toast.active {
		toast.active = true
		toast.current = id
		toast.elapsed = 0
		return
	}
	if toast.count >= len(toast.queue) do return
	slot := (toast.head+toast.count)%len(toast.queue)
	toast.queue[slot] = id
	toast.count += 1
}

AchievementToastUpdate :: proc(toast: ^AchievementToast, deltaTime: f32) {
	if toast.active {
		toast.elapsed += deltaTime
		if toast.elapsed < ACHIEVEMENT_TOAST_DURATION do return
		toast.active = false
		toast.elapsed = 0
	}
	if toast.count > 0 {
		toast.current = toast.queue[toast.head]
		toast.head = (toast.head+1)%len(toast.queue)
		toast.count -= 1
		toast.active = true
		toast.elapsed = 0
	}
}

AchievementUnlock :: proc(app: ^App, id: AchievementID) -> bool {
	if app == nil || app.achievements.unlocked[id] || !AchievementAvailable(id) do return false
	app.achievements.unlocked[id] = true
	_ = AchievementsSave(app.achievements)
	SteamAchievementUnlock(id)
	AchievementToastEnqueue(&app.achievementToast, id)
	return true
}

@(private = "file")
achievementIconFiles := #load_directory("assets/icons")
@(private = "file")
achievementIconTextures: [AchievementID]rl.Texture2D

AchievementIconsLoad :: proc() {
	for entry in achievementIconFiles {
		name := entry.name
		if !strings.has_prefix(name, "achievement_") || !strings.has_suffix(name, ".png") do continue
		key := name[len("achievement_"):len(name)-len(".png")]
		for id in AchievementID {
			if ACHIEVEMENT_PLAN[id].key != key do continue
			image := rl.LoadImageFromMemory(".png", raw_data(entry.data), i32(len(entry.data)))
			if image.data != nil {
				texture := rl.LoadTextureFromImage(image)
				rl.UnloadImage(image)
				if texture.id != 0 {
					rl.SetTextureFilter(texture, .POINT)
					achievementIconTextures[id] = texture
				}
			}
			break
		}
	}
}

AchievementIconsUnload :: proc() {
	for id in AchievementID {
		if achievementIconTextures[id].id != 0 {
			rl.UnloadTexture(achievementIconTextures[id])
		}
		achievementIconTextures[id] = {}
	}
}

WorldAchievementEventKind :: enum u8 {
	SiegeBuildingDestroyed,
	TownHallDestroyed,
	TownLost,
}

WorldAchievementEvent :: struct {
	kind:    WorldAchievementEventKind,
	actor:   int,
	subject: int,
}

WorldAchievementEventPush :: proc(w: ^World, kind: WorldAchievementEventKind, actor, subject: int) {
	if w == nil || w.playerKingdom < 0 do return
	if w.achievementEventCount >= WORLD_ACHIEVEMENT_EVENT_CAPACITY do return
	w.achievementEvents[w.achievementEventCount] = WorldAchievementEvent{
		kind = kind,
		actor = actor,
		subject = subject,
	}
	w.achievementEventCount += 1
}

AchievementsProcessCommands :: proc(app: ^App) {
	w := app.world
	if w == nil do return
	if w.commandSequence < app.achievementCommandSequence do app.achievementCommandSequence = 0
	start := len(w.commandLog)
	for start > 0 && w.commandLog[start-1].sequence >= app.achievementCommandSequence {
		start -= 1
	}
	for index in start..<len(w.commandLog) {
		entry := w.commandLog[index]
		if entry.sequence < app.achievementCommandSequence do continue
		app.achievementCommandSequence = entry.sequence+1
		if !entry.accepted do continue
		local := w.playerKingdom
		if local < 0 || entry.kingdom != local do continue
		switch _ in entry.command {
		case CommandFoundTown:
			AchievementUnlock(app, .FirstTown)
		case CommandChooseMilestone:
			AchievementUnlock(app, .FirstMilestone)
		case CommandFuseTown:
			AchievementUnlock(app, .FuseTowns)
		case CommandDeclareWar:
			AchievementUnlock(app, .FirstWar)
		case CommandMakePeace:
			AchievementUnlock(app, .FirstPeace)
		case CommandUseOrder:
			AchievementUnlock(app, .FirstOrder)
		case CommandAdvanceTech:
			AchievementUnlock(app, .FirstTech)
		case CommandQueueConversion, CommandRemoveConversion, CommandBuildCombat, CommandAttackTown,
			CommandDefendTown, CommandStopAttack, CommandStopDefend:
		}
	}
}

AchievementsPollState :: proc(app: ^App) {
	w := app.world
	if w == nil do return
	kingdomSlot := w.playerKingdom
	if kingdomSlot < 0 || kingdomSlot >= KINGDOMS_CAPACITY || !w.kingdomUsed[kingdomSlot] do return
	kingdom := &w.kingdoms[kingdomSlot]
	townsUsed := 0
	for townSlot in 0..<TOWN_CAPACITY {
		if !kingdom.townUsed[townSlot] do continue
		townsUsed += 1
		town := &kingdom.towns[townSlot]
		if town.milestonesChosen > 0 do AchievementUnlock(app, .FirstMilestone)
		if town.citizens >= 100 do AchievementUnlock(app, .HundredHearths)
		if TownEra(w, kingdomSlot, townSlot) >= TOWN_FUSION_ERA do AchievementUnlock(app, .FinalEra)
	}
	if townsUsed >= 5 do AchievementUnlock(app, .FiveTowns)

	hasAnyTech := false
	allBranches := true
	for branchIndex in 0..<len(CrownBranch) {
		branch := CrownBranch(branchIndex)
		branchHasTech := false
		for tech in CROWN_BRANCH_TECHS[branch] {
			if tech in kingdom.techs {
				branchHasTech = true
				hasAnyTech = true
			}
		}
		if !branchHasTech do allBranches = false
	}
	allTech := true
	for tech in CrownTech {
		if !(tech in kingdom.techs) {
			allTech = false
			break
		}
	}
	if hasAnyTech do AchievementUnlock(app, .FirstTech)
	if allBranches do AchievementUnlock(app, .AllBranches)
	if allTech do AchievementUnlock(app, .AllTech)
}

AchievementsPollEnvironment :: proc(app: ^App) {
	w := app.world
	if w == nil do return
	kingdomSlot := w.playerKingdom
	if kingdomSlot < 0 || kingdomSlot >= KINGDOMS_CAPACITY do return
	environment := &w.environment
	if environment.phase != .None && environment.severity == .Cataclysm &&
		environment.kingdom == kingdomSlot {
		app.achievementCataclysmArmed = true
	}
	if app.achievementCataclysmArmed && environment.phase == .None {
		app.achievementCataclysmArmed = false
		capital := w.kingdoms[kingdomSlot].capitalSlot
		if w.kingdomUsed[kingdomSlot] && capital >= 0 &&
			w.kingdoms[kingdomSlot].townUsed[capital] {
			AchievementUnlock(app, .WeatherTheStorm)
		}
	}
}

AchievementsConsumeWorldEvents :: proc(app: ^App) {
	w := app.world
	if w == nil do return
	local := w.playerKingdom
	for index in 0..<w.achievementEventCount {
		event := w.achievementEvents[index]
		switch event.kind {
		case .SiegeBuildingDestroyed:
			if local >= 0 && event.actor == local && event.subject != local &&
				event.subject != NEUTRAL_KINGDOM {
				AchievementUnlock(app, .SiegeBreaker)
			}
		case .TownHallDestroyed:
			if local >= 0 && event.actor == local && event.subject != local &&
				event.subject != NEUTRAL_KINGDOM {
				AchievementUnlock(app, .TownHallFallen)
			}
		case .TownLost:
			if local >= 0 && event.subject == local && event.actor != local {
				app.matchTownLost = true
			}
		}
	}
	w.achievementEventCount = 0
}

AchievementsProcessAfterWorldUpdate :: proc(app: ^App) {
	AchievementsProcessCommands(app)
	AchievementsPollState(app)
	AchievementsPollEnvironment(app)
	AchievementsConsumeWorldEvents(app)
}

AchievementsProcessMatchEnd :: proc(app: ^App) {
	w := app.world
	if w == nil do return
	local := w.playerKingdom
	if local >= 0 && w.kingdomUsed[local] && w.winnerKingdom == local {
		AchievementUnlock(app, .WinMatch)
		if !app.matchTownLost do AchievementUnlock(app, .UntouchedCrown)
	}
	// Local achievements run in every build; only this online achievement is gated.
	when MULTIPLAYER {
		if w.networkActive && local >= 0 do AchievementUnlock(app, .OnlineMatch)
	}
}

AchievementMenuLayout :: struct {
	panel:                       rl.Rectangle,
	gridX, gridY:                f32,
	cardW, cardH, gapX, gapY:    f32,
	backRect:                    rl.Rectangle,
}

AchievementsLayout :: proc() -> AchievementMenuLayout {
	s := MenuScale()
	screenW := f32(rl.GetScreenWidth())
	screenH := f32(rl.GetScreenHeight())
	panelW := min(1120*s, screenW-40*s)
	panelH := min(700*s, screenH-40*s)
	panel := rl.Rectangle{(screenW-panelW)*0.5, (screenH-panelH)*0.5, panelW, panelH}
	margin := 36*s
	gridTop := panel.y+92*s
	gridBottom := panel.y+panel.height-64*s
	gapX := 16*s
	gapY := 12*s
	cardW := (panel.width-margin*2-gapX)/f32(ACHIEVEMENT_MENU_COLUMNS)
	cardH := (gridBottom-gridTop-gapY*f32(ACHIEVEMENT_MENU_VISIBLE_ROWS-1))/
		f32(ACHIEVEMENT_MENU_VISIBLE_ROWS)
	return AchievementMenuLayout{
		panel = panel,
		gridX = panel.x+margin,
		gridY = gridTop,
		cardW = cardW,
		cardH = cardH,
		gapX = gapX,
		gapY = gapY,
		backRect = rl.Rectangle{panel.x+margin, panel.y+panel.height-52*s, 150*s, 38*s},
	}
}

AchievementCardRect :: proc(layout: AchievementMenuLayout, row, col: int) -> rl.Rectangle {
	return rl.Rectangle{
		layout.gridX+f32(col)*(layout.cardW+layout.gapX),
		layout.gridY+f32(row)*(layout.cardH+layout.gapY),
		layout.cardW,
		layout.cardH,
	}
}

AchievementScrollbar :: struct {
	track:     rl.Rectangle,
	thumb:     rl.Rectangle,
	hitTrack:  rl.Rectangle,
	gridH:     f32,
	maxScroll: int,
	ok:        bool,
}

AchievementsScrollbar :: proc(
	layout: AchievementMenuLayout,
	rowsTotal, scrollRow: int,
) -> AchievementScrollbar {
	result: AchievementScrollbar
	if rowsTotal <= ACHIEVEMENT_MENU_VISIBLE_ROWS do return result
	s := MenuScale()
	gridH := f32(ACHIEVEMENT_MENU_VISIBLE_ROWS)*layout.cardH+
		f32(ACHIEVEMENT_MENU_VISIBLE_ROWS-1)*layout.gapY
	trackW := 6*s
	trackX := layout.panel.x+layout.panel.width-20*s
	result.track = rl.Rectangle{trackX, layout.gridY, trackW, gridH}
	result.hitTrack = rl.Rectangle{trackX-6*s, layout.gridY, trackW+12*s, gridH}
	result.gridH = gridH
	result.maxScroll = rowsTotal-ACHIEVEMENT_MENU_VISIBLE_ROWS
	progress: f32 = 0
	if result.maxScroll > 0 {
		progress = clamp(f32(scrollRow)/f32(result.maxScroll), 0, 1)
	}
	thumbH := max(24*s, gridH*f32(ACHIEVEMENT_MENU_VISIBLE_ROWS)/f32(rowsTotal))
	thumbY := layout.gridY+(gridH-thumbH)*progress
	result.thumb = rl.Rectangle{trackX, thumbY, trackW, thumbH}
	result.ok = true
	return result
}

AchievementScrollFromThumb :: proc(
	scrollbar: AchievementScrollbar,
	layout: AchievementMenuLayout,
	thumbTop: f32,
) -> int {
	if !scrollbar.ok || scrollbar.maxScroll <= 0 do return 0
	span := scrollbar.gridH-scrollbar.thumb.height
	if span <= 0 do return 0
	progress := clamp((thumbTop-layout.gridY)/span, 0, 1)
	return clamp(int(progress*f32(scrollbar.maxScroll)+0.5), 0, scrollbar.maxScroll)
}

AchievementCString :: proc(buffer: []u8, text: string) -> cstring {
	length := min(len(text), len(buffer)-1)
	copy(buffer[:length], text[:length])
	buffer[length] = 0
	return cstring(raw_data(buffer))
}

AchievementDrawFitted :: proc(
	font: rl.Font,
	text: string,
	x, y, maxWidth, size, minSize, spacing: f32,
	color: rl.Color,
) {
	buffer: [512]u8
	ctext := AchievementCString(buffer[:], LocString(text))
	fit := size
	if maxWidth > 0 {
		width := rl.MeasureTextEx(font, ctext, fit, spacing).x
		if width > maxWidth && width > 0 {
			fit = max(minSize, fit*maxWidth/width)
		}
	}
	rl.DrawTextEx(font, ctext, rl.Vector2{x, y}, fit, spacing, color)
}

AchievementDrawRight :: proc(
	font: rl.Font,
	text: string,
	right, y, size, spacing: f32,
	color: rl.Color,
) {
	buffer: [128]u8
	ctext := AchievementCString(buffer[:], LocString(text))
	width := rl.MeasureTextEx(font, ctext, size, spacing).x
	rl.DrawTextEx(font, ctext, rl.Vector2{right-width, y}, size, spacing, color)
}

AchievementCardDraw :: proc(app: ^App, id: AchievementID, rect: rl.Rectangle, focused: bool) {
	s := MenuScale()
	unlocked := app.achievements.unlocked[id]
	plan := ACHIEVEMENT_PLAN[id]
	fill := rl.Color{20, 18, 26, 235}
	border := rl.Color{56, 50, 66, 180}
	if unlocked {
		fill = rl.Color{34, 30, 28, 240}
		border = rl.Color{120, 96, 52, 190}
	}
	if focused {
		fill = rl.Color{48, 42, 36, 245}
		border = UI_COLOR_GOLD
	}
	rl.DrawRectangleRec(rect, fill)
	rl.DrawRectangleLinesEx(rect, focused ? 2*s : 1*s, border)
	if unlocked {
		rl.DrawRectangleRec(
			rl.Rectangle{rect.x, rect.y, 4*s, rect.height},
			UI_COLOR_GOLD,
		)
	}

	iconSize := 64*s
	iconRect := rl.Rectangle{
		rect.x+14*s,
		rect.y+(rect.height-iconSize)*0.5,
		iconSize,
		iconSize,
	}
	rl.DrawRectangleRec(iconRect, unlocked ? rl.Color{26, 22, 28, 235} : rl.Color{14, 13, 18, 235})
	rl.DrawRectangleLinesEx(
		iconRect,
		1,
		unlocked ? UI_COLOR_BORDER_INNER : UI_COLOR_BORDER,
	)
	texture := achievementIconTextures[id]
	if texture.id != 0 {
		source := rl.Rectangle{0, 0, f32(texture.width), f32(texture.height)}
		tint := unlocked ? rl.WHITE : rl.Color{64, 60, 74, 255}
		rl.DrawTexturePro(texture, source, iconRect, rl.Vector2{0, 0}, 0, tint)
	} else {
		rl.DrawCircleV(
			rl.Vector2{iconRect.x+iconRect.width*0.5, iconRect.y+iconRect.height*0.5},
			iconSize*0.22,
			unlocked ? UI_COLOR_GOLD : UI_COLOR_DIM,
		)
	}

	textX := iconRect.x+iconSize+16*s
	textRight := rect.x+rect.width-16*s
	textW := textRight-textX
	if textW <= 0 do return

	AchievementDrawFitted(
		UIFont(),
		AchievementCategoryName(plan.category),
		textX,
		rect.y+10*s,
		textW*0.5,
		12*s,
		9*s,
		1,
		unlocked ? UI_COLOR_DIM : UI_COLOR_DISABLED_TEXT,
	)
	AchievementDrawRight(
		UIFont(),
		unlocked ? "UNLOCKED" : "LOCKED",
		textRight,
		rect.y+10*s,
		12*s,
		1,
		unlocked ? UI_COLOR_GOLD : UI_COLOR_DISABLED_TEXT,
	)
	AchievementDrawFitted(
		UITitleFont(),
		plan.name,
		textX,
		rect.y+28*s,
		textW,
		20*s,
		14*s,
		1,
		unlocked ? UI_COLOR_GOLD : UI_COLOR_DIM,
	)
	descBuf: [512]u8
	descC := AchievementCString(descBuf[:], LocString(plan.description))
	descLayout := UIFitWrappedText(descC, textW, 3, 14*s, 10*s)
	UIDrawWrappedText(
		descC,
		descLayout,
		textX,
		rect.y+54*s,
		unlocked ? UI_COLOR_TEXT : UI_COLOR_DIM,
	)
}

MenuUpdateAchievements :: proc(app: ^App) {
	if MenuBackPressed() {
		MenuBack(app)
		return
	}
	layout := AchievementsLayout()
	if AppMenuClicked(layout.backRect, true) {
		AudioPlayClick()
		MenuBack(app)
		return
	}
	count := AchievementCount()
	if app.menu.focus < 0 || app.menu.focus >= count do app.menu.focus = 0
	rowsTotal := (count+ACHIEVEMENT_MENU_COLUMNS-1)/ACHIEVEMENT_MENU_COLUMNS
	maxScroll := max(rowsTotal-ACHIEVEMENT_MENU_VISIBLE_ROWS, 0)
	app.menu.achievementScrollRow = clamp(app.menu.achievementScrollRow, 0, maxScroll)
	mouse := InputMousePosition()
	scrollbar := AchievementsScrollbar(layout, rowsTotal, app.menu.achievementScrollRow)
	if scrollbar.ok {
		if !InputMouseDown(.LEFT) do app.menu.achievementScrollDrag = false
		if InputMousePressed(.LEFT) && rl.CheckCollisionPointRec(mouse, scrollbar.hitTrack) {
			app.menu.achievementScrollDrag = true
			if rl.CheckCollisionPointRec(mouse, scrollbar.thumb) {
				app.menu.achievementScrollGrab = mouse.y-scrollbar.thumb.y
			} else {
				app.menu.achievementScrollGrab = scrollbar.thumb.height*0.5
			}
		}
		if app.menu.achievementScrollDrag && InputMouseDown(.LEFT) {
			thumbTop := mouse.y-app.menu.achievementScrollGrab
			app.menu.achievementScrollRow = AchievementScrollFromThumb(scrollbar, layout, thumbTop)
		}
	} else {
		app.menu.achievementScrollDrag = false
	}

	if rl.CheckCollisionPointRec(mouse, layout.panel) {
		app.menu.achievementScrollWheel += InputMouseWheel()
		steps := int(app.menu.achievementScrollWheel)
		if steps != 0 {
			app.menu.achievementScrollWheel -= f32(steps)
			app.menu.achievementScrollRow = clamp(
				app.menu.achievementScrollRow-steps,
				0,
				maxScroll,
			)
		}
	}

	if count > 0 {
		manualFocusRow := app.menu.focus/ACHIEVEMENT_MENU_COLUMNS
		if manualFocusRow < app.menu.achievementScrollRow ||
			manualFocusRow >= app.menu.achievementScrollRow+ACHIEVEMENT_MENU_VISIBLE_ROWS {
			app.menu.focus = min(
				app.menu.achievementScrollRow*ACHIEVEMENT_MENU_COLUMNS,
				count-1,
			)
		}
	}

	oldFocus := app.menu.focus
	if InputKeyPressed(.LEFT) {
		if app.menu.focus%ACHIEVEMENT_MENU_COLUMNS != 0 do app.menu.focus -= 1
	}
	if InputKeyPressed(.RIGHT) {
		if app.menu.focus%ACHIEVEMENT_MENU_COLUMNS != ACHIEVEMENT_MENU_COLUMNS-1 &&
			app.menu.focus+1 < count {
			app.menu.focus += 1
		}
	}
	if InputKeyPressed(.UP) {
		if app.menu.focus >= ACHIEVEMENT_MENU_COLUMNS do app.menu.focus -= ACHIEVEMENT_MENU_COLUMNS
	}
	if InputKeyPressed(.DOWN) {
		if app.menu.focus+ACHIEVEMENT_MENU_COLUMNS < count {
			app.menu.focus += ACHIEVEMENT_MENU_COLUMNS
		}
	}
	if app.menu.focus != oldFocus do AudioPlayHover()

	if !app.menu.achievementScrollDrag {
		for row in 0..<ACHIEVEMENT_MENU_VISIBLE_ROWS {
			gridRow := app.menu.achievementScrollRow+row
			for col in 0..<ACHIEVEMENT_MENU_COLUMNS {
				index := gridRow*ACHIEVEMENT_MENU_COLUMNS+col
				if index >= count do continue
				rect := AchievementCardRect(layout, row, col)
				MenuHoverFocus(rect, index, &app.menu.focus)
				if AppMenuClicked(rect, true) {
					app.menu.focus = index
					AudioPlayClick()
					return
				}
			}
		}
	}

	focusRow := app.menu.focus/ACHIEVEMENT_MENU_COLUMNS
	if app.menu.focus != oldFocus {
		if focusRow < app.menu.achievementScrollRow do app.menu.achievementScrollRow = focusRow
		if focusRow >= app.menu.achievementScrollRow+ACHIEVEMENT_MENU_VISIBLE_ROWS {
			app.menu.achievementScrollRow = focusRow-(ACHIEVEMENT_MENU_VISIBLE_ROWS-1)
		}
	}
	app.menu.achievementScrollRow = clamp(app.menu.achievementScrollRow, 0, maxScroll)
}

MenuDrawAchievements :: proc(app: ^App) {
	MenuDrawBackdrop(app)
	MenuDrawDim(170)
	layout := AchievementsLayout()
	s := MenuScale()
	MenuDrawPanelFrame(layout.panel)
	MenuDrawPanelTitle("ACHIEVEMENTS", layout.panel)

	unlockedCount := 0
	for index in 0..<AchievementCount() {
		if app.achievements.unlocked[AchievementAt(index)] do unlockedCount += 1
	}
	total := AchievementCount()
	MenuTextRight(
		fmt.ctprintf("%d / %d UNLOCKED", unlockedCount, total),
		layout.panel.x+layout.panel.width-36*s,
		layout.panel.y+34*s,
		18*s,
		UI_COLOR_GOLD,
	)

	rowsTotal := (total+ACHIEVEMENT_MENU_COLUMNS-1)/ACHIEVEMENT_MENU_COLUMNS
	scrollbar := AchievementsScrollbar(layout, rowsTotal, app.menu.achievementScrollRow)
	if scrollbar.ok {
		trackColor := UI_COLOR_BUTTON_OFF
		if rl.CheckCollisionPointRec(InputMousePosition(), scrollbar.hitTrack) {
			trackColor = UI_COLOR_BUTTON
		}
		rl.DrawRectangleRec(scrollbar.track, trackColor)
		rl.DrawRectangleRec(scrollbar.thumb, UI_COLOR_GOLD)
	}

	for row in 0..<ACHIEVEMENT_MENU_VISIBLE_ROWS {
		gridRow := app.menu.achievementScrollRow+row
		for col in 0..<ACHIEVEMENT_MENU_COLUMNS {
			index := gridRow*ACHIEVEMENT_MENU_COLUMNS+col
			if index >= total do continue
			AchievementCardDraw(
				app,
				AchievementAt(index),
				AchievementCardRect(layout, row, col),
				app.menu.focus == index,
			)
		}
	}
	MenuActionButton(layout.backRect, "BACK", false, true)
}

AchievementDrawToast :: proc(app: ^App) {
	toast := &app.achievementToast
	if !toast.active do return
	s := MenuScale()
	screenW := f32(rl.GetScreenWidth())
	screenH := f32(rl.GetScreenHeight())
	width := min(440*s, screenW-32*s)
	height := 102*s
	margin := 20*s
	t := toast.elapsed
	offsetY: f32 = 0
	if t < ACHIEVEMENT_TOAST_SLIDE {
		k := clamp(t/ACHIEVEMENT_TOAST_SLIDE, 0, 1)
		eased := 1-(1-k)*(1-k)
		offsetY = (1-eased)*(height+margin*2)
	} else if t > ACHIEVEMENT_TOAST_DURATION-ACHIEVEMENT_TOAST_SLIDE {
		k := clamp((t-(ACHIEVEMENT_TOAST_DURATION-ACHIEVEMENT_TOAST_SLIDE))/
			ACHIEVEMENT_TOAST_SLIDE, 0, 1)
		offsetY = k*k*(height+margin*2)
	}
	panel := rl.Rectangle{screenW-width-margin, screenH-height-margin+offsetY, width, height}
	rl.DrawRectangleRec(
		rl.Rectangle{panel.x+3*s, panel.y+4*s, panel.width, panel.height},
		rl.Color{0, 0, 0, 120},
	)
	rl.DrawRectangleRec(panel, rl.Color{26, 23, 32, 245})
	rl.DrawRectangleLinesEx(panel, 2*s, UI_COLOR_GOLD)
	rl.DrawRectangleRec(rl.Rectangle{panel.x, panel.y, 4*s, panel.height}, UI_COLOR_GOLD)

	iconSize := 64*s
	iconRect := rl.Rectangle{
		panel.x+16*s,
		panel.y+(panel.height-iconSize)*0.5,
		iconSize,
		iconSize,
	}
	rl.DrawRectangleRec(iconRect, rl.Color{16, 14, 20, 255})
	rl.DrawRectangleLinesEx(iconRect, 1, UI_COLOR_BORDER_INNER)
	texture := achievementIconTextures[toast.current]
	if texture.id != 0 {
		source := rl.Rectangle{0, 0, f32(texture.width), f32(texture.height)}
		rl.DrawTexturePro(texture, source, iconRect, rl.Vector2{0, 0}, 0, rl.WHITE)
	}

	textX := iconRect.x+iconSize+14*s
	textW := panel.x+panel.width-16*s-textX
	if textW <= 0 do return
	plan := ACHIEVEMENT_PLAN[toast.current]
	AchievementDrawFitted(
		UIFont(),
		"ACHIEVEMENT UNLOCKED",
		textX,
		panel.y+12*s,
		textW,
		13*s,
		9*s,
		1,
		UI_COLOR_GOLD,
	)
	AchievementDrawFitted(
		UITitleFont(),
		plan.name,
		textX,
		panel.y+31*s,
		textW,
		21*s,
		14*s,
		1,
		UI_COLOR_TEXT,
	)
	AchievementDrawFitted(
		UIFont(),
		plan.description,
		textX,
		panel.y+60*s,
		textW,
		14*s,
		9*s,
		1,
		UI_COLOR_DIM,
	)
}

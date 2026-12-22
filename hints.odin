package main

import rl "vendor:raylib"
import "core:fmt"
import "core:math"
import "core:os"
import "core:strconv"
import "core:strings"

HINTS_PATH :: "hints.cfg"
HINTS_FILE_VERSION :: 1
// Hints retire on their own after this much active play so they stay in the
// first couple of matches instead of becoming a permanent nag.
HINTS_AUTO_OFF_SECONDS :: f32(45*60)
HINTS_GAP_SECONDS :: f32(8)
HINTS_FADE_SECONDS :: f32(0.35)
HINTS_SAVE_INTERVAL :: f32(20)
HINTS_WELCOME_DELAY :: f32(1.2)
HINTS_BOX_WIDTH :: f32(360)
HINTS_BOX_PAD :: f32(12)
HINTS_SAVE_BUFFER :: 2048

HintID :: enum {
	Welcome,
	Conversion,
	CrownInsight,
	Alerts,
	Shortage,
	FoundTown,
	Diplomacy,
	WarOrders,
	BuildWorks,
	Orders,
	Weather,
	TownsList,
	Fusion,
	Survey,
}

HintLatch :: enum {
	AlertSeen,
	ShortageSeen,
	FoundReady,
	RivalMet,
	WarTarget,
	BuildReady,
	OrderSource,
	WeatherSeen,
	TwoTowns,
	FusionReady,
	SurveyTech,
}

HintDef :: struct {
	key:     string,
	title:   cstring,
	body:    cstring,
	seconds: f32,
}

HINT_DEFS := [HintID]HintDef{
	.Welcome = {
		key = "welcome",
		title = "TOWN HALL",
		body = "Left-click your hall.",
		seconds = 10,
	},
	.Conversion = {
		key = "conversion",
		title = "VILLAGERS",
		body = "Convert with + / -. Shift x10.",
		seconds = 10,
	},
	.CrownInsight = {
		key = "crown_insight",
		title = "CROWN INSIGHT",
		body = "Spend it in CROWN.",
		seconds = 10,
	},
	.Alerts = {
		key = "alerts",
		title = "ALERTS",
		body = "Click to jump.",
		seconds = 8,
	},
	.Shortage = {
		key = "shortage",
		title = "SHORTAGE",
		body = "Need Farmers and Water Collectors.",
		seconds = 10,
	},
	.FoundTown = {
		key = "found_town",
		title = "FOUND TOWN",
		body = "Select hall, then FOUND.",
		seconds = 10,
	},
	.Diplomacy = {
		key = "diplomacy",
		title = "DIPLOMACY",
		body = "Declare war or make peace.",
		seconds = 10,
	},
	.WarOrders = {
		key = "war_orders",
		title = "WAR ORDERS",
		body = "ATTACK declares war. DEFEND protects.",
		seconds = 10,
	},
	.BuildWorks = {
		key = "build_works",
		title = "BUILD",
		body = "Place war-works.",
		seconds = 8,
	},
	.Orders = {
		key = "orders",
		title = "ORDERS",
		body = "Pick an Order, then a target.",
		seconds = 10,
	},
	.Weather = {
		key = "weather",
		title = "WEATHER",
		body = "Partial damage. Towns recover.",
		seconds = 10,
	},
	.TownsList = {
		key = "towns_list",
		title = "TOWNS",
		body = "Jump to a town.",
		seconds = 8,
	},
	.Fusion = {
		key = "fusion",
		title = "FUSE",
		body = "Era 5 towns, shared border.",
		seconds = 10,
	},
	.Survey = {
		key = "survey",
		title = "SURVEY",
		body = "Open CROWN, then SURVEY.",
		seconds = 10,
	},
}

HintsState :: struct {
	seen:        [HintID]bool,
	seconds:     f32, // Active play time with hints enabled
	autoRetired: bool, // Auto-off fired or the player chose manually
	latched:     bit_set[HintLatch],
	matchTime:   f32,
	active:      bool,
	current:     HintID,
	elapsed:     f32,
	cooldown:    f32,
	dirty:       bool,
	saveTimer:   f32,
}

HintContext :: struct {
	w:         ^World,
	ui:        ^UIState,
	local:     int,
	matchTime: f32,
}

HintBox :: struct {
	rect:       rl.Rectangle,
	bodyText:   cstring,
	body:       UIWrapLayout,
	titleSize:  f32,
	footerSize: f32,
	pad:        f32,
}

HintsLoad :: proc() -> HintsState {
	state := HintsState{}
	data, err := os.read_entire_file(HINTS_PATH, context.allocator)
	if err != nil do return state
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
		separator := -1
		for index in 0..<len(line) {
			if line[index] == '=' {
				separator = index
				break
			}
		}
		if separator <= 0 do continue
		key := line[:separator]
		value := line[separator+1:]
		switch key {
		case "version":
		case "auto_retired":
			state.autoRetired = value == "1"
		case "seconds":
			if parsed, ok := strconv.parse_f32(value); ok {
				state.seconds = max(parsed, 0)
			}
		case:
			if strings.has_prefix(key, "seen_") {
				hintKey := key[len("seen_"):]
				for id in HintID {
					if HINT_DEFS[id].key != hintKey do continue
					state.seen[id] = value == "1"
					break
				}
			}
		}
	}
	return state
}

HintsSave :: proc(state: ^HintsState) {
	buffer: [HINTS_SAVE_BUFFER]u8
	pos := 0
	written := fmt.bprintf(
		buffer[pos:],
		"version=%d\nauto_retired=%d\nseconds=%d\n",
		HINTS_FILE_VERSION,
		state.autoRetired ? 1 : 0,
		int(state.seconds),
	)
	pos += len(written)
	for id in HintID {
		if !state.seen[id] do continue
		written = fmt.bprintf(buffer[pos:], "seen_%s=1\n", HINT_DEFS[id].key)
		pos += len(written)
	}
	_ = os.write_entire_file(HINTS_PATH, string(buffer[:pos]))
	state.dirty = false
}

HintsResetMatch :: proc(state: ^HintsState) {
	state.latched = {}
	state.matchTime = 0
	state.active = false
	state.current = .Welcome
	state.elapsed = 0
	state.cooldown = 0
}

HintsHide :: proc(state: ^HintsState) {
	state.active = false
	state.elapsed = 0
	state.cooldown = HINTS_GAP_SECONDS
}

HintsRetire :: proc(app: ^App) {
	state := &app.hints
	if state.autoRetired do return
	state.autoRetired = true
	state.active = false
	state.elapsed = 0
	app.options.hintsEnabled = false
	OptionsSave(app.options)
	HintsSave(state)
	AppSetNotice(app, "Hints retired. Re-enable them in Options - Gameplay.", 6.0)
}

HintsToggleOption :: proc(app: ^App) {
	app.options.hintsEnabled = !app.options.hintsEnabled
	app.hints.autoRetired = true
	if app.options.hintsEnabled {
		app.hints.cooldown = 0
	} else {
		app.hints.active = false
		app.hints.elapsed = 0
	}
	OptionsSave(app.options)
	app.hints.dirty = true
	HintsSave(&app.hints)
}

HintsWorldQuiet :: proc(w: ^World, ui: ^UIState) -> bool {
	_, _, pending := UIMilestoneTown(w)
	if pending do return false
	if ui.panel == .Crown do return false
	return true
}

HintsTownShortage :: proc(w: ^World, local: int) -> bool {
	kingdom := &w.kingdoms[local]
	for townSlot in 0..<TOWN_CAPACITY {
		if !kingdom.townUsed[townSlot] do continue
		town := &kingdom.towns[townSlot]
		if PositionToF32(town.foodShortage) > 0.25 ||
			PositionToF32(town.waterShortage) > 0.25 {
			return true
		}
	}
	return false
}

HintsTownCanFound :: proc(w: ^World, local: int) -> bool {
	for townSlot in 0..<TOWN_CAPACITY {
		if !w.kingdoms[local].townUsed[townSlot] do continue
		if UIFoundButtonEnabled(w, local, townSlot) do return true
	}
	return false
}

HintsTownWarTarget :: proc(w: ^World, local: int) -> bool {
	for townSlot in 0..<TOWN_CAPACITY {
		if !w.kingdoms[local].townUsed[townSlot] do continue
		if UIAttackTargetExists(w, local, townSlot) do return true
		if UIDefendTargetExists(w, local, townSlot) do return true
	}
	return false
}

HintsTownOrderSource :: proc(w: ^World, local: int) -> bool {
	for townSlot in 0..<TOWN_CAPACITY {
		if !w.kingdoms[local].townUsed[townSlot] do continue
		town := &w.kingdoms[local].towns[townSlot]
		if town.buildingCounts[.GiantMortar] > 0 || town.buildingCounts[.Harbor] > 0 ||
			town.buildingCounts[.MagicSchool] > 0 || town.buildingCounts[.SiegeWorkshop] > 0 ||
			town.buildingCounts[.AlchemistWorkshop] > 0 ||
			town.buildingCounts[.FireworksGuild] > 0 ||
			town.buildingCounts[.StarfallSpire] > 0 {
			return true
		}
	}
	return false
}

HintsOrderKindCount :: proc(w: ^World, local: int) -> int {
	hasGiantMortar, hasHarbor, hasMagicSchool, hasSiege: bool
	hasAlchemist, hasFireworks, hasStarfall: bool
	kingdom := &w.kingdoms[local]
	for townSlot in 0..<TOWN_CAPACITY {
		if !kingdom.townUsed[townSlot] do continue
		town := &kingdom.towns[townSlot]
		if town.buildingCounts[.GiantMortar] > 0 do hasGiantMortar = true
		if town.buildingCounts[.Harbor] > 0 do hasHarbor = true
		if town.buildingCounts[.MagicSchool] > 0 do hasMagicSchool = true
		if town.buildingCounts[.SiegeWorkshop] > 0 do hasSiege = true
		if town.buildingCounts[.AlchemistWorkshop] > 0 do hasAlchemist = true
		if town.buildingCounts[.FireworksGuild] > 0 do hasFireworks = true
		if town.buildingCounts[.StarfallSpire] > 0 do hasStarfall = true
	}
	count := 0
	if hasGiantMortar do count += 1
	if hasHarbor do count += 1
	if hasMagicSchool do count += 1
	if hasSiege do count += 1
	if hasAlchemist do count += 1
	if hasFireworks do count += 1
	if hasStarfall do count += 1
	if hasHarbor && KingdomHasTech(w, local, .Blockade) do count += 1
	return count
}

HintsTownCombatBuilder :: proc(w: ^World, local: int) -> bool {
	for townSlot in 0..<TOWN_CAPACITY {
		if !w.kingdoms[local].townUsed[townSlot] do continue
		if TownUnitUnlocked(w, local, townSlot, .CombatBuilder) do return true
	}
	return false
}

HintsTownCount :: proc(w: ^World, local: int) -> int {
	count := 0
	for townSlot in 0..<TOWN_CAPACITY {
		if w.kingdoms[local].townUsed[townSlot] do count += 1
	}
	return count
}

HintsTownFusionReady :: proc(w: ^World, local: int) -> bool {
	for townSlot in 0..<TOWN_CAPACITY {
		if !w.kingdoms[local].townUsed[townSlot] do continue
		if TownEra(w, local, townSlot) < TOWN_FUSION_ERA do continue
		if UIFusionTargetExists(w, local, townSlot) do return true
	}
	return false
}

HintsUpdateLatches :: proc(state: ^HintsState, w: ^World, local: int) {
	if !(.AlertSeen in state.latched) && w.alerts.count > 0 {
		state.latched += {.AlertSeen}
	}
	if !(.ShortageSeen in state.latched) && HintsTownShortage(w, local) {
		state.latched += {.ShortageSeen}
	}
	if !(.FoundReady in state.latched) && HintsTownCanFound(w, local) {
		state.latched += {.FoundReady}
	}
	if !(.RivalMet in state.latched) && UIDiplomacyCount(w) > 0 {
		state.latched += {.RivalMet}
	}
	if !(.WarTarget in state.latched) && HintsTownWarTarget(w, local) {
		state.latched += {.WarTarget}
	}
	if !(.BuildReady in state.latched) && HintsTownCombatBuilder(w, local) {
		state.latched += {.BuildReady}
	}
	if !(.OrderSource in state.latched) && HintsTownOrderSource(w, local) {
		state.latched += {.OrderSource}
	}
	if !(.WeatherSeen in state.latched) && EnvironmentEventRevealed(w) {
		state.latched += {.WeatherSeen}
	}
	if !(.TwoTowns in state.latched) && HintsTownCount(w, local) >= 2 {
		state.latched += {.TwoTowns}
	}
	if !(.FusionReady in state.latched) && HintsTownFusionReady(w, local) {
		state.latched += {.FusionReady}
	}
	if !(.SurveyTech in state.latched) && KingdomHasTech(w, local, .Surveyors) {
		state.latched += {.SurveyTech}
	}
}

HintsTrigger :: proc(id: HintID, ctx: ^HintContext, state: ^HintsState) -> bool {
	switch id {
	case .Welcome:
		return ctx.matchTime >= HINTS_WELCOME_DELAY
	case .Conversion:
		return UISelectionPlayerTownHall(ctx.w, ctx.ui.selection) && ctx.ui.tab == .Town
	case .CrownInsight:
		kingdom := &ctx.w.kingdoms[ctx.local]
		return kingdom.insight > 0 && card(kingdom.techs) == 0
	case .Alerts:
		return .AlertSeen in state.latched
	case .Shortage:
		return .ShortageSeen in state.latched
	case .FoundTown:
		return .FoundReady in state.latched
	case .Diplomacy:
		return .RivalMet in state.latched
	case .WarOrders:
		return .WarTarget in state.latched
	case .BuildWorks:
		return .BuildReady in state.latched
	case .Orders:
		return .OrderSource in state.latched
	case .Weather:
		return .WeatherSeen in state.latched
	case .TownsList:
		return .TwoTowns in state.latched
	case .Fusion:
		return .FusionReady in state.latched
	case .Survey:
		return .SurveyTech in state.latched
	}
	unreachable()
}

HintsWorldScreenRect :: proc(
	w: ^World,
	camera: rl.Camera2D,
	x, y, width, height: int,
) -> (rect: rl.Rectangle, ok: bool) {
	if w.maxX == 0 || w.maxY == 0 || camera.zoom <= 0 do return {}, false
	screenWidth := f32(rl.GetScreenWidth())
	screenHeight := f32(rl.GetScreenHeight())
	bestArea: f32 = 0
	for copyX in -1..=1 {
		for copyY in -1..=1 {
			position := rl.GetWorldToScreen2D(
				rl.Vector2{
					f32(x)+f32(copyX)*f32(w.maxX),
					f32(y)+f32(copyY)*f32(w.maxY),
				},
				camera,
			)
			candidate := rl.Rectangle{
				position.x,
				position.y,
				f32(width)*camera.zoom,
				f32(height)*camera.zoom,
			}
			left := max(candidate.x, 0)
			top := max(candidate.y, 0)
			right := min(candidate.x+candidate.width, screenWidth)
			bottom := min(candidate.y+candidate.height, screenHeight)
			if right <= left || bottom <= top do continue
			area := (right-left)*(bottom-top)
			if area > bestArea {
				bestArea = area
				rect = candidate
				ok = true
			}
		}
	}
	return
}

HintsTownHallScreen :: proc(
	w: ^World,
	camera: rl.Camera2D,
	local, town: int,
) -> (rl.Rectangle, bool) {
	slot := TownHallSlot(w, local, town)
	if slot < 0 do return {}, false
	building := w.buildings[slot]
	width, height := BuildingTileSize(building.type)
	return HintsWorldScreenRect(w, camera, building.x, building.y, width, height)
}

HintsHighlightRect :: proc(app: ^App, id: HintID) -> (rl.Rectangle, bool) {
	w := app.world
	if w == nil do return {}, false
	ui := &app.view.ui
	local := WorldLocalKingdom(w)
	if local < 0 do return {}, false
	kingdom := &w.kingdoms[local]
	capital := kingdom.capitalSlot
	camera := app.view.camera
	switch id {
	case .Welcome:
		return HintsTownHallScreen(w, camera, local, capital)
	case .Conversion:
		if UISelectionPlayerTownHall(w, ui.selection) && ui.tab == .Town {
			panel := UIPanelRect(w, ui)
			content := UIPanelContentRect(panel, UIDescriptionExtra(w, ui))
			rows := UIConversionRowCount(w, ui.selection)
			top := content.y+UI_TABS_Y-6
			bottom := content.y+UI_ROWS_TOP+f32(rows)*UI_ROW_HEIGHT+6
			return rl.Rectangle{content.x+4, top, content.width-8, bottom-top}, true
		}
		return HintsTownHallScreen(w, camera, local, capital)
	case .CrownInsight, .Survey:
		return UIHudCrownButtonRect(w), true
	case .Alerts:
		panel := UIAlertPanelRect(w)
		if panel.width > 0 do return panel, true
		return {}, false
	case .Shortage:
		if UISelectionPlayerTownHall(w, ui.selection) {
			panel := UIPanelRect(w, ui)
			content := UIPanelContentRect(panel, UIDescriptionExtra(w, ui))
			left := content.x+UI_PAD+180
			right := content.x+content.width-UI_PAD
			return rl.Rectangle{left, content.y+UI_STAT_Y-2, right-left, 2*UI_STAT_H+4}, true
		}
		return HintsTownHallScreen(w, camera, local, capital)
	case .FoundTown:
		if UISelectionPlayerTownHall(w, ui.selection) {
			k, t := UISelectionTown(w, ui.selection)
			if WorldTownExists(w, k, t) && UIFoundButtonEnabled(w, k, t) {
				_, _, foundRect, _ := UICommandBarRects()
				return foundRect, true
			}
		}
		for townSlot in 0..<TOWN_CAPACITY {
			if !kingdom.townUsed[townSlot] do continue
			if UIFoundButtonEnabled(w, local, townSlot) {
				return HintsTownHallScreen(w, camera, local, townSlot)
			}
		}
		return HintsTownHallScreen(w, camera, local, capital)
	case .Diplomacy:
		return UIHudDiplomacyButtonRect(w), true
	case .WarOrders:
		if UISelectionPlayerTownHall(w, ui.selection) {
			attackRect, defendRect, _, _ := UICommandBarRects()
			left := attackRect.x-4
			right := defendRect.x+defendRect.width+4
			return rl.Rectangle{
				left,
				attackRect.y-4,
				right-left,
				attackRect.height+8,
			}, true
		}
		return HintsTownHallScreen(w, camera, local, capital)
	case .BuildWorks:
		if UIBuildButtonVisible(w, ui) {
			rect := UIBuildButtonRect()
			return rl.Rectangle{rect.x-4, rect.y-4, rect.width+8, rect.height+8}, true
		}
		return HintsTownHallScreen(w, camera, local, capital)
	case .Orders:
		count := HintsOrderKindCount(w, local)
		if count <= 0 do return {}, false
		panel, _, _, _ := UIOrderPanelLayout(w, count)
		return panel, true
	case .Weather:
		banner := UIEnvironmentBannerRect(w)
		if banner.width > 0 do return banner, true
		return {}, false
	case .TownsList:
		return UIHudTownsButtonRect(w), true
	case .Fusion:
		if UISelectionPlayerTownHall(w, ui.selection) {
			k, t := UISelectionTown(w, ui.selection)
			if WorldTownExists(w, k, t) && TownEra(w, k, t) >= TOWN_FUSION_ERA {
				_, _, _, fuseRect := UICommandBarRects()
				return rl.Rectangle{
					fuseRect.x-4,
					fuseRect.y-4,
					fuseRect.width+8,
					fuseRect.height+8,
				}, true
			}
		}
		for townSlot in 0..<TOWN_CAPACITY {
			if !kingdom.townUsed[townSlot] do continue
			if TownEra(w, local, townSlot) < TOWN_FUSION_ERA do continue
			if UIFusionTargetExists(w, local, townSlot) {
				return HintsTownHallScreen(w, camera, local, townSlot)
			}
		}
		return HintsTownHallScreen(w, camera, local, capital)
	}
	unreachable()
}

HintsDrawHighlight :: proc(rect: rl.Rectangle, elapsed, alpha: f32) {
	if rect.width <= 0 || rect.height <= 0 do return
	screenWidth := f32(rl.GetScreenWidth())
	screenHeight := f32(rl.GetScreenHeight())
	if rect.x+rect.width <= 0 || rect.y+rect.height <= 0 ||
		rect.x >= screenWidth || rect.y >= screenHeight {
		return
	}
	pulse := 0.5+0.5*math.sin(elapsed*6)
	expand := 3+pulse*3
	outer := rl.Rectangle{
		rect.x-expand,
		rect.y-expand,
		rect.width+2*expand,
		rect.height+2*expand,
	}
	fill := rl.Color{255, 214, 120, 255}
	bright := rl.Color{255, 234, 170, 255}
	rl.DrawRectangleRec(rect, HintsFadeColor(fill, alpha*(0.05+0.06*pulse)))
	rl.DrawRectangleLinesEx(outer, 2, HintsFadeColor(UI_COLOR_GOLD, alpha*(0.3+0.3*pulse)))
	rl.DrawRectangleLinesEx(rect, 2, HintsFadeColor(bright, alpha*(0.65+0.35*pulse)))
}

HintsBoxCompute :: proc(w: ^World, ui: ^UIState, def: ^HintDef) -> HintBox {
	screenWidth := f32(rl.GetScreenWidth())
	screenHeight := f32(rl.GetScreenHeight())
	pad := HINTS_BOX_PAD
	width := min(HINTS_BOX_WIDTH, max(screenWidth-2*UI_MARGIN, 120))
	titleSize: f32 = 17
	footerSize: f32 = 11
	bodyText := Loc(def.body)
	body := UIFitWrappedText(bodyText, width-2*pad-8, 3, 15, 12)
	height := pad+titleSize+4+body.height+6+footerSize+1+pad
	bottom := screenHeight-UI_MARGIN
	if ui.selection.kind != .None {
		panel := UIPanelRect(w, ui)
		if panel.height > 0 do bottom = min(bottom, panel.y-8)
	}
	y := clamp(bottom-height, UI_MARGIN, max(UI_MARGIN, screenHeight-height-UI_MARGIN))
	x := UI_MARGIN
	if ui.panel == .Towns || ui.panel == .Diplomacy {
		side := UISidePanelRect(w, ui)
		if side.width > 0 && rl.CheckCollisionRecs(rl.Rectangle{x, y, width, height}, side) {
			x = side.x+side.width+8
			if x+width > screenWidth-UI_MARGIN do x = max(UI_MARGIN, screenWidth-UI_MARGIN-width)
		}
	}
	return HintBox{
		rect = rl.Rectangle{x, y, width, height},
		bodyText = bodyText,
		body = body,
		titleSize = titleSize,
		footerSize = footerSize,
		pad = pad,
	}
}

HintsFadeColor :: proc(color: rl.Color, alpha: f32) -> rl.Color {
	return rl.Color{color.r, color.g, color.b, u8(f32(color.a)*clamp(alpha, 0, 1))}
}

HintsClickOnBox :: proc(w: ^World, ui: ^UIState, state: ^HintsState) -> bool {
	if !InputMousePressed(.LEFT) do return false
	box := HintsBoxCompute(w, ui, &HINT_DEFS[state.current])
	return rl.CheckCollisionPointRec(InputMousePosition(), box.rect)
}

// Runs only while the match is live and unpaused; returns true when the click
// was consumed by dismissing a hint.
HintsUpdate :: proc(app: ^App, deltaTime: f32) -> bool {
	w := app.world
	if w == nil do return false
	local := WorldLocalKingdom(w)
	if local < 0 do return false
	state := &app.hints
	if app.options.hintsEnabled && !state.autoRetired {
		state.seconds += deltaTime
		state.dirty = true
		if state.seconds >= HINTS_AUTO_OFF_SECONDS {
			HintsRetire(app)
			return false
		}
	}
	if !app.options.hintsEnabled || state.autoRetired do return false
	ui := &app.view.ui
	state.matchTime += deltaTime
	HintsUpdateLatches(state, w, local)

	state.saveTimer += deltaTime
	if state.saveTimer >= HINTS_SAVE_INTERVAL {
		HintsSave(state)
		state.saveTimer = 0
	}

	consumed := false
	if state.active {
		if HintsWorldQuiet(w, ui) {
			if HintsClickOnBox(w, ui, state) {
				AudioPlayClick()
				HintsHide(state)
				consumed = true
			} else {
				state.elapsed += deltaTime
				if state.elapsed >= HINT_DEFS[state.current].seconds {
					HintsHide(state)
				}
			}
		}
	}
	if state.cooldown > 0 {
		state.cooldown = max(state.cooldown-deltaTime, 0)
	}
	if !state.active && state.cooldown <= 0 && HintsWorldQuiet(w, ui) {
		ctx := HintContext{w = w, ui = ui, local = local, matchTime = state.matchTime}
		for id in HintID {
			if state.seen[id] do continue
			if !HintsTrigger(id, &ctx, state) do continue
			state.seen[id] = true
			state.active = true
			state.current = id
			state.elapsed = 0
			state.dirty = true
			HintsSave(state)
			state.saveTimer = 0
			break
		}
	}
	return consumed
}

HintsDraw :: proc(app: ^App) {
	if app.state != .Playing do return
	w := app.world
	if w == nil || app.overlay != .None do return
	if !app.options.hintsEnabled || app.hints.autoRetired do return
	state := &app.hints
	if !state.active do return
	ui := &app.view.ui
	if !HintsWorldQuiet(w, ui) do return

	def := &HINT_DEFS[state.current]
	alpha: f32 = 1
	if state.elapsed < HINTS_FADE_SECONDS {
		alpha = state.elapsed/HINTS_FADE_SECONDS
	} else if def.seconds-state.elapsed < HINTS_FADE_SECONDS {
		alpha = (def.seconds-state.elapsed)/HINTS_FADE_SECONDS
	}
	box := HintsBoxCompute(w, ui, def)
	rect := box.rect
	if highlight, hasHighlight := HintsHighlightRect(app, state.current); hasHighlight {
		HintsDrawHighlight(highlight, state.elapsed, alpha)
	}
	rl.DrawRectangleRec(rect, HintsFadeColor(UI_COLOR_BG, alpha))
	rl.DrawRectangleLinesEx(rect, 2, HintsFadeColor(UI_COLOR_BORDER, alpha))
	rl.DrawRectangleLinesEx(
		rl.Rectangle{rect.x+3, rect.y+3, rect.width-6, rect.height-6},
		1,
		HintsFadeColor(UI_COLOR_BORDER_INNER, alpha),
	)
	rl.DrawRectangleRec(
		rl.Rectangle{rect.x+3, rect.y+3, 4, rect.height-6},
		HintsFadeColor(UI_COLOR_GOLD, alpha),
	)
	textX := rect.x+box.pad+8
	titleY := rect.y+box.pad-3
	UIDrawTextLocalized(
		UIFont(),
		def.title,
		rl.Vector2{textX, titleY},
		box.titleSize,
		1,
		HintsFadeColor(UI_COLOR_GOLD, alpha),
	)
	UIDrawWrappedText(
		box.bodyText,
		box.body,
		textX,
		titleY+box.titleSize+4,
		HintsFadeColor(UI_COLOR_TEXT, alpha),
	)
	UIDrawTextLocalized(
		UISmallFont(),
		"Click to dismiss",
		rl.Vector2{textX, rect.y+rect.height-box.pad-box.footerSize-1},
		box.footerSize,
		1,
		HintsFadeColor(UI_COLOR_DIM, alpha),
	)
}

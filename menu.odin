package main

import rl "vendor:raylib"
import "core:fmt"
import "core:math"

MenuConfirm :: enum {
	None,
	Primary,
	Delete,
}

MenuOverlayPage :: enum {
	Root,
	Options,
	Graphics,
	Audio,
	Controls,
	Gameplay,
}

MenuScrollState :: struct {
	row:   int,
	drag:  bool,
	grab:  f32,
	wheel: f32,
}

MenuState :: struct {
	focus:           int,
	confirm:         MenuConfirm,
	pausePage:       MenuOverlayPage,
	volumeDragging:  bool,
	controlDragging: int, // 0 none, otherwise focused control row
	achievementScrollRow:   int,
	achievementScrollDrag:  bool,
	achievementScrollGrab:  f32,
	achievementScrollWheel: f32,
	languageSelectScroll:   MenuScrollState,
	languageScroll:         MenuScrollState,
	lobbyFilter:     int, // 0 all, otherwise APP_MAP_SIZES index+1
	lobbyHideFull:   bool,
	selectedLobby:   int,
}

when MULTIPLAYER {
	MENU_MAIN_LABELS := [5]cstring{"SINGLEPLAYER", "MULTIPLAYER", "ACHIEVEMENTS", "OPTIONS", "QUIT"}
} else {
	MENU_MAIN_LABELS := [4]cstring{"SINGLEPLAYER", "ACHIEVEMENTS", "OPTIONS", "QUIT"}
}
MENU_SINGLE_LABELS := [3]cstring{"NEW GAME", "LOAD GAME", "BACK"}
when MULTIPLAYER {
	MENU_MULTI_LABELS := [3]cstring{"HOST GAME", "JOIN GAME", "BACK"}
	MENU_HOST_LABELS := [3]cstring{"NEW GAME", "LOAD GAME", "BACK"}
}
MENU_OPTIONS_LABELS := [6]cstring{"GRAPHICS", "AUDIO", "CONTROLS", "GAMEPLAY", "LANGUAGE", "BACK"}
MENU_CONTROLS_COUNT :: 5
MENU_CONTROLS_LEGEND_EXTRA :: f32(150)
MENU_CONTROLS_LEGEND_Y :: f32(456)

// --- shared layout -----------------------------------------------------------

MenuScale :: proc() -> f32 {
	return clamp(f32(rl.GetScreenHeight())/800, 0.8, 2)
}

MenuLeft :: proc() -> f32 {
	return 88*MenuScale()
}

MenuMapLabel :: proc(tiles: int) -> cstring {
	for size in APP_MAP_SIZES {
		if size.tiles == tiles do return Loc(size.label)
	}
	return Loc("CUSTOM")
}

when MULTIPLAYER {
	MenuSetupHasRemote :: proc(config: NewGameConfig) -> bool {
		for index in 0..<config.playerCount {
			if _, remote := config.slots[index].(RemotePlayer); remote do return true
		}
		return false
	}
}

MENU_SETUP_DEFAULT_PLAYERS :: APP_DEFAULT_PLAYERS

MenuFillPlayers :: proc(config: ^NewGameConfig, count: int) {
	for config.playerCount < count && config.playerCount < APP_MAX_PLAYERS {
		config.slots[config.playerCount] = AIPlayer{}
		config.playerCount += 1
	}
}

MenuPrepareLocalSetup :: proc(config: ^NewGameConfig) {
	when MULTIPLAYER {
		for index in 0..<KINGDOMS_CAPACITY {
			if _, isRemote := config.slots[index].(RemotePlayer); isRemote {
				config.slots[index] = AIPlayer{}
			}
		}
	}
	when DEMO {
		config.spectator = false
		if config.playerCount > APP_MAX_PLAYERS do config.playerCount = APP_MAX_PLAYERS
	}
	if !config.spectator do config.slots[0] = LocalPlayer{}
	MenuFillPlayers(config, MENU_SETUP_DEFAULT_PLAYERS)
}

when MULTIPLAYER {
	MenuPrepareHostSetup :: proc(config: ^NewGameConfig) {
		MenuFillPlayers(config, MENU_SETUP_DEFAULT_PLAYERS)
		if MenuSetupHasRemote(config^) do return
		start := config.spectator ? 0 : 1
		for index in start..<config.playerCount {
			if _, isAI := config.slots[index].(AIPlayer); isAI {
				config.slots[index] = RemotePlayer{}
				return
			}
		}
	}
}

MenuSetupCanStart :: proc(app: ^App) -> bool {
	if !AppSetupCanStart(app.config) do return false
	when MULTIPLAYER {
		if app.hostSetup && !MenuSetupHasRemote(app.config) do return false
	}
	return true
}

// --- drawing helpers ---------------------------------------------------------

MenuDrawBackdrop :: proc(app: ^App) {
	if app.attract.hasWorld && app.attract.phase != .Inactive {
		AttractDraw(&app.attract)
	} else {
		rl.DrawRectangleGradientV(
			0,
			0,
			rl.GetScreenWidth(),
			rl.GetScreenHeight(),
			rl.Color{17, 20, 28, 255},
			rl.Color{35, 27, 30, 255},
		)
	}
}

MenuDrawSideScrim :: proc() {
	screenWidth := f32(rl.GetScreenWidth())
	rl.DrawRectangleGradientH(
		0,
		0,
		i32(screenWidth*0.72),
		rl.GetScreenHeight(),
		rl.Color{10, 9, 12, 235},
		rl.Color{10, 9, 12, 0},
	)
	rl.DrawRectangle(
		0,
		0,
		rl.GetScreenWidth(),
		rl.GetScreenHeight(),
		rl.Color{10, 9, 12, 34},
	)
}

MenuDrawDim :: proc(alpha: u8) {
	rl.DrawRectangle(0, 0, rl.GetScreenWidth(), rl.GetScreenHeight(), rl.Color{10, 9, 12, alpha})
}

MenuDrawTitle :: proc(text: cstring, x, y, size: f32, color: rl.Color) {
	text := Loc(text)
	offset := 3*MenuScale()
	UIDrawTextLocalized(
		UIMenuFont(),
		text,
		rl.Vector2{x+offset, y+offset},
		size,
		2,
		rl.Color{0, 0, 0, 150},
	)
	UIDrawTextLocalized(UIMenuFont(), text, rl.Vector2{x, y}, size, 2, color)
}

MenuDrawTitleCentered :: proc(text: cstring, centerX, y, size: f32, color: rl.Color) {
	text := Loc(text)
	width := rl.MeasureTextEx(UIMenuFont(), text, size, 2).x
	MenuDrawTitle(text, centerX-width*0.5, y, size, color)
}

MenuText :: proc(text: cstring, x, y, size: f32, color: rl.Color) {
	text := Loc(text)
	UIDrawTextLocalized(UIFont(), text, rl.Vector2{x, y}, size, 1, color)
}

MenuTextRight :: proc(text: cstring, right, y, size: f32, color: rl.Color) {
	text := Loc(text)
	width := rl.MeasureTextEx(UIFont(), text, size, 1).x
	UIDrawTextLocalized(UIFont(), text, rl.Vector2{right-width, y}, size, 1, color)
}

MenuTextCentered :: proc(text: cstring, centerX, y, size: f32, color: rl.Color) {
	text := Loc(text)
	width := rl.MeasureTextEx(UIFont(), text, size, 1).x
	UIDrawTextLocalized(UIFont(), text, rl.Vector2{centerX-width*0.5, y}, size, 1, color)
}

MenuRowBackground :: proc(rect: rl.Rectangle, focused: bool, enabled := true) {
	fill := rl.Color{17, 15, 19, 200}
	border := rl.Color{UI_COLOR_BORDER_INNER.r, UI_COLOR_BORDER_INNER.g, UI_COLOR_BORDER_INNER.b, 70}
	if focused && enabled {
		fill = rl.Color{52, 45, 38, 238}
		border = rl.Color{UI_COLOR_GOLD.r, UI_COLOR_GOLD.g, UI_COLOR_GOLD.b, 200}
	}
	rl.DrawRectangleRec(rect, fill)
	rl.DrawRectangleLinesEx(rect, 1, border)
	if focused && enabled {
		rl.DrawRectangleRec(rl.Rectangle{rect.x, rect.y, 4*MenuScale(), rect.height}, UI_COLOR_GOLD)
	}
}

MenuRowLabel :: proc(rect: rl.Rectangle, label: cstring, color: rl.Color, size: f32) {
	label := Loc(label)
	fit := size
	maxWidth := rect.width-44*MenuScale()
	width := rl.MeasureTextEx(UITitleFont(), label, fit, 1).x
	if maxWidth > 0 && width > maxWidth && width > 0 {
		fit = max(10*MenuScale(), fit*maxWidth/width)
	}
	UIDrawTextEx(
		UITitleFont(),
		label,
		rl.Vector2{rect.x+22*MenuScale(), rect.y+(rect.height-fit)*0.5-1*MenuScale()},
		fit,
		1,
		color,
	)
}

MenuButton :: proc(rect: rl.Rectangle, label: cstring, focused: bool, enabled := true, muted := false) {
	MenuRowBackground(rect, focused, enabled)
	color := enabled ? (muted ? UI_COLOR_DIM : UI_COLOR_TEXT) : UI_COLOR_DISABLED_TEXT
	if focused && enabled do color = UI_COLOR_GOLD
	MenuRowLabel(rect, label, color, 24*MenuScale())
}

MenuSmallButton :: proc(rect: rl.Rectangle, label: cstring, selected: bool, enabled := true) {
	fill := selected ? rl.Color{58, 48, 34, 238} : rl.Color{26, 23, 28, 225}
	border := selected ? UI_COLOR_GOLD : rl.Color{UI_COLOR_BORDER_INNER.r, UI_COLOR_BORDER_INNER.g, UI_COLOR_BORDER_INNER.b, 110}
	color := selected ? UI_COLOR_GOLD : UI_COLOR_TEXT
	if enabled && rl.CheckCollisionPointRec(InputMousePosition(), rect) {
		fill = selected ? rl.Color{74, 60, 38, 245} : rl.Color{42, 37, 44, 240}
		if !selected {
			border = rl.Color{UI_COLOR_GOLD.r, UI_COLOR_GOLD.g, UI_COLOR_GOLD.b, 140}
		}
		color = UI_COLOR_GOLD
	}
	if !enabled {
		fill = UI_COLOR_BUTTON_OFF
		border = UI_COLOR_BORDER
		color = UI_COLOR_DISABLED_TEXT
	}
	rl.DrawRectangleRec(rect, fill)
	rl.DrawRectangleLinesEx(rect, selected ? 2 : 1, border)
	size := 20*MenuScale()
	label := Loc(label)
	maxWidth := rect.width-12*MenuScale()
	width := rl.MeasureTextEx(UIFont(), label, size, 1).x
	if maxWidth > 0 && width > maxWidth && width > 0 {
		size = max(10*MenuScale(), size*maxWidth/width)
		width = rl.MeasureTextEx(UIFont(), label, size, 1).x
	}
	UIDrawTextEx(
		UIFont(),
		label,
		rl.Vector2{rect.x+(rect.width-width)*0.5, rect.y+(rect.height-size)*0.5},
		size,
		1,
		color,
	)
}

MenuActionButton :: proc(rect: rl.Rectangle, label: cstring, primary: bool, enabled := true) {
	hovered := enabled && rl.CheckCollisionPointRec(InputMousePosition(), rect)
	fill := primary ? rl.Color{86, 66, 30, 245} : rl.Color{34, 30, 36, 235}
	border := primary ? UI_COLOR_GOLD : rl.Color{UI_COLOR_BORDER_INNER.r, UI_COLOR_BORDER_INNER.g, UI_COLOR_BORDER_INNER.b, 130}
	color := primary ? rl.Color{246, 218, 144, 255} : UI_COLOR_TEXT
	if hovered {
		fill = primary ? rl.Color{112, 86, 38, 255} : rl.Color{54, 48, 56, 245}
		if !primary do border = UI_COLOR_GOLD
		color = primary ? rl.Color{255, 236, 174, 255} : UI_COLOR_GOLD
	}
	if !enabled {
		fill = UI_COLOR_BUTTON_OFF
		border = UI_COLOR_BORDER
		color = UI_COLOR_DISABLED_TEXT
	}
	rl.DrawRectangleRec(rect, fill)
	rl.DrawRectangleLinesEx(rect, primary ? 2 : 1, border)
	size := 22*MenuScale()
	label := Loc(label)
	maxWidth := rect.width-16*MenuScale()
	width := rl.MeasureTextEx(UITitleFont(), label, size, 1).x
	if maxWidth > 0 && width > maxWidth && width > 0 {
		size = max(11*MenuScale(), size*maxWidth/width)
		width = rl.MeasureTextEx(UITitleFont(), label, size, 1).x
	}
	UIDrawTextEx(
		UITitleFont(),
		label,
		rl.Vector2{rect.x+(rect.width-width)*0.5, rect.y+(rect.height-size)*0.5-1*MenuScale()},
		size,
		1,
		color,
	)
}

MenuToggleControl :: proc(rect: rl.Rectangle, value: bool) {
	MenuSmallButton(rect, value ? "ON" : "OFF", value, true)
}

MenuDrawPanelFrame :: proc(panel: rl.Rectangle) {
	rl.DrawRectangleRec(panel, UI_COLOR_BG)
	rl.DrawRectangleLinesEx(panel, 2, UI_COLOR_BORDER)
	rl.DrawRectangleLinesEx(
		rl.Rectangle{panel.x+3, panel.y+3, panel.width-6, panel.height-6},
		1,
		UI_COLOR_BORDER_INNER,
	)
}

MenuDrawPanelTitle :: proc(title: cstring, panel: rl.Rectangle) {
	s := MenuScale()
	title := Loc(title)
	UIDrawTextLocalized(
		UITitleFont(),
		title,
		rl.Vector2{panel.x+36*s, panel.y+24*s},
		30*s,
		1,
		UI_COLOR_GOLD,
	)
	rl.DrawRectangleRec(
		rl.Rectangle{panel.x+36*s, panel.y+66*s, panel.width-72*s, 1*s},
		UI_COLOR_DIVIDER,
	)
}

// --- input helpers -----------------------------------------------------------

MenuNavVertical :: proc(focus: ^int, count: int) {
	if count <= 0 do return
	if InputKeyPressed(.UP) || InputKeyPressed(.W) {
		focus^ = (focus^+count-1)%count
		AudioPlayHover()
	} else if InputKeyPressed(.DOWN) || InputKeyPressed(.S) {
		focus^ = (focus^+1)%count
		AudioPlayHover()
	}
}

MenuHoverFocus :: proc(rect: rl.Rectangle, index: int, focus: ^int) {
	if focus^ == index do return
	delta := InputMouseDelta()
	if delta.x == 0 && delta.y == 0 do return
	if rl.CheckCollisionPointRec(InputMousePosition(), rect) {
		focus^ = index
		AudioPlayHover()
	}
}

MenuScrollbar :: struct {
	track:     rl.Rectangle,
	thumb:     rl.Rectangle,
	hitTrack:  rl.Rectangle,
	maxScroll: int,
	ok:        bool,
}

MenuScrollbarCompute :: proc(
	track: rl.Rectangle,
	rowsTotal, visibleRows, scrollRow: int,
) -> MenuScrollbar {
	result: MenuScrollbar
	if rowsTotal <= visibleRows || rowsTotal <= 0 do return result
	s := MenuScale()
	result.track = track
	result.hitTrack = rl.Rectangle{track.x-6*s, track.y, track.width+12*s, track.height}
	result.maxScroll = rowsTotal-visibleRows
	progress: f32 = 0
	if result.maxScroll > 0 do progress = clamp(f32(scrollRow)/f32(result.maxScroll), 0, 1)
	thumbH := max(24*s, track.height*f32(visibleRows)/f32(rowsTotal))
	result.thumb = rl.Rectangle{
		track.x,
		track.y+(track.height-thumbH)*progress,
		track.width,
		thumbH,
	}
	result.ok = true
	return result
}

MenuScrollbarThumbToRow :: proc(scrollbar: MenuScrollbar, thumbTop: f32) -> int {
	if !scrollbar.ok || scrollbar.maxScroll <= 0 do return 0
	span := scrollbar.track.height-scrollbar.thumb.height
	if span <= 0 do return 0
	progress := clamp((thumbTop-scrollbar.track.y)/span, 0, 1)
	return clamp(int(progress*f32(scrollbar.maxScroll)+0.5), 0, scrollbar.maxScroll)
}

MenuScrollUpdate :: proc(
	scroll: ^MenuScrollState,
	scrollbar: MenuScrollbar,
	mouse: rl.Vector2,
	hoverRect: rl.Rectangle,
	maxScroll: int,
) {
	if scrollbar.ok {
		if !InputMouseDown(.LEFT) do scroll.drag = false
		if InputMousePressed(.LEFT) && rl.CheckCollisionPointRec(mouse, scrollbar.hitTrack) {
			scroll.drag = true
			if rl.CheckCollisionPointRec(mouse, scrollbar.thumb) {
				scroll.grab = mouse.y-scrollbar.thumb.y
			} else {
				scroll.grab = scrollbar.thumb.height*0.5
			}
		}
		if scroll.drag && InputMouseDown(.LEFT) {
			scroll.row = MenuScrollbarThumbToRow(scrollbar, mouse.y-scroll.grab)
		}
	} else {
		scroll.drag = false
	}
	if rl.CheckCollisionPointRec(mouse, hoverRect) {
		scroll.wheel += InputMouseWheel()
		steps := int(scroll.wheel)
		if steps != 0 {
			scroll.wheel -= f32(steps)
			scroll.row = clamp(scroll.row-steps, 0, maxScroll)
		}
	}
}

MenuScrollFollowFocus :: proc(
	scrollRow: ^int,
	focus, visibleRows, maxScroll: int,
) {
	if focus < scrollRow^ do scrollRow^ = focus
	if focus >= scrollRow^+visibleRows do scrollRow^ = focus-(visibleRows-1)
	scrollRow^ = clamp(scrollRow^, 0, maxScroll)
}

MenuScrollDraw :: proc(scrollbar: MenuScrollbar) {
	if !scrollbar.ok do return
	trackColor := UI_COLOR_BUTTON_OFF
	if rl.CheckCollisionPointRec(InputMousePosition(), scrollbar.hitTrack) {
		trackColor = UI_COLOR_BUTTON
	}
	rl.DrawRectangleRec(scrollbar.track, trackColor)
	rl.DrawRectangleRec(scrollbar.thumb, UI_COLOR_GOLD)
}

MenuConfirmPressed :: proc() -> bool {
	return InputKeyPressed(.ENTER) || InputKeyPressed(.KP_ENTER) || InputKeyPressed(.SPACE)
}

MenuBackPressed :: proc() -> bool {
	return InputKeyPressed(.ESCAPE) || InputKeyPressed(.BACKSPACE)
}

MenuGo :: proc(app: ^App, state: AppState) {
	app.state = state
	app.menu.focus = 0
	app.menu.confirm = .None
	app.menu.pausePage = .Root
	app.menu.volumeDragging = false
	app.menu.controlDragging = 0
	app.menu.achievementScrollRow = 0
	app.menu.achievementScrollDrag = false
	app.menu.achievementScrollGrab = 0
	app.menu.achievementScrollWheel = 0
	app.menu.languageSelectScroll = {}
	app.menu.languageScroll = {}
	AppSetStatus(app, "")
}

MenuBack :: proc(app: ^App) {
	switch app.state {
	case .Singleplayer, .Multiplayer, .Achievements, .Options:
		MenuGo(app, .MainMenu)
	case .HostGame, .JoinGame:
		MenuGo(app, .Multiplayer)
	case .OptionsGraphics, .OptionsAudio, .OptionsControls, .OptionsGameplay, .OptionsLanguage:
		MenuGo(app, .Options)
	case .NewGame:
		MenuGo(app, app.hostSetup ? .HostGame : .Singleplayer)
	case .LoadGame:
		MenuGo(app, app.hostLoad ? .HostGame : .Singleplayer)
	case .LanguageSelect, .MainMenu, .HostStarting, .HostLobby, .Connecting, .Playing:
		app.menu.focus = 0
		app.menu.confirm = .None
		AppSetStatus(app, "")
	}
}

// --- main menu ---------------------------------------------------------------

MenuMainItemRect :: proc(index: int) -> rl.Rectangle {
	s := MenuScale()
	return rl.Rectangle{MenuLeft(), 292*s+f32(index)*64*s, 384*s, 54*s}
}

MenuDrawMain :: proc(app: ^App) {
	s := MenuScale()
	x := MenuLeft()
	MenuDrawTitle("COMPANIA REAL", x, 92*s, 56*s, UI_COLOR_GOLD)
	MenuText(
		"A living world of crowns, colonies and carnage.",
		x+2*s,
		172*s,
		UI_TEXT_SIZE*s,
		UI_COLOR_DIM,
	)
	rl.DrawRectangleRec(
		rl.Rectangle{x, 218*s, 384*s, 2*s},
		rl.Color{UI_COLOR_GOLD.r, UI_COLOR_GOLD.g, UI_COLOR_GOLD.b, 120},
	)
	for label, index in MENU_MAIN_LABELS {
		MenuButton(MenuMainItemRect(index), label, app.menu.focus == index)
	}
}

MenuUpdateMain :: proc(app: ^App) {
	count := len(MENU_MAIN_LABELS)
	MenuNavVertical(&app.menu.focus, count)
	choice := -1
	for index in 0..<count {
		rect := MenuMainItemRect(index)
		MenuHoverFocus(rect, index, &app.menu.focus)
		if AppMenuClicked(rect, true) do choice = index
	}
	if choice < 0 && MenuConfirmPressed() do choice = app.menu.focus
	if choice < 0 do return
	AudioPlayClick()
	switch choice {
	case 0:
		MenuGo(app, .Singleplayer)
	case 1:
		when MULTIPLAYER {
			MenuGo(app, .Multiplayer)
		} else {
			MenuGo(app, .Achievements)
		}
	case 2:
		when MULTIPLAYER {
			MenuGo(app, .Achievements)
		} else {
			MenuGo(app, .Options)
		}
	case 3:
		when MULTIPLAYER {
			MenuGo(app, .Options)
		} else {
			app.quitRequested = true
		}
	case 4:
		app.quitRequested = true
	}
}

// --- overlay menus -----------------------------------------------------------

MenuOverlayAction :: enum {
	None,
	Resume,
	Save,
	Leave,
}

MENU_OVERLAY_BACK_GAP :: f32(20)

MenuOverlayPanelRect :: proc(itemCount: int, extra: f32 = 0) -> rl.Rectangle {
	s := MenuScale()
	screenWidth := f32(rl.GetScreenWidth())
	screenHeight := f32(rl.GetScreenHeight())
	width := min(460*s, screenWidth-40*s)
	height := min((154+f32(itemCount)*58+extra)*s, screenHeight-40*s)
	return rl.Rectangle{(screenWidth-width)*0.5, (screenHeight-height)*0.5, width, height}
}

MenuOverlayItemRect :: proc(panel: rl.Rectangle, index: int, backGap := false) -> rl.Rectangle {
	s := MenuScale()
	offset: f32 = backGap ? MENU_OVERLAY_BACK_GAP*s : 0
	return rl.Rectangle{
		panel.x+44*s,
		panel.y+136*s+f32(index)*58*s+offset,
		panel.width-88*s,
		50*s,
	}
}

MenuDrawOverlayBackDivider :: proc(panel: rl.Rectangle, count: int) {
	s := MenuScale()
	rl.DrawRectangleRec(
		rl.Rectangle{
			panel.x+44*s,
			panel.y+136*s+f32(count-1)*58*s+9*s,
			panel.width-88*s,
			1*s,
		},
		rl.Color{
			UI_COLOR_BORDER_INNER.r,
			UI_COLOR_BORDER_INNER.g,
			UI_COLOR_BORDER_INNER.b,
			90,
		},
	)
}

MenuDrawCenteredOverlay :: proc(panel: rl.Rectangle, title, subtitle: cstring, accent: rl.Color) {
	s := MenuScale()
	MenuDrawDim(175)
	MenuDrawPanelFrame(panel)
	titleText := Loc(title)
	subtitleText := Loc(subtitle)
	centerX := panel.x+panel.width*0.5
	titleSize := 40*s
	titleWidth := rl.MeasureTextEx(UIMenuFont(), titleText, titleSize, 2).x
	titleSpace := panel.width-72*s
	if titleWidth > titleSpace do titleSize *= titleSpace/titleWidth
	MenuDrawTitleCentered(titleText, centerX, panel.y+24*s, titleSize, accent)
	subtitleSize := UI_TEXT_SIZE*s
	subtitleSpace := panel.width-72*s
	if subtitleSpace > 0 {
		subtitleWidth := rl.MeasureTextEx(UIFont(), subtitleText, subtitleSize, 1).x
		if subtitleWidth > subtitleSpace do subtitleSize *= subtitleSpace/subtitleWidth
	}
	MenuTextCentered(subtitleText, centerX, panel.y+78*s, subtitleSize, UI_COLOR_DIM)
	rl.DrawRectangleRec(
		rl.Rectangle{panel.x+36*s, panel.y+112*s, panel.width-72*s, 2*s},
		rl.Color{accent.r, accent.g, accent.b, 120},
	)
}

MenuOverlayUpdateRoot :: proc(app: ^App, showSave: bool) -> (action: MenuOverlayAction, consumedBack: bool) {
	if MenuBackPressed() do return .Resume, true
	count := showSave ? 4 : 3
	panel := MenuOverlayPanelRect(count)
	if app.menu.focus < 0 || app.menu.focus >= count do app.menu.focus = 0
	MenuNavVertical(&app.menu.focus, count)
	for index in 0..<count {
		MenuHoverFocus(MenuOverlayItemRect(panel, index), index, &app.menu.focus)
	}
	choice := -1
	for index in 0..<count {
		if AppMenuClicked(MenuOverlayItemRect(panel, index), true) do choice = index
	}
	if choice < 0 && MenuConfirmPressed() do choice = app.menu.focus
	if choice < 0 do return .None, false
	AudioPlayClick()
	if choice == 0 do return .Resume, false
	if showSave && choice == 1 do return .Save, false
	if choice == (showSave ? 2 : 1) {
		app.menu.pausePage = .Options
		app.menu.focus = 0
		return .None, false
	}
	return .Leave, false
}

MenuOverlayUpdateOptionsPage :: proc(app: ^App) -> (action: MenuOverlayAction, consumedBack: bool) {
	panel := MenuOverlayPanelRect(5, MENU_OVERLAY_BACK_GAP)
	if MenuBackPressed() {
		app.menu.pausePage = .Root
		app.menu.focus = 0
		return .None, true
	}
	if app.menu.focus < 0 || app.menu.focus >= 5 do app.menu.focus = 0
	MenuNavVertical(&app.menu.focus, 5)
	for index in 0..<5 {
		MenuHoverFocus(MenuOverlayItemRect(panel, index, index == 4), index, &app.menu.focus)
	}
	choice := -1
	for index in 0..<5 {
		if AppMenuClicked(MenuOverlayItemRect(panel, index, index == 4), true) do choice = index
	}
	if choice < 0 && MenuConfirmPressed() do choice = app.menu.focus
	if choice < 0 do return .None, false
	AudioPlayClick()
	switch choice {
	case 0:
		app.menu.pausePage = .Graphics
		app.menu.focus = 0
	case 1:
		app.menu.pausePage = .Audio
		app.menu.focus = 0
	case 2:
		app.menu.pausePage = .Controls
		app.menu.focus = 0
	case 3:
		app.menu.pausePage = .Gameplay
		app.menu.focus = 0
	case 4:
		app.menu.pausePage = .Root
		app.menu.focus = 0
	}
	return .None, false
}

MenuOverlayUpdateGraphicsPage :: proc(app: ^App) -> (action: MenuOverlayAction, consumedBack: bool) {
	panel := MenuOverlayPanelRect(3, MENU_OVERLAY_BACK_GAP)
	if MenuBackPressed() {
		AudioPlayClick()
		app.menu.pausePage = .Options
		app.menu.focus = 0
		return .None, true
	}
	if app.menu.focus < 0 || app.menu.focus >= 3 do app.menu.focus = 0
	MenuNavVertical(&app.menu.focus, 3)
	fullscreenRect := MenuOverlayItemRect(panel, 0)
	vsyncRect := MenuOverlayItemRect(panel, 1)
	backRect := MenuOverlayItemRect(panel, 2, true)
	MenuHoverFocus(fullscreenRect, 0, &app.menu.focus)
	MenuHoverFocus(vsyncRect, 1, &app.menu.focus)
	MenuHoverFocus(backRect, 2, &app.menu.focus)
	if AppMenuClicked(backRect, true) || (MenuConfirmPressed() && app.menu.focus == 2) {
		AudioPlayClick()
		app.menu.pausePage = .Options
		app.menu.focus = 0
		return .None, false
	}
	activate := -1
	if AppMenuClicked(fullscreenRect, true) do activate = 0
	if AppMenuClicked(vsyncRect, true) do activate = 1
	if activate < 0 && MenuConfirmPressed() && app.menu.focus < 2 do activate = app.menu.focus
	switch activate {
	case 0:
		app.options.fullscreen = !app.options.fullscreen
		AudioPlayClick()
		OptionsApplyGraphics(app.options)
		OptionsSave(app.options)
	case 1:
		app.options.vsync = !app.options.vsync
		AudioPlayClick()
		OptionsApplyGraphics(app.options)
		OptionsSave(app.options)
	case -1:
	}
	return .None, false
}

MenuOverlayUpdateAudioPage :: proc(app: ^App) -> (action: MenuOverlayAction, consumedBack: bool) {
	panel := MenuOverlayPanelRect(3, MENU_OVERLAY_BACK_GAP)
	if MenuBackPressed() {
		AudioPlayClick()
		app.menu.pausePage = .Options
		app.menu.focus = 0
		return .None, true
	}
	if app.menu.focus < 0 || app.menu.focus >= 3 do app.menu.focus = 0
	MenuNavVertical(&app.menu.focus, 3)
	volumeRow := MenuOverlayItemRect(panel, 0)
	soundsRow := MenuOverlayItemRect(panel, 1)
	backRect := MenuOverlayItemRect(panel, 2, true)
	MenuHoverFocus(volumeRow, 0, &app.menu.focus)
	MenuHoverFocus(soundsRow, 1, &app.menu.focus)
	MenuHoverFocus(backRect, 2, &app.menu.focus)
	if AppMenuClicked(backRect, true) || (MenuConfirmPressed() && app.menu.focus == 2) {
		AudioPlayClick()
		app.menu.pausePage = .Options
		app.menu.focus = 0
		return .None, false
	}
	MenuAudioRowsUpdate(app, volumeRow, soundsRow)
	return .None, false
}

MenuOverlayUpdateControlsPage :: proc(app: ^App) -> (action: MenuOverlayAction, consumedBack: bool) {
	panel := MenuOverlayPanelRect(MENU_CONTROLS_COUNT, MENU_OVERLAY_BACK_GAP+MENU_CONTROLS_LEGEND_EXTRA)
	if MenuBackPressed() {
		AudioPlayClick()
		app.menu.controlDragging = 0
		app.menu.pausePage = .Options
		app.menu.focus = 0
		return .None, true
	}
	if app.menu.focus < 0 || app.menu.focus >= MENU_CONTROLS_COUNT do app.menu.focus = 0
	MenuNavVertical(&app.menu.focus, MENU_CONTROLS_COUNT)
	for index in 0..<MENU_CONTROLS_COUNT {
		MenuHoverFocus(
			MenuOverlayItemRect(panel, index, index == MENU_CONTROLS_COUNT-1),
			index,
			&app.menu.focus,
		)
	}
	backRect := MenuOverlayItemRect(panel, MENU_CONTROLS_COUNT-1, true)
	if AppMenuClicked(backRect, true) ||
		(MenuConfirmPressed() && app.menu.focus == MENU_CONTROLS_COUNT-1) {
		AudioPlayClick()
		app.menu.controlDragging = 0
		app.menu.pausePage = .Options
		app.menu.focus = 0
		return .None, false
	}
	MenuControlsRowsUpdate(
		app,
		MenuOverlayItemRect(panel, 0),
		MenuOverlayItemRect(panel, 1),
		MenuOverlayItemRect(panel, 2),
		MenuOverlayItemRect(panel, 3),
	)
	return .None, false
}

MenuOverlayUpdateGameplayPage :: proc(app: ^App) -> (action: MenuOverlayAction, consumedBack: bool) {
	panel := MenuOverlayPanelRect(2, MENU_OVERLAY_BACK_GAP)
	if MenuBackPressed() {
		AudioPlayClick()
		app.menu.pausePage = .Options
		app.menu.focus = 0
		return .None, true
	}
	if app.menu.focus < 0 || app.menu.focus >= 2 do app.menu.focus = 0
	MenuNavVertical(&app.menu.focus, 2)
	hintsRect := MenuOverlayItemRect(panel, 0)
	backRect := MenuOverlayItemRect(panel, 1, true)
	MenuHoverFocus(hintsRect, 0, &app.menu.focus)
	MenuHoverFocus(backRect, 1, &app.menu.focus)
	if AppMenuClicked(backRect, true) || (MenuConfirmPressed() && app.menu.focus == 1) {
		AudioPlayClick()
		app.menu.pausePage = .Options
		app.menu.focus = 0
		return .None, false
	}
	if AppMenuClicked(hintsRect, true) || (MenuConfirmPressed() && app.menu.focus == 0) {
		HintsToggleOption(app)
		AudioPlayClick()
	}
	return .None, false
}

MenuOverlayUpdate :: proc(app: ^App, showSave: bool) -> (action: MenuOverlayAction, consumedBack: bool) {
	switch app.menu.pausePage {
	case .Root:
		return MenuOverlayUpdateRoot(app, showSave)
	case .Options:
		return MenuOverlayUpdateOptionsPage(app)
	case .Graphics:
		return MenuOverlayUpdateGraphicsPage(app)
	case .Audio:
		return MenuOverlayUpdateAudioPage(app)
	case .Controls:
		return MenuOverlayUpdateControlsPage(app)
	case .Gameplay:
		return MenuOverlayUpdateGameplayPage(app)
	}
	return .None, false
}

MenuDrawOverlayRoot :: proc(app: ^App, title, subtitle, resumeLabel, leaveLabel: cstring, showSave: bool) {
	labels: [4]cstring
	count := 0
	labels[count] = resumeLabel
	count += 1
	if showSave {
		labels[count] = "SAVE GAME"
		count += 1
	}
	labels[count] = "OPTIONS"
	count += 1
	labels[count] = leaveLabel
	count += 1
	panel := MenuOverlayPanelRect(count)
	MenuDrawCenteredOverlay(panel, title, subtitle, UI_COLOR_GOLD)
	for index in 0..<count {
		MenuButton(MenuOverlayItemRect(panel, index), labels[index], app.menu.focus == index)
	}
}

MenuDrawOverlayOptionsPage :: proc(app: ^App) {
	panel := MenuOverlayPanelRect(5, MENU_OVERLAY_BACK_GAP)
	MenuDrawCenteredOverlay(
		panel,
		"OPTIONS",
		"Graphics, audio and control settings.",
		UI_COLOR_GOLD,
	)
	labels := [5]cstring{"GRAPHICS", "AUDIO", "CONTROLS", "GAMEPLAY", "BACK"}
	MenuDrawOverlayBackDivider(panel, 5)
	for label, index in labels {
		MenuButton(
			MenuOverlayItemRect(panel, index, index == 4),
			label,
			app.menu.focus == index,
			true,
			index == 4,
		)
	}
}

MenuDrawOverlayGraphicsPage :: proc(app: ^App) {
	s := MenuScale()
	panel := MenuOverlayPanelRect(3, MENU_OVERLAY_BACK_GAP)
	MenuDrawCenteredOverlay(panel, "GRAPHICS", "Changes apply immediately.", UI_COLOR_GOLD)
	fullscreenRow := MenuOverlayItemRect(panel, 0)
	MenuRowBackground(fullscreenRow, app.menu.focus == 0)
	MenuRowLabel(
		fullscreenRow,
		"FULLSCREEN",
		app.menu.focus == 0 ? UI_COLOR_GOLD : UI_COLOR_TEXT,
		22*s,
	)
	MenuToggleControl(MenuToggleRect(fullscreenRow), app.options.fullscreen)
	vsyncRow := MenuOverlayItemRect(panel, 1)
	MenuRowBackground(vsyncRow, app.menu.focus == 1)
	MenuRowLabel(vsyncRow, "V-SYNC", app.menu.focus == 1 ? UI_COLOR_GOLD : UI_COLOR_TEXT, 22*s)
	MenuToggleControl(MenuToggleRect(vsyncRow), app.options.vsync)
	MenuDrawOverlayBackDivider(panel, 3)
	MenuButton(MenuOverlayItemRect(panel, 2, true), "BACK", app.menu.focus == 2, true, true)
}

MenuDrawOverlayAudioPage :: proc(app: ^App) {
	panel := MenuOverlayPanelRect(3, MENU_OVERLAY_BACK_GAP)
	MenuDrawCenteredOverlay(panel, "AUDIO", "Changes apply immediately.", UI_COLOR_GOLD)
	MenuAudioRowsDraw(app, MenuOverlayItemRect(panel, 0), MenuOverlayItemRect(panel, 1))
	MenuDrawOverlayBackDivider(panel, 3)
	MenuButton(MenuOverlayItemRect(panel, 2, true), "BACK", app.menu.focus == 2, true, true)
}

MenuDrawOverlayControlsPage :: proc(app: ^App) {
	s := MenuScale()
	panel := MenuOverlayPanelRect(MENU_CONTROLS_COUNT, MENU_OVERLAY_BACK_GAP+MENU_CONTROLS_LEGEND_EXTRA)
	MenuDrawCenteredOverlay(
		panel,
		"CONTROLS",
		"Gamepad and control settings.",
		UI_COLOR_GOLD,
	)
	MenuControlsRowsDraw(
		app,
		MenuOverlayItemRect(panel, 0),
		MenuOverlayItemRect(panel, 1),
		MenuOverlayItemRect(panel, 2),
		MenuOverlayItemRect(panel, 3),
	)
	MenuDrawOverlayBackDivider(panel, MENU_CONTROLS_COUNT)
	MenuButton(
		MenuOverlayItemRect(panel, MENU_CONTROLS_COUNT-1, true),
		"BACK",
		app.menu.focus == MENU_CONTROLS_COUNT-1,
		true,
		true,
	)
	MenuControlsLegendDraw(
		panel.x+44*s,
		panel.y+MENU_CONTROLS_LEGEND_Y*s,
		panel.width-88*s,
		12*s,
	)
}

MenuDrawOverlayGameplayPage :: proc(app: ^App) {
	s := MenuScale()
	panel := MenuOverlayPanelRect(2, MENU_OVERLAY_BACK_GAP)
	MenuDrawCenteredOverlay(
		panel,
		"GAMEPLAY",
		"Hints introduce the game in your first matches and retire on their own.",
		UI_COLOR_GOLD,
	)
	hintsRow := MenuOverlayItemRect(panel, 0)
	MenuRowBackground(hintsRow, app.menu.focus == 0)
	MenuRowLabel(
		hintsRow,
		"HINTS",
		app.menu.focus == 0 ? UI_COLOR_GOLD : UI_COLOR_TEXT,
		22*s,
	)
	MenuToggleControl(MenuToggleRect(hintsRow), app.options.hintsEnabled)
	MenuDrawOverlayBackDivider(panel, 2)
	MenuButton(MenuOverlayItemRect(panel, 1, true), "BACK", app.menu.focus == 1, true, true)
}

MenuOverlayDraw :: proc(app: ^App, title, subtitle, resumeLabel, leaveLabel: cstring, showSave: bool) {
	switch app.menu.pausePage {
	case .Root:
		MenuDrawOverlayRoot(app, title, subtitle, resumeLabel, leaveLabel, showSave)
	case .Options:
		MenuDrawOverlayOptionsPage(app)
	case .Graphics:
		MenuDrawOverlayGraphicsPage(app)
	case .Audio:
		MenuDrawOverlayAudioPage(app)
	case .Controls:
		MenuDrawOverlayControlsPage(app)
	case .Gameplay:
		MenuDrawOverlayGameplayPage(app)
	}
}

// --- submenus ----------------------------------------------------------------

MenuSubItemRect :: proc(index, count: int) -> rl.Rectangle {
	s := MenuScale()
	offset: f32 = index == count-1 ? 20*s : 0
	return rl.Rectangle{MenuLeft(), 232*s+f32(index)*64*s+offset, 384*s, 54*s}
}

MenuDrawBackDivider :: proc(count: int) {
	s := MenuScale()
	rl.DrawRectangleRec(
		rl.Rectangle{
			MenuLeft(),
			232*s+f32(count-1)*64*s+9*s,
			384*s,
			1*s,
		},
		rl.Color{
			UI_COLOR_BORDER_INNER.r,
			UI_COLOR_BORDER_INNER.g,
			UI_COLOR_BORDER_INNER.b,
			90,
		},
	)
}

MenuDrawSubmenuHeader :: proc(title: cstring) {
	s := MenuScale()
	x := MenuLeft()
	MenuDrawTitle(title, x, 92*s, 42*s, UI_COLOR_GOLD)
	rl.DrawRectangleRec(
		rl.Rectangle{x, 162*s, 384*s, 2*s},
		rl.Color{UI_COLOR_GOLD.r, UI_COLOR_GOLD.g, UI_COLOR_GOLD.b, 110},
	)
}

MenuDrawSubmenu :: proc(title: cstring, focus: int, labels: []cstring) {
	MenuDrawSubmenuHeader(title)
	count := len(labels)
	for label, index in labels {
		if index == count-1 {
			MenuDrawBackDivider(count)
			MenuButton(MenuSubItemRect(index, count), label, focus == index, true, true)
		} else {
			MenuButton(MenuSubItemRect(index, count), label, focus == index)
		}
	}
}

MenuListChoice :: proc(app: ^App, count: int) -> int {
	MenuNavVertical(&app.menu.focus, count)
	for index in 0..<count {
		MenuHoverFocus(MenuSubItemRect(index, count), index, &app.menu.focus)
	}
	choice := -1
	for index in 0..<count {
		if AppMenuClicked(MenuSubItemRect(index, count), true) do choice = index
	}
	if choice < 0 && MenuConfirmPressed() do choice = app.menu.focus
	if choice >= 0 do AudioPlayClick()
	return choice
}

MenuUpdateSingleplayer :: proc(app: ^App) {
	if MenuBackPressed() {
		MenuBack(app)
		return
	}
	switch MenuListChoice(app, len(MENU_SINGLE_LABELS)) {
	case 0:
		app.hostSetup = false
		MenuPrepareLocalSetup(&app.config)
		MenuGo(app, .NewGame)
	case 1:
		app.hostLoad = false
		AppRefreshSaveSlots(app)
		MenuGo(app, .LoadGame)
	case 2:
		MenuBack(app)
	case -1:
	}
}

when MULTIPLAYER {
	MenuUpdateMultiplayer :: proc(app: ^App) {
		if MenuBackPressed() {
			MenuBack(app)
			return
		}
		switch MenuListChoice(app, len(MENU_MULTI_LABELS)) {
		case 0:
			MenuGo(app, .HostGame)
		case 1:
			app.lobbyCount = 0
			app.menu.selectedLobby = -1
			app.menu.lobbyFilter = 0
			app.menu.lobbyHideFull = false
			MenuGo(app, .JoinGame)
			AppRefreshLobbies(app, false)
		case 2:
			MenuBack(app)
		case -1:
		}
	}

	MenuUpdateHost :: proc(app: ^App) {
		if MenuBackPressed() {
			MenuBack(app)
			return
		}
		switch MenuListChoice(app, len(MENU_HOST_LABELS)) {
		case 0:
			app.hostSetup = true
			MenuPrepareHostSetup(&app.config)
			MenuGo(app, .NewGame)
		case 1:
			app.hostLoad = true
			AppRefreshSaveSlots(app)
			MenuGo(app, .LoadGame)
		case 2:
			MenuBack(app)
		case -1:
		}
	}
}

MenuUpdateOptions :: proc(app: ^App) {
	if MenuBackPressed() {
		MenuBack(app)
		return
	}
	switch MenuListChoice(app, len(MENU_OPTIONS_LABELS)) {
	case 0:
		MenuGo(app, .OptionsGraphics)
	case 1:
		MenuGo(app, .OptionsAudio)
	case 2:
		MenuGo(app, .OptionsControls)
	case 3:
		MenuGo(app, .OptionsGameplay)
	case 4:
		MenuGo(app, .OptionsLanguage)
	case 5:
		MenuBack(app)
	case -1:
	}
}

MenuToggleRect :: proc(row: rl.Rectangle) -> rl.Rectangle {
	s := MenuScale()
	return rl.Rectangle{row.x+row.width-88*s, row.y+(row.height-30*s)*0.5, 68*s, 30*s}
}

MenuDrawGraphics :: proc(app: ^App) {
	s := MenuScale()
	MenuDrawSubmenuHeader("GRAPHICS")
	fullscreenRow := MenuSubItemRect(0, 3)
	MenuRowBackground(fullscreenRow, app.menu.focus == 0)
	MenuRowLabel(
		fullscreenRow,
		"FULLSCREEN",
		app.menu.focus == 0 ? UI_COLOR_GOLD : UI_COLOR_TEXT,
		22*s,
	)
	MenuToggleControl(MenuToggleRect(fullscreenRow), app.options.fullscreen)
	vsyncRow := MenuSubItemRect(1, 3)
	MenuRowBackground(vsyncRow, app.menu.focus == 1)
	MenuRowLabel(vsyncRow, "V-SYNC", app.menu.focus == 1 ? UI_COLOR_GOLD : UI_COLOR_TEXT, 22*s)
	MenuToggleControl(MenuToggleRect(vsyncRow), app.options.vsync)
	MenuDrawBackDivider(3)
	MenuButton(MenuSubItemRect(2, 3), "BACK", app.menu.focus == 2, true, true)
}

MenuUpdateGraphics :: proc(app: ^App) {
	if MenuBackPressed() || AppMenuClicked(MenuSubItemRect(2, 3), true) ||
		(MenuConfirmPressed() && app.menu.focus == 2) {
		AudioPlayClick()
		MenuBack(app)
		return
	}
	MenuNavVertical(&app.menu.focus, 3)
	MenuHoverFocus(MenuSubItemRect(0, 3), 0, &app.menu.focus)
	MenuHoverFocus(MenuSubItemRect(1, 3), 1, &app.menu.focus)
	activate := -1
	if AppMenuClicked(MenuSubItemRect(0, 3), true) do activate = 0
	if AppMenuClicked(MenuSubItemRect(1, 3), true) do activate = 1
	if activate < 0 && MenuConfirmPressed() && app.menu.focus < 2 do activate = app.menu.focus
	switch activate {
	case 0:
		app.options.fullscreen = !app.options.fullscreen
		AudioPlayClick()
		OptionsApplyGraphics(app.options)
		OptionsSave(app.options)
	case 1:
		app.options.vsync = !app.options.vsync
		AudioPlayClick()
		OptionsApplyGraphics(app.options)
		OptionsSave(app.options)
	case -1:
	}
}

MenuVolumeTrackRect :: proc(row: rl.Rectangle) -> rl.Rectangle {
	s := MenuScale()
	return rl.Rectangle{
		row.x+row.width-182*s,
		row.y+(row.height-8*s)*0.5,
		102*s,
		8*s,
	}
}

MenuAudioRowsDraw :: proc(app: ^App, volumeRow, soundsRow: rl.Rectangle) {
	s := MenuScale()
	MenuRowBackground(volumeRow, app.menu.focus == 0)
	MenuRowLabel(
		volumeRow,
		"MASTER VOLUME",
		app.menu.focus == 0 ? UI_COLOR_GOLD : UI_COLOR_TEXT,
		20*s,
	)
	track := MenuVolumeTrackRect(volumeRow)
	rl.DrawRectangleRec(track, UI_COLOR_BUTTON_OFF)
	rl.DrawRectangleRec(
		rl.Rectangle{track.x, track.y, track.width*app.options.masterVolume, track.height},
		UI_COLOR_GOLD,
	)
	knobX := track.x+track.width*app.options.masterVolume-4*s
	rl.DrawRectangleRec(
		rl.Rectangle{knobX, track.y-4*s, 8*s, track.height+8*s},
		rl.Color{255, 226, 150, 255},
	)
	percent := fmt.ctprintf("%d%%", int(math.round(app.options.masterVolume*100)))
	MenuTextRight(
		percent,
		volumeRow.x+volumeRow.width-18*s,
		volumeRow.y+(volumeRow.height-20*s)*0.5,
		20*s,
		UI_COLOR_TEXT,
	)

	MenuRowBackground(soundsRow, app.menu.focus == 1)
	MenuRowLabel(
		soundsRow,
		"INTERFACE SOUNDS",
		app.menu.focus == 1 ? UI_COLOR_GOLD : UI_COLOR_TEXT,
		20*s,
	)
	MenuToggleControl(MenuToggleRect(soundsRow), app.options.uiSounds)
}

MenuAudioRowsUpdate :: proc(app: ^App, volumeRow, soundsRow: rl.Rectangle) {
	s := MenuScale()
	track := MenuVolumeTrackRect(volumeRow)
	area := rl.Rectangle{track.x-14*s, volumeRow.y, track.width+28*s, volumeRow.height}
	if InputMousePressed(.LEFT) && rl.CheckCollisionPointRec(InputMousePosition(), area) {
		app.menu.volumeDragging = true
	}
	if app.menu.volumeDragging {
		if InputMouseDown(.LEFT) {
			value := clamp((InputMousePosition().x-track.x)/track.width, 0, 1)
			if value != app.options.masterVolume {
				app.options.masterVolume = value
				AudioApplyOptions(app.options)
			}
		} else {
			app.menu.volumeDragging = false
			OptionsSave(app.options)
		}
	}
	if app.menu.focus == 0 {
		step: f32 = 0
		if InputKeyPressed(.LEFT) do step = -OPTIONS_VOLUME_STEP
		if InputKeyPressed(.RIGHT) do step = OPTIONS_VOLUME_STEP
		if step != 0 {
			app.options.masterVolume = clamp(app.options.masterVolume+step, 0, 1)
			AudioApplyOptions(app.options)
			OptionsSave(app.options)
			AudioPlayClick()
		}
	}
	if AppMenuClicked(soundsRow, true) || (MenuConfirmPressed() && app.menu.focus == 1) {
		app.options.uiSounds = !app.options.uiSounds
		AudioApplyOptions(app.options)
		AudioPlayClick()
		OptionsSave(app.options)
	}
}

MenuDrawAudio :: proc(app: ^App) {
	MenuDrawSubmenuHeader("AUDIO")
	MenuAudioRowsDraw(app, MenuSubItemRect(0, 3), MenuSubItemRect(1, 3))
	MenuDrawBackDivider(3)
	MenuButton(MenuSubItemRect(2, 3), "BACK", app.menu.focus == 2, true, true)
}

MenuUpdateAudio :: proc(app: ^App) {
	if MenuBackPressed() || AppMenuClicked(MenuSubItemRect(2, 3), true) ||
		(MenuConfirmPressed() && app.menu.focus == 2) {
		AudioPlayClick()
		MenuBack(app)
		return
	}
	MenuNavVertical(&app.menu.focus, 3)
	MenuHoverFocus(MenuSubItemRect(0, 3), 0, &app.menu.focus)
	MenuHoverFocus(MenuSubItemRect(1, 3), 1, &app.menu.focus)
	MenuAudioRowsUpdate(app, MenuSubItemRect(0, 3), MenuSubItemRect(1, 3))
}

MenuControlSliderRowDraw :: proc(
	app: ^App,
	row: rl.Rectangle,
	focusIndex: int,
	label: cstring,
	value, minValue, maxValue: f32,
) {
	s := MenuScale()
	focused := app.menu.focus == focusIndex
	MenuRowBackground(row, focused)
	MenuRowLabel(row, label, focused ? UI_COLOR_GOLD : UI_COLOR_TEXT, 18*s)
	track := MenuVolumeTrackRect(row)
	fraction := clamp((value-minValue)/(maxValue-minValue), 0, 1)
	rl.DrawRectangleRec(track, UI_COLOR_BUTTON_OFF)
	rl.DrawRectangleRec(
		rl.Rectangle{track.x, track.y, track.width*fraction, track.height},
		UI_COLOR_GOLD,
	)
	knobX := track.x+track.width*fraction-4*s
	rl.DrawRectangleRec(
		rl.Rectangle{knobX, track.y-4*s, 8*s, track.height+8*s},
		rl.Color{255, 226, 150, 255},
	)
	percent := fmt.ctprintf("%d%%", int(math.round(value*100)))
	MenuTextRight(
		percent,
		row.x+row.width-18*s,
		row.y+(row.height-20*s)*0.5,
		20*s,
		UI_COLOR_TEXT,
	)
}

MenuControlsRowsDraw :: proc(app: ^App, gamepadRow, cursorRow, cameraRow, deadzoneRow: rl.Rectangle) {
	s := MenuScale()
	MenuRowBackground(gamepadRow, app.menu.focus == 0)
	MenuRowLabel(
		gamepadRow,
		"GAMEPAD",
		app.menu.focus == 0 ? UI_COLOR_GOLD : UI_COLOR_TEXT,
		18*s,
	)
	MenuToggleControl(MenuToggleRect(gamepadRow), app.options.gamepadEnabled)
	MenuControlSliderRowDraw(
		app,
		cursorRow,
		1,
		"CURSOR SPEED",
		app.options.gamepadCursorSpeed,
		OPTIONS_CURSOR_SPEED_MIN,
		OPTIONS_CURSOR_SPEED_MAX,
	)
	MenuControlSliderRowDraw(
		app,
		cameraRow,
		2,
		"CAMERA SPEED",
		app.options.gamepadCameraSpeed,
		OPTIONS_CAMERA_SPEED_MIN,
		OPTIONS_CAMERA_SPEED_MAX,
	)
	MenuControlSliderRowDraw(
		app,
		deadzoneRow,
		3,
		"STICK DEADZONE",
		app.options.gamepadDeadzone,
		OPTIONS_DEADZONE_MIN,
		OPTIONS_DEADZONE_MAX,
	)
}

MenuControlSliderUpdate :: proc(
	app: ^App,
	focusIndex: int,
	row: rl.Rectangle,
	value: ^f32,
	minValue, maxValue, step: f32,
) {
	s := MenuScale()
	track := MenuVolumeTrackRect(row)
	area := rl.Rectangle{track.x-14*s, row.y, track.width+28*s, row.height}
	if InputMousePressed(.LEFT) && rl.CheckCollisionPointRec(InputMousePosition(), area) {
		app.menu.controlDragging = focusIndex
	}
	if app.menu.controlDragging == focusIndex {
		if InputMouseDown(.LEFT) {
			fraction := clamp((InputMousePosition().x-track.x)/track.width, 0, 1)
			value^ = minValue+(maxValue-minValue)*fraction
		} else {
			app.menu.controlDragging = 0
			OptionsSave(app.options)
		}
	}
	if app.menu.focus == focusIndex {
		direction: f32 = 0
		if InputKeyPressed(.LEFT) do direction = -1
		if InputKeyPressed(.RIGHT) do direction = 1
		if direction != 0 {
			value^ = clamp(value^+direction*step, minValue, maxValue)
			AudioPlayClick()
			OptionsSave(app.options)
		}
	}
}

MenuControlsRowsUpdate :: proc(app: ^App, gamepadRow, cursorRow, cameraRow, deadzoneRow: rl.Rectangle) {
	if AppMenuClicked(gamepadRow, true) || (MenuConfirmPressed() && app.menu.focus == 0) {
		app.options.gamepadEnabled = !app.options.gamepadEnabled
		AudioPlayClick()
		OptionsSave(app.options)
	}
	MenuControlSliderUpdate(
		app,
		1,
		cursorRow,
		&app.options.gamepadCursorSpeed,
		OPTIONS_CURSOR_SPEED_MIN,
		OPTIONS_CURSOR_SPEED_MAX,
		OPTIONS_SPEED_STEP,
	)
	MenuControlSliderUpdate(
		app,
		2,
		cameraRow,
		&app.options.gamepadCameraSpeed,
		OPTIONS_CAMERA_SPEED_MIN,
		OPTIONS_CAMERA_SPEED_MAX,
		OPTIONS_SPEED_STEP,
	)
	MenuControlSliderUpdate(
		app,
		3,
		deadzoneRow,
		&app.options.gamepadDeadzone,
		OPTIONS_DEADZONE_MIN,
		OPTIONS_DEADZONE_MAX,
		OPTIONS_DEADZONE_STEP,
	)
}

MenuControlsLegendDraw :: proc(x, y, width, size: f32) {
	s := MenuScale()
	columnGap := 14*s
	columnWidth := (width-columnGap)*0.5
	rightX := x+columnWidth+columnGap
	lineHeight := size+4*s
	MenuText("GAMEPAD CONTROLS", x, y, size, UI_COLOR_GOLD)
	MenuText("KEYBOARD & MOUSE", rightX, y, size, UI_COLOR_GOLD)
	gamepadLines := [7]cstring{
		"LEFT STICK  Camera",
		"RIGHT STICK  Cursor",
		"TRIGGERS  Zoom",
		"A  Select / confirm",
		"B  Back / cancel",
		"Y  Inspect tile",
		"START  Pause / menu",
	}
	mouseLines := [7]cstring{
		"WASD  Move camera",
		"WHEEL  Zoom",
		"LEFT CLICK  Select",
		"RIGHT CLICK  Inspect",
		"MIDDLE DRAG  Pan",
		"ENTER/ESC  Confirm/Back",
		"SHIFT  x10 conversion",
	}
	for index in 0..<len(gamepadLines) {
		lineY := y+lineHeight*f32(index+1)
		MenuText(gamepadLines[index], x, lineY, size, UI_COLOR_DIM)
		MenuText(mouseLines[index], rightX, lineY, size, UI_COLOR_DIM)
	}
}

MenuDrawControls :: proc(app: ^App) {
	s := MenuScale()
	count := MENU_CONTROLS_COUNT
	MenuDrawSubmenuHeader("CONTROLS")
	MenuControlsRowsDraw(
		app,
		MenuSubItemRect(0, count),
		MenuSubItemRect(1, count),
		MenuSubItemRect(2, count),
		MenuSubItemRect(3, count),
	)
	MenuDrawBackDivider(count)
	MenuButton(MenuSubItemRect(count-1, count), "BACK", app.menu.focus == count-1, true, true)
	MenuControlsLegendDraw(MenuLeft(), 592*s, 640*s, 14*s)
}

MenuUpdateControls :: proc(app: ^App) {
	if MenuBackPressed() || AppMenuClicked(MenuSubItemRect(MENU_CONTROLS_COUNT-1, MENU_CONTROLS_COUNT), true) ||
		(MenuConfirmPressed() && app.menu.focus == MENU_CONTROLS_COUNT-1) {
		AudioPlayClick()
		app.menu.controlDragging = 0
		MenuBack(app)
		return
	}
	MenuNavVertical(&app.menu.focus, MENU_CONTROLS_COUNT)
	for index in 0..<MENU_CONTROLS_COUNT {
		MenuHoverFocus(MenuSubItemRect(index, MENU_CONTROLS_COUNT), index, &app.menu.focus)
	}
	MenuControlsRowsUpdate(
		app,
		MenuSubItemRect(0, MENU_CONTROLS_COUNT),
		MenuSubItemRect(1, MENU_CONTROLS_COUNT),
		MenuSubItemRect(2, MENU_CONTROLS_COUNT),
		MenuSubItemRect(3, MENU_CONTROLS_COUNT),
	)
}

MenuDrawGameplay :: proc(app: ^App) {
	s := MenuScale()
	MenuDrawSubmenuHeader("GAMEPLAY")
	hintsRow := MenuSubItemRect(0, 2)
	MenuRowBackground(hintsRow, app.menu.focus == 0)
	MenuRowLabel(hintsRow, "HINTS", app.menu.focus == 0 ? UI_COLOR_GOLD : UI_COLOR_TEXT, 22*s)
	MenuToggleControl(MenuToggleRect(hintsRow), app.options.hintsEnabled)
	MenuText(
		"Hints appear during your first matches and retire on their own.",
		MenuLeft(),
		404*s,
		14*s,
		UI_COLOR_DIM,
	)
	MenuDrawBackDivider(2)
	MenuButton(MenuSubItemRect(1, 2), "BACK", app.menu.focus == 1, true, true)
}

MenuUpdateGameplay :: proc(app: ^App) {
	if MenuBackPressed() || AppMenuClicked(MenuSubItemRect(1, 2), true) ||
		(MenuConfirmPressed() && app.menu.focus == 1) {
		AudioPlayClick()
		MenuBack(app)
		return
	}
	MenuNavVertical(&app.menu.focus, 2)
	MenuHoverFocus(MenuSubItemRect(0, 2), 0, &app.menu.focus)
	MenuHoverFocus(MenuSubItemRect(1, 2), 1, &app.menu.focus)
	if AppMenuClicked(MenuSubItemRect(0, 2), true) ||
		(MenuConfirmPressed() && app.menu.focus == 0) {
		HintsToggleOption(app)
		AudioPlayClick()
	}
}

MenuChooseLanguage :: proc(app: ^App, code: string) {
	OptionsSetLanguage(&app.options, code)
	OptionsSave(app.options)
	LocSetActiveCode(code)
	AppSetStatus(app, "")
}

LanguageSelectVisibleRows :: proc(panel: rl.Rectangle) -> int {
	s := MenuScale()
	if s <= 0 do return 1
	return max(int((panel.height/s-154)/58+0.001), 1)
}

LanguageSelectScrollbarTrack :: proc(panel: rl.Rectangle, visibleRows: int) -> rl.Rectangle {
	s := MenuScale()
	return rl.Rectangle{
		panel.x+panel.width-26*s,
		panel.y+136*s,
		6*s,
		f32(visibleRows)*58*s-8*s,
	}
}

LanguageMenuVisibleRows :: proc(count: int) -> int {
	s := MenuScale()
	if s <= 0 do return 1
	screenH := f32(rl.GetScreenHeight())
	rows := int((screenH-28*s-232*s)/(64*s)+0.001)
	return clamp(rows, 1, max(count, 1))
}

LanguageMenuItemRect :: proc(index, count, scrollRow: int) -> rl.Rectangle {
	s := MenuScale()
	offset: f32 = index == count-1 ? 20*s : 0
	row := index-scrollRow
	return rl.Rectangle{MenuLeft(), 232*s+f32(row)*64*s+offset, 384*s, 54*s}
}

LanguageMenuScrollbarTrack :: proc(visibleRows: int) -> rl.Rectangle {
	s := MenuScale()
	return rl.Rectangle{
		MenuLeft()+384*s+14*s,
		232*s,
		6*s,
		f32(visibleRows)*64*s-10*s,
	}
}

MenuUpdateLanguageSelect :: proc(app: ^App) {
	count := LocCount()
	if count <= 0 do return
	panel := MenuOverlayPanelRect(count)
	visible := max(min(LanguageSelectVisibleRows(panel), count), 1)
	maxScroll := max(count-visible, 0)
	scroll := &app.menu.languageSelectScroll
	scroll.row = clamp(scroll.row, 0, maxScroll)
	mouse := InputMousePosition()
	scrollbar := MenuScrollbarCompute(
		LanguageSelectScrollbarTrack(panel, visible),
		count,
		visible,
		scroll.row,
	)
	MenuScrollUpdate(scroll, scrollbar, mouse, panel, maxScroll)
	if app.menu.focus < 0 || app.menu.focus >= count do app.menu.focus = 0
	if app.menu.focus < scroll.row || app.menu.focus >= scroll.row+visible {
		app.menu.focus = min(scroll.row, count-1)
	}
	MenuNavVertical(&app.menu.focus, count)
	MenuScrollFollowFocus(&scroll.row, app.menu.focus, visible, maxScroll)
	choice := -1
	if !scroll.drag {
		for row in 0..<visible {
			index := scroll.row+row
			if index >= count do break
			rect := MenuOverlayItemRect(panel, row)
			MenuHoverFocus(rect, index, &app.menu.focus)
			if AppMenuClicked(rect, true) do choice = index
		}
	}
	if choice < 0 && MenuConfirmPressed() do choice = app.menu.focus
	if choice < 0 do return
	AudioPlayClick()
	code := LocCodeAt(choice)
	OptionsSetLanguage(&app.options, code)
	OptionsSave(app.options)
	LocSetActiveCode(code)
	app.menu.focus = 0
	AppSetStatus(app, "")
	app.state = .MainMenu
}

MenuDrawLanguageSelect :: proc(app: ^App) {
	MenuDrawBackdrop(app)
	count := LocCount()
	panel := MenuOverlayPanelRect(max(count, 1))
	MenuDrawCenteredOverlay(
		panel,
		"SELECT LANGUAGE",
		"Choose the language you want to play in.",
		UI_COLOR_GOLD,
	)
	if count <= 0 do return
	visible := max(min(LanguageSelectVisibleRows(panel), count), 1)
	maxScroll := max(count-visible, 0)
	scrollRow := clamp(app.menu.languageSelectScroll.row, 0, maxScroll)
	for row in 0..<visible {
		index := scrollRow+row
		if index >= count do break
		MenuButton(
			MenuOverlayItemRect(panel, row),
			UITextCString(LocNameAt(index)),
			app.menu.focus == index,
		)
	}
	scrollbar := MenuScrollbarCompute(
		LanguageSelectScrollbarTrack(panel, visible),
		count,
		visible,
		scrollRow,
	)
	MenuScrollDraw(scrollbar)
}

MenuUpdateLanguage :: proc(app: ^App) {
	count := LocCount()+1
	if MenuBackPressed() {
		AudioPlayClick()
		MenuBack(app)
		return
	}
	visible := LanguageMenuVisibleRows(count)
	maxScroll := max(count-visible, 0)
	scroll := &app.menu.languageScroll
	scroll.row = clamp(scroll.row, 0, maxScroll)
	mouse := InputMousePosition()
	s := MenuScale()
	hoverRect := rl.Rectangle{
		MenuLeft()-10*s,
		210*s,
		384*s+40*s,
		f32(rl.GetScreenHeight())-210*s,
	}
	scrollbar := MenuScrollbarCompute(
		LanguageMenuScrollbarTrack(visible),
		count,
		visible,
		scroll.row,
	)
	MenuScrollUpdate(scroll, scrollbar, mouse, hoverRect, maxScroll)
	if app.menu.focus < 0 || app.menu.focus >= count do app.menu.focus = 0
	if app.menu.focus < scroll.row || app.menu.focus >= scroll.row+visible {
		app.menu.focus = min(scroll.row, count-1)
	}
	MenuNavVertical(&app.menu.focus, count)
	MenuScrollFollowFocus(&scroll.row, app.menu.focus, visible, maxScroll)
	choice := -1
	if !scroll.drag {
		for row in 0..<visible {
			index := scroll.row+row
			if index >= count do break
			rect := LanguageMenuItemRect(index, count, scroll.row)
			MenuHoverFocus(rect, index, &app.menu.focus)
			if AppMenuClicked(rect, true) do choice = index
		}
	}
	if choice < 0 && MenuConfirmPressed() do choice = app.menu.focus
	if choice < 0 do return
	AudioPlayClick()
	if choice == count-1 {
		MenuBack(app)
		return
	}
	MenuChooseLanguage(app, LocCodeAt(choice))
}

MenuDrawLanguage :: proc(app: ^App) {
	s := MenuScale()
	count := LocCount()+1
	MenuDrawSubmenuHeader("LANGUAGE")
	visible := LanguageMenuVisibleRows(count)
	maxScroll := max(count-visible, 0)
	scrollRow := clamp(app.menu.languageScroll.row, 0, maxScroll)
	selectedCode := OptionsLanguageCode(&app.options)
	for row in 0..<visible {
		index := scrollRow+row
		if index >= count do break
		rect := LanguageMenuItemRect(index, count, scrollRow)
		focused := app.menu.focus == index
		if index == count-1 {
			rl.DrawRectangleRec(
				rl.Rectangle{MenuLeft(), rect.y-11*s, 384*s, 1*s},
				rl.Color{
					UI_COLOR_BORDER_INNER.r,
					UI_COLOR_BORDER_INNER.g,
					UI_COLOR_BORDER_INNER.b,
					90,
				},
			)
			MenuButton(rect, "BACK", focused, true, true)
			continue
		}
		MenuRowBackground(rect, focused)
		MenuRowLabel(
			rect,
			UITextCString(LocNameAt(index)),
			focused ? UI_COLOR_GOLD : UI_COLOR_TEXT,
			22*s,
		)
		if LocCodeAt(index) == selectedCode {
			MenuTextRight(
				"SELECTED",
				rect.x+rect.width-16*s,
				rect.y+(rect.height-14*s)*0.5,
				14*s,
				UI_COLOR_GOLD,
			)
		}
	}
	scrollbar := MenuScrollbarCompute(
		LanguageMenuScrollbarTrack(visible),
		count,
		visible,
		scrollRow,
	)
	MenuScrollDraw(scrollbar)
}

// --- new game setup ----------------------------------------------------------

SetupLayout :: struct {
	panel:      rl.Rectangle,
	leftX:      f32,
	rightX:     f32,
	rightWidth: f32,
	top:        f32,
	scale:      f32,
}

MenuSetupLayout :: proc() -> SetupLayout {
	s := MenuScale()
	screenWidth := f32(rl.GetScreenWidth())
	screenHeight := f32(rl.GetScreenHeight())
	width := min(960*s, screenWidth-40*s)
	height := min(580*s, screenHeight-40*s)
	panel := rl.Rectangle{(screenWidth-width)*0.5, (screenHeight-height)*0.5, width, height}
	pad := 36*s
	rightWidth := 370*s
	return SetupLayout {
		panel = panel,
		leftX = panel.x+pad,
		rightX = panel.x+panel.width-pad-rightWidth,
		rightWidth = rightWidth,
		top = panel.y+88*s,
		scale = s,
	}
}

MenuSetupMapRect :: proc(layout: SetupLayout, index: int) -> rl.Rectangle {
	s := layout.scale
	return rl.Rectangle{layout.leftX+f32(index)*146*s, layout.top+26*s, 138*s, 40*s}
}

MenuSetupKindRect :: proc(layout: SetupLayout, index: int) -> rl.Rectangle {
	s := layout.scale
	return rl.Rectangle{layout.leftX+f32(index)*146*s, layout.top+108*s, 138*s, 40*s}
}

MenuSetupNewSeedRect :: proc(layout: SetupLayout) -> rl.Rectangle {
	s := layout.scale
	return rl.Rectangle{layout.leftX+180*s, layout.top+182*s, 140*s, 38*s}
}

MenuSetupColorRect :: proc(layout: SetupLayout, index: int) -> rl.Rectangle {
	s := layout.scale
	return rl.Rectangle{layout.leftX+f32(index)*44*s, layout.top+266*s, 38*s, 38*s}
}

MenuSetupSpectateRect :: proc(layout: SetupLayout) -> rl.Rectangle {
	s := layout.scale
	return rl.Rectangle{layout.leftX, layout.top+326*s, 170*s, 40*s}
}

MenuSetupPlayerRowRect :: proc(layout: SetupLayout, index: int) -> rl.Rectangle {
	s := layout.scale
	return rl.Rectangle{
		layout.rightX,
		layout.top+30*s+f32(index)*52*s,
		layout.rightWidth,
		46*s,
	}
}

MenuSetupPlayerRoleRect :: proc(row: rl.Rectangle) -> rl.Rectangle {
	s := MenuScale()
	return rl.Rectangle{row.x+row.width-200*s, row.y+7*s, 110*s, 32*s}
}

MenuSetupPlayerRemoveRect :: proc(row: rl.Rectangle) -> rl.Rectangle {
	s := MenuScale()
	return rl.Rectangle{row.x+row.width-40*s, row.y+7*s, 32*s, 32*s}
}

MenuSetupAddRect :: proc(layout: SetupLayout) -> rl.Rectangle {
	s := layout.scale
	return rl.Rectangle{
		layout.rightX,
		layout.top+30*s+f32(APP_MAX_PLAYERS)*52*s+4*s,
		160*s,
		38*s,
	}
}

MenuSetupStartRect :: proc(layout: SetupLayout) -> rl.Rectangle {
	s := layout.scale
	return rl.Rectangle{layout.panel.x+36*s, layout.panel.y+layout.panel.height-62*s, 210*s, 46*s}
}

MenuSetupBackRect :: proc(layout: SetupLayout) -> rl.Rectangle {
	s := layout.scale
	return rl.Rectangle{layout.panel.x+36*s+222*s, layout.panel.y+layout.panel.height-62*s, 120*s, 46*s}
}

MenuDrawSetup :: proc(app: ^App) {
	layout := MenuSetupLayout()
	s := layout.scale
	panel := layout.panel
	MenuDrawPanelFrame(panel)
	title: cstring = "NEW GAME"
	when MULTIPLAYER {
		if app.hostSetup do title = "HOST GAME"
	}
	MenuDrawPanelTitle(title, panel)

	left := layout.leftX
	top := layout.top
	MenuText("WORLD", left, top, 18*s, UI_COLOR_GOLD)
	for index in 0..<len(APP_MAP_SIZES) {
		MenuSmallButton(
			MenuSetupMapRect(layout, index),
			fmt.ctprintf("%s %d", APP_MAP_SIZES[index].label, APP_MAP_SIZES[index].tiles),
			app.config.mapSizeIndex == index,
		)
	}
	MenuText("GENERATION", left, top+82*s, 18*s, UI_COLOR_GOLD)
	for index in 0..<len(WorldGenerationKind) {
		MenuSmallButton(
			MenuSetupKindRect(layout, index),
			WORLD_GENERATION_KIND_LABELS[index],
			app.config.generationKind == WorldGenerationKind(index),
		)
	}
	MenuText("SEED", left, top+166*s, 18*s, UI_COLOR_GOLD)
	MenuText(
		fmt.ctprintf("%08X", u32(app.config.seed&0xFFFFFFFF)),
		left+2*s,
		top+190*s,
		20*s,
		UI_COLOR_TEXT,
	)
	MenuSmallButton(MenuSetupNewSeedRect(layout), "NEW SEED", false)
	MenuText("COLOUR", left, top+240*s, 18*s, UI_COLOR_GOLD)
	if app.config.spectator {
		MenuText("Spectating has no colour.", left, top+272*s, 18*s, UI_COLOR_DIM)
	} else {
		for color, index in KINGDOM_COLOR_PALETTE {
			rect := MenuSetupColorRect(layout, index)
			hovered := rl.CheckCollisionPointRec(InputMousePosition(), rect)
			rl.DrawRectangleRec(rect, color)
			rl.DrawRectangleLinesEx(
				rect,
				hovered || app.config.colorIndex == index ? 2 : 1,
				UI_COLOR_BORDER,
			)
			if app.config.colorIndex == index {
				rl.DrawRectangleLinesEx(
					rl.Rectangle{rect.x-3*s, rect.y-3*s, rect.width+6*s, rect.height+6*s},
					1,
					UI_COLOR_GOLD,
				)
			}
		}
	}
	when !DEMO {
		MenuSmallButton(
			MenuSetupSpectateRect(layout),
			app.config.spectator ? "SPECTATING" : "SPECTATE",
			app.config.spectator,
		)
	}

	right := layout.rightX
	MenuText(
		fmt.ctprintf("PLAYERS   %d/%d", app.config.playerCount, APP_MAX_PLAYERS),
		right,
		top,
		18*s,
		UI_COLOR_GOLD,
	)
	colors: [KINGDOMS_CAPACITY]rl.Color
	local := app.config.spectator ? -1 : 0
	AssignKingdomColors(
		local,
		KINGDOM_COLOR_PALETTE[clamp(app.config.colorIndex, 0, len(KINGDOM_COLOR_PALETTE)-1)],
		&colors,
	)
	for index in 0..<app.config.playerCount {
		row := MenuSetupPlayerRowRect(layout, index)
		rl.DrawRectangleRec(row, UI_COLOR_BUTTON_OFF)
		rl.DrawRectangleLinesEx(row, 1, UI_COLOR_BORDER)
		swatch := rl.Rectangle{row.x+12*s, row.y+11*s, 24*s, 24*s}
		rl.DrawRectangleRec(swatch, colors[index])
		rl.DrawRectangleLinesEx(swatch, 1, UI_COLOR_BORDER)
		localSlot := !app.config.spectator && index == 0
		name := localSlot ? "YOU" : fmt.ctprintf("PLAYER %d", index+1)
		MenuText(
			name,
			row.x+46*s,
			row.y+(row.height-20*s)*0.5,
			20*s,
			localSlot ? UI_COLOR_GOLD : UI_COLOR_TEXT,
		)
		roleRect := MenuSetupPlayerRoleRect(row)
		if localSlot {
			MenuSmallButton(roleRect, "LOCAL", false, false)
		} else {
			when MULTIPLAYER {
				if app.hostSetup {
					_, isRemote := app.config.slots[index].(RemotePlayer)
					MenuSmallButton(roleRect, isRemote ? "REMOTE" : "AI", isRemote)
				} else {
					MenuSmallButton(roleRect, "AI", false, false)
				}
			} else {
				MenuSmallButton(roleRect, "AI", false, false)
			}
		}
		if !localSlot && app.config.playerCount > 1 {
			MenuSmallButton(MenuSetupPlayerRemoveRect(row), "X", false)
		}
	}
	MenuSmallButton(
		MenuSetupAddRect(layout),
		"ADD PLAYER",
		false,
		app.config.playerCount < APP_MAX_PLAYERS,
	)
	hintY := top+292*s
	if app.config.playerCount < 2 {
		MenuText("A match needs at least two realms.", right, hintY, 18*s, UI_COLOR_ATTACK)
	} else {
		when MULTIPLAYER {
			if app.hostSetup && !MenuSetupHasRemote(app.config) {
				MenuText("Mark a seat REMOTE to host online.", right, hintY, 18*s, UI_COLOR_DIM)
			}
		}
	}

	if InputUsingGamepad() {
		MenuText(
			"Right stick  Cursor   A  Select   B  Back",
			layout.leftX,
			top+382*s,
			16*s,
			UI_COLOR_DIM,
		)
	}
	MenuActionButton(MenuSetupStartRect(layout), "START GAME", true, MenuSetupCanStart(app))
	MenuActionButton(MenuSetupBackRect(layout), "BACK", false, true)
	if app.statusLen > 0 {
		MenuTextRight(
			fmt.ctprintf("%s", AppStatusString(app)),
			panel.x+panel.width-36*s,
			panel.y+panel.height-52*s,
			18*s,
			UI_COLOR_ATTACK,
		)
	}
}

MenuUpdateSetup :: proc(app: ^App) {
	if MenuBackPressed() {
		MenuBack(app)
		return
	}
	layout := MenuSetupLayout()
	for index in 0..<len(APP_MAP_SIZES) {
		if AppMenuClicked(MenuSetupMapRect(layout, index), true) {
			app.config.mapSizeIndex = index
			AudioPlayClick()
			return
		}
	}
	for index in 0..<len(WorldGenerationKind) {
		if AppMenuClicked(MenuSetupKindRect(layout, index), true) {
			app.config.generationKind = WorldGenerationKind(index)
			AudioPlayClick()
			return
		}
	}
	if AppMenuClicked(MenuSetupNewSeedRect(layout), true) {
		app.config.seed = AppNewSeed()
		AudioPlayClick()
		return
	}
	if !app.config.spectator {
		for index in 0..<len(KINGDOM_COLOR_PALETTE) {
			if AppMenuClicked(MenuSetupColorRect(layout, index), true) {
				app.config.colorIndex = index
				AudioPlayClick()
				return
			}
		}
	}
	when !DEMO {
		if AppMenuClicked(MenuSetupSpectateRect(layout), true) {
			AppSetupToggleSpectator(&app.config)
			AudioPlayClick()
			return
		}
	}
	if AppMenuClicked(MenuSetupAddRect(layout), app.config.playerCount < APP_MAX_PLAYERS) {
		if app.config.playerCount < APP_MAX_PLAYERS {
			app.config.slots[app.config.playerCount] = AIPlayer{}
			app.config.playerCount += 1
			AudioPlayClick()
		}
		return
	}
	for index in 0..<app.config.playerCount {
		row := MenuSetupPlayerRowRect(layout, index)
		localSlot := !app.config.spectator && index == 0
		if localSlot do continue
		when MULTIPLAYER {
			if app.hostSetup && AppMenuClicked(MenuSetupPlayerRoleRect(row), true) {
				if _, isAI := app.config.slots[index].(AIPlayer); isAI {
					app.config.slots[index] = RemotePlayer{}
				} else {
					app.config.slots[index] = AIPlayer{}
				}
				AudioPlayClick()
				return
			}
		}
		if AppMenuClicked(MenuSetupPlayerRemoveRect(row), app.config.playerCount > 1) {
			AppSetupRemoveSlot(&app.config, index)
			AudioPlayClick()
			return
		}
	}
	startReady := MenuSetupCanStart(app)
	if AppMenuClicked(MenuSetupStartRect(layout), startReady) ||
		(startReady && InputKeyPressedRaw(.ENTER)) {
		AudioPlayClick()
		_ = AppStartGame(app)
		return
	}
	if AppMenuClicked(MenuSetupBackRect(layout), true) {
		AudioPlayClick()
		MenuBack(app)
	}
}

// --- save slots --------------------------------------------------------------

MenuSavePanelRect :: proc(rowCount: int) -> rl.Rectangle {
	s := MenuScale()
	screenWidth := f32(rl.GetScreenWidth())
	screenHeight := f32(rl.GetScreenHeight())
	width := min(760*s, screenWidth-40*s)
	height := min((230+f32(rowCount)*55)*s, screenHeight-40*s)
	return rl.Rectangle{(screenWidth-width)*0.5, (screenHeight-height)*0.5, width, height}
}

MenuSaveRowCount :: proc(app: ^App, includeAutosave: bool) -> int {
	if includeAutosave do return SAVE_SLOT_COUNT+app.autosaveCount
	return SAVE_SLOT_COUNT
}

MenuSaveRowHeader :: proc(app: ^App, index: int, includeAutosave: bool) -> (
	header: SaveHeader,
	valid: bool,
	seed: u64,
	autosave: bool,
) {
	if index >= 0 && index < SAVE_SLOT_COUNT {
		return app.saveSlots[index], app.saveSlotValid[index], 0, false
	}
	if includeAutosave {
		autoIndex := index-SAVE_SLOT_COUNT
		if autoIndex >= 0 && autoIndex < app.autosaveCount {
			entry := app.autosaves[autoIndex]
			return entry.header, true, entry.seed, true
		}
	}
	return {}, false, 0, false
}

MenuSaveSlotRect :: proc(panel: rl.Rectangle, index: int) -> rl.Rectangle {
	s := MenuScale()
	return rl.Rectangle{
		panel.x+36*s,
		panel.y+92*s+f32(index)*55*s,
		panel.width-72*s,
		48*s,
	}
}

MenuSavePrimaryRect :: proc(panel: rl.Rectangle) -> rl.Rectangle {
	s := MenuScale()
	return rl.Rectangle{panel.x+36*s, panel.y+panel.height-62*s, 190*s, 44*s}
}

MenuSaveDeleteRect :: proc(panel: rl.Rectangle) -> rl.Rectangle {
	s := MenuScale()
	return rl.Rectangle{panel.x+36*s+204*s, panel.y+panel.height-62*s, 150*s, 44*s}
}

MenuSaveBackRect :: proc(panel: rl.Rectangle) -> rl.Rectangle {
	s := MenuScale()
	return rl.Rectangle{panel.x+36*s+368*s, panel.y+panel.height-62*s, 120*s, 44*s}
}

MenuDrawSaveSlots :: proc(app: ^App, panel: rl.Rectangle, includeAutosave: bool) {
	s := MenuScale()
	rowCount := MenuSaveRowCount(app, includeAutosave)
	for index in 0..<rowCount {
		row := MenuSaveSlotRect(panel, index)
		focused := app.menu.focus == index
		MenuRowBackground(row, focused)
		header, valid, seed, autosave := MenuSaveRowHeader(app, index, includeAutosave)
		label := fmt.ctprintf("SAVE %d", index+1)
		if autosave do label = fmt.ctprintf("AUTO %d", index-SAVE_SLOT_COUNT+1)
		UIDrawTextLocalized(
			UITitleFont(),
			label,
			rl.Vector2{row.x+18*s, row.y+(row.height-20*s)*0.5-1*s},
			20*s,
			1,
			focused ? UI_COLOR_GOLD : UI_COLOR_DIM,
		)
		if valid {
			summary := fmt.ctprintf(
				"%s   DAY %d   %d REALMS",
				MenuMapLabel(int(header.mapWidth)),
				header.dayNumber,
				int(header.kingdomCount),
			)
			UIDrawTextLocalized(
				UIFont(),
				summary,
				rl.Vector2{row.x+116*s, row.y+(row.height-20*s)*0.5},
				20*s,
				1,
				UI_COLOR_TEXT,
			)
			if autosave {
				MenuTextRight(
					fmt.ctprintf("SEED %d", seed),
					row.x+row.width-18*s,
					row.y+(row.height-16*s)*0.5,
					16*s,
					UI_COLOR_DIM,
				)
			} else {
				when MULTIPLAYER {
					if header.hosted {
						MenuTextRight(
							"HOSTED",
							row.x+row.width-18*s,
							row.y+(row.height-16*s)*0.5,
							16*s,
							UI_COLOR_DIM,
						)
					}
				}
			}
		} else {
			statusLabel: cstring = "EMPTY"
			statusColor := UI_COLOR_DISABLED_TEXT
			if index < SAVE_SLOT_COUNT {
				switch app.saveSlotStatus[index] {
				case .Corrupt:
					statusLabel = "DAMAGED"
					statusColor = UI_COLOR_ATTACK
				case .TooNew:
					statusLabel = "NEWER VERSION"
					statusColor = UI_COLOR_ATTACK
				case .UnsupportedVersion, .IncompatibleSnapshot:
					statusLabel = "INCOMPATIBLE"
					statusColor = UI_COLOR_ATTACK
				case .Ok, .NotFound, .ReadError:
				}
			}
			UIDrawTextLocalized(
				UIFont(),
				statusLabel,
				rl.Vector2{row.x+116*s, row.y+(row.height-20*s)*0.5},
				20*s,
				1,
				statusColor,
			)
		}
	}
}

MenuDrawLoadGame :: proc(app: ^App) {
	rowCount := MenuSaveRowCount(app, true)
	panel := MenuSavePanelRect(rowCount)
	MenuDrawPanelFrame(panel)
	MenuDrawPanelTitle("LOAD GAME", panel)
	MenuDrawSaveSlots(app, panel, true)
	s := MenuScale()
	selected := app.menu.focus
	_, valid, _, _ := MenuSaveRowHeader(app, selected, true)
	loadLabel: cstring = "LOAD"
	when MULTIPLAYER {
		if app.hostLoad do loadLabel = "HOST"
	}
	MenuActionButton(MenuSavePrimaryRect(panel), loadLabel, true, valid)
	MenuActionButton(
		MenuSaveDeleteRect(panel),
		app.menu.confirm == .Delete ? "CONFIRM?" : "DELETE",
		false,
		valid,
	)
	MenuActionButton(MenuSaveBackRect(panel), "BACK", false, true)
	if app.statusLen > 0 {
		MenuTextRight(
			fmt.ctprintf("%s", AppStatusString(app)),
			panel.x+panel.width-36*s,
			panel.y+panel.height-52*s,
			18*s,
			UI_COLOR_ATTACK,
		)
	}
}

MenuUpdateLoadGame :: proc(app: ^App) {
	if MenuBackPressed() {
		MenuBack(app)
		return
	}
	rowCount := MenuSaveRowCount(app, true)
	if app.menu.focus >= rowCount do app.menu.focus = max(rowCount-1, 0)
	panel := MenuSavePanelRect(rowCount)
	previous := app.menu.focus
	MenuNavVertical(&app.menu.focus, rowCount)
	for index in 0..<rowCount {
		MenuHoverFocus(MenuSaveSlotRect(panel, index), index, &app.menu.focus)
	}
	if app.menu.focus != previous {
		app.menu.confirm = .None
		AppSetStatus(app, "")
	}
	for index in 0..<rowCount {
		if AppMenuClicked(MenuSaveSlotRect(panel, index), true) {
			app.menu.focus = index
			app.menu.confirm = .None
			AppSetStatus(app, "")
			AudioPlayClick()
			return
		}
	}
	selected := app.menu.focus
	_, valid, seed, autosave := MenuSaveRowHeader(app, selected, true)
	if AppMenuClicked(MenuSavePrimaryRect(panel), valid) || (valid && MenuConfirmPressed()) {
		AudioPlayClick()
		if autosave {
			when MULTIPLAYER {
				if app.hostLoad {
					AppHostLoadedAutosave(app, seed)
				} else {
					AppLoadAutosave(app, seed)
				}
			} else {
				AppLoadAutosave(app, seed)
			}
		} else {
			when MULTIPLAYER {
				if app.hostLoad {
					AppHostLoadedSave(app, selected)
				} else {
					AppLoadSave(app, selected)
				}
			} else {
				AppLoadSave(app, selected)
			}
		}
		return
	}
	if (AppMenuClicked(MenuSaveDeleteRect(panel), valid) || (valid && InputKeyPressed(.DELETE))) &&
		valid {
		if app.menu.confirm == .Delete {
			if autosave {
				_ = SaveAutosaveDelete(seed)
			} else {
				_ = SaveSlotDelete(selected)
			}
			app.menu.confirm = .None
			AppRefreshSaveSlots(app)
			rowCount = MenuSaveRowCount(app, true)
			if app.menu.focus >= rowCount do app.menu.focus = max(rowCount-1, 0)
			AppSetStatus(app, "Save deleted.")
			AudioPlayClick()
		} else {
			app.menu.confirm = .Delete
			AudioPlayClick()
		}
		return
	}
	if AppMenuClicked(MenuSaveBackRect(panel), true) {
		AudioPlayClick()
		MenuBack(app)
	}
}

MenuDrawSaveOverlay :: proc(app: ^App) {
	MenuDrawDim(175)
	panel := MenuSavePanelRect(SAVE_SLOT_COUNT)
	MenuDrawPanelFrame(panel)
	MenuDrawPanelTitle("SAVE GAME", panel)
	MenuDrawSaveSlots(app, panel, false)
	s := MenuScale()
	selected := app.menu.focus
	overwrite := app.saveSlotValid[selected]
	label: cstring = overwrite ? "OVERWRITE" : "SAVE"
	MenuActionButton(MenuSavePrimaryRect(panel), label, true, true)
	MenuActionButton(
		MenuSaveDeleteRect(panel),
		app.menu.confirm == .Delete ? "CONFIRM?" : "DELETE",
		false,
		overwrite,
	)
	MenuActionButton(MenuSaveBackRect(panel), "BACK", false, true)
	if app.statusLen > 0 {
		MenuTextRight(
			fmt.ctprintf("%s", AppStatusString(app)),
			panel.x+panel.width-36*s,
			panel.y+panel.height-52*s,
			18*s,
			UI_COLOR_GOOD,
		)
	}
}

MenuUpdateSaveOverlay :: proc(app: ^App) {
	if app.world == nil do return
	if MenuBackPressed() {
		app.overlay = app.world.networkActive ? .MatchMenu : .Pause
		app.menu.confirm = .None
		app.menu.focus = 0
		app.menu.pausePage = .Root
		AppSetStatus(app, "")
		return
	}
	panel := MenuSavePanelRect(SAVE_SLOT_COUNT)
	previous := app.menu.focus
	MenuNavVertical(&app.menu.focus, SAVE_SLOT_COUNT)
	for index in 0..<SAVE_SLOT_COUNT {
		MenuHoverFocus(MenuSaveSlotRect(panel, index), index, &app.menu.focus)
	}
	if app.menu.focus != previous {
		app.menu.confirm = .None
		AppSetStatus(app, "")
	}
	for index in 0..<SAVE_SLOT_COUNT {
		if AppMenuClicked(MenuSaveSlotRect(panel, index), true) {
			app.menu.focus = index
			app.menu.confirm = .None
			AppSetStatus(app, "")
			AudioPlayClick()
			return
		}
	}
	selected := app.menu.focus
	overwrite := app.saveSlotValid[selected]
	if AppMenuClicked(MenuSavePrimaryRect(panel), true) || MenuConfirmPressed() {
		if overwrite && app.menu.confirm != .Primary {
			app.menu.confirm = .Primary
			AudioPlayClick()
			return
		}
		app.menu.confirm = .None
		seatNames, seatNameLens := AppCollectSeatNames(app)
		if SaveSlotWrite(app.world, app.config.colorIndex, selected, seatNames, seatNameLens) {
			AppRefreshSaveSlots(app)
			AppSetStatus(app, "Saved.")
		} else {
			AppSetStatus(app, "Could not save the game.")
		}
		AudioPlayClick()
		return
	}
	if AppMenuClicked(MenuSaveDeleteRect(panel), overwrite) && overwrite {
		if app.menu.confirm == .Delete {
			_ = SaveSlotDelete(selected)
			app.menu.confirm = .None
			AppRefreshSaveSlots(app)
			AppSetStatus(app, "Save deleted.")
			AudioPlayClick()
		} else {
			app.menu.confirm = .Delete
			AudioPlayClick()
		}
		return
	}
	if AppMenuClicked(MenuSaveBackRect(panel), true) {
		AudioPlayClick()
		app.overlay = app.world.networkActive ? .MatchMenu : .Pause
		app.menu.confirm = .None
		app.menu.focus = 0
		app.menu.pausePage = .Root
		AppSetStatus(app, "")
	}
}

// --- join game ---------------------------------------------------------------

when MULTIPLAYER {
	MenuJoinPanelRect :: proc() -> rl.Rectangle {
		s := MenuScale()
		screenWidth := f32(rl.GetScreenWidth())
		screenHeight := f32(rl.GetScreenHeight())
		width := min(840*s, screenWidth-40*s)
		height := min(560*s, screenHeight-40*s)
		return rl.Rectangle{(screenWidth-width)*0.5, (screenHeight-height)*0.5, width, height}
	}

	MenuJoinRefreshRect :: proc(panel: rl.Rectangle) -> rl.Rectangle {
		s := MenuScale()
		return rl.Rectangle{panel.x+panel.width-36*s-130*s, panel.y+20*s, 130*s, 36*s}
	}

	MenuJoinFilterRect :: proc(panel: rl.Rectangle, index: int) -> rl.Rectangle {
		s := MenuScale()
		widths := [4]f32{64, 88, 112, 88}
		x := panel.x+36*s+70*s
		for i in 0..<index {
			x += (widths[i]+6)*s
		}
		return rl.Rectangle{x, panel.y+82*s, widths[index]*s, 32*s}
	}

	MenuJoinHideFullRect :: proc(panel: rl.Rectangle) -> rl.Rectangle {
		s := MenuScale()
		x := panel.x+36*s+70*s
		for width in ([4]f32{64, 88, 112, 88}) {
			x += (width+6)*s
		}
		return rl.Rectangle{x+8*s, panel.y+82*s, 128*s, 32*s}
	}

	MenuJoinRowRect :: proc(panel: rl.Rectangle, index: int) -> rl.Rectangle {
		s := MenuScale()
		return rl.Rectangle{panel.x+36*s, panel.y+158*s+f32(index)*60*s, panel.width-72*s, 52*s}
	}

	MenuJoinJoinRect :: proc(panel: rl.Rectangle) -> rl.Rectangle {
		s := MenuScale()
		return rl.Rectangle{panel.x+36*s, panel.y+panel.height-62*s, 190*s, 44*s}
	}

	MenuJoinBackRect :: proc(panel: rl.Rectangle) -> rl.Rectangle {
		s := MenuScale()
		return rl.Rectangle{panel.x+36*s+204*s, panel.y+panel.height-62*s, 120*s, 44*s}
	}

	MenuJoinFiltered :: struct {
		indices: [REST_MAX_LOBBIES]int,
		count:   int,
	}

	MenuJoinFilteredLobbies :: proc(app: ^App) -> MenuJoinFiltered {
		result: MenuJoinFiltered
		for index in 0..<app.lobbyCount {
			lobby := &app.lobbies[index]
			if app.menu.lobbyFilter > 0 {
				sizeIndex := app.menu.lobbyFilter-1
				if sizeIndex < len(APP_MAP_SIZES) && lobby.mapSize != APP_MAP_SIZES[sizeIndex].tiles {
					continue
				}
			}
			if app.menu.lobbyHideFull && lobby.players >= lobby.playerCount do continue
			if result.count >= len(result.indices) do break
			result.indices[result.count] = index
			result.count += 1
		}
		return result
	}

	MenuJoinSelectFirst :: proc(app: ^App, filtered: MenuJoinFiltered) {
		selected := app.menu.selectedLobby
		found := false
		for position in 0..<filtered.count {
			if filtered.indices[position] == selected {
				found = true
				break
			}
		}
		if found do return
		app.menu.selectedLobby = filtered.count > 0 ? filtered.indices[0] : -1
	}

	MenuDrawJoin :: proc(app: ^App) {
		panel := MenuJoinPanelRect()
		MenuDrawPanelFrame(panel)
		MenuDrawPanelTitle("JOIN GAME", panel)
		s := MenuScale()
		MenuActionButton(MenuJoinRefreshRect(panel), "REFRESH", false, !app.lobbyFetchPending)
		MenuText("FILTER", panel.x+36*s, panel.y+89*s, 18*s, UI_COLOR_GOLD)
		filterLabels := [4]cstring{"ALL", "SMALL", "STANDARD", "LARGE"}
		for index in 0..<len(filterLabels) {
			MenuSmallButton(
				MenuJoinFilterRect(panel, index),
				filterLabels[index],
				app.menu.lobbyFilter == index,
			)
		}
		MenuSmallButton(
			MenuJoinHideFullRect(panel),
			"HIDE FULL",
			app.menu.lobbyHideFull,
		)

		filtered := MenuJoinFilteredLobbies(app)
		selected := app.menu.selectedLobby
		for position in 0..<filtered.count {
			lobbyIndex := filtered.indices[position]
			lobby := &app.lobbies[lobbyIndex]
			row := MenuJoinRowRect(panel, position)
			focused := lobbyIndex == selected
			MenuRowBackground(row, focused)
			id := fmt.ctprintf("#%d", lobby.id)
			UIDrawTextLocalized(
				UITitleFont(),
				id,
				rl.Vector2{row.x+18*s, row.y+(row.height-20*s)*0.5-1*s},
				20*s,
				1,
				focused ? UI_COLOR_GOLD : UI_COLOR_DIM,
			)
			nameWidth := f32(96*s)
			name := string(lobby.name[:lobby.nameLen])
			MenuText(fmt.ctprintf("%s", name), row.x+nameWidth, row.y+(row.height-20*s)*0.5, 20*s, UI_COLOR_TEXT)
			slots := fmt.ctprintf(
				"%s   %d/%d",
				MenuMapLabel(lobby.mapSize),
				lobby.players,
				lobby.playerCount,
			)
			MenuTextRight(slots, row.x+row.width-18*s, row.y+(row.height-20*s)*0.5, 20*s, focused ? UI_COLOR_TEXT : UI_COLOR_DIM)
		}
		if app.statusLen > 0 {
			MenuText(
				fmt.ctprintf("%s", AppStatusString(app)),
				panel.x+36*s,
				panel.y+124*s,
				18*s,
				UI_COLOR_DIM,
			)
		}
		if filtered.count == 0 && app.statusLen == 0 {
			message: cstring = "No games match the filter."
			if app.lobbyFetchPending {
				message = "Searching for open games..."
			} else if app.lobbyCount == 0 {
				message = "No open games."
			}
			MenuTextCentered(
				message,
				panel.x+panel.width*0.5,
				panel.y+236*s,
				20*s,
				UI_COLOR_DIM,
			)
		}

		joinReady := selected >= 0 && selected < app.lobbyCount &&
			app.lobbies[selected].players < app.lobbies[selected].playerCount
		MenuActionButton(MenuJoinJoinRect(panel), "JOIN", true, joinReady)
		MenuActionButton(MenuJoinBackRect(panel), "BACK", false, true)
	}

	MenuJoinSelected :: proc(app: ^App) {
		if app.menu.selectedLobby < 0 || app.menu.selectedLobby >= app.lobbyCount do return
		lobby := &app.lobbies[app.menu.selectedLobby]
		if len(app.relayUrl) == 0 {
			AppSetStatus(app, "Relay server is not configured.")
			return
		}
		if NetworkClientStart(&app.net, lobby.id, app.relayUrl) {
			MenuGo(app, .Connecting)
		} else {
			AppSetStatus(app, "Could not open the relay connection.")
		}
	}

	MenuUpdateJoin :: proc(app: ^App) {
		if MenuBackPressed() {
			MenuBack(app)
			return
		}
		if !app.lobbyFetchPending && app.menuTime >= app.lobbyRefreshAt {
			AppRefreshLobbies(app, true)
		}
		panel := MenuJoinPanelRect()
		if AppMenuClicked(MenuJoinRefreshRect(panel), !app.lobbyFetchPending) {
			AudioPlayClick()
			AppRefreshLobbies(app, false)
			return
		}
		for index in 0..<4 {
			if AppMenuClicked(MenuJoinFilterRect(panel, index), true) {
				app.menu.lobbyFilter = index
				AudioPlayClick()
				return
			}
		}
		if AppMenuClicked(MenuJoinHideFullRect(panel), true) {
			app.menu.lobbyHideFull = !app.menu.lobbyHideFull
			AudioPlayClick()
			return
		}
		filtered := MenuJoinFilteredLobbies(app)
		MenuJoinSelectFirst(app, filtered)
		selected := app.menu.selectedLobby
		for position in 0..<filtered.count {
			lobbyIndex := filtered.indices[position]
			row := MenuJoinRowRect(panel, position)
			if selected != lobbyIndex {
				delta := InputMouseDelta()
				if (delta.x != 0 || delta.y != 0) && rl.CheckCollisionPointRec(InputMousePosition(), row) {
					app.menu.selectedLobby = lobbyIndex
					selected = lobbyIndex
					AudioPlayHover()
				}
			}
			if AppMenuClicked(row, true) {
				app.menu.selectedLobby = lobbyIndex
				selected = lobbyIndex
				AudioPlayClick()
				return
			}
		}
		if filtered.count > 0 && (InputKeyPressed(.UP) || InputKeyPressed(.DOWN) ||
			InputKeyPressed(.W) || InputKeyPressed(.S)) {
			position := 0
			for index in 0..<filtered.count {
				if filtered.indices[index] == selected {
					position = index
					break
				}
			}
			if InputKeyPressed(.UP) || InputKeyPressed(.W) do position = (position+filtered.count-1)%filtered.count
			if InputKeyPressed(.DOWN) || InputKeyPressed(.S) do position = (position+1)%filtered.count
			app.menu.selectedLobby = filtered.indices[position]
			AudioPlayHover()
		}
		joinReady := selected >= 0 && selected < app.lobbyCount &&
			app.lobbies[selected].players < app.lobbies[selected].playerCount
		if AppMenuClicked(MenuJoinJoinRect(panel), joinReady) || (joinReady && MenuConfirmPressed()) {
			AudioPlayClick()
			MenuJoinSelected(app)
			return
		}
		if AppMenuClicked(MenuJoinBackRect(panel), true) {
			AudioPlayClick()
			MenuBack(app)
		}
	}
}

// --- dispatch ----------------------------------------------------------------

MenuUpdate :: proc(app: ^App) {
	switch app.state {
	case .MainMenu:
		MenuUpdateMain(app)
	case .Singleplayer:
		MenuUpdateSingleplayer(app)
	case .Multiplayer:
		when MULTIPLAYER {
			MenuUpdateMultiplayer(app)
		}
	case .Achievements:
		MenuUpdateAchievements(app)
	case .HostGame:
		when MULTIPLAYER {
			MenuUpdateHost(app)
		}
	case .NewGame:
		MenuUpdateSetup(app)
	case .LoadGame:
		MenuUpdateLoadGame(app)
	case .JoinGame:
		when MULTIPLAYER {
			MenuUpdateJoin(app)
		}
	case .LanguageSelect:
		MenuUpdateLanguageSelect(app)
	case .Options:
		MenuUpdateOptions(app)
	case .OptionsGraphics:
		MenuUpdateGraphics(app)
	case .OptionsAudio:
		MenuUpdateAudio(app)
	case .OptionsControls:
		MenuUpdateControls(app)
	case .OptionsGameplay:
		MenuUpdateGameplay(app)
	case .OptionsLanguage:
		MenuUpdateLanguage(app)
	case .HostStarting, .HostLobby, .Connecting, .Playing:
	}
}

MenuDraw :: proc(app: ^App) {
	switch app.state {
	case .LanguageSelect:
		MenuDrawLanguageSelect(app)
	case .MainMenu:
		MenuDrawBackdrop(app)
		MenuDrawSideScrim()
		MenuDrawMain(app)
	case .Singleplayer:
		MenuDrawBackdrop(app)
		MenuDrawSideScrim()
		MenuDrawSubmenu("SINGLEPLAYER", app.menu.focus, MENU_SINGLE_LABELS[:])
	case .Multiplayer:
		when MULTIPLAYER {
			MenuDrawBackdrop(app)
			MenuDrawSideScrim()
			MenuDrawSubmenu("MULTIPLAYER", app.menu.focus, MENU_MULTI_LABELS[:])
		}
	case .Achievements:
		MenuDrawAchievements(app)
	case .HostGame:
		when MULTIPLAYER {
			MenuDrawBackdrop(app)
			MenuDrawSideScrim()
			MenuDrawSubmenu("HOST GAME", app.menu.focus, MENU_HOST_LABELS[:])
		}
	case .NewGame:
		MenuDrawBackdrop(app)
		MenuDrawDim(140)
		MenuDrawSetup(app)
	case .LoadGame:
		MenuDrawBackdrop(app)
		MenuDrawDim(140)
		MenuDrawLoadGame(app)
	case .JoinGame:
		when MULTIPLAYER {
			MenuDrawBackdrop(app)
			MenuDrawDim(140)
			MenuDrawJoin(app)
		}
	case .Options:
		MenuDrawBackdrop(app)
		MenuDrawSideScrim()
		MenuDrawSubmenu("OPTIONS", app.menu.focus, MENU_OPTIONS_LABELS[:])
	case .OptionsGraphics:
		MenuDrawBackdrop(app)
		MenuDrawSideScrim()
		MenuDrawGraphics(app)
	case .OptionsAudio:
		MenuDrawBackdrop(app)
		MenuDrawSideScrim()
		MenuDrawAudio(app)
	case .OptionsControls:
		MenuDrawBackdrop(app)
		MenuDrawSideScrim()
		MenuDrawControls(app)
	case .OptionsGameplay:
		MenuDrawBackdrop(app)
		MenuDrawSideScrim()
		MenuDrawGameplay(app)
	case .OptionsLanguage:
		MenuDrawBackdrop(app)
		MenuDrawSideScrim()
		MenuDrawLanguage(app)
	case .HostStarting, .HostLobby, .Connecting, .Playing:
	}
}

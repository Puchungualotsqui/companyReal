package main

import rl "vendor:raylib"
import "core:fmt"
import "core:math"
import "core:unicode/utf8"
import "d32"

UICanControlKingdom :: proc(w: ^World, kingdom: int) -> bool {
	return WorldLocalKingdom(w) == kingdom
}

SelectionKind :: enum {
	None,
	Unit,
	Building,
}

Selection :: struct {
	kind: SelectionKind,
	slot: int,
}

UITownTab :: enum {
	Town,
	Orders,
	Works,
	Eras,
}

// Command modes arm the map for the next click. Inspect is the normal mode.
UICommand :: enum {
	Inspect,
	Attack,
	Defend,
	Found,
	Fuse,
	Build,
	Place,
	OrderAim,
}

UIPanelMode :: enum {
	None,
	Towns,
	Diplomacy,
	Crown,
}

UIState :: struct {
	selection: Selection,
	hover:     Selection,
	tab:       UITownTab,
	command:   UICommand,
	buildKind: BuildingKind,
	buildKingdom, buildTown: int,
	orderKind: OrderKind,
	panel:      UIPanelMode,
	townScroll: int,
	townScrollWheel: f32,
	survey:     bool,
	inspectTileX, inspectTileY: int,
	inspectTileValid: bool,
}

UI_COLOR_BG := rl.Color{26, 24, 28, 240}
UI_COLOR_HEADER := rl.Color{40, 37, 42, 255}
UI_COLOR_BORDER := rl.Color{12, 11, 14, 255}
UI_COLOR_BORDER_INNER := rl.Color{96, 88, 76, 255}
UI_COLOR_TEXT := rl.Color{222, 214, 198, 255}
UI_COLOR_DIM := rl.Color{152, 144, 130, 255}
UI_COLOR_GOLD := rl.Color{224, 176, 70, 255}
UI_COLOR_DIVIDER := rl.Color{58, 53, 48, 255}
UI_COLOR_BUTTON := rl.Color{52, 48, 54, 255}
UI_COLOR_BUTTON_HOVER := rl.Color{72, 66, 74, 255}
UI_COLOR_BUTTON_OFF := rl.Color{36, 33, 38, 255}
UI_COLOR_DISABLED_TEXT := rl.Color{88, 84, 78, 255}

UI_PANEL_WIDTH : f32 : 380
UI_MARGIN : f32 : 16
UI_PAD : f32 : 14
UI_TEXT_SIZE : f32 : 20
// Rasterised one pixel above UI_TEXT_SIZE; smaller scales keep the bottom glyph row.
UI_FONT_BODY_BASE_SIZE :: 21
UI_TITLE_SIZE : f32 : 30
UI_HEADER_H : f32 : 92
UI_DESC_Y : f32 : 102
UI_DESC_TEXT_SIZE : f32 : 20
UI_DESC_TEXT_MIN_SIZE : f32 : 13
UI_DESC_GAP : f32 : 4
UI_DESC_MAX_LINES : int : 3
UI_WRAP_MAX_LINES : int : 8
UI_TEXT_BUFFER :: 512
UI_STAT_Y : f32 : 136
UI_STAT_H : f32 : 24
UI_GROWTH_Y : f32 : 270
UI_GROWTH_H : f32 : 20
UI_TOWN_DIVIDER : f32 : 296
UI_TABS_Y : f32 : 304
UI_TABS_H : f32 : 24
UI_SECTION_HEADER : f32 : 26
UI_ROWS_TOP : f32 : 336
UI_ROW_HEIGHT : f32 : 36
UI_CONSTRUCTION_ROW_HEIGHT : f32 : 28
UI_ERAS_ROW_H : f32 : 48
UI_ERAS_ROW_GAP : f32 : 4
UI_BUTTON : f32 : 20
UI_TEXT_BUTTON_H : f32 : 26

UI_TOWN_TABS := [4]cstring{"TOWN", "ORDERS", "WORKS", "ERAS"}

UI_EFFECT_ROW_H : f32 : 30

UI_COMMAND_BUTTON_W : f32 : 84
UI_COMMAND_BUTTON_H : f32 : 68
UI_COMMAND_GAP : f32 : 12

UI_COLOR_ATTACK := rl.Color{226, 96, 76, 220}
UI_COLOR_DEFEND := rl.Color{106, 178, 224, 220}
UI_COLOR_BUILD := rl.Color{214, 178, 92, 220}
UI_COLOR_FOUND := rl.Color{196, 156, 226, 220}
UI_COLOR_FUSE := rl.Color{224, 176, 70, 220}
UI_COLOR_ATTACK_FAINT := rl.Color{226, 96, 76, 140}
UI_COLOR_DEFEND_FAINT := rl.Color{106, 178, 224, 140}
UI_COLOR_GOOD := rl.Color{112, 200, 126, 255}
UI_COLOR_BAD := rl.Color{226, 96, 76, 255}

UI_CONVERSION_KINDS := [len(UnitKind)-1]UnitKind{
	.Builder,
	.CombatBuilder,
	.WaterCollector,
	.Farmer,
	.Explorer,
	.Knight,
	.Archer,
	.Mage,
	.Giant,
	.Turtle,
	.Catapult,
	.Rogue,
}

UI_COMBAT_BUILD_KINDS := [7]BuildingKind{
	.Wall,
	.Bridge,
	.Watchtower,
	.Cannon,
	.GiantMortar,
	.FireworksGuild,
	.StarfallSpire,
}

UIStat :: struct {
	label, value: cstring,
	color:       rl.Color,
	icon:        rl.Texture2D, // Drawn after the label when set
}

UI_FOUND_REQ_ICON : f32 : 18
UI_FOUND_REQ_GAP : f32 : 14
UI_FOUND_REQ_TEXT_GAP : f32 : 5
UI_FOUND_HINT_TEXT_SIZE : f32 : 16

UIFoundRequirementIcon :: enum {
	Wood,
	Settlers,
	Builders,
}

UIFoundRequirement :: struct {
	icon:             UIFoundRequirementIcon,
	current, required: int,
}

UI_FONT_BODY_DATA :: #load("assets/fonts/PixelifySans-Regular.ttf")
UI_FONT_TITLE_DATA :: #load("assets/fonts/PixelifySans-Bold.ttf")

@(private = "file")
uiFonts: struct {
	body, small, title, menu: rl.Font,
	loaded:                       bool,
}

// raylib rasterizes glyphs with anti-aliasing; the UI is pixel art, so the
// atlas is thresholded to hard alpha edges before it is used. The image keeps
// its native layout because UpdateTexture reinterprets the raw bytes.
@(private = "file")
UIFontCrisp :: proc(font: ^rl.Font) {
	image := rl.LoadImageFromTexture(font.texture)
	defer rl.UnloadImage(image)
	pixels := cast([^]u8)image.data
	pixelCount := int(image.width)*int(image.height)

	#partial switch image.format {
	case .UNCOMPRESSED_GRAY_ALPHA:
		for index in 0 ..< pixelCount {
			alpha := &pixels[index*2+1]
			alpha^ = alpha^ < 128 ? 0 : 255
		}
	case .UNCOMPRESSED_GRAYSCALE:
		for index in 0 ..< pixelCount {
			value := &pixels[index]
			value^ = value^ < 128 ? 0 : 255
		}
	case .UNCOMPRESSED_R8G8B8A8:
		for index in 0 ..< pixelCount {
			alpha := &pixels[index*4+3]
			alpha^ = alpha^ < 128 ? 0 : 255
		}
	case:
		return
	}
	rl.UpdateTexture(font.texture, image.data)
}

@(private = "file")
UIFontLoad :: proc(data: []u8, size: i32) -> rl.Font {
	codepoints: [95+96+128+96+2+8]rune
	count := 0
	for value in rune(32)..=126 {
		codepoints[count] = value
		count += 1
	}
	for value in rune(160)..=255 {
		codepoints[count] = value
		count += 1
	}
	for value in rune(0x100)..=0x17F {
		codepoints[count] = value
		count += 1
	}
	for value in rune(0x400)..=0x45F {
		codepoints[count] = value
		count += 1
	}
	cyrillicExtras := [2]rune{0x490, 0x491}
	for value in cyrillicExtras {
		codepoints[count] = value
		count += 1
	}
	extras := [8]rune{0x2013, 0x2014, 0x2018, 0x2019, 0x201C, 0x201D, 0x2026, 0x20AC}
	for value in extras {
		codepoints[count] = value
		count += 1
	}
	font := rl.LoadFontFromMemory(
		".ttf",
		raw_data(data),
		i32(len(data)),
		size,
		&codepoints[0],
		i32(count),
	)
	if font.texture.id == 0 do return rl.GetFontDefault()
	UIFontCrisp(&font)
	rl.SetTextureFilter(font.texture, .POINT)
	return font
}

@(private = "file")
UIFontInit :: proc() {
	if uiFonts.loaded do return
	uiFonts.body = UIFontLoad(UI_FONT_BODY_DATA, UI_FONT_BODY_BASE_SIZE)
	uiFonts.small = UIFontLoad(UI_FONT_BODY_DATA, 12)
	uiFonts.title = UIFontLoad(UI_FONT_TITLE_DATA, i32(UI_TITLE_SIZE))
	uiFonts.menu = UIFontLoad(UI_FONT_TITLE_DATA, 56)
	uiFonts.loaded = true
}

UIFont :: proc() -> rl.Font {
	UIFontInit()
	return uiFonts.body
}

UISmallFont :: proc() -> rl.Font {
	UIFontInit()
	return uiFonts.small
}

UITitleFont :: proc() -> rl.Font {
	UIFontInit()
	return uiFonts.title
}

UIMenuFont :: proc() -> rl.Font {
	UIFontInit()
	return uiFonts.menu
}

WorldUIDeinit :: proc() {
	if !uiFonts.loaded do return
	// A failed load falls back to the shared default font, which must not be freed.
	defaultTexture := rl.GetFontDefault().texture.id
	if uiFonts.body.texture.id != defaultTexture do rl.UnloadFont(uiFonts.body)
	if uiFonts.small.texture.id != defaultTexture do rl.UnloadFont(uiFonts.small)
	if uiFonts.title.texture.id != defaultTexture do rl.UnloadFont(uiFonts.title)
	if uiFonts.menu.texture.id != defaultTexture do rl.UnloadFont(uiFonts.menu)
	uiFonts = {}
}

UIGlyphIndex :: proc(font: rl.Font, ch: rune) -> int {
	for index in 0..<int(font.glyphCount) {
		value := font.glyphs[index].value
		if value == ch do return index
		if value > ch do return 0
	}
	return 0
}

UIDrawTextEx :: proc(
	font: rl.Font,
	text: cstring,
	position: rl.Vector2,
	fontSize, spacing: f32,
	color: rl.Color,
) {
	if font.texture.id == 0 || fontSize <= 0 || text == nil do return
	scale := fontSize/f32(font.baseSize)
	offsetX: f32
	offsetY: f32
	remaining := LocCStringToStr(text)
	for len(remaining) > 0 {
		ch, size := utf8.decode_rune_in_string(remaining)
		if size <= 0 do break
		remaining = remaining[size:]
		if ch == '\n' {
			offsetX = 0
			offsetY += fontSize+spacing
			continue
		}
		index := UIGlyphIndex(font, ch)
		glyph := font.glyphs[index]
		rec := font.recs[index]
		if ch != ' ' && ch != '\t' {
			dest := rl.Rectangle{
				math.round(position.x+offsetX+f32(glyph.offsetX)*scale),
				math.round(position.y+offsetY+f32(glyph.offsetY)*scale),
				f32(rec.width)*scale,
				f32(rec.height)*scale,
			}
			rl.DrawTexturePro(font.texture, rec, dest, rl.Vector2{0, 0}, 0, color)
		}
		if glyph.advanceX == 0 {
			offsetX += f32(rec.width)*scale+spacing
		} else {
			offsetX += f32(glyph.advanceX)*scale+spacing
		}
	}
}

UIDrawTextLocalized :: proc(font: rl.Font, text: cstring, position: rl.Vector2, fontSize, spacing: f32, color: rl.Color) {
	text := Loc(text)
	UIDrawTextEx(font, text, position, fontSize, spacing, color)
}

UIText :: proc(text: cstring, x, y: f32, color: rl.Color) {
	text := Loc(text)
	UIDrawTextLocalized(UIFont(), text, rl.Vector2{x, y}, UI_TEXT_SIZE, 1, color)
}

UITitle :: proc(text: cstring, x, y: f32, color: rl.Color) {
	text := Loc(text)
	UIDrawTextLocalized(UITitleFont(), text, rl.Vector2{x, y}, UI_TITLE_SIZE, 1, color)
}

UITextRight :: proc(text: cstring, right, y: f32, color: rl.Color) {
	text := Loc(text)
	width := rl.MeasureTextEx(UIFont(), text, UI_TEXT_SIZE, 1).x
	UIDrawTextLocalized(UIFont(), text, rl.Vector2{right-width, y}, UI_TEXT_SIZE, 1, color)
}

UITextCenter :: proc(text: cstring, centerX, y: f32, color: rl.Color) {
	text := Loc(text)
	width := rl.MeasureTextEx(UIFont(), text, UI_TEXT_SIZE, 1).x
	UIDrawTextLocalized(UIFont(), text, rl.Vector2{centerX-width*0.5, y}, UI_TEXT_SIZE, 1, color)
}

UITextCenterFit :: proc(text: cstring, centerX, bottomY, maxWidth, size, minSize: f32, color: rl.Color) {
	localized := Loc(text)
	fit := size
	width := rl.MeasureTextEx(UIFont(), localized, fit, 1).x
	if maxWidth > 0 && width > maxWidth && width > 0 {
		fit = max(minSize, fit*maxWidth/width)
		width = rl.MeasureTextEx(UIFont(), localized, fit, 1).x
	}
	UIDrawTextEx(UIFont(), localized, rl.Vector2{centerX-width*0.5, bottomY-fit}, fit, 1, color)
}

UITextWidthLocalized :: proc(text: cstring, size, spacing: f32) -> f32 {
	return rl.MeasureTextEx(UIFont(), Loc(text), size, spacing).x
}

UIDrawTextRightSized :: proc(text: cstring, right, y, size: f32, color: rl.Color) {
	localized := Loc(text)
	width := rl.MeasureTextEx(UIFont(), localized, size, 1).x
	UIDrawTextEx(UIFont(), localized, rl.Vector2{right-width, y}, size, 1, color)
}

UITextFitLeft :: proc(
	font: rl.Font,
	text: cstring,
	x, y, maxWidth, size, minSize: f32,
	color: rl.Color,
) {
	localized := Loc(text)
	fit := size
	width := rl.MeasureTextEx(font, localized, fit, 1).x
	if maxWidth > 0 && width > maxWidth && width > 0 {
		fit = max(minSize, fit*maxWidth/width)
	}
	UIDrawTextEx(font, localized, rl.Vector2{x, y}, fit, 1, color)
}

UIDrawHeaderPair :: proc(
	left, right: cstring,
	leftX, rightX, y: f32,
	leftColor, rightColor: rl.Color,
) {
	leftLocalized := Loc(left)
	rightLocalized := Loc(right)
	size := UI_TEXT_SIZE
	width := rightX-leftX
	lw := rl.MeasureTextEx(UIFont(), leftLocalized, size, 1).x
	rw := rl.MeasureTextEx(UIFont(), rightLocalized, size, 1).x
	if lw+rw+12 > width && lw+rw > 0 {
		size = max(10, UI_TEXT_SIZE*(width-12)/(lw+rw))
		lw = rl.MeasureTextEx(UIFont(), leftLocalized, size, 1).x
		rw = rl.MeasureTextEx(UIFont(), rightLocalized, size, 1).x
	}
	UIDrawTextEx(UIFont(), leftLocalized, rl.Vector2{leftX, y}, size, 1, leftColor)
	UIDrawTextEx(UIFont(), rightLocalized, rl.Vector2{rightX-rw, y}, size, 1, rightColor)
}

UIButtonLabelWidth :: proc(label: cstring) -> f32 {
	return rl.MeasureTextEx(UIFont(), Loc(label), UI_TEXT_SIZE, 1).x
}

// --- wrapped text ---------------------------------------------------------

UILine :: struct {
	start, end: int, // Byte offsets into the source string
}

UIWrapLayout :: struct {
	lines:      [UI_WRAP_MAX_LINES]UILine,
	count:      int,
	size:       f32,
	spacing:    f32,
	lineHeight: f32,
	height:     f32,
}

UITextWidthFont :: proc(text: string, font: rl.Font, size, spacing: f32) -> f32 {
	return rl.MeasureTextEx(font, UITextCString(text), size, spacing).x
}

UITextWidth :: proc(text: string, size, spacing: f32) -> f32 {
	return UITextWidthFont(text, UIFont(), size, spacing)
}

// Small stack-backed cstring for measuring and drawing slices without allocating.
UITextCString :: proc(text: string) -> cstring {
	@(static) buffer: [UI_TEXT_BUFFER]u8
	length := min(len(text), UI_TEXT_BUFFER-1)
	for i in 0..<length do buffer[i] = text[i]
	buffer[length] = 0
	return cstring(&buffer[0])
}

// Greedy word wrap. Lines are stored as byte ranges so no copy is needed.
UIWrapTextFont :: proc(text: cstring, font: rl.Font, size, spacing, maxWidth: f32) -> UIWrapLayout {
	layout := UIWrapLayout{size = size, spacing = spacing}
	src := string(text)
	if len(src) == 0 || maxWidth <= 0 do return layout
	layout.lineHeight = rl.MeasureTextEx(font, "Ag", size, spacing).y

	cursor := 0
	for layout.count < UI_WRAP_MAX_LINES && cursor < len(src) {
		for cursor < len(src) && src[cursor] == ' ' do cursor += 1
		if cursor >= len(src) do break
		lineStart := cursor
		lineEnd := cursor
		for {
			wordStart := cursor
			for wordStart < len(src) && src[wordStart] == ' ' do wordStart += 1
			if wordStart >= len(src) do break
			wordEnd := wordStart
			for wordEnd < len(src) && src[wordEnd] != ' ' do wordEnd += 1
			if UITextWidthFont(src[lineStart:wordEnd], font, size, spacing) <= maxWidth {
				lineEnd = wordEnd
				cursor = wordEnd
				continue
			}
			if lineEnd == lineStart {
				// A single word is wider than the line; break it at a rune.
				take := wordStart
				for take < wordEnd {
					next := take+1
					for next < wordEnd && (src[next]&0xC0) == 0x80 do next += 1
					if take > lineStart &&
						UITextWidthFont(src[lineStart:next], font, size, spacing) > maxWidth {
						break
					}
					take = next
				}
				lineEnd = take
				cursor = take
			}
			break
		}
		if lineEnd > lineStart {
			layout.lines[layout.count] = {lineStart, lineEnd}
			layout.count += 1
		}
		if cursor <= lineStart do break
	}

	layout.height = f32(layout.count)*layout.lineHeight
	return layout
}

UIWrapText :: proc(text: cstring, size, spacing, maxWidth: f32) -> UIWrapLayout {
	return UIWrapTextFont(text, UIFont(), size, spacing, maxWidth)
}

// Picks the largest size that keeps the text within maxLines, down to minSize.
UIFitWrappedText :: proc(
	text: cstring,
	maxWidth: f32,
	maxLines: int,
	maxSize, minSize: f32,
) -> UIWrapLayout {
	size := maxSize
	for {
		layout := UIWrapText(text, size, 1, maxWidth)
		if layout.count <= maxLines || size <= minSize do return layout
		size = max(minSize, size-1)
	}
}

UIDrawWrappedTextFont :: proc(text: cstring, layout: UIWrapLayout, font: rl.Font, x, y: f32, color: rl.Color) {
	src := string(text)
	for index in 0..<layout.count {
		line := layout.lines[index]
		UIDrawTextLocalized(
			font,
			UITextCString(src[line.start:line.end]),
			rl.Vector2{x, y+f32(index)*layout.lineHeight},
			layout.size,
			layout.spacing,
			color,
		)
	}
}

UIDrawWrappedText :: proc(text: cstring, layout: UIWrapLayout, x, y: f32, color: rl.Color) {
	UIDrawWrappedTextFont(text, layout, UIFont(), x, y, color)
}

UIUnitName :: proc(kind: UnitKind) -> cstring {
	switch kind {
	case .Villager:
		return "Villager"
	case .Builder:
		return "Builder"
	case .CombatBuilder:
		return "Combat Builder"
	case .WaterCollector:
		return "Water Collector"
	case .Farmer:
		return "Farmer"
	case .Knight:
		return "Knight"
	case .Archer:
		return "Archer"
	case .Mage:
		return "Mage"
	case .Giant:
		return "Giant"
	case .Turtle:
		return "Turtle"
	case .Catapult:
		return "Catapult"
	case .Rogue:
		return "Rogue"
	case .Explorer:
		return "Explorer"
	}
	unreachable()
}

UIBuildingName :: proc(kind: BuildingKind) -> cstring {
	switch kind {
	case .TownHall:
		return "Town Hall"
	case .Home:
		return "Home"
	case .Farmland:
		return "Farmland"
	case .Wall:
		return "Wall"
	case .Bridge:
		return "Bridge"
	case .Cannon:
		return "Cannon"
	case .Watchtower:
		return "Watchtower"
	case .ArcheryRange:
		return "Archery Range"
	case .MagicSchool:
		return "Magic School"
	case .GiantPen:
		return "Giant Pen"
	case .SiegeWorkshop:
		return "Siege Workshop"
	case .TurtlePen:
		return "Turtle Pen"
	case .ThievesGuild:
		return "Thieves' Guild"
	case .Path:
		return "Path"
	case .DistrictHall:
		return "District Hall"
	case .GiantMortar:
		return "Giant Mortar"
	case .Harbor:
		return "Harbor"
	case .Granary:
		return "Granary"
	case .AlchemistWorkshop:
		return "Alchemist's Workshop"
	case .FireworksGuild:
		return "Fireworks Guild"
	case .StarfallSpire:
		return "Starfall Spire"
	}
	unreachable()
}

UIUnitDescription :: proc(kind: UnitKind) -> cstring {
	switch kind {
	case .Villager:
		return "The realm's hands. They raise homes, carry water and keep the old hearths burning."
	case .Builder:
		return "Stone-singers of the guild. They raise walls and mend what fire and war undo."
	case .CombatBuilder:
		return "Guild masons who work beneath arrowfall, raising war-works where no road reaches."
	case .WaterCollector:
		return "Drawn to still water. They carry the river's memory back to thirsty streets."
	case .Farmer:
		return "Servants of the soil, coaxing grain from ground the seasons have not yet claimed."
	case .Knight:
		return "Oath-bound riders in old iron. Their charge breaks lines and old certainties alike."
	case .Archer:
		return "Eyes of the greenwood. Their arrows find seams in armour; their bodies are frail."
	case .Mage:
		return "Keepers of the burning word. They unmake the air where enemies stand."
	case .Giant:
		return "Old as the hills and slow as winter. Each step is a sentence the ground obeys."
	case .Turtle:
		return "A living rampart. It crosses waters that would drown an army and shelters those behind."
	case .Catapult:
		return "A patient beast of timber and rope. It argues with walls from a safe distance."
	case .Rogue:
		return "A shadow with a knife. It takes what war forgets and is gone before the answer."
	case .Explorer:
		return "The realm's far sight. They walk into the untold dark and return carrying the map."
	}
	unreachable()
}

UIBuildingDescription :: proc(kind: BuildingKind) -> cstring {
	switch kind {
	case .TownHall:
		return "The town's first stone. Its bells bind neighbours into one stubborn will."
	case .Home:
		return "A roof, a hearth, a name. Without these a people is only a crowd."
	case .Farmland:
		return "Furrows cut in hope. The soil remembers every harvest and every hunger."
	case .Wall:
		return "Cold stone raised between what is ours and what has not yet been claimed."
	case .Bridge:
		return "A bargain with the river. It grants passage, but never forgets the current."
	case .Cannon:
		return "A crouched iron throat. It speaks rarely, and the walls listen."
	case .Watchtower:
		return "A lonely eye above the treeline. It sees far, warns early and dies first."
	case .ArcheryRange:
		return "Where greenwood children learn to breathe, draw, and let the world go quiet."
	case .MagicSchool:
		return "A hall of borrowed fire. Its scholars train mages and call down a Glacier Shell."
	case .GiantPen:
		return "A high-walled pen for the hills' oldest children. The ropes are a courtesy."
	case .SiegeWorkshop:
		return "Sawdust, iron and patience. Here catapults are born; here Siege Tremors begin."
	case .TurtlePen:
		return "A shingle beach where the slow armoured ones are bred and bound to war."
	case .ThievesGuild:
		return "No sign above the door. Inside, knives learn manners and rogues learn silence."
	case .Path:
		return "Worn earth made by many feet. An army moves only as fast as its roads."
	case .DistrictHall:
		return "The first hall of a swallowed town. Its district feeds the greater town that took it."
	case .GiantMortar:
		return "A buried giant of iron. At its keepers' word the sky falls on a chosen field."
	case .Harbor:
		return "A raft of masts and ledgers. It watches the coast, trades, and strangles rivals."
	case .Granary:
		return "Grain kept dry against the lean months. A full silo pulls people home."
	case .AlchemistWorkshop:
		return "Brewers of green fog. Their poisons linger long after the battle forgets."
	case .FireworksGuild:
		return "Pyromancers in festival masks. Their celebrations leave the field black."
	case .StarfallSpire:
		return "A needle pointed at heaven, daring the dark to answer. It answers."
	}
	unreachable()
}

UITownPathName :: proc(path: TownPath) -> cstring {
	switch path {
	case .Rangers:
		return "Rangers"
	case .Mystics:
		return "Mystics"
	case .Beasts:
		return "Beasts"
	case .Siege:
		return "Siege"
	case .Tide:
		return "Tide"
	case .Shadows:
		return "Shadows"
	case .Bastion:
		return "Bastion"
	case .Logistics:
		return "Logistics"
	case .Conquest:
		return "Conquest"
	case .Dominion:
		return "Dominion"
	}
	unreachable()
}

UITownPathDescription :: proc(path: TownPath) -> cstring {
	switch path {
	case .Rangers:
		return "Greenwood archers, scouts and field builders."
	case .Mystics:
		return "Lorekeepers of fire, iron and older words."
	case .Beasts:
		return "Hill-giant handlers and high watchtowers."
	case .Siege:
		return "Catapults, cannons and patient ruin."
	case .Tide:
		return "Turtle-riders, salt pens and sea bridges."
	case .Shadows:
		return "Rogues, hidden guilds and quiet towers."
	case .Bastion:
		return "Veteran masons who answer siege with stone."
	case .Logistics:
		return "Explorers, roads and bridges that bind realms."
	case .Conquest:
		return "Knights and catapults breaking the walls."
	case .Dominion:
		return "Mages and giants claiming the horizon."
	}
	unreachable()
}

UIUnitStateName :: proc(state: UnitState) -> cstring {
	switch s in state {
	case StatePacific:
		switch s {
		case .Roaming:
			return "Roaming"
		case .Traveling:
			return "Travelling"
		case .Working:
			return "Working"
		case .Returning:
			return "Returning"
		case .ToConstruction:
			return "To site"
		case .Building:
			return "Building"
		case .GoingHome:
			return "Going home"
		case .Sleeping:
			return "Resting"
		case .Hiding:
			return "Sheltering"
		case .Fleeing:
			return "Fleeing enemies"
		}
	case StateWarrior:
		switch s.activity {
		case .Idle:
			return "Idle"
		case .Moving:
			return "Moving"
		case .Escorting:
			return "Escorting"
		case .Attacking:
			return "Fighting"
		}
	case StateConverting:
		return "Retraining"
	}
	return "Unknown"
}

UIUnitFromTraining :: proc(kind: BuildingKind) -> UnitKind {
	switch kind {
	case .ArcheryRange:
		return .Archer
	case .MagicSchool:
		return .Mage
	case .GiantPen:
		return .Giant
	case .SiegeWorkshop:
		return .Catapult
	case .TurtlePen:
		return .Turtle
	case .ThievesGuild:
		return .Rogue
	case .TownHall, .Home, .Farmland, .Wall, .Bridge, .Cannon, .Watchtower, .Path, .DistrictHall, .GiantMortar, .Harbor, .Granary, .AlchemistWorkshop, .FireworksGuild, .StarfallSpire:
		return .Villager
	}
	unreachable()
}

UISelectionValid :: proc(w: ^World, selection: Selection) -> bool {
	switch selection.kind {
	case .Unit:
		return selection.slot >= 0 && selection.slot < UNIT_CAPACITY &&
			w.unitUsed[selection.slot] && w.units[selection.slot].type != nil &&
			FogUnitVisible(w, selection.slot)
	case .Building:
		return selection.slot >= 0 && selection.slot < BUILDING_CAPACITY &&
			w.buildingUsed[selection.slot] && FogBuildingVisible(w, selection.slot)
	case .None:
		return false
	}
	return false
}

UISelectionTownHall :: proc(w: ^World, selection: Selection) -> bool {
	if selection.kind != .Building || !UISelectionValid(w, selection) do return false
	return BuildingKindOf(w.buildings[selection.slot].type) == .TownHall
}

UISelectionTown :: proc(w: ^World, selection: Selection) -> (kingdom, town: int) {
	switch selection.kind {
	case .Unit:
		return w.units[selection.slot].kingdome, w.units[selection.slot].town
	case .Building:
		return w.buildings[selection.slot].kingdom, w.buildings[selection.slot].town
	case .None:
	}
	return -1, -1
}

UISelectionPlayerTownHall :: proc(w: ^World, selection: Selection) -> bool {
	if !UISelectionTownHall(w, selection) do return false
	kingdom, _ := UISelectionTown(w, selection)
	return UICanControlKingdom(w, kingdom)
}

// --- war orders -----------------------------------------------------------

UIAttackOrderValid :: proc(w: ^World, kingdom, town, targetKingdom, targetTown: int) -> bool {
	if kingdom == targetKingdom do return false
	if !WorldTownExists(w, kingdom, town) || !WorldTownExists(w, targetKingdom, targetTown) {
		return false
	}
	if !FogTownDiscovered(w, targetKingdom, targetTown) do return false
	if w.kingdoms[kingdom].towns[town].attackOrders[targetKingdom][targetTown] {
		return false
	}
	return TownHallSlot(w, targetKingdom, targetTown) >= 0
}

UIDefendOrderValid :: proc(w: ^World, kingdom, town, targetKingdom, targetTown: int) -> bool {
	if targetKingdom == NEUTRAL_KINGDOM do return false
	if kingdom == targetKingdom && town == targetTown do return false
	if !WorldTownExists(w, kingdom, town) || !WorldTownExists(w, targetKingdom, targetTown) {
		return false
	}
	if !FogTownDiscovered(w, targetKingdom, targetTown) do return false
	if KingdomAtWar(w, kingdom, targetKingdom) do return false
	if w.kingdoms[kingdom].towns[town].defendOrders[targetKingdom][targetTown] do return false
	return TownHallSlot(w, targetKingdom, targetTown) >= 0
}

UIAttackTargetExists :: proc(w: ^World, kingdom, town: int) -> bool {
	for targetKingdom in 0..<KINGDOM_SLOTS {
		if !w.kingdomUsed[targetKingdom] do continue
		for targetTown in 0..<TOWN_CAPACITY {
			if !w.kingdoms[targetKingdom].townUsed[targetTown] do continue
			if UIAttackOrderValid(w, kingdom, town, targetKingdom, targetTown) do return true
		}
	}
	return false
}

UIDefendTargetExists :: proc(w: ^World, kingdom, town: int) -> bool {
	for targetKingdom in 0..<KINGDOM_SLOTS {
		if !w.kingdomUsed[targetKingdom] do continue
		for targetTown in 0..<TOWN_CAPACITY {
			if !w.kingdoms[targetKingdom].townUsed[targetTown] do continue
			if UIDefendOrderValid(w, kingdom, town, targetKingdom, targetTown) do return true
		}
	}
	return false
}

UIFusionTargetExists :: proc(w: ^World, kingdom, town: int) -> bool {
	if !WorldTownExists(w, kingdom, town) do return false
	for targetTown in 0..<TOWN_CAPACITY {
		if !w.kingdoms[kingdom].townUsed[targetTown] do continue
		if TownFusionFailure(w, kingdom, town, kingdom, targetTown) == .None do return true
	}
	return false
}

// Counts the town's outgoing attack and defend orders.
UITownOrderCount :: proc(w: ^World, kingdom, town: int) -> int {
	if !WorldTownExists(w, kingdom, town) do return 0
	orders := &w.kingdoms[kingdom].towns[town]
	count := 0
	for targetKingdom in 0..<KINGDOM_SLOTS {
		for targetTown in 0..<TOWN_CAPACITY {
			if !orders.attackOrders[targetKingdom][targetTown] do continue
			if WorldTownExists(w, targetKingdom, targetTown) do count += 1
		}
	}
	for protectedKingdom in 0..<KINGDOMS_CAPACITY {
		for protectedTown in 0..<TOWN_CAPACITY {
			if !orders.defendOrders[protectedKingdom][protectedTown] do continue
			if !WorldTownExists(w, protectedKingdom, protectedTown) do continue
			if protectedKingdom == kingdom && protectedTown == town do continue
			count += 1
		}
	}
	return count
}

// Orders are listed attacks first, then defends.
UITownOrderAt :: proc(w: ^World, kingdom, town, index: int) -> (attack: bool, targetKingdom, targetTown: int, ok: bool) {
	if !WorldTownExists(w, kingdom, town) do return false, -1, -1, false
	orders := &w.kingdoms[kingdom].towns[town]
	count := 0
	for otherKingdom in 0..<KINGDOM_SLOTS {
		for otherTown in 0..<TOWN_CAPACITY {
			if !orders.attackOrders[otherKingdom][otherTown] do continue
			if !WorldTownExists(w, otherKingdom, otherTown) do continue
			if count == index do return true, otherKingdom, otherTown, true
			count += 1
		}
	}
	for protectedKingdom in 0..<KINGDOMS_CAPACITY {
		for protectedTown in 0..<TOWN_CAPACITY {
			if !orders.defendOrders[protectedKingdom][protectedTown] do continue
			if !WorldTownExists(w, protectedKingdom, protectedTown) do continue
			if protectedKingdom == kingdom && protectedTown == town do continue
			if count == index do return false, protectedKingdom, protectedTown, true
			count += 1
		}
	}
	return false, -1, -1, false
}

// --- milestone ------------------------------------------------------------

// The player's first town with an unresolved milestone owns the choice window.
UIMilestoneTown :: proc(w: ^World) -> (kingdom, town: int, pending: bool) {
	local := WorldLocalKingdom(w)
	if local < 0 do return -1, -1, false
	for townSlot in 0..<TOWN_CAPACITY {
		if !w.kingdoms[local].townUsed[townSlot] do continue
		t := &w.kingdoms[local].towns[townSlot]
		if t.milestonePending && t.milestonesChosen < TOWN_MILESTONE_TIER_COUNT {
			return local, townSlot, true
		}
	}
	return -1, -1, false
}

MILESTONE_CAMERA_PAN_SECONDS : f32 : 0.9
UI_FOCUS_CAMERA_PAN_SECONDS : f32 : 0.12

UIMilestoneCameraTarget :: proc(w: ^World, kingdom, town: int) -> (rl.Vector2, bool) {
	if !WorldTownExists(w, kingdom, town) do return {}, false
	if hall := TownHallSlot(w, kingdom, town); hall >= 0 {
		width, height := BuildingTileSize(w.buildings[hall].type)
		return rl.Vector2{
			f32(w.buildings[hall].x)+f32(width)*0.5,
			f32(w.buildings[hall].y)+f32(height)*0.5,
		}, true
	}
	t := &w.kingdoms[kingdom].towns[town]
	width, height := BuildingTileSize(TownHall{})
	return rl.Vector2{f32(t.x)+f32(width)*0.5, f32(t.y)+f32(height)*0.5}, true
}

// A milestone opens a camera session: pan to the first pending town, keep it
// centred while its rewards are chosen, and teleport back to the pre-milestone
// view when nothing is left pending. If another town is queued, pan to it
// without giving the view back first.
WorldMilestoneCameraUpdate :: proc(w: ^World, view: ^WorldView, deltaTime: f32) {
	camera := &view.camera
	cam := &view.milestoneCamera
	kingdom, town, pending := UIMilestoneTown(w)

	if !pending {
		if cam.active {
			camera.target = cam.returnTarget
			camera.zoom = cam.returnZoom
			cam^ = {}
		}
		return
	}

	target, found := UIMilestoneCameraTarget(w, kingdom, town)
	if !found {
		if cam.active {
			camera.target = cam.returnTarget
			camera.zoom = cam.returnZoom
			cam^ = {}
		}
		return
	}

	if !cam.active {
		cam.active = true
		cam.returnTarget = camera.target
		cam.returnZoom = camera.zoom
		cam.kingdom = kingdom
		cam.town = town
		cam.start = camera.target
		cam.target = target
		cam.elapsed = 0
		cam.duration = MILESTONE_CAMERA_PAN_SECONDS
		cam.panning = true
	} else if cam.kingdom != kingdom || cam.town != town {
		cam.kingdom = kingdom
		cam.town = town
		cam.start = camera.target
		cam.target = target
		cam.elapsed = 0
		cam.duration = MILESTONE_CAMERA_PAN_SECONDS
		cam.panning = true
	}

	if cam.panning {
		cam.elapsed += deltaTime
		t := clamp(cam.elapsed/cam.duration, 0, 1)
		smooth := t*t*(3-2*t)
		camera.target.x = cam.start.x+(cam.target.x-cam.start.x)*smooth
		camera.target.y = cam.start.y+(cam.target.y-cam.start.y)*smooth
		if t >= 1 do cam.panning = false
	} else {
		// The choice window blocks map input, but keep the target pinned so the
		// town stays centred even if the player uses camera keys or the wheel.
		camera.target = cam.target
	}
}

UIMilestoneRect :: proc() -> rl.Rectangle {
	width: f32 = 620
	height: f32 = 340
	screenWidth := f32(rl.GetScreenWidth())
	screenHeight := f32(rl.GetScreenHeight())
	return rl.Rectangle{(screenWidth-width)*0.5, (screenHeight-height)*0.5, width, height}
}

UI_MILESTONE_SHARED_H :: 64

// Rewards granted by both paths are shown once, above the two choices.
UIMilestoneSharedRewards :: proc(
	w: ^World,
	kingdom, town: int,
) -> (
	units: bit_set[UnitKind],
	unlocks: bit_set[BuildingKind],
	hasShared: bool,
) {
	optionA, okA := TownMilestoneOption(w, kingdom, town, 0)
	optionB, okB := TownMilestoneOption(w, kingdom, town, 1)
	if !okA || !okB do return

	units = optionA.units & optionB.units
	unlocks = optionA.unlocks & optionB.unlocks
	for kind in UnitKind {
		if kind in units {
			hasShared = true
			break
		}
	}
	if !hasShared {
		for kind in BuildingKind {
			if kind in unlocks {
				hasShared = true
				break
			}
		}
	}
	return
}

UIMilestoneCardRects :: proc(w: ^World, kingdom, town: int, modal: rl.Rectangle) -> [2]rl.Rectangle {
	cardWidth := (modal.width-3*UI_PAD)*0.5
	top := modal.y+82
	_, _, hasShared := UIMilestoneSharedRewards(w, kingdom, town)
	if hasShared do top += UI_MILESTONE_SHARED_H
	height := modal.height-(top-modal.y)-UI_PAD
	return [2]rl.Rectangle{
		{modal.x+UI_PAD, top, cardWidth, height},
		{modal.x+2*UI_PAD+cardWidth, top, cardWidth, height},
	}
}

// --- layout ---------------------------------------------------------------

UIConversionRows :: proc(w: ^World, selection: Selection, kinds: ^[len(UnitKind)]UnitKind) -> int {
	kingdom, town := UISelectionTown(w, selection)
	count := 0
	for kind in UI_CONVERSION_KINDS {
		if TownUnitUnlocked(w, kingdom, town, kind) || TownUnitCount(w, kingdom, town, kind) > 0 ||
			UIConversionCount(w, kingdom, town, .Villager, kind) > 0 ||
			UIConversionCount(w, kingdom, town, kind, .Villager) > 0 {
			kinds[count] = kind
			count += 1
		}
	}
	return count
}

UIConversionRowCount :: proc(w: ^World, selection: Selection) -> int {
	kinds: [len(UnitKind)]UnitKind
	return UIConversionRows(w, selection, &kinds)
}

UIStatCount :: proc(w: ^World, selection: Selection) -> int {
	switch selection.kind {
	case .Unit:
		return 2
	case .Building:
		if UISelectionTownHall(w, selection) {
			building := w.buildings[selection.slot]
			if WorldTownExists(w, building.kingdom, building.town) &&
				w.kingdoms[building.kingdom].towns[building.town].blockadeUntilTick > WorldCurrentTick(w) {
				return 8
			}
			return 7
		}
		kind := BuildingKindOf(w.buildings[selection.slot].type)
		if kind == .DistrictHall do return 3
		if kind == .GiantMortar || kind == .MagicSchool || kind == .SiegeWorkshop ||
			kind == .AlchemistWorkshop || kind == .FireworksGuild || kind == .StarfallSpire {
			return 3
		}
		if kind == .Harbor || kind == .Granary do return 2
		if BuildingIsTraining(kind) do return 2
		return 1
	case .None:
		return 0
	}
	return 0
}

UIUnitEffectCount :: proc(w: ^World, unitSlot: int) -> int {
	if unitSlot < 0 || unitSlot >= UNIT_CAPACITY || !w.unitUsed[unitSlot] do return 0
	count := 0
	for effect in ALL_UNIT_EFFECTS {
		if w.units[unitSlot].effects[effect] do count += 1
	}
	return count
}

UIDescriptionText :: proc(w: ^World, ui: ^UIState) -> cstring {
	if !UISelectionValid(w, ui.selection) do return ""
	switch ui.selection.kind {
	case .Unit:
		return UIUnitDescription(UnitKindOf(w.units[ui.selection.slot].type))
	case .Building:
		return UIBuildingDescription(BuildingKindOf(w.buildings[ui.selection.slot].type))
	case .None:
	}
	return ""
}

UIDescriptionLayout :: proc(w: ^World, ui: ^UIState) -> UIWrapLayout {
	return UIFitWrappedText(
		Loc(UIDescriptionText(w, ui)),
		UI_PANEL_WIDTH-2*UI_PAD,
		UI_DESC_MAX_LINES,
		UI_DESC_TEXT_SIZE,
		UI_DESC_TEXT_MIN_SIZE,
	)
}

// Extra panel height needed when the description wraps past its base slot.
UIDescriptionExtra :: proc(w: ^World, ui: ^UIState) -> f32 {
	base := UI_STAT_Y-UI_DESC_Y-UI_DESC_GAP
	return max(0, UIDescriptionLayout(w, ui).height-base)
}

UIPanelHeight :: proc(w: ^World, ui: ^UIState) -> f32 {
	if ui.selection.kind == .None do return 0
	height: f32
	if UISelectionTownHall(w, ui.selection) {
		kingdom, town := UISelectionTown(w, ui.selection)
		height = UI_GROWTH_Y+UI_GROWTH_H+UI_PAD
		if UICanControlKingdom(w, kingdom) {
			switch ui.tab {
			case .Town:
				rows := UIConversionRowCount(w, ui.selection)
				height = UI_ROWS_TOP + f32(rows)*UI_ROW_HEIGHT + UI_PAD
			case .Orders:
				height = UIOrdersPanelHeight(UITownOrderCount(w, kingdom, town))
			case .Works:
				height = UIConstructionsPanelHeight(TownConstructionCount(w, kingdom, town))
			case .Eras:
				height = UIErasPanelHeight()
			}
		}
	} else {
		height = UI_STAT_Y + f32(UIStatCount(w, ui.selection))*UI_STAT_H + UI_PAD
		if ui.selection.kind == .Unit && UIUnitEffectCount(w, ui.selection.slot) > 0 {
			height += UI_EFFECT_ROW_H
		}
		if ui.selection.kind == .Building && BuildingKindOf(w.buildings[ui.selection.slot].type) == .Home {
			height += 72
		}
	}
	return height+UIDescriptionExtra(w, ui)
}

UIPanelContentRect :: proc(panel: rl.Rectangle, extra: f32) -> rl.Rectangle {
	return {panel.x, panel.y+extra, panel.width, panel.height-extra}
}

UIPanelRect :: proc(w: ^World, ui: ^UIState) -> rl.Rectangle {
	height := UIPanelHeight(w, ui)
	screenHeight := f32(rl.GetScreenHeight())
	y := max(UI_MARGIN, screenHeight-height-UI_MARGIN)
	return rl.Rectangle{UI_MARGIN, y, UI_PANEL_WIDTH, height}
}

UITabTextSize :: proc(panel: rl.Rectangle) -> f32 {
	totalText: f32 = 0
	for label in UI_TOWN_TABS {
		totalText += UITextWidthLocalized(label, UI_TEXT_SIZE, 1)
	}
	padding := f32(len(UI_TOWN_TABS))*12+f32(len(UI_TOWN_TABS)-1)*2
	available := panel.width-2*UI_PAD
	if totalText > 0 && totalText+padding > available {
		return max(12, UI_TEXT_SIZE*(available-padding)/totalText)
	}
	return UI_TEXT_SIZE
}

UITabRects :: proc(panel: rl.Rectangle) -> [len(UI_TOWN_TABS)]rl.Rectangle {
	rects: [len(UI_TOWN_TABS)]rl.Rectangle
	size := UITabTextSize(panel)
	x := panel.x+UI_PAD
	for label, index in UI_TOWN_TABS {
		width := UITextWidthLocalized(label, size, 1)+12
		rects[index] = rl.Rectangle{x, panel.y+UI_TABS_Y, width, UI_TABS_H}
		x += width+2
	}
	return rects
}

UIButtonRects :: proc(panel: rl.Rectangle, index: int) -> (minus, plus: rl.Rectangle) {
	rowY := panel.y+UI_ROWS_TOP+f32(index)*UI_ROW_HEIGHT
	plus = rl.Rectangle{panel.x+panel.width-UI_PAD-UI_BUTTON, rowY+8, UI_BUTTON, UI_BUTTON}
	minus = rl.Rectangle{plus.x-UI_BUTTON-4, plus.y, UI_BUTTON, UI_BUTTON}
	return
}

UIUnitIconRect :: proc(panel: rl.Rectangle, index: int) -> rl.Rectangle {
	rowY := panel.y+UI_ROWS_TOP+f32(index)*UI_ROW_HEIGHT
	return rl.Rectangle{panel.x+UI_PAD, rowY+2, 32, 32}
}

UIOrdersPanelHeight :: proc(orders: int) -> f32 {
	return UI_ROWS_TOP+UI_SECTION_HEADER+f32(max(orders, 1))*UI_ROW_HEIGHT+UI_PAD
}

UIConstructionsPanelHeight :: proc(sites: int) -> f32 {
	return UI_ROWS_TOP+UI_SECTION_HEADER+f32(max(sites, 1))*UI_CONSTRUCTION_ROW_HEIGHT+UI_PAD
}

UIErasPanelHeight :: proc() -> f32 {
	return UI_ROWS_TOP+
		f32(TOWN_MILESTONE_TIER_COUNT)*UI_ERAS_ROW_H+
		f32(TOWN_MILESTONE_TIER_COUNT-1)*UI_ERAS_ROW_GAP+UI_PAD
}

UIOrderCancelRect :: proc(panel: rl.Rectangle, index: int) -> rl.Rectangle {
	rowY := panel.y+UI_ROWS_TOP+UI_SECTION_HEADER+f32(index)*UI_ROW_HEIGHT
	width := max(72, UIButtonLabelWidth("Cancel")+16)
	return rl.Rectangle{
		panel.x+panel.width-UI_PAD-width,
		rowY+(UI_ROW_HEIGHT-UI_TEXT_BUTTON_H)*0.5,
		width,
		UI_TEXT_BUTTON_H,
	}
}

UICommandLabel :: proc(command: UICommand) -> cstring {
	switch command {
	case .Attack:
		return "ATTACK"
	case .Defend:
		return "DEFEND"
	case .Found:
		return "FOUND"
	case .Fuse:
		return "FUSE"
	case .OrderAim:
		return "ORDER"
	case .Build, .Place, .Inspect:
	}
	return "BUILD"
}

UICommandButtonWidth :: proc(command: UICommand) -> f32 {
	return max(UI_COMMAND_BUTTON_W, UIButtonLabelWidth(UICommandLabel(command))+16)
}

UICommandBarRects :: proc() -> (attack, defend, found, fuse: rl.Rectangle) {
	attackWidth := UICommandButtonWidth(.Attack)
	defendWidth := UICommandButtonWidth(.Defend)
	foundWidth := UICommandButtonWidth(.Found)
	fuseWidth := UICommandButtonWidth(.Fuse)
	total := attackWidth+defendWidth+foundWidth+fuseWidth+3*UI_COMMAND_GAP
	x := (f32(rl.GetScreenWidth())-total)*0.5
	y := f32(rl.GetScreenHeight())-UI_MARGIN-UI_COMMAND_BUTTON_H
	attack = rl.Rectangle{x, y, attackWidth, UI_COMMAND_BUTTON_H}
	x += attackWidth+UI_COMMAND_GAP
	defend = rl.Rectangle{x, y, defendWidth, UI_COMMAND_BUTTON_H}
	x += defendWidth+UI_COMMAND_GAP
	found = rl.Rectangle{x, y, foundWidth, UI_COMMAND_BUTTON_H}
	x += foundWidth+UI_COMMAND_GAP
	fuse = rl.Rectangle{x, y, fuseWidth, UI_COMMAND_BUTTON_H}
	return
}

UIFoundButtonEnabled :: proc(w: ^World, kingdom, town: int) -> bool {
	if !UICanControlKingdom(w, kingdom) || !WorldTownExists(w, kingdom, town) do return false
	t := &w.kingdoms[kingdom].towns[town]
	if t.wood < TownFoundingWoodCost(w, kingdom) do return false
	if t.citizens < TOWN_FOUNDING_MIN_CITIZENS do return false
	if TownUnitCount(w, kingdom, town, .Villager) < TownFoundingSettlers(w, kingdom) do return false
	if TownUnitCount(w, kingdom, town, .Builder) <= 0 do return false
	return KingdomFreeTownSlot(w, kingdom) >= 0
}

UIBuildButtonRect :: proc() -> rl.Rectangle {
	height := UI_COMMAND_BUTTON_H
	width := max(height, UIButtonLabelWidth("BUILD")+16)
	return rl.Rectangle{
		f32(rl.GetScreenWidth())-UI_MARGIN-width,
		f32(rl.GetScreenHeight())-UI_MARGIN-height,
		width,
		height,
	}
}

UIPlayerBuildTown :: proc(w: ^World, ui: ^UIState) -> (kingdom, town: int, found: bool) {
	resolved := false
	switch ui.selection.kind {
	case .Unit:
		if ui.selection.slot >= 0 && ui.selection.slot < UNIT_CAPACITY &&
			w.unitUsed[ui.selection.slot] {
			kingdom = w.units[ui.selection.slot].kingdome
			town = w.units[ui.selection.slot].town
			resolved = true
		}
	case .Building:
		if ui.selection.slot >= 0 && ui.selection.slot < BUILDING_CAPACITY &&
			w.buildingUsed[ui.selection.slot] {
			kingdom = w.buildings[ui.selection.slot].kingdom
			town = w.buildings[ui.selection.slot].town
			resolved = true
		}
	case .None:
	}
	if resolved && UICanControlKingdom(w, kingdom) && WorldTownExists(w, kingdom, town) {
		return kingdom, town, true
	}

	local := WorldLocalKingdom(w)
	if local < 0 do return -1, -1, false
	capital := w.kingdoms[local].capitalSlot
	if !WorldTownExists(w, local, capital) do return -1, -1, false
	return local, capital, true
}

UIHasCombatBuildKind :: proc(w: ^World, kingdom, town: int) -> bool {
	if !WorldTownExists(w, kingdom, town) do return false
	for kind in UI_COMBAT_BUILD_KINDS {
		if kind in w.kingdoms[kingdom].towns[town].unlockedBuildings do return true
	}
	return false
}

UIBuildButtonVisible :: proc(w: ^World, ui: ^UIState) -> bool {
	if ui.command == .Build || ui.command == .Place {
		return WorldTownExists(w, ui.buildKingdom, ui.buildTown)
	}
	kingdom, town, found := UIPlayerBuildTown(w, ui)
	return found && TownUnitUnlocked(w, kingdom, town, .CombatBuilder)
}

UIBuildButtonEnabled :: proc(w: ^World, ui: ^UIState) -> bool {
	if ui.command == .Build || ui.command == .Place {
		return WorldTownExists(w, ui.buildKingdom, ui.buildTown)
	}
	kingdom, town, found := UIPlayerBuildTown(w, ui)
	return found && UIHasCombatBuildKind(w, kingdom, town)
}

UIBuildPaletteRects :: proc(w: ^World, kingdom, town: int) -> (rects: [len(UI_COMBAT_BUILD_KINDS)]rl.Rectangle, kinds: [len(UI_COMBAT_BUILD_KINDS)]BuildingKind, count: int) {
	if !WorldTownExists(w, kingdom, town) do return
	townData := &w.kingdoms[kingdom].towns[town]
	for kind in UI_COMBAT_BUILD_KINDS {
		if !(kind in townData.unlockedBuildings) do continue
		kinds[count] = kind
		count += 1
	}
	if count == 0 do return

	hud := UIHudRect(w)
	rects = UIBuildPaletteLayout(UIRightContentEdge(w), hud.y+hud.height, UIBuildButtonRect().y, count)
	return
}

UIBuildPaletteLayout :: proc(right, hudBottom, buttonTop: f32, count: int) -> (rects: [len(UI_COMBAT_BUILD_KINDS)]rl.Rectangle) {
	if count <= 0 do return
	width: f32 = 170
	for kind in UI_COMBAT_BUILD_KINDS {
		nameWidth := rl.MeasureTextEx(UIFont(), Loc(UIBuildingName(kind)), UI_TEXT_SIZE, 1).x
		width = max(width, 44+nameWidth+12)
	}
	height: f32 = 54
	gap: f32 = 6
	// Reserve the maximum alert and banner height so transient notifications
	// cannot move a build option underneath the pointer.
	alertHeight := f32(UI_ALERT_MAX_ROWS)*UI_ALERT_ROW_H-UI_ALERT_GAP+UI_ALERT_PAD*2
	top := hudBottom+8+UI_ENVIRONMENT_BANNER_H+8+alertHeight+8+gap
	available := buttonTop-gap-top
	rows := clamp(int((available+gap)/(height+gap)), 1, count)
	columns := (count+rows-1)/rows
	x := right-f32(columns)*width-f32(columns-1)*gap
	y := buttonTop-gap-(f32(rows)*height+f32(rows-1)*gap)
	for index in 0..<count {
		column := index/rows
		row := index%rows
		rects[index] = rl.Rectangle{x+f32(column)*(width+gap), y+f32(row)*(height+gap), width, height}
	}
	return
}

UIBuildButtonPress :: proc(w: ^World, ui: ^UIState) {
	if ui.command == .Build || ui.command == .Place {
		ui.command = .Inspect
		return
	}
	kingdom, town, found := UIPlayerBuildTown(w, ui)
	if !found || !TownUnitUnlocked(w, kingdom, town, .CombatBuilder) do return
	if !UIHasCombatBuildKind(w, kingdom, town) do return
	ui.buildKingdom = kingdom
	ui.buildTown = town
	ui.command = .Build
	ui.hover = {}
}

UIBuildPalettePress :: proc(w: ^World, ui: ^UIState, mouse: rl.Vector2) -> bool {
	rects, kinds, count := UIBuildPaletteRects(w, ui.buildKingdom, ui.buildTown)
	for index in 0..<count {
		if !rl.CheckCollisionPointRec(mouse, rects[index]) do continue
		ui.buildKind = kinds[index]
		ui.command = .Place
		ui.hover = {}
		return true
	}
	return false
}

// --- conversion state -----------------------------------------------------

UIConversionPending :: proc(w: ^World, kingdom, town: int, kind: UnitKind) -> int {
	if !WorldTownExists(w, kingdom, town) do return 0
	t := &w.kingdoms[kingdom].towns[town]
	pending := 0
	for i in 0..<t.conversionCount {
		job := t.conversions[i]
		if job.from == .Villager && job.to == kind do pending += job.remaining
		if job.from == kind && job.to == .Villager do pending -= job.remaining
	}
	return pending
}

UIConversionCount :: proc(w: ^World, kingdom, town: int, from, to: UnitKind) -> int {
	if !WorldTownExists(w, kingdom, town) do return 0
	t := &w.kingdoms[kingdom].towns[town]
	for i in 0..<t.conversionCount {
		job := t.conversions[i]
		if job.from == from && job.to == to do return job.remaining
	}
	return 0
}

UICanConvertTo :: proc(w: ^World, kingdom, town: int, kind: UnitKind) -> bool {
	if UIConversionCount(w, kingdom, town, kind, .Villager) > 0 do return true
	if !TownUnitAvailable(w, kingdom, town, kind) do return false
	villagers := TownUnitCount(w, kingdom, town, .Villager)
	committed := 0
	t := &w.kingdoms[kingdom].towns[town]
	for i in 0..<t.conversionCount {
		if t.conversions[i].from == .Villager do committed += t.conversions[i].remaining
	}
	return villagers-committed > 0
}

UICanConvertFrom :: proc(w: ^World, kingdom, town: int, kind: UnitKind) -> bool {
	if UIConversionCount(w, kingdom, town, .Villager, kind) > 0 do return true
	if !WorldTownExists(w, kingdom, town) do return false
	count := TownUnitCount(w, kingdom, town, kind)
	committed := 0
	t := &w.kingdoms[kingdom].towns[town]
	for i in 0..<t.conversionCount {
		if t.conversions[i].from == kind do committed += t.conversions[i].remaining
	}
	return count-committed > 0
}

// --- input ----------------------------------------------------------------

WorldUIUpdate :: proc(w: ^World, view: ^WorldView, camera: rl.Camera2D) {
	ui := &view.ui
	// The tile inspector only exists while the right button is held.
	ui.inspectTileValid = false
	if !UISelectionValid(w, ui.selection) {
		ui.selection = {}
		if ui.command == .Attack || ui.command == .Defend || ui.command == .Found ||
			ui.command == .Fuse {
			ui.command = .Inspect
		}
	}

	mouse := InputMousePosition()

	// An unresolved milestone takes over input until the player picks a path.
	if milestoneKingdom, milestoneTown, pending := UIMilestoneTown(w); pending {
		ui.hover = {}
		ui.command = .Inspect
		if InputMousePressed(.LEFT) {
			UIMilestoneClick(w, milestoneKingdom, milestoneTown, mouse)
		}
		return
	}

	if UIHudUpdate(w, view, mouse) do return
	if ui.panel == .Crown {
		UICrownUpdate(w, ui, mouse)
		return
	}
	if UIOrderPanelUpdate(w, view, mouse) do return
	if ui.command == .OrderAim {
		UIOrderTargetingUpdate(w, ui, camera, mouse)
		return
	}

	overUi := false

	buildRect := UIBuildButtonRect()
	buildVisible := UIBuildButtonVisible(w, ui)
	if buildVisible && rl.CheckCollisionPointRec(mouse, buildRect) {
		overUi = true
		ui.hover = {}
		if InputMousePressed(.LEFT) {
			UIBuildButtonPress(w, ui)
			return
		}
	}
	if ui.command == .Build {
		palette, _, count := UIBuildPaletteRects(w, ui.buildKingdom, ui.buildTown)
		for index in 0..<count {
			if !rl.CheckCollisionPointRec(mouse, palette[index]) do continue
			overUi = true
			ui.hover = {}
			if InputMousePressed(.LEFT) {
				UIBuildPalettePress(w, ui, mouse)
				return
			}
		}
	}

	if UISelectionPlayerTownHall(w, ui.selection) {
		attackRect, defendRect, foundRect, fuseRect := UICommandBarRects()
		if rl.CheckCollisionPointRec(mouse, attackRect) ||
			rl.CheckCollisionPointRec(mouse, defendRect) ||
			rl.CheckCollisionPointRec(mouse, foundRect) ||
			rl.CheckCollisionPointRec(mouse, fuseRect) {
			overUi = true
			ui.hover = {}
			if InputMousePressed(.LEFT) {
				UICommandBarPress(w, ui, mouse)
				return
			}
		}
	}

	if ui.command != .Inspect {
		if InputKeyPressed(.ESCAPE) || InputMousePressed(.RIGHT) {
			ui.command = .Inspect
			ui.hover = {}
			return
		}
		if ui.command == .Build || ui.command == .Place {
			if !WorldTownExists(w, ui.buildKingdom, ui.buildTown) {
				ui.command = .Inspect
			}
		} else if !UISelectionPlayerTownHall(w, ui.selection) {
			ui.command = .Inspect
		}
	}

	if InputKeyPressed(.ESCAPE) {
		ui.selection = {}
		ui.command = .Inspect
		return
	}

	if ui.command != .Inspect {
		ui.hover = {}
		UICommandUpdate(w, ui, camera, mouse)
		return
	}

	panel := UIPanelRect(w, ui)
	if overUi {
		ui.hover = {}
	} else if ui.selection.kind != .None && rl.CheckCollisionPointRec(mouse, panel) {
		ui.hover = {}
	} else {
		ui.hover = UIFindAt(w, camera, mouse)
	}

	// Holding right-click inspects the tile under the cursor wherever it moves.
	if InputMouseDown(.RIGHT) && !overUi &&
		!(ui.selection.kind != .None && rl.CheckCollisionPointRec(mouse, panel)) {
		if tileX, tileY, ok := UITileAtMouse(w, camera, mouse); ok {
			if FogTileExplored(w, tileX, tileY) {
				ui.inspectTileX = tileX
				ui.inspectTileY = tileY
				ui.inspectTileValid = true
			}
		}
	}

	if !InputMousePressed(.LEFT) do return
	if ui.selection.kind != .None && rl.CheckCollisionPointRec(mouse, panel) {
		UIPanelClick(w, view, panel, mouse)
		return
	}
	ui.selection = ui.hover
	if !UISelectionValid(w, ui.selection) do ui.selection = {}
}

UICommandUpdate :: proc(w: ^World, ui: ^UIState, camera: rl.Camera2D, mouse: rl.Vector2) {
	panel := UIPanelRect(w, ui)
	if rl.CheckCollisionPointRec(mouse, panel) do return

	if ui.command == .Place {
		if !WorldTownExists(w, ui.buildKingdom, ui.buildTown) {
			ui.command = .Inspect
			return
		}
		tileX, tileY, ok := UITileAtMouse(w, camera, mouse)
		if !ok do return
		if TownCombatConstructionFailure(w, ui.buildKingdom, ui.buildTown, ui.buildKind, tileX, tileY) != .None {
			return
		}
		if !InputMousePressed(.LEFT) do return
		WorldQueueCommand(
			w,
			ui.buildKingdom,
			CommandBuildCombat{
				town = ui.buildTown,
				kind = ui.buildKind,
				x = tileX,
				y = tileY,
			},
		)
		return
	}
	if ui.command == .Build do return

	if ui.command == .Found {
		kingdom, town := UISelectionTown(w, ui.selection)
		if !WorldTownExists(w, kingdom, town) {
			ui.command = .Inspect
			return
		}
		tileX, tileY, ok := UITileAtMouse(w, camera, mouse)
		if !ok do return
		if TownFoundingFailure(w, kingdom, town, tileX, tileY) != .None do return
		if !InputMousePressed(.LEFT) do return
		if WorldQueueCommand(w, kingdom, CommandFoundTown{town = town, x = tileX, y = tileY}) {
			ui.command = .Inspect
		}
		return
	}

	kingdom, town := UISelectionTown(w, ui.selection)
	if !WorldTownExists(w, kingdom, town) {
		ui.command = .Inspect
		return
	}

	switch ui.command {
	case .Attack, .Defend:
		targetKingdom, targetTown, _, found := UIFindTownAt(w, camera, mouse)
		if !found do return
		valid := UIDefendOrderValid(w, kingdom, town, targetKingdom, targetTown)
		if ui.command == .Attack {
			valid = UIAttackOrderValid(w, kingdom, town, targetKingdom, targetTown)
		}
		if !valid || !InputMousePressed(.LEFT) do return
		if ui.command == .Attack {
			WorldQueueCommand(
				w,
				kingdom,
				CommandAttackTown{town = town, targetKingdom = targetKingdom, targetTown = targetTown},
			)
		} else {
			WorldQueueCommand(
				w,
				kingdom,
				CommandDefendTown{town = town, targetKingdom = targetKingdom, targetTown = targetTown},
			)
		}
		ui.command = .Inspect

	case .Fuse:
		targetKingdom, targetTown, _, found := UIFindTownAt(w, camera, mouse)
		if !found do return
		if TownFusionFailure(w, kingdom, town, targetKingdom, targetTown) != .None do return
		if !InputMousePressed(.LEFT) do return
		if WorldQueueCommand(
			w,
			kingdom,
			CommandFuseTown{town = town, targetKingdom = targetKingdom, targetTown = targetTown},
		) {
			ui.command = .Inspect
		}
		return

	case .Build, .Found, .Place, .Inspect, .OrderAim:
	}
}

UIPanelClick :: proc(w: ^World, view: ^WorldView, panel: rl.Rectangle, mouse: rl.Vector2) {
	ui := &view.ui
	content := UIPanelContentRect(panel, UIDescriptionExtra(w, ui))
	if UISelectionPlayerTownHall(w, ui.selection) {
		for rect, index in UITabRects(content) {
			if rl.CheckCollisionPointRec(mouse, rect) {
				ui.tab = UITownTab(index)
				return
			}
		}

		switch ui.tab {
		case .Town:
			UIConversionClick(w, view, content, mouse)
		case .Orders:
			UIOrdersClick(w, ui, content, mouse)
		case .Works:
			// Construction sites are automatic; the tab is read-only.
		case .Eras:
			// Milestone choices are read-only once made.
		}
		return
	}

	UIConversionClick(w, view, content, mouse)
}

UIOrdersClick :: proc(w: ^World, ui: ^UIState, panel: rl.Rectangle, mouse: rl.Vector2) {
	kingdom, town := UISelectionTown(w, ui.selection)
	orders := UITownOrderCount(w, kingdom, town)
	for index in 0..<orders {
		if !rl.CheckCollisionPointRec(mouse, UIOrderCancelRect(panel, index)) do continue
		attack, targetKingdom, targetTown, found := UITownOrderAt(w, kingdom, town, index)
		if !found do return
		if attack {
			WorldQueueCommand(
				w,
				kingdom,
				CommandStopAttack{town = town, targetKingdom = targetKingdom, targetTown = targetTown},
			)
		} else {
			WorldQueueCommand(
				w,
				kingdom,
				CommandStopDefend{town = town, targetKingdom = targetKingdom, targetTown = targetTown},
			)
		}
		return
	}
}

UICommandBarPress :: proc(w: ^World, ui: ^UIState, mouse: rl.Vector2) {
	kingdom, town := UISelectionTown(w, ui.selection)
	attackRect, defendRect, foundRect, fuseRect := UICommandBarRects()
	if rl.CheckCollisionPointRec(mouse, attackRect) {
		if ui.command == .Attack {
			ui.command = .Inspect
		} else if UIAttackTargetExists(w, kingdom, town) {
			ui.command = .Attack
		}
		ui.hover = {}
		return
	}
	if rl.CheckCollisionPointRec(mouse, defendRect) {
		if ui.command == .Defend {
			ui.command = .Inspect
		} else if UIDefendTargetExists(w, kingdom, town) {
			ui.command = .Defend
		}
		ui.hover = {}
		return
	}
	if rl.CheckCollisionPointRec(mouse, foundRect) {
		if ui.command == .Found {
			ui.command = .Inspect
		} else if UIFoundButtonEnabled(w, kingdom, town) {
			ui.command = .Found
		}
		ui.hover = {}
		return
	}
	if rl.CheckCollisionPointRec(mouse, fuseRect) {
		if ui.command == .Fuse {
			ui.command = .Inspect
		} else if UIFusionTargetExists(w, kingdom, town) {
			ui.command = .Fuse
		}
		ui.hover = {}
	}
}

UITileAtMouse :: proc(w: ^World, camera: rl.Camera2D, mouse: rl.Vector2) -> (tileX, tileY: int, ok: bool) {
	if w.maxX == 0 || w.maxY == 0 do return 0, 0, false
	world := rl.GetScreenToWorld2D(mouse, camera)
	return int(WorldWrapPosition(world.x, f32(w.maxX))),
		int(WorldWrapPosition(world.y, f32(w.maxY))),
		true
}

UIMilestoneClick :: proc(w: ^World, kingdom, town: int, mouse: rl.Vector2) {
	modal := UIMilestoneRect()
	cards := UIMilestoneCardRects(w, kingdom, town, modal)
	for card, option in cards {
		if rl.CheckCollisionPointRec(mouse, card) {
			WorldQueueCommand(w, kingdom, CommandChooseMilestone{town = town, option = option})
			return
		}
	}
}

UIFindBuildingAt :: proc(w: ^World, camera: rl.Camera2D, mouse: rl.Vector2) -> Selection {
	world := rl.GetScreenToWorld2D(mouse, camera)
	if w.maxX == 0 || w.maxY == 0 do return {}
	tileX := int(WorldWrapPosition(world.x, f32(w.maxX)))
	tileY := int(WorldWrapPosition(world.y, f32(w.maxY)))
	if tileX < 0 || tileX >= int(w.maxX) || tileY < 0 || tileY >= int(w.maxY) {
		return {}
	}
	slot := w.tileBuilding[tileX*int(w.maxY)+tileY]
	if slot >= 0 && slot < BUILDING_CAPACITY && w.buildingUsed[slot] && FogBuildingVisible(w, slot) {
		return Selection{kind = .Building, slot = slot}
	}
	return {}
}

UIFindTownAt :: proc(w: ^World, camera: rl.Camera2D, mouse: rl.Vector2) -> (kingdom, town, hallSlot: int, found: bool) {
	selection := UIFindBuildingAt(w, camera, mouse)
	if selection.kind == .Building {
		kingdom = w.buildings[selection.slot].kingdom
		town = w.buildings[selection.slot].town
		if !WorldTownExists(w, kingdom, town) do return -1, -1, -1, false
		hallSlot = TownHallSlot(w, kingdom, town)
		if hallSlot < 0 do return -1, -1, -1, false
		return kingdom, town, hallSlot, true
	}

	// Discovered but currently fogged towns remain valid order targets.
	tileX, tileY, ok := UITileAtMouse(w, camera, mouse)
	if !ok do return -1, -1, -1, false
	kingdom, town, found = FogFindTownAt(w, tileX, tileY)
	if !found do return -1, -1, -1, false
	hallSlot = TownHallSlot(w, kingdom, town)
	return
}

UIFindAt :: proc(w: ^World, camera: rl.Camera2D, mouse: rl.Vector2) -> Selection {
	world := rl.GetScreenToWorld2D(mouse, camera)
	worldWidth := f32(w.maxX)
	worldHeight := f32(w.maxY)
	px := WorldWrapPosition(world.x, worldWidth)
	py := WorldWrapPosition(world.y, worldHeight)

	bestSlot := -1
	bestDistance: f32 = 1e9
	// Only the buckets around the cursor can hold a unit under it. Walking every
	// slot made hover picking cost a full world scan each frame.
	chunkSize := w.spatial.chunkSize
	if chunkSize > 0 && w.spatial.chunksX > 0 && w.spatial.chunksY > 0 {
		centerChunkX := int(px)/chunkSize
		centerChunkY := int(py)/chunkSize
		for offsetX in -1..=1 {
			chunkX := WorldWrapCoordinate(centerChunkX+offsetX, w.spatial.chunksX)
			for offsetY in -1..=1 {
				chunkY := WorldWrapCoordinate(centerChunkY+offsetY, w.spatial.chunksY)
				chunk := chunkX*w.spatial.chunksY+chunkY
				for unitSlot := w.spatial.unitHead[chunk]; unitSlot >= 0;
					unitSlot = w.spatial.unitNext[unitSlot] {
					if !w.unitUsed[unitSlot] do continue
					if w.units.type[unitSlot] == nil do continue
					if !FogUnitVisible(w, unitSlot) do continue
					if state, ok := w.units.state[unitSlot].(StateConverting); ok && state.inside {
						continue
					}

					scale := UnitSpriteScale(UnitKindOf(w.units.type[unitSlot]))
					x, y := UnitRenderPosition(w, unitSlot)
					if px < x-scale*0.5 || px > x+scale*0.5 || py < y+0.5-scale || py > y+0.5 {
						continue
					}
					dx := px-x
					dy := py-y
					distance := dx*dx+dy*dy
					if distance < bestDistance {
						bestDistance = distance
						bestSlot = unitSlot
					}
				}
			}
		}
	}
	if bestSlot >= 0 {
		return Selection{kind = .Unit, slot = bestSlot}
	}

	tileX := int(px)
	tileY := int(py)
	if tileX >= 0 && tileX < int(w.maxX) && tileY >= 0 && tileY < int(w.maxY) {
		slot := w.tileBuilding[tileX*int(w.maxY)+tileY]
		if slot >= 0 && slot < BUILDING_CAPACITY && w.buildingUsed[slot] && FogBuildingVisible(w, slot) {
			return Selection{kind = .Building, slot = slot}
		}
	}
	return {}
}

UIConversionClick :: proc(w: ^World, view: ^WorldView, panel: rl.Rectangle, mouse: rl.Vector2) {
	ui := &view.ui
	if !UISelectionTownHall(w, ui.selection) do return
	kingdom, town := UISelectionTown(w, ui.selection)
	if !UICanControlKingdom(w, kingdom) do return

	kinds: [len(UnitKind)]UnitKind
	count := UIConversionRows(w, ui.selection, &kinds)
	step := 1
	if InputKeyDown(.LEFT_SHIFT) || InputKeyDown(.RIGHT_SHIFT) do step = 10
	for i in 0..<count {
		kind := kinds[i]
		if rl.CheckCollisionPointRec(mouse, UIUnitIconRect(panel, i)) {
			UIUnitFocusCamera(w, view, kingdom, town, kind)
			return
		}
		minus, plus := UIButtonRects(panel, i)
		if rl.CheckCollisionPointRec(mouse, plus) {
			if UICanConvertTo(w, kingdom, town, kind) {
				if UIConversionCount(w, kingdom, town, kind, .Villager) > 0 {
					WorldQueueCommand(
						w,
						kingdom,
						CommandRemoveConversion{town = town, from = kind, to = .Villager, count = step},
					)
				} else {
					WorldQueueCommand(
						w,
						kingdom,
						CommandQueueConversion{town = town, from = .Villager, to = kind, count = step},
					)
				}
			}
			return
		}
		if rl.CheckCollisionPointRec(mouse, minus) {
			if UICanConvertFrom(w, kingdom, town, kind) {
				if UIConversionCount(w, kingdom, town, .Villager, kind) > 0 {
					WorldQueueCommand(
						w,
						kingdom,
						CommandRemoveConversion{town = town, from = .Villager, to = kind, count = step},
					)
				} else {
					WorldQueueCommand(
						w,
						kingdom,
						CommandQueueConversion{town = town, from = kind, to = .Villager, count = step},
					)
				}
			}
			return
		}
	}
}

// Clicking a unit icon cycles the camera through that town's units of the
// kind, so repeated clicks visit each one in turn.
UIUnitFocusCamera :: proc(w: ^World, view: ^WorldView, kingdom, town: int, kind: UnitKind) {
	worldWidth := f32(w.maxX)
	worldHeight := f32(w.maxY)
	if worldWidth <= 0 || worldHeight <= 0 do return

	cam := &view.focusCamera
	startSlot := 0
	if cam.hasUnit && cam.kind == kind && cam.kingdom == kingdom && cam.town == town {
		startSlot = cam.unitSlot+1
	}

	for offset in 0..<UNIT_CAPACITY {
		slot := WorldWrapCoordinate(startSlot+offset, UNIT_CAPACITY)
		if !w.unitUsed[slot] || w.units[slot].type == nil do continue
		if w.units[slot].kingdome != kingdom || w.units[slot].town != town do continue
		if UnitKindOf(w.units[slot].type) != kind do continue

		camera := &view.camera
		camera.target.x = WorldWrapPosition(camera.target.x, worldWidth)
		camera.target.y = WorldWrapPosition(camera.target.y, worldHeight)

		x, y := UnitRenderPosition(w, slot)
		cam.kind = kind
		cam.unitSlot = slot
		cam.hasUnit = true
		cam.kingdom = kingdom
		cam.town = town
		cam.active = true
		cam.elapsed = 0
		cam.duration = UI_FOCUS_CAMERA_PAN_SECONDS
		cam.start = camera.target
		cam.target = rl.Vector2{
			camera.target.x+WorldShortestWrappedDelta(x-camera.target.x, worldWidth),
			camera.target.y+WorldShortestWrappedDelta(y-camera.target.y, worldHeight),
		}
		return
	}
}

WorldFocusCameraUpdate :: proc(view: ^WorldView, deltaTime: f32) {
	cam := &view.focusCamera
	if !cam.active do return

	cam.elapsed += deltaTime
	t := clamp(cam.elapsed/max(cam.duration, 0.0001), 0, 1)
	// Ease-out keeps the jump quick while still reading as motion.
	smooth := 1-(1-t)*(1-t)
	view.camera.target.x = cam.start.x+(cam.target.x-cam.start.x)*smooth
	view.camera.target.y = cam.start.y+(cam.target.y-cam.start.y)*smooth
	if t >= 1 do cam.active = false
}

// --- drawing --------------------------------------------------------------

WorldUIDraw :: proc(w: ^World, renderer: ^WorldRenderer, camera: rl.Camera2D, ui: ^UIState) {
	milestoneKingdom, milestoneTown, milestonePending := UIMilestoneTown(w)

	UIDrawOrderArrows(w, camera, ui.selection)
	if ui.command == .Attack || ui.command == .Defend || ui.command == .Fuse {
		UIDrawCommandTargets(w, camera, ui)
	}
	UIDrawAegisDomes(w, camera)
	UIDrawOrderActiveAreas(w, camera)
	UIDrawOrderPreview(w, camera, ui)
	UIDrawSurveyOverlay(w, camera, ui)
	if ui.hover.kind != ui.selection.kind || ui.hover.slot != ui.selection.slot {
		UIDrawTownArea(w, camera, ui.hover, true)
	}
	UIDrawTownArea(w, camera, ui.selection, false)
	UIDrawHover(w, camera, ui.hover, ui.selection)
	if UISelectionValid(w, ui.selection) {
		UIDrawSelection(w, camera, ui.selection)
	}

	panel := UIPanelRect(w, ui)
	UIDrawPanel(w, renderer, ui, panel)
	if !milestonePending {
		UIDrawCommandBar(w, renderer, ui)
		UIDrawBuildButton(w, ui)
		UIDrawBuildPalette(w, renderer, ui)
		UIDrawOrderPanel(w, renderer, ui)
	}
	UIDrawBuildPreview(w, renderer, camera, ui)
	UIDrawFoundPreview(w, renderer, camera, ui)
	UIDrawCommandHint(w, ui, camera)
	if !milestonePending {
		UIDrawHud(w, ui)
		UIDrawEnvironmentBanner(w)
		UIDrawTileInfo(w, ui, camera)
		UIDrawSidePanel(w, ui)
		UIDrawAlerts(w, renderer)
		if ui.panel == .Crown {
			UIDrawCrownPanel(w, renderer, ui)
		} else {
			UIDrawHoveredOrderTooltip(w)
		}
	}

	if milestonePending {
		UIDrawMilestone(w, renderer, milestoneKingdom, milestoneTown)
	}
}

// The town's buildable area, drawn as a tile-approximated circle when its hall
// is selected, and faintly while it is only hovered.
UIDrawTownArea :: proc(w: ^World, camera: rl.Camera2D, selection: Selection, faint: bool) {
	if selection.kind != .Building do return
	if !UISelectionTownHall(w, selection) do return
	building := w.buildings[selection.slot]
	UIDrawTownAreaFor(w, camera, building.kingdom, building.town, faint)
}

UIDrawTownAreaFor :: proc(w: ^World, camera: rl.Camera2D, kingdom, townSlot: int, faint: bool) {
	if !WorldTownExists(w, kingdom, townSlot) do return

	accent := FactionColor(w, kingdom)
	fillAlpha: u8 = faint ? 8 : 24
	lineAlpha: u8 = faint ? 70 : 140
	fill := rl.Color{accent[0], accent[1], accent[2], fillAlpha}
	line := rl.Color{accent[0], accent[1], accent[2], lineAlpha}
	thickness := 1/camera.zoom

	areaMinX, areaMaxX, areaMinY, areaMaxY := TownAreaBounds(w, kingdom, townSlot)
	minX := max(0, areaMinX)
	maxX := min(int(w.maxX)-1, areaMaxX)
	minY := max(0, areaMinY)
	maxY := min(int(w.maxY)-1, areaMaxY)

	// Only iterate tiles that can actually be on screen.
	halfWidth := f32(rl.GetScreenWidth())/(2*camera.zoom)
	halfHeight := f32(rl.GetScreenHeight())/(2*camera.zoom)
	minX = max(minX, int(camera.target.x-halfWidth)-1)
	maxX = min(maxX, int(camera.target.x+halfWidth)+1)
	minY = max(minY, int(camera.target.y-halfHeight)-1)
	maxY = min(maxY, int(camera.target.y+halfHeight)+1)
	if minX > maxX || minY > maxY do return

	rl.BeginMode2D(camera)
	for x in minX ..= maxX {
		for y in minY ..= maxY {
			if !TownPointInArea(w, kingdom, townSlot, x, y) do continue
			rl.DrawRectangleRec(rl.Rectangle{f32(x), f32(y), 1, 1}, fill)
			if !TownPointInArea(w, kingdom, townSlot, x+1, y) {
				rl.DrawRectangleRec(rl.Rectangle{f32(x)+1-thickness, f32(y), thickness, 1}, line)
			}
			if !TownPointInArea(w, kingdom, townSlot, x-1, y) {
				rl.DrawRectangleRec(rl.Rectangle{f32(x), f32(y), thickness, 1}, line)
			}
			if !TownPointInArea(w, kingdom, townSlot, x, y+1) {
				rl.DrawRectangleRec(rl.Rectangle{f32(x), f32(y)+1-thickness, 1, thickness}, line)
			}
			if !TownPointInArea(w, kingdom, townSlot, x, y-1) {
				rl.DrawRectangleRec(rl.Rectangle{f32(x), f32(y), 1, thickness}, line)
			}
		}
	}
	rl.EndMode2D()
}

// A soft shield over every town that still has Aegis left. The dome follows the
// town footprint so it reads as protection rather than a generic circle.
UIDrawAegisDomes :: proc(w: ^World, camera: rl.Camera2D) {
	for kingdomSlot in 0..<KINGDOM_SLOTS {
		if !w.kingdomUsed[kingdomSlot] do continue
		for townSlot in 0..<TOWN_CAPACITY {
			if !w.kingdoms[kingdomSlot].townUsed[townSlot] do continue
			if !FogTownDiscovered(w, kingdomSlot, townSlot) do continue
			UIDrawAegisDome(w, camera, kingdomSlot, townSlot)
		}
	}
}

UIDrawAegisDome :: proc(w: ^World, camera: rl.Camera2D, kingdom, townSlot: int) {
	if !WorldTownExists(w, kingdom, townSlot) do return
	t := &w.kingdoms[kingdom].towns[townSlot]
	maximum := TownAegisMax(w, kingdom, townSlot)
	if maximum <= d32.ZERO do return

	ratio := clamp(PositionToF32(t.orderWard)/PositionToF32(maximum), 0, 1)
	flash := clamp(t.aegisFlash/0.65, 0, 1)
	if ratio <= 0 && flash <= 0 do return

	accent := FactionColor(w, kingdom)
	pulse := 0.5+0.5*math.sin(w.simulationTime*2.1)
	fillAlpha := u8(clamp((8+14*ratio)*(0.78+0.22*pulse)+44*flash, 0, 255))
	lineAlpha := u8(clamp(58+92*ratio+80*flash, 0, 255))
	shield := rl.Color{
		u8((int(accent[0])+118*2)/3),
		u8((int(accent[1])+200*2)/3),
		u8((int(accent[2])+240*2)/3),
		fillAlpha,
	}
	line := rl.Color{shield.r, shield.g, shield.b, lineAlpha}
	thickness := 1/camera.zoom

	areaMinX, areaMaxX, areaMinY, areaMaxY := TownAreaBounds(w, kingdom, townSlot)
	halfWidth := f32(rl.GetScreenWidth())/(2*camera.zoom)
	halfHeight := f32(rl.GetScreenHeight())/(2*camera.zoom)
	minX := max(max(0, areaMinX), int(camera.target.x-halfWidth)-1)
	maxX := min(min(int(w.maxX)-1, areaMaxX), int(camera.target.x+halfWidth)+1)
	minY := max(max(0, areaMinY), int(camera.target.y-halfHeight)-1)
	maxY := min(min(int(w.maxY)-1, areaMaxY), int(camera.target.y+halfHeight)+1)
	if minX > maxX || minY > maxY do return

	rl.BeginMode2D(camera)
	for x in minX ..= maxX {
		for y in minY ..= maxY {
			if !TownPointInArea(w, kingdom, townSlot, x, y) do continue
			rl.DrawRectangleRec(rl.Rectangle{f32(x), f32(y), 1, 1}, shield)
			if !TownPointInArea(w, kingdom, townSlot, x+1, y) {
				rl.DrawRectangleRec(rl.Rectangle{f32(x)+1-thickness, f32(y), thickness, 1}, line)
			}
			if !TownPointInArea(w, kingdom, townSlot, x-1, y) {
				rl.DrawRectangleRec(rl.Rectangle{f32(x), f32(y), thickness, 1}, line)
			}
			if !TownPointInArea(w, kingdom, townSlot, x, y+1) {
				rl.DrawRectangleRec(rl.Rectangle{f32(x), f32(y)+1-thickness, 1, thickness}, line)
			}
			if !TownPointInArea(w, kingdom, townSlot, x, y-1) {
				rl.DrawRectangleRec(rl.Rectangle{f32(x), f32(y), 1, thickness}, line)
			}
		}
	}

	// A faint bubble outline and an impact ripple make the ward legible without
	// hiding the town underneath.
	bubble := rl.Color{shield.r, shield.g, shield.b, u8(30+38*ratio)}
	for index in 0..<TownAreaCircleCount(w, kingdom, townSlot) {
		circleX, circleY, radius := TownAreaCircle(w, kingdom, townSlot, index)
		centerX := f32(circleX)+2
		centerY := f32(circleY)+2
		if abs(WorldShortestWrappedDelta(centerX-camera.target.x, f32(w.maxX))) >
			halfWidth+f32(radius)+2 {
			continue
		}
		if abs(WorldShortestWrappedDelta(centerY-camera.target.y, f32(w.maxY))) >
			halfHeight+f32(radius)+2 {
			continue
		}
		rl.DrawCircleLines(i32(centerX), i32(centerY), f32(radius)+1.2, bubble)
	}
	if flash > 0 {
		progress := 1-flash
		ripple := rl.Color{214, 240, 255, u8(flash*170)}
		rl.DrawCircleV(
			rl.Vector2{t.aegisFlashX, t.aegisFlashY},
			0.5+progress*1.4,
			rl.Color{198, 238, 255, u8(flash*44)},
		)
		rl.DrawCircleLines(
			i32(t.aegisFlashX),
			i32(t.aegisFlashY),
			0.7+progress*2.6,
			ripple,
		)
	}
	rl.EndMode2D()
}

UIDrawHover :: proc(w: ^World, camera: rl.Camera2D, hover, selection: Selection) {
	if hover.kind == .None do return
	if hover.kind == selection.kind && hover.slot == selection.slot do return
	if !UISelectionValid(w, hover) do return

	fill := rl.Color{240, 232, 210, 28}
	line := rl.Color{240, 232, 210, 120}
	thickness := 1.2/camera.zoom

	rl.BeginMode2D(camera)
	switch hover.kind {
	case .Unit:
		scale := UnitSpriteScale(UnitKindOf(w.units[hover.slot].type))
		x, y := UnitRenderPosition(w, hover.slot)
		rect := rl.Rectangle{x-scale*0.5, y+0.5-scale, scale, scale}
		rl.DrawRectangleRec(rect, fill)
		rl.DrawRectangleLinesEx(rect, thickness, line)
	case .Building:
		width, height := BuildingTileSize(w.buildings[hover.slot].type)
		rect := rl.Rectangle {
			f32(w.buildings.x[hover.slot]),
			f32(w.buildings.y[hover.slot]),
			f32(width),
			f32(height),
		}
		rl.DrawRectangleRec(rect, fill)
		rl.DrawRectangleLinesEx(rect, thickness, line)
	case .None:
	}
	rl.EndMode2D()
}

UIDrawSelection :: proc(w: ^World, camera: rl.Camera2D, selection: Selection) {
	rl.BeginMode2D(camera)
	color := rl.Color{236, 204, 116, 220}
	thickness := 1.4/camera.zoom
	switch selection.kind {
	case .Unit:
		scale := UnitSpriteScale(UnitKindOf(w.units[selection.slot].type))
		x, y := UnitRenderPosition(w, selection.slot)
		rect := rl.Rectangle{x-scale*0.5, y+0.5-scale, scale, scale}
		rl.DrawRectangleLinesEx(rect, thickness, color)
	case .Building:
		width, height := BuildingTileSize(w.buildings[selection.slot].type)
		rect := rl.Rectangle {
			f32(w.buildings.x[selection.slot]),
			f32(w.buildings.y[selection.slot]),
			f32(width),
			f32(height),
		}
		rl.DrawRectangleLinesEx(rect, thickness, color)
	case .None:
	}
	rl.EndMode2D()
}

UIDrawStatLabel :: proc(stat: UIStat, x, y: f32, size := UI_TEXT_SIZE) {
	localized := Loc(stat.label)
	UIDrawTextEx(UIFont(), localized, rl.Vector2{x, y}, size, 1, UI_COLOR_DIM)
	if stat.icon.id == 0 do return
	width := rl.MeasureTextEx(UIFont(), localized, size, 1).x
	source := rl.Rectangle{0, 0, f32(stat.icon.width), f32(stat.icon.height)}
	rl.DrawTexturePro(stat.icon, source, rl.Rectangle{x+width+2, y-1, 16, 16}, rl.Vector2{0, 0}, 0, rl.WHITE)
}

UIDrawPanel :: proc(w: ^World, renderer: ^WorldRenderer, ui: ^UIState, panel: rl.Rectangle) {
	rl.DrawRectangleRec(panel, UI_COLOR_BG)
	rl.DrawRectangleLinesEx(panel, 2, UI_COLOR_BORDER)
	inner := rl.Rectangle{panel.x+3, panel.y+3, panel.width-6, panel.height-6}
	rl.DrawRectangleLinesEx(inner, 1, UI_COLOR_BORDER_INNER)

	kingdom, town := UISelectionTown(w, ui.selection)
	accent := FactionColor(w, kingdom)

	head := rl.Rectangle{panel.x+3, panel.y+3, panel.width-6, UI_HEADER_H-3}
	rl.DrawRectangleRec(head, UI_COLOR_HEADER)
	rl.DrawRectangleRec(rl.Rectangle{panel.x+3, panel.y+3, 4, UI_HEADER_H-3}, accent)
	rl.DrawRectangleRec(
		rl.Rectangle{panel.x+3, panel.y+UI_HEADER_H-1, panel.width-6, 1},
		UI_COLOR_BORDER_INNER,
	)

	portrait := rl.Rectangle{panel.x+UI_PAD, panel.y+14, 64, 64}
	rl.DrawRectangleRec(portrait, rl.Color{16, 15, 18, 255})
	rl.DrawRectangleLinesEx(portrait, 1, UI_COLOR_BORDER_INNER)
	UIDrawPortrait(w, renderer, ui, portrait)

	titleX := portrait.x+portrait.width+12
	title: cstring
	switch ui.selection.kind {
	case .Unit:
		title = UIUnitName(UnitKindOf(w.units[ui.selection.slot].type))
	case .Building:
		kind := BuildingKindOf(w.buildings[ui.selection.slot].type)
		title = UIBuildingName(kind)
		if kind == .DistrictHall do title = UIDistrictHallName(w, ui.selection.slot)
		if kind == .TownHall && w.buildings[ui.selection.slot].kingdom == NEUTRAL_KINGDOM {
			title = "Independent Hall"
		}
	case .None:
	}
	titleSpace := panel.x+panel.width-UI_PAD-titleX
	titleSize := UI_TITLE_SIZE
	titleLocalized := Loc(title)
	titleWidth := rl.MeasureTextEx(UITitleFont(), titleLocalized, titleSize, 1).x
	if titleWidth > titleSpace do titleSize = max(16, titleSize*titleSpace/titleWidth)
	UIDrawTextEx(UITitleFont(), titleLocalized, rl.Vector2{titleX, panel.y+10}, titleSize, 1, UI_COLOR_GOLD)
	if WorldTownExists(w, kingdom, town) {
		subtitle := fmt.ctprintf(
			"%s  -  %s",
			NameKingdomCString(w, kingdom),
			NameTownCString(w, kingdom, town),
		)
		UIText(subtitle, titleX, panel.y+48, UI_COLOR_DIM)
		if UISelectionTownHall(w, ui.selection) && UICanControlKingdom(w, kingdom) {
			villagers := fmt.ctprintf("%d villagers", TownUnitCount(w, kingdom, town, .Villager))
			subtitleWidth := rl.MeasureTextEx(UIFont(), Loc(subtitle), UI_TEXT_SIZE, 1).x
			villagersWidth := rl.MeasureTextEx(UIFont(), Loc(villagers), UI_TEXT_SIZE, 1).x
			if titleX+subtitleWidth+16+villagersWidth <= panel.x+panel.width-UI_PAD {
				UITextRight(villagers, panel.x+panel.width-UI_PAD, panel.y+48, UI_COLOR_DIM)
			}
		}
	}

	desc := UIDescriptionLayout(w, ui)
	extra := UIDescriptionExtra(w, ui)
	content := UIPanelContentRect(panel, extra)
	descText := Loc(UIDescriptionText(w, ui))
	if desc.count > 0 {
		UIDrawWrappedText(descText, desc, panel.x+UI_PAD, panel.y+UI_DESC_Y, UI_COLOR_TEXT)
	}

	stats: [8]UIStat
	statCount := UIFillStats(w, renderer, ui, &stats)
	if UISelectionTownHall(w, ui.selection) {
		gap: f32 = 12
		colWidth := (content.width-2*UI_PAD-gap)*0.5
		scale: f32 = 1
		for i in 0..<statCount {
			labelWidth := UITextWidthLocalized(stats[i].label, UI_TEXT_SIZE, 1)
			if stats[i].icon.id != 0 do labelWidth += 18
			valueWidth := UITextWidthLocalized(stats[i].value, UI_TEXT_SIZE, 1)
			if labelWidth+valueWidth+8 > colWidth && labelWidth+valueWidth > 0 {
				scale = min(scale, max(0.5, (colWidth-8)/(labelWidth+valueWidth)))
			}
		}
		size := max(11, UI_TEXT_SIZE*scale)
		leftLabelX := content.x+UI_PAD
		leftValueRight := leftLabelX+colWidth
		rightLabelX := leftValueRight+gap
		rightValueRight := rightLabelX+colWidth
		for i in 0..<statCount {
			column := i/4
			row := i%4
			y := content.y+UI_STAT_Y+f32(row)*UI_STAT_H
			valueColor := stats[i].color
			if valueColor.a == 0 do valueColor = UI_COLOR_TEXT
			if column == 0 {
				UIDrawStatLabel(stats[i], leftLabelX, y, size)
				UIDrawTextRightSized(stats[i].value, leftValueRight, y, size, valueColor)
			} else {
				UIDrawStatLabel(stats[i], rightLabelX, y, size)
				UIDrawTextRightSized(stats[i].value, rightValueRight, y, size, valueColor)
			}
		}

	} else {
		labelArea: f32 = 0
		valueMax: f32 = 0
		for i in 0..<statCount {
			lw := UITextWidthLocalized(stats[i].label, UI_TEXT_SIZE, 1)
			if stats[i].icon.id != 0 do lw += 18
			labelArea = max(labelArea, lw)
			valueMax = max(valueMax, UITextWidthLocalized(stats[i].value, UI_TEXT_SIZE, 1))
		}
		available := content.width-2*UI_PAD
		gap: f32 = 8
		scale: f32 = 1
		if labelArea+valueMax+gap > available && labelArea+valueMax > 0 {
			scale = max(0.5, (available-gap)/(labelArea+valueMax))
		}
		size := max(11, UI_TEXT_SIZE*scale)
		labelAreaAtSize: f32 = 0
		for i in 0..<statCount {
			lw := UITextWidthLocalized(stats[i].label, size, 1)
			if stats[i].icon.id != 0 do lw += 18
			labelAreaAtSize = max(labelAreaAtSize, lw)
		}
		valueX := content.x+UI_PAD+labelAreaAtSize+gap
		for i in 0..<statCount {
			y := content.y+UI_STAT_Y+f32(i)*UI_STAT_H
			valueColor := stats[i].color
			if valueColor.a == 0 do valueColor = UI_COLOR_TEXT
			UIDrawStatLabel(stats[i], content.x+UI_PAD, y, size)
			UIDrawTextEx(UIFont(), Loc(stats[i].value), rl.Vector2{valueX, y}, size, 1, valueColor)
		}
	}

	if ui.selection.kind == .Unit {
		UIDrawUnitEffects(w, renderer, content, ui.selection.slot)
	}
	if ui.selection.kind == .Building && BuildingKindOf(w.buildings[ui.selection.slot].type) == .Home {
		UIDrawHomeOccupant(w, renderer, content, ui.selection.slot)
	}

	if UISelectionTownHall(w, ui.selection) {
		if kingdom != NEUTRAL_KINGDOM do UIDrawAegisBar(w, content, kingdom, town)
		if kingdom != NEUTRAL_KINGDOM do UIDrawGrowthBar(w, content, kingdom, town)
		if UICanControlKingdom(w, kingdom) {
			UIDrawTownTabs(w, ui, content)
			switch ui.tab {
			case .Town:
				UIDrawConversions(w, renderer, ui, content, kingdom, town)
			case .Orders:
				UIDrawOrdersTab(w, renderer, content, kingdom, town)
			case .Works:
				UIDrawConstructionsTab(w, renderer, content, kingdom, town)
			case .Eras:
				UIDrawErasTab(w, renderer, content, kingdom, town)
			}
		}
	}
}

UIDistrictHallName :: proc(w: ^World, buildingSlot: int) -> cstring {
	if buildingSlot < 0 || buildingSlot >= BUILDING_CAPACITY || !w.buildingUsed[buildingSlot] {
		return "District Hall"
	}
	building := w.buildings[buildingSlot]
	if BuildingKindOf(building.type) != .DistrictHall do return "District Hall"
	if !WorldTownExists(w, building.kingdom, building.town) do return "District Hall"
	town := &w.kingdoms[building.kingdom].towns[building.town]
	for districtIndex in 0..<town.districtCount {
		district := &town.districts[districtIndex]
		if district.x == building.x && district.y == building.y {
			return cstring(rawptr(&district.name[0]))
		}
	}
	return "District Hall"
}

UIHomeOccupant :: proc(w: ^World, homeSlot: int) -> int {
	if homeSlot < 0 || homeSlot >= BUILDING_CAPACITY || !w.buildingUsed[homeSlot] do return -1
	if BuildingKindOf(w.buildings[homeSlot].type) != .Home do return -1
	resident := w.buildings[homeSlot].homeResident-1
	if UnitInsideHome(w, resident) == homeSlot do return resident
	return -1
}

UIDrawHomeOccupant :: proc(w: ^World, renderer: ^WorldRenderer, panel: rl.Rectangle, homeSlot: int) {
	y := panel.y+UI_STAT_Y+UI_STAT_H+10
	resident := UIHomeOccupant(w, homeSlot)
	if resident < 0 {
		UIText("INDOOR OCCUPANT", panel.x+UI_PAD, y, UI_COLOR_DIM)
		UIText("No one inside.", panel.x+UI_PAD, y+28, UI_COLOR_DIM)
		return
	}
	label: cstring = "SLEEPING INSIDE"
	if w.units[resident].state.(StatePacific) == .Hiding do label = "SHELTERING INSIDE"
	UIText(label, panel.x+UI_PAD, y, UI_COLOR_DIM)
	kind := UnitKindOf(w.units[resident].type)
	faction := FactionSpriteIndex(w.units[resident].kingdome)
	texture := renderer.sprites.unit[faction][kind]
	stage := UnitDamageStage(w, resident)
	if stage > 0 {
		hurt := renderer.sprites.unitHurt[faction][kind][stage-1]
		if hurt.id != 0 do texture = hurt
	}
	icon := rl.Rectangle{panel.x+UI_PAD, y+26, 32, 32}
	if texture.id != 0 {
		source := rl.Rectangle{0, 0, f32(texture.width), f32(texture.height)}
		rl.DrawTexturePro(texture, source, icon, rl.Vector2{0, 0}, 0, rl.WHITE)
	}
	UIText(fmt.ctprintf("%s #%d", UIUnitName(kind), resident+1), icon.x+42, icon.y+6, UI_COLOR_TEXT)
}

UIDrawTownTabs :: proc(w: ^World, ui: ^UIState, panel: rl.Rectangle) {
	rl.DrawRectangleRec(
		rl.Rectangle{panel.x+UI_PAD, panel.y+UI_TOWN_DIVIDER, panel.width-2*UI_PAD, 1},
		UI_COLOR_DIVIDER,
	)

	mouse := InputMousePosition()
	tabs := UITabRects(panel)
	for label, index in UI_TOWN_TABS {
		rect := tabs[index]
		active := int(ui.tab) == index
		hovered := rl.CheckCollisionPointRec(mouse, rect)
		color := UI_COLOR_DIM
		if active {
			color = UI_COLOR_GOLD
		} else if hovered {
			color = UI_COLOR_TEXT
		}
		tabSize := UITabTextSize(panel)
		UITextCenterFit(
			label,
			rect.x+rect.width*0.5,
			rect.y+UI_TABS_H-2,
			rect.width-6,
			tabSize,
			11,
			color,
		)
		if active {
			rl.DrawRectangleRec(
				rl.Rectangle{rect.x+4, rect.y+UI_TABS_H-2, rect.width-8, 2},
				UI_COLOR_GOLD,
			)
		}
	}
}

UIDrawPortrait :: proc(w: ^World, renderer: ^WorldRenderer, ui: ^UIState, box: rl.Rectangle) {
	kingdom, _ := UISelectionTown(w, ui.selection)
	faction := FactionSpriteIndex(kingdom)

	texture: rl.Texture2D
	switch ui.selection.kind {
	case .Unit:
		kind := UnitKindOf(w.units[ui.selection.slot].type)
		texture = renderer.sprites.unit[faction][kind]
		stage := UnitDamageStage(w, ui.selection.slot)
		if stage > 0 {
			hurt := renderer.sprites.unitHurt[faction][kind][stage-1]
			if hurt.id != 0 do texture = hurt
		}
	case .Building:
		kind := BuildingKindOf(w.buildings[ui.selection.slot].type)
		texture = renderer.sprites.building[faction][kind]
		stage := BuildingDamageStage(w, ui.selection.slot)
		if stage > 0 {
			damaged := renderer.sprites.buildingDamaged[faction][kind][stage-1]
			if damaged.id != 0 do texture = damaged
		}
	case .None:
		return
	}
	if texture.id == 0 do return

	scale := max(1, int(box.width/f32(max(texture.width, texture.height))))
	width := f32(texture.width)*f32(scale)
	height := f32(texture.height)*f32(scale)
	dest := rl.Rectangle{box.x+(box.width-width)*0.5, box.y+(box.height-height)*0.5, width, height}
	source := rl.Rectangle{0, 0, f32(texture.width), f32(texture.height)}
	rl.DrawTexturePro(texture, source, dest, rl.Vector2{0, 0}, 0, rl.WHITE)
}

UIResourceCoverage :: proc(potential, need: d32.Value) -> (cstring, rl.Color) {
	if need <= d32.ZERO do return "100%", UI_COLOR_GOOD
	ratio := clamp(d32.Div(potential, need), d32.ZERO, d32.ONE)
	percent := int(d32.ToInt(d32.Mul(ratio, d32.FromInt(100))))
	color := UI_COLOR_GOOD
	if ratio < d32.FromRatio(999, 1000) do color = UI_COLOR_BAD
	return fmt.ctprintf("%d%%", percent), color
}

UIFillStats :: proc(w: ^World, renderer: ^WorldRenderer, ui: ^UIState, stats: ^[8]UIStat) -> int {
	switch ui.selection.kind {
	case .Unit:
		unit := w.units[ui.selection.slot]
		stats[0] = {"Health", fmt.ctprintf("%d / %d", int(d32.ToInt(unit.health)), int(d32.ToInt(UnitMaxHealth(w, ui.selection.slot)))), UI_COLOR_TEXT, {}}
		stats[1] = {"Task", UIUnitStateName(unit.state), UI_COLOR_TEXT, {}}
		return 2

	case .Building:
		building := w.buildings[ui.selection.slot]
		kind := BuildingKindOf(building.type)
		stats[0] = {"Health", fmt.ctprintf("%d / %d", int(d32.ToInt(building.health)), int(d32.ToInt(BuildingMaxHealth(w, ui.selection.slot)))), UI_COLOR_TEXT, {}}
		if kind == .TownHall {
			t := &w.kingdoms[building.kingdom].towns[building.town]
			stats[1] = {"Citizens", fmt.ctprintf("%d", t.citizens), UI_COLOR_TEXT, {}}
			if building.kingdom == NEUTRAL_KINGDOM {
				guards := TownUnitCount(w, building.kingdom, building.town, .Knight)
				stats[2] = {"Guards", fmt.ctprintf("%d", guards), UI_COLOR_TEXT, {}}
				stats[3] = {"Growth", "None", UI_COLOR_DIM, {}}
				return 4
			}
			stats[2] = {"Wood", fmt.ctprintf("%d", int(d32.ToInt(t.wood))), UI_COLOR_TEXT, renderer.sprites.woodIcon}
			if t.milestonesEarned < TOWN_MILESTONE_TIER_COUNT {
				stats[3] = {
					"Next era",
					fmt.ctprintf("%d / %d", t.citizens, TOWN_ERAS[t.milestonesEarned+1].threshold),
					UI_COLOR_TEXT,
					{},
				}
			} else {
				stats[3] = {"Era", "5 - complete", UI_COLOR_TEXT, {}}
			}
			foodNeed := d32.FromRatio(i32(t.citizens)*GROWTH_FOOD_PER_CITIZEN_MILLE, 1000)
			foodText, foodColor := UIResourceCoverage(t.foodPotential, foodNeed)
			waterText, waterColor := UIResourceCoverage(t.waterPotential, foodNeed)
			stats[4] = {"Food", foodText, foodColor, {}}
			stats[5] = {"Water", waterText, waterColor, {}}
			stats[6] = {"Housing", fmt.ctprintf("%d", t.homes), UI_COLOR_TEXT, {}}
			if t.blockadeUntilTick > WorldCurrentTick(w) {
				#assert(TOWN_SIMULATION_STEP == 0.25)
				remainingTicks := t.blockadeUntilTick-WorldCurrentTick(w)
				remainingSeconds := remainingTicks/4 + (remainingTicks%4 != 0 ? 1 : 0)
				stats[7] = {
					"Blockade",
					fmt.ctprintf("%ds", remainingSeconds),
					UI_COLOR_ATTACK,
					{},
				}
				return 8
			}
			return 7
		}
		if kind == .Harbor {
			order, isOrder := building.type.(BuildingOrder)
			if isOrder && order.orderCooldown > d32.ZERO {
				stats[1] = {"Blockade", fmt.ctprintf("Cooldown  %ds", int(math.ceil(PositionToF32(order.orderCooldown)))), UI_COLOR_DIM, {}}
			} else if KingdomHasTech(w, building.kingdom, .Blockade) {
				stats[1] = {"Blockade", "Ready", UI_COLOR_GOOD, {}}
			} else {
				stats[1] = {"Blockade", "Requires tech", UI_COLOR_DIM, {}}
			}
			return 2
		}
		if kind == .Granary {
			stats[1] = {"Growth", "+10%", UI_COLOR_GOOD, {}}
			return 2
		}
		if kind == .GiantMortar || kind == .MagicSchool || kind == .SiegeWorkshop ||
			kind == .AlchemistWorkshop || kind == .FireworksGuild || kind == .StarfallSpire {
			order, isOrder := BuildingOrderState(w, ui.selection.slot)
			if isOrder && order.orderPending {
				stats[1] = {
					"Order",
					fmt.ctprintf("Strike  %.1fs", PositionToF32(order.orderTelegraph)),
					UIOrderColor(order.orderKind),
					{},
				}
			} else if isOrder && order.orderActive > d32.ZERO {
				stats[1] = {"Order", fmt.ctprintf("Firing  %ds", int(math.ceil(PositionToF32(order.orderActive)))), UI_COLOR_ATTACK, {}}
			} else if isOrder && order.orderCooldown > d32.ZERO {
				stats[1] = {"Order", fmt.ctprintf("Cooldown  %ds", int(math.ceil(PositionToF32(order.orderCooldown)))), UI_COLOR_DIM, {}}
			} else {
				stats[1] = {"Order", "Ready", UI_COLOR_GOOD, {}}
			}
			ability, _ := BuildingOrderKind(kind)
			stats[2] = {"Ability", OrderName(ability), UI_COLOR_TEXT, {}}
			return 3
		}
		if kind == .DistrictHall {
			districtName: cstring = "District"
			t := &w.kingdoms[building.kingdom].towns[building.town]
			for districtIndex in 0..<t.districtCount {
				district := &t.districts[districtIndex]
				if district.x == building.x && district.y == building.y {
					districtName = fmt.ctprintf("%s", cstring(&district.name[0]))
					break
				}
			}
			stats[1] = {
				"Growth",
				fmt.ctprintf("+%d%%", int(PositionToF32(TOWN_DISTRICT_GROWTH_BONUS)*100+0.5)),
				UI_COLOR_GOOD,
				{},
			}
			stats[2] = {"District", districtName, UI_COLOR_TEXT, {}}
			return 3
		}
		if BuildingIsTraining(kind) {
			stats[1] = {"Trains", UIUnitName(UIUnitFromTraining(kind)), UI_COLOR_TEXT, {}}
			return 2
		}
		return 1

	case .None:
	}
	return 0
}

UIUnitEffectName :: proc(effect: UnitEffects) -> cstring {
	switch effect {
	case .NoHome:
		return "Homeless"
	case .NoWater:
		return "Water shortage"
	case .NoFood:
		return "Food shortage"
	case .Poisoned:
		return "Poisoned"
	case .Wet:
		return "Wet"
	case .Chilled:
		return "Chilled"
	case .HeatStressed:
		return "Heat stressed"
	}
	unreachable()
}

UIUnitEffectText :: proc(effect: UnitEffects) -> cstring {
	switch effect {
	case .NoHome:
		return "No housing: health regenerates 4x slower."
	case .NoWater:
		return "Water shortage: movement speed -30%."
	case .NoFood:
		return "Food shortage: the town cannot feed everyone."
	case .Poisoned:
		return "Poison: losing health and dealing less damage."
	case .Wet:
		return "Rain-soaked: slowed while exposed to the weather."
	case .Chilled:
		return "Cold: slowed and losing health while exposed."
	case .HeatStressed:
		return "Heat: slowed and losing health while exposed."
	}
	unreachable()
}

UIDrawUnitEffects :: proc(
	w: ^World,
	renderer: ^WorldRenderer,
	panel: rl.Rectangle,
	unitSlot: int,
) {
	count := UIUnitEffectCount(w, unitSlot)
	if count <= 0 do return

	y := panel.y+UI_STAT_Y+2*UI_STAT_H+3
	UIText("Effects", panel.x+UI_PAD, y+3, UI_COLOR_DIM)

	mouse := InputMousePosition()
	x := panel.x+UI_PAD+78
	hovered := UnitEffects.NoHome
	anyHovered := false
	for effect in ALL_UNIT_EFFECTS {
		if !w.units[unitSlot].effects[effect] do continue
		icon := rl.Rectangle{x, y, 22, 22}
		hover := rl.CheckCollisionPointRec(mouse, icon)
		background := UI_COLOR_BUTTON_OFF
		border := UI_COLOR_BORDER_INNER
		if hover {
			background = UI_COLOR_BUTTON_HOVER
			border = UI_COLOR_GOLD
			hovered = effect
			anyHovered = true
		}
		rl.DrawRectangleRec(icon, background)
		rl.DrawRectangleLinesEx(icon, 1, border)

		texture := renderer.sprites.effect[effect]
		if texture.id != 0 {
			source := rl.Rectangle{0, 0, f32(texture.width), f32(texture.height)}
			rl.DrawTexturePro(texture, source, icon, rl.Vector2{0, 0}, 0, rl.WHITE)
		}
		x += 27
	}

	if anyHovered do UIDrawUnitEffectTooltip(mouse, hovered)
}

UIDrawUnitEffectTooltip :: proc(mouse: rl.Vector2, effect: UnitEffects) {
	title := Loc(UIUnitEffectName(effect))
	body := Loc(UIUnitEffectText(effect))
	titleWidth := rl.MeasureTextEx(UIFont(), title, UI_TEXT_SIZE, 1).x
	padding: f32 = 8
	lineHeight := UIHudLineHeight()
	width := clamp(titleWidth+padding*2, 220, 360)
	bodyLayout := UIFitWrappedText(body, width-2*padding, UI_DESC_MAX_LINES, 16, 12)
	height := lineHeight+UI_DESC_GAP+bodyLayout.height+padding*2

	x := mouse.x+16
	y := mouse.y+16
	screenWidth := f32(rl.GetScreenWidth())
	screenHeight := f32(rl.GetScreenHeight())
	if x+width > screenWidth-8 do x = mouse.x-16-width
	if y+height > screenHeight-8 do y = mouse.y-16-height

	rl.DrawRectangleRec(rl.Rectangle{x, y, width, height}, UI_COLOR_BG)
	rl.DrawRectangleLinesEx(rl.Rectangle{x, y, width, height}, 1, UI_COLOR_GOLD)
	UIText(title, x+padding, y+padding, UI_COLOR_GOLD)
	UIDrawWrappedText(body, bodyLayout, x+padding, y+padding+lineHeight+UI_DESC_GAP, UI_COLOR_TEXT)
}

UIDrawAegisBar :: proc(w: ^World, panel: rl.Rectangle, kingdom, town: int) {
	if !WorldTownExists(w, kingdom, town) do return
	t := &w.kingdoms[kingdom].towns[town]
	maximum := TownAegisMax(w, kingdom, town)
	if maximum <= d32.ZERO do return

	y := panel.y+UI_STAT_Y+4*UI_STAT_H+4
	labelColor := UI_COLOR_DEFEND
	if t.orderWardRegenDelay > d32.ZERO && t.orderWard < maximum do labelColor = UI_COLOR_DIM
	UIText("AEGIS", panel.x+UI_PAD, y, labelColor)
	labelWidth := UITextWidthLocalized("AEGIS", UI_TEXT_SIZE, 1)
	barX := panel.x+UI_PAD+labelWidth+12
	barRight := panel.x+panel.width-UI_PAD-52
	bar := rl.Rectangle{
		barX,
		y+7,
		max(barRight-barX, 1),
		9,
	}
	ratio := clamp(PositionToF32(t.orderWard)/PositionToF32(maximum), 0, 1)
	rl.DrawRectangleRec(bar, UI_COLOR_BUTTON_OFF)
	if ratio > 0 {
		rl.DrawRectangleRec(
			rl.Rectangle{bar.x, bar.y, bar.width*ratio, bar.height},
			rl.Color{118, 200, 240, 255},
		)
	}
	rl.DrawRectangleLinesEx(bar, 1, UI_COLOR_BORDER_INNER)
	if t.aegisFlash > 0 {
		flash := clamp(t.aegisFlash/0.65, 0, 1)
		rl.DrawRectangleLinesEx(bar, 2, rl.Color{214, 240, 255, u8(200*flash)})
	}
	text := fmt.ctprintf("%d%%", int(ratio*100))
	textWidth := rl.MeasureTextEx(UIFont(), text, UI_TEXT_SIZE, 1).x
	UIDrawTextLocalized(
		UIFont(),
		text,
		rl.Vector2{panel.x+panel.width-UI_PAD-textWidth, y+1},
		UI_TEXT_SIZE,
		1,
		UI_COLOR_TEXT,
	)
}

UIDrawGrowthBar :: proc(w: ^World, panel: rl.Rectangle, kingdom, town: int) {
	if !WorldTownExists(w, kingdom, town) do return
	t := &w.kingdoms[kingdom].towns[town]

	y := panel.y+UI_GROWTH_Y
	eta := d32.Div(
		max(t.growthCooldown, d32.ZERO),
		max(t.growthSpeed, d32.FromRatio(1, 100)),
	)
	label := fmt.ctprintf("Next %d in %ds", t.growthBatch, int(math.ceil(PositionToF32(eta))))
	if WorldIsNight(w) do label = "Night"
	if w.weather.kind == .Blizzard && w.weather.value > d32.HALF do label = "Halted"
	UIText(
		label,
		panel.x+UI_PAD,
		y,
		UI_COLOR_DIM,
	)
	labelWidth := rl.MeasureTextEx(UIFont(), Loc(label), UI_TEXT_SIZE, 1).x
	barX := panel.x+UI_PAD+max(164, labelWidth+12)
	barRight := panel.x+panel.width-UI_PAD
	bar := rl.Rectangle{
		barX,
		y+6,
		max(barRight-barX, 1),
		9,
	}
	progress: f32 = 0
	if t.growthInterval > d32.ZERO {
		progress = clamp(1-PositionToF32(d32.Div(t.growthCooldown, t.growthInterval)), 0, 1)
	}

	rl.DrawRectangleRec(bar, UI_COLOR_BUTTON_OFF)
	if progress > 0 {
		rl.DrawRectangleRec(
			rl.Rectangle{bar.x, bar.y, bar.width*progress, bar.height},
			UI_COLOR_GOLD,
		)
	}
	rl.DrawRectangleLinesEx(bar, 1, UI_COLOR_BORDER_INNER)
}


UIDrawConversions :: proc(w: ^World, renderer: ^WorldRenderer, ui: ^UIState, panel: rl.Rectangle, kingdom, town: int) {
	kinds: [len(UnitKind)]UnitKind
	count := UIConversionRows(w, ui.selection, &kinds)
	// One pass over the town's units fills every row's counts and training bars
	// instead of one full world scan per row.
	unitCount: [len(UnitKind)]int
	training: [len(UnitKind)]int
	progress: [len(UnitKind)]f32
	if WorldTownExists(w, kingdom, town) {
		for unitSlot in 0..<UNIT_CAPACITY {
			if !w.unitUsed[unitSlot] do continue
			if w.units.kingdome[unitSlot] != kingdom || w.units.town[unitSlot] != town do continue
			if w.units.type[unitSlot] == nil do continue
			kind := UnitKindOf(w.units.type[unitSlot])
			unitCount[kind] += 1
			state, converting := w.units.state[unitSlot].(StateConverting)
			if !converting || !state.inside do continue
			seconds := PositionToF32(UnitDefaultTrainingTime(kind))
			value: f32 = 0
			if seconds > 0 do value = 1-clamp(PositionToF32(state.timer)/seconds, 0, 1)
			training[kind] += 1
			progress[kind] += value
		}
	}
	for i in 0..<count {
		kind := kinds[i]
		average: f32 = 0
		if training[kind] > 0 do average = progress[kind]/f32(training[kind])
		UIDrawConversionRow(
			w,
			renderer,
			ui,
			panel,
			i,
			kind,
			kingdom,
			town,
			unitCount[kind],
			training[kind],
			average,
		)
	}
}

UIConversionProgress :: proc(w: ^World, kingdom, town: int, kind: UnitKind) -> (remaining: int, hasJob: bool) {
	if !WorldTownExists(w, kingdom, town) do return
	t := &w.kingdoms[kingdom].towns[town]
	for jobIndex in 0..<t.conversionCount {
		job := t.conversions[jobIndex]
		if job.to != kind do continue
		hasJob = true
		remaining += job.remaining
	}
	return
}

UIDrawConversionRow :: proc(w: ^World, renderer: ^WorldRenderer, ui: ^UIState, panel: rl.Rectangle, index: int, kind: UnitKind, kingdom, town: int, unitCount, training: int, progress: f32) {
	rowY := panel.y+UI_ROWS_TOP+f32(index)*UI_ROW_HEIGHT

	faction := FactionSpriteIndex(kingdom)
	icon := UIUnitIconRect(panel, index)
	interactive := unitCount > 0
	iconHovered := interactive && rl.CheckCollisionPointRec(InputMousePosition(), icon)
	background := interactive ? UI_COLOR_BUTTON : UI_COLOR_BUTTON_OFF
	if iconHovered do background = UI_COLOR_BUTTON_HOVER
	rl.DrawRectangleRec(icon, background)
	rl.DrawRectangleLinesEx(icon, 1, iconHovered ? UI_COLOR_GOLD : UI_COLOR_BORDER_INNER)
	texture := renderer.sprites.unit[faction][kind]
	if texture.id != 0 {
		source := rl.Rectangle{0, 0, f32(texture.width), f32(texture.height)}
		rl.DrawTexturePro(texture, source, icon, rl.Vector2{0, 0}, 0, rl.WHITE)
	}

	available := TownUnitAvailable(w, kingdom, town, kind)
	missingBuilding := TownUnitUnlocked(w, kingdom, town, kind) && !available
	labelX := panel.x+UI_PAD+38
	minus, plus := UIButtonRects(panel, index)
	labelMaxWidth := max(minus.x-112-labelX-8, 20)
	labelY := missingBuilding ? rowY+1 : rowY+8
	UITextFitLeft(
		UIFont(),
		UIUnitName(kind),
		labelX,
		labelY,
		labelMaxWidth,
		UI_TEXT_SIZE,
		9,
		available ? UI_COLOR_TEXT : UI_COLOR_DIM,
	)
	if missingBuilding {
		buildingKind := UnitTrainingBuildingKind(kind)
		hint := fmt.ctprintf("Needs %s", UIBuildingName(buildingKind))
		if TownConstructionKindCount(w, kingdom, town, buildingKind) > 0 {
			hint = fmt.ctprintf("Building %s", UIBuildingName(buildingKind))
		}
		UITextFitLeft(UIFont(), hint, labelX, rowY+22, max(minus.x-8-labelX, 40), 12, 9, UI_COLOR_DIM)
	}

	remaining, hasJob := UIConversionProgress(w, kingdom, town, kind)
	if hasJob && remaining > 0 {
		UIText(fmt.ctprintf("%d/%d", training, remaining), minus.x-112, rowY+8, UI_COLOR_DIM)

		if !missingBuilding {
			bar := rl.Rectangle{
				panel.x+UI_PAD+38,
				rowY+31,
				max(minus.x-130-(panel.x+UI_PAD+38), 20),
				3,
			}
			rl.DrawRectangleRec(bar, UI_COLOR_BUTTON_OFF)
			if progress > 0 {
				rl.DrawRectangleRec(
					rl.Rectangle{bar.x, bar.y, bar.width*progress, bar.height},
					UI_COLOR_GOLD,
				)
			}
		}
	}

	pending := UIConversionPending(w, kingdom, town, kind)
	if pending != 0 {
		UIText(fmt.ctprintf("%+d", pending), minus.x-56, rowY+8, UI_COLOR_GOLD)
	}
	UITextRight(fmt.ctprintf("%d", unitCount), minus.x-8, rowY+8, UI_COLOR_TEXT)

	UIButton(minus, "-", UICanConvertFrom(w, kingdom, town, kind))
	UIButton(plus, "+", UICanConvertTo(w, kingdom, town, kind))
}

UIDrawOrdersTab :: proc(w: ^World, renderer: ^WorldRenderer, panel: rl.Rectangle, kingdom, town: int) {
	if !WorldTownExists(w, kingdom, town) do return
	top := panel.y+UI_ROWS_TOP
	orders := UITownOrderCount(w, kingdom, town)

	garrison := KingdomTechGarrisonRatio(w, kingdom)
	garrisonPercent := int((i64(d32.Raw(garrison))*100+d32.SCALE/2)/d32.SCALE)
	UIDrawHeaderPair(
		"STANDING ORDERS",
		fmt.ctprintf("%d orders  -  garrison %d%%", orders, garrisonPercent),
		panel.x+UI_PAD,
		panel.x+panel.width-UI_PAD,
		top,
		UI_COLOR_DIM,
		UI_COLOR_DIM,
	)

	if orders == 0 {
		UIText("No standing orders.", panel.x+UI_PAD, top+UI_SECTION_HEADER+8, UI_COLOR_DIM)
		return
	}

	for index in 0..<orders {
		attack, targetKingdom, targetTown, found := UITownOrderAt(w, kingdom, town, index)
		if !found do continue
		rowY := panel.y+UI_ROWS_TOP+UI_SECTION_HEADER+f32(index)*UI_ROW_HEIGHT

		faction := FactionSpriteIndex(targetKingdom)
		texture := renderer.sprites.building[faction][.TownHall]
		if texture.id != 0 {
			icon := rl.Rectangle{panel.x+UI_PAD, rowY+2, 32, 32}
			source := rl.Rectangle{0, 0, f32(texture.width), f32(texture.height)}
			rl.DrawTexturePro(texture, source, icon, rl.Vector2{0, 0}, 0, rl.WHITE)
		}

		label := attack ? fmt.ctprintf("Attack  %s", NameTownCString(w, targetKingdom, targetTown)) : fmt.ctprintf("Defend  %s", NameTownCString(w, targetKingdom, targetTown))
		labelColor := attack ? UI_COLOR_ATTACK : UI_COLOR_DEFEND
		cancel := UIOrderCancelRect(panel, index)
		labelX := panel.x+UI_PAD+38
		UITextFitLeft(UIFont(), label, labelX, rowY+8, cancel.x-8-labelX, UI_TEXT_SIZE, 10, labelColor)
		UIButton(cancel, "Cancel", true)
	}
}

UIDrawConstructionsTab :: proc(w: ^World, renderer: ^WorldRenderer, panel: rl.Rectangle, kingdom, town: int) {
	if !WorldTownExists(w, kingdom, town) do return
	t := &w.kingdoms[kingdom].towns[town]
	top := panel.y+UI_ROWS_TOP
	count := TownConstructionCount(w, kingdom, town)

	UIDrawHeaderPair(
		"CONSTRUCTION SITES",
		fmt.ctprintf("%d sites", count),
		panel.x+UI_PAD,
		panel.x+panel.width-UI_PAD,
		top,
		UI_COLOR_DIM,
		UI_COLOR_DIM,
	)

	if count == 0 {
		UIText("No construction sites.", panel.x+UI_PAD, top+UI_SECTION_HEADER+8, UI_COLOR_DIM)
		return
	}

	faction := FactionSpriteIndex(kingdom)
	row := 0
	for site in t.constructions {
		if !site.active do continue
		rowY := panel.y+UI_ROWS_TOP+UI_SECTION_HEADER+f32(row)*UI_CONSTRUCTION_ROW_HEIGHT
		texture := renderer.sprites.building[faction][site.kind]
		if texture.id != 0 {
			icon := rl.Rectangle{panel.x+UI_PAD, rowY+3, 22, 22}
			source := rl.Rectangle{0, 0, f32(texture.width), f32(texture.height)}
			rl.DrawTexturePro(texture, source, icon, rl.Vector2{0, 0}, 0, rl.WHITE)
		}

		labelX := panel.x+UI_PAD+30
		bar := rl.Rectangle{panel.x+panel.width-UI_PAD-90, rowY+11, 90, 6}
		labelMaxWidth := bar.x-8-labelX
		UITextFitLeft(UIFont(), UIBuildingName(site.kind), labelX, rowY, labelMaxWidth, 16, 10, UI_COLOR_TEXT)

		progress: f32 = 0
		status: cstring
		decoration := TownConstructionPendingDecoration(w, site)
		if decoration >= 0 {
			seconds := DecorationClearSeconds(w.decorations.kind[decoration])
			if seconds > d32.ZERO do progress = clamp(PositionToF32(site.clearWork)/PositionToF32(seconds), 0, 1)
			status = fmt.ctprintf("Clearing ground  %d%%", int(progress*100))
		} else {
			seconds := BuildingBuildSeconds(site.kind)
			if seconds > d32.ZERO do progress = clamp(PositionToF32(site.buildWork)/PositionToF32(seconds), 0, 1)
			status = fmt.ctprintf("Building  %d%%", int(progress*100))
		}
		UITextFitLeft(UIFont(), status, labelX, rowY+14, labelMaxWidth, 12, 9, UI_COLOR_DIM)
		rl.DrawRectangleRec(bar, UI_COLOR_BUTTON_OFF)
		if progress > 0 {
			rl.DrawRectangleRec(
				rl.Rectangle{bar.x, bar.y, bar.width*progress, bar.height},
				UI_COLOR_GOLD,
			)
		}
		rl.DrawRectangleLinesEx(bar, 1, UI_COLOR_BORDER_INNER)
		row += 1
	}
}

UIEraNumeral :: proc(tier: int) -> cstring {
	switch tier {
	case 0:
		return "I"
	case 1:
		return "II"
	case 2:
		return "III"
	case 3:
		return "IV"
	case 4:
		return "V"
	}
	return "?"
}

UIEraReward :: struct {
	texture:     rl.Texture2D,
	name:        cstring,
	description: cstring,
}

UIDrawEraRewardTooltip :: proc(item: UIEraReward, mouse: rl.Vector2) {
	width: f32 = 330
	descText := Loc(item.description)
	desc := UIFitWrappedText(descText, width-20, UI_DESC_MAX_LINES, 13, 10)
	height := 38+desc.height+8
	x := clamp(mouse.x+16, UI_MARGIN, f32(rl.GetScreenWidth())-width-UI_MARGIN)
	y := clamp(mouse.y+16, UI_MARGIN, f32(rl.GetScreenHeight())-height-UI_MARGIN)
	box := rl.Rectangle{x, y, width, height}
	rl.DrawRectangleRec(box, UI_COLOR_BG)
	rl.DrawRectangleLinesEx(box, 2, UI_COLOR_BORDER)
	if item.texture.id != 0 {
		source := rl.Rectangle{0, 0, f32(item.texture.width), f32(item.texture.height)}
		rl.DrawTexturePro(item.texture, source, rl.Rectangle{x+10, y+10, 20, 20}, rl.Vector2{0, 0}, 0, rl.WHITE)
	}
	UIDrawTextLocalized(UIFont(), item.name, rl.Vector2{x+38, y+9}, 15, 1, UI_COLOR_GOLD)
	UIDrawWrappedText(descText, desc, x+10, y+38, UI_COLOR_TEXT)
}

UIDrawEraRewards :: proc(renderer: ^WorldRenderer, row: rl.Rectangle, faction: int, option: MilestoneOption) {
	items: [8]UIEraReward
	count := 0
	for kind in UnitKind {
		if !(kind in option.units) do continue
		items[count] = {renderer.sprites.unit[faction][kind], UIUnitName(kind), UIUnitDescription(kind)}
		count += 1
	}
	for kind in BuildingKind {
		if !(kind in option.unlocks) do continue
		items[count] = {
			renderer.sprites.building[faction][kind],
			UIBuildingName(kind),
			UIBuildingDescription(kind),
		}
		count += 1
	}

	mouse := InputMousePosition()
	hovered := -1
	x := row.x+48
	right := row.x+row.width-8
	y := row.y+22
	for i in 0..<count {
		nameWidth := rl.MeasureTextEx(UISmallFont(), Loc(items[i].name), 12, 1).x
		itemWidth := 14+4+nameWidth
		if x+itemWidth > right {
			more := fmt.ctprintf("+%d", count-i)
			UIDrawTextLocalized(UISmallFont(), more, rl.Vector2{x, y+1}, 12, 1, UI_COLOR_DIM)
			break
		}
		chip := rl.Rectangle{x-3, y-2, itemWidth+6, 18}
		if rl.CheckCollisionPointRec(mouse, chip) {
			rl.DrawRectangleRec(chip, UI_COLOR_BUTTON_HOVER)
			hovered = i
		}
		if items[i].texture.id != 0 {
			source := rl.Rectangle{0, 0, f32(items[i].texture.width), f32(items[i].texture.height)}
			rl.DrawTexturePro(
				items[i].texture,
				source,
				rl.Rectangle{x, y, 14, 14},
				rl.Vector2{0, 0},
				0,
				rl.WHITE,
			)
		}
		UIDrawTextLocalized(UISmallFont(), items[i].name, rl.Vector2{x+18, y+1}, 12, 1, UI_COLOR_DIM)
		x += itemWidth+10
	}

	if hovered >= 0 do UIDrawEraRewardTooltip(items[hovered], mouse)
}

UIDrawErasTab :: proc(w: ^World, renderer: ^WorldRenderer, panel: rl.Rectangle, kingdom, town: int) {
	if !WorldTownExists(w, kingdom, town) do return
	t := &w.kingdoms[kingdom].towns[town]
	top := panel.y+UI_ROWS_TOP

	faction := FactionSpriteIndex(kingdom)
	for tier in 0..<TOWN_MILESTONE_TIER_COUNT {
		rowY := top+f32(tier)*(UI_ERAS_ROW_H+UI_ERAS_ROW_GAP)
		row := rl.Rectangle{
			panel.x+UI_PAD,
			rowY,
			panel.width-2*UI_PAD,
			UI_ERAS_ROW_H,
		}
		chosen := tier < t.milestonesChosen
		pending := tier < t.milestonesEarned && !chosen
		eraText := fmt.ctprintf("ERA %s", UIEraNumeral(tier))
		eraWidth := rl.MeasureTextEx(UISmallFont(), Loc(eraText), 12, 1).x
		titleMaxWidth := max(row.width-64-eraWidth, 40)

		rl.DrawRectangleRec(row, chosen ? UI_COLOR_BUTTON : UI_COLOR_BUTTON_OFF)
		rl.DrawRectangleLinesEx(row, 1, chosen ? UI_COLOR_BORDER_INNER : UI_COLOR_DIVIDER)
		if chosen {
			rl.DrawRectangleRec(
				rl.Rectangle{row.x+2, row.y+2, 3, row.height-4},
				UI_COLOR_GOLD,
			)
		}

		iconBox := rl.Rectangle{row.x+9, row.y+8, 32, 32}
		if chosen {
			option := TOWN_ERA_REWARDS[tier][int(t.milestoneOptions[tier])]
			texture := renderer.sprites.pathIcon[option.path]
			if texture.id != 0 {
				source := rl.Rectangle{0, 0, f32(texture.width), f32(texture.height)}
				rl.DrawTexturePro(texture, source, iconBox, rl.Vector2{0, 0}, 0, rl.WHITE)
			}
			UITextFitLeft(
				UITitleFont(),
				UITownPathName(option.path),
				row.x+48,
				row.y+3,
				titleMaxWidth,
				16,
				10,
				UI_COLOR_GOLD,
			)
			UIDrawEraRewards(renderer, row, faction, option)
		} else {
			numeral := UIEraNumeral(tier)
			rl.DrawRectangleRec(iconBox, UI_COLOR_BG)
			rl.DrawRectangleLinesEx(iconBox, 1, pending ? UI_COLOR_GOLD : UI_COLOR_DIVIDER)
			numeralWidth := rl.MeasureTextEx(UITitleFont(), numeral, 16, 1).x
			numeralHeight := rl.MeasureTextEx(UITitleFont(), numeral, 16, 1).y
			UIDrawTextLocalized(
				UITitleFont(),
				numeral,
				rl.Vector2{
					iconBox.x+(iconBox.width-numeralWidth)*0.5,
					iconBox.y+(iconBox.height-numeralHeight)*0.5,
				},
				16,
				1,
				pending ? UI_COLOR_GOLD : UI_COLOR_DIM,
			)

			title := fmt.ctprintf("MILESTONE %s", numeral)
			description: cstring
			if tier >= TOWN_MILESTONE_LIMIT {
				description = "Available in the full game."
			} else if pending {
				title = "CHOOSE A PATH"
				description = "A reward is waiting."
			} else if tier == t.milestonesEarned {
				description = fmt.ctprintf(
					"Reach %d citizens.",
					TOWN_ERAS[tier+1].threshold,
				)
			} else {
				description = fmt.ctprintf("Reach %d citizens to unlock.", TOWN_ERAS[tier+1].threshold)
			}
			UITextFitLeft(
				UITitleFont(),
				title,
				row.x+48,
				row.y+3,
				titleMaxWidth,
				16,
				10,
				pending ? UI_COLOR_GOLD : UI_COLOR_DISABLED_TEXT,
			)
			UITextFitLeft(
				UISmallFont(),
				description,
				row.x+48,
				row.y+20,
				titleMaxWidth,
				12,
				9,
				pending ? UI_COLOR_TEXT : UI_COLOR_DIM,
			)
		}

		UIDrawTextLocalized(
			UISmallFont(),
			eraText,
			rl.Vector2{row.x+row.width-8-eraWidth, row.y+6},
			12,
			1,
			chosen || pending ? UI_COLOR_GOLD : UI_COLOR_DIM,
		)
	}
}

UIDrawCommandBar :: proc(w: ^World, renderer: ^WorldRenderer, ui: ^UIState) {
	if !UISelectionPlayerTownHall(w, ui.selection) do return
	kingdom, town := UISelectionTown(w, ui.selection)
	attackRect, defendRect, foundRect, fuseRect := UICommandBarRects()
	UIDrawCommandIcon(
		attackRect,
		.Attack,
		UIAttackTargetExists(w, kingdom, town),
		ui.command == .Attack,
	)
	UIDrawCommandIcon(
		defendRect,
		.Defend,
		UIDefendTargetExists(w, kingdom, town),
		ui.command == .Defend,
	)
	UIDrawCommandIcon(
		foundRect,
		.Found,
		UIFoundButtonEnabled(w, kingdom, town),
		ui.command == .Found,
	)
	if TownEra(w, kingdom, town) >= TOWN_FUSION_ERA {
		UIDrawCommandIcon(
			fuseRect,
			.Fuse,
			UIFusionTargetExists(w, kingdom, town),
			ui.command == .Fuse,
		)
		if rl.CheckCollisionPointRec(InputMousePosition(), fuseRect) {
			UIDrawFuseHint(w, fuseRect, kingdom, town)
		}
	}
	if rl.CheckCollisionPointRec(InputMousePosition(), foundRect) {
		UIDrawFoundHint(w, renderer, foundRect, kingdom, town)
	}
}

// Found-button hover readout: one chip per requirement, each with an icon and
// a red/green current/required readout so the missing piece is obvious.
UIFoundRequirements :: proc(w: ^World, kingdom, town: int) -> ([3]UIFoundRequirement, int) {
	townState := &w.kingdoms[kingdom].towns[town]
	requirements := [3]UIFoundRequirement{
		{.Wood, int(d32.ToInt(townState.wood)), int(d32.ToInt(TownFoundingWoodCost(w, kingdom)))},
		{.Settlers, TownUnitCount(w, kingdom, town, .Villager), TownFoundingSettlers(w, kingdom)},
		{.Builders, TownUnitCount(w, kingdom, town, .Builder), 1},
	}
	return requirements, len(requirements)
}

UIDrawFoundSpriteIcon :: proc(texture: rl.Texture2D, x, y: f32) {
	if texture.id == 0 do return
	source := rl.Rectangle{0, 0, f32(texture.width), f32(texture.height)}
	rl.DrawTexturePro(texture, source, rl.Rectangle{x+1, y+1, 16, 16}, rl.Vector2{0, 0}, 0, rl.WHITE)
}

UIDrawFoundRequirementIcon :: proc(
	renderer: ^WorldRenderer,
	faction: int,
	icon: UIFoundRequirementIcon,
	x, y: f32,
) {
	switch icon {
	case .Wood:
		UIDrawFoundSpriteIcon(renderer.sprites.woodIcon, x, y)
	case .Settlers:
		UIDrawFoundSpriteIcon(renderer.sprites.unit[faction][.Villager], x, y)
	case .Builders:
		UIDrawFoundSpriteIcon(renderer.sprites.unit[faction][.Builder], x, y)
	}
}

UIDrawFoundHint :: proc(w: ^World, renderer: ^WorldRenderer, rect: rl.Rectangle, kingdom, town: int) {
	if !WorldTownExists(w, kingdom, town) do return
	requirements, count := UIFoundRequirements(w, kingdom, town)
	faction := FactionSpriteIndex(kingdom)

	title: cstring = "FOUND TOWN"
	titleWidth := UITextWidthLocalized(title, UI_TEXT_SIZE, 1)
	chips: [3]f32
	chipsWidth: f32 = 0
	allMet := true
	for requirement, index in requirements[:count] {
		text := fmt.ctprintf("%d/%d", requirement.current, requirement.required)
		chips[index] = UI_FOUND_REQ_ICON+UI_FOUND_REQ_TEXT_GAP+
			rl.MeasureTextEx(UIFont(), text, UI_FOUND_HINT_TEXT_SIZE, 1).x
		chipsWidth += chips[index]
		if index > 0 do chipsWidth += UI_FOUND_REQ_GAP
		if requirement.current < requirement.required do allMet = false
	}

	width := max(titleWidth, chipsWidth)+2*UI_PAD
	height := 2*UI_PAD+UI_TEXT_SIZE+2+UI_FOUND_REQ_ICON
	screenWidth := f32(rl.GetScreenWidth())
	x := clamp(rect.x+rect.width*0.5-width*0.5, 8, screenWidth-width-8)
	y := rect.y-height-8
	box := rl.Rectangle{x, y, width, height}
	rl.DrawRectangleRec(box, UI_COLOR_BG)
	border := allMet ? UI_COLOR_GOOD : UI_COLOR_BORDER
	rl.DrawRectangleLinesEx(box, 1, border)

	UIText(title, x+UI_PAD, y+UI_PAD-3, allMet ? UI_COLOR_GOOD : UI_COLOR_GOLD)
	chipX := x+UI_PAD+max((width-2*UI_PAD-chipsWidth)*0.5, 0)
	chipY := y+UI_PAD+UI_TEXT_SIZE+2
	for requirement, index in requirements[:count] {
		met := requirement.current >= requirement.required
		statusColor := met ? UI_COLOR_GOOD : UI_COLOR_BAD
		UIDrawFoundRequirementIcon(renderer, faction, requirement.icon, chipX, chipY)
		text := fmt.ctprintf("%d/%d", requirement.current, requirement.required)
		UIDrawTextLocalized(
			UIFont(),
			text,
			rl.Vector2{chipX+UI_FOUND_REQ_ICON+UI_FOUND_REQ_TEXT_GAP, chipY-1},
			UI_FOUND_HINT_TEXT_SIZE,
			1,
			statusColor,
		)
		chipX += chips[index]+UI_FOUND_REQ_GAP
	}
}

UIDrawFuseHint :: proc(w: ^World, rect: rl.Rectangle, kingdom, town: int) {
	if !WorldTownExists(w, kingdom, town) do return
	t := &w.kingdoms[kingdom].towns[town]
	cost := TownFusionCost(w, kingdom, town)
	text := fmt.ctprintf(
		"Fuse era 5 towns  -  costs %d wood  -  shared frontier required",
		int(d32.ToInt(cost)),
	)
	width := UITextWidthLocalized(text, UI_TEXT_SIZE, 1)+2*UI_PAD
	height := UI_TEXT_SIZE+2*UI_PAD
	screenWidth := f32(rl.GetScreenWidth())
	x := clamp(rect.x+rect.width*0.5-width*0.5, 8, screenWidth-width-8)
	y := rect.y-height-8
	rl.DrawRectangleRec(rl.Rectangle{x, y, width, height}, UI_COLOR_BG)
	rl.DrawRectangleLinesEx(rl.Rectangle{x, y, width, height}, 1, UI_COLOR_BORDER)
	color := UI_COLOR_TEXT
	if TownEra(w, kingdom, town) < TOWN_FUSION_ERA || t.wood < cost ||
		!UIFusionTargetExists(w, kingdom, town) {
		color = UI_COLOR_BAD
	}
	UIText(text, x+UI_PAD, y+UI_PAD-2, color)
}

TownFusionFailureText :: proc(failure: FusionFailure) -> cstring {
	switch failure {
	case .None:
		return "Ready to fuse"
	case .NoTown:
		return "No town selected"
	case .DifferentKingdom:
		return "Only towns of the same kingdom can fuse"
	case .SameTown:
		return "Choose another town"
	case .NotEraFive:
		return "Both towns must be in era 5"
	case .NoHall:
		return "A town hall is missing"
	case .NoFrontier:
		return "Towns must share a frontier"
	case .PendingMilestone:
		return "Resolve milestone rewards first"
	case .NoWood:
		return "Not enough wood for the fusion"
	case .DistrictLimit:
		return "This town has reached its district limit"
	case .ConstructionConflict:
		return "Finish active construction first"
	case .ConversionLimit:
		return "Too many conversion jobs to merge"
	}
	return ""
}

UIDrawCommandIcon :: proc(rect: rl.Rectangle, command: UICommand, enabled, active: bool) {
	hovered := enabled && rl.CheckCollisionPointRec(InputMousePosition(), rect)
	background := UI_COLOR_BUTTON
	if !enabled {
		background = UI_COLOR_BUTTON_OFF
	} else if hovered || active {
		background = UI_COLOR_BUTTON_HOVER
	}
	rl.DrawRectangleRec(rect, background)

	border := UI_COLOR_BORDER_INNER
	borderWidth: f32 = 1
	if active {
		switch command {
		case .Attack:
			border = UI_COLOR_ATTACK
		case .Defend:
			border = UI_COLOR_DEFEND
		case .Found:
			border = UI_COLOR_FOUND
		case .Fuse:
			border = UI_COLOR_FUSE
		case .Build, .Place:
			border = UI_COLOR_BUILD
		case .OrderAim:
			border = UI_COLOR_GOLD
		case .Inspect:
		}
		borderWidth = 2
	}
	rl.DrawRectangleLinesEx(rect, borderWidth, border)

	iconColor := UI_COLOR_BUILD
	switch command {
	case .Attack:
		iconColor = UI_COLOR_ATTACK
	case .Defend:
		iconColor = UI_COLOR_DEFEND
	case .Found:
		iconColor = UI_COLOR_FOUND
	case .Fuse:
		iconColor = UI_COLOR_FUSE
	case .OrderAim:
		iconColor = UI_COLOR_GOLD
	case .Build, .Place, .Inspect:
	}
	if !enabled do iconColor = UI_COLOR_DISABLED_TEXT
	centerX := rect.x+rect.width*0.5
	centerY := rect.y+23
	switch command {
	case .Attack:
		UIDrawAttackIcon(centerX, centerY, iconColor)
	case .Defend:
		UIDrawDefendIcon(centerX, centerY, iconColor)
	case .Found:
		UIDrawFoundIcon(centerX, centerY, iconColor)
	case .Fuse:
		UIDrawFuseIcon(centerX, centerY, iconColor)
	case .Build, .Place:
		UIDrawBuildIcon(centerX, centerY, iconColor)
	case .OrderAim:
		UIDrawOrderIcon(centerX, centerY, iconColor)
	case .Inspect:
	}

	label := UICommandLabel(command)
	labelColor := enabled ? UI_COLOR_TEXT : UI_COLOR_DISABLED_TEXT
	UITextCenterFit(
		label,
		rect.x+rect.width*0.5,
		rect.y+rect.height-2,
		rect.width-8,
		UI_TEXT_SIZE,
		11,
		labelColor,
	)
}

UIDrawOrderIcon :: proc(centerX, centerY: f32, color: rl.Color) {
	dark := rl.Color{12, 11, 14, 230}
	// Mortar tube and impact reticle.
	rl.DrawRectangleRec(rl.Rectangle{centerX-11, centerY-4, 9, 5}, dark)
	rl.DrawRectangleLinesEx(rl.Rectangle{centerX-11, centerY-4, 9, 5}, 2, color)
	rl.DrawLineEx(rl.Vector2{centerX-8, centerY-4}, rl.Vector2{centerX+1, centerY-15}, 4, color)
	rl.DrawCircleV(rl.Vector2{centerX+8, centerY+4}, 6, dark)
	rl.DrawCircleLines(i32(centerX+8), i32(centerY+4), 6, color)
	rl.DrawLineEx(rl.Vector2{centerX+2, centerY+4}, rl.Vector2{centerX+14, centerY+4}, 2, color)
	rl.DrawLineEx(rl.Vector2{centerX+8, centerY-2}, rl.Vector2{centerX+8, centerY+10}, 2, color)
}

UIDrawFuseIcon :: proc(centerX, centerY: f32, color: rl.Color) {
	dark := rl.Color{12, 11, 14, 230}
	light := rl.Color{238, 238, 244, 220}

	// Two halls meeting over a shared road.
	left := rl.Rectangle{centerX-17, centerY-10, 13, 15}
	right := rl.Rectangle{centerX+4, centerY-10, 13, 15}
	rl.DrawRectangleRec(left, dark)
	rl.DrawRectangleRec(right, dark)
	rl.DrawRectangleLinesEx(left, 2, color)
	rl.DrawRectangleLinesEx(right, 2, color)
	rl.DrawTriangle(
		rl.Vector2{centerX-10.5, centerY-12},
		rl.Vector2{centerX-18, centerY-1},
		rl.Vector2{centerX-3, centerY-1},
		color,
	)
	rl.DrawTriangle(
		rl.Vector2{centerX+10.5, centerY-12},
		rl.Vector2{centerX+3, centerY-1},
		rl.Vector2{centerX+18, centerY-1},
		color,
	)
	rl.DrawLineEx(
		rl.Vector2{centerX-3, centerY+4},
		rl.Vector2{centerX+3, centerY+4},
		3,
		light,
	)
	rl.DrawLineEx(
		rl.Vector2{centerX, centerY-1},
		rl.Vector2{centerX, centerY+12},
		3,
		light,
	)
}

UIDrawAttackIcon :: proc(centerX, centerY: f32, color: rl.Color) {
	dark := rl.Color{12, 11, 14, 230}
	gold := rl.Color{224, 176, 70, 220}
	grip := rl.Color{132, 98, 64, 230}

	bladeTop := rl.Vector2{centerX, centerY-14}
	bladeBottom := rl.Vector2{centerX, centerY+2}
	rl.DrawLineEx(bladeTop, bladeBottom, 7, dark)
	rl.DrawLineEx(bladeTop, bladeBottom, 4, color)
	rl.DrawTriangle(
		rl.Vector2{centerX, centerY-19},
		rl.Vector2{centerX-4, centerY-12},
		rl.Vector2{centerX+4, centerY-12},
		color,
	)

	guardLeft := rl.Vector2{centerX-9, centerY+3}
	guardRight := rl.Vector2{centerX+9, centerY+3}
	rl.DrawLineEx(guardLeft, guardRight, 6, dark)
	rl.DrawLineEx(guardLeft, guardRight, 3, gold)

	gripTop := rl.Vector2{centerX, centerY+4}
	gripBottom := rl.Vector2{centerX, centerY+13}
	rl.DrawLineEx(gripTop, gripBottom, 7, dark)
	rl.DrawLineEx(gripTop, gripBottom, 4, grip)
	rl.DrawRectangle(i32(centerX)-2, i32(centerY)+13, 4, 4, gold)
}

UIDrawDefendIcon :: proc(centerX, centerY: f32, color: rl.Color) {
	dark := rl.Color{12, 11, 14, 230}
	center := rl.Vector2{centerX, centerY+1}
	rl.DrawPoly(center, 5, 18, 90, dark)
	rl.DrawPoly(center, 5, 15, 90, color)

	emblem := rl.Color{232, 240, 248, 230}
	x := i32(centerX)
	y := i32(centerY)
	rl.DrawRectangle(x-2, y-7, 4, 20, emblem)
	rl.DrawRectangle(x-7, y+1, 14, 4, emblem)
}

UIDrawBuildIcon :: proc(centerX, centerY: f32, color: rl.Color) {
	dark := rl.Color{12, 11, 14, 230}
	x := i32(centerX)
	y := i32(centerY)

	// Hammer handle.
	rl.DrawRectangle(x-2, y-2, 4, 18, dark)
	rl.DrawRectangle(x-1, y-1, 2, 16, rl.Color{132, 98, 64, 230})

	// Head.
	rl.DrawRectangle(x-11, y-12, 22, 7, dark)
	rl.DrawRectangle(x-10, y-11, 20, 5, color)
	rl.DrawRectangle(x-4, y-11, 8, 5, rl.Color{238, 238, 244, 210})
}

UIDrawFoundIcon :: proc(centerX, centerY: f32, color: rl.Color) {
	dark := rl.Color{12, 11, 14, 230}
	x := i32(centerX)
	y := i32(centerY)

	// Small hall with a banner.
	rl.DrawRectangle(x-10, y+1, 20, 12, dark)
	rl.DrawRectangle(x-9, y+2, 18, 10, color)
	rl.DrawRectangle(x-7, y+5, 5, 7, rl.Color{238, 238, 244, 210})
	rl.DrawTriangle(
		rl.Vector2{centerX, centerY-11},
		rl.Vector2{centerX-12, centerY+1},
		rl.Vector2{centerX+12, centerY+1},
		dark,
	)
	rl.DrawTriangle(
		rl.Vector2{centerX, centerY-9},
		rl.Vector2{centerX-10, centerY+1},
		rl.Vector2{centerX+10, centerY+1},
		color,
	)

	// Flag.
	rl.DrawLineEx(
		rl.Vector2{centerX, centerY-14},
		rl.Vector2{centerX, centerY-2},
		3,
		dark,
	)
	rl.DrawTriangle(
		rl.Vector2{centerX+1, centerY-14},
		rl.Vector2{centerX+11, centerY-10},
		rl.Vector2{centerX+1, centerY-6},
		color,
	)
}

UIDrawCommandTargets :: proc(w: ^World, camera: rl.Camera2D, ui: ^UIState) {
	kingdom, town := UISelectionTown(w, ui.selection)
	if !WorldTownExists(w, kingdom, town) do return

	for targetKingdom in 0..<KINGDOM_SLOTS {
		if !w.kingdomUsed[targetKingdom] do continue
		for targetTown in 0..<TOWN_CAPACITY {
			if !w.kingdoms[targetKingdom].townUsed[targetTown] do continue
			valid := false
			switch ui.command {
			case .Attack:
				valid = UIAttackOrderValid(w, kingdom, town, targetKingdom, targetTown)
			case .Defend:
				valid = UIDefendOrderValid(w, kingdom, town, targetKingdom, targetTown)
			case .Fuse:
				valid = TownFusionFailure(w, kingdom, town, targetKingdom, targetTown) == .None
			case .Inspect, .Found, .Build, .Place, .OrderAim:
			}
			if !valid do continue
			UIDrawTownAreaFor(w, camera, targetKingdom, targetTown, true)
			UIDrawTownHallOutline(w, camera, targetKingdom, targetTown, 150, 1.2)
		}
	}

	hoverKingdom, hoverTown, _, found := UIFindTownAt(w, camera, InputMousePosition())
	if !found do return
	valid := false
	switch ui.command {
	case .Attack:
		valid = UIAttackOrderValid(w, kingdom, town, hoverKingdom, hoverTown)
	case .Defend:
		valid = UIDefendOrderValid(w, kingdom, town, hoverKingdom, hoverTown)
	case .Fuse:
		valid = TownFusionFailure(w, kingdom, town, hoverKingdom, hoverTown) == .None
	case .Inspect, .Found, .Build, .Place, .OrderAim:
	}
	if !valid do return
	UIDrawTownAreaFor(w, camera, hoverKingdom, hoverTown, false)
	UIDrawTownHallOutline(w, camera, hoverKingdom, hoverTown, 230, 2)

	previewColor: rl.Color
	switch ui.command {
	case .Attack:
		previewColor = UI_COLOR_ATTACK
	case .Defend:
		previewColor = UI_COLOR_DEFEND
	case .Fuse:
		previewColor = UI_COLOR_FUSE
	case .Inspect, .Found, .Build, .Place, .OrderAim:
	}
	UIDrawOrderArrow(w, camera, kingdom, town, hoverKingdom, hoverTown, previewColor, true)
}

UIDrawTownHallOutline :: proc(w: ^World, camera: rl.Camera2D, kingdom, town: int, alpha: u8, pixelWidth: f32) {
	hall := TownHallSlot(w, kingdom, town)
	if hall < 0 do return
	width, height := BuildingTileSize(w.buildings[hall].type)
	rect := rl.Rectangle {
		f32(w.buildings.x[hall]),
		f32(w.buildings.y[hall]),
		f32(width),
		f32(height),
	}
	rl.BeginMode2D(camera)
	rl.DrawRectangleLinesEx(rect, pixelWidth/camera.zoom, rl.Color{236, 204, 116, alpha})
	rl.EndMode2D()
}

UIDrawOrderArrows :: proc(w: ^World, camera: rl.Camera2D, selection: Selection) {
	if !UISelectionTownHall(w, selection) do return
	kingdom, town := UISelectionTown(w, selection)
	if !WorldTownExists(w, kingdom, town) do return
	orders := &w.kingdoms[kingdom].towns[town]

	// Incoming orders are faint so the selected town's own orders stay readable.
	for attackerKingdom in 0..<KINGDOMS_CAPACITY {
		for attackerTown in 0..<TOWN_CAPACITY {
			if !orders.attackedBy[attackerKingdom][attackerTown] do continue
			if !WorldTownExists(w, attackerKingdom, attackerTown) do continue
			if !FogTownDiscovered(w, attackerKingdom, attackerTown) do continue
			UIDrawOrderArrow(
				w,
				camera,
				attackerKingdom,
				attackerTown,
				kingdom,
				town,
				UI_COLOR_ATTACK_FAINT,
				false,
			)
		}
	}
	for defenderKingdom in 0..<KINGDOMS_CAPACITY {
		for defenderTown in 0..<TOWN_CAPACITY {
			if !orders.defendedBy[defenderKingdom][defenderTown] do continue
			if !WorldTownExists(w, defenderKingdom, defenderTown) do continue
			if !FogTownDiscovered(w, defenderKingdom, defenderTown) do continue
			if defenderKingdom == kingdom && defenderTown == town do continue
			UIDrawOrderArrow(
				w,
				camera,
				defenderKingdom,
				defenderTown,
				kingdom,
				town,
				UI_COLOR_DEFEND_FAINT,
				false,
			)
		}
	}

	for targetKingdom in 0..<KINGDOM_SLOTS {
		for targetTown in 0..<TOWN_CAPACITY {
			if !orders.attackOrders[targetKingdom][targetTown] do continue
			if !WorldTownExists(w, targetKingdom, targetTown) do continue
			if !FogTownDiscovered(w, targetKingdom, targetTown) do continue
			UIDrawOrderArrow(w, camera, kingdom, town, targetKingdom, targetTown, UI_COLOR_ATTACK, false)
		}
	}
	for protectedKingdom in 0..<KINGDOMS_CAPACITY {
		for protectedTown in 0..<TOWN_CAPACITY {
			if !orders.defendOrders[protectedKingdom][protectedTown] do continue
			if !WorldTownExists(w, protectedKingdom, protectedTown) do continue
			if !FogTownDiscovered(w, protectedKingdom, protectedTown) do continue
			if protectedKingdom == kingdom && protectedTown == town do continue
			UIDrawOrderArrow(w, camera, kingdom, town, protectedKingdom, protectedTown, UI_COLOR_DEFEND, false)
		}
	}
}

// Arrows are drawn in screen space so their heads keep a constant size at any zoom.
UIDrawOrderArrow :: proc(w: ^World, camera: rl.Camera2D, fromKingdom, fromTown, toKingdom, toTown: int, color: rl.Color, preview: bool) {
	fromHall := TownHallSlot(w, fromKingdom, fromTown)
	toHall := TownHallSlot(w, toKingdom, toTown)
	if fromHall < 0 || toHall < 0 do return

	fromWidth, fromHeight := BuildingTileSize(w.buildings[fromHall].type)
	toWidth, toHeight := BuildingTileSize(w.buildings[toHall].type)
	fromX := f32(w.buildings.x[fromHall])+f32(fromWidth)*0.5
	fromY := f32(w.buildings.y[fromHall])+f32(fromHeight)*0.5
	toX := f32(w.buildings.x[toHall])+f32(toWidth)*0.5
	toY := f32(w.buildings.y[toHall])+f32(toHeight)*0.5
	deltaX := WorldShortestWrappedDelta(toX-fromX, f32(w.maxX))
	deltaY := WorldShortestWrappedDelta(toY-fromY, f32(w.maxY))

	start := rl.GetWorldToScreen2D(rl.Vector2{fromX, fromY}, camera)
	end := rl.GetWorldToScreen2D(rl.Vector2{fromX+deltaX, fromY+deltaY}, camera)
	dx := end.x-start.x
	dy := end.y-start.y
	length := math.sqrt(dx*dx+dy*dy)
	if length < 1 do return

	dirX := dx/length
	dirY := dy/length
	headLength: f32 = preview ? 12 : 16
	headHalf: f32 = preview ? 5 : 7
	lineWidth: f32 = preview ? 1.8 : 2.6
	lineColor := color
	if preview do lineColor.a = 150

	base := rl.Vector2{end.x-dirX*headLength, end.y-dirY*headLength}
	perpX := -dirY
	perpY := dirX
	left := rl.Vector2{base.x+perpX*headHalf, base.y+perpY*headHalf}
	right := rl.Vector2{base.x-perpX*headHalf, base.y-perpY*headHalf}

	outline := rl.Color{12, 11, 14, 170}
	rl.DrawLineEx(start, base, lineWidth+2.2, outline)
	rl.DrawLineEx(start, base, lineWidth, lineColor)

	outerTip := rl.Vector2{end.x+dirX*1.5, end.y+dirY*1.5}
	outerLeft := rl.Vector2{left.x+perpX*1.5, left.y+perpY*1.5}
	outerRight := rl.Vector2{right.x-perpX*1.5, right.y-perpY*1.5}
	rl.DrawTriangle(outerTip, outerLeft, outerRight, outline)
	rl.DrawTriangle(end, left, right, lineColor)
}

UIPlacementFailureText :: proc(failure: PlacementFailure) -> cstring {
	switch failure {
	case .None:
		return ""
	case .NoTown:
		return "Town no longer exists"
	case .AlreadyFounding:
		return "A town hall is already under construction"
	case .Unexplored:
		return "Area not explored"
	case .InvalidTerrain:
		return "Invalid or blocked terrain"
	case .CombatSiteOverlap:
		return "Overlaps a combat construction site"
	case .ConstructionOverlap:
		return "Overlaps another construction site"
	case .TooClose:
		return "Too close to another town"
	case .NotCombat:
		return "Not a combat building"
	case .NotUnlocked:
		return "Not unlocked"
	case .Unclaimed:
		return "Too far from your land"
	}
	return ""
}

UIDrawCommandHint :: proc(w: ^World, ui: ^UIState, camera: rl.Camera2D) {
	if ui.command == .Inspect do return

	mouse := InputMousePosition()
	attackRect, defendRect, foundRect, fuseRect := UICommandBarRects()
	buildRect := UIBuildButtonRect()
	if rl.CheckCollisionPointRec(mouse, attackRect) ||
		rl.CheckCollisionPointRec(mouse, defendRect) ||
		rl.CheckCollisionPointRec(mouse, foundRect) ||
		rl.CheckCollisionPointRec(mouse, fuseRect) {
		return
	}
	if UIBuildButtonVisible(w, ui) && rl.CheckCollisionPointRec(mouse, buildRect) do return
	if local := WorldLocalKingdom(w); local >= 0 {
		orderRects, _, orderCount := UIOrderPanelRects(w, local)
		for index in 0..<orderCount {
			if rl.CheckCollisionPointRec(mouse, orderRects[index]) do return
		}
	}
	if ui.command == .Build {
		palette, _, count := UIBuildPaletteRects(w, ui.buildKingdom, ui.buildTown)
		for index in 0..<count {
			if rl.CheckCollisionPointRec(mouse, palette[index]) do return
		}
	}

	label: cstring
	switch ui.command {
	case .Attack:
		label = "Click a building of an enemy town  -  Esc to cancel"
	case .Defend:
		label = "Click a building of a non-enemy town  -  Esc to cancel"
	case .Found:
		kingdom, town := UISelectionTown(w, ui.selection)
		cost := d32.ZERO
		if WorldTownExists(w, kingdom, town) {
			cost = TownFoundingWoodCost(w, kingdom)
		}
		label = fmt.ctprintf(
			"Click land to found a town  -  %d wood  -  Esc to cancel",
			int(d32.ToInt(cost)),
		)
		if tileX, tileY, ok := UITileAtMouse(w, camera, mouse); ok {
			failure := TownFoundingFailure(w, kingdom, town, tileX, tileY)
			if failure != .None do label = UIPlacementFailureText(failure)
		}
	case .Fuse:
		kingdom, town := UISelectionTown(w, ui.selection)
		cost := d32.ZERO
		if WorldTownExists(w, kingdom, town) {
			cost = TownFusionCost(w, kingdom, town)
		}
		label = fmt.ctprintf(
			"Click an adjacent era 5 town  -  %d wood  -  Esc to cancel",
			int(d32.ToInt(cost)),
		)
		targetKingdom, targetTown, _, found := UIFindTownAt(w, camera, mouse)
		if found {
			failure := TownFusionFailure(w, kingdom, town, targetKingdom, targetTown)
			if failure != .None do label = TownFusionFailureText(failure)
		}
	case .Build:
		label = "Choose a combat building  -  Esc to cancel"
	case .OrderAim:
		label = fmt.ctprintf("%s  -  click a target  -  Esc to cancel", OrderName(ui.orderKind))
		kingdom := WorldLocalKingdom(w)
		if tileX, tileY, ok := UITileAtMouse(w, camera, mouse); ok {
			if !OrderTargetValid(
				w,
				kingdom,
				ui.orderKind,
				PositionFromF32(f32(tileX)+0.5),
				PositionFromF32(f32(tileY)+0.5),
			) {
				label = "Target must be explored"
			} else if OrderSourceReadyCount(w, kingdom, ui.orderKind) <= 0 {
				label = fmt.ctprintf("%s reloading  -  wait for a ready source", OrderName(ui.orderKind))
			}
		}
	case .Place:
		label = fmt.ctprintf("Place %s  -  right click to stop", UIBuildingName(ui.buildKind))
		if tileX, tileY, ok := UITileAtMouse(w, camera, mouse); ok {
			failure := TownCombatConstructionFailure(
				w,
				ui.buildKingdom,
				ui.buildTown,
				ui.buildKind,
				tileX,
				tileY,
			)
			if failure != .None do label = UIPlacementFailureText(failure)
		}
	case .Inspect:
		return
	}

	textWidth := UITextWidthLocalized(label, UI_TEXT_SIZE, 1)
	box := rl.Rectangle{
		clamp(mouse.x+18, 0, f32(rl.GetScreenWidth())-textWidth-2*UI_PAD),
		clamp(mouse.y+18, 0, f32(rl.GetScreenHeight())-UI_TEXT_SIZE-2*UI_PAD),
		textWidth+2*UI_PAD,
		UI_TEXT_SIZE+2*UI_PAD,
	}
	rl.DrawRectangleRec(box, UI_COLOR_BG)
	rl.DrawRectangleLinesEx(box, 1, UI_COLOR_BORDER)
	UIText(label, box.x+UI_PAD, box.y+UI_PAD-2, UI_COLOR_TEXT)
}

UI_ORDER_BUTTON_SIZE : f32 : 68
UI_ORDER_GAP : f32 : 10
UI_ORDER_TITLE_H : f32 : 24
UI_ORDER_TOOLTIP_W : f32 : 310

UIOrderKindsForKingdom :: proc(w: ^World, kingdom: int) -> (kinds: [len(ALL_ORDER_KINDS)]OrderKind, count: int) {
	if kingdom < 0 || kingdom >= KINGDOMS_CAPACITY do return
	for kind in ALL_ORDER_KINDS {
		if OrderSourceCount(w, kingdom, kind) <= 0 do continue
		kinds[count] = kind
		count += 1
	}
	return
}

// Keep orders in one column and shrink the buttons to fit between the HUD and
// build button, rather than leaving a mostly empty second column.
UIOrderPanelLayout :: proc(w: ^World, count: int) -> (panel: rl.Rectangle, rows: int, buttonSize, gap: f32) {
	hud := UIHudRect(w)
	return UIOrderRailLayout(f32(rl.GetScreenWidth()), hud.y+hud.height, UIBuildButtonRect().y, count)
}

UIOrderRailLayout :: proc(screenWidth, hudBottom, buttonTop: f32, count: int) -> (panel: rl.Rectangle, rows: int, buttonSize, gap: f32) {
	if count <= 0 do return
	y := hudBottom+8
	available := max(buttonTop-y-8-UI_ORDER_TITLE_H-16, 0)
	rows = count
	gap = min(UI_ORDER_GAP, available/f32(max(count*2, 1)))
	buttonSize = max(1, min(UI_ORDER_BUTTON_SIZE, (available-f32(count-1)*gap)/f32(count)))
	height := f32(count)*buttonSize+f32(count-1)*gap+UI_ORDER_TITLE_H+16
	titleWidth := rl.MeasureTextEx(UIFont(), Loc("ORDERS"), UI_TEXT_SIZE, 1).x
	width := max(buttonSize+16, titleWidth+2*UI_PAD)
	panel = rl.Rectangle{screenWidth-UI_MARGIN-width, y, width, height}
	return
}

UIRightContentEdge :: proc(w: ^World) -> f32 {
	local := WorldLocalKingdom(w)
	_, count := UIOrderKindsForKingdom(w, local)
	if count > 0 {
		panel, _, _, _ := UIOrderPanelLayout(w, count)
		return panel.x-8
	}
	return f32(rl.GetScreenWidth())-UI_MARGIN
}

UIOrderPanelRects :: proc(w: ^World, kingdom: int) -> (rects: [len(ALL_ORDER_KINDS)]rl.Rectangle, kinds: [len(ALL_ORDER_KINDS)]OrderKind, count: int) {
	kinds, count = UIOrderKindsForKingdom(w, kingdom)
	if count <= 0 do return
	panel, _, buttonSize, gap := UIOrderPanelLayout(w, count)
	for index in 0..<count {
		rects[index] = rl.Rectangle{
			panel.x+(panel.width-buttonSize)*0.5,
			panel.y+UI_ORDER_TITLE_H+8+f32(index)*(buttonSize+gap),
			buttonSize,
			buttonSize,
		}
	}
	return
}

UIOrderPanelUpdate :: proc(w: ^World, view: ^WorldView, mouse: rl.Vector2) -> bool {
	local := WorldLocalKingdom(w)
	if local < 0 do return false
	ui := &view.ui
	rects, kinds, count := UIOrderPanelRects(w, local)
	if count > 0 {
		panel, _, _, _ := UIOrderPanelLayout(w, count)
		if rl.CheckCollisionPointRec(mouse, panel) {
			ui.hover = {}
			if InputMousePressed(.LEFT) {
				for index in 0..<count {
					if !rl.CheckCollisionPointRec(mouse, rects[index]) do continue
					if ui.command == .OrderAim && ui.orderKind == kinds[index] {
						ui.command = .Inspect
					} else if OrderSourceCount(w, local, kinds[index]) > 0 {
						ui.command = .OrderAim
						ui.orderKind = kinds[index]
					}
					break
				}
			}
			return true
		}
	}
	for index in 0..<count {
		if !rl.CheckCollisionPointRec(mouse, rects[index]) do continue
		ui.hover = {}
		if InputMousePressed(.LEFT) {
			if ui.command == .OrderAim && ui.orderKind == kinds[index] {
				ui.command = .Inspect
			} else if OrderSourceCount(w, local, kinds[index]) > 0 {
				ui.command = .OrderAim
				ui.orderKind = kinds[index]
			}
		}
		return true
	}
	return false
}

UIOrderTargetingUpdate :: proc(w: ^World, ui: ^UIState, camera: rl.Camera2D, mouse: rl.Vector2) {
	local := WorldLocalKingdom(w)
	if local < 0 {
		ui.command = .Inspect
		return
	}
	if OrderSourceCount(w, local, ui.orderKind) <= 0 ||
		InputKeyPressed(.ESCAPE) || InputMousePressed(.RIGHT) {
		ui.command = .Inspect
		ui.hover = {}
		return
	}

	if UIBuildButtonVisible(w, ui) && rl.CheckCollisionPointRec(mouse, UIBuildButtonRect()) {
		return
	}
	if UISelectionPlayerTownHall(w, ui.selection) {
		attackRect, defendRect, foundRect, fuseRect := UICommandBarRects()
		if rl.CheckCollisionPointRec(mouse, attackRect) ||
			rl.CheckCollisionPointRec(mouse, defendRect) ||
			rl.CheckCollisionPointRec(mouse, foundRect) ||
			rl.CheckCollisionPointRec(mouse, fuseRect) {
			return
		}
	}
	if UISelectionValid(w, ui.selection) &&
		rl.CheckCollisionPointRec(mouse, UIPanelRect(w, ui)) {
		return
	}

	tileX, tileY, ok := UITileAtMouse(w, camera, mouse)
	if !ok do return
	targetX := PositionFromF32(f32(tileX)+0.5)
	targetY := PositionFromF32(f32(tileY)+0.5)
	if !OrderTargetValid(w, local, ui.orderKind, targetX, targetY) do return
	if !InputMousePressed(.LEFT) do return
	if OrderSourceReadyCount(w, local, ui.orderKind) <= 0 do return
	if WorldQueueCommand(
		w,
		local,
		CommandUseOrder{kind = ui.orderKind, x = targetX, y = targetY},
	) {
		ui.command = .Inspect
		ui.hover = {}
	}
}

UIOrderColor :: proc(kind: OrderKind) -> rl.Color {
	switch kind {
	case .GiantMortar:
		return rl.Color{232, 128, 82, 235}
	case .Blockade:
		return rl.Color{226, 72, 64, 235}
	case .GlacierShell:
		return rl.Color{134, 220, 248, 235}
	case .SiegeTremor:
		return rl.Color{226, 168, 92, 235}
	case .Starfall:
		return rl.Color{255, 176, 108, 235}
	case .WaterBomber:
		return rl.Color{96, 168, 240, 235}
	case .MiasmaBarrage:
		return rl.Color{132, 214, 116, 235}
	case .NapalmBarrage:
		return rl.Color{255, 108, 58, 235}
	}
	unreachable()
}

UIDrawOrderPanel :: proc(w: ^World, renderer: ^WorldRenderer, ui: ^UIState) {
	local := WorldLocalKingdom(w)
	if local < 0 do return
	rects, kinds, count := UIOrderPanelRects(w, local)
	if count <= 0 do return

	panel, _, _, _ := UIOrderPanelLayout(w, count)
	rl.DrawRectangleRec(panel, UI_COLOR_BG)
	rl.DrawRectangleLinesEx(panel, 2, UI_COLOR_BORDER)
	rl.DrawRectangleLinesEx(
		rl.Rectangle{panel.x+3, panel.y+3, panel.width-6, panel.height-6},
		1,
		UI_COLOR_BORDER_INNER,
	)
	UIText("ORDERS", panel.x+UI_PAD, panel.y+4, UI_COLOR_GOLD)

	mouse := InputMousePosition()
	for index in 0..<count {
		kind := kinds[index]
		rect := rects[index]
		sourceKind, _ := OrderSourceKind(kind)
		ready := OrderSourceReadyCount(w, local, kind)
		total := OrderSourceCount(w, local, kind)
		active := OrderSourceActiveCount(w, local, kind)
		warning := OrderWarningRemaining(w, local, kind)
		hovered := rl.CheckCollisionPointRec(mouse, rect)

		background := hovered ? UI_COLOR_BUTTON_HOVER : UI_COLOR_BUTTON
		rl.DrawRectangleRec(rect, background)
		border := UI_COLOR_BORDER_INNER
		if ready > 0 do border = UI_COLOR_GOLD
		if active > 0 do border = UI_COLOR_ATTACK
		if warning > 0 do border = UIOrderColor(kind)
		if ui.command == .OrderAim && ui.orderKind == kind do border = UI_COLOR_ATTACK
		rl.DrawRectangleLinesEx(rect, ui.command == .OrderAim && ui.orderKind == kind ? 2 : 1, border)

		countText := fmt.ctprintf("%d/%d", ready, total)
		// Use the dedicated native-size pixel font so counters stay crisp and fully visible.
		statusFont := UISmallFont()
		statusSize: f32 = 12
		for statusSize > 8 && rl.MeasureTextEx(statusFont, countText, statusSize, 1).x > rect.width-8 {
			statusSize -= 1
		}
		statusHeight := rl.MeasureTextEx(statusFont, countText, statusSize, 1).y
		statusY := math.floor(rect.y+rect.height-statusHeight-3)
		texture := renderer.sprites.building[FactionSpriteIndex(local)][sourceKind]
		if texture.id != 0 {
			source := rl.Rectangle{0, 0, f32(texture.width), f32(texture.height)}
			tint := rl.WHITE
			iconTop := rect.y+rect.height*0.08
			iconBottom := max(iconTop+1, statusY-2)
			rl.DrawTexturePro(
				texture,
				source,
				rl.Rectangle{rect.x+rect.width*0.14, iconTop, rect.width*0.72, iconBottom-iconTop},
				rl.Vector2{0, 0},
				0,
				tint,
			)
		} else {
			UIDrawOrderIcon(rect.x+rect.width*0.5, rect.y+rect.height*0.36, UI_COLOR_GOLD)
		}
		UIDrawTextLocalized(
			statusFont,
			countText,
			rl.Vector2{rect.x+4, statusY},
			statusSize,
			1,
			ready > 0 ? UI_COLOR_TEXT : UI_COLOR_DIM,
		)
		if warning > 0 {
			warningText := fmt.ctprintf("%ds", int(math.ceil(warning)))
			warningWidth := rl.MeasureTextEx(statusFont, warningText, statusSize, 1).x
			pulse := 0.6+0.4*math.sin(w.simulationTime*9)
			color := UIOrderColor(kind)
			color.a = u8(150+100*pulse)
			UIDrawTextLocalized(
				statusFont,
				warningText,
				rl.Vector2{rect.x+rect.width-warningWidth-4, statusY},
				statusSize,
				1,
				color,
			)
		} else if active > 0 {
			activeText := fmt.ctprintf("%ds", int(math.ceil(OrderActiveRemaining(w, local, kind))))
			activeWidth := rl.MeasureTextEx(statusFont, activeText, statusSize, 1).x
			UIDrawTextLocalized(
				statusFont,
				activeText,
				rl.Vector2{rect.x+rect.width-activeWidth-4, statusY},
				statusSize,
				1,
				UI_COLOR_ATTACK,
			)
		} else if ready <= 0 {
			next := OrderNextCooldown(w, local, kind)
			if next > 0 {
				nextText := fmt.ctprintf("%ds", int(math.ceil(next)))
				nextWidth := rl.MeasureTextEx(statusFont, nextText, statusSize, 1).x
				UIDrawTextLocalized(
					statusFont,
					nextText,
					rl.Vector2{rect.x+rect.width-nextWidth-4, statusY},
					statusSize,
					1,
					UI_COLOR_DIM,
				)
			}
		}
	}
}

UIDrawHoveredOrderTooltip :: proc(w: ^World) {
	local := WorldLocalKingdom(w)
	if local < 0 do return
	rects, kinds, count := UIOrderPanelRects(w, local)
	if count <= 0 do return
	panel, _, _, _ := UIOrderPanelLayout(w, count)
	mouse := InputMousePosition()
	for index in 0..<count {
		if !rl.CheckCollisionPointRec(mouse, rects[index]) do continue
		anchor := rects[index]
		anchor.x = panel.x
		UIDrawOrderTooltip(w, anchor, kinds[index])
		return
	}
}

UIOrderTooltipLine :: proc(text: cstring, x, y, maxWidth: f32, color: rl.Color) {
	localized := Loc(text)
	size := UI_TEXT_SIZE
	for size > UI_DESC_TEXT_MIN_SIZE && rl.MeasureTextEx(UIFont(), localized, size, 1).x > maxWidth {
		size -= 1
	}
	rl.BeginScissorMode(i32(x), i32(y), i32(maxWidth), i32(UIHudLineHeight()))
	UIDrawTextEx(UIFont(), localized, rl.Vector2{x, y}, size, 1, color)
	rl.EndScissorMode()
}

UIDrawOrderTooltip :: proc(w: ^World, rect: rl.Rectangle, kind: OrderKind) {
	local := WorldLocalKingdom(w)
	if local < 0 do return
	ready := OrderSourceReadyCount(w, local, kind)
	total := OrderSourceCount(w, local, kind)
	active := OrderActiveRemaining(w, local, kind)
	next := OrderNextCooldown(w, local, kind)

	title := OrderName(kind)
	warning := OrderWarningRemaining(w, local, kind)
	status: cstring
	if warning > 0 {
		status = fmt.ctprintf("Strike in %ds", int(math.ceil(warning)))
	} else if active > 0 {
		status = fmt.ctprintf("Active  -  %ds remaining", int(math.ceil(active)))
	} else if ready > 0 {
		status = fmt.ctprintf("Ready  -  %d of %d built", ready, total)
	} else {
		status = fmt.ctprintf("Next ready in %ds  -  %d built", int(math.ceil(next)), total)
	}

	detail: cstring
	if kind == .Blockade {
		detail = "Blockades for 90s, then a 180s cooldown."
	} else if OrderDuration(kind) > d32.ZERO {
		detail = fmt.ctprintf(
			"Active for %ds, then %ds cooldown.",
			int(PositionToF32(OrderDuration(kind))),
			int(PositionToF32(OrderCooldownSeconds(kind))),
		)
	} else {
		detail = fmt.ctprintf("Cooldown %ds.", int(PositionToF32(OrderCooldownSeconds(kind))))
	}

	screenWidth := f32(rl.GetScreenWidth())
	tooltipWidth := min(UI_ORDER_TOOLTIP_W, max(1, screenWidth-2*UI_MARGIN))
	contentWidth := max(1, tooltipWidth-2*UI_PAD)
	descText := Loc(OrderDescription(kind))
	desc := UIFitWrappedText(
		descText,
		contentWidth,
		UI_DESC_MAX_LINES,
		UI_DESC_TEXT_SIZE,
		UI_DESC_TEXT_MIN_SIZE,
	)
	lineHeight := UIHudLineHeight()
	bodyCount := 3
	if OrderWardCost(kind) > 0 do bodyCount += 1
	height := 34+desc.height+UI_DESC_GAP+f32(bodyCount)*lineHeight+8
	x := clamp(rect.x-tooltipWidth-12, UI_MARGIN, max(UI_MARGIN, screenWidth-tooltipWidth-UI_MARGIN))
	y := clamp(rect.y, UI_MARGIN, max(UI_MARGIN, f32(rl.GetScreenHeight())-height-UI_MARGIN))
	box := rl.Rectangle{x, y, tooltipWidth, height}
	rl.DrawRectangleRec(box, UI_COLOR_BG)
	rl.DrawRectangleLinesEx(box, 2, UI_COLOR_BORDER)
	rl.DrawRectangleLinesEx(
		rl.Rectangle{box.x+3, box.y+3, box.width-6, box.height-6},
		1,
		UI_COLOR_BORDER_INNER,
	)
	UIText(title, box.x+UI_PAD, box.y+8, UI_COLOR_GOLD)
	UIDrawWrappedText(descText, desc, box.x+UI_PAD, box.y+34, UI_COLOR_TEXT)
	lineY := box.y+34+desc.height+UI_DESC_GAP
	lineWidth := box.width-2*UI_PAD
	UIOrderTooltipLine(status, box.x+UI_PAD, lineY, lineWidth, warning > 0 ? UIOrderColor(kind) : active > 0 ? UI_COLOR_ATTACK : UI_COLOR_DIM)
	lineY += lineHeight
	UIOrderTooltipLine(detail, box.x+UI_PAD, lineY, lineWidth, UI_COLOR_DIM)
	lineY += lineHeight
	UIOrderTooltipLine("Uses the nearest ready source.", box.x+UI_PAD, lineY, lineWidth, UI_COLOR_DIM)
	lineY += lineHeight
	if OrderWardCost(kind) > 0 {
		UIOrderTooltipLine(
			fmt.ctprintf(
				"Town Aegis absorbs up to %d%% of the strike.",
				int(PositionToF32(TOWN_AEGIS_MAX_MITIGATION)*100+0.5),
			),
			box.x+UI_PAD,
			lineY,
			lineWidth,
			UI_COLOR_DEFEND,
		)
	}
}

UIDrawOrderPreview :: proc(w: ^World, camera: rl.Camera2D, ui: ^UIState) {
	if ui.command != .OrderAim do return
	local := WorldLocalKingdom(w)
	if local < 0 do return
	tileX, tileY, ok := UITileAtMouse(w, camera, InputMousePosition())
	if !ok do return
	centerPositionX := PositionFromF32(f32(tileX)+0.5)
	centerPositionY := PositionFromF32(f32(tileY)+0.5)
	centerX := PositionToF32(centerPositionX)
	centerY := PositionToF32(centerPositionY)
	valid := OrderTargetValid(w, local, ui.orderKind, centerPositionX, centerPositionY)
	anyReady := OrderSourceReadyCount(w, local, ui.orderKind) > 0
	color := rl.Color{110, 218, 128, 220}
	if !valid {
		color = rl.Color{228, 92, 82, 220}
	} else if !anyReady {
		color = rl.Color{224, 176, 70, 220}
	}

	if targetKingdom, targetTown, found := TownAtPoint(w, centerPositionX, centerPositionY); found {
		if ui.orderKind == .Blockade {
			UIDrawTownAreaFor(w, camera, targetKingdom, targetTown, false)
		}
		UIDrawAegisDome(w, camera, targetKingdom, targetTown)
	}

	radius := PositionToF32(OrderRadius(ui.orderKind))
	if radius <= 0 do radius = 2.5
	source := OrderSourceNearestReady(w, local, ui.orderKind, centerPositionX, centerPositionY)

	worldWidth := f32(w.maxX)
	worldHeight := f32(w.maxY)
	halfWidth := f32(rl.GetScreenWidth())/(2*camera.zoom)
	halfHeight := f32(rl.GetScreenHeight())/(2*camera.zoom)

	rl.BeginMode2D(camera)
	rl.DrawCircleV(rl.Vector2{centerX, centerY}, radius, rl.Color{color[0], color[1], color[2], 40})
	rl.DrawCircleLines(i32(centerX), i32(centerY), radius, color)
	rl.DrawLineEx(
		rl.Vector2{centerX-radius, centerY},
		rl.Vector2{centerX+radius, centerY},
		2/camera.zoom,
		color,
	)
	rl.DrawLineEx(
		rl.Vector2{centerX, centerY-radius},
		rl.Vector2{centerX, centerY+radius},
		2/camera.zoom,
		color,
	)

	// Every source shows its own readiness ring: gold ready, dim recharging,
	// red firing. The source the strike will use is highlighted.
	for slot in 0..<BUILDING_CAPACITY {
		if !w.buildingUsed[slot] || w.buildings.kingdom[slot] != local do continue
		if !BuildingOrderSupports(BuildingKindOf(w.buildings[slot].type), ui.orderKind) do continue
		order, hasOrder := BuildingOrderState(w, slot)
		if !hasOrder do continue

		sourceX, sourceY := OrderBuildingCenter(w, slot)
		if abs(WorldShortestWrappedDelta(sourceX-camera.target.x, worldWidth)) > halfWidth+4 ||
			abs(WorldShortestWrappedDelta(sourceY-camera.target.y, worldHeight)) > halfHeight+4 {
			continue
		}
		width, height := BuildingTileSize(w.buildings[slot].type)
		ringRadius := max(f32(width), f32(height))*0.5+0.9
		ringColor := rl.Color{224, 176, 70, 130}
		fillColor := rl.Color{224, 176, 70, 24}
		if order.orderTelegraph > d32.ZERO {
			color := UIOrderColor(ui.orderKind)
			pulse := 0.55+0.45*math.sin(w.simulationTime*9)
			ringColor = rl.Color{color.r, color.g, color.b, u8(110+80*pulse)}
			fillColor = rl.Color{color.r, color.g, color.b, 26}
		} else if order.orderActive > d32.ZERO {
			pulse := 0.55+0.45*math.sin(w.simulationTime*5)
			ringColor = rl.Color{226, 96, 76, u8(90+80*pulse)}
			fillColor = rl.Color{226, 96, 76, 20}
		} else if order.orderCooldown > d32.ZERO {
			ringColor = rl.Color{150, 120, 110, 70}
			fillColor = rl.Color{150, 120, 110, 12}
		}
		if slot == source {
			ringColor = rl.Color{255, 226, 136, 220}
			fillColor = rl.Color{224, 176, 70, 40}
		}
		rl.DrawCircleV(rl.Vector2{sourceX, sourceY}, ringRadius, fillColor)
		rl.DrawCircleLines(i32(sourceX), i32(sourceY), ringRadius, ringColor)
		if slot == source {
			rl.DrawCircleV(rl.Vector2{sourceX, sourceY}, 0.28, rl.Color{255, 226, 136, 230})
		}
	}

	if source >= 0 {
		sourceX, sourceY := OrderBuildingCenter(w, source)
		deltaX := WorldShortestWrappedDelta(centerX-sourceX, worldWidth)
		deltaY := WorldShortestWrappedDelta(centerY-sourceY, worldHeight)
		rl.DrawLineEx(
			rl.Vector2{sourceX, sourceY},
			rl.Vector2{sourceX+deltaX, sourceY+deltaY},
			2/camera.zoom,
			color,
		)
	}
	rl.EndMode2D()

	// Cooldown seconds above recharging sources.
	for slot in 0..<BUILDING_CAPACITY {
		if !w.buildingUsed[slot] || w.buildings.kingdom[slot] != local do continue
		if !BuildingOrderSupports(BuildingKindOf(w.buildings[slot].type), ui.orderKind) do continue
		order, hasOrder := BuildingOrderState(w, slot)
		if !hasOrder || order.orderActive > d32.ZERO || order.orderCooldown <= d32.ZERO do continue

		sourceX, sourceY := OrderBuildingCenter(w, slot)
		if abs(WorldShortestWrappedDelta(sourceX-camera.target.x, worldWidth)) > halfWidth+4 ||
			abs(WorldShortestWrappedDelta(sourceY-camera.target.y, worldHeight)) > halfHeight+4 {
			continue
		}
		_, height := BuildingTileSize(w.buildings[slot].type)
		anchor := rl.GetWorldToScreen2D(
			rl.Vector2{sourceX, sourceY-f32(height)*0.5-0.9},
			camera,
		)
		label := fmt.ctprintf("%ds", int(math.ceil(PositionToF32(order.orderCooldown))))
		labelWidth := rl.MeasureTextEx(UIFont(), label, 12, 1).x
		rl.DrawRectangleRec(
			rl.Rectangle{anchor.x-labelWidth*0.5-4, anchor.y-2, labelWidth+8, 16},
			rl.Color{20, 18, 22, 200},
		)
		UIDrawTextLocalized(
			UIFont(),
			label,
			rl.Vector2{anchor.x-labelWidth*0.5, anchor.y},
			12,
			1,
			UI_COLOR_DIM,
		)
	}
}

UIDrawOrderActiveAreas :: proc(w: ^World, camera: rl.Camera2D) {
	for slot in 0..<BUILDING_CAPACITY {
		if !w.buildingUsed[slot] do continue
		order, isOrder := BuildingOrderState(w, slot)
		if !isOrder do continue
		pending := order.orderPending && order.orderTelegraph > d32.ZERO
		if !pending && order.orderActive <= d32.ZERO do continue
		if !FogTileExplored(
			w,
			PositionTile(order.orderTargetX, int(w.maxX)),
			PositionTile(order.orderTargetY, int(w.maxY)),
		) {
			continue
		}

		sourceX, sourceY := OrderBuildingCenter(w, slot)
		centerX := PositionToF32(order.orderTargetX)
		centerY := PositionToF32(order.orderTargetY)
		deltaX := WorldShortestWrappedDelta(centerX-sourceX, f32(w.maxX))
		deltaY := WorldShortestWrappedDelta(centerY-sourceY, f32(w.maxY))
		radius := PositionToF32(OrderRadius(order.orderKind))
		if radius <= 0 do radius = 2.5
		color := UIOrderColor(order.orderKind)

		rl.BeginMode2D(camera)
		if pending {
			telegraph := max(PositionToF32(OrderTelegraph(order.orderKind)), 0.01)
			progress := 1-clamp(PositionToF32(order.orderTelegraph)/telegraph, 0, 1)
			pulse := 0.5+0.5*math.sin(w.simulationTime*11)
			color.a = 255
			rl.DrawCircleV(
				rl.Vector2{centerX, centerY},
				radius,
				rl.Color{color.r, color.g, color.b, u8(16+24*progress)},
			)
			if progress > 0.02 {
				rl.DrawCircleV(
					rl.Vector2{centerX, centerY},
					radius*progress,
					rl.Color{color.r, color.g, color.b, u8(26+30*progress)},
				)
			}
			rl.DrawCircleLines(
				i32(centerX),
				i32(centerY),
				radius,
				rl.Color{color.r, color.g, color.b, u8(150+90*pulse)},
			)
			for tick in 0..<4 {
				angle := w.simulationTime*1.6+f32(tick)*math.PI*0.5
				rl.DrawLineEx(
					rl.Vector2{
						centerX+math.cos(angle)*radius*0.84,
						centerY+math.sin(angle)*radius*0.84,
					},
					rl.Vector2{
						centerX+math.cos(angle)*radius*0.97,
						centerY+math.sin(angle)*radius*0.97,
					},
					2/camera.zoom,
					color,
				)
			}
			// Munitions streaking in from the source while the strike charges.
			for i in 0..<3 {
				travel := math.mod(w.simulationTime*0.9+f32(i)/3, 1)
				px := sourceX+deltaX*travel
				py := sourceY+deltaY*travel
				rl.DrawCircleV(
					rl.Vector2{px, py},
					0.1+0.05*travel,
					rl.Color{color.r, color.g, color.b, u8(120+120*travel)},
				)
			}
		} else {
			pulse := 0.55+0.45*math.sin(w.simulationTime*5)
			color.a = u8(90+80*pulse)
			rl.DrawCircleV(
				rl.Vector2{centerX, centerY},
				radius,
				rl.Color{color.r, color.g, color.b, 28},
			)
			rl.DrawCircleLines(i32(centerX), i32(centerY), radius, color)
		}
		rl.DrawLineEx(
			rl.Vector2{sourceX, sourceY},
			rl.Vector2{sourceX+deltaX, sourceY+deltaY},
			2/camera.zoom,
			rl.Color{color.r, color.g, color.b, 120},
		)
		rl.EndMode2D()

		if pending {
			anchor := rl.GetWorldToScreen2D(
				rl.Vector2{centerX, centerY-radius-0.65},
				camera,
			)
			label := fmt.ctprintf("%.1fs", PositionToF32(order.orderTelegraph))
			labelWidth := rl.MeasureTextEx(UIFont(), label, 14, 1).x
			box := rl.Rectangle{anchor.x-labelWidth*0.5-6, anchor.y-4, labelWidth+12, 20}
			rl.DrawRectangleRec(box, rl.Color{20, 18, 22, 210})
			rl.DrawRectangleLinesEx(box, 1, rl.Color{color.r, color.g, color.b, 220})
			UIDrawTextLocalized(
				UIFont(),
				label,
				rl.Vector2{anchor.x-labelWidth*0.5, anchor.y-1},
				14,
				1,
				rl.Color{color.r, color.g, color.b, 255},
			)
		}
	}

	for kingdomSlot in 0..<KINGDOM_SLOTS {
		if !w.kingdomUsed[kingdomSlot] do continue
		for townSlot in 0..<TOWN_CAPACITY {
			if !w.kingdoms[kingdomSlot].townUsed[townSlot] do continue
			town := &w.kingdoms[kingdomSlot].towns[townSlot]
			if town.blockadeUntilTick <= WorldCurrentTick(w) do continue
			if !FogTownVisible(w, kingdomSlot, townSlot) do continue
			hall := TownHallSlot(w, kingdomSlot, townSlot)
			if hall < 0 do continue
			width, height := BuildingTileSize(w.buildings[hall].type)
			centerX := f32(w.buildings[hall].x)+f32(width)*0.5
			centerY := f32(w.buildings[hall].y)+f32(height)*0.5
			pulse := 0.6+0.4*math.sin(w.simulationTime*5)
			rl.BeginMode2D(camera)
			rl.DrawCircleV(rl.Vector2{centerX, centerY}, 4.5, rl.Color{226, 72, 64, u8(24+22*pulse)})
			rl.DrawCircleLines(i32(centerX), i32(centerY), 4.5, rl.Color{236, 92, 76, u8(150+60*pulse)})
			rl.EndMode2D()
		}
	}
}

UI_CROWN_CARD_W : f32 : 190
UI_CROWN_CARD_H : f32 : 48
UI_CROWN_GAP : f32 : 8
UI_CROWN_MARGIN : f32 : 22
UI_CROWN_HEADER_H : f32 : 88
UI_CROWN_BRANCH_H : f32 : 26
UI_CROWN_NAME_SIZE : f32 : 15
UI_CROWN_COST_SIZE : f32 : 15
UI_CROWN_ICON_SIZE : f32 : 28
UI_CROWN_BRANCH_ORDER := [5]CrownBranch{
	.Seafaring,
	.Provisioning,
	.Industry,
	.Statecraft,
	.Warfare,
}

UICrownPanelRect :: proc() -> rl.Rectangle {
	width := f32(len(UI_CROWN_BRANCH_ORDER))*UI_CROWN_CARD_W+
		f32(len(UI_CROWN_BRANCH_ORDER)-1)*UI_CROWN_GAP+2*UI_CROWN_MARGIN
	height := UI_CROWN_HEADER_H+5*UI_CROWN_CARD_H+4*UI_CROWN_GAP+UI_CROWN_MARGIN
	return rl.Rectangle{
		(f32(rl.GetScreenWidth())-width)*0.5,
		(f32(rl.GetScreenHeight())-height)*0.5,
		width,
		height,
	}
}

UICrownCardRect :: proc(panel: rl.Rectangle, branchIndex, tierIndex: int) -> rl.Rectangle {
	return rl.Rectangle{
		panel.x+UI_CROWN_MARGIN+f32(branchIndex)*(UI_CROWN_CARD_W+UI_CROWN_GAP),
		panel.y+UI_CROWN_HEADER_H+f32(tierIndex)*(UI_CROWN_CARD_H+UI_CROWN_GAP),
		UI_CROWN_CARD_W,
		UI_CROWN_CARD_H,
	}
}

UICrownCloseWidth :: proc() -> f32 {
	return max(72, rl.MeasureTextEx(UIFont(), Loc("CLOSE"), UI_TEXT_SIZE, 1).x+20)
}

UICrownSurveyWidth :: proc() -> f32 {
	buttonWidth := max(UIButtonLabelWidth("SURVEY ON"), UIButtonLabelWidth("SURVEY OFF"))
	return max(150, buttonWidth+20)
}

UICrownCloseRect :: proc(panel: rl.Rectangle) -> rl.Rectangle {
	width := UICrownCloseWidth()
	return rl.Rectangle{panel.x+panel.width-UI_PAD-width, panel.y+14, width, 28}
}

UICrownSurveyRect :: proc(panel: rl.Rectangle) -> rl.Rectangle {
	close := UICrownCloseRect(panel)
	width := UICrownSurveyWidth()
	return rl.Rectangle{close.x-8-width, panel.y+14, width, 28}
}

UICrownUpdate :: proc(w: ^World, ui: ^UIState, mouse: rl.Vector2) {
	panel := UICrownPanelRect()
	if rl.CheckCollisionPointRec(mouse, UICrownCloseRect(panel)) && InputMousePressed(.LEFT) {
		ui.panel = .None
		return
	}
	local := WorldLocalKingdom(w)
	if local >= 0 && KingdomHasTech(w, local, .Surveyors) &&
		rl.CheckCollisionPointRec(mouse, UICrownSurveyRect(panel)) &&
		InputMousePressed(.LEFT) {
		ui.survey = !ui.survey
		ui.panel = .None
		return
	}
	if !rl.CheckCollisionPointRec(mouse, panel) do return
	if !InputMousePressed(.LEFT) do return

	if local < 0 do return
	for branch, branchIndex in UI_CROWN_BRANCH_ORDER {
		for tech, tierIndex in CROWN_BRANCH_TECHS[branch] {
			if !rl.CheckCollisionPointRec(mouse, UICrownCardRect(panel, branchIndex, tierIndex)) do continue
			if KingdomCanUnlockTech(w, local, tech) do KingdomUnlockTech(w, local, tech)
			return
		}
	}
}

UIDrawTexture :: proc(texture: rl.Texture2D, rect: rl.Rectangle, tint: rl.Color) {
	if texture.id == 0 do return
	source := rl.Rectangle{0, 0, f32(texture.width), f32(texture.height)}
	rl.DrawTexturePro(texture, source, rect, rl.Vector2{0, 0}, 0, tint)
}

UIDrawCrownPanel :: proc(w: ^World, renderer: ^WorldRenderer, ui: ^UIState) {
	local := WorldLocalKingdom(w)
	if local < 0 do return
	panel := UICrownPanelRect()
	insight := KingdomInsight(w, local)

	rl.DrawRectangleRec(
		rl.Rectangle{0, 0, f32(rl.GetScreenWidth()), f32(rl.GetScreenHeight())},
		rl.Color{0, 0, 0, 170},
	)
	rl.DrawRectangleRec(
		rl.Rectangle{panel.x+6, panel.y+8, panel.width, panel.height},
		rl.Color{0, 0, 0, 90},
	)
	rl.DrawRectangleRec(panel, UI_COLOR_BG)
	rl.DrawRectangleRec(
		rl.Rectangle{panel.x+2, panel.y+2, panel.width-4, UI_CROWN_HEADER_H-10},
		UI_COLOR_HEADER,
	)
	rl.DrawRectangleLinesEx(panel, 2, UI_COLOR_BORDER)
	rl.DrawRectangleLinesEx(
		rl.Rectangle{panel.x+3, panel.y+3, panel.width-6, panel.height-6},
		1,
		UI_COLOR_BORDER_INNER,
	)
	rl.DrawLineEx(
		rl.Vector2{panel.x+3, panel.y+UI_CROWN_HEADER_H-8},
		rl.Vector2{panel.x+panel.width-3, panel.y+UI_CROWN_HEADER_H-8},
		1,
		UI_COLOR_DIVIDER,
	)

	iconX := panel.x+UI_CROWN_MARGIN
	iconY := panel.y+12
	UIDrawTexture(
		renderer.sprites.crownIcon,
		rl.Rectangle{iconX, iconY, UI_CROWN_ICON_SIZE, UI_CROWN_ICON_SIZE},
		rl.WHITE,
	)
	titleX := iconX+UI_CROWN_ICON_SIZE+12
	closeRect := UICrownCloseRect(panel)
	hasSurvey := KingdomHasTech(w, local, .Surveyors)
	surveyRect := UICrownSurveyRect(panel)
	buttonsLeft := hasSurvey ? surveyRect.x : closeRect.x
	insightLabel := Loc("INSIGHT")
	insightLabelWidth := rl.MeasureTextEx(UIFont(), insightLabel, 13, 1).x
	insightText := fmt.ctprintf("%d", insight)
	insightCountWidth := rl.MeasureTextEx(UIFont(), insightText, 17, 1).x
	insightWidth := max(118, 28+insightLabelWidth+12+insightCountWidth+10)
	titleText := Loc("CROWN TECHNOLOGY")
	titleSize := UI_TITLE_SIZE
	titleAvailable := buttonsLeft-18-insightWidth-18-titleX
	titleWidth := rl.MeasureTextEx(UITitleFont(), titleText, titleSize, 1).x
	if titleAvailable > 0 && titleWidth > titleAvailable && titleWidth > 0 {
		titleSize = max(16, titleSize*titleAvailable/titleWidth)
		titleWidth = rl.MeasureTextEx(UITitleFont(), titleText, titleSize, 1).x
	}
	UIDrawTextEx(UITitleFont(), titleText, rl.Vector2{titleX, panel.y+10}, titleSize, 1, UI_COLOR_GOLD)
	insightRect := rl.Rectangle{titleX+titleWidth+18, panel.y+14, insightWidth, 28}
	rl.DrawRectangleRec(insightRect, UI_COLOR_BG)
	rl.DrawRectangleLinesEx(insightRect, 1, UI_COLOR_BORDER_INNER)
	UIDrawTexture(
		renderer.sprites.crownIcon,
		rl.Rectangle{insightRect.x+8, insightRect.y+6, 16, 16},
		rl.WHITE,
	)
	UIDrawTextEx(UIFont(), insightLabel, rl.Vector2{insightRect.x+28, insightRect.y+8}, 13, 1, UI_COLOR_DIM)
	UIDrawTextEx(
		UIFont(),
		insightText,
		rl.Vector2{insightRect.x+insightRect.width-10-insightCountWidth, insightRect.y+5},
		17,
		1,
		UI_COLOR_GOLD,
	)

	UIButton(closeRect, "CLOSE", true)
	if hasSurvey {
		UIButton(surveyRect, ui.survey ? "SURVEY ON" : "SURVEY OFF", true)
	}

	mouse := InputMousePosition()
	hoveredTech: CrownTech
	tooltipActive := false
	for branch, branchIndex in UI_CROWN_BRANCH_ORDER {
		branchRect := rl.Rectangle{
			panel.x+UI_CROWN_MARGIN+f32(branchIndex)*(UI_CROWN_CARD_W+UI_CROWN_GAP),
			panel.y+UI_CROWN_HEADER_H-UI_CROWN_BRANCH_H-12,
			UI_CROWN_CARD_W,
			UI_CROWN_BRANCH_H,
		}
		researchedCount := 0
		for tech in CROWN_BRANCH_TECHS[branch] {
			if KingdomHasTech(w, local, tech) do researchedCount += 1
		}
		branchTotal := len(CROWN_BRANCH_TECHS[branch])
		when DEMO {
			branchTotal = min(branchTotal, DEMO_MAX_CROWN_TECH_TIER)
		}
		branchComplete := researchedCount == branchTotal

		rl.DrawRectangleRec(branchRect, UI_COLOR_BUTTON)
		rl.DrawRectangleLinesEx(branchRect, 1, UI_COLOR_DIVIDER)
		if branchComplete {
			rl.DrawRectangleRec(
				rl.Rectangle{branchRect.x, branchRect.y+branchRect.height-2, branchRect.width, 2},
				UI_COLOR_GOLD,
			)
		}
		progressText := fmt.ctprintf("%d/%d", researchedCount, branchTotal)
		progressWidth := rl.MeasureTextEx(UIFont(), progressText, 13, 1).x
		branchName := Loc(CrownBranchName(branch))
		branchNameSize: f32 = 15
		branchNameSpace := branchRect.width-10-10-progressWidth-8
		branchNameWidth := rl.MeasureTextEx(UITitleFont(), branchName, branchNameSize, 1).x
		if branchNameSpace > 0 && branchNameWidth > branchNameSpace && branchNameWidth > 0 {
			branchNameSize = max(10, branchNameSize*branchNameSpace/branchNameWidth)
		}
		UIDrawTextEx(
			UITitleFont(),
			branchName,
			rl.Vector2{branchRect.x+10, branchRect.y+4},
			branchNameSize,
			1,
			UI_COLOR_GOLD,
		)
		UIDrawTextLocalized(
			UIFont(),
			progressText,
			rl.Vector2{branchRect.x+branchRect.width-10-progressWidth, branchRect.y+6},
			13,
			1,
			branchComplete ? UI_COLOR_GOLD : UI_COLOR_DIM,
		)

		for tierIndex in 0..<(len(CROWN_BRANCH_TECHS[branch])-1) {
			from := UICrownCardRect(panel, branchIndex, tierIndex)
			to := UICrownCardRect(panel, branchIndex, tierIndex+1)
			connectorColor := UI_COLOR_DIVIDER
			if KingdomHasTech(w, local, CROWN_BRANCH_TECHS[branch][tierIndex]) {
				connectorColor = UI_COLOR_GOLD
			}
			rl.DrawLineEx(
				rl.Vector2{from.x+24, from.y+from.height},
				rl.Vector2{from.x+24, to.y},
				2,
				connectorColor,
			)
		}

		for tech, tierIndex in CROWN_BRANCH_TECHS[branch] {
			rect := UICrownCardRect(panel, branchIndex, tierIndex)
			researched := KingdomHasTech(w, local, tech)
			demoLocked := !CrownTechAllowed(tech)
			prerequisiteMet := true
			if previous, hasPrevious := CrownTechPrevious(tech); hasPrevious {
				prerequisiteMet = KingdomHasTech(w, local, previous)
			}
			cost := CrownTechCost(tech)
			affordable := insight >= cost
			available := !researched && prerequisiteMet && affordable && !demoLocked
			hovered := rl.CheckCollisionPointRec(mouse, rect)

			background := UI_COLOR_BUTTON
			border := UI_COLOR_BORDER_INNER
			nameColor := UI_COLOR_TEXT
			iconTint := rl.WHITE
			costColor := UI_COLOR_GOLD
			if researched {
				background = rl.Color{62, 52, 28, 255}
				border = UI_COLOR_GOLD
				nameColor = UI_COLOR_GOLD
			} else if demoLocked {
				background = UI_COLOR_BUTTON_OFF
				nameColor = UI_COLOR_DISABLED_TEXT
				iconTint = rl.Color{70, 70, 78, 255}
				costColor = UI_COLOR_DISABLED_TEXT
			} else if !prerequisiteMet {
				background = UI_COLOR_BUTTON_OFF
				nameColor = UI_COLOR_DISABLED_TEXT
				iconTint = rl.Color{70, 70, 78, 255}
				costColor = UI_COLOR_DISABLED_TEXT
			} else if !affordable {
				iconTint = rl.Color{128, 128, 136, 255}
				costColor = UI_COLOR_BAD
			}
			if hovered && available {
				background = UI_COLOR_BUTTON_HOVER
				border = UI_COLOR_GOOD
			}
			rl.DrawRectangleRec(rect, background)
			rl.DrawRectangleLinesEx(rect, (hovered && available) || researched ? 2 : 1, border)
			if researched {
				rl.DrawRectangleRec(
					rl.Rectangle{rect.x+2, rect.y+2, 3, rect.height-4},
					UI_COLOR_GOLD,
				)
			}

			UIDrawTexture(
				renderer.sprites.techIcon[tech],
				rl.Rectangle{rect.x+10, rect.y+10, UI_CROWN_ICON_SIZE, UI_CROWN_ICON_SIZE},
				iconTint,
			)

			name := Loc(CrownTechName(tech))
			nameSize := UI_CROWN_NAME_SIZE
			nameSpace := rect.width-52
			nameWidth := rl.MeasureTextEx(UIFont(), name, nameSize, 1).x
			if nameWidth > nameSpace {
				nameSize = max(11, nameSize*nameSpace/nameWidth)
			}
			UIDrawTextEx(
				UIFont(),
				name,
				rl.Vector2{rect.x+46, rect.y+7},
				nameSize,
				1,
				nameColor,
			)

			if researched {
				checkX := rect.x+46
				checkY := rect.y+34
				rl.DrawLineEx(
					rl.Vector2{checkX, checkY},
					rl.Vector2{checkX+5, checkY+6},
					2,
					UI_COLOR_GOLD,
				)
				rl.DrawLineEx(
					rl.Vector2{checkX+5, checkY+6},
					rl.Vector2{checkX+16, checkY-6},
					2,
					UI_COLOR_GOLD,
				)
			} else if demoLocked {
				UIDrawTextLocalized(
					UIFont(),
					"FULL GAME",
					rl.Vector2{rect.x+46, rect.y+28},
					11,
					1,
					UI_COLOR_DISABLED_TEXT,
				)
			} else {
				UIDrawTexture(
					renderer.sprites.crownIcon,
					rl.Rectangle{rect.x+46, rect.y+27, 14, 14},
					prerequisiteMet ? rl.WHITE : iconTint,
				)
				UIDrawTextLocalized(
					UIFont(),
					fmt.ctprintf("%d", cost),
					rl.Vector2{rect.x+64, rect.y+25},
					UI_CROWN_COST_SIZE,
					1,
					costColor,
				)
			}

			if hovered {
				hoveredTech = tech
				tooltipActive = true
			}
		}
	}

	if tooltipActive do UIDrawCrownTooltip(renderer, hoveredTech, mouse)
}

UIDrawCrownTooltip :: proc(renderer: ^WorldRenderer, tech: CrownTech, mouse: rl.Vector2) {
	name := Loc(CrownTechName(tech))
	description := Loc(CrownTechDescription(tech))
	nameWidth := rl.MeasureTextEx(UIFont(), name, UI_CROWN_NAME_SIZE, 1).x
	tooltipWidth := clamp(max(nameWidth+52+86, 360), 280, 520)
	nameSpace := tooltipWidth-52-86
	nameSize := UI_CROWN_NAME_SIZE
	if nameWidth > nameSpace do nameSize = max(11, nameSize*nameSpace/nameWidth)
	desc := UIFitWrappedText(description, tooltipWidth-24, UI_DESC_MAX_LINES, 15, 10)
	note: cstring = nil
	if !CrownTechAllowed(tech) do note = "Available in the full game."
	noteHeight: f32 = 0
	if note != nil do noteHeight = 20
	tooltipHeight := 48+desc.height+10+noteHeight
	tooltipX := clamp(mouse.x+18, UI_MARGIN, f32(rl.GetScreenWidth())-tooltipWidth-UI_MARGIN)
	tooltipY := clamp(mouse.y+18, UI_MARGIN, f32(rl.GetScreenHeight())-tooltipHeight-UI_MARGIN)
	tooltip := rl.Rectangle{tooltipX, tooltipY, tooltipWidth, tooltipHeight}
	rl.DrawRectangleRec(tooltip, UI_COLOR_BG)
	rl.DrawRectangleLinesEx(tooltip, 2, UI_COLOR_BORDER)
	UIDrawTexture(
		renderer.sprites.techIcon[tech],
		rl.Rectangle{tooltip.x+12, tooltip.y+10, UI_CROWN_ICON_SIZE, UI_CROWN_ICON_SIZE},
		rl.WHITE,
	)
	UIDrawTextLocalized(
		UIFont(),
		name,
		rl.Vector2{tooltip.x+52, tooltip.y+10},
		nameSize,
		1,
		UI_COLOR_GOLD,
	)

	costText := fmt.ctprintf("%d", CrownTechCost(tech))
	costWidth := rl.MeasureTextEx(UIFont(), costText, 16, 1).x
	costX := tooltip.x+tooltip.width-12-costWidth
	UIDrawTextLocalized(
		UIFont(),
		costText,
		rl.Vector2{costX, tooltip.y+11},
		16,
		1,
		UI_COLOR_GOLD,
	)
	UIDrawTexture(
		renderer.sprites.crownIcon,
		rl.Rectangle{costX-18, tooltip.y+12, 14, 14},
		rl.WHITE,
	)

	UIDrawWrappedText(description, desc, tooltip.x+12, tooltip.y+48, UI_COLOR_TEXT)
	if note != nil {
		UIDrawTextLocalized(
			UISmallFont(),
			note,
			rl.Vector2{tooltip.x+12, tooltip.y+48+desc.height+4},
			13,
			1,
			UI_COLOR_DIM,
		)
	}
}

UIDrawSurveyOverlay :: proc(w: ^World, camera: rl.Camera2D, ui: ^UIState) {
	if !ui.survey do return
	local := WorldLocalKingdom(w)
	if local < 0 || !KingdomHasTech(w, local, .Surveyors) do return

	halfWidth := f32(rl.GetScreenWidth())/(2*camera.zoom)
	halfHeight := f32(rl.GetScreenHeight())/(2*camera.zoom)
	minX := max(0, int(camera.target.x-halfWidth)-1)
	maxX := min(int(w.maxX)-1, int(camera.target.x+halfWidth)+1)
	minY := max(0, int(camera.target.y-halfHeight)-1)
	maxY := min(int(w.maxY)-1, int(camera.target.y+halfHeight)+1)

	rl.BeginMode2D(camera)
	for x in minX..=maxX {
		for y in minY..=maxY {
			if !FogTileExplored(w, x, y) do continue
			color := rl.Color{0, 0, 0, 0}
			switch w.ground[x][y].type {
			case .Ocean, .Lake, .River:
				color = rl.Color{74, 142, 190, 54}
			case .Ice:
				color = rl.Color{198, 228, 244, 50}
			case .Marsh:
				color = rl.Color{88, 152, 132, 52}
			case .Plains:
				color = rl.Color{112, 206, 112, 58}
			case .Grassland:
				color = rl.Color{154, 188, 104, 44}
			case .Steppe:
				color = rl.Color{188, 190, 110, 46}
			case .Forest:
				color = rl.Color{78, 148, 84, 50}
			case .Taiga:
				color = rl.Color{64, 122, 92, 52}
			case .Hill:
				color = rl.Color{170, 156, 116, 44}
			case .Mountain:
				color = rl.Color{142, 142, 148, 52}
			case .Desert:
				color = rl.Color{220, 182, 108, 46}
			case .Tundra:
				color = rl.Color{176, 190, 184, 46}
			case .Ash:
				color = rl.Color{124, 108, 100, 48}
			case .Lava:
				color = rl.Color{226, 92, 58, 64}
			case .Sand:
				color = rl.Color{224, 204, 148, 38}
			}
			if color.a == 0 do continue
			rl.DrawRectangleRec(rl.Rectangle{f32(x), f32(y), 1, 1}, color)
		}
	}
	rl.EndMode2D()
}

UIDrawBuildButton :: proc(w: ^World, ui: ^UIState) {
	if WorldLocalKingdom(w) < 0 do return
	if !UIBuildButtonVisible(w, ui) do return
	active := ui.command == .Build || ui.command == .Place
	UIDrawCommandIcon(UIBuildButtonRect(), .Build, UIBuildButtonEnabled(w, ui), active)
}

UIDrawBuildPalette :: proc(w: ^World, renderer: ^WorldRenderer, ui: ^UIState) {
	if ui.command != .Build do return
	rects, kinds, count := UIBuildPaletteRects(w, ui.buildKingdom, ui.buildTown)
	if count == 0 do return

	mouse := InputMousePosition()
	for index in 0..<count {
		rect := rects[index]
		kind := kinds[index]
		hovered := rl.CheckCollisionPointRec(mouse, rect)
		background := UI_COLOR_BUTTON
		if hovered do background = UI_COLOR_BUTTON_HOVER
		rl.DrawRectangleRec(rect, background)
		rl.DrawRectangleLinesEx(rect, 1, hovered ? UI_COLOR_BUILD : UI_COLOR_BORDER_INNER)

		texture := renderer.sprites.building[FactionSpriteIndex(ui.buildKingdom)][kind]
		if texture.id != 0 {
			source := rl.Rectangle{0, 0, f32(texture.width), f32(texture.height)}
			rl.DrawTexturePro(texture, source, rl.Rectangle{rect.x+8, rect.y+12, 30, 30}, rl.Vector2{0, 0}, 0, rl.WHITE)
		}
		UIText(UIBuildingName(kind), rect.x+44, rect.y+8, UI_COLOR_TEXT)
	}
}

UIDrawBuildPreview :: proc(w: ^World, renderer: ^WorldRenderer, camera: rl.Camera2D, ui: ^UIState) {
	if ui.command != .Place do return
	tileX, tileY, ok := UITileAtMouse(w, camera, InputMousePosition())
	if !ok do return

	kingdom := ui.buildKingdom
	town := ui.buildTown

	width, height := BuildingTileSize(BuildingTypeFromKind(ui.buildKind))
	valid := TownCombatConstructionFailure(w, kingdom, town, ui.buildKind, tileX, tileY) == .None
	color := rl.Color{110, 218, 128, 220}
	if !valid do color = rl.Color{228, 92, 82, 220}

	rl.BeginMode2D(camera)
	rect := rl.Rectangle{f32(tileX), f32(tileY), f32(width), f32(height)}
	rl.DrawRectangleRec(rect, rl.Color{color[0], color[1], color[2], 48})
	rl.DrawRectangleLinesEx(rect, 2/camera.zoom, color)

	texture := renderer.sprites.building[FactionSpriteIndex(kingdom)][ui.buildKind]
	if texture.id != 0 {
		source := rl.Rectangle{0, 0, f32(texture.width), f32(texture.height)}
		alpha := valid ? u8(150) : u8(80)
		rl.DrawTexturePro(texture, source, rect, rl.Vector2{0, 0}, 0, rl.Color{255, 255, 255, alpha})
	}
	rl.EndMode2D()
}

UIDrawFoundPreview :: proc(w: ^World, renderer: ^WorldRenderer, camera: rl.Camera2D, ui: ^UIState) {
	if ui.command != .Found do return
	kingdom, town := UISelectionTown(w, ui.selection)
	if !WorldTownExists(w, kingdom, town) do return

	tileX, tileY, ok := UITileAtMouse(w, camera, InputMousePosition())
	if !ok do return
	width, height := BuildingTileSize(TownHall{})
	valid := TownFoundingFailure(w, kingdom, town, tileX, tileY) == .None
	color := rl.Color{110, 218, 128, 220}
	if !valid do color = rl.Color{228, 92, 82, 220}

	rl.BeginMode2D(camera)
	rect := rl.Rectangle{f32(tileX), f32(tileY), f32(width), f32(height)}
	rl.DrawRectangleRec(rect, rl.Color{color[0], color[1], color[2], 48})
	rl.DrawRectangleLinesEx(rect, 2/camera.zoom, color)

	texture := renderer.sprites.building[FactionSpriteIndex(kingdom)][.TownHall]
	if texture.id != 0 {
		source := rl.Rectangle{0, 0, f32(texture.width), f32(texture.height)}
		alpha := valid ? u8(150) : u8(80)
		rl.DrawTexturePro(texture, source, rect, rl.Vector2{0, 0}, 0, rl.Color{255, 255, 255, alpha})
	}
	rl.EndMode2D()
}

UIDrawMilestone :: proc(w: ^World, renderer: ^WorldRenderer, kingdom, town: int) {
	if !WorldTownExists(w, kingdom, town) do return
	t := &w.kingdoms[kingdom].towns[town]

	rl.DrawRectangleRec(
		rl.Rectangle{0, 0, f32(rl.GetScreenWidth()), f32(rl.GetScreenHeight())},
		rl.Color{0, 0, 0, 150},
	)

	modal := UIMilestoneRect()
	rl.DrawRectangleRec(modal, UI_COLOR_BG)
	rl.DrawRectangleLinesEx(modal, 2, UI_COLOR_BORDER)
	rl.DrawRectangleLinesEx(
		rl.Rectangle{modal.x+3, modal.y+3, modal.width-6, modal.height-6},
		1,
		UI_COLOR_BORDER_INNER,
	)

	head := rl.Rectangle{modal.x+3, modal.y+3, modal.width-6, 72}
	rl.DrawRectangleRec(head, UI_COLOR_HEADER)
	rl.DrawRectangleRec(rl.Rectangle{modal.x+3, modal.y+3, 4, 72}, FactionColor(w, kingdom))
	rl.DrawRectangleRec(
		rl.Rectangle{modal.x+3, modal.y+74, modal.width-6, 1},
		UI_COLOR_BORDER_INNER,
	)

	UITitle("Town Milestone", modal.x+UI_PAD, modal.y+10, UI_COLOR_GOLD)
	subtitleText := Loc(fmt.ctprintf(
		"%s  -  %s  -  %d citizens  -  reward %d of %d",
		NameKingdomCString(w, kingdom),
		NameTownCString(w, kingdom, town),
		t.citizens,
		t.milestonesChosen+1,
		TOWN_MILESTONE_LIMIT,
	))
	insightText := Loc(fmt.ctprintf("Crown Insight: %d", KingdomInsight(w, kingdom)))
	metaSize := UI_TEXT_SIZE
	metaAvailable := modal.width-2*UI_PAD-12
	subtitleWidth := rl.MeasureTextEx(UIFont(), subtitleText, metaSize, 1).x
	insightWidth := rl.MeasureTextEx(UIFont(), insightText, metaSize, 1).x
	if subtitleWidth+insightWidth > metaAvailable && subtitleWidth+insightWidth > 0 {
		metaSize = max(12, UI_TEXT_SIZE*metaAvailable/(subtitleWidth+insightWidth))
		subtitleWidth = rl.MeasureTextEx(UIFont(), subtitleText, metaSize, 1).x
		insightWidth = rl.MeasureTextEx(UIFont(), insightText, metaSize, 1).x
	}
	UIDrawTextEx(UIFont(), subtitleText, rl.Vector2{modal.x+UI_PAD, modal.y+46}, metaSize, 1, UI_COLOR_DIM)
	UIDrawTextEx(
		UIFont(),
		insightText,
		rl.Vector2{modal.x+modal.width-UI_PAD-insightWidth, modal.y+46},
		metaSize,
		1,
		UI_COLOR_GOLD,
	)

	mouse := InputMousePosition()

	sharedUnits, sharedUnlocks, hasShared := UIMilestoneSharedRewards(w, kingdom, town)
	if hasShared {
		band := rl.Rectangle{
			modal.x+UI_PAD,
			modal.y+82,
			modal.width-2*UI_PAD,
			UI_MILESTONE_SHARED_H-8,
		}
		rl.DrawRectangleRec(band, UI_COLOR_BUTTON_OFF)
		rl.DrawRectangleLinesEx(band, 1, UI_COLOR_BORDER_INNER)

		title: cstring = "Both paths"
		titleWidth := UIHudTextWidth(title)
		UIText(title, modal.x+(modal.width-titleWidth)*0.5, band.y+5, UI_COLOR_GOLD)

		available := band.width-16
		itemSize: f32 = UI_TEXT_SIZE
		totalWidth: f32 = 0
		for pass in 0..<2 {
			totalWidth = 0
			for kind in UnitKind {
				if !(kind in sharedUnits) do continue
				if totalWidth > 0 do totalWidth += 16
				totalWidth += 24+8+UITextWidthLocalized(UIUnitName(kind), itemSize, 1)
			}
			for kind in BuildingKind {
				if !(kind in sharedUnlocks) do continue
				if totalWidth > 0 do totalWidth += 16
				totalWidth += 24+8+UITextWidthLocalized(UIBuildingName(kind), itemSize, 1)
			}
			if pass == 0 && totalWidth > available && totalWidth > 0 {
				itemSize = max(10, itemSize*available/totalWidth)
			}
		}

		itemX := modal.x+(modal.width-totalWidth)*0.5
		itemY := band.y+28
		for kind in UnitKind {
			if !(kind in sharedUnits) do continue
			texture := renderer.sprites.unit[FactionSpriteIndex(kingdom)][kind]
			if texture.id != 0 {
				source := rl.Rectangle{0, 0, f32(texture.width), f32(texture.height)}
				rl.DrawTexturePro(texture, source, rl.Rectangle{itemX, itemY, 24, 24}, rl.Vector2{0, 0}, 0, rl.WHITE)
			}
			UIDrawTextEx(UIFont(), Loc(UIUnitName(kind)), rl.Vector2{itemX+32, itemY+2}, itemSize, 1, UI_COLOR_TEXT)
			itemX += 24+8+UITextWidthLocalized(UIUnitName(kind), itemSize, 1)+16
		}
		for kind in BuildingKind {
			if !(kind in sharedUnlocks) do continue
			texture := renderer.sprites.building[FactionSpriteIndex(kingdom)][kind]
			if texture.id != 0 {
				source := rl.Rectangle{0, 0, f32(texture.width), f32(texture.height)}
				rl.DrawTexturePro(texture, source, rl.Rectangle{itemX, itemY, 24, 24}, rl.Vector2{0, 0}, 0, rl.WHITE)
			}
			UIDrawTextEx(UIFont(), Loc(UIBuildingName(kind)), rl.Vector2{itemX+32, itemY+2}, itemSize, 1, UI_COLOR_TEXT)
			itemX += 24+8+UITextWidthLocalized(UIBuildingName(kind), itemSize, 1)+16
		}
	}

	cards := UIMilestoneCardRects(w, kingdom, town, modal)
	for card, optionIndex in cards {
		hovered := rl.CheckCollisionPointRec(mouse, card)
		background := hovered ? UI_COLOR_BUTTON_HOVER : UI_COLOR_BUTTON
		rl.DrawRectangleRec(card, background)
		rl.DrawRectangleLinesEx(card, 1, hovered ? UI_COLOR_GOLD : UI_COLOR_BORDER_INNER)

		option, ok := TownMilestoneOption(w, kingdom, town, optionIndex)
		if !ok do continue

		texture := renderer.sprites.pathIcon[option.path]
		if texture.id != 0 {
			source := rl.Rectangle{0, 0, f32(texture.width), f32(texture.height)}
			rl.DrawTexturePro(
				texture,
				source,
				rl.Rectangle{card.x+UI_PAD, card.y+8, 32, 32},
				rl.Vector2{0, 0},
				0,
				rl.WHITE,
			)
		}
		UITextFitLeft(
			UITitleFont(),
			UITownPathName(option.path),
			card.x+UI_PAD+40,
			card.y+8,
			card.width-2*UI_PAD-40,
			UI_TITLE_SIZE,
			12,
			UI_COLOR_GOLD,
		)
		row := 0
		for kind in UnitKind {
			if !(kind in option.units) || (kind in sharedUnits) do continue
			rowY := card.y+42+f32(row)*28
			texture := renderer.sprites.unit[FactionSpriteIndex(kingdom)][kind]
			if texture.id != 0 {
				icon := rl.Rectangle{card.x+UI_PAD, rowY+2, 24, 24}
				source := rl.Rectangle{0, 0, f32(texture.width), f32(texture.height)}
				rl.DrawTexturePro(texture, source, icon, rl.Vector2{0, 0}, 0, rl.WHITE)
			}
			UITextFitLeft(
				UIFont(),
				UIUnitName(kind),
				card.x+UI_PAD+32,
				rowY+2,
				card.width-2*UI_PAD-32,
				UI_TEXT_SIZE,
				11,
				UI_COLOR_TEXT,
			)
			row += 1
		}
		for kind in BuildingKind {
			if !(kind in option.unlocks) || (kind in sharedUnlocks) do continue
			rowY := card.y+42+f32(row)*28
			texture := renderer.sprites.building[FactionSpriteIndex(kingdom)][kind]
			if texture.id != 0 {
				icon := rl.Rectangle{card.x+UI_PAD, rowY+2, 24, 24}
				source := rl.Rectangle{0, 0, f32(texture.width), f32(texture.height)}
				rl.DrawTexturePro(texture, source, icon, rl.Vector2{0, 0}, 0, rl.WHITE)
			}
			UITextFitLeft(
				UIFont(),
				UIBuildingName(kind),
				card.x+UI_PAD+32,
				rowY+2,
				card.width-2*UI_PAD-32,
				UI_TEXT_SIZE,
				11,
				UI_COLOR_TEXT,
			)
			row += 1
		}
		UITextFitLeft(
			UIFont(),
			"Click to choose",
			card.x+UI_PAD,
			card.y+card.height-26,
			card.width-2*UI_PAD,
			UI_TEXT_SIZE,
			11,
			UI_COLOR_DIM,
		)
	}
}

UIButton :: proc(rect: rl.Rectangle, label: cstring, enabled: bool) {
	hovered := enabled && rl.CheckCollisionPointRec(InputMousePosition(), rect)
	background := UI_COLOR_BUTTON
	if !enabled {
		background = UI_COLOR_BUTTON_OFF
	} else if hovered {
		background = UI_COLOR_BUTTON_HOVER
	}
	rl.DrawRectangleRec(rect, background)
	rl.DrawRectangleLinesEx(rect, 1, UI_COLOR_BORDER_INNER)

	color := UI_COLOR_TEXT
	if !enabled do color = UI_COLOR_DISABLED_TEXT
	localized := Loc(label)
	size := UI_TEXT_SIZE
	width := rl.MeasureTextEx(UIFont(), localized, size, 1).x
	maxWidth := rect.width-8
	if maxWidth > 0 && width > maxWidth && width > 0 {
		size = max(11, size*maxWidth/width)
		width = rl.MeasureTextEx(UIFont(), localized, size, 1).x
	}
	UIDrawTextEx(
		UIFont(),
		localized,
		rl.Vector2{rect.x+(rect.width-width)*0.5, rect.y+(rect.height-size)*0.5+1},
		size,
		1,
		color,
	)
}

// --- kingdom HUD, town list, diplomacy, alerts -----------------------------

UI_HUD_PAD :: 12
UI_HUD_GAP :: 20
UI_HUD_BUTTON_H :: 28
UI_HUD_BUTTON_PAD :: 14
UI_HUD_AVATAR_SIZE :: 42
UI_HUD_AVATAR_GAP :: 6
UI_SIDE_PANEL_W :: 420
UI_SIDE_ROW_H :: 30
UI_SIDE_HEADER_H :: 36
UI_SIDE_MAX_TOWN_ROWS :: 10
UI_DIPLO_ROW_H :: 48
UI_ALERT_PAD :: f32(8)
UI_ALERT_ICON :: f32(36)
UI_ALERT_GAP :: f32(6)
UI_ALERT_ROW_H :: UI_ALERT_ICON+UI_ALERT_GAP
UI_ALERT_W :: UI_ALERT_ICON+UI_ALERT_PAD*2
UI_ALERT_MAX_ROWS :: 6

UIHudTextWidth :: proc(text: cstring) -> f32 {
	return rl.MeasureTextEx(UIFont(), Loc(text), UI_TEXT_SIZE, 1).x
}

UISeasonName :: proc(season: Season) -> cstring {
	switch season {
	case .Spring:
		return "Spring"
	case .Summer:
		return "Summer"
	case .Autumn:
		return "Autumn"
	case .Winter:
		return "Winter"
	}
	unreachable()
}


UI_ENVIRONMENT_BANNER_W : f32 : 380
UI_ENVIRONMENT_BANNER_H : f32 : 58

UIEnvironmentBannerTitle :: proc(w: ^World) -> cstring {
	e := &w.environment
	return fmt.ctprintf(
		"%s  -  %s",
		EnvironmentEventName(e.kind),
		EnvironmentSeverityName(e.severity),
	)
}

UIEnvironmentBannerSubtitle :: proc(w: ^World) -> cstring {
	e := &w.environment
	target: cstring = "Unknown"
	if WorldTownExists(w, e.kingdom, e.town) {
		target = NameTownCString(w, e.kingdom, e.town)
	}
	remaining := PositionToF32(e.remaining)
	if e.phase == .Telegraph do return fmt.ctprintf("%s  -  impact in %.1fs", target, remaining)
	return fmt.ctprintf("%s  -  active %.0fs", target, remaining)
}

UIEnvironmentBannerRect :: proc(w: ^World) -> rl.Rectangle {
	if w.environment.phase == .None || !EnvironmentEventRevealed(w) do return {}
	hud := UIHudRect(w)
	title := UIEnvironmentBannerTitle(w)
	subtitle := UIEnvironmentBannerSubtitle(w)
	contentWidth := max(
		UITextWidthLocalized(title, UI_TEXT_SIZE, 1),
		UITextWidthLocalized(subtitle, UI_TEXT_SIZE, 1),
	)
	width := max(UI_ENVIRONMENT_BANNER_W, 52+contentWidth+12)
	left := UI_MARGIN+max(UI_PANEL_WIDTH, f32(UI_SIDE_PANEL_W))+8
	right := hud.x-8
	if right-left >= width {
		return rl.Rectangle{left+(right-left-width)*0.5, UI_MARGIN, width, UI_ENVIRONMENT_BANNER_H}
	}
	return rl.Rectangle{
		(f32(rl.GetScreenWidth())-width)*0.5,
		hud.y+hud.height+8,
		width,
		UI_ENVIRONMENT_BANNER_H,
	}
}

UIDrawEnvironmentIcon :: proc(
	kind: EnvironmentEventKind,
	x, y, size: f32,
	color: rl.Color,
) {
	cx := x+size*0.5
	cy := y+size*0.5
	r := size*0.26
	switch kind {
	case .Wildfire:
		rl.DrawTriangle(
			rl.Vector2{cx, cy-r*1.6},
			rl.Vector2{cx-r*1.2, cy+r*1.2},
			rl.Vector2{cx+r*1.2, cy+r*1.2},
			color,
		)
		inner := color
		inner.a = 180
		rl.DrawTriangle(
			rl.Vector2{cx, cy-r*0.4},
			rl.Vector2{cx-r*0.55, cy+r*1.0},
			rl.Vector2{cx+r*0.55, cy+r*1.0},
			inner,
		)
	case .Flood:
		for line in 0..<3 {
			yy := cy-size*0.18+f32(line)*size*0.18
			rl.DrawLineEx(
				rl.Vector2{cx-size*0.32, yy},
				rl.Vector2{cx+size*0.32, yy},
				2,
				color,
			)
		}
	case .Drought:
		rl.DrawCircleV(rl.Vector2{cx, cy-size*0.08}, r*0.85, color)
		for crack in 0..<3 {
			x0 := cx-size*0.26+f32(crack)*size*0.24
			rl.DrawLineEx(
				rl.Vector2{x0, cy+size*0.22},
				rl.Vector2{x0+size*0.08, cy+size*0.36},
				1.5,
				color,
			)
		}
	case .Blizzard:
		for arm in 0..<3 {
			angle := f32(arm)*math.PI/3
			rl.DrawLineEx(
				rl.Vector2{cx-math.cos(angle)*r*1.5, cy-math.sin(angle)*r*1.5},
				rl.Vector2{cx+math.cos(angle)*r*1.5, cy+math.sin(angle)*r*1.5},
				1.5,
				color,
			)
		}
	case .Earthquake:
		rl.DrawLineEx(
			rl.Vector2{cx-size*0.34, cy-size*0.10},
			rl.Vector2{cx-size*0.08, cy+size*0.06},
			2,
			color,
		)
		rl.DrawLineEx(
			rl.Vector2{cx-size*0.08, cy+size*0.06},
			rl.Vector2{cx+size*0.04, cy-size*0.16},
			2,
			color,
		)
		rl.DrawLineEx(
			rl.Vector2{cx+size*0.04, cy-size*0.16},
			rl.Vector2{cx+size*0.30, cy+size*0.14},
			2,
			color,
		)
	case .Eruption:
		rl.DrawTriangle(
			rl.Vector2{cx-r*1.4, cy+r*1.1},
			rl.Vector2{cx+r*1.4, cy+r*1.1},
			rl.Vector2{cx+r*0.2, cy-r*1.3},
			color,
		)
		lava := color
		lava.a = 190
		rl.DrawLineEx(
			rl.Vector2{cx+r*0.2, cy-r*1.1},
			rl.Vector2{cx-r*0.3, cy-r*1.8},
			2,
			lava,
		)
	case .Locusts:
		for dot in 0..<6 {
			dx := cx-size*0.26+f32(dot%3)*size*0.24
			dy := cy-size*0.14+f32(dot/3)*size*0.28
			rl.DrawCircleV(rl.Vector2{dx, dy}, 1.7, color)
		}
	case .Hurricane:
		for ring in 0..<3 {
			rl.DrawCircleLines(
				i32(cx+size*0.06*f32(ring)),
				i32(cy-size*0.05*f32(ring)),
				r*(0.55+f32(ring)*0.45),
				color,
			)
		}
		dotColor := color
		dotColor.a = 200
		rl.DrawCircleV(rl.Vector2{cx, cy}, 1.8, dotColor)
	case .MeteorShower:
		rl.DrawLineEx(
			rl.Vector2{cx-size*0.36, cy-size*0.36},
			rl.Vector2{cx+size*0.18, cy+size*0.18},
			2,
			color,
		)
		rl.DrawCircleV(rl.Vector2{cx+size*0.22, cy+size*0.22}, r*0.55, color)
	}
}

UIDrawEnvironmentBanner :: proc(w: ^World) {
	rect := UIEnvironmentBannerRect(w)
	if rect.width <= 0 do return
	e := &w.environment
	eventColor := EnvironmentEventColor(e.kind)
	severityColor := EnvironmentSeverityColor(e.severity)
	rl.DrawRectangleRec(rect, UI_COLOR_BG)
	rl.DrawRectangleLinesEx(rect, 2, severityColor)
	rl.DrawRectangleLinesEx(
		rl.Rectangle{rect.x+3, rect.y+3, rect.width-6, rect.height-6},
		1,
		UI_COLOR_BORDER_INNER,
	)
	rl.DrawRectangleRec(
		rl.Rectangle{rect.x+3, rect.y+3, 4, rect.height-6},
		severityColor,
	)
	UIDrawEnvironmentIcon(e.kind, rect.x+12, rect.y+12, 30, eventColor)

	title := UIEnvironmentBannerTitle(w)
	UIText(title, rect.x+52, rect.y+7, eventColor)

	subtitle := UIEnvironmentBannerSubtitle(w)
	UIText(subtitle, rect.x+52, rect.y+26, UI_COLOR_DIM)
	remaining := PositionToF32(e.remaining)

	bar := rl.Rectangle{rect.x+52, rect.y+44, rect.width-64, 4}
	rl.DrawRectangleRec(bar, UI_COLOR_BUTTON_OFF)
	progress: f32 = 0
	if e.phase == .Telegraph {
		progress = clamp(1-remaining/max(PositionToF32(e.telegraph), 0.01), 0, 1)
	} else {
		progress = clamp(remaining/max(PositionToF32(e.duration), 0.01), 0, 1)
	}
	rl.DrawRectangleRec(
		rl.Rectangle{bar.x, bar.y, bar.width*progress, bar.height},
		eventColor,
	)
	rl.DrawRectangleLinesEx(bar, 1, UI_COLOR_BORDER_INNER)

	if e.phase == .Telegraph {
		pulse := 0.5+0.5*math.sin(w.simulationTime*8)
		border := severityColor
		border.a = u8(130+90*pulse)
		rl.DrawRectangleLinesEx(rect, 3, border)
	}
}

// Holding right-click shows the tile inspector on the tile under the cursor.
// It follows the cursor and disappears when the button is released.
UIDrawTileInfo :: proc(w: ^World, ui: ^UIState, camera: rl.Camera2D) {
	if !ui.inspectTileValid || ui.command != .Inspect do return
	if ui.panel == .Crown do return
	tileX := ui.inspectTileX
	tileY := ui.inspectTileY
	if !FogTileExplored(w, tileX, tileY) do return
	tileScreen, visible := UITileScreenPosition(w, camera, tileX, tileY)
	if !visible do return

	if camera.zoom > 0 {
		rl.DrawRectangleLinesEx(
			rl.Rectangle{tileScreen.x, tileScreen.y, camera.zoom, camera.zoom},
			2,
			UI_COLOR_GOLD,
		)
	}

	tile := w.ground[tileX][tileY]
	hasScar := tile.scar != .None
	padding: f32 = 8
	width: f32 = 360
	bodyStep: f32 = 22
	scarDescText := Loc(TerrainScarDescription(tile.scar))
	scarDesc := UIFitWrappedText(scarDescText, width-2*padding, 2, 16, 12)
	height := padding*2+24+bodyStep*2
	if hasScar do height = padding*2+24+bodyStep+scarDesc.height

	screenWidth := f32(rl.GetScreenWidth())
	screenHeight := f32(rl.GetScreenHeight())
	anchorX := tileScreen.x+camera.zoom*0.5
	anchorY := tileScreen.y+camera.zoom*0.5
	x := anchorX+22
	y := anchorY+22
	if x+width > screenWidth-8 do x = anchorX-width-22
	if y+height > screenHeight-8 do y = anchorY-height-22
	x = clamp(x, 8, max(8, screenWidth-width-8))
	y = clamp(y, 8, max(8, screenHeight-height-8))
	box := rl.Rectangle{x, y, width, height}

	rl.DrawRectangleRec(box, UI_COLOR_BG)
	rl.DrawRectangleLinesEx(box, 1, UI_COLOR_BORDER)
	UIText(TILE_DEFS[tile.type].name, box.x+padding, box.y+padding-3, UI_COLOR_GOLD)

	bodyY := box.y+padding+22
	if hasScar {
		scarColor := TerrainScarOverlayColor(tile.scar)
		scarColor.a = 255
		label := fmt.ctprintf(
			"%s  -  %ds",
			TerrainScarName(tile.scar),
			int(math.ceil(PositionToF32(tile.scarTimer))),
		)
		UIText(label, box.x+padding, bodyY, scarColor)
		UIDrawWrappedText(scarDescText, scarDesc, box.x+padding, bodyY+bodyStep, UI_COLOR_DIM)
	} else {
		def := TILE_DEFS[tile.type]
		UIText(
			fmt.ctprintf("Move x%.2f   Wood %.1f", PositionToF32(def.moveCost), PositionToF32(def.wood)),
			box.x+padding,
			bodyY,
			UI_COLOR_DIM,
		)
		UIText(
			fmt.ctprintf("Food %.1f   Water %.1f", PositionToF32(def.food), PositionToF32(def.water)),
			box.x+padding,
			bodyY+bodyStep,
			UI_COLOR_DIM,
		)
	}
}

// Finds the visible wrapped copy of a tile, so inspection works across the
// world seam.
UITileScreenPosition :: proc(
	w: ^World,
	camera: rl.Camera2D,
	tileX, tileY: int,
) -> (rl.Vector2, bool) {
	if w.maxX == 0 || w.maxY == 0 || camera.zoom <= 0 do return {}, false
	worldWidth := f32(w.maxX)
	worldHeight := f32(w.maxY)
	screenWidth := f32(rl.GetScreenWidth())
	screenHeight := f32(rl.GetScreenHeight())
	bestDistance: f32 = 1e30
	best: rl.Vector2
	found := false
	for copyX in -1..=1 {
		for copyY in -1..=1 {
			position := rl.GetWorldToScreen2D(
				rl.Vector2{
					f32(tileX)+f32(copyX)*worldWidth,
					f32(tileY)+f32(copyY)*worldHeight,
				},
				camera,
			)
			if position.x+camera.zoom < 0 || position.y+camera.zoom < 0 ||
				position.x > screenWidth || position.y > screenHeight {
				continue
			}
			dx := position.x-screenWidth*0.5
			dy := position.y-screenHeight*0.5
			distance := dx*dx+dy*dy
			if !found || distance < bestDistance {
				bestDistance = distance
				best = position
				found = true
			}
		}
	}
	return best, found
}

UIHudLineHeight :: proc() -> f32 {
	return rl.MeasureTextEx(UIFont(), "Ag", UI_TEXT_SIZE, 1).y
}

UIHudTimeLabel :: proc(w: ^World) -> cstring {
	return fmt.ctprintf(
		"%s  Day %d  %02dh",
		UISeasonName(WorldSeason(w)),
		w.dayNumber+1,
		int(WorldTimeOfDay(w)),
	)
}

UIHudCrownLabel :: proc(w: ^World) -> cstring {
	local := WorldLocalKingdom(w)
	if local < 0 do return "CROWN"
	insight := w.kingdoms[local].insight
	if insight <= 0 do return "CROWN"
	return fmt.ctprintf("CROWN %d", insight)
}

UIHudAvatarCount :: proc(w: ^World) -> int {
	count := 0
	for kingdom in 0..<KINGDOMS_CAPACITY {
		if !(kingdom in w.humanKingdoms) do continue
		if !w.kingdomUsed[kingdom] do continue
		if w.playerSteamIDs[kingdom] == 0 do continue
		count += 1
	}
	return count
}

UIHudAvatarStripWidth :: proc(w: ^World) -> f32 {
	count := UIHudAvatarCount(w)
	if count == 0 do return 0
	return f32(count)*UI_HUD_AVATAR_SIZE+f32(count-1)*UI_HUD_AVATAR_GAP+UI_HUD_AVATAR_GAP
}

UIDrawHudAvatars :: proc(w: ^World, hud: rl.Rectangle) -> f32 {
	strip := UIHudAvatarStripWidth(w)
	if strip <= 0 do return 0
	x := hud.x+UI_HUD_PAD
	y := hud.y+(hud.height-UI_HUD_AVATAR_SIZE)*0.5
	for kingdom in 0..<KINGDOMS_CAPACITY {
		if !(kingdom in w.humanKingdoms) do continue
		if !w.kingdomUsed[kingdom] do continue
		if w.playerSteamIDs[kingdom] == 0 do continue
		rect := rl.Rectangle{x, y, UI_HUD_AVATAR_SIZE, UI_HUD_AVATAR_SIZE}
		rl.DrawRectangleRec(rect, UI_COLOR_BUTTON_OFF)
		UIDrawTexture(SteamAvatarTexture(w.playerSteamIDs[kingdom]), rect, rl.WHITE)
		rl.DrawRectangleLinesEx(rect, 2, FactionColor(w, kingdom))
		x += UI_HUD_AVATAR_SIZE+UI_HUD_AVATAR_GAP
	}
	return strip
}

UIHudRect :: proc(w: ^World) -> rl.Rectangle {
	local := WorldLocalKingdom(w)
	name := local >= 0 ? NameKingdomCString(w, local) : cstring("SPECTATOR")
	nameWidth := UIHudTextWidth(name)
	timeWidth := UIHudTextWidth(UIHudTimeLabel(w))
	lineWidth := max(nameWidth, timeWidth)

	townsWidth := UIHudTextWidth("TOWNS")+2*UI_HUD_BUTTON_PAD
	crownWidth := UIHudTextWidth(UIHudCrownLabel(w))+2*UI_HUD_BUTTON_PAD
	diplomacyWidth := UIHudTextWidth("DIPLOMACY")+2*UI_HUD_BUTTON_PAD
	buttonsWidth := townsWidth+8+crownWidth+8+diplomacyWidth

	height := max(UIHudLineHeight()*2, UI_HUD_BUTTON_H)+2*UI_HUD_PAD
	width := UI_HUD_PAD*2+UIHudAvatarStripWidth(w)+lineWidth+UI_HUD_GAP+buttonsWidth
	return rl.Rectangle{
		max(UI_MARGIN, f32(rl.GetScreenWidth())-UI_MARGIN-width),
		UI_MARGIN,
		width,
		height,
	}
}

UIHudTownsButtonRect :: proc(w: ^World) -> rl.Rectangle {
	hud := UIHudRect(w)
	diplomacyWidth := UIHudTextWidth("DIPLOMACY")+2*UI_HUD_BUTTON_PAD
	crownWidth := UIHudTextWidth(UIHudCrownLabel(w))+2*UI_HUD_BUTTON_PAD
	townsWidth := UIHudTextWidth("TOWNS")+2*UI_HUD_BUTTON_PAD
	return rl.Rectangle{
		hud.x+hud.width-UI_HUD_PAD-diplomacyWidth-8-crownWidth-8-townsWidth,
		hud.y+(hud.height-UI_HUD_BUTTON_H)*0.5,
		townsWidth,
		UI_HUD_BUTTON_H,
	}
}

UIHudCrownButtonRect :: proc(w: ^World) -> rl.Rectangle {
	towns := UIHudTownsButtonRect(w)
	return rl.Rectangle{
		towns.x+towns.width+8,
		towns.y,
		UIHudTextWidth(UIHudCrownLabel(w))+2*UI_HUD_BUTTON_PAD,
		UI_HUD_BUTTON_H,
	}
}

UIHudDiplomacyButtonRect :: proc(w: ^World) -> rl.Rectangle {
	crown := UIHudCrownButtonRect(w)
	return rl.Rectangle{
		crown.x+crown.width+8,
		crown.y,
		UIHudTextWidth("DIPLOMACY")+2*UI_HUD_BUTTON_PAD,
		UI_HUD_BUTTON_H,
	}
}

UIDrawHudCrownButton :: proc(w: ^World, rect: rl.Rectangle) {
	hovered := rl.CheckCollisionPointRec(InputMousePosition(), rect)
	rl.DrawRectangleRec(rect, hovered ? UI_COLOR_BUTTON_HOVER : UI_COLOR_BUTTON)
	rl.DrawRectangleLinesEx(rect, 1, UI_COLOR_BORDER_INNER)

	local := WorldLocalKingdom(w)
	insight := local >= 0 ? w.kingdoms[local].insight : 0
	label: cstring = "CROWN"
	labelLocalized := Loc(label)
	labelWidth := rl.MeasureTextEx(UIFont(), labelLocalized, UI_TEXT_SIZE, 1).x
	count: cstring = ""
	countWidth: f32 = 0
	spaceWidth: f32 = 0
	if insight > 0 {
		count = fmt.ctprintf("%d", insight)
		countWidth = rl.MeasureTextEx(UIFont(), count, UI_TEXT_SIZE, 1).x
		spaceWidth = rl.MeasureTextEx(UIFont(), " ", UI_TEXT_SIZE, 1).x
	}
	x := rect.x+(rect.width-labelWidth-spaceWidth-countWidth)*0.5
	y := rect.y+(rect.height-UI_TEXT_SIZE)*0.5+1
	UIDrawTextEx(UIFont(), labelLocalized, rl.Vector2{x, y}, UI_TEXT_SIZE, 1, UI_COLOR_TEXT)
	if insight > 0 {
		UIDrawTextLocalized(
			UIFont(),
			count,
			rl.Vector2{x+labelWidth+spaceWidth, y},
			UI_TEXT_SIZE,
			1,
			UI_COLOR_GOLD,
		)
	}
}

UIPlayerTownCount :: proc(w: ^World) -> int {
	local := WorldLocalKingdom(w)
	if local < 0 do return 0
	count := 0
	for townSlot in 0..<TOWN_CAPACITY {
		if w.kingdoms[local].townUsed[townSlot] do count += 1
	}
	return count
}

UIPlayerTownAt :: proc(w: ^World, index: int) -> (int, bool) {
	local := WorldLocalKingdom(w)
	if index < 0 || local < 0 do return -1, false
	seen := 0
	for townSlot in 0..<TOWN_CAPACITY {
		if !w.kingdoms[local].townUsed[townSlot] do continue
		if seen == index do return townSlot, true
		seen += 1
	}
	return -1, false
}

UIDiplomacyCount :: proc(w: ^World) -> int {
	count := 0
	local := WorldLocalKingdom(w)
	if local < 0 do return 0
	for kingdomSlot in 0..<KINGDOMS_CAPACITY {
		if kingdomSlot == local || !KingdomDiscovered(w, kingdomSlot) do continue
		count += 1
	}
	return count
}

UIDiplomacyAt :: proc(w: ^World, index: int) -> (int, bool) {
	if index < 0 do return -1, false
	local := WorldLocalKingdom(w)
	if local < 0 do return -1, false
	seen := 0
	for kingdomSlot in 0..<KINGDOMS_CAPACITY {
		if kingdomSlot == local || !KingdomDiscovered(w, kingdomSlot) do continue
		if seen == index do return kingdomSlot, true
		seen += 1
	}
	return -1, false
}

UISidePanelRect :: proc(w: ^World, ui: ^UIState) -> rl.Rectangle {
	if ui.panel == .None do return {}
	rows := 1
	switch ui.panel {
	case .Towns:
		rows = min(max(UIPlayerTownCount(w), 1), UI_SIDE_MAX_TOWN_ROWS)
	case .Diplomacy:
		rows = max(UIDiplomacyCount(w), 1)
	case .Crown:
		return {}
	case .None:
	}
	rowHeight: f32 = UI_SIDE_ROW_H
	if ui.panel == .Diplomacy do rowHeight = UI_DIPLO_ROW_H
	height := UI_SIDE_HEADER_H+f32(rows)*rowHeight+12
	if ui.panel == .Towns && UIPlayerTownCount(w) > UI_SIDE_MAX_TOWN_ROWS do height += 30
	return rl.Rectangle{UI_MARGIN, UI_MARGIN, UI_SIDE_PANEL_W, height}
}

UIAlertPanelRect :: proc(w: ^World) -> rl.Rectangle {
	rows := min(w.alerts.count, UI_ALERT_MAX_ROWS)
	if rows <= 0 do return {}
	height := f32(rows)*UI_ALERT_ROW_H-UI_ALERT_GAP+UI_ALERT_PAD*2
	hud := UIHudRect(w)
	panel := rl.Rectangle{
		UIRightContentEdge(w)-UI_ALERT_W,
		hud.y+hud.height+8,
		UI_ALERT_W,
		height,
	}
	banner := UIEnvironmentBannerRect(w)
	if banner.width > 0 && rl.CheckCollisionRecs(panel, banner) {
		panel.y = banner.y+banner.height+8
	}
	return panel
}

UIAlertIconRect :: proc(panel: rl.Rectangle, row: int) -> rl.Rectangle {
	return rl.Rectangle{
		panel.x+UI_ALERT_PAD,
		panel.y+UI_ALERT_PAD+f32(row)*UI_ALERT_ROW_H,
		UI_ALERT_ICON,
		UI_ALERT_ICON,
	}
}

UITownPageButtonRects :: proc(panel: rl.Rectangle) -> (prev, next: rl.Rectangle) {
	y := panel.y+panel.height-27
	prevWidth := max(64, UIButtonLabelWidth("PREV")+16)
	nextWidth := max(64, UIButtonLabelWidth("NEXT")+16)
	prev = rl.Rectangle{panel.x+UI_PAD, y, prevWidth, 22}
	next = rl.Rectangle{panel.x+panel.width-UI_PAD-nextWidth, y, nextWidth, 22}
	return
}

UIDiplomacyActionRect :: proc(panel: rl.Rectangle, row: int) -> rl.Rectangle {
	actionWidth := max(128, max(UIButtonLabelWidth("Make Peace"), UIButtonLabelWidth("Declare War"))+20)
	return rl.Rectangle{
		panel.x+panel.width-UI_PAD-actionWidth,
		panel.y+UI_SIDE_HEADER_H+f32(row)*UI_DIPLO_ROW_H+11,
		actionWidth,
		26,
	}
}

UITownUnderAttack :: proc(w: ^World, kingdom, town: int) -> bool {
	if !WorldTownExists(w, kingdom, town) do return false
	orders := &w.kingdoms[kingdom].towns[town]
	for attackerKingdom in 0..<KINGDOMS_CAPACITY {
		for attackerTown in 0..<TOWN_CAPACITY {
			if orders.attackedBy[attackerKingdom][attackerTown] do return true
		}
	}
	return false
}

UIFocusTown :: proc(w: ^World, view: ^WorldView, kingdomSlot, townSlot: int) {
	hall := TownHallSlot(w, kingdomSlot, townSlot)
	if hall < 0 do return
	width, height := BuildingTileSize(w.buildings[hall].type)
	view.camera.target = rl.Vector2{
		f32(w.buildings[hall].x)+f32(width)*0.5,
		f32(w.buildings[hall].y)+f32(height)*0.5,
	}
	view.ui.command = .Inspect
	view.ui.hover = {}
	view.ui.selection = {}
	if FogTownVisible(w, kingdomSlot, townSlot) {
		view.ui.selection = Selection{kind = .Building, slot = hall}
	}
}

UIFocusAlert :: proc(w: ^World, view: ^WorldView, alert: Alert) {
	if alert.town >= 0 && WorldTownExists(w, alert.kingdom, alert.town) {
		UIFocusTown(w, view, alert.kingdom, alert.town)
		return
	}
	view.ui.command = .Inspect
	view.ui.hover = {}
	if alert.x != 0 || alert.y != 0 {
		view.camera.target = rl.Vector2{alert.x+0.5, alert.y+0.5}
		return
	}
	if alert.other >= 0 {
		if town, found := FogFirstDiscoveredTown(w, alert.other); found {
			UIFocusTown(w, view, alert.other, town)
			return
		}
	}
}

UIAlertTownName :: proc(name: ^Name) -> cstring {
	if name[0] == 0 do return "Unknown"
	return cstring(&name[0])
}

UIAlertText :: proc(w: ^World, alert: ^Alert) -> cstring {
	switch alert.kind {
	case .TownFounded:
		return fmt.ctprintf("%s founded", UIAlertTownName(&alert.townName))
	case .TownLost:
		return fmt.ctprintf("%s lost", UIAlertTownName(&alert.townName))
	case .UnderAttack:
		return fmt.ctprintf("%s under attack", UIAlertTownName(&alert.townName))
	case .EnemySpotted:
		return fmt.ctprintf("Enemy spotted: %s", NameKingdomCString(w, alert.other))
	case .Milestone:
		return fmt.ctprintf("%s milestone ready", UIAlertTownName(&alert.townName))
	case .WarDeclared:
		return fmt.ctprintf("War declared on %s", NameKingdomCString(w, alert.other))
	case .PeaceMade:
		return fmt.ctprintf("Peace with %s", NameKingdomCString(w, alert.other))
	case .InsightGained:
		return fmt.ctprintf("Crown Insight +%d", alert.amount)
	case .TownGrowth:
		if alert.amount == 1 {
			return fmt.ctprintf("%s +%d villager", UIAlertTownName(&alert.townName), alert.amount)
		}
		return fmt.ctprintf("%s +%d villagers", UIAlertTownName(&alert.townName), alert.amount)
	case .TownFused:
		return fmt.ctprintf(
			"%s fused into %s",
			UIAlertTownName(&alert.otherName),
			UIAlertTownName(&alert.townName),
		)
	case .Environment:
		return fmt.ctprintf(
			"%s - %s",
			EnvironmentEventName(EnvironmentEventKind(alert.other)),
			UIAlertTownName(&alert.townName),
		)
	}
	return ""
}

UIAlertDetail :: proc(w: ^World, alert: ^Alert) -> cstring {
	switch alert.kind {
	case .TownFounded:
		return "A new settlement has been founded. It will grow into a new source of workers, buildings and levies."
	case .TownLost:
		return "One of your towns has fallen. Its districts and remaining population are lost."
	case .UnderAttack:
		return "Enemy forces are striking this town. Send soldiers to defend it or retaliate against their homeland."
	case .EnemySpotted:
		return "Forces of a rival realm have been sighted. Track their movement and prepare your defences."
	case .Milestone:
		return "This town has earned a milestone. Open the town to choose one of two rewards."
	case .WarDeclared:
		return "A realm has declared war. Its armies can now march on your towns and yours on theirs."
	case .PeaceMade:
		return "A peace treaty has ended hostilities with this realm."
	case .InsightGained:
		return "A Crown Insight was gained. Spend it in the Crown panel to unlock a new technology."
	case .TownGrowth:
		return "New villagers have arrived. They add to this town's workforce and tax base."
	case .TownFused:
		return "Two town halls have been fused into one district, combining their land and population."
	case .Environment:
		return fmt.ctprintf(
			"%s - %s. Weather damage is a share of each body's maximum health, so damaged buildings and residents recover with time.",
			EnvironmentEventName(EnvironmentEventKind(alert.other)),
			EnvironmentSeverityName(EventSeverity(clamp(alert.amount, 0, 3))),
		)
	}
	return ""
}

UIAlertColor :: proc(kind: AlertKind, amount: int) -> rl.Color {
	switch kind {
	case .TownFounded:
		return rl.Color{112, 200, 126, 255}
	case .TownLost, .UnderAttack, .WarDeclared, .EnemySpotted:
		return UI_COLOR_ATTACK
	case .Milestone, .TownFused, .InsightGained:
		return UI_COLOR_GOLD
	case .TownGrowth:
		return UI_COLOR_GOOD
	case .PeaceMade:
		return UI_COLOR_DEFEND
	case .Environment:
		return EnvironmentSeverityColor(EventSeverity(clamp(amount, 0, 3)))
	}
	return UI_COLOR_TEXT
}

UIHudUpdate :: proc(w: ^World, view: ^WorldView, mouse: rl.Vector2) -> bool {
	ui := &view.ui
	ui.hover = {}

	local := WorldLocalKingdom(w)
	if local < 0 do return false

	if ui.panel == .Towns {
		maxTownScroll := max(UIPlayerTownCount(w)-UI_SIDE_MAX_TOWN_ROWS, 0)
		ui.townScroll = clamp(ui.townScroll, 0, maxTownScroll)
	}

	if InputKeyPressed(.ESCAPE) && ui.panel != .None {
		ui.panel = .None
		return true
	}

	if rl.CheckCollisionPointRec(mouse, UIHudRect(w)) {
		if InputMousePressed(.LEFT) {
			if rl.CheckCollisionPointRec(mouse, UIHudTownsButtonRect(w)) {
				if ui.panel == .Towns { ui.panel = .None } else { ui.panel = .Towns }
				ui.townScroll = 0
				ui.townScrollWheel = 0
			} else if rl.CheckCollisionPointRec(mouse, UIHudCrownButtonRect(w)) {
				if ui.panel == .Crown { ui.panel = .None } else { ui.panel = .Crown }
			} else if rl.CheckCollisionPointRec(mouse, UIHudDiplomacyButtonRect(w)) {
				if ui.panel == .Diplomacy { ui.panel = .None } else { ui.panel = .Diplomacy }
			}
		}
		return true
	}

	// The Crown window is a full-screen modal; it owns its own clicks.
	if ui.panel == .Crown do return false

	if ui.panel != .None {
		panel := UISidePanelRect(w, ui)
		if rl.CheckCollisionPointRec(mouse, panel) {
			switch ui.panel {
			case .Towns:
				count := UIPlayerTownCount(w)
				maxScroll := max(count-UI_SIDE_MAX_TOWN_ROWS, 0)
				ui.townScroll = clamp(ui.townScroll, 0, maxScroll)
				ui.townScrollWheel += InputMouseWheel()
				wheelSteps := int(ui.townScrollWheel)
				if wheelSteps != 0 {
					ui.townScrollWheel -= f32(wheelSteps)
					if count > UI_SIDE_MAX_TOWN_ROWS {
						ui.townScroll = clamp(ui.townScroll-wheelSteps, 0, maxScroll)
					}
				}

				if InputMousePressed(.LEFT) && count > UI_SIDE_MAX_TOWN_ROWS {
					prev, next := UITownPageButtonRects(panel)
					if rl.CheckCollisionPointRec(mouse, prev) && ui.townScroll > 0 {
						ui.townScroll = max(ui.townScroll-UI_SIDE_MAX_TOWN_ROWS, 0)
						return true
					}
					if rl.CheckCollisionPointRec(mouse, next) && ui.townScroll < maxScroll {
						ui.townScroll = min(ui.townScroll+UI_SIDE_MAX_TOWN_ROWS, maxScroll)
						return true
					}
				}

				if InputMousePressed(.LEFT) {
					row := int((mouse.y-(panel.y+UI_SIDE_HEADER_H))/UI_SIDE_ROW_H)
					if row >= 0 && row < min(count, UI_SIDE_MAX_TOWN_ROWS) {
						if townSlot, found := UIPlayerTownAt(w, ui.townScroll+row); found {
							UIFocusTown(w, view, local, townSlot)
						}
					}
				}
			case .Crown:
				return true
			case .Diplomacy:
				if InputMousePressed(.LEFT) {
					row := int((mouse.y-(panel.y+UI_SIDE_HEADER_H))/UI_DIPLO_ROW_H)
					if row >= 0 && row < UIDiplomacyCount(w) {
						if kingdomSlot, found := UIDiplomacyAt(w, row); found {
							if rl.CheckCollisionPointRec(mouse, UIDiplomacyActionRect(panel, row)) {
								if KingdomAtWar(w, local, kingdomSlot) {
									WorldQueueCommand(w, local, CommandMakePeace{other = kingdomSlot})
								} else {
									WorldQueueCommand(w, local, CommandDeclareWar{other = kingdomSlot})
								}
							} else if townSlot, townFound := FogFirstDiscoveredTown(w, kingdomSlot); townFound {
								UIFocusTown(w, view, kingdomSlot, townSlot)
							}
						}
					}
				}
			case .None:
			}
			return true
		}
	}

	if rect := UIEnvironmentBannerRect(w); rect.width > 0 &&
		rl.CheckCollisionPointRec(mouse, rect) {
		return true
	}

	if w.alerts.count > 0 {
		panel := UIAlertPanelRect(w)
		if rl.CheckCollisionPointRec(mouse, panel) {
			rows := min(w.alerts.count, UI_ALERT_MAX_ROWS)
			hoveredRow := -1
			for row in 0..<rows {
				if rl.CheckCollisionPointRec(mouse, UIAlertIconRect(panel, row)) {
					hoveredRow = row
					break
				}
			}
			if InputMousePressed(.RIGHT) {
				if hoveredRow >= 0 do WorldAlertDismiss(w, hoveredRow)
				return true
			}
			if InputMousePressed(.LEFT) && hoveredRow >= 0 {
				if alert, found := WorldAlertNewest(w, hoveredRow); found {
					UIFocusAlert(w, view, alert)
				}
			}
			return true
		}
	}

	return false
}

UIDrawHud :: proc(w: ^World, ui: ^UIState) {
	hud := UIHudRect(w)
	rl.DrawRectangleRec(hud, UI_COLOR_BG)
	rl.DrawRectangleLinesEx(hud, 2, UI_COLOR_BORDER)
	rl.DrawRectangleLinesEx(
		rl.Rectangle{hud.x+3, hud.y+3, hud.width-6, hud.height-6},
		1,
		UI_COLOR_BORDER_INNER,
	)

	local := WorldLocalKingdom(w)
	if local < 0 {
		rl.DrawRectangleRec(rl.Rectangle{hud.x+3, hud.y+3, 4, hud.height-6}, UI_COLOR_DIM)
		lineHeight := UIHudLineHeight()
		textX := hud.x+UI_HUD_PAD+UIDrawHudAvatars(w, hud)
		titleY := hud.y+UI_HUD_PAD
		detailY := titleY+lineHeight
		UIText("SPECTATING", textX, titleY, UI_COLOR_GOLD)
		pauseLabel := cstring("ESC  PAUSE")
		UIText(pauseLabel, textX, detailY, UI_COLOR_DIM)
		winner := w.winnerKingdom
		if winner >= 0 && w.kingdomUsed[winner] {
			UIText(
				NameKingdomCString(w, winner),
				textX+UITextWidthLocalized(pauseLabel, UI_TEXT_SIZE, 1)+12,
				detailY,
				FactionColor(w, winner),
			)
		}
		return
	}

	rl.DrawRectangleRec(
		rl.Rectangle{hud.x+3, hud.y+3, 4, hud.height-6},
		FactionColor(w, local),
	)

	lineHeight := UIHudLineHeight()
	textX := hud.x+UI_HUD_PAD+UIDrawHudAvatars(w, hud)
	titleY := hud.y+UI_HUD_PAD
	detailY := titleY+lineHeight

	UIText(NameKingdomCString(w, local), textX, titleY, UI_COLOR_GOLD)

	timeLabel := UIHudTimeLabel(w)
	UIText(timeLabel, textX, detailY, UI_COLOR_DIM)

	townsRect := UIHudTownsButtonRect(w)
	crownRect := UIHudCrownButtonRect(w)
	diplomacyRect := UIHudDiplomacyButtonRect(w)
	UIButton(townsRect, "TOWNS", true)
	UIDrawHudCrownButton(w, crownRect)
	UIButton(diplomacyRect, "DIPLOMACY", true)
	if ui.panel == .Towns {
		rl.DrawRectangleLinesEx(townsRect, 2, UI_COLOR_GOLD)
	}
	if ui.panel == .Crown {
		rl.DrawRectangleLinesEx(crownRect, 2, UI_COLOR_GOLD)
	}
	if ui.panel == .Diplomacy {
		rl.DrawRectangleLinesEx(diplomacyRect, 2, UI_COLOR_GOLD)
	}
}

UIDrawSidePanel :: proc(w: ^World, ui: ^UIState) {
	if ui.panel == .None || ui.panel == .Crown do return
	local := WorldLocalKingdom(w)
	if local < 0 do return
	panel := UISidePanelRect(w, ui)
	rl.DrawRectangleRec(panel, UI_COLOR_BG)
	rl.DrawRectangleLinesEx(panel, 2, UI_COLOR_BORDER)
	rl.DrawRectangleLinesEx(
		rl.Rectangle{panel.x+3, panel.y+3, panel.width-6, panel.height-6},
		1,
		UI_COLOR_BORDER_INNER,
	)

	switch ui.panel {
	case .Towns:
		UIText("YOUR TOWNS", panel.x+UI_PAD, panel.y+9, UI_COLOR_GOLD)
		count := UIPlayerTownCount(w)
		if count == 0 {
			UIText("No towns yet.", panel.x+UI_PAD, panel.y+UI_SIDE_HEADER_H+6, UI_COLOR_DIM)
			return
		}
		visible := min(count, UI_SIDE_MAX_TOWN_ROWS)
		for row in 0..<visible {
			townSlot, found := UIPlayerTownAt(w, ui.townScroll+row)
			if !found do continue
			rowRect := rl.Rectangle{
				panel.x+8,
				panel.y+UI_SIDE_HEADER_H+f32(row)*UI_SIDE_ROW_H,
				panel.width-16,
				UI_SIDE_ROW_H-2,
			}
			hovered := rl.CheckCollisionPointRec(InputMousePosition(), rowRect)
			if hovered do rl.DrawRectangleRec(rowRect, UI_COLOR_BUTTON_HOVER)
			UIText(NameTownCString(w, local, townSlot), rowRect.x+6, rowRect.y+4, UI_COLOR_TEXT)
			if UITownUnderAttack(w, local, townSlot) {
				UIText("!", rowRect.x+rowRect.width-16, rowRect.y+4, UI_COLOR_ATTACK)
			}
		}
		if count > UI_SIDE_MAX_TOWN_ROWS {
			prev, next := UITownPageButtonRects(panel)
			UIButton(prev, "PREV", ui.townScroll > 0)
			UIButton(next, "NEXT", ui.townScroll+UI_SIDE_MAX_TOWN_ROWS < count)
		}
	case .Crown:
		return
	case .Diplomacy:
		UIText("DIPLOMACY", panel.x+UI_PAD, panel.y+9, UI_COLOR_GOLD)
		count := UIDiplomacyCount(w)
		if count == 0 {
			UIText("No kingdoms discovered.", panel.x+UI_PAD, panel.y+UI_SIDE_HEADER_H+6, UI_COLOR_DIM)
			return
		}
		for row in 0..<count {
			kingdomSlot, found := UIDiplomacyAt(w, row)
			if !found do continue
			rowRect := rl.Rectangle{
				panel.x+8,
				panel.y+UI_SIDE_HEADER_H+f32(row)*UI_DIPLO_ROW_H,
				panel.width-16,
				UI_DIPLO_ROW_H-2,
			}
			hovered := rl.CheckCollisionPointRec(InputMousePosition(), rowRect)
			if hovered do rl.DrawRectangleRec(rowRect, UI_COLOR_BUTTON_HOVER)
			rl.DrawRectangleRec(
				rl.Rectangle{rowRect.x+6, rowRect.y+8, 10, 24},
				FactionColor(w, kingdomSlot),
			)
			UIText(NameKingdomCString(w, kingdomSlot), rowRect.x+24, rowRect.y+4, UI_COLOR_TEXT)
			atWar := KingdomAtWar(w, local, kingdomSlot)
			UIText(
				atWar ? "AT WAR" : "Peace",
				rowRect.x+24,
				rowRect.y+24,
				atWar ? UI_COLOR_ATTACK : UI_COLOR_DIM,
			)
			action := UIDiplomacyActionRect(panel, row)
			UIButton(action, atWar ? "Make Peace" : "Declare War", true)
		}
	case .None:
	}
}

UIDrawAlertTile :: proc(renderer: ^WorldRenderer, kind: AlertKind, rect: rl.Rectangle, color: rl.Color, hovered: bool) {
	factor: f32 = hovered ? 0.42 : 0.28
	tile := rl.Color{
		u8(f32(color.r)*factor),
		u8(f32(color.g)*factor),
		u8(f32(color.b)*factor),
		255,
	}
	rl.DrawRectangleRec(rect, tile)
	rl.DrawRectangleLinesEx(rect, 2, hovered ? UI_COLOR_GOLD : color)
	UIDrawTexture(
		renderer.sprites.alertIcon[kind],
		rl.Rectangle{rect.x+2, rect.y+2, 32, 32},
		rl.WHITE,
	)
}

UIDrawAlertTooltip :: proc(w: ^World, alert: ^Alert, panel, icon: rl.Rectangle) {
	title := Loc(UIAlertText(w, alert))
	body := Loc(UIAlertDetail(w, alert))
	padding: f32 = 10
	width: f32 = 330
	lineHeight := UIHudLineHeight()
	bodyLayout := UIFitWrappedText(body, width-2*padding, 4, 16, 12)
	hint := Loc("Left click to focus, right click to dismiss.")
	hintLayout := UIWrapTextFont(hint, UISmallFont(), 12, 1, width-2*padding)
	hintHeight := max(hintLayout.height, 14)
	height := padding+lineHeight+UI_DESC_GAP+bodyLayout.height+UI_DESC_GAP+hintHeight+padding
	x := panel.x-width-12
	if x < UI_MARGIN do x = UI_MARGIN
	y := clamp(icon.y, UI_MARGIN, max(UI_MARGIN, f32(rl.GetScreenHeight())-height-UI_MARGIN))
	box := rl.Rectangle{x, y, width, height}
	rl.DrawRectangleRec(box, UI_COLOR_BG)
	rl.DrawRectangleLinesEx(box, 2, UI_COLOR_BORDER)
	rl.DrawRectangleLinesEx(
		rl.Rectangle{box.x+3, box.y+3, box.width-6, box.height-6},
		1,
		UI_COLOR_BORDER_INNER,
	)
	UIOrderTooltipLine(title, box.x+padding, box.y+padding, width-2*padding, UI_COLOR_GOLD)
	bodyY := box.y+padding+lineHeight+UI_DESC_GAP
	UIDrawWrappedText(body, bodyLayout, box.x+padding, bodyY, UI_COLOR_TEXT)
	UIDrawWrappedTextFont(
		hint,
		hintLayout,
		UISmallFont(),
		box.x+padding,
		bodyY+bodyLayout.height+UI_DESC_GAP,
		UI_COLOR_DIM,
	)
}

UIDrawAlerts :: proc(w: ^World, renderer: ^WorldRenderer) {
	if w.alerts.count == 0 do return
	panel := UIAlertPanelRect(w)
	rl.DrawRectangleRec(panel, UI_COLOR_BG)
	rl.DrawRectangleLinesEx(panel, 2, UI_COLOR_BORDER)
	rl.DrawRectangleLinesEx(
		rl.Rectangle{panel.x+3, panel.y+3, panel.width-6, panel.height-6},
		1,
		UI_COLOR_BORDER_INNER,
	)
	rows := min(w.alerts.count, UI_ALERT_MAX_ROWS)
	mouse := InputMousePosition()
	hovered := -1
	for row in 0..<rows {
		alert, found := WorldAlertNewest(w, row)
		if !found do continue
		rect := UIAlertIconRect(panel, row)
		isHovered := rl.CheckCollisionPointRec(mouse, rect)
		if isHovered do hovered = row
		UIDrawAlertTile(
			renderer,
			alert.kind,
			rect,
			UIAlertColor(alert.kind, alert.amount),
			isHovered,
		)
	}
	if hovered >= 0 {
		if alert, found := WorldAlertNewest(w, hovered); found {
			UIDrawAlertTooltip(w, &alert, panel, UIAlertIconRect(panel, hovered))
		}
	}
}

package icons

import game "../.."
import rl "vendor:raylib"
import "core:fmt"
import "core:os"

ICON_OUTPUT_DIR :: "assets/icons"
ACHIEVEMENT_SCALE :: 4
ACHIEVEMENT_SIZE :: 16*ACHIEVEMENT_SCALE

ScaleArtNearest :: proc(src: game.Art, scale: int) -> game.Art {
	result := game.ArtInit(src.width*scale, src.height*scale)
	for y in 0..<src.height {
		for x in 0..<src.width {
			color := rl.GetImageColor(src.image, i32(x), i32(y))
			if color.a == 0 do continue
			game.ArtRect(&result, x*scale, y*scale, scale, scale, color)
		}
	}
	return result
}

ExportArt :: proc(art: game.Art, path: string, scale: int) -> bool {
	if scale <= 1 {
		ok := rl.ExportImage(art.image, fmt.ctprintf("%s", path))
		if ok do fmt.println("wrote", path)
		return ok
	}
	scaled := ScaleArtNearest(art, scale)
	defer rl.UnloadImage(scaled.image)
	ok := rl.ExportImage(scaled.image, fmt.ctprintf("%s", path))
	if ok do fmt.println("wrote", path)
	return ok
}

AppendU16 :: proc(buffer: ^[dynamic]u8, value: u16) {
	append(buffer, u8(value))
	append(buffer, u8(value>>8))
}

AppendU32 :: proc(buffer: ^[dynamic]u8, value: u32) {
	for shift in 0..<4 {
		append(buffer, u8(value>>u32(shift*8)))
	}
}

IconPng :: struct {
	size: int,
	data: []u8,
}

WriteICO :: proc(path: string, sizes: []int) -> bool {
	entries: [dynamic]IconPng
	defer {
		for entry in entries do delete(entry.data)
		delete(entries)
	}
	for size in sizes {
		pngPath := fmt.tprintf("%s/game_icon_%d.png", ICON_OUTPUT_DIR, size)
		data, readErr := os.read_entire_file(pngPath, context.allocator)
		if readErr != nil do return false
		append(&entries, IconPng{size = size, data = data})
	}
	out: [dynamic]u8
	defer delete(out)
	AppendU16(&out, 0)
	AppendU16(&out, 1)
	AppendU16(&out, u16(len(entries)))
	offset := 6+16*len(entries)
	for entry in entries {
		dim: u8 = 0
		if entry.size < 256 do dim = u8(entry.size)
		append(&out, dim)
		append(&out, dim)
		append(&out, 0)
		append(&out, 0)
		AppendU16(&out, 1)
		AppendU16(&out, 32)
		AppendU32(&out, u32(len(entry.data)))
		AppendU32(&out, u32(offset))
		offset += len(entry.data)
	}
	for entry in entries {
		append(&out, ..entry.data)
	}
	if writeErr := os.write_entire_file(path, out[:]); writeErr != nil do return false
	fmt.println("wrote", path)
	return true
}

DrawAchievementSheet :: proc() -> game.Art {
	cols := 4
	count := len(game.AchievementID)
	rows := (count+cols-1)/cols
	cell := ACHIEVEMENT_SIZE
	gap := 8
	margin := 8
	width := margin*2+cols*cell+(cols-1)*gap
	height := margin*2+rows*cell+(rows-1)*gap
	sheet := game.ArtInit(width, height)
	game.ArtRect(&sheet, 0, 0, width, height, rl.Color{18, 16, 24, 255})
	for id in game.AchievementID {
		index := int(id)
		col := index%cols
		row := index/cols
		x := margin+col*(cell+gap)
		y := margin+row*(cell+gap)
		game.ArtRect(&sheet, x, y, cell, cell, rl.Color{30, 27, 42, 255})
		game.ArtRectOutline(&sheet, x, y, cell, cell, rl.Color{56, 50, 66, 255})
		icon := DrawAchievementIcon(id)
		scaled := ScaleArtNearest(icon, ACHIEVEMENT_SCALE)
		rl.UnloadImage(icon.image)
		for sy in 0..<scaled.height {
			for sx in 0..<scaled.width {
				color := rl.GetImageColor(scaled.image, i32(sx), i32(sy))
				if color.a == 0 do continue
				game.ArtPixel(&sheet, x+sx, y+sy, color)
			}
		}
		rl.UnloadImage(scaled.image)
	}
	return sheet
}

main :: proc() {
	if !os.exists(ICON_OUTPUT_DIR) {
		if err := os.make_directory(ICON_OUTPUT_DIR); err != nil {
			fmt.eprintln("icons: could not create", ICON_OUTPUT_DIR)
			os.exit(1)
		}
	}
	ok := true
	icon16 := DrawGameIcon16()
	icon32 := DrawGameIcon32()
	defer {
		rl.UnloadImage(icon16.image)
		rl.UnloadImage(icon32.image)
	}
	ok = ExportArt(icon16, "assets/icons/game_icon_16.png", 1) && ok
	ok = ExportArt(icon32, "assets/icons/game_icon_32.png", 1) && ok
	ok = ExportArt(icon32, "assets/icons/game_icon_64.png", 2) && ok
	ok = ExportArt(icon32, "assets/icons/game_icon_128.png", 4) && ok
	ok = ExportArt(icon32, "assets/icons/game_icon_256.png", 8) && ok
	ok = WriteICO("assets/icons/game_icon.ico", []int{16, 32, 64, 128, 256}) && ok

	for id in game.AchievementID {
		plan := game.ACHIEVEMENT_PLAN[id]
		art := DrawAchievementIcon(id)
		path := fmt.tprintf("%s/achievement_%s.png", ICON_OUTPUT_DIR, plan.key)
		ok = ExportArt(art, path, ACHIEVEMENT_SCALE) && ok
		rl.UnloadImage(art.image)
	}
	sheet := DrawAchievementSheet()
	ok = ExportArt(sheet, "assets/icons/achievements_sheet.png", 1) && ok
	rl.UnloadImage(sheet.image)

	if !ok {
		fmt.eprintln("icons: generation failed")
		os.exit(1)
	}
	fmt.println("icons: generated game icon and", len(game.AchievementID), "achievement icons")
}

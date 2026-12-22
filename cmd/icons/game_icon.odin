package icons

import game "../.."
import rl "vendor:raylib"

DrawGameIcon16 :: proc() -> game.Art {
	art := game.ArtInit(16, 16)
	bg := rl.Color{30, 27, 42, 255}
	bgTop := rl.Color{42, 38, 58, 255}
	game.ArtRect(&art, 0, 0, 16, 16, game.C_OUTLINE)
	game.ArtRect(&art, 1, 1, 14, 14, bg)
	game.ArtRect(&art, 2, 2, 12, 2, bgTop)
	game.ArtPixel(&art, 0, 0, game.C_CLEAR)
	game.ArtPixel(&art, 15, 0, game.C_CLEAR)
	game.ArtPixel(&art, 0, 15, game.C_CLEAR)
	game.ArtPixel(&art, 15, 15, game.C_CLEAR)

	// Crown
	game.ArtTriangle(&art, 8, 0, 5, 4, 11, 4, game.C_OUTLINE)
	game.ArtTriangle(&art, 8, 2, 7, 4, 9, 4, game.C_GOLD)
	game.ArtPixel(&art, 8, 2, game.C_GOLD_LIGHT)
	game.ArtTriangle(&art, 4, 2, 2, 4, 6, 4, game.C_OUTLINE)
	game.ArtTriangle(&art, 4, 3, 3, 4, 5, 4, game.C_GOLD)
	game.ArtTriangle(&art, 12, 2, 10, 4, 14, 4, game.C_OUTLINE)
	game.ArtTriangle(&art, 12, 3, 11, 4, 13, 4, game.C_GOLD)
	game.ArtRect(&art, 4, 4, 8, 3, game.C_OUTLINE)
	game.ArtRect(&art, 5, 5, 6, 1, game.C_GOLD)
	game.ArtPixel(&art, 6, 5, game.C_WATER_LIGHT)
	game.ArtPixel(&art, 8, 5, game.C_EFFECT_BAD)
	game.ArtPixel(&art, 10, 5, game.C_LEAF_LIGHT)

	// Keep
	for bx in ([3]int{3, 7, 11}) {
		game.ArtRect(&art, bx, 7, 2, 2, game.C_OUTLINE)
		game.ArtPixel(&art, bx, 8, game.C_STONE_LIGHT)
	}
	game.ArtRect(&art, 3, 8, 10, 7, game.C_OUTLINE)
	game.ArtRect(&art, 4, 9, 8, 5, game.C_STONE_DARK)
	game.ArtRect(&art, 4, 9, 1, 5, game.C_STONE)
	game.ArtRect(&art, 11, 9, 1, 5, game.C_STONE_DARKEST)
	game.ArtPixel(&art, 5, 10, game.C_GOLD_LIGHT)
	game.ArtPixel(&art, 10, 10, game.C_GOLD_LIGHT)
	game.ArtRect(&art, 7, 11, 2, 4, game.C_OUTLINE)
	game.ArtPixel(&art, 7, 12, game.C_WOOD_DARK)
	game.ArtPixel(&art, 7, 13, game.C_WOOD)
	return art
}

DrawGameIcon32 :: proc() -> game.Art {
	art := game.ArtInit(32, 32)
	bg := rl.Color{30, 27, 42, 255}
	bgTop := rl.Color{42, 38, 58, 255}
	bgBottom := rl.Color{20, 18, 30, 255}
	game.ArtRect(&art, 0, 0, 32, 32, game.C_OUTLINE)
	game.ArtRect(&art, 1, 1, 30, 30, bg)
	game.ArtRect(&art, 2, 2, 28, 3, bgTop)
	game.ArtRect(&art, 2, 26, 28, 3, bgBottom)
	for corner in ([4]game.Point{{0, 0}, {31, 0}, {0, 31}, {31, 31}}) {
		x := corner[0]
		y := corner[1]
		sx := x == 0 ? 1 : -1
		sy := y == 0 ? 1 : -1
		game.ArtPixel(&art, x, y, game.C_CLEAR)
		game.ArtPixel(&art, x+sx, y, game.C_CLEAR)
		game.ArtPixel(&art, x, y+sy, game.C_CLEAR)
	}

	// Side pennants
	game.ArtLine(&art, 5, 16, 5, 27, game.C_OUTLINE)
	game.ArtTriangle(&art, 5, 17, 2, 20, 5, 23, game.C_OUTLINE)
	game.ArtTriangle(&art, 5, 18, 3, 20, 5, 22, game.C_ROOF_LIGHT)
	game.ArtPixel(&art, 4, 20, game.C_GOLD_LIGHT)
	game.ArtLine(&art, 26, 16, 26, 27, game.C_OUTLINE)
	game.ArtTriangle(&art, 26, 17, 29, 20, 26, 23, game.C_OUTLINE)
	game.ArtTriangle(&art, 26, 18, 28, 20, 26, 22, game.C_ROOF_LIGHT)
	game.ArtPixel(&art, 27, 20, game.C_GOLD_LIGHT)

	// Crown
	game.ArtPolygon(&art, []game.Point{{15, 1}, {10, 9}, {21, 9}}, game.C_OUTLINE)
	game.ArtPolygon(&art, []game.Point{{15, 4}, {12, 9}, {18, 9}}, game.C_GOLD)
	game.ArtPolygon(&art, []game.Point{{15, 4}, {12, 9}, {15, 9}}, game.C_GOLD_LIGHT)
	game.ArtTriangle(&art, 8, 3, 5, 9, 12, 9, game.C_OUTLINE)
	game.ArtTriangle(&art, 8, 5, 7, 9, 10, 9, game.C_GOLD)
	game.ArtPixel(&art, 8, 5, game.C_GOLD_LIGHT)
	game.ArtTriangle(&art, 23, 3, 20, 9, 26, 9, game.C_OUTLINE)
	game.ArtTriangle(&art, 23, 5, 21, 9, 24, 9, game.C_GOLD)
	game.ArtPixel(&art, 23, 5, game.C_GOLD_LIGHT)
	game.ArtRect(&art, 7, 9, 18, 4, game.C_OUTLINE)
	game.ArtRect(&art, 8, 10, 16, 2, game.C_GOLD)
	game.ArtRect(&art, 8, 10, 16, 1, game.C_GOLD_LIGHT)
	game.ArtPixel(&art, 10, 11, game.C_WATER_LIGHT)
	game.ArtPixel(&art, 15, 11, game.C_EFFECT_BAD)
	game.ArtPixel(&art, 20, 11, game.C_LEAF_LIGHT)

	// Battlements and keep
	for bx in ([3]int{8, 14, 20}) {
		game.ArtRect(&art, bx, 13, 4, 3, game.C_OUTLINE)
		game.ArtRect(&art, bx+1, 14, 2, 1, game.C_STONE_LIGHT)
	}
	game.ArtRect(&art, 8, 15, 16, 13, game.C_OUTLINE)
	game.ArtRect(&art, 9, 16, 14, 11, game.C_STONE_DARK)
	game.ArtRect(&art, 9, 16, 2, 11, game.C_STONE)
	game.ArtRect(&art, 9, 16, 14, 1, game.C_STONE_LIGHT)
	game.ArtRect(&art, 20, 17, 3, 10, game.C_STONE_DARKEST)
	game.ArtLine(&art, 9, 21, 22, 21, game.C_STONE_DARKEST)
	game.ArtLine(&art, 9, 25, 19, 25, game.C_STONE_DARKEST)
	game.ArtLine(&art, 13, 17, 13, 20, game.C_STONE_DARKEST)
	game.ArtLine(&art, 18, 17, 18, 20, game.C_STONE_DARKEST)
	game.ArtLine(&art, 15, 22, 15, 24, game.C_STONE_DARKEST)
	game.ArtRect(&art, 11, 18, 2, 3, game.C_OUTLINE)
	game.ArtPixel(&art, 11, 19, game.C_GOLD_LIGHT)
	game.ArtPixel(&art, 12, 19, game.C_GOLD)
	game.ArtRect(&art, 19, 18, 2, 3, game.C_OUTLINE)
	game.ArtPixel(&art, 19, 19, game.C_GOLD_LIGHT)
	game.ArtPixel(&art, 20, 19, game.C_GOLD)
	game.ArtRect(&art, 14, 21, 4, 7, game.C_OUTLINE)
	game.ArtRect(&art, 15, 22, 2, 6, game.C_WOOD_DARK)
	game.ArtRect(&art, 15, 22, 2, 1, game.C_WOOD)
	game.ArtPixel(&art, 16, 25, game.C_GOLD_LIGHT)
	return art
}

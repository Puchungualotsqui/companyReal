package icons

import game "../.."
import rl "vendor:raylib"

DrawSmallHouse :: proc(art: ^game.Art, cx, top: int, roof: rl.Color) {
	game.ArtTriangle(art, cx, top, cx-2, top+3, cx+2, top+3, game.C_OUTLINE)
	game.ArtPixel(art, cx, top+1, roof)
	game.ArtRect(art, cx-1, top+2, 3, 1, roof)
	game.ArtRect(art, cx-2, top+3, 4, 3, game.C_OUTLINE)
	game.ArtRect(art, cx-1, top+4, 2, 2, game.C_STONE_DARK)
	game.ArtPixel(art, cx, top+4, game.C_GOLD_LIGHT)
}

DrawMiniCrown :: proc(art: ^game.Art, x, y: int) {
	game.ArtTriangle(art, x+2, y, x, y+4, x+4, y+4, game.C_OUTLINE)
	game.ArtTriangle(art, x+2, y+2, x+1, y+4, x+3, y+4, game.C_GOLD)
	game.ArtPixel(art, x+2, y+2, game.C_GOLD_LIGHT)
	game.ArtRect(art, x, y+4, 5, 2, game.C_OUTLINE)
	game.ArtRect(art, x+1, y+5, 3, 1, game.C_GOLD)
}

DrawAchievementIcon :: proc(id: game.AchievementID) -> game.Art {
	switch id {
	case .FirstTown:
		return game.DrawAlertIcon(.TownFounded)
	case .FiveTowns:
		art := game.ArtInit(16, 16)
		DrawSmallHouse(&art, 3, 2, game.C_ROOF)
		DrawSmallHouse(&art, 8, 2, game.C_ROOF_LIGHT)
		DrawSmallHouse(&art, 13, 2, game.C_ROOF)
		DrawSmallHouse(&art, 5, 9, game.C_ROOF_LIGHT)
		DrawSmallHouse(&art, 11, 9, game.C_ROOF)
		return art
	case .FuseTowns:
		return game.DrawAlertIcon(.TownFused)
	case .FirstMilestone:
		return game.DrawAlertIcon(.Milestone)
	case .FirstTech:
		art := game.ArtInit(16, 16)
		game.ArtPolygon(&art, []game.Point{{1, 3}, {7, 4}, {7, 14}, {1, 12}}, game.C_OUTLINE)
		game.ArtPolygon(&art, []game.Point{{2, 4}, {6, 5}, {6, 12}, {2, 11}}, game.C_WHITE)
		game.ArtPolygon(&art, []game.Point{{8, 4}, {14, 3}, {14, 12}, {8, 14}}, game.C_OUTLINE)
		game.ArtPolygon(&art, []game.Point{{9, 5}, {13, 4}, {13, 11}, {9, 12}}, game.C_WHITE)
		game.ArtPolygon(&art, []game.Point{{12, 5}, {13, 4}, {13, 11}, {12, 12}}, game.C_STONE_LIGHT)
		game.ArtRect(&art, 7, 4, 2, 11, game.C_OUTLINE)
		game.ArtLine(&art, 7, 5, 7, 13, game.C_WOOD_DARK)
		game.ArtLine(&art, 3, 6, 5, 6, game.C_STONE_LIGHT)
		game.ArtLine(&art, 3, 8, 5, 8, game.C_STONE_LIGHT)
		game.ArtLine(&art, 3, 10, 5, 10, game.C_STONE_LIGHT)
		game.ArtLine(&art, 9, 6, 11, 6, game.C_STONE_LIGHT)
		game.ArtLine(&art, 9, 8, 11, 8, game.C_STONE_LIGHT)
		game.ArtPixel(&art, 8, 0, game.C_WHITE)
		game.ArtPixel(&art, 8, 1, game.C_GOLD_LIGHT)
		game.ArtPixel(&art, 7, 2, game.C_GOLD)
		game.ArtPixel(&art, 8, 2, game.C_GOLD_LIGHT)
		game.ArtPixel(&art, 9, 2, game.C_GOLD)
		game.ArtPixel(&art, 8, 3, game.C_GOLD_DARK)
		return art
	case .AllBranches:
		art := game.ArtInit(16, 16)
		game.ArtRect(&art, 0, 2, 16, 2, game.C_OUTLINE)
		game.ArtRect(&art, 1, 2, 14, 1, game.C_GOLD)
		colors := [5]rl.Color{
			game.C_WATER_LIGHT,
			game.C_LEAF_LIGHT,
			game.C_WOOD_LIGHT,
			game.C_GOLD_LIGHT,
			game.C_ROOF_LIGHT,
		}
		for color, index in colors {
			x := 1+index*3
			game.ArtRect(&art, x, 4, 2, 10, color)
			game.ArtPixel(&art, x, 4, game.C_WHITE)
			game.ArtRect(&art, x, 13, 2, 1, game.C_OUTLINE)
		}
		game.ArtRect(&art, 0, 14, 16, 1, game.C_OUTLINE)
		return art
	case .AllTech:
		art := game.DrawCrownIcon()
		game.ArtPixel(&art, 2, 1, game.C_WHITE)
		game.ArtPixel(&art, 1, 2, game.C_GOLD_LIGHT)
		game.ArtPixel(&art, 3, 2, game.C_GOLD_LIGHT)
		game.ArtPixel(&art, 2, 3, game.C_GOLD_LIGHT)
		game.ArtPixel(&art, 13, 1, game.C_WHITE)
		game.ArtPixel(&art, 12, 2, game.C_GOLD_LIGHT)
		game.ArtPixel(&art, 14, 2, game.C_GOLD_LIGHT)
		game.ArtPixel(&art, 13, 3, game.C_GOLD_LIGHT)
		return art
	case .FinalEra:
		art := game.ArtInit(16, 16)
		game.ArtRect(&art, 2, 14, 12, 2, game.C_OUTLINE)
		game.ArtRect(&art, 3, 14, 10, 1, game.C_STONE_DARK)
		game.ArtRect(&art, 4, 10, 8, 5, game.C_OUTLINE)
		game.ArtRect(&art, 5, 11, 6, 3, game.C_STONE_DARK)
		game.ArtRect(&art, 5, 11, 1, 3, game.C_STONE)
		game.ArtRect(&art, 10, 11, 1, 3, game.C_STONE_DARKEST)
		game.ArtRect(&art, 7, 12, 2, 3, game.C_OUTLINE)
		game.ArtPixel(&art, 7, 13, game.C_WOOD_DARK)
		game.ArtTriangle(&art, 8, 1, 5, 6, 11, 6, game.C_OUTLINE)
		game.ArtTriangle(&art, 8, 3, 6, 5, 10, 5, game.C_ROOF)
		game.ArtPixel(&art, 8, 3, game.C_ROOF_LIGHT)
		game.ArtRect(&art, 6, 5, 4, 6, game.C_OUTLINE)
		game.ArtRect(&art, 7, 6, 2, 4, game.C_STONE_LIGHT)
		game.ArtPixel(&art, 7, 6, game.C_WHITE)
		game.ArtRect(&art, 7, 8, 2, 1, game.C_GOLD_LIGHT)
		game.ArtPixel(&art, 8, 0, game.C_GOLD_LIGHT)
		game.ArtPixel(&art, 4, 9, game.C_STONE_LIGHT)
		game.ArtPixel(&art, 11, 9, game.C_STONE)
		return art
	case .FirstWar:
		return game.DrawAlertIcon(.WarDeclared)
	case .FirstPeace:
		return game.DrawAlertIcon(.PeaceMade)
	case .FirstOrder:
		art := game.ArtInit(16, 16)
		game.ArtRect(&art, 3, 2, 10, 12, game.C_OUTLINE)
		game.ArtRect(&art, 4, 3, 8, 10, game.C_WHITE)
		game.ArtRect(&art, 10, 3, 2, 10, game.C_STONE_LIGHT)
		game.ArtRect(&art, 2, 1, 12, 2, game.C_OUTLINE)
		game.ArtRect(&art, 3, 1, 10, 1, game.C_WOOD_LIGHT)
		game.ArtRect(&art, 2, 13, 12, 2, game.C_OUTLINE)
		game.ArtRect(&art, 3, 13, 10, 1, game.C_WOOD_DARK)
		game.ArtLine(&art, 5, 5, 9, 5, game.C_STONE_LIGHT)
		game.ArtLine(&art, 5, 7, 9, 7, game.C_STONE_LIGHT)
		game.ArtLine(&art, 5, 9, 7, 9, game.C_STONE_LIGHT)
		game.ArtRect(&art, 10, 10, 3, 5, game.C_OUTLINE)
		game.ArtRect(&art, 11, 11, 1, 4, game.C_ROOF)
		game.ArtPixel(&art, 12, 13, game.C_ROOF_LIGHT)
		game.ArtCircle(&art, 8, 10, 2, game.C_OUTLINE)
		game.ArtCircle(&art, 8, 10, 1, game.C_GOLD)
		game.ArtPixel(&art, 8, 10, game.C_EFFECT_BAD)
		return art
	case .SiegeBreaker:
		return game.DrawUnitSprite(.Catapult, game.KINGDOM_COLOR_PALETTE[1])
	case .TownHallFallen:
		art := game.ArtInit(16, 16)
		game.ArtRect(&art, 1, 14, 14, 1, game.C_OUTLINE)
		game.ArtRect(&art, 4, 5, 4, 10, game.C_OUTLINE)
		game.ArtRect(&art, 5, 6, 2, 8, game.C_STONE_DARK)
		game.ArtPixel(&art, 5, 7, game.C_STONE)
		game.ArtRect(&art, 9, 8, 4, 7, game.C_OUTLINE)
		game.ArtRect(&art, 10, 9, 2, 5, game.C_STONE_DARK)
		game.ArtRect(&art, 3, 4, 2, 2, game.C_OUTLINE)
		game.ArtPixel(&art, 4, 5, game.C_STONE_LIGHT)
		game.ArtRect(&art, 2, 6, 2, 5, game.C_OUTLINE)
		game.ArtRect(&art, 2, 7, 1, 3, game.C_ROOF_LIGHT)
		game.ArtLine(&art, 6, 8, 8, 10, game.C_OUTLINE)
		game.ArtLine(&art, 8, 10, 7, 12, game.C_OUTLINE)
		game.ArtPixel(&art, 8, 3, game.C_STONE_LIGHT)
		game.ArtPixel(&art, 9, 2, game.C_STONE)
		game.ArtPixel(&art, 8, 1, game.C_STONE_DARK)
		game.ArtPixel(&art, 2, 13, game.C_STONE)
		game.ArtRect(&art, 3, 13, 2, 1, game.C_STONE_DARK)
		game.ArtRect(&art, 12, 13, 2, 1, game.C_STONE_DARK)
		game.ArtPixel(&art, 9, 13, game.C_STONE)
		game.ArtRect(&art, 10, 11, 5, 2, game.C_OUTLINE)
		game.ArtRect(&art, 11, 12, 3, 1, game.C_GOLD)
		game.ArtPixel(&art, 11, 11, game.C_GOLD_LIGHT)
		game.ArtPixel(&art, 13, 11, game.C_GOLD_LIGHT)
		return art
	case .WinMatch:
		art := game.ArtInit(16, 16)
		game.ArtLine(&art, 4, 3, 2, 3, game.C_OUTLINE)
		game.ArtPixel(&art, 1, 4, game.C_OUTLINE)
		game.ArtPixel(&art, 1, 5, game.C_OUTLINE)
		game.ArtPixel(&art, 1, 6, game.C_OUTLINE)
		game.ArtLine(&art, 2, 7, 4, 8, game.C_OUTLINE)
		game.ArtLine(&art, 11, 3, 13, 3, game.C_OUTLINE)
		game.ArtPixel(&art, 14, 4, game.C_OUTLINE)
		game.ArtPixel(&art, 14, 5, game.C_OUTLINE)
		game.ArtPixel(&art, 14, 6, game.C_OUTLINE)
		game.ArtLine(&art, 11, 8, 13, 7, game.C_OUTLINE)
		game.ArtPolygon(&art, []game.Point{{4, 2}, {11, 2}, {10, 6}, {8, 9}, {6, 6}}, game.C_OUTLINE)
		game.ArtPolygon(&art, []game.Point{{5, 3}, {10, 3}, {9, 6}, {8, 8}, {7, 6}}, game.C_GOLD)
		game.ArtPolygon(&art, []game.Point{{5, 3}, {7, 3}, {7, 7}, {8, 8}, {7, 6}}, game.C_GOLD_LIGHT)
		game.ArtPixel(&art, 8, 4, game.C_WHITE)
		game.ArtRect(&art, 7, 9, 2, 3, game.C_OUTLINE)
		game.ArtRect(&art, 7, 10, 2, 2, game.C_GOLD_DARK)
		game.ArtRect(&art, 4, 12, 8, 3, game.C_OUTLINE)
		game.ArtRect(&art, 5, 12, 6, 1, game.C_GOLD)
		game.ArtRect(&art, 5, 13, 6, 1, game.C_GOLD_DARK)
		game.ArtPixel(&art, 8, 13, game.C_EFFECT_BAD)
		return art
	case .UntouchedCrown:
		art := game.ArtInit(16, 16)
		game.ArtPolygon(
			&art,
			[]game.Point{{8, 0}, {14, 2}, {14, 8}, {12, 12}, {8, 15}, {4, 12}, {2, 8}, {2, 3}},
			game.C_OUTLINE,
		)
		game.ArtPolygon(
			&art,
			[]game.Point{{8, 2}, {12, 3}, {12, 8}, {10, 11}, {8, 13}, {6, 11}, {4, 8}, {4, 4}},
			game.C_WATER_DARK,
		)
		game.ArtPolygon(
			&art,
			[]game.Point{{8, 2}, {4, 4}, {4, 8}, {6, 11}, {8, 13}},
			game.C_WATER,
		)
		game.ArtTriangle(&art, 8, 4, 6, 8, 10, 8, game.C_OUTLINE)
		game.ArtTriangle(&art, 8, 5, 7, 8, 9, 8, game.C_GOLD)
		game.ArtPixel(&art, 8, 5, game.C_GOLD_LIGHT)
		game.ArtTriangle(&art, 5, 5, 4, 8, 7, 8, game.C_OUTLINE)
		game.ArtTriangle(&art, 5, 6, 5, 8, 6, 8, game.C_GOLD)
		game.ArtTriangle(&art, 11, 5, 10, 8, 13, 8, game.C_OUTLINE)
		game.ArtTriangle(&art, 11, 6, 11, 8, 12, 8, game.C_GOLD)
		game.ArtRect(&art, 4, 7, 8, 3, game.C_OUTLINE)
		game.ArtRect(&art, 5, 8, 6, 1, game.C_GOLD)
		game.ArtPixel(&art, 8, 8, game.C_GOLD_LIGHT)
		game.ArtPixel(&art, 8, 14, game.C_WHITE)
		return art
	case .WeatherTheStorm:
		art := game.DrawAlertIcon(.Environment)
		game.ArtPixel(&art, 11, 8, game.C_GOLD_LIGHT)
		game.ArtPixel(&art, 10, 9, game.C_GOLD_LIGHT)
		game.ArtPixel(&art, 9, 10, game.C_GOLD_LIGHT)
		game.ArtPixel(&art, 10, 11, game.C_GOLD_LIGHT)
		game.ArtPixel(&art, 9, 12, game.C_GOLD_LIGHT)
		game.ArtPixel(&art, 8, 13, game.C_GOLD_LIGHT)
		return art
	case .HundredHearths:
		art := game.ArtInit(16, 16)
		DrawSmallHouse(&art, 2, 9, game.C_ROOF)
		DrawSmallHouse(&art, 13, 9, game.C_ROOF)
		game.ArtTriangle(&art, 8, 1, 2, 7, 14, 7, game.C_OUTLINE)
		game.ArtTriangle(&art, 8, 3, 4, 6, 12, 6, game.C_ROOF)
		game.ArtTriangle(&art, 8, 3, 4, 6, 8, 6, game.C_ROOF_LIGHT)
		game.ArtRect(&art, 3, 7, 10, 8, game.C_OUTLINE)
		game.ArtRect(&art, 4, 8, 8, 6, game.C_STONE_DARK)
		game.ArtRect(&art, 4, 8, 8, 1, game.C_STONE_LIGHT)
		game.ArtRect(&art, 7, 10, 2, 4, game.C_OUTLINE)
		game.ArtRect(&art, 7, 11, 2, 3, game.C_WOOD_DARK)
		game.ArtPixel(&art, 5, 9, game.C_GOLD_LIGHT)
		game.ArtPixel(&art, 5, 10, game.C_GOLD)
		game.ArtPixel(&art, 10, 9, game.C_GOLD_LIGHT)
		game.ArtPixel(&art, 10, 10, game.C_GOLD)
		game.ArtPixel(&art, 9, 0, game.C_STONE_LIGHT)
		game.ArtPixel(&art, 10, 0, game.C_STONE)
		return art
	case .OnlineMatch:
		art := game.ArtInit(16, 16)
		DrawMiniCrown(&art, 1, 3)
		DrawMiniCrown(&art, 10, 3)
		game.ArtRect(&art, 6, 10, 4, 4, game.C_OUTLINE)
		game.ArtRect(&art, 7, 11, 2, 2, game.C_WATER_LIGHT)
		game.ArtPixel(&art, 7, 11, game.C_WHITE)
		game.ArtLine(&art, 5, 12, 6, 12, game.C_WATER)
		game.ArtLine(&art, 10, 12, 11, 12, game.C_WATER)
		return art
	case .OnlineHost:
		art := game.ArtInit(16, 16)
		game.ArtPixel(&art, 0, 3, game.C_ARCANE_GLOW)
		game.ArtPixel(&art, 1, 4, game.C_WATER_LIGHT)
		game.ArtPixel(&art, 15, 3, game.C_ARCANE_GLOW)
		game.ArtPixel(&art, 14, 4, game.C_WATER_LIGHT)
		game.ArtRect(&art, 2, 9, 12, 6, game.C_OUTLINE)
		game.ArtRect(&art, 3, 10, 10, 4, game.C_STONE_DARK)
		game.ArtRect(&art, 3, 10, 10, 1, game.C_STONE_LIGHT)
		game.ArtRect(&art, 6, 10, 4, 5, game.C_OUTLINE)
		game.ArtRect(&art, 7, 11, 2, 4, game.C_WATER_DARK)
		game.ArtPixel(&art, 8, 12, game.C_ARCANE_GLOW)
		game.ArtTriangle(&art, 8, 1, 4, 6, 12, 6, game.C_OUTLINE)
		game.ArtTriangle(&art, 8, 3, 6, 6, 10, 6, game.C_GOLD)
		game.ArtPixel(&art, 8, 3, game.C_GOLD_LIGHT)
		game.ArtTriangle(&art, 5, 3, 3, 6, 7, 6, game.C_OUTLINE)
		game.ArtTriangle(&art, 5, 4, 4, 6, 6, 6, game.C_GOLD)
		game.ArtTriangle(&art, 11, 3, 9, 6, 13, 6, game.C_OUTLINE)
		game.ArtTriangle(&art, 11, 4, 10, 6, 12, 6, game.C_GOLD)
		game.ArtRect(&art, 4, 6, 8, 3, game.C_OUTLINE)
		game.ArtRect(&art, 5, 7, 6, 1, game.C_GOLD)
		return art
	}
	return game.ArtInit(16, 16)
}

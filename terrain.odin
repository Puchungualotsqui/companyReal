package main

import rl "vendor:raylib"
import "core:mem"
import "core:math"
import "d32"

// Hash time scales below assume four simulation ticks per second.
#assert(TOWN_SIMULATION_STEP == 0.25)

TERRAIN_TILE_VARIANTS :: 8
TERRAIN_CHUNK_TILES :: 16
TERRAIN_CHUNK_PIXELS :: TERRAIN_CHUNK_TILES*PIXELS_PER_TILE
TERRAIN_CHUNK_CAPACITY :: 128
TERRAIN_CHUNK_GENERATION_BUDGET :: 8
TERRAIN_CHUNK_MIN_ZOOM : f32 : 8
TERRAIN_LOW_REFRESH_SECONDS :: 1.5
TERRAIN_SEED :: u64(0x5EED_7E44_A1)

// Terrain properties live in one table so a new tile is a single entry plus
// art. Passability, fire, food and water are read by the simulation.
TileDef :: struct {
	name:        cstring,
	moveCost:    d32.Value,
	wood:        d32.Value,
	food:        d32.Value,
	water:       d32.Value,
	fireRisk:    d32.Value,
	visionCover: d32.Value,
	buildable:   bool,
	passable:    bool,
}

TILE_DEFS := [TileType]TileDef{
	.Ocean = {"Ocean", d32.Value(d32.SCALE), d32.ZERO, d32.ZERO, d32.ZERO, d32.ZERO, d32.ZERO, false, false},
	.Lake = {"Lake", d32.Value(d32.SCALE), d32.ZERO, d32.ZERO, d32.ONE, d32.ZERO, d32.ZERO, false, false},
	.River = {"River", d32.Value(d32.SCALE), d32.ZERO, d32.ZERO, d32.Value(9*d32.SCALE/10), d32.ZERO, d32.ZERO, false, true},
	.Ice = {"Ice", d32.Value(115*d32.SCALE/100), d32.ZERO, d32.ZERO, d32.Value(4*d32.SCALE/10), d32.ZERO, d32.ZERO, false, true},
	.Marsh = {"Marsh", d32.Value(160*d32.SCALE/100), d32.Value(3*d32.SCALE/10), d32.Value(30*d32.SCALE/100), d32.HALF, d32.Value(35*d32.SCALE/100), d32.Value(12*d32.SCALE/10), true, true},
	.Sand = {"Sand", d32.Value(110*d32.SCALE/100), d32.ZERO, d32.Value(10*d32.SCALE/100), d32.ZERO, d32.ZERO, d32.ZERO, true, true},
	.Grassland = {"Grassland", d32.Value(d32.SCALE), d32.Value(d32.SCALE/10), d32.Value(60*d32.SCALE/100), d32.ZERO, d32.Value(70*d32.SCALE/100), d32.Value(d32.SCALE/10), true, true},
	.Plains = {"Plains", d32.Value(d32.SCALE), d32.Value(d32.SCALE/10), d32.Value(d32.SCALE), d32.ZERO, d32.Value(85*d32.SCALE/100), d32.ZERO, true, true},
	.Forest = {"Forest", d32.Value(135*d32.SCALE/100), d32.ONE, d32.Value(40*d32.SCALE/100), d32.ZERO, d32.ONE, d32.ONE, true, true},
	.Taiga = {"Taiga", d32.Value(140*d32.SCALE/100), d32.Value(8*d32.SCALE/10), d32.Value(20*d32.SCALE/100), d32.ZERO, d32.Value(70*d32.SCALE/100), d32.Value(9*d32.SCALE/10), true, true},
	.Steppe = {"Steppe", d32.Value(95*d32.SCALE/100), d32.ZERO, d32.Value(45*d32.SCALE/100), d32.ZERO, d32.Value(110*d32.SCALE/100), d32.ZERO, true, true},
	.Hill = {"Hill", d32.Value(140*d32.SCALE/100), d32.Value(2*d32.SCALE/10), d32.Value(20*d32.SCALE/100), d32.ZERO, d32.Value(40*d32.SCALE/100), d32.HALF, true, true},
	.Mountain = {"Mountain", d32.Value(d32.SCALE), d32.ZERO, d32.ZERO, d32.ZERO, d32.ZERO, d32.Value(14*d32.SCALE/10), false, false},
	.Desert = {"Desert", d32.Value(125*d32.SCALE/100), d32.ZERO, d32.Value(5*d32.SCALE/100), d32.ZERO, d32.Value(10*d32.SCALE/100), d32.ZERO, true, true},
	.Tundra = {"Tundra", d32.Value(130*d32.SCALE/100), d32.ZERO, d32.Value(10*d32.SCALE/100), d32.ZERO, d32.Value(20*d32.SCALE/100), d32.ZERO, true, true},
	.Ash = {"Ash", d32.Value(110*d32.SCALE/100), d32.ZERO, d32.Value(30*d32.SCALE/100), d32.ZERO, d32.ZERO, d32.ZERO, true, true},
	.Lava = {"Lava", d32.Value(d32.SCALE), d32.ZERO, d32.ZERO, d32.ZERO, d32.ZERO, d32.ZERO, false, false},
}

TileIsWater :: proc(kind: TileType) -> bool {
	return kind == .Ocean || kind == .Lake || kind == .River
}

TileIsDeepWater :: proc(kind: TileType) -> bool {
	return kind == .Ocean || kind == .Lake
}

TerrainChunk :: struct {
	texture:  rl.Texture2D,
	chunkX, chunkY: int,
	lastUsed: u64,
	revision: u64,
}

TerrainRenderer :: struct {
	lowTexture: rl.Texture2D,
	revision:   u64,
	lowDirty:   bool,
	lastLowTime: f32,
	chunks:     [dynamic]TerrainChunk,
	tiles:      [TileType][TERRAIN_TILE_VARIANTS]rl.Image,
	clock:      u64,
	generated:  int,
}

TerrainRendererInit :: proc(w: ^World) -> TerrainRenderer {
	renderer := TerrainRenderer{
		lowTexture = WorldCreateTerrainTexture(w),
		revision = w.terrainRevision,
		lastLowTime = w.simulationTime,
		chunks = make([dynamic]TerrainChunk, 0, TERRAIN_CHUNK_CAPACITY),
	}
	for kind in TileType {
		for variant in 0..<TERRAIN_TILE_VARIANTS {
			tile := DrawTerrainTile(kind, variant)
			renderer.tiles[kind][variant] = tile.image
		}
	}
	return renderer
}

TerrainRendererUpdate :: proc(w: ^World, renderer: ^TerrainRenderer) {
	if renderer.revision != w.terrainRevision {
		renderer.revision = w.terrainRevision
		renderer.lowDirty = true
	}
	// The low map is only used when zoomed out, so rebuilding it can wait; the
	// high-zoom chunks regenerate lazily per chunk instead.
	if !renderer.lowDirty do return
	if w.simulationTime-renderer.lastLowTime < TERRAIN_LOW_REFRESH_SECONDS do return
	renderer.lowDirty = false
	renderer.lastLowTime = w.simulationTime
	rl.UnloadTexture(renderer.lowTexture)
	renderer.lowTexture = WorldCreateTerrainTexture(w)
}

TerrainRendererDeinit :: proc(renderer: ^TerrainRenderer) {
	rl.UnloadTexture(renderer.lowTexture)
	TerrainChunksClear(renderer)
	delete(renderer.chunks)
	for kind in TileType {
		for variant in 0..<TERRAIN_TILE_VARIANTS {
			tile := renderer.tiles[kind][variant]
			if tile.data != nil do rl.UnloadImage(tile)
		}
	}
}

TerrainChunksClear :: proc(renderer: ^TerrainRenderer) {
	for &chunk in renderer.chunks {
		if chunk.texture.id != 0 do rl.UnloadTexture(chunk.texture)
	}
	clear(&renderer.chunks)
	renderer.clock = 0
}

TerrainRenderLow :: proc(renderer: ^TerrainRenderer, worldWidth, worldHeight: f32, firstCopyX, lastCopyX, firstCopyY, lastCopyY: int) {
	source := rl.Rectangle{0, 0, worldWidth, worldHeight}
	for copyX in firstCopyX ..< lastCopyX+1 {
		for copyY in firstCopyY ..< lastCopyY+1 {
			destination := rl.Rectangle{
				x = f32(copyX)*worldWidth,
				y = f32(copyY)*worldHeight,
				width = worldWidth,
				height = worldHeight,
			}
			rl.DrawTexturePro(renderer.lowTexture, source, destination, rl.Vector2{0, 0}, 0, rl.WHITE)
		}
	}
}

TerrainRenderChunks :: proc(w: ^World, renderer: ^TerrainRenderer, camera: rl.Camera2D, firstCopyX, lastCopyX, firstCopyY, lastCopyY: int) {
	worldWidth := f32(w.maxX)
	worldHeight := f32(w.maxY)
	chunkCountX := (int(w.maxX)+TERRAIN_CHUNK_TILES-1)/TERRAIN_CHUNK_TILES
	chunkCountY := (int(w.maxY)+TERRAIN_CHUNK_TILES-1)/TERRAIN_CHUNK_TILES
	if chunkCountX <= 0 || chunkCountY <= 0 do return
	renderer.generated = 0
	// Base layer: chunks that are still being generated fall back to the flat map.
	TerrainRenderLow(
		renderer,
		worldWidth,
		worldHeight,
		firstCopyX,
		lastCopyX,
		firstCopyY,
		lastCopyY,
	)

	halfViewWidth := f32(rl.GetScreenWidth())/(2*camera.zoom)
	halfViewHeight := f32(rl.GetScreenHeight())/(2*camera.zoom)
	viewMinX := camera.target.x-halfViewWidth
	viewMaxX := camera.target.x+halfViewWidth
	viewMinY := camera.target.y-halfViewHeight
	viewMaxY := camera.target.y+halfViewHeight
	source := rl.Rectangle{0, 0, TERRAIN_CHUNK_PIXELS, TERRAIN_CHUNK_PIXELS}

	for copyX in firstCopyX ..< lastCopyX+1 {
		offsetX := f32(copyX)*worldWidth
		firstChunkX := WorldFloor((viewMinX-offsetX)/f32(TERRAIN_CHUNK_TILES))
		lastChunkX := WorldFloor((viewMaxX-offsetX)/f32(TERRAIN_CHUNK_TILES))
		for copyY in firstCopyY ..< lastCopyY+1 {
			offsetY := f32(copyY)*worldHeight
			firstChunkY := WorldFloor((viewMinY-offsetY)/f32(TERRAIN_CHUNK_TILES))
			lastChunkY := WorldFloor((viewMaxY-offsetY)/f32(TERRAIN_CHUNK_TILES))
			for chunkY in firstChunkY ..= lastChunkY {
				for chunkX in firstChunkX ..= lastChunkX {
					texture, ready := TerrainEnsureChunk(
						w,
						renderer,
						WorldWrapCoordinate(chunkX, chunkCountX),
						WorldWrapCoordinate(chunkY, chunkCountY),
					)
					if !ready do continue
					destination := rl.Rectangle{
						x = offsetX+f32(chunkX*TERRAIN_CHUNK_TILES),
						y = offsetY+f32(chunkY*TERRAIN_CHUNK_TILES),
						width = TERRAIN_CHUNK_TILES,
						height = TERRAIN_CHUNK_TILES,
					}
					rl.DrawTexturePro(texture, source, destination, rl.Vector2{0, 0}, 0, rl.WHITE)
				}
			}
		}
	}
}

TerrainEnsureChunk :: proc(w: ^World, renderer: ^TerrainRenderer, chunkX, chunkY: int) -> (rl.Texture2D, bool) {
	renderer.clock += 1
	revision := WorldTerrainChunkRevision(w, chunkX, chunkY)
	for &chunk in renderer.chunks {
		if chunk.chunkX == chunkX && chunk.chunkY == chunkY {
			chunk.lastUsed = renderer.clock
			if chunk.revision == revision do return chunk.texture, true
			if renderer.generated >= TERRAIN_CHUNK_GENERATION_BUDGET {
				return chunk.texture, true
			}
			renderer.generated += 1
			rl.UnloadTexture(chunk.texture)
			chunk.texture = TerrainCreateChunkTexture(w, renderer, chunkX, chunkY)
			chunk.revision = revision
			return chunk.texture, true
		}
	}
	if renderer.generated >= TERRAIN_CHUNK_GENERATION_BUDGET do return {}, false
	renderer.generated += 1

	texture := TerrainCreateChunkTexture(w, renderer, chunkX, chunkY)
	if len(renderer.chunks) >= TERRAIN_CHUNK_CAPACITY {
		oldest := 0
		for chunk, index in renderer.chunks {
			if chunk.lastUsed < renderer.chunks[oldest].lastUsed do oldest = index
		}
		rl.UnloadTexture(renderer.chunks[oldest].texture)
		renderer.chunks[oldest] = TerrainChunk{
			texture = texture,
			chunkX = chunkX,
			chunkY = chunkY,
			lastUsed = renderer.clock,
			revision = revision,
		}
		return texture, true
	}

	append(&renderer.chunks, TerrainChunk{
		texture = texture,
		chunkX = chunkX,
		chunkY = chunkY,
		lastUsed = renderer.clock,
		revision = revision,
	})
	return texture, true
}

TerrainCreateChunkTexture :: proc(w: ^World, renderer: ^TerrainRenderer, chunkX, chunkY: int) -> rl.Texture2D {
	worldWidth := int(w.maxX)
	worldHeight := int(w.maxY)
	image := rl.GenImageColor(TERRAIN_CHUNK_PIXELS, TERRAIN_CHUNK_PIXELS, rl.BLACK)
	defer rl.UnloadImage(image)
	dst := cast([^]u8)image.data
	rowBytes := PIXELS_PER_TILE*4

	for tileY in 0..<TERRAIN_CHUNK_TILES {
		for tileX in 0..<TERRAIN_CHUNK_TILES {
			worldX := min(chunkX*TERRAIN_CHUNK_TILES+tileX, worldWidth-1)
			worldY := min(chunkY*TERRAIN_CHUNK_TILES+tileY, worldHeight-1)
			kind := w.ground[worldX][worldY].type
			variant := int(WorldNoiseHash(worldX, worldY, TERRAIN_SEED)*TERRAIN_TILE_VARIANTS)
			if variant >= TERRAIN_TILE_VARIANTS do variant = TERRAIN_TILE_VARIANTS-1
			tileImage := renderer.tiles[kind][variant]
			src := cast([^]u8)tileImage.data
			pixelX := tileX*PIXELS_PER_TILE
			pixelY := tileY*PIXELS_PER_TILE
			for row in 0..<PIXELS_PER_TILE {
				offset := ((pixelY+row)*TERRAIN_CHUNK_PIXELS+pixelX)*4
				mem.copy(rawptr(&dst[offset]), rawptr(&src[row*rowBytes]), rowBytes)
			}
			TerrainDitherTileEdges(dst, w, worldX, worldY, pixelX, pixelY)
		}
	}

	texture := rl.LoadTextureFromImage(image)
	rl.SetTextureFilter(texture, .POINT)
	return texture
}

// Softens the hard tile boundary by speckling the neighbour's ground colour into
// this tile, so grass/sand/water transitions read organically instead of as a
// 16-pixel staircase.
TerrainDitherTileEdges :: proc(dst: [^]u8, w: ^World, worldX, worldY, pixelX, pixelY: int) {
	worldWidth := int(w.maxX)
	worldHeight := int(w.maxY)
	kind := w.ground[worldX][worldY].type
	neighbourOffsets := [4][2]int{{0, -1}, {1, 0}, {0, 1}, {-1, 0}}

	for offset, side in neighbourOffsets {
		neighbourX := WorldWrapCoordinate(worldX+offset[0], worldWidth)
		neighbourY := WorldWrapCoordinate(worldY+offset[1], worldHeight)
		neighbourKind := w.ground[neighbourX][neighbourY].type
		if neighbourKind == kind do continue

		color := WorldTileColor(neighbourKind)
		for along in 0..<PIXELS_PER_TILE {
			for depth in 0..<2 {
				if WorldNoiseHash(
					worldX*PIXELS_PER_TILE+along,
					worldY*PIXELS_PER_TILE+depth+side*PIXELS_PER_TILE,
					TERRAIN_SEED+7,
				) > 0.5-f32(depth)*0.25 {
					continue
				}

				px, py: int
				switch side {
				case 0:
					px = pixelX+along
					py = pixelY+depth
				case 1:
					px = pixelX+PIXELS_PER_TILE-1-depth
					py = pixelY+along
				case 2:
					px = pixelX+along
					py = pixelY+PIXELS_PER_TILE-1-depth
				case 3:
					px = pixelX+depth
					py = pixelY+along
				}
				index := (py*TERRAIN_CHUNK_PIXELS+px)*4
				dst[index+0] = color[0]
				dst[index+1] = color[1]
				dst[index+2] = color[2]
				dst[index+3] = color[3]
			}
		}
	}
}

WorldTileColor :: proc(tileType: TileType) -> rl.Color {
	switch tileType {
	case .Ocean:
		return rl.Color{38, 72, 104, 255}
	case .Lake:
		return rl.Color{64, 124, 148, 255}
	case .River:
		return rl.Color{78, 133, 155, 255}
	case .Ice:
		return rl.Color{196, 224, 238, 255}
	case .Marsh:
		return rl.Color{74, 104, 76, 255}
	case .Sand:
		return rl.Color{215, 194, 140, 255}
	case .Grassland:
		return rl.Color{100, 128, 88, 255}
	case .Plains:
		return rl.Color{126, 151, 88, 255}
	case .Forest:
		return rl.Color{52, 100, 66, 255}
	case .Taiga:
		return rl.Color{42, 76, 64, 255}
	case .Steppe:
		return rl.Color{146, 152, 92, 255}
	case .Hill:
		return rl.Color{126, 131, 110, 255}
	case .Mountain:
		return rl.Color{104, 106, 110, 255}
	case .Desert:
		return rl.Color{191, 154, 95, 255}
	case .Tundra:
		return rl.Color{142, 150, 142, 255}
	case .Ash:
		return rl.Color{86, 80, 78, 255}
	case .Lava:
		return rl.Color{196, 78, 48, 255}
	}
	unreachable()
}

WorldCreateTerrainTexture :: proc(w: ^World) -> rl.Texture2D {
	worldWidth := int(w.maxX)
	worldHeight := int(w.maxY)
	image := rl.GenImageColor(i32(worldWidth), i32(worldHeight), rl.BLACK)
	defer rl.UnloadImage(image)

	for x in 0..<worldWidth {
		for y in 0..<worldHeight {
			rl.ImageDrawPixel(&image, i32(x), i32(y), WorldTileColor(w.ground[x][y].type))
		}
	}

	texture := rl.LoadTextureFromImage(image)
	rl.SetTextureFilter(texture, .POINT)
	return texture
}

DrawTerrainTile :: proc(kind: TileType, variant: int) -> Art {
	art := ArtInit(PIXELS_PER_TILE, PIXELS_PER_TILE)
	base := WorldTileColor(kind)
	light := CShade(base, 1.06)
	highlight := CShade(base, 1.11)
	soft := CShade(base, 0.96)
	dark := CShade(base, 0.9)
	ArtRect(&art, 0, 0, PIXELS_PER_TILE, PIXELS_PER_TILE, base)
	seed := TERRAIN_SEED+u64(variant)*7919+u64(kind)*1319

	switch kind {
	case .Ocean, .Lake, .River:
		wave := CShade(base, 1.11)
		for i in 0..<2 {
			x := int(WorldNoiseHash(i, variant, seed)*13)
			y := int(WorldNoiseHash(variant, i, seed+1)*15)
			length := 2+int(WorldNoiseHash(i, variant, seed+2)*3)
			ArtRect(&art, x, y, length, 1, wave)
			ArtPixel(&art, x+1, y+1, soft)
		}
		ArtPixel(
			&art,
			int(WorldNoiseHash(variant, 3, seed)*PIXELS_PER_TILE),
			int(WorldNoiseHash(3, variant, seed+1)*PIXELS_PER_TILE),
			soft,
		)

	case .Ice:
		crack := CShade(base, 1.18)
		ArtLine(&art, 2, 3, 7, 8, crack)
		ArtLine(&art, 7, 8, 12, 6, crack)
		ArtLine(&art, 9, 1, 12, 5, highlight)
		ArtPixel(&art, 4, 12, crack)
		ArtPixel(&art, 11, 11, highlight)

	case .Marsh:
		TerrainSpeckles(&art, variant, seed, light, dark)
		for i in 0..<3 {
			x := int(WorldNoiseHash(i+21, variant, seed)*12)
			y := 2+int(WorldNoiseHash(variant, i+21, seed+1)*12)
			ArtRect(&art, x, y, 3, 1, highlight)
			ArtPixel(&art, x, y+1, dark)
		}

	case .Sand:
		TerrainSpeckles(&art, variant, seed, light, soft)
		for i in 0..<2 {
			x := int(WorldNoiseHash(i+51, variant, seed)*13)
			y := int(WorldNoiseHash(variant, i+51, seed+1)*15)
			ArtRect(&art, x, y, 2, 1, soft)
		}

	case .Grassland:
		TerrainSpeckles(&art, variant, seed, light, dark)
		for i in 0..<3 {
			x := int(WorldNoiseHash(i+31, variant, seed)*15)
			y := int(WorldNoiseHash(variant, i+31, seed+1)*14)
			ArtRect(&art, x, y, 1, 2, light)
		}

	case .Plains:
		TerrainSpeckles(&art, variant, seed, light, dark)
		for i in 0..<4 {
			x := 1+int(WorldNoiseHash(i+41, variant, seed)*13)
			y := 1+int(WorldNoiseHash(variant, i+41, seed+1)*13)
			ArtRect(&art, x, y, 1, 2, highlight)
		}

	case .Forest:
		for i in 0..<4 {
			cx := 2+int(WorldNoiseHash(i+61, variant, seed)*12)
			cy := 2+int(WorldNoiseHash(variant, i+61, seed+1)*12)
			radius := 1+int(WorldNoiseHash(i, i+variant, seed+2)*3)
			ArtCircle(&art, cx, cy, radius, light)
			ArtPixel(&art, cx, cy, highlight)
			ArtPixel(&art, cx+radius, cy+1, dark)
		}
		TerrainSpeckles(&art, variant, seed, light, dark)

	case .Taiga:
		for i in 0..<5 {
			cx := 2+int(WorldNoiseHash(i+63, variant, seed)*12)
			cy := 3+int(WorldNoiseHash(variant, i+63, seed+1)*10)
			ArtRect(&art, cx, cy, 1, 3, dark)
			ArtRect(&art, cx-1, cy, 3, 1, light)
			ArtRect(&art, cx-2, cy+1, 5, 1, light)
			ArtPixel(&art, cx, cy-1, highlight)
		}
		TerrainSpeckles(&art, variant, seed, light, dark)

	case .Steppe:
		TerrainSpeckles(&art, variant, seed, light, soft)
		for i in 0..<3 {
			x := int(WorldNoiseHash(i+83, variant, seed)*10)
			y := 2+int(WorldNoiseHash(variant, i+83, seed+1)*12)
			ArtRect(&art, x, y, 3, 1, light)
			ArtPixel(&art, x+3, y-1, soft)
		}

	case .Hill:
		TerrainSpeckles(&art, variant, seed, light, dark)
		for i in 0..<2 {
			x := 1+int(WorldNoiseHash(i+71, variant, seed)*12)
			y := 1+int(WorldNoiseHash(variant, i+71, seed+1)*13)
			ArtRect(&art, x, y, 3, 2, light)
			ArtRect(&art, x, y+2, 3, 1, dark)
			ArtPixel(&art, x+1, y, highlight)
		}

	case .Mountain:
		TerrainSpeckles(&art, variant, seed, light, dark)
		for i in 0..<2 {
			x := 1+int(WorldNoiseHash(i+91, variant, seed)*10)
			y := 2+int(WorldNoiseHash(variant, i+91, seed+1)*9)
			ArtRect(&art, x, y, 4, 4, light)
			ArtRect(&art, x+1, y+4, 3, 1, dark)
			ArtPixel(&art, x+1, y, highlight)
			ArtPixel(&art, x+2, y, highlight)
			ArtPixel(&art, x+1, y+3, soft)
		}

	case .Desert:
		TerrainSpeckles(&art, variant, seed, light, soft)
		for i in 0..<2 {
			x := int(WorldNoiseHash(i+81, variant, seed)*13)
			y := 2+int(WorldNoiseHash(variant, i+81, seed+1)*12)
			ArtPixel(&art, x, y, light)
			ArtPixel(&art, x+2, y+1, soft)
		}

	case .Tundra:
		TerrainSpeckles(&art, variant, seed, light, dark)
		for i in 0..<3 {
			x := int(WorldNoiseHash(i+93, variant, seed)*13)
			y := int(WorldNoiseHash(variant, i+93, seed+1)*13)
			ArtPixel(&art, x, y, highlight)
			ArtPixel(&art, x+1, y+1, dark)
		}

	case .Ash:
		TerrainSpeckles(&art, variant, seed, light, dark)
		for i in 0..<2 {
			x := int(WorldNoiseHash(i+95, variant, seed)*13)
			y := int(WorldNoiseHash(variant, i+95, seed+1)*13)
			ArtPixel(&art, x, y, rl.Color{196, 112, 58, 170})
		}
		ArtRect(&art, 3, 11, 4, 1, dark)

	case .Lava:
		vein := CShade(base, 1.55)
		ArtLine(&art, 0, 5, 7, 8, vein)
		ArtLine(&art, 7, 8, 13, 4, vein)
		ArtLine(&art, 4, 0, 8, 7, highlight)
		ArtPixel(&art, 10, 12, vein)
		ArtPixel(&art, 2, 13, highlight)
	}
	return art
}

TerrainSpeckles :: proc(art: ^Art, variant: int, seed: u64, light, dark: rl.Color) {
	for i in 0..<9 {
		x := int(WorldNoiseHash(i, variant, seed)*PIXELS_PER_TILE)
		y := int(WorldNoiseHash(variant, i, seed+1)*PIXELS_PER_TILE)
		color := light
		if WorldNoiseHash(x, y, seed+2) < 0.55 do color = dark
		ArtPixel(art, x, y, color)
	}
}

// --- temporary terrain ----------------------------------------------------

// Ice and flood live outside the ground grid so the original biome is restored
// when the effect ends. hazardTile maps a tile to its cell for O(1) lookups.
HAZARD_CAPACITY :: 4096
// Drowning follows the same rule as every other environmental hit: a share of
// the body's own maximum health. It used to be an absolute 8 hit points per
// second, which killed a 15-hit-point villager in under two seconds while a
// giant needed twelve, so a single flood centred on a town deleted its
// labour force and spared its army. At six percent per second every body has
// the same sixteen seconds to leave the water, and a flood that lasts longer
// than that is the flood that kills.
FLOOD_DROWN_DAMAGE_PERCENT_PER_SECOND :: 6

IceStage :: enum {
	Solid,
	Cracked,
	Patchy,
	Slush,
}

HazardKind :: enum {
	None,
	Ice,
	Flood,
}

HazardCell :: struct {
	x, y:      int,
	kind:      HazardKind,
	remaining: d32.Value,
	duration:  d32.Value,
	seed:      u64,
	stage:     IceStage,
}

HazardIceStage :: proc(x, y: int, remaining, duration: d32.Value) -> IceStage {
	ratio: f32 = 1
	if duration > d32.ZERO do ratio = PositionToF32(d32.Div(remaining, duration))
	adjusted := ratio+(WorldNoiseHash(x, y, 0x1CE5)-0.5)*0.18
	stage := IceStage.Solid
	if adjusted < 0.65 do stage = .Cracked
	if adjusted < 0.4 do stage = .Patchy
	if adjusted < 0.18 do stage = .Slush
	return stage
}

WorldHazardSlotAt :: proc(w: ^World, x, y: int) -> int {
	worldWidth := int(w.maxX)
	worldHeight := int(w.maxY)
	if worldWidth <= 0 || worldHeight <= 0 || len(w.hazardTile) == 0 do return -1
	wrappedX := WorldWrapCoordinate(x, worldWidth)
	wrappedY := WorldWrapCoordinate(y, worldHeight)
	return int(w.hazardTile[wrappedX*worldHeight+wrappedY])
}

WorldHazardKindAt :: proc(w: ^World, x, y: int) -> (HazardKind, bool) {
	slot := WorldHazardSlotAt(w, x, y)
	if slot < 0 || slot >= HAZARD_CAPACITY || !w.hazardUsed[slot] do return .None, false
	return w.hazardCells.kind[slot], true
}

@(private = "file")
WorldHazardSpawnCell :: proc(
	w: ^World,
	tileX, tileY: int,
	kind: HazardKind,
	duration: d32.Value,
	seed: u64,
) -> int {
	worldWidth := int(w.maxX)
	worldHeight := int(w.maxY)
	if worldWidth <= 0 || worldHeight <= 0 || len(w.hazardTile) == 0 do return -1
	wrappedX := WorldWrapCoordinate(tileX, worldWidth)
	wrappedY := WorldWrapCoordinate(tileY, worldHeight)
	index := wrappedX*worldHeight+wrappedY
	if w.hazardTile[index] >= 0 do return -1

	slot := -1
	for step in 0..<HAZARD_CAPACITY {
		candidate := (w.hazardCursor+step)%HAZARD_CAPACITY
		if !w.hazardUsed[candidate] {
			slot = candidate
			break
		}
	}
	if slot < 0 do return -1

	w.hazardCells.x[slot] = wrappedX
	w.hazardCells.y[slot] = wrappedY
	w.hazardCells.kind[slot] = kind
	w.hazardCells.remaining[slot] = duration
	w.hazardCells.duration[slot] = duration
	w.hazardCells.seed[slot] = seed
	w.hazardCells.stage[slot] = .Solid
	w.hazardUsed[slot] = true
	w.hazardCursor = (slot+1)%HAZARD_CAPACITY
	w.hazardTile[index] = i32(slot)
	FlowMaskRepairTile(w, index)
	return slot
}

@(private = "file")
WorldHazardDespawn :: proc(w: ^World, slot: int) {
	if slot < 0 || slot >= HAZARD_CAPACITY || !w.hazardUsed[slot] do return
	x := w.hazardCells.x[slot]
	y := w.hazardCells.y[slot]
	worldHeight := int(w.maxY)
	index := x*worldHeight+y
	if index >= 0 && index < len(w.hazardTile) && int(w.hazardTile[index]) == slot {
		w.hazardTile[index] = -1
	}

	if w.hazardCells.kind[slot] == .Ice {
		for _ in 0..<4 {
			ParticleSpawn(w, Particle{
				x = f32(x)+PRandom(w),
				y = f32(y)+PRandom(w),
				z = 0.1,
				vx = (PRandom(w)-0.5)*0.5,
				vy = (PRandom(w)-0.5)*0.5,
				vz = PRandomRange(w, 0.4, 1.1),
				life = PRandomRange(w, 0.3, 0.7),
				size = PRandomRange(w, 0.08, 0.16),
				drag = 2,
				gravity = 3,
				kind = .Spark,
				tint = rl.Color{208, 242, 255, 255},
			})
		}
	} else if w.hazardCells.kind[slot] == .Flood {
		WorldTerrainFloodEnrich(w, x, y)
		ParticleSpawn(w, Particle{
			x = f32(x)+PRandom(w),
			y = f32(y)+PRandom(w),
			z = 0.1,
			vx = (PRandom(w)-0.5)*0.6,
			vy = (PRandom(w)-0.5)*0.6,
			vz = PRandomRange(w, 0.4, 1.4),
			life = PRandomRange(w, 0.3, 0.8),
			size = PRandomRange(w, 0.10, 0.22),
			drag = 1.5,
			gravity = 5,
			kind = .Splash,
			tint = rl.Color{196, 226, 240, 255},
		})
	}
	w.hazardUsed[slot] = false
	if index >= 0 && index < len(w.hazardTile) do FlowMaskRepairTile(w, index)
}

WorldHazardSpawnCircle :: proc(
	w: ^World,
	centerX, centerY, radius: d32.Value,
	kind: HazardKind,
	minDuration, maxDuration: d32.Value,
	salt: u64,
) {
	worldWidth := int(w.maxX)
	worldHeight := int(w.maxY)
	if worldWidth <= 0 || worldHeight <= 0 || radius <= d32.ZERO do return
	tileCenterX := PositionTile(centerX, worldWidth)
	tileCenterY := PositionTile(centerY, worldHeight)
	radiusRaw := i64(d32.Raw(radius))
	radiusSquared := radiusRaw*radiusRaw
	reach := int((radiusRaw+d32.SCALE-1)/d32.SCALE)
	spawned := 0
	for offsetX in -reach..=reach {
		for offsetY in -reach..=reach {
			offsetSquared := i128(offsetX*offsetX+offsetY*offsetY)*i128(d32.SCALE*d32.SCALE)
			if offsetSquared > i128(radiusSquared) do continue
			tileX := WorldWrapCoordinate(tileCenterX+offsetX, worldWidth)
			tileY := WorldWrapCoordinate(tileCenterY+offsetY, worldHeight)
			index := tileX*worldHeight+tileY

			if slot := w.tileBuilding[index]; slot >= 0 && slot < BUILDING_CAPACITY && w.buildingUsed[slot] {
				continue
			}
			if kind == .Flood {
				tile := w.ground[tileX][tileY].type
				if TileIsWater(tile) || tile == .Ice do continue
				WorldFireExtinguishAt(w, tileX, tileY)
			}

			roll := d32.FromRatio(i32(WorldNoiseHashInt(tileX, tileY, salt)), 1_000_000)
			duration := d32.Add(minDuration, d32.Mul(roll, d32.Sub(maxDuration, minDuration)))
			if WorldHazardSpawnCell(w, tileX, tileY, kind, duration, salt+u64(tileX*31+tileY)) >= 0 {
				spawned += 1
			}
		}
	}
	if spawned == 0 do return

	w.navigationRevision += 1
	w.pathRevision += 1
	effectX := PositionToF32(centerX)
	effectY := PositionToF32(centerY)
	effectRadius := PositionToF32(radius)
	for _ in 0..<20 {
		angle := PRandom(w)*6.2831853
		distance := effectRadius*math.sqrt(PRandom(w))*0.8
		x := effectX+math.cos(angle)*distance
		y := effectY+math.sin(angle)*distance
		if kind == .Flood {
			ParticleSpawn(w, Particle{
				x = x,
				y = y,
				z = 0.15,
				vx = math.cos(angle)*PRandomRange(w, 0.4, 1.4),
				vy = math.sin(angle)*PRandomRange(w, 0.4, 1.4),
				vz = PRandomRange(w, 0.6, 2.0),
				life = PRandomRange(w, 0.4, 0.9),
				size = PRandomRange(w, 0.10, 0.24),
				drag = 1.6,
				gravity = 6,
				kind = .Splash,
				tint = rl.Color{196, 226, 240, 255},
			})
		} else {
			ParticleSpawn(w, Particle{
				x = x,
				y = y,
				z = PRandomRange(w, 0.2, 0.8),
				vx = math.cos(angle)*PRandomRange(w, 0.2, 1.0),
				vy = math.sin(angle)*PRandomRange(w, 0.2, 1.0),
				vz = PRandomRange(w, 0.3, 1.3),
				life = PRandomRange(w, 0.4, 1.1),
				size = PRandomRange(w, 0.08, 0.18),
				drag = 1.5,
				gravity = 1.5,
				kind = .Spark,
				tint = rl.Color{208, 242, 255, 255},
			})
			if WorldNoiseHash(int(x), int(y), salt+9) < 0.5 {
				ParticleSpawn(w, Particle{
					x = x,
					y = y,
					z = PRandomRange(w, 0.2, 0.8),
					vx = (PRandom(w)-0.5)*0.3,
					vy = (PRandom(w)-0.5)*0.3,
					vz = PRandomRange(w, 0.2, 0.7),
					life = PRandomRange(w, 0.7, 1.4),
					size = PRandomRange(w, 0.28, 0.5),
					drag = 1.4,
					gravity = -0.2,
					kind = .Dust,
					tint = rl.Color{188, 230, 248, 175},
				})
			}
		}
	}
}

WorldHazardUpdate :: proc(w: ^World, deltaTime: f32) {
	step := PositionFromF32(deltaTime)
	changed := false
	for slot in 0..<HAZARD_CAPACITY {
		if !w.hazardUsed[slot] do continue
		w.hazardCells.remaining[slot] = max(d32.Sub(w.hazardCells.remaining[slot], step), d32.ZERO)
		if w.hazardCells.remaining[slot] <= d32.ZERO {
			WorldHazardDespawn(w, slot)
			changed = true
			continue
		}

		tileX := w.hazardCells.x[slot]
		tileY := w.hazardCells.y[slot]
		if w.hazardCells.kind[slot] == .Ice {
			stage := HazardIceStage(
				tileX,
				tileY,
				w.hazardCells.remaining[slot],
				w.hazardCells.duration[slot],
			)
			if stage != w.hazardCells.stage[slot] {
				w.hazardCells.stage[slot] = stage
				ParticleSpawn(w, Particle{
					x = f32(tileX)+PRandom(w),
					y = f32(tileY)+PRandom(w),
					z = 0.2,
					vx = (PRandom(w)-0.5)*0.8,
					vy = (PRandom(w)-0.5)*0.8,
					vz = PRandomRange(w, 0.6, 1.6),
					life = PRandomRange(w, 0.4, 0.9),
					size = PRandomRange(w, 0.07, 0.13),
					drag = 0.8,
					gravity = 18,
					bounce = 0.2,
					kind = .StoneChip,
					tint = rl.Color{214, 244, 255, 255},
				})
				for _ in 0..<4 {
					ParticleSpawn(w, Particle{
						x = f32(tileX)+PRandom(w),
						y = f32(tileY)+PRandom(w),
						z = 0.15,
						vx = (PRandom(w)-0.5)*0.7,
						vy = (PRandom(w)-0.5)*0.7,
						vz = PRandomRange(w, 0.4, 1.2),
						life = PRandomRange(w, 0.3, 0.7),
						size = PRandomRange(w, 0.07, 0.15),
						drag = 2,
						gravity = 4,
						kind = .Spark,
						tint = rl.Color{202, 238, 255, 255},
					})
				}
			}
		} else if WorldNoiseHash(slot, int(WorldCurrentTick(w)/2*3+WorldCurrentTick(w)%2), 0xA31D) < 0.12 {
			ParticleSpawn(w, Particle{
				x = f32(tileX)+PRandom(w),
				y = f32(tileY)+PRandom(w),
				z = 0.05,
				vx = 0,
				vy = 0,
				vz = PRandomRange(w, 0.2, 0.5),
				life = PRandomRange(w, 0.25, 0.5),
				size = PRandomRange(w, 0.08, 0.16),
				drag = 1,
				gravity = 3,
				kind = .Splash,
				tint = rl.Color{196, 226, 240, 255},
			})
		}
	}
	if changed {
		w.navigationRevision += 1
		w.pathRevision += 1
	}

	for unitSlot in 0..<w.unitHighWater {
		if !w.unitUsed[unitSlot] || w.units.type[unitSlot] == nil do continue
		if UnitHiddenInside(w, unitSlot) do continue
		unitType := w.units.type[unitSlot]
		kingdom := w.units.kingdome[unitSlot]
		if UnitCanCrossWater(w, unitType, kingdom) do continue
		tileX := UnitTileX(w, unitSlot)
		tileY := UnitTileY(w, unitSlot)
		tileIndex := tileX*int(w.maxY)+tileY
		if slot := w.tileBuilding[tileIndex]; slot >= 0 && w.buildingUsed[slot] do continue
		hazardKind, hasHazard := WorldHazardKindAt(w, tileX, tileY)
		if hasHazard && hazardKind == .Ice do continue
		drowning := hasHazard && hazardKind == .Flood
		if !hasHazard {
			tile := w.ground[tileX][tileY].type
			drowning = TileIsDeepWater(tile)
		}
		if drowning {
			UnitApplyDamage(
				w,
				unitSlot,
				d32.Mul(
					d32.Mul(
						UnitMaxHealth(w, unitSlot),
						d32.FromRatio(FLOOD_DROWN_DAMAGE_PERCENT_PER_SECOND, 100),
					),
					step,
				),
				w.units.x[unitSlot],
				w.units.y[unitSlot],
				.Drowning,
				DamageOrigin{kind = .Environment},
			)
		}
	}
}

// --- terrain aftermath ------------------------------------------------------

// Scars are persistent terrain changes with a recovery timer. They are the
// world's memory: burned forest, silted floodplains, dry riverbeds, frozen
// lakes and cooled lava fields all revert or settle over time.
TerrainScar :: enum u8 {
	None,
	Scorched,
	Enriched,
	Parched,
	Frozen,
	Volcanic,
	Cleft,
}

LAVA_DAMAGE_PER_SECOND :: d32.Value(45*d32.SCALE)
SCORCHED_MIN_SECONDS :: 90
SCORCHED_MAX_SECONDS :: 180
ENRICHED_SECONDS :: 240
PARCHED_MIN_SECONDS :: 75
PARCHED_MAX_SECONDS :: 165
FROZEN_MIN_SECONDS :: 210
FROZEN_MAX_SECONDS :: 390
VOLCANIC_MIN_SECONDS :: 30
VOLCANIC_MAX_SECONDS :: 70
CLEFT_MIN_SECONDS :: 90
CLEFT_MAX_SECONDS :: 150

TerrainScarName :: proc(scar: TerrainScar) -> cstring {
	switch scar {
	case .None:
		return ""
	case .Scorched:
		return "Scorched"
	case .Enriched:
		return "Silted"
	case .Parched:
		return "Parched"
	case .Frozen:
		return "Frozen"
	case .Volcanic:
		return "Volcanic"
	case .Cleft:
		return "Fractured"
	}
	unreachable()
}

TerrainScarDescription :: proc(scar: TerrainScar) -> cstring {
	switch scar {
	case .None:
		return ""
	case .Scorched:
		return "Ash where the forest stood. Green returns, but slowly, and not the same."
	case .Enriched:
		return "Silt left by the flood: the soil is richer, and stays so."
	case .Parched:
		return "Thirst cracked the ground. The rain remembers how to heal it."
	case .Frozen:
		return "The cold holds the land in glass until warmth loosens its grip."
	case .Volcanic:
		return "New stone still glowing. It kills until it cools into ash."
	case .Cleft:
		return "The tremor left a wound. In time its edges settle into hills."
	}
	unreachable()
}

TerrainScarOverlayColor :: proc(scar: TerrainScar) -> rl.Color {
	switch scar {
	case .None:
		return rl.Color{0, 0, 0, 0}
	case .Scorched:
		return rl.Color{74, 58, 48, 255}
	case .Enriched:
		return rl.Color{120, 196, 106, 255}
	case .Parched:
		return rl.Color{216, 184, 112, 255}
	case .Frozen:
		return rl.Color{196, 232, 252, 255}
	case .Volcanic:
		return rl.Color{255, 112, 54, 255}
	case .Cleft:
		return rl.Color{150, 128, 106, 255}
	}
	unreachable()
}

WorldScarInRect :: proc(
	w: ^World,
	x, y, width, height: int,
	kinds: bit_set[TerrainScar],
) -> bool {
	worldWidth := int(w.maxX)
	worldHeight := int(w.maxY)
	if worldWidth <= 0 || worldHeight <= 0 || width <= 0 || height <= 0 do return false
	for tileX in x ..< x+width {
		wrappedX := WorldWrapCoordinate(tileX, worldWidth)
		for tileY in y ..< y+height {
			wrappedY := WorldWrapCoordinate(tileY, worldHeight)
			if w.ground[wrappedX][wrappedY].scar in kinds do return true
		}
	}
	return false
}

// All permanent terrain mutation funnels through here so the renderer, cached
// water access, coastal checks and navigation are invalidated together.
WorldTerrainTransform :: proc(
	w: ^World,
	x, y: int,
	to: TileType,
	scar: TerrainScar,
	seconds: d32.Value,
) -> bool {
	worldWidth := int(w.maxX)
	worldHeight := int(w.maxY)
	if worldWidth <= 0 || worldHeight <= 0 || scar == .None do return false
	if len(w.tileBuilding) == 0 do return false

	wrappedX := WorldWrapCoordinate(x, worldWidth)
	wrappedY := WorldWrapCoordinate(y, worldHeight)
	index := wrappedX*worldHeight+wrappedY
	if index < 0 || index >= len(w.tileBuilding) do return false
	if w.tileBuilding[index] >= 0 do return false
	if _, hasHazard := WorldHazardKindAt(w, wrappedX, wrappedY); hasHazard do return false

	tile := &w.ground[wrappedX][wrappedY]
	original := tile.type
	// Silt is permanent, so a later scar reverts to the enriched type rather
	// than the pre-flood one.
	if tile.scar != .None && tile.scar != .Enriched do original = tile.scarFrom
	wasScarred := tile.scar != .None

	lifetime := seconds
	if tile.type == to && tile.scar == scar {
		tile.scarTimer = max(tile.scarTimer, lifetime)
		return true
	}

	tile.scarFrom = original
	tile.scar = scar
	tile.scarTimer = lifetime
	if tile.type != to do WorldTileSet(w, wrappedX, wrappedY, to)
	if to == .Lava do WorldDecorationClearRect(w, wrappedX, wrappedY, 1, 1)
	if !wasScarred do append(&w.scarTiles, i32(index))
	TerrainScarBurst(w, wrappedX, wrappedY, scar)
	return true
}

TerrainScarBurst :: proc(w: ^World, x, y: int, scar: TerrainScar) {
	count := 3
	switch scar {
	case .Scorched:
		count = 8
	case .Enriched:
		count = 6
	case .Parched:
		count = 6
	case .Frozen:
		count = 8
	case .Volcanic:
		count = 10
	case .Cleft:
		count = 8
	case .None:
		return
	}
	for _ in 0..<count {
		angle := PRandom(w)*6.2831853
		spread := PRandomRange(w, 0.15, 0.45)
		particle := Particle{
			x = f32(x)+0.5+math.cos(angle)*spread,
			y = f32(y)+0.5+math.sin(angle)*spread,
			z = PRandomRange(w, 0.15, 0.6),
			vx = math.cos(angle)*PRandomRange(w, 0.3, 1.1),
			vy = math.sin(angle)*PRandomRange(w, 0.3, 1.1),
			vz = PRandomRange(w, 0.3, 1.2),
			life = PRandomRange(w, 0.5, 1.3),
			size = PRandomRange(w, 0.10, 0.26),
			drag = 1.4,
			gravity = 2.5,
			kind = .Dust,
			tint = rl.Color{210, 200, 180, 210},
		}
		switch scar {
		case .Scorched:
			particle.kind = .Ash
			particle.gravity = -0.3
			particle.tint = rl.Color{102, 96, 92, 215}
		case .Enriched:
			particle.kind = .Spark
			particle.gravity = 3
			particle.tint = rl.Color{140, 214, 120, 220}
		case .Parched:
			particle.kind = .Dust
			particle.tint = rl.Color{218, 190, 132, 200}
		case .Frozen:
			particle.kind = .Spark
			particle.gravity = 4
			particle.tint = rl.Color{206, 240, 255, 255}
		case .Volcanic:
			particle.kind = .Ember
			particle.vz = PRandomRange(w, 0.8, 2.2)
			particle.gravity = -0.4
			particle.tint = rl.Color{255, 150, 64, 255}
		case .Cleft:
			particle.kind = .StoneChip
			particle.gravity = 8
			particle.tint = rl.Color{176, 156, 132, 255}
		case .None:
		}
		ParticleSpawn(w, particle)
	}
}

TerrainScarDecayFactor :: proc(scar: TerrainScar, season: Season, weather: WeatherKind) -> f32 {
	wet := weather == .Rain || weather == .Storm
	switch scar {
	case .Parched:
		if wet do return 5
		if season == .Spring do return 3
		return 1
	case .Frozen:
		if season == .Spring || season == .Summer do return 5
		if season == .Autumn do return 2
		if wet do return 3
		return 1
	case .Scorched:
		if season == .Spring do return 1.7
		return 1
	case .Enriched, .Volcanic, .Cleft, .None:
		return 1
	}
	return 1
}

TerrainScarParticles :: proc(w: ^World, index, x, y: int, scar: TerrainScar) {
	chance: f32 = 0
	switch scar {
	case .Volcanic:
		chance = 0.15
	case .Scorched:
		chance = 0.04
	case .Cleft:
		chance = 0.025
	case .Enriched, .Parched, .Frozen, .None:
		return
	}
	if WorldNoiseHash(index, int(WorldCurrentTick(w)*2), w.seed+0x6A11) > chance do return
	particle := Particle{
		x = f32(x)+PRandom(w),
		y = f32(y)+PRandom(w),
		z = PRandomRange(w, 0.1, 0.4),
		vx = (PRandom(w)-0.5)*0.3,
		vy = (PRandom(w)-0.5)*0.3,
		vz = 0.4,
		life = PRandomRange(w, 0.8, 1.8),
		size = PRandomRange(w, 0.14, 0.3),
		drag = 1.2,
		gravity = -0.2,
		kind = .Smoke,
		tint = rl.Color{96, 88, 82, 170},
	}
	switch scar {
	case .Volcanic:
		particle.kind = .Ember
		particle.vz = PRandomRange(w, 0.8, 1.8)
		particle.gravity = -0.3
		particle.tint = rl.Color{255, 140, 58, 240}
	case .Scorched:
		particle.tint = rl.Color{112, 104, 96, 180}
	case .Cleft:
		particle.kind = .Dust
		particle.tint = rl.Color{178, 158, 134, 180}
	case .Enriched, .Parched, .Frozen, .None:
		return
	}
	ParticleSpawn(w, particle)
}

// Applies the final state of a scar. Enrichment and tremors leave a permanent
// improvement; the other scars restore the original terrain.
TerrainScarSettle :: proc(w: ^World, x, y: int, tile: ^Tile) {
	switch tile.scar {
	case .None:
	case .Scorched:
		WorldTileSet(w, x, y, tile.scarFrom)
	case .Enriched:
		// The enriched type itself is the payoff, so keep it.
	case .Parched, .Frozen:
		WorldTileSet(w, x, y, tile.scarFrom)
	case .Volcanic:
		if tile.type == .Lava do WorldTileSet(w, x, y, .Ash)
	case .Cleft:
		if tile.type != .Hill && tile.type != .Mountain do WorldTileSet(w, x, y, .Hill)
	}
	tile.scar = .None
	tile.scarTimer = d32.ZERO
}

WorldTerrainAftermathUpdate :: proc(w: ^World, deltaTime: f32) {
	if deltaTime <= 0 || len(w.scarTiles) == 0 do return
	worldHeight := int(w.maxY)
	if worldHeight <= 0 do return
	season := WorldSeason(w)

	write := 0
	for read in 0..<len(w.scarTiles) {
		index := int(w.scarTiles[read])
		if index < 0 || index >= len(w.tileBuilding) do continue
		x := index/worldHeight
		y := index%worldHeight
		if x < 0 || x >= int(w.maxX) do continue
		tile := &w.ground[x][y]
		if tile.scar == .None do continue
		if w.tileBuilding[index] >= 0 {
			// Construction claims the ground; the scar stops mattering.
			tile.scar = .None
			tile.scarTimer = d32.ZERO
			continue
		}

		factor := TerrainScarDecayFactor(tile.scar, season, w.weather.kind)
		tile.scarTimer = max(d32.Sub(tile.scarTimer, PositionFromF32(deltaTime*factor)), d32.ZERO)
		TerrainScarParticles(w, index, x, y, tile.scar)
		if tile.scarTimer <= d32.ZERO {
			TerrainScarSettle(w, x, y, tile)
			continue
		}

		w.scarTiles[write] = i32(index)
		write += 1
	}
	resize(&w.scarTiles, write)
}

// Floodwater recedes into silt. This runs when a flood cell expires, so shores
// and riverbanks keep a permanent yield improvement.
WorldTerrainFloodEnrich :: proc(w: ^World, x, y: int) {
	worldWidth := int(w.maxX)
	worldHeight := int(w.maxY)
	if worldWidth <= 0 || worldHeight <= 0 do return
	wrappedX := WorldWrapCoordinate(x, worldWidth)
	wrappedY := WorldWrapCoordinate(y, worldHeight)
	tile := w.ground[wrappedX][wrappedY]
	if tile.scar != .None do return
	if WorldNoiseHashInt(wrappedX, wrappedY, w.seed+0xF10D) > 550_000 do return

	target: TileType
	switch tile.type {
	case .Grassland:
		target = .Plains
	case .Sand, .Steppe, .Ash:
		target = .Grassland
	case .Desert:
		if WorldNoiseHashInt(wrappedX, wrappedY, w.seed+0xF10E) > 350_000 do return
		target = .Steppe
	case .Marsh:
		if WorldNoiseHashInt(wrappedX, wrappedY, w.seed+0xF10F) > 300_000 do return
		target = .Grassland
	case .Ocean, .Lake, .River, .Ice, .Plains, .Forest, .Taiga, .Hill, .Mountain, .Tundra, .Lava:
		return
	}
	WorldTerrainTransform(w, wrappedX, wrappedY, target, .Enriched, d32.FromInt(ENRICHED_SECONDS))
}

WorldTerrainDroughtApply :: proc(w: ^World, centerX, centerY, radius: d32.Value, salt: u64) {
	worldWidth := int(w.maxX)
	worldHeight := int(w.maxY)
	if worldWidth <= 0 || worldHeight <= 0 || radius <= d32.ZERO do return
	centerTileX := PositionTile(centerX, worldWidth)
	centerTileY := PositionTile(centerY, worldHeight)
	radiusRaw := i64(d32.Raw(radius))
	radiusSquared := radiusRaw*radiusRaw
	reach := int((radiusRaw+d32.SCALE-1)/d32.SCALE)
	for offsetX in -reach..=reach {
		for offsetY in -reach..=reach {
			offsetSquared := i128(offsetX*offsetX+offsetY*offsetY)*i128(d32.SCALE*d32.SCALE)
			if offsetSquared > i128(radiusSquared) do continue
			x := WorldWrapCoordinate(centerTileX+offsetX, worldWidth)
			y := WorldWrapCoordinate(centerTileY+offsetY, worldHeight)
			if w.tileBuilding[x*worldHeight+y] >= 0 do continue
			tile := &w.ground[x][y]
			if tile.scar != .None do continue
			rollInt := WorldNoiseHashInt(x, y, salt+0xD0D0)
			roll := d32.FromRatio(i32(rollInt), 1_000_000)
			seconds := d32.Add(
				d32.FromInt(PARCHED_MIN_SECONDS),
				d32.Mul(roll, d32.FromInt(PARCHED_MAX_SECONDS-PARCHED_MIN_SECONDS)),
			)
			switch tile.type {
			case .River:
				if rollInt < 800_000 {
					WorldTerrainTransform(w, x, y, .Sand, .Parched, seconds)
				}
			case .Lake:
				if rollInt < 450_000 {
					WorldTerrainTransform(w, x, y, .Marsh, .Parched, seconds)
				}
			case .Marsh:
				if rollInt < 600_000 {
					WorldTerrainTransform(w, x, y, .Sand, .Parched, seconds)
				}
			case .Grassland, .Plains:
				if rollInt < 550_000 {
					WorldTerrainTransform(w, x, y, .Steppe, .Parched, seconds)
				}
			case .Ocean, .Ice, .Sand, .Forest, .Taiga, .Steppe, .Hill, .Mountain, .Desert, .Tundra, .Ash, .Lava:
			}
		}
	}
}

WorldTerrainFreezeApply :: proc(w: ^World, centerX, centerY, radius: d32.Value, salt: u64) {
	worldWidth := int(w.maxX)
	worldHeight := int(w.maxY)
	if worldWidth <= 0 || worldHeight <= 0 || radius <= d32.ZERO do return
	centerTileX := PositionTile(centerX, worldWidth)
	centerTileY := PositionTile(centerY, worldHeight)
	radiusRaw := i64(d32.Raw(radius))
	radiusSquared := radiusRaw*radiusRaw
	reach := int((radiusRaw+d32.SCALE-1)/d32.SCALE)
	for offsetX in -reach..=reach {
		for offsetY in -reach..=reach {
			offsetSquared := i128(offsetX*offsetX+offsetY*offsetY)*i128(d32.SCALE*d32.SCALE)
			if offsetSquared > i128(radiusSquared) do continue
			x := WorldWrapCoordinate(centerTileX+offsetX, worldWidth)
			y := WorldWrapCoordinate(centerTileY+offsetY, worldHeight)
			if w.tileBuilding[x*worldHeight+y] >= 0 do continue
			tile := &w.ground[x][y]
			if tile.scar != .None do continue
			roll := d32.FromRatio(i32(WorldNoiseHashInt(x, y, salt+0xF0F0)), 1_000_000)
			seconds := d32.Add(
				d32.FromInt(FROZEN_MIN_SECONDS),
				d32.Mul(roll, d32.FromInt(FROZEN_MAX_SECONDS-FROZEN_MIN_SECONDS)),
			)
			switch tile.type {
			case .Lake, .River, .Marsh:
				WorldTerrainTransform(w, x, y, .Ice, .Frozen, seconds)
			case .Ocean, .Ice, .Sand, .Grassland, .Plains, .Forest, .Taiga, .Steppe, .Hill, .Mountain, .Desert, .Tundra, .Ash, .Lava:
			}
		}
	}
}

WorldTerrainQuakeApply :: proc(w: ^World, centerX, centerY, radius: d32.Value, salt: u64) {
	worldWidth := int(w.maxX)
	worldHeight := int(w.maxY)
	if worldWidth <= 0 || worldHeight <= 0 || radius <= d32.ZERO do return
	centerTileX := PositionTile(centerX, worldWidth)
	centerTileY := PositionTile(centerY, worldHeight)
	radiusRaw := i64(d32.Raw(radius))
	radiusSquared := radiusRaw*radiusRaw
	reach := int((radiusRaw+d32.SCALE-1)/d32.SCALE)
	for offsetX in -reach..=reach {
		for offsetY in -reach..=reach {
			offsetSquared := i128(offsetX*offsetX+offsetY*offsetY)*i128(d32.SCALE*d32.SCALE)
			if offsetSquared > i128(radiusSquared) do continue
			x := WorldWrapCoordinate(centerTileX+offsetX, worldWidth)
			y := WorldWrapCoordinate(centerTileY+offsetY, worldHeight)
			if w.tileBuilding[x*worldHeight+y] >= 0 do continue
			tile := &w.ground[x][y]
			if tile.scar != .None do continue
			rollInt := WorldNoiseHashInt(x, y, salt+0xC1EA)
			roll := d32.FromRatio(i32(rollInt), 1_000_000)
			seconds := d32.Add(
				d32.FromInt(CLEFT_MIN_SECONDS),
				d32.Mul(roll, d32.FromInt(CLEFT_MAX_SECONDS-CLEFT_MIN_SECONDS)),
			)
			switch tile.type {
			case .Grassland, .Plains, .Steppe, .Forest, .Taiga, .Tundra, .Desert, .Sand, .Marsh, .Ash:
				if rollInt < 240_000 {
					WorldTerrainTransform(w, x, y, .Hill, .Cleft, seconds)
				}
			case .Hill:
				if rollInt < 140_000 {
					WorldTerrainTransform(w, x, y, .Mountain, .Cleft, seconds)
				}
			case .Ocean, .Lake, .River, .Ice, .Mountain, .Lava:
			}
		}
	}
}

WorldTerrainEruptionApply :: proc(w: ^World, centerX, centerY, radius: d32.Value, salt: u64) {
	worldWidth := int(w.maxX)
	worldHeight := int(w.maxY)
	if worldWidth <= 0 || worldHeight <= 0 || radius <= d32.ZERO do return
	centerTileX := PositionTile(centerX, worldWidth)
	centerTileY := PositionTile(centerY, worldHeight)
	radiusRaw := i64(d32.Raw(radius))
	radiusSquared := radiusRaw*radiusRaw
	reach := int((radiusRaw+d32.SCALE-1)/d32.SCALE)
	lavaRadius := max(d32.Mul(radius, d32.FromRatio(45, 100)), d32.FromRatio(3, 2))
	lavaRadiusRaw := i64(d32.Raw(lavaRadius))
	lavaRadiusSquared := lavaRadiusRaw*lavaRadiusRaw
	for offsetX in -reach..=reach {
		for offsetY in -reach..=reach {
			distanceSquared := i128(offsetX*offsetX+offsetY*offsetY)*i128(d32.SCALE*d32.SCALE)
			if distanceSquared > i128(radiusSquared) do continue
			x := WorldWrapCoordinate(centerTileX+offsetX, worldWidth)
			y := WorldWrapCoordinate(centerTileY+offsetY, worldHeight)
			if w.tileBuilding[x*worldHeight+y] >= 0 do continue
			tile := &w.ground[x][y]
			if tile.scar != .None do continue
			rollInt := WorldNoiseHashInt(x, y, salt+0xE402)
			roll := d32.FromRatio(i32(rollInt), 1_000_000)
			lavaRoll := WorldNoiseHashInt(x, y, salt+0xE401)
			switch tile.type {
			case .Ocean, .Lake, .River, .Ice, .Lava:
				continue
			case .Mountain, .Hill:
				if distanceSquared <= i128(lavaRadiusSquared) && lavaRoll < 550_000 {
					seconds := d32.Add(d32.FromInt(40), d32.Mul(roll, d32.FromInt(40)))
					WorldTerrainTransform(w, x, y, .Lava, .Volcanic, seconds)
				}
			case .Grassland, .Plains, .Steppe, .Forest, .Taiga, .Tundra, .Desert, .Sand, .Marsh, .Ash:
				if distanceSquared <= i128(lavaRadiusSquared) && lavaRoll < 650_000 {
					seconds := d32.Add(
						d32.FromInt(VOLCANIC_MIN_SECONDS),
						d32.Mul(roll, d32.FromInt(VOLCANIC_MAX_SECONDS-VOLCANIC_MIN_SECONDS)),
					)
					WorldTerrainTransform(w, x, y, .Lava, .Volcanic, seconds)
				} else if rollInt < 500_000 {
					seconds := d32.Add(
						d32.FromInt(SCORCHED_MIN_SECONDS),
						d32.Mul(roll, d32.FromInt(SCORCHED_MAX_SECONDS-SCORCHED_MIN_SECONDS)),
					)
					WorldTerrainTransform(w, x, y, .Ash, .Scorched, seconds)
				}
			}
		}
	}
}

WorldTerrainLavaSpread :: proc(w: ^World, centerX, centerY, radius: d32.Value, salt: u64) {
	worldWidth := int(w.maxX)
	worldHeight := int(w.maxY)
	if worldWidth <= 0 || worldHeight <= 0 || radius <= d32.ZERO do return
	centerTileX := PositionTile(centerX, worldWidth)
	centerTileY := PositionTile(centerY, worldHeight)
	radiusValue := radius
	tick := int(WorldCurrentTick(w))
	for attempt in 0..<3 {
		turns := d32.FromRatio(i32(WorldNoiseHashInt(attempt, tick, salt+0xEA12)), 1_000_000)
		radiusFraction := d32.FromRatio(i32(WorldNoiseHashInt(attempt, tick+7, salt+0xEA13)), 1_000_000)
		sine, cosine := d32.SinCos(turns)
		distance := d32.Mul(d32.Sqrt(radiusFraction), radiusValue)
		x := WorldWrapCoordinate(centerTileX+int(d32.ToInt(d32.Mul(cosine, distance))), worldWidth)
		y := WorldWrapCoordinate(centerTileY+int(d32.ToInt(d32.Mul(sine, distance))), worldHeight)
		index := x*worldHeight+y
		if index < 0 || index >= len(w.tileBuilding) do continue
		if w.tileBuilding[index] >= 0 do continue
		tile := &w.ground[x][y]
		if tile.scar != .None do continue
		switch tile.type {
		case .Ocean, .Lake, .River, .Ice, .Lava:
			continue
		case .Grassland, .Plains, .Steppe, .Forest, .Taiga, .Tundra, .Desert, .Sand, .Marsh, .Ash, .Hill, .Mountain:
			roll := d32.FromRatio(i32(WorldNoiseHashInt(x, y, salt+0xEA14)), 1_000_000)
			seconds := d32.Add(
				d32.FromInt(VOLCANIC_MIN_SECONDS),
				d32.Mul(roll, d32.FromInt(VOLCANIC_MAX_SECONDS-VOLCANIC_MIN_SECONDS)),
			)
			WorldTerrainTransform(w, x, y, .Lava, .Volcanic, seconds)
		}
	}
}

WorldTerrainMeteorCrater :: proc(w: ^World, x, y: int, salt: u64) {
	worldWidth := int(w.maxX)
	worldHeight := int(w.maxY)
	if worldWidth <= 0 || worldHeight <= 0 do return
	for offsetX in -1..=1 {
		for offsetY in -1..=1 {
			if offsetX*offsetX+offsetY*offsetY > 2 do continue
			wrappedX := WorldWrapCoordinate(x+offsetX, worldWidth)
			wrappedY := WorldWrapCoordinate(y+offsetY, worldHeight)
			if w.tileBuilding[wrappedX*worldHeight+wrappedY] >= 0 do continue
			tile := &w.ground[wrappedX][wrappedY]
			if tile.scar != .None do continue
			switch tile.type {
			case .Ocean, .Lake, .River, .Ice, .Mountain, .Lava:
				continue
			case .Grassland, .Plains, .Steppe, .Forest, .Taiga, .Tundra, .Desert, .Sand, .Marsh, .Ash, .Hill:
				rollInt := WorldNoiseHashInt(wrappedX, wrappedY, salt+0x3E11)
				if rollInt < 800_000 {
					roll := d32.FromRatio(i32(rollInt), 1_000_000)
					seconds := d32.Add(
						d32.FromInt(SCORCHED_MIN_SECONDS),
						d32.Mul(roll, d32.FromInt(SCORCHED_MAX_SECONDS-SCORCHED_MIN_SECONDS)),
					)
					WorldTerrainTransform(w, wrappedX, wrappedY, .Ash, .Scorched, seconds)
				}
			}
		}
	}
}

WorldTerrainLavaUpdate :: proc(w: ^World, deltaTime: f32) {
	if deltaTime <= 0 do return
	step := PositionFromF32(deltaTime)
	worldWidth := int(w.maxX)
	worldHeight := int(w.maxY)
	if worldWidth <= 0 || worldHeight <= 0 do return
	for unitSlot in 0..<w.unitHighWater {
		if !w.unitUsed[unitSlot] || w.units.type[unitSlot] == nil do continue
		if UnitHiddenInside(w, unitSlot) do continue
		tileX := UnitTileX(w, unitSlot)
		tileY := UnitTileY(w, unitSlot)
		if w.ground[tileX][tileY].type != .Lava do continue
		UnitApplyDamage(
			w,
			unitSlot,
			d32.Mul(LAVA_DAMAGE_PER_SECOND, step),
			TileCenterPosition(tileX),
			TileCenterPosition(tileY),
			.Fire,
			DamageOrigin{kind = .Environment},
		)
	}
}

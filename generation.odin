package main

import "d32"

// Turns per radian, for converting f32 noise angles into d32.SinCos inputs.
TURNS_PER_RADIAN :: 0.15915494309189535

WorldLandPlate :: struct {
	x, y: f32,
	land: bool,
}

WorldPlateElevation :: proc(x, y, width, height: f32, plates: []WorldLandPlate) -> f32 {
	landDistance := width*width+height*height
	oceanDistance := landDistance
	for plate in plates {
		dx := abs(x-plate.x)
		dy := abs(y-plate.y)
		dx = min(dx, abs(width-dx))
		dy = min(dy, abs(height-dy))
		distance := dx*dx+dy*dy
		if plate.land {
			landDistance = min(landDistance, distance)
		} else {
			oceanDistance = min(oceanDistance, distance)
		}
	}
	return (oceanDistance-landDistance)/(oceanDistance+landDistance+1)
}

WorldStampIsland :: proc(field: []f32, width, height: int, centerX, centerY, radius: f32) {
	extent := int(radius)+2
	for dx in -extent..=extent {
		for dy in -extent..=extent {
			value := 1-(f32(dx*dx+dy*dy))/(radius*radius)
			if value <= 0 do continue
			x := WorldWrapCoordinate(int(centerX)+dx, width)
			y := WorldWrapCoordinate(int(centerY)+dy, height)
			field[x*height+y] = max(field[x*height+y], value)
		}
	}
}

WorldGenerationKind :: enum u8 {
	Continents,
	Archipelago,
	Pangaea,
}

WORLD_GENERATION_KIND_LABELS := [len(WorldGenerationKind)]cstring {
	"CONTINENTS",
	"ARCHIPELAGO",
	"PANGAEA",
}

WorldGenerationSettings :: struct {
	seed: u64,
	kind: WorldGenerationKind,
	landThreshold: f32,
	// Moisture below this value becomes desert on inland lowlands.
	sandThreshold: f32,
	// Approximate width in tiles of the broad inland biome patches.
	biomeSize: int,
	islandCount: int,
	beachWidth: int,
	riverCount: int,
	lakeCount: int,
	minLakeRadius: int,
	maxLakeRadius: int,
}

WorldGenerationSettingsDefault :: proc() -> WorldGenerationSettings {
	return WorldGenerationSettings{
		seed = 1,
		kind = .Continents,
		landThreshold = 0.08,
		sandThreshold = 0.34,
		biomeSize = 10,
		islandCount = 85,
		beachWidth = 2,
		riverCount = 28,
		lakeCount = 24,
		minLakeRadius = 3,
		maxLakeRadius = 8,
	}
}

// Map size scales the feature counts so smaller worlds keep the same density.
WorldGenerationSettingsForKind :: proc(
	seed: u64,
	size: int,
	kind: WorldGenerationKind,
) -> WorldGenerationSettings {
	settings := WorldGenerationSettingsDefault()
	settings.seed = seed
	settings.kind = kind
	scale := f32(size)/1024.0
	settings.islandCount = max(8, int(f32(settings.islandCount)*scale*scale))
	settings.riverCount = max(4, int(f32(settings.riverCount)*scale*scale))
	settings.lakeCount = max(4, int(f32(settings.lakeCount)*scale*scale))
	settings.biomeSize = max(8, int(f32(settings.biomeSize)*scale))
	switch kind {
	case .Continents:
	case .Archipelago:
		settings.landThreshold = 0.22
		settings.islandCount = max(24, settings.islandCount*3)
		settings.lakeCount = max(4, settings.lakeCount*3/2)
	case .Pangaea:
		settings.landThreshold = -0.05
		settings.islandCount = max(4, settings.islandCount/3)
		settings.riverCount = max(4, settings.riverCount*3/2)
	}
	return settings
}

// Peers compare this fingerprint so silent setting edits cannot split a session.
WorldGenerationHash :: proc(settings: WorldGenerationSettings) -> u64 {
	hash: u64 = 0xcbf29ce484222325
	WorldHashValue(&hash, settings.seed)
	WorldHashValue(&hash, u8(settings.kind))
	WorldHashValue(&hash, settings.landThreshold)
	WorldHashValue(&hash, settings.sandThreshold)
	WorldHashValue(&hash, settings.biomeSize)
	WorldHashValue(&hash, settings.islandCount)
	WorldHashValue(&hash, settings.beachWidth)
	WorldHashValue(&hash, settings.riverCount)
	WorldHashValue(&hash, settings.lakeCount)
	WorldHashValue(&hash, settings.minLakeRadius)
	WorldHashValue(&hash, settings.maxLakeRadius)
	return hash
}

WorldGenerate :: proc(w: ^World, settings: WorldGenerationSettings) {
	worldWidth := int(w.maxX)
	worldHeight := int(w.maxY)
	if worldWidth <= 0 || worldHeight <= 0 do return

	biomeSize := max(settings.biomeSize, 8)
	biomeDetailSize := max(biomeSize/3, 4)
	biomeCellsX := max(1, worldWidth/biomeSize)
	biomeCellsY := max(1, worldHeight/biomeSize)
	detailCellsX := max(1, worldWidth/biomeDetailSize)
	detailCellsY := max(1, worldHeight/biomeDetailSize)

	// Competing land and ocean plates produce asymmetric continents without a
	// radial falloff. Their boundaries wrap with the world and are warped below.
	columns := max(2, worldWidth/85)
	rows := max(2, worldHeight/85)
	plates := make([dynamic]WorldLandPlate, columns*rows)
	defer delete(plates)
	for column in 0..<columns {
		for row in 0..<rows {
			index := column*rows+row
			plates[index] = WorldLandPlate{
				x = (f32(column)+0.12+WorldNoiseHash(index, 0, settings.seed+101)*0.76)*f32(worldWidth)/f32(columns),
				y = (f32(row)+0.12+WorldNoiseHash(index, 1, settings.seed+101)*0.76)*f32(worldHeight)/f32(rows),
				land = WorldNoiseHashInt(index, 2, settings.seed+101) < 290_000,
			}
		}
	}
	plates[0].land = true
	plates[1].land = false

	field := make([dynamic]f32, worldWidth*worldHeight)
	defer delete(field)
	for x in 0..<worldWidth {
		for y in 0..<worldHeight {
			warpX := (WorldPeriodicNoise(x, y, worldWidth, worldHeight, 6, 6, settings.seed+11)-0.5)*70 +
				(WorldPeriodicNoise(x, y, worldWidth, worldHeight, 17, 17, settings.seed+19)-0.5)*30
			warpY := (WorldPeriodicNoise(x, y, worldWidth, worldHeight, 6, 6, settings.seed+23)-0.5)*70 +
				(WorldPeriodicNoise(x, y, worldWidth, worldHeight, 17, 17, settings.seed+29)-0.5)*30
			field[x*worldHeight+y] = WorldPlateElevation(f32(x)+warpX, f32(y)+warpY,
				f32(worldWidth), f32(worldHeight), plates[:])
		}
	}

	// Short, tapering island chains sit on the submerged edges of plates.
	for island in 0..<max(0, settings.islandCount) {
		seed := settings.seed+u64(island)*719+401
		for attempt in 0..<48 {
			x := WorldNoiseIndex(attempt, 0, seed, worldWidth)
			y := WorldNoiseIndex(attempt, 1, seed, worldHeight)
			elevation := field[x*worldHeight+y]
			if elevation > settings.landThreshold-0.12 || elevation < -0.6 do continue
			radius := 4+WorldNoiseHash(island, 2, seed)*9
			angle := d32.FromRatio(i32(WorldNoiseHashInt(island, 3, seed)), 1_000_000)
			steps := 2+int(WorldNoiseHashInt(island, 4, seed)*3/1_000_000)
			for step in 0..<steps {
				WorldStampIsland(field[:], worldWidth, worldHeight, f32(x), f32(y), radius)
				// 1.2 radians of jitter expressed in turns.
				jitter := d32.Mul(
					d32.FromRatio(i32(WorldNoiseHashInt(step, 5, seed))-500_000, 1_000_000),
					d32.FromRatio(190_986, 1_000_000),
				)
				angle = d32.Add(angle, jitter)
				sine, cosine := d32.SinCos(angle)
				// Radius stays f32 for stamping; truncate its scaled step to Q16.16.
				stepRadius := d32.FromRaw(i32(radius*0.9*f32(d32.SCALE)))
				x += int(d32.Raw(d32.Mul(cosine, stepRadius)))/int(d32.SCALE)
				y += int(d32.Raw(d32.Mul(sine, stepRadius)))/int(d32.SCALE)
				radius *= 0.76
			}
			break
		}
	}

	for x in 0..<worldWidth {
		for y in 0..<worldHeight {
			coast := WorldPeriodicNoise(x, y, worldWidth, worldHeight,
				max(1, worldWidth/19), max(1, worldHeight/19), settings.seed+37)
			detail := WorldPeriodicNoise(x, y, worldWidth, worldHeight,
				max(1, worldWidth/7), max(1, worldHeight/7), settings.seed+41)
			landScore := field[x*worldHeight+y]+(coast-0.5)*0.32+(detail-0.5)*0.13

			climate := ClimateKind.Temperate
			tileType := TileType.Ocean
			if landScore > settings.landThreshold {
				moisture := WorldPeriodicNoise(x, y, worldWidth, worldHeight,
					biomeCellsX, biomeCellsY, settings.seed+53)*0.7 +
					WorldPeriodicNoise(x, y, worldWidth, worldHeight,
					detailCellsX, detailCellsY, settings.seed+71)*0.3
				height := WorldPeriodicNoise(x, y, worldWidth, worldHeight,
					biomeCellsX, biomeCellsY, settings.seed+83)*0.7 +
					WorldPeriodicNoise(x, y, worldWidth, worldHeight,
					detailCellsX, detailCellsY, settings.seed+89)*0.3
				temperature := WorldPeriodicNoise(x, y, worldWidth, worldHeight,
					max(1, worldWidth/26), max(1, worldHeight/26), settings.seed+97)*0.7 +
					WorldPeriodicNoise(x, y, worldWidth, worldHeight,
					max(1, worldWidth/11), max(1, worldHeight/11), settings.seed+103)*0.3
				volcanic := WorldPeriodicNoise(x, y, worldWidth, worldHeight,
					max(1, worldWidth/70), max(1, worldHeight/70), settings.seed+107)

				if volcanic > 0.86 {
					climate = .Volcanic
				} else if temperature < 0.30 {
					climate = .Boreal
				} else if moisture < 0.30 {
					climate = .Arid
				} else if moisture > 0.66 {
					climate = .Tropical
				} else if moisture < 0.42 {
					climate = .Steppe
				}
				if landScore < settings.landThreshold+0.07 &&
					climate != .Boreal && climate != .Volcanic {
					climate = .Coastal
				}

				switch {
				case height > 0.80 && landScore > settings.landThreshold+0.16:
					tileType = .Mountain
				case height > 0.65 && landScore > settings.landThreshold+0.10:
					tileType = .Hill
				case climate == .Boreal:
					tileType = moisture > 0.45 ? .Taiga : .Tundra
				case climate == .Arid:
					tileType = moisture < settings.sandThreshold*0.7 ? .Desert : .Steppe
				case climate == .Tropical:
					if moisture > 0.62 {
						tileType = height < 0.5 ? .Marsh : .Forest
					} else if moisture > 0.50 {
						tileType = .Forest
					} else {
						tileType = .Plains
					}
				case climate == .Steppe:
					tileType = moisture > 0.52 ? .Plains : .Steppe
				case climate == .Volcanic:
					tileType = moisture > 0.45 ? .Ash : .Hill
				case climate == .Coastal:
					if moisture > 0.55 {
						tileType = .Marsh
					} else if moisture > 0.40 {
						tileType = .Plains
					} else {
						tileType = .Grassland
					}
				case:
					if moisture > 0.57 {
						tileType = .Forest
					} else if moisture > 0.44 {
						tileType = .Plains
					} else {
						tileType = .Grassland
					}
				}
			}
			w.ground[x][y] = Tile{type = tileType, climate = climate}
		}
	}

	WorldGenerateLakes(w, settings)
	WorldGenerateRivers(w, settings)
	WorldGenerateBeaches(w, settings.beachWidth, settings.seed)
	WorldGenerateDecorations(w, settings.seed)
	w.navigationRevision += 1
	w.pathRevision += 1
	w.terrainRevision += 1
}

WorldGenerateLakes :: proc(w: ^World, settings: WorldGenerationSettings) {
	if settings.lakeCount <= 0 do return

	worldWidth := int(w.maxX)
	worldHeight := int(w.maxY)
	minimumRadius := settings.minLakeRadius
	maximumRadius := settings.maxLakeRadius
	if minimumRadius < 1 do minimumRadius = 1
	if maximumRadius < minimumRadius do maximumRadius = minimumRadius

	for lakeIndex in 0..<settings.lakeCount {
		lakeSeed := settings.seed + u64(lakeIndex)*101 + 1009
		radiusCount := maximumRadius - minimumRadius + 1
		radius := minimumRadius + WorldNoiseIndex(lakeIndex, 2, lakeSeed, radiusCount)
		angle := d32.FromRatio(i32(WorldNoiseHashInt(lakeIndex, 5, lakeSeed)), 1_000_000)
		sine, cosine := d32.SinCos(angle)
		// The ellipse test below stays f32; convert the deterministic axis once.
		axisX := RawToF32(i64(d32.Raw(cosine)))
		axisY := RawToF32(i64(d32.Raw(sine)))
		radiusX := f32(radius)*(1.0+WorldNoiseHash(lakeIndex, 6, lakeSeed)*0.4)
		radiusY := f32(radius)*(0.5+WorldNoiseHash(lakeIndex, 7, lakeSeed)*0.35)
		extent := int(radiusX*1.25)+2

		centerX, centerY := -1, -1
		for attempt in 0..<64 {
			x := WorldNoiseIndex(lakeIndex, attempt*2+3, lakeSeed, worldWidth)
			y := WorldNoiseIndex(lakeIndex, attempt*2+4, lakeSeed, worldHeight)
			clearance := extent+settings.beachWidth+2
			if w.ground[x][y].type == .Ocean ||
				w.ground[WorldWrapCoordinate(x+clearance, worldWidth)][y].type == .Ocean ||
				w.ground[WorldWrapCoordinate(x-clearance, worldWidth)][y].type == .Ocean ||
				w.ground[x][WorldWrapCoordinate(y+clearance, worldHeight)].type == .Ocean ||
				w.ground[x][WorldWrapCoordinate(y-clearance, worldHeight)].type == .Ocean {
				continue
			}
			centerX, centerY = x, y
			break
		}
		if centerX < 0 do continue

		for deltaX in -extent..=extent {
			for deltaY in -extent..=extent {
				distX := f32(deltaX)
				distY := f32(deltaY)
				along := distX*axisX+distY*axisY
				across := distY*axisX-distX*axisY
				x := WorldWrapCoordinate(centerX+deltaX, worldWidth)
				y := WorldWrapCoordinate(centerY+deltaY, worldHeight)
				shoreNoise := WorldPeriodicNoise(x, y, worldWidth, worldHeight, 40, 40, lakeSeed+7)
				shore := 0.75+shoreNoise*0.5
				if w.ground[x][y].type != .Ocean && w.ground[x][y].type != .Mountain &&
					w.ground[x][y].type != .Lava &&
					along*along/(radiusX*radiusX)+across*across/(radiusY*radiusY) <= shore*shore {
					if w.ground[x][y].climate == .Boreal &&
						WorldNoiseHashInt(x, y, lakeSeed+13) < 350_000 {
						w.ground[x][y].type = .Ice
					} else {
						w.ground[x][y].type = .Lake
					}
				}
			}
		}
	}
}

// A distance field guarantees that every river reaches existing water. The
// tracer follows that field downhill but is allowed lateral steps and a
// meandering flow so the result reads as a winding valley stream.
WorldGenerateRivers :: proc(w: ^World, settings: WorldGenerationSettings) {
	if settings.riverCount <= 0 do return
	worldWidth := int(w.maxX)
	worldHeight := int(w.maxY)
	nodeCount := worldWidth*worldHeight
	distance := make([dynamic]int, nodeCount)
	defer delete(distance)
	queue := make([dynamic]int, nodeCount)
	defer delete(queue)
	offsets := [8][2]int{
		{1, 0},
		{-1, 0},
		{0, 1},
		{0, -1},
		{1, 1},
		{1, -1},
		{-1, 1},
		{-1, -1},
	}

	head, tail := 0, 0
	for x in 0..<worldWidth {
		for y in 0..<worldHeight {
			index := x*worldHeight+y
			distance[index] = -1
			if w.ground[x][y].type == .Ocean || w.ground[x][y].type == .Lake ||
				w.ground[x][y].type == .Ice {
				distance[index] = 0
				queue[tail] = index
				tail += 1
			}
		}
	}
	if tail == 0 do return

	for head < tail {
		index := queue[head]
		head += 1
		x, y := index/worldHeight, index%worldHeight
		for offset in offsets {
			nx := WorldWrapCoordinate(x+offset[0], worldWidth)
			ny := WorldWrapCoordinate(y+offset[1], worldHeight)
			next := nx*worldHeight+ny
			if distance[next] >= 0 do continue
			distance[next] = distance[index]+1
			queue[tail] = next
			tail += 1
		}
	}

	visited := make([]u32, nodeCount)
	defer delete(visited)
	stamp: u32 = 0

	for river in 0..<settings.riverCount {
		riverSeed := settings.seed+u64(river)*139+1901
		start := -1
		fallback := -1
		for attempt in 0..<128 {
			x := WorldNoiseIndex(attempt, 0, riverSeed, worldWidth)
			y := WorldNoiseIndex(attempt, 1, riverSeed, worldHeight)
			index := x*worldHeight+y
			if distance[index] < 10 do continue
			if w.ground[x][y].type == .River do continue
			if w.ground[x][y].type == .Hill {
				start = index
				break
			}
			if fallback < 0 do fallback = index
		}
		if start < 0 do start = fallback
		if start < 0 do continue

		startDistance := distance[start]
		lateralBudget := max(2, startDistance/2)
		stamp += 1
		current := start
		headingX := d32.ZERO
		headingY := d32.ZERO
		// The BFS queue is free now; reuse it for the river centre line.
		pathLength := 0
		maxSteps := startDistance*3+20

		for _ in 0..<maxSteps {
			x, y := current/worldHeight, current%worldHeight
			tile := w.ground[x][y].type
			if tile == .River || tile == .Ocean || tile == .Lake || tile == .Ice ||
				tile == .Mountain || tile == .Lava {
				break
			}

			w.ground[x][y].type = .River
			visited[current] = stamp
			queue[pathLength] = current
			pathLength += 1

			// The distance field points downhill toward existing water. The
			// meander noise rotates that flow so the path bends through valleys.
			left := distance[WorldWrapCoordinate(x-1, worldWidth)*worldHeight+
				WorldWrapCoordinate(y, worldHeight)]
			right := distance[WorldWrapCoordinate(x+1, worldWidth)*worldHeight+
				WorldWrapCoordinate(y, worldHeight)]
			up := distance[WorldWrapCoordinate(x, worldWidth)*worldHeight+
				WorldWrapCoordinate(y-1, worldHeight)]
			down := distance[WorldWrapCoordinate(x, worldWidth)*worldHeight+
				WorldWrapCoordinate(y+1, worldHeight)]
			flowX := d32.FromInt(i32(left-right))
			flowY := d32.FromInt(i32(up-down))
			flowLength := d32.Sqrt(d32.Add(d32.Mul(flowX, flowX), d32.Mul(flowY, flowY)))
			// 0.001 world units in Q16.16 raw units.
			if d32.Raw(flowLength) > 65 {
				flowX = d32.Div(flowX, flowLength)
				flowY = d32.Div(flowY, flowLength)
			} else {
				flowX = headingX
				flowY = headingY
			}
			if flowX == d32.ZERO && flowY == d32.ZERO {
				angle := d32.FromRatio(i32(WorldNoiseHashInt(x, y, riverSeed+3301)), 1_000_000)
				sine, cosine := d32.SinCos(angle)
				flowX = cosine
				flowY = sine
			}

			fine := WorldPeriodicNoise(
				x,
				y,
				worldWidth,
				worldHeight,
				max(1, worldWidth/8),
				max(1, worldHeight/8),
				riverSeed+3371,
			)
			broad := WorldPeriodicNoise(
				x,
				y,
				worldWidth,
				worldHeight,
				max(1, worldWidth/20),
				max(1, worldHeight/20),
				riverSeed+3377,
			)
			meander := (fine-0.5)*1.6+(broad-0.5)*0.8
			meanderTurns := d32.FromRaw(i32(meander*f32(d32.SCALE)*TURNS_PER_RADIAN))
			sineA, cosineA := d32.SinCos(meanderTurns)
			desiredX := d32.Sub(d32.Mul(flowX, cosineA), d32.Mul(flowY, sineA))
			desiredY := d32.Add(d32.Mul(flowX, sineA), d32.Mul(flowY, cosineA))
			// Direction scoring stays f32; convert the deterministic vectors once.
			desiredFX := RawToF32(i64(d32.Raw(desiredX)))
			desiredFY := RawToF32(i64(d32.Raw(desiredY)))
			headingFX := RawToF32(i64(d32.Raw(headingX)))
			headingFY := RawToF32(i64(d32.Raw(headingY)))

			best := -1
			bestScore: f32 = -1e9
			bestDirX := d32.ZERO
			bestDirY := d32.ZERO
			currentDistance := distance[current]
			for offset in offsets {
				nx := WorldWrapCoordinate(x+offset[0], worldWidth)
				ny := WorldWrapCoordinate(y+offset[1], worldHeight)
				next := nx*worldHeight+ny
				if visited[next] == stamp do continue
				nextDistance := distance[next]
				if nextDistance < 0 || nextDistance > currentDistance do continue
				if nextDistance == currentDistance && lateralBudget <= 0 do continue

				dirLength := d32.Sqrt(d32.FromInt(i32(offset[0]*offset[0]+offset[1]*offset[1])))
				dirX := d32.Div(d32.FromInt(i32(offset[0])), dirLength)
				dirY := d32.Div(d32.FromInt(i32(offset[1])), dirLength)
				dirFX := RawToF32(i64(d32.Raw(dirX)))
				dirFY := RawToF32(i64(d32.Raw(dirY)))
				score: f32 = 0
				if nextDistance < currentDistance {
					score += 0.75
				} else {
					// Lateral steps are only for meandering; they do not progress.
					score -= 0.45
				}
				score += (dirFX*desiredFX+dirFY*desiredFY)*1.2
				score += (dirFX*headingFX+dirFY*headingFY)*0.5
				switch w.ground[nx][ny].type {
				case .Hill:
					score -= 0.35
				case .Mountain, .Lava:
					score -= 1.0
				case .Desert:
					score -= 0.10
				case .Forest, .Taiga:
					score += 0.05
				case .Marsh:
					score += 0.30
				case .Grassland, .Plains, .Sand, .Steppe, .Tundra, .Ash:
					score += 0.12
				case .Ocean, .Lake, .River:
					score += 1.5
				case .Ice:
					score += 1.0
				}
				score += (WorldNoiseHash(nx, ny, riverSeed+3433)-0.5)*0.35
				if score > bestScore {
					bestScore = score
					best = next
					bestDirX = dirX
					bestDirY = dirY
				}
			}
			if best < 0 do break

			bestX := best/worldHeight
			bestY := best%worldHeight
			bestTile := w.ground[bestX][bestY].type
			if bestTile == .Ocean || bestTile == .Lake || bestTile == .River ||
				bestTile == .Ice || bestTile == .Mountain || bestTile == .Lava {
				break
			}
			if distance[best] == currentDistance do lateralBudget -= 1
			headingX = bestDirX
			headingY = bestDirY
			current = best
		}

		// Widen the lower course in places. Side tiles are added after the
		// centre line is complete so they cannot cut the trace short.
		if pathLength > 2 {
			for pathIndex in 0..<pathLength {
				length := u64(max(pathLength-1, 1))
				progress := u64(pathIndex)
				if progress*100 < length*45 do continue
				if u64(WorldNoiseHashInt(pathIndex, river, riverSeed+3499))*length >= progress*450_000 {
					continue
				}
				index := queue[pathIndex]
				x, y := index/worldHeight, index%worldHeight
				previous := queue[max(pathIndex-1, 0)]
				next := queue[min(pathIndex+1, pathLength-1)]
				dirX := f32(next/worldHeight-previous/worldHeight)
				dirY := f32(next%worldHeight-previous%worldHeight)
				side := int(WorldNoiseHashInt(x, y, riverSeed+3491)*2/1_000_000)*2-1
				sideX := 0
				sideY := 0
				if abs(dirX) > abs(dirY) {
					sideY = side
				} else {
					sideX = side
				}
				wx := WorldWrapCoordinate(x+sideX, worldWidth)
				wy := WorldWrapCoordinate(y+sideY, worldHeight)
				switch w.ground[wx][wy].type {
				case .Ocean, .Lake, .River, .Mountain, .Ice, .Lava:
				case .Marsh, .Sand, .Grassland, .Plains, .Forest, .Taiga, .Steppe, .Hill, .Desert, .Tundra, .Ash:
					w.ground[wx][wy].type = .River
				}
			}
		}
	}
}

WorldGenerateBeaches :: proc(w: ^World, beachWidth: int, seed: u64) {
	if beachWidth <= 0 do return

	worldWidth := int(w.maxX)
	worldHeight := int(w.maxY)
	shoreCellsX := max(1, worldWidth/55)
	shoreCellsY := max(1, worldHeight/55)
	for x in 0..<worldWidth {
		for y in 0..<worldHeight {
			tileType := w.ground[x][y].type
			if TileIsWater(tileType) || tileType == .Ice || tileType == .Mountain || tileType == .Lava {
				continue
			}

			// Broad noise makes continuous sandy bays and rocky or vegetated shores.
			shore := WorldPeriodicNoise(x, y, worldWidth, worldHeight,
				shoreCellsX, shoreCellsY, seed+149)*0.8 +
				WorldPeriodicNoise(x, y, worldWidth, worldHeight,
					max(1, worldWidth/18), max(1, worldHeight/18), seed+157)*0.2
			threshold: f32 = 0.51
			switch tileType {
			case .Hill:
				threshold = 0.70
			case .Mountain:
				threshold = 0.90
			case .Forest:
				threshold = 0.60
			case .Taiga:
				threshold = 0.64
			case .Desert:
				threshold = 0.40
			case .Steppe:
				threshold = 0.52
			case .Marsh:
				threshold = 0.26
			case .Tundra:
				threshold = 0.76
			case .Ash:
				threshold = 0.45
			case .Ocean, .Lake, .River, .Ice, .Sand, .Grassland, .Plains, .Lava:
			}
			if shore < threshold do continue

			nearWater := false
			for deltaX in -beachWidth..=beachWidth {
				for deltaY in -beachWidth..=beachWidth {
					if deltaX*deltaX + deltaY*deltaY > beachWidth*beachWidth do continue
					neighborX := WorldWrapCoordinate(x+deltaX, worldWidth)
					neighborY := WorldWrapCoordinate(y+deltaY, worldHeight)
					if w.ground[neighborX][neighborY].type == .Ocean {
						nearWater = true
						break
					}
				}
				if nearWater do break
			}
			if nearWater do w.ground[x][y].type = .Sand
		}
	}
}


WorldPeriodicNoise :: proc(x, y, worldWidth, worldHeight, cellsX, cellsY: int, seed: u64) -> f32 {
	if worldWidth <= 0 || worldHeight <= 0 || cellsX <= 0 || cellsY <= 0 do return 0.5

	positionX := (f32(x)+0.5) / f32(worldWidth) * f32(cellsX)
	positionY := (f32(y)+0.5) / f32(worldHeight) * f32(cellsY)
	gridX := int(positionX)
	gridY := int(positionY)
	fractionX := positionX - f32(gridX)
	fractionY := positionY - f32(gridY)
	smoothX := fractionX*fractionX*(3.0-2.0*fractionX)
	smoothY := fractionY*fractionY*(3.0-2.0*fractionY)

	x0 := gridX % cellsX
	y0 := gridY % cellsY
	x1 := (x0+1) % cellsX
	y1 := (y0+1) % cellsY
	topLeft := WorldNoiseHash(x0, y0, seed)
	topRight := WorldNoiseHash(x1, y0, seed)
	bottomLeft := WorldNoiseHash(x0, y1, seed)
	bottomRight := WorldNoiseHash(x1, y1, seed)
	return WorldLerp(
		WorldLerp(topLeft, topRight, smoothX),
		WorldLerp(bottomLeft, bottomRight, smoothX),
		smoothY,
	)
}


WorldNoiseHashInt :: proc(x, y: int, seed: u64) -> u32 {
	value := u64(x)*0x9E3779B97F4A7C15 ~ u64(y)*0xBF58476D1CE4E5B9 ~ seed
	value = (value ~ (value >> 30)) * 0xBF58476D1CE4E5B9
	value = (value ~ (value >> 27)) * 0x94D049BB133111EB
	value = value ~ (value >> 31)
	return u32(value % 1_000_000)
}


// Scale a million-point hash into [0, count) without overflowing for positive counts.
WorldNoiseIndex :: proc(x, y: int, seed: u64, count: int) -> int {
	value := u64(WorldNoiseHashInt(x, y, seed))
	bound := u64(count)
	return int(value*(bound/1_000_000) + value*(bound%1_000_000)/1_000_000)
}

WorldNoiseHash :: proc(x, y: int, seed: u64) -> f32 {
	return f32(WorldNoiseHashInt(x, y, seed)) / 1_000_000.0
}

WorldLerp :: proc(a, b, t: f32) -> f32 {
	return a + (b-a)*t
}

WorldSpawnInitialKingdoms :: proc(w: ^World, kingdomCount: int, seed: u64) -> bool {
	worldWidth := int(w.maxX)
	worldHeight := int(w.maxY)
	if worldWidth <= 0 || worldHeight <= 0 || kingdomCount <= 0 ||
		kingdomCount > KINGDOMS_CAPACITY {
		return false
	}

	buildingWidth, buildingHeight := BuildingTileSize(TownHall{})
	nodeCount := worldWidth * worldHeight
	occupied := make([dynamic]bool, nodeCount)
	defer delete(occupied)
	for tile in 0..<nodeCount {
		occupied[tile] = false
	}

	for buildingSlot in 0..<BUILDING_CAPACITY {
		if !w.buildingUsed[buildingSlot] do continue
		buildingX := w.buildings.x[buildingSlot]
		buildingY := w.buildings.y[buildingSlot]
		width, height := BuildingTileSize(w.buildings[buildingSlot].type)
		for x in max(buildingX, 0)..<min(buildingX+width, worldWidth) {
			for y in max(buildingY, 0)..<min(buildingY+height, worldHeight) {
				occupied[x*worldHeight+y] = true
			}
		}
	}

	chosenX: [KINGDOMS_CAPACITY]int
	chosenY: [KINGDOMS_CAPACITY]int

	// Capitals sit on evenly spaced rings around the map centre. Land is
	// irregular, so several ring radii and rotations are sampled; every capital
	// snaps to the nearest valid shore and the layout whose resulting pair
	// distances are the most uniform wins. That keeps starting kingdoms about
	// the same distance apart instead of collapsing onto one coastline.
	worldWidthRaw := i64(worldWidth)*d32.SCALE
	worldHeightRaw := i64(worldHeight)*d32.SCALE
	centerX := d32.FromRatio(i32(worldWidth), 2)
	centerY := d32.FromRatio(i32(worldHeight), 2)
	baseRadius := d32.FromRatio(i32(min(worldWidth, worldHeight))*33, 100)
	rotation := d32.FromRatio(i32(WorldNoiseHashInt(0, 0, seed+0xCA917A1)), 1_000_000)
	minimumSpacing := f32(TOWN_FOUNDING_MIN_DISTANCE)
	minimumSpacingRaw := i64(TOWN_FOUNDING_MIN_DISTANCE)*d32.SCALE
	minimumSpacingSquared := u64(minimumSpacingRaw*minimumSpacingRaw)
	halfWidth := d32.FromRatio(i32(buildingWidth), 2)
	halfHeight := d32.FromRatio(i32(buildingHeight), 2)
	buildingSpacingRaw := i64(buildingWidth)*d32.SCALE
	buildingSpacingSquared := u64(buildingSpacingRaw*buildingSpacingRaw)

	// Capitals need a landmass large enough to support more than a single town;
	// otherwise a kingdom is stranded on a tiny island and can never expand or
	// fight. Label connected land once, then keep the landmass area on each
	// candidate site.
	component := make([]i32, nodeCount)
	defer delete(component)
	for &value in component do value = -1
	componentArea := make([dynamic]int, 0, 64)
	defer delete(componentArea)
	stack := make([dynamic]int, 0, 1024)
	defer delete(stack)
	neighbourOffsets := [4][2]int{{1, 0}, {-1, 0}, {0, 1}, {0, -1}}
	for start in 0..<nodeCount {
		if component[start] >= 0 do continue
		startX := start/worldHeight
		startY := start%worldHeight
		if !WorldTileWalkable(w, startX, startY, Builder{}, -1) do continue

		id := i32(len(componentArea))
		area := 0
		clear(&stack)
		append(&stack, start)
		component[start] = id
		for len(stack) > 0 {
			index := pop(&stack)
			x := index/worldHeight
			y := index%worldHeight
			area += 1
			for offset in neighbourOffsets {
				neighbourX := WorldWrapCoordinate(x+offset[0], worldWidth)
				neighbourY := WorldWrapCoordinate(y+offset[1], worldHeight)
				neighbour := neighbourX*worldHeight+neighbourY
				if component[neighbour] >= 0 do continue
				if !WorldTileWalkable(w, neighbourX, neighbourY, Builder{}, -1) {
					continue
				}
				component[neighbour] = id
				append(&stack, neighbour)
			}
		}
		append(&componentArea, area)
	}

	// One candidate per coarse block is plenty: the chosen site only needs to
	// be on the right side of the map, and thinning the list keeps the ring
	// search cheap even on the biggest maps.
	SITE_BLOCK :: 4
	blockWidth := (worldWidth+SITE_BLOCK-1)/SITE_BLOCK
	blockHeight := (worldHeight+SITE_BLOCK-1)/SITE_BLOCK
	siteX := make([dynamic]int, 0, blockWidth*blockHeight/2)
	siteY := make([dynamic]int, 0, blockWidth*blockHeight/2)
	siteArea := make([dynamic]int, 0, blockWidth*blockHeight/2)
	defer delete(siteX)
	defer delete(siteY)
	defer delete(siteArea)

	for blockX in 0..<blockWidth {
		for blockY in 0..<blockHeight {
			blockSite := -1
			for offsetX in 0..<SITE_BLOCK {
				if blockSite >= 0 do break
				x := blockX*SITE_BLOCK+offsetX
				if x >= worldWidth do break
				for offsetY in 0..<SITE_BLOCK {
					y := blockY*SITE_BLOCK+offsetY
					if y >= worldHeight do break
					if !WorldBuildingOverTile(w, x, y, TownHall{}) do continue

					isOccupied := false
					for tileX in x ..< (x + buildingWidth) {
						for tileY in y ..< (y + buildingHeight) {
							if occupied[tileX*worldHeight+tileY] {
								isOccupied = true
								break
							}
						}
						if isOccupied do break
					}
					if isOccupied do continue

					componentId := component[x*worldHeight+y]
					if componentId < 0 do continue
					blockSite = len(siteX)
					append(&siteX, x)
					append(&siteY, y)
					append(&siteArea, componentArea[componentId])
					break
				}
			}
		}
	}
	if len(siteX) < kingdomCount do return false

	// Prefer large landmasses. The threshold relaxes only as far as needed to
	// still offer one site per kingdom, so archipelago maps keep working while
	// ordinary maps keep every capital on connected, expandable ground.
	MIN_CAPITAL_LAND_AREA :: 3000
	areaThreshold := MIN_CAPITAL_LAND_AREA
	for areaThreshold > 0 {
		enough := 0
		for area in siteArea {
			if area >= areaThreshold do enough += 1
		}
		if enough >= kingdomCount do break
		areaThreshold /= 2
	}
	if areaThreshold > 0 {
		write := 0
		for site in 0..<len(siteArea) {
			if siteArea[site] < areaThreshold do continue
			siteX[write] = siteX[site]
			siteY[write] = siteY[site]
			siteArea[write] = siteArea[site]
			write += 1
		}
		resize(&siteX, write)
		resize(&siteY, write)
		resize(&siteArea, write)
	}
	if len(siteX) < kingdomCount do return false

	LAYOUT_RADII :: 3
	LAYOUT_ROTATIONS :: 4
	LAYOUT_COUNT :: LAYOUT_RADII*LAYOUT_ROTATIONS

	layoutX: [LAYOUT_COUNT][KINGDOMS_CAPACITY]int
	layoutY: [LAYOUT_COUNT][KINGDOMS_CAPACITY]int
	bestLayout := -1
	bestLayoutScore := f32(1e30)

	for variant in 0..<LAYOUT_COUNT {
		radiusScale := d32.FromRatio(
			i32(8200+3600*(variant%LAYOUT_RADII)/(LAYOUT_RADII-1)),
			10_000,
		)
		phase := d32.Add(
			rotation,
			d32.FromRatio(i32(variant/LAYOUT_RADII), i32(kingdomCount*LAYOUT_ROTATIONS)),
		)
		radius := d32.Mul(baseRadius, radiusScale)
		radiusRaw := i64(d32.Raw(radius))
		radiusSquared := u64(radiusRaw*radiusRaw)

		variantOk := true
		for kingdomIndex in 0..<kingdomCount {
			angle := d32.Add(phase, d32.FromRatio(i32(kingdomIndex), i32(kingdomCount)))
			sine, cosine := d32.SinCos(angle)
			targetX := d32.Add(centerX, d32.Mul(cosine, radius))
			targetY := d32.Add(centerY, d32.Mul(sine, radius))

			bestSite := -1
			bestScore := f32(1e30)
			bestTieBreak := f32(-1.0)
			for site in 0..<len(siteX) {
				candidateX := d32.Add(d32.FromInt(i32(siteX[site])), halfWidth)
				candidateY := d32.Add(d32.FromInt(i32(siteY[site])), halfHeight)
				distanceSquared, valid := d32.WrappedDistanceSquared(
					candidateX,
					candidateY,
					targetX,
					targetY,
					worldWidthRaw,
					worldHeightRaw,
				)
				assert(valid)
				score := f32(distanceSquared)/f32(radiusSquared)

				for previous in 0..<kingdomIndex {
					previousX := d32.Add(d32.FromInt(i32(layoutX[variant][previous])), halfWidth)
					previousY := d32.Add(d32.FromInt(i32(layoutY[variant][previous])), halfHeight)
					spacingSquared, spacingValid := d32.WrappedDistanceSquared(
						candidateX,
						candidateY,
						previousX,
						previousY,
						worldWidthRaw,
						worldHeightRaw,
					)
					assert(spacingValid)
					if spacingSquared < minimumSpacingSquared {
						score += 1000*(1-f32(spacingSquared)/f32(minimumSpacingSquared))
						if spacingSquared < buildingSpacingSquared do score += 1_000_000
					}
				}

				tieBreak := WorldNoiseHash(
					siteX[site],
					siteY[site],
					seed+u64(kingdomIndex)*7919+313,
				)
				if score < bestScore || (score == bestScore && tieBreak > bestTieBreak) {
					bestSite = site
					bestScore = score
					bestTieBreak = tieBreak
				}
			}

			if bestSite < 0 {
				variantOk = false
				break
			}
			layoutX[variant][kingdomIndex] = siteX[bestSite]
			layoutY[variant][kingdomIndex] = siteY[bestSite]
		}
		if !variantOk do continue

		// Prefer the layout with the smallest spread between its shortest and
		// longest capital-to-capital distance, with an extra push if any pair
		// ended up closer than the minimum founding distance.
		layoutScore := f32(0)
		if kingdomCount > 1 {
			minimumPairSquared := ~u64(0)
			maximumPairSquared := u64(0)
			for a in 0..<kingdomCount {
				for b in a+1..<kingdomCount {
					deltaSquared, valid := d32.WrappedDistanceSquared(
						d32.Add(d32.FromInt(i32(layoutX[variant][a])), halfWidth),
						d32.Add(d32.FromInt(i32(layoutY[variant][a])), halfHeight),
						d32.Add(d32.FromInt(i32(layoutX[variant][b])), halfWidth),
						d32.Add(d32.FromInt(i32(layoutY[variant][b])), halfHeight),
						worldWidthRaw,
						worldHeightRaw,
					)
					assert(valid)
					minimumPairSquared = min(minimumPairSquared, deltaSquared)
					maximumPairSquared = max(maximumPairSquared, deltaSquared)
				}
			}
			minimumPair := RawToF32(d32.SqrtRaw(minimumPairSquared))
			maximumPair := RawToF32(d32.SqrtRaw(maximumPairSquared))
			layoutScore = maximumPair-minimumPair
			if minimumPair < minimumSpacing {
				layoutScore += (minimumSpacing-minimumPair)*8
			}
		}

		if bestLayout < 0 || layoutScore < bestLayoutScore {
			bestLayout = variant
			bestLayoutScore = layoutScore
		}
	}

	if bestLayout < 0 do return false

	// Relaxation: greedy nearest-land snapping can leave one capital much
	// closer to its neighbour than the rest. A few passes re-pick each capital
	// while directly minimising the spread between the shortest and longest
	// pair distance, anchored to its ring position so the capitals stay evenly
	// distributed around the map.
	bestPhase := d32.Add(
		rotation,
		d32.FromRatio(i32(bestLayout/LAYOUT_RADII), i32(kingdomCount*LAYOUT_ROTATIONS)),
	)
	bestRadiusScale := d32.FromRatio(
		i32(8200+3600*(bestLayout%LAYOUT_RADII)/(LAYOUT_RADII-1)),
		10_000,
	)
	bestRadius := d32.Mul(baseRadius, bestRadiusScale)
	bestRadiusRaw := i64(d32.Raw(bestRadius))
	bestRadiusSquared := u64(bestRadiusRaw*bestRadiusRaw)

	if kingdomCount > 2 {
		for _ in 0..<3 {
			for kingdomIndex in 0..<kingdomCount {
				otherMinSquared := ~u64(0)
				otherMaxSquared := u64(0)
				for a in 0..<kingdomCount {
					if a == kingdomIndex do continue
					for b in a+1..<kingdomCount {
						if b == kingdomIndex do continue
						distanceSquared, valid := d32.WrappedDistanceSquared(
							d32.Add(d32.FromInt(i32(layoutX[bestLayout][a])), halfWidth),
							d32.Add(d32.FromInt(i32(layoutY[bestLayout][a])), halfHeight),
							d32.Add(d32.FromInt(i32(layoutX[bestLayout][b])), halfWidth),
							d32.Add(d32.FromInt(i32(layoutY[bestLayout][b])), halfHeight),
							worldWidthRaw,
							worldHeightRaw,
						)
						assert(valid)
						otherMinSquared = min(otherMinSquared, distanceSquared)
						otherMaxSquared = max(otherMaxSquared, distanceSquared)
					}
				}
				otherMin := RawToF32(d32.SqrtRaw(otherMinSquared))
				otherMax := RawToF32(d32.SqrtRaw(otherMaxSquared))

				angle := d32.Add(bestPhase, d32.FromRatio(i32(kingdomIndex), i32(kingdomCount)))
				sine, cosine := d32.SinCos(angle)
				anchorX := d32.Add(centerX, d32.Mul(cosine, bestRadius))
				anchorY := d32.Add(centerY, d32.Mul(sine, bestRadius))

				bestSite := -1
				bestScore := f32(1e30)
				bestTieBreak := f32(-1.0)
				for site in 0..<len(siteX) {
					candidateX := d32.Add(d32.FromInt(i32(siteX[site])), halfWidth)
					candidateY := d32.Add(d32.FromInt(i32(siteY[site])), halfHeight)

					tooClose := false
					nearestSquared := ~u64(0)
					farthestSquared := u64(0)
					for other in 0..<kingdomCount {
						if other == kingdomIndex do continue
						distanceSquared, valid := d32.WrappedDistanceSquared(
							candidateX,
							candidateY,
							d32.Add(d32.FromInt(i32(layoutX[bestLayout][other])), halfWidth),
							d32.Add(d32.FromInt(i32(layoutY[bestLayout][other])), halfHeight),
							worldWidthRaw,
							worldHeightRaw,
						)
						assert(valid)
						if distanceSquared < buildingSpacingSquared {
							tooClose = true
							break
						}
						nearestSquared = min(nearestSquared, distanceSquared)
						farthestSquared = max(farthestSquared, distanceSquared)
					}
					if tooClose do continue

					nearest := RawToF32(d32.SqrtRaw(nearestSquared))
					farthest := RawToF32(d32.SqrtRaw(farthestSquared))
					spread := max(farthest, otherMax)-min(nearest, otherMin)
					anchorDistanceSquared, anchorValid := d32.WrappedDistanceSquared(
						candidateX,
						candidateY,
						anchorX,
						anchorY,
						worldWidthRaw,
						worldHeightRaw,
					)
					assert(anchorValid)
					anchorCost := f32(anchorDistanceSquared)/f32(bestRadiusSquared)*200
					score := spread+anchorCost

					tieBreak := WorldNoiseHash(
						siteX[site],
						siteY[site],
						seed+u64(kingdomIndex)*7919+313,
					)
					if score < bestScore ||
					   (score == bestScore && tieBreak > bestTieBreak) {
						bestSite = site
						bestScore = score
						bestTieBreak = tieBreak
					}
				}

				if bestSite >= 0 {
					layoutX[bestLayout][kingdomIndex] = siteX[bestSite]
					layoutY[bestLayout][kingdomIndex] = siteY[bestSite]
				}
			}
		}
	}

	for kingdomIndex in 0..<kingdomCount {
		chosenX[kingdomIndex] = layoutX[bestLayout][kingdomIndex]
		chosenY[kingdomIndex] = layoutY[bestLayout][kingdomIndex]
	}

	for kingdomIndex in 0..<kingdomCount {
		if _, ok := KingdomSpawn(w, chosenX[kingdomIndex], chosenY[kingdomIndex]); !ok {
			return false
		}
		if !TownSpawnInitialPopulation(w, kingdomIndex, w.kingdoms[kingdomIndex].capitalSlot) {
			return false
		}
	}

	WorldSpawnIndependentTowns(w, siteX[:], siteY[:], kingdomCount)
	return true
}

// Independent towns are scattered randomly across the map, with a quota per
// nearest capital so every kingdom gets a similar share. They never expand.
WorldSpawnIndependentTowns :: proc(w: ^World, siteX, siteY: []int, kingdomCount: int) {
	if kingdomCount <= 0 || len(siteX) == 0 || len(siteX) != len(siteY) do return

	w.kingdoms[NEUTRAL_KINGDOM].culture = NameKingdomCulture(w, NEUTRAL_KINGDOM)
	NameSet(&w.kingdoms[NEUTRAL_KINGDOM].name, "Independent")
	w.kingdomUsed[NEUTRAL_KINGDOM] = true

	hallWidth, hallHeight := BuildingTileSize(TownHall{})
	halfWidth := d32.FromRatio(i32(hallWidth), 2)
	halfHeight := d32.FromRatio(i32(hallHeight), 2)
	worldWidthRaw := i64(w.maxX)*d32.SCALE
	worldHeightRaw := i64(w.maxY)*d32.SCALE
	minDistanceRaw := i64(INDEPENDENT_TOWN_MIN_DISTANCE)*d32.SCALE
	maxDistanceRaw := i64(INDEPENDENT_TOWN_MAX_DISTANCE)*d32.SCALE
	separationRaw := i64(INDEPENDENT_TOWN_SEPARATION)*d32.SCALE
	minDistanceSquared := u64(minDistanceRaw*minDistanceRaw)
	maxDistanceSquared := u64(maxDistanceRaw*maxDistanceRaw)
	separationSquared := u64(separationRaw*separationRaw)

	// Shuffle the candidate sites deterministically so placement is random but
	// reproducible from the world seed.
	order := make([dynamic]int, len(siteX))
	defer delete(order)
	for i in 0..<len(order) do order[i] = i
	for i := len(order)-1; i > 0; i -= 1 {
		j := WorldNoiseIndex(i, len(order), w.seed+0x51F, i+1)
		order[i], order[j] = order[j], order[i]
	}

	perKingdom: [KINGDOMS_CAPACITY]int
	target := kingdomCount*INDEPENDENT_TOWNS_PER_KINGDOM
	spawned := 0

	// The first pass fills each capital's quota; the second is a fallback for
	// maps where one region is too cramped to fit its towns.
	for pass in 0..<2 {
		for site in order {
			if spawned >= target do return

			x, y := siteX[site], siteY[site]
			if !WorldBuildingValid(w, x, y, TownHall{}) do continue

			centerX := d32.Add(d32.FromInt(i32(x)), halfWidth)
			centerY := d32.Add(d32.FromInt(i32(y)), halfHeight)
			nearestKingdom := -1
			nearestDistanceSquared: u64 = 0
			for kingdom in 0..<kingdomCount {
				if !w.kingdomUsed[kingdom] do continue
				capital := w.kingdoms[kingdom].capitalSlot
				if capital < 0 || !w.kingdoms[kingdom].townUsed[capital] do continue
				capitalX := d32.Add(d32.FromInt(i32(w.kingdoms[kingdom].towns[capital].x)), halfWidth)
				capitalY := d32.Add(d32.FromInt(i32(w.kingdoms[kingdom].towns[capital].y)), halfHeight)
				distanceSquared, valid := d32.WrappedDistanceSquared(
					centerX,
					centerY,
					capitalX,
					capitalY,
					worldWidthRaw,
					worldHeightRaw,
				)
				if !valid do continue
				if nearestKingdom < 0 || distanceSquared < nearestDistanceSquared {
					nearestKingdom = kingdom
					nearestDistanceSquared = distanceSquared
				}
			}
			if nearestKingdom < 0 do continue
			if nearestDistanceSquared < minDistanceSquared ||
				nearestDistanceSquared > maxDistanceSquared {
				continue
			}
			if pass == 0 && perKingdom[nearestKingdom] >= INDEPENDENT_TOWNS_PER_KINGDOM {
				continue
			}

			tooClose := false
			for otherKingdom in 0..<KINGDOM_SLOTS {
				if !w.kingdomUsed[otherKingdom] do continue
				for otherTown in 0..<TOWN_CAPACITY {
					if !w.kingdoms[otherKingdom].townUsed[otherTown] do continue
					otherX := d32.Add(d32.FromInt(i32(w.kingdoms[otherKingdom].towns[otherTown].x)), halfWidth)
					otherY := d32.Add(d32.FromInt(i32(w.kingdoms[otherKingdom].towns[otherTown].y)), halfHeight)
					spacingSquared, valid := d32.WrappedDistanceSquared(
						centerX,
						centerY,
						otherX,
						otherY,
						worldWidthRaw,
						worldHeightRaw,
					)
					if !valid do continue
					if spacingSquared < separationSquared {
						tooClose = true
						break
					}
				}
				if tooClose do break
			}
			if tooClose do continue

			if _, ok := IndependentTownSpawn(w, x, y); ok {
				spawned += 1
				perKingdom[nearestKingdom] += 1
			}
		}
	}

	if spawned == 0 do w.kingdomUsed[NEUTRAL_KINGDOM] = false
}

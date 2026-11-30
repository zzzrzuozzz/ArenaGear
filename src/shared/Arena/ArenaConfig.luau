--!strict
--[[
	ArenaConfig.luau
	Centralized configuration for the ArenaGear 180 x 180 studs fantasy arena.
	Shared between server (authoritative map audit, spawning, movement, boundaries)
	and client (fixed top-down Brotato-style camera & viewport framing).
]]

export type Direction = "North" | "South" | "East" | "West"

export type AssetType =
	"SmallFantasyTree"
	| "LargeFantasyTree"
	| "LowPolyRock"
	| "BlueGlowingCrystal"
	| "PurpleGlowingCrystal"
	| "AncientStonePillar"
	| "SmallMushroom"
	| "AncientPortal"
	| "CircularMagicCircle"

export type DecorationCollisionMode = "NonBlocking" | "TrunkOnly" | "SolidBase"

export type DecorationEntry = {
	Id: string,
	AssetType: AssetType,
	Position: Vector3,
	RotationY: number, -- Degrees around Y axis
	Scale: number,
	FootprintRadius: number, -- Used for spawn clearance & enemy obstacle avoidance
	AllowInCombatZone: boolean?, -- Only true for flat ground-flush floor emblems
}

export type SpawnSectorConfig = {
	Direction: Direction,
	CenterAngleDeg: number, -- 0 = +X (East), 90 = +Z (South), 180 = -X (West), 270 = -Z (North)
	HalfSpreadDeg: number,
	Count: number,
}

export type BoundaryWallSegment = {
	Name: string,
	Position: Vector3,
	Size: Vector3,
}

export type EnemyStatsConfig = {
	Name: string,
	MaxHealth: number,
	MoveSpeed: number,
	BodyRadius: number,
	BodyHeight: number,
	BodyColor: Color3,
	AccentColor: Color3,
}

local ARENA_SIZE = 180
local ARENA_HALF = ARENA_SIZE * 0.5 -- 90 studs
local COMBAT_SIZE = 90
local COMBAT_HALF = COMBAT_SIZE * 0.5 -- 45 studs
local GATEWAY_WIDTH = 22
local WALL_THICKNESS = 4
local WALL_HEIGHT = 7

local function buildSideWallSegments(side: Direction): { BoundaryWallSegment }
	local halfSpan = (ARENA_SIZE - GATEWAY_WIDTH) * 0.5 -- 79 studs per wing
	local wingOffset = (GATEWAY_WIDTH * 0.5) + (halfSpan * 0.5) -- 50.5 studs from center
	local edgeDist = ARENA_HALF - (WALL_THICKNESS * 0.5) -- 88 studs

	if side == "North" or side == "South" then
		local zSign = if side == "South" then 1 else -1
		local zPos = zSign * edgeDist
		return {
			{
				Name = `Wall_{side}_West`,
				Position = Vector3.new(-wingOffset, WALL_HEIGHT * 0.5, zPos),
				Size = Vector3.new(halfSpan, WALL_HEIGHT, WALL_THICKNESS),
			},
			{
				Name = `Wall_{side}_East`,
				Position = Vector3.new(wingOffset, WALL_HEIGHT * 0.5, zPos),
				Size = Vector3.new(halfSpan, WALL_HEIGHT, WALL_THICKNESS),
			},
		}
	else
		local xSign = if side == "East" then 1 else -1
		local xPos = xSign * edgeDist
		return {
			{
				Name = `Wall_{side}_North`,
				Position = Vector3.new(xPos, WALL_HEIGHT * 0.5, -wingOffset),
				Size = Vector3.new(WALL_THICKNESS, WALL_HEIGHT, halfSpan),
			},
			{
				Name = `Wall_{side}_South`,
				Position = Vector3.new(xPos, WALL_HEIGHT * 0.5, wingOffset),
				Size = Vector3.new(WALL_THICKNESS, WALL_HEIGHT, halfSpan),
			},
		}
	end
end

local wallSegments: { BoundaryWallSegment } = {}
for _, side in ipairs({ "North", "South", "East", "West" } :: { Direction }) do
	for _, seg in ipairs(buildSideWallSegments(side)) do
		table.insert(wallSegments, seg)
	end
end

-- Preserved Stage 1 outer decoration layout (strictly outside the 90x90 central combat zone)
local decorations: { DecorationEntry } = {
	-- Central flat non-colliding magic circle floor emblem at player spawn (0, 0, 0)
	{
		Id = "Center_MagicCircle",
		AssetType = "CircularMagicCircle",
		Position = Vector3.new(0, 0, 0),
		RotationY = 0,
		Scale = 1.0,
		FootprintRadius = 0,
		AllowInCombatZone = true,
	},

	-- Four directional landmark glowing crystals (diagonal quadrants, radius ~73.5 studs)
	{
		Id = "Crystal_NW_Blue",
		AssetType = "BlueGlowingCrystal",
		Position = Vector3.new(-52, 0, -52),
		RotationY = 35,
		Scale = 1.15,
		FootprintRadius = 4.5,
	},
	{
		Id = "Crystal_SW_Blue",
		AssetType = "BlueGlowingCrystal",
		Position = Vector3.new(-52, 0, 52),
		RotationY = 125,
		Scale = 1.15,
		FootprintRadius = 4.5,
	},
	{
		Id = "Crystal_NE_Purple",
		AssetType = "PurpleGlowingCrystal",
		Position = Vector3.new(52, 0, -52),
		RotationY = -40,
		Scale = 1.15,
		FootprintRadius = 4.5,
	},
	{
		Id = "Crystal_SE_Purple",
		AssetType = "PurpleGlowingCrystal",
		Position = Vector3.new(52, 0, 52),
		RotationY = -135,
		Scale = 1.15,
		FootprintRadius = 4.5,
	},

	-- Decorative Ancient Portal on the South edge
	{
		Id = "Portal_South",
		AssetType = "AncientPortal",
		Position = Vector3.new(0, 0, 84),
		RotationY = 0,
		Scale = 1.15,
		FootprintRadius = 9.0,
	},

	-- Corner & gateway Ancient Stone Pillars
	{
		Id = "Pillar_NW_Corner",
		AssetType = "AncientStonePillar",
		Position = Vector3.new(-83, 0, -83),
		RotationY = 0,
		Scale = 1.1,
		FootprintRadius = 3.2,
	},
	{
		Id = "Pillar_NE_Corner",
		AssetType = "AncientStonePillar",
		Position = Vector3.new(83, 0, -83),
		RotationY = 90,
		Scale = 1.1,
		FootprintRadius = 3.2,
	},
	{
		Id = "Pillar_SW_Corner",
		AssetType = "AncientStonePillar",
		Position = Vector3.new(-83, 0, 83),
		RotationY = 270,
		Scale = 1.1,
		FootprintRadius = 3.2,
	},
	{
		Id = "Pillar_SE_Corner",
		AssetType = "AncientStonePillar",
		Position = Vector3.new(83, 0, 83),
		RotationY = 180,
		Scale = 1.1,
		FootprintRadius = 3.2,
	},
	{
		Id = "Pillar_NorthGate_W",
		AssetType = "AncientStonePillar",
		Position = Vector3.new(-13, 0, -85),
		RotationY = 0,
		Scale = 0.95,
		FootprintRadius = 2.8,
	},
	{
		Id = "Pillar_NorthGate_E",
		AssetType = "AncientStonePillar",
		Position = Vector3.new(13, 0, -85),
		RotationY = 0,
		Scale = 0.95,
		FootprintRadius = 2.8,
	},
	{
		Id = "Pillar_WestGate_N",
		AssetType = "AncientStonePillar",
		Position = Vector3.new(-85, 0, -13),
		RotationY = 90,
		Scale = 0.95,
		FootprintRadius = 2.8,
	},
	{
		Id = "Pillar_WestGate_S",
		AssetType = "AncientStonePillar",
		Position = Vector3.new(-85, 0, 13),
		RotationY = 90,
		Scale = 0.95,
		FootprintRadius = 2.8,
	},
	{
		Id = "Pillar_EastGate_N",
		AssetType = "AncientStonePillar",
		Position = Vector3.new(85, 0, -13),
		RotationY = 90,
		Scale = 0.95,
		FootprintRadius = 2.8,
	},
	{
		Id = "Pillar_EastGate_S",
		AssetType = "AncientStonePillar",
		Position = Vector3.new(85, 0, 13),
		RotationY = 90,
		Scale = 0.95,
		FootprintRadius = 2.8,
	},

	-- Outer Corner Fantasy Trees (wide spacing so players/enemies never wedge between trunks)
	{
		Id = "Tree_NW_Large",
		AssetType = "LargeFantasyTree",
		Position = Vector3.new(-74, 0, -72),
		RotationY = 20,
		Scale = 1.1,
		FootprintRadius = 3.2,
	},
	{
		Id = "Tree_NW_Small_1",
		AssetType = "SmallFantasyTree",
		Position = Vector3.new(-64, 0, -76),
		RotationY = 110,
		Scale = 1.0,
		FootprintRadius = 2.4,
	},
	{
		Id = "Tree_NW_Small_2",
		AssetType = "SmallFantasyTree",
		Position = Vector3.new(-76, 0, -61),
		RotationY = 240,
		Scale = 0.92,
		FootprintRadius = 2.3,
	},
	{
		Id = "Tree_NE_Large",
		AssetType = "LargeFantasyTree",
		Position = Vector3.new(74, 0, -72),
		RotationY = 145,
		Scale = 1.12,
		FootprintRadius = 3.2,
	},
	{
		Id = "Tree_NE_Small_1",
		AssetType = "SmallFantasyTree",
		Position = Vector3.new(63, 0, -75),
		RotationY = 45,
		Scale = 0.95,
		FootprintRadius = 2.4,
	},
	{
		Id = "Tree_NE_Small_2",
		AssetType = "SmallFantasyTree",
		Position = Vector3.new(76, 0, -60),
		RotationY = 300,
		Scale = 1.0,
		FootprintRadius = 2.4,
	},
	{
		Id = "Tree_SW_Large",
		AssetType = "LargeFantasyTree",
		Position = Vector3.new(-74, 0, 72),
		RotationY = 80,
		Scale = 1.08,
		FootprintRadius = 3.2,
	},
	{
		Id = "Tree_SW_Small_1",
		AssetType = "SmallFantasyTree",
		Position = Vector3.new(-62, 0, 76),
		RotationY = 190,
		Scale = 0.95,
		FootprintRadius = 2.4,
	},
	{
		Id = "Tree_SE_Large",
		AssetType = "LargeFantasyTree",
		Position = Vector3.new(74, 0, 72),
		RotationY = 260,
		Scale = 1.1,
		FootprintRadius = 3.2,
	},
	{
		Id = "Tree_SE_Small_1",
		AssetType = "SmallFantasyTree",
		Position = Vector3.new(76, 0, 59),
		RotationY = 15,
		Scale = 0.96,
		FootprintRadius = 2.4,
	},

	-- Stylized Low-Poly Rocks tucked along outer perimeter
	{
		Id = "Rock_NW",
		AssetType = "LowPolyRock",
		Position = Vector3.new(-66, 0, -64),
		RotationY = 30,
		Scale = 1.15,
		FootprintRadius = 3.6,
	},
	{
		Id = "Rock_NE_1",
		AssetType = "LowPolyRock",
		Position = Vector3.new(47, 0, -76),
		RotationY = 120,
		Scale = 1.1,
		FootprintRadius = 3.5,
	},
	{
		Id = "Rock_NE_2",
		AssetType = "LowPolyRock",
		Position = Vector3.new(75, 0, -40),
		RotationY = 215,
		Scale = 1.05,
		FootprintRadius = 3.4,
	},
	{
		Id = "Rock_SW",
		AssetType = "LowPolyRock",
		Position = Vector3.new(-74, 0, 38),
		RotationY = 65,
		Scale = 1.1,
		FootprintRadius = 3.5,
	},
	{
		Id = "Rock_SE",
		AssetType = "LowPolyRock",
		Position = Vector3.new(54, 0, 77),
		RotationY = 310,
		Scale = 1.0,
		FootprintRadius = 3.3,
	},

	-- Cute Small Mushrooms near tree/rock clusters (purely non-blocking)
	{
		Id = "Mushroom_NW",
		AssetType = "SmallMushroom",
		Position = Vector3.new(-58, 0, -72),
		RotationY = 25,
		Scale = 1.1,
		FootprintRadius = 1.5,
	},
	{
		Id = "Mushroom_NE",
		AssetType = "SmallMushroom",
		Position = Vector3.new(68, 0, -65),
		RotationY = 140,
		Scale = 1.0,
		FootprintRadius = 1.5,
	},
	{
		Id = "Mushroom_SW",
		AssetType = "SmallMushroom",
		Position = Vector3.new(-54, 0, 77),
		RotationY = 220,
		Scale = 1.05,
		FootprintRadius = 1.5,
	},
	{
		Id = "Mushroom_SE",
		AssetType = "SmallMushroom",
		Position = Vector3.new(72, 0, 48),
		RotationY = 300,
		Scale = 1.15,
		FootprintRadius = 1.5,
	},
}

local ArenaConfig = {
	ArenaName = "ArenaGear_Arena",
	-- Fallback names checked in Workspace before ever creating a new map (protects pre-built maps)
	ExistingArenaCandidateNames = table.freeze({
		"ArenaGear_Arena",
		"Arena",
		"ArenaMap",
		"Map",
	}),
	ArenaVersion = 1,

	Tags = table.freeze({
		Arena = "Arena",
		PlayerSpawn = "PlayerSpawn",
		EnemySpawn = "EnemySpawn",
		Decoration = "Decoration",
		Enemy = "Enemy",
	}),

	Folders = table.freeze({
		Ground = "Ground",
		Boundaries = "Boundaries",
		Decorations = "Decorations",
		SpawnPoints = "SpawnPoints",
		EnemySpawns = "EnemySpawns",
		Enemies = "Enemies",
		PlayerBarriers = "PlayerBarriers",
	}),

	CollisionGroups = table.freeze({
		Player = "ArenaPlayer",
		Enemy = "ArenaEnemy",
		PlayerBarrier = "ArenaPlayerBarrier",
	}),

	-- Purpose-driven collision rules for every decoration type:
	--   NonBlocking : crystals, magic circle, mushrooms, decorative portal never block movement
	--   TrunkOnly   : tree trunks have solid collision; foliage puffs never block players/enemies
	--   SolidBase   : stone pillars and main boulders block cleanly without snagging corners
	CollisionRules = table.freeze({
		SmallFantasyTree = "TrunkOnly",
		LargeFantasyTree = "TrunkOnly",
		LowPolyRock = "SolidBase",
		AncientStonePillar = "SolidBase",
		BlueGlowingCrystal = "NonBlocking",
		PurpleGlowingCrystal = "NonBlocking",
		SmallMushroom = "NonBlocking",
		AncientPortal = "NonBlocking",
		CircularMagicCircle = "NonBlocking",
	} :: { [AssetType]: DecorationCollisionMode }),

	-- Drop-in model replacement registry path inside ReplicatedStorage
	Assets = table.freeze({
		RootFolderName = "Assets",
		ModelFolderName = "ArenaModels",
		ModelNames = table.freeze({
			SmallFantasyTree = { "SmallFantasyTree", "01_SmallFantasyTree" },
			LargeFantasyTree = { "LargeFantasyTree", "02_LargeFantasyTree" },
			LowPolyRock = { "LowPolyRock", "03_LowPolyRock" },
			BlueGlowingCrystal = { "BlueGlowingCrystal", "04_BlueGlowingCrystal" },
			PurpleGlowingCrystal = { "PurpleGlowingCrystal", "05_PurpleGlowingCrystal" },
			AncientStonePillar = { "AncientStonePillar", "06_AncientStonePillar" },
			SmallMushroom = { "SmallMushroom", "07_SmallMushroom" },
			AncientPortal = { "AncientPortal", "08_AncientPortal" },
			CircularMagicCircle = { "CircularMagicCircle", "09_CircularMagicCircle" },
		}),
	}),

	Dimensions = table.freeze({
		ArenaSize = ARENA_SIZE, -- 180 x 180 studs
		ArenaHalfSize = ARENA_HALF, -- 90 studs
		GroundThickness = 4,
		GrassSurfaceY = -0.05,
		StoneSurfaceY = 0.0,

		CombatZoneSize = COMBAT_SIZE, -- 90 x 90 studs
		CombatZoneHalfSize = COMBAT_HALF, -- 45 studs
		CombatCircleDiameter = COMBAT_SIZE,
		CombatCircleRadius = COMBAT_HALF,
		CombatDecorationKeepOutRadius = 47.0,

		GatewayWidth = GATEWAY_WIDTH,
		WallThickness = WALL_THICKNESS,
		WallHeight = WALL_HEIGHT,
	}),

	Boundary = table.freeze({
		PlayableHalfSize = 84.0, -- Authoritative playable square [-84, +84]
		BarrierHeight = 48.0, -- Invisible vertical anti-jump / anti-dash player containment
		BarrierThickness = 2.0,
		MinSafeY = -8.0,
		MaxSafeY = 26.0, -- Prevents glitching/dashing over top of perimeter walls
		RespawnHeightOffset = 3.5,
		WallSegments = table.freeze(wallSegments),
	}),

	PlayerSpawn = table.freeze({
		Position = Vector3.new(0, 0, 0),
		LookTarget = Vector3.new(0, 0, -20), -- Faces cleanly into the arena interior (North / Up on screen)
		SpawnHeightOffset = 3.5,
		MarkerSize = Vector3.new(6, 0.1, 6),
		ClearanceRadius = 6.0,
	}),

	EnemySpawns = table.freeze({
		MinRadius = 55.0,
		MaxRadius = 65.0,
		SpawnHeightOffset = 3.0,
		ObstacleClearanceMargin = 3.0,
		EnemySpacingMargin = 4.0,
		MinDistanceFromPlayer = 36.0, -- Never spawns right next to a player
		FallbackMinDistanceFromPlayer = 26.0, -- Farthest legal fallback when player hugs perimeter
		-- Server-side viewport footprint estimate matching Camera config (no client trust needed)
		EstimatedViewHalfWidth = 34.0,
		EstimatedViewHalfDepth = 26.0,
		InitialTestCount = 10, -- Stage 2 verification: 10 normal enemies from all 4 directions
		AutoRespawnOnDeath = true,
		RespawnDelay = 2.0,
		CandidateSamplesPerSpawn = 24,
		Sectors = table.freeze({
			{ Direction = "North", CenterAngleDeg = 270, HalfSpreadDeg = 22, Count = 4 },
			{ Direction = "South", CenterAngleDeg = 90, HalfSpreadDeg = 22, Count = 4 },
			{ Direction = "East", CenterAngleDeg = 0, HalfSpreadDeg = 22, Count = 4 },
			{ Direction = "West", CenterAngleDeg = 180, HalfSpreadDeg = 22, Count = 4 },
		} :: { SpawnSectorConfig }),
		DefaultEnemy = table.freeze({
			Name = "ArenaSlime",
			MaxHealth = 30,
			MoveSpeed = 11.0,
			BodyRadius = 2.0,
			BodyHeight = 3.8,
			BodyColor = Color3.fromRGB(235, 82, 92),
			AccentColor = Color3.fromRGB(255, 224, 130),
		} :: EnemyStatsConfig),
	}),

	EnemyMovement = table.freeze({
		SeparationRadius = 5.2, -- Soft repulsion radius preventing enemy stacking
		SeparationWeight = 1.45,
		ObstacleAvoidanceMargin = 2.4, -- Extra clearance around trees, pillars, and rocks
		ObstacleAvoidanceWeight = 2.4,
		ArrivalStopDistance = 2.8, -- Stops smoothly at melee range without overlapping player
		MaxSpeedClamp = 24.0,
		-- Adaptive server tick rate based on active enemy count (avoids expensive per-frame updates)
		AdaptiveHz = table.freeze({
			LowCountThreshold = 15,
			LowCountHz = 30,
			MediumCountThreshold = 40,
			MediumCountHz = 20,
			HighCountThreshold = 80,
			HighCountHz = 12,
			CrowdHz = 8,
		}),
	}),

	Camera = table.freeze({
		BaseHeight = 56.0, -- High Brotato-style top-down framing
		BackOffsetZ = 26.0, -- Slight tilt (~65 deg pitch) so 3D low-poly depth stays crisp
		FieldOfView = 45.0,
		FollowSmoothness = 10.0, -- Exponential smoothing rate
		MinHeightAboveGround = 16.0, -- Strictly prevents ground penetration
		ReferenceAspect = 16 / 9,
		MinMobileZoomScale = 1.0,
		MaxMobileZoomScale = 1.42, -- Gently zooms out on narrow/portrait mobile displays
	}),

	Palette = table.freeze({
		GrassMain = Color3.fromRGB(115, 204, 67),
		GrassAccent = Color3.fromRGB(98, 186, 56),
		StoneCream = Color3.fromRGB(223, 216, 200),
		StoneLight = Color3.fromRGB(203, 197, 184),
		StoneMid = Color3.fromRGB(170, 167, 158),
		StoneDark = Color3.fromRGB(133, 134, 130),
		WoodTrim = Color3.fromRGB(171, 114, 65),
		BarkWarm = Color3.fromRGB(141, 91, 60),
		LeafDeep = Color3.fromRGB(59, 156, 71),
		LeafMid = Color3.fromRGB(82, 189, 78),
		LeafBright = Color3.fromRGB(122, 217, 87),
		RockLight = Color3.fromRGB(215, 218, 223),
		RockMid = Color3.fromRGB(183, 189, 196),
		CrystalBlue = Color3.fromRGB(56, 236, 255),
		CrystalBlueDeep = Color3.fromRGB(22, 179, 230),
		CrystalPurple = Color3.fromRGB(184, 102, 255),
		CrystalPurpleDeep = Color3.fromRGB(125, 58, 232),
		MushroomCap = Color3.fromRGB(234, 89, 60),
		MushroomStem = Color3.fromRGB(245, 236, 215),
		RuneGlow = Color3.fromRGB(124, 238, 255),
		BoundaryCurb = Color3.fromRGB(190, 184, 170),
	}),

	Decorations = table.freeze(decorations),
}

return table.freeze(ArenaConfig)

--!strict
--[[
	LobbyConfig.luau
	Centralized configuration, 100x100 plaza spatial layout, 6-state Run/Lobby state machine types,
	and shared LobbySync payload contracts for ArenaGear Stage 7.6.

	Spatial Isolation:
	- Existing 180x180 Arena sits at origin (0, 0, 0) covering X/Z in [-90, 90].
	- Lobby Plaza sits at (0, 0, 420) covering X in [-50, 50], Z in [370, 470] — completely isolated
	  with > 280 studs physical separation AND server-authoritative ActiveRun state checks.
]]

export type PlayerGameState =
	"LoadingProfile"
	| "Lobby"
	| "StartingRun"
	| "ActiveRun"
	| "Settling"
	| "ReturningToLobby"

export type ProfileLoadUiStatus = "Loading" | "Loaded" | "ReadOnly" | "Failed"

export type LobbySyncPayload = {
	Type: "LobbySync",
	GameState: PlayerGameState,
	ProfileLoadStatus: ProfileLoadUiStatus,
	Gems: number,
	ProfileWritable: boolean,
	SelectedCharacter: string,
	SelectedWeapon: string,
	BestWave: number,
	BestScore: number,
	BestSurvivalTime: number,
	BestBossDefeated: boolean,
	TotalRuns: number,
	TotalWins: number,
	TotalKills: number,
	UnlockedCharactersCount: number,
	TotalCharactersCount: number,
	UnlockedWeaponsCount: number,
	TotalWeaponsCount: number,
	UnlockedAchievementsCount: number,
	TotalAchievementsCount: number,
	PendingRewardCommit: boolean,
}

local LOBBY_CENTER = Vector3.new(0, 0, 420)

local LobbyConfig = {
	RootFolderName = "ArenaGear_Lobby",
	Center = LOBBY_CENTER,
	PlazaSize = 100, -- 100x100 studs cozy fantasy town hub
	PlazaHalfSize = 50,
	FloorSurfaceY = 0,
	WallHeight = 5.5,
	InvisibleBarrierHeight = 28,

	Spawn = table.freeze({
		-- Faces directly toward the central glowing blue magic portal
		Position = LOBBY_CENTER + Vector3.new(0, 3.5, 22),
		LookTarget = LOBBY_CENTER + Vector3.new(0, 3.5, 0),
	}),

	Zones = table.freeze({
		PortalCenter = LOBBY_CENTER + Vector3.new(0, 0, 0),
		CharacterZone = LOBBY_CENTER + Vector3.new(-28, 0, 0),
		WeaponZone = LOBBY_CENTER + Vector3.new(28, 0, 0),
		AchievementWall = LOBBY_CENTER + Vector3.new(0, 0, -34),
		MonsterCorner = LOBBY_CENTER + Vector3.new(-28, 0, -28),
		EquipmentCorner = LOBBY_CENTER + Vector3.new(28, 0, -28),
		SynergyCorner = LOBBY_CENTER + Vector3.new(28, 0, 26),
	}),

	Palette = table.freeze({
		SandFloor = Color3.fromRGB(224, 202, 162),
		CobbleStone = Color3.fromRGB(162, 168, 178),
		LightStone = Color3.fromRGB(194, 200, 210),
		GrassBorder = Color3.fromRGB(122, 184, 96),
		WarmWood = Color3.fromRGB(146, 98, 62),
		DarkTimber = Color3.fromRGB(96, 66, 44),
		RoofOrange = Color3.fromRGB(218, 122, 46),
		RoofBlue = Color3.fromRGB(66, 134, 214),
		RoofGreen = Color3.fromRGB(78, 168, 108),
		PortalCyan = Color3.fromRGB(82, 234, 255),
		PortalBlue = Color3.fromRGB(42, 148, 255),
		GoldTrim = Color3.fromRGB(246, 204, 78),
	}),

	Timings = table.freeze({
		InitialProfileLoadWaitSeconds = 2.0,
		ReturnToLobbySettlementWaitSeconds = 3.0,
		ActionCooldownSeconds = 0.8,
	}),
}

return table.freeze(LobbyConfig)

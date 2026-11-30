--!strict
--[[
	WaveConfig.luau
	Configurable 10-wave (600s) combat pacing, enemy difficulty scaling, Elite schedule,
	Final Boss parameters, and hard spawn caps for ArenaGear Stage 6.
]]

export type WaveDefinition = {
	Wave: number,
	Duration: number, -- Seconds (60s per wave)
	SpawnInterval: number, -- Seconds between normal spawn batches
	BatchCount: number, -- Enemies spawned per tick
	MaxSpawnsInWave: number, -- Hard cap on total normal spawns during this wave
	HealthMultiplier: number, -- Multiplies base 30 HP
	DamageMultiplier: number, -- Multiplies base 8 melee damage
	SpeedMultiplier: number, -- Gentle move-speed scaling
	HasElite: boolean,
	EliteSpawnOffsetSeconds: number, -- Seconds into wave when Elite appears
}

export type SpecialEnemyProfile = {
	Name: string,
	DisplayName: string,
	Tier: "Elite" | "Boss",
	BaseMaxHealth: number,
	BaseDamage: number,
	MoveSpeed: number,
	BodyRadius: number,
	BodyHeight: number,
	BodyColor: Color3,
	AccentColor: Color3,
	ExpDrop: number,
	CoinDrop: number,
}

local WAVES: { WaveDefinition } = {
	table.freeze({ Wave = 1,  Duration = 60, SpawnInterval = 3.2, BatchCount = 2, MaxSpawnsInWave = 24, HealthMultiplier = 1.00, DamageMultiplier = 1.00, SpeedMultiplier = 1.00, HasElite = false, EliteSpawnOffsetSeconds = 0 }),
	table.freeze({ Wave = 2,  Duration = 60, SpawnInterval = 2.9, BatchCount = 2, MaxSpawnsInWave = 28, HealthMultiplier = 1.20, DamageMultiplier = 1.05, SpeedMultiplier = 1.02, HasElite = false, EliteSpawnOffsetSeconds = 0 }),
	table.freeze({ Wave = 3,  Duration = 60, SpawnInterval = 2.6, BatchCount = 2, MaxSpawnsInWave = 32, HealthMultiplier = 1.45, DamageMultiplier = 1.15, SpeedMultiplier = 1.04, HasElite = true,  EliteSpawnOffsetSeconds = 25 }),
	table.freeze({ Wave = 4,  Duration = 60, SpawnInterval = 2.4, BatchCount = 3, MaxSpawnsInWave = 36, HealthMultiplier = 1.70, DamageMultiplier = 1.25, SpeedMultiplier = 1.06, HasElite = false, EliteSpawnOffsetSeconds = 0 }),
	table.freeze({ Wave = 5,  Duration = 60, SpawnInterval = 2.2, BatchCount = 3, MaxSpawnsInWave = 40, HealthMultiplier = 2.00, DamageMultiplier = 1.35, SpeedMultiplier = 1.08, HasElite = true,  EliteSpawnOffsetSeconds = 20 }),
	table.freeze({ Wave = 6,  Duration = 60, SpawnInterval = 2.0, BatchCount = 3, MaxSpawnsInWave = 44, HealthMultiplier = 2.35, DamageMultiplier = 1.45, SpeedMultiplier = 1.10, HasElite = false, EliteSpawnOffsetSeconds = 0 }),
	table.freeze({ Wave = 7,  Duration = 60, SpawnInterval = 1.8, BatchCount = 3, MaxSpawnsInWave = 48, HealthMultiplier = 2.75, DamageMultiplier = 1.55, SpeedMultiplier = 1.12, HasElite = true,  EliteSpawnOffsetSeconds = 20 }),
	table.freeze({ Wave = 8,  Duration = 60, SpawnInterval = 1.6, BatchCount = 4, MaxSpawnsInWave = 52, HealthMultiplier = 3.20, DamageMultiplier = 1.70, SpeedMultiplier = 1.14, HasElite = false, EliteSpawnOffsetSeconds = 0 }),
	table.freeze({ Wave = 9,  Duration = 60, SpawnInterval = 1.4, BatchCount = 4, MaxSpawnsInWave = 56, HealthMultiplier = 3.70, DamageMultiplier = 1.85, SpeedMultiplier = 1.16, HasElite = true,  EliteSpawnOffsetSeconds = 18 }),
	table.freeze({ Wave = 10, Duration = 60, SpawnInterval = 2.4, BatchCount = 2, MaxSpawnsInWave = 24, HealthMultiplier = 4.20, DamageMultiplier = 2.00, SpeedMultiplier = 1.18, HasElite = false, EliteSpawnOffsetSeconds = 0 }),
}

local WaveConfig = {
	TotalWaves = #WAVES,
	WaveDurationSeconds = 60,
	-- Safety caps preventing unbounded enemy flooding
	MaxAliveEnemiesPerRun = 26,
	MinSpawnIntervalSeconds = 0.9,
	BossWaveNumber = 10,
	BossSpawnOffsetSeconds = 2, -- Spawns right as Wave 10 (the 10th minute) begins

	NormalEnemyBase = table.freeze({
		Name = "ArenaSlime",
		BaseMaxHealth = 30,
		BaseDamage = 8,
		BaseMoveSpeed = 11.0,
		BodyRadius = 2.0,
		BodyHeight = 3.8,
		BodyColor = Color3.fromRGB(235, 82, 92),
		AccentColor = Color3.fromRGB(255, 224, 130),
		ExpDrop = 5,
		CoinDrop = 3,
	}),

	EliteProfile = table.freeze({
		Name = "ArenaEliteBrute",
		DisplayName = "精英守卫",
		Tier = "Elite",
		BaseMaxHealth = 140,
		BaseDamage = 14,
		MoveSpeed = 10.2,
		BodyRadius = 2.9,
		BodyHeight = 5.4,
		BodyColor = Color3.fromRGB(168, 66, 228),
		AccentColor = Color3.fromRGB(255, 226, 78),
		ExpDrop = 25,
		CoinDrop = 15,
	} :: SpecialEnemyProfile),

	BossProfile = table.freeze({
		Name = "ArenaOverlordBoss",
		DisplayName = "竞技场霸主",
		Tier = "Boss",
		BaseMaxHealth = 1200,
		BaseDamage = 20,
		MoveSpeed = 9.5,
		BodyRadius = 4.4,
		BodyHeight = 7.8,
		BodyColor = Color3.fromRGB(196, 36, 56),
		AccentColor = Color3.fromRGB(255, 198, 52),
		ExpDrop = 100,
		CoinDrop = 50,
	} :: SpecialEnemyProfile),

	Waves = table.freeze(WAVES),
}

function WaveConfig.GetWave(waveNumber: number): WaveDefinition
	local clamped = math.clamp(math.floor(waveNumber), 1, #WAVES)
	return WAVES[clamped]
end

return table.freeze(WaveConfig)

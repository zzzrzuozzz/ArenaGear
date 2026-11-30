--!strict
--[[
	WaveService.luau
	Server-authoritative 10-wave combat pacing, difficulty scaling, Elite schedule,
	and Final Boss spawner for ArenaGear (Stage 6).

	Safety Guarantees:
	- Driven by a single Heartbeat step over active per-player runners (zero runaway while-loops).
	- Every spawn, wave transition, alert, and HUD sync is strictly guarded by (player, RunId).
	- Enforces MaxAliveEnemiesPerRun, MaxSpawnsInWave, and MinSpawnIntervalSeconds hard caps.
	- Reuses EnemySpawnService (ground raycast, wall/obstacle rejection, offscreen priority)
	  and EnemyHealthService / EnemyAttackService without duplicating enemy pipelines.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RobloxRunService = game:GetService("RunService")

local SharedFolder = ReplicatedStorage:WaitForChild("Shared")
local ArenaSharedFolder = SharedFolder:WaitForChild("Arena")
local ArenaConfig = require(ArenaSharedFolder:WaitForChild("ArenaConfig") :: ModuleScript)
local RunSharedFolder = SharedFolder:WaitForChild("Run")
local RunConfig = require(RunSharedFolder:WaitForChild("RunConfig") :: ModuleScript)
local WaveConfig = require(RunSharedFolder:WaitForChild("WaveConfig") :: ModuleScript)

local RunServerFolder = script.Parent :: Folder
local RunStateService = require(RunServerFolder:WaitForChild("RunStateService") :: ModuleScript)

local ServerFolder = RunServerFolder.Parent :: Folder
local ArenaServerFolder = ServerFolder:WaitForChild("Arena") :: Folder
local EnemySpawnService = require(ArenaServerFolder:WaitForChild("EnemySpawnService") :: ModuleScript)

local CombatFolder = ServerFolder:WaitForChild("Combat") :: Folder
local EnemyHealthService = require(CombatFolder:WaitForChild("EnemyHealthService") :: ModuleScript)

local ProgressionFolder = ServerFolder:WaitForChild("Progression") :: Folder
local PlayerProgressionService = require(ProgressionFolder:WaitForChild("PlayerProgressionService") :: ModuleScript)

type WaveRunner = {
	Player: Player,
	RunId: number,
	CurrentWave: number,
	WaveStartTime: number,
	NextSpawnTime: number,
	SpawnedInWave: number,
	EliteSpawnedInWave: boolean,
	BossSpawned: boolean,
	NextHudSyncTime: number,
}

local WaveService = {}

local isInitialized = false
local activeRunners: { [Player]: WaveRunner } = {}
local heartbeatConn: RBXScriptConnection? = nil

local function sendRunAlert(
	player: Player,
	alertType: "WaveStart" | "EliteSpawn" | "BossSpawn",
	title: string,
	subtitle: string
)
	if not player.Parent then
		return
	end
	local payload: RunConfig.RunAlertPayload = {
		Type = "RunAlert",
		AlertType = alertType,
		Title = title,
		Subtitle = subtitle,
	}
	PlayerProgressionService.SendToPlayer(player, payload)
end

local function addSpecialVisualCrown(model: Model, accentColor: Color3, radius: number, height: number, isBoss: boolean)
	local root = model.PrimaryPart or model:FindFirstChild("HumanoidRootPart")
	if not root or not root:IsA("BasePart") then
		return
	end

	local halo = Instance.new("Part")
	halo.Name = if isBoss then "BossCrownHalo" else "EliteCrownHalo"
	halo.Shape = Enum.PartType.Cylinder
	local diameter = radius * (if isBoss then 1.55 else 1.35)
	halo.Size = Vector3.new(if isBoss then 0.55 else 0.35, diameter, diameter)
	halo.CFrame = root.CFrame * CFrame.new(0, height * 0.72, 0) * CFrame.Angles(0, 0, math.rad(90))
	halo.Color = accentColor
	halo.Material = Enum.Material.Neon
	halo.CanCollide = false
	halo.CanQuery = false
	halo.CanTouch = false
	halo.Massless = true
	halo.CollisionGroup = ArenaConfig.CollisionGroups.Enemy
	halo.Parent = model

	local weld = Instance.new("WeldConstraint")
	weld.Part0 = root
	weld.Part1 = halo
	weld.Parent = halo
end

local function buildNormalEnemyStats(waveDef: WaveConfig.WaveDefinition): (ArenaConfig.EnemyStatsConfig, EnemySpawnService.SpawnMetadata)
	local base = WaveConfig.NormalEnemyBase
	local scaledMaxHp = math.max(10, math.floor(base.BaseMaxHealth * waveDef.HealthMultiplier + 0.5))
	local scaledDamage = math.max(1, math.floor(base.BaseDamage * waveDef.DamageMultiplier + 0.5))
	local scaledSpeed = base.BaseMoveSpeed * waveDef.SpeedMultiplier

	local stats: ArenaConfig.EnemyStatsConfig = {
		Name = base.Name,
		MaxHealth = scaledMaxHp,
		MoveSpeed = scaledSpeed,
		BodyRadius = base.BodyRadius,
		BodyHeight = base.BodyHeight,
		BodyColor = base.BodyColor,
		AccentColor = base.AccentColor,
	}

	local meta: EnemySpawnService.SpawnMetadata = {
		EnemyTier = "Normal",
		AttackDamage = scaledDamage,
		ExpDropValue = base.ExpDrop,
		CoinDropValue = base.CoinDrop,
		DisplayName = "竞技场史莱姆",
	}

	return stats, meta
end

local function buildSpecialEnemyStats(
	profile: WaveConfig.SpecialEnemyProfile,
	waveDef: WaveConfig.WaveDefinition
): (ArenaConfig.EnemyStatsConfig, EnemySpawnService.SpawnMetadata)
	-- Elites scale gently with wave; Boss uses its tuned Wave 10 BossProfile directly
	local hpMult = if profile.Tier == "Boss" then 1.0 else (0.75 + waveDef.HealthMultiplier * 0.45)
	local dmgMult = if profile.Tier == "Boss" then 1.0 else (0.85 + waveDef.DamageMultiplier * 0.25)

	local scaledMaxHp = math.max(50, math.floor(profile.BaseMaxHealth * hpMult + 0.5))
	local scaledDamage = math.max(2, math.floor(profile.BaseDamage * dmgMult + 0.5))

	local stats: ArenaConfig.EnemyStatsConfig = {
		Name = profile.Name,
		MaxHealth = scaledMaxHp,
		MoveSpeed = profile.MoveSpeed,
		BodyRadius = profile.BodyRadius,
		BodyHeight = profile.BodyHeight,
		BodyColor = profile.BodyColor,
		AccentColor = profile.AccentColor,
	}

	local meta: EnemySpawnService.SpawnMetadata = {
		EnemyTier = profile.Tier,
		AttackDamage = scaledDamage,
		ExpDropValue = profile.ExpDrop,
		CoinDropValue = profile.CoinDrop,
		DisplayName = profile.DisplayName,
	}

	return stats, meta
end

local function spawnNormalBatch(runner: WaveRunner, waveDef: WaveConfig.WaveDefinition)
	if not RunStateService.IsRunActive(runner.Player, runner.RunId) then
		return
	end

	local aliveCount = EnemySpawnService.GetActiveCountByRunId(runner.RunId, runner.Player.UserId)
	local roomByAliveCap = WaveConfig.MaxAliveEnemiesPerRun - aliveCount
	local roomByWaveCap = waveDef.MaxSpawnsInWave - runner.SpawnedInWave
	local allowedCount = math.min(waveDef.BatchCount, roomByAliveCap, roomByWaveCap)

	if allowedCount <= 0 then
		return
	end

	local stats, baseMeta = buildNormalEnemyStats(waveDef)
	for _ = 1, allowedCount do
		if not RunStateService.IsRunActive(runner.Player, runner.RunId) then
			return
		end
		local meta: EnemySpawnService.SpawnMetadata = {
			RunId = runner.RunId,
			OwnerUserId = runner.Player.UserId,
			EnemyTier = baseMeta.EnemyTier,
			AttackDamage = baseMeta.AttackDamage,
			ExpDropValue = baseMeta.ExpDropValue,
			CoinDropValue = baseMeta.CoinDropValue,
			DisplayName = baseMeta.DisplayName,
		}
		local rec = EnemySpawnService.SpawnEnemy(nil, stats, meta)
		if rec then
			runner.SpawnedInWave += 1
		end
	end
end

local function spawnElite(runner: WaveRunner, waveDef: WaveConfig.WaveDefinition): boolean
	if not RunStateService.IsRunActive(runner.Player, runner.RunId) then
		return false
	end

	local profile = WaveConfig.EliteProfile
	local stats, baseMeta = buildSpecialEnemyStats(profile, waveDef)
	local meta: EnemySpawnService.SpawnMetadata = {
		RunId = runner.RunId,
		OwnerUserId = runner.Player.UserId,
		EnemyTier = "Elite",
		AttackDamage = baseMeta.AttackDamage,
		ExpDropValue = baseMeta.ExpDropValue,
		CoinDropValue = baseMeta.CoinDropValue,
		DisplayName = profile.DisplayName,
	}

	local rec = EnemySpawnService.SpawnEnemy(nil, stats, meta)
	if not rec then
		return false
	end

	addSpecialVisualCrown(rec.Model, profile.AccentColor, profile.BodyRadius, profile.BodyHeight, false)
	sendRunAlert(
		runner.Player,
		"EliteSpawn",
		`精英来袭：{profile.DisplayName}`,
		`第 {runner.CurrentWave} 波强敌已进入竞技场！`
	)
	print(`[WaveService] Spawned Elite '{profile.DisplayName}' (HP={stats.MaxHealth}, DMG={baseMeta.AttackDamage}) for {runner.Player.Name} RunId={runner.RunId}`)
	return true
end

local function spawnBoss(runner: WaveRunner, waveDef: WaveConfig.WaveDefinition): boolean
	if not RunStateService.IsRunActive(runner.Player, runner.RunId) then
		return false
	end

	local profile = WaveConfig.BossProfile
	local stats, baseMeta = buildSpecialEnemyStats(profile, waveDef)
	local meta: EnemySpawnService.SpawnMetadata = {
		RunId = runner.RunId,
		OwnerUserId = runner.Player.UserId,
		EnemyTier = "Boss",
		AttackDamage = baseMeta.AttackDamage,
		ExpDropValue = baseMeta.ExpDropValue,
		CoinDropValue = baseMeta.CoinDropValue,
		DisplayName = profile.DisplayName,
	}

	local rec = EnemySpawnService.SpawnEnemy(nil, stats, meta)
	if not rec then
		return false
	end

	addSpecialVisualCrown(rec.Model, profile.AccentColor, profile.BodyRadius, profile.BodyHeight, true)
	RunStateService.SetActiveBoss(runner.Player, runner.RunId, rec.Model, profile.DisplayName)
	sendRunAlert(
		runner.Player,
		"BossSpawn",
		`最终 Boss 降临：{profile.DisplayName}`,
		"击败 Boss 即可赢得本局胜利！"
	)
	print(`[WaveService] Spawned Final Boss '{profile.DisplayName}' (HP={stats.MaxHealth}, DMG={baseMeta.AttackDamage}) for {runner.Player.Name} RunId={runner.RunId}`)
	return true
end

function WaveService.PushHudSync(player: Player)
	if not player.Parent then
		return
	end
	local state = RunStateService.GetState(player)
	if not state then
		return
	end

	local elapsed = RunStateService.GetElapsedSeconds(state)
	local remaining = math.max(0, RunConfig.Run.TargetDurationSeconds - elapsed)
	local aliveCount = if state.RunStatus == "Active" and state.RunId > 0
		then EnemySpawnService.GetActiveCountByRunId(state.RunId, player.UserId)
		else 0

	local bossActive = false
	local bossName: string? = nil
	local bossHealth: number? = nil
	local bossMaxHealth: number? = nil

	if state.RunStatus == "Active" and state.ActiveBossModel and EnemyHealthService.IsAlive(state.ActiveBossModel) then
		local hp, maxHp = EnemyHealthService.GetHealth(state.ActiveBossModel)
		if maxHp > 0 then
			bossActive = true
			bossName = state.BossName or WaveConfig.BossProfile.DisplayName
			bossHealth = hp
			bossMaxHealth = maxHp
		end
	end

	local payload: RunConfig.RunHudSyncPayload = {
		Type = "RunSync",
		RunId = state.RunId,
		RunStatus = state.RunStatus,
		CurrentWave = state.CurrentWave,
		TotalWaves = WaveConfig.TotalWaves,
		RemainingSeconds = remaining,
		ElapsedSeconds = elapsed,
		AliveEnemyCount = aliveCount,
		BossActive = bossActive,
		BossName = bossName,
		BossHealth = bossHealth,
		BossMaxHealth = bossMaxHealth,
	}

	PlayerProgressionService.SendToPlayer(player, payload)
end

local function enterWave(runner: WaveRunner, newWave: number, now: number)
	local clamped = math.clamp(newWave, 1, WaveConfig.TotalWaves)
	runner.CurrentWave = clamped
	runner.WaveStartTime = now
	runner.SpawnedInWave = 0
	runner.EliteSpawnedInWave = false
	runner.NextSpawnTime = now + 0.6

	RunStateService.SetCurrentWave(runner.Player, runner.RunId, clamped)

	local subtitle = if clamped >= WaveConfig.BossWaveNumber
		then "最终波次！准备迎战竞技场霸主！"
		else `敌群强度提升，坚持生存并武装自己！`
	sendRunAlert(runner.Player, "WaveStart", `第 {clamped} / {WaveConfig.TotalWaves} 波`, subtitle)
	WaveService.PushHudSync(runner.Player)
end

local function stepRunner(runner: WaveRunner, now: number)
	local player = runner.Player
	if not RunStateService.IsRunActive(player, runner.RunId) then
		activeRunners[player] = nil
		return
	end

	local waveDef = WaveConfig.GetWave(runner.CurrentWave)
	local waveElapsed = now - runner.WaveStartTime

	-- Advance waves smoothly every WaveDurationSeconds up to TotalWaves
	if runner.CurrentWave < WaveConfig.TotalWaves and waveElapsed >= waveDef.Duration then
		enterWave(runner, runner.CurrentWave + 1, now)
		waveDef = WaveConfig.GetWave(runner.CurrentWave)
		waveElapsed = 0
	end

	-- Timed Elite spawn for configured waves (Waves 3, 5, 7, 9)
	if waveDef.HasElite and not runner.EliteSpawnedInWave and waveElapsed >= waveDef.EliteSpawnOffsetSeconds then
		if spawnElite(runner, waveDef) then
			runner.EliteSpawnedInWave = true
		end
	end

	-- Final Boss spawn at Wave 10 (the 10th minute)
	if runner.CurrentWave >= WaveConfig.BossWaveNumber and not runner.BossSpawned and waveElapsed >= WaveConfig.BossSpawnOffsetSeconds then
		if spawnBoss(runner, waveDef) then
			runner.BossSpawned = true
			WaveService.PushHudSync(player)
		end
	end

	-- Normal enemy batch spawning (strictly rate-limited & capped)
	if now >= runner.NextSpawnTime then
		local interval = math.max(WaveConfig.MinSpawnIntervalSeconds, waveDef.SpawnInterval)
		runner.NextSpawnTime = now + interval
		spawnNormalBatch(runner, waveDef)
	end

	-- Periodic 2Hz HUD sync (wave, countdown, enemy count, Boss HP)
	if now >= runner.NextHudSyncTime then
		runner.NextHudSyncTime = now + RunConfig.Run.HudSyncIntervalSeconds
		WaveService.PushHudSync(player)
	end
end

function WaveService.Init()
	if isInitialized then
		return
	end
	isInitialized = true

	heartbeatConn = RobloxRunService.Heartbeat:Connect(function()
		local now = os.clock()
		-- Snapshot keys so removal during iteration is completely safe
		local snapshot: { WaveRunner } = {}
		for _, runner in pairs(activeRunners) do
			table.insert(snapshot, runner)
		end
		for _, runner in ipairs(snapshot) do
			stepRunner(runner, now)
		end
	end)

	print(`[WaveService] Initialized ({WaveConfig.TotalWaves} waves, cap={WaveConfig.MaxAliveEnemiesPerRun}/run, Boss at Wave {WaveConfig.BossWaveNumber})`)
end

function WaveService.StartWavesForRun(player: Player, runId: number)
	if not isInitialized then
		WaveService.Init()
	end
	if not RunStateService.IsRunActive(player, runId) then
		return
	end

	local now = os.clock()
	local runner: WaveRunner = {
		Player = player,
		RunId = runId,
		CurrentWave = 1,
		WaveStartTime = now,
		NextSpawnTime = now + 0.5,
		SpawnedInWave = 0,
		EliteSpawnedInWave = false,
		BossSpawned = false,
		NextHudSyncTime = now + RunConfig.Run.HudSyncIntervalSeconds,
	}

	activeRunners[player] = runner
	enterWave(runner, 1, now)
end

function WaveService.StopWavesForRun(player: Player)
	activeRunners[player] = nil
end

--[[
	Studio verification helper: jumps an Active Run directly to a specific wave (1..10).
]]
function WaveService.DebugJumpToWave(player: Player, waveNumber: number): boolean
	local runner = activeRunners[player]
	if not runner or not RunStateService.IsRunActive(player, runner.RunId) then
		return false
	end
	enterWave(runner, waveNumber, os.clock())
	return true
end

--[[
	Studio verification helper: spawns the Final Boss immediately during an Active Run.
]]
function WaveService.DebugSpawnBoss(player: Player): boolean
	local runner = activeRunners[player]
	if not runner or not RunStateService.IsRunActive(player, runner.RunId) then
		return false
	end
	if runner.BossSpawned then
		return false
	end
	local bossWaveDef = WaveConfig.GetWave(WaveConfig.BossWaveNumber)
	if spawnBoss(runner, bossWaveDef) then
		runner.BossSpawned = true
		WaveService.PushHudSync(player)
		return true
	end
	return false
end

return WaveService

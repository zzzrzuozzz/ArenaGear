--!strict
--[[
	EnemySpawnService.luau
	Server-authoritative enemy spawning service for ArenaGear.

	Requirements covered:
	- Spawns enemies around the four directions (North, South, East, West) on the 55–65 stud ring.
	- Strictly validates ground contact via Raycast (never floats or spawns off-map).
	- Strictly rejects positions inside walls, trees, rocks, pillars, or overlapping active enemies.
	- Never spawns directly beside players; prioritizes positions outside the player's top-down viewport,
	  falling back cleanly to the farthest legal ring position when offscreen spots are unavailable.
	- Wave-ready public API + Stage 2 test wave (10 normal enemies with respawn on death).
]]

local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local SharedFolder = ReplicatedStorage:WaitForChild("Shared")
local ArenaSharedFolder = SharedFolder:WaitForChild("Arena")
local ArenaConfig = require(ArenaSharedFolder:WaitForChild("ArenaConfig") :: ModuleScript)

local ArenaServerFolder = script.Parent :: Folder
local ArenaService = require(ArenaServerFolder:WaitForChild("ArenaService") :: ModuleScript)
local PlayerSpawnService = require(ArenaServerFolder:WaitForChild("PlayerSpawnService") :: ModuleScript)
local EnemyMovementService = require(ArenaServerFolder:WaitForChild("EnemyMovementService") :: ModuleScript)

export type Direction = ArenaConfig.Direction
export type EnemyStatsConfig = ArenaConfig.EnemyStatsConfig

export type SpawnMetadata = {
	RunId: number?,
	OwnerUserId: number?,
	EnemyTier: string?,
	AttackDamage: number?,
	ExpDropValue: number?,
	CoinDropValue: number?,
	DisplayName: string?,
}

export type EnemyRecord = {
	Id: number,
	Model: Model,
	Humanoid: Humanoid,
	RootPart: BasePart,
	SpawnDirection: Direction,
	SpawnPosition: Vector3,
	UsedOffscreenSpawn: boolean,
	RunId: number?,
	OwnerUserId: number?,
}

type CandidatePoint = {
	Position: Vector3,
	Direction: Direction,
	GroundY: number,
	NearestPlayerDist: number,
	IsOffscreen: boolean,
}

local EnemySpawnService = {}

local ALL_DIRECTIONS: { Direction } = { "North", "South", "East", "West" }

local isInitialized = false
local autoRespawnEnabled = ArenaConfig.EnemySpawns.AutoRespawnOnDeath
local nextEnemyId = 1
local enemiesFolder: Folder? = nil
local activeEnemies: { [Model]: EnemyRecord } = {}
local spawnHandlers: { (record: EnemyRecord) -> () } = {}
local rng = Random.new()

-- =============================================================================
-- Spawn Position Validation (Authoritative Server Logic)
-- =============================================================================

local function ensureEnemiesFolder(): Folder
	if enemiesFolder and enemiesFolder.Parent then
		return enemiesFolder
	end

	local arenaRoot = ArenaService.GetArenaRoot() or workspace
	local folderName = ArenaConfig.Folders.Enemies
	local existing = arenaRoot:FindFirstChild(folderName)
	if existing and existing:IsA("Folder") then
		enemiesFolder = existing
		return existing
	end

	local created = Instance.new("Folder")
	created.Name = folderName
	created.Parent = arenaRoot
	enemiesFolder = created
	return created
end

local function raycastValidGround(worldX: number, worldZ: number): (boolean, number)
	local groundFolder = ArenaService.GetGroundFolder()
	if not groundFolder then
		return true, ArenaConfig.Dimensions.GrassSurfaceY
	end

	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Include
	params.FilterDescendantsInstances = { groundFolder }
	params.IgnoreWater = true

	local hit = workspace:Raycast(Vector3.new(worldX, 25, worldZ), Vector3.new(0, -50, 0), params)
	if hit then
		return true, hit.Position.Y
	end
	return false, 0
end

local function isClearOfWallsAndObstacles(x: number, z: number, bodyRadius: number): boolean
	local playableSafeHalf = ArenaConfig.Boundary.PlayableHalfSize - (bodyRadius + 1.5)
	if math.abs(x) > playableSafeHalf or math.abs(z) > playableSafeHalf then
		return false
	end

	local margin = ArenaConfig.EnemySpawns.ObstacleClearanceMargin
	for _, obs in ipairs(ArenaService.GetSolidObstacles()) do
		local dx = x - obs.Position.X
		local dz = z - obs.Position.Z
		local minClear = obs.Radius + bodyRadius + margin
		if (dx * dx + dz * dz) < (minClear * minClear) then
			return false
		end
	end

	-- Also check configured decoration footprints (guards against spawning inside non-blocking crystals/portal too)
	for _, entry in ipairs(ArenaConfig.Decorations) do
		if entry.FootprintRadius > 0 then
			local dx = x - entry.Position.X
			local dz = z - entry.Position.Z
			local minClear = entry.FootprintRadius + bodyRadius + 1.5
			if (dx * dx + dz * dz) < (minClear * minClear) then
				return false
			end
		end
	end

	return true
end

local function isClearOfActiveEnemies(x: number, z: number): boolean
	local spacing = ArenaConfig.EnemySpawns.EnemySpacingMargin
	local spacingSq = spacing * spacing
	for _, rec in pairs(activeEnemies) do
		if rec.RootPart.Parent then
			local pos = rec.RootPart.Position
			local dx = x - pos.X
			local dz = z - pos.Z
			if (dx * dx + dz * dz) < spacingSq then
				return false
			end
		end
	end
	return true
end

local function evaluatePlayerVisibility(x: number, z: number, playerPositions: { Vector3 }): (number, boolean)
	if #playerPositions == 0 then
		-- No active players yet: distance from center (0, 0, 0)
		local centerDist = math.sqrt(x * x + z * z)
		local offscreen = math.abs(x) > ArenaConfig.EnemySpawns.EstimatedViewHalfWidth
			or math.abs(z) > ArenaConfig.EnemySpawns.EstimatedViewHalfDepth
		return centerDist, offscreen
	end

	local halfW = ArenaConfig.EnemySpawns.EstimatedViewHalfWidth
	local halfD = ArenaConfig.EnemySpawns.EstimatedViewHalfDepth
	local nearestDist = math.huge
	local isOffscreenForAll = true

	for _, pPos in ipairs(playerPositions) do
		local dx = math.abs(x - pPos.X)
		local dz = math.abs(z - pPos.Z)
		local dist = math.sqrt(dx * dx + dz * dz)
		if dist < nearestDist then
			nearestDist = dist
		end
		if dx <= halfW and dz <= halfD then
			isOffscreenForAll = false
		end
	end

	return nearestDist, isOffscreenForAll
end

local function getSectorConfig(direction: Direction): ArenaConfig.SpawnSectorConfig
	for _, sector in ipairs(ArenaConfig.EnemySpawns.Sectors) do
		if sector.Direction == direction then
			return sector
		end
	end
	return ArenaConfig.EnemySpawns.Sectors[1]
end

local function selectBestSpawnPoint(requestedDirection: Direction?, bodyRadius: number): CandidatePoint?
	local cfg = ArenaConfig.EnemySpawns
	local playerPositions = PlayerSpawnService.GetActivePlayerPositions()

	local directionsToSample: { Direction } = if requestedDirection then { requestedDirection } else ALL_DIRECTIONS
	local offscreenPool: { CandidatePoint } = {}
	local safeFallbackPool: { CandidatePoint } = {}
	local anyLegalPool: { CandidatePoint } = {}

	local samplesPerDir = math.max(6, math.floor(cfg.CandidateSamplesPerSpawn / #directionsToSample))

	for _, dir in ipairs(directionsToSample) do
		local sector = getSectorConfig(dir)
		for _ = 1, samplesPerDir do
			local angleDeg = sector.CenterAngleDeg + rng:NextNumber(-sector.HalfSpreadDeg, sector.HalfSpreadDeg)
			local radius = rng:NextNumber(cfg.MinRadius, cfg.MaxRadius)
			local rad = math.rad(angleDeg)
			local x = math.cos(rad) * radius
			local z = math.sin(rad) * radius

			if not isClearOfWallsAndObstacles(x, z, bodyRadius) then
				continue
			end
			if not isClearOfActiveEnemies(x, z) then
				continue
			end

			local onGround, groundY = raycastValidGround(x, z)
			if not onGround then
				continue
			end

			local nearestDist, isOffscreen = evaluatePlayerVisibility(x, z, playerPositions)
			local cand: CandidatePoint = {
				Position = Vector3.new(x, groundY, z),
				Direction = dir,
				GroundY = groundY,
				NearestPlayerDist = nearestDist,
				IsOffscreen = isOffscreen,
			}

			table.insert(anyLegalPool, cand)
			if isOffscreen and nearestDist >= cfg.MinDistanceFromPlayer then
				table.insert(offscreenPool, cand)
			elseif nearestDist >= cfg.FallbackMinDistanceFromPlayer then
				table.insert(safeFallbackPool, cand)
			end
		end
	end

	-- Priority 1: Outside player's viewport and safely far away
	if #offscreenPool > 0 then
		return offscreenPool[rng:NextInteger(1, #offscreenPool)]
	end

	-- Priority 2: No offscreen spot available -> pick farthest legal position away from player
	local fallback = if #safeFallbackPool > 0 then safeFallbackPool else anyLegalPool
	if #fallback == 0 then
		return nil
	end

	table.sort(fallback, function(a: CandidatePoint, b: CandidatePoint): boolean
		return a.NearestPlayerDist > b.NearestPlayerDist
	end)
	-- Pick randomly among top 3 farthest candidates to keep spawns varied
	local topN = math.min(3, #fallback)
	return fallback[rng:NextInteger(1, topN)]
end

-- =============================================================================
-- Stylized Low-Poly Normal Enemy Rig Builder
-- =============================================================================

local function weldPart(root: BasePart, part: BasePart)
	local weld = Instance.new("WeldConstraint")
	weld.Part0 = root
	weld.Part1 = part
	weld.Parent = part
end

local function createEnemyModel(id: number, stats: EnemyStatsConfig, spawnCF: CFrame): (Model, Humanoid, BasePart)
	local enemyGroup = ArenaConfig.CollisionGroups.Enemy
	local model = Instance.new("Model")
	model.Name = `{stats.Name}_{id}`

	-- Core HumanoidRootPart (anchored = false so server Humanoid drives locomotion)
	local root = Instance.new("Part")
	root.Name = "HumanoidRootPart"
	root.Size = Vector3.new(stats.BodyRadius * 1.4, stats.BodyHeight * 0.55, stats.BodyRadius * 1.4)
	root.CFrame = spawnCF
	root.Transparency = 1
	root.CanCollide = true
	root.CanQuery = true
	root.CanTouch = true
	root.Massless = false
	root.CollisionGroup = enemyGroup
	root.TopSurface = Enum.SurfaceType.Smooth
	root.BottomSurface = Enum.SurfaceType.Smooth
	root.Parent = model

	-- Rounded cartoon low-poly body
	local body = Instance.new("Part")
	body.Name = "Torso"
	body.Shape = Enum.PartType.Ball
	body.Size = Vector3.new(stats.BodyRadius * 1.9, stats.BodyHeight * 0.85, stats.BodyRadius * 1.9)
	body.CFrame = spawnCF
	body.Color = stats.BodyColor
	body.Material = Enum.Material.SmoothPlastic
	body.CanCollide = false
	body.CanQuery = true
	body.CanTouch = false
	body.Massless = true
	body.CollisionGroup = enemyGroup
	body.TopSurface = Enum.SurfaceType.Smooth
	body.BottomSurface = Enum.SurfaceType.Smooth
	body.Parent = model
	weldPart(root, body)

	-- Head & glowing eyes (facing -Z forward so orientation is clearly readable from top-down camera)
	local head = Instance.new("Part")
	head.Name = "Head"
	head.Shape = Enum.PartType.Ball
	head.Size = Vector3.new(stats.BodyRadius * 1.15, stats.BodyRadius * 1.0, stats.BodyRadius * 1.15)
	head.CFrame = spawnCF * CFrame.new(0, stats.BodyHeight * 0.42, 0)
	head.Color = stats.BodyColor
	head.Material = Enum.Material.SmoothPlastic
	head.CanCollide = false
	head.CanQuery = true
	head.CanTouch = false
	head.Massless = true
	head.CollisionGroup = enemyGroup
	head.TopSurface = Enum.SurfaceType.Smooth
	head.BottomSurface = Enum.SurfaceType.Smooth
	head.Parent = model
	weldPart(root, head)

	for idx, xOff in ipairs({ -0.55, 0.55 }) do
		local eye = Instance.new("Part")
		eye.Name = `Eye_{idx}`
		eye.Shape = Enum.PartType.Ball
		eye.Size = Vector3.new(0.45, 0.45, 0.45)
		eye.CFrame = spawnCF * CFrame.new(xOff, stats.BodyHeight * 0.22, -stats.BodyRadius * 0.86)
		eye.Color = stats.AccentColor
		eye.Material = Enum.Material.Neon
		eye.CanCollide = false
		eye.CanQuery = false
		eye.CanTouch = false
		eye.Massless = true
		eye.CollisionGroup = enemyGroup
		eye.Parent = model
		weldPart(root, eye)
	end

	local humanoid = Instance.new("Humanoid")
	humanoid.MaxHealth = stats.MaxHealth
	humanoid.Health = stats.MaxHealth
	humanoid.WalkSpeed = stats.MoveSpeed
	humanoid.JumpPower = 0
	humanoid.JumpHeight = 0
	humanoid.HipHeight = stats.BodyHeight * 0.22
	humanoid.AutoRotate = true
	humanoid.DisplayDistanceType = Enum.HumanoidDisplayDistanceType.None
	humanoid.Parent = model

	model.PrimaryPart = root
	model:SetAttribute("EnemyId", id)
	model:SetAttribute("EnemyType", stats.Name)
	return model, humanoid, root
end

-- =============================================================================
-- Public API (Wave-System Ready)
-- =============================================================================

function EnemySpawnService.Init()
	if isInitialized then
		return
	end
	isInitialized = true

	ArenaService.Init()
	PlayerSpawnService.Init()
	EnemyMovementService.Init()
	ensureEnemiesFolder()

	print("[EnemySpawnService] Initialized (4-direction 55-65 stud ring, offscreen-priority spawn)")
end

function EnemySpawnService.SpawnEnemy(
	direction: Direction?,
	customStats: EnemyStatsConfig?,
	metadata: SpawnMetadata?
): EnemyRecord?
	if not isInitialized then
		EnemySpawnService.Init()
	end

	local stats = customStats or ArenaConfig.EnemySpawns.DefaultEnemy
	local candidate = selectBestSpawnPoint(direction, stats.BodyRadius)
	if not candidate then
		warn(`[EnemySpawnService] Failed to find valid spawn position (direction={tostring(direction)})`)
		return nil
	end

	local spawnPos = Vector3.new(
		candidate.Position.X,
		candidate.GroundY + ArenaConfig.EnemySpawns.SpawnHeightOffset,
		candidate.Position.Z
	)
	local lookTarget = Vector3.new(0, spawnPos.Y, 0)
	local spawnCF = CFrame.lookAt(spawnPos, lookTarget)

	local id = nextEnemyId
	nextEnemyId += 1

	local model, humanoid, rootPart = createEnemyModel(id, stats, spawnCF)
	model:SetAttribute("SpawnDirection", candidate.Direction)
	model:SetAttribute("UsedOffscreenSpawn", candidate.IsOffscreen)
	model:SetAttribute("CustomMaxHealth", stats.MaxHealth)

	-- Stamp optional Run / Wave / Tier metadata BEFORE tagging so EnemyHealthService & EnemyAttackService see it immediately
	local runId: number? = nil
	local ownerUserId: number? = nil
	if metadata then
		runId = metadata.RunId
		ownerUserId = metadata.OwnerUserId
		if metadata.RunId ~= nil then
			model:SetAttribute("RunId", metadata.RunId)
		end
		if metadata.OwnerUserId ~= nil then
			model:SetAttribute("OwnerUserId", metadata.OwnerUserId)
		end
		if metadata.EnemyTier ~= nil then
			model:SetAttribute("EnemyTier", metadata.EnemyTier)
		end
		if metadata.AttackDamage ~= nil then
			model:SetAttribute("AttackDamage", metadata.AttackDamage)
		end
		if metadata.ExpDropValue ~= nil then
			model:SetAttribute("ExpDropValue", metadata.ExpDropValue)
		end
		if metadata.CoinDropValue ~= nil then
			model:SetAttribute("CoinDropValue", metadata.CoinDropValue)
		end
		if metadata.DisplayName ~= nil then
			model:SetAttribute("DisplayName", metadata.DisplayName)
		end
	end

	model.Parent = ensureEnemiesFolder()

	-- Server-authoritative ownership: clients cannot manipulate enemy positions
	pcall(function()
		rootPart:SetNetworkOwner(nil)
	end)

	CollectionService:AddTag(model, ArenaConfig.Tags.Enemy)

	local record: EnemyRecord = {
		Id = id,
		Model = model,
		Humanoid = humanoid,
		RootPart = rootPart,
		SpawnDirection = candidate.Direction,
		SpawnPosition = spawnPos,
		UsedOffscreenSpawn = candidate.IsOffscreen,
		RunId = runId,
		OwnerUserId = ownerUserId,
	}
	activeEnemies[model] = record

	EnemyMovementService.RegisterEnemy({
		Model = model,
		Humanoid = humanoid,
		RootPart = rootPart,
		MoveSpeed = stats.MoveSpeed,
		BodyRadius = stats.BodyRadius,
		LastMoveDir = Vector3.zero,
	})

	model.Destroying:Connect(function()
		activeEnemies[model] = nil
		EnemyMovementService.UnregisterEnemy(model)
	end)

	humanoid.Died:Connect(function()
		EnemyMovementService.UnregisterEnemy(model)
		activeEnemies[model] = nil

		task.delay(0.8, function()
			if model.Parent then
				model:Destroy()
			end
		end)

		if autoRespawnEnabled then
			task.delay(ArenaConfig.EnemySpawns.RespawnDelay, function()
				if autoRespawnEnabled then
					EnemySpawnService.SpawnEnemy(nil, stats)
				end
			end)
		end
	end)

	for _, handler in ipairs(spawnHandlers) do
		task.spawn(handler, record)
	end

	return record
end

function EnemySpawnService.RegisterSpawnHandler(handler: (record: EnemyRecord) -> ())
	table.insert(spawnHandlers, handler)
end

function EnemySpawnService.SpawnWave(count: number, directions: { Direction }?, customStats: EnemyStatsConfig?): { EnemyRecord }
	local dirPool = if directions and #directions > 0 then directions else ALL_DIRECTIONS
	local spawned: { EnemyRecord } = {}

	for i = 1, count do
		local dir = dirPool[((i - 1) % #dirPool) + 1]
		local rec = EnemySpawnService.SpawnEnemy(dir, customStats)
		if rec then
			table.insert(spawned, rec)
		end
	end

	return spawned
end

function EnemySpawnService.SpawnInitialTestWave(): { EnemyRecord }
	local count = ArenaConfig.EnemySpawns.InitialTestCount
	local spawned = EnemySpawnService.SpawnWave(count, ALL_DIRECTIONS, ArenaConfig.EnemySpawns.DefaultEnemy)
	print(`[EnemySpawnService] Initial test wave spawned {#spawned}/{count} enemies across 4 directions`)
	return spawned
end

function EnemySpawnService.SetAutoRespawn(enabled: boolean)
	autoRespawnEnabled = enabled
end

function EnemySpawnService.DespawnAll()
	local prevAuto = autoRespawnEnabled
	autoRespawnEnabled = false

	for model, _ in pairs(activeEnemies) do
		EnemyMovementService.UnregisterEnemy(model)
		if model.Parent then
			model:Destroy()
		end
	end
	table.clear(activeEnemies)
	autoRespawnEnabled = prevAuto
end

function EnemySpawnService.GetActiveEnemies(): { EnemyRecord }
	local list: { EnemyRecord } = {}
	for _, rec in pairs(activeEnemies) do
		table.insert(list, rec)
	end
	return list
end

function EnemySpawnService.GetActiveEnemyCount(): number
	local n = 0
	for _ in pairs(activeEnemies) do
		n += 1
	end
	return n
end

function EnemySpawnService.GetActiveCountByRunId(runId: number, ownerUserId: number?): number
	local n = 0
	for model, rec in pairs(activeEnemies) do
		if rec.RunId == runId and (ownerUserId == nil or rec.OwnerUserId == ownerUserId) and model.Parent then
			n += 1
		end
	end
	return n
end

function EnemySpawnService.DespawnByRunId(runId: number, ownerUserId: number?)
	local toRemove: { Model } = {}
	for model, rec in pairs(activeEnemies) do
		if rec.RunId == runId and (ownerUserId == nil or rec.OwnerUserId == ownerUserId) then
			table.insert(toRemove, model)
		end
	end

	for _, model in ipairs(toRemove) do
		activeEnemies[model] = nil
		EnemyMovementService.UnregisterEnemy(model)
		if CollectionService:HasTag(model, ArenaConfig.Tags.Enemy) then
			CollectionService:RemoveTag(model, ArenaConfig.Tags.Enemy)
		end
		if model.Parent then
			model:Destroy()
		end
	end
end

return EnemySpawnService

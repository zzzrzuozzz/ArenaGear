--!strict
--[[
	EnemyMovementService.luau
	Server-authoritative lightweight enemy tracking & steering service.

	Design highlights:
	- Zero per-frame PathfindingService calls (fast O(N) spatial-grid steering).
	- Adaptive update frequency scaling automatically with active enemy count (30Hz -> 20Hz -> 12Hz -> 8Hz).
	- Soft neighbor separation prevents enemies from clumping/overlapping into a single stack.
	- Smooth radial + tangential obstacle avoidance glides cleanly around trees, pillars, and rocks.
	- Authoritative arena boundary clamping prevents enemies from clipping through walls.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local SharedFolder = ReplicatedStorage:WaitForChild("Shared")
local ArenaSharedFolder = SharedFolder:WaitForChild("Arena")
local ArenaConfig = require(ArenaSharedFolder:WaitForChild("ArenaConfig") :: ModuleScript)

local ArenaServerFolder = script.Parent :: Folder
local ArenaService = require(ArenaServerFolder:WaitForChild("ArenaService") :: ModuleScript)
local PlayerSpawnService = require(ArenaServerFolder:WaitForChild("PlayerSpawnService") :: ModuleScript)

export type EnemyAgent = {
	Model: Model,
	Humanoid: Humanoid,
	RootPart: BasePart,
	MoveSpeed: number,
	BodyRadius: number,
	LastMoveDir: Vector3,
}

local EnemyMovementService = {}

local isInitialized = false
local agents: { [Model]: EnemyAgent } = {}
local agentList: { EnemyAgent } = {}
local pausedAgents: { [Model]: boolean } = {}
local accumulator = 0
local heartbeatConnection: RBXScriptConnection? = nil
local speedMultiplierProvider: ((Model) -> number)? = nil

local CELL_STRIDE = 10000

local function rebuildAgentList()
	table.clear(agentList)
	for _, agent in pairs(agents) do
		table.insert(agentList, agent)
	end
end

local function getAdaptiveInterval(count: number): number
	local hzCfg = ArenaConfig.EnemyMovement.AdaptiveHz
	if count <= hzCfg.LowCountThreshold then
		return 1 / hzCfg.LowCountHz
	elseif count <= hzCfg.MediumCountThreshold then
		return 1 / hzCfg.MediumCountHz
	elseif count <= hzCfg.HighCountThreshold then
		return 1 / hzCfg.HighCountHz
	else
		return 1 / hzCfg.CrowdHz
	end
end

local function findNearestTarget(pos: Vector3, playerPositions: { Vector3 }): Vector3?
	if #playerPositions == 0 then
		-- When no players are alive/present yet, march cleanly toward arena center (0, 0, 0)
		return ArenaConfig.PlayerSpawn.Position
	end

	local bestPos: Vector3 = playerPositions[1]
	local bestDistSq = math.huge
	for _, pPos in ipairs(playerPositions) do
		local dx = pPos.X - pos.X
		local dz = pPos.Z - pos.Z
		local dSq = dx * dx + dz * dz
		if dSq < bestDistSq then
			bestDistSq = dSq
			bestPos = pPos
		end
	end
	return bestPos
end

local function cellKey(cx: number, cz: number): number
	return cx * CELL_STRIDE + cz
end

local function stepMovement()
	local count = #agentList
	if count == 0 then
		return
	end

	local cfg = ArenaConfig.EnemyMovement
	local sepRadius = cfg.SeparationRadius
	local sepRadiusSq = sepRadius * sepRadius
	local sepWeight = cfg.SeparationWeight
	local obsMargin = cfg.ObstacleAvoidanceMargin
	local obsWeight = cfg.ObstacleAvoidanceWeight
	local stopDist = cfg.ArrivalStopDistance
	local stopDistSq = stopDist * stopDist
	local invCellSize = 1 / sepRadius

	local playableHalf = ArenaConfig.Boundary.PlayableHalfSize - 1.5
	local minSafeY = ArenaConfig.Boundary.MinSafeY
	local obstacles = ArenaService.GetSolidObstacles()
	local playerPositions = PlayerSpawnService.GetActivePlayerPositions()

	-- 1. Build lightweight O(N) spatial hash grid for neighbor separation
	local grid: { [number]: { EnemyAgent } } = {}
	local deadModels: { Model } = {}

	for _, agent in ipairs(agentList) do
		if not agent.Model.Parent or not agent.RootPart.Parent or agent.Humanoid.Health <= 0 then
			table.insert(deadModels, agent.Model)
			continue
		end

		local pos = agent.RootPart.Position
		local cx = math.floor(pos.X * invCellSize)
		local cz = math.floor(pos.Z * invCellSize)
		local key = cellKey(cx, cz)
		local bucket = grid[key]
		if not bucket then
			bucket = {}
			grid[key] = bucket
		end
		table.insert(bucket, agent)
	end

	if #deadModels > 0 then
		for _, m in ipairs(deadModels) do
			agents[m] = nil
			pausedAgents[m] = nil
		end
		rebuildAgentList()
		if #agentList == 0 then
			return
		end
	end

	-- 2. Compute seek + separation + obstacle slide + boundary clamp per enemy
	for _, agent in ipairs(agentList) do
		local root = agent.RootPart
		local hum = agent.Humanoid
		local pos = root.Position

		-- Minimal pause hook (used during enemy melee windup without mutating agent.MoveSpeed)
		if pausedAgents[agent.Model] then
			agent.LastMoveDir = Vector3.zero
			hum:Move(Vector3.zero, false)
			continue
		end

		-- Safety clamp so enemies never clip through outer walls or fall beneath floor
		if pos.Y < minSafeY then
			root.AssemblyLinearVelocity = Vector3.zero
			agent.Model:PivotTo(CFrame.new(math.clamp(pos.X, -playableHalf, playableHalf), 3.0, math.clamp(pos.Z, -playableHalf, playableHalf)))
			continue
		end

		local clampedX = math.clamp(pos.X, -playableHalf, playableHalf)
		local clampedZ = math.clamp(pos.Z, -playableHalf, playableHalf)
		if clampedX ~= pos.X or clampedZ ~= pos.Z then
			root.CFrame = CFrame.new(clampedX, pos.Y, clampedZ) * root.CFrame.Rotation
			pos = Vector3.new(clampedX, pos.Y, clampedZ)
		end

		local targetPos = findNearestTarget(pos, playerPositions)
		if not targetPos then
			hum:Move(Vector3.zero, false)
			continue
		end

		-- (a) Target Seek
		local toTargetX = targetPos.X - pos.X
		local toTargetZ = targetPos.Z - pos.Z
		local targetDistSq = toTargetX * toTargetX + toTargetZ * toTargetZ

		local seekX, seekZ = 0, 0
		if targetDistSq > stopDistSq then
			local invDist = 1 / math.sqrt(targetDistSq)
			seekX = toTargetX * invDist
			seekZ = toTargetZ * invDist
		end

		-- (b) Neighbor Separation via 3x3 spatial-grid neighborhood
		local sepX, sepZ = 0, 0
		local cx = math.floor(pos.X * invCellSize)
		local cz = math.floor(pos.Z * invCellSize)
		for ox = -1, 1 do
			for oz = -1, 1 do
				local bucket = grid[cellKey(cx + ox, cz + oz)]
				if not bucket then
					continue
				end
				for _, other in ipairs(bucket) do
					if other == agent then
						continue
					end
					local oPos = other.RootPart.Position
					local dx = pos.X - oPos.X
					local dz = pos.Z - oPos.Z
					local dSq = dx * dx + dz * dz
					if dSq < sepRadiusSq then
						if dSq < 0.001 then
							-- Break exact overlap deterministically
							sepX += 1.0
							sepZ += 0.3
						else
							local d = math.sqrt(dSq)
							local strength = (sepRadius - d) / sepRadius
							sepX += (dx / d) * strength
							sepZ += (dz / d) * strength
						end
					end
				end
			end
		end

		-- (c) Solid Obstacle Radial Push + Tangential Slide (never snags on trees or pillars)
		local avoidX, avoidZ = 0, 0
		for _, obs in ipairs(obstacles) do
			local clearR = obs.Radius + agent.BodyRadius + obsMargin
			local dx = pos.X - obs.Position.X
			local dz = pos.Z - obs.Position.Z
			local dSq = dx * dx + dz * dz
			if dSq < clearR * clearR and dSq > 0.0001 then
				local d = math.sqrt(dSq)
				local nx = dx / d
				local nz = dz / d
				local push = (clearR - d) / clearR

				-- Choose tangential slide direction aligned with seek vector so enemy smoothly wraps around
				local tx1, tz1 = -nz, nx
				local dot1 = tx1 * seekX + tz1 * seekZ
				local slideSign = if dot1 >= 0 then 1 else -1

				avoidX += (nx * 1.1 + tx1 * slideSign * 0.95) * push
				avoidZ += (nz * 1.1 + tz1 * slideSign * 0.95) * push
			end
		end

		-- (d) Soft wall repulsion near perimeter so enemies steer cleanly inward
		local wallSoftEdge = playableHalf - 2.5
		if pos.X > wallSoftEdge then
			avoidX -= 1.5
		elseif pos.X < -wallSoftEdge then
			avoidX += 1.5
		end
		if pos.Z > wallSoftEdge then
			avoidZ -= 1.5
		elseif pos.Z < -wallSoftEdge then
			avoidZ += 1.5
		end

		-- Combine steering components and smooth lightly with previous direction
		local rawX = seekX + sepX * sepWeight + avoidX * obsWeight
		local rawZ = seekZ + sepZ * sepWeight + avoidZ * obsWeight
		local rawLenSq = rawX * rawX + rawZ * rawZ

		local moveDir: Vector3
		if rawLenSq > 0.0025 then
			local invLen = 1 / math.sqrt(rawLenSq)
			local desired = Vector3.new(rawX * invLen, 0, rawZ * invLen)
			local blended = agent.LastMoveDir:Lerp(desired, 0.55)
			if blended.Magnitude > 0.05 then
				moveDir = blended.Unit
			else
				moveDir = desired
			end
		else
			moveDir = Vector3.zero
		end

		agent.LastMoveDir = moveDir
		local speedMult = if speedMultiplierProvider then speedMultiplierProvider(agent.Model) else 1.0
		hum.WalkSpeed = math.min(agent.MoveSpeed * speedMult, cfg.MaxSpeedClamp)
		hum:Move(moveDir, false)
	end
end

function EnemyMovementService.Init()
	if isInitialized then
		return
	end
	isInitialized = true

	heartbeatConnection = RunService.Heartbeat:Connect(function(dt: number)
		local count = #agentList
		if count == 0 then
			accumulator = 0
			return
		end

		accumulator += dt
		local targetInterval = getAdaptiveInterval(count)
		if accumulator >= targetInterval then
			accumulator = 0
			stepMovement()
		end
	end)

	print("[EnemyMovementService] Initialized (adaptive steering, spatial separation, obstacle gliding)")
end

function EnemyMovementService.RegisterEnemy(agent: EnemyAgent)
	if agents[agent.Model] then
		return
	end

	-- Disable unneeded Humanoid states for crisp, stable top-down locomotion
	agent.Humanoid:SetStateEnabled(Enum.HumanoidStateType.Climbing, false)
	agent.Humanoid:SetStateEnabled(Enum.HumanoidStateType.Swimming, false)
	agent.Humanoid:SetStateEnabled(Enum.HumanoidStateType.FallingDown, false)
	agent.Humanoid:SetStateEnabled(Enum.HumanoidStateType.Ragdoll, false)
	agent.Humanoid.AutoRotate = true
	agent.Humanoid.WalkSpeed = agent.MoveSpeed

	agents[agent.Model] = agent
	rebuildAgentList()
end

function EnemyMovementService.UnregisterEnemy(model: Model)
	pausedAgents[model] = nil
	if not agents[model] then
		return
	end
	agents[model] = nil
	rebuildAgentList()
end

--[[
	Temporarily pauses or resumes movement steering for a specific enemy (e.g., melee windup)
	without overwriting agent.MoveSpeed or unregistering it from spatial separation.
]]
function EnemyMovementService.SetMovementPaused(model: Model, paused: boolean)
	if paused then
		if agents[model] then
			pausedAgents[model] = true
			agents[model].LastMoveDir = Vector3.zero
			if agents[model].Humanoid.Parent then
				agents[model].Humanoid:Move(Vector3.zero, false)
			end
		end
	else
		pausedAgents[model] = nil
	end
end

function EnemyMovementService.IsMovementPaused(model: Model): boolean
	return pausedAgents[model] == true
end

function EnemyMovementService.GetTrackedCount(): number
	return #agentList
end

--[[
	Registers an optional external speed multiplier provider (e.g., EnemyStatusService Frost slow)
	so enemy base MoveSpeed is never overwritten directly.
]]
function EnemyMovementService.SetSpeedMultiplierProvider(provider: ((Model) -> number)?)
	speedMultiplierProvider = provider
end

return EnemyMovementService

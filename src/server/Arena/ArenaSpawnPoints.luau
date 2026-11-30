--!strict
--[[
	ArenaSpawnPoints.luau
	Builds and validates the central PlayerSpawn at (0, 0, 0) and the four-direction
	55–65 stud enemy spawn ring, ensuring every spawn sits on valid ground and never
	overlaps obstacles or decorations.
]]

local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local SharedFolder = ReplicatedStorage:WaitForChild("Shared")
local ArenaSharedFolder = SharedFolder:WaitForChild("Arena")
local ArenaConfig = require(ArenaSharedFolder:WaitForChild("ArenaConfig") :: ModuleScript)

export type Direction = ArenaConfig.Direction

export type SpawnPointInfo = {
	Id: string,
	Direction: Direction,
	Position: Vector3,
	CFrame: CFrame,
	Radius: number,
	AngleDeg: number,
	Part: BasePart,
}

export type SpawnRegistry = {
	PlayerSpawnPart: SpawnLocation,
	PlayerSpawnCFrame: CFrame,
	EnemySpawns: { SpawnPointInfo },
	EnemySpawnsByDirection: { [Direction]: { SpawnPointInfo } },
}

local ArenaSpawnPoints = {}

local cachedRegistry: SpawnRegistry? = nil
local rng = Random.new()

local function isClearOfDecorations(worldPos: Vector3): boolean
	local margin = ArenaConfig.EnemySpawns.ObstacleClearanceMargin
	for _, entry in ipairs(ArenaConfig.Decorations) do
		if entry.FootprintRadius > 0 then
			local dx = worldPos.X - entry.Position.X
			local dz = worldPos.Z - entry.Position.Z
			local dist = math.sqrt(dx * dx + dz * dz)
			if dist < (entry.FootprintRadius + margin) then
				return false
			end
		end
	end
	return true
end

local function isWithinValidPlayableGround(worldPos: Vector3): boolean
	local playableHalf = ArenaConfig.Boundary.PlayableHalfSize
	return math.abs(worldPos.X) <= playableHalf and math.abs(worldPos.Z) <= playableHalf
end

local function resolveGroundY(worldPos: Vector3, groundFolder: Folder?): (boolean, number)
	if not groundFolder then
		return true, ArenaConfig.Dimensions.GrassSurfaceY
	end

	local rayParams = RaycastParams.new()
	rayParams.FilterType = Enum.RaycastFilterType.Include
	rayParams.FilterDescendantsInstances = { groundFolder }
	rayParams.IgnoreWater = true

	local origin = Vector3.new(worldPos.X, 20, worldPos.Z)
	local result = workspace:Raycast(origin, Vector3.new(0, -40, 0), rayParams)
	if result then
		return true, result.Position.Y
	end

	return false, ArenaConfig.Dimensions.GrassSurfaceY
end

function ArenaSpawnPoints.IsValidEnemySpawnPosition(worldPos: Vector3, groundFolder: Folder?): (boolean, number)
	if not isWithinValidPlayableGround(worldPos) then
		return false, 0
	end

	local radialDist = math.sqrt(worldPos.X * worldPos.X + worldPos.Z * worldPos.Z)
	if radialDist < ArenaConfig.EnemySpawns.MinRadius or radialDist > ArenaConfig.EnemySpawns.MaxRadius then
		return false, 0
	end

	if not isClearOfDecorations(worldPos) then
		return false, 0
	end

	local onGround, groundY = resolveGroundY(worldPos, groundFolder)
	return onGround, groundY
end

local function createPlayerSpawn(parent: Folder): SpawnLocation
	local cfg = ArenaConfig.PlayerSpawn
	local spawnLoc = Instance.new("SpawnLocation")
	spawnLoc.Name = "PlayerSpawn"
	spawnLoc.Size = cfg.MarkerSize
	-- Place flush at ground center (0, 0, 0) without blocking movement or obscuring magic circle
	spawnLoc.CFrame = CFrame.new(cfg.Position.X, cfg.Position.Y + cfg.MarkerSize.Y * 0.5, cfg.Position.Z)
	spawnLoc.Anchored = true
	spawnLoc.CanCollide = false
	spawnLoc.CanQuery = false
	spawnLoc.CanTouch = false
	spawnLoc.Transparency = 1
	spawnLoc.Neutral = true
	spawnLoc.AllowTeamChangeOnTouch = false
	spawnLoc.Duration = 0
	spawnLoc.TopSurface = Enum.SurfaceType.Smooth
	spawnLoc.BottomSurface = Enum.SurfaceType.Smooth

	-- Remove default SpawnLocation decal so the glowing magic circle stays unobstructed
	for _, child in ipairs(spawnLoc:GetChildren()) do
		if child:IsA("Decal") then
			child:Destroy()
		end
	end

	spawnLoc:SetAttribute("SpawnRole", "Player")
	spawnLoc.Parent = parent
	CollectionService:AddTag(spawnLoc, ArenaConfig.Tags.PlayerSpawn)
	return spawnLoc
end

local function createEnemySpawnMarker(
	id: string,
	direction: Direction,
	worldPos: Vector3,
	radius: number,
	angleDeg: number,
	parent: Folder
): SpawnPointInfo
	local lookTarget = Vector3.new(0, worldPos.Y, 0)
	local spawnCFrame = CFrame.lookAt(worldPos, lookTarget)

	local marker = Instance.new("Part")
	marker.Name = id
	marker.Size = Vector3.new(3, 0.2, 3)
	marker.CFrame = spawnCFrame
	marker.Anchored = true
	marker.CanCollide = false
	marker.CanQuery = false
	marker.CanTouch = false
	marker.Transparency = 1
	marker.TopSurface = Enum.SurfaceType.Smooth
	marker.BottomSurface = Enum.SurfaceType.Smooth

	marker:SetAttribute("Direction", direction)
	marker:SetAttribute("Radius", radius)
	marker:SetAttribute("AngleDeg", angleDeg)
	marker.Parent = parent

	CollectionService:AddTag(marker, ArenaConfig.Tags.EnemySpawn)

	return {
		Id = id,
		Direction = direction,
		Position = worldPos,
		CFrame = spawnCFrame,
		Radius = radius,
		AngleDeg = angleDeg,
		Part = marker,
	}
end

function ArenaSpawnPoints.Build(arenaRoot: Folder, groundFolder: Folder): SpawnRegistry
	local spawnFolder = Instance.new("Folder")
	spawnFolder.Name = ArenaConfig.Folders.SpawnPoints
	spawnFolder.Parent = arenaRoot

	local enemyFolder = Instance.new("Folder")
	enemyFolder.Name = ArenaConfig.Folders.EnemySpawns
	enemyFolder.Parent = spawnFolder

	local playerSpawnPart = createPlayerSpawn(spawnFolder)
	local playerSpawnCFrame = CFrame.new(
		ArenaConfig.PlayerSpawn.Position.X,
		ArenaConfig.Dimensions.StoneSurfaceY + ArenaConfig.PlayerSpawn.SpawnHeightOffset,
		ArenaConfig.PlayerSpawn.Position.Z
	)

	local allEnemySpawns: { SpawnPointInfo } = {}
	local byDirection: { [Direction]: { SpawnPointInfo } } = {
		North = {},
		South = {},
		East = {},
		West = {},
	}

	local minR = ArenaConfig.EnemySpawns.MinRadius
	local maxR = ArenaConfig.EnemySpawns.MaxRadius
	local midR = (minR + maxR) * 0.5

	for _, sector in ipairs(ArenaConfig.EnemySpawns.Sectors) do
		local count = math.max(1, sector.Count)
		for i = 1, count do
			local alpha = if count == 1 then 0.5 else (i - 1) / (count - 1)
			local angleDeg = sector.CenterAngleDeg - sector.HalfSpreadDeg + (2 * sector.HalfSpreadDeg * alpha)
			-- Alternate gently between inner (57), mid (60), and outer (63) within [55, 65]
			local radius = if i % 2 == 1 then minR + 2.5 else maxR - 2.5
			if count == 1 then
				radius = midR
			end

			local rad = math.rad(angleDeg)
			local candidate = Vector3.new(math.cos(rad) * radius, 0, math.sin(rad) * radius)
			local isValid, groundY = ArenaSpawnPoints.IsValidEnemySpawnPosition(candidate, groundFolder)

			-- If blocked for any reason, nudge radially inside [minR, maxR] before skipping
			if not isValid then
				for _, fallbackR in ipairs({ midR, minR + 1.0, maxR - 1.0 }) do
					local retryPos = Vector3.new(math.cos(rad) * fallbackR, 0, math.sin(rad) * fallbackR)
					local ok, retryY = ArenaSpawnPoints.IsValidEnemySpawnPosition(retryPos, groundFolder)
					if ok then
						candidate = retryPos
						radius = fallbackR
						groundY = retryY
						isValid = true
						break
					end
				end
			end

			if isValid then
				local worldPos = Vector3.new(candidate.X, groundY, candidate.Z)
				local id = `EnemySpawn_{sector.Direction}_{i}`
				local info = createEnemySpawnMarker(id, sector.Direction, worldPos, radius, angleDeg, enemyFolder)
				table.insert(allEnemySpawns, info)
				table.insert(byDirection[sector.Direction], info)
			else
				warn(`[ArenaSpawnPoints] Skipped invalid enemy spawn at {sector.Direction} #{i} (angle={angleDeg})`)
			end
		end
	end

	local registry: SpawnRegistry = {
		PlayerSpawnPart = playerSpawnPart,
		PlayerSpawnCFrame = playerSpawnCFrame,
		EnemySpawns = allEnemySpawns,
		EnemySpawnsByDirection = byDirection,
	}
	cachedRegistry = registry
	return registry
end

function ArenaSpawnPoints.HydrateFromExisting(arenaRoot: Folder): SpawnRegistry?
	local spawnFolder = arenaRoot:FindFirstChild(ArenaConfig.Folders.SpawnPoints)
	if not spawnFolder or not spawnFolder:IsA("Folder") then
		return nil
	end

	local playerSpawn = spawnFolder:FindFirstChild("PlayerSpawn")
	if not playerSpawn or not playerSpawn:IsA("SpawnLocation") then
		return nil
	end

	local enemyFolder = spawnFolder:FindFirstChild(ArenaConfig.Folders.EnemySpawns)
	local allEnemySpawns: { SpawnPointInfo } = {}
	local byDirection: { [Direction]: { SpawnPointInfo } } = {
		North = {},
		South = {},
		East = {},
		West = {},
	}

	if enemyFolder and enemyFolder:IsA("Folder") then
		for _, child in ipairs(enemyFolder:GetChildren()) do
			if child:IsA("BasePart") then
				local dirAttr = child:GetAttribute("Direction")
				local dir: Direction = if dirAttr == "North"
						or dirAttr == "South"
						or dirAttr == "East"
						or dirAttr == "West"
					then dirAttr
					else "North"
				local radiusAttr = child:GetAttribute("Radius")
				local angleAttr = child:GetAttribute("AngleDeg")
				local info: SpawnPointInfo = {
					Id = child.Name,
					Direction = dir,
					Position = child.Position,
					CFrame = child.CFrame,
					Radius = if typeof(radiusAttr) == "number" then radiusAttr else child.Position.Magnitude,
					AngleDeg = if typeof(angleAttr) == "number" then angleAttr else 0,
					Part = child,
				}
				table.insert(allEnemySpawns, info)
				table.insert(byDirection[dir], info)
			end
		end
	end

	local registry: SpawnRegistry = {
		PlayerSpawnPart = playerSpawn,
		PlayerSpawnCFrame = CFrame.new(
			ArenaConfig.PlayerSpawn.Position.X,
			ArenaConfig.Dimensions.StoneSurfaceY + ArenaConfig.PlayerSpawn.SpawnHeightOffset,
			ArenaConfig.PlayerSpawn.Position.Z
		),
		EnemySpawns = allEnemySpawns,
		EnemySpawnsByDirection = byDirection,
	}
	cachedRegistry = registry
	return registry
end

function ArenaSpawnPoints.GetRegistry(): SpawnRegistry?
	return cachedRegistry
end

function ArenaSpawnPoints.GetPlayerSpawnCFrame(): CFrame
	if cachedRegistry then
		return cachedRegistry.PlayerSpawnCFrame
	end
	return CFrame.new(
		ArenaConfig.PlayerSpawn.Position.X,
		ArenaConfig.Dimensions.StoneSurfaceY + ArenaConfig.PlayerSpawn.SpawnHeightOffset,
		ArenaConfig.PlayerSpawn.Position.Z
	)
end

function ArenaSpawnPoints.GetAllEnemySpawns(): { SpawnPointInfo }
	if not cachedRegistry then
		return {}
	end
	return cachedRegistry.EnemySpawns
end

function ArenaSpawnPoints.GetEnemySpawnsByDirection(direction: Direction): { SpawnPointInfo }
	if not cachedRegistry then
		return {}
	end
	return cachedRegistry.EnemySpawnsByDirection[direction]
end

--[[
	Returns a validated enemy spawn CFrame facing the arena center, elevated by
	EnemySpawns.SpawnHeightOffset so enemies land cleanly on the ground.
]]
function ArenaSpawnPoints.SampleEnemySpawnCFrame(direction: Direction?): CFrame?
	if not cachedRegistry then
		return nil
	end

	local pool = if direction then cachedRegistry.EnemySpawnsByDirection[direction] else cachedRegistry.EnemySpawns
	if #pool == 0 then
		return nil
	end

	local picked = pool[rng:NextInteger(1, #pool)]
	local spawnPos = picked.Position + Vector3.new(0, ArenaConfig.EnemySpawns.SpawnHeightOffset, 0)
	local lookAt = Vector3.new(0, spawnPos.Y, 0)
	return CFrame.lookAt(spawnPos, lookAt)
end

return ArenaSpawnPoints

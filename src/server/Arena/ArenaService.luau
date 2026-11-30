--!strict
--[[
	ArenaService.luau
	Server-authoritative arena coordinator for ArenaGear (Stage 2 Functionalization).

	Highest Priority — Protect Existing Map:
	- Never deletes or regenerates an existing Studio map found in Workspace.
	- Preserves all existing models, colors, layout, and visual boundary appearance.
	- Audits and normalizes collisions non-destructively (ground walkable, walls solid,
	  crystals/effects non-blocking, trees/pillars/rocks purpose-driven without wedge traps).
	- Installs invisible anti-jump / anti-dash perimeter barriers (Player-only CollisionGroup)
	  plus Heartbeat authoritative clamping so players can never leave the arena.
]]

local CollectionService = game:GetService("CollectionService")
local PhysicsService = game:GetService("PhysicsService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local SharedFolder = ReplicatedStorage:WaitForChild("Shared")
local ArenaSharedFolder = SharedFolder:WaitForChild("Arena")
local ArenaConfig = require(ArenaSharedFolder:WaitForChild("ArenaConfig") :: ModuleScript)

local ArenaServerFolder = script.Parent :: Folder
local ArenaBuilder = require(ArenaServerFolder:WaitForChild("ArenaBuilder") :: ModuleScript)
local ArenaDecorations = require(ArenaServerFolder:WaitForChild("ArenaDecorations") :: ModuleScript)
local ArenaSpawnPoints = require(ArenaServerFolder:WaitForChild("ArenaSpawnPoints") :: ModuleScript)

export type ArenaHandle = ArenaBuilder.ArenaHandle
export type Direction = ArenaConfig.Direction
export type SpawnPointInfo = ArenaSpawnPoints.SpawnPointInfo

export type ObstacleCircle = {
	Name: string,
	Position: Vector3,
	Radius: number,
	Instance: Instance,
}

export type CollisionAuditReport = {
	PreservedExistingMap: boolean,
	GroundPartsChecked: number,
	WallPartsChecked: number,
	SolidDecorations: number,
	NonBlockingDecorations: number,
	NarrowGapsSoftened: number,
	PlayerBarriersActive: number,
}

local ArenaService = {}

local isInitialized = false
local activeRoot: Instance? = nil
local activeGroundFolder: Folder? = nil
local activeHandle: ArenaHandle? = nil
local solidObstacles: { ObstacleCircle } = {}
local lastAuditReport: CollisionAuditReport? = nil
local heartbeatConnection: RBXScriptConnection? = nil
local playerInArenaChecker: ((Player) -> boolean)? = nil

-- =============================================================================
-- Collision Groups (Players blocked by walls+barriers; Enemies pass barriers & don't stack)
-- =============================================================================

local function registerCollisionGroupSafe(groupName: string)
	pcall(function()
		PhysicsService:RegisterCollisionGroup(groupName)
	end)
end

local function setupCollisionGroups()
	local groups = ArenaConfig.CollisionGroups
	registerCollisionGroupSafe(groups.Player)
	registerCollisionGroupSafe(groups.Enemy)
	registerCollisionGroupSafe(groups.PlayerBarrier)

	-- Players collide with walls & invisible tall perimeter barriers (prevents jump/dash escape)
	PhysicsService:CollisionGroupSetCollidable(groups.Player, groups.PlayerBarrier, true)
	-- Enemies ignore PlayerBarrier so they can spawn/enter smoothly from all four sides
	PhysicsService:CollisionGroupSetCollidable(groups.Enemy, groups.PlayerBarrier, false)
	-- Enemies do not hard-collide with each other (EnemyMovementService handles soft separation)
	PhysicsService:CollisionGroupSetCollidable(groups.Enemy, groups.Enemy, false)
	-- Prevent enemy mobs from physically wedging/launching the player out of bounds
	PhysicsService:CollisionGroupSetCollidable(groups.Player, groups.Enemy, false)
end

-- =============================================================================
-- Non-Destructive Existing Map Discovery & Collision Audit
-- =============================================================================

local function findExistingArenaInWorkspace(): Instance?
	for _, tagged in ipairs(CollectionService:GetTagged(ArenaConfig.Tags.Arena)) do
		if tagged:IsDescendantOf(workspace) then
			return tagged
		end
	end

	for _, candidateName in ipairs(ArenaConfig.ExistingArenaCandidateNames) do
		local found = workspace:FindFirstChild(candidateName)
		if found and (found:IsA("Folder") or found:IsA("Model")) then
			return found
		end
	end

	return nil
end

local function inferCollisionModeFromName(name: string): ArenaConfig.DecorationCollisionMode
	local lower = string.lower(name)
	if
		string.find(lower, "crystal", 1, true)
		or string.find(lower, "magic", 1, true)
		or string.find(lower, "circle", 1, true)
		or string.find(lower, "mushroom", 1, true)
		or string.find(lower, "portal", 1, true)
		or string.find(lower, "effect", 1, true)
		or string.find(lower, "vfx", 1, true)
		or string.find(lower, "rune", 1, true)
	then
		return "NonBlocking"
	end
	if string.find(lower, "tree", 1, true) then
		return "TrunkOnly"
	end
	if string.find(lower, "pillar", 1, true) or string.find(lower, "rock", 1, true) then
		return "SolidBase"
	end
	return "NonBlocking"
end

local function computeInstanceFootprint(inst: Instance): (Vector3, number)
	if inst:IsA("Model") then
		local bbCF, bbSize = inst:GetBoundingBox()
		local radius = math.max(bbSize.X, bbSize.Z) * 0.45
		return Vector3.new(bbCF.Position.X, 0, bbCF.Position.Z), radius
	elseif inst:IsA("BasePart") then
		local radius = math.max(inst.Size.X, inst.Size.Z) * 0.45
		return Vector3.new(inst.Position.X, 0, inst.Position.Z), radius
	end
	return Vector3.zero, 0
end

local function computeSolidPartFootprint(inst: Instance): (Vector3, number)
	-- Compute footprint from ONLY CanCollide=true parts (e.g. tree trunk, not wide foliage)
	local sumX, sumZ, count = 0, 0, 0
	local maxR = 0

	local function visit(p: BasePart)
		if p.CanCollide then
			sumX += p.Position.X
			sumZ += p.Position.Z
			count += 1
			local r = math.max(p.Size.X, p.Size.Z) * 0.5
			if r > maxR then
				maxR = r
			end
		end
	end

	if inst:IsA("BasePart") then
		visit(inst)
	else
		for _, desc in ipairs(inst:GetDescendants()) do
			if desc:IsA("BasePart") then
				visit(desc)
			end
		end
	end

	if count == 0 then
		return computeInstanceFootprint(inst)
	end
	return Vector3.new(sumX / count, 0, sumZ / count), math.max(maxR, 1.5)
end

local function ensureInvisiblePlayerBarriers(arenaRoot: Instance): number
	local folderName = ArenaConfig.Folders.PlayerBarriers
	local existing = arenaRoot:FindFirstChild(folderName)
	if existing then
		existing:Destroy()
	end

	local barrierFolder = Instance.new("Folder")
	barrierFolder.Name = folderName
	barrierFolder.Parent = arenaRoot

	local half = ArenaConfig.Boundary.PlayableHalfSize
	local span = half * 2 + ArenaConfig.Boundary.BarrierThickness * 2
	local height = ArenaConfig.Boundary.BarrierHeight
	local thick = ArenaConfig.Boundary.BarrierThickness
	local offset = half + thick * 0.5
	local centerY = height * 0.5 - 2.0

	local barrierSpecs = {
		{ Name = "PlayerBarrier_North", Pos = Vector3.new(0, centerY, -offset), Size = Vector3.new(span, height, thick) },
		{ Name = "PlayerBarrier_South", Pos = Vector3.new(0, centerY, offset), Size = Vector3.new(span, height, thick) },
		{ Name = "PlayerBarrier_East", Pos = Vector3.new(offset, centerY, 0), Size = Vector3.new(thick, height, span) },
		{ Name = "PlayerBarrier_West", Pos = Vector3.new(-offset, centerY, 0), Size = Vector3.new(thick, height, span) },
	}

	for _, spec in ipairs(barrierSpecs) do
		local wall = Instance.new("Part")
		wall.Name = spec.Name
		wall.Size = spec.Size
		wall.CFrame = CFrame.new(spec.Pos)
		wall.Anchored = true
		wall.CanCollide = true
		wall.CanQuery = false
		wall.CanTouch = false
		wall.Transparency = 1
		wall.CastShadow = false
		wall.CollisionGroup = ArenaConfig.CollisionGroups.PlayerBarrier
		wall.Parent = barrierFolder
	end

	return #barrierSpecs
end

local function auditAndNormalizeMap(arenaRoot: Instance, preservedExisting: boolean): CollisionAuditReport
	local groundChecked = 0
	local wallsChecked = 0
	local solidDecos = 0
	local nonBlockingDecos = 0
	local narrowGapsSoftened = 0

	table.clear(solidObstacles)

	-- 1. Audit Ground folder (must be walkable and anchored)
	local groundFolder = arenaRoot:FindFirstChild(ArenaConfig.Folders.Ground)
	if groundFolder and groundFolder:IsA("Folder") then
		activeGroundFolder = groundFolder
		for _, desc in ipairs(groundFolder:GetDescendants()) do
			if desc:IsA("BasePart") then
				desc.Anchored = true
				local lower = string.lower(desc.Name)
				-- Flush decorative trim rings stay non-colliding so feet never snag; main floor stays walkable
				local isCosmeticTrim = string.find(lower, "ring", 1, true) ~= nil
					or string.find(lower, "rim", 1, true) ~= nil
					or string.find(lower, "pad", 1, true) ~= nil
				if not isCosmeticTrim then
					desc.CanCollide = true
					desc.CanQuery = true
				end
				groundChecked += 1
			end
		end
	end

	-- 2. Audit Boundaries / Walls (must block players, preserve exact visual appearance)
	local boundaryFolder = arenaRoot:FindFirstChild(ArenaConfig.Folders.Boundaries)
	if boundaryFolder then
		for _, desc in ipairs(boundaryFolder:GetDescendants()) do
			if desc:IsA("BasePart") then
				desc.Anchored = true
				local lower = string.lower(desc.Name)
				local isFloorCurb = string.find(lower, "curb", 1, true) ~= nil or string.find(lower, "basetrim", 1, true) ~= nil
				if not isFloorCurb then
					desc.CanCollide = true
					desc.CanQuery = true
					wallsChecked += 1
				end
			end
		end
	end

	-- 3. Audit Decorations (purpose-driven collision + wedge-trap prevention)
	local decoFolder = arenaRoot:FindFirstChild(ArenaConfig.Folders.Decorations)
	if decoFolder then
		for _, child in ipairs(decoFolder:GetChildren()) do
			local assetTypeAttr = child:GetAttribute("AssetType")
			local mode: ArenaConfig.DecorationCollisionMode
			if typeof(assetTypeAttr) == "string" and ArenaConfig.CollisionRules[assetTypeAttr :: ArenaConfig.AssetType] then
				mode = ArenaConfig.CollisionRules[assetTypeAttr :: ArenaConfig.AssetType]
			else
				mode = inferCollisionModeFromName(child.Name)
			end

			ArenaDecorations.ApplyCollisionMode(child, mode)
			if not CollectionService:HasTag(child, ArenaConfig.Tags.Decoration) then
				CollectionService:AddTag(child, ArenaConfig.Tags.Decoration)
			end

			if mode == "NonBlocking" then
				nonBlockingDecos += 1
			else
				solidDecos += 1
				local pos, radius = computeSolidPartFootprint(child)
				table.insert(solidObstacles, {
					Name = child.Name,
					Position = pos,
					Radius = radius,
					Instance = child,
				})
			end
		end
	end

	-- 4. Anti-wedge check: ensure players/enemies cannot get trapped between two close solid props
	local minPassableGap = 4.2
	local i = 1
	while i <= #solidObstacles do
		local a = solidObstacles[i]
		local softenedA = false
		for j = i + 1, #solidObstacles do
			local b = solidObstacles[j]
			local dx = a.Position.X - b.Position.X
			local dz = a.Position.Z - b.Position.Z
			local gap = math.sqrt(dx * dx + dz * dz) - (a.Radius + b.Radius)
			if gap < minPassableGap then
				-- Soften the smaller/secondary obstacle to NonBlocking so no wedge trap exists
				ArenaDecorations.ApplyCollisionMode(b.Instance, "NonBlocking")
				table.remove(solidObstacles, j)
				solidDecos -= 1
				nonBlockingDecos += 1
				narrowGapsSoftened += 1
				warn(
					`[ArenaService] Softened '{b.Name}' near '{a.Name}' (gap={string.format("%.2f", gap)} studs) to prevent trapping.`
				)
				softenedA = true
				break
			end
		end
		if not softenedA then
			i += 1
		end
	end

	-- 5. Install invisible high perimeter barriers for Players (preserves visual wall look)
	local barriersActive = ensureInvisiblePlayerBarriers(arenaRoot)

	local report: CollisionAuditReport = {
		PreservedExistingMap = preservedExisting,
		GroundPartsChecked = groundChecked,
		WallPartsChecked = wallsChecked,
		SolidDecorations = solidDecos,
		NonBlockingDecorations = nonBlockingDecos,
		NarrowGapsSoftened = narrowGapsSoftened,
		PlayerBarriersActive = barriersActive,
	}
	lastAuditReport = report
	return report
end

-- =============================================================================
-- Server-Authoritative Boundary Enforcement (Anti-Jump / Anti-Dash Failsafe)
-- =============================================================================

local function enforcePlayerBoundaries()
	local half = ArenaConfig.Boundary.PlayableHalfSize
	local minSafeY = ArenaConfig.Boundary.MinSafeY
	local maxSafeY = ArenaConfig.Boundary.MaxSafeY

	for _, player in ipairs(Players:GetPlayers()) do
		if playerInArenaChecker and not playerInArenaChecker(player) then
			continue
		end
		local character = player.Character
		if not character then
			continue
		end

		local rootPart = character:FindFirstChild("HumanoidRootPart")
		if not rootPart or not rootPart:IsA("BasePart") then
			continue
		end

		local pos = rootPart.Position

		if pos.Y < minSafeY then
			rootPart.AssemblyLinearVelocity = Vector3.zero
			character:PivotTo(ArenaSpawnPoints.GetPlayerSpawnCFrame())
			continue
		end

		local clampedX = math.clamp(pos.X, -half, half)
		local clampedZ = math.clamp(pos.Z, -half, half)
		local clampedY = math.min(pos.Y, maxSafeY)

		if clampedX ~= pos.X or clampedZ ~= pos.Z or clampedY ~= pos.Y then
			local targetPos = Vector3.new(clampedX, clampedY, clampedZ)
			rootPart.CFrame = CFrame.new(targetPos) * rootPart.CFrame.Rotation

			local vel = rootPart.AssemblyLinearVelocity
			local vx = if clampedX ~= pos.X then 0 else vel.X
			local vy = if clampedY ~= pos.Y then math.min(0, vel.Y) else vel.Y
			local vz = if clampedZ ~= pos.Z then 0 else vel.Z
			rootPart.AssemblyLinearVelocity = Vector3.new(vx, vy, vz)
		end
	end
end

-- =============================================================================
-- Public API
-- =============================================================================

function ArenaService.Init(): Instance
	if isInitialized and activeRoot and activeRoot.Parent == workspace then
		return activeRoot
	end

	setupCollisionGroups()

	local existing = findExistingArenaInWorkspace()
	local preservedExisting = false
	local root: Instance

	if existing then
		-- HIGHEST PRIORITY: Keep existing Studio map intact; never delete or rebuild
		preservedExisting = true
		root = existing
		if not CollectionService:HasTag(root, ArenaConfig.Tags.Arena) then
			CollectionService:AddTag(root, ArenaConfig.Tags.Arena)
		end

		if root:IsA("Folder") then
			local hydrated = ArenaSpawnPoints.HydrateFromExisting(root)
			if not hydrated then
				local groundFolder = root:FindFirstChild(ArenaConfig.Folders.Ground)
				if groundFolder and groundFolder:IsA("Folder") then
					ArenaSpawnPoints.Build(root, groundFolder)
				end
			end
		end
	else
		-- Fresh empty place: create Stage 1 visual arena idempotently
		local handle = ArenaBuilder.Build(false)
		activeHandle = handle
		root = handle.Root
	end

	activeRoot = root
	local report = auditAndNormalizeMap(root, preservedExisting)

	if not isInitialized then
		isInitialized = true
		heartbeatConnection = RunService.Heartbeat:Connect(enforcePlayerBoundaries)
	end

	print(
		`[ArenaService] Ready '{root.Name}' | PreservedExisting={report.PreservedExistingMap} | Ground={report.GroundPartsChecked} | Walls={report.WallPartsChecked} | SolidProps={report.SolidDecorations} | NonBlockingProps={report.NonBlockingDecorations} | Barriers={report.PlayerBarriersActive} | SoftenedTraps={report.NarrowGapsSoftened}`
	)

	return root
end

function ArenaService.SetPlayerInArenaChecker(checker: ((Player) -> boolean)?)
	playerInArenaChecker = checker
end

function ArenaService.GetArenaRoot(): Instance?
	return activeRoot
end

function ArenaService.GetGroundFolder(): Folder?
	return activeGroundFolder
end

function ArenaService.GetArenaHandle(): ArenaHandle?
	return activeHandle
end

function ArenaService.GetSolidObstacles(): { ObstacleCircle }
	return solidObstacles
end

function ArenaService.GetCollisionAuditReport(): CollisionAuditReport?
	return lastAuditReport
end

function ArenaService.IsInsidePlayableBounds(position: Vector3): boolean
	local half = ArenaConfig.Boundary.PlayableHalfSize
	return math.abs(position.X) <= half and math.abs(position.Z) <= half
end

function ArenaService.ClampToPlayableBounds(position: Vector3): Vector3
	local half = ArenaConfig.Boundary.PlayableHalfSize
	return Vector3.new(
		math.clamp(position.X, -half, half),
		position.Y,
		math.clamp(position.Z, -half, half)
	)
end

function ArenaService.GetPlayerSpawnCFrame(): CFrame
	return ArenaSpawnPoints.GetPlayerSpawnCFrame()
end

function ArenaService.GetEnemySpawnPoints(): { SpawnPointInfo }
	return ArenaSpawnPoints.GetAllEnemySpawns()
end

return ArenaService

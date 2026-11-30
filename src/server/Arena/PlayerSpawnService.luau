--!strict
--[[
	PlayerSpawnService.luau
	Server-authoritative player spawning and respawn lifecycle management.

	Responsibilities:
	- Places players cleanly at the central magic circle (0, 0, 0), facing into the arena interior.
	- Verifies spawn clearance against all solid obstacles (never collides with decorations).
	- Assigns player character parts to CollisionGroup "ArenaPlayer" for reliable wall/barrier containment.
	- Restores exact center spawn position and facing direction after every death/respawn.
]]

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local SharedFolder = ReplicatedStorage:WaitForChild("Shared")
local ArenaSharedFolder = SharedFolder:WaitForChild("Arena")
local ArenaConfig = require(ArenaSharedFolder:WaitForChild("ArenaConfig") :: ModuleScript)

local ArenaServerFolder = script.Parent :: Folder
local ArenaService = require(ArenaServerFolder:WaitForChild("ArenaService") :: ModuleScript)

local PlayerSpawnService = {}

local isInitialized = false
local playerConnections: { [Player]: RBXScriptConnection } = {}
local spawnCFrame: CFrame = CFrame.new(0, 3.5, 0)
local playerSpawnCFrameProvider: ((Player) -> CFrame)? = nil
local playerInCombatChecker: ((Player) -> boolean)? = nil

local function computeAuthoritativeSpawnCFrame(): CFrame
	local cfg = ArenaConfig.PlayerSpawn
	local groundY = ArenaConfig.Dimensions.StoneSurfaceY

	-- Raycast onto ground at (0, 0, 0) so spawn height adapts cleanly even on a pre-built map
	local groundFolder = ArenaService.GetGroundFolder()
	if groundFolder then
		local params = RaycastParams.new()
		params.FilterType = Enum.RaycastFilterType.Include
		params.FilterDescendantsInstances = { groundFolder }
		params.IgnoreWater = true
		local hit = workspace:Raycast(Vector3.new(cfg.Position.X, 25, cfg.Position.Z), Vector3.new(0, -50, 0), params)
		if hit then
			groundY = hit.Position.Y
		end
	end

	local spawnPos = Vector3.new(cfg.Position.X, groundY + cfg.SpawnHeightOffset, cfg.Position.Z)
	local lookAt = Vector3.new(cfg.LookTarget.X, spawnPos.Y, cfg.LookTarget.Z)
	return CFrame.lookAt(spawnPos, lookAt)
end

local function verifySpawnClearance()
	local cfg = ArenaConfig.PlayerSpawn
	for _, obs in ipairs(ArenaService.GetSolidObstacles()) do
		local dx = cfg.Position.X - obs.Position.X
		local dz = cfg.Position.Z - obs.Position.Z
		local dist = math.sqrt(dx * dx + dz * dz)
		if dist < (obs.Radius + cfg.ClearanceRadius) then
			warn(
				`[PlayerSpawnService] Solid obstacle '{obs.Name}' too close to PlayerSpawn (dist={string.format("%.1f", dist)}).`
			)
		end
	end
end

local function applyPlayerCollisionGroup(character: Model)
	local playerGroup = ArenaConfig.CollisionGroups.Player
	for _, desc in ipairs(character:GetDescendants()) do
		if desc:IsA("BasePart") then
			desc.CollisionGroup = playerGroup
		end
	end
	character.DescendantAdded:Connect(function(desc: Instance)
		if desc:IsA("BasePart") then
			desc.CollisionGroup = playerGroup
		end
	end)
end

local function placeCharacterAtCFrame(character: Model, targetCFrame: CFrame, playerForDynamicLookup: Player?)
	local rootPart = character:WaitForChild("HumanoidRootPart", 5)
	if not rootPart or not rootPart:IsA("BasePart") then
		return
	end

	applyPlayerCollisionGroup(character)

	-- Defer one heartbeat so Roblox's default spawn placement does not override our exact facing CFrame
	task.defer(function()
		if character.Parent and rootPart.Parent then
			local resolvedCFrame = targetCFrame
			if playerForDynamicLookup and playerSpawnCFrameProvider then
				resolvedCFrame = playerSpawnCFrameProvider(playerForDynamicLookup)
			end
			rootPart.AssemblyLinearVelocity = Vector3.zero
			rootPart.AssemblyAngularVelocity = Vector3.zero
			character:PivotTo(resolvedCFrame)
		end
	end)
end

local function bindPlayer(player: Player)
	if playerConnections[player] then
		return
	end

	playerConnections[player] = player.CharacterAdded:Connect(function(character: Model)
		local targetCF = if playerSpawnCFrameProvider then playerSpawnCFrameProvider(player) else spawnCFrame
		placeCharacterAtCFrame(character, targetCF, player)
	end)
	if player.Character then
		local targetCF = if playerSpawnCFrameProvider then playerSpawnCFrameProvider(player) else spawnCFrame
		placeCharacterAtCFrame(player.Character, targetCF, player)
	end
end

function PlayerSpawnService.Init()
	if isInitialized then
		return
	end
	isInitialized = true

	-- Ensure ArenaService has audited the map & registered collision groups first
	ArenaService.Init()

	spawnCFrame = computeAuthoritativeSpawnCFrame()
	verifySpawnClearance()

	-- Ensure SpawnLocation exists and is tagged for Roblox respawn pipeline
	local taggedSpawns = CollectionService:GetTagged(ArenaConfig.Tags.PlayerSpawn)
	if #taggedSpawns == 0 then
		local arenaRoot = ArenaService.GetArenaRoot()
		if arenaRoot then
			local loc = Instance.new("SpawnLocation")
			loc.Name = "PlayerSpawn"
			loc.Size = ArenaConfig.PlayerSpawn.MarkerSize
			loc.CFrame = CFrame.new(
				ArenaConfig.PlayerSpawn.Position.X,
				ArenaConfig.Dimensions.StoneSurfaceY + ArenaConfig.PlayerSpawn.MarkerSize.Y * 0.5,
				ArenaConfig.PlayerSpawn.Position.Z
			)
			loc.Anchored = true
			loc.CanCollide = false
			loc.CanQuery = false
			loc.CanTouch = false
			loc.Transparency = 1
			loc.Neutral = true
			loc.Duration = 0
			for _, child in ipairs(loc:GetChildren()) do
				if child:IsA("Decal") then
					child:Destroy()
				end
			end
			loc.Parent = arenaRoot
			CollectionService:AddTag(loc, ArenaConfig.Tags.PlayerSpawn)
		end
	end

	for _, player in ipairs(Players:GetPlayers()) do
		bindPlayer(player)
	end

	Players.PlayerAdded:Connect(bindPlayer)
	Players.PlayerRemoving:Connect(function(player: Player)
		local conn = playerConnections[player]
		if conn then
			conn:Disconnect()
			playerConnections[player] = nil
		end
	end)

	print(`[PlayerSpawnService] Initialized at {tostring(spawnCFrame.Position)} facing arena interior`)
end

function PlayerSpawnService.SetPlayerSpawnCFrameProvider(provider: ((Player) -> CFrame)?)
	playerSpawnCFrameProvider = provider
end

function PlayerSpawnService.SetPlayerInCombatChecker(checker: ((Player) -> boolean)?)
	playerInCombatChecker = checker
end

function PlayerSpawnService.GetPlayerSpawnCFrame(): CFrame
	return spawnCFrame
end

function PlayerSpawnService.GetActivePlayerPositions(): { Vector3 }
	local positions: { Vector3 } = {}
	for _, player in ipairs(Players:GetPlayers()) do
		if playerInCombatChecker and not playerInCombatChecker(player) then
			continue
		end
		local character = player.Character
		if not character then
			continue
		end
		local humanoid = character:FindFirstChildOfClass("Humanoid")
		local rootPart = character:FindFirstChild("HumanoidRootPart")
		if humanoid and humanoid.Health > 0 and rootPart and rootPart:IsA("BasePart") then
			table.insert(positions, rootPart.Position)
		end
	end
	return positions
end

function PlayerSpawnService.RespawnPlayer(player: Player)
	local character = player.Character
	if character then
		placeCharacterAtCFrame(character, spawnCFrame, nil)
	end
end

return PlayerSpawnService

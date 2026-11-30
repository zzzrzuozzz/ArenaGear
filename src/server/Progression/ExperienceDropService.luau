--!strict
--[[
	ExperienceDropService.luau
	Server-authoritative experience & coin orb drop, magnet attraction, and pickup service.

	Security & Architecture:
	- Subscribes to EnemyHealthService.RegisterDeathHandler (reuses Stage 3 death hook).
	- Owns ReplicatedStorage.Remotes.ExperienceOrbEvents (strictly Server -> Client VFX only).
	- Server computes proximity, magnet pull, and pickup atomically (impossible to double-collect
	  or spoof pickup from client).
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local SharedFolder = ReplicatedStorage:WaitForChild("Shared")
local ProgressionSharedFolder = SharedFolder:WaitForChild("Progression")
local ProgressionConfig = require(ProgressionSharedFolder:WaitForChild("ProgressionConfig") :: ModuleScript)

local ServerFolder = (script.Parent :: Instance).Parent :: Folder
local CombatServerFolder = ServerFolder:WaitForChild("Combat") :: Folder
local EnemyHealthService = require(CombatServerFolder:WaitForChild("EnemyHealthService") :: ModuleScript)

local ProgressionServerFolder = script.Parent :: Folder
local PlayerProgressionService = require(ProgressionServerFolder:WaitForChild("PlayerProgressionService") :: ModuleScript)

type ActiveDrop = {
	DropId: number,
	RunId: number?,
	OwnerUserId: number?,
	Position: Vector3,
	XP: number,
	Coins: number,
	CreatedAt: number,
	Collected: boolean,
	MagnetTarget: Player?,
}

local ExperienceDropService = {}

local isInitialized = false
local nextDropId = 1
local activeDrops: { ActiveDrop } = {}
local orbRemote: RemoteEvent? = nil
local heartbeatConnection: RBXScriptConnection? = nil
local rng = Random.new()
local playerInCombatChecker: ((Player) -> boolean)? = nil

local function ensureOrbRemote(): RemoteEvent
	if orbRemote and orbRemote.Parent then
		return orbRemote
	end

	local folderName = ProgressionConfig.Remotes.FolderName
	local remoteFolder = ReplicatedStorage:FindFirstChild(folderName)
	if not remoteFolder or not remoteFolder:IsA("Folder") then
		local created = Instance.new("Folder")
		created.Name = folderName
		created.Parent = ReplicatedStorage
		remoteFolder = created
	end

	local eventName = ProgressionConfig.Remotes.ExperienceOrbEventsName
	local existing = remoteFolder:FindFirstChild(eventName)
	if existing and existing:IsA("RemoteEvent") then
		orbRemote = existing
		return existing
	end

	local remote = Instance.new("RemoteEvent")
	remote.Name = eventName
	remote.Parent = remoteFolder

	-- Strictly Server -> Client: reject any unauthorized client pickup spoof attempts
	remote.OnServerEvent:Connect(function(player: Player)
		warn(`[ExperienceDropService] Ignored unauthorized client call to {eventName} from {player.Name}`)
	end)

	orbRemote = remote
	return remote
end

local function broadcastOrb(payload: ProgressionConfig.OrbRemotePayload)
	ensureOrbRemote():FireAllClients(payload)
end

local function getLivingPlayerRoots(): { { Player: Player, Position: Vector3 } }
	local list: { { Player: Player, Position: Vector3 } } = {}
	for _, player in ipairs(Players:GetPlayers()) do
		if playerInCombatChecker and not playerInCombatChecker(player) then
			continue
		end
		local character = player.Character
		if not character then
			continue
		end
		local humanoid = character:FindFirstChildOfClass("Humanoid")
		local root = character:FindFirstChild("HumanoidRootPart")
		if humanoid and humanoid.Health > 0 and root and root:IsA("BasePart") then
			table.insert(list, {
				Player = player,
				Position = root.Position,
			})
		end
	end
	return list
end

local function stepDrops(dt: number)
	if #activeDrops == 0 then
		return
	end

	local cfg = ProgressionConfig.Drops
	local magnetRadiusSq = cfg.MagnetRadius * cfg.MagnetRadius
	local pickupRadiusSq = cfg.PickupRadius * cfg.PickupRadius
	local magnetSpeed = cfg.MagnetSpeed
	local lifetime = cfg.OrbLifetime
	local now = os.clock()
	local clampedDt = math.clamp(dt, 0, 0.1)

	local livingPlayers = getLivingPlayerRoots()

	local i = 1
	while i <= #activeDrops do
		local drop = activeDrops[i]

		-- Expire stale uncollected orbs cleanly
		if drop.Collected or (now - drop.CreatedAt) >= lifetime then
			table.remove(activeDrops, i)
			if not drop.Collected then
				broadcastOrb({
					Type = "OrbExpired",
					DropId = drop.DropId,
				})
			end
			continue
		end

		-- Find nearest eligible living ActiveRun player (strictly honors drop.OwnerUserId when stamped)
		local nearestPlayer: Player? = nil
		local nearestPos: Vector3 = Vector3.zero
		local nearestDistSq = math.huge

		for _, entry in ipairs(livingPlayers) do
			if drop.OwnerUserId ~= nil and entry.Player.UserId ~= drop.OwnerUserId then
				continue
			end
			local dx = entry.Position.X - drop.Position.X
			local dz = entry.Position.Z - drop.Position.Z
			local dSq = dx * dx + dz * dz
			if dSq < nearestDistSq then
				nearestDistSq = dSq
				nearestPlayer = entry.Player
				nearestPos = entry.Position
			end
		end

		if nearestPlayer then
			-- Auto-magnet attraction once player enters MagnetRadius (or continue pulling if already magnetized)
			if drop.MagnetTarget == nil and nearestDistSq <= magnetRadiusSq then
				drop.MagnetTarget = nearestPlayer
				broadcastOrb({
					Type = "OrbMagnetized",
					DropId = drop.DropId,
					TargetPlayer = nearestPlayer,
					MagnetSpeed = magnetSpeed,
				})
			end

			if drop.MagnetTarget then
				-- Pull smoothly toward magnetized player (or switch if original player died/left)
				local pullTargetPos: Vector3? = nil
				local pullPlayer = drop.MagnetTarget
				for _, entry in ipairs(livingPlayers) do
					if entry.Player == pullPlayer then
						pullTargetPos = entry.Position
						break
					end
				end

				if pullTargetPos then
					local toPlayer = Vector3.new(pullTargetPos.X, cfg.OrbHoverHeight, pullTargetPos.Z) - drop.Position
					local dist = toPlayer.Magnitude
					local stepDist = magnetSpeed * clampedDt
					if dist <= stepDist or (dist * dist) <= pickupRadiusSq then
						drop.Position = Vector3.new(pullTargetPos.X, cfg.OrbHoverHeight, pullTargetPos.Z)
						nearestPlayer = pullPlayer
						nearestDistSq = 0
					else
						drop.Position += toPlayer.Unit * stepDist
						local rem = Vector3.new(pullTargetPos.X, cfg.OrbHoverHeight, pullTargetPos.Z) - drop.Position
						nearestPlayer = pullPlayer
						nearestDistSq = rem.X * rem.X + rem.Z * rem.Z
					end
				else
					drop.MagnetTarget = nil
				end
			end

			-- Atomic authoritative pickup check (strict anti-duplicate guard)
			if nearestDistSq <= pickupRadiusSq and not drop.Collected then
				drop.Collected = true
				table.remove(activeDrops, i)

				PlayerProgressionService.AddRewards(nearestPlayer, drop.XP, drop.Coins)

				broadcastOrb({
					Type = "OrbCollected",
					DropId = drop.DropId,
					Collector = nearestPlayer,
					Position = nearestPos,
					XP = drop.XP,
					Coins = drop.Coins,
				})
				continue
			end
		end

		i += 1
	end
end

function ExperienceDropService.SpawnDrop(
	worldPos: Vector3,
	xpAmount: number?,
	coinAmount: number?,
	runId: number?,
	ownerUserId: number?
): number
	local cfg = ProgressionConfig.Drops
	local angle = rng:NextNumber(0, math.pi * 2)
	local scatter = rng:NextNumber(0.3, cfg.DropScatterRadius)
	local spawnPos = Vector3.new(
		worldPos.X + math.cos(angle) * scatter,
		cfg.OrbHoverHeight,
		worldPos.Z + math.sin(angle) * scatter
	)

	local id = nextDropId
	nextDropId += 1

	local xp = if xpAmount and xpAmount > 0 then math.floor(xpAmount) else cfg.NormalEnemyXP
	local coins = if coinAmount and coinAmount >= 0 then math.floor(coinAmount) else cfg.NormalEnemyCoins

	local drop: ActiveDrop = {
		DropId = id,
		RunId = runId,
		OwnerUserId = ownerUserId,
		Position = spawnPos,
		XP = xp,
		Coins = coins,
		CreatedAt = os.clock(),
		Collected = false,
		MagnetTarget = nil,
	}
	table.insert(activeDrops, drop)

	broadcastOrb({
		Type = "OrbSpawned",
		DropId = id,
		Position = spawnPos,
		XP = xp,
		Coins = coins,
	})

	return id
end

function ExperienceDropService.ClearDropsByRunId(runId: number, ownerUserId: number?)
	local i = 1
	while i <= #activeDrops do
		local drop = activeDrops[i]
		if drop.RunId == runId and (ownerUserId == nil or drop.OwnerUserId == ownerUserId) then
			drop.Collected = true
			table.remove(activeDrops, i)
			broadcastOrb({
				Type = "OrbExpired",
				DropId = drop.DropId,
			})
		else
			i += 1
		end
	end
end

function ExperienceDropService.Init()
	if isInitialized then
		return
	end
	isInitialized = true

	ensureOrbRemote()

	-- Reuse Stage 3 EnemyHealthService death hook cleanly
	EnemyHealthService.RegisterDeathHandler(function(deathInfo: EnemyHealthService.EnemyDeathInfo)
		local xp = if deathInfo.ExpDropValue > 0 then deathInfo.ExpDropValue else ProgressionConfig.Drops.NormalEnemyXP
		local coinAttr = deathInfo.EnemyModel:GetAttribute("CoinDropValue")
		local coins = if typeof(coinAttr) == "number" and coinAttr >= 0
			then coinAttr
			else ProgressionConfig.Drops.NormalEnemyCoins
		local runIdAttr = deathInfo.EnemyModel:GetAttribute("RunId")
		local runId = if typeof(runIdAttr) == "number" then runIdAttr else nil
		local ownerAttr = deathInfo.EnemyModel:GetAttribute("OwnerUserId")
		local ownerUserId = if typeof(ownerAttr) == "number" then ownerAttr else nil
		ExperienceDropService.SpawnDrop(deathInfo.Position, xp, coins, runId, ownerUserId)
	end)

	-- Sync any existing uncollected orbs to newly joined players
	Players.PlayerAdded:Connect(function(player: Player)
		task.defer(function()
			if not player.Parent then
				return
			end
			local remote = ensureOrbRemote()
			for _, drop in ipairs(activeDrops) do
				if not drop.Collected then
					remote:FireClient(player, {
						Type = "OrbSpawned",
						DropId = drop.DropId,
						Position = drop.Position,
						XP = drop.XP,
						Coins = drop.Coins,
					})
				end
			end
		end)
	end)

	heartbeatConnection = RunService.Heartbeat:Connect(stepDrops)
	print(
		`[ExperienceDropService] Initialized (normal drop={ProgressionConfig.Drops.NormalEnemyXP} XP + {ProgressionConfig.Drops.NormalEnemyCoins} Coins, magnet={ProgressionConfig.Drops.MagnetRadius} studs)`
	)
end

function ExperienceDropService.SetPlayerInCombatChecker(checker: ((Player) -> boolean)?)
	playerInCombatChecker = checker
end

function ExperienceDropService.GetActiveDropCount(): number
	return #activeDrops
end

return ExperienceDropService

--!strict
--[[
	EnemyAttackService.luau
	Server-authoritative enemy melee attack state machine for ArenaGear.

	Lifecycle per enemy:
	  Idle (chasing via EnemyMovementService)
	    -> nearest valid living player enters AttackRange (5 studs) with clear LOS
	  Windup (movement paused via EnemyMovementService.SetMovementPaused, 0.3s telegraph)
	    -> re-validates enemy alive, same character alive, distance <= 5 studs, clear LOS
	    -> applies 8 HP damage via DamageService.ApplyEnemyDamageToPlayer
	  Cooldown (1.5s interval, movement immediately resumed for natural pursuit)
	    -> returns to Idle when cooldown expires

	Multiplayer Safety:
	- Each enemy maintains completely isolated attack state.
	- Locks exact (TargetPlayer, TargetCharacter) during windup so multiple nearby players
	  never cause duplicate resolution and respawning characters cannot be hit by stale windups.
	- Cleans up immediately on enemy death/destroy and player death/respawn/disconnect.
]]

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local SharedFolder = ReplicatedStorage:WaitForChild("Shared")
local ArenaSharedFolder = SharedFolder:WaitForChild("Arena")
local ArenaConfig = require(ArenaSharedFolder:WaitForChild("ArenaConfig") :: ModuleScript)

local CombatSharedFolder = SharedFolder:WaitForChild("Combat")
local CombatConfig = require(CombatSharedFolder:WaitForChild("CombatConfig") :: ModuleScript)
local EnemyCombatConfig = require(CombatSharedFolder:WaitForChild("EnemyCombatConfig") :: ModuleScript)

local ServerFolder = (script.Parent :: Instance).Parent :: Folder
local ArenaServerFolder = ServerFolder:WaitForChild("Arena") :: Folder
local ArenaService = require(ArenaServerFolder:WaitForChild("ArenaService") :: ModuleScript)
local EnemyMovementService = require(ArenaServerFolder:WaitForChild("EnemyMovementService") :: ModuleScript)

local CombatServerFolder = script.Parent :: Folder
local DamageService = require(CombatServerFolder:WaitForChild("DamageService") :: ModuleScript)
local EnemyHealthService = require(CombatServerFolder:WaitForChild("EnemyHealthService") :: ModuleScript)

type AttackPhase = "Idle" | "Windup" | "Cooldown"

type EnemyAttackState = {
	Model: Model,
	RootPart: BasePart,
	Phase: AttackPhase,
	TargetPlayer: Player?,
	TargetCharacter: Model?,
	WindupEndTime: number,
	NextAttackTime: number,
	AttackSeq: number,
	DestroyingConn: RBXScriptConnection?,
}

type LivingPlayerEntry = {
	Player: Player,
	Character: Model,
	RootPart: BasePart,
	Position: Vector3,
}

local EnemyAttackService = {}

local isInitialized = false
local attackStates: { [Model]: EnemyAttackState } = {}
local playerCharRemovingConns: { [Player]: RBXScriptConnection } = {}
local heartbeatConnection: RBXScriptConnection? = nil
local accumulator = 0
local playerInCombatChecker: ((Player) -> boolean)? = nil

-- Reusable RaycastParams checking only Arena walls (prevents hitting through walls without false hits)
local losRaycastParams = RaycastParams.new()
losRaycastParams.FilterType = Enum.RaycastFilterType.Include
losRaycastParams.IgnoreWater = true
local losFilterInitialized = false

local function refreshWallRaycastFilter()
	local arenaRoot = ArenaService.GetArenaRoot()
	if not arenaRoot then
		return
	end
	local boundaries = arenaRoot:FindFirstChild(ArenaConfig.Folders.Boundaries)
	if boundaries then
		losRaycastParams.FilterDescendantsInstances = { boundaries }
		losFilterInitialized = true
	end
end

local function hasClearLineOfSight(enemyPos: Vector3, playerPos: Vector3): boolean
	if not EnemyCombatConfig.Melee.RequireLineOfSight then
		return true
	end
	if not losFilterInitialized then
		refreshWallRaycastFilter()
	end
	if not losFilterInitialized then
		return true
	end

	local yOff = EnemyCombatConfig.Melee.LineOfSightHeightOffset
	local origin = Vector3.new(enemyPos.X, enemyPos.Y + yOff, enemyPos.Z)
	local target = Vector3.new(playerPos.X, playerPos.Y + yOff, playerPos.Z)
	local direction = target - origin
	if direction.Magnitude < 0.05 then
		return true
	end

	local hit = workspace:Raycast(origin, direction, losRaycastParams)
	return hit == nil
end

local function getLivingPlayers(): { LivingPlayerEntry }
	local list: { LivingPlayerEntry } = {}
	for _, player in ipairs(Players:GetPlayers()) do
		if not player.Parent then
			continue
		end
		if playerInCombatChecker and not playerInCombatChecker(player) then
			continue
		end
		local character = player.Character
		if not character or not character.Parent then
			continue
		end
		local humanoid = character:FindFirstChildOfClass("Humanoid")
		local root = character:FindFirstChild("HumanoidRootPart")
		if humanoid and humanoid.Health > 0 and root and root:IsA("BasePart") then
			table.insert(list, {
				Player = player,
				Character = character,
				RootPart = root,
				Position = root.Position,
			})
		end
	end
	return list
end

local function isPlayerTargetValid(
	enemyPos: Vector3,
	targetPlayer: Player?,
	expectedCharacter: Model?,
	rangeSq: number
): (boolean, Vector3)
	if not targetPlayer or not targetPlayer.Parent then
		return false, Vector3.zero
	end

	if playerInCombatChecker and not playerInCombatChecker(targetPlayer) then
		return false, Vector3.zero
	end

	local character = targetPlayer.Character
	if not character or not character.Parent or character ~= expectedCharacter then
		return false, Vector3.zero
	end

	local humanoid = character:FindFirstChildOfClass("Humanoid")
	local root = character:FindFirstChild("HumanoidRootPart")
	if not humanoid or humanoid.Health <= 0 or not root or not root:IsA("BasePart") then
		return false, Vector3.zero
	end

	local pPos = root.Position
	if math.abs(pPos.Y - enemyPos.Y) > EnemyCombatConfig.Melee.MaxVerticalDiff then
		return false, pPos
	end

	local dx = pPos.X - enemyPos.X
	local dz = pPos.Z - enemyPos.Z
	if (dx * dx + dz * dz) > rangeSq then
		return false, pPos
	end

	if not hasClearLineOfSight(enemyPos, pPos) then
		return false, pPos
	end

	return true, pPos
end

local function facePositionHorizontal(rootPart: BasePart, targetPos: Vector3)
	local pos = rootPart.Position
	local lookAt = Vector3.new(targetPos.X, pos.Y, targetPos.Z)
	if (lookAt - pos).Magnitude > 0.05 then
		rootPart.CFrame = CFrame.lookAt(pos, lookAt)
	end
end

local function cancelWindup(st: EnemyAttackState)
	st.TargetPlayer = nil
	st.TargetCharacter = nil
	st.Phase = "Idle"
	EnemyMovementService.SetMovementPaused(st.Model, false)
	if st.Model.Parent then
		st.Model:SetAttribute("AttackState", "Idle")
	end
end

local function unregisterEnemy(model: Model)
	local st = attackStates[model]
	if not st then
		return
	end
	if st.DestroyingConn then
		st.DestroyingConn:Disconnect()
		st.DestroyingConn = nil
	end
	EnemyMovementService.SetMovementPaused(model, false)
	attackStates[model] = nil
end

local function registerEnemy(inst: Instance)
	if not inst:IsA("Model") then
		return
	end
	local model = inst :: Model
	if attackStates[model] then
		return
	end

	local root = model:FindFirstChild("HumanoidRootPart") or model.PrimaryPart
	if not root or not root:IsA("BasePart") then
		return
	end

	if not EnemyHealthService.IsAlive(model) then
		return
	end

	model:SetAttribute("AttackState", "Idle")

	local st: EnemyAttackState = {
		Model = model,
		RootPart = root,
		Phase = "Idle",
		TargetPlayer = nil,
		TargetCharacter = nil,
		WindupEndTime = 0,
		NextAttackTime = os.clock() + 0.35, -- Small grace delay on fresh spawn
		AttackSeq = 0,
		DestroyingConn = nil,
	}
	st.DestroyingConn = model.Destroying:Connect(function()
		unregisterEnemy(model)
	end)
	attackStates[model] = st
end

local function clearPlayerAsTarget(player: Player)
	for _, st in pairs(attackStates) do
		if st.TargetPlayer == player then
			if st.Phase == "Windup" then
				cancelWindup(st)
			else
				st.TargetPlayer = nil
				st.TargetCharacter = nil
			end
		end
	end
end

local function bindPlayerCleanup(player: Player)
	if playerCharRemovingConns[player] then
		return
	end
	playerCharRemovingConns[player] = player.CharacterRemoving:Connect(function()
		clearPlayerAsTarget(player)
	end)
end

local function findNearestValidPlayer(
	enemyPos: Vector3,
	livingPlayers: { LivingPlayerEntry },
	rangeSq: number
): LivingPlayerEntry?
	local maxVert = EnemyCombatConfig.Melee.MaxVerticalDiff
	local best: LivingPlayerEntry? = nil
	local bestDistSq = rangeSq

	for _, entry in ipairs(livingPlayers) do
		local pPos = entry.Position
		if math.abs(pPos.Y - enemyPos.Y) > maxVert then
			continue
		end
		local dx = pPos.X - enemyPos.X
		local dz = pPos.Z - enemyPos.Z
		local dSq = dx * dx + dz * dz
		if dSq <= bestDistSq and hasClearLineOfSight(enemyPos, pPos) then
			bestDistSq = dSq
			best = entry
		end
	end

	return best
end

local function stepAttacks()
	local now = os.clock()
	local cfg = EnemyCombatConfig.Melee
	local rangeSq = cfg.AttackRange * cfg.AttackRange

	-- Snapshot active enemies so death/cleanup callbacks never mutate pairs() mid-iteration
	local snapshot: { Model } = {}
	for model in pairs(attackStates) do
		table.insert(snapshot, model)
	end
	if #snapshot == 0 then
		return
	end

	local livingPlayers = getLivingPlayers()

	for _, model in ipairs(snapshot) do
		local st = attackStates[model]
		if not st then
			continue
		end

		if not model.Parent or not st.RootPart.Parent or not EnemyHealthService.IsAlive(model) then
			unregisterEnemy(model)
			continue
		end

		local enemyPos = st.RootPart.Position

		if st.Phase == "Cooldown" then
			if now >= st.NextAttackTime then
				st.Phase = "Idle"
				model:SetAttribute("AttackState", "Idle")
			else
				continue
			end
		end

		if st.Phase == "Idle" then
			if now < st.NextAttackTime or #livingPlayers == 0 then
				continue
			end

			local target = findNearestValidPlayer(enemyPos, livingPlayers, rangeSq)
			if target then
				-- Lock single target & begin melee windup (pauses chase without modifying MoveSpeed)
				st.Phase = "Windup"
				st.TargetPlayer = target.Player
				st.TargetCharacter = target.Character
				st.WindupEndTime = now + cfg.AttackWindup
				st.AttackSeq += 1

				EnemyMovementService.SetMovementPaused(model, true)
				facePositionHorizontal(st.RootPart, target.Position)

				model:SetAttribute("AttackSeq", st.AttackSeq)
				model:SetAttribute("AttackState", "Windup")
			end
		elseif st.Phase == "Windup" then
			-- Cancel windup immediately if locked target died, respawned, left combat, or disconnected
			if
				not st.TargetPlayer
				or not st.TargetPlayer.Parent
				or st.TargetPlayer.Character ~= st.TargetCharacter
				or (playerInCombatChecker and not playerInCombatChecker(st.TargetPlayer))
			then
				cancelWindup(st)
				continue
			end

			local hum = if st.TargetCharacter then st.TargetCharacter:FindFirstChildOfClass("Humanoid") else nil
			if not hum or hum.Health <= 0 then
				cancelWindup(st)
				continue
			end

			if now < st.WindupEndTime then
				continue
			end

			-- Windup finished: re-validate enemy alive, target alive, within AttackRange, and clear LOS
			local targetPlayer = st.TargetPlayer
			local stillValid, targetPos = isPlayerTargetValid(enemyPos, targetPlayer, st.TargetCharacter, rangeSq)

			-- Transition to Cooldown & resume chasing regardless of hit/dodge so enemy never stalls
			st.TargetPlayer = nil
			st.TargetCharacter = nil
			st.Phase = "Cooldown"
			st.NextAttackTime = now + cfg.AttackInterval
			EnemyMovementService.SetMovementPaused(model, false)

			if stillValid and targetPlayer then
				facePositionHorizontal(st.RootPart, targetPos)
				local customDmgAttr = model:GetAttribute("AttackDamage")
				local meleeDamage = if typeof(customDmgAttr) == "number" and customDmgAttr > 0
					then customDmgAttr
					else cfg.AttackDamage
				local result = DamageService.ApplyEnemyDamageToPlayer(model, targetPlayer, meleeDamage)
				if result then
					st.AttackSeq += 1
					model:SetAttribute("AttackSeq", st.AttackSeq)
					model:SetAttribute("AttackState", "Strike")
				else
					model:SetAttribute("AttackState", "Idle")
				end
			else
				-- Player dodged out of 5-stud range or behind wall during windup
				model:SetAttribute("AttackState", "Idle")
			end
		end
	end
end

function EnemyAttackService.Init()
	if isInitialized then
		return
	end
	isInitialized = true

	refreshWallRaycastFilter()

	for _, inst in ipairs(CollectionService:GetTagged(CombatConfig.Tags.Enemy)) do
		registerEnemy(inst)
	end

	CollectionService:GetInstanceAddedSignal(CombatConfig.Tags.Enemy):Connect(registerEnemy)
	CollectionService:GetInstanceRemovedSignal(CombatConfig.Tags.Enemy):Connect(function(inst: Instance)
		if inst:IsA("Model") then
			unregisterEnemy(inst :: Model)
		end
	end)

	EnemyHealthService.RegisterDeathHandler(function(info: EnemyHealthService.EnemyDeathInfo)
		if info.EnemyModel.Parent then
			info.EnemyModel:SetAttribute("AttackState", "Dead")
		end
		unregisterEnemy(info.EnemyModel)
	end)

	for _, player in ipairs(Players:GetPlayers()) do
		bindPlayerCleanup(player)
	end

	Players.PlayerAdded:Connect(bindPlayerCleanup)
	Players.PlayerRemoving:Connect(function(player: Player)
		local conn = playerCharRemovingConns[player]
		if conn then
			conn:Disconnect()
			playerCharRemovingConns[player] = nil
		end
		clearPlayerAsTarget(player)
	end)

	local tickInterval = 1 / math.max(1, EnemyCombatConfig.Melee.UpdateHz)
	heartbeatConnection = RunService.Heartbeat:Connect(function(dt: number)
		accumulator += dt
		if accumulator >= tickInterval then
			accumulator = 0
			stepAttacks()
		end
	end)

	local cfg = EnemyCombatConfig.Melee
	print(
		`[EnemyAttackService] Initialized (range={cfg.AttackRange} studs, dmg={cfg.AttackDamage}, interval={cfg.AttackInterval}s, windup={cfg.AttackWindup}s)`
	)
end

function EnemyAttackService.SetPlayerInCombatChecker(checker: ((Player) -> boolean)?)
	playerInCombatChecker = checker
end

function EnemyAttackService.GetTrackedEnemyCount(): number
	local count = 0
	for _ in pairs(attackStates) do
		count += 1
	end
	return count
end

return EnemyAttackService

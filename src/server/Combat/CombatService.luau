--!strict
--[[
	CombatService.luau
	Server-authoritative auto-combat orchestrator for ArenaGear (Stage 3 MVP).

	Responsibilities:
	- Initializes EnemyHealthService, TargetingService, and WeaponService.
	- Tracks per-player equipped weapon (default: EnergyProjectile) and authoritative attack intervals.
	- Automatically attacks nearest in-range enemy and pauses cleanly when player moves out of range.
	- Routes enemy death notifications to client VFX without duplicating death handling.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local SharedFolder = ReplicatedStorage:WaitForChild("Shared")
local CombatSharedFolder = SharedFolder:WaitForChild("Combat")
local CombatConfig = require(CombatSharedFolder:WaitForChild("CombatConfig") :: ModuleScript)
local WeaponConfig = require(CombatSharedFolder:WaitForChild("WeaponConfig") :: ModuleScript)

local CombatServerFolder = script.Parent :: Folder
local EnemyHealthService = require(CombatServerFolder:WaitForChild("EnemyHealthService") :: ModuleScript)
local EnemyStatusService = require(CombatServerFolder:WaitForChild("EnemyStatusService") :: ModuleScript)
local TargetingService = require(CombatServerFolder:WaitForChild("TargetingService") :: ModuleScript)
local WeaponService = require(CombatServerFolder:WaitForChild("WeaponService") :: ModuleScript)

local ServerFolder = (script.Parent :: Instance).Parent :: Folder
local ArenaServerFolder = ServerFolder:WaitForChild("Arena") :: Folder
local EnemyMovementService = require(ArenaServerFolder:WaitForChild("EnemyMovementService") :: ModuleScript)

local ProgressionServerFolder = ServerFolder:WaitForChild("Progression") :: Folder
local PlayerStatsService = require(ProgressionServerFolder:WaitForChild("PlayerStatsService") :: ModuleScript)
local UpgradeService = require(ProgressionServerFolder:WaitForChild("UpgradeService") :: ModuleScript)

local EquipmentServerFolder = ServerFolder:WaitForChild("Equipment") :: Folder
local EquipmentShopService = require(EquipmentServerFolder:WaitForChild("EquipmentShopService") :: ModuleScript)

type PlayerCombatState = {
	WeaponId: string,
	NextAttackTime: number,
}

local CombatService = {}

local isInitialized = false
local combatEnabled = true
local playerStates: { [Player]: PlayerCombatState } = {}
local heartbeatConnection: RBXScriptConnection? = nil
local playerRunActiveChecker: ((Player) -> boolean)? = nil

local function registerPlayer(player: Player)
	if playerStates[player] then
		return
	end
	playerStates[player] = {
		WeaponId = WeaponConfig.DefaultWeaponId,
		NextAttackTime = os.clock() + 0.35, -- Small grace delay on initial spawn
	}
end

local function unregisterPlayer(player: Player)
	playerStates[player] = nil
	TargetingService.InvalidatePlayerTarget(player)
end

local function stepCombat()
	if not combatEnabled then
		return
	end

	local now = os.clock()
	for player, state in pairs(playerStates) do
		if not player.Parent then
			playerStates[player] = nil
			continue
		end

		if now < state.NextAttackTime then
			continue
		end

		-- Pause auto-attack ONLY for this player when Run is not Active, choosing upgrade, or browsing shop
		if
			(playerRunActiveChecker and not playerRunActiveChecker(player))
			or UpgradeService.IsPlayerChoosingUpgrade(player)
			or EquipmentShopService.IsShopOpen(player)
		then
			state.NextAttackTime = now + CombatConfig.Targeting.IdleRecheckDelay
			continue
		end

		local weapon = WeaponConfig.GetWeapon(state.WeaponId)
		if not weapon then
			continue
		end

		local fired = WeaponService.TryAutoAttack(player, state.WeaponId)
		if fired then
			local finalInterval = PlayerStatsService.GetFinalAttackInterval(player, weapon.AttackInterval)
			state.NextAttackTime = now + finalInterval
		else
			-- Out of range or no valid target: wait briefly before checking again
			state.NextAttackTime = now + CombatConfig.Targeting.IdleRecheckDelay
		end
	end
end

function CombatService.Init()
	if isInitialized then
		return
	end
	isInitialized = true

	EnemyHealthService.Init()
	EnemyStatusService.Init()
	EnemyMovementService.SetSpeedMultiplierProvider(EnemyStatusService.GetSpeedMultiplier)
	TargetingService.Init()
	WeaponService.Init()

	-- Forward authoritative enemy death events to client VFX controller
	EnemyHealthService.RegisterDeathHandler(function(deathInfo: EnemyHealthService.EnemyDeathInfo)
		WeaponService.BroadcastEnemyDeath(deathInfo)
	end)

	for _, player in ipairs(Players:GetPlayers()) do
		registerPlayer(player)
	end

	Players.PlayerAdded:Connect(registerPlayer)
	Players.PlayerRemoving:Connect(unregisterPlayer)

	heartbeatConnection = RunService.Heartbeat:Connect(stepCombat)

	local defaultWeapon = WeaponConfig.GetWeapon(WeaponConfig.DefaultWeaponId)
	print(
		`[CombatService] Initialized (weapon={WeaponConfig.DefaultWeaponId}, dmg={defaultWeapon.Damage}, interval={defaultWeapon.AttackInterval}s, range={defaultWeapon.Range} studs)`
	)
end

function CombatService.SetPlayerWeapon(player: Player, weaponId: string): boolean
	if not WeaponConfig.GetWeapon(weaponId) then
		return false
	end
	local state = playerStates[player]
	if state then
		state.WeaponId = weaponId
	else
		playerStates[player] = {
			WeaponId = weaponId,
			NextAttackTime = os.clock(),
		}
	end
	return true
end

function CombatService.GetPlayerWeaponId(player: Player): string
	local state = playerStates[player]
	return if state then state.WeaponId else WeaponConfig.DefaultWeaponId
end

function CombatService.SetCombatEnabled(enabled: boolean)
	combatEnabled = enabled
end

function CombatService.SetPlayerRunActiveChecker(checker: ((Player) -> boolean)?)
	playerRunActiveChecker = checker
end

return CombatService

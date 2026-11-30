--!strict
--[[
	EnemyStatusService.luau
	Server-authoritative independent status-effect manager for ArenaGear enemies.

	Audit Fixes Applied:
	- Iterates over a snapshot of enemy keys during Heartbeat so burn-induced kills never
	  mutate the active pairs() table mid-iteration.
	- Updates Burn DamagePerTick and Frost SlowPercent to the sourcePlayer's current value on
	  re-application so selling FireCore/FrostEmblem stacks never preserves stale higher power.
	- Cleans up enemy entries immediately on enemy.Destroying and refreshes IsBurning/IsChilled
	  attributes immediately when a player disconnects.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local SharedFolder = ReplicatedStorage:WaitForChild("Shared")
local EquipmentSharedFolder = SharedFolder:WaitForChild("Equipment")
local EquipmentConfig = require(EquipmentSharedFolder:WaitForChild("EquipmentConfig") :: ModuleScript)

local CombatServerFolder = script.Parent :: Folder
local EnemyHealthService = require(CombatServerFolder:WaitForChild("EnemyHealthService") :: ModuleScript)

type BurnEntry = {
	Source: Player,
	DamagePerTick: number,
	TickInterval: number,
	NextTickAt: number,
	ExpiresAt: number,
}

type SlowEntry = {
	Source: Player,
	SlowPercent: number,
	ExpiresAt: number,
}

type EnemyStatuses = {
	Burns: { [Player]: BurnEntry },
	Slows: { [Player]: SlowEntry },
	DestroyingConn: RBXScriptConnection?,
}

export type BurnTickHandler = (enemy: Model, sourcePlayer: Player, damage: number, hitPos: Vector3) -> ()

local EnemyStatusService = {}

local isInitialized = false
local statusByEnemy: { [Model]: EnemyStatuses } = {}
local burnTickHandler: BurnTickHandler? = nil
local heartbeatConnection: RBXScriptConnection? = nil

local function hasAnyEntry(tbl: { [Player]: any }): boolean
	for _ in pairs(tbl) do
		return true
	end
	return false
end

local function clearEnemy(enemy: Model)
	local st = statusByEnemy[enemy]
	if st and st.DestroyingConn then
		st.DestroyingConn:Disconnect()
		st.DestroyingConn = nil
	end
	statusByEnemy[enemy] = nil
	if enemy.Parent then
		enemy:SetAttribute("IsBurning", false)
		enemy:SetAttribute("IsChilled", false)
	end
end

local function ensureEnemyStatuses(enemy: Model): EnemyStatuses
	local st = statusByEnemy[enemy]
	if not st then
		st = {
			Burns = {},
			Slows = {},
			DestroyingConn = nil,
		}
		st.DestroyingConn = enemy.Destroying:Connect(function()
			clearEnemy(enemy)
		end)
		statusByEnemy[enemy] = st
	end
	return st
end

local function refreshEnemyAttributes(enemy: Model, st: EnemyStatuses): boolean
	local burning = hasAnyEntry(st.Burns)
	local chilled = hasAnyEntry(st.Slows)
	if enemy.Parent then
		if enemy:GetAttribute("IsBurning") ~= burning then
			enemy:SetAttribute("IsBurning", burning)
		end
		if enemy:GetAttribute("IsChilled") ~= chilled then
			enemy:SetAttribute("IsChilled", chilled)
		end
	end
	return burning or chilled
end

local function stepStatuses()
	local now = os.clock()

	-- Snapshot enemy list first so death callbacks triggered by Burn ticks never invalidate iteration
	local enemySnapshot: { Model } = {}
	for enemy in pairs(statusByEnemy) do
		table.insert(enemySnapshot, enemy)
	end

	for _, enemy in ipairs(enemySnapshot) do
		local st = statusByEnemy[enemy]
		if not st then
			continue
		end

		if not enemy.Parent or not EnemyHealthService.IsAlive(enemy) then
			clearEnemy(enemy)
			continue
		end

		-- 1. Tick & expire Burns per source player (snapshot sources for safe mutation)
		local burnSources: { Player } = {}
		for srcPlayer in pairs(st.Burns) do
			table.insert(burnSources, srcPlayer)
		end

		for _, srcPlayer in ipairs(burnSources) do
			-- Enemy may already have died from an earlier player's burn tick in this same frame
			if statusByEnemy[enemy] ~= st or not EnemyHealthService.IsAlive(enemy) then
				break
			end

			local burn = st.Burns[srcPlayer]
			if not burn then
				continue
			end

			if not srcPlayer.Parent or now >= burn.ExpiresAt then
				st.Burns[srcPlayer] = nil
				continue
			end

			if now >= burn.NextTickAt then
				burn.NextTickAt = now + burn.TickInterval
				local root = EnemyHealthService.GetRootPart(enemy)
				if root and burnTickHandler then
					burnTickHandler(enemy, srcPlayer, burn.DamagePerTick, root.Position + Vector3.new(0, 1.2, 0))
				end
			end
		end

		if statusByEnemy[enemy] ~= st or not EnemyHealthService.IsAlive(enemy) then
			clearEnemy(enemy)
			continue
		end

		-- 2. Expire Frost Slows per source player
		local expiredSlows: { Player } = {}
		for srcPlayer, slow in pairs(st.Slows) do
			if not srcPlayer.Parent or now >= slow.ExpiresAt then
				table.insert(expiredSlows, srcPlayer)
			end
		end
		for _, src in ipairs(expiredSlows) do
			st.Slows[src] = nil
		end

		if not refreshEnemyAttributes(enemy, st) then
			clearEnemy(enemy)
		end
	end
end

function EnemyStatusService.Init()
	if isInitialized then
		return
	end
	isInitialized = true

	EnemyHealthService.RegisterDeathHandler(function(info: EnemyHealthService.EnemyDeathInfo)
		clearEnemy(info.EnemyModel)
	end)

	Players.PlayerRemoving:Connect(function(player: Player)
		EnemyStatusService.ClearStatusesByPlayer(player)
	end)

	heartbeatConnection = RunService.Heartbeat:Connect(stepStatuses)
	print("[EnemyStatusService] Initialized (per-player isolated Burn DoT & Frost Slow)")
end

function EnemyStatusService.ClearStatusesByPlayer(player: Player)
	local emptyEnemies: { Model } = {}
	for enemy, st in pairs(statusByEnemy) do
		if st.Burns[player] ~= nil or st.Slows[player] ~= nil then
			st.Burns[player] = nil
			st.Slows[player] = nil
			if not refreshEnemyAttributes(enemy, st) then
				table.insert(emptyEnemies, enemy)
			end
		end
	end
	for _, enemy in ipairs(emptyEnemies) do
		clearEnemy(enemy)
	end
end

function EnemyStatusService.SetBurnTickHandler(handler: BurnTickHandler)
	burnTickHandler = handler
end

--[[
	Applies or refreshes Burn status from `sourcePlayer` on `enemy`.
	Re-applying by the same player refreshes duration and updates DamagePerTick to that player's
	current authoritative burn value (so selling FireCore stacks properly lowers subsequent burns).
]]
function EnemyStatusService.ApplyBurn(
	enemy: Model,
	sourcePlayer: Player,
	damagePerTick: number,
	duration: number,
	tickInterval: number
)
	if damagePerTick <= 0 or duration <= 0 or not sourcePlayer.Parent or not EnemyHealthService.IsAlive(enemy) then
		return
	end

	local now = os.clock()
	local st = ensureEnemyStatuses(enemy)
	local cleanInterval = math.max(0.25, tickInterval)
	local existing = st.Burns[sourcePlayer]

	if existing then
		existing.DamagePerTick = damagePerTick
		existing.ExpiresAt = now + duration
		existing.TickInterval = cleanInterval
	else
		st.Burns[sourcePlayer] = {
			Source = sourcePlayer,
			DamagePerTick = damagePerTick,
			TickInterval = cleanInterval,
			NextTickAt = now + cleanInterval,
			ExpiresAt = now + duration,
		}
	end

	enemy:SetAttribute("IsBurning", true)
end

--[[
	Applies or refreshes Frost Slow from `sourcePlayer` on `enemy` without modifying base MoveSpeed.
	Re-applying updates SlowPercent to the player's current authoritative slow strength.
]]
function EnemyStatusService.ApplySlow(enemy: Model, sourcePlayer: Player, slowPercent: number, duration: number)
	if slowPercent <= 0 or duration <= 0 or not sourcePlayer.Parent or not EnemyHealthService.IsAlive(enemy) then
		return
	end

	local now = os.clock()
	local st = ensureEnemyStatuses(enemy)
	local clampedSlow = math.clamp(slowPercent, 0, 1 - EquipmentConfig.Shop.MinEnemySpeedMultiplier)
	local existing = st.Slows[sourcePlayer]

	if existing then
		existing.SlowPercent = clampedSlow
		existing.ExpiresAt = now + duration
	else
		st.Slows[sourcePlayer] = {
			Source = sourcePlayer,
			SlowPercent = clampedSlow,
			ExpiresAt = now + duration,
		}
	end

	enemy:SetAttribute("IsChilled", true)
end

--[[
	Returns the effective movement speed multiplier for `enemy` (1.0 when un-slowed,
	clamped strictly >= MinEnemySpeedMultiplier = 0.40 when slowed).
]]
function EnemyStatusService.GetSpeedMultiplier(enemy: Model): number
	local st = statusByEnemy[enemy]
	if not st then
		return 1.0
	end

	local now = os.clock()
	local strongestSlow = 0
	for srcPlayer, slow in pairs(st.Slows) do
		if srcPlayer.Parent and now < slow.ExpiresAt and slow.SlowPercent > strongestSlow then
			strongestSlow = slow.SlowPercent
		end
	end

	if strongestSlow <= 0 then
		return 1.0
	end

	return math.max(EquipmentConfig.Shop.MinEnemySpeedMultiplier, 1 - strongestSlow)
end

return EnemyStatusService

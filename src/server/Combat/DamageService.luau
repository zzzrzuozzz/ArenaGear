--!strict
--[[
	DamageService.luau
	Single server-authoritative damage calculation and validation pipeline.
	Integrates per-player isolated DamageBonus, CritChance, and CritDamage multipliers
	from PlayerStatsService without ever trusting client input.
]]

local CombatServerFolder = script.Parent :: Folder
local EnemyHealthService = require(CombatServerFolder:WaitForChild("EnemyHealthService") :: ModuleScript)

local ServerFolder = (script.Parent :: Instance).Parent :: Folder
local ProgressionServerFolder = ServerFolder:WaitForChild("Progression") :: Folder
local PlayerStatsService = require(ProgressionServerFolder:WaitForChild("PlayerStatsService") :: ModuleScript)

export type DamageRequest = {
	Attacker: Player?,
	Target: Model,
	BaseDamage: number,
	WeaponId: string,
	HitPosition: Vector3,
}

export type DamageResult = {
	AppliedDamage: number,
	RemainingHealth: number,
	MaxHealth: number,
	WasFatal: boolean,
	IsCrit: boolean,
	Target: Model,
	HitPosition: Vector3,
	WeaponId: string,
}

export type PlayerDamageResult = {
	AppliedDamage: number,
	RemainingHealth: number,
	MaxHealth: number,
	WasFatal: boolean,
	TargetPlayer: Player,
	AttackerEnemy: Model,
}

export type DamageModifierFn = (request: DamageRequest, currentDamage: number) -> number

local DamageService = {}

local modifiers: { DamageModifierFn } = {}
local rng = Random.new()
local playerInCombatChecker: ((Player) -> boolean)? = nil

local function isAttackerValid(attacker: Player?): boolean
	if not attacker then
		return true
	end
	if not attacker.Parent then
		return false
	end
	if playerInCombatChecker and not playerInCombatChecker(attacker) then
		return false
	end
	local character = attacker.Character
	if not character then
		return false
	end
	local humanoid = character:FindFirstChildOfClass("Humanoid")
	return humanoid ~= nil and humanoid.Health > 0
end

function DamageService.SetPlayerInCombatChecker(checker: ((Player) -> boolean)?)
	playerInCombatChecker = checker
end

function DamageService.RegisterModifier(modifier: DamageModifierFn)
	table.insert(modifiers, modifier)
end

function DamageService.ApplyDamage(request: DamageRequest): DamageResult?
	if request.BaseDamage <= 0 or request.BaseDamage ~= request.BaseDamage then
		return nil
	end

	if not isAttackerValid(request.Attacker) then
		return nil
	end

	if not EnemyHealthService.IsAlive(request.Target) then
		return nil
	end

	-- 1. Apply per-player isolated DamageBonus (BaseDamage * (1 + DamageBonus))
	local finalDamage = PlayerStatsService.GetFinalDamage(request.Attacker, request.BaseDamage)

	-- 2. Authoritative server critical hit roll
	local isCrit = false
	if request.Attacker then
		local critChance = PlayerStatsService.GetFinalCritChance(request.Attacker)
		if critChance > 0 and rng:NextNumber() < critChance then
			isCrit = true
			finalDamage = finalDamage * PlayerStatsService.GetFinalCritMultiplier(request.Attacker)
		end
	end

	-- 3. Apply any extensible modifiers
	for _, modifier in ipairs(modifiers) do
		finalDamage = modifier(request, finalDamage)
	end

	finalDamage = math.max(1, math.floor(finalDamage + 0.5))

	local applied, remaining, maxHealth, wasFatal =
		EnemyHealthService.ApplyDamage(request.Target, finalDamage, request.Attacker)
	if applied <= 0 then
		return nil
	end

	return {
		AppliedDamage = applied,
		RemainingHealth = remaining,
		MaxHealth = maxHealth,
		WasFatal = wasFatal,
		IsCrit = isCrit,
		Target = request.Target,
		HitPosition = request.HitPosition,
		WeaponId = request.WeaponId,
	}
end

--[[
	Applies authoritative direct effect damage (e.g., FireCore Burn ticks, ThunderCoil Chain Lightning)
	without re-applying projectile damage multipliers or crit rolls.
]]
function DamageService.ApplyDirectEffectDamage(
	attacker: Player?,
	target: Model,
	rawDamage: number,
	sourceId: string,
	hitPosition: Vector3
): DamageResult?
	if rawDamage <= 0 or rawDamage ~= rawDamage then
		return nil
	end
	if attacker and (not attacker.Parent or (playerInCombatChecker and not playerInCombatChecker(attacker))) then
		return nil
	end
	if not EnemyHealthService.IsAlive(target) then
		return nil
	end

	local finalDamage = math.max(1, math.floor(rawDamage + 0.5))
	local applied, remaining, maxHealth, wasFatal = EnemyHealthService.ApplyDamage(target, finalDamage, attacker)
	if applied <= 0 then
		return nil
	end

	return {
		AppliedDamage = applied,
		RemainingHealth = remaining,
		MaxHealth = maxHealth,
		WasFatal = wasFatal,
		IsCrit = false,
		Target = target,
		HitPosition = hitPosition,
		WeaponId = sourceId,
	}
end

--[[
	Server-authoritative damage entry point for enemy attacks against real players.
	Validates attacker enemy liveness and target player's living Humanoid before applying damage.
]]
function DamageService.ApplyEnemyDamageToPlayer(
	attackerEnemy: Model,
	targetPlayer: Player,
	baseDamage: number
): PlayerDamageResult?
	if baseDamage <= 0 or baseDamage ~= baseDamage then
		return nil
	end

	-- Dead or removed enemies can never deal damage
	if not EnemyHealthService.IsAlive(attackerEnemy) then
		return nil
	end

	if not targetPlayer.Parent then
		return nil
	end

	if playerInCombatChecker and not playerInCombatChecker(targetPlayer) then
		return nil
	end

	local character = targetPlayer.Character
	if not character or not character.Parent then
		return nil
	end

	local humanoid = character:FindFirstChildOfClass("Humanoid")
	if not humanoid or humanoid.Health <= 0 then
		return nil
	end

	local finalDamage = math.max(1, math.floor(baseDamage + 0.5))
	local prevHealth = humanoid.Health
	humanoid:TakeDamage(finalDamage)
	local remaining = math.max(0, humanoid.Health)
	local actualApplied = math.max(0, prevHealth - remaining)

	return {
		AppliedDamage = actualApplied,
		RemainingHealth = remaining,
		MaxHealth = humanoid.MaxHealth,
		WasFatal = remaining <= 0,
		TargetPlayer = targetPlayer,
		AttackerEnemy = attackerEnemy,
	}
end

return DamageService

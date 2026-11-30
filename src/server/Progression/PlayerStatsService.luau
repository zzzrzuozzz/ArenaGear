--!strict
--[[
	PlayerStatsService.luau
	Server-authoritative per-player layered combat stat container for ArenaGear.

	Layered Architecture (zero mutual overwrite, zero residual bonuses after selling):
	  1. Base stats (from ProgressionConfig / WeaponConfig — never mutated)
	  2. UpgradeBonuses (from Stage 4 Level-Up 3-Choice upgrades)
	  3. EquipmentBonuses (recomputed cleanly from Stage 5 RunEquipment on every change)
	  4. EquipmentEffects & EquipmentSetBonus (burn, thunder chain, frost slow, split, pierce, synergies)
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local SharedFolder = ReplicatedStorage:WaitForChild("Shared")
local ProgressionSharedFolder = SharedFolder:WaitForChild("Progression")
local ProgressionConfig = require(ProgressionSharedFolder:WaitForChild("ProgressionConfig") :: ModuleScript)

local EquipmentSharedFolder = SharedFolder:WaitForChild("Equipment")
local EquipmentConfig = require(EquipmentSharedFolder:WaitForChild("EquipmentConfig") :: ModuleScript)

local CharacterSharedFolder = SharedFolder:WaitForChild("Character")
local CharacterConfig = require(CharacterSharedFolder:WaitForChild("CharacterConfig") :: ModuleScript)

export type StatKey = ProgressionConfig.StatKey
export type CharacterStatMultipliers = CharacterConfig.CharacterStatMultipliers

export type EquipmentCombatEffects = {
	ExtraProjectiles: number,
	ExtraPierce: number,
	ProjectileDamageMultiplier: number,
	-- FireCore (+ FlameSynergy)
	BurnEnabled: boolean,
	BurnDamagePerTick: number,
	BurnDuration: number,
	BurnTickInterval: number,
	-- ThunderCoil (+ ThunderSynergy)
	ThunderEnabled: boolean,
	ThunderChance: number,
	ThunderMaxChains: number,
	ThunderChainRadius: number,
	ThunderDamageRatio: number,
	-- FrostEmblem
	FrostEnabled: boolean,
	FrostSlowPercent: number,
	FrostDuration: number,
}

export type PlayerStatSheet = {
	BaseMaxHealth: number,
	BaseMoveSpeed: number,
	BaseCritChance: number,
	BaseCritDamageMultiplier: number,
	CharacterId: string,
	CharacterMultipliers: CharacterStatMultipliers,
	UpgradeBonuses: { [StatKey]: number },
	EquipmentBonuses: { [StatKey]: number },
	EquipmentEffects: EquipmentCombatEffects,
	EquipmentSetBonus: { [string]: boolean },
}

export type ComputedWeaponStats = {
	Damage: number,
	AttackInterval: number,
	Range: number,
	ProjectileSpeed: number,
	ProjectileCount: number,
	PierceCount: number,
	CritChance: number,
	CritMultiplier: number,
}

local PlayerStatsService = {}

local isInitialized = false
local statSheets: { [Player]: PlayerStatSheet } = {}
local charConnections: { [Player]: RBXScriptConnection } = {}

local function createZeroBonuses(): { [StatKey]: number }
	return {
		DamageBonus = 0,
		AttackSpeedBonus = 0,
		CritChanceBonus = 0,
		CritDamageBonus = 0,
		RangeBonus = 0,
		ProjectileSpeedBonus = 0,
		MaxHealthBonus = 0,
		MoveSpeedBonus = 0,
	}
end

local function createDefaultEquipmentEffects(): EquipmentCombatEffects
	return {
		ExtraProjectiles = 0,
		ExtraPierce = 0,
		ProjectileDamageMultiplier = 1.0,
		BurnEnabled = false,
		BurnDamagePerTick = 0,
		BurnDuration = 0,
		BurnTickInterval = 1.0,
		ThunderEnabled = false,
		ThunderChance = 0,
		ThunderMaxChains = 0,
		ThunderChainRadius = 18.0,
		ThunderDamageRatio = 0.65,
		FrostEnabled = false,
		FrostSlowPercent = 0,
		FrostDuration = 0,
	}
end

local function createDefaultSheet(): PlayerStatSheet
	local base = ProgressionConfig.BasePlayerStats
	return {
		BaseMaxHealth = base.MaxHealth,
		BaseMoveSpeed = base.MoveSpeed,
		BaseCritChance = base.CritChance,
		BaseCritDamageMultiplier = base.CritDamageMultiplier,
		CharacterId = CharacterConfig.DefaultCharacterId,
		CharacterMultipliers = CharacterConfig.GetDefaultMultipliers(),
		UpgradeBonuses = createZeroBonuses(),
		EquipmentBonuses = createZeroBonuses(),
		EquipmentEffects = createDefaultEquipmentEffects(),
		EquipmentSetBonus = {},
	}
end

local function ensureSheet(player: Player): PlayerStatSheet
	local sheet = statSheets[player]
	if not sheet then
		sheet = createDefaultSheet()
		statSheets[player] = sheet
	end
	return sheet
end

-- Synchronous non-yielding stat application (safe to invoke inside shop transactions)
local function applyCharacterStats(player: Player, character: Model, healDelta: number)
	local humanoid = character:FindFirstChildOfClass("Humanoid")
	if not humanoid or humanoid.Health <= 0 then
		return
	end

	local finalMaxHp = PlayerStatsService.GetFinalMaxHealth(player)
	local finalMoveSpeed = PlayerStatsService.GetFinalMoveSpeed(player)

	humanoid.MaxHealth = finalMaxHp
	if healDelta > 0 then
		-- Level-up MaxHealthUp heals only the explicitly granted HP delta
		humanoid.Health = math.min(finalMaxHp, humanoid.Health + healDelta)
	elseif humanoid.Health > finalMaxHp then
		-- Selling VitalityGem clamps current HP cleanly down to new MaxHealth (never heals!)
		humanoid.Health = finalMaxHp
	end

	humanoid.WalkSpeed = finalMoveSpeed
end

local function bindPlayer(player: Player)
	ensureSheet(player)
	if charConnections[player] then
		return
	end

	charConnections[player] = player.CharacterAdded:Connect(function(character: Model)
		task.spawn(function()
			local hum = character:FindFirstChildOfClass("Humanoid") or character:WaitForChild("Humanoid", 5)
			if not player.Parent or not character.Parent or not hum or not hum:IsA("Humanoid") then
				return
			end
			applyCharacterStats(player, character, 0)
			if hum.Health > 0 then
				hum.Health = hum.MaxHealth
			end
		end)
	end)

	if player.Character then
		applyCharacterStats(player, player.Character, 0)
	end
end

function PlayerStatsService.Init()
	if isInitialized then
		return
	end
	isInitialized = true

	for _, player in ipairs(Players:GetPlayers()) do
		bindPlayer(player)
	end

	Players.PlayerAdded:Connect(bindPlayer)
	Players.PlayerRemoving:Connect(function(player: Player)
		local conn = charConnections[player]
		if conn then
			conn:Disconnect()
			charConnections[player] = nil
		end
		statSheets[player] = nil
	end)

	print("[PlayerStatsService] Initialized (layered Upgrade + Equipment + Synergy per-player stats)")
end

function PlayerStatsService.GetBonus(player: Player, statKey: StatKey): number
	local sheet = ensureSheet(player)
	return (sheet.UpgradeBonuses[statKey] or 0) + (sheet.EquipmentBonuses[statKey] or 0)
end

--[[
	Adds a Stage 4 Level-Up upgrade bonus to this player's isolated UpgradeBonuses layer.
]]
function PlayerStatsService.AddBonus(player: Player, statKey: StatKey, delta: number)
	if delta ~= delta then
		return
	end

	local sheet = ensureSheet(player)
	local prevMaxHp = PlayerStatsService.GetFinalMaxHealth(player)
	sheet.UpgradeBonuses[statKey] = (sheet.UpgradeBonuses[statKey] or 0) + delta

	if statKey == "MaxHealthBonus" or statKey == "MoveSpeedBonus" then
		local character = player.Character
		if character then
			local newMaxHp = PlayerStatsService.GetFinalMaxHealth(player)
			local hpGain = math.max(0, newMaxHp - prevMaxHp)
			applyCharacterStats(player, character, hpGain)
		end
	end
end

--[[
	Replaces this player's Stage 5 RunEquipment layers atomically from scratch.
	Guarantees selling/removing equipment never leaves stale bonuses AND never triggers
	free/abnormal healing when MaxHealth changes (VitalityGem rule).
]]
function PlayerStatsService.SetEquipmentLayers(
	player: Player,
	equipmentBonuses: { [StatKey]: number },
	equipmentEffects: EquipmentCombatEffects,
	activeSynergies: { [string]: boolean }
)
	local sheet = ensureSheet(player)

	local cleanBonuses = createZeroBonuses()
	for k, v in pairs(equipmentBonuses) do
		if typeof(v) == "number" and v == v then
			cleanBonuses[k] = v
		end
	end

	sheet.EquipmentBonuses = cleanBonuses
	sheet.EquipmentEffects = equipmentEffects
	sheet.EquipmentSetBonus = table.clone(activeSynergies)

	-- Sync MaxHealth & MoveSpeed with healDelta = 0 (strictly no free heal on equip/unequip)
	local character = player.Character
	if character then
		applyCharacterStats(player, character, 0)
	end
end

function PlayerStatsService.GetEquipmentEffects(player: Player?): EquipmentCombatEffects
	if not player then
		return createDefaultEquipmentEffects()
	end
	return ensureSheet(player).EquipmentEffects
end

function PlayerStatsService.HasSynergy(player: Player?, synergyId: string): boolean
	if not player then
		return false
	end
	return ensureSheet(player).EquipmentSetBonus[synergyId] == true
end

--[[
	Atomically replaces this player's Stage 7.3 CharacterMultipliers layer (never stacks/accumulates).
	Safe across Run starts, restarts, respawns, and equipment sell recalculations.
]]
function PlayerStatsService.SetCharacterMultipliers(
	player: Player,
	characterId: string,
	multipliers: CharacterStatMultipliers,
	healToFull: boolean?
)
	local sheet = ensureSheet(player)
	local function sanitizeMult(v: number?): number
		if typeof(v) ~= "number" or v ~= v or v <= 0 then
			return 1.0
		end
		return math.clamp(v, 0.1, 10.0)
	end

	sheet.CharacterId = characterId
	sheet.CharacterMultipliers = {
		MaxHealth = sanitizeMult(multipliers.MaxHealth),
		Damage = sanitizeMult(multipliers.Damage),
		AttackSpeed = sanitizeMult(multipliers.AttackSpeed),
		Range = sanitizeMult(multipliers.Range),
		MoveSpeed = sanitizeMult(multipliers.MoveSpeed),
		CritDamage = sanitizeMult(multipliers.CritDamage),
		ProjectileSpeed = sanitizeMult(multipliers.ProjectileSpeed),
	}

	local character = player.Character
	if character then
		applyCharacterStats(player, character, 0)
		if healToFull == true then
			local humanoid = character:FindFirstChildOfClass("Humanoid")
			if humanoid and humanoid.Health > 0 then
				humanoid.Health = humanoid.MaxHealth
			end
		end
	end
end

function PlayerStatsService.GetCharacterId(player: Player): string
	return ensureSheet(player).CharacterId
end

function PlayerStatsService.GetCharacterMultipliers(player: Player): CharacterStatMultipliers
	local m = ensureSheet(player).CharacterMultipliers
	return {
		MaxHealth = m.MaxHealth,
		Damage = m.Damage,
		AttackSpeed = m.AttackSpeed,
		Range = m.Range,
		MoveSpeed = m.MoveSpeed,
		CritDamage = m.CritDamage,
		ProjectileSpeed = m.ProjectileSpeed,
	}
end

-- =============================================================================
-- Unified Final Stat Formulas (Base x CharacterMult x (1 + Upgrade + Equipment))
-- =============================================================================

function PlayerStatsService.GetFinalDamage(player: Player?, baseDamage: number): number
	if not player then
		return baseDamage
	end
	local sheet = ensureSheet(player)
	local bonus = (sheet.UpgradeBonuses.DamageBonus or 0) + (sheet.EquipmentBonuses.DamageBonus or 0)
	local dmgMult = math.max(
		EquipmentConfig.Shop.MinDamageMultiplierFloor,
		sheet.EquipmentEffects.ProjectileDamageMultiplier
	)
	return baseDamage * sheet.CharacterMultipliers.Damage * (1 + bonus) * dmgMult
end

function PlayerStatsService.GetFinalAttackInterval(player: Player?, baseInterval: number): number
	if not player then
		return baseInterval
	end
	local sheet = ensureSheet(player)
	local bonus = (sheet.UpgradeBonuses.AttackSpeedBonus or 0) + (sheet.EquipmentBonuses.AttackSpeedBonus or 0)
	local speedMult = math.max(0.1, sheet.CharacterMultipliers.AttackSpeed * (1 + bonus))
	return math.max(ProgressionConfig.BasePlayerStats.MinAttackInterval, baseInterval / speedMult)
end

function PlayerStatsService.GetFinalCritChance(player: Player?): number
	if not player then
		return ProgressionConfig.BasePlayerStats.CritChance
	end
	local sheet = ensureSheet(player)
	local bonus = (sheet.UpgradeBonuses.CritChanceBonus or 0) + (sheet.EquipmentBonuses.CritChanceBonus or 0)
	return math.clamp(sheet.BaseCritChance + bonus, 0, ProgressionConfig.BasePlayerStats.MaxCritChance)
end

function PlayerStatsService.GetFinalCritMultiplier(player: Player?): number
	if not player then
		return ProgressionConfig.BasePlayerStats.CritDamageMultiplier
	end
	local sheet = ensureSheet(player)
	local bonus = (sheet.UpgradeBonuses.CritDamageBonus or 0) + (sheet.EquipmentBonuses.CritDamageBonus or 0)
	return math.max(1.0, (sheet.BaseCritDamageMultiplier + bonus) * sheet.CharacterMultipliers.CritDamage)
end

function PlayerStatsService.GetFinalRange(player: Player?, baseRange: number): number
	if not player then
		return baseRange
	end
	local sheet = ensureSheet(player)
	local bonus = (sheet.UpgradeBonuses.RangeBonus or 0) + (sheet.EquipmentBonuses.RangeBonus or 0)
	return baseRange * sheet.CharacterMultipliers.Range * (1 + bonus)
end

function PlayerStatsService.GetFinalProjectileSpeed(player: Player?, baseSpeed: number): number
	if not player then
		return baseSpeed
	end
	local sheet = ensureSheet(player)
	local bonus = (sheet.UpgradeBonuses.ProjectileSpeedBonus or 0) + (sheet.EquipmentBonuses.ProjectileSpeedBonus or 0)
	return baseSpeed * sheet.CharacterMultipliers.ProjectileSpeed * (1 + bonus)
end

function PlayerStatsService.GetFinalProjectileCount(player: Player?, baseCount: number): number
	if not player then
		return math.max(1, baseCount)
	end
	local extra = ensureSheet(player).EquipmentEffects.ExtraProjectiles
	return math.max(1, math.floor(baseCount + extra))
end

function PlayerStatsService.GetFinalPierceCount(player: Player?, basePierce: number): number
	if not player then
		return math.max(0, basePierce)
	end
	local extra = ensureSheet(player).EquipmentEffects.ExtraPierce
	return math.max(0, math.floor(basePierce + extra))
end

function PlayerStatsService.GetFinalMaxHealth(player: Player): number
	local sheet = ensureSheet(player)
	local bonus = (sheet.UpgradeBonuses.MaxHealthBonus or 0) + (sheet.EquipmentBonuses.MaxHealthBonus or 0)
	return math.max(1, math.floor(sheet.BaseMaxHealth * sheet.CharacterMultipliers.MaxHealth * (1 + bonus) + 0.5))
end

function PlayerStatsService.GetFinalMoveSpeed(player: Player): number
	local sheet = ensureSheet(player)
	local bonus = (sheet.UpgradeBonuses.MoveSpeedBonus or 0) + (sheet.EquipmentBonuses.MoveSpeedBonus or 0)
	return math.max(4, sheet.BaseMoveSpeed * sheet.CharacterMultipliers.MoveSpeed * (1 + bonus))
end

function PlayerStatsService.GetComputedWeaponStats(
	player: Player?,
	baseDamage: number,
	baseInterval: number,
	baseRange: number,
	baseProjectileSpeed: number,
	baseProjectileCount: number?,
	basePierce: number?
): ComputedWeaponStats
	return {
		Damage = PlayerStatsService.GetFinalDamage(player, baseDamage),
		AttackInterval = PlayerStatsService.GetFinalAttackInterval(player, baseInterval),
		Range = PlayerStatsService.GetFinalRange(player, baseRange),
		ProjectileSpeed = PlayerStatsService.GetFinalProjectileSpeed(player, baseProjectileSpeed),
		ProjectileCount = PlayerStatsService.GetFinalProjectileCount(player, baseProjectileCount or 1),
		PierceCount = PlayerStatsService.GetFinalPierceCount(player, basePierce or 0),
		CritChance = PlayerStatsService.GetFinalCritChance(player),
		CritMultiplier = PlayerStatsService.GetFinalCritMultiplier(player),
	}
end

function PlayerStatsService.ResetRunStats(player: Player)
	local prev = statSheets[player]
	local fresh = createDefaultSheet()
	-- Preserve isolated CharacterMultipliers layer across run resets (never double-stacks!)
	if prev then
		fresh.CharacterId = prev.CharacterId
		fresh.CharacterMultipliers = {
			MaxHealth = prev.CharacterMultipliers.MaxHealth,
			Damage = prev.CharacterMultipliers.Damage,
			AttackSpeed = prev.CharacterMultipliers.AttackSpeed,
			Range = prev.CharacterMultipliers.Range,
			MoveSpeed = prev.CharacterMultipliers.MoveSpeed,
			CritDamage = prev.CharacterMultipliers.CritDamage,
			ProjectileSpeed = prev.CharacterMultipliers.ProjectileSpeed,
		}
	end
	statSheets[player] = fresh
	if player.Character then
		applyCharacterStats(player, player.Character, 0)
	end
end

PlayerStatsService.ResetPlayerStats = PlayerStatsService.ResetRunStats

return PlayerStatsService

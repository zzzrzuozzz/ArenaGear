--!strict
--[[
	EquipmentService.luau
	Server-authoritative run-scoped 6-slot equipment inventory, stacking, and synergy engine.

	Guarantees:
	- Completely isolated per-player RunEquipmentSlots (max 6 slots, per-item MaxStack enforced).
	- Strictly run-scoped (never written into permanent player profile / DataStore).
	- Recomputes RunEquipmentBonuses, EquipmentEffects, and RunBuildTags/Synergies from scratch
	  on every buy/sell/stack, preventing any residual stats after selling.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local SharedFolder = ReplicatedStorage:WaitForChild("Shared")
local EquipmentSharedFolder = SharedFolder:WaitForChild("Equipment")
local EquipmentConfig = require(EquipmentSharedFolder:WaitForChild("EquipmentConfig") :: ModuleScript)
local SynergyConfig = require(EquipmentSharedFolder:WaitForChild("SynergyConfig") :: ModuleScript)

local ServerFolder = (script.Parent :: Instance).Parent :: Folder
local ProgressionServerFolder = ServerFolder:WaitForChild("Progression") :: Folder
local PlayerStatsService = require(ProgressionServerFolder:WaitForChild("PlayerStatsService") :: ModuleScript)

export type EquipmentSlotRecord = {
	EquipmentId: string,
	Stacks: number,
}

type PlayerRunEquipment = {
	Slots: { EquipmentSlotRecord },
	TagCounts: { [EquipmentConfig.BuildTag]: number },
	ActiveSynergies: { [string]: boolean },
}

export type EquipmentObtainedHandler = (player: Player, equipmentId: string, distinctSlotCount: number) -> ()
export type SynergyActivatedHandler = (player: Player, synergyId: string) -> ()

local EquipmentService = {}

local isInitialized = false
local playerEquipment: { [Player]: PlayerRunEquipment } = {}
local equipmentObtainedHandlers: { EquipmentObtainedHandler } = {}
local synergyActivatedHandlers: { SynergyActivatedHandler } = {}
local playerInCombatChecker: ((Player) -> boolean)? = nil

local function createEmptyRunEquipment(): PlayerRunEquipment
	return {
		Slots = {},
		TagCounts = {},
		ActiveSynergies = {},
	}
end

local function ensureRunEquipment(player: Player): PlayerRunEquipment
	local data = playerEquipment[player]
	if not data then
		data = createEmptyRunEquipment()
		playerEquipment[player] = data
	end
	return data
end

local function findSlotIndex(slots: { EquipmentSlotRecord }, equipmentId: string): number?
	for idx, slot in ipairs(slots) do
		if slot.EquipmentId == equipmentId then
			return idx
		end
	end
	return nil
end

--[[
	Recomputes ALL equipment stat bonuses, special combat effects, and build synergies from scratch
	and pushes them atomically into PlayerStatsService.
]]
local function recalculatePlayerEquipment(player: Player)
	local data = ensureRunEquipment(player)

	-- 1. Count all build tags across stacked run equipment
	local tagCounts: { [EquipmentConfig.BuildTag]: number } = {}
	for _, slot in ipairs(data.Slots) do
		local def = EquipmentConfig.GetById(slot.EquipmentId)
		if def then
			for _, tag in ipairs(def.Tags) do
				tagCounts[tag] = (tagCounts[tag] or 0) + slot.Stacks
			end
		end
	end
	data.TagCounts = tagCounts

	-- 2. Evaluate all configured synergies strictly server-side
	local prevSynergies = data.ActiveSynergies
	local activeSynergies: { [string]: boolean } = {}
	local newlyActivated: { string } = {}
	local burnSynergyMultBonus = 0.0
	local thunderSynergyExtraChains = 0

	for _, syn in ipairs(SynergyConfig.List) do
		local count = tagCounts[syn.Tag] or 0
		if count >= syn.RequiredCount then
			activeSynergies[syn.Id] = true
			if not prevSynergies[syn.Id] then
				table.insert(newlyActivated, syn.Id)
			end
			if syn.Bonus.BurnDamageMultiplierBonus then
				burnSynergyMultBonus += syn.Bonus.BurnDamageMultiplierBonus
			end
			if syn.Bonus.ThunderExtraChains then
				thunderSynergyExtraChains += syn.Bonus.ThunderExtraChains
			end
		end
	end
	data.ActiveSynergies = activeSynergies

	for _, synId in ipairs(newlyActivated) do
		for _, handler in ipairs(synergyActivatedHandlers) do
			task.spawn(handler, player, synId)
		end
	end

	-- 3. Aggregate layered EquipmentBonuses and EquipmentEffects from scratch
	local equipBonuses: { [PlayerStatsService.StatKey]: number } = {
		DamageBonus = 0,
		AttackSpeedBonus = 0,
		CritChanceBonus = 0,
		CritDamageBonus = 0,
		RangeBonus = 0,
		ProjectileSpeedBonus = 0,
		MaxHealthBonus = 0,
		MoveSpeedBonus = 0,
	}

	local effects: PlayerStatsService.EquipmentCombatEffects = {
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

	for _, slot in ipairs(data.Slots) do
		local def = EquipmentConfig.GetById(slot.EquipmentId)
		if not def or slot.Stacks <= 0 then
			continue
		end

		local stacks = slot.Stacks

		-- Direct percentage stat bonuses (HunterScope, RapidGear, VitalityGem, etc.)
		for statKey, perStackVal in pairs(def.Stats :: { [string]: number }) do
			local key = statKey :: PlayerStatsService.StatKey
			equipBonuses[key] = (equipBonuses[key] or 0) + perStackVal * stacks
		end

		local fx = def.Effects

		-- FireCore: burn DoT (+ FlameSynergy +30% burn damage)
		if fx.BurnDamagePerTick and fx.BurnDuration then
			local baseBurn = fx.BurnDamagePerTick + (fx.BurnStackDamageBonus or 0) * (stacks - 1)
			local finalBurn = baseBurn * (1 + burnSynergyMultBonus)
			effects.BurnEnabled = true
			effects.BurnDamagePerTick = math.max(effects.BurnDamagePerTick, finalBurn)
			effects.BurnDuration = math.max(effects.BurnDuration, fx.BurnDuration)
			effects.BurnTickInterval = fx.BurnTickInterval or 1.0
		end

		-- ThunderCoil: chain lightning (+ ThunderSynergy +1 chain target)
		if fx.ThunderTriggerChance and fx.ThunderBaseChains then
			local rawChance = fx.ThunderTriggerChance + (fx.ThunderStackChanceBonus or 0) * (stacks - 1)
			local maxChance = fx.ThunderMaxChance or 0.50
			effects.ThunderEnabled = true
			effects.ThunderChance = math.max(effects.ThunderChance, math.min(maxChance, rawChance))
			effects.ThunderMaxChains = math.max(effects.ThunderMaxChains, fx.ThunderBaseChains + thunderSynergyExtraChains)
			effects.ThunderChainRadius = fx.ThunderChainRadius or 18.0
			effects.ThunderDamageRatio = fx.ThunderDamageRatio or 0.65
		end

		-- FrostEmblem: slow debuff (speed floor enforced in EnemyStatusService)
		if fx.FrostSlowPercent and fx.FrostDuration then
			local slowPct = fx.FrostSlowPercent + (fx.FrostStackSlowBonus or 0) * (stacks - 1)
			effects.FrostEnabled = true
			effects.FrostSlowPercent = math.max(effects.FrostSlowPercent, slowPct)
			effects.FrostDuration = math.max(effects.FrostDuration, fx.FrostDuration)
		end

		-- SplitterLens: +1 projectile per stack, multiplicative 0.85^stacks single-shot damage
		if fx.ExtraProjectiles then
			effects.ExtraProjectiles += fx.ExtraProjectiles * stacks
		end
		if fx.ProjectileDamageMultiplier then
			effects.ProjectileDamageMultiplier *= (fx.ProjectileDamageMultiplier ^ stacks)
		end

		-- VoidPrism: +1 pierce per stack
		if fx.ExtraPierce then
			effects.ExtraPierce += fx.ExtraPierce * stacks
		end
	end

	effects.ProjectileDamageMultiplier = math.max(
		EquipmentConfig.Shop.MinDamageMultiplierFloor,
		effects.ProjectileDamageMultiplier
	)

	PlayerStatsService.SetEquipmentLayers(player, equipBonuses, effects, activeSynergies)
end

function EquipmentService.Init()
	if isInitialized then
		return
	end
	isInitialized = true

	for _, player in ipairs(Players:GetPlayers()) do
		ensureRunEquipment(player)
	end

	Players.PlayerAdded:Connect(function(player: Player)
		ensureRunEquipment(player)
	end)

	Players.PlayerRemoving:Connect(function(player: Player)
		playerEquipment[player] = nil
	end)

	print(`[EquipmentService] Initialized (maxSlots={EquipmentConfig.Shop.MaxEquipmentSlots}, pool={#EquipmentConfig.Pool} items, synergies={#SynergyConfig.List})`)
end

function EquipmentService.GetStackCount(player: Player, equipmentId: string): number
	local data = ensureRunEquipment(player)
	local idx = findSlotIndex(data.Slots, equipmentId)
	if not idx then
		return 0
	end
	return data.Slots[idx].Stacks
end

function EquipmentService.CanAddEquipment(player: Player, equipmentId: string): (boolean, string)
	local def = EquipmentConfig.GetById(equipmentId)
	if not def then
		return false, "无效的装备配置"
	end

	local data = ensureRunEquipment(player)
	local idx = findSlotIndex(data.Slots, equipmentId)
	if idx then
		if data.Slots[idx].Stacks >= def.MaxStack then
			return false, `已达最大叠加层数（{def.MaxStack}/{def.MaxStack}）`
		end
		return true, "OK"
	end

	if #data.Slots >= EquipmentConfig.Shop.MaxEquipmentSlots then
		return false, `装备栏已满（{#data.Slots}/{EquipmentConfig.Shop.MaxEquipmentSlots}）`
	end

	return true, "OK"
end

function EquipmentService.SetPlayerInCombatChecker(checker: ((Player) -> boolean)?)
	playerInCombatChecker = checker
end

function EquipmentService.AddEquipment(player: Player, equipmentId: string): (boolean, string)
	if playerInCombatChecker and not playerInCombatChecker(player) then
		return false, "仅在战斗中可获取局内装备"
	end

	local ok, reason = EquipmentService.CanAddEquipment(player, equipmentId)
	if not ok then
		return false, reason
	end

	local data = ensureRunEquipment(player)
	local idx = findSlotIndex(data.Slots, equipmentId)
	if idx then
		data.Slots[idx].Stacks += 1
	else
		table.insert(data.Slots, {
			EquipmentId = equipmentId,
			Stacks = 1,
		})
	end

	recalculatePlayerEquipment(player)

	local distinctSlots = #data.Slots
	for _, handler in ipairs(equipmentObtainedHandlers) do
		task.spawn(handler, player, equipmentId, distinctSlots)
	end

	return true, "OK"
end

function EquipmentService.RegisterEquipmentObtainedHandler(handler: EquipmentObtainedHandler)
	table.insert(equipmentObtainedHandlers, handler)
end

function EquipmentService.RegisterSynergyActivatedHandler(handler: SynergyActivatedHandler)
	table.insert(synergyActivatedHandlers, handler)
end

function EquipmentService.RemoveEquipment(player: Player, equipmentId: string, amount: number?): (boolean, string)
	local removeCount = math.max(1, math.floor(amount or 1))
	local data = ensureRunEquipment(player)
	local idx = findSlotIndex(data.Slots, equipmentId)
	if not idx then
		return false, "装备栏中不存在该装备"
	end

	local slot = data.Slots[idx]
	if slot.Stacks < removeCount then
		return false, "装备层数不足"
	end

	slot.Stacks -= removeCount
	if slot.Stacks <= 0 then
		table.remove(data.Slots, idx)
	end

	recalculatePlayerEquipment(player)
	return true, "OK"
end

function EquipmentService.GetSlotsDTO(player: Player): { EquipmentConfig.InventorySlotDTO }
	local data = ensureRunEquipment(player)
	local list: { EquipmentConfig.InventorySlotDTO } = {}
	for _, slot in ipairs(data.Slots) do
		table.insert(list, {
			EquipmentId = slot.EquipmentId,
			Stacks = slot.Stacks,
			SellPrice = EquipmentConfig.GetSellPrice(slot.EquipmentId),
		})
	end
	return list
end

function EquipmentService.GetSynergiesDTO(player: Player): { EquipmentConfig.SynergyStatusDTO }
	local data = ensureRunEquipment(player)
	local list: { EquipmentConfig.SynergyStatusDTO } = {}
	for _, syn in ipairs(SynergyConfig.List) do
		local currentCount = data.TagCounts[syn.Tag] or 0
		table.insert(list, {
			Id = syn.Id,
			Name = syn.Name,
			Tag = syn.Tag,
			CurrentCount = currentCount,
			RequiredCount = syn.RequiredCount,
			IsActive = data.ActiveSynergies[syn.Id] == true,
			Description = syn.Description,
			AccentColor = syn.AccentColor,
		})
	end
	return list
end

--[[
	Reserved Run-lifecycle reset hook: clears all run-scoped equipment & synergies for a new run.
]]
function EquipmentService.ResetRunEquipment(player: Player)
	playerEquipment[player] = createEmptyRunEquipment()
	recalculatePlayerEquipment(player)
end

return EquipmentService

--!strict
--[[
	CodexConfig.luau
	Declarative Codex metadata derived directly from ArenaGear's actual authoritative configs
	(WaveConfig for Monsters, EquipmentConfig for Equipments, SynergyConfig for Synergies).

	Guarantees:
	- Displays BASE monster parameters only (never temporary player buffs or wave scaling).
	- Automatically reflects all configured Equipments and Synergies without hardcoding duplicates.
	- Owns minimal C->S CodexAction remote contract while reusing S->C ProgressionEvents.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local SharedFolder = ReplicatedStorage:WaitForChild("Shared")
local RunSharedFolder = SharedFolder:WaitForChild("Run")
local WaveConfig = require(RunSharedFolder:WaitForChild("WaveConfig") :: ModuleScript)

local EquipmentSharedFolder = SharedFolder:WaitForChild("Equipment")
local EquipmentConfig = require(EquipmentSharedFolder:WaitForChild("EquipmentConfig") :: ModuleScript)
local SynergyConfig = require(EquipmentSharedFolder:WaitForChild("SynergyConfig") :: ModuleScript)

local AchievementSharedFolder = SharedFolder:WaitForChild("Achievement")
local AchievementConfig = require(AchievementSharedFolder:WaitForChild("AchievementConfig") :: ModuleScript)

export type MonsterTierLabel = "Normal" | "Elite" | "Boss"

export type MonsterCodexDefinition = {
	MonsterId: string,
	DisplayName: string,
	Tier: MonsterTierLabel,
	TierDisplay: string,
	BaseMaxHealth: number,
	BaseDamage: number,
	BaseMoveSpeed: number,
	Description: string,
	BadgeText: string,
	AccentColor: Color3,
}

export type MonsterCodexEntryDTO = {
	MonsterId: string,
	Discovered: boolean,
	KillCount: number,
	FirstDiscoveredAt: number,
}

export type EquipmentCodexEntryDTO = {
	EquipmentId: string,
	Discovered: boolean,
	ObtainCount: number,
	FirstDiscoveredAt: number,
}

export type SynergyCodexEntryDTO = {
	SynergyId: string,
	Discovered: boolean,
	ActivationCount: number,
	FirstDiscoveredAt: number,
}

export type CodexAchievementSyncPayload = {
	Type: "CodexAchievementSync",
	Gems: number,
	ProfileWritable: boolean,
	Achievements: { AchievementConfig.AchievementEntryDTO },
	Monsters: { MonsterCodexEntryDTO },
	Equipments: { EquipmentCodexEntryDTO },
	Synergies: { SynergyCodexEntryDTO },
}

-- Monster Codex derived strictly from real WaveConfig enemy definitions
local normalBase = WaveConfig.NormalEnemyBase
local eliteBase = WaveConfig.EliteProfile
local bossBase = WaveConfig.BossProfile

local MONSTER_LIST: { MonsterCodexDefinition } = {
	table.freeze({
		MonsterId = normalBase.Name, -- "ArenaSlime"
		DisplayName = "竞技场史莱姆",
		Tier = "Normal" :: MonsterTierLabel,
		TierDisplay = "普通怪物",
		BaseMaxHealth = normalBase.BaseMaxHealth,
		BaseDamage = normalBase.BaseDamage,
		BaseMoveSpeed = normalBase.BaseMoveSpeed,
		Description = "竞技场最常见的低多边形魔物，成群结队从四周向玩家逼近并发动近战撞击。",
		BadgeText = "普通",
		AccentColor = normalBase.BodyColor,
	}),
	table.freeze({
		MonsterId = eliteBase.Name, -- "ArenaEliteBrute"
		DisplayName = eliteBase.DisplayName,
		Tier = "Elite" :: MonsterTierLabel,
		TierDisplay = "精英怪物",
		BaseMaxHealth = eliteBase.BaseMaxHealth,
		BaseDamage = eliteBase.BaseDamage,
		BaseMoveSpeed = eliteBase.MoveSpeed,
		Description = "于关键波次登场的紫色光环强敌，拥有厚重生命值与更高近战伤害，击败掉落丰厚经验与金币。",
		BadgeText = "精英",
		AccentColor = eliteBase.BodyColor,
	}),
	table.freeze({
		MonsterId = bossBase.Name, -- "ArenaOverlordBoss"
		DisplayName = bossBase.DisplayName,
		Tier = "Boss" :: MonsterTierLabel,
		TierDisplay = "最终 Boss",
		BaseMaxHealth = bossBase.BaseMaxHealth,
		BaseDamage = bossBase.BaseDamage,
		BaseMoveSpeed = bossBase.MoveSpeed,
		Description = "第 10 波降临的竞技场统御者，头顶金色光环、体格庞大，击败它即可赢得本局最终胜利。",
		BadgeText = "BOSS",
		AccentColor = bossBase.BodyColor,
	}),
}

local MONSTER_BY_ID: { [string]: MonsterCodexDefinition } = {}
for _, def in ipairs(MONSTER_LIST) do
	MONSTER_BY_ID[def.MonsterId] = def
end

local CodexConfig = {
	Remotes = table.freeze({
		FolderName = "Remotes", -- Reuses ReplicatedStorage.Remotes
		CodexEventsRemoteName = "ProgressionEvents", -- Reuses existing S->C ProgressionEvents
		CodexActionRemoteName = "CodexAction", -- Minimal C->S remote for RequestSync & ClaimAchievement
	}),

	Security = table.freeze({
		ActionCooldownSeconds = 0.5,
		ToastCooldownSeconds = 1.6, -- Prevents achievement toast spam
	}),

	Monsters = table.freeze(MONSTER_LIST),
	MonsterById = table.freeze(MONSTER_BY_ID),
}

function CodexConfig.GetMonsterById(monsterId: string): MonsterCodexDefinition?
	if typeof(monsterId) ~= "string" then
		return nil
	end
	return MONSTER_BY_ID[monsterId]
end

function CodexConfig.IsValidMonsterId(monsterId: string): boolean
	return typeof(monsterId) == "string" and MONSTER_BY_ID[monsterId] ~= nil
end

function CodexConfig.ResolveMonsterIdFromModel(model: Model): string?
	local typeAttr = model:GetAttribute("EnemyType")
	if typeof(typeAttr) == "string" and MONSTER_BY_ID[typeAttr] then
		return typeAttr
	end
	local tierAttr = model:GetAttribute("EnemyTier")
	if tierAttr == "Boss" then
		return bossBase.Name
	elseif tierAttr == "Elite" then
		return eliteBase.Name
	elseif tierAttr == "Normal" then
		return normalBase.Name
	end
	return nil
end

function CodexConfig.IsValidEquipmentId(equipmentId: string): boolean
	return typeof(equipmentId) == "string" and EquipmentConfig.GetById(equipmentId) ~= nil
end

function CodexConfig.IsValidSynergyId(synergyId: string): boolean
	return typeof(synergyId) == "string" and SynergyConfig.ById[synergyId] ~= nil
end

--[[
	Returns all Equipment definitions from EquipmentConfig that contribute to a given Synergy tag.
]]
function CodexConfig.GetEquipmentsForSynergy(synergyId: string): { EquipmentConfig.EquipmentDefinition }
	local syn = SynergyConfig.ById[synergyId]
	local list: { EquipmentConfig.EquipmentDefinition } = {}
	if not syn then
		return list
	end
	for _, eq in ipairs(EquipmentConfig.Pool) do
		if table.find(eq.Tags, syn.Tag) ~= nil then
			table.insert(list, eq)
		end
	end
	return list
end

--[[
	Returns all Synergy definitions associated with an Equipment's tags.
]]
function CodexConfig.GetSynergiesForEquipment(equipmentId: string): { SynergyConfig.SynergyDefinition }
	local eq = EquipmentConfig.GetById(equipmentId)
	local list: { SynergyConfig.SynergyDefinition } = {}
	if not eq then
		return list
	end
	for _, syn in ipairs(SynergyConfig.List) do
		if table.find(eq.Tags, syn.Tag) ~= nil then
			table.insert(list, syn)
		end
	end
	return list
end

return table.freeze(CodexConfig)

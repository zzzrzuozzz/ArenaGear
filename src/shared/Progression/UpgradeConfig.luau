--!strict
--[[
	UpgradeConfig.luau
	Declarative weighted upgrade pool for ArenaGear Stage 4 level-up 3-choice progression.
	Includes extensible fields for future Rare/Epic upgrades and Weapon/Gear-specific upgrades.
]]

local ProgressionSharedFolder = script.Parent :: Folder
local ProgressionConfig = require(ProgressionSharedFolder:WaitForChild("ProgressionConfig") :: ModuleScript)

export type UpgradeRarity = "Common" | "Rare" | "Epic"
export type UpgradeCategory = "Universal" | "GearSpecific"

export type UpgradeDefinition = {
	Id: string,
	Name: string,
	EffectText: string,
	Description: string,
	IconText: string,
	StatKey: ProgressionConfig.StatKey,
	BonusDelta: number,
	Weight: number,
	Rarity: UpgradeRarity,
	Category: UpgradeCategory,
	RequiredWeaponId: string?, -- Reserved for future gear-specific upgrades
	AccentColor: Color3,
}

local UPGRADES: { UpgradeDefinition } = {
	table.freeze({
		Id = "DamageUp",
		Name = "能量增幅",
		EffectText = "攻击力 +15%",
		Description = "提升所有武器造成的基础伤害",
		IconText = "ATK",
		StatKey = "DamageBonus",
		BonusDelta = 0.15,
		Weight = 100,
		Rarity = "Common",
		Category = "Universal",
		RequiredWeaponId = nil,
		AccentColor = Color3.fromRGB(242, 92, 84),
	}),
	table.freeze({
		Id = "AttackSpeedUp",
		Name = "迅捷充能",
		EffectText = "攻击速度 +10%",
		Description = "缩短自动攻击冷却间隔",
		IconText = "SPD",
		StatKey = "AttackSpeedBonus",
		BonusDelta = 0.10,
		Weight = 100,
		Rarity = "Common",
		Category = "Universal",
		RequiredWeaponId = nil,
		AccentColor = Color3.fromRGB(255, 168, 56),
	}),
	table.freeze({
		Id = "CritChanceUp",
		Name = "精准瞄准",
		EffectText = "暴击率 +5%",
		Description = "提高攻击触发暴击的概率",
		IconText = "CRT",
		StatKey = "CritChanceBonus",
		BonusDelta = 0.05,
		Weight = 90,
		Rarity = "Common",
		Category = "Universal",
		RequiredWeaponId = nil,
		AccentColor = Color3.fromRGB(250, 214, 67),
	}),
	table.freeze({
		Id = "CritDamageUp",
		Name = "致命过载",
		EffectText = "暴击伤害 +25%",
		Description = "显著增强暴击命中时的爆发伤害",
		IconText = "CDMG",
		StatKey = "CritDamageBonus",
		BonusDelta = 0.25,
		Weight = 85,
		Rarity = "Common",
		Category = "Universal",
		RequiredWeaponId = nil,
		AccentColor = Color3.fromRGB(214, 108, 255),
	}),
	table.freeze({
		Id = "RangeUp",
		Name = "远距感应",
		EffectText = "攻击范围 +10%",
		Description = "扩大自动索敌与武器射程",
		IconText = "RNG",
		StatKey = "RangeBonus",
		BonusDelta = 0.10,
		Weight = 90,
		Rarity = "Common",
		Category = "Universal",
		RequiredWeaponId = nil,
		AccentColor = Color3.fromRGB(64, 214, 255),
	}),
	table.freeze({
		Id = "ProjectileSpeedUp",
		Name = "光速推进",
		EffectText = "飞弹速度 +15%",
		Description = "加快能量飞弹飞行与命中速度",
		IconText = "VEL",
		StatKey = "ProjectileSpeedBonus",
		BonusDelta = 0.15,
		Weight = 85,
		Rarity = "Common",
		Category = "Universal",
		RequiredWeaponId = nil,
		AccentColor = Color3.fromRGB(92, 168, 255),
	}),
	table.freeze({
		Id = "MaxHealthUp",
		Name = "生命护佑",
		EffectText = "最大生命值 +20%",
		Description = "提升生命上限并回复对应血量",
		IconText = "HP",
		StatKey = "MaxHealthBonus",
		BonusDelta = 0.20,
		Weight = 95,
		Rarity = "Common",
		Category = "Universal",
		RequiredWeaponId = nil,
		AccentColor = Color3.fromRGB(82, 218, 122),
	}),
	table.freeze({
		Id = "MoveSpeedUp",
		Name = "风行步履",
		EffectText = "移动速度 +10%",
		Description = "提升角色在竞技场中的走位速度",
		IconText = "MOV",
		StatKey = "MoveSpeedBonus",
		BonusDelta = 0.10,
		Weight = 95,
		Rarity = "Common",
		Category = "Universal",
		RequiredWeaponId = nil,
		AccentColor = Color3.fromRGB(72, 232, 206),
	}),
}

local byId: { [string]: UpgradeDefinition } = {}
for _, def in ipairs(UPGRADES) do
	byId[def.Id] = def
end

local UpgradeConfig = {
	Pool = table.freeze(UPGRADES),
	ById = table.freeze(byId),
}

function UpgradeConfig.GetById(upgradeId: string): UpgradeDefinition?
	return byId[upgradeId]
end

return table.freeze(UpgradeConfig)

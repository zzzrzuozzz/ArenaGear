--!strict
--[[
	SynergyConfig.luau
	Declarative build synergy (流派组合) definitions for ArenaGear Stage 5.
	Evaluated strictly on the server whenever a player's run equipment changes.
]]

local EquipmentSharedFolder = script.Parent :: Folder
local EquipmentConfig = require(EquipmentSharedFolder:WaitForChild("EquipmentConfig") :: ModuleScript)

export type BuildTag = EquipmentConfig.BuildTag

export type SynergyBonusSpec = {
	BurnDamageMultiplierBonus: number?, -- e.g. +0.30 (+30% burn damage)
	ThunderExtraChains: number?, -- e.g. +1 extra chain lightning target
}

export type SynergyDefinition = {
	Id: string,
	Name: string,
	Tag: BuildTag,
	RequiredCount: number,
	Description: string,
	AccentColor: Color3,
	Bonus: SynergyBonusSpec,
}

local SYNERGIES: { SynergyDefinition } = {
	table.freeze({
		Id = "FlameSynergy",
		Name = "烈焰流",
		Tag = "Fire" :: BuildTag,
		RequiredCount = 2,
		Description = "拥有至少 2 件烈焰装备：燃烧伤害 +30%",
		AccentColor = Color3.fromRGB(255, 116, 48),
		Bonus = table.freeze({
			BurnDamageMultiplierBonus = 0.30,
		}),
	}),
	table.freeze({
		Id = "ThunderSynergy",
		Name = "雷电流",
		Tag = "Thunder" :: BuildTag,
		RequiredCount = 2,
		Description = "拥有至少 2 件雷电装备：连锁闪电目标 +1",
		AccentColor = Color3.fromRGB(72, 212, 255),
		Bonus = table.freeze({
			ThunderExtraChains = 1,
		}),
	}),
}

local byId: { [string]: SynergyDefinition } = {}
for _, def in ipairs(SYNERGIES) do
	byId[def.Id] = def
end

local SynergyConfig = {
	List = table.freeze(SYNERGIES),
	ById = table.freeze(byId),
}

return table.freeze(SynergyConfig)

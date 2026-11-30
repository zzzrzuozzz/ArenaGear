--!strict
--[[
	CharacterConfig.luau
	Centralized character definitions, stat multipliers, unlock prices, and shared
	character-selection payload contracts for ArenaGear (Stage 7.3).

	Note: All stat multipliers are applied strictly server-side through PlayerStatsService's
	isolated CharacterMultipliers layer (never mutates global WeaponConfig).
]]

export type CharacterStatMultipliers = {
	MaxHealth: number,
	Damage: number,
	AttackSpeed: number,
	Range: number,
	MoveSpeed: number,
	CritDamage: number,
	ProjectileSpeed: number,
}

export type CharacterDefinition = {
	CharacterId: string,
	DisplayName: string,
	Role: string,
	Rarity: string,
	Description: string,
	UnlockCost: number,
	IsDefault: boolean,
	AccentColor: Color3,
	BadgeText: string,
	BaseStatMultipliers: CharacterStatMultipliers,
}

export type CharacterSyncPayload = {
	Type: "CharacterSync",
	Gems: number,
	UnlockedCharacters: { string },
	SelectedCharacter: string,
	CanSwitchNow: boolean, -- False while RunStatus == "Active"
	ProfileWritable: boolean, -- False in ReadOnly fallback mode
}

export type CharacterFeedbackPayload = {
	Type: "CharacterFeedback",
	Success: boolean,
	Action: "Purchase" | "Select" | "Sync",
	CharacterId: string?,
	Message: string,
}

local CHARACTER_LIST: { CharacterDefinition } = {
	table.freeze({
		CharacterId = "DefaultHero",
		DisplayName = "均衡冒险者",
		Role = "全能均衡",
		Rarity = "初始",
		Description = "各项能力均衡稳定的标准战士，适合熟悉竞技场节奏与流派构筑。",
		UnlockCost = 0,
		IsDefault = true,
		AccentColor = Color3.fromRGB(82, 168, 255),
		BadgeText = "平衡",
		BaseStatMultipliers = table.freeze({
			MaxHealth = 1.00,
			Damage = 1.00,
			AttackSpeed = 1.00,
			Range = 1.00,
			MoveSpeed = 1.00,
			CritDamage = 1.00,
			ProjectileSpeed = 1.00,
		}),
	}),
	table.freeze({
		CharacterId = "IronGuard",
		DisplayName = "铁卫",
		Role = "重装承伤",
		Rarity = "稀有",
		Description = "身披圣盾重甲的守卫，以略微降低移速换取显著更高的最大生命值。",
		UnlockCost = 150,
		IsDefault = false,
		AccentColor = Color3.fromRGB(246, 196, 78),
		BadgeText = "坦克",
		BaseStatMultipliers = table.freeze({
			MaxHealth = 1.30,
			Damage = 1.00,
			AttackSpeed = 1.00,
			Range = 1.00,
			MoveSpeed = 0.95,
			CritDamage = 1.00,
			ProjectileSpeed = 1.00,
		}),
	}),
	table.freeze({
		CharacterId = "Ranger",
		DisplayName = "游侠",
		Role = "远程速射",
		Rarity = "稀有",
		Description = "敏捷精准的林间猎手，拥有更快的攻击速度与更远的索敌射程。",
		UnlockCost = 200,
		IsDefault = false,
		AccentColor = Color3.fromRGB(92, 214, 126),
		BadgeText = "射手",
		BaseStatMultipliers = table.freeze({
			MaxHealth = 1.00,
			Damage = 1.00,
			AttackSpeed = 1.10,
			Range = 1.20,
			MoveSpeed = 1.00,
			CritDamage = 1.00,
			ProjectileSpeed = 1.00,
		}),
	}),
	table.freeze({
		CharacterId = "Elementalist",
		DisplayName = "元素师",
		Role = "暴击爆发",
		Rarity = "史诗",
		Description = "掌控星辰奥术的法师，强化暴击伤害倍率并大幅提升飞弹飞行速度。",
		UnlockCost = 250,
		IsDefault = false,
		AccentColor = Color3.fromRGB(186, 122, 255),
		BadgeText = "法师",
		BaseStatMultipliers = table.freeze({
			MaxHealth = 1.00,
			Damage = 1.00,
			AttackSpeed = 1.00,
			Range = 1.00,
			MoveSpeed = 1.00,
			CritDamage = 1.25,
			ProjectileSpeed = 1.15,
		}),
	}),
}

local BY_ID: { [string]: CharacterDefinition } = {}
for _, def in ipairs(CHARACTER_LIST) do
	BY_ID[def.CharacterId] = def
end

local CharacterConfig = {
	DefaultCharacterId = "DefaultHero",

	Remotes = table.freeze({
		FolderName = "Remotes", -- Reuses ReplicatedStorage.Remotes
		CharacterEventsRemoteName = "ProgressionEvents", -- Reuses existing S->C ProgressionEvents
		CharacterActionRemoteName = "CharacterAction", -- Minimal C->S remote for Purchase/Select/Sync
	}),

	Security = table.freeze({
		ActionCooldownSeconds = 0.5,
	}),

	List = table.freeze(CHARACTER_LIST),
	ById = table.freeze(BY_ID),
}

function CharacterConfig.GetById(characterId: string): CharacterDefinition?
	if typeof(characterId) ~= "string" then
		return nil
	end
	return BY_ID[characterId]
end

function CharacterConfig.IsValidCharacterId(characterId: string): boolean
	return typeof(characterId) == "string" and BY_ID[characterId] ~= nil
end

function CharacterConfig.GetDefaultMultipliers(): CharacterStatMultipliers
	local def = BY_ID[CharacterConfig.DefaultCharacterId]
	return {
		MaxHealth = def.BaseStatMultipliers.MaxHealth,
		Damage = def.BaseStatMultipliers.Damage,
		AttackSpeed = def.BaseStatMultipliers.AttackSpeed,
		Range = def.BaseStatMultipliers.Range,
		MoveSpeed = def.BaseStatMultipliers.MoveSpeed,
		CritDamage = def.BaseStatMultipliers.CritDamage,
		ProjectileSpeed = def.BaseStatMultipliers.ProjectileSpeed,
	}
end

return table.freeze(CharacterConfig)

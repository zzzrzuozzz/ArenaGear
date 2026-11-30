--!strict
--[[
	WeaponUnlockConfig.luau
	Centralized meta-progression unlock prices, display metadata, and shared network payloads
	for ArenaGear Stage 7.4 Weapon Unlock & Starting Weapon Selection System.

	Design Separation:
	- Permanent UnlockCost & UI presentation metadata live ONLY here (never mixed into combat stats).
	- Combat parameters live strictly in WeaponConfig (read server-side by CombatService / WeaponService).
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local SharedFolder = ReplicatedStorage:WaitForChild("Shared")
local CombatSharedFolder = SharedFolder:WaitForChild("Combat")
local WeaponConfig = require(CombatSharedFolder:WaitForChild("WeaponConfig") :: ModuleScript)

export type WeaponUnlockDefinition = {
	WeaponId: string,
	DisplayName: string,
	Role: string,
	Rarity: string,
	AttackTypeLabel: string,
	Description: string,
	SpecialSummary: string,
	UnlockCost: number,
	IsDefault: boolean,
	AccentColor: Color3,
	BadgeText: string,
	WeaponTags: { string },
}

export type WeaponSyncPayload = {
	Type: "WeaponSync",
	Gems: number,
	UnlockedWeapons: { string },
	SelectedWeapon: string,
	CanSwitchNow: boolean, -- False while RunStatus == "Active"
	ProfileWritable: boolean, -- False in ReadOnly fallback mode
}

export type WeaponFeedbackPayload = {
	Type: "WeaponFeedback",
	Success: boolean,
	Action: "Purchase" | "Select" | "Sync",
	WeaponId: string?,
	Message: string,
}

local WEAPON_UNLOCK_LIST: { WeaponUnlockDefinition } = {
	table.freeze({
		WeaponId = "EnergyProjectile",
		DisplayName = "能量法杖",
		Role = "均衡直伤",
		Rarity = "初始",
		AttackTypeLabel = "能量飞弹",
		Description = "发射高稳定性的能量飞弹，拥有均衡射程与扎实的基础单体伤害。",
		SpecialSummary = "稳定追踪 · 最高基础单体直伤",
		UnlockCost = 0,
		IsDefault = true,
		AccentColor = Color3.fromRGB(82, 224, 255),
		BadgeText = "能量",
		WeaponTags = table.freeze({ "Energy", "Balanced" }),
	}),
	table.freeze({
		WeaponId = "FlameWand",
		DisplayName = "烈焰法杖",
		Role = "持续燃烧",
		Rarity = "稀有",
		AttackTypeLabel = "火焰投射物",
		Description = "投射炽热火球命中敌人后引燃目标，持续造成火焰灼烧伤害。",
		SpecialSummary = "命中燃烧（3伤/秒 × 3秒）· 兼容烈焰核心",
		UnlockCost = 200,
		IsDefault = false,
		AccentColor = Color3.fromRGB(255, 134, 62),
		BadgeText = "烈焰",
		WeaponTags = table.freeze({ "Flame", "Magic" }),
	}),
	table.freeze({
		WeaponId = "ThunderBow",
		DisplayName = "雷霆弓",
		Role = "高速连锁",
		Rarity = "史诗",
		AttackTypeLabel = "雷电箭矢",
		Description = "高速远距雷电箭，命中后有概率释放连锁闪电弹射打击附近敌群。",
		SpecialSummary = "45% 连锁 2 目标（55%伤）· 兼容雷霆线圈",
		UnlockCost = 250,
		IsDefault = false,
		AccentColor = Color3.fromRGB(96, 178, 255),
		BadgeText = "雷电",
		WeaponTags = table.freeze({ "Thunder", "Ranged" }),
	}),
	table.freeze({
		WeaponId = "FrostOrb",
		DisplayName = "寒霜法球",
		Role = "减速控场",
		Rarity = "史诗",
		AttackTypeLabel = "冰霜法球",
		Description = "释放凝聚寒气的冰霜法球，命中后显著降低敌人移速以强化走位容错。",
		SpecialSummary = "命中减速 28%（2.5秒）· 兼容寒冰徽章",
		UnlockCost = 250,
		IsDefault = false,
		AccentColor = Color3.fromRGB(142, 232, 255),
		BadgeText = "寒冰",
		WeaponTags = table.freeze({ "Frost", "Control" }),
	}),
}

local BY_ID: { [string]: WeaponUnlockDefinition } = {}
for _, def in ipairs(WEAPON_UNLOCK_LIST) do
	BY_ID[def.WeaponId] = def
end

local WeaponUnlockConfig = {
	DefaultWeaponId = WeaponConfig.DefaultWeaponId,

	Remotes = table.freeze({
		FolderName = "Remotes", -- Reuses ReplicatedStorage.Remotes
		WeaponEventsRemoteName = "ProgressionEvents", -- Reuses existing S->C ProgressionEvents
		WeaponActionRemoteName = "WeaponAction", -- Minimal C->S remote for Purchase/Select/Sync
	}),

	Security = table.freeze({
		ActionCooldownSeconds = 0.5,
	}),

	List = table.freeze(WEAPON_UNLOCK_LIST),
	ById = table.freeze(BY_ID),
}

function WeaponUnlockConfig.GetById(weaponId: string): WeaponUnlockDefinition?
	if typeof(weaponId) ~= "string" then
		return nil
	end
	return BY_ID[weaponId]
end

function WeaponUnlockConfig.IsValidWeaponId(weaponId: string): boolean
	return typeof(weaponId) == "string" and BY_ID[weaponId] ~= nil and WeaponConfig.GetWeapon(weaponId) ~= nil
end

return table.freeze(WeaponUnlockConfig)

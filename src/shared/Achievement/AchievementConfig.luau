--!strict
--[[
	AchievementConfig.luau
	Centralized permanent achievement definitions, categories, server-side metrics,
	Gems rewards, and shared network DTO contracts for ArenaGear Stage 7.5.

	Security Rule:
	- Every achievement uses a stable English ID (never Chinese text as save keys).
	- RewardGems is read STRICTLY on the server; clients can never submit unlock or reward amounts.
]]

export type AchievementCategory = "Combat" | "Survival" | "Growth" | "Collection"

export type AchievementMetricKey =
	"TotalKills"
	| "TotalEliteKills"
	| "TotalBossKills"
	| "TotalRuns"
	| "TotalWins"
	| "BestSurvivalTime"
	| "BestRunLevel"
	| "UnlockedEquipmentCount"
	| "UnlockedWeaponCount"
	| "UnlockedCharacterCount"
	| "MaxRunEquipmentSlots"
	| "SynergyFlameActivated"
	| "SynergyThunderActivated"

export type AchievementClaimSaveStatus = "Idle" | "Pending" | "Saved" | "Failed" | "ReadOnly"

export type AchievementDefinition = {
	Id: string,
	DisplayName: string,
	Category: AchievementCategory,
	Description: string,
	Metric: AchievementMetricKey,
	TargetValue: number,
	RewardGems: number,
	TierLabel: string,
	AccentColor: Color3,
}

export type AchievementEntryDTO = {
	Id: string,
	Progress: number,
	Target: number,
	Unlocked: boolean,
	UnlockedAt: number,
	RewardClaimed: boolean,
	ClaimStatus: AchievementClaimSaveStatus,
}

export type AchievementUnlockedToastPayload = {
	Type: "AchievementUnlocked",
	AchievementId: string,
	DisplayName: string,
	RewardGems: number,
}

export type AchievementClaimStatusPayload = {
	Type: "AchievementClaimStatus",
	AchievementId: string,
	Status: AchievementClaimSaveStatus,
	RewardGems: number,
	GemsBalance: number,
	Message: string,
}

local CATEGORY_LABELS: { [AchievementCategory]: string } = table.freeze({
	Combat = "战斗成就",
	Survival = "生存成就",
	Growth = "成长成就",
	Collection = "收集成就",
})

local ACHIEVEMENTS: { AchievementDefinition } = {
	-- Combat Achievements (6)
	table.freeze({
		Id = "FirstHunt",
		DisplayName = "初次狩猎",
		Category = "Combat" :: AchievementCategory,
		Description = "累计击杀 1 个敌人",
		Metric = "TotalKills" :: AchievementMetricKey,
		TargetValue = 1,
		RewardGems = 5,
		TierLabel = "普通",
		AccentColor = Color3.fromRGB(255, 134, 114),
	}),
	table.freeze({
		Id = "SkilledHunter",
		DisplayName = "熟练猎手",
		Category = "Combat" :: AchievementCategory,
		Description = "累计击杀 100 个敌人",
		Metric = "TotalKills" :: AchievementMetricKey,
		TargetValue = 100,
		RewardGems = 15,
		TierLabel = "中级",
		AccentColor = Color3.fromRGB(255, 134, 114),
	}),
	table.freeze({
		Id = "Slayer500",
		DisplayName = "百人斩",
		Category = "Combat" :: AchievementCategory,
		Description = "累计击杀 500 个敌人",
		Metric = "TotalKills" :: AchievementMetricKey,
		TargetValue = 500,
		RewardGems = 30,
		TierLabel = "高级",
		AccentColor = Color3.fromRGB(255, 118, 92),
	}),
	table.freeze({
		Id = "Slayer1000",
		DisplayName = "千人斩",
		Category = "Combat" :: AchievementCategory,
		Description = "累计击杀 1000 个敌人",
		Metric = "TotalKills" :: AchievementMetricKey,
		TargetValue = 1000,
		RewardGems = 50,
		TierLabel = "高级",
		AccentColor = Color3.fromRGB(255, 96, 86),
	}),
	table.freeze({
		Id = "EliteHunter",
		DisplayName = "精英猎手",
		Category = "Combat" :: AchievementCategory,
		Description = "累计击杀 25 个精英",
		Metric = "TotalEliteKills" :: AchievementMetricKey,
		TargetValue = 25,
		RewardGems = 25,
		TierLabel = "中级",
		AccentColor = Color3.fromRGB(196, 120, 255),
	}),
	table.freeze({
		Id = "BossSlayer",
		DisplayName = "巨兽终结者",
		Category = "Combat" :: AchievementCategory,
		Description = "累计击杀 10 个 Boss",
		Metric = "TotalBossKills" :: AchievementMetricKey,
		TargetValue = 10,
		RewardGems = 50,
		TierLabel = "高级",
		AccentColor = Color3.fromRGB(255, 196, 72),
	}),

	-- Survival Achievements (5)
	table.freeze({
		Id = "FirstChallenge",
		DisplayName = "初次挑战",
		Category = "Survival" :: AchievementCategory,
		Description = "完成 1 局游戏",
		Metric = "TotalRuns" :: AchievementMetricKey,
		TargetValue = 1,
		RewardGems = 5,
		TierLabel = "普通",
		AccentColor = Color3.fromRGB(108, 220, 255),
	}),
	table.freeze({
		Id = "Persistent",
		DisplayName = "坚持不懈",
		Category = "Survival" :: AchievementCategory,
		Description = "完成 10 局游戏",
		Metric = "TotalRuns" :: AchievementMetricKey,
		TargetValue = 10,
		RewardGems = 20,
		TierLabel = "中级",
		AccentColor = Color3.fromRGB(108, 220, 255),
	}),
	table.freeze({
		Id = "BattleHardened",
		DisplayName = "久经沙场",
		Category = "Survival" :: AchievementCategory,
		Description = "完成 50 局游戏",
		Metric = "TotalRuns" :: AchievementMetricKey,
		TargetValue = 50,
		RewardGems = 45,
		TierLabel = "高级",
		AccentColor = Color3.fromRGB(82, 198, 255),
	}),
	table.freeze({
		Id = "FinalSurvivor",
		DisplayName = "最终幸存者",
		Category = "Survival" :: AchievementCategory,
		Description = "成功通关第 10 波（击败最终 Boss）",
		Metric = "TotalWins" :: AchievementMetricKey,
		TargetValue = 1,
		RewardGems = 40,
		TierLabel = "高级",
		AccentColor = Color3.fromRGB(255, 222, 92),
	}),
	table.freeze({
		Id = "FearlessSurvivor",
		DisplayName = "无畏挑战",
		Category = "Survival" :: AchievementCategory,
		Description = "单局存活达到 300 秒",
		Metric = "BestSurvivalTime" :: AchievementMetricKey,
		TargetValue = 300,
		RewardGems = 20,
		TierLabel = "中级",
		AccentColor = Color3.fromRGB(118, 240, 178),
	}),

	-- Growth Achievements (5)
	table.freeze({
		Id = "FirstLevelMilestone",
		DisplayName = "初次升级",
		Category = "Growth" :: AchievementCategory,
		Description = "单局达到 5 级",
		Metric = "BestRunLevel" :: AchievementMetricKey,
		TargetValue = 5,
		RewardGems = 10,
		TierLabel = "普通",
		AccentColor = Color3.fromRGB(124, 242, 162),
	}),
	table.freeze({
		Id = "RapidGrowth",
		DisplayName = "高速成长",
		Category = "Growth" :: AchievementCategory,
		Description = "单局达到 10 级",
		Metric = "BestRunLevel" :: AchievementMetricKey,
		TargetValue = 10,
		RewardGems = 25,
		TierLabel = "中级",
		AccentColor = Color3.fromRGB(102, 236, 148),
	}),
	table.freeze({
		Id = "EquipmentCollector",
		DisplayName = "装备收藏家",
		Category = "Growth" :: AchievementCategory,
		Description = "在装备图鉴中永久发现 4 件不同装备",
		Metric = "UnlockedEquipmentCount" :: AchievementMetricKey,
		TargetValue = 4,
		RewardGems = 50,
		TierLabel = "收藏",
		AccentColor = Color3.fromRGB(255, 188, 76),
	}),
	table.freeze({
		Id = "WeaponCollector",
		DisplayName = "武器收藏家",
		Category = "Growth" :: AchievementCategory,
		Description = "永久解锁全部 4 把武器",
		Metric = "UnlockedWeaponCount" :: AchievementMetricKey,
		TargetValue = 4,
		RewardGems = 80,
		TierLabel = "收藏",
		AccentColor = Color3.fromRGB(112, 212, 255),
	}),
	table.freeze({
		Id = "CharacterCollector",
		DisplayName = "角色收藏家",
		Category = "Growth" :: AchievementCategory,
		Description = "永久解锁全部 4 个角色",
		Metric = "UnlockedCharacterCount" :: AchievementMetricKey,
		TargetValue = 4,
		RewardGems = 80,
		TierLabel = "收藏",
		AccentColor = Color3.fromRGB(194, 134, 255),
	}),

	-- Collection / Build Achievements (4)
	table.freeze({
		Id = "FirstBuild",
		DisplayName = "初次构筑",
		Category = "Collection" :: AchievementCategory,
		Description = "单局获得 1 件装备",
		Metric = "MaxRunEquipmentSlots" :: AchievementMetricKey,
		TargetValue = 1,
		RewardGems = 5,
		TierLabel = "普通",
		AccentColor = Color3.fromRGB(255, 206, 92),
	}),
	table.freeze({
		Id = "FullBuild",
		DisplayName = "完整构筑",
		Category = "Collection" :: AchievementCategory,
		Description = "单局装备栏达到 6 件",
		Metric = "MaxRunEquipmentSlots" :: AchievementMetricKey,
		TargetValue = 6,
		RewardGems = 30,
		TierLabel = "高级",
		AccentColor = Color3.fromRGB(255, 178, 66),
	}),
	table.freeze({
		Id = "FlameMaster",
		DisplayName = "烈焰掌控者",
		Category = "Collection" :: AchievementCategory,
		Description = "单局激活烈焰流派",
		Metric = "SynergyFlameActivated" :: AchievementMetricKey,
		TargetValue = 1,
		RewardGems = 20,
		TierLabel = "中级",
		AccentColor = Color3.fromRGB(255, 118, 52),
	}),
	table.freeze({
		Id = "ThunderMaster",
		DisplayName = "雷霆掌控者",
		Category = "Collection" :: AchievementCategory,
		Description = "单局激活雷电流派",
		Metric = "SynergyThunderActivated" :: AchievementMetricKey,
		TargetValue = 1,
		RewardGems = 20,
		TierLabel = "中级",
		AccentColor = Color3.fromRGB(82, 208, 255),
	}),
}

local BY_ID: { [string]: AchievementDefinition } = {}
for _, def in ipairs(ACHIEVEMENTS) do
	BY_ID[def.Id] = def
end

local AchievementConfig = {
	CategoryLabels = CATEGORY_LABELS,
	List = table.freeze(ACHIEVEMENTS),
	ById = table.freeze(BY_ID),
}

function AchievementConfig.GetById(achievementId: string): AchievementDefinition?
	if typeof(achievementId) ~= "string" then
		return nil
	end
	return BY_ID[achievementId]
end

function AchievementConfig.IsValidId(achievementId: string): boolean
	return typeof(achievementId) == "string" and BY_ID[achievementId] ~= nil
end

return table.freeze(AchievementConfig)

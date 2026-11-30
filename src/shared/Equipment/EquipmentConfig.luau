--!strict
--[[
	EquipmentConfig.luau
	Centralized run-scoped equipment definitions, shop rules, and remote contracts
	for ArenaGear Stage 5 (Equipment Shop & Build Synergies MVP).
]]

export type EquipmentRarity = "Common" | "Uncommon" | "Rare"

export type BuildTag = "Fire" | "Thunder" | "Frost" | "Projectile" | "Hunter" | "Speed" | "Survival" | "Void"

export type EquipmentStatBonuses = {
	DamageBonus: number?,
	AttackSpeedBonus: number?,
	CritChanceBonus: number?,
	CritDamageBonus: number?,
	RangeBonus: number?,
	ProjectileSpeedBonus: number?,
	MaxHealthBonus: number?,
	MoveSpeedBonus: number?,
}

export type EquipmentEffectParams = {
	-- FireCore: burn DoT
	BurnDamagePerTick: number?,
	BurnStackDamageBonus: number?,
	BurnDuration: number?,
	BurnTickInterval: number?,
	-- ThunderCoil: chain lightning
	ThunderTriggerChance: number?,
	ThunderStackChanceBonus: number?,
	ThunderMaxChance: number?,
	ThunderBaseChains: number?,
	ThunderChainRadius: number?,
	ThunderDamageRatio: number?,
	-- FrostEmblem: slow debuff
	FrostSlowPercent: number?,
	FrostStackSlowBonus: number?,
	FrostDuration: number?,
	-- SplitterLens: extra projectiles with per-shot damage multiplier
	ExtraProjectiles: number?,
	ProjectileDamageMultiplier: number?,
	-- VoidPrism: extra enemy pierces
	ExtraPierce: number?,
}

export type EquipmentDefinition = {
	Id: string,
	Name: string,
	Description: string,
	EffectText: string,
	Icon: string, -- Short badge glyph (also supports future rbxassetid:// icon image)
	IconAssetId: string, -- Optional future Roblox decal/image asset ID
	Rarity: EquipmentRarity,
	Price: number, -- Strictly within 10–30 Coins
	SellRefundRatio: number,
	Tags: { BuildTag },
	Stats: EquipmentStatBonuses,
	Effects: EquipmentEffectParams,
	MaxStack: number,
	Weight: number,
	AccentColor: Color3,
}

export type ShopOfferingDTO = {
	OfferSlotId: number,
	EquipmentId: string,
	Price: number,
	Purchased: boolean,
}

export type InventorySlotDTO = {
	EquipmentId: string,
	Stacks: number,
	SellPrice: number,
}

export type SynergyStatusDTO = {
	Id: string,
	Name: string,
	Tag: BuildTag,
	CurrentCount: number,
	RequiredCount: number,
	IsActive: boolean,
	Description: string,
	AccentColor: Color3,
}

export type ShopStatePayload = {
	Type: "ShopState",
	IsOpen: boolean,
	SessionId: number,
	RunCoins: number,
	RefreshCost: number,
	MaxSlots: number,
	Offerings: { ShopOfferingDTO },
	Slots: { InventorySlotDTO },
	Synergies: { SynergyStatusDTO },
}

export type ShopFeedbackPayload = {
	Type: "ShopFeedback",
	Success: boolean,
	Action: string,
	Message: string,
	EquipmentId: string?,
}

export type ShopRemotePayload = ShopStatePayload | ShopFeedbackPayload

local RARITY_COLORS: { [EquipmentRarity]: Color3 } = table.freeze({
	Common = Color3.fromRGB(168, 192, 214),
	Uncommon = Color3.fromRGB(72, 224, 152),
	Rare = Color3.fromRGB(116, 174, 255),
})

local TAG_DISPLAY_NAMES: { [BuildTag]: string } = table.freeze({
	Fire = "烈焰",
	Thunder = "雷电",
	Frost = "冰霜",
	Projectile = "飞弹",
	Hunter = "猎手",
	Speed = "速度",
	Survival = "生存",
	Void = "虚空",
})

local EQUIPMENTS: { EquipmentDefinition } = {
	table.freeze({
		Id = "FireCore",
		Name = "烈焰核心",
		Description = "命中敌人附加持续燃烧，每秒造成火焰伤害，多层提升灼烧威力并刷新持续时间。",
		EffectText = "命中燃烧 3秒（4/秒，叠层+2/秒）",
		Icon = "FIRE",
		IconAssetId = "",
		Rarity = "Uncommon",
		Price = 18,
		SellRefundRatio = 0.5,
		Tags = table.freeze({ "Fire" :: BuildTag }),
		Stats = table.freeze({}),
		Effects = table.freeze({
			BurnDamagePerTick = 4,
			BurnStackDamageBonus = 2,
			BurnDuration = 3.0,
			BurnTickInterval = 1.0,
		}),
		MaxStack = 3,
		Weight = 100,
		AccentColor = Color3.fromRGB(255, 122, 46),
	}),
	table.freeze({
		Id = "ThunderCoil",
		Name = "雷霆线圈",
		Description = "命中时有概率激发连锁闪电，跳跃打击附近未命中的敌人。",
		EffectText = "20%触发连锁闪电（2目标，叠层+8%概率）",
		Icon = "VOLT",
		IconAssetId = "",
		Rarity = "Rare",
		Price = 24,
		SellRefundRatio = 0.5,
		Tags = table.freeze({ "Thunder" :: BuildTag }),
		Stats = table.freeze({}),
		Effects = table.freeze({
			ThunderTriggerChance = 0.20,
			ThunderStackChanceBonus = 0.08,
			ThunderMaxChance = 0.50,
			ThunderBaseChains = 2,
			ThunderChainRadius = 18.0,
			ThunderDamageRatio = 0.65,
		}),
		MaxStack = 3,
		Weight = 90,
		AccentColor = Color3.fromRGB(72, 208, 255),
	}),
	table.freeze({
		Id = "FrostEmblem",
		Name = "寒冰徽章",
		Description = "寒冰魔力附着于飞弹，命中后显著减缓敌人追击速度。",
		EffectText = "命中减速 20% 持续 2秒（叠层+5%）",
		Icon = "ICE",
		IconAssetId = "",
		Rarity = "Uncommon",
		Price = 16,
		SellRefundRatio = 0.5,
		Tags = table.freeze({ "Frost" :: BuildTag }),
		Stats = table.freeze({}),
		Effects = table.freeze({
			FrostSlowPercent = 0.20,
			FrostStackSlowBonus = 0.05,
			FrostDuration = 2.0,
		}),
		MaxStack = 3,
		Weight = 95,
		AccentColor = Color3.fromRGB(94, 228, 255),
	}),
	table.freeze({
		Id = "SplitterLens",
		Name = "分裂透镜",
		Description = "折射能量飞弹形成扇形齐射，额外发射飞弹但略微降低单发伤害。",
		EffectText = "飞弹数量 +1，单发伤害 ×85%",
		Icon = "SPLIT",
		IconAssetId = "",
		Rarity = "Rare",
		Price = 26,
		SellRefundRatio = 0.5,
		Tags = table.freeze({ "Projectile" :: BuildTag }),
		Stats = table.freeze({}),
		Effects = table.freeze({
			ExtraProjectiles = 1,
			ProjectileDamageMultiplier = 0.85,
		}),
		MaxStack = 3,
		Weight = 85,
		AccentColor = Color3.fromRGB(184, 108, 255),
	}),
	table.freeze({
		Id = "HunterScope",
		Name = "猎手瞄准镜",
		Description = "精密光学镜片大幅拓展索敌与能量飞弹的有效射程。",
		EffectText = "攻击范围 +20%",
		Icon = "SCOPE",
		IconAssetId = "",
		Rarity = "Common",
		Price = 14,
		SellRefundRatio = 0.5,
		Tags = table.freeze({ "Hunter" :: BuildTag }),
		Stats = table.freeze({
			RangeBonus = 0.20,
		}),
		Effects = table.freeze({}),
		MaxStack = 3,
		Weight = 100,
		AccentColor = Color3.fromRGB(246, 198, 68),
	}),
	table.freeze({
		Id = "RapidGear",
		Name = "疾速齿轮",
		Description = "古代发条核心加速武器充能，显著缩短攻击间隔。",
		EffectText = "攻击速度 +20%",
		Icon = "GEAR",
		IconAssetId = "",
		Rarity = "Common",
		Price = 15,
		SellRefundRatio = 0.5,
		Tags = table.freeze({ "Speed" :: BuildTag }),
		Stats = table.freeze({
			AttackSpeedBonus = 0.20,
		}),
		Effects = table.freeze({}),
		MaxStack = 3,
		Weight = 100,
		AccentColor = Color3.fromRGB(96, 232, 168),
	}),
	table.freeze({
		Id = "VitalityGem",
		Name = "生命宝石",
		Description = "温润的猩红晶核强化生命上限，提升容错率。",
		EffectText = "最大生命值 +25%",
		Icon = "HEART",
		IconAssetId = "",
		Rarity = "Common",
		Price = 12,
		SellRefundRatio = 0.5,
		Tags = table.freeze({ "Survival" :: BuildTag }),
		Stats = table.freeze({
			MaxHealthBonus = 0.25,
		}),
		Effects = table.freeze({}),
		MaxStack = 3,
		Weight = 100,
		AccentColor = Color3.fromRGB(244, 88, 118),
	}),
	table.freeze({
		Id = "VoidPrism",
		Name = "虚空棱镜",
		Description = "使能量飞弹穿透目标继续飞行，对路径上的更多敌人造成伤害。",
		EffectText = "飞弹穿透 +1（不重复伤害同一目标）",
		Icon = "VOID",
		IconAssetId = "",
		Rarity = "Rare",
		Price = 28,
		SellRefundRatio = 0.5,
		Tags = table.freeze({ "Void" :: BuildTag }),
		Stats = table.freeze({}),
		Effects = table.freeze({
			ExtraPierce = 1,
		}),
		MaxStack = 3,
		Weight = 80,
		AccentColor = Color3.fromRGB(168, 92, 255),
	}),
}

local byId: { [string]: EquipmentDefinition } = {}
for _, def in ipairs(EQUIPMENTS) do
	byId[def.Id] = def
end

local EquipmentConfig = {
	Remotes = table.freeze({
		FolderName = "Remotes", -- Reuses existing ReplicatedStorage.Remotes
		ShopEventsName = "ShopEvents", -- Server -> Client only
		ShopActionName = "ShopAction", -- Client -> Server validated requests
	}),

	Shop = table.freeze({
		OfferingCount = 4, -- Show 4 random equipments per roll
		RefreshCost = 2, -- 2 RunCoins per reroll
		MaxEquipmentSlots = 6, -- 6 distinct equipment slots
		RequestCooldownSeconds = 0.15, -- Server anti-spam rate limit
		MinDamageMultiplierFloor = 0.45, -- Floor for SplitterLens multiplicative reduction
		MinEnemySpeedMultiplier = 0.40, -- Floor for FrostEmblem slow (enemies never drop below 40% speed)
		MultiProjectileSpreadDeg = 14.0, -- Clean fan angle when SplitterLens adds projectiles
	}),

	RarityColors = RARITY_COLORS,
	TagDisplayNames = TAG_DISPLAY_NAMES,
	Pool = table.freeze(EQUIPMENTS),
	ById = table.freeze(byId),
}

function EquipmentConfig.GetById(equipmentId: string): EquipmentDefinition?
	return byId[equipmentId]
end

function EquipmentConfig.GetSellPrice(equipmentId: string): number
	local def = byId[equipmentId]
	if not def then
		return 0
	end
	return math.max(1, math.floor(def.Price * def.SellRefundRatio))
end

return table.freeze(EquipmentConfig)

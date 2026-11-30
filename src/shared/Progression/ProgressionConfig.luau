--!strict
--[[
	ProgressionConfig.luau
	Centralized configuration for ArenaGear Stage 4 experience drops, leveling curve,
	player base stats, and progression remote/event contracts.
]]

export type StatKey =
	"DamageBonus"
	| "AttackSpeedBonus"
	| "CritChanceBonus"
	| "CritDamageBonus"
	| "RangeBonus"
	| "ProjectileSpeedBonus"
	| "MaxHealthBonus"
	| "MoveSpeedBonus"

export type ProgressionSnapshot = {
	Level: number,
	XP: number,
	RequiredXP: number,
	Coins: number,
	PendingUpgradeCount: number,
}

export type UpgradeOptionDTO = {
	Id: string,
	Name: string,
	EffectText: string,
	Description: string,
	IconText: string,
	Rarity: string,
	AccentColor: Color3,
}

export type UpgradeOfferPayload = {
	Type: "UpgradeOffer",
	OfferId: number,
	Level: number,
	PendingRemaining: number,
	Options: { UpgradeOptionDTO },
}

export type ProgressionStatePayload = {
	Type: "StateSync",
	State: ProgressionSnapshot,
}

export type UpgradeAppliedPayload = {
	Type: "UpgradeApplied",
	OfferId: number,
	UpgradeId: string,
	UpgradeName: string,
	EffectText: string,
	State: ProgressionSnapshot,
}

export type LevelUpPayload = {
	Type: "LevelUp",
	NewLevel: number,
	LevelsGained: number,
}

export type ProgressionRemotePayload =
	ProgressionStatePayload
	| UpgradeOfferPayload
	| UpgradeAppliedPayload
	| LevelUpPayload

export type OrbSpawnedPayload = {
	Type: "OrbSpawned",
	DropId: number,
	Position: Vector3,
	XP: number,
	Coins: number,
}

export type OrbMagnetizedPayload = {
	Type: "OrbMagnetized",
	DropId: number,
	TargetPlayer: Player,
	MagnetSpeed: number,
}

export type OrbCollectedPayload = {
	Type: "OrbCollected",
	DropId: number,
	Collector: Player,
	Position: Vector3,
	XP: number,
	Coins: number,
}

export type OrbExpiredPayload = {
	Type: "OrbExpired",
	DropId: number,
}

export type OrbRemotePayload =
	OrbSpawnedPayload
	| OrbMagnetizedPayload
	| OrbCollectedPayload
	| OrbExpiredPayload

local ProgressionConfig = {
	Remotes = table.freeze({
		FolderName = "Remotes", -- Reuses existing ReplicatedStorage.Remotes folder
		ProgressionEventsName = "ProgressionEvents", -- Server -> Client only
		UpgradeSelectName = "UpgradeSelect", -- Client -> Server validated choice
		ExperienceOrbEventsName = "ExperienceOrbEvents", -- Server -> Client only
	}),

	Leveling = table.freeze({
		StartingLevel = 1,
		BaseRequiredXP = 20, -- Level 1 -> Level 2 = 20 XP
		XPIncrementPerLevel = 15, -- L2->3: 35, L3->4: 50, L4->5: 65, +15 each level
		UpgradeChoiceCount = 3,
	}),

	Drops = table.freeze({
		NormalEnemyXP = 5,
		NormalEnemyCoins = 3,
		MagnetRadius = 15.0, -- Auto-pull radius in studs
		PickupRadius = 3.5, -- Auto-absorb distance in studs
		MagnetSpeed = 30.0, -- Studs per second when magnetized toward player
		OrbHoverHeight = 1.4,
		OrbLifetime = 60.0, -- Clean up uncollected orbs after 60s
		DropScatterRadius = 1.6,
	}),

	BasePlayerStats = table.freeze({
		MaxHealth = 100.0,
		MoveSpeed = 16.0,
		CritChance = 0.05, -- 5% base crit chance so CritDamage upgrades are immediately meaningful
		CritDamageMultiplier = 1.50, -- 150% damage on critical hit
		MinAttackInterval = 0.12, -- Authoritative lower safety clamp for attack speed
		MaxCritChance = 1.0,
	}),

	Effects = table.freeze({
		OrbCoreColor = Color3.fromRGB(78, 245, 148), -- Bright emerald fantasy XP gem
		OrbAuraColor = Color3.fromRGB(48, 224, 210),
		CoinAccentColor = Color3.fromRGB(255, 214, 72),
		OrbSize = 1.15,
		PickupSoundId = "",
		LevelUpSoundId = "",
		Volume = 0.45,
	}),
}

--[[
	Computes XP required to advance from `level` to `level + 1`:
	  L1 -> L2: 20
	  L2 -> L3: 35
	  L3 -> L4: 50
	  L4 -> L5: 65
	  Subsequent levels: +15 per level
]]
function ProgressionConfig.GetRequiredXPForLevel(level: number): number
	local safeLevel = math.max(1, math.floor(level))
	return ProgressionConfig.Leveling.BaseRequiredXP + (safeLevel - 1) * ProgressionConfig.Leveling.XPIncrementPerLevel
end

return table.freeze(ProgressionConfig)

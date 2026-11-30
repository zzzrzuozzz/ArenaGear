--!strict
--[[
	ProfileConfig.luau
	Centralized schema, defaults, and DataStore safety constants for ArenaGear Stage 7
	Permanent Player Profile System.

	Hybrid Roguelite Isolation Rule:
	- Permanent Profile ONLY stores permanent meta progression:
	  Gems, UnlockedCharacters, UnlockedWeapons, Achievements, BestRun,
	  TotalRuns, TotalWins, TotalKills, TotalPlayTime, DataVersion.
	- NEVER stores run-scoped Coins, Level, XP, Equipment, or Upgrades.
]]

export type BestRunRecord = {
	Result: string, -- "None" | "Victory" | "Defeat"
	Wave: number,
	SurvivalTime: number,
	Kills: number,
	EliteKills: number,
	BossDefeated: boolean,
	Score: number,
	Level: number,
	AchievedAt: number, -- Unix timestamp (os.time)
}

export type AchievementRecord = {
	UnlockedAt: number,
	RewardClaimed: boolean,
	ClaimedAt: number,
}

export type AchievementStatsData = {
	BestSurvivalTime: number,
	BestRunLevel: number,
	MaxRunEquipmentSlots: number,
}

export type MonsterCodexEntry = {
	Discovered: boolean,
	FirstDiscoveredAt: number,
	KillCount: number,
}

export type EquipmentCodexEntry = {
	Discovered: boolean,
	FirstDiscoveredAt: number,
	ObtainCount: number,
}

export type SynergyCodexEntry = {
	Discovered: boolean,
	FirstDiscoveredAt: number,
	ActivationCount: number,
}

export type ProfileData = {
	Gems: number,
	UnlockedCharacters: { string },
	SelectedCharacter: string,
	UnlockedWeapons: { string },
	SelectedWeapon: string,
	Achievements: { [string]: AchievementRecord },
	AchievementStats: AchievementStatsData,
	MonsterCodex: { [string]: MonsterCodexEntry },
	EquipmentCodex: { [string]: EquipmentCodexEntry },
	SynergyCodex: { [string]: SynergyCodexEntry },
	BestRun: BestRunRecord,
	TotalRuns: number,
	TotalWins: number,
	TotalKills: number,
	TotalPlayTime: number,
	DataVersion: number,
}

export type SessionLockInfo = {
	ServerId: string,
	LockToken: string,
	UpdatedAt: number,
}

export type ProfileEnvelopeMeta = {
	SessionLock: SessionLockInfo?,
	SettledRunGuids: { string }, -- Bounded ring buffer preventing duplicate permanent reward grants
	LastSavedAt: number,
}

export type StoredProfileDocument = {
	Profile: ProfileData,
	Meta: ProfileEnvelopeMeta,
}

export type LoadStatus = "Loading" | "Loaded" | "Failed"

local ProfileConfig = {
	DataVersion = 4, -- v1->v2: SelectedCharacter; v2->v3: SelectedWeapon; v3->v4: structured Achievements + Codex tables

	DataStore = table.freeze({
		StoreName = "ArenaGear_PermanentProfiles_v1",
		KeyPrefix = "Player_",
		AutoSaveIntervalSeconds = 120,
		SessionLockTimeoutSeconds = 900, -- 15 min stale lock takeover guard after ungraceful server crash
		MaxLoadRetries = 4,
		MaxSaveRetries = 4,
		RetryBaseDelaySeconds = 1.0, -- Exponential backoff: 1s, 2s, 4s
		BindToCloseBudgetSeconds = 24,
		StudioBindToCloseBudgetSeconds = 4,
		MaxSettledRunGuids = 50,
	}),

	Defaults = table.freeze({
		StartingGems = 0,
		DefaultCharacterId = "DefaultHero",
		DefaultWeaponId = "EnergyProjectile",
	}),
}

return table.freeze(ProfileConfig)

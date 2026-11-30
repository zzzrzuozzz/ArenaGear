--!strict
--[[
	RunConfig.luau
	Centralized configuration and shared payload contracts for ArenaGear Stages 6 & 7.2
	Run lifecycle, victory/defeat conditions, Gems settlement breakdown, and save status sync.
]]

export type RunStatus = "Idle" | "Active" | "Ended"
export type RunResultType = "None" | "Victory" | "Defeat"
export type EnemyTier = "Normal" | "Elite" | "Boss"
export type RewardSaveStatus = "Saved" | "Pending" | "Failed" | "ReadOnly"

export type RewardBreakdown = {
	Base: number,
	Kills: number,
	NormalKills: number,
	EliteKills: number,
	BossKills: number,
	WaveProgress: number,
	Survival: number,
	Victory: number,
	UncappedTotal: number,
	FinalGems: number,
	WasCapped: boolean,
}

export type RunRewardSummary = {
	Score: number,
	RunCoinsEarned: number,
	ProjectedMetaGems: number, -- Kept for backward compatibility; equals GemsEarned
	PermanentGemsGranted: boolean?, -- True ONLY when RewardStatus == "Saved"
	GemsEarned: number,
	GemsBalance: number,
	RewardBreakdown: RewardBreakdown,
	RewardStatus: RewardSaveStatus,
}

export type RunSettlementDTO = {
	RunId: number,
	RunGuid: string,
	Result: RunResultType,
	Reason: string,
	SurvivalTime: number,
	CurrentWave: number,
	TotalWaves: number,
	Level: number,
	KillCount: number,
	EliteKillCount: number,
	BossKillCount: number,
	BossDefeated: boolean,
	GemsEarned: number,
	GemsBalance: number,
	RewardBreakdown: RewardBreakdown,
	RewardStatus: RewardSaveStatus,
	Rewards: RunRewardSummary,
}

export type RunHudSyncPayload = {
	Type: "RunSync",
	RunId: number,
	RunStatus: RunStatus,
	CurrentWave: number,
	TotalWaves: number,
	RemainingSeconds: number,
	ElapsedSeconds: number,
	AliveEnemyCount: number,
	BossActive: boolean,
	BossName: string?,
	BossHealth: number?,
	BossMaxHealth: number?,
}

export type RunAlertPayload = {
	Type: "RunAlert",
	AlertType: "WaveStart" | "EliteSpawn" | "BossSpawn",
	Title: string,
	Subtitle: string,
}

export type RunResultPayload = {
	Type: "RunResult",
	Settlement: RunSettlementDTO,
}

export type RunRewardStatusPayload = {
	Type: "RunRewardStatus",
	RunGuid: string,
	RewardStatus: RewardSaveStatus,
	GemsEarned: number,
	GemsBalance: number,
}

export type UpgradeCancelledPayload = {
	Type: "UpgradeCancelled",
}

local RunConfig = {
	Remotes = table.freeze({
		FolderName = "Remotes", -- Reuses existing ReplicatedStorage.Remotes
		RunEventsRemoteName = "ProgressionEvents", -- Reuses existing S->C ProgressionEvents
		RunActionRemoteName = "RunAction", -- Minimal C->S remote for validated RestartRun requests
	}),

	Run = table.freeze({
		TargetDurationSeconds = 600, -- 10-minute target run
		AutoStartOnFirstJoin = true,
		StartDelayAfterSpawn = 1.0, -- Brief grace moment when player first enters arena
		RestartCooldownSeconds = 1.0, -- Prevents restart spam
		HudSyncIntervalSeconds = 0.5, -- Smooth 2Hz server HUD timer & Boss HP sync
	}),

	Rewards = table.freeze({
		ScorePerKill = 10,
		ScorePerEliteKill = 60,
		ScorePerBossKill = 500,
		ScorePerSecondSurvived = 1,
		VictoryScoreBonus = 300,
		-- Legacy preview weights kept frozen for reference; authoritative Gems formula lives in RewardConfig
		ProjectedGemsPer100Score = 2,
		VictoryProjectedGemsBonus = 15,
	}),
}

return table.freeze(RunConfig)

--!strict
--[[
	RunRewardService.luau
	Server-authoritative 5-part permanent Gems calculator & idempotent permanent-reward dispatcher (Stage 7.2).

	Safety Architecture:
	- CalculateRewards() is a 100% PURE calculation using RewardConfig (zero side effects).
	- Victory base & victory bonus strictly verify (state.Result == "Victory" and state.BossKillCount > 0).
	- All components use math.floor non-negative integers with survival cap & per-run Gems cap.
	- DispatchPermanentRewards() enforces RunGuid single-dispatch & forwards honest Pending/Saved/Failed/ReadOnly status.
	- RunCoins (Coins) stay strictly run-scoped; never mixed with permanent Gems.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local SharedFolder = ReplicatedStorage:WaitForChild("Shared")
local RunSharedFolder = SharedFolder:WaitForChild("Run")
local RunConfig = require(RunSharedFolder:WaitForChild("RunConfig") :: ModuleScript)
local RewardConfig = require(RunSharedFolder:WaitForChild("RewardConfig") :: ModuleScript)

local RunServerFolder = script.Parent :: Folder
local RunStateService = require(RunServerFolder:WaitForChild("RunStateService") :: ModuleScript)

local ServerFolder = RunServerFolder.Parent :: Folder
local ProgressionFolder = ServerFolder:WaitForChild("Progression") :: Folder
local PlayerProgressionService = require(ProgressionFolder:WaitForChild("PlayerProgressionService") :: ModuleScript)

export type RewardSaveStatus = RunConfig.RewardSaveStatus
export type RewardStatusCallback = (status: RewardSaveStatus, newGemsBalance: number) -> ()
export type MetaRewardHandler = (
	player: Player,
	state: RunStateService.RunState,
	summary: RunConfig.RunRewardSummary,
	onStatusUpdated: RewardStatusCallback?
) -> (RewardSaveStatus, number)

local RunRewardService = {}

local metaRewardHandlers: { MetaRewardHandler } = {}
local dispatchedRunGuids: { [string]: boolean } = {}
local dispatchedGuidOrder: { string } = {}
local MAX_CACHED_RUN_GUIDS = 500

local function markGuidDispatched(runGuid: string)
	dispatchedRunGuids[runGuid] = true
	table.insert(dispatchedGuidOrder, runGuid)
	if #dispatchedGuidOrder > MAX_CACHED_RUN_GUIDS then
		local oldest = table.remove(dispatchedGuidOrder, 1)
		if oldest then
			dispatchedRunGuids[oldest] = nil
		end
	end
end

local function clampNonNegInt(v: number): number
	if typeof(v) ~= "number" or v ~= v or v == math.huge or v == -math.huge then
		return 0
	end
	return math.max(0, math.floor(v))
end

--[[
	PURE 5-part permanent Gems & Run score calculation.
	Strictly side-effect-free: safe to call repeatedly without ever granting Gems.
]]
function RunRewardService.CalculateRewards(player: Player, state: RunStateService.RunState): RunConfig.RunRewardSummary
	local scoreCfg = RunConfig.Rewards

	local totalKills = clampNonNegInt(state.KillCount)
	local eliteKills = math.min(totalKills, clampNonNegInt(state.EliteKillCount))
	local bossKills = math.min(math.max(0, totalKills - eliteKills), clampNonNegInt(state.BossKillCount))
	local normalKills = math.max(0, totalKills - eliteKills - bossKills)
	local survivalSeconds = clampNonNegInt(state.SurvivalTime)
	local highestWave = clampNonNegInt(state.CurrentWave)

	-- Server-verified Victory: requires BOTH Result == "Victory" AND at least 1 authoritative Boss kill
	local isVerifiedVictory = (state.Result == "Victory") and (bossKills > 0)

	-- 1. Base participation reward
	local baseGems = if isVerifiedVictory
		then RewardConfig.Base.VictoryGems
		else RewardConfig.Base.DefeatGems

	-- 2. Kill rewards (Normal + Elite + Boss, each capped and floored)
	local normalKillGems = math.min(
		RewardConfig.Kills.MaxNormalKillGems,
		math.floor(normalKills * RewardConfig.Kills.NormalGemsPerKill)
	)
	local eliteKillGems = math.min(
		RewardConfig.Kills.MaxEliteKillGems,
		math.floor(eliteKills * RewardConfig.Kills.EliteGemsPerKill)
	)
	local bossKillGems = math.min(
		RewardConfig.Kills.MaxBossKillGems,
		math.floor(bossKills * RewardConfig.Kills.BossGemsPerKill)
	)
	local killGems = math.max(0, normalKillGems + eliteKillGems + bossKillGems)

	-- 3. Wave progress reward (each wave counted strictly once via lookup table)
	local waveGems = clampNonNegInt(RewardConfig.GetWaveProgressGems(highestWave))

	-- 4. Survival time reward (strictly capped to prevent AFK farming)
	local survivalIntervals = math.floor(survivalSeconds / math.max(1, RewardConfig.Survival.SecondsPerGem))
	local survivalGems = math.min(
		RewardConfig.Survival.MaxSurvivalGems,
		math.max(0, math.floor(survivalIntervals * RewardConfig.Survival.GemsPerInterval))
	)

	-- 5. Victory bonus (ONLY when verified Boss defeat)
	local victoryGems = if isVerifiedVictory then RewardConfig.Victory.BossDefeatBonusGems else 0

	local uncappedTotal = math.max(0, math.floor(baseGems + killGems + waveGems + survivalGems + victoryGems))
	local perRunCap = if isVerifiedVictory
		then RewardConfig.Caps.MaxVictoryGemsPerRun
		else RewardConfig.Caps.MaxDefeatGemsPerRun
	local finalGems = math.min(perRunCap, uncappedTotal)
	local wasCapped = uncappedTotal > perRunCap

	local breakdown: RunConfig.RewardBreakdown = {
		Base = baseGems,
		Kills = killGems,
		NormalKills = normalKillGems,
		EliteKills = eliteKillGems,
		BossKills = bossKillGems,
		WaveProgress = waveGems,
		Survival = survivalGems,
		Victory = victoryGems,
		UncappedTotal = uncappedTotal,
		FinalGems = finalGems,
		WasCapped = wasCapped,
	}

	-- Preserve Stage 6 Run Score calculation
	local killScore = totalKills * scoreCfg.ScorePerKill
	local eliteScore = eliteKills * scoreCfg.ScorePerEliteKill
	local bossScore = bossKills * scoreCfg.ScorePerBossKill
	local survivalScore = survivalSeconds * scoreCfg.ScorePerSecondSurvived
	local victoryScoreBonus = if isVerifiedVictory then scoreCfg.VictoryScoreBonus else 0
	local totalScore = math.max(0, killScore + eliteScore + bossScore + survivalScore + victoryScoreBonus)

	local runCoins = if player.Parent then PlayerProgressionService.GetRunCoins(player) else 0

	return {
		Score = totalScore,
		RunCoinsEarned = runCoins,
		ProjectedMetaGems = finalGems,
		PermanentGemsGranted = false,
		GemsEarned = finalGems,
		GemsBalance = 0,
		RewardBreakdown = breakdown,
		RewardStatus = "Pending",
	}
end

--[[
	Authoritatively dispatches permanent Gems & Run statistics ONCE per globally unique RunGuid.
	Returns (initialRewardStatus, currentGemsBalance) synchronously without lying about DataStore completion.
]]
function RunRewardService.DispatchPermanentRewards(
	player: Player,
	state: RunStateService.RunState,
	summary: RunConfig.RunRewardSummary,
	onStatusUpdated: RewardStatusCallback?
): (RewardSaveStatus, number)
	if not state.IsSettled or state.RunStatus ~= "Ended" then
		warn(`[RunRewardService] Blocked DispatchPermanentRewards: RunId={state.RunId} is not settled`)
		summary.RewardStatus = "Failed"
		summary.PermanentGemsGranted = false
		return "Failed", summary.GemsBalance
	end

	local runGuid = state.RunGuid
	if runGuid == "" then
		warn(`[RunRewardService] Blocked DispatchPermanentRewards: empty RunGuid for {player.Name}`)
		summary.RewardStatus = "Failed"
		summary.PermanentGemsGranted = false
		return "Failed", summary.GemsBalance
	end

	if state.RewardsGranted or dispatchedRunGuids[runGuid] then
		warn(`[RunRewardService] Blocked duplicate permanent reward dispatch for RunGuid={runGuid}`)
		return summary.RewardStatus, summary.GemsBalance
	end

	-- Atomic claim BEFORE invoking any handler (prevents duplicate EndRun / DTO replay)
	state.RewardsGranted = true
	markGuidDispatched(runGuid)

	if #metaRewardHandlers == 0 then
		summary.RewardStatus = "ReadOnly"
		summary.PermanentGemsGranted = false
		return "ReadOnly", 0
	end

	local finalInitialStatus: RewardSaveStatus = "ReadOnly"
	local finalInitialBalance = 0

	local function handleAsyncStatus(updatedStatus: RewardSaveStatus, updatedBalance: number)
		summary.RewardStatus = updatedStatus
		summary.GemsBalance = updatedBalance
		summary.PermanentGemsGranted = (updatedStatus == "Saved")
		if onStatusUpdated then
			onStatusUpdated(updatedStatus, updatedBalance)
		end
	end

	for _, handler in ipairs(metaRewardHandlers) do
		local ok, statusOrErr, balance = pcall(handler, player, state, summary, handleAsyncStatus)
		if ok then
			local status: RewardSaveStatus = if statusOrErr == "Saved"
					or statusOrErr == "Pending"
					or statusOrErr == "Failed"
					or statusOrErr == "ReadOnly"
				then statusOrErr :: RewardSaveStatus
				else "Failed"
			finalInitialStatus = status
			if typeof(balance) == "number" then
				finalInitialBalance = math.max(0, math.floor(balance))
			end
		else
			finalInitialStatus = "Failed"
			warn(`[RunRewardService] MetaRewardHandler error for {player.Name} RunGuid={runGuid}: {tostring(statusOrErr)}`)
		end
	end

	summary.RewardStatus = finalInitialStatus
	summary.GemsBalance = finalInitialBalance
	summary.PermanentGemsGranted = (finalInitialStatus == "Saved")
	return finalInitialStatus, finalInitialBalance
end

--[[
	Registers a server-authoritative permanent reward handler (used by ProfileService).
]]
function RunRewardService.RegisterMetaRewardHandler(handler: MetaRewardHandler)
	table.insert(metaRewardHandlers, handler)
end

return RunRewardService

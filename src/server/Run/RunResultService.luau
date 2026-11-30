--!strict
--[[
	RunResultService.luau
	Server-authoritative Victory/Defeat detector and Settlement DTO builder for ArenaGear (Stage 6).

	Responsibilities:
	- Hooks EnemyHealthService.RegisterDeathHandler to attribute Normal/Elite/Boss kills by RunId.
	- Triggers Victory when a Run's Boss is defeated.
	- Tracks player Humanoid.Died cleanly across respawns to trigger Defeat on an Active Run.
	- Builds clean RunSettlementDTO snapshots (single settlement enforced via RunStateService).
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local SharedFolder = ReplicatedStorage:WaitForChild("Shared")
local RunSharedFolder = SharedFolder:WaitForChild("Run")
local RunConfig = require(RunSharedFolder:WaitForChild("RunConfig") :: ModuleScript)
local WaveConfig = require(RunSharedFolder:WaitForChild("WaveConfig") :: ModuleScript)

local RunServerFolder = script.Parent :: Folder
local RunStateService = require(RunServerFolder:WaitForChild("RunStateService") :: ModuleScript)
local RunRewardService = require(RunServerFolder:WaitForChild("RunRewardService") :: ModuleScript)

local ServerFolder = RunServerFolder.Parent :: Folder
local CombatFolder = ServerFolder:WaitForChild("Combat") :: Folder
local EnemyHealthService = require(CombatFolder:WaitForChild("EnemyHealthService") :: ModuleScript)

export type EndRunCallback = (
	player: Player,
	result: RunConfig.RunResultType,
	reason: string,
	expectedRunId: number?
) -> ()

type PlayerDeathTrack = {
	CharConn: RBXScriptConnection?,
	DiedConn: RBXScriptConnection?,
}

local RunResultService = {}

local isInitialized = false
local endRunCallback: EndRunCallback? = nil
local playerTracks: { [Player]: PlayerDeathTrack } = {}

local function normalizeTier(rawTier: any): RunConfig.EnemyTier
	if rawTier == "Boss" then
		return "Boss"
	elseif rawTier == "Elite" then
		return "Elite"
	end
	return "Normal"
end

local function onEnemyDied(info: EnemyHealthService.EnemyDeathInfo)
	local model = info.EnemyModel
	if not model then
		return
	end

	local rawRunId = model:GetAttribute("RunId")
	if typeof(rawRunId) ~= "number" or rawRunId <= 0 then
		return
	end
	local enemyRunId = rawRunId :: number

	-- Strict per-player attribution: if enemy carries OwnerUserId, ONLY credit that exact owner
	local ownerPlayer: Player? = nil
	local rawOwnerId = model:GetAttribute("OwnerUserId")
	if typeof(rawOwnerId) == "number" then
		ownerPlayer = Players:GetPlayerByUserId(rawOwnerId)
		if not ownerPlayer or not ownerPlayer.Parent then
			return
		end
	elseif info.Killer and info.Killer.Parent then
		ownerPlayer = info.Killer
	else
		return
	end

	if not RunStateService.IsRunActive(ownerPlayer, enemyRunId) then
		return
	end

	local tier = normalizeTier(model:GetAttribute("EnemyTier"))
	local recorded = RunStateService.RecordKill(ownerPlayer, enemyRunId, tier)
	if not recorded then
		return
	end

	-- Victory condition: Final Boss defeated during an Active Run
	if tier == "Boss" and endRunCallback then
		endRunCallback(ownerPlayer, "Victory", "成功击败最终 Boss！", enemyRunId)
	end
end

local function bindCharacterDeath(player: Player, character: Model)
	local track = playerTracks[player]
	if not track then
		return
	end

	if track.DiedConn then
		track.DiedConn:Disconnect()
		track.DiedConn = nil
	end

	task.spawn(function()
		local humanoid = character:FindFirstChildOfClass("Humanoid")
			or character:WaitForChild("Humanoid", 5)
		if not humanoid or not humanoid:IsA("Humanoid") then
			return
		end
		if not player.Parent or player.Character ~= character then
			return
		end

		local liveTrack = playerTracks[player]
		if not liveTrack then
			return
		end
		if liveTrack.DiedConn then
			liveTrack.DiedConn:Disconnect()
			liveTrack.DiedConn = nil
		end

		local function triggerDefeatIfActive()
			local state = RunStateService.GetState(player)
			if state and RunStateService.IsRunActive(player, state.RunId) and endRunCallback then
				endRunCallback(player, "Defeat", "角色生命值归零", state.RunId)
			end
		end

		if humanoid.Health <= 0 then
			triggerDefeatIfActive()
			return
		end

		liveTrack.DiedConn = humanoid.Died:Connect(triggerDefeatIfActive)
	end)
end

local function trackPlayer(player: Player)
	if playerTracks[player] then
		return
	end

	local track: PlayerDeathTrack = {
		CharConn = nil,
		DiedConn = nil,
	}
	playerTracks[player] = track

	track.CharConn = player.CharacterAdded:Connect(function(character: Model)
		bindCharacterDeath(player, character)
	end)

	if player.Character then
		bindCharacterDeath(player, player.Character)
	end
end

local function untrackPlayer(player: Player)
	local track = playerTracks[player]
	if not track then
		return
	end
	if track.CharConn then
		track.CharConn:Disconnect()
	end
	if track.DiedConn then
		track.DiedConn:Disconnect()
	end
	playerTracks[player] = nil
end

function RunResultService.Init(onEndRun: EndRunCallback)
	endRunCallback = onEndRun
	if isInitialized then
		return
	end
	isInitialized = true

	EnemyHealthService.RegisterDeathHandler(onEnemyDied)

	for _, player in ipairs(Players:GetPlayers()) do
		trackPlayer(player)
	end
	Players.PlayerAdded:Connect(trackPlayer)
	Players.PlayerRemoving:Connect(untrackPlayer)

	print("[RunResultService] Initialized (Boss Victory & Player Death Defeat detection)")
end

function RunResultService.BuildSettlementDTO(
	player: Player,
	state: RunStateService.RunState
): RunConfig.RunSettlementDTO
	-- Pure reward calculation only; permanent reward dispatch is executed strictly once by RunService.EndRun
	local rewards = RunRewardService.CalculateRewards(player, state)
	local verifiedVictory = (state.Result == "Victory") and (state.BossKillCount > 0)
	return {
		RunId = state.RunId,
		RunGuid = state.RunGuid,
		Result = if verifiedVictory then "Victory" else "Defeat",
		Reason = state.EndReason,
		SurvivalTime = state.SurvivalTime,
		CurrentWave = state.CurrentWave,
		TotalWaves = WaveConfig.TotalWaves,
		Level = state.Level,
		KillCount = state.KillCount,
		EliteKillCount = state.EliteKillCount,
		BossKillCount = state.BossKillCount,
		BossDefeated = state.BossKillCount > 0,
		GemsEarned = rewards.GemsEarned,
		GemsBalance = rewards.GemsBalance,
		RewardBreakdown = rewards.RewardBreakdown,
		RewardStatus = rewards.RewardStatus,
		Rewards = rewards,
	}
end

return RunResultService

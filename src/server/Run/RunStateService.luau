--!strict
--[[
	RunStateService.luau
	Authoritative per-player Run state registry for ArenaGear (Stage 6).

	Responsibilities:
	- Owns isolated per-player RunState records keyed by Player (future multiplayer-ready).
	- Allocates strictly monotonic RunIds so stale timers/spawns/deaths can never bleed into a new Run.
	- Enforces atomic state transitions (Idle -> Active -> Ended) and single-settlement guards.
]]

local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local SharedFolder = ReplicatedStorage:WaitForChild("Shared")
local RunSharedFolder = SharedFolder:WaitForChild("Run")
local RunConfig = require(RunSharedFolder:WaitForChild("RunConfig") :: ModuleScript)

export type RunStatus = RunConfig.RunStatus
export type RunResultType = RunConfig.RunResultType
export type EnemyTier = RunConfig.EnemyTier

export type RunState = {
	RunId: number,
	RunGuid: string,
	OwnerUserId: number,
	RunStatus: RunStatus,
	StartTime: number,
	EndTime: number,
	CurrentWave: number,
	Level: number,
	KillCount: number,
	EliteKillCount: number,
	BossKillCount: number,
	SurvivalTime: number,
	Result: RunResultType,
	EndReason: string,
	IsSettled: boolean,
	RewardsGranted: boolean,
	ActiveBossModel: Model?,
	BossName: string?,
}

local RunStateService = {}

local isInitialized = false
local nextRunId = 1
local statesByPlayer: { [Player]: RunState } = {}

local function generateGlobalRunGuid(userId: number, localRunId: number): string
	return `{userId}_{localRunId}_{HttpService:GenerateGUID(false)}`
end

local function createIdleState(player: Player): RunState
	return {
		RunId = 0,
		RunGuid = "",
		OwnerUserId = player.UserId,
		RunStatus = "Idle",
		StartTime = 0,
		EndTime = 0,
		CurrentWave = 0,
		Level = 1,
		KillCount = 0,
		EliteKillCount = 0,
		BossKillCount = 0,
		SurvivalTime = 0,
		Result = "None",
		EndReason = "",
		IsSettled = false,
		RewardsGranted = false,
		ActiveBossModel = nil,
		BossName = nil,
	}
end

function RunStateService.Init()
	if isInitialized then
		return
	end
	isInitialized = true

	for _, player in ipairs(Players:GetPlayers()) do
		if not statesByPlayer[player] then
			statesByPlayer[player] = createIdleState(player)
		end
	end

	Players.PlayerAdded:Connect(function(player: Player)
		if not statesByPlayer[player] then
			statesByPlayer[player] = createIdleState(player)
		end
	end)

	print("[RunStateService] Initialized (per-player isolated RunState & monotonic RunId)")
end

function RunStateService.GetState(player: Player): RunState?
	return statesByPlayer[player]
end

function RunStateService.EnsureState(player: Player): RunState
	local existing = statesByPlayer[player]
	if existing then
		return existing
	end
	local created = createIdleState(player)
	statesByPlayer[player] = created
	return created
end

--[[
	Allocates a brand-new RunId and prepares a fresh Idle RunState for this player.
]]
function RunStateService.CreateFreshRun(player: Player): RunState
	local runId = nextRunId
	nextRunId += 1

	local state: RunState = {
		RunId = runId,
		RunGuid = generateGlobalRunGuid(player.UserId, runId),
		OwnerUserId = player.UserId,
		RunStatus = "Idle",
		StartTime = 0,
		EndTime = 0,
		CurrentWave = 1,
		Level = 1,
		KillCount = 0,
		EliteKillCount = 0,
		BossKillCount = 0,
		SurvivalTime = 0,
		Result = "None",
		EndReason = "",
		IsSettled = false,
		RewardsGranted = false,
		ActiveBossModel = nil,
		BossName = nil,
	}

	statesByPlayer[player] = state
	return state
end

--[[
	Atomically transitions an Idle RunState into Active.
	Returns false if the player already has an Active Run or has no created RunId.
]]
function RunStateService.TryActivateRun(player: Player): (boolean, RunState?)
	local state = statesByPlayer[player]
	if not state or state.RunId <= 0 or state.RunStatus ~= "Idle" then
		return false, state
	end

	local now = os.clock()
	state.RunStatus = "Active"
	state.StartTime = now
	state.EndTime = 0
	state.CurrentWave = 1
	state.SurvivalTime = 0
	state.Result = "None"
	state.EndReason = ""
	state.IsSettled = false
	state.ActiveBossModel = nil
	state.BossName = nil
	return true, state
end

--[[
	Returns true iff the player has an Active Run (and matches expectedRunId when provided).
]]
function RunStateService.IsRunActive(player: Player, expectedRunId: number?): boolean
	if not player.Parent then
		return false
	end
	local state = statesByPlayer[player]
	if not state or state.RunStatus ~= "Active" or state.IsSettled then
		return false
	end
	if expectedRunId ~= nil and state.RunId ~= expectedRunId then
		return false
	end
	return true
end

function RunStateService.GetElapsedSeconds(state: RunState): number
	if state.StartTime <= 0 then
		return 0
	end
	if state.RunStatus == "Ended" then
		return state.SurvivalTime
	end
	return math.max(0, os.clock() - state.StartTime)
end

function RunStateService.SetCurrentWave(player: Player, expectedRunId: number, waveNumber: number)
	if not RunStateService.IsRunActive(player, expectedRunId) then
		return
	end
	local state = statesByPlayer[player]
	if state then
		state.CurrentWave = waveNumber
	end
end

function RunStateService.SetActiveBoss(player: Player, expectedRunId: number, bossModel: Model?, bossName: string?)
	if not RunStateService.IsRunActive(player, expectedRunId) then
		return
	end
	local state = statesByPlayer[player]
	if state then
		state.ActiveBossModel = bossModel
		state.BossName = bossName
	end
end

function RunStateService.RecordKill(player: Player, expectedRunId: number, tier: EnemyTier): boolean
	if not RunStateService.IsRunActive(player, expectedRunId) then
		return false
	end
	local state = statesByPlayer[player]
	if not state then
		return false
	end

	state.KillCount += 1
	if tier == "Elite" then
		state.EliteKillCount += 1
	elseif tier == "Boss" then
		state.BossKillCount += 1
		state.ActiveBossModel = nil
	end
	return true
end

--[[
	Atomically marks an Active Run as Ended and Settled.
	Strictly guarantees a Run can never end or settle twice even under simultaneous Boss death + Player death.
]]
function RunStateService.TryMarkEnded(
	player: Player,
	expectedRunId: number?,
	result: RunResultType,
	reason: string,
	finalLevel: number
): (boolean, RunState?)
	local state = statesByPlayer[player]
	if not state then
		return false, nil
	end
	if state.RunStatus ~= "Active" or state.IsSettled then
		return false, state
	end
	if expectedRunId ~= nil and state.RunId ~= expectedRunId then
		return false, state
	end

	local now = os.clock()
	state.IsSettled = true
	state.RunStatus = "Ended"
	state.Result = result
	state.EndReason = reason
	state.EndTime = now
	state.SurvivalTime = if state.StartTime > 0 then math.max(0, now - state.StartTime) else 0
	state.Level = math.max(1, math.floor(finalLevel))
	state.ActiveBossModel = nil

	return true, state
end

function RunStateService.ClearPlayer(player: Player)
	statesByPlayer[player] = nil
end

return RunStateService

--!strict
--[[
	PlayerProgressionService.luau
	Server-authoritative experience, level, and coin progression service for ArenaGear.

	Features:
	- Leveling curve: L1->2 = 20 XP, L2->3 = 35 XP, L3->4 = 50 XP, L4->5 = 65 XP (+15 per level).
	- Supports continuous multi-level-up without losing overflow XP.
	- Strictly isolated per-player progression state; clients can never spoof XP or levels.
	- Owns ReplicatedStorage.Remotes.ProgressionEvents (Server -> Client only).
	- Reserved PersistenceAdapter interface for future DataStore integration.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local SharedFolder = ReplicatedStorage:WaitForChild("Shared")
local ProgressionSharedFolder = SharedFolder:WaitForChild("Progression")
local ProgressionConfig = require(ProgressionSharedFolder:WaitForChild("ProgressionConfig") :: ModuleScript)

export type ProgressionSnapshot = ProgressionConfig.ProgressionSnapshot

export type PersistedProgressionData = {
	Level: number,
	XP: number,
	Coins: number,
}

export type PersistenceAdapter = {
	Load: (player: Player) -> PersistedProgressionData?,
	Save: (player: Player, data: PersistedProgressionData) -> (),
}

export type LevelUpHandler = (player: Player, newLevel: number, levelsGained: number) -> ()

type PlayerProgressionState = {
	Level: number,
	XP: number,
	RequiredXP: number,
	Coins: number,
	PendingUpgradeCount: number,
}

local PlayerProgressionService = {}

local isInitialized = false
local playerStates: { [Player]: PlayerProgressionState } = {}
local levelUpHandlers: { LevelUpHandler } = {}
local persistenceAdapter: PersistenceAdapter? = nil
local progressionRemote: RemoteEvent? = nil
local playerInCombatChecker: ((Player) -> boolean)? = nil

local function ensureProgressionRemote(): RemoteEvent
	if progressionRemote and progressionRemote.Parent then
		return progressionRemote
	end

	local folderName = ProgressionConfig.Remotes.FolderName
	local remoteFolder = ReplicatedStorage:FindFirstChild(folderName)
	if not remoteFolder or not remoteFolder:IsA("Folder") then
		local created = Instance.new("Folder")
		created.Name = folderName
		created.Parent = ReplicatedStorage
		remoteFolder = created
	end

	local eventName = ProgressionConfig.Remotes.ProgressionEventsName
	local existing = remoteFolder:FindFirstChild(eventName)
	if existing and existing:IsA("RemoteEvent") then
		progressionRemote = existing
		return existing
	end

	local remote = Instance.new("RemoteEvent")
	remote.Name = eventName
	remote.Parent = remoteFolder

	-- Strictly Server -> Client: reject any client attempts to forge progression state
	remote.OnServerEvent:Connect(function(player: Player)
		warn(`[PlayerProgressionService] Ignored unauthorized client call to {eventName} from {player.Name}`)
	end)

	progressionRemote = remote
	return remote
end

local function createDefaultState(): PlayerProgressionState
	local startLevel = ProgressionConfig.Leveling.StartingLevel
	return {
		Level = startLevel,
		XP = 0,
		RequiredXP = ProgressionConfig.GetRequiredXPForLevel(startLevel),
		Coins = 0,
		PendingUpgradeCount = 0,
	}
end

local function makeSnapshot(state: PlayerProgressionState): ProgressionSnapshot
	return {
		Level = state.Level,
		XP = state.XP,
		RequiredXP = state.RequiredXP,
		Coins = state.Coins,
		PendingUpgradeCount = state.PendingUpgradeCount,
	}
end

local function syncStateToClient(player: Player)
	local state = playerStates[player]
	if not state or not player.Parent then
		return
	end
	local remote = ensureProgressionRemote()
	remote:FireClient(player, {
		Type = "StateSync",
		State = makeSnapshot(state),
	})
end

local function registerPlayer(player: Player)
	if playerStates[player] then
		return
	end

	local state = createDefaultState()
	if persistenceAdapter then
		local ok, loaded = pcall(persistenceAdapter.Load, player)
		if ok and loaded then
			state.Level = math.max(1, math.floor(loaded.Level))
			state.XP = math.max(0, math.floor(loaded.XP))
			-- Hybrid Roguelite isolation: RunCoins ALWAYS start at 0 per run (never restored from permanent save)
			state.Coins = 0
			state.RequiredXP = ProgressionConfig.GetRequiredXPForLevel(state.Level)
		end
	end

	playerStates[player] = state
	-- Defer slightly so client UI controller finishes subscribing on join
	task.defer(function()
		syncStateToClient(player)
	end)
end

local function unregisterPlayer(player: Player)
	local state = playerStates[player]
	if state and persistenceAdapter then
		-- Hybrid Roguelite isolation: never persist RunCoins to permanent archive
		pcall(persistenceAdapter.Save, player, {
			Level = state.Level,
			XP = state.XP,
			Coins = 0,
		})
	end
	playerStates[player] = nil
end

function PlayerProgressionService.Init()
	if isInitialized then
		return
	end
	isInitialized = true

	ensureProgressionRemote()

	for _, player in ipairs(Players:GetPlayers()) do
		registerPlayer(player)
	end

	Players.PlayerAdded:Connect(registerPlayer)
	Players.PlayerRemoving:Connect(unregisterPlayer)

	print("[PlayerProgressionService] Initialized (L1->2=20 XP, +15 XP/level, continuous level-up enabled)")
end

function PlayerProgressionService.GetRemote(): RemoteEvent
	return ensureProgressionRemote()
end

function PlayerProgressionService.GetSnapshot(player: Player): ProgressionSnapshot
	local state = playerStates[player]
	if not state then
		registerPlayer(player)
		state = playerStates[player]
	end
	return makeSnapshot(state)
end

function PlayerProgressionService.SetPendingUpgradeCount(player: Player, count: number)
	local state = playerStates[player]
	if not state then
		return
	end
	state.PendingUpgradeCount = math.max(0, math.floor(count))
	syncStateToClient(player)
end

function PlayerProgressionService.SendToPlayer(player: Player, payload: ProgressionConfig.ProgressionRemotePayload)
	if not player.Parent then
		return
	end
	ensureProgressionRemote():FireClient(player, payload)
end

--[[
	Authoritatively grants XP and Coins to a player, handling single or continuous multi-level-ups
	without losing overflow XP. Returns (levelsGained, newLevel).
]]
function PlayerProgressionService.SetPlayerInCombatChecker(checker: ((Player) -> boolean)?)
	playerInCombatChecker = checker
end

function PlayerProgressionService.AddRewards(player: Player, xpAmount: number, coinAmount: number): (number, number)
	if not player.Parent then
		return 0, 1
	end
	if playerInCombatChecker and not playerInCombatChecker(player) then
		local existing = playerStates[player]
		return 0, if existing then existing.Level else 1
	end

	local state = playerStates[player]
	if not state then
		registerPlayer(player)
		state = playerStates[player]
	end

	local cleanXP = if xpAmount > 0 and xpAmount == xpAmount then math.floor(xpAmount) else 0
	local cleanCoins = if coinAmount > 0 and coinAmount == coinAmount then math.floor(coinAmount) else 0

	if cleanXP == 0 and cleanCoins == 0 then
		return 0, state.Level
	end

	state.Coins += cleanCoins
	state.XP += cleanXP

	local levelsGained = 0
	while state.XP >= state.RequiredXP do
		state.XP -= state.RequiredXP
		state.Level += 1
		state.RequiredXP = ProgressionConfig.GetRequiredXPForLevel(state.Level)
		levelsGained += 1
	end

	syncStateToClient(player)

	if levelsGained > 0 then
		PlayerProgressionService.SendToPlayer(player, {
			Type = "LevelUp",
			NewLevel = state.Level,
			LevelsGained = levelsGained,
		})

		for _, handler in ipairs(levelUpHandlers) do
			task.spawn(handler, player, state.Level, levelsGained)
		end
	end

	return levelsGained, state.Level
end

function PlayerProgressionService.AddExperience(player: Player, xpAmount: number): (number, number)
	return PlayerProgressionService.AddRewards(player, xpAmount, 0)
end

-- =============================================================================
-- Run-Scoped Economy API (Strictly RunCoins — never written to permanent profile)
-- =============================================================================

function PlayerProgressionService.GetRunCoins(player: Player): number
	local state = playerStates[player]
	if not state then
		registerPlayer(player)
		state = playerStates[player]
	end
	return state.Coins
end

function PlayerProgressionService.TrySpendRunCoins(player: Player, amount: number): boolean
	if amount < 0 or amount ~= amount then
		return false
	end
	local cost = math.floor(amount)
	if cost == 0 then
		return true
	end

	local state = playerStates[player]
	if not state then
		return false
	end
	if state.Coins < cost then
		return false
	end

	state.Coins -= cost
	syncStateToClient(player)
	return true
end

function PlayerProgressionService.AddRunCoins(player: Player, amount: number)
	if amount <= 0 or amount ~= amount or not player.Parent then
		return
	end
	if playerInCombatChecker and not playerInCombatChecker(player) then
		return
	end
	local state = playerStates[player]
	if not state then
		registerPlayer(player)
		state = playerStates[player]
	end
	state.Coins += math.floor(amount)
	syncStateToClient(player)
end

--[[
	Reserved Run-lifecycle reset hook (resets run-scoped Level, XP, and RunCoins for a new run).
]]
function PlayerProgressionService.ResetRunState(player: Player)
	if not player.Parent then
		return
	end
	playerStates[player] = createDefaultState()
	syncStateToClient(player)
end

function PlayerProgressionService.RegisterLevelUpHandler(handler: LevelUpHandler)
	table.insert(levelUpHandlers, handler)
end

function PlayerProgressionService.RegisterPersistenceAdapter(adapter: PersistenceAdapter)
	persistenceAdapter = adapter
end

function PlayerProgressionService.ExportPlayerData(player: Player): PersistedProgressionData?
	local state = playerStates[player]
	if not state then
		return nil
	end
	-- Hybrid Roguelite isolation: RunCoins are strictly run-scoped and exported as 0 for permanent saves
	return {
		Level = state.Level,
		XP = state.XP,
		Coins = 0,
	}
end

return PlayerProgressionService

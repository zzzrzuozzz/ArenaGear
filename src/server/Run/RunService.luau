--!strict
--[[
	RunService.luau
	Top-level server-authoritative Lobby & Run lifecycle orchestrator for ArenaGear (Stage 7.6).

	6-State Server-Authoritative Game State Machine per Player:
	  LoadingProfile -> Lobby -> StartingRun -> ActiveRun -> Settling -> ReturningToLobby -> Lobby

	Responsibilities:
	- Places newly joined players into the isolated 100x100 Lobby Plaza (never auto-starts combat on join).
	- Enforces server-side Lobby/ActiveRun isolation across PlayerSpawn, Combat, Targeting, EnemyAttack,
	  ExperienceDrop, and EquipmentShop services.
	- Strictly enforces single start, single end, single settlement, atomic state transitions, and clean teardown.
	- Orchestrates all existing formal reset APIs without touching internal tables or duplicating DataStore writes.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local SharedFolder = ReplicatedStorage:WaitForChild("Shared")
local RunSharedFolder = SharedFolder:WaitForChild("Run")
local RunConfig = require(RunSharedFolder:WaitForChild("RunConfig") :: ModuleScript)
local LobbySharedFolder = SharedFolder:WaitForChild("Lobby")
local LobbyConfig = require(LobbySharedFolder:WaitForChild("LobbyConfig") :: ModuleScript)
local CharacterSharedFolder = SharedFolder:WaitForChild("Character")
local CharacterConfig = require(CharacterSharedFolder:WaitForChild("CharacterConfig") :: ModuleScript)
local WeaponSharedFolder = SharedFolder:WaitForChild("Weapon")
local WeaponUnlockConfig = require(WeaponSharedFolder:WaitForChild("WeaponUnlockConfig") :: ModuleScript)
local AchievementSharedFolder = SharedFolder:WaitForChild("Achievement")
local AchievementConfig = require(AchievementSharedFolder:WaitForChild("AchievementConfig") :: ModuleScript)
local DebugSharedFolder = SharedFolder:WaitForChild("Debug")
local StateLogger = require(DebugSharedFolder:WaitForChild("StateLogger") :: ModuleScript)

local RunServerFolder = script.Parent :: Folder
local RunStateService = require(RunServerFolder:WaitForChild("RunStateService") :: ModuleScript)
local WaveService = require(RunServerFolder:WaitForChild("WaveService") :: ModuleScript)
local RunResultService = require(RunServerFolder:WaitForChild("RunResultService") :: ModuleScript)
local RunRewardService = require(RunServerFolder:WaitForChild("RunRewardService") :: ModuleScript)

local ServerFolder = RunServerFolder.Parent :: Folder
local ArenaFolder = ServerFolder:WaitForChild("Arena") :: Folder
local ArenaService = require(ArenaFolder:WaitForChild("ArenaService") :: ModuleScript)
local PlayerSpawnService = require(ArenaFolder:WaitForChild("PlayerSpawnService") :: ModuleScript)
local EnemySpawnService = require(ArenaFolder:WaitForChild("EnemySpawnService") :: ModuleScript)

local LobbyServerFolder = ServerFolder:WaitForChild("Lobby") :: Folder
local LobbyService = require(LobbyServerFolder:WaitForChild("LobbyService") :: ModuleScript)

local CombatFolder = ServerFolder:WaitForChild("Combat") :: Folder
local CombatService = require(CombatFolder:WaitForChild("CombatService") :: ModuleScript)
local WeaponService = require(CombatFolder:WaitForChild("WeaponService") :: ModuleScript)
local DamageService = require(CombatFolder:WaitForChild("DamageService") :: ModuleScript)
local EnemyStatusService = require(CombatFolder:WaitForChild("EnemyStatusService") :: ModuleScript)
local TargetingService = require(CombatFolder:WaitForChild("TargetingService") :: ModuleScript)
local EnemyAttackService = require(CombatFolder:WaitForChild("EnemyAttackService") :: ModuleScript)

local ProgressionFolder = ServerFolder:WaitForChild("Progression") :: Folder
local PlayerStatsService = require(ProgressionFolder:WaitForChild("PlayerStatsService") :: ModuleScript)
local PlayerProgressionService = require(ProgressionFolder:WaitForChild("PlayerProgressionService") :: ModuleScript)
local UpgradeService = require(ProgressionFolder:WaitForChild("UpgradeService") :: ModuleScript)
local ExperienceDropService = require(ProgressionFolder:WaitForChild("ExperienceDropService") :: ModuleScript)

local EquipmentFolder = ServerFolder:WaitForChild("Equipment") :: Folder
local EquipmentService = require(EquipmentFolder:WaitForChild("EquipmentService") :: ModuleScript)
local EquipmentShopService = require(EquipmentFolder:WaitForChild("EquipmentShopService") :: ModuleScript)

local ProfileFolder = ServerFolder:WaitForChild("Profile") :: Folder
local ProfileService = require(ProfileFolder:WaitForChild("ProfileService") :: ModuleScript)

local CharacterFolder = ServerFolder:WaitForChild("Character") :: Folder
local CharacterService = require(CharacterFolder:WaitForChild("CharacterService") :: ModuleScript)

local WeaponFolder = ServerFolder:WaitForChild("Weapon") :: Folder
local WeaponUnlockService = require(WeaponFolder:WaitForChild("WeaponUnlockService") :: ModuleScript)

local AchievementFolder = ServerFolder:WaitForChild("Achievement") :: Folder
local AchievementService = require(AchievementFolder:WaitForChild("AchievementService") :: ModuleScript)

local RunService = {}

local isInitialized = false
local runActionRemote: RemoteEvent? = nil
local playerGameStates: { [Player]: LobbyConfig.PlayerGameState } = {}
local pendingRewardCommitByPlayer: { [Player]: boolean } = {}
local transitionInProgress: { [Player]: boolean } = {}
local lastActionTime: { [Player]: number } = {}
local charConnections: { [Player]: RBXScriptConnection } = {}

local function ensureRunActionRemote(): RemoteEvent
	if runActionRemote and runActionRemote.Parent then
		return runActionRemote
	end

	local remotesFolder = ReplicatedStorage:FindFirstChild(RunConfig.Remotes.FolderName)
	if not remotesFolder then
		local created = Instance.new("Folder")
		created.Name = RunConfig.Remotes.FolderName
		created.Parent = ReplicatedStorage
		remotesFolder = created
	end

	local existing = remotesFolder:FindFirstChild(RunConfig.Remotes.RunActionRemoteName)
	if existing and existing:IsA("RemoteEvent") then
		runActionRemote = existing
		return existing
	end

	local remote = Instance.new("RemoteEvent")
	remote.Name = RunConfig.Remotes.RunActionRemoteName
	remote.Parent = remotesFolder
	runActionRemote = remote
	return remote
end

local function isPlayerInActiveCombat(player: Player): boolean
	return player.Parent ~= nil and playerGameStates[player] == "ActiveRun" and RunStateService.IsRunActive(player)
end

local function hasLivingCharacter(player: Player): boolean
	if not player.Parent then
		return false
	end
	local character = player.Character
	if not character or not character.Parent then
		return false
	end
	local humanoid = character:FindFirstChildOfClass("Humanoid")
	local root = character:FindFirstChild("HumanoidRootPart")
	return humanoid ~= nil and humanoid.Health > 0 and root ~= nil and root:IsA("BasePart")
end

local function logTransition(
	player: Player,
	oldState: string,
	newState: string,
	operation: string,
	result: "OK" | "Rejected" | "Failed" | "Recovered",
	errorCode: string?
)
	local st = RunStateService.GetState(player)
	StateLogger.Log({
		PlayerUserId = player.UserId,
		RunId = if st then st.RunId else 0,
		RunGuid = if st then st.RunGuid else "",
		OldState = oldState,
		NewState = newState,
		Operation = operation,
		Result = result,
		ErrorCode = errorCode,
	})
end

local function restorePlayerCharacter(player: Player, placeInLobby: boolean)
	if not player.Parent then
		return
	end

	local character = player.Character
	local humanoid = if character then character:FindFirstChildOfClass("Humanoid") else nil

	if not character or not character.Parent or not humanoid or humanoid.Health <= 0 then
		pcall(function()
			player:LoadCharacter()
		end)
		if not player.Parent then
			return
		end
		character = player.Character
		humanoid = if character then character:FindFirstChildOfClass("Humanoid") else nil
	end

	if character and character.Parent then
		local finalMaxHp = PlayerStatsService.GetFinalMaxHealth(player)
		local finalSpeed = PlayerStatsService.GetFinalMoveSpeed(player)
		if humanoid and humanoid.Parent then
			humanoid.MaxHealth = finalMaxHp
			humanoid.Health = finalMaxHp
			humanoid.WalkSpeed = finalSpeed
		end
		if placeInLobby then
			LobbyService.PlacePlayerInLobby(player)
		else
			PlayerSpawnService.RespawnPlayer(player)
		end
	end
end

local function clearRunEntitiesForPlayer(player: Player)
	local prevState = RunStateService.GetState(player)
	local prevRunId = if prevState then prevState.RunId else 0

	WaveService.StopWavesForRun(player)
	if prevRunId > 0 then
		EnemySpawnService.DespawnByRunId(prevRunId, player.UserId)
		ExperienceDropService.ClearDropsByRunId(prevRunId, player.UserId)
	end
	WeaponService.ClearProjectilesByPlayer(player)
	EnemyStatusService.ClearStatusesByPlayer(player)
	TargetingService.InvalidatePlayerTarget(player)
end

local function resetRunScopedGameplaySystems(player: Player)
	EquipmentShopService.ResetRunShop(player)
	EquipmentService.ResetRunEquipment(player)
	UpgradeService.ResetRunUpgrades(player)
	PlayerStatsService.ResetRunStats(player)
	PlayerProgressionService.ResetRunState(player)
end

function RunService.GetPlayerGameState(player: Player): LobbyConfig.PlayerGameState
	return playerGameStates[player] or "LoadingProfile"
end

--[[
	Read-only projection of permanent Profile + current GameState pushed to client over ProgressionEvents.
	NEVER mutates or writes back to DataStore.
]]
function RunService.SyncLobbyToClient(player: Player)
	if not player.Parent then
		return
	end

	local snapshot = ProfileService.GetProfileSnapshot(player)
	local gameState = RunService.GetPlayerGameState(player)
	local profileLoadStatus = ProfileService.GetDetailedLoadState(player)

	local unlockedAchCount = 0
	if snapshot then
		for achId, rec in pairs(snapshot.Achievements) do
			if AchievementConfig.IsValidId(achId) and rec.UnlockedAt > 0 then
				unlockedAchCount += 1
			end
		end
	end

	local payload: LobbyConfig.LobbySyncPayload = {
		Type = "LobbySync",
		GameState = gameState,
		ProfileLoadStatus = profileLoadStatus,
		Gems = if snapshot then snapshot.Gems else 0,
		ProfileWritable = ProfileService.CanSaveProfile(player),
		SelectedCharacter = if snapshot then snapshot.SelectedCharacter else CharacterConfig.DefaultCharacterId,
		SelectedWeapon = if snapshot then snapshot.SelectedWeapon else WeaponUnlockConfig.DefaultWeaponId,
		BestWave = if snapshot then snapshot.BestRun.Wave else 0,
		BestScore = if snapshot then snapshot.BestRun.Score else 0,
		BestSurvivalTime = if snapshot then snapshot.BestRun.SurvivalTime else 0,
		BestBossDefeated = if snapshot then snapshot.BestRun.BossDefeated else false,
		TotalRuns = if snapshot then snapshot.TotalRuns else 0,
		TotalWins = if snapshot then snapshot.TotalWins else 0,
		TotalKills = if snapshot then snapshot.TotalKills else 0,
		UnlockedCharactersCount = if snapshot then #snapshot.UnlockedCharacters else 1,
		TotalCharactersCount = #CharacterConfig.List,
		UnlockedWeaponsCount = if snapshot then #snapshot.UnlockedWeapons else 1,
		TotalWeaponsCount = #WeaponUnlockConfig.List,
		UnlockedAchievementsCount = unlockedAchCount,
		TotalAchievementsCount = #AchievementConfig.List,
		PendingRewardCommit = pendingRewardCommitByPlayer[player] == true,
	}

	PlayerProgressionService.SendToPlayer(player, payload)
	logTransition(player, gameState, profileLoadStatus, "LobbySyncSent", "OK", nil)
end

--[[
	Transitions a player cleanly into the isolated 100x100 Lobby Plaza.
	No enemies spawn, no combat runs, and all permanent growth systems are synced.
]]
function RunService.EnterLobby(player: Player): boolean
	if not player.Parent then
		return false
	end

	local oldState = RunService.GetPlayerGameState(player)
	playerGameStates[player] = "Lobby"
	clearRunEntitiesForPlayer(player)
	resetRunScopedGameplaySystems(player)

	-- Apply selected character stats once so Lobby HP/MoveSpeed stay consistent without stacking
	CharacterService.ApplySelectedCharacterToPlayer(player, true)
	WeaponUnlockService.ApplySelectedWeaponToPlayer(player)

	restorePlayerCharacter(player, true)
	if not player.Parent then
		return false
	end

	RunService.SyncLobbyToClient(player)
	CharacterService.SyncToClient(player)
	WeaponUnlockService.SyncToClient(player)
	AchievementService.SyncToClient(player)
	WaveService.PushHudSync(player)
	logTransition(player, oldState, "Lobby", "LobbyEntered", "OK", nil)
	return true
end

--[[
	Creates a fresh RunState (allocates a new monotonic RunId).
	Refuses to overwrite an Active Run unless it was ended/reset first.
]]
function RunService.CreateRun(player: Player): RunStateService.RunState?
	if not player.Parent then
		return nil
	end

	local current = RunStateService.GetState(player)
	if current and current.RunStatus == "Active" then
		warn(`[RunService] CreateRun rejected for {player.Name}: RunId={current.RunId} is still Active`)
		return current
	end

	return RunStateService.CreateFreshRun(player)
end

--[[
	Starts an Idle Run and launches Wave 1. Strictly prevents duplicate start.
]]
function RunService.StartRun(player: Player): boolean
	if not player.Parent then
		return false
	end
	if not hasLivingCharacter(player) then
		logTransition(player, RunService.GetPlayerGameState(player), RunService.GetPlayerGameState(player), "StartRun", "Failed", "CHARACTER_NOT_ALIVE")
		return false
	end

	local state = RunStateService.GetState(player)
	if not state or state.RunId <= 0 or state.RunStatus == "Ended" then
		state = RunService.CreateRun(player)
	end
	if not state then
		return false
	end

	local oldState = RunService.GetPlayerGameState(player)
	local activated, activeState = RunStateService.TryActivateRun(player)
	if not activated or not activeState then
		return false
	end

	-- Apply selected character multipliers & starting weapon strictly once at Run start (independent, never stacks)
	local charDef = CharacterService.ApplySelectedCharacterToPlayer(player, true)
	local weaponDef = WeaponUnlockService.ApplySelectedWeaponToPlayer(player)

	playerGameStates[player] = "ActiveRun"

	CharacterService.SyncToClient(player)
	WeaponUnlockService.SyncToClient(player)
	RunService.SyncLobbyToClient(player)

	WaveService.StartWavesForRun(player, activeState.RunId)
	WaveService.PushHudSync(player)
	logTransition(player, oldState, "ActiveRun", "StartRun", "OK", nil)
	print(
		`[RunService] Started RunId={activeState.RunId} for {player.Name} (Character={charDef.CharacterId}, Weapon={weaponDef.WeaponId})`
	)
	return true
end

--[[
	Formal Stage 7.6 entry point: transitions strictly from Lobby -> StartingRun -> ActiveRun.
	Server-held transition lock + atomic state guard prevent double-clicks or portal spam from spawning duplicate Runs.
]]
function RunService.StartRunFromLobby(player: Player): boolean
	if not player.Parent then
		return false
	end

	local currentState = RunService.GetPlayerGameState(player)
	if transitionInProgress[player] then
		logTransition(player, currentState, currentState, "StartRunFromLobby", "Rejected", "TRANSITION_BUSY")
		return false
	end

	if playerGameStates[player] ~= "Lobby" then
		logTransition(player, currentState, currentState, "StartRunFromLobby", "Rejected", "INVALID_STATE")
		RunService.SyncLobbyToClient(player)
		return false
	end

	local now = os.clock()
	local prev = lastActionTime[player] or 0
	if (now - prev) < LobbyConfig.Timings.ActionCooldownSeconds then
		logTransition(player, currentState, currentState, "StartRunFromLobby", "Rejected", "COOLDOWN")
		return false
	end
	lastActionTime[player] = now

	-- Atomic lock & state transition BEFORE any yield (e.g. LoadCharacter) so concurrent triggers are rejected
	transitionInProgress[player] = true
	playerGameStates[player] = "StartingRun"
	logTransition(player, "Lobby", "StartingRun", "StartRunFromLobby", "OK", nil)
	RunService.SyncLobbyToClient(player)

	local started = false
	local errorCode: string? = nil
	local ok, err = pcall(function()
		if not RunService.ResetRun(player) then
			errorCode = "RESET_RUN_FAILED"
			return
		end
		if not hasLivingCharacter(player) then
			errorCode = "CHARACTER_NOT_ALIVE"
			return
		end
		started = RunService.StartRun(player)
		if not started then
			errorCode = "START_RUN_FAILED"
		end
	end)

	-- Always release server transition lock regardless of success, error, or disconnect
	transitionInProgress[player] = nil

	if not ok then
		errorCode = "EXCEPTION"
		warn(`[RunService] Error in StartRunFromLobby for {player.Name}: {tostring(err)}`)
	end

	if not started and player.Parent then
		-- Roll back cleanly to Lobby so player is NEVER stuck in StartingRun
		logTransition(player, "StartingRun", "Lobby", "StartRunFromLobby", "Recovered", errorCode or "ROLLBACK")
		RunService.EnterLobby(player)
		return false
	end

	return started
end

--[[
	Ends an Active Run atomically (Victory or Defeat), cleans up run-scoped entities/modals,
	transitions to Settling, and pushes exactly one Settlement DTO to the client.
]]
function RunService.EndRun(
	player: Player,
	result: RunConfig.RunResultType,
	reason: string,
	expectedRunId: number?
): boolean
	local snap = PlayerProgressionService.GetSnapshot(player)
	local marked, state = RunStateService.TryMarkEnded(player, expectedRunId, result, reason, snap.Level)
	if not marked or not state then
		return false
	end

	local oldState = RunService.GetPlayerGameState(player)
	playerGameStates[player] = "Settling"
	local endedRunId = state.RunId

	-- Immediately halt wave runner & clean up run-scoped enemies, drops, projectiles, statuses, shop, and upgrade offers
	WaveService.StopWavesForRun(player)
	if endedRunId > 0 then
		EnemySpawnService.DespawnByRunId(endedRunId, player.UserId)
		ExperienceDropService.ClearDropsByRunId(endedRunId, player.UserId)
	end
	WeaponService.ClearProjectilesByPlayer(player)
	EnemyStatusService.ClearStatusesByPlayer(player)
	TargetingService.InvalidatePlayerTarget(player)
	EquipmentShopService.ResetRunShop(player)
	UpgradeService.ResetRunUpgrades(player)
	logTransition(player, oldState, "Settling", `EndRun({result})`, "OK", nil)

	-- Build authoritative single settlement & dispatch permanent Gems strictly once by RunGuid
	local settlement = RunResultService.BuildSettlementDTO(player, state)
	local runGuid = state.RunGuid
	local gemsEarned = settlement.GemsEarned

	local initialStatus, initialBalance = RunRewardService.DispatchPermanentRewards(
		player,
		state,
		settlement.Rewards,
		function(updatedStatus: RunConfig.RewardSaveStatus, updatedBalance: number)
			pendingRewardCommitByPlayer[player] = nil
			if not player.Parent then
				return
			end
			local statusPayload: RunConfig.RunRewardStatusPayload = {
				Type = "RunRewardStatus",
				RunGuid = runGuid,
				RewardStatus = updatedStatus,
				GemsEarned = gemsEarned,
				GemsBalance = updatedBalance,
			}
			PlayerProgressionService.SendToPlayer(player, statusPayload)
			CharacterService.SyncToClient(player)
			WeaponUnlockService.SyncToClient(player)
			AchievementService.OnRunSettled(player, state.SurvivalTime, state.Level)
			RunService.SyncLobbyToClient(player)
		end
	)

	if initialStatus == "Pending" then
		pendingRewardCommitByPlayer[player] = true
	else
		pendingRewardCommitByPlayer[player] = nil
	end

	settlement.RewardStatus = initialStatus
	settlement.GemsBalance = initialBalance
	settlement.Rewards.RewardStatus = initialStatus
	settlement.Rewards.GemsBalance = initialBalance
	settlement.Rewards.PermanentGemsGranted = (initialStatus == "Saved")

	WaveService.PushHudSync(player)
	CharacterService.SyncToClient(player)
	WeaponUnlockService.SyncToClient(player)
	AchievementService.OnRunSettled(player, state.SurvivalTime, state.Level)
	RunService.SyncLobbyToClient(player)

	if player.Parent then
		local payload: RunConfig.RunResultPayload = {
			Type = "RunResult",
			Settlement = settlement,
		}
		PlayerProgressionService.SendToPlayer(player, payload)
	end

	print(
		`[RunService] Ended RunId={endedRunId} (Guid={runGuid}) for {player.Name}: Result={settlement.Result}, Wave={state.CurrentWave}, Kills={state.KillCount}, Elites={state.EliteKillCount}, Boss={state.BossKillCount}, Time={string.format("%.1f", state.SurvivalTime)}s, GemsEarned={gemsEarned}, InitialRewardStatus={initialStatus}`
	)
	return true
end

--[[
	Formal Stage 7.6 return path: transitions strictly from Settling -> ReturningToLobby -> Lobby.
	Waits boundedly for any in-flight permanent Gems settlement, resets all run-scoped state,
	restores the character in the Lobby Plaza, and refreshes all permanent Lobby data.
]]
function RunService.ReturnToLobby(player: Player): boolean
	if not player.Parent then
		return false
	end

	local currentState = RunService.GetPlayerGameState(player)
	if transitionInProgress[player] then
		logTransition(player, currentState, currentState, "ReturnToLobby", "Rejected", "TRANSITION_BUSY")
		return false
	end

	if playerGameStates[player] ~= "Settling" then
		logTransition(player, currentState, currentState, "ReturnToLobby", "Rejected", "INVALID_STATE")
		RunService.SyncLobbyToClient(player)
		return false
	end

	local now = os.clock()
	local prev = lastActionTime[player] or 0
	if (now - prev) < LobbyConfig.Timings.ActionCooldownSeconds then
		logTransition(player, currentState, currentState, "ReturnToLobby", "Rejected", "COOLDOWN")
		return false
	end
	lastActionTime[player] = now

	transitionInProgress[player] = true
	playerGameStates[player] = "ReturningToLobby"
	logTransition(player, "Settling", "ReturningToLobby", "ReturnToLobby", "OK", nil)
	RunService.SyncLobbyToClient(player)

	local entered = false
	local ok, err = pcall(function()
		-- Bounded wait so permanent Gems commit finishes cleanly without ever hanging ReturningToLobby
		local waitStart = os.clock()
		while
			player.Parent
			and pendingRewardCommitByPlayer[player]
			and (os.clock() - waitStart) < LobbyConfig.Timings.ReturnToLobbySettlementWaitSeconds
		do
			task.wait(0.05)
		end

		if not player.Parent then
			return
		end

		entered = RunService.EnterLobby(player)
	end)

	transitionInProgress[player] = nil

	if not ok then
		warn(`[RunService] Error in ReturnToLobby for {player.Name}: {tostring(err)}`)
		if player.Parent then
			playerGameStates[player] = "Lobby"
			RunService.SyncLobbyToClient(player)
			logTransition(player, "ReturningToLobby", "Lobby", "ReturnToLobby", "Recovered", "EXCEPTION")
		end
		return false
	end

	if not entered and player.Parent then
		playerGameStates[player] = "Lobby"
		RunService.SyncLobbyToClient(player)
		logTransition(player, "ReturningToLobby", "Lobby", "ReturnToLobby", "Recovered", "ENTER_LOBBY_FALLBACK")
		return false
	end

	return true
end

--[[
	Resets ALL run-scoped state via official service reset APIs and prepares a fresh Idle Run.
	Never touches permanent DataStore or unrelated global configs.
]]
function RunService.ResetRun(player: Player): boolean
	if not player.Parent then
		return false
	end

	-- 1. Stop wave scheduler and clear enemies & drops belonging to this player's previous RunId
	clearRunEntitiesForPlayer(player)

	-- 2. Reset all run-scoped gameplay systems through official APIs
	resetRunScopedGameplaySystems(player)

	-- 3. Apply player's selected character & starting weapon cleanly (independent; never stacks) & create fresh RunId
	CharacterService.ApplySelectedCharacterToPlayer(player, false)
	WeaponUnlockService.ApplySelectedWeaponToPlayer(player)
	RunStateService.CreateFreshRun(player)

	-- 4. Restore full HP & center arena spawn position
	restorePlayerCharacter(player, false)

	-- Guard against player disconnecting while LoadCharacter() yielded
	if not player.Parent then
		return false
	end

	-- Re-apply full HP & weapon after character restore in case LoadCharacter spawned a brand new Humanoid
	CharacterService.ApplySelectedCharacterToPlayer(player, true)
	WeaponUnlockService.ApplySelectedWeaponToPlayer(player)
	return true
end

function RunService.GetRunState(player: Player): RunStateService.RunState?
	return RunStateService.GetState(player)
end

function RunService.IsRunActive(player: Player): boolean
	return isPlayerInActiveCombat(player)
end

local function bindPlayer(player: Player)
	RunStateService.EnsureState(player)
	playerGameStates[player] = "LoadingProfile"
	pendingRewardCommitByPlayer[player] = nil

	if charConnections[player] then
		charConnections[player]:Disconnect()
		charConnections[player] = nil
	end

	charConnections[player] = player.CharacterAdded:Connect(function(_character: Model)
		local state = RunService.GetPlayerGameState(player)
		if state == "Lobby" or state == "LoadingProfile" or state == "ReturningToLobby" or state == "Settling" then
			task.defer(function()
				if player.Parent and not isPlayerInActiveCombat(player) and playerGameStates[player] ~= "StartingRun" then
					LobbyService.PlacePlayerInLobby(player)
				end
			end)
		end
		WaveService.PushHudSync(player)
		RunService.SyncLobbyToClient(player)
	end)

	-- Push LoadingProfile state immediately so client displays Lobby loading shell instead of Combat HUD
	task.defer(function()
		if player.Parent then
			RunService.SyncLobbyToClient(player)
		end
	end)

	-- Bounded wait for DataStore permanent profile to load, then enter Lobby Plaza (NEVER auto-start Run!)
	task.spawn(function()
		local waitStart = os.clock()
		local maxWait = LobbyConfig.Timings.InitialProfileLoadWaitSeconds
		while
			player.Parent
			and ProfileService.GetLoadStatus(player) == "Loading"
			and (os.clock() - waitStart) < maxWait
		do
			task.wait(0.05)
		end

		if not player.Parent then
			return
		end

		-- Wait briefly for initial character spawn if Roblox is still constructing it
		local charWaitStart = os.clock()
		while player.Parent and not player.Character and (os.clock() - charWaitStart) < 3.0 do
			task.wait(0.05)
		end

		if not player.Parent then
			return
		end

		if playerGameStates[player] == "LoadingProfile" then
			RunService.EnterLobby(player)
		end
	end)
end

local function cleanupLeavingPlayer(player: Player)
	local prevState = RunService.GetPlayerGameState(player)
	clearRunEntitiesForPlayer(player)

	if charConnections[player] then
		charConnections[player]:Disconnect()
		charConnections[player] = nil
	end

	transitionInProgress[player] = nil
	playerGameStates[player] = nil
	pendingRewardCommitByPlayer[player] = nil
	lastActionTime[player] = nil
	RunStateService.ClearPlayer(player)
	StateLogger.Log({
		PlayerUserId = player.UserId,
		OldState = prevState,
		NewState = "Disconnected",
		Operation = "PlayerRemoving",
		Result = "OK",
		ErrorCode = "NONE",
	})
end

local function onRunAction(player: Player, rawAction: any)
	if typeof(rawAction) ~= "string" then
		logTransition(player, RunService.GetPlayerGameState(player), RunService.GetPlayerGameState(player), "RunAction", "Rejected", "INVALID_PAYLOAD")
		return
	end

	if rawAction == "RequestLobbySync" then
		RunService.SyncLobbyToClient(player)
		return
	end

	if rawAction == "StartRunFromLobby" then
		RunService.StartRunFromLobby(player)
		return
	end

	if rawAction == "ReturnToLobby" then
		RunService.ReturnToLobby(player)
		return
	end

	if rawAction == "RetryProfileLoad" then
		local cur = RunService.GetPlayerGameState(player)
		if cur ~= "Lobby" and cur ~= "LoadingProfile" then
			logTransition(player, cur, cur, "RetryProfileLoad", "Rejected", "INVALID_STATE")
			return
		end
		local startedRetry = ProfileService.RetryLoadProfile(player)
		logTransition(
			player,
			cur,
			cur,
			"RetryProfileLoad",
			if startedRetry then "OK" else "Rejected",
			if startedRetry then nil else "RETRY_NOT_ELIGIBLE"
		)
		RunService.SyncLobbyToClient(player)
		return
	end

	-- Strict Stage 7.7 A1 rule: Settling players must return to Lobby before starting a new Run
	if rawAction == "RestartRun" then
		local cur = RunService.GetPlayerGameState(player)
		logTransition(player, cur, cur, "RestartRun", "Rejected", "MUST_RETURN_TO_LOBBY")
		RunService.SyncLobbyToClient(player)
		return
	end

	logTransition(player, RunService.GetPlayerGameState(player), RunService.GetPlayerGameState(player), `RunAction({rawAction})`, "Rejected", "UNKNOWN_ACTION")
end

function RunService.Init()
	if isInitialized then
		return
	end
	isInitialized = true

	-- Ensure Lobby Plaza exists before binding spawn providers or players
	LobbyService.Init()

	-- Disable Stage 2 infinite test respawn; WaveService authoritatively drives combat spawning
	EnemySpawnService.SetAutoRespawn(false)

	-- Authoritative server-side spawn routing & Lobby/ActiveRun isolation across ALL combat & economy systems
	ArenaService.SetPlayerInArenaChecker(function(player: Player): boolean
		local gameState = playerGameStates[player]
		return gameState == "StartingRun" or gameState == "ActiveRun"
	end)
	PlayerSpawnService.SetPlayerSpawnCFrameProvider(function(player: Player): CFrame
		local gameState = playerGameStates[player]
		if gameState == "StartingRun" or gameState == "ActiveRun" then
			return PlayerSpawnService.GetPlayerSpawnCFrame()
		end
		return LobbyService.GetLobbySpawnCFrame()
	end)
	PlayerSpawnService.SetPlayerInCombatChecker(isPlayerInActiveCombat)
	CombatService.SetPlayerRunActiveChecker(isPlayerInActiveCombat)
	WeaponService.SetPlayerInCombatChecker(isPlayerInActiveCombat)
	DamageService.SetPlayerInCombatChecker(isPlayerInActiveCombat)
	TargetingService.SetPlayerInCombatChecker(isPlayerInActiveCombat)
	EnemyAttackService.SetPlayerInCombatChecker(isPlayerInActiveCombat)
	ExperienceDropService.SetPlayerInCombatChecker(isPlayerInActiveCombat)
	EquipmentShopService.SetPlayerInCombatChecker(isPlayerInActiveCombat)
	EquipmentService.SetPlayerInCombatChecker(isPlayerInActiveCombat)
	PlayerProgressionService.SetPlayerInCombatChecker(isPlayerInActiveCombat)
	UpgradeService.SetPlayerInCombatChecker(isPlayerInActiveCombat)
	LobbyService.SetPlayerInLobbyChecker(function(player: Player): boolean
		return player.Parent ~= nil and playerGameStates[player] == "Lobby"
	end)

	-- Route central Lobby magic portal triggers cleanly to StartRunFromLobby
	LobbyService.RegisterPortalTriggeredHandler(function(player: Player)
		RunService.StartRunFromLobby(player)
	end)

	-- Refresh Lobby UI snapshot (or finish LoadingProfile -> Lobby transition) as soon as permanent DataStore profile finishes loading
	ProfileService.RegisterProfileLoadedHandler(function(player: Player)
		if not player.Parent then
			return
		end
		if playerGameStates[player] == "LoadingProfile" then
			RunService.EnterLobby(player)
		else
			RunService.SyncLobbyToClient(player)
			CharacterService.SyncToClient(player)
			WeaponUnlockService.SyncToClient(player)
			AchievementService.SyncToClient(player)
		end
	end)

	RunStateService.Init()
	WaveService.Init()
	RunResultService.Init(function(
		player: Player,
		result: RunConfig.RunResultType,
		reason: string,
		expectedRunId: number?
	)
		RunService.EndRun(player, result, reason, expectedRunId)
	end)

	local remote = ensureRunActionRemote()
	remote.OnServerEvent:Connect(onRunAction)

	for _, player in ipairs(Players:GetPlayers()) do
		bindPlayer(player)
	end
	Players.PlayerAdded:Connect(bindPlayer)
	Players.PlayerRemoving:Connect(cleanupLeavingPlayer)

	print(
		"[RunService] Initialized (Stage 7.6 6-state Lobby/Run lifecycle, server-side combat isolation & Settlement pipeline)"
	)
end

-- Studio verification helpers (server-only)
function RunService.DebugJumpToWave(player: Player, waveNumber: number): boolean
	return WaveService.DebugJumpToWave(player, waveNumber)
end

function RunService.DebugSpawnBoss(player: Player): boolean
	return WaveService.DebugSpawnBoss(player)
end

return RunService

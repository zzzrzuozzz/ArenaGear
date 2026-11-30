--!strict
--[[
	ProfileService.luau
	Server-authoritative Permanent Player Profile & DataStore persistence service for ArenaGear (Stage 7.2).

	Security & Persistence Guarantees:
	- Uses DataStoreService:UpdateAsync exclusively (zero SetAsync calls).
	- ALL UpdateAsync transform callbacks are 100% PURE (no external state mutation, no RemoteEvents,
	  no side effects; fully safe under arbitrary Roblox UpdateAsync callback retries).
	- Session lock (ServerId + LockToken + UpdatedAt) prevents concurrent multi-server writes.
	- Load failure enters read-only fallback mode (CanSave = false, IsFallback = true) so a failed
	  load can NEVER overwrite an existing player's archive or grant permanent rewards.
	- Run settlement uses atomic two-phase commit:
	  1. Synchronously returns Pending (or ReadOnly / Saved if already settled).
	  2. Commits Gems + TotalRuns/TotalWins/TotalKills/TotalPlayTime/BestRun + Meta.SettledRunGuids
	     in ONE atomic UpdateAsync transaction.
	  3. Reports Saved ONLY after UpdateAsync succeeds; on failure reports Failed (never lies Saved)
	     and queues safe retry while session remains valid & locked.
	- Saves & releases lock on PlayerRemoving and game:BindToClose; never writes to released/invalid sessions.
	- Strictly isolated from run-scoped Coins, Level, XP, Equipment, and Upgrades.
]]

local DataStoreService = game:GetService("DataStoreService")
local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RobloxRunService = game:GetService("RunService")

local SharedFolder = ReplicatedStorage:WaitForChild("Shared")
local ProfileSharedFolder = SharedFolder:WaitForChild("Profile")
local ProfileConfig = require(ProfileSharedFolder:WaitForChild("ProfileConfig") :: ModuleScript)
local RunSharedFolder = SharedFolder:WaitForChild("Run")
local RunConfig = require(RunSharedFolder:WaitForChild("RunConfig") :: ModuleScript)
local AchievementSharedFolder = SharedFolder:WaitForChild("Achievement")
local AchievementConfig = require(AchievementSharedFolder:WaitForChild("AchievementConfig") :: ModuleScript)
local DebugSharedFolder = SharedFolder:WaitForChild("Debug")
local StateLogger = require(DebugSharedFolder:WaitForChild("StateLogger") :: ModuleScript)

local ProfileServerFolder = script.Parent :: Folder
local ProfileMigration = require(ProfileServerFolder:WaitForChild("ProfileMigration") :: ModuleScript)

local ServerFolder = ProfileServerFolder.Parent :: Folder
local RunServerFolder = ServerFolder:WaitForChild("Run") :: Folder
local RunStateService = require(RunServerFolder:WaitForChild("RunStateService") :: ModuleScript)
local RunRewardService = require(RunServerFolder:WaitForChild("RunRewardService") :: ModuleScript)

export type ProfileData = ProfileConfig.ProfileData
export type BestRunRecord = ProfileConfig.BestRunRecord
export type LoadStatus = ProfileConfig.LoadStatus
export type DetailedLoadState = "Loading" | "Loaded" | "ReadOnly" | "Failed"
export type RewardSaveStatus = RunConfig.RewardSaveStatus
export type AchievementClaimSaveStatus = AchievementConfig.AchievementClaimSaveStatus
export type SettlementStatusCallback = (status: RewardSaveStatus, newGemsBalance: number) -> ()
export type AchievementClaimStatusCallback = (status: AchievementClaimSaveStatus, newGemsBalance: number) -> ()

type RunSettlementCommit = {
	RunGuid: string,
	GemsEarned: number,
	Result: string,
	Wave: number,
	SurvivalTime: number,
	Kills: number,
	EliteKills: number,
	BossDefeated: boolean,
	Score: number,
	Level: number,
	AchievedAt: number,
}

type FailedSettlementEntry = {
	Commit: RunSettlementCommit,
	OnStatusUpdated: SettlementStatusCallback?,
}

type PlayerProfileSession = {
	Player: Player,
	UserId: number,
	Key: string,
	LockToken: string,
	LoadStatus: LoadStatus,
	FailureKind: "None" | "DataStoreUnavailable" | "LoadFailed" | "LockLost",
	CanSave: boolean,
	IsFallback: boolean,
	IsRetrying: boolean,
	Profile: ProfileData,
	SettledRunGuids: { string },
	SettledRunGuidSet: { [string]: boolean },
	PendingSettlementGuids: { [string]: boolean },
	PendingAchievementClaims: { [string]: boolean },
	FailedSettlements: { [string]: FailedSettlementEntry },
	MutationSeq: number,
	Dirty: boolean,
	IsSaving: boolean,
	IsPurchasing: boolean,
	SaveQueued: boolean,
	PendingRelease: boolean,
	Leaving: boolean,
	Released: boolean,
	LastSaveTime: number,
}

export type ProfileLoadedHandler = (player: Player) -> ()

local ProfileService = {}

local SERVER_ID = if game.JobId ~= "" then game.JobId else `Studio_{HttpService:GenerateGUID(false)}`
local MAX_SAVE_WAIT_SECONDS = 12.0

local isInitialized = false
local isShuttingDown = false
local dataStore: DataStore? = nil
local dataStoreInitAttempted = false
local sessions: { [Player]: PlayerProfileSession } = {}
local profileLoadedHandlers: { ProfileLoadedHandler } = {}

local function getDataStore(): DataStore?
	if dataStore then
		return dataStore
	end
	if dataStoreInitAttempted then
		return nil
	end
	dataStoreInitAttempted = true

	local ok, result = pcall(function()
		return DataStoreService:GetDataStore(ProfileConfig.DataStore.StoreName)
	end)
	if ok and result then
		dataStore = result :: DataStore
		return dataStore
	end

	warn(
		`[ProfileService] DataStore unavailable (Studio API Services disabled or unpublished place): {tostring(result)}. Running in read-only fallback mode (writes blocked).`
	)
	return nil
end

local function makeKey(userId: number): string
	return `{ProfileConfig.DataStore.KeyPrefix}{userId}`
end

local function buildGuidSet(list: { string }): { [string]: boolean }
	local set: { [string]: boolean } = {}
	for _, guid in ipairs(list) do
		set[guid] = true
	end
	return set
end

-- Pure helper: merges persisted and local SettledRunGuids without duplicates, bounded to MaxSettledRunGuids
local function mergeSettledRunGuids(persisted: { string }, localList: { string }): { string }
	local merged: { string } = {}
	local seen: { [string]: boolean } = {}

	for _, guid in ipairs(persisted) do
		if typeof(guid) == "string" and #guid > 0 and not seen[guid] then
			seen[guid] = true
			table.insert(merged, guid)
		end
	end
	for _, guid in ipairs(localList) do
		if typeof(guid) == "string" and #guid > 0 and not seen[guid] then
			seen[guid] = true
			table.insert(merged, guid)
		end
	end

	local maxKeep = ProfileConfig.DataStore.MaxSettledRunGuids
	while #merged > maxKeep do
		table.remove(merged, 1)
	end
	return merged
end

-- Pure helper: determines whether candidate BestRunRecord beats current BestRunRecord
local function isBetterRun(candidate: BestRunRecord, current: BestRunRecord): boolean
	if current.AchievedAt == 0 and current.Score == 0 and current.Wave == 0 and current.SurvivalTime == 0 then
		return true
	end
	if candidate.BossDefeated ~= current.BossDefeated then
		return candidate.BossDefeated
	end
	if candidate.Score ~= current.Score then
		return candidate.Score > current.Score
	end
	if candidate.Wave ~= current.Wave then
		return candidate.Wave > current.Wave
	end
	if candidate.SurvivalTime ~= current.SurvivalTime then
		return candidate.SurvivalTime > current.SurvivalTime
	end
	return candidate.Kills > current.Kills
end

-- Pure helper: returns true iff existingRaw holds an active SessionLock owned by another token
local function isLockHeldByOther(rawMeta: any, myLockToken: string, nowUnix: number): boolean
	if typeof(rawMeta) ~= "table" then
		return false
	end
	local lock = (rawMeta :: { [string]: any }).SessionLock
	if typeof(lock) ~= "table" then
		return false
	end
	local lockTable = lock :: { [string]: any }
	local token = lockTable.LockToken
	if typeof(token) ~= "string" or token == "" or token == myLockToken then
		return false
	end

	local updatedAt = if typeof(lockTable.UpdatedAt) == "number" then lockTable.UpdatedAt else 0
	local age = nowUnix - updatedAt
	if age >= 0 and age < ProfileConfig.DataStore.SessionLockTimeoutSeconds then
		return true
	end
	return false
end

-- Pure helper: returns true iff existingRaw holds ANY non-empty SessionLock with a different token
local function isLockStolen(existingRaw: any, myLockToken: string): boolean
	if typeof(existingRaw) ~= "table" then
		return false
	end
	local existingMeta = (existingRaw :: { [string]: any }).Meta
	if typeof(existingMeta) ~= "table" then
		return false
	end
	local existingLock = (existingMeta :: { [string]: any }).SessionLock
	if typeof(existingLock) ~= "table" then
		return false
	end
	local existingToken = (existingLock :: { [string]: any }).LockToken
	return typeof(existingToken) == "string" and existingToken ~= "" and existingToken ~= myLockToken
end

-- =============================================================================
-- Pure UpdateAsync Transform Builders (Zero External Side Effects)
-- =============================================================================

local function makeLoadTransform(serverId: string, lockToken: string): (any) -> any
	return function(existingRaw: any): any
		-- Never overwrite corrupted non-table DataStore payloads
		if existingRaw ~= nil and typeof(existingRaw) ~= "table" then
			return nil
		end

		local nowUnix = os.time()
		if typeof(existingRaw) == "table" then
			local existingMeta = (existingRaw :: { [string]: any }).Meta
			if isLockHeldByOther(existingMeta, lockToken, nowUnix) then
				return nil
			end
		end

		local doc, _wasMigrated = ProfileMigration.MigrateAndSanitize(existingRaw)
		doc.Meta.SessionLock = {
			ServerId = serverId,
			LockToken = lockToken,
			UpdatedAt = nowUnix,
		}
		doc.Meta.LastSavedAt = nowUnix
		return doc
	end
end

local function makeSaveTransform(
	serverId: string,
	lockToken: string,
	profileSnapshot: ProfileData,
	guidsSnapshot: { string },
	shouldRelease: boolean
): (any) -> any
	return function(existingRaw: any): any
		if isLockStolen(existingRaw, lockToken) then
			return nil
		end

		local persistedDoc, _ = ProfileMigration.MigrateAndSanitize(existingRaw)
		local mergedGuids = mergeSettledRunGuids(persistedDoc.Meta.SettledRunGuids, guidsSnapshot)
		local nowUnix = os.time()

		local nextDoc: ProfileConfig.StoredProfileDocument = {
			Profile = ProfileMigration.DeepCopyProfile(profileSnapshot),
			Meta = {
				SessionLock = if shouldRelease
					then nil
					else {
						ServerId = serverId,
						LockToken = lockToken,
						UpdatedAt = nowUnix,
					},
				SettledRunGuids = mergedGuids,
				LastSavedAt = nowUnix,
			},
		}
		return nextDoc
	end
end

local function makeRunSettlementTransform(
	serverId: string,
	lockToken: string,
	baseProfileSnapshot: ProfileData,
	baseGuidsSnapshot: { string },
	commit: RunSettlementCommit
): (any) -> any
	return function(existingRaw: any): any
		-- 1. Verify SessionLock ownership purely from existingRaw
		if isLockStolen(existingRaw, lockToken) then
			return nil
		end

		-- 2. Inspect persisted SettledRunGuids inside DataStore (survives retries & reconnects)
		local persistedDoc, _ = ProfileMigration.MigrateAndSanitize(existingRaw)
		local mergedGuids = mergeSettledRunGuids(persistedDoc.Meta.SettledRunGuids, baseGuidsSnapshot)
		local nowUnix = os.time()

		-- 3. Persisted idempotency guard: if RunGuid already exists in DataStore, DO NOT grant again!
		if table.find(mergedGuids, commit.RunGuid) ~= nil then
			return {
				Profile = ProfileMigration.DeepCopyProfile(persistedDoc.Profile),
				Meta = {
					SessionLock = {
						ServerId = serverId,
						LockToken = lockToken,
						UpdatedAt = nowUnix,
					},
					SettledRunGuids = mergedGuids,
					LastSavedAt = nowUnix,
				},
			}
		end

		-- 4. Atomically apply Gems + lifetime stats + BestRun + SettledRunGuids in ONE transaction
		local nextProfile = ProfileMigration.DeepCopyProfile(baseProfileSnapshot)
		nextProfile.Gems += commit.GemsEarned
		nextProfile.TotalRuns += 1
		if commit.Result == "Victory" then
			nextProfile.TotalWins += 1
		end
		nextProfile.TotalKills += commit.Kills
		nextProfile.TotalPlayTime += commit.SurvivalTime
		nextProfile.AchievementStats.BestSurvivalTime = math.max(
			nextProfile.AchievementStats.BestSurvivalTime,
			commit.SurvivalTime
		)
		nextProfile.AchievementStats.BestRunLevel = math.max(
			nextProfile.AchievementStats.BestRunLevel,
			commit.Level
		)

		local candidateBest: BestRunRecord = {
			Result = commit.Result,
			Wave = commit.Wave,
			SurvivalTime = commit.SurvivalTime,
			Kills = commit.Kills,
			EliteKills = commit.EliteKills,
			BossDefeated = commit.BossDefeated,
			Score = commit.Score,
			Level = commit.Level,
			AchievedAt = commit.AchievedAt,
		}
		if isBetterRun(candidateBest, nextProfile.BestRun) then
			nextProfile.BestRun = candidateBest
		end

		table.insert(mergedGuids, commit.RunGuid)
		local maxKeep = ProfileConfig.DataStore.MaxSettledRunGuids
		while #mergedGuids > maxKeep do
			table.remove(mergedGuids, 1)
		end

		local nextDoc: ProfileConfig.StoredProfileDocument = {
			Profile = nextProfile,
			Meta = {
				SessionLock = {
					ServerId = serverId,
					LockToken = lockToken,
					UpdatedAt = nowUnix,
				},
				SettledRunGuids = mergedGuids,
				LastSavedAt = nowUnix,
			},
		}
		return nextDoc
	end
end

local function makeCharacterPurchaseTransform(
	serverId: string,
	lockToken: string,
	baseProfileSnapshot: ProfileData,
	baseGuidsSnapshot: { string },
	characterId: string,
	cost: number
): (any) -> any
	return function(existingRaw: any): any
		if isLockStolen(existingRaw, lockToken) then
			return nil
		end

		local persistedDoc, _ = ProfileMigration.MigrateAndSanitize(existingRaw)
		local mergedGuids = mergeSettledRunGuids(persistedDoc.Meta.SettledRunGuids, baseGuidsSnapshot)
		local nowUnix = os.time()

		-- Persisted idempotency guard: if already unlocked in DataStore, never deduct Gems twice
		if table.find(persistedDoc.Profile.UnlockedCharacters, characterId) ~= nil then
			return {
				Profile = ProfileMigration.DeepCopyProfile(persistedDoc.Profile),
				Meta = {
					SessionLock = {
						ServerId = serverId,
						LockToken = lockToken,
						UpdatedAt = nowUnix,
					},
					SettledRunGuids = mergedGuids,
					LastSavedAt = nowUnix,
				},
			}
		end

		local nextProfile = ProfileMigration.DeepCopyProfile(baseProfileSnapshot)
		if table.find(nextProfile.UnlockedCharacters, characterId) ~= nil then
			return nil
		end
		if nextProfile.Gems < cost then
			return nil
		end

		-- Atomic transaction: deduct Gems AND append characterId to UnlockedCharacters together
		nextProfile.Gems -= cost
		table.insert(nextProfile.UnlockedCharacters, characterId)

		local nextDoc: ProfileConfig.StoredProfileDocument = {
			Profile = nextProfile,
			Meta = {
				SessionLock = {
					ServerId = serverId,
					LockToken = lockToken,
					UpdatedAt = nowUnix,
				},
				SettledRunGuids = mergedGuids,
				LastSavedAt = nowUnix,
			},
		}
		return nextDoc
	end
end

local function makeWeaponPurchaseTransform(
	serverId: string,
	lockToken: string,
	baseProfileSnapshot: ProfileData,
	baseGuidsSnapshot: { string },
	weaponId: string,
	cost: number
): (any) -> any
	return function(existingRaw: any): any
		if isLockStolen(existingRaw, lockToken) then
			return nil
		end

		local persistedDoc, _ = ProfileMigration.MigrateAndSanitize(existingRaw)
		local mergedGuids = mergeSettledRunGuids(persistedDoc.Meta.SettledRunGuids, baseGuidsSnapshot)
		local nowUnix = os.time()

		-- Persisted idempotency guard: if already unlocked in DataStore, never deduct Gems twice
		if table.find(persistedDoc.Profile.UnlockedWeapons, weaponId) ~= nil then
			return {
				Profile = ProfileMigration.DeepCopyProfile(persistedDoc.Profile),
				Meta = {
					SessionLock = {
						ServerId = serverId,
						LockToken = lockToken,
						UpdatedAt = nowUnix,
					},
					SettledRunGuids = mergedGuids,
					LastSavedAt = nowUnix,
				},
			}
		end

		local nextProfile = ProfileMigration.DeepCopyProfile(baseProfileSnapshot)
		if table.find(nextProfile.UnlockedWeapons, weaponId) ~= nil then
			return nil
		end
		if nextProfile.Gems < cost then
			return nil
		end

		-- Atomic transaction: deduct Gems AND append weaponId to UnlockedWeapons together
		nextProfile.Gems -= cost
		table.insert(nextProfile.UnlockedWeapons, weaponId)

		local nextDoc: ProfileConfig.StoredProfileDocument = {
			Profile = nextProfile,
			Meta = {
				SessionLock = {
					ServerId = serverId,
					LockToken = lockToken,
					UpdatedAt = nowUnix,
				},
				SettledRunGuids = mergedGuids,
				LastSavedAt = nowUnix,
			},
		}
		return nextDoc
	end
end

local function makeAchievementClaimTransform(
	serverId: string,
	lockToken: string,
	baseProfileSnapshot: ProfileData,
	baseGuidsSnapshot: { string },
	achievementId: string,
	rewardGems: number
): (any) -> any
	return function(existingRaw: any): any
		if isLockStolen(existingRaw, lockToken) then
			return nil
		end

		local persistedDoc, _ = ProfileMigration.MigrateAndSanitize(existingRaw)
		local mergedGuids = mergeSettledRunGuids(persistedDoc.Meta.SettledRunGuids, baseGuidsSnapshot)
		local nowUnix = os.time()

		-- Persisted idempotency guard: if ALREADY claimed in DataStore, NEVER grant Gems a second time!
		local persistedAch = persistedDoc.Profile.Achievements[achievementId]
		if persistedAch and persistedAch.RewardClaimed then
			return {
				Profile = ProfileMigration.DeepCopyProfile(persistedDoc.Profile),
				Meta = {
					SessionLock = {
						ServerId = serverId,
						LockToken = lockToken,
						UpdatedAt = nowUnix,
					},
					SettledRunGuids = mergedGuids,
					LastSavedAt = nowUnix,
				},
			}
		end

		local nextProfile = ProfileMigration.DeepCopyProfile(baseProfileSnapshot)
		local existingRec = nextProfile.Achievements[achievementId]
		local unlockedAt = if existingRec and existingRec.UnlockedAt > 0 then existingRec.UnlockedAt else nowUnix

		-- Atomic transaction: grant Gems AND mark RewardClaimed = true inside ONE UpdateAsync
		nextProfile.Gems += rewardGems
		nextProfile.Achievements[achievementId] = {
			UnlockedAt = unlockedAt,
			RewardClaimed = true,
			ClaimedAt = nowUnix,
		}

		local nextDoc: ProfileConfig.StoredProfileDocument = {
			Profile = nextProfile,
			Meta = {
				SessionLock = {
					ServerId = serverId,
					LockToken = lockToken,
					UpdatedAt = nowUnix,
				},
				SettledRunGuids = mergedGuids,
				LastSavedAt = nowUnix,
			},
		}
		return nextDoc
	end
end

-- =============================================================================
-- Atomic Run Settlement Commit (Two-Phase: Pending -> Saved | Failed)
-- =============================================================================

local function commitRunSettlement(
	session: PlayerProfileSession,
	commit: RunSettlementCommit,
	onStatusUpdated: SettlementStatusCallback?
): RewardSaveStatus
	-- Never write to released, failed-load, or fallback profiles
	if not session.CanSave or session.IsFallback or session.LoadStatus ~= "Loaded" or session.Released then
		session.PendingSettlementGuids[commit.RunGuid] = nil
		if onStatusUpdated then
			task.spawn(onStatusUpdated, "ReadOnly", session.Profile.Gems)
		end
		return "ReadOnly"
	end

	local store = getDataStore()
	if not store then
		session.PendingSettlementGuids[commit.RunGuid] = nil
		if onStatusUpdated then
			task.spawn(onStatusUpdated, "ReadOnly", session.Profile.Gems)
		end
		return "ReadOnly"
	end

	-- Serialize with any active save on this session (bounded wait prevents indefinite stall)
	local saveWaitStart = os.clock()
	while session.IsSaving and not session.Released and (os.clock() - saveWaitStart) < MAX_SAVE_WAIT_SECONDS do
		task.wait(0.05)
	end

	-- Re-verify session is still valid & locked after waiting
	if session.IsSaving or not session.CanSave or session.Released or session.LoadStatus ~= "Loaded" then
		session.PendingSettlementGuids[commit.RunGuid] = nil
		if onStatusUpdated then
			task.spawn(onStatusUpdated, "Failed", session.Profile.Gems)
		end
		return "Failed"
	end

	-- Already settled while waiting
	if session.SettledRunGuidSet[commit.RunGuid] then
		session.PendingSettlementGuids[commit.RunGuid] = nil
		if onStatusUpdated then
			task.spawn(onStatusUpdated, "Saved", session.Profile.Gems)
		end
		return "Saved"
	end

	session.IsSaving = true

	local cfg = ProfileConfig.DataStore
	local baseProfileSnapshot = ProfileMigration.DeepCopyProfile(session.Profile)
	local baseGuidsSnapshot = table.clone(session.SettledRunGuids)
	local baseGems = baseProfileSnapshot.Gems
	local baseSeq = session.MutationSeq

	local finalStatus: RewardSaveStatus = "Failed"
	local committedDoc: ProfileConfig.StoredProfileDocument? = nil
	local lockWasLost = false

	for attempt = 1, cfg.MaxSaveRetries do
		local transform = makeRunSettlementTransform(
			SERVER_ID,
			session.LockToken,
			baseProfileSnapshot,
			baseGuidsSnapshot,
			commit
		)

		local ok, result = pcall(function()
			return store:UpdateAsync(session.Key, transform)
		end)

		if ok then
			if typeof(result) == "table" then
				local doc = result :: ProfileConfig.StoredProfileDocument
				if doc.Profile and doc.Meta and table.find(doc.Meta.SettledRunGuids, commit.RunGuid) ~= nil then
					committedDoc = doc
					finalStatus = "Saved"
					break
				end
			else
				-- Transform returned nil -> SessionLock was stolen by another server
				lockWasLost = true
				finalStatus = "Failed"
				break
			end
		else
			warn(
				`[ProfileService] Settlement commit attempt {attempt}/{cfg.MaxSaveRetries} failed for {session.Player.Name} (RunGuid={commit.RunGuid}): {tostring(result)}`
			)
		end

		if attempt < cfg.MaxSaveRetries and session.CanSave and not session.Released then
			local backoff = cfg.RetryBaseDelaySeconds * (2 ^ (attempt - 1))
			task.wait(backoff)
		end
	end

	if lockWasLost then
		session.CanSave = false
		session.FailureKind = "LockLost"
		warn(
			`[ProfileService] Aborted settlement commit for {session.Player.Name} (RunGuid={commit.RunGuid}): SessionLock stolen. Switched to read-only.`
		)
	elseif finalStatus == "Saved" and committedDoc and not session.Released then
		-- Merge ONLY the atomically settled fields so concurrent Codex kills / Achievement unlocks during yield are preserved
		local concurrentGemsDelta = session.Profile.Gems - baseGems
		session.Profile.Gems = math.max(0, committedDoc.Profile.Gems + concurrentGemsDelta)
		session.Profile.TotalRuns = committedDoc.Profile.TotalRuns
		session.Profile.TotalWins = committedDoc.Profile.TotalWins
		session.Profile.TotalKills = committedDoc.Profile.TotalKills
		session.Profile.TotalPlayTime = committedDoc.Profile.TotalPlayTime
		if isBetterRun(committedDoc.Profile.BestRun, session.Profile.BestRun) then
			session.Profile.BestRun = ProfileMigration.DeepCopyProfile(committedDoc.Profile).BestRun
		end
		session.Profile.AchievementStats.BestSurvivalTime = math.max(
			session.Profile.AchievementStats.BestSurvivalTime,
			committedDoc.Profile.AchievementStats.BestSurvivalTime
		)
		session.Profile.AchievementStats.BestRunLevel = math.max(
			session.Profile.AchievementStats.BestRunLevel,
			committedDoc.Profile.AchievementStats.BestRunLevel
		)

		session.SettledRunGuids = table.clone(committedDoc.Meta.SettledRunGuids)
		session.SettledRunGuidSet = buildGuidSet(session.SettledRunGuids)
		session.LastSaveTime = os.clock()
		session.FailedSettlements[commit.RunGuid] = nil

		if session.MutationSeq == baseSeq then
			session.Dirty = false
		else
			session.Dirty = true
		end

		print(
			`[ProfileService] Atomically SAVED RunGuid={commit.RunGuid} for {session.Player.Name}: +{commit.GemsEarned} Gems (balance={session.Profile.Gems}, Runs={session.Profile.TotalRuns}, Wins={session.Profile.TotalWins}, Kills={session.Profile.TotalKills})`
		)
	else
		-- Save failed transiently: DO NOT mark as settled and DO NOT inflate memory balance; queue safe retry
		if session.CanSave and not session.Released then
			session.FailedSettlements[commit.RunGuid] = {
				Commit = commit,
				OnStatusUpdated = onStatusUpdated,
			}
		end
		warn(
			`[ProfileService] Settlement commit FAILED after retries for {session.Player.Name} (RunGuid={commit.RunGuid}); queued for safe retry.`
		)
	end

	session.PendingSettlementGuids[commit.RunGuid] = nil
	session.IsSaving = false

	if onStatusUpdated then
		task.spawn(onStatusUpdated, finalStatus, session.Profile.Gems)
	end

	return finalStatus
end

local function retryFailedSettlements(session: PlayerProfileSession)
	if not session.CanSave or session.Released or session.LoadStatus ~= "Loaded" then
		return
	end

	local pendingList: { FailedSettlementEntry } = {}
	for _, entry in pairs(session.FailedSettlements) do
		table.insert(pendingList, entry)
	end

	for _, entry in ipairs(pendingList) do
		if not session.CanSave or session.Released then
			break
		end
		if not session.SettledRunGuidSet[entry.Commit.RunGuid] and not session.PendingSettlementGuids[entry.Commit.RunGuid] then
			session.PendingSettlementGuids[entry.Commit.RunGuid] = true
			commitRunSettlement(session, entry.Commit, entry.OnStatusUpdated)
		end
	end
end

-- =============================================================================
-- Standard Session Save (AutoSave / PlayerRemoving / BindToClose)
-- =============================================================================

local function saveSession(session: PlayerProfileSession, releaseLock: boolean): boolean
	if not session.CanSave or session.IsFallback or session.LoadStatus ~= "Loaded" or session.Released then
		return false
	end

	local store = getDataStore()
	if not store then
		return false
	end

	-- Before releasing lock or running periodic save, retry any transiently failed Run settlements safely
	if next(session.FailedSettlements) ~= nil then
		retryFailedSettlements(session)
		if not session.CanSave or session.Released then
			return false
		end
	end

	if session.IsSaving then
		session.SaveQueued = true
		if releaseLock then
			session.PendingRelease = true
		end
		local waitStart = os.clock()
		while session.IsSaving and not session.Released and (os.clock() - waitStart) < MAX_SAVE_WAIT_SECONDS do
			task.wait(0.05)
		end
		if session.IsSaving then
			warn(`[ProfileService] saveSession wait timeout ({MAX_SAVE_WAIT_SECONDS}s) for UserId={session.UserId}`)
			return false
		end
		if not session.CanSave or (releaseLock and session.Released) then
			return session.Released
		end
		if not releaseLock and not session.Dirty then
			return true
		end
	end

	session.IsSaving = true
	local overallSuccess = false

	repeat
		session.SaveQueued = false
		local shouldRelease = releaseLock or session.PendingRelease
		session.PendingRelease = false

		local targetSeq = session.MutationSeq
		local profileSnapshot = ProfileMigration.DeepCopyProfile(session.Profile)
		local guidsSnapshot = table.clone(session.SettledRunGuids)

		local cfg = ProfileConfig.DataStore
		local savedThisPass = false
		local lockWasLost = false

		for attempt = 1, cfg.MaxSaveRetries do
			local transform = makeSaveTransform(
				SERVER_ID,
				session.LockToken,
				profileSnapshot,
				guidsSnapshot,
				shouldRelease
			)

			local ok, result = pcall(function()
				return store:UpdateAsync(session.Key, transform)
			end)

			if ok then
				if typeof(result) == "table" then
					savedThisPass = true
					session.LastSaveTime = os.clock()
					if session.MutationSeq == targetSeq then
						session.Dirty = false
					end
					if shouldRelease then
						session.Released = true
						session.CanSave = false
					end
					break
				else
					lockWasLost = true
					break
				end
			else
				warn(
					`[ProfileService] Save attempt {attempt}/{cfg.MaxSaveRetries} failed for {session.Player.Name} (UserId={session.UserId}): {tostring(result)}`
				)
			end

			if attempt < cfg.MaxSaveRetries then
				local backoff = cfg.RetryBaseDelaySeconds * (2 ^ (attempt - 1))
				task.wait(backoff)
			end
		end

		if lockWasLost then
			session.CanSave = false
			session.FailureKind = "LockLost"
			warn(
				`[ProfileService] Aborted save for {session.Player.Name} (UserId={session.UserId}): SessionLock stolen by another server. Switched to read-only.`
			)
			break
		end

		if savedThisPass then
			overallSuccess = true
		else
			warn(
				`[ProfileService] Exhausted save retries for {session.Player.Name} (UserId={session.UserId}, releaseLock={tostring(shouldRelease)})`
			)
		end
	until not session.SaveQueued or not session.CanSave

	session.IsSaving = false
	return overallSuccess
end

-- =============================================================================
-- Session Load & Lifecycle
-- =============================================================================

local function notifyProfileLoaded(player: Player)
	if not player.Parent then
		return
	end
	for _, handler in ipairs(profileLoadedHandlers) do
		task.spawn(handler, player)
	end
end

local function runProfileLoadAttempts(session: PlayerProfileSession)
	local player = session.Player
	StateLogger.Log({
		PlayerUserId = session.UserId,
		OldState = session.LoadStatus,
		NewState = "Loading",
		Operation = "ProfileLoadStarted",
		Result = "OK",
		ErrorCode = "NONE",
	})

	local store = getDataStore()
	if not store then
		session.LoadStatus = "Failed"
		session.FailureKind = "DataStoreUnavailable"
		session.CanSave = false
		session.IsFallback = true
		StateLogger.Log({
			PlayerUserId = session.UserId,
			OldState = "Loading",
			NewState = "ReadOnly",
			Operation = "ProfileLoadReadOnly",
			Result = "Recovered",
			ErrorCode = "DATASTORE_UNAVAILABLE",
		})
		warn(
			`[ProfileService] Player {player.Name} (UserId={player.UserId}) using read-only fallback profile (DataStore unavailable; will NOT overwrite save).`
		)
		notifyProfileLoaded(player)
		return
	end

	local cfg = ProfileConfig.DataStore
	local loadedDoc: ProfileConfig.StoredProfileDocument? = nil
	local lastFailureReason = "unknown"

	for attempt = 1, cfg.MaxLoadRetries do
		if not player.Parent or session.Leaving or session.Released then
			break
		end

		local transform = makeLoadTransform(SERVER_ID, session.LockToken)
		local ok, result = pcall(function()
			return store:UpdateAsync(session.Key, transform)
		end)

		if ok and typeof(result) == "table" then
			local doc = result :: ProfileConfig.StoredProfileDocument
			if doc.Profile and doc.Meta then
				loadedDoc = doc
				break
			end
		elseif ok and result == nil then
			lastFailureReason = "Active SessionLock held by another server or corrupted non-table payload"
			warn(
				`[ProfileService] Load attempt {attempt}/{cfg.MaxLoadRetries} deferred for {player.Name} (UserId={player.UserId}): {lastFailureReason}`
			)
		else
			lastFailureReason = tostring(result)
			warn(
				`[ProfileService] Load attempt {attempt}/{cfg.MaxLoadRetries} failed for {player.Name} (UserId={player.UserId}): {lastFailureReason}`
			)
		end

		if attempt < cfg.MaxLoadRetries and player.Parent and not session.Leaving and not session.Released then
			local backoff = cfg.RetryBaseDelaySeconds * (2 ^ (attempt - 1))
			task.wait(backoff)
		end
	end

	if loadedDoc then
		session.Profile = loadedDoc.Profile
		session.SettledRunGuids = loadedDoc.Meta.SettledRunGuids
		session.SettledRunGuidSet = buildGuidSet(loadedDoc.Meta.SettledRunGuids)
		session.LoadStatus = "Loaded"
		session.FailureKind = "None"
		session.CanSave = true
		session.IsFallback = false
		session.LastSaveTime = os.clock()

		-- If player disconnected while UpdateAsync was in flight, release SessionLock immediately
		if not player.Parent or session.Leaving or session.Released then
			saveSession(session, true)
			sessions[player] = nil
			return
		end

		StateLogger.Log({
			PlayerUserId = session.UserId,
			OldState = "Loading",
			NewState = "Loaded",
			Operation = "ProfileLoadSucceeded",
			Result = "OK",
			ErrorCode = "NONE",
		})
		print(
			`[ProfileService] Loaded permanent profile for {player.Name} (UserId={player.UserId}, v{session.Profile.DataVersion}, Gems={session.Profile.Gems}, Char={session.Profile.SelectedCharacter}, Weapon={session.Profile.SelectedWeapon}, Runs={session.Profile.TotalRuns})`
		)
		notifyProfileLoaded(player)
	else
		-- Hard safety rule: load failed -> read-only fallback, strictly FORBID overwriting DataStore
		session.LoadStatus = "Failed"
		session.FailureKind = "LoadFailed"
		session.CanSave = false
		session.IsFallback = true
		StateLogger.Log({
			PlayerUserId = session.UserId,
			OldState = "Loading",
			NewState = "Failed",
			Operation = "ProfileLoadFailed",
			Result = "Failed",
			ErrorCode = "UPDATE_ASYNC_LOAD_FAILED",
		})
		warn(
			`[ProfileService] Failed to load profile for {player.Name} (UserId={player.UserId}): {lastFailureReason}. Entered read-only fallback (DataStore overwrite prevented).`
		)
		notifyProfileLoaded(player)
	end
end

local function loadPlayerProfile(player: Player)
	if sessions[player] then
		return
	end

	local lockToken = HttpService:GenerateGUID(false)
	local session: PlayerProfileSession = {
		Player = player,
		UserId = player.UserId,
		Key = makeKey(player.UserId),
		LockToken = lockToken,
		LoadStatus = "Loading",
		FailureKind = "None",
		CanSave = false,
		IsFallback = false,
		IsRetrying = false,
		Profile = ProfileMigration.CreateDefaultProfile(),
		SettledRunGuids = {},
		SettledRunGuidSet = {},
		PendingSettlementGuids = {},
		PendingAchievementClaims = {},
		FailedSettlements = {},
		MutationSeq = 0,
		Dirty = false,
		IsSaving = false,
		IsPurchasing = false,
		SaveQueued = false,
		PendingRelease = false,
		Leaving = false,
		Released = false,
		LastSaveTime = os.clock(),
	}
	sessions[player] = session
	runProfileLoadAttempts(session)
end

local function onPlayerRemoving(player: Player)
	local session = sessions[player]
	if not session then
		return
	end
	session.Leaving = true

	-- Wait briefly for any in-flight load, settlement, purchase, or atomic claim/save to finish cleanly before releasing lock
	local waitStart = os.clock()
	while
		(
			session.LoadStatus == "Loading"
			or session.IsSaving
			or session.IsPurchasing
			or next(session.PendingAchievementClaims) ~= nil
			or next(session.PendingSettlementGuids) ~= nil
		)
		and (os.clock() - waitStart) < 6
	do
		task.wait(0.05)
	end

	if session.CanSave and session.LoadStatus == "Loaded" and not session.Released then
		saveSession(session, true)
	end

	session.Released = true
	session.CanSave = false
	sessions[player] = nil
end

local function startAutoSaveLoop()
	task.spawn(function()
		while not isShuttingDown do
			task.wait(15)
			if isShuttingDown then
				break
			end

			local now = os.clock()
			local interval = ProfileConfig.DataStore.AutoSaveIntervalSeconds
			local snapshot: { PlayerProfileSession } = {}
			for _, session in pairs(sessions) do
				if
					session.CanSave
					and session.LoadStatus == "Loaded"
					and not session.Leaving
					and not session.Released
					and not session.IsSaving
					and ((now - session.LastSaveTime) >= interval or next(session.FailedSettlements) ~= nil)
				then
					table.insert(snapshot, session)
				end
			end

			for _, session in ipairs(snapshot) do
				if isShuttingDown then
					break
				end
				task.spawn(saveSession, session, false)
			end
		end
	end)
end

local function handleBindToClose()
	isShuttingDown = true

	local budget = if RobloxRunService:IsStudio()
		then ProfileConfig.DataStore.StudioBindToCloseBudgetSeconds
		else ProfileConfig.DataStore.BindToCloseBudgetSeconds

	local pending = 0
	local snapshot: { PlayerProfileSession } = {}
	for _, session in pairs(sessions) do
		if session.CanSave and session.LoadStatus == "Loaded" and not session.Released then
			table.insert(snapshot, session)
		end
	end

	for _, session in ipairs(snapshot) do
		pending += 1
		task.spawn(function()
			saveSession(session, true)
			pending -= 1
		end)
	end

	local start = os.clock()
	while pending > 0 and (os.clock() - start) < budget do
		task.wait(0.1)
	end

	if pending > 0 then
		warn(`[ProfileService] BindToClose budget ({budget}s) reached with {pending} profile save(s) still pending`)
	end
end

-- =============================================================================
-- Public Server-Authoritative API (No client write access)
-- =============================================================================

function ProfileService.Init()
	if isInitialized then
		return
	end
	isInitialized = true

	-- Register atomic two-phase permanent Run settlement handler into RunRewardService
	RunRewardService.RegisterMetaRewardHandler(
		function(
			player: Player,
			state: RunStateService.RunState,
			summary: RunConfig.RunRewardSummary,
			onStatusUpdated: RunRewardService.RewardStatusCallback?
		): (RewardSaveStatus, number)
			return ProfileService.RecordRunSettlement(player, state, summary, onStatusUpdated)
		end
	)

	for _, player in ipairs(Players:GetPlayers()) do
		task.spawn(loadPlayerProfile, player)
	end
	Players.PlayerAdded:Connect(function(player: Player)
		task.spawn(loadPlayerProfile, player)
	end)
	Players.PlayerRemoving:Connect(onPlayerRemoving)

	startAutoSaveLoop()
	game:BindToClose(handleBindToClose)

	print(
		`[ProfileService] Initialized (store={ProfileConfig.DataStore.StoreName}, v{ProfileConfig.DataVersion}, autoSave={ProfileConfig.DataStore.AutoSaveIntervalSeconds}s, lockTimeout={ProfileConfig.DataStore.SessionLockTimeoutSeconds}s)`
	)
end

function ProfileService.GetLoadStatus(player: Player): LoadStatus
	local session = sessions[player]
	return if session then session.LoadStatus else "Failed"
end

function ProfileService.GetDetailedLoadState(player: Player): DetailedLoadState
	local session = sessions[player]
	if not session then
		return "Loading"
	end
	if session.LoadStatus == "Loading" then
		return "Loading"
	end
	if session.LoadStatus == "Loaded" and session.CanSave and not session.IsFallback and not session.Released then
		return "Loaded"
	end
	if session.FailureKind == "LoadFailed" then
		return "Failed"
	end
	return "ReadOnly"
end

--[[
	Safe, bounded retry for a player whose initial DataStore UpdateAsync load failed transiently.
	Never overwrites existing data; blocked for Loaded, Loading, ReadOnly (unavailable DataStore), or Leaving sessions.
]]
function ProfileService.RetryLoadProfile(player: Player): boolean
	local session = sessions[player]
	if not session or not player.Parent or session.Leaving or session.Released then
		return false
	end
	if session.IsRetrying or session.LoadStatus ~= "Failed" or session.FailureKind ~= "LoadFailed" then
		return false
	end

	session.IsRetrying = true
	session.LoadStatus = "Loading"
	session.FailureKind = "None"

	task.spawn(function()
		local ok, err = pcall(function()
			runProfileLoadAttempts(session)
		end)
		session.IsRetrying = false
		if not ok then
			session.LoadStatus = "Failed"
			session.FailureKind = "LoadFailed"
			session.CanSave = false
			session.IsFallback = true
			warn(`[ProfileService] RetryLoadProfile error for UserId={session.UserId}: {tostring(err)}`)
			notifyProfileLoaded(player)
		end
	end)
	return true
end

function ProfileService.IsProfileLoaded(player: Player): boolean
	local session = sessions[player]
	return session ~= nil and session.LoadStatus == "Loaded"
end

function ProfileService.CanSaveProfile(player: Player): boolean
	local session = sessions[player]
	return session ~= nil and session.CanSave and not session.IsFallback and not session.Released and session.LoadStatus == "Loaded"
end

function ProfileService.GetProfileSnapshot(player: Player): ProfileData?
	local session = sessions[player]
	if not session then
		return nil
	end
	return ProfileMigration.DeepCopyProfile(session.Profile)
end

function ProfileService.GetGems(player: Player): number
	local session = sessions[player]
	return if session then session.Profile.Gems else 0
end

function ProfileService.AddGems(player: Player, amount: number, reason: string?): boolean
	if typeof(amount) ~= "number" or amount ~= amount or amount <= 0 then
		return false
	end
	local session = sessions[player]
	if not session or not session.CanSave or session.Released or session.LoadStatus ~= "Loaded" then
		warn(`[ProfileService] Refused AddGems({amount}) for {player.Name}: profile not writable (status={if session then session.LoadStatus else "None"})`)
		return false
	end

	local delta = math.floor(amount)
	if delta <= 0 then
		return false
	end

	session.Profile.Gems += delta
	session.MutationSeq += 1
	session.Dirty = true
	print(`[ProfileService] +{delta} Gems for {player.Name} (total={session.Profile.Gems}, reason={reason or "Server"})`)
	return true
end

function ProfileService.SpendGems(player: Player, amount: number, reason: string?): boolean
	if typeof(amount) ~= "number" or amount ~= amount or amount <= 0 then
		return false
	end
	local session = sessions[player]
	if not session or not session.CanSave or session.Released or session.LoadStatus ~= "Loaded" then
		warn(`[ProfileService] Refused SpendGems({amount}) for {player.Name}: profile not writable`)
		return false
	end

	local cost = math.floor(amount)
	if cost <= 0 or session.Profile.Gems < cost then
		return false
	end

	session.Profile.Gems -= cost
	session.MutationSeq += 1
	session.Dirty = true
	print(`[ProfileService] -{cost} Gems for {player.Name} (remaining={session.Profile.Gems}, reason={reason or "Server"})`)
	return true
end

function ProfileService.RegisterProfileLoadedHandler(handler: ProfileLoadedHandler)
	table.insert(profileLoadedHandlers, handler)
end

function ProfileService.GetUnlockedCharacters(player: Player): { string }
	local session = sessions[player]
	if not session then
		return { ProfileConfig.Defaults.DefaultCharacterId }
	end
	return table.clone(session.Profile.UnlockedCharacters)
end

function ProfileService.GetSelectedCharacter(player: Player): string
	local session = sessions[player]
	if not session then
		return ProfileConfig.Defaults.DefaultCharacterId
	end
	return session.Profile.SelectedCharacter
end

function ProfileService.HasUnlockedCharacter(player: Player, characterId: string): boolean
	local session = sessions[player]
	if not session then
		return characterId == ProfileConfig.Defaults.DefaultCharacterId
	end
	return table.find(session.Profile.UnlockedCharacters, characterId) ~= nil
end

--[[
	Sets the player's SelectedCharacter (strictly requires characterId to be unlocked & profile writable).
	Queues an async UpdateAsync save while preserving SessionLock and ReadOnly fallback protection.
]]
function ProfileService.SetSelectedCharacter(player: Player, characterId: string): (boolean, string)
	if typeof(characterId) ~= "string" or #characterId == 0 then
		return false, "无效的角色 ID"
	end
	local session = sessions[player]
	if not session or session.LoadStatus == "Failed" or session.IsFallback then
		return false, "当前为只读降级档案，无法保存角色选择"
	end
	if not session.CanSave or session.Released or session.Leaving or session.LoadStatus ~= "Loaded" then
		return false, "档案尚未就绪，请稍后再试"
	end
	if table.find(session.Profile.UnlockedCharacters, characterId) == nil then
		return false, "该角色尚未解锁"
	end

	if session.Profile.SelectedCharacter == characterId then
		return true, "已是当前使用角色"
	end

	session.Profile.SelectedCharacter = characterId
	session.MutationSeq += 1
	session.Dirty = true
	task.spawn(saveSession, session, false)
	return true, "角色切换成功"
end

--[[
	Atomically deducts Gems AND adds characterId to UnlockedCharacters inside ONE pure UpdateAsync transaction.
	Never deducts Gems separately from unlocking; refuses duplicate purchase, insufficient Gems, ReadOnly, or concurrent calls.
	Returns: (success, reasonMessage, currentGemsBalance)
]]
function ProfileService.PurchaseCharacter(player: Player, characterId: string, cost: number): (boolean, string, number)
	if typeof(characterId) ~= "string" or #characterId == 0 then
		return false, "无效的角色 ID", ProfileService.GetGems(player)
	end
	if typeof(cost) ~= "number" or cost ~= cost or cost < 0 then
		return false, "无效的角色价格", ProfileService.GetGems(player)
	end
	local cleanCost = math.floor(cost)

	local session = sessions[player]
	if not session then
		return false, "档案不存在", 0
	end
	if session.LoadStatus == "Failed" or session.IsFallback then
		return false, "当前为只读降级档案，无法购买永久角色", session.Profile.Gems
	end
	if not session.CanSave or session.Released or session.Leaving or session.LoadStatus ~= "Loaded" then
		return false, "档案尚未就绪，请稍后再试", session.Profile.Gems
	end

	-- Anti-concurrent / anti-double-click purchase guard
	if session.IsPurchasing then
		return false, "正在处理上一笔解锁请求，请稍候", session.Profile.Gems
	end

	if table.find(session.Profile.UnlockedCharacters, characterId) ~= nil then
		return false, "该角色已解锁，无需重复购买", session.Profile.Gems
	end

	if session.Profile.Gems < cleanCost then
		return false, `宝石不足（需要 {cleanCost} 宝石，当前 {session.Profile.Gems} 宝石）`, session.Profile.Gems
	end

	local store = getDataStore()
	if not store then
		return false, "存档服务不可用，未扣除宝石", session.Profile.Gems
	end

	session.IsPurchasing = true

	-- Serialize with any active save on this session (bounded wait prevents indefinite stall)
	local waitStart = os.clock()
	while session.IsSaving and not session.Released and (os.clock() - waitStart) < MAX_SAVE_WAIT_SECONDS do
		task.wait(0.05)
	end

	-- Re-validate after waiting for in-flight save
	if session.IsSaving or not session.CanSave or session.Released or session.Leaving or session.LoadStatus ~= "Loaded" then
		session.IsPurchasing = false
		return false, "档案状态已失效，未扣除宝石", session.Profile.Gems
	end
	if table.find(session.Profile.UnlockedCharacters, characterId) ~= nil then
		session.IsPurchasing = false
		return false, "该角色已解锁，无需重复购买", session.Profile.Gems
	end
	if session.Profile.Gems < cleanCost then
		session.IsPurchasing = false
		return false, `宝石不足（需要 {cleanCost} 宝石，当前 {session.Profile.Gems} 宝石）`, session.Profile.Gems
	end

	session.IsSaving = true

	local cfg = ProfileConfig.DataStore
	local baseProfileSnapshot = ProfileMigration.DeepCopyProfile(session.Profile)
	local baseGuidsSnapshot = table.clone(session.SettledRunGuids)
	local baseGems = baseProfileSnapshot.Gems
	local baseSeq = session.MutationSeq

	local purchasedDoc: ProfileConfig.StoredProfileDocument? = nil
	local abortedByTransform = false

	for attempt = 1, cfg.MaxSaveRetries do
		local transform = makeCharacterPurchaseTransform(
			SERVER_ID,
			session.LockToken,
			baseProfileSnapshot,
			baseGuidsSnapshot,
			characterId,
			cleanCost
		)

		local ok, result = pcall(function()
			return store:UpdateAsync(session.Key, transform)
		end)

		if ok then
			if typeof(result) == "table" then
				local doc = result :: ProfileConfig.StoredProfileDocument
				if doc.Profile and table.find(doc.Profile.UnlockedCharacters, characterId) ~= nil then
					purchasedDoc = doc
					break
				end
			else
				abortedByTransform = true
				break
			end
		else
			warn(
				`[ProfileService] PurchaseCharacter attempt {attempt}/{cfg.MaxSaveRetries} failed for {player.Name} ({characterId}): {tostring(result)}`
			)
		end

		if attempt < cfg.MaxSaveRetries and session.CanSave and not session.Released then
			local backoff = cfg.RetryBaseDelaySeconds * (2 ^ (attempt - 1))
			task.wait(backoff)
		end
	end

	local success = false
	local message = "存档写入失败，未扣除宝石，请稍后重试"

	if purchasedDoc and not session.Released then
		-- Surgically merge ONLY Gems + UnlockedCharacters so concurrent Codex/Achievement updates during yield are preserved
		local concurrentGemsDelta = session.Profile.Gems - baseGems
		session.Profile.Gems = math.max(0, purchasedDoc.Profile.Gems + concurrentGemsDelta)
		if table.find(session.Profile.UnlockedCharacters, characterId) == nil then
			table.insert(session.Profile.UnlockedCharacters, characterId)
		end
		session.SettledRunGuids = table.clone(purchasedDoc.Meta.SettledRunGuids)
		session.SettledRunGuidSet = buildGuidSet(session.SettledRunGuids)
		session.LastSaveTime = os.clock()
		session.Dirty = (session.MutationSeq ~= baseSeq)

		success = true
		message = "角色解锁成功！"
		print(
			`[ProfileService] Atomically purchased character '{characterId}' for {player.Name} (-{cleanCost} Gems, remaining={session.Profile.Gems})`
		)
	elseif abortedByTransform then
		message = "购买校验未通过或会话锁已变更，未扣除宝石"
		warn(`[ProfileService] PurchaseCharacter transform aborted for {player.Name} ({characterId})`)
	end

	session.IsSaving = false
	session.IsPurchasing = false
	return success, message, session.Profile.Gems
end

function ProfileService.UnlockCharacter(player: Player, characterId: string): boolean
	if typeof(characterId) ~= "string" or #characterId == 0 then
		return false
	end
	local session = sessions[player]
	if not session or not session.CanSave or session.Released or session.LoadStatus ~= "Loaded" then
		return false
	end
	if table.find(session.Profile.UnlockedCharacters, characterId) then
		return false
	end

	table.insert(session.Profile.UnlockedCharacters, characterId)
	session.MutationSeq += 1
	session.Dirty = true
	return true
end

function ProfileService.GetUnlockedWeapons(player: Player): { string }
	local session = sessions[player]
	if not session then
		return { ProfileConfig.Defaults.DefaultWeaponId }
	end
	return table.clone(session.Profile.UnlockedWeapons)
end

function ProfileService.GetSelectedWeapon(player: Player): string
	local session = sessions[player]
	if not session then
		return ProfileConfig.Defaults.DefaultWeaponId
	end
	return session.Profile.SelectedWeapon
end

function ProfileService.HasUnlockedWeapon(player: Player, weaponId: string): boolean
	local session = sessions[player]
	if not session then
		return weaponId == ProfileConfig.Defaults.DefaultWeaponId
	end
	return table.find(session.Profile.UnlockedWeapons, weaponId) ~= nil
end

--[[
	Sets the player's SelectedWeapon (strictly requires weaponId to be unlocked & profile writable).
	Queues an async UpdateAsync save while preserving SessionLock and ReadOnly fallback protection.
]]
function ProfileService.SetSelectedWeapon(player: Player, weaponId: string): (boolean, string)
	if typeof(weaponId) ~= "string" or #weaponId == 0 then
		return false, "无效的武器 ID"
	end
	local session = sessions[player]
	if not session or session.LoadStatus == "Failed" or session.IsFallback then
		return false, "当前为只读降级档案，无法保存武器选择"
	end
	if not session.CanSave or session.Released or session.Leaving or session.LoadStatus ~= "Loaded" then
		return false, "档案尚未就绪，请稍后再试"
	end
	if table.find(session.Profile.UnlockedWeapons, weaponId) == nil then
		return false, "该武器尚未解锁"
	end

	if session.Profile.SelectedWeapon == weaponId then
		return true, "已是当前使用武器"
	end

	session.Profile.SelectedWeapon = weaponId
	session.MutationSeq += 1
	session.Dirty = true
	task.spawn(saveSession, session, false)
	return true, "武器切换成功"
end

--[[
	Atomically deducts Gems AND adds weaponId to UnlockedWeapons inside ONE pure UpdateAsync transaction.
	Reuses the same SessionLock, IsPurchasing, IsSaving, and ReadOnly fallback safeguards as PurchaseCharacter.
	Returns: (success, reasonMessage, currentGemsBalance)
]]
function ProfileService.PurchaseWeapon(player: Player, weaponId: string, cost: number): (boolean, string, number)
	if typeof(weaponId) ~= "string" or #weaponId == 0 then
		return false, "无效的武器 ID", ProfileService.GetGems(player)
	end
	if typeof(cost) ~= "number" or cost ~= cost or cost < 0 then
		return false, "无效的武器价格", ProfileService.GetGems(player)
	end
	local cleanCost = math.floor(cost)

	local session = sessions[player]
	if not session then
		return false, "档案不存在", 0
	end
	if session.LoadStatus == "Failed" or session.IsFallback then
		return false, "当前为只读降级档案，无法购买永久武器", session.Profile.Gems
	end
	if not session.CanSave or session.Released or session.Leaving or session.LoadStatus ~= "Loaded" then
		return false, "档案尚未就绪，请稍后再试", session.Profile.Gems
	end

	if session.IsPurchasing then
		return false, "正在处理上一笔解锁请求，请稍候", session.Profile.Gems
	end

	if table.find(session.Profile.UnlockedWeapons, weaponId) ~= nil then
		return false, "该武器已解锁，无需重复购买", session.Profile.Gems
	end

	if session.Profile.Gems < cleanCost then
		return false, `宝石不足（需要 {cleanCost} 宝石，当前 {session.Profile.Gems} 宝石）`, session.Profile.Gems
	end

	local store = getDataStore()
	if not store then
		return false, "存档服务不可用，未扣除宝石", session.Profile.Gems
	end

	session.IsPurchasing = true

	local waitStart = os.clock()
	while session.IsSaving and not session.Released and (os.clock() - waitStart) < MAX_SAVE_WAIT_SECONDS do
		task.wait(0.05)
	end

	if session.IsSaving or not session.CanSave or session.Released or session.Leaving or session.LoadStatus ~= "Loaded" then
		session.IsPurchasing = false
		return false, "档案状态已失效，未扣除宝石", session.Profile.Gems
	end
	if table.find(session.Profile.UnlockedWeapons, weaponId) ~= nil then
		session.IsPurchasing = false
		return false, "该武器已解锁，无需重复购买", session.Profile.Gems
	end
	if session.Profile.Gems < cleanCost then
		session.IsPurchasing = false
		return false, `宝石不足（需要 {cleanCost} 宝石，当前 {session.Profile.Gems} 宝石）`, session.Profile.Gems
	end

	session.IsSaving = true

	local cfg = ProfileConfig.DataStore
	local baseProfileSnapshot = ProfileMigration.DeepCopyProfile(session.Profile)
	local baseGuidsSnapshot = table.clone(session.SettledRunGuids)
	local baseGems = baseProfileSnapshot.Gems
	local baseSeq = session.MutationSeq

	local purchasedDoc: ProfileConfig.StoredProfileDocument? = nil
	local abortedByTransform = false

	for attempt = 1, cfg.MaxSaveRetries do
		local transform = makeWeaponPurchaseTransform(
			SERVER_ID,
			session.LockToken,
			baseProfileSnapshot,
			baseGuidsSnapshot,
			weaponId,
			cleanCost
		)

		local ok, result = pcall(function()
			return store:UpdateAsync(session.Key, transform)
		end)

		if ok then
			if typeof(result) == "table" then
				local doc = result :: ProfileConfig.StoredProfileDocument
				if doc.Profile and table.find(doc.Profile.UnlockedWeapons, weaponId) ~= nil then
					purchasedDoc = doc
					break
				end
			else
				abortedByTransform = true
				break
			end
		else
			warn(
				`[ProfileService] PurchaseWeapon attempt {attempt}/{cfg.MaxSaveRetries} failed for {player.Name} ({weaponId}): {tostring(result)}`
			)
		end

		if attempt < cfg.MaxSaveRetries and session.CanSave and not session.Released then
			local backoff = cfg.RetryBaseDelaySeconds * (2 ^ (attempt - 1))
			task.wait(backoff)
		end
	end

	local success = false
	local message = "存档写入失败，未扣除宝石，请稍后重试"

	if purchasedDoc and not session.Released then
		-- Surgically merge ONLY Gems + UnlockedWeapons so concurrent Codex/Achievement updates during yield are preserved
		local concurrentGemsDelta = session.Profile.Gems - baseGems
		session.Profile.Gems = math.max(0, purchasedDoc.Profile.Gems + concurrentGemsDelta)
		if table.find(session.Profile.UnlockedWeapons, weaponId) == nil then
			table.insert(session.Profile.UnlockedWeapons, weaponId)
		end
		session.SettledRunGuids = table.clone(purchasedDoc.Meta.SettledRunGuids)
		session.SettledRunGuidSet = buildGuidSet(session.SettledRunGuids)
		session.LastSaveTime = os.clock()
		session.Dirty = (session.MutationSeq ~= baseSeq)

		success = true
		message = "武器解锁成功！"
		print(
			`[ProfileService] Atomically purchased weapon '{weaponId}' for {player.Name} (-{cleanCost} Gems, remaining={session.Profile.Gems})`
		)
	elseif abortedByTransform then
		message = "购买校验未通过或会话锁已变更，未扣除宝石"
		warn(`[ProfileService] PurchaseWeapon transform aborted for {player.Name} ({weaponId})`)
	end

	session.IsSaving = false
	session.IsPurchasing = false
	return success, message, session.Profile.Gems
end

function ProfileService.UnlockWeapon(player: Player, weaponId: string): boolean
	if typeof(weaponId) ~= "string" or #weaponId == 0 then
		return false
	end
	local session = sessions[player]
	if not session or not session.CanSave or session.Released or session.LoadStatus ~= "Loaded" then
		return false
	end
	if table.find(session.Profile.UnlockedWeapons, weaponId) then
		return false
	end

	table.insert(session.Profile.UnlockedWeapons, weaponId)
	session.MutationSeq += 1
	session.Dirty = true
	return true
end

function ProfileService.GrantAchievement(player: Player, achievementId: string): boolean
	return ProfileService.UnlockAchievement(player, achievementId)
end

--[[
	Marks an achievement as unlocked in the player's session (RewardClaimed starts false).
	Does NOT grant Gems; Gems are strictly granted via atomic ClaimAchievementReward.
]]
function ProfileService.UnlockAchievement(player: Player, achievementId: string): boolean
	if typeof(achievementId) ~= "string" or not AchievementConfig.IsValidId(achievementId) then
		return false
	end
	local session = sessions[player]
	if not session or session.Released then
		return false
	end
	if session.Profile.Achievements[achievementId] ~= nil then
		return false
	end

	session.Profile.Achievements[achievementId] = {
		UnlockedAt = os.time(),
		RewardClaimed = false,
		ClaimedAt = 0,
	}
	if session.CanSave and not session.IsFallback and session.LoadStatus == "Loaded" then
		session.MutationSeq += 1
		session.Dirty = true
	end
	return true
end

function ProfileService.UpdateAchievementHighWatermarks(
	player: Player,
	survivalSeconds: number?,
	runLevel: number?,
	equipmentSlots: number?
)
	local session = sessions[player]
	if not session or session.Released then
		return
	end

	local stats = session.Profile.AchievementStats
	local changed = false

	if typeof(survivalSeconds) == "number" and survivalSeconds == survivalSeconds then
		local cleanSurv = math.max(0, math.floor(survivalSeconds))
		if cleanSurv > stats.BestSurvivalTime then
			stats.BestSurvivalTime = cleanSurv
			changed = true
		end
	end
	if typeof(runLevel) == "number" and runLevel == runLevel then
		local cleanLv = math.max(1, math.floor(runLevel))
		if cleanLv > stats.BestRunLevel then
			stats.BestRunLevel = cleanLv
			changed = true
		end
	end
	if typeof(equipmentSlots) == "number" and equipmentSlots == equipmentSlots then
		local cleanSlots = math.max(0, math.floor(equipmentSlots))
		if cleanSlots > stats.MaxRunEquipmentSlots then
			stats.MaxRunEquipmentSlots = cleanSlots
			changed = true
		end
	end

	if changed and session.CanSave and not session.IsFallback and session.LoadStatus == "Loaded" then
		session.MutationSeq += 1
		session.Dirty = true
	end
end

function ProfileService.RecordMonsterDiscovered(player: Player, monsterId: string): boolean
	local session = sessions[player]
	if not session or session.Released or typeof(monsterId) ~= "string" or #monsterId == 0 then
		return false
	end

	local existing = session.Profile.MonsterCodex[monsterId]
	if existing and existing.Discovered then
		return false
	end

	session.Profile.MonsterCodex[monsterId] = {
		Discovered = true,
		FirstDiscoveredAt = os.time(),
		KillCount = if existing then existing.KillCount else 0,
	}
	if session.CanSave and not session.IsFallback and session.LoadStatus == "Loaded" then
		session.MutationSeq += 1
		session.Dirty = true
	end
	return true
end

function ProfileService.RecordMonsterKill(player: Player, monsterId: string): (boolean, number)
	local session = sessions[player]
	if not session or session.Released or typeof(monsterId) ~= "string" or #monsterId == 0 then
		return false, 0
	end

	local existing = session.Profile.MonsterCodex[monsterId]
	local newlyDiscovered = false
	if not existing then
		existing = {
			Discovered = true,
			FirstDiscoveredAt = os.time(),
			KillCount = 1,
		}
		session.Profile.MonsterCodex[monsterId] = existing
		newlyDiscovered = true
	else
		if not existing.Discovered then
			existing.Discovered = true
			existing.FirstDiscoveredAt = os.time()
			newlyDiscovered = true
		end
		existing.KillCount += 1
	end

	if session.CanSave and not session.IsFallback and session.LoadStatus == "Loaded" then
		session.MutationSeq += 1
		session.Dirty = true
	end
	return newlyDiscovered, existing.KillCount
end

function ProfileService.RecordEquipmentObtained(player: Player, equipmentId: string): (boolean, number)
	local session = sessions[player]
	if not session or session.Released or typeof(equipmentId) ~= "string" or #equipmentId == 0 then
		return false, 0
	end

	local existing = session.Profile.EquipmentCodex[equipmentId]
	local newlyDiscovered = false
	if not existing then
		existing = {
			Discovered = true,
			FirstDiscoveredAt = os.time(),
			ObtainCount = 1,
		}
		session.Profile.EquipmentCodex[equipmentId] = existing
		newlyDiscovered = true
	else
		existing.Discovered = true
		existing.ObtainCount += 1
	end

	if session.CanSave and not session.IsFallback and session.LoadStatus == "Loaded" then
		session.MutationSeq += 1
		session.Dirty = true
	end
	return newlyDiscovered, existing.ObtainCount
end

function ProfileService.RecordSynergyActivated(player: Player, synergyId: string): (boolean, number)
	local session = sessions[player]
	if not session or session.Released or typeof(synergyId) ~= "string" or #synergyId == 0 then
		return false, 0
	end

	local existing = session.Profile.SynergyCodex[synergyId]
	local newlyDiscovered = false
	if not existing then
		existing = {
			Discovered = true,
			FirstDiscoveredAt = os.time(),
			ActivationCount = 1,
		}
		session.Profile.SynergyCodex[synergyId] = existing
		newlyDiscovered = true
	else
		existing.Discovered = true
		existing.ActivationCount += 1
	end

	if session.CanSave and not session.IsFallback and session.LoadStatus == "Loaded" then
		session.MutationSeq += 1
		session.Dirty = true
	end
	return newlyDiscovered, existing.ActivationCount
end

local function commitAchievementClaimAsync(
	session: PlayerProfileSession,
	achievementId: string,
	rewardGems: number,
	onStatusUpdated: AchievementClaimStatusCallback?
)
	if not session.CanSave or session.IsFallback or session.LoadStatus ~= "Loaded" or session.Released then
		session.PendingAchievementClaims[achievementId] = nil
		if onStatusUpdated then
			task.spawn(onStatusUpdated, "ReadOnly", session.Profile.Gems)
		end
		return
	end

	local store = getDataStore()
	if not store then
		session.PendingAchievementClaims[achievementId] = nil
		if onStatusUpdated then
			task.spawn(onStatusUpdated, "ReadOnly", session.Profile.Gems)
		end
		return
	end

	local waitStart = os.clock()
	while session.IsSaving and not session.Released and (os.clock() - waitStart) < MAX_SAVE_WAIT_SECONDS do
		task.wait(0.05)
	end

	if session.IsSaving or not session.CanSave or session.Released or session.Leaving or session.LoadStatus ~= "Loaded" then
		session.PendingAchievementClaims[achievementId] = nil
		if onStatusUpdated then
			task.spawn(onStatusUpdated, "Failed", session.Profile.Gems)
		end
		return
	end

	local existingRec = session.Profile.Achievements[achievementId]
	if existingRec and existingRec.RewardClaimed then
		session.PendingAchievementClaims[achievementId] = nil
		if onStatusUpdated then
			task.spawn(onStatusUpdated, "Saved", session.Profile.Gems)
		end
		return
	end

	session.IsSaving = true

	local cfg = ProfileConfig.DataStore
	local baseProfileSnapshot = ProfileMigration.DeepCopyProfile(session.Profile)
	local baseGuidsSnapshot = table.clone(session.SettledRunGuids)
	local baseGems = baseProfileSnapshot.Gems
	local baseSeq = session.MutationSeq

	local finalStatus: AchievementClaimSaveStatus = "Failed"
	local committedDoc: ProfileConfig.StoredProfileDocument? = nil
	local lockWasLost = false

	for attempt = 1, cfg.MaxSaveRetries do
		local transform = makeAchievementClaimTransform(
			SERVER_ID,
			session.LockToken,
			baseProfileSnapshot,
			baseGuidsSnapshot,
			achievementId,
			rewardGems
		)

		local ok, result = pcall(function()
			return store:UpdateAsync(session.Key, transform)
		end)

		if ok then
			if typeof(result) == "table" then
				local doc = result :: ProfileConfig.StoredProfileDocument
				local claimedRec = if doc.Profile then doc.Profile.Achievements[achievementId] else nil
				if claimedRec and claimedRec.RewardClaimed then
					committedDoc = doc
					finalStatus = "Saved"
					break
				end
			else
				lockWasLost = true
				finalStatus = "Failed"
				break
			end
		else
			warn(
				`[ProfileService] ClaimAchievementReward attempt {attempt}/{cfg.MaxSaveRetries} failed for {session.Player.Name} ({achievementId}): {tostring(result)}`
			)
		end

		if attempt < cfg.MaxSaveRetries and session.CanSave and not session.Released and not session.Leaving then
			local backoff = cfg.RetryBaseDelaySeconds * (2 ^ (attempt - 1))
			task.wait(backoff)
		end
	end

	if lockWasLost then
		session.CanSave = false
		session.FailureKind = "LockLost"
		warn(
			`[ProfileService] Aborted ClaimAchievementReward for {session.Player.Name} ({achievementId}): SessionLock stolen.`
		)
	elseif finalStatus == "Saved" and committedDoc and not session.Released then
		-- Merge ONLY committed Gems + claimed AchievementRecord so concurrent Codex/Achievement updates during yield are never lost
		local concurrentGemsDelta = session.Profile.Gems - baseGems
		session.Profile.Gems = math.max(0, committedDoc.Profile.Gems + concurrentGemsDelta)
		local committedAch = committedDoc.Profile.Achievements[achievementId]
		if committedAch then
			session.Profile.Achievements[achievementId] = {
				UnlockedAt = committedAch.UnlockedAt,
				RewardClaimed = committedAch.RewardClaimed,
				ClaimedAt = committedAch.ClaimedAt,
			}
		end

		session.SettledRunGuids = table.clone(committedDoc.Meta.SettledRunGuids)
		session.SettledRunGuidSet = buildGuidSet(session.SettledRunGuids)
		session.LastSaveTime = os.clock()
		session.Dirty = (session.MutationSeq ~= baseSeq)

		print(
			`[ProfileService] Atomically CLAIMED achievement '{achievementId}' for {session.Player.Name}: +{rewardGems} Gems (balance={session.Profile.Gems})`
		)
	else
		warn(
			`[ProfileService] ClaimAchievementReward FAILED after retries for {session.Player.Name} ({achievementId}); Gems not granted.`
		)
	end

	session.PendingAchievementClaims[achievementId] = nil
	session.IsSaving = false

	if onStatusUpdated then
		task.spawn(onStatusUpdated, finalStatus, session.Profile.Gems)
	end
end

--[[
	Atomically claims Gems reward for an unlocked achievement inside ONE pure UpdateAsync transaction.
	Synchronously returns (initialStatus, currentGemsBalance):
	  * "ReadOnly" if profile failed to load or is in fallback mode (never grants Gems).
	  * "Saved" if already claimed (strict anti-duplicate).
	  * "Pending" while UpdateAsync is running (calls onStatusUpdated once committed/failed).
	  * "Failed" if invalid input or released session.
]]
function ProfileService.ClaimAchievementReward(
	player: Player,
	achievementId: string,
	rewardGems: number,
	onStatusUpdated: AchievementClaimStatusCallback?
): (AchievementClaimSaveStatus, number)
	if typeof(achievementId) ~= "string" or not AchievementConfig.IsValidId(achievementId) then
		return "Failed", ProfileService.GetGems(player)
	end
	if typeof(rewardGems) ~= "number" or rewardGems ~= rewardGems or rewardGems < 0 then
		return "Failed", ProfileService.GetGems(player)
	end
	local cleanReward = math.floor(rewardGems)

	local session = sessions[player]
	if not session then
		return "ReadOnly", 0
	end
	if session.LoadStatus == "Failed" or session.IsFallback then
		return "ReadOnly", session.Profile.Gems
	end
	if session.Released or session.Leaving or not session.CanSave or session.LoadStatus ~= "Loaded" then
		return "Failed", session.Profile.Gems
	end

	local rec = session.Profile.Achievements[achievementId]
	if not rec then
		return "Failed", session.Profile.Gems
	end
	if rec.RewardClaimed then
		return "Saved", session.Profile.Gems
	end
	if session.PendingAchievementClaims[achievementId] then
		return "Pending", session.Profile.Gems
	end

	session.PendingAchievementClaims[achievementId] = true
	task.spawn(commitAchievementClaimAsync, session, achievementId, cleanReward, onStatusUpdated)
	return "Pending", session.Profile.Gems
end

--[[
	Initiates atomic two-phase permanent Run settlement for a settled RunGuid.
	- Synchronously returns (initialStatus, currentGemsBalance):
	  * "ReadOnly" if profile failed to load or is in fallback mode (never writes or grants).
	  * "Saved" if RunGuid was already committed (strict idempotency, zero duplicate grant).
	  * "Pending" while the atomic UpdateAsync transaction is running in the background.
	  * "Failed" if RunGuid is invalid or player session is already released/departing.
	- Invokes onStatusUpdated("Saved" | "Failed" | "ReadOnly", updatedBalance) once UpdateAsync resolves.
]]
function ProfileService.RecordRunSettlement(
	player: Player,
	state: RunStateService.RunState,
	summary: RunConfig.RunRewardSummary,
	onStatusUpdated: SettlementStatusCallback?
): (RewardSaveStatus, number)
	local session = sessions[player]
	if not session then
		warn(`[ProfileService] RecordRunSettlement skipped for {player.Name}: no profile session`)
		return "ReadOnly", 0
	end

	if session.LoadStatus == "Failed" or session.IsFallback then
		warn(
			`[ProfileService] RecordRunSettlement blocked for {player.Name} (RunGuid={state.RunGuid}): profile in ReadOnly fallback mode`
		)
		return "ReadOnly", session.Profile.Gems
	end

	if session.Released or session.Leaving or not session.CanSave or session.LoadStatus ~= "Loaded" then
		warn(
			`[ProfileService] RecordRunSettlement blocked for {player.Name} (RunGuid={state.RunGuid}): session not writable (status={session.LoadStatus}, released={tostring(session.Released)})`
		)
		return "Failed", session.Profile.Gems
	end

	local runGuid = state.RunGuid
	if runGuid == "" then
		warn(`[ProfileService] RecordRunSettlement rejected for {player.Name}: empty RunGuid`)
		return "Failed", session.Profile.Gems
	end

	-- Strict idempotency guards (already committed or already in flight)
	if session.SettledRunGuidSet[runGuid] then
		warn(`[ProfileService] Duplicate permanent settlement ignored for {player.Name} (RunGuid={runGuid} already saved)`)
		return "Saved", session.Profile.Gems
	end

	if session.PendingSettlementGuids[runGuid] then
		warn(`[ProfileService] Duplicate permanent settlement ignored for {player.Name} (RunGuid={runGuid} already pending)`)
		return "Pending", session.Profile.Gems
	end

	-- Build immutable commit payload (verified server Victory requires BossKillCount > 0)
	local verifiedResult = if state.Result == "Victory" and state.BossKillCount > 0 then "Victory" else "Defeat"
	local commit: RunSettlementCommit = {
		RunGuid = runGuid,
		GemsEarned = math.max(0, math.floor(summary.GemsEarned)),
		Result = verifiedResult,
		Wave = math.max(0, math.floor(state.CurrentWave)),
		SurvivalTime = math.max(0, math.floor(state.SurvivalTime)),
		Kills = math.max(0, math.floor(state.KillCount)),
		EliteKills = math.max(0, math.floor(state.EliteKillCount)),
		BossDefeated = state.BossKillCount > 0,
		Score = math.max(0, math.floor(summary.Score)),
		Level = math.max(1, math.floor(state.Level)),
		AchievedAt = os.time(),
	}

	-- Claim in-flight lock BEFORE spawning atomic UpdateAsync commit
	session.PendingSettlementGuids[runGuid] = true
	task.spawn(commitRunSettlement, session, commit, onStatusUpdated)

	return "Pending", session.Profile.Gems
end

function ProfileService.ForceSavePlayer(player: Player): boolean
	local session = sessions[player]
	if not session then
		return false
	end
	return saveSession(session, false)
end

return ProfileService

--!strict
--[[
	ProfileMigration.luau
	Default profile construction, sequential versioned schema migration pipeline (v1 -> v2 -> v3 -> v4),
	deep-cloning, and strict allow-list sanitization for ArenaGear Permanent Profile documents.

	Guarantees:
	- Sequential migrations preserve ALL existing Gems, Characters, Weapons, Achievements, BestRun,
	  TotalRuns, TotalWins, TotalKills, TotalPlayTime without ever resetting old archives.
	- v3 -> v4 upgrades legacy Achievements timestamps into structured AchievementRecord entries and
	  initializes AchievementStats, MonsterCodex, EquipmentCodex, and SynergyCodex with allow-list ID filtering.
	- Forbidden run-scoped fields (Coins, RunCoins, Level, XP, EquipmentSlots, Upgrades, Model/UI data)
	  are strictly stripped and NEVER written to DataStore.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local SharedFolder = ReplicatedStorage:WaitForChild("Shared")
local ProfileSharedFolder = SharedFolder:WaitForChild("Profile")
local ProfileConfig = require(ProfileSharedFolder:WaitForChild("ProfileConfig") :: ModuleScript)
local CharacterSharedFolder = SharedFolder:WaitForChild("Character")
local CharacterConfig = require(CharacterSharedFolder:WaitForChild("CharacterConfig") :: ModuleScript)
local WeaponSharedFolder = SharedFolder:WaitForChild("Weapon")
local WeaponUnlockConfig = require(WeaponSharedFolder:WaitForChild("WeaponUnlockConfig") :: ModuleScript)
local AchievementSharedFolder = SharedFolder:WaitForChild("Achievement")
local AchievementConfig = require(AchievementSharedFolder:WaitForChild("AchievementConfig") :: ModuleScript)
local CodexSharedFolder = SharedFolder:WaitForChild("Codex")
local CodexConfig = require(CodexSharedFolder:WaitForChild("CodexConfig") :: ModuleScript)

export type BestRunRecord = ProfileConfig.BestRunRecord
export type AchievementRecord = ProfileConfig.AchievementRecord
export type AchievementStatsData = ProfileConfig.AchievementStatsData
export type MonsterCodexEntry = ProfileConfig.MonsterCodexEntry
export type EquipmentCodexEntry = ProfileConfig.EquipmentCodexEntry
export type SynergyCodexEntry = ProfileConfig.SynergyCodexEntry
export type ProfileData = ProfileConfig.ProfileData
export type SessionLockInfo = ProfileConfig.SessionLockInfo
export type ProfileEnvelopeMeta = ProfileConfig.ProfileEnvelopeMeta
export type StoredProfileDocument = ProfileConfig.StoredProfileDocument

type VersionMigrator = (rawProfile: { [string]: any }) -> ()

local ProfileMigration = {}

-- Sequential version migrators keyed by source DataVersion (never skips or removes historical migrators)
local MIGRATORS: { [number]: VersionMigrator } = {
	-- v1 -> v2: introduce SelectedCharacter while preserving all v1 progress
	[1] = function(rawProfile: { [string]: any })
		local defaultChar = ProfileConfig.Defaults.DefaultCharacterId
		if typeof(rawProfile.UnlockedCharacters) ~= "table" then
			rawProfile.UnlockedCharacters = { defaultChar }
		elseif table.find(rawProfile.UnlockedCharacters :: { any }, defaultChar) == nil then
			table.insert(rawProfile.UnlockedCharacters :: { any }, 1, defaultChar)
		end

		if typeof(rawProfile.SelectedCharacter) ~= "string" or rawProfile.SelectedCharacter == "" then
			rawProfile.SelectedCharacter = defaultChar
		end
		rawProfile.DataVersion = 2
	end,

	-- v2 -> v3: introduce SelectedWeapon while preserving all v1/v2 progress
	[2] = function(rawProfile: { [string]: any })
		local defaultWeapon = ProfileConfig.Defaults.DefaultWeaponId
		if typeof(rawProfile.UnlockedWeapons) ~= "table" then
			rawProfile.UnlockedWeapons = { defaultWeapon }
		elseif table.find(rawProfile.UnlockedWeapons :: { any }, defaultWeapon) == nil then
			table.insert(rawProfile.UnlockedWeapons :: { any }, 1, defaultWeapon)
		end

		if typeof(rawProfile.SelectedWeapon) ~= "string" or rawProfile.SelectedWeapon == "" then
			rawProfile.SelectedWeapon = defaultWeapon
		end
		rawProfile.DataVersion = 3
	end,

	-- v3 -> v4: upgrade Achievements to structured records & initialize AchievementStats + Codex tables
	[3] = function(rawProfile: { [string]: any })
		local upgradedAchievements: { [string]: any } = {}
		if typeof(rawProfile.Achievements) == "table" then
			for id, val in pairs(rawProfile.Achievements :: { [any]: any }) do
				if typeof(id) == "string" and #id > 0 then
					if typeof(val) == "number" and val == val and val >= 0 then
						upgradedAchievements[id] = {
							UnlockedAt = math.floor(val),
							RewardClaimed = false,
							ClaimedAt = 0,
						}
					elseif typeof(val) == "table" then
						upgradedAchievements[id] = val
					elseif val == true then
						upgradedAchievements[id] = {
							UnlockedAt = os.time(),
							RewardClaimed = false,
							ClaimedAt = 0,
						}
					end
				end
			end
		end
		rawProfile.Achievements = upgradedAchievements

		if typeof(rawProfile.AchievementStats) ~= "table" then
			local bestSurv = 0
			local bestLv = 1
			if typeof(rawProfile.BestRun) == "table" then
				local br = rawProfile.BestRun :: { [string]: any }
				if typeof(br.SurvivalTime) == "number" and br.SurvivalTime == br.SurvivalTime then
					bestSurv = math.max(0, math.floor(br.SurvivalTime))
				end
				if typeof(br.Level) == "number" and br.Level == br.Level then
					bestLv = math.max(1, math.floor(br.Level))
				end
			end
			rawProfile.AchievementStats = {
				BestSurvivalTime = bestSurv,
				BestRunLevel = bestLv,
				MaxRunEquipmentSlots = 0,
			}
		end

		if typeof(rawProfile.MonsterCodex) ~= "table" then
			rawProfile.MonsterCodex = {}
		end
		if typeof(rawProfile.EquipmentCodex) ~= "table" then
			rawProfile.EquipmentCodex = {}
		end
		if typeof(rawProfile.SynergyCodex) ~= "table" then
			rawProfile.SynergyCodex = {}
		end
		rawProfile.DataVersion = 4
	end,
}

local function sanitizeNonNegativeInt(raw: any, fallback: number): number
	if typeof(raw) ~= "number" or raw ~= raw or raw == math.huge or raw == -math.huge then
		return fallback
	end
	return math.max(0, math.floor(raw))
end

local function sanitizeStringSetList(raw: any, requiredDefaultId: string, validator: ((string) -> boolean)?): { string }
	local seen: { [string]: boolean } = {}
	local list: { string } = {}

	if typeof(raw) == "table" then
		for k, v in pairs(raw :: { [any]: any }) do
			local candidate: string? = nil
			if typeof(v) == "string" and #v > 0 then
				candidate = v
			elseif typeof(k) == "string" and #k > 0 and v == true then
				candidate = k
			end

			if candidate and not seen[candidate] then
				if validator == nil or validator(candidate) then
					seen[candidate] = true
					table.insert(list, candidate)
				end
			end
		end
	end

	if not seen[requiredDefaultId] then
		table.insert(list, 1, requiredDefaultId)
	end

	return list
end

local function sanitizeSelectedCharacter(rawSelected: any, unlockedCharacters: { string }): string
	local defaultChar = ProfileConfig.Defaults.DefaultCharacterId
	if typeof(rawSelected) == "string" and #rawSelected > 0 then
		if CharacterConfig.IsValidCharacterId(rawSelected) and table.find(unlockedCharacters, rawSelected) ~= nil then
			return rawSelected
		end
	end
	return defaultChar
end

local function sanitizeSelectedWeapon(rawSelected: any, unlockedWeapons: { string }): string
	local defaultWeapon = ProfileConfig.Defaults.DefaultWeaponId
	if typeof(rawSelected) == "string" and #rawSelected > 0 then
		if WeaponUnlockConfig.IsValidWeaponId(rawSelected) and table.find(unlockedWeapons, rawSelected) ~= nil then
			return rawSelected
		end
	end
	return defaultWeapon
end

local function sanitizeAchievements(raw: any): { [string]: AchievementRecord }
	local clean: { [string]: AchievementRecord } = {}
	if typeof(raw) ~= "table" then
		return clean
	end

	for id, val in pairs(raw :: { [any]: any }) do
		if typeof(id) == "string" and AchievementConfig.IsValidId(id) then
			if typeof(val) == "table" then
				local rec = val :: { [string]: any }
				local unlockedAt = sanitizeNonNegativeInt(rec.UnlockedAt, 0)
				local claimed = rec.RewardClaimed == true
				local claimedAt = if claimed then sanitizeNonNegativeInt(rec.ClaimedAt, unlockedAt) else 0
				if unlockedAt > 0 or claimed then
					clean[id] = {
						UnlockedAt = if unlockedAt > 0 then unlockedAt else os.time(),
						RewardClaimed = claimed,
						ClaimedAt = claimedAt,
					}
				end
			elseif typeof(val) == "number" and val == val and val > 0 then
				clean[id] = {
					UnlockedAt = math.floor(val),
					RewardClaimed = false,
					ClaimedAt = 0,
				}
			elseif val == true then
				clean[id] = {
					UnlockedAt = os.time(),
					RewardClaimed = false,
					ClaimedAt = 0,
				}
			end
		end
	end

	return clean
end

local function createDefaultAchievementStats(): AchievementStatsData
	return {
		BestSurvivalTime = 0,
		BestRunLevel = 1,
		MaxRunEquipmentSlots = 0,
	}
end

local function sanitizeAchievementStats(raw: any, bestRun: BestRunRecord): AchievementStatsData
	if typeof(raw) ~= "table" then
		return {
			BestSurvivalTime = bestRun.SurvivalTime,
			BestRunLevel = math.max(1, bestRun.Level),
			MaxRunEquipmentSlots = 0,
		}
	end
	local tbl = raw :: { [string]: any }
	return {
		BestSurvivalTime = math.max(bestRun.SurvivalTime, sanitizeNonNegativeInt(tbl.BestSurvivalTime, 0)),
		BestRunLevel = math.max(1, bestRun.Level, sanitizeNonNegativeInt(tbl.BestRunLevel, 1)),
		MaxRunEquipmentSlots = sanitizeNonNegativeInt(tbl.MaxRunEquipmentSlots, 0),
	}
end

local function sanitizeMonsterCodex(raw: any): { [string]: MonsterCodexEntry }
	local clean: { [string]: MonsterCodexEntry } = {}
	if typeof(raw) ~= "table" then
		return clean
	end

	for id, val in pairs(raw :: { [any]: any }) do
		if typeof(id) == "string" and CodexConfig.IsValidMonsterId(id) and typeof(val) == "table" then
			local tbl = val :: { [string]: any }
			local killCount = sanitizeNonNegativeInt(tbl.KillCount, 0)
			local discovered = (tbl.Discovered == true) or (killCount > 0)
			if discovered then
				clean[id] = {
					Discovered = true,
					FirstDiscoveredAt = sanitizeNonNegativeInt(tbl.FirstDiscoveredAt, 0),
					KillCount = killCount,
				}
			end
		end
	end

	return clean
end

local function sanitizeEquipmentCodex(raw: any): { [string]: EquipmentCodexEntry }
	local clean: { [string]: EquipmentCodexEntry } = {}
	if typeof(raw) ~= "table" then
		return clean
	end

	for id, val in pairs(raw :: { [any]: any }) do
		if typeof(id) == "string" and CodexConfig.IsValidEquipmentId(id) and typeof(val) == "table" then
			local tbl = val :: { [string]: any }
			local obtainCount = sanitizeNonNegativeInt(tbl.ObtainCount, 0)
			local discovered = (tbl.Discovered == true) or (obtainCount > 0)
			if discovered then
				clean[id] = {
					Discovered = true,
					FirstDiscoveredAt = sanitizeNonNegativeInt(tbl.FirstDiscoveredAt, 0),
					ObtainCount = math.max(1, obtainCount),
				}
			end
		end
	end

	return clean
end

local function sanitizeSynergyCodex(raw: any): { [string]: SynergyCodexEntry }
	local clean: { [string]: SynergyCodexEntry } = {}
	if typeof(raw) ~= "table" then
		return clean
	end

	for id, val in pairs(raw :: { [any]: any }) do
		if typeof(id) == "string" and CodexConfig.IsValidSynergyId(id) and typeof(val) == "table" then
			local tbl = val :: { [string]: any }
			local activationCount = sanitizeNonNegativeInt(tbl.ActivationCount, 0)
			local discovered = (tbl.Discovered == true) or (activationCount > 0)
			if discovered then
				clean[id] = {
					Discovered = true,
					FirstDiscoveredAt = sanitizeNonNegativeInt(tbl.FirstDiscoveredAt, 0),
					ActivationCount = math.max(1, activationCount),
				}
			end
		end
	end

	return clean
end

local function createDefaultBestRun(): BestRunRecord
	return {
		Result = "None",
		Wave = 0,
		SurvivalTime = 0,
		Kills = 0,
		EliteKills = 0,
		BossDefeated = false,
		Score = 0,
		Level = 1,
		AchievedAt = 0,
	}
end

local function sanitizeBestRun(raw: any): BestRunRecord
	if typeof(raw) ~= "table" then
		return createDefaultBestRun()
	end
	local tbl = raw :: { [string]: any }
	local resultStr = if tbl.Result == "Victory" or tbl.Result == "Defeat" or tbl.Result == "None"
		then tbl.Result :: string
		else "None"

	return {
		Result = resultStr,
		Wave = sanitizeNonNegativeInt(tbl.Wave, 0),
		SurvivalTime = sanitizeNonNegativeInt(tbl.SurvivalTime, 0),
		Kills = sanitizeNonNegativeInt(tbl.Kills, 0),
		EliteKills = sanitizeNonNegativeInt(tbl.EliteKills, 0),
		BossDefeated = tbl.BossDefeated == true,
		Score = sanitizeNonNegativeInt(tbl.Score, 0),
		Level = math.max(1, sanitizeNonNegativeInt(tbl.Level, 1)),
		AchievedAt = sanitizeNonNegativeInt(tbl.AchievedAt, 0),
	}
end

local function sanitizeSessionLock(raw: any): SessionLockInfo?
	if typeof(raw) ~= "table" then
		return nil
	end
	local tbl = raw :: { [string]: any }
	if typeof(tbl.ServerId) ~= "string" or typeof(tbl.LockToken) ~= "string" or tbl.LockToken == "" then
		return nil
	end
	return {
		ServerId = tbl.ServerId,
		LockToken = tbl.LockToken,
		UpdatedAt = sanitizeNonNegativeInt(tbl.UpdatedAt, 0),
	}
end

local function sanitizeSettledRunGuids(raw: any): { string }
	local list: { string } = {}
	local seen: { [string]: boolean } = {}
	if typeof(raw) ~= "table" then
		return list
	end

	local maxKeep = ProfileConfig.DataStore.MaxSettledRunGuids
	for _, entry in ipairs(raw :: { any }) do
		if typeof(entry) == "string" and #entry > 0 and not seen[entry] then
			seen[entry] = true
			table.insert(list, entry)
		end
	end

	while #list > maxKeep do
		table.remove(list, 1)
	end
	return list
end

function ProfileMigration.CreateDefaultProfile(): ProfileData
	return {
		Gems = ProfileConfig.Defaults.StartingGems,
		UnlockedCharacters = { ProfileConfig.Defaults.DefaultCharacterId },
		SelectedCharacter = ProfileConfig.Defaults.DefaultCharacterId,
		UnlockedWeapons = { ProfileConfig.Defaults.DefaultWeaponId },
		SelectedWeapon = ProfileConfig.Defaults.DefaultWeaponId,
		Achievements = {},
		AchievementStats = createDefaultAchievementStats(),
		MonsterCodex = {},
		EquipmentCodex = {},
		SynergyCodex = {},
		BestRun = createDefaultBestRun(),
		TotalRuns = 0,
		TotalWins = 0,
		TotalKills = 0,
		TotalPlayTime = 0,
		DataVersion = ProfileConfig.DataVersion,
	}
end

function ProfileMigration.CreateDefaultDocument(): StoredProfileDocument
	return {
		Profile = ProfileMigration.CreateDefaultProfile(),
		Meta = {
			SessionLock = nil,
			SettledRunGuids = {},
			LastSavedAt = 0,
		},
	}
end

function ProfileMigration.DeepCopyProfile(profile: ProfileData): ProfileData
	local achievementsCopy: { [string]: AchievementRecord } = {}
	for id, rec in pairs(profile.Achievements) do
		achievementsCopy[id] = {
			UnlockedAt = rec.UnlockedAt,
			RewardClaimed = rec.RewardClaimed,
			ClaimedAt = rec.ClaimedAt,
		}
	end

	local monsterCopy: { [string]: MonsterCodexEntry } = {}
	for id, entry in pairs(profile.MonsterCodex) do
		monsterCopy[id] = {
			Discovered = entry.Discovered,
			FirstDiscoveredAt = entry.FirstDiscoveredAt,
			KillCount = entry.KillCount,
		}
	end

	local equipCopy: { [string]: EquipmentCodexEntry } = {}
	for id, entry in pairs(profile.EquipmentCodex) do
		equipCopy[id] = {
			Discovered = entry.Discovered,
			FirstDiscoveredAt = entry.FirstDiscoveredAt,
			ObtainCount = entry.ObtainCount,
		}
	end

	local synCopy: { [string]: SynergyCodexEntry } = {}
	for id, entry in pairs(profile.SynergyCodex) do
		synCopy[id] = {
			Discovered = entry.Discovered,
			FirstDiscoveredAt = entry.FirstDiscoveredAt,
			ActivationCount = entry.ActivationCount,
		}
	end

	return {
		Gems = profile.Gems,
		UnlockedCharacters = table.clone(profile.UnlockedCharacters),
		SelectedCharacter = profile.SelectedCharacter,
		UnlockedWeapons = table.clone(profile.UnlockedWeapons),
		SelectedWeapon = profile.SelectedWeapon,
		Achievements = achievementsCopy,
		AchievementStats = {
			BestSurvivalTime = profile.AchievementStats.BestSurvivalTime,
			BestRunLevel = profile.AchievementStats.BestRunLevel,
			MaxRunEquipmentSlots = profile.AchievementStats.MaxRunEquipmentSlots,
		},
		MonsterCodex = monsterCopy,
		EquipmentCodex = equipCopy,
		SynergyCodex = synCopy,
		BestRun = {
			Result = profile.BestRun.Result,
			Wave = profile.BestRun.Wave,
			SurvivalTime = profile.BestRun.SurvivalTime,
			Kills = profile.BestRun.Kills,
			EliteKills = profile.BestRun.EliteKills,
			BossDefeated = profile.BestRun.BossDefeated,
			Score = profile.BestRun.Score,
			Level = profile.BestRun.Level,
			AchievedAt = profile.BestRun.AchievedAt,
		},
		TotalRuns = profile.TotalRuns,
		TotalWins = profile.TotalWins,
		TotalKills = profile.TotalKills,
		TotalPlayTime = profile.TotalPlayTime,
		DataVersion = profile.DataVersion,
	}
end

--[[
	Migrates and sanitizes any raw DataStore value into a clean vCurrent StoredProfileDocument.
	Returns (document, wasMigratedOrInitialized).
	Strictly projects allow-listed permanent ProfileData fields so run-scoped data can never leak into DataStore.
]]
function ProfileMigration.MigrateAndSanitize(raw: any): (StoredProfileDocument, boolean)
	if raw == nil then
		return ProfileMigration.CreateDefaultDocument(), true
	end

	if typeof(raw) ~= "table" then
		warn(`[ProfileMigration] Unexpected non-table raw DataStore value ({typeof(raw)}); cannot safely parse`)
		return ProfileMigration.CreateDefaultDocument(), true
	end

	local rawTable = raw :: { [string]: any }
	local rawProfile: { [string]: any }
	local rawMeta: { [string]: any }? = nil
	local wasModified = false

	if typeof(rawTable.Profile) == "table" then
		rawProfile = table.clone(rawTable.Profile :: { [string]: any })
		if typeof(rawTable.Meta) == "table" then
			rawMeta = rawTable.Meta :: { [string]: any }
		end
	else
		rawProfile = table.clone(rawTable)
		wasModified = true
	end

	-- Sequential migration chain: runs [1], [2], [3], ... in strict order without skipping
	local sourceVersion = sanitizeNonNegativeInt(rawProfile.DataVersion, 0)
	if sourceVersion < ProfileConfig.DataVersion then
		local cursor = math.max(1, sourceVersion)
		while cursor < ProfileConfig.DataVersion do
			local migrator = MIGRATORS[cursor]
			if migrator then
				migrator(rawProfile)
			end
			cursor += 1
		end
		wasModified = true
	end

	local cleanUnlockedCharacters = sanitizeStringSetList(
		rawProfile.UnlockedCharacters,
		ProfileConfig.Defaults.DefaultCharacterId,
		CharacterConfig.IsValidCharacterId
	)
	local cleanSelectedCharacter = sanitizeSelectedCharacter(rawProfile.SelectedCharacter, cleanUnlockedCharacters)

	local cleanUnlockedWeapons = sanitizeStringSetList(
		rawProfile.UnlockedWeapons,
		ProfileConfig.Defaults.DefaultWeaponId,
		WeaponUnlockConfig.IsValidWeaponId
	)
	local cleanSelectedWeapon = sanitizeSelectedWeapon(rawProfile.SelectedWeapon, cleanUnlockedWeapons)

	local cleanBestRun = sanitizeBestRun(rawProfile.BestRun)

	-- Strict allow-list projection (EXACTLY permanent ProfileData fields; strips any run-scoped fields)
	local cleanProfile: ProfileData = {
		Gems = sanitizeNonNegativeInt(rawProfile.Gems, ProfileConfig.Defaults.StartingGems),
		UnlockedCharacters = cleanUnlockedCharacters,
		SelectedCharacter = cleanSelectedCharacter,
		UnlockedWeapons = cleanUnlockedWeapons,
		SelectedWeapon = cleanSelectedWeapon,
		Achievements = sanitizeAchievements(rawProfile.Achievements),
		AchievementStats = sanitizeAchievementStats(rawProfile.AchievementStats, cleanBestRun),
		MonsterCodex = sanitizeMonsterCodex(rawProfile.MonsterCodex),
		EquipmentCodex = sanitizeEquipmentCodex(rawProfile.EquipmentCodex),
		SynergyCodex = sanitizeSynergyCodex(rawProfile.SynergyCodex),
		BestRun = cleanBestRun,
		TotalRuns = sanitizeNonNegativeInt(rawProfile.TotalRuns, 0),
		TotalWins = sanitizeNonNegativeInt(rawProfile.TotalWins, 0),
		TotalKills = sanitizeNonNegativeInt(rawProfile.TotalKills, 0),
		TotalPlayTime = sanitizeNonNegativeInt(rawProfile.TotalPlayTime, 0),
		DataVersion = math.max(ProfileConfig.DataVersion, sourceVersion),
	}

	local cleanMeta: ProfileEnvelopeMeta = {
		SessionLock = if rawMeta then sanitizeSessionLock(rawMeta.SessionLock) else nil,
		SettledRunGuids = if rawMeta then sanitizeSettledRunGuids(rawMeta.SettledRunGuids) else {},
		LastSavedAt = if rawMeta then sanitizeNonNegativeInt(rawMeta.LastSavedAt, 0) else 0,
	}

	return {
		Profile = cleanProfile,
		Meta = cleanMeta,
	}, wasModified
end

return ProfileMigration

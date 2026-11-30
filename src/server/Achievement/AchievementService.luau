--!strict
--[[
	AchievementService.luau
	Server-authoritative permanent Achievement evaluation, throttled unlock notifications,
	atomic Gems reward claiming, and unified Codex+Achievement client synchronization (Stage 7.5).

	Security Guarantees:
	- 100% server-computed conditions and server-read Gems rewards (AchievementConfig).
	- Atomic Gems grant + RewardClaimed persistence via ProfileService.ClaimAchievementReward (pure UpdateAsync).
	- Strict anti-duplicate claim protection (ProfileService PendingAchievementClaims + persisted RewardClaimed).
	- ReadOnly fallback profiles can NEVER claim permanent Gems rewards.
	- Event-driven ONLY (zero Heartbeat polling); owns minimal C->S CodexAction remote & reuses S->C ProgressionEvents.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local SharedFolder = ReplicatedStorage:WaitForChild("Shared")
local AchievementSharedFolder = SharedFolder:WaitForChild("Achievement")
local AchievementConfig = require(AchievementSharedFolder:WaitForChild("AchievementConfig") :: ModuleScript)
local CodexSharedFolder = SharedFolder:WaitForChild("Codex")
local CodexConfig = require(CodexSharedFolder:WaitForChild("CodexConfig") :: ModuleScript)
local RunSharedFolder = SharedFolder:WaitForChild("Run")
local WaveConfig = require(RunSharedFolder:WaitForChild("WaveConfig") :: ModuleScript)

local ServerFolder = (script.Parent :: Instance).Parent :: Folder
local ProfileFolder = ServerFolder:WaitForChild("Profile") :: Folder
local ProfileService = require(ProfileFolder:WaitForChild("ProfileService") :: ModuleScript)

local CodexFolder = ServerFolder:WaitForChild("Codex") :: Folder
local CodexService = require(CodexFolder:WaitForChild("CodexService") :: ModuleScript)

local ProgressionFolder = ServerFolder:WaitForChild("Progression") :: Folder
local PlayerProgressionService = require(ProgressionFolder:WaitForChild("PlayerProgressionService") :: ModuleScript)

local EquipmentFolder = ServerFolder:WaitForChild("Equipment") :: Folder
local EquipmentService = require(EquipmentFolder:WaitForChild("EquipmentService") :: ModuleScript)

local AchievementService = {}

local isInitialized = false
local codexActionRemote: RemoteEvent? = nil
local busyClaimPlayers: { [Player]: boolean } = {}
local lastActionTime: { [Player]: number } = {}
local pendingClaimStatusByPlayer: { [Player]: { [string]: AchievementConfig.AchievementClaimSaveStatus } } = {}
local toastQueues: { [Player]: { AchievementConfig.AchievementDefinition } } = {}
local toastDraining: { [Player]: boolean } = {}

local ELITE_MONSTER_ID = WaveConfig.EliteProfile.Name
local BOSS_MONSTER_ID = WaveConfig.BossProfile.Name

local function ensureCodexActionRemote(): RemoteEvent
	if codexActionRemote and codexActionRemote.Parent then
		return codexActionRemote
	end

	local remotesFolder = ReplicatedStorage:FindFirstChild(CodexConfig.Remotes.FolderName)
	if not remotesFolder then
		local created = Instance.new("Folder")
		created.Name = CodexConfig.Remotes.FolderName
		created.Parent = ReplicatedStorage
		remotesFolder = created
	end

	local existing = remotesFolder:FindFirstChild(CodexConfig.Remotes.CodexActionRemoteName)
	if existing and existing:IsA("RemoteEvent") then
		codexActionRemote = existing
		return existing
	end

	local remote = Instance.new("RemoteEvent")
	remote.Name = CodexConfig.Remotes.CodexActionRemoteName
	remote.Parent = remotesFolder
	codexActionRemote = remote
	return remote
end

local function computeMetricValue(
	profile: ProfileService.ProfileData,
	metric: AchievementConfig.AchievementMetricKey
): number
	if metric == "TotalKills" then
		local codexTotalKills = 0
		for _, entry in pairs(profile.MonsterCodex) do
			codexTotalKills += entry.KillCount
		end
		return math.max(profile.TotalKills, codexTotalKills)
	elseif metric == "TotalEliteKills" then
		local eliteEntry = profile.MonsterCodex[ELITE_MONSTER_ID]
		return if eliteEntry then eliteEntry.KillCount else 0
	elseif metric == "TotalBossKills" then
		local bossEntry = profile.MonsterCodex[BOSS_MONSTER_ID]
		return if bossEntry then bossEntry.KillCount else 0
	elseif metric == "TotalRuns" then
		return profile.TotalRuns
	elseif metric == "TotalWins" then
		return profile.TotalWins
	elseif metric == "BestSurvivalTime" then
		return math.max(profile.BestRun.SurvivalTime, profile.AchievementStats.BestSurvivalTime)
	elseif metric == "BestRunLevel" then
		return math.max(profile.BestRun.Level, profile.AchievementStats.BestRunLevel)
	elseif metric == "UnlockedEquipmentCount" then
		local count = 0
		for _, entry in pairs(profile.EquipmentCodex) do
			if entry.Discovered then
				count += 1
			end
		end
		return count
	elseif metric == "UnlockedWeaponCount" then
		return #profile.UnlockedWeapons
	elseif metric == "UnlockedCharacterCount" then
		return #profile.UnlockedCharacters
	elseif metric == "MaxRunEquipmentSlots" then
		return profile.AchievementStats.MaxRunEquipmentSlots
	elseif metric == "SynergyFlameActivated" then
		local syn = profile.SynergyCodex["FlameSynergy"]
		return if syn and syn.ActivationCount > 0 then 1 else 0
	elseif metric == "SynergyThunderActivated" then
		local syn = profile.SynergyCodex["ThunderSynergy"]
		return if syn and syn.ActivationCount > 0 then 1 else 0
	end
	return 0
end

local function enqueueUnlockToast(player: Player, def: AchievementConfig.AchievementDefinition)
	if not player.Parent then
		return
	end
	local queue = toastQueues[player]
	if not queue then
		queue = {}
		toastQueues[player] = queue
	end
	table.insert(queue, def)

	if toastDraining[player] then
		return
	end
	toastDraining[player] = true

	task.spawn(function()
		while player.Parent do
			local q = toastQueues[player]
			if not q or #q == 0 then
				break
			end
			local nextDef = table.remove(q, 1)
			if nextDef then
				local payload: AchievementConfig.AchievementUnlockedToastPayload = {
					Type = "AchievementUnlocked",
					AchievementId = nextDef.Id,
					DisplayName = nextDef.DisplayName,
					RewardGems = nextDef.RewardGems,
				}
				PlayerProgressionService.SendToPlayer(player, payload)
			end
			task.wait(CodexConfig.Security.ToastCooldownSeconds)
		end
		toastDraining[player] = nil
	end)
end

local function sendClaimStatus(
	player: Player,
	achievementId: string,
	status: AchievementConfig.AchievementClaimSaveStatus,
	rewardGems: number,
	gemsBalance: number,
	message: string
)
	if not player.Parent then
		return
	end
	local payload: AchievementConfig.AchievementClaimStatusPayload = {
		Type = "AchievementClaimStatus",
		AchievementId = achievementId,
		Status = status,
		RewardGems = rewardGems,
		GemsBalance = gemsBalance,
		Message = message,
	}
	PlayerProgressionService.SendToPlayer(player, payload)
end

function AchievementService.SyncToClient(player: Player)
	if not player.Parent then
		return
	end
	local profile = ProfileService.GetProfileSnapshot(player)
	if not profile then
		return
	end

	local statusMap = pendingClaimStatusByPlayer[player]
	local achList: { AchievementConfig.AchievementEntryDTO } = {}

	for _, def in ipairs(AchievementConfig.List) do
		local rawProgress = computeMetricValue(profile, def.Metric)
		local rec = profile.Achievements[def.Id]
		local unlocked = rec ~= nil
		local claimed = rec ~= nil and rec.RewardClaimed == true
		local claimStatus: AchievementConfig.AchievementClaimSaveStatus = if claimed
			then "Saved"
			elseif statusMap and statusMap[def.Id] then statusMap[def.Id]
			else "Idle"

		table.insert(achList, {
			Id = def.Id,
			Progress = math.min(def.TargetValue, math.max(0, math.floor(rawProgress))),
			Target = def.TargetValue,
			Unlocked = unlocked,
			UnlockedAt = if rec then rec.UnlockedAt else 0,
			RewardClaimed = claimed,
			ClaimStatus = claimStatus,
		})
	end

	local payload: CodexConfig.CodexAchievementSyncPayload = {
		Type = "CodexAchievementSync",
		Gems = profile.Gems,
		ProfileWritable = ProfileService.CanSaveProfile(player),
		Achievements = achList,
		Monsters = CodexService.BuildMonstersDTO(profile),
		Equipments = CodexService.BuildEquipmentsDTO(profile),
		Synergies = CodexService.BuildSynergiesDTO(profile),
	}
	PlayerProgressionService.SendToPlayer(player, payload)
end

--[[
	Evaluates all 20 achievements strictly on the server for this player.
	Unlocks newly satisfied achievements (without granting Gems yet; Gems are claimed atomically).
]]
function AchievementService.EvaluatePlayerAchievements(player: Player, syncAfter: boolean?): number
	if not player.Parent then
		return 0
	end
	local profile = ProfileService.GetProfileSnapshot(player)
	if not profile then
		return 0
	end

	local newlyUnlockedCount = 0
	for _, def in ipairs(AchievementConfig.List) do
		if profile.Achievements[def.Id] ~= nil then
			continue
		end
		local progress = computeMetricValue(profile, def.Metric)
		if progress >= def.TargetValue then
			if ProfileService.UnlockAchievement(player, def.Id) then
				newlyUnlockedCount += 1
				enqueueUnlockToast(player, def)
				print(`[AchievementService] {player.Name} unlocked achievement '{def.Id}' ({def.DisplayName})`)
			end
		end
	end

	if newlyUnlockedCount > 0 or syncAfter == true then
		AchievementService.SyncToClient(player)
	end
	return newlyUnlockedCount
end

function AchievementService.OnRunSettled(player: Player, survivalSeconds: number, finalLevel: number)
	if not player.Parent then
		return
	end
	ProfileService.UpdateAchievementHighWatermarks(player, survivalSeconds, finalLevel, nil)
	AchievementService.EvaluatePlayerAchievements(player, true)
end

function AchievementService.OnMetaUnlockChanged(player: Player)
	if not player.Parent then
		return
	end
	AchievementService.EvaluatePlayerAchievements(player, true)
end

function AchievementService.ClaimAchievementReward(player: Player, achievementId: string): (AchievementConfig.AchievementClaimSaveStatus, string)
	if not player.Parent then
		return "Failed", "玩家已离线"
	end

	local def = AchievementConfig.GetById(achievementId)
	if not def then
		warn(`[AchievementService] Rejected ClaimAchievementReward with unknown ID '{tostring(achievementId)}' from {player.Name}`)
		return "Failed", "无效的成就 ID"
	end

	-- Re-evaluate once before checking unlock so freshly reached achievements are always recognized
	AchievementService.EvaluatePlayerAchievements(player, false)

	local profile = ProfileService.GetProfileSnapshot(player)
	if not profile then
		return "ReadOnly", "档案尚未加载"
	end

	local rec = profile.Achievements[def.Id]
	if not rec then
		warn(`[AchievementService] Rejected ClaimAchievementReward('{def.Id}') from {player.Name}: condition not met`)
		return "Failed", "尚未达成该成就条件"
	end

	if rec.RewardClaimed then
		return "Saved", "该成就奖励已领取，不可重复领取"
	end

	if not ProfileService.CanSaveProfile(player) then
		sendClaimStatus(player, def.Id, "ReadOnly", def.RewardGems, profile.Gems, "只读降级档案，无法发放永久宝石奖励")
		return "ReadOnly", "只读降级档案，无法发放永久宝石奖励"
	end

	local statusMap = pendingClaimStatusByPlayer[player]
	if not statusMap then
		statusMap = {}
		pendingClaimStatusByPlayer[player] = statusMap
	end

	local initialStatus, initialBalance = ProfileService.ClaimAchievementReward(
		player,
		def.Id,
		def.RewardGems,
		function(finalStatus: AchievementConfig.AchievementClaimSaveStatus, newBalance: number)
			if pendingClaimStatusByPlayer[player] then
				pendingClaimStatusByPlayer[player][def.Id] = finalStatus
			end

			local msg = if finalStatus == "Saved"
				then `成功领取 {def.DisplayName} 奖励（+{def.RewardGems} 宝石）！`
				elseif finalStatus == "ReadOnly" then "只读降级档案，未发放宝石"
				else "保存失败，暂未发放宝石，请稍后重试"

			sendClaimStatus(player, def.Id, finalStatus, def.RewardGems, newBalance, msg)
			AchievementService.SyncToClient(player)
		end
	)

	statusMap[def.Id] = initialStatus

	local initMsg = if initialStatus == "Pending"
		then "正在安全保存成就奖励..."
		elseif initialStatus == "Saved" then "该成就奖励已领取"
		elseif initialStatus == "ReadOnly" then "只读降级档案，无法发放永久宝石"
		else "无法发起领取，请稍后重试"

	sendClaimStatus(player, def.Id, initialStatus, def.RewardGems, initialBalance, initMsg)
	return initialStatus, initMsg
end

local function onCodexAction(player: Player, rawAction: any, rawTargetId: any)
	if typeof(rawAction) ~= "string" then
		warn(`[AchievementService] Rejected non-string CodexAction from {player.Name}`)
		return
	end

	if rawAction == "RequestSync" then
		AchievementService.EvaluatePlayerAchievements(player, true)
		return
	end

	local now = os.clock()
	local prev = lastActionTime[player] or 0
	if busyClaimPlayers[player] or (now - prev) < CodexConfig.Security.ActionCooldownSeconds then
		return
	end

	if rawAction == "ClaimAchievement" then
		if typeof(rawTargetId) ~= "string" then
			warn(`[AchievementService] Rejected non-string AchievementId from {player.Name}`)
			return
		end
		lastActionTime[player] = now
		busyClaimPlayers[player] = true

		local ok, err = pcall(function()
			AchievementService.ClaimAchievementReward(player, rawTargetId)
			AchievementService.SyncToClient(player)
		end)

		busyClaimPlayers[player] = nil
		if not ok then
			warn(`[AchievementService] Error claiming achievement '{rawTargetId}' for {player.Name}: {tostring(err)}`)
		end
	else
		warn(`[AchievementService] Rejected unknown CodexAction '{rawAction}' from {player.Name}`)
	end
end

function AchievementService.Init()
	if isInitialized then
		return
	end
	isInitialized = true

	local remote = ensureCodexActionRemote()
	remote.OnServerEvent:Connect(onCodexAction)

	-- 1. Re-evaluate on Codex updates (monster kills, equipment obtained, synergies activated)
	CodexService.RegisterCodexUpdatedHandler(function(player: Player, _category)
		AchievementService.EvaluatePlayerAchievements(player, true)
	end)

	-- 2. Track MaxRunEquipmentSlots high-watermark for FirstBuild / FullBuild
	EquipmentService.RegisterEquipmentObtainedHandler(function(player: Player, _equipId: string, distinctSlotCount: number)
		ProfileService.UpdateAchievementHighWatermarks(player, nil, nil, distinctSlotCount)
		AchievementService.EvaluatePlayerAchievements(player, false)
	end)

	-- 3. Track BestRunLevel live on level-ups for FirstLevelMilestone (5) / RapidGrowth (10)
	PlayerProgressionService.RegisterLevelUpHandler(function(player: Player, newLevel: number, _levelsGained: number)
		ProfileService.UpdateAchievementHighWatermarks(player, nil, newLevel, nil)
		AchievementService.EvaluatePlayerAchievements(player, false)
	end)

	-- 4. Evaluate & sync as soon as DataStore profile loads
	ProfileService.RegisterProfileLoadedHandler(function(player: Player)
		AchievementService.EvaluatePlayerAchievements(player, true)
	end)

	Players.PlayerRemoving:Connect(function(player: Player)
		busyClaimPlayers[player] = nil
		lastActionTime[player] = nil
		pendingClaimStatusByPlayer[player] = nil
		toastQueues[player] = nil
		toastDraining[player] = nil
	end)

	for _, player in ipairs(Players:GetPlayers()) do
		task.defer(function()
			AchievementService.EvaluatePlayerAchievements(player, true)
		end)
	end

	print(`[AchievementService] Initialized ({#AchievementConfig.List} achievements across 4 categories, atomic Gems claim)`)
end

return AchievementService

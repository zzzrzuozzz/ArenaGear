--!strict
--[[
	CharacterService.luau
	Server-authoritative character unlock, selection, and Run stat application service (Stage 7.3).

	Security & Architecture:
	- Reads unlock prices and BaseStatMultipliers STRICTLY from CharacterConfig (never trusts client).
	- Delegates atomic Gems deduction + UnlockedCharacters persistence to ProfileService.PurchaseCharacter.
	- Blocks mid-combat character switching / unlocking while RunStatus == "Active".
	- Applies CharacterMultipliers once per Run via PlayerStatsService.SetCharacterMultipliers (replaces cleanly, never stacks).
	- Reuses ReplicatedStorage.Remotes.ProgressionEvents (S->C) and owns minimal CharacterAction (C->S).
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local SharedFolder = ReplicatedStorage:WaitForChild("Shared")
local CharacterSharedFolder = SharedFolder:WaitForChild("Character")
local CharacterConfig = require(CharacterSharedFolder:WaitForChild("CharacterConfig") :: ModuleScript)

local ServerFolder = (script.Parent :: Instance).Parent :: Folder
local ProfileFolder = ServerFolder:WaitForChild("Profile") :: Folder
local ProfileService = require(ProfileFolder:WaitForChild("ProfileService") :: ModuleScript)

local ProgressionFolder = ServerFolder:WaitForChild("Progression") :: Folder
local PlayerStatsService = require(ProgressionFolder:WaitForChild("PlayerStatsService") :: ModuleScript)
local PlayerProgressionService = require(ProgressionFolder:WaitForChild("PlayerProgressionService") :: ModuleScript)

local RunFolder = ServerFolder:WaitForChild("Run") :: Folder
local RunStateService = require(RunFolder:WaitForChild("RunStateService") :: ModuleScript)

local AchievementFolder = ServerFolder:WaitForChild("Achievement") :: Folder
local AchievementService = require(AchievementFolder:WaitForChild("AchievementService") :: ModuleScript)

local CharacterService = {}

local isInitialized = false
local characterActionRemote: RemoteEvent? = nil
local busyPlayers: { [Player]: boolean } = {}
local lastActionTime: { [Player]: number } = {}

local function ensureCharacterActionRemote(): RemoteEvent
	if characterActionRemote and characterActionRemote.Parent then
		return characterActionRemote
	end

	local remotesFolder = ReplicatedStorage:FindFirstChild(CharacterConfig.Remotes.FolderName)
	if not remotesFolder then
		local created = Instance.new("Folder")
		created.Name = CharacterConfig.Remotes.FolderName
		created.Parent = ReplicatedStorage
		remotesFolder = created
	end

	local existing = remotesFolder:FindFirstChild(CharacterConfig.Remotes.CharacterActionRemoteName)
	if existing and existing:IsA("RemoteEvent") then
		characterActionRemote = existing
		return existing
	end

	local remote = Instance.new("RemoteEvent")
	remote.Name = CharacterConfig.Remotes.CharacterActionRemoteName
	remote.Parent = remotesFolder
	characterActionRemote = remote
	return remote
end

local function sendFeedback(
	player: Player,
	success: boolean,
	action: "Purchase" | "Select" | "Sync",
	characterId: string?,
	message: string
)
	if not player.Parent then
		return
	end
	local payload: CharacterConfig.CharacterFeedbackPayload = {
		Type = "CharacterFeedback",
		Success = success,
		Action = action,
		CharacterId = characterId,
		Message = message,
	}
	PlayerProgressionService.SendToPlayer(player, payload)
end

local function getValidatedSelectedDefinition(player: Player): CharacterConfig.CharacterDefinition
	local selectedId = ProfileService.GetSelectedCharacter(player)
	local def = CharacterConfig.GetById(selectedId)
	if def and ProfileService.HasUnlockedCharacter(player, def.CharacterId) then
		return def
	end
	return CharacterConfig.ById[CharacterConfig.DefaultCharacterId]
end

function CharacterService.GetUnlockedCharacters(player: Player): { string }
	return ProfileService.GetUnlockedCharacters(player)
end

function CharacterService.GetSelectedCharacter(player: Player): string
	return getValidatedSelectedDefinition(player).CharacterId
end

function CharacterService.SyncToClient(player: Player)
	if not player.Parent then
		return
	end
	local payload: CharacterConfig.CharacterSyncPayload = {
		Type = "CharacterSync",
		Gems = ProfileService.GetGems(player),
		UnlockedCharacters = CharacterService.GetUnlockedCharacters(player),
		SelectedCharacter = CharacterService.GetSelectedCharacter(player),
		CanSwitchNow = not RunStateService.IsRunActive(player),
		ProfileWritable = ProfileService.CanSaveProfile(player),
	}
	PlayerProgressionService.SendToPlayer(player, payload)
end

--[[
	Applies the player's validated SelectedCharacter multipliers cleanly to PlayerStatsService.
	Replaces CharacterMultipliers atomically (never stacks across restarts or respawns).
]]
function CharacterService.ApplySelectedCharacterToPlayer(
	player: Player,
	healToFull: boolean?
): CharacterConfig.CharacterDefinition
	local def = getValidatedSelectedDefinition(player)
	PlayerStatsService.SetCharacterMultipliers(player, def.CharacterId, def.BaseStatMultipliers, healToFull)
	return def
end

function CharacterService.PurchaseCharacter(player: Player, characterId: string): (boolean, string)
	if not player.Parent then
		return false, "玩家已离线"
	end

	if RunStateService.IsRunActive(player) then
		return false, "战斗进行中无法解锁角色，请在本局结束后操作"
	end

	local def = CharacterConfig.GetById(characterId)
	if not def then
		warn(`[CharacterService] Rejected PurchaseCharacter with unknown ID '{tostring(characterId)}' from {player.Name}`)
		return false, "无效的角色 ID"
	end

	if def.IsDefault or def.UnlockCost <= 0 then
		return false, "初始角色已免费解锁"
	end

	if not ProfileService.CanSaveProfile(player) then
		return false, "当前档案为只读降级或未加载状态，无法购买永久角色"
	end

	if ProfileService.HasUnlockedCharacter(player, def.CharacterId) then
		return false, `{def.DisplayName} 已解锁，无需重复购买`
	end

	-- Authoritative price read strictly from CharacterConfig + atomic UpdateAsync inside ProfileService
	local ok, reason, _newBalance = ProfileService.PurchaseCharacter(player, def.CharacterId, def.UnlockCost)
	if ok then
		AchievementService.OnMetaUnlockChanged(player)
		return true, `成功解锁 {def.DisplayName}（-{def.UnlockCost} 宝石）！`
	end
	return false, reason
end

function CharacterService.SelectCharacter(player: Player, characterId: string): (boolean, string)
	if not player.Parent then
		return false, "玩家已离线"
	end

	if RunStateService.IsRunActive(player) then
		return false, "战斗进行中无法切换角色，请在本局结束后更换"
	end

	local def = CharacterConfig.GetById(characterId)
	if not def then
		warn(`[CharacterService] Rejected SelectCharacter with unknown ID '{tostring(characterId)}' from {player.Name}`)
		return false, "无效的角色 ID"
	end

	if not ProfileService.HasUnlockedCharacter(player, def.CharacterId) then
		warn(`[CharacterService] Rejected unauthorized SelectCharacter('{def.CharacterId}') from {player.Name}: not unlocked`)
		return false, `尚未解锁 {def.DisplayName}，请先使用宝石解锁`
	end

	if not ProfileService.CanSaveProfile(player) then
		if def.IsDefault then
			CharacterService.ApplySelectedCharacterToPlayer(player, true)
			return true, `当前使用 {def.DisplayName}（只读模式）`
		end
		return false, "当前档案为只读降级状态，无法保存角色选择"
	end

	local ok, reason = ProfileService.SetSelectedCharacter(player, def.CharacterId)
	if not ok then
		return false, reason
	end

	-- Safe to apply immediately because RunStatus ~= "Active"
	CharacterService.ApplySelectedCharacterToPlayer(player, true)
	print(`[CharacterService] {player.Name} selected character '{def.CharacterId}' ({def.DisplayName})`)
	return true, `已切换为 {def.DisplayName}，下局开始生效！`
end

local function onCharacterAction(player: Player, rawAction: any, rawCharacterId: any)
	if typeof(rawAction) ~= "string" then
		warn(`[CharacterService] Rejected non-string CharacterAction from {player.Name}`)
		return
	end

	if rawAction == "RequestSync" then
		CharacterService.SyncToClient(player)
		return
	end

	local now = os.clock()
	local prev = lastActionTime[player] or 0
	if busyPlayers[player] or (now - prev) < CharacterConfig.Security.ActionCooldownSeconds then
		return
	end

	if typeof(rawCharacterId) ~= "string" then
		warn(`[CharacterService] Rejected non-string CharacterId from {player.Name}`)
		return
	end

	lastActionTime[player] = now
	busyPlayers[player] = true

	local ok, err = pcall(function()
		if rawAction == "PurchaseCharacter" then
			local success, msg = CharacterService.PurchaseCharacter(player, rawCharacterId)
			sendFeedback(player, success, "Purchase", rawCharacterId, msg)
			CharacterService.SyncToClient(player)
		elseif rawAction == "SelectCharacter" then
			local success, msg = CharacterService.SelectCharacter(player, rawCharacterId)
			sendFeedback(player, success, "Select", rawCharacterId, msg)
			CharacterService.SyncToClient(player)
		else
			warn(`[CharacterService] Rejected unknown CharacterAction '{rawAction}' from {player.Name}`)
		end
	end)

	busyPlayers[player] = nil
	if not ok then
		warn(`[CharacterService] Error handling '{rawAction}' for {player.Name}: {tostring(err)}`)
		sendFeedback(player, false, "Sync", nil, "操作异常，请稍后重试")
		CharacterService.SyncToClient(player)
	end
end

function CharacterService.Init()
	if isInitialized then
		return
	end
	isInitialized = true

	local remote = ensureCharacterActionRemote()
	remote.OnServerEvent:Connect(onCharacterAction)

	-- Sync character state & apply saved character cleanly once DataStore profile finishes loading (if not yet Active)
	ProfileService.RegisterProfileLoadedHandler(function(player: Player)
		if not player.Parent then
			return
		end
		if not RunStateService.IsRunActive(player) then
			CharacterService.ApplySelectedCharacterToPlayer(player, true)
		end
		CharacterService.SyncToClient(player)
	end)

	Players.PlayerRemoving:Connect(function(player: Player)
		busyPlayers[player] = nil
		lastActionTime[player] = nil
	end)

	for _, player in ipairs(Players:GetPlayers()) do
		task.defer(function()
			CharacterService.SyncToClient(player)
		end)
	end

	print(`[CharacterService] Initialized ({#CharacterConfig.List} characters, atomic Gems purchase & non-combat switch guard)`)
end

return CharacterService

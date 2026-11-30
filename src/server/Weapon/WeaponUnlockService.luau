--!strict
--[[
	WeaponUnlockService.luau
	Server-authoritative permanent weapon unlock, starting weapon selection, and Run weapon restoration service (Stage 7.4).

	Security & Architecture:
	- Reads unlock prices STRICTLY from WeaponUnlockConfig (never trusts client price or combat stats).
	- Delegates atomic Gems deduction + UnlockedWeapons persistence to ProfileService.PurchaseWeapon.
	- Blocks mid-combat weapon unlocking / switching while RunStatus == "Active".
	- Applies starting weapon independently from CharacterMultipliers via CombatService.SetPlayerWeapon.
	- Preserves current Run weapon across death/respawn and restores selected weapon cleanly on restart.
	- Reuses ReplicatedStorage.Remotes.ProgressionEvents (S->C) and owns minimal WeaponAction (C->S).
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local SharedFolder = ReplicatedStorage:WaitForChild("Shared")
local WeaponSharedFolder = SharedFolder:WaitForChild("Weapon")
local WeaponUnlockConfig = require(WeaponSharedFolder:WaitForChild("WeaponUnlockConfig") :: ModuleScript)

local ServerFolder = (script.Parent :: Instance).Parent :: Folder
local ProfileFolder = ServerFolder:WaitForChild("Profile") :: Folder
local ProfileService = require(ProfileFolder:WaitForChild("ProfileService") :: ModuleScript)

local CombatFolder = ServerFolder:WaitForChild("Combat") :: Folder
local CombatService = require(CombatFolder:WaitForChild("CombatService") :: ModuleScript)

local ProgressionFolder = ServerFolder:WaitForChild("Progression") :: Folder
local PlayerProgressionService = require(ProgressionFolder:WaitForChild("PlayerProgressionService") :: ModuleScript)

local RunFolder = ServerFolder:WaitForChild("Run") :: Folder
local RunStateService = require(RunFolder:WaitForChild("RunStateService") :: ModuleScript)

local AchievementFolder = ServerFolder:WaitForChild("Achievement") :: Folder
local AchievementService = require(AchievementFolder:WaitForChild("AchievementService") :: ModuleScript)

local WeaponUnlockService = {}

local isInitialized = false
local weaponActionRemote: RemoteEvent? = nil
local busyPlayers: { [Player]: boolean } = {}
local lastActionTime: { [Player]: number } = {}
local activeRunWeaponByPlayer: { [Player]: string } = {}
local charConnections: { [Player]: RBXScriptConnection } = {}

local function ensureWeaponActionRemote(): RemoteEvent
	if weaponActionRemote and weaponActionRemote.Parent then
		return weaponActionRemote
	end

	local remotesFolder = ReplicatedStorage:FindFirstChild(WeaponUnlockConfig.Remotes.FolderName)
	if not remotesFolder then
		local created = Instance.new("Folder")
		created.Name = WeaponUnlockConfig.Remotes.FolderName
		created.Parent = ReplicatedStorage
		remotesFolder = created
	end

	local existing = remotesFolder:FindFirstChild(WeaponUnlockConfig.Remotes.WeaponActionRemoteName)
	if existing and existing:IsA("RemoteEvent") then
		weaponActionRemote = existing
		return existing
	end

	local remote = Instance.new("RemoteEvent")
	remote.Name = WeaponUnlockConfig.Remotes.WeaponActionRemoteName
	remote.Parent = remotesFolder
	weaponActionRemote = remote
	return remote
end

local function sendFeedback(
	player: Player,
	success: boolean,
	action: "Purchase" | "Select" | "Sync",
	weaponId: string?,
	message: string
)
	if not player.Parent then
		return
	end
	local payload: WeaponUnlockConfig.WeaponFeedbackPayload = {
		Type = "WeaponFeedback",
		Success = success,
		Action = action,
		WeaponId = weaponId,
		Message = message,
	}
	PlayerProgressionService.SendToPlayer(player, payload)
end

local function getValidatedSelectedDefinition(player: Player): WeaponUnlockConfig.WeaponUnlockDefinition
	local selectedId = ProfileService.GetSelectedWeapon(player)
	local def = WeaponUnlockConfig.GetById(selectedId)
	if def and WeaponUnlockConfig.IsValidWeaponId(def.WeaponId) and ProfileService.HasUnlockedWeapon(player, def.WeaponId) then
		return def
	end
	return WeaponUnlockConfig.ById[WeaponUnlockConfig.DefaultWeaponId]
end

function WeaponUnlockService.GetUnlockedWeapons(player: Player): { string }
	return ProfileService.GetUnlockedWeapons(player)
end

function WeaponUnlockService.GetSelectedWeapon(player: Player): string
	return getValidatedSelectedDefinition(player).WeaponId
end

function WeaponUnlockService.SyncToClient(player: Player)
	if not player.Parent then
		return
	end
	local payload: WeaponUnlockConfig.WeaponSyncPayload = {
		Type = "WeaponSync",
		Gems = ProfileService.GetGems(player),
		UnlockedWeapons = WeaponUnlockService.GetUnlockedWeapons(player),
		SelectedWeapon = WeaponUnlockService.GetSelectedWeapon(player),
		CanSwitchNow = not RunStateService.IsRunActive(player),
		ProfileWritable = ProfileService.CanSaveProfile(player),
	}
	PlayerProgressionService.SendToPlayer(player, payload)
end

--[[
	Applies the player's validated SelectedWeapon to CombatService for the current/upcoming Run.
	Does NOT alter CharacterMultipliers, Upgrades, or Equipment layers.
]]
function WeaponUnlockService.ApplySelectedWeaponToPlayer(player: Player): WeaponUnlockConfig.WeaponUnlockDefinition
	local def = getValidatedSelectedDefinition(player)
	activeRunWeaponByPlayer[player] = def.WeaponId
	CombatService.SetPlayerWeapon(player, def.WeaponId)
	return def
end

--[[
	Restores the weapon locked in for this player's current Run on death/respawn.
]]
function WeaponUnlockService.RestoreWeaponOnRespawn(player: Player)
	if not player.Parent then
		return
	end
	local weaponId = activeRunWeaponByPlayer[player] or WeaponUnlockService.GetSelectedWeapon(player)
	if not WeaponUnlockConfig.IsValidWeaponId(weaponId) then
		weaponId = WeaponUnlockConfig.DefaultWeaponId
	end
	CombatService.SetPlayerWeapon(player, weaponId)
end

function WeaponUnlockService.PurchaseWeapon(player: Player, weaponId: string): (boolean, string)
	if not player.Parent then
		return false, "玩家已离线"
	end

	if RunStateService.IsRunActive(player) then
		return false, "战斗进行中无法解锁武器，请在本局结束后操作"
	end

	local def = WeaponUnlockConfig.GetById(weaponId)
	if not def or not WeaponUnlockConfig.IsValidWeaponId(weaponId) then
		warn(`[WeaponUnlockService] Rejected PurchaseWeapon with unknown ID '{tostring(weaponId)}' from {player.Name}`)
		return false, "无效的武器 ID"
	end

	if def.IsDefault or def.UnlockCost <= 0 then
		return false, "初始武器已免费解锁"
	end

	if not ProfileService.CanSaveProfile(player) then
		return false, "当前档案为只读降级或未加载状态，无法购买永久武器"
	end

	if ProfileService.HasUnlockedWeapon(player, def.WeaponId) then
		return false, `{def.DisplayName} 已解锁，无需重复购买`
	end

	-- Authoritative price read strictly from WeaponUnlockConfig + atomic UpdateAsync inside ProfileService
	local ok, reason, _newBalance = ProfileService.PurchaseWeapon(player, def.WeaponId, def.UnlockCost)
	if ok then
		AchievementService.OnMetaUnlockChanged(player)
		return true, `成功解锁 {def.DisplayName}（-{def.UnlockCost} 宝石）！`
	end
	return false, reason
end

function WeaponUnlockService.SelectWeapon(player: Player, weaponId: string): (boolean, string)
	if not player.Parent then
		return false, "玩家已离线"
	end

	if RunStateService.IsRunActive(player) then
		return false, "战斗进行中无法切换武器，请在本局结束后更换"
	end

	local def = WeaponUnlockConfig.GetById(weaponId)
	if not def or not WeaponUnlockConfig.IsValidWeaponId(weaponId) then
		warn(`[WeaponUnlockService] Rejected SelectWeapon with unknown ID '{tostring(weaponId)}' from {player.Name}`)
		return false, "无效的武器 ID"
	end

	if not ProfileService.HasUnlockedWeapon(player, def.WeaponId) then
		warn(`[WeaponUnlockService] Rejected unauthorized SelectWeapon('{def.WeaponId}') from {player.Name}: not unlocked`)
		return false, `尚未解锁 {def.DisplayName}，请先使用宝石解锁`
	end

	if not ProfileService.CanSaveProfile(player) then
		if def.IsDefault then
			WeaponUnlockService.ApplySelectedWeaponToPlayer(player)
			return true, `当前使用 {def.DisplayName}（只读模式）`
		end
		return false, "当前档案为只读降级状态，无法保存武器选择"
	end

	local ok, reason = ProfileService.SetSelectedWeapon(player, def.WeaponId)
	if not ok then
		return false, reason
	end

	-- Safe to apply immediately because RunStatus ~= "Active"
	WeaponUnlockService.ApplySelectedWeaponToPlayer(player)
	print(`[WeaponUnlockService] {player.Name} selected weapon '{def.WeaponId}' ({def.DisplayName})`)
	return true, `已装备 {def.DisplayName}，下局开始生效！`
end

local function onWeaponAction(player: Player, rawAction: any, rawWeaponId: any)
	if typeof(rawAction) ~= "string" then
		warn(`[WeaponUnlockService] Rejected non-string WeaponAction from {player.Name}`)
		return
	end

	if rawAction == "RequestSync" then
		WeaponUnlockService.SyncToClient(player)
		return
	end

	local now = os.clock()
	local prev = lastActionTime[player] or 0
	if busyPlayers[player] or (now - prev) < WeaponUnlockConfig.Security.ActionCooldownSeconds then
		return
	end

	if typeof(rawWeaponId) ~= "string" then
		warn(`[WeaponUnlockService] Rejected non-string WeaponId from {player.Name}`)
		return
	end

	lastActionTime[player] = now
	busyPlayers[player] = true

	local ok, err = pcall(function()
		if rawAction == "PurchaseWeapon" then
			local success, msg = WeaponUnlockService.PurchaseWeapon(player, rawWeaponId)
			sendFeedback(player, success, "Purchase", rawWeaponId, msg)
			WeaponUnlockService.SyncToClient(player)
		elseif rawAction == "SelectWeapon" then
			local success, msg = WeaponUnlockService.SelectWeapon(player, rawWeaponId)
			sendFeedback(player, success, "Select", rawWeaponId, msg)
			WeaponUnlockService.SyncToClient(player)
		else
			warn(`[WeaponUnlockService] Rejected unknown WeaponAction '{rawAction}' from {player.Name}`)
		end
	end)

	busyPlayers[player] = nil
	if not ok then
		warn(`[WeaponUnlockService] Error handling '{rawAction}' for {player.Name}: {tostring(err)}`)
		sendFeedback(player, false, "Sync", nil, "操作异常，请稍后重试")
		WeaponUnlockService.SyncToClient(player)
	end
end

local function bindPlayerRespawn(player: Player)
	if charConnections[player] then
		return
	end
	charConnections[player] = player.CharacterAdded:Connect(function()
		WeaponUnlockService.RestoreWeaponOnRespawn(player)
	end)
end

function WeaponUnlockService.Init()
	if isInitialized then
		return
	end
	isInitialized = true

	local remote = ensureWeaponActionRemote()
	remote.OnServerEvent:Connect(onWeaponAction)

	ProfileService.RegisterProfileLoadedHandler(function(player: Player)
		if not player.Parent then
			return
		end
		if not RunStateService.IsRunActive(player) then
			WeaponUnlockService.ApplySelectedWeaponToPlayer(player)
		end
		WeaponUnlockService.SyncToClient(player)
	end)

	for _, player in ipairs(Players:GetPlayers()) do
		bindPlayerRespawn(player)
		task.defer(function()
			WeaponUnlockService.SyncToClient(player)
		end)
	end

	Players.PlayerAdded:Connect(bindPlayerRespawn)
	Players.PlayerRemoving:Connect(function(player: Player)
		if charConnections[player] then
			charConnections[player]:Disconnect()
			charConnections[player] = nil
		end
		busyPlayers[player] = nil
		lastActionTime[player] = nil
		activeRunWeaponByPlayer[player] = nil
	end)

	print(`[WeaponUnlockService] Initialized ({#WeaponUnlockConfig.List} weapons, atomic Gems purchase & non-combat switch guard)`)
end

return WeaponUnlockService

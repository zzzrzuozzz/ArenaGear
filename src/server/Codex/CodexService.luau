--!strict
--[[
	CodexService.luau
	Server-authoritative permanent Monster, Equipment, and Synergy Codex tracker (Stage 7.5).

	Architecture & Security:
	- 100% event-driven (ZERO Workspace scanning, ZERO Heartbeat polling):
	  * Monster discovery via EnemySpawnService.RegisterSpawnHandler
	  * Monster kill stats via EnemyHealthService.RegisterDeathHandler (strict single-death dedup per Model)
	  * Equipment discovery & obtain counts via EquipmentService.RegisterEquipmentObtainedHandler
	  * Synergy discovery & activation counts via EquipmentService.RegisterSynergyActivatedHandler (false->true only)
	- Strictly isolated per player; clients can NEVER forge discovery or kill counts.
	- Selling equipment or restarting a Run NEVER clears permanent Codex entries.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local SharedFolder = ReplicatedStorage:WaitForChild("Shared")
local CodexSharedFolder = SharedFolder:WaitForChild("Codex")
local CodexConfig = require(CodexSharedFolder:WaitForChild("CodexConfig") :: ModuleScript)
local EquipmentSharedFolder = SharedFolder:WaitForChild("Equipment")
local EquipmentConfig = require(EquipmentSharedFolder:WaitForChild("EquipmentConfig") :: ModuleScript)
local SynergyConfig = require(EquipmentSharedFolder:WaitForChild("SynergyConfig") :: ModuleScript)

local ServerFolder = (script.Parent :: Instance).Parent :: Folder
local ProfileFolder = ServerFolder:WaitForChild("Profile") :: Folder
local ProfileService = require(ProfileFolder:WaitForChild("ProfileService") :: ModuleScript)

local ArenaFolder = ServerFolder:WaitForChild("Arena") :: Folder
local EnemySpawnService = require(ArenaFolder:WaitForChild("EnemySpawnService") :: ModuleScript)

local CombatFolder = ServerFolder:WaitForChild("Combat") :: Folder
local EnemyHealthService = require(CombatFolder:WaitForChild("EnemyHealthService") :: ModuleScript)

local EquipmentFolder = ServerFolder:WaitForChild("Equipment") :: Folder
local EquipmentService = require(EquipmentFolder:WaitForChild("EquipmentService") :: ModuleScript)

export type CodexUpdatedHandler = (player: Player, category: "Monster" | "Equipment" | "Synergy") -> ()

local CodexService = {}

local isInitialized = false
local codexUpdatedHandlers: { CodexUpdatedHandler } = {}
-- Prevents duplicate kill counting if a death callback were ever triggered more than once for the same Model
local countedDeathModels: { [Model]: boolean } = {}

local function notifyCodexUpdated(player: Player, category: "Monster" | "Equipment" | "Synergy")
	if not player.Parent then
		return
	end
	for _, handler in ipairs(codexUpdatedHandlers) do
		task.spawn(handler, player, category)
	end
end

local function onEnemySpawned(record: EnemySpawnService.EnemyRecord)
	local model = record.Model
	if not model then
		return
	end
	local ownerUserId = record.OwnerUserId
	if typeof(ownerUserId) ~= "number" then
		return
	end
	local owner = Players:GetPlayerByUserId(ownerUserId)
	if not owner or not owner.Parent then
		return
	end

	local monsterId = CodexConfig.ResolveMonsterIdFromModel(model)
	if not monsterId then
		return
	end

	local newlyDiscovered = ProfileService.RecordMonsterDiscovered(owner, monsterId)
	if newlyDiscovered then
		notifyCodexUpdated(owner, "Monster")
	end
end

local function onEnemyDied(info: EnemyHealthService.EnemyDeathInfo)
	local model = info.EnemyModel
	if not model then
		return
	end

	-- Strict per-model dedup guard with leak-proof cleanup (Destroying + AncestryChanged + bounded TTL)
	if countedDeathModels[model] then
		return
	end
	countedDeathModels[model] = true
	local function releaseDeathDedup()
		countedDeathModels[model] = nil
	end
	model.Destroying:Connect(releaseDeathDedup)
	model.AncestryChanged:Connect(function(_, newParent: Instance?)
		if newParent == nil then
			releaseDeathDedup()
		end
	end)
	task.delay(15, releaseDeathDedup)

	-- Strict per-player isolation: if enemy carries OwnerUserId, ONLY credit that exact owner (never cross-contaminate onto another player!)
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

	local monsterId = CodexConfig.ResolveMonsterIdFromModel(model)
	if not monsterId then
		return
	end

	ProfileService.RecordMonsterKill(ownerPlayer, monsterId)
	notifyCodexUpdated(ownerPlayer, "Monster")
end

local function onEquipmentObtained(player: Player, equipmentId: string, _distinctSlotCount: number)
	if not player.Parent or not CodexConfig.IsValidEquipmentId(equipmentId) then
		return
	end
	ProfileService.RecordEquipmentObtained(player, equipmentId)
	notifyCodexUpdated(player, "Equipment")
end

local function onSynergyActivated(player: Player, synergyId: string)
	if not player.Parent or not CodexConfig.IsValidSynergyId(synergyId) then
		return
	end
	ProfileService.RecordSynergyActivated(player, synergyId)
	notifyCodexUpdated(player, "Synergy")
end

function CodexService.Init()
	if isInitialized then
		return
	end
	isInitialized = true

	EnemySpawnService.RegisterSpawnHandler(onEnemySpawned)
	EnemyHealthService.RegisterDeathHandler(onEnemyDied)
	EquipmentService.RegisterEquipmentObtainedHandler(onEquipmentObtained)
	EquipmentService.RegisterSynergyActivatedHandler(onSynergyActivated)

	print(
		`[CodexService] Initialized (event-driven: {#CodexConfig.Monsters} monsters, {#EquipmentConfig.Pool} equipments, {#SynergyConfig.List} synergies)`
	)
end

function CodexService.RegisterCodexUpdatedHandler(handler: CodexUpdatedHandler)
	table.insert(codexUpdatedHandlers, handler)
end

function CodexService.BuildMonstersDTO(profile: ProfileService.ProfileData): { CodexConfig.MonsterCodexEntryDTO }
	local list: { CodexConfig.MonsterCodexEntryDTO } = {}
	for _, def in ipairs(CodexConfig.Monsters) do
		local entry = profile.MonsterCodex[def.MonsterId]
		table.insert(list, {
			MonsterId = def.MonsterId,
			Discovered = entry ~= nil and entry.Discovered == true,
			KillCount = if entry then entry.KillCount else 0,
			FirstDiscoveredAt = if entry then entry.FirstDiscoveredAt else 0,
		})
	end
	return list
end

function CodexService.BuildEquipmentsDTO(profile: ProfileService.ProfileData): { CodexConfig.EquipmentCodexEntryDTO }
	local list: { CodexConfig.EquipmentCodexEntryDTO } = {}
	for _, def in ipairs(EquipmentConfig.Pool) do
		local entry = profile.EquipmentCodex[def.Id]
		table.insert(list, {
			EquipmentId = def.Id,
			Discovered = entry ~= nil and entry.Discovered == true,
			ObtainCount = if entry then entry.ObtainCount else 0,
			FirstDiscoveredAt = if entry then entry.FirstDiscoveredAt else 0,
		})
	end
	return list
end

function CodexService.BuildSynergiesDTO(profile: ProfileService.ProfileData): { CodexConfig.SynergyCodexEntryDTO }
	local list: { CodexConfig.SynergyCodexEntryDTO } = {}
	for _, def in ipairs(SynergyConfig.List) do
		local entry = profile.SynergyCodex[def.Id]
		table.insert(list, {
			SynergyId = def.Id,
			Discovered = entry ~= nil and entry.Discovered == true,
			ActivationCount = if entry then entry.ActivationCount else 0,
			FirstDiscoveredAt = if entry then entry.FirstDiscoveredAt else 0,
		})
	end
	return list
end

return CodexService

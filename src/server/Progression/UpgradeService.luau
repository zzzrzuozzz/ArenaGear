--!strict
--[[
	UpgradeService.luau
	Server-authoritative level-up 3-choice upgrade offer generator and validator.

	Security & Architecture:
	- Generates 3 strictly distinct weighted-random upgrade choices per level-up.
	- Tracks pending multi-level-up queue per player independently (full multiplayer isolation).
	- Validates OfferId + UpgradeId on UpgradeSelect.OnServerEvent and consumes the offer
	  atomically BEFORE applying stats, preventing double-click or replay exploits.
	- Reserves UpgradeEligibilityFilter hook for future Rare and Gear-specific upgrades.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local SharedFolder = ReplicatedStorage:WaitForChild("Shared")
local ProgressionSharedFolder = SharedFolder:WaitForChild("Progression")
local ProgressionConfig = require(ProgressionSharedFolder:WaitForChild("ProgressionConfig") :: ModuleScript)
local UpgradeConfig = require(ProgressionSharedFolder:WaitForChild("UpgradeConfig") :: ModuleScript)

local ProgressionServerFolder = script.Parent :: Folder
local PlayerProgressionService = require(ProgressionServerFolder:WaitForChild("PlayerProgressionService") :: ModuleScript)
local PlayerStatsService = require(ProgressionServerFolder:WaitForChild("PlayerStatsService") :: ModuleScript)

export type UpgradeEligibilityFilter = (player: Player, def: UpgradeConfig.UpgradeDefinition) -> boolean

type ActiveOffer = {
	OfferId: number,
	OptionIds: { string },
	Level: number,
}

type PlayerUpgradeState = {
	PendingChoices: number,
	ActiveOffer: ActiveOffer?,
	ClaimedHistory: { string },
}

local UpgradeService = {}

local isInitialized = false
local nextOfferId = 1
local playerStates: { [Player]: PlayerUpgradeState } = {}
local eligibilityFilters: { UpgradeEligibilityFilter } = {}
local upgradeSelectRemote: RemoteEvent? = nil
local rng = Random.new()
local playerInCombatChecker: ((Player) -> boolean)? = nil

local function ensureUpgradeSelectRemote(): RemoteEvent
	if upgradeSelectRemote and upgradeSelectRemote.Parent then
		return upgradeSelectRemote
	end

	local folderName = ProgressionConfig.Remotes.FolderName
	local remoteFolder = ReplicatedStorage:FindFirstChild(folderName)
	if not remoteFolder or not remoteFolder:IsA("Folder") then
		local created = Instance.new("Folder")
		created.Name = folderName
		created.Parent = ReplicatedStorage
		remoteFolder = created
	end

	local eventName = ProgressionConfig.Remotes.UpgradeSelectName
	local existing = remoteFolder:FindFirstChild(eventName)
	if existing and existing:IsA("RemoteEvent") then
		upgradeSelectRemote = existing
		return existing
	end

	local remote = Instance.new("RemoteEvent")
	remote.Name = eventName
	remote.Parent = remoteFolder
	upgradeSelectRemote = remote
	return remote
end

local function ensureState(player: Player): PlayerUpgradeState
	local st = playerStates[player]
	if not st then
		st = {
			PendingChoices = 0,
			ActiveOffer = nil,
			ClaimedHistory = {},
		}
		playerStates[player] = st
	end
	return st
end

local function isUpgradeEligible(player: Player, def: UpgradeConfig.UpgradeDefinition): boolean
	if def.Weight <= 0 then
		return false
	end
	for _, filter in ipairs(eligibilityFilters) do
		if not filter(player, def) then
			return false
		end
	end
	return true
end

local function drawWeightedDistinctOptions(player: Player, desiredCount: number): { UpgradeConfig.UpgradeDefinition }
	local candidates: { UpgradeConfig.UpgradeDefinition } = {}
	local totalWeight = 0

	for _, def in ipairs(UpgradeConfig.Pool) do
		if isUpgradeEligible(player, def) then
			table.insert(candidates, def)
			totalWeight += def.Weight
		end
	end

	local picked: { UpgradeConfig.UpgradeDefinition } = {}
	local count = math.min(desiredCount, #candidates)

	for _ = 1, count do
		if totalWeight <= 0 or #candidates == 0 then
			break
		end
		local roll = rng:NextNumber(0, totalWeight)
		local running = 0
		local chosenIndex = #candidates

		for idx, def in ipairs(candidates) do
			running += def.Weight
			if roll <= running then
				chosenIndex = idx
				break
			end
		end

		local chosen = table.remove(candidates, chosenIndex)
		if chosen then
			totalWeight -= chosen.Weight
			table.insert(picked, chosen)
		end
	end

	return picked
end

local function dispatchNextOfferIfNeeded(player: Player)
	if not player.Parent then
		return
	end
	local state = ensureState(player)
	if state.ActiveOffer ~= nil or state.PendingChoices <= 0 then
		return
	end

	local chosenDefs = drawWeightedDistinctOptions(player, ProgressionConfig.Leveling.UpgradeChoiceCount)
	if #chosenDefs == 0 then
		state.PendingChoices = 0
		PlayerProgressionService.SetPendingUpgradeCount(player, 0)
		return
	end

	local offerId = nextOfferId
	nextOfferId += 1

	local optionIds: { string } = {}
	local optionDTOs: { ProgressionConfig.UpgradeOptionDTO } = {}
	for _, def in ipairs(chosenDefs) do
		table.insert(optionIds, def.Id)
		table.insert(optionDTOs, {
			Id = def.Id,
			Name = def.Name,
			EffectText = def.EffectText,
			Description = def.Description,
			IconText = def.IconText,
			Rarity = def.Rarity,
			AccentColor = def.AccentColor,
		})
	end

	local snapshot = PlayerProgressionService.GetSnapshot(player)
	state.ActiveOffer = {
		OfferId = offerId,
		OptionIds = optionIds,
		Level = snapshot.Level,
	}

	PlayerProgressionService.SetPendingUpgradeCount(player, state.PendingChoices)
	PlayerProgressionService.SendToPlayer(player, {
		Type = "UpgradeOffer",
		OfferId = offerId,
		Level = snapshot.Level,
		PendingRemaining = state.PendingChoices,
		Options = optionDTOs,
	})
end

local function handleUpgradeSelect(player: Player, rawOfferId: any, rawUpgradeId: any)
	if playerInCombatChecker and not playerInCombatChecker(player) then
		return
	end
	if typeof(rawOfferId) ~= "number" or typeof(rawUpgradeId) ~= "string" then
		warn(`[UpgradeService] Rejected malformed UpgradeSelect payload from {player.Name}`)
		return
	end

	local state = playerStates[player]
	if not state or not state.ActiveOffer then
		warn(`[UpgradeService] Rejected UpgradeSelect from {player.Name}: no active offer`)
		return
	end

	local offer = state.ActiveOffer
	if offer.OfferId ~= rawOfferId then
		warn(`[UpgradeService] Rejected stale/forged OfferId={rawOfferId} (expected {offer.OfferId}) from {player.Name}`)
		return
	end

	if not table.find(offer.OptionIds, rawUpgradeId) then
		warn(`[UpgradeService] Rejected unoffered UpgradeId='{rawUpgradeId}' from {player.Name}`)
		return
	end

	local upgradeDef = UpgradeConfig.GetById(rawUpgradeId)
	if not upgradeDef then
		return
	end

	-- Consume offer atomically BEFORE applying stats (strict anti-double-click & anti-replay)
	state.ActiveOffer = nil
	state.PendingChoices = math.max(0, state.PendingChoices - 1)
	table.insert(state.ClaimedHistory, upgradeDef.Id)

	-- Apply stat bonus immediately to this player's isolated stat sheet
	PlayerStatsService.AddBonus(player, upgradeDef.StatKey, upgradeDef.BonusDelta)
	PlayerProgressionService.SetPendingUpgradeCount(player, state.PendingChoices)

	local updatedSnapshot = PlayerProgressionService.GetSnapshot(player)
	PlayerProgressionService.SendToPlayer(player, {
		Type = "UpgradeApplied",
		OfferId = offer.OfferId,
		UpgradeId = upgradeDef.Id,
		UpgradeName = upgradeDef.Name,
		EffectText = upgradeDef.EffectText,
		State = updatedSnapshot,
	})

	print(`[UpgradeService] {player.Name} chose '{upgradeDef.Name}' ({upgradeDef.EffectText}); pending={state.PendingChoices}`)

	-- If player leveled up multiple times at once, immediately show the next 3-choice offer
	if state.PendingChoices > 0 then
		task.defer(function()
			dispatchNextOfferIfNeeded(player)
		end)
	end
end

function UpgradeService.Init()
	if isInitialized then
		return
	end
	isInitialized = true

	local remote = ensureUpgradeSelectRemote()
	remote.OnServerEvent:Connect(handleUpgradeSelect)

	PlayerProgressionService.RegisterLevelUpHandler(function(player: Player, _newLevel: number, levelsGained: number)
		UpgradeService.QueueLevelUps(player, levelsGained)
	end)

	Players.PlayerRemoving:Connect(function(player: Player)
		playerStates[player] = nil
	end)

	print(`[UpgradeService] Initialized (pool={#UpgradeConfig.Pool} upgrades, choices={ProgressionConfig.Leveling.UpgradeChoiceCount})`)
end

function UpgradeService.SetPlayerInCombatChecker(checker: ((Player) -> boolean)?)
	playerInCombatChecker = checker
end

function UpgradeService.QueueLevelUps(player: Player, levelsGained: number)
	if levelsGained <= 0 or not player.Parent then
		return
	end
	if playerInCombatChecker and not playerInCombatChecker(player) then
		return
	end
	local state = ensureState(player)
	state.PendingChoices += math.floor(levelsGained)
	dispatchNextOfferIfNeeded(player)
end

function UpgradeService.IsPlayerChoosingUpgrade(player: Player): boolean
	local state = playerStates[player]
	return state ~= nil and state.ActiveOffer ~= nil
end

function UpgradeService.RegisterEligibilityFilter(filter: UpgradeEligibilityFilter)
	table.insert(eligibilityFilters, filter)
end

function UpgradeService.GetClaimedUpgrades(player: Player): { string }
	local state = playerStates[player]
	if not state then
		return {}
	end
	return table.clone(state.ClaimedHistory)
end

--[[
	Cancels any pending or active level-up upgrade offers for a player (called on Run end / reset).
]]
function UpgradeService.ResetRunUpgrades(player: Player)
	local state = playerStates[player]
	if state then
		state.PendingChoices = 0
		state.ActiveOffer = nil
		table.clear(state.ClaimedHistory)
	end
	PlayerProgressionService.SetPendingUpgradeCount(player, 0)
	if player.Parent then
		PlayerProgressionService.GetRemote():FireClient(player, {
			Type = "UpgradeCancelled",
		})
	end
end

return UpgradeService

--!strict
--[[
	EquipmentShopService.luau
	Server-authoritative run-scoped 4-item equipment shop for ArenaGear.

	Security & Architecture:
	- Every player owns an isolated shop session & 4-item random roll (never shared across players).
	- Server is the sole authority for item selection, prices, refresh cost (2 Coins), stock, and refunds.
	- Client can ONLY request Open / Close / Refresh / Buy(sessionId, offerSlotId, equipmentId) / Sell(equipmentId);
	  client NEVER supplies prices, stats, or stack counts.
	- Enforces per-player request rate limiting (0.15s) and atomic re-entrancy locks.
	- Opening shop pauses ONLY that player's auto-attacks; closing, death, or disconnect restores cleanly.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local SharedFolder = ReplicatedStorage:WaitForChild("Shared")
local EquipmentSharedFolder = SharedFolder:WaitForChild("Equipment")
local EquipmentConfig = require(EquipmentSharedFolder:WaitForChild("EquipmentConfig") :: ModuleScript)

local ServerFolder = (script.Parent :: Instance).Parent :: Folder
local ProgressionServerFolder = ServerFolder:WaitForChild("Progression") :: Folder
local PlayerProgressionService = require(ProgressionServerFolder:WaitForChild("PlayerProgressionService") :: ModuleScript)
local UpgradeService = require(ProgressionServerFolder:WaitForChild("UpgradeService") :: ModuleScript)

local EquipmentServerFolder = script.Parent :: Folder
local EquipmentService = require(EquipmentServerFolder:WaitForChild("EquipmentService") :: ModuleScript)

type PlayerShopState = {
	IsOpen: boolean,
	SessionId: number,
	Offerings: { EquipmentConfig.ShopOfferingDTO },
	LastRequestTime: number,
	Busy: boolean,
	CharConn: RBXScriptConnection?,
	DiedConn: RBXScriptConnection?,
}

local EquipmentShopService = {}

local isInitialized = false
local nextSessionId = 1
local shopStates: { [Player]: PlayerShopState } = {}
local shopEventsRemote: RemoteEvent? = nil
local shopActionRemote: RemoteEvent? = nil
local rng = Random.new()
local playerInCombatChecker: ((Player) -> boolean)? = nil

local function ensureShopRemotes(): (RemoteEvent, RemoteEvent)
	if shopEventsRemote and shopEventsRemote.Parent and shopActionRemote and shopActionRemote.Parent then
		return shopEventsRemote, shopActionRemote
	end

	local folderName = EquipmentConfig.Remotes.FolderName
	local remoteFolder = ReplicatedStorage:FindFirstChild(folderName)
	if not remoteFolder or not remoteFolder:IsA("Folder") then
		local created = Instance.new("Folder")
		created.Name = folderName
		created.Parent = ReplicatedStorage
		remoteFolder = created
	end

	local eventsName = EquipmentConfig.Remotes.ShopEventsName
	local existingEvents = remoteFolder:FindFirstChild(eventsName)
	local eventsRemote: RemoteEvent
	if existingEvents and existingEvents:IsA("RemoteEvent") then
		eventsRemote = existingEvents
	else
		local created = Instance.new("RemoteEvent")
		created.Name = eventsName
		created.Parent = remoteFolder
		-- Strictly Server -> Client: reject any rogue client calls
		created.OnServerEvent:Connect(function(player: Player)
			warn(`[EquipmentShopService] Ignored unauthorized client call to {eventsName} from {player.Name}`)
		end)
		eventsRemote = created
	end

	local actionName = EquipmentConfig.Remotes.ShopActionName
	local existingAction = remoteFolder:FindFirstChild(actionName)
	local actionRemote: RemoteEvent
	if existingAction and existingAction:IsA("RemoteEvent") then
		actionRemote = existingAction
	else
		local created = Instance.new("RemoteEvent")
		created.Name = actionName
		created.Parent = remoteFolder
		actionRemote = created
	end

	shopEventsRemote = eventsRemote
	shopActionRemote = actionRemote
	return eventsRemote, actionRemote
end

local function sendToPlayer(player: Player, payload: EquipmentConfig.ShopRemotePayload)
	if not player.Parent then
		return
	end
	local eventsRemote, _ = ensureShopRemotes()
	eventsRemote:FireClient(player, payload)
end

local function rollOfferings(player: Player): { EquipmentConfig.ShopOfferingDTO }
	-- Build weighted candidate pool (prefer items not yet at MaxStack so rerolls feel useful)
	local preferred: { EquipmentConfig.EquipmentDefinition } = {}
	local fallback: { EquipmentConfig.EquipmentDefinition } = {}

	for _, def in ipairs(EquipmentConfig.Pool) do
		if def.Weight > 0 then
			table.insert(fallback, def)
			if EquipmentService.GetStackCount(player, def.Id) < def.MaxStack then
				table.insert(preferred, def)
			end
		end
	end

	local desired = EquipmentConfig.Shop.OfferingCount
	local pool = if #preferred >= desired then table.clone(preferred) else table.clone(fallback)
	local totalWeight = 0
	for _, def in ipairs(pool) do
		totalWeight += def.Weight
	end

	local offerings: { EquipmentConfig.ShopOfferingDTO } = {}
	local count = math.min(desired, #pool)

	for slotId = 1, count do
		if totalWeight <= 0 or #pool == 0 then
			break
		end
		local roll = rng:NextNumber(0, totalWeight)
		local running = 0
		local pickIdx = #pool
		for i, def in ipairs(pool) do
			running += def.Weight
			if roll <= running then
				pickIdx = i
				break
			end
		end

		local chosen = table.remove(pool, pickIdx)
		if chosen then
			totalWeight -= chosen.Weight
			table.insert(offerings, {
				OfferSlotId = slotId,
				EquipmentId = chosen.Id,
				Price = chosen.Price,
				Purchased = false,
			})
		end
	end

	return offerings
end

local function syncShopState(player: Player, state: PlayerShopState)
	sendToPlayer(player, {
		Type = "ShopState",
		IsOpen = state.IsOpen,
		SessionId = state.SessionId,
		RunCoins = PlayerProgressionService.GetRunCoins(player),
		RefreshCost = EquipmentConfig.Shop.RefreshCost,
		MaxSlots = EquipmentConfig.Shop.MaxEquipmentSlots,
		Offerings = state.Offerings,
		Slots = EquipmentService.GetSlotsDTO(player),
		Synergies = EquipmentService.GetSynergiesDTO(player),
	})
end

local function sendFeedback(player: Player, success: boolean, action: string, message: string, equipmentId: string?)
	sendToPlayer(player, {
		Type = "ShopFeedback",
		Success = success,
		Action = action,
		Message = message,
		EquipmentId = equipmentId,
	})
end

local function ensureShopState(player: Player): PlayerShopState
	local state = shopStates[player]
	if state then
		return state
	end

	local sid = nextSessionId
	nextSessionId += 1

	local created: PlayerShopState = {
		IsOpen = false,
		SessionId = sid,
		Offerings = {},
		LastRequestTime = 0,
		Busy = false,
		CharConn = nil,
		DiedConn = nil,
	}
	shopStates[player] = created

	local function bindCharacterDeath(character: Model)
		if created.DiedConn then
			created.DiedConn:Disconnect()
			created.DiedConn = nil
		end
		-- Ensure respawn always starts with shop closed so auto-combat resumes cleanly
		if created.IsOpen then
			created.IsOpen = false
			syncShopState(player, created)
		end

		local hum = character:FindFirstChildOfClass("Humanoid") or character:WaitForChild("Humanoid", 5)
		-- Guard against player disconnecting while WaitForChild yielded (prevents connection leak)
		if shopStates[player] ~= created or not player.Parent or not character.Parent then
			return
		end
		if hum and hum:IsA("Humanoid") then
			created.DiedConn = hum.Died:Connect(function()
				if shopStates[player] == created and created.IsOpen then
					created.IsOpen = false
					syncShopState(player, created)
				end
			end)
		end
	end

	created.CharConn = player.CharacterAdded:Connect(bindCharacterDeath)
	if player.Character then
		task.spawn(bindCharacterDeath, player.Character)
	end

	return created
end

local function handleOpen(player: Player, state: PlayerShopState)
	if playerInCombatChecker and not playerInCombatChecker(player) then
		state.IsOpen = false
		sendFeedback(player, false, "Open", "仅在战斗中可打开局内装备商店", nil)
		syncShopState(player, state)
		return
	end

	-- Disallow opening shop while dead
	local character = player.Character
	local hum = if character then character:FindFirstChildOfClass("Humanoid") else nil
	if not hum or hum.Health <= 0 then
		sendFeedback(player, false, "Open", "阵亡状态下无法打开商店", nil)
		return
	end

	-- Prevent modal collision if player currently has an active Level-Up 3-choice prompt
	if UpgradeService.IsPlayerChoosingUpgrade(player) then
		sendFeedback(player, false, "Open", "请先完成升级三选一", nil)
		return
	end

	if #state.Offerings == 0 then
		state.SessionId = nextSessionId
		nextSessionId += 1
		state.Offerings = rollOfferings(player)
	end

	state.IsOpen = true
	syncShopState(player, state)
end

local function handleClose(player: Player, state: PlayerShopState)
	state.IsOpen = false
	syncShopState(player, state)
end

local function handleRefresh(player: Player, state: PlayerShopState)
	if playerInCombatChecker and not playerInCombatChecker(player) then
		state.IsOpen = false
		sendFeedback(player, false, "Refresh", "仅在战斗中可使用局内装备商店", nil)
		syncShopState(player, state)
		return
	end

	if not state.IsOpen then
		sendFeedback(player, false, "Refresh", "请先打开商店", nil)
		return
	end

	local refreshCost = EquipmentConfig.Shop.RefreshCost
	if not PlayerProgressionService.TrySpendRunCoins(player, refreshCost) then
		sendFeedback(player, false, "Refresh", `金币不足（刷新需要 {refreshCost} G）`, nil)
		syncShopState(player, state)
		return
	end

	state.SessionId = nextSessionId
	nextSessionId += 1
	state.Offerings = rollOfferings(player)

	sendFeedback(player, true, "Refresh", `已刷新商品（-{refreshCost} G）`, nil)
	syncShopState(player, state)
end

local function handleBuy(player: Player, state: PlayerShopState, rawSessionId: any, rawOfferSlotId: any, rawEquipmentId: any)
	if playerInCombatChecker and not playerInCombatChecker(player) then
		state.IsOpen = false
		sendFeedback(player, false, "Buy", "仅在战斗中可使用局内装备商店", nil)
		syncShopState(player, state)
		return
	end

	if not state.IsOpen then
		sendFeedback(player, false, "Buy", "商店未打开", nil)
		return
	end

	if typeof(rawSessionId) ~= "number" or typeof(rawOfferSlotId) ~= "number" or typeof(rawEquipmentId) ~= "string" then
		warn(`[EquipmentShopService] Rejected malformed Buy request from {player.Name}`)
		return
	end

	if rawSessionId ~= state.SessionId then
		sendFeedback(player, false, "Buy", "商店已刷新，请重新选择", nil)
		syncShopState(player, state)
		return
	end

	local targetOffering: EquipmentConfig.ShopOfferingDTO? = nil
	for _, off in ipairs(state.Offerings) do
		if off.OfferSlotId == rawOfferSlotId then
			targetOffering = off
			break
		end
	end

	if not targetOffering or targetOffering.EquipmentId ~= rawEquipmentId then
		warn(`[EquipmentShopService] Rejected mismatched offering from {player.Name} (slot={rawOfferSlotId}, id={rawEquipmentId})`)
		sendFeedback(player, false, "Buy", "无效的商品槽位", nil)
		return
	end

	if targetOffering.Purchased then
		sendFeedback(player, false, "Buy", "该商品已购买", rawEquipmentId)
		return
	end

	-- Authoritative config lookup (NEVER trust client price or stats)
	local def = EquipmentConfig.GetById(targetOffering.EquipmentId)
	if not def then
		sendFeedback(player, false, "Buy", "装备配置不存在", nil)
		return
	end

	-- Check inventory space / stack cap BEFORE spending coins
	local canAdd, addReason = EquipmentService.CanAddEquipment(player, def.Id)
	if not canAdd then
		sendFeedback(player, false, "Buy", addReason, def.Id)
		syncShopState(player, state)
		return
	end

	-- Authoritative coin check & atomic deduction
	if not PlayerProgressionService.TrySpendRunCoins(player, def.Price) then
		sendFeedback(player, false, "Buy", `金币不足（需要 {def.Price} G）`, def.Id)
		syncShopState(player, state)
		return
	end

	-- Mark purchased atomically BEFORE granting item; roll back cleanly on unexpected error
	targetOffering.Purchased = true
	local added, errReason = EquipmentService.AddEquipment(player, def.Id)
	if not added then
		targetOffering.Purchased = false
		PlayerProgressionService.AddRunCoins(player, def.Price)
		sendFeedback(player, false, "Buy", errReason, def.Id)
		syncShopState(player, state)
		return
	end

	sendFeedback(player, true, "Buy", `成功购买 {def.Name}（-{def.Price} G）`, def.Id)
	syncShopState(player, state)
end

local function handleSell(player: Player, state: PlayerShopState, rawEquipmentId: any)
	if playerInCombatChecker and not playerInCombatChecker(player) then
		state.IsOpen = false
		sendFeedback(player, false, "Sell", "仅在战斗中可使用局内装备商店", nil)
		syncShopState(player, state)
		return
	end

	if not state.IsOpen then
		sendFeedback(player, false, "Sell", "请先打开商店再出售装备", nil)
		return
	end

	if typeof(rawEquipmentId) ~= "string" then
		warn(`[EquipmentShopService] Rejected malformed Sell request from {player.Name}`)
		return
	end

	local def = EquipmentConfig.GetById(rawEquipmentId)
	if not def then
		sendFeedback(player, false, "Sell", "无效的装备 ID", nil)
		return
	end

	local removed, reason = EquipmentService.RemoveEquipment(player, def.Id, 1)
	if not removed then
		sendFeedback(player, false, "Sell", reason, def.Id)
		syncShopState(player, state)
		return
	end

	local refund = EquipmentConfig.GetSellPrice(def.Id)
	PlayerProgressionService.AddRunCoins(player, refund)

	sendFeedback(player, true, "Sell", `已出售 {def.Name}（+{refund} G）`, def.Id)
	syncShopState(player, state)
end

local function onShopAction(player: Player, rawAction: any, arg1: any, arg2: any, arg3: any)
	if typeof(rawAction) ~= "string" then
		warn(`[EquipmentShopService] Rejected non-string action from {player.Name}`)
		return
	end

	local state = ensureShopState(player)
	local now = os.clock()

	-- Server-side rate limiting & re-entrancy guard (allow Close immediately so player is never stuck)
	if rawAction ~= "Close" then
		if state.Busy or (now - state.LastRequestTime) < EquipmentConfig.Shop.RequestCooldownSeconds then
			return
		end
	end

	state.LastRequestTime = now
	state.Busy = true

	local ok, err = pcall(function()
		if rawAction == "Open" then
			handleOpen(player, state)
		elseif rawAction == "Close" then
			handleClose(player, state)
		elseif rawAction == "Refresh" then
			handleRefresh(player, state)
		elseif rawAction == "Buy" then
			handleBuy(player, state, arg1, arg2, arg3)
		elseif rawAction == "Sell" then
			handleSell(player, state, arg1)
		else
			warn(`[EquipmentShopService] Rejected unknown action '{rawAction}' from {player.Name}`)
		end
	end)

	state.Busy = false
	if not ok then
		warn(`[EquipmentShopService] Error handling '{rawAction}' for {player.Name}: {tostring(err)}`)
	end
end

function EquipmentShopService.Init()
	if isInitialized then
		return
	end
	isInitialized = true

	local _, actionRemote = ensureShopRemotes()
	actionRemote.OnServerEvent:Connect(onShopAction)

	for _, player in ipairs(Players:GetPlayers()) do
		local st = ensureShopState(player)
		task.defer(function()
			syncShopState(player, st)
		end)
	end

	Players.PlayerAdded:Connect(function(player: Player)
		local st = ensureShopState(player)
		task.defer(function()
			syncShopState(player, st)
		end)
	end)

	Players.PlayerRemoving:Connect(function(player: Player)
		local st = shopStates[player]
		if st then
			if st.CharConn then
				st.CharConn:Disconnect()
			end
			if st.DiedConn then
				st.DiedConn:Disconnect()
			end
			shopStates[player] = nil
		end
	end)

	print(`[EquipmentShopService] Initialized (4 offerings, refresh={EquipmentConfig.Shop.RefreshCost}G, rateLimit={EquipmentConfig.Shop.RequestCooldownSeconds}s)`)
end

function EquipmentShopService.SetPlayerInCombatChecker(checker: ((Player) -> boolean)?)
	playerInCombatChecker = checker
end

function EquipmentShopService.IsShopOpen(player: Player): boolean
	local st = shopStates[player]
	return st ~= nil and st.IsOpen
end

function EquipmentShopService.ResetRunShop(player: Player)
	local st = shopStates[player]
	if not st then
		return
	end
	st.IsOpen = false
	st.SessionId = nextSessionId
	nextSessionId += 1
	st.Offerings = {}
	syncShopState(player, st)
end

return EquipmentShopService

--!strict
--[[
	CharacterSelectionUIController.luau
	Client-only presentation controller for ArenaGear Stage 7.3 Character Unlock & Selection UI.

	Features:
	- Lightweight modal (DisplayOrder = 26) accessible in safe Idle / Ended states (blocked during Active combat).
	- Displays live permanent Gems balance, 4 character cards with role, rarity, description, and exact stat diffs.
	- Shows clear Equipped / Select / Unlock (with Gems cost) / Insufficient Gems / ReadOnly states.
	- Strictly presentation-only: sends only characterId + action intent via CharacterAction RemoteEvent;
	  never sends prices, multipliers, or Gems balances.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")

local SharedFolder = ReplicatedStorage:WaitForChild("Shared")
local CharacterSharedFolder = SharedFolder:WaitForChild("Character")
local CharacterConfig = require(CharacterSharedFolder:WaitForChild("CharacterConfig") :: ModuleScript)

local CharacterSelectionUIController = {}

local ACTIVE_MODAL_ATTR = "ArenaGear_ActiveMetaModal"

type CardRefs = {
	Def: CharacterConfig.CharacterDefinition,
	Root: Frame,
	Stroke: UIStroke,
	ActionButton: TextButton,
	ActionStroke: UIStroke,
	StatusPill: TextLabel,
}

local isInitialized = false
local localPlayer = Players.LocalPlayer
local playerGuiRef: PlayerGui? = nil
local characterActionRemote: RemoteEvent? = nil

-- Cached authoritative server state
local currentGems = 0
local unlockedSet: { [string]: boolean } = { [CharacterConfig.DefaultCharacterId] = true }
local selectedCharacterId = CharacterConfig.DefaultCharacterId
local canSwitchNow = false
local isInLobbyMode = true
local profileWritable = false
local isModalOpen = false
local pendingAction = false

-- UI elements
local screenGui: ScreenGui? = nil
local toggleButton: TextButton? = nil
local toggleSubLabel: TextLabel? = nil
local backdropFrame: Frame? = nil
local modalCard: Frame? = nil
local modalGemsLabel: TextLabel? = nil
local modalReadOnlyLabel: TextLabel? = nil
local feedbackLabel: TextLabel? = nil
local cardsGridLayout: UIGridLayout? = nil
local cardsById: { [string]: CardRefs } = {}
local viewportConn: RBXScriptConnection? = nil
local feedbackToken = 0

local function addCorner(inst: Instance, radius: number)
	local c = Instance.new("UICorner")
	c.CornerRadius = UDim.new(0, radius)
	c.Parent = inst
end

local function addStroke(inst: Instance, color: Color3, thickness: number, transparency: number?): UIStroke
	local s = Instance.new("UIStroke")
	s.Color = color
	s.Thickness = thickness
	s.Transparency = transparency or 0
	s.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	s.Parent = inst
	return s
end

local function formatStatDiffSummary(mult: CharacterConfig.CharacterStatMultipliers): string
	local parts: { string } = {}
	local checks: { { Key: string, Label: string, Value: number } } = {
		{ Key = "MaxHealth", Label = "生命", Value = mult.MaxHealth },
		{ Key = "Damage", Label = "伤害", Value = mult.Damage },
		{ Key = "AttackSpeed", Label = "攻速", Value = mult.AttackSpeed },
		{ Key = "Range", Label = "射程", Value = mult.Range },
		{ Key = "MoveSpeed", Label = "移速", Value = mult.MoveSpeed },
		{ Key = "CritDamage", Label = "暴伤", Value = mult.CritDamage },
		{ Key = "ProjectileSpeed", Label = "弹速", Value = mult.ProjectileSpeed },
	}

	for _, item in ipairs(checks) do
		local pct = math.floor((item.Value - 1.0) * 100 + (if item.Value >= 1.0 then 0.5 else -0.5))
		if pct > 0 then
			table.insert(parts, `{item.Label} +{pct}%`)
		elseif pct < 0 then
			table.insert(parts, `{item.Label} {pct}%`)
		end
	end

	if #parts == 0 then
		return "全属性 100% 均衡成长"
	end
	return table.concat(parts, "  ·  ")
end

local function showFeedback(message: string, isSuccess: boolean)
	if not feedbackLabel then
		return
	end
	feedbackToken += 1
	local myToken = feedbackToken

	feedbackLabel.Text = message
	feedbackLabel.TextColor3 = if isSuccess
		then Color3.fromRGB(132, 248, 174)
		else Color3.fromRGB(255, 146, 152)
	feedbackLabel.Visible = true

	task.delay(3.5, function()
		if myToken == feedbackToken and feedbackLabel then
			feedbackLabel.Text = ""
		end
	end)
end

local function applyResponsiveLayout()
	local camera = workspace.CurrentCamera
	local viewportW = if camera then camera.ViewportSize.X else 1280
	local viewportH = if camera then camera.ViewportSize.Y else 720
	local isNarrow = viewportW <= 860

	if toggleButton then
		if isNarrow then
			toggleButton.AnchorPoint = Vector2.new(1, 0)
			toggleButton.Position = UDim2.new(1, -10, 0, 12)
			toggleButton.Size = UDim2.new(0, 126, 0, 42)
		else
			toggleButton.AnchorPoint = Vector2.new(1, 0)
			toggleButton.Position = UDim2.new(1, -16, 0, 16)
			toggleButton.Size = UDim2.new(0, 154, 0, 48)
		end
	end

	if modalCard then
		if isNarrow then
			modalCard.Size = UDim2.new(0.94, 0, 0, math.min(540, math.floor(viewportH * 0.88)))
		else
			modalCard.Size = UDim2.new(0, 680, 0, math.min(540, math.floor(viewportH * 0.88)))
		end
	end

	if cardsGridLayout then
		if isNarrow then
			cardsGridLayout.CellSize = UDim2.new(1, 0, 0, 168)
		else
			cardsGridLayout.CellSize = UDim2.new(0.5, -6, 0, 182)
		end
	end
end

local function refreshAllUI()
	if toggleButton then
		-- Hide floating top-right pill inside Lobby (LobbyUIController provides unified bottom dock)
		toggleButton.Visible = canSwitchNow and not isInLobbyMode
	end

	local selectedDef = CharacterConfig.GetById(selectedCharacterId)
		or CharacterConfig.ById[CharacterConfig.DefaultCharacterId]

	if toggleSubLabel then
		toggleSubLabel.Text = `{selectedDef.DisplayName} · {currentGems} 宝石`
	end

	if modalGemsLabel then
		modalGemsLabel.Text = `💎 永久宝石: {currentGems}`
	end

	if modalReadOnlyLabel then
		modalReadOnlyLabel.Visible = not profileWritable
	end

	-- Auto-close modal if combat becomes Active
	if not canSwitchNow and isModalOpen then
		isModalOpen = false
		if backdropFrame then
			backdropFrame.Visible = false
		end
		if playerGuiRef and playerGuiRef:GetAttribute(ACTIVE_MODAL_ATTR) == "Character" then
			playerGuiRef:SetAttribute(ACTIVE_MODAL_ATTR, "")
		end
	end

	for charId, card in pairs(cardsById) do
		local def = card.Def
		local isOwned = unlockedSet[charId] == true or def.IsDefault
		local isSelected = (selectedCharacterId == charId)
		local canAfford = currentGems >= def.UnlockCost

		if isSelected then
			card.Stroke.Color = Color3.fromRGB(110, 244, 164)
			card.Stroke.Thickness = 2.4
			card.StatusPill.Text = "使用中"
			card.StatusPill.BackgroundColor3 = Color3.fromRGB(28, 92, 58)
			card.StatusPill.TextColor3 = Color3.fromRGB(168, 255, 204)

			card.ActionButton.Text = "✓ 当前使用中"
			card.ActionButton.BackgroundColor3 = Color3.fromRGB(40, 114, 74)
			card.ActionButton.TextColor3 = Color3.fromRGB(218, 255, 232)
			card.ActionStroke.Color = Color3.fromRGB(116, 236, 168)
		elseif isOwned then
			card.Stroke.Color = def.AccentColor
			card.Stroke.Thickness = 1.6
			card.StatusPill.Text = "已解锁"
			card.StatusPill.BackgroundColor3 = Color3.fromRGB(36, 56, 88)
			card.StatusPill.TextColor3 = Color3.fromRGB(172, 214, 255)

			card.ActionButton.Text = if pendingAction then "处理中..." else "选择角色"
			card.ActionButton.BackgroundColor3 = Color3.fromRGB(54, 128, 224)
			card.ActionButton.TextColor3 = Color3.fromRGB(255, 255, 255)
			card.ActionStroke.Color = Color3.fromRGB(132, 194, 255)
		else
			card.Stroke.Color = Color3.fromRGB(82, 88, 120)
			card.Stroke.Thickness = 1.4
			card.StatusPill.Text = "未解锁"
			card.StatusPill.BackgroundColor3 = Color3.fromRGB(52, 42, 68)
			card.StatusPill.TextColor3 = Color3.fromRGB(204, 186, 236)

			if not profileWritable then
				card.ActionButton.Text = `💎 {def.UnlockCost} · 只读锁定`
				card.ActionButton.BackgroundColor3 = Color3.fromRGB(64, 68, 86)
				card.ActionButton.TextColor3 = Color3.fromRGB(184, 190, 210)
				card.ActionStroke.Color = Color3.fromRGB(112, 118, 140)
			elseif canAfford then
				card.ActionButton.Text = if pendingAction then "解锁中..." else `💎 {def.UnlockCost} 解锁`
				card.ActionButton.BackgroundColor3 = Color3.fromRGB(146, 86, 232)
				card.ActionButton.TextColor3 = Color3.fromRGB(255, 255, 255)
				card.ActionStroke.Color = Color3.fromRGB(216, 178, 255)
			else
				card.ActionButton.Text = `💎 {def.UnlockCost}（宝石不足）`
				card.ActionButton.BackgroundColor3 = Color3.fromRGB(76, 46, 62)
				card.ActionButton.TextColor3 = Color3.fromRGB(255, 180, 188)
				card.ActionStroke.Color = Color3.fromRGB(176, 84, 102)
			end
		end
	end
end

local function setModalOpen(open: boolean)
	if open and not canSwitchNow then
		return
	end
	isModalOpen = open
	if backdropFrame then
		backdropFrame.Visible = open
	end
	if playerGuiRef then
		if open then
			playerGuiRef:SetAttribute(ACTIVE_MODAL_ATTR, "Character")
		elseif playerGuiRef:GetAttribute(ACTIVE_MODAL_ATTR) == "Character" then
			playerGuiRef:SetAttribute(ACTIVE_MODAL_ATTR, "")
		end
	end
	if open and characterActionRemote then
		characterActionRemote:FireServer("RequestSync")
	end
	refreshAllUI()
end

local function onCardActionClicked(def: CharacterConfig.CharacterDefinition)
	if pendingAction or not characterActionRemote then
		return
	end
	if not canSwitchNow then
		showFeedback("战斗进行中无法解锁或切换角色，请在本局结束后操作", false)
		return
	end

	local isOwned = unlockedSet[def.CharacterId] == true or def.IsDefault
	if selectedCharacterId == def.CharacterId then
		showFeedback(`当前已在使用 {def.DisplayName}`, true)
		return
	end

	if isOwned then
		pendingAction = true
		refreshAllUI()
		characterActionRemote:FireServer("SelectCharacter", def.CharacterId)
	else
		if not profileWritable then
			showFeedback("当前为只读降级档案（未连接存档服务），无法购买永久角色", false)
			return
		end
		if currentGems < def.UnlockCost then
			showFeedback(`宝石不足（需要 {def.UnlockCost} 宝石，当前 {currentGems} 宝石）`, false)
			return
		end
		pendingAction = true
		refreshAllUI()
		characterActionRemote:FireServer("PurchaseCharacter", def.CharacterId)
	end

	-- Safety timeout to release client debounce if network stalls
	task.delay(4.0, function()
		if pendingAction then
			pendingAction = false
			refreshAllUI()
		end
	end)
end

local function buildCharacterCard(parent: Instance, order: number, def: CharacterConfig.CharacterDefinition): CardRefs
	local card = Instance.new("Frame")
	card.Name = `Card_{def.CharacterId}`
	card.LayoutOrder = order
	card.BackgroundColor3 = Color3.fromRGB(28, 33, 50)
	card.BorderSizePixel = 0
	card.Parent = parent
	addCorner(card, 12)
	local stroke = addStroke(card, def.AccentColor, 1.6, 0.1)

	-- Accent crest bar on top
	local crest = Instance.new("Frame")
	crest.Name = "Crest"
	crest.Size = UDim2.new(1, 0, 0, 5)
	crest.BackgroundColor3 = def.AccentColor
	crest.BorderSizePixel = 0
	crest.Parent = card
	addCorner(crest, 4)

	-- Role emblem circle
	local emblem = Instance.new("TextLabel")
	emblem.Name = "RoleBadge"
	emblem.Position = UDim2.new(0, 12, 0, 14)
	emblem.Size = UDim2.new(0, 44, 0, 44)
	emblem.BackgroundColor3 = Color3.fromRGB(38, 44, 68)
	emblem.BorderSizePixel = 0
	emblem.Font = Enum.Font.GothamBlack
	emblem.Text = def.BadgeText
	emblem.TextColor3 = def.AccentColor
	emblem.TextSize = 13
	emblem.Parent = card
	addCorner(emblem, 10)
	addStroke(emblem, def.AccentColor, 1.4, 0.25)

	-- Name & Role/Rarity subtitle
	local nameLbl = Instance.new("TextLabel")
	nameLbl.Name = "DisplayName"
	nameLbl.BackgroundTransparency = 1
	nameLbl.Position = UDim2.new(0, 66, 0, 13)
	nameLbl.Size = UDim2.new(1, -138, 0, 24)
	nameLbl.Font = Enum.Font.GothamBlack
	nameLbl.Text = def.DisplayName
	nameLbl.TextColor3 = Color3.fromRGB(246, 248, 255)
	nameLbl.TextSize = 18
	nameLbl.TextXAlignment = Enum.TextXAlignment.Left
	nameLbl.Parent = card

	local roleLbl = Instance.new("TextLabel")
	roleLbl.Name = "RoleLine"
	roleLbl.BackgroundTransparency = 1
	roleLbl.Position = UDim2.new(0, 66, 0, 36)
	roleLbl.Size = UDim2.new(1, -138, 0, 18)
	roleLbl.Font = Enum.Font.GothamMedium
	roleLbl.Text = `{def.Rarity} · {def.Role}`
	roleLbl.TextColor3 = def.AccentColor
	roleLbl.TextSize = 12
	roleLbl.TextXAlignment = Enum.TextXAlignment.Left
	roleLbl.Parent = card

	-- Top-right status pill
	local statusPill = Instance.new("TextLabel")
	statusPill.Name = "StatusPill"
	statusPill.AnchorPoint = Vector2.new(1, 0)
	statusPill.Position = UDim2.new(1, -12, 0, 15)
	statusPill.Size = UDim2.new(0, 58, 0, 22)
	statusPill.BackgroundColor3 = Color3.fromRGB(36, 56, 88)
	statusPill.BorderSizePixel = 0
	statusPill.Font = Enum.Font.GothamBold
	statusPill.Text = "未解锁"
	statusPill.TextColor3 = Color3.fromRGB(204, 186, 236)
	statusPill.TextSize = 11
	statusPill.Parent = card
	addCorner(statusPill, 7)

	-- Description
	local descLbl = Instance.new("TextLabel")
	descLbl.Name = "Description"
	descLbl.BackgroundTransparency = 1
	descLbl.Position = UDim2.new(0, 12, 0, 64)
	descLbl.Size = UDim2.new(1, -24, 0, 34)
	descLbl.Font = Enum.Font.GothamMedium
	descLbl.Text = def.Description
	descLbl.TextColor3 = Color3.fromRGB(184, 196, 224)
	descLbl.TextSize = 12
	descLbl.TextWrapped = true
	descLbl.TextXAlignment = Enum.TextXAlignment.Left
	descLbl.TextYAlignment = Enum.TextYAlignment.Top
	descLbl.Parent = card

	-- Stat diff highlight box
	local statBox = Instance.new("Frame")
	statBox.Name = "StatDiffBox"
	statBox.Position = UDim2.new(0, 12, 0, 100)
	statBox.Size = UDim2.new(1, -24, 0, 26)
	statBox.BackgroundColor3 = Color3.fromRGB(20, 24, 38)
	statBox.BorderSizePixel = 0
	statBox.Parent = card
	addCorner(statBox, 7)

	local statLbl = Instance.new("TextLabel")
	statLbl.Name = "StatDiffText"
	statLbl.BackgroundTransparency = 1
	statLbl.Position = UDim2.new(0, 8, 0, 0)
	statLbl.Size = UDim2.new(1, -16, 1, 0)
	statLbl.Font = Enum.Font.GothamBold
	statLbl.Text = formatStatDiffSummary(def.BaseStatMultipliers)
	statLbl.TextColor3 = Color3.fromRGB(255, 226, 126)
	statLbl.TextSize = 12
	statLbl.TextXAlignment = Enum.TextXAlignment.Left
	statLbl.TextTruncate = Enum.TextTruncate.AtEnd
	statLbl.Parent = statBox

	-- Bottom action button
	local actionBtn = Instance.new("TextButton")
	actionBtn.Name = "ActionButton"
	actionBtn.AnchorPoint = Vector2.new(0.5, 1)
	actionBtn.Position = UDim2.new(0.5, 0, 1, -10)
	actionBtn.Size = UDim2.new(1, -24, 0, 34)
	actionBtn.BackgroundColor3 = Color3.fromRGB(54, 128, 224)
	actionBtn.BorderSizePixel = 0
	actionBtn.AutoButtonColor = true
	actionBtn.Font = Enum.Font.GothamBlack
	actionBtn.Text = "选择角色"
	actionBtn.TextColor3 = Color3.fromRGB(255, 255, 255)
	actionBtn.TextSize = 14
	actionBtn.Parent = card
	addCorner(actionBtn, 9)
	local actionStroke = addStroke(actionBtn, Color3.fromRGB(132, 194, 255), 1.4, 0.25)

	actionBtn.Activated:Connect(function()
		onCardActionClicked(def)
	end)

	return {
		Def = def,
		Root = card,
		Stroke = stroke,
		ActionButton = actionBtn,
		ActionStroke = actionStroke,
		StatusPill = statusPill,
	}
end

local function buildUI(playerGui: PlayerGui)
	local existing = playerGui:FindFirstChild("ArenaGear_CharacterUI")
	if existing then
		existing:Destroy()
	end

	local gui = Instance.new("ScreenGui")
	gui.Name = "ArenaGear_CharacterUI"
	gui.ResetOnSpawn = false
	gui.IgnoreGuiInset = true
	gui.DisplayOrder = 26 -- Above RunResultUI (25) so players can switch heroes cleanly between Runs
	gui.Parent = playerGui
	screenGui = gui

	-- Floating top-right toggle pill (visible only in Idle / Ended states)
	local tBtn = Instance.new("TextButton")
	tBtn.Name = "CharacterToggleButton"
	tBtn.BackgroundColor3 = Color3.fromRGB(36, 28, 62)
	tBtn.BorderSizePixel = 0
	tBtn.AutoButtonColor = true
	tBtn.Text = ""
	tBtn.Visible = false
	tBtn.Parent = gui
	addCorner(tBtn, 12)
	addStroke(tBtn, Color3.fromRGB(186, 134, 255), 2, 0.1)
	toggleButton = tBtn

	local tTitle = Instance.new("TextLabel")
	tTitle.BackgroundTransparency = 1
	tTitle.Position = UDim2.new(0, 10, 0, 5)
	tTitle.Size = UDim2.new(1, -20, 0, 18)
	tTitle.Font = Enum.Font.GothamBlack
	tTitle.Text = "⚔ 角色选择 (C)"
	tTitle.TextColor3 = Color3.fromRGB(255, 226, 118)
	tTitle.TextSize = 13
	tTitle.Parent = tBtn

	local tSub = Instance.new("TextLabel")
	tSub.BackgroundTransparency = 1
	tSub.Position = UDim2.new(0, 10, 0, 23)
	tSub.Size = UDim2.new(1, -20, 0, 16)
	tSub.Font = Enum.Font.GothamBold
	tSub.Text = "均衡冒险者 · 0 宝石"
	tSub.TextColor3 = Color3.fromRGB(190, 212, 255)
	tSub.TextSize = 11
	tSub.TextTruncate = Enum.TextTruncate.AtEnd
	tSub.Parent = tBtn
	toggleSubLabel = tSub

	tBtn.Activated:Connect(function()
		setModalOpen(not isModalOpen)
	end)

	-- Modal backdrop & centered card
	local backdrop = Instance.new("Frame")
	backdrop.Name = "CharacterModalBackdrop"
	backdrop.Size = UDim2.fromScale(1, 1)
	backdrop.BackgroundColor3 = Color3.fromRGB(6, 8, 16)
	backdrop.BackgroundTransparency = 0.32
	backdrop.BorderSizePixel = 0
	backdrop.Visible = false
	backdrop.Parent = gui
	backdropFrame = backdrop

	local card = Instance.new("Frame")
	card.Name = "CharacterModalCard"
	card.AnchorPoint = Vector2.new(0.5, 0.5)
	card.Position = UDim2.fromScale(0.5, 0.5)
	card.BackgroundColor3 = Color3.fromRGB(18, 22, 36)
	card.BorderSizePixel = 0
	card.Parent = backdrop
	addCorner(card, 16)
	addStroke(card, Color3.fromRGB(162, 128, 245), 2.4, 0.08)
	modalCard = card

	local title = Instance.new("TextLabel")
	title.Name = "Title"
	title.BackgroundTransparency = 1
	title.Position = UDim2.new(0, 20, 0, 14)
	title.Size = UDim2.new(0.5, -20, 0, 30)
	title.Font = Enum.Font.GothamBlack
	title.Text = "角色选择 · HEROES"
	title.TextColor3 = Color3.fromRGB(255, 226, 114)
	title.TextSize = 22
	title.TextXAlignment = Enum.TextXAlignment.Left
	title.Parent = card

	local gemsPill = Instance.new("TextLabel")
	gemsPill.Name = "GemsBalancePill"
	gemsPill.AnchorPoint = Vector2.new(1, 0)
	gemsPill.Position = UDim2.new(1, -60, 0, 15)
	gemsPill.Size = UDim2.new(0, 154, 0, 28)
	gemsPill.BackgroundColor3 = Color3.fromRGB(36, 28, 64)
	gemsPill.BorderSizePixel = 0
	gemsPill.Font = Enum.Font.GothamBlack
	gemsPill.Text = "💎 永久宝石: 0"
	gemsPill.TextColor3 = Color3.fromRGB(178, 232, 255)
	gemsPill.TextSize = 13
	gemsPill.Parent = card
	addCorner(gemsPill, 9)
	addStroke(gemsPill, Color3.fromRGB(154, 126, 248), 1.4, 0.2)
	modalGemsLabel = gemsPill

	local closeBtn = Instance.new("TextButton")
	closeBtn.Name = "CloseButton"
	closeBtn.AnchorPoint = Vector2.new(1, 0)
	closeBtn.Position = UDim2.new(1, -16, 0, 14)
	closeBtn.Size = UDim2.new(0, 32, 0, 32)
	closeBtn.BackgroundColor3 = Color3.fromRGB(56, 36, 48)
	closeBtn.BorderSizePixel = 0
	closeBtn.Font = Enum.Font.GothamBlack
	closeBtn.Text = "×"
	closeBtn.TextColor3 = Color3.fromRGB(255, 198, 206)
	closeBtn.TextSize = 20
	closeBtn.Parent = card
	addCorner(closeBtn, 9)
	closeBtn.Activated:Connect(function()
		setModalOpen(false)
	end)

	local readOnlyWarn = Instance.new("TextLabel")
	readOnlyWarn.Name = "ReadOnlyBanner"
	readOnlyWarn.BackgroundTransparency = 1
	readOnlyWarn.Position = UDim2.new(0, 20, 0, 46)
	readOnlyWarn.Size = UDim2.new(1, -40, 0, 18)
	readOnlyWarn.Font = Enum.Font.GothamBold
	readOnlyWarn.Text = "⚠ 当前为只读降级档案（未连接存档服务），无法解锁永久角色"
	readOnlyWarn.TextColor3 = Color3.fromRGB(255, 204, 118)
	readOnlyWarn.TextSize = 12
	readOnlyWarn.TextXAlignment = Enum.TextXAlignment.Left
	readOnlyWarn.Visible = false
	readOnlyWarn.Parent = card
	modalReadOnlyLabel = readOnlyWarn

	local fb = Instance.new("TextLabel")
	fb.Name = "FeedbackLabel"
	fb.BackgroundTransparency = 1
	fb.Position = UDim2.new(0, 20, 1, -34)
	fb.Size = UDim2.new(1, -40, 0, 24)
	fb.Font = Enum.Font.GothamBold
	fb.Text = ""
	fb.TextColor3 = Color3.fromRGB(132, 248, 174)
	fb.TextSize = 13
	fb.TextXAlignment = Enum.TextXAlignment.Center
	fb.Parent = card
	feedbackLabel = fb

	local scroll = Instance.new("ScrollingFrame")
	scroll.Name = "CharacterListScroll"
	scroll.BackgroundTransparency = 1
	scroll.BorderSizePixel = 0
	scroll.Position = UDim2.new(0, 18, 0, 68)
	scroll.Size = UDim2.new(1, -36, 1, -108)
	scroll.ScrollBarThickness = 4
	scroll.ScrollBarImageColor3 = Color3.fromRGB(130, 146, 194)
	scroll.CanvasSize = UDim2.new(0, 0, 0, 380)
	scroll.AutomaticCanvasSize = Enum.AutomaticSize.Y
	scroll.Parent = card

	local grid = Instance.new("UIGridLayout")
	grid.CellPadding = UDim2.new(0, 12, 0, 12)
	grid.SortOrder = Enum.SortOrder.LayoutOrder
	grid.Parent = scroll
	cardsGridLayout = grid

	table.clear(cardsById)
	for index, def in ipairs(CharacterConfig.List) do
		cardsById[def.CharacterId] = buildCharacterCard(scroll, index, def)
	end

	applyResponsiveLayout()
	refreshAllUI()
end

local function handleCharacterSync(payload: CharacterConfig.CharacterSyncPayload)
	currentGems = math.max(0, math.floor(payload.Gems or 0))
	selectedCharacterId = payload.SelectedCharacter or CharacterConfig.DefaultCharacterId
	canSwitchNow = payload.CanSwitchNow == true
	profileWritable = payload.ProfileWritable == true

	table.clear(unlockedSet)
	unlockedSet[CharacterConfig.DefaultCharacterId] = true
	if typeof(payload.UnlockedCharacters) == "table" then
		for _, id in ipairs(payload.UnlockedCharacters) do
			if typeof(id) == "string" then
				unlockedSet[id] = true
			end
		end
	end

	pendingAction = false
	refreshAllUI()
end

local function handleCharacterFeedback(payload: CharacterConfig.CharacterFeedbackPayload)
	pendingAction = false
	showFeedback(payload.Message, payload.Success)
	refreshAllUI()
end

local function onServerEvent(payload: any)
	if typeof(payload) ~= "table" then
		return
	end

	if payload.Type == "LobbySync" then
		local gs = payload.GameState
		isInLobbyMode = (gs == "Lobby" or gs == "LoadingProfile" or gs == "StartingRun" or gs == "ReturningToLobby")
		canSwitchNow = (gs ~= "ActiveRun" and gs ~= "StartingRun")
		if typeof(payload.Gems) == "number" then
			currentGems = math.max(0, math.floor(payload.Gems))
		end
		refreshAllUI()
	elseif payload.Type == "CharacterSync" then
		handleCharacterSync(payload :: CharacterConfig.CharacterSyncPayload)
	elseif payload.Type == "CharacterFeedback" then
		handleCharacterFeedback(payload :: CharacterConfig.CharacterFeedbackPayload)
	elseif payload.Type == "WeaponSync" then
		-- Keep displayed Gems balance synchronized when a weapon is purchased
		if typeof(payload.Gems) == "number" then
			currentGems = math.max(0, math.floor(payload.Gems))
			refreshAllUI()
		end
	elseif payload.Type == "RunSync" then
		local runActive = payload.RunStatus == "Active"
		local nextCanSwitch = not runActive
		if nextCanSwitch ~= canSwitchNow then
			canSwitchNow = nextCanSwitch
			refreshAllUI()
		end
	elseif payload.Type == "RunRewardStatus" or payload.Type == "AchievementClaimStatus" then
		if typeof(payload.GemsBalance) == "number" then
			currentGems = math.max(0, math.floor(payload.GemsBalance))
			refreshAllUI()
		end
	end
end

function CharacterSelectionUIController.Init()
	if isInitialized then
		return
	end
	isInitialized = true

	local playerGui = localPlayer:WaitForChild("PlayerGui") :: PlayerGui
	playerGuiRef = playerGui
	buildUI(playerGui)

	-- Mutual exclusion & Lobby dock trigger: open when set to "Character", close otherwise
	playerGui:GetAttributeChangedSignal(ACTIVE_MODAL_ATTR):Connect(function()
		local active = playerGui:GetAttribute(ACTIVE_MODAL_ATTR)
		if active == "Character" then
			if not isModalOpen and canSwitchNow then
				setModalOpen(true)
			end
		elseif isModalOpen then
			isModalOpen = false
			if backdropFrame then
				backdropFrame.Visible = false
			end
		end
	end)

	local camera = workspace.CurrentCamera
	if camera then
		viewportConn = camera:GetPropertyChangedSignal("ViewportSize"):Connect(applyResponsiveLayout)
	end

	UserInputService.InputBegan:Connect(function(input: InputObject, gameProcessed: boolean)
		if gameProcessed then
			return
		end
		if input.KeyCode == Enum.KeyCode.C then
			if canSwitchNow then
				setModalOpen(not isModalOpen)
			end
		elseif input.KeyCode == Enum.KeyCode.Escape and isModalOpen then
			setModalOpen(false)
		end
	end)

	task.spawn(function()
		local remotesFolder = ReplicatedStorage:WaitForChild(CharacterConfig.Remotes.FolderName)
		local eventsRemote = remotesFolder:WaitForChild(CharacterConfig.Remotes.CharacterEventsRemoteName) :: RemoteEvent
		eventsRemote.OnClientEvent:Connect(onServerEvent)

		local actionRemote = remotesFolder:WaitForChild(CharacterConfig.Remotes.CharacterActionRemoteName) :: RemoteEvent
		characterActionRemote = actionRemote
		actionRemote:FireServer("RequestSync")
	end)

	print("[CharacterSelectionUIController] Initialized (lightweight Idle/Ended hero unlock & selection panel)")
end

return CharacterSelectionUIController

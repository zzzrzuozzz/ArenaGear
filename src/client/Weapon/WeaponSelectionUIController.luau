--!strict
--[[
	WeaponSelectionUIController.luau
	Client-only presentation controller for ArenaGear Stage 7.4 Weapon Unlock & Selection UI.

	Features:
	- Lightweight modal (DisplayOrder = 26) accessible ONLY in safe Idle / Ended states (blocked in Active combat).
	- Coordinates with CharacterSelectionUIController via PlayerGui attribute "ArenaGear_ActiveMetaModal"
	  so character & weapon modals never overlap or conflict (hotkeys: C for Character, V for Weapon).
	- Displays live permanent Gems balance, 4 weapon cards (name, role, attack type, base combat summary,
	  special effect, price), and Equipped / Select / Unlock / Insufficient Gems / ReadOnly states.
	- Strictly presentation-only: sends ONLY RequestSync / SelectWeapon+WeaponId / PurchaseWeapon+WeaponId.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")

local SharedFolder = ReplicatedStorage:WaitForChild("Shared")
local CombatSharedFolder = SharedFolder:WaitForChild("Combat")
local WeaponConfig = require(CombatSharedFolder:WaitForChild("WeaponConfig") :: ModuleScript)
local WeaponSharedFolder = SharedFolder:WaitForChild("Weapon")
local WeaponUnlockConfig = require(WeaponSharedFolder:WaitForChild("WeaponUnlockConfig") :: ModuleScript)

local WeaponSelectionUIController = {}

local ACTIVE_MODAL_ATTR = "ArenaGear_ActiveMetaModal"

type CardRefs = {
	Def: WeaponUnlockConfig.WeaponUnlockDefinition,
	Root: Frame,
	Stroke: UIStroke,
	ActionButton: TextButton,
	ActionStroke: UIStroke,
	StatusPill: TextLabel,
}

local isInitialized = false
local localPlayer = Players.LocalPlayer
local playerGuiRef: PlayerGui? = nil
local weaponActionRemote: RemoteEvent? = nil

-- Cached authoritative server state
local currentGems = 0
local unlockedSet: { [string]: boolean } = { [WeaponUnlockConfig.DefaultWeaponId] = true }
local selectedWeaponId = WeaponUnlockConfig.DefaultWeaponId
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

local function formatCombatStatsLine(weaponId: string): string
	local combatDef = WeaponConfig.GetWeapon(weaponId)
	if not combatDef then
		return ""
	end
	return `伤害 {combatDef.Damage}  ·  间隔 {string.format("%.2fs", combatDef.AttackInterval)}  ·  射程 {math.floor(combatDef.Range)}  ·  弹速 {math.floor(combatDef.ProjectileSpeed)}`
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

	-- Positioned cleanly to the left of CharacterToggleButton (zero overlap on PC & Mobile)
	if toggleButton then
		if isNarrow then
			toggleButton.AnchorPoint = Vector2.new(1, 0)
			toggleButton.Position = UDim2.new(1, -144, 0, 12)
			toggleButton.Size = UDim2.new(0, 126, 0, 42)
		else
			toggleButton.AnchorPoint = Vector2.new(1, 0)
			toggleButton.Position = UDim2.new(1, -180, 0, 16)
			toggleButton.Size = UDim2.new(0, 154, 0, 48)
		end
	end

	if modalCard then
		if isNarrow then
			modalCard.Size = UDim2.new(0.94, 0, 0, math.min(556, math.floor(viewportH * 0.88)))
		else
			modalCard.Size = UDim2.new(0, 680, 0, math.min(556, math.floor(viewportH * 0.88)))
		end
	end

	if cardsGridLayout then
		if isNarrow then
			cardsGridLayout.CellSize = UDim2.new(1, 0, 0, 184)
		else
			cardsGridLayout.CellSize = UDim2.new(0.5, -6, 0, 194)
		end
	end
end

local function refreshAllUI()
	if toggleButton then
		-- Hide floating top-right pill inside Lobby (LobbyUIController provides unified bottom dock)
		toggleButton.Visible = canSwitchNow and not isInLobbyMode
	end

	local selectedDef = WeaponUnlockConfig.GetById(selectedWeaponId)
		or WeaponUnlockConfig.ById[WeaponUnlockConfig.DefaultWeaponId]

	if toggleSubLabel then
		toggleSubLabel.Text = `{selectedDef.DisplayName} · {currentGems} 宝石`
	end

	if modalGemsLabel then
		modalGemsLabel.Text = `💎 永久宝石: {currentGems}`
	end

	if modalReadOnlyLabel then
		modalReadOnlyLabel.Visible = not profileWritable
	end

	if not canSwitchNow and isModalOpen then
		isModalOpen = false
		if backdropFrame then
			backdropFrame.Visible = false
		end
		if playerGuiRef and playerGuiRef:GetAttribute(ACTIVE_MODAL_ATTR) == "Weapon" then
			playerGuiRef:SetAttribute(ACTIVE_MODAL_ATTR, "")
		end
	end

	for weaponId, card in pairs(cardsById) do
		local def = card.Def
		local isOwned = unlockedSet[weaponId] == true or def.IsDefault
		local isSelected = (selectedWeaponId == weaponId)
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

			card.ActionButton.Text = if pendingAction then "处理中..." else "选择武器"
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
				card.ActionButton.Text = if pendingAction then "购买中..." else `💎 {def.UnlockCost} 购买解锁`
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
			playerGuiRef:SetAttribute(ACTIVE_MODAL_ATTR, "Weapon")
		elseif playerGuiRef:GetAttribute(ACTIVE_MODAL_ATTR) == "Weapon" then
			playerGuiRef:SetAttribute(ACTIVE_MODAL_ATTR, "")
		end
	end
	if open and weaponActionRemote then
		weaponActionRemote:FireServer("RequestSync")
	end
	refreshAllUI()
end

local function onCardActionClicked(def: WeaponUnlockConfig.WeaponUnlockDefinition)
	if pendingAction or not weaponActionRemote then
		return
	end
	if not canSwitchNow then
		showFeedback("战斗进行中无法解锁或切换武器，请在本局结束后操作", false)
		return
	end

	local isOwned = unlockedSet[def.WeaponId] == true or def.IsDefault
	if selectedWeaponId == def.WeaponId then
		showFeedback(`当前已装备 {def.DisplayName}`, true)
		return
	end

	if isOwned then
		pendingAction = true
		refreshAllUI()
		weaponActionRemote:FireServer("SelectWeapon", def.WeaponId)
	else
		if not profileWritable then
			showFeedback("当前为只读降级档案（未连接存档服务），无法购买永久武器", false)
			return
		end
		if currentGems < def.UnlockCost then
			showFeedback(`宝石不足（需要 {def.UnlockCost} 宝石，当前 {currentGems} 宝石）`, false)
			return
		end
		pendingAction = true
		refreshAllUI()
		weaponActionRemote:FireServer("PurchaseWeapon", def.WeaponId)
	end

	task.delay(4.0, function()
		if pendingAction then
			pendingAction = false
			refreshAllUI()
		end
	end)
end

local function buildWeaponCard(parent: Instance, order: number, def: WeaponUnlockConfig.WeaponUnlockDefinition): CardRefs
	local card = Instance.new("Frame")
	card.Name = `Card_{def.WeaponId}`
	card.LayoutOrder = order
	card.BackgroundColor3 = Color3.fromRGB(28, 33, 50)
	card.BorderSizePixel = 0
	card.Parent = parent
	addCorner(card, 12)
	local stroke = addStroke(card, def.AccentColor, 1.6, 0.1)

	local crest = Instance.new("Frame")
	crest.Name = "Crest"
	crest.Size = UDim2.new(1, 0, 0, 5)
	crest.BackgroundColor3 = def.AccentColor
	crest.BorderSizePixel = 0
	crest.Parent = card
	addCorner(crest, 4)

	local emblem = Instance.new("TextLabel")
	emblem.Name = "WeaponBadge"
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
	roleLbl.Text = `{def.Rarity} · {def.AttackTypeLabel} · {def.Role}`
	roleLbl.TextColor3 = def.AccentColor
	roleLbl.TextSize = 11
	roleLbl.TextXAlignment = Enum.TextXAlignment.Left
	roleLbl.TextTruncate = Enum.TextTruncate.AtEnd
	roleLbl.Parent = card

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

	local descLbl = Instance.new("TextLabel")
	descLbl.Name = "Description"
	descLbl.BackgroundTransparency = 1
	descLbl.Position = UDim2.new(0, 12, 0, 62)
	descLbl.Size = UDim2.new(1, -24, 0, 28)
	descLbl.Font = Enum.Font.GothamMedium
	descLbl.Text = def.Description
	descLbl.TextColor3 = Color3.fromRGB(184, 196, 224)
	descLbl.TextSize = 11
	descLbl.TextWrapped = true
	descLbl.TextXAlignment = Enum.TextXAlignment.Left
	descLbl.TextYAlignment = Enum.TextYAlignment.Top
	descLbl.Parent = card

	-- Combat stats & special effect highlight box
	local statBox = Instance.new("Frame")
	statBox.Name = "WeaponStatsBox"
	statBox.Position = UDim2.new(0, 12, 0, 94)
	statBox.Size = UDim2.new(1, -24, 0, 42)
	statBox.BackgroundColor3 = Color3.fromRGB(20, 24, 38)
	statBox.BorderSizePixel = 0
	statBox.Parent = card
	addCorner(statBox, 7)

	local baseLine = Instance.new("TextLabel")
	baseLine.BackgroundTransparency = 1
	baseLine.Position = UDim2.new(0, 8, 0, 3)
	baseLine.Size = UDim2.new(1, -16, 0, 17)
	baseLine.Font = Enum.Font.GothamMedium
	baseLine.Text = formatCombatStatsLine(def.WeaponId)
	baseLine.TextColor3 = Color3.fromRGB(184, 214, 248)
	baseLine.TextSize = 11
	baseLine.TextXAlignment = Enum.TextXAlignment.Left
	baseLine.TextTruncate = Enum.TextTruncate.AtEnd
	baseLine.Parent = statBox

	local specLine = Instance.new("TextLabel")
	specLine.BackgroundTransparency = 1
	specLine.Position = UDim2.new(0, 8, 0, 21)
	specLine.Size = UDim2.new(1, -16, 0, 18)
	specLine.Font = Enum.Font.GothamBold
	specLine.Text = def.SpecialSummary
	specLine.TextColor3 = Color3.fromRGB(255, 226, 126)
	specLine.TextSize = 11
	specLine.TextXAlignment = Enum.TextXAlignment.Left
	specLine.TextTruncate = Enum.TextTruncate.AtEnd
	specLine.Parent = statBox

	local actionBtn = Instance.new("TextButton")
	actionBtn.Name = "ActionButton"
	actionBtn.AnchorPoint = Vector2.new(0.5, 1)
	actionBtn.Position = UDim2.new(0.5, 0, 1, -10)
	actionBtn.Size = UDim2.new(1, -24, 0, 34)
	actionBtn.BackgroundColor3 = Color3.fromRGB(54, 128, 224)
	actionBtn.BorderSizePixel = 0
	actionBtn.AutoButtonColor = true
	actionBtn.Font = Enum.Font.GothamBlack
	actionBtn.Text = "选择武器"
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
	local existing = playerGui:FindFirstChild("ArenaGear_WeaponUI")
	if existing then
		existing:Destroy()
	end

	local gui = Instance.new("ScreenGui")
	gui.Name = "ArenaGear_WeaponUI"
	gui.ResetOnSpawn = false
	gui.IgnoreGuiInset = true
	gui.DisplayOrder = 26
	gui.Parent = playerGui
	screenGui = gui

	local tBtn = Instance.new("TextButton")
	tBtn.Name = "WeaponToggleButton"
	tBtn.BackgroundColor3 = Color3.fromRGB(26, 38, 64)
	tBtn.BorderSizePixel = 0
	tBtn.AutoButtonColor = true
	tBtn.Text = ""
	tBtn.Visible = false
	tBtn.Parent = gui
	addCorner(tBtn, 12)
	addStroke(tBtn, Color3.fromRGB(96, 196, 255), 2, 0.1)
	toggleButton = tBtn

	local tTitle = Instance.new("TextLabel")
	tTitle.BackgroundTransparency = 1
	tTitle.Position = UDim2.new(0, 10, 0, 5)
	tTitle.Size = UDim2.new(1, -20, 0, 18)
	tTitle.Font = Enum.Font.GothamBlack
	tTitle.Text = "🪄 武器选择 (V)"
	tTitle.TextColor3 = Color3.fromRGB(142, 232, 255)
	tTitle.TextSize = 13
	tTitle.Parent = tBtn

	local tSub = Instance.new("TextLabel")
	tSub.BackgroundTransparency = 1
	tSub.Position = UDim2.new(0, 10, 0, 23)
	tSub.Size = UDim2.new(1, -20, 0, 16)
	tSub.Font = Enum.Font.GothamBold
	tSub.Text = "能量法杖 · 0 宝石"
	tSub.TextColor3 = Color3.fromRGB(190, 212, 255)
	tSub.TextSize = 11
	tSub.TextTruncate = Enum.TextTruncate.AtEnd
	tSub.Parent = tBtn
	toggleSubLabel = tSub

	tBtn.Activated:Connect(function()
		setModalOpen(not isModalOpen)
	end)

	local backdrop = Instance.new("Frame")
	backdrop.Name = "WeaponModalBackdrop"
	backdrop.Size = UDim2.fromScale(1, 1)
	backdrop.BackgroundColor3 = Color3.fromRGB(6, 8, 16)
	backdrop.BackgroundTransparency = 0.32
	backdrop.BorderSizePixel = 0
	backdrop.Visible = false
	backdrop.Parent = gui
	backdropFrame = backdrop

	local card = Instance.new("Frame")
	card.Name = "WeaponModalCard"
	card.AnchorPoint = Vector2.new(0.5, 0.5)
	card.Position = UDim2.fromScale(0.5, 0.5)
	card.BackgroundColor3 = Color3.fromRGB(18, 22, 36)
	card.BorderSizePixel = 0
	card.Parent = backdrop
	addCorner(card, 16)
	addStroke(card, Color3.fromRGB(96, 188, 255), 2.4, 0.08)
	modalCard = card

	local title = Instance.new("TextLabel")
	title.Name = "Title"
	title.BackgroundTransparency = 1
	title.Position = UDim2.new(0, 20, 0, 14)
	title.Size = UDim2.new(0.5, -20, 0, 30)
	title.Font = Enum.Font.GothamBlack
	title.Text = "武器选择 · WEAPONS"
	title.TextColor3 = Color3.fromRGB(142, 232, 255)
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
	readOnlyWarn.Text = "⚠ 当前为只读降级档案（未连接存档服务），无法购买永久武器"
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
	scroll.Name = "WeaponListScroll"
	scroll.BackgroundTransparency = 1
	scroll.BorderSizePixel = 0
	scroll.Position = UDim2.new(0, 18, 0, 68)
	scroll.Size = UDim2.new(1, -36, 1, -108)
	scroll.ScrollBarThickness = 4
	scroll.ScrollBarImageColor3 = Color3.fromRGB(130, 146, 194)
	scroll.CanvasSize = UDim2.new(0, 0, 0, 410)
	scroll.AutomaticCanvasSize = Enum.AutomaticSize.Y
	scroll.Parent = card

	local grid = Instance.new("UIGridLayout")
	grid.CellPadding = UDim2.new(0, 12, 0, 12)
	grid.SortOrder = Enum.SortOrder.LayoutOrder
	grid.Parent = scroll
	cardsGridLayout = grid

	table.clear(cardsById)
	for index, def in ipairs(WeaponUnlockConfig.List) do
		cardsById[def.WeaponId] = buildWeaponCard(scroll, index, def)
	end

	applyResponsiveLayout()
	refreshAllUI()
end

local function handleWeaponSync(payload: WeaponUnlockConfig.WeaponSyncPayload)
	currentGems = math.max(0, math.floor(payload.Gems or 0))
	selectedWeaponId = payload.SelectedWeapon or WeaponUnlockConfig.DefaultWeaponId
	canSwitchNow = payload.CanSwitchNow == true
	profileWritable = payload.ProfileWritable == true

	table.clear(unlockedSet)
	unlockedSet[WeaponUnlockConfig.DefaultWeaponId] = true
	if typeof(payload.UnlockedWeapons) == "table" then
		for _, id in ipairs(payload.UnlockedWeapons) do
			if typeof(id) == "string" then
				unlockedSet[id] = true
			end
		end
	end

	pendingAction = false
	refreshAllUI()
end

local function handleWeaponFeedback(payload: WeaponUnlockConfig.WeaponFeedbackPayload)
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
	elseif payload.Type == "WeaponSync" then
		handleWeaponSync(payload :: WeaponUnlockConfig.WeaponSyncPayload)
	elseif payload.Type == "WeaponFeedback" then
		handleWeaponFeedback(payload :: WeaponUnlockConfig.WeaponFeedbackPayload)
	elseif payload.Type == "CharacterSync" then
		-- Keep displayed Gems balance synchronized when a character is purchased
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

function WeaponSelectionUIController.Init()
	if isInitialized then
		return
	end
	isInitialized = true

	local playerGui = localPlayer:WaitForChild("PlayerGui") :: PlayerGui
	playerGuiRef = playerGui
	buildUI(playerGui)

	-- Mutual exclusion & Lobby dock trigger: open when set to "Weapon", close otherwise
	playerGui:GetAttributeChangedSignal(ACTIVE_MODAL_ATTR):Connect(function()
		local active = playerGui:GetAttribute(ACTIVE_MODAL_ATTR)
		if active == "Weapon" then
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
		if input.KeyCode == Enum.KeyCode.V then
			if canSwitchNow then
				setModalOpen(not isModalOpen)
			end
		elseif input.KeyCode == Enum.KeyCode.Escape and isModalOpen then
			setModalOpen(false)
		end
	end)

	task.spawn(function()
		local remotesFolder = ReplicatedStorage:WaitForChild(WeaponUnlockConfig.Remotes.FolderName)
		local eventsRemote = remotesFolder:WaitForChild(WeaponUnlockConfig.Remotes.WeaponEventsRemoteName) :: RemoteEvent
		eventsRemote.OnClientEvent:Connect(onServerEvent)

		local actionRemote = remotesFolder:WaitForChild(WeaponUnlockConfig.Remotes.WeaponActionRemoteName) :: RemoteEvent
		weaponActionRemote = actionRemote
		actionRemote:FireServer("RequestSync")
	end)

	print("[WeaponSelectionUIController] Initialized (lightweight Idle/Ended weapon unlock & selection panel)")
end

return WeaponSelectionUIController

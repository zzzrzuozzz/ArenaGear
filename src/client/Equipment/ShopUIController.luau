--!strict
--[[
	ShopUIController.luau
	Client-only cartoon low-poly fantasy Equipment Shop, 6-Slot Inventory, and Build Synergy UI.

	Design Guarantees:
	- Preserves existing ProgressionUIController top XP/Coins HUD without recreating it.
	- Strictly client presentation: only sends Open / Close / Refresh / Buy(sessionId, slotId, id) / Sell(id).
	  Never computes prices, modifies coins, or mutates stats locally.
	- Responsive across PC widescreen and Mobile portrait/landscape viewports.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")

local SharedFolder = ReplicatedStorage:WaitForChild("Shared")
local EquipmentSharedFolder = SharedFolder:WaitForChild("Equipment")
local EquipmentConfig = require(EquipmentSharedFolder:WaitForChild("EquipmentConfig") :: ModuleScript)
local ProgressionSharedFolder = SharedFolder:WaitForChild("Progression")
local ProgressionConfig = require(ProgressionSharedFolder:WaitForChild("ProgressionConfig") :: ModuleScript)

local ShopUIController = {}

local isInitialized = false
local shopActionRemote: RemoteEvent? = nil
local latestState: EquipmentConfig.ShopStatePayload? = nil
local isInActiveRun = false

-- UI References
local shopGui: ScreenGui? = nil
local toggleButton: TextButton? = nil
local hudSynergyStrip: Frame? = nil
local modalBackdrop: Frame? = nil
local shopCoinsLabel: TextLabel? = nil
local refreshButton: TextButton? = nil
local offeringsRow: Frame? = nil
local slotsRow: Frame? = nil
local slotsTitleLabel: TextLabel? = nil
local synergiesRow: Frame? = nil
local feedbackBanner: Frame? = nil
local feedbackLabel: TextLabel? = nil
local feedbackToken = 0

local function addCorner(parent: Instance, radiusPx: number)
	local c = Instance.new("UICorner")
	c.CornerRadius = UDim.new(0, radiusPx)
	c.Parent = parent
end

local function addStroke(parent: Instance, color: Color3, thickness: number)
	local s = Instance.new("UIStroke")
	s.Color = color
	s.Thickness = thickness
	s.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	s.Parent = parent
end

local function clearChildrenGui(container: Instance)
	for _, child in ipairs(container:GetChildren()) do
		if child:IsA("GuiObject") then
			child:Destroy()
		end
	end
end

local function fireAction(action: string, arg1: any?, arg2: any?, arg3: any?)
	if shopActionRemote then
		shopActionRemote:FireServer(action, arg1, arg2, arg3)
	end
end

local function getOwnedStacks(equipmentId: string): number
	if not latestState then
		return 0
	end
	for _, slot in ipairs(latestState.Slots) do
		if slot.EquipmentId == equipmentId then
			return slot.Stacks
		end
	end
	return 0
end

local function showFeedback(success: boolean, message: string)
	if not feedbackBanner or not feedbackLabel then
		return
	end
	feedbackToken += 1
	local myToken = feedbackToken

	feedbackLabel.Text = message
	feedbackBanner.Visible = true
	feedbackBanner.BackgroundColor3 = if success then Color3.fromRGB(36, 98, 70) else Color3.fromRGB(132, 42, 46)

	local stroke = feedbackBanner:FindFirstChildOfClass("UIStroke")
	if stroke then
		stroke.Color = if success then Color3.fromRGB(94, 242, 162) else Color3.fromRGB(255, 118, 118)
	end

	feedbackBanner.Size = UDim2.new(0.72, 0, 0, 26)
	TweenService:Create(feedbackBanner, TweenInfo.new(0.16, Enum.EasingStyle.Back, Enum.EasingDirection.Out), {
		Size = UDim2.new(0.76, 0, 0, 30),
	}):Play()

	task.delay(2.2, function()
		if feedbackToken ~= myToken or not feedbackBanner then
			return
		end
		feedbackBanner.Visible = false
	end)
end

local function createIconWidget(def: EquipmentConfig.EquipmentDefinition, parent: Frame, size: UDim2, pos: UDim2)
	local badge = Instance.new("Frame")
	badge.Name = "IconBadge"
	badge.AnchorPoint = Vector2.new(0.5, 0)
	badge.Position = pos
	badge.Size = size
	badge.BackgroundColor3 = def.AccentColor
	badge.ZIndex = parent.ZIndex + 1
	badge.Parent = parent
	addCorner(badge, 12)
	addStroke(badge, Color3.new(1, 1, 1), 1.6)

	local aspect = Instance.new("UIAspectRatioConstraint")
	aspect.AspectRatio = 1.0
	aspect.Parent = badge

	if def.IconAssetId ~= "" then
		local img = Instance.new("ImageLabel")
		img.BackgroundTransparency = 1
		img.Size = UDim2.fromScale(0.86, 0.86)
		img.AnchorPoint = Vector2.new(0.5, 0.5)
		img.Position = UDim2.fromScale(0.5, 0.5)
		img.Image = def.IconAssetId
		img.ZIndex = badge.ZIndex + 1
		img.Parent = badge
	else
		local txt = Instance.new("TextLabel")
		txt.BackgroundTransparency = 1
		txt.Size = UDim2.fromScale(0.88, 0.68)
		txt.AnchorPoint = Vector2.new(0.5, 0.5)
		txt.Position = UDim2.fromScale(0.5, 0.5)
		txt.Font = Enum.Font.FredokaOne
		txt.Text = def.Icon
		txt.TextScaled = true
		txt.TextColor3 = Color3.new(1, 1, 1)
		txt.ZIndex = badge.ZIndex + 1
		txt.Parent = badge
		addStroke(txt, Color3.fromRGB(20, 26, 38), 1.5)
	end
end

local function renderOfferings(state: EquipmentConfig.ShopStatePayload)
	if not offeringsRow then
		return
	end
	clearChildrenGui(offeringsRow)

	for _, off in ipairs(state.Offerings) do
		local def = EquipmentConfig.GetById(off.EquipmentId)
		if not def then
			continue
		end

		local rarityColor = EquipmentConfig.RarityColors[def.Rarity] or def.AccentColor
		local owned = getOwnedStacks(def.Id)

		local card = Instance.new("Frame")
		card.Name = `Offer_{off.OfferSlotId}_{def.Id}`
		card.Size = UDim2.new(0.238, 0, 0.98, 0)
		card.BackgroundColor3 = if off.Purchased then Color3.fromRGB(28, 34, 46) else Color3.fromRGB(40, 52, 74)
		card.ZIndex = 23
		card.Parent = offeringsRow
		addCorner(card, 14)
		addStroke(card, if off.Purchased then Color3.fromRGB(70, 82, 98) else rarityColor, 2.2)

		-- Tag pill + current stack badge on top row
		local tagText = if #def.Tags > 0 then (EquipmentConfig.TagDisplayNames[def.Tags[1]] or def.Tags[1]) else ""
		local topInfo = Instance.new("TextLabel")
		topInfo.BackgroundTransparency = 1
		topInfo.Position = UDim2.new(0.06, 0, 0.03, 0)
		topInfo.Size = UDim2.new(0.88, 0, 0.10, 0)
		topInfo.Font = Enum.Font.GothamBold
		topInfo.Text = if owned > 0 then `{tagText}  |  x{owned}/{def.MaxStack}` else `{tagText}  |  0/{def.MaxStack}`
		topInfo.TextScaled = true
		topInfo.TextColor3 = rarityColor
		topInfo.ZIndex = 24
		topInfo.Parent = card

		createIconWidget(def, card, UDim2.new(0.36, 0, 0.25, 0), UDim2.new(0.5, 0, 0.14, 0))

		local nameLbl = Instance.new("TextLabel")
		nameLbl.BackgroundTransparency = 1
		nameLbl.Position = UDim2.new(0.05, 0, 0.41, 0)
		nameLbl.Size = UDim2.new(0.90, 0, 0.13, 0)
		nameLbl.Font = Enum.Font.FredokaOne
		nameLbl.Text = def.Name
		nameLbl.TextScaled = true
		nameLbl.TextColor3 = Color3.new(1, 1, 1)
		nameLbl.ZIndex = 24
		nameLbl.Parent = card

		local effectLbl = Instance.new("TextLabel")
		effectLbl.BackgroundTransparency = 1
		effectLbl.Position = UDim2.new(0.06, 0, 0.55, 0)
		effectLbl.Size = UDim2.new(0.88, 0, 0.21, 0)
		effectLbl.Font = Enum.Font.GothamMedium
		effectLbl.Text = def.EffectText
		effectLbl.TextWrapped = true
		effectLbl.TextScaled = true
		effectLbl.TextColor3 = Color3.fromRGB(204, 224, 242)
		effectLbl.ZIndex = 24
		effectLbl.Parent = card

		local canAfford = state.RunCoins >= off.Price
		local buyBtn = Instance.new("TextButton")
		buyBtn.Name = "BuyButton"
		buyBtn.Position = UDim2.new(0.08, 0, 0.79, 0)
		buyBtn.Size = UDim2.new(0.84, 0, 0.17, 0)
		buyBtn.Font = Enum.Font.FredokaOne
		buyBtn.TextScaled = true
		buyBtn.AutoButtonColor = not off.Purchased
		buyBtn.ZIndex = 25
		buyBtn.Parent = card
		addCorner(buyBtn, 10)

		if off.Purchased then
			buyBtn.Text = "已购买"
			buyBtn.BackgroundColor3 = Color3.fromRGB(56, 66, 82)
			buyBtn.TextColor3 = Color3.fromRGB(154, 168, 186)
		else
			buyBtn.Text = `购买 {off.Price} G`
			buyBtn.BackgroundColor3 = if canAfford then Color3.fromRGB(66, 198, 120) else Color3.fromRGB(118, 72, 68)
			buyBtn.TextColor3 = Color3.new(1, 1, 1)
			addStroke(buyBtn, if canAfford then Color3.fromRGB(142, 255, 186) else Color3.fromRGB(210, 118, 112), 1.5)

			buyBtn.Activated:Connect(function()
				local pressTween = TweenService:Create(buyBtn, TweenInfo.new(0.07, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
					Size = UDim2.new(0.80, 0, 0.15, 0),
				})
				pressTween:Play()
				task.delay(0.08, function()
					if buyBtn.Parent then
						TweenService:Create(buyBtn, TweenInfo.new(0.09, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
							Size = UDim2.new(0.84, 0, 0.17, 0),
						}):Play()
					end
				end)
				fireAction("Buy", state.SessionId, off.OfferSlotId, off.EquipmentId)
			end)
		end
	end
end

local function renderInventorySlots(state: EquipmentConfig.ShopStatePayload)
	if not slotsRow then
		return
	end
	clearChildrenGui(slotsRow)

	if slotsTitleLabel then
		slotsTitleLabel.Text = `装备栏（{#state.Slots}/{state.MaxSlots}）— 点击已装备项可出售`
	end

	for i = 1, state.MaxSlots do
		local slotData = state.Slots[i]
		local box = Instance.new("TextButton")
		box.Name = `EquipSlot_{i}`
		box.Size = UDim2.new(0.155, 0, 0.94, 0)
		box.Text = ""
		box.AutoButtonColor = slotData ~= nil
		box.ZIndex = 23
		box.Parent = slotsRow
		addCorner(box, 12)

		if slotData then
			local def = EquipmentConfig.GetById(slotData.EquipmentId)
			if def then
				local rarityColor = EquipmentConfig.RarityColors[def.Rarity] or def.AccentColor
				box.BackgroundColor3 = Color3.fromRGB(42, 54, 76)
				addStroke(box, rarityColor, 2.2)

				createIconWidget(def, box, UDim2.new(0.42, 0, 0.44, 0), UDim2.new(0.5, 0, 0.08, 0))

				-- Stack count pill
				local stackLbl = Instance.new("TextLabel")
				stackLbl.AnchorPoint = Vector2.new(1, 0)
				stackLbl.Position = UDim2.new(0.95, 0, 0.05, 0)
				stackLbl.Size = UDim2.new(0.36, 0, 0.24, 0)
				stackLbl.BackgroundColor3 = Color3.fromRGB(24, 32, 46)
				stackLbl.Font = Enum.Font.FredokaOne
				stackLbl.Text = `x{slotData.Stacks}`
				stackLbl.TextScaled = true
				stackLbl.TextColor3 = Color3.fromRGB(255, 224, 96)
				stackLbl.ZIndex = 26
				stackLbl.Parent = box
				addCorner(stackLbl, 6)

				local label = Instance.new("TextLabel")
				label.BackgroundTransparency = 1
				label.Position = UDim2.new(0.05, 0, 0.56, 0)
				label.Size = UDim2.new(0.90, 0, 0.20, 0)
				label.Font = Enum.Font.GothamBold
				label.Text = def.Name
				label.TextScaled = true
				label.TextColor3 = Color3.new(1, 1, 1)
				label.ZIndex = 25
				label.Parent = box

				local sellLbl = Instance.new("TextLabel")
				sellLbl.BackgroundTransparency = 1
				sellLbl.Position = UDim2.new(0.05, 0, 0.77, 0)
				sellLbl.Size = UDim2.new(0.90, 0, 0.19, 0)
				sellLbl.Font = Enum.Font.GothamBold
				sellLbl.Text = `出售 +{slotData.SellPrice}G`
				sellLbl.TextScaled = true
				sellLbl.TextColor3 = Color3.fromRGB(255, 206, 86)
				sellLbl.ZIndex = 25
				sellLbl.Parent = box

				box.Activated:Connect(function()
					fireAction("Sell", slotData.EquipmentId)
				end)
			end
		else
			box.BackgroundColor3 = Color3.fromRGB(24, 32, 46)
			addStroke(box, Color3.fromRGB(54, 68, 90), 1.5)

			local emptyLbl = Instance.new("TextLabel")
			emptyLbl.BackgroundTransparency = 1
			emptyLbl.Size = UDim2.fromScale(0.8, 0.35)
			emptyLbl.AnchorPoint = Vector2.new(0.5, 0.5)
			emptyLbl.Position = UDim2.fromScale(0.5, 0.5)
			emptyLbl.Font = Enum.Font.GothamMedium
			emptyLbl.Text = "空槽位"
			emptyLbl.TextScaled = true
			emptyLbl.TextColor3 = Color3.fromRGB(102, 118, 140)
			emptyLbl.ZIndex = 24
			emptyLbl.Parent = box
		end
	end
end

local function renderSynergies(state: EquipmentConfig.ShopStatePayload)
	if synergiesRow then
		clearChildrenGui(synergiesRow)
		for _, syn in ipairs(state.Synergies) do
			local pill = Instance.new("Frame")
			pill.Name = `Synergy_{syn.Id}`
			pill.Size = UDim2.new(0.48, 0, 0.92, 0)
			pill.BackgroundColor3 = if syn.IsActive then Color3.fromRGB(48, 62, 86) else Color3.fromRGB(26, 34, 48)
			pill.ZIndex = 23
			pill.Parent = synergiesRow
			addCorner(pill, 10)
			addStroke(pill, if syn.IsActive then syn.AccentColor else Color3.fromRGB(64, 78, 98), if syn.IsActive then 2.4 else 1.4)

			local statusTag = if syn.IsActive then "已激活" else `{syn.CurrentCount}/{syn.RequiredCount}`
			local txt = Instance.new("TextLabel")
			txt.BackgroundTransparency = 1
			txt.Position = UDim2.new(0.04, 0, 0.08, 0)
			txt.Size = UDim2.new(0.92, 0, 0.84, 0)
			txt.Font = Enum.Font.GothamBold
			txt.Text = `【{syn.Name} · {statusTag}】 {syn.Description}`
			txt.TextScaled = true
			txt.TextColor3 = if syn.IsActive then syn.AccentColor else Color3.fromRGB(148, 164, 184)
			txt.ZIndex = 24
			txt.Parent = pill
		end
	end

	-- Compact live HUD synergy badges under the Shop button so active builds remain visible in combat
	if hudSynergyStrip then
		clearChildrenGui(hudSynergyStrip)
		for _, syn in ipairs(state.Synergies) do
			if not syn.IsActive then
				continue
			end
			local badge = Instance.new("Frame")
			badge.Size = UDim2.new(0, 118, 0, 24)
			badge.BackgroundColor3 = Color3.fromRGB(30, 42, 60)
			badge.ZIndex = 8
			badge.Parent = hudSynergyStrip
			addCorner(badge, 8)
			addStroke(badge, syn.AccentColor, 1.8)

			local lbl = Instance.new("TextLabel")
			lbl.BackgroundTransparency = 1
			lbl.Size = UDim2.fromScale(0.92, 0.84)
			lbl.AnchorPoint = Vector2.new(0.5, 0.5)
			lbl.Position = UDim2.fromScale(0.5, 0.5)
			lbl.Font = Enum.Font.FredokaOne
			lbl.Text = `{syn.Name} 已激活`
			lbl.TextScaled = true
			lbl.TextColor3 = syn.AccentColor
			lbl.ZIndex = 9
			lbl.Parent = badge
		end
	end
end

local function applyShopState(state: EquipmentConfig.ShopStatePayload)
	latestState = state

	if modalBackdrop then
		modalBackdrop.Visible = state.IsOpen
	end
	if shopCoinsLabel then
		shopCoinsLabel.Text = `金币: {state.RunCoins} G`
	end
	if refreshButton then
		refreshButton.Text = `刷新 ({state.RefreshCost} G)`
	end
	if toggleButton then
		toggleButton.Text = if state.IsOpen then "关闭商店 [B]" else "装备商店 [B]"
	end

	renderOfferings(state)
	renderInventorySlots(state)
	renderSynergies(state)
end

local function buildUI(playerGui: PlayerGui)
	local existing = playerGui:FindFirstChild("ArenaGear_ShopUI")
	if existing then
		existing:Destroy()
	end

	local gui = Instance.new("ScreenGui")
	gui.Name = "ArenaGear_ShopUI"
	gui.ResetOnSpawn = false
	gui.IgnoreGuiInset = false
	gui.DisplayOrder = 10
	gui.Enabled = false
	gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	gui.Parent = playerGui
	shopGui = gui

	-- Compact top-right Shop Toggle button (never overlaps central XP HUD or mobile thumbstick)
	local btn = Instance.new("TextButton")
	btn.Name = "ShopToggleButton"
	btn.AnchorPoint = Vector2.new(1, 0)
	btn.Position = UDim2.new(1, -14, 0, 14)
	btn.Size = UDim2.new(0, 126, 0, 42)
	btn.BackgroundColor3 = Color3.fromRGB(42, 62, 92)
	btn.Font = Enum.Font.FredokaOne
	btn.Text = "装备商店 [B]"
	btn.TextScaled = true
	btn.TextColor3 = Color3.fromRGB(255, 224, 102)
	btn.ZIndex = 10
	btn.Parent = gui
	addCorner(btn, 12)
	addStroke(btn, Color3.fromRGB(255, 208, 76), 2.2)
	toggleButton = btn

	local btnPad = Instance.new("UIPadding")
	btnPad.PaddingLeft = UDim.new(0, 8)
	btnPad.PaddingRight = UDim.new(0, 8)
	btnPad.PaddingTop = UDim.new(0, 4)
	btnPad.PaddingBottom = UDim.new(0, 4)
	btnPad.Parent = btn

	btn.Activated:Connect(function()
		local isCurrentlyOpen = latestState ~= nil and latestState.IsOpen
		fireAction(if isCurrentlyOpen then "Close" else "Open")
	end)

	-- Active synergy badges stacked neatly below the Shop button
	local synHud = Instance.new("Frame")
	synHud.Name = "ActiveSynergiesHUD"
	synHud.AnchorPoint = Vector2.new(1, 0)
	synHud.Position = UDim2.new(1, -14, 0, 62)
	synHud.Size = UDim2.new(0, 126, 0, 60)
	synHud.BackgroundTransparency = 1
	synHud.ZIndex = 8
	synHud.Parent = gui
	hudSynergyStrip = synHud

	local synHudLayout = Instance.new("UIListLayout")
	synHudLayout.FillDirection = Enum.FillDirection.Vertical
	synHudLayout.HorizontalAlignment = Enum.HorizontalAlignment.Right
	synHudLayout.Padding = UDim.new(0, 4)
	synHudLayout.Parent = synHud

	-- Main Shop Modal Backdrop
	local backdrop = Instance.new("Frame")
	backdrop.Name = "ShopModalBackdrop"
	backdrop.Size = UDim2.fromScale(1, 1)
	backdrop.BackgroundColor3 = Color3.fromRGB(10, 16, 26)
	backdrop.BackgroundTransparency = 0.42
	backdrop.Visible = false
	backdrop.Active = true
	backdrop.ZIndex = 20
	backdrop.Parent = gui
	modalBackdrop = backdrop

	local panel = Instance.new("Frame")
	panel.Name = "ShopPanel"
	panel.AnchorPoint = Vector2.new(0.5, 0.5)
	panel.Position = UDim2.fromScale(0.5, 0.53)
	panel.Size = UDim2.new(0.92, 0, 0.78, 0)
	panel.BackgroundColor3 = Color3.fromRGB(26, 36, 52)
	panel.BackgroundTransparency = 0.04
	panel.ZIndex = 21
	panel.Parent = backdrop
	addCorner(panel, 20)
	addStroke(panel, Color3.fromRGB(88, 218, 255), 2.8)

	local sizeGuard = Instance.new("UISizeConstraint")
	sizeGuard.MinSize = Vector2.new(340, 320)
	sizeGuard.MaxSize = Vector2.new(920, 560)
	sizeGuard.Parent = panel

	local pad = Instance.new("UIPadding")
	pad.PaddingLeft = UDim.new(0, 16)
	pad.PaddingRight = UDim.new(0, 16)
	pad.PaddingTop = UDim.new(0, 12)
	pad.PaddingBottom = UDim.new(0, 12)
	pad.Parent = panel

	-- Header Bar
	local header = Instance.new("Frame")
	header.Name = "Header"
	header.BackgroundTransparency = 1
	header.Size = UDim2.new(1, 0, 0, 40)
	header.ZIndex = 22
	header.Parent = panel

	local title = Instance.new("TextLabel")
	title.BackgroundTransparency = 1
	title.Size = UDim2.new(0.32, 0, 1, 0)
	title.Font = Enum.Font.FredokaOne
	title.Text = "装备商店"
	title.TextXAlignment = Enum.TextXAlignment.Left
	title.TextScaled = true
	title.TextColor3 = Color3.fromRGB(255, 224, 96)
	title.ZIndex = 23
	title.Parent = header

	local coins = Instance.new("TextLabel")
	coins.AnchorPoint = Vector2.new(0.5, 0.5)
	coins.Position = UDim2.new(0.46, 0, 0.5, 0)
	coins.Size = UDim2.new(0.24, 0, 0.84, 0)
	coins.BackgroundColor3 = Color3.fromRGB(48, 42, 28)
	coins.Font = Enum.Font.FredokaOne
	coins.Text = "金币: 0 G"
	coins.TextScaled = true
	coins.TextColor3 = Color3.fromRGB(255, 222, 92)
	coins.ZIndex = 23
	coins.Parent = header
	addCorner(coins, 10)
	addStroke(coins, Color3.fromRGB(255, 210, 72), 1.8)
	shopCoinsLabel = coins

	local reroll = Instance.new("TextButton")
	reroll.AnchorPoint = Vector2.new(1, 0.5)
	reroll.Position = UDim2.new(0.84, 0, 0.5, 0)
	reroll.Size = UDim2.new(0.20, 0, 0.86, 0)
	reroll.BackgroundColor3 = Color3.fromRGB(62, 134, 214)
	reroll.Font = Enum.Font.FredokaOne
	reroll.Text = "刷新 (2 G)"
	reroll.TextScaled = true
	reroll.TextColor3 = Color3.new(1, 1, 1)
	reroll.ZIndex = 23
	reroll.Parent = header
	addCorner(reroll, 10)
	addStroke(reroll, Color3.fromRGB(132, 206, 255), 1.6)
	refreshButton = reroll

	reroll.Activated:Connect(function()
		fireAction("Refresh")
	end)

	local closeBtn = Instance.new("TextButton")
	closeBtn.AnchorPoint = Vector2.new(1, 0.5)
	closeBtn.Position = UDim2.new(1, 0, 0.5, 0)
	closeBtn.Size = UDim2.new(0.14, 0, 0.86, 0)
	closeBtn.BackgroundColor3 = Color3.fromRGB(196, 68, 72)
	closeBtn.Font = Enum.Font.FredokaOne
	closeBtn.Text = "关闭"
	closeBtn.TextScaled = true
	closeBtn.TextColor3 = Color3.new(1, 1, 1)
	closeBtn.ZIndex = 23
	closeBtn.Parent = header
	addCorner(closeBtn, 10)
	addStroke(closeBtn, Color3.fromRGB(255, 140, 144), 1.6)

	closeBtn.Activated:Connect(function()
		fireAction("Close")
	end)

	-- Inline feedback banner
	local fb = Instance.new("Frame")
	fb.Name = "FeedbackBanner"
	fb.AnchorPoint = Vector2.new(0.5, 0)
	fb.Position = UDim2.new(0.5, 0, 0, 44)
	fb.Size = UDim2.new(0.76, 0, 0, 28)
	fb.BackgroundColor3 = Color3.fromRGB(36, 98, 70)
	fb.Visible = false
	fb.ZIndex = 28
	fb.Parent = panel
	addCorner(fb, 10)
	addStroke(fb, Color3.fromRGB(94, 242, 162), 1.6)
	feedbackBanner = fb

	local fbLbl = Instance.new("TextLabel")
	fbLbl.BackgroundTransparency = 1
	fbLbl.Size = UDim2.fromScale(0.94, 0.82)
	fbLbl.AnchorPoint = Vector2.new(0.5, 0.5)
	fbLbl.Position = UDim2.fromScale(0.5, 0.5)
	fbLbl.Font = Enum.Font.GothamBold
	fbLbl.Text = ""
	fbLbl.TextScaled = true
	fbLbl.TextColor3 = Color3.new(1, 1, 1)
	fbLbl.ZIndex = 29
	fbLbl.Parent = fb
	feedbackLabel = fbLbl

	-- 4 Shop Item Offerings Row
	local offRow = Instance.new("Frame")
	offRow.Name = "OfferingsRow"
	offRow.BackgroundTransparency = 1
	offRow.Position = UDim2.new(0, 0, 0, 48)
	offRow.Size = UDim2.new(1, 0, 0.49, 0)
	offRow.ZIndex = 22
	offRow.Parent = panel
	offeringsRow = offRow

	local offLayout = Instance.new("UIListLayout")
	offLayout.FillDirection = Enum.FillDirection.Horizontal
	offLayout.HorizontalAlignment = Enum.HorizontalAlignment.Center
	offLayout.VerticalAlignment = Enum.VerticalAlignment.Center
	offLayout.Padding = UDim.new(0.015, 0)
	offLayout.Parent = offRow

	-- Synergies Row
	local synRow = Instance.new("Frame")
	synRow.Name = "SynergiesRow"
	synRow.BackgroundTransparency = 1
	synRow.Position = UDim2.new(0, 0, 0.59, 0)
	synRow.Size = UDim2.new(1, 0, 0.11, 0)
	synRow.ZIndex = 22
	synRow.Parent = panel
	synergiesRow = synRow

	local synLayout = Instance.new("UIListLayout")
	synLayout.FillDirection = Enum.FillDirection.Horizontal
	synLayout.HorizontalAlignment = Enum.HorizontalAlignment.Center
	synLayout.VerticalAlignment = Enum.VerticalAlignment.Center
	synLayout.Padding = UDim.new(0.02, 0)
	synLayout.Parent = synRow

	-- 6-Slot Inventory Header + Row
	local slotTitle = Instance.new("TextLabel")
	slotTitle.BackgroundTransparency = 1
	slotTitle.Position = UDim2.new(0, 0, 0.71, 0)
	slotTitle.Size = UDim2.new(1, 0, 0.06, 0)
	slotTitle.Font = Enum.Font.GothamBold
	slotTitle.Text = "装备栏（0/6）— 点击已装备项可出售"
	slotTitle.TextXAlignment = Enum.TextXAlignment.Left
	slotTitle.TextScaled = true
	slotTitle.TextColor3 = Color3.fromRGB(186, 212, 236)
	slotTitle.ZIndex = 23
	slotTitle.Parent = panel
	slotsTitleLabel = slotTitle

	local invRow = Instance.new("Frame")
	invRow.Name = "InventorySlotsRow"
	invRow.BackgroundTransparency = 1
	invRow.Position = UDim2.new(0, 0, 0.78, 0)
	invRow.Size = UDim2.new(1, 0, 0.22, 0)
	invRow.ZIndex = 22
	invRow.Parent = panel
	slotsRow = invRow

	local invLayout = Instance.new("UIListLayout")
	invLayout.FillDirection = Enum.FillDirection.Horizontal
	invLayout.HorizontalAlignment = Enum.HorizontalAlignment.Center
	invLayout.VerticalAlignment = Enum.VerticalAlignment.Center
	invLayout.Padding = UDim.new(0.012, 0)
	invLayout.Parent = invRow
end

function ShopUIController.Init()
	if isInitialized then
		return
	end
	isInitialized = true

	local localPlayer = Players.LocalPlayer
	if not localPlayer then
		return
	end

	local playerGui = localPlayer:WaitForChild("PlayerGui") :: PlayerGui
	buildUI(playerGui)

	-- PC shortcut: press B to toggle shop cleanly (strictly during ActiveRun)
	UserInputService.InputBegan:Connect(function(input: InputObject, gameProcessed: boolean)
		if gameProcessed or not isInActiveRun then
			return
		end
		if input.KeyCode == Enum.KeyCode.B then
			local isOpen = latestState ~= nil and latestState.IsOpen
			fireAction(if isOpen then "Close" else "Open")
		end
	end)

	task.spawn(function()
		local remotesFolder = ReplicatedStorage:WaitForChild(EquipmentConfig.Remotes.FolderName, 15)
		if not remotesFolder then
			warn("[ShopUIController] Remotes folder not found.")
			return
		end

		local eventsRemote = remotesFolder:WaitForChild(EquipmentConfig.Remotes.ShopEventsName, 15)
		local actionRemote = remotesFolder:WaitForChild(EquipmentConfig.Remotes.ShopActionName, 15)

		if actionRemote and actionRemote:IsA("RemoteEvent") then
			shopActionRemote = actionRemote
		end

		if eventsRemote and eventsRemote:IsA("RemoteEvent") then
			eventsRemote.OnClientEvent:Connect(function(payload: any)
				if typeof(payload) ~= "table" then
					return
				end
				if payload.Type == "ShopState" then
					applyShopState(payload :: EquipmentConfig.ShopStatePayload)
				elseif payload.Type == "ShopFeedback" then
					local fb = payload :: EquipmentConfig.ShopFeedbackPayload
					showFeedback(fb.Success, fb.Message)
				end
			end)
		end

		-- Keep open shop coin balance & button affordance live if magnetized coins arrive while browsing
		local progEvents = remotesFolder:FindFirstChild(ProgressionConfig.Remotes.ProgressionEventsName)
			or remotesFolder:WaitForChild(ProgressionConfig.Remotes.ProgressionEventsName, 10)
		if progEvents and progEvents:IsA("RemoteEvent") then
			progEvents.OnClientEvent:Connect(function(payload: any)
				if typeof(payload) ~= "table" then
					return
				end
				if payload.Type == "LobbySync" then
					isInActiveRun = (payload.GameState == "ActiveRun")
					if shopGui then
						shopGui.Enabled = isInActiveRun
					end
					if not isInActiveRun and modalBackdrop then
						modalBackdrop.Visible = false
					end
					return
				end
				if payload.Type ~= "StateSync" then
					return
				end
				if latestState and latestState.IsOpen and payload.State and typeof(payload.State.Coins) == "number" then
					if latestState.RunCoins ~= payload.State.Coins then
						latestState.RunCoins = payload.State.Coins
						if shopCoinsLabel then
							shopCoinsLabel.Text = `金币: {latestState.RunCoins} G`
						end
						renderOfferings(latestState)
					end
				end
			end)
		end
	end)

	print("[ShopUIController] Initialized (4-item shop, 6-slot equipment bar, synergies HUD, PC [B] & mobile ready)")
end

return ShopUIController

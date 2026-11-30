--!strict
--[[
	ProgressionUIController.luau
	Client-only cartoon low-poly fantasy HUD (Level / XP bar / Coins) and Level-Up 3-Choice
	Upgrade Card modal for ArenaGear.

	Responsibilities:
	- Displays Level, XP progress bar, and Coin counter cleanly on PC & Mobile.
	- Displays 3 side-by-side color-coded upgrade cards on level-up.
	- Locks clicks after submission to prevent accidental double-clicks (server also validates OfferId).
	- Plays crisp selection confirmation feedback & toast notification.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")

local SharedFolder = ReplicatedStorage:WaitForChild("Shared")
local ProgressionSharedFolder = SharedFolder:WaitForChild("Progression")
local ProgressionConfig = require(ProgressionSharedFolder:WaitForChild("ProgressionConfig") :: ModuleScript)

local ProgressionUIController = {}

local isInitialized = false
local upgradeSelectRemote: RemoteEvent? = nil

-- UI References
local screenGui: ScreenGui? = nil
local levelLabel: TextLabel? = nil
local xpFillBar: Frame? = nil
local xpTextLabel: TextLabel? = nil
local coinsLabel: TextLabel? = nil

local modalBackdrop: Frame? = nil
local modalTitleLabel: TextLabel? = nil
local modalSubLabel: TextLabel? = nil
local cardsRow: Frame? = nil
local toastFrame: Frame? = nil
local toastLabel: TextLabel? = nil

-- Active Offer State
local activeOfferId: number? = nil
local hasSubmittedOffer = false
local toastToken = 0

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

local function buildUI(playerGui: PlayerGui)
	local existing = playerGui:FindFirstChild("ArenaGear_ProgressionUI")
	if existing then
		existing:Destroy()
	end

	local gui = Instance.new("ScreenGui")
	gui.Name = "ArenaGear_ProgressionUI"
	gui.ResetOnSpawn = false
	gui.IgnoreGuiInset = false
	gui.DisplayOrder = 20
	gui.Enabled = false
	gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	gui.Parent = playerGui
	screenGui = gui

	-- =========================================================================
	-- 1. Top Compact HUD (Level + XP Progress Bar + Coins)
	-- =========================================================================
	local hud = Instance.new("Frame")
	hud.Name = "TopProgressionHUD"
	hud.AnchorPoint = Vector2.new(0.5, 0)
	hud.Position = UDim2.new(0.5, 0, 0, 12)
	hud.Size = UDim2.new(0.62, 0, 0, 46)
	hud.BackgroundColor3 = Color3.fromRGB(28, 38, 54)
	hud.BackgroundTransparency = 0.12
	hud.Parent = gui
	addCorner(hud, 14)
	addStroke(hud, Color3.fromRGB(82, 224, 255), 2.2)

	local hudConstraint = Instance.new("UISizeConstraint")
	hudConstraint.MinSize = Vector2.new(300, 42)
	hudConstraint.MaxSize = Vector2.new(580, 50)
	hudConstraint.Parent = hud

	local hudPad = Instance.new("UIPadding")
	hudPad.PaddingLeft = UDim.new(0, 10)
	hudPad.PaddingRight = UDim.new(0, 10)
	hudPad.PaddingTop = UDim.new(0, 6)
	hudPad.PaddingBottom = UDim.new(0, 6)
	hudPad.Parent = hud

	-- Level Badge
	local lvBadge = Instance.new("Frame")
	lvBadge.Name = "LevelBadge"
	lvBadge.Size = UDim2.new(0, 74, 1, 0)
	lvBadge.BackgroundColor3 = Color3.fromRGB(255, 202, 58)
	lvBadge.Parent = hud
	addCorner(lvBadge, 10)
	addStroke(lvBadge, Color3.fromRGB(168, 108, 22), 2)

	local lvTxt = Instance.new("TextLabel")
	lvTxt.BackgroundTransparency = 1
	lvTxt.Size = UDim2.fromScale(1, 1)
	lvTxt.Font = Enum.Font.FredokaOne
	lvTxt.Text = "LV. 1"
	lvTxt.TextScaled = true
	lvTxt.TextColor3 = Color3.fromRGB(36, 26, 12)
	lvTxt.Parent = lvBadge
	levelLabel = lvTxt

	-- XP Bar Background
	local xpBg = Instance.new("Frame")
	xpBg.Name = "XPBarBackground"
	xpBg.Position = UDim2.new(0, 84, 0, 2)
	xpBg.Size = UDim2.new(1, -184, 1, -4)
	xpBg.BackgroundColor3 = Color3.fromRGB(18, 24, 36)
	xpBg.ClipsDescendants = true
	xpBg.Parent = hud
	addCorner(xpBg, 10)
	addStroke(xpBg, Color3.fromRGB(56, 78, 104), 1.5)

	local xpFill = Instance.new("Frame")
	xpFill.Name = "XPFill"
	xpFill.Size = UDim2.new(0, 0, 1, 0)
	xpFill.BackgroundColor3 = Color3.fromRGB(72, 236, 146)
	xpFill.BorderSizePixel = 0
	xpFill.Parent = xpBg
	addCorner(xpFill, 10)
	xpFillBar = xpFill

	local xpGrad = Instance.new("UIGradient")
	xpGrad.Color = ColorSequence.new(Color3.fromRGB(64, 228, 206), Color3.fromRGB(88, 248, 132))
	xpGrad.Parent = xpFill

	local xpTxt = Instance.new("TextLabel")
	xpTxt.BackgroundTransparency = 1
	xpTxt.Size = UDim2.fromScale(1, 1)
	xpTxt.ZIndex = 2
	xpTxt.Font = Enum.Font.FredokaOne
	xpTxt.Text = "0 / 20 XP"
	xpTxt.TextScaled = true
	xpTxt.TextColor3 = Color3.new(1, 1, 1)
	xpTxt.Parent = xpBg
	addStroke(xpTxt, Color3.fromRGB(16, 24, 34), 1.5)
	xpTextLabel = xpTxt

	-- Coins Badge
	local coinBadge = Instance.new("Frame")
	coinBadge.Name = "CoinsBadge"
	coinBadge.AnchorPoint = Vector2.new(1, 0)
	coinBadge.Position = UDim2.new(1, 0, 0, 0)
	coinBadge.Size = UDim2.new(0, 90, 1, 0)
	coinBadge.BackgroundColor3 = Color3.fromRGB(48, 42, 28)
	coinBadge.Parent = hud
	addCorner(coinBadge, 10)
	addStroke(coinBadge, Color3.fromRGB(255, 212, 72), 1.8)

	local coinTxt = Instance.new("TextLabel")
	coinTxt.BackgroundTransparency = 1
	coinTxt.Size = UDim2.fromScale(1, 1)
	coinTxt.Font = Enum.Font.FredokaOne
	coinTxt.Text = "0 G"
	coinTxt.TextScaled = true
	coinTxt.TextColor3 = Color3.fromRGB(255, 224, 102)
	coinTxt.Parent = coinBadge
	coinsLabel = coinTxt

	-- =========================================================================
	-- 2. Level-Up 3-Choice Upgrade Modal (PC & Mobile Responsive)
	-- =========================================================================
	local backdrop = Instance.new("Frame")
	backdrop.Name = "UpgradeModalBackdrop"
	backdrop.Size = UDim2.fromScale(1, 1)
	backdrop.BackgroundColor3 = Color3.fromRGB(12, 18, 28)
	backdrop.BackgroundTransparency = 0.38
	backdrop.Visible = false
	backdrop.Active = true
	backdrop.ZIndex = 20
	backdrop.Parent = gui
	modalBackdrop = backdrop

	local panel = Instance.new("Frame")
	panel.Name = "UpgradePanel"
	panel.AnchorPoint = Vector2.new(0.5, 0.5)
	panel.Position = UDim2.fromScale(0.5, 0.52)
	panel.Size = UDim2.new(0.88, 0, 0.58, 0)
	panel.BackgroundColor3 = Color3.fromRGB(28, 38, 56)
	panel.BackgroundTransparency = 0.06
	panel.ZIndex = 21
	panel.Parent = backdrop
	addCorner(panel, 22)
	addStroke(panel, Color3.fromRGB(98, 228, 255), 3)

	local panelConstraint = Instance.new("UISizeConstraint")
	panelConstraint.MinSize = Vector2.new(330, 260)
	panelConstraint.MaxSize = Vector2.new(860, 440)
	panelConstraint.Parent = panel

	local panelPad = Instance.new("UIPadding")
	panelPad.PaddingLeft = UDim.new(0, 18)
	panelPad.PaddingRight = UDim.new(0, 18)
	panelPad.PaddingTop = UDim.new(0, 16)
	panelPad.PaddingBottom = UDim.new(0, 18)
	panelPad.Parent = panel

	local title = Instance.new("TextLabel")
	title.Name = "ModalTitle"
	title.BackgroundTransparency = 1
	title.Size = UDim2.new(1, 0, 0, 40)
	title.Font = Enum.Font.FredokaOne
	title.Text = "LEVEL UP!"
	title.TextScaled = true
	title.TextColor3 = Color3.fromRGB(255, 224, 88)
	title.ZIndex = 22
	title.Parent = panel
	addStroke(title, Color3.fromRGB(24, 30, 44), 2.5)
	modalTitleLabel = title

	local sub = Instance.new("TextLabel")
	sub.Name = "ModalSubtitle"
	sub.BackgroundTransparency = 1
	sub.Position = UDim2.new(0, 0, 0, 42)
	sub.Size = UDim2.new(1, 0, 0, 22)
	sub.Font = Enum.Font.GothamBold
	sub.Text = "选择一项成长强化（立即生效）"
	sub.TextScaled = true
	sub.TextColor3 = Color3.fromRGB(192, 224, 245)
	sub.ZIndex = 22
	sub.Parent = panel
	modalSubLabel = sub

	local row = Instance.new("Frame")
	row.Name = "CardsRow"
	row.BackgroundTransparency = 1
	row.Position = UDim2.new(0, 0, 0, 74)
	row.Size = UDim2.new(1, 0, 1, -78)
	row.ZIndex = 22
	row.Parent = panel
	cardsRow = row

	local layout = Instance.new("UIListLayout")
	layout.FillDirection = Enum.FillDirection.Horizontal
	layout.HorizontalAlignment = Enum.HorizontalAlignment.Center
	layout.VerticalAlignment = Enum.VerticalAlignment.Center
	layout.Padding = UDim.new(0.025, 0)
	layout.Parent = row

	-- =========================================================================
	-- 3. Upgrade Confirmation Toast Banner
	-- =========================================================================
	local toast = Instance.new("Frame")
	toast.Name = "UpgradeToast"
	toast.AnchorPoint = Vector2.new(0.5, 1)
	toast.Position = UDim2.new(0.5, 0, 1, -24)
	toast.Size = UDim2.new(0, 340, 0, 44)
	toast.BackgroundColor3 = Color3.fromRGB(32, 46, 68)
	toast.Visible = false
	toast.ZIndex = 30
	toast.Parent = gui
	addCorner(toast, 14)
	addStroke(toast, Color3.fromRGB(92, 240, 160), 2.2)
	toastFrame = toast

	local tLabel = Instance.new("TextLabel")
	tLabel.BackgroundTransparency = 1
	tLabel.Size = UDim2.new(1, -20, 1, -8)
	tLabel.Position = UDim2.new(0, 10, 0, 4)
	tLabel.Font = Enum.Font.FredokaOne
	tLabel.TextScaled = true
	tLabel.TextColor3 = Color3.fromRGB(238, 255, 244)
	tLabel.ZIndex = 31
	tLabel.Parent = toast
	toastLabel = tLabel
end

local function updateHUD(state: ProgressionConfig.ProgressionSnapshot)
	if levelLabel then
		levelLabel.Text = `LV. {state.Level}`
	end
	if coinsLabel then
		coinsLabel.Text = `{state.Coins} G`
	end
	if xpTextLabel then
		xpTextLabel.Text = `{state.XP} / {state.RequiredXP} XP`
	end
	if xpFillBar then
		local ratio = if state.RequiredXP > 0 then math.clamp(state.XP / state.RequiredXP, 0, 1) else 0
		TweenService:Create(
			xpFillBar,
			TweenInfo.new(0.22, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
			{ Size = UDim2.new(ratio, 0, 1, 0) }
		):Play()
	end
end

local function showToast(message: string)
	if not toastFrame or not toastLabel then
		return
	end
	toastToken += 1
	local myToken = toastToken

	toastLabel.Text = message
	toastFrame.Visible = true
	toastFrame.BackgroundTransparency = 0.08
	toastFrame.Position = UDim2.new(0.5, 0, 1, -12)

	TweenService:Create(toastFrame, TweenInfo.new(0.22, Enum.EasingStyle.Back, Enum.EasingDirection.Out), {
		Position = UDim2.new(0.5, 0, 1, -28),
	}):Play()

	task.delay(2.0, function()
		if toastToken ~= myToken or not toastFrame then
			return
		end
		toastFrame.Visible = false
	end)
end

local function createUpgradeCard(option: ProgressionConfig.UpgradeOptionDTO, offerId: number, parent: Frame)
	local card = Instance.new("TextButton")
	card.Name = `Card_{option.Id}`
	card.Size = UDim2.new(0.315, 0, 0.96, 0)
	card.BackgroundColor3 = Color3.fromRGB(40, 52, 74)
	card.AutoButtonColor = false
	card.Text = ""
	card.ZIndex = 23
	card.Parent = parent
	addCorner(card, 16)
	addStroke(card, option.AccentColor, 3)

	-- Top accent ribbon
	local ribbon = Instance.new("Frame")
	ribbon.Name = "TopRibbon"
	ribbon.Size = UDim2.new(1, 0, 0, 12)
	ribbon.BackgroundColor3 = option.AccentColor
	ribbon.BorderSizePixel = 0
	ribbon.ZIndex = 24
	ribbon.Parent = card
	addCorner(ribbon, 12)

	-- Icon badge
	local iconCircle = Instance.new("Frame")
	iconCircle.Name = "IconBadge"
	iconCircle.AnchorPoint = Vector2.new(0.5, 0)
	iconCircle.Position = UDim2.new(0.5, 0, 0.09, 0)
	iconCircle.Size = UDim2.new(0.46, 0, 0.28, 0)
	iconCircle.BackgroundColor3 = option.AccentColor
	iconCircle.ZIndex = 24
	iconCircle.Parent = card
	addCorner(iconCircle, 16)
	addStroke(iconCircle, Color3.new(1, 1, 1), 2)

	local iconAspect = Instance.new("UIAspectRatioConstraint")
	iconAspect.AspectRatio = 1.0
	iconAspect.Parent = iconCircle

	local iconTxt = Instance.new("TextLabel")
	iconTxt.BackgroundTransparency = 1
	iconTxt.Size = UDim2.new(0.84, 0, 0.65, 0)
	iconTxt.AnchorPoint = Vector2.new(0.5, 0.5)
	iconTxt.Position = UDim2.fromScale(0.5, 0.5)
	iconTxt.Font = Enum.Font.FredokaOne
	iconTxt.Text = option.IconText
	iconTxt.TextScaled = true
	iconTxt.TextColor3 = Color3.new(1, 1, 1)
	iconTxt.ZIndex = 25
	iconTxt.Parent = iconCircle
	addStroke(iconTxt, Color3.fromRGB(22, 28, 40), 1.8)

	-- Upgrade Name
	local nameLabel = Instance.new("TextLabel")
	nameLabel.BackgroundTransparency = 1
	nameLabel.Position = UDim2.new(0.06, 0, 0.42, 0)
	nameLabel.Size = UDim2.new(0.88, 0, 0.14, 0)
	nameLabel.Font = Enum.Font.FredokaOne
	nameLabel.Text = option.Name
	nameLabel.TextScaled = true
	nameLabel.TextColor3 = Color3.new(1, 1, 1)
	nameLabel.ZIndex = 24
	nameLabel.Parent = card

	-- Highlighted Effect Pill
	local effectPill = Instance.new("Frame")
	effectPill.Position = UDim2.new(0.08, 0, 0.59, 0)
	effectPill.Size = UDim2.new(0.84, 0, 0.16, 0)
	effectPill.BackgroundColor3 = Color3.fromRGB(24, 32, 48)
	effectPill.ZIndex = 24
	effectPill.Parent = card
	addCorner(effectPill, 10)
	addStroke(effectPill, option.AccentColor, 1.5)

	local effectTxt = Instance.new("TextLabel")
	effectTxt.BackgroundTransparency = 1
	effectTxt.Size = UDim2.new(0.92, 0, 0.8, 0)
	effectTxt.AnchorPoint = Vector2.new(0.5, 0.5)
	effectTxt.Position = UDim2.fromScale(0.5, 0.5)
	effectTxt.Font = Enum.Font.FredokaOne
	effectTxt.Text = option.EffectText
	effectTxt.TextScaled = true
	effectTxt.TextColor3 = option.AccentColor
	effectTxt.ZIndex = 25
	effectTxt.Parent = effectPill

	-- Description
	local descTxt = Instance.new("TextLabel")
	descTxt.BackgroundTransparency = 1
	descTxt.Position = UDim2.new(0.08, 0, 0.78, 0)
	descTxt.Size = UDim2.new(0.84, 0, 0.17, 0)
	descTxt.Font = Enum.Font.GothamMedium
	descTxt.Text = option.Description
	descTxt.TextWrapped = true
	descTxt.TextScaled = true
	descTxt.TextColor3 = Color3.fromRGB(196, 212, 232)
	descTxt.ZIndex = 24
	descTxt.Parent = card

	-- Hover / Press Visual Feedback
	card.MouseEnter:Connect(function()
		if hasSubmittedOffer then
			return
		end
		TweenService:Create(card, TweenInfo.new(0.12, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
			BackgroundColor3 = Color3.fromRGB(54, 70, 98),
			Size = UDim2.new(0.322, 0, 1.0, 0),
		}):Play()
	end)

	card.MouseLeave:Connect(function()
		if hasSubmittedOffer then
			return
		end
		TweenService:Create(card, TweenInfo.new(0.12, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
			BackgroundColor3 = Color3.fromRGB(40, 52, 74),
			Size = UDim2.new(0.315, 0, 0.96, 0),
		}):Play()
	end)

	card.Activated:Connect(function()
		if hasSubmittedOffer or activeOfferId ~= offerId then
			return
		end
		hasSubmittedOffer = true

		-- Immediate selection feedback flash
		TweenService:Create(card, TweenInfo.new(0.14, Enum.EasingStyle.Back, Enum.EasingDirection.Out), {
			BackgroundColor3 = option.AccentColor,
			Size = UDim2.new(0.33, 0, 1.02, 0),
		}):Play()

		if upgradeSelectRemote then
			upgradeSelectRemote:FireServer(offerId, option.Id)
		end
	end)
end

local function showUpgradeOffer(payload: ProgressionConfig.UpgradeOfferPayload)
	if not modalBackdrop or not cardsRow then
		return
	end

	activeOfferId = payload.OfferId
	hasSubmittedOffer = false

	-- Clear previous cards cleanly
	for _, child in ipairs(cardsRow:GetChildren()) do
		if child:IsA("GuiObject") then
			child:Destroy()
		end
	end

	if modalTitleLabel then
		modalTitleLabel.Text = `LEVEL UP!  LV. {payload.Level}`
	end
	if modalSubLabel then
		modalSubLabel.Text = if payload.PendingRemaining > 1
			then `选择一项成长强化（剩余 {payload.PendingRemaining} 次待选）`
			else "选择一项成长强化（立即生效）"
	end

	for _, opt in ipairs(payload.Options) do
		createUpgradeCard(opt, payload.OfferId, cardsRow)
	end

	modalBackdrop.Visible = true
end

local function hideUpgradeModal()
	activeOfferId = nil
	hasSubmittedOffer = false
	if modalBackdrop then
		modalBackdrop.Visible = false
	end
end

function ProgressionUIController.Init()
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

	task.spawn(function()
		local remotesFolder = ReplicatedStorage:WaitForChild(ProgressionConfig.Remotes.FolderName, 15)
		if not remotesFolder then
			warn("[ProgressionUIController] Remotes folder not found.")
			return
		end

		local progEvents = remotesFolder:WaitForChild(ProgressionConfig.Remotes.ProgressionEventsName, 15)
		local selectRemote = remotesFolder:WaitForChild(ProgressionConfig.Remotes.UpgradeSelectName, 15)

		if selectRemote and selectRemote:IsA("RemoteEvent") then
			upgradeSelectRemote = selectRemote
		end

		if progEvents and progEvents:IsA("RemoteEvent") then
			progEvents.OnClientEvent:Connect(function(payload: any)
				if typeof(payload) ~= "table" then
					return
				end
				if payload.Type == "LobbySync" then
					local isActiveRun = payload.GameState == "ActiveRun"
					if screenGui then
						screenGui.Enabled = isActiveRun
					end
					if not isActiveRun then
						hideUpgradeModal()
					end
				elseif payload.Type == "StateSync" then
					updateHUD((payload :: ProgressionConfig.ProgressionStatePayload).State)
				elseif payload.Type == "UpgradeOffer" then
					showUpgradeOffer(payload :: ProgressionConfig.UpgradeOfferPayload)
				elseif payload.Type == "UpgradeApplied" then
					local applied = payload :: ProgressionConfig.UpgradeAppliedPayload
					updateHUD(applied.State)
					hideUpgradeModal()
					showToast(`强化生效：{applied.UpgradeName}（{applied.EffectText}）`)
				elseif payload.Type == "UpgradeCancelled" then
					hideUpgradeModal()
				end
			end)
		end
	end)

	print("[ProgressionUIController] Initialized (XP HUD + 3-choice fantasy upgrade UI)")
end

return ProgressionUIController

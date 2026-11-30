--!strict
--[[
	RunHUDController.luau
	Client-only presentation controller for ArenaGear Stage 6 Run HUD & Settlement UI.

	Features:
	- Top Run HUD (DisplayOrder = 8): current wave, countdown timer, remaining enemies (PC + Mobile responsive).
	- Boss Health Bar: displayed only while Final Boss is active.
	- Animated Wave / Elite / Boss spawn alert banner.
	- Run Settlement Modal (DisplayOrder = 25): Victory/Defeat title, survival time, wave, level,
	  total kills, elite kills, Boss defeated status, run score, and "再来一局" restart button.
	- Strictly presentation-only: sends only validated "RestartRun" intent via RunAction remote.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")

local SharedFolder = ReplicatedStorage:WaitForChild("Shared")
local RunSharedFolder = SharedFolder:WaitForChild("Run")
local RunConfig = require(RunSharedFolder:WaitForChild("RunConfig") :: ModuleScript)

local RunHUDController = {}

local isInitialized = false
local localPlayer = Players.LocalPlayer
local runActionRemote: RemoteEvent? = nil

-- HUD elements
local hudGui: ScreenGui? = nil
local runBarFrame: Frame? = nil
local waveValueLabel: TextLabel? = nil
local timerValueLabel: TextLabel? = nil
local enemyValueLabel: TextLabel? = nil

local bossBarFrame: Frame? = nil
local bossNameLabel: TextLabel? = nil
local bossHpTextLabel: TextLabel? = nil
local bossHpFill: Frame? = nil

local alertFrame: Frame? = nil
local alertStroke: UIStroke? = nil
local alertTitleLabel: TextLabel? = nil
local alertSubtitleLabel: TextLabel? = nil
local alertToken = 0

-- Settlement elements
local resultGui: ScreenGui? = nil
local resultBackdrop: Frame? = nil
local resultCard: Frame? = nil
local resultCardStroke: UIStroke? = nil
local resultTitleLabel: TextLabel? = nil
local resultReasonLabel: TextLabel? = nil

-- Stage 7.2 Gems Reward Panel elements
local gemsPanelFrame: Frame? = nil
local gemsPanelStroke: UIStroke? = nil
local gemsEarnedLabel: TextLabel? = nil
local gemsBalanceLabel: TextLabel? = nil
local gemsCapTagLabel: TextLabel? = nil
local breakdownBaseLabel: TextLabel? = nil
local breakdownKillsLabel: TextLabel? = nil
local breakdownWaveLabel: TextLabel? = nil
local breakdownSurvivalLabel: TextLabel? = nil
local breakdownVictoryLabel: TextLabel? = nil
local rewardStatusBadge: Frame? = nil
local rewardStatusStroke: UIStroke? = nil
local rewardStatusLabel: TextLabel? = nil

local statSurvivalLabel: TextLabel? = nil
local statWaveLabel: TextLabel? = nil
local statLevelLabel: TextLabel? = nil
local statKillsLabel: TextLabel? = nil
local statElitesLabel: TextLabel? = nil
local statBossLabel: TextLabel? = nil
local statScoreLabel: TextLabel? = nil
local statCoinsLabel: TextLabel? = nil
local restartButton: TextButton? = nil

local activeSettlementRunGuid = ""
local restartDebounce = false
local viewportConn: RBXScriptConnection? = nil

local function formatMMSS(seconds: number): string
	local clamped = math.max(0, math.floor(seconds + 0.5))
	local mins = math.floor(clamped / 60)
	local secs = clamped % 60
	return string.format("%02d:%02d", mins, secs)
end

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

local function applyResponsiveLayout()
	local camera = workspace.CurrentCamera
	local viewportW = if camera then camera.ViewportSize.X else 1280
	local isNarrow = viewportW <= 860

	if runBarFrame then
		if isNarrow then
			runBarFrame.AnchorPoint = Vector2.new(0.5, 0)
			runBarFrame.Position = UDim2.new(0.5, 0, 0, 62)
			runBarFrame.Size = UDim2.new(0, 290, 0, 34)
		else
			runBarFrame.AnchorPoint = Vector2.new(0, 0)
			runBarFrame.Position = UDim2.new(0, 14, 0, 14)
			runBarFrame.Size = UDim2.new(0, 308, 0, 44)
		end
	end

	if bossBarFrame then
		if isNarrow then
			bossBarFrame.Position = UDim2.new(0.5, 0, 0, 102)
			bossBarFrame.Size = UDim2.new(0.86, 0, 0, 40)
		else
			bossBarFrame.Position = UDim2.new(0.5, 0, 0, 74)
			bossBarFrame.Size = UDim2.new(0, 440, 0, 44)
		end
	end

	if alertFrame then
		if isNarrow then
			alertFrame.Position = UDim2.new(0.5, 0, 0, 148)
			alertFrame.Size = UDim2.new(0.84, 0, 0, 52)
		else
			alertFrame.Position = UDim2.new(0.5, 0, 0, 126)
			alertFrame.Size = UDim2.new(0, 420, 0, 58)
		end
	end

	if resultCard then
		local viewportH = if camera then camera.ViewportSize.Y else 720
		if isNarrow then
			resultCard.Size = UDim2.new(0.92, 0, 0, math.min(540, math.floor(viewportH * 0.88)))
		else
			resultCard.Size = UDim2.new(0, 520, 0, math.min(576, math.floor(viewportH * 0.90)))
		end
	end
end

local function createStatCell(parent: Instance, title: string, accentColor: Color3): TextLabel
	local cell = Instance.new("Frame")
	cell.BackgroundColor3 = Color3.fromRGB(30, 35, 52)
	cell.BorderSizePixel = 0
	cell.Parent = parent
	addCorner(cell, 10)
	addStroke(cell, Color3.fromRGB(64, 76, 108), 1.2, 0.35)

	local labelTitle = Instance.new("TextLabel")
	labelTitle.Name = "Title"
	labelTitle.BackgroundTransparency = 1
	labelTitle.Position = UDim2.new(0, 10, 0, 6)
	labelTitle.Size = UDim2.new(1, -20, 0, 16)
	labelTitle.Font = Enum.Font.GothamMedium
	labelTitle.Text = title
	labelTitle.TextColor3 = Color3.fromRGB(168, 182, 214)
	labelTitle.TextSize = 12
	labelTitle.TextXAlignment = Enum.TextXAlignment.Left
	labelTitle.Parent = cell

	local labelValue = Instance.new("TextLabel")
	labelValue.Name = "Value"
	labelValue.BackgroundTransparency = 1
	labelValue.Position = UDim2.new(0, 10, 0, 22)
	labelValue.Size = UDim2.new(1, -20, 0, 24)
	labelValue.Font = Enum.Font.GothamBlack
	labelValue.Text = "-"
	labelValue.TextColor3 = accentColor
	labelValue.TextSize = 18
	labelValue.TextXAlignment = Enum.TextXAlignment.Left
	labelValue.Parent = cell

	return labelValue
end

local function buildUI(playerGui: PlayerGui)
	-- 1. Main Run HUD (DisplayOrder = 8)
	local existingHud = playerGui:FindFirstChild("ArenaGear_RunHUD")
	if existingHud then
		existingHud:Destroy()
	end

	local screenHud = Instance.new("ScreenGui")
	screenHud.Name = "ArenaGear_RunHUD"
	screenHud.ResetOnSpawn = false
	screenHud.IgnoreGuiInset = false
	screenHud.DisplayOrder = 8
	screenHud.Enabled = false
	screenHud.Parent = playerGui
	hudGui = screenHud

	-- Top Run status bar (Wave | Timer | Enemies)
	local bar = Instance.new("Frame")
	bar.Name = "RunStatusBar"
	bar.BackgroundColor3 = Color3.fromRGB(22, 26, 40)
	bar.BackgroundTransparency = 0.12
	bar.BorderSizePixel = 0
	bar.Parent = screenHud
	addCorner(bar, 12)
	addStroke(bar, Color3.fromRGB(92, 130, 200), 1.6, 0.25)
	runBarFrame = bar

	local barLayout = Instance.new("UIListLayout")
	barLayout.FillDirection = Enum.FillDirection.Horizontal
	barLayout.HorizontalAlignment = Enum.HorizontalAlignment.Center
	barLayout.VerticalAlignment = Enum.VerticalAlignment.Center
	barLayout.Padding = UDim.new(0, 8)
	barLayout.Parent = bar

	local function makePill(widthScale: number, text: string, color: Color3): TextLabel
		local lbl = Instance.new("TextLabel")
		lbl.BackgroundTransparency = 1
		lbl.Size = UDim2.new(widthScale, -6, 1, 0)
		lbl.Font = Enum.Font.GothamBold
		lbl.Text = text
		lbl.TextColor3 = color
		lbl.TextSize = 14
		lbl.TextScaled = false
		lbl.Parent = bar
		return lbl
	end

	waveValueLabel = makePill(0.36, "第 1 / 10 波", Color3.fromRGB(255, 224, 118))
	timerValueLabel = makePill(0.30, "10:00", Color3.fromRGB(130, 232, 255))
	enemyValueLabel = makePill(0.32, "怪物: 0", Color3.fromRGB(255, 134, 134))

	-- Boss Health Bar (hidden until Boss spawns)
	local bossFrame = Instance.new("Frame")
	bossFrame.Name = "BossHealthBar"
	bossFrame.AnchorPoint = Vector2.new(0.5, 0)
	bossFrame.BackgroundColor3 = Color3.fromRGB(32, 16, 22)
	bossFrame.BackgroundTransparency = 0.08
	bossFrame.BorderSizePixel = 0
	bossFrame.Visible = false
	bossFrame.Parent = screenHud
	addCorner(bossFrame, 10)
	addStroke(bossFrame, Color3.fromRGB(255, 192, 66), 2, 0.1)
	bossBarFrame = bossFrame

	local bName = Instance.new("TextLabel")
	bName.Name = "BossName"
	bName.BackgroundTransparency = 1
	bName.Position = UDim2.new(0, 12, 0, 3)
	bName.Size = UDim2.new(0.6, -12, 0, 18)
	bName.Font = Enum.Font.GothamBlack
	bName.Text = "BOSS · 竞技场霸主"
	bName.TextColor3 = Color3.fromRGB(255, 214, 102)
	bName.TextSize = 13
	bName.TextXAlignment = Enum.TextXAlignment.Left
	bName.Parent = bossFrame
	bossNameLabel = bName

	local bHpText = Instance.new("TextLabel")
	bHpText.Name = "BossHpText"
	bHpText.BackgroundTransparency = 1
	bHpText.Position = UDim2.new(0.6, 0, 0, 3)
	bHpText.Size = UDim2.new(0.4, -12, 0, 18)
	bHpText.Font = Enum.Font.GothamBold
	bHpText.Text = "1200 / 1200"
	bHpText.TextColor3 = Color3.fromRGB(255, 236, 236)
	bHpText.TextSize = 12
	bHpText.TextXAlignment = Enum.TextXAlignment.Right
	bHpText.Parent = bossFrame
	bossHpTextLabel = bHpText

	local track = Instance.new("Frame")
	track.Name = "Track"
	track.Position = UDim2.new(0, 10, 1, -16)
	track.Size = UDim2.new(1, -20, 0, 10)
	track.BackgroundColor3 = Color3.fromRGB(56, 24, 30)
	track.BorderSizePixel = 0
	track.Parent = bossFrame
	addCorner(track, 5)

	local fill = Instance.new("Frame")
	fill.Name = "Fill"
	fill.Size = UDim2.new(1, 0, 1, 0)
	fill.BackgroundColor3 = Color3.fromRGB(230, 52, 68)
	fill.BorderSizePixel = 0
	fill.Parent = track
	addCorner(fill, 5)
	bossHpFill = fill

	-- Animated Alert Banner (Wave / Elite / Boss)
	local banner = Instance.new("Frame")
	banner.Name = "AlertBanner"
	banner.AnchorPoint = Vector2.new(0.5, 0)
	banner.BackgroundColor3 = Color3.fromRGB(24, 28, 44)
	banner.BackgroundTransparency = 0.08
	banner.BorderSizePixel = 0
	banner.Visible = false
	banner.Parent = screenHud
	addCorner(banner, 12)
	alertStroke = addStroke(banner, Color3.fromRGB(255, 210, 88), 2, 0.1)
	alertFrame = banner

	local aTitle = Instance.new("TextLabel")
	aTitle.Name = "Title"
	aTitle.BackgroundTransparency = 1
	aTitle.Position = UDim2.new(0, 12, 0, 6)
	aTitle.Size = UDim2.new(1, -24, 0, 24)
	aTitle.Font = Enum.Font.GothamBlack
	aTitle.Text = ""
	aTitle.TextColor3 = Color3.fromRGB(255, 230, 126)
	aTitle.TextSize = 18
	aTitle.Parent = banner
	alertTitleLabel = aTitle

	local aSub = Instance.new("TextLabel")
	aSub.Name = "Subtitle"
	aSub.BackgroundTransparency = 1
	aSub.Position = UDim2.new(0, 12, 0, 30)
	aSub.Size = UDim2.new(1, -24, 0, 18)
	aSub.Font = Enum.Font.GothamMedium
	aSub.Text = ""
	aSub.TextColor3 = Color3.fromRGB(220, 228, 244)
	aSub.TextSize = 13
	aSub.Parent = banner
	alertSubtitleLabel = aSub

	-- 2. Run Settlement Modal (DisplayOrder = 25, above Shop & Progression modals)
	local existingResult = playerGui:FindFirstChild("ArenaGear_RunResultUI")
	if existingResult then
		existingResult:Destroy()
	end

	local screenResult = Instance.new("ScreenGui")
	screenResult.Name = "ArenaGear_RunResultUI"
	screenResult.ResetOnSpawn = false
	screenResult.IgnoreGuiInset = true
	screenResult.DisplayOrder = 25
	screenResult.Enabled = false
	screenResult.Parent = playerGui
	resultGui = screenResult

	local backdrop = Instance.new("Frame")
	backdrop.Name = "Backdrop"
	backdrop.Size = UDim2.fromScale(1, 1)
	backdrop.BackgroundColor3 = Color3.fromRGB(8, 10, 18)
	backdrop.BackgroundTransparency = 0.38
	backdrop.BorderSizePixel = 0
	backdrop.Parent = screenResult
	resultBackdrop = backdrop

	local card = Instance.new("Frame")
	card.Name = "SettlementCard"
	card.AnchorPoint = Vector2.new(0.5, 0.5)
	card.Position = UDim2.fromScale(0.5, 0.5)
	card.BackgroundColor3 = Color3.fromRGB(20, 24, 38)
	card.BorderSizePixel = 0
	card.Parent = backdrop
	addCorner(card, 16)
	resultCardStroke = addStroke(card, Color3.fromRGB(255, 208, 76), 2.5, 0)
	resultCard = card

	local rTitle = Instance.new("TextLabel")
	rTitle.Name = "ResultTitle"
	rTitle.BackgroundTransparency = 1
	rTitle.Position = UDim2.new(0, 20, 0, 18)
	rTitle.Size = UDim2.new(1, -40, 0, 38)
	rTitle.Font = Enum.Font.GothamBlack
	rTitle.Text = "本局结算"
	rTitle.TextColor3 = Color3.fromRGB(255, 224, 96)
	rTitle.TextSize = 30
	rTitle.Parent = card
	resultTitleLabel = rTitle

	local rReason = Instance.new("TextLabel")
	rReason.Name = "ResultReason"
	rReason.BackgroundTransparency = 1
	rReason.Position = UDim2.new(0, 20, 0, 56)
	rReason.Size = UDim2.new(1, -40, 0, 20)
	rReason.Font = Enum.Font.GothamMedium
	rReason.Text = ""
	rReason.TextColor3 = Color3.fromRGB(190, 202, 228)
	rReason.TextSize = 14
	rReason.Parent = card
	resultReasonLabel = rReason

	local contentScroll = Instance.new("ScrollingFrame")
	contentScroll.Name = "ContentScroll"
	contentScroll.BackgroundTransparency = 1
	contentScroll.BorderSizePixel = 0
	contentScroll.Position = UDim2.new(0, 18, 0, 82)
	contentScroll.Size = UDim2.new(1, -36, 1, -162)
	contentScroll.ScrollBarThickness = 4
	contentScroll.ScrollBarImageColor3 = Color3.fromRGB(110, 130, 178)
	contentScroll.CanvasSize = UDim2.new(0, 0, 0, 412)
	contentScroll.AutomaticCanvasSize = Enum.AutomaticSize.Y
	contentScroll.Parent = card

	local contentLayout = Instance.new("UIListLayout")
	contentLayout.FillDirection = Enum.FillDirection.Vertical
	contentLayout.SortOrder = Enum.SortOrder.LayoutOrder
	contentLayout.Padding = UDim.new(0, 10)
	contentLayout.Parent = contentScroll

	-- Stage 7.2 Permanent Gems Reward Highlight Panel
	local gPanel = Instance.new("Frame")
	gPanel.Name = "GemsRewardPanel"
	gPanel.LayoutOrder = 1
	gPanel.Size = UDim2.new(1, 0, 0, 176)
	gPanel.BackgroundColor3 = Color3.fromRGB(28, 24, 48)
	gPanel.BorderSizePixel = 0
	gPanel.Parent = contentScroll
	addCorner(gPanel, 12)
	gemsPanelStroke = addStroke(gPanel, Color3.fromRGB(168, 124, 255), 1.8, 0.15)
	gemsPanelFrame = gPanel

	local gHeader = Instance.new("TextLabel")
	gHeader.Name = "GemsHeader"
	gHeader.BackgroundTransparency = 1
	gHeader.Position = UDim2.new(0, 12, 0, 8)
	gHeader.Size = UDim2.new(0.55, -12, 0, 16)
	gHeader.Font = Enum.Font.GothamBold
	gHeader.Text = "本局永久宝石奖励 (GEMS)"
	gHeader.TextColor3 = Color3.fromRGB(196, 176, 255)
	gHeader.TextSize = 12
	gHeader.TextXAlignment = Enum.TextXAlignment.Left
	gHeader.Parent = gPanel

	local gBal = Instance.new("TextLabel")
	gBal.Name = "GemsBalance"
	gBal.BackgroundTransparency = 1
	gBal.Position = UDim2.new(0.55, 0, 0, 8)
	gBal.Size = UDim2.new(0.45, -12, 0, 16)
	gBal.Font = Enum.Font.GothamBold
	gBal.Text = "永久余额: 0"
	gBal.TextColor3 = Color3.fromRGB(154, 232, 255)
	gBal.TextSize = 12
	gBal.TextXAlignment = Enum.TextXAlignment.Right
	gBal.Parent = gPanel
	gemsBalanceLabel = gBal

	local gEarned = Instance.new("TextLabel")
	gEarned.Name = "GemsEarned"
	gEarned.BackgroundTransparency = 1
	gEarned.Position = UDim2.new(0, 12, 0, 26)
	gEarned.Size = UDim2.new(0.65, -12, 0, 34)
	gEarned.Font = Enum.Font.GothamBlack
	gEarned.Text = "+0 宝石"
	gEarned.TextColor3 = Color3.fromRGB(255, 224, 112)
	gEarned.TextSize = 28
	gEarned.TextXAlignment = Enum.TextXAlignment.Left
	gEarned.Parent = gPanel
	gemsEarnedLabel = gEarned

	local gCapTag = Instance.new("TextLabel")
	gCapTag.Name = "CapTag"
	gCapTag.BackgroundTransparency = 1
	gCapTag.Position = UDim2.new(0.65, 0, 0, 34)
	gCapTag.Size = UDim2.new(0.35, -12, 0, 20)
	gCapTag.Font = Enum.Font.GothamBold
	gCapTag.Text = ""
	gCapTag.TextColor3 = Color3.fromRGB(255, 190, 102)
	gCapTag.TextSize = 11
	gCapTag.TextXAlignment = Enum.TextXAlignment.Right
	gCapTag.Parent = gPanel
	gemsCapTagLabel = gCapTag

	-- 5-item breakdown grid (Base, Kills, WaveProgress, Survival, Victory)
	local breakdownBox = Instance.new("Frame")
	breakdownBox.Name = "BreakdownGrid"
	breakdownBox.BackgroundTransparency = 1
	breakdownBox.Position = UDim2.new(0, 12, 0, 66)
	breakdownBox.Size = UDim2.new(1, -24, 0, 68)
	breakdownBox.Parent = gPanel

	local bGrid = Instance.new("UIGridLayout")
	bGrid.CellPadding = UDim2.new(0, 6, 0, 6)
	bGrid.CellSize = UDim2.new(0.333, -4, 0, 30)
	bGrid.SortOrder = Enum.SortOrder.LayoutOrder
	bGrid.Parent = breakdownBox

	local function makeBreakdownChip(order: number, prefix: string, color: Color3): TextLabel
		local chip = Instance.new("Frame")
		chip.LayoutOrder = order
		chip.BackgroundColor3 = Color3.fromRGB(38, 34, 62)
		chip.BorderSizePixel = 0
		chip.Parent = breakdownBox
		addCorner(chip, 7)

		local lbl = Instance.new("TextLabel")
		lbl.BackgroundTransparency = 1
		lbl.Position = UDim2.new(0, 6, 0, 0)
		lbl.Size = UDim2.new(1, -12, 1, 0)
		lbl.Font = Enum.Font.GothamBold
		lbl.Text = `{prefix}: +0`
		lbl.TextColor3 = color
		lbl.TextSize = 11
		lbl.TextXAlignment = Enum.TextXAlignment.Left
		lbl.TextTruncate = Enum.TextTruncate.AtEnd
		lbl.Parent = chip
		return lbl
	end

	breakdownBaseLabel = makeBreakdownChip(1, "基础", Color3.fromRGB(214, 224, 255))
	breakdownKillsLabel = makeBreakdownChip(2, "击杀", Color3.fromRGB(255, 174, 140))
	breakdownWaveLabel = makeBreakdownChip(3, "波次", Color3.fromRGB(255, 224, 126))
	breakdownSurvivalLabel = makeBreakdownChip(4, "存活", Color3.fromRGB(134, 232, 255))
	breakdownVictoryLabel = makeBreakdownChip(5, "胜利", Color3.fromRGB(142, 246, 174))

	-- Live Save Status Banner inside Gems Panel
	local statusBadge = Instance.new("Frame")
	statusBadge.Name = "RewardStatusBadge"
	statusBadge.Position = UDim2.new(0, 12, 1, -34)
	statusBadge.Size = UDim2.new(1, -24, 0, 26)
	statusBadge.BackgroundColor3 = Color3.fromRGB(36, 44, 68)
	statusBadge.BorderSizePixel = 0
	statusBadge.Parent = gPanel
	addCorner(statusBadge, 8)
	rewardStatusStroke = addStroke(statusBadge, Color3.fromRGB(110, 168, 255), 1.2, 0.25)
	rewardStatusBadge = statusBadge

	local statusLbl = Instance.new("TextLabel")
	statusLbl.Name = "StatusText"
	statusLbl.BackgroundTransparency = 1
	statusLbl.Position = UDim2.new(0, 8, 0, 0)
	statusLbl.Size = UDim2.new(1, -16, 1, 0)
	statusLbl.Font = Enum.Font.GothamBold
	statusLbl.Text = "正在保存至永久档案..."
	statusLbl.TextColor3 = Color3.fromRGB(168, 218, 255)
	statusLbl.TextSize = 12
	statusLbl.TextXAlignment = Enum.TextXAlignment.Center
	statusLbl.Parent = statusBadge
	rewardStatusLabel = statusLbl

	-- Compact Run Stats Grid (4x2)
	local gridContainer = Instance.new("Frame")
	gridContainer.Name = "StatsGrid"
	gridContainer.LayoutOrder = 2
	gridContainer.BackgroundTransparency = 1
	gridContainer.Size = UDim2.new(1, 0, 0, 218)
	gridContainer.Parent = contentScroll

	local grid = Instance.new("UIGridLayout")
	grid.CellPadding = UDim2.new(0, 10, 0, 8)
	grid.CellSize = UDim2.new(0.5, -5, 0, 48)
	grid.SortOrder = Enum.SortOrder.LayoutOrder
	grid.Parent = gridContainer

	statSurvivalLabel = createStatCell(gridContainer, "生存时间", Color3.fromRGB(130, 232, 255))
	statWaveLabel = createStatCell(gridContainer, "到达波次", Color3.fromRGB(255, 220, 110))
	statLevelLabel = createStatCell(gridContainer, "最终等级", Color3.fromRGB(138, 242, 168))
	statKillsLabel = createStatCell(gridContainer, "总击杀数", Color3.fromRGB(255, 162, 128))
	statElitesLabel = createStatCell(gridContainer, "精英击杀", Color3.fromRGB(204, 146, 255))
	statBossLabel = createStatCell(gridContainer, "最终 Boss", Color3.fromRGB(255, 210, 88))
	statScoreLabel = createStatCell(gridContainer, "本局评分", Color3.fromRGB(255, 236, 150))
	statCoinsLabel = createStatCell(gridContainer, "局内金币（每局重置）", Color3.fromRGB(255, 206, 76))

	local btn = Instance.new("TextButton")
	btn.Name = "RestartButton"
	btn.AnchorPoint = Vector2.new(0.5, 1)
	btn.Position = UDim2.new(0.5, 0, 1, -18)
	btn.Size = UDim2.new(0, 220, 0, 48)
	btn.BackgroundColor3 = Color3.fromRGB(52, 182, 118)
	btn.BorderSizePixel = 0
	btn.AutoButtonColor = true
	btn.Font = Enum.Font.GothamBlack
	btn.Text = "返回大厅"
	btn.TextColor3 = Color3.fromRGB(255, 255, 255)
	btn.TextSize = 20
	btn.Parent = card
	addCorner(btn, 12)
	addStroke(btn, Color3.fromRGB(168, 255, 206), 1.8, 0.2)
	restartButton = btn

	btn.Activated:Connect(function()
		if restartDebounce or not runActionRemote then
			return
		end
		restartDebounce = true
		btn.Text = "正在返回大厅..."
		btn.BackgroundColor3 = Color3.fromRGB(84, 114, 102)
		runActionRemote:FireServer("ReturnToLobby")

		-- Safety fallback in case server rejects due to cooldown or reward commit delay
		task.delay(4.0, function()
			if restartDebounce and resultGui and resultGui.Enabled then
				restartDebounce = false
				btn.Text = "返回大厅"
				btn.BackgroundColor3 = Color3.fromRGB(52, 182, 118)
			end
		end)
	end)

	applyResponsiveLayout()
end

local function showAlert(payload: RunConfig.RunAlertPayload)
	if not alertFrame or not alertTitleLabel or not alertSubtitleLabel or not alertStroke then
		return
	end

	alertToken += 1
	local myToken = alertToken

	local accent = Color3.fromRGB(255, 212, 92)
	local bg = Color3.fromRGB(24, 30, 48)
	local duration = 2.6

	if payload.AlertType == "EliteSpawn" then
		accent = Color3.fromRGB(204, 116, 255)
		bg = Color3.fromRGB(36, 20, 52)
		duration = 3.2
	elseif payload.AlertType == "BossSpawn" then
		accent = Color3.fromRGB(255, 86, 86)
		bg = Color3.fromRGB(52, 16, 22)
		duration = 4.0
	end

	alertFrame.BackgroundColor3 = bg
	alertStroke.Color = accent
	alertTitleLabel.TextColor3 = accent
	alertTitleLabel.Text = payload.Title
	alertSubtitleLabel.Text = payload.Subtitle
	alertFrame.BackgroundTransparency = 0.08
	alertFrame.Visible = true

	task.delay(duration, function()
		if myToken ~= alertToken or not alertFrame then
			return
		end
		local tween = TweenService:Create(
			alertFrame,
			TweenInfo.new(0.35, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
			{ BackgroundTransparency = 1 }
		)
		tween:Play()
		task.delay(0.36, function()
			if myToken == alertToken and alertFrame then
				alertFrame.Visible = false
			end
		end)
	end)
end

local function handleRunSync(payload: RunConfig.RunHudSyncPayload)
	if waveValueLabel then
		local displayWave = math.max(1, payload.CurrentWave)
		waveValueLabel.Text = `第 {displayWave} / {payload.TotalWaves} 波`
	end
	if timerValueLabel then
		timerValueLabel.Text = formatMMSS(payload.RemainingSeconds)
	end
	if enemyValueLabel then
		enemyValueLabel.Text = `怪物: {payload.AliveEnemyCount}`
	end

	-- Update Boss HP bar
	if bossBarFrame and bossNameLabel and bossHpTextLabel and bossHpFill then
		if payload.BossActive and payload.BossHealth and payload.BossMaxHealth and payload.BossMaxHealth > 0 then
			local ratio = math.clamp(payload.BossHealth / payload.BossMaxHealth, 0, 1)
			bossBarFrame.Visible = true
			bossNameLabel.Text = `BOSS · {payload.BossName or "竞技场霸主"}`
			bossHpTextLabel.Text = `{math.ceil(payload.BossHealth)} / {math.ceil(payload.BossMaxHealth)}`
			TweenService:Create(
				bossHpFill,
				TweenInfo.new(0.18, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
				{ Size = UDim2.new(ratio, 0, 1, 0) }
			):Play()
		else
			bossBarFrame.Visible = false
		end
	end

	-- Automatically close Settlement modal when a new Active Run begins
	if payload.RunStatus == "Active" and resultGui and resultGui.Enabled then
		resultGui.Enabled = false
		activeSettlementRunGuid = ""
		restartDebounce = false
		if restartButton then
			restartButton.Text = "返回大厅"
			restartButton.BackgroundColor3 = Color3.fromRGB(52, 182, 118)
		end
	end
end

local function applyRewardStatusVisual(status: RunConfig.RewardSaveStatus, gemsBalance: number)
	if gemsBalanceLabel then
		if status == "ReadOnly" then
			gemsBalanceLabel.Text = `永久余额: {gemsBalance}（只读）`
		elseif status == "Pending" then
			gemsBalanceLabel.Text = `永久余额: {gemsBalance}（同步中...）`
		else
			gemsBalanceLabel.Text = `永久余额: {gemsBalance} 宝石`
		end
	end

	if not rewardStatusBadge or not rewardStatusStroke or not rewardStatusLabel then
		return
	end

	if status == "Saved" then
		rewardStatusBadge.BackgroundColor3 = Color3.fromRGB(22, 54, 40)
		rewardStatusStroke.Color = Color3.fromRGB(76, 224, 144)
		rewardStatusLabel.TextColor3 = Color3.fromRGB(144, 252, 188)
		rewardStatusLabel.Text = "✓ 已成功写入永久档案"
	elseif status == "Pending" then
		rewardStatusBadge.BackgroundColor3 = Color3.fromRGB(28, 42, 68)
		rewardStatusStroke.Color = Color3.fromRGB(108, 182, 255)
		rewardStatusLabel.TextColor3 = Color3.fromRGB(178, 224, 255)
		rewardStatusLabel.Text = "⏳ 永久宝石保存中，请稍候..."
	elseif status == "Failed" then
		rewardStatusBadge.BackgroundColor3 = Color3.fromRGB(64, 24, 30)
		rewardStatusStroke.Color = Color3.fromRGB(246, 86, 98)
		rewardStatusLabel.TextColor3 = Color3.fromRGB(255, 168, 174)
		rewardStatusLabel.Text = "✕ 保存失败（暂未确认入账，系统将自动重试）"
	else
		-- ReadOnly fallback
		rewardStatusBadge.BackgroundColor3 = Color3.fromRGB(54, 42, 26)
		rewardStatusStroke.Color = Color3.fromRGB(238, 174, 78)
		rewardStatusLabel.TextColor3 = Color3.fromRGB(255, 218, 152)
		rewardStatusLabel.Text = "⚠ 只读降级档案（未连接存档服务，未写入永久档案）"
	end
end

local function handleRunRewardStatus(payload: RunConfig.RunRewardStatusPayload)
	if activeSettlementRunGuid == "" or payload.RunGuid ~= activeSettlementRunGuid then
		return
	end
	applyRewardStatusVisual(payload.RewardStatus, payload.GemsBalance)
end

local function handleRunResult(payload: RunConfig.RunResultPayload)
	if not resultGui then
		return
	end

	local dto = payload.Settlement
	local isVictory = dto.Result == "Victory"
	activeSettlementRunGuid = dto.RunGuid

	if resultTitleLabel then
		resultTitleLabel.Text = if isVictory then "胜利！VICTORY" else "失败！DEFEAT"
		resultTitleLabel.TextColor3 = if isVictory
			then Color3.fromRGB(255, 224, 96)
			else Color3.fromRGB(255, 96, 108)
	end

	if resultCardStroke then
		resultCardStroke.Color = if isVictory
			then Color3.fromRGB(255, 208, 76)
			else Color3.fromRGB(235, 74, 88)
	end

	if gemsPanelFrame and gemsPanelStroke then
		if isVictory then
			gemsPanelFrame.BackgroundColor3 = Color3.fromRGB(36, 28, 52)
			gemsPanelStroke.Color = Color3.fromRGB(255, 206, 86)
		else
			gemsPanelFrame.BackgroundColor3 = Color3.fromRGB(28, 26, 46)
			gemsPanelStroke.Color = Color3.fromRGB(152, 128, 236)
		end
	end

	if resultReasonLabel then
		resultReasonLabel.Text = dto.Reason
	end

	-- Populate Stage 7.2 Gems Reward Panel
	local bd = dto.RewardBreakdown
	if gemsEarnedLabel then
		gemsEarnedLabel.Text = `+{dto.GemsEarned} 宝石`
		gemsEarnedLabel.TextColor3 = if isVictory
			then Color3.fromRGB(255, 226, 104)
			else Color3.fromRGB(186, 174, 255)
	end
	if gemsCapTagLabel then
		gemsCapTagLabel.Text = if bd and bd.WasCapped then "已达本局宝石上限" else ""
	end
	if bd then
		if breakdownBaseLabel then
			breakdownBaseLabel.Text = `基础: +{bd.Base}`
		end
		if breakdownKillsLabel then
			breakdownKillsLabel.Text = `击杀: +{bd.Kills}`
		end
		if breakdownWaveLabel then
			breakdownWaveLabel.Text = `波次: +{bd.WaveProgress}`
		end
		if breakdownSurvivalLabel then
			breakdownSurvivalLabel.Text = `存活: +{bd.Survival}`
		end
		if breakdownVictoryLabel then
			breakdownVictoryLabel.Text = `胜利: +{bd.Victory}`
		end
	end
	applyRewardStatusVisual(dto.RewardStatus, dto.GemsBalance)

	if statSurvivalLabel then
		statSurvivalLabel.Text = formatMMSS(dto.SurvivalTime)
	end
	if statWaveLabel then
		statWaveLabel.Text = `第 {dto.CurrentWave} / {dto.TotalWaves} 波`
	end
	if statLevelLabel then
		statLevelLabel.Text = `Lv.{dto.Level}`
	end
	if statKillsLabel then
		statKillsLabel.Text = tostring(dto.KillCount)
	end
	if statElitesLabel then
		statElitesLabel.Text = tostring(dto.EliteKillCount)
	end
	if statBossLabel then
		statBossLabel.Text = if dto.BossDefeated then "已击败" else "未击败"
		statBossLabel.TextColor3 = if dto.BossDefeated
			then Color3.fromRGB(118, 245, 162)
			else Color3.fromRGB(255, 134, 134)
	end
	if statScoreLabel then
		statScoreLabel.Text = `{dto.Rewards.Score} 分`
	end
	if statCoinsLabel then
		statCoinsLabel.Text = `{dto.Rewards.RunCoinsEarned} G`
	end

	restartDebounce = false
	if restartButton then
		restartButton.Text = "返回大厅"
		restartButton.BackgroundColor3 = Color3.fromRGB(52, 182, 118)
	end

	if bossBarFrame then
		bossBarFrame.Visible = false
	end

	resultGui.Enabled = true
end

local function handleLobbySync(payload: any)
	local gameState = payload.GameState
	if typeof(gameState) ~= "string" then
		return
	end

	local showCombatHud = (gameState == "ActiveRun" or gameState == "Settling")
	if hudGui then
		hudGui.Enabled = showCombatHud
	end

	if gameState == "Lobby" or gameState == "LoadingProfile" or gameState == "ActiveRun" then
		if resultGui and resultGui.Enabled then
			resultGui.Enabled = false
		end
		activeSettlementRunGuid = ""
		restartDebounce = false
		if restartButton then
			restartButton.Text = "返回大厅"
			restartButton.BackgroundColor3 = Color3.fromRGB(52, 182, 118)
		end
		if bossBarFrame then
			bossBarFrame.Visible = false
		end
	end
end

local function onProgressionEvent(payload: any)
	if typeof(payload) ~= "table" then
		return
	end

	if payload.Type == "LobbySync" then
		handleLobbySync(payload)
	elseif payload.Type == "RunSync" then
		handleRunSync(payload :: RunConfig.RunHudSyncPayload)
	elseif payload.Type == "RunAlert" then
		showAlert(payload :: RunConfig.RunAlertPayload)
	elseif payload.Type == "RunResult" then
		handleRunResult(payload :: RunConfig.RunResultPayload)
	elseif payload.Type == "RunRewardStatus" then
		handleRunRewardStatus(payload :: RunConfig.RunRewardStatusPayload)
	end
end

function RunHUDController.Init()
	if isInitialized then
		return
	end
	isInitialized = true

	local playerGui = localPlayer:WaitForChild("PlayerGui") :: PlayerGui
	buildUI(playerGui)

	local camera = workspace.CurrentCamera
	if camera then
		viewportConn = camera:GetPropertyChangedSignal("ViewportSize"):Connect(applyResponsiveLayout)
	end

	task.spawn(function()
		local remotesFolder = ReplicatedStorage:WaitForChild(RunConfig.Remotes.FolderName)
		local runEventsRemote = remotesFolder:WaitForChild(RunConfig.Remotes.RunEventsRemoteName) :: RemoteEvent
		runEventsRemote.OnClientEvent:Connect(onProgressionEvent)

		runActionRemote = remotesFolder:WaitForChild(RunConfig.Remotes.RunActionRemoteName) :: RemoteEvent
	end)

	print("[RunHUDController] Initialized (Top Run HUD, Boss HP bar, Alerts, Settlement modal)")
end

return RunHUDController

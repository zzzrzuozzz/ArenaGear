--!strict
--[[
	LobbyUIController.luau
	Client-only presentation controller for ArenaGear Stage 7.6 Lobby & Permanent Progression Hub.

	Design Guarantees:
	- Strictly separated from Combat HUD: visible ONLY in LoadingProfile / Lobby / StartingRun / ReturningToLobby;
	  automatically hides when ActiveRun or Settling begins so Lobby UI and Combat HUD NEVER appear together.
	- Leaves the center viewport open so players see their character standing in the bright 100x100 Lobby Plaza
	  facing the glowing cyan-blue central magic portal.
	- Strictly presentation-only: NEVER writes permanent data or modifies stats; fires only validated
	  RunAction intents ("StartRunFromLobby", "RequestLobbySync") and opens existing Stage 7.3/7.4/7.5 modals
	  via shared PlayerGui attributes (zero circular dependencies, zero duplicate systems).
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local SharedFolder = ReplicatedStorage:WaitForChild("Shared")
local LobbySharedFolder = SharedFolder:WaitForChild("Lobby")
local LobbyConfig = require(LobbySharedFolder:WaitForChild("LobbyConfig") :: ModuleScript)
local RunSharedFolder = SharedFolder:WaitForChild("Run")
local RunConfig = require(RunSharedFolder:WaitForChild("RunConfig") :: ModuleScript)
local CharacterSharedFolder = SharedFolder:WaitForChild("Character")
local CharacterConfig = require(CharacterSharedFolder:WaitForChild("CharacterConfig") :: ModuleScript)
local WeaponSharedFolder = SharedFolder:WaitForChild("Weapon")
local WeaponUnlockConfig = require(WeaponSharedFolder:WaitForChild("WeaponUnlockConfig") :: ModuleScript)
local AchievementSharedFolder = SharedFolder:WaitForChild("Achievement")
local AchievementConfig = require(AchievementSharedFolder:WaitForChild("AchievementConfig") :: ModuleScript)
local DebugSharedFolder = SharedFolder:WaitForChild("Debug")
local StateLogger = require(DebugSharedFolder:WaitForChild("StateLogger") :: ModuleScript)

local LobbyUIController = {}

local ACTIVE_MODAL_ATTR = "ArenaGear_ActiveMetaModal"
local CODEX_TAB_ATTR = "ArenaGear_CodexRequestedTab"

local isInitialized = false
local localPlayer = Players.LocalPlayer
local playerGuiRef: PlayerGui? = nil
local runActionRemote: RemoteEvent? = nil

-- Cached authoritative server state
local currentGameState: LobbyConfig.PlayerGameState = "LoadingProfile"
local currentProfileLoadStatus: LobbyConfig.ProfileLoadUiStatus = "Loading"
local currentGems = 0
local profileWritable = false
local selectedCharacterId = CharacterConfig.DefaultCharacterId
local selectedWeaponId = WeaponUnlockConfig.DefaultWeaponId
local bestWave = 0
local bestScore = 0
local totalWins = 0
local totalKills = 0
local unlockedAchCount = 0
local totalAchCount = #AchievementConfig.List
local unclaimedAchCount = 0
local startDebounce = false
local retryDebounce = false

-- UI references
local lobbyGui: ScreenGui? = nil
local topBarFrame: Frame? = nil
local gemsValueLabel: TextLabel? = nil
local loadoutValueLabel: TextLabel? = nil
local recordValueLabel: TextLabel? = nil
local statusBannerFrame: Frame? = nil
local statusBannerStroke: UIStroke? = nil
local statusBannerLabel: TextLabel? = nil
local retryLoadButton: TextButton? = nil

local bottomContainer: Frame? = nil
local loadoutHintLabel: TextLabel? = nil
local startButton: TextButton? = nil
local startButtonStroke: UIStroke? = nil
local dockGrid: UIGridLayout? = nil
local dockFrame: Frame? = nil
local achBadgeLabel: TextLabel? = nil
local viewportConn: RBXScriptConnection? = nil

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

local function isLobbyVisibleState(state: LobbyConfig.PlayerGameState): boolean
	return state == "LoadingProfile"
		or state == "Lobby"
		or state == "StartingRun"
		or state == "ReturningToLobby"
end

local function openMetaModal(modalName: string, codexTab: string?)
	if not playerGuiRef then
		return
	end
	if modalName == "Codex" and codexTab then
		playerGuiRef:SetAttribute(CODEX_TAB_ATTR, codexTab)
	end
	-- Force toggle/re-trigger cleanly even if attribute already matched
	if playerGuiRef:GetAttribute(ACTIVE_MODAL_ATTR) == modalName then
		playerGuiRef:SetAttribute(ACTIVE_MODAL_ATTR, "")
		task.defer(function()
			if playerGuiRef then
				playerGuiRef:SetAttribute(ACTIVE_MODAL_ATTR, modalName)
			end
		end)
	else
		playerGuiRef:SetAttribute(ACTIVE_MODAL_ATTR, modalName)
	end
end

local function applyResponsiveLayout()
	local camera = workspace.CurrentCamera
	local viewportW = if camera then camera.ViewportSize.X else 1280
	local isNarrow = viewportW <= 860

	if topBarFrame then
		if isNarrow then
			topBarFrame.Size = UDim2.new(0.95, 0, 0, 56)
			topBarFrame.Position = UDim2.new(0.5, 0, 0, 10)
		else
			topBarFrame.Size = UDim2.new(0, 760, 0, 52)
			topBarFrame.Position = UDim2.new(0.5, 0, 0, 14)
		end
	end

	if bottomContainer then
		if isNarrow then
			bottomContainer.Size = UDim2.new(0.96, 0, 0, 178)
			bottomContainer.Position = UDim2.new(0.5, 0, 1, -10)
		else
			bottomContainer.Size = UDim2.new(0, 740, 0, 142)
			bottomContainer.Position = UDim2.new(0.5, 0, 1, -18)
		end
	end

	if dockFrame and dockGrid then
		if isNarrow then
			dockFrame.Size = UDim2.new(1, 0, 0, 86)
			dockGrid.CellSize = UDim2.new(0.333, -6, 0, 38)
		else
			dockFrame.Size = UDim2.new(1, 0, 0, 48)
			dockGrid.CellSize = UDim2.new(0.1666, -7, 0, 44)
		end
	end

	if startButton then
		if isNarrow then
			startButton.Size = UDim2.new(0, 240, 0, 46)
			startButton.TextSize = 17
		else
			startButton.Size = UDim2.new(0, 290, 0, 50)
			startButton.TextSize = 19
		end
	end
end

local function refreshUI()
	if lobbyGui then
		lobbyGui.Enabled = isLobbyVisibleState(currentGameState)
	end

	local charDef = CharacterConfig.GetById(selectedCharacterId)
		or CharacterConfig.ById[CharacterConfig.DefaultCharacterId]
	local weaponDef = WeaponUnlockConfig.GetById(selectedWeaponId)
		or WeaponUnlockConfig.ById[WeaponUnlockConfig.DefaultWeaponId]

	if gemsValueLabel then
		gemsValueLabel.Text = `💎 {currentGems} 宝石`
	end

	if loadoutValueLabel then
		loadoutValueLabel.Text = `英雄: {charDef.DisplayName}  |  武器: {weaponDef.DisplayName}`
	end

	if recordValueLabel then
		recordValueLabel.Text = `最佳: 第{bestWave}波 · {bestScore}分  |  胜场 {totalWins} · 击杀 {totalKills}`
	end

	if statusBannerFrame and statusBannerStroke and statusBannerLabel and retryLoadButton then
		if currentProfileLoadStatus == "Failed" then
			statusBannerFrame.Visible = true
			statusBannerFrame.BackgroundColor3 = Color3.fromRGB(72, 24, 30)
			statusBannerStroke.Color = Color3.fromRGB(246, 92, 102)
			statusBannerLabel.TextColor3 = Color3.fromRGB(255, 184, 190)
			statusBannerLabel.Text = "✕ 永久档案加载失败（已保护原有存档，未覆盖数据）"
			retryLoadButton.Visible = true
			retryLoadButton.Text = if retryDebounce then "重试中..." else "↻ 重试加载"
		elseif currentProfileLoadStatus == "ReadOnly" or (not profileWritable and currentProfileLoadStatus ~= "Loading" and currentGameState ~= "LoadingProfile") then
			statusBannerFrame.Visible = true
			statusBannerFrame.BackgroundColor3 = Color3.fromRGB(64, 46, 22)
			statusBannerStroke.Color = Color3.fromRGB(246, 182, 76)
			statusBannerLabel.TextColor3 = Color3.fromRGB(255, 214, 124)
			statusBannerLabel.Text = "⚠ 只读降级模式（未连接存档服务，禁止购买与领奖）"
			retryLoadButton.Visible = false
		elseif currentProfileLoadStatus == "Loading" or currentGameState == "LoadingProfile" then
			statusBannerFrame.Visible = true
			statusBannerFrame.BackgroundColor3 = Color3.fromRGB(26, 40, 68)
			statusBannerStroke.Color = Color3.fromRGB(108, 186, 255)
			statusBannerLabel.TextColor3 = Color3.fromRGB(184, 226, 255)
			statusBannerLabel.Text = "⏳ 正在从服务器同步永久档案..."
			retryLoadButton.Visible = false
		else
			statusBannerFrame.Visible = false
			retryLoadButton.Visible = false
		end
	end

	if loadoutHintLabel then
		loadoutHintLabel.Text = `当前出战：{charDef.DisplayName} + {weaponDef.DisplayName}  ·  走进中央蓝色传送门或点击下方按钮进入竞技场`
	end

	if achBadgeLabel then
		if unclaimedAchCount > 0 then
			achBadgeLabel.Text = `可领 {unclaimedAchCount}`
			achBadgeLabel.BackgroundColor3 = Color3.fromRGB(238, 76, 86)
			achBadgeLabel.Visible = true
		else
			achBadgeLabel.Text = `{unlockedAchCount}/{totalAchCount}`
			achBadgeLabel.BackgroundColor3 = Color3.fromRGB(54, 72, 114)
			achBadgeLabel.Visible = true
		end
	end

	if startButton and startButtonStroke then
		if currentGameState == "LoadingProfile" or currentProfileLoadStatus == "Loading" then
			startButton.Text = "⏳ 正在读取永久档案..."
			startButton.BackgroundColor3 = Color3.fromRGB(64, 78, 108)
			startButtonStroke.Color = Color3.fromRGB(132, 162, 214)
			startButton.Active = false
		elseif currentGameState == "StartingRun" then
			startButton.Text = "🌀 正在传送至竞技场..."
			startButton.BackgroundColor3 = Color3.fromRGB(42, 112, 168)
			startButtonStroke.Color = Color3.fromRGB(110, 232, 255)
			startButton.Active = false
		elseif currentGameState == "ReturningToLobby" then
			startButton.Text = "🏠 正在同步奖励并返回大厅..."
			startButton.BackgroundColor3 = Color3.fromRGB(72, 84, 118)
			startButtonStroke.Color = Color3.fromRGB(168, 194, 240)
			startButton.Active = false
		else
			startButton.Text = if startDebounce then "🌀 正在开启对局..." else "⚔ 开始游戏 · 进入竞技场"
			startButton.BackgroundColor3 = if startDebounce
				then Color3.fromRGB(48, 132, 178)
				else Color3.fromRGB(36, 154, 236)
			startButtonStroke.Color = Color3.fromRGB(136, 244, 255)
			startButton.Active = not startDebounce
		end
	end
end

local function createDockButton(
	parent: Instance,
	order: number,
	title: string,
	accent: Color3,
	onClick: () -> ()
): TextButton
	local btn = Instance.new("TextButton")
	btn.Name = `DockBtn_{order}`
	btn.LayoutOrder = order
	btn.BackgroundColor3 = Color3.fromRGB(24, 32, 52)
	btn.BackgroundTransparency = 0.08
	btn.BorderSizePixel = 0
	btn.AutoButtonColor = true
	btn.Font = Enum.Font.GothamBlack
	btn.Text = title
	btn.TextColor3 = Color3.fromRGB(242, 248, 255)
	btn.TextSize = 13
	btn.Parent = parent
	addCorner(btn, 11)
	addStroke(btn, accent, 1.6, 0.2)

	btn.Activated:Connect(onClick)
	return btn
end

local function buildUI(playerGui: PlayerGui)
	local existing = playerGui:FindFirstChild("ArenaGear_LobbyUI")
	if existing then
		existing:Destroy()
	end

	local gui = Instance.new("ScreenGui")
	gui.Name = "ArenaGear_LobbyUI"
	gui.ResetOnSpawn = false
	gui.IgnoreGuiInset = true
	gui.DisplayOrder = 15
	gui.Enabled = true
	gui.Parent = playerGui
	lobbyGui = gui

	-- =========================================================================
	-- 1. Top Permanent Profile Status Bar (Gems + Loadout + Best Run + Stats)
	-- =========================================================================
	local topBar = Instance.new("Frame")
	topBar.Name = "LobbyTopBar"
	topBar.AnchorPoint = Vector2.new(0.5, 0)
	topBar.Position = UDim2.new(0.5, 0, 0, 14)
	topBar.Size = UDim2.new(0, 760, 0, 52)
	topBar.BackgroundColor3 = Color3.fromRGB(20, 28, 46)
	topBar.BackgroundTransparency = 0.1
	topBar.BorderSizePixel = 0
	topBar.Parent = gui
	addCorner(topBar, 14)
	addStroke(topBar, Color3.fromRGB(108, 214, 255), 2, 0.15)
	topBarFrame = topBar

	local gemsPill = Instance.new("Frame")
	gemsPill.Name = "GemsPill"
	gemsPill.AnchorPoint = Vector2.new(0, 0.5)
	gemsPill.Position = UDim2.new(0, 10, 0.5, 0)
	gemsPill.Size = UDim2.new(0, 148, 0, 34)
	gemsPill.BackgroundColor3 = Color3.fromRGB(46, 32, 78)
	gemsPill.BorderSizePixel = 0
	gemsPill.Parent = topBar
	addCorner(gemsPill, 10)
	addStroke(gemsPill, Color3.fromRGB(184, 146, 255), 1.6, 0.15)

	local gLbl = Instance.new("TextLabel")
	gLbl.Name = "GemsValue"
	gLbl.BackgroundTransparency = 1
	gLbl.Size = UDim2.fromScale(1, 1)
	gLbl.Font = Enum.Font.GothamBlack
	gLbl.Text = "💎 0 宝石"
	gLbl.TextColor3 = Color3.fromRGB(186, 240, 255)
	gLbl.TextSize = 15
	gLbl.Parent = gemsPill
	gemsValueLabel = gLbl

	local infoColumn = Instance.new("Frame")
	infoColumn.Name = "ProfileInfoColumn"
	infoColumn.BackgroundTransparency = 1
	infoColumn.Position = UDim2.new(0, 168, 0, 6)
	infoColumn.Size = UDim2.new(1, -180, 1, -12)
	infoColumn.Parent = topBar

	local lLbl = Instance.new("TextLabel")
	lLbl.Name = "LoadoutLabel"
	lLbl.BackgroundTransparency = 1
	lLbl.Position = UDim2.new(0, 0, 0, 0)
	lLbl.Size = UDim2.new(1, 0, 0, 20)
	lLbl.Font = Enum.Font.GothamBlack
	lLbl.Text = "英雄: 均衡冒险者  |  武器: 能量法杖"
	lLbl.TextColor3 = Color3.fromRGB(255, 228, 126)
	lLbl.TextSize = 14
	lLbl.TextXAlignment = Enum.TextXAlignment.Left
	lLbl.TextTruncate = Enum.TextTruncate.AtEnd
	lLbl.Parent = infoColumn
	loadoutValueLabel = lLbl

	local rLbl = Instance.new("TextLabel")
	rLbl.Name = "RecordLabel"
	rLbl.BackgroundTransparency = 1
	rLbl.Position = UDim2.new(0, 0, 0, 21)
	rLbl.Size = UDim2.new(1, 0, 0, 18)
	rLbl.Font = Enum.Font.GothamBold
	rLbl.Text = "最佳: 第0波 · 0分  |  胜场 0 · 击杀 0"
	rLbl.TextColor3 = Color3.fromRGB(188, 210, 242)
	rLbl.TextSize = 12
	rLbl.TextXAlignment = Enum.TextXAlignment.Left
	rLbl.TextTruncate = Enum.TextTruncate.AtEnd
	rLbl.Parent = infoColumn
	recordValueLabel = rLbl

	local sBanner = Instance.new("Frame")
	sBanner.Name = "ProfileStatusBanner"
	sBanner.AnchorPoint = Vector2.new(0.5, 0)
	sBanner.Position = UDim2.new(0.5, 0, 1, 6)
	sBanner.Size = UDim2.new(0, 410, 0, 26)
	sBanner.BackgroundColor3 = Color3.fromRGB(26, 40, 68)
	sBanner.BackgroundTransparency = 0.08
	sBanner.BorderSizePixel = 0
	sBanner.Visible = true
	sBanner.Parent = topBar
	addCorner(sBanner, 8)
	statusBannerStroke = addStroke(sBanner, Color3.fromRGB(108, 186, 255), 1.3, 0.2)
	statusBannerFrame = sBanner

	local sLbl = Instance.new("TextLabel")
	sLbl.Name = "StatusText"
	sLbl.BackgroundTransparency = 1
	sLbl.Position = UDim2.new(0, 10, 0, 0)
	sLbl.Size = UDim2.new(1, -104, 1, 0)
	sLbl.Font = Enum.Font.GothamBold
	sLbl.Text = "⏳ 正在从服务器同步永久档案..."
	sLbl.TextColor3 = Color3.fromRGB(184, 226, 255)
	sLbl.TextSize = 11
	sLbl.TextXAlignment = Enum.TextXAlignment.Left
	sLbl.TextTruncate = Enum.TextTruncate.AtEnd
	sLbl.Parent = sBanner
	statusBannerLabel = sLbl

	local rBtn = Instance.new("TextButton")
	rBtn.Name = "RetryLoadButton"
	rBtn.AnchorPoint = Vector2.new(1, 0.5)
	rBtn.Position = UDim2.new(1, -6, 0.5, 0)
	rBtn.Size = UDim2.new(0, 88, 0, 20)
	rBtn.BackgroundColor3 = Color3.fromRGB(188, 64, 74)
	rBtn.BorderSizePixel = 0
	rBtn.AutoButtonColor = true
	rBtn.Font = Enum.Font.GothamBlack
	rBtn.Text = "↻ 重试加载"
	rBtn.TextColor3 = Color3.fromRGB(255, 255, 255)
	rBtn.TextSize = 11
	rBtn.Visible = false
	rBtn.Parent = sBanner
	addCorner(rBtn, 6)
	retryLoadButton = rBtn

	rBtn.Activated:Connect(function()
		if retryDebounce or currentProfileLoadStatus ~= "Failed" or not runActionRemote then
			return
		end
		retryDebounce = true
		refreshUI()
		runActionRemote:FireServer("RetryProfileLoad")
		task.delay(3.0, function()
			if retryDebounce then
				retryDebounce = false
				refreshUI()
			end
		end)
	end)

	-- =========================================================================
	-- 2. Center-Bottom Launch Area + 6-Button Permanent Growth Dock
	-- =========================================================================
	local bottom = Instance.new("Frame")
	bottom.Name = "LobbyBottomDeck"
	bottom.AnchorPoint = Vector2.new(0.5, 1)
	bottom.Position = UDim2.new(0.5, 0, 1, -18)
	bottom.Size = UDim2.new(0, 740, 0, 142)
	bottom.BackgroundTransparency = 1
	bottom.Parent = gui
	bottomContainer = bottom

	local hint = Instance.new("TextLabel")
	hint.Name = "LoadoutHint"
	hint.AnchorPoint = Vector2.new(0.5, 0)
	hint.Position = UDim2.new(0.5, 0, 0, 0)
	hint.Size = UDim2.new(1, 0, 0, 20)
	hint.BackgroundTransparency = 1
	hint.Font = Enum.Font.GothamBold
	hint.Text = "当前出战：均衡冒险者 + 能量法杖  ·  走进中央蓝色传送门或点击下方按钮进入竞技场"
	hint.TextColor3 = Color3.fromRGB(244, 248, 255)
	hint.TextStrokeColor3 = Color3.fromRGB(16, 24, 40)
	hint.TextStrokeTransparency = 0.25
	hint.TextSize = 12
	hint.TextTruncate = Enum.TextTruncate.AtEnd
	hint.Parent = bottom
	loadoutHintLabel = hint

	local sBtn = Instance.new("TextButton")
	sBtn.Name = "StartRunButton"
	sBtn.AnchorPoint = Vector2.new(0.5, 0)
	sBtn.Position = UDim2.new(0.5, 0, 0, 24)
	sBtn.Size = UDim2.new(0, 290, 0, 50)
	sBtn.BackgroundColor3 = Color3.fromRGB(36, 154, 236)
	sBtn.BorderSizePixel = 0
	sBtn.AutoButtonColor = true
	sBtn.Font = Enum.Font.GothamBlack
	sBtn.Text = "⚔ 开始游戏 · 进入竞技场"
	sBtn.TextColor3 = Color3.fromRGB(255, 255, 255)
	sBtn.TextSize = 19
	sBtn.Parent = bottom
	addCorner(sBtn, 14)
	startButtonStroke = addStroke(sBtn, Color3.fromRGB(136, 244, 255), 2.4, 0.08)
	startButton = sBtn

	sBtn.Activated:Connect(function()
		if currentGameState ~= "Lobby" or currentProfileLoadStatus == "Loading" or startDebounce or not runActionRemote then
			return
		end
		startDebounce = true
		refreshUI()
		runActionRemote:FireServer("StartRunFromLobby")

		-- Safety release if server rejects due to brief cooldown
		task.delay(2.0, function()
			if startDebounce and currentGameState == "Lobby" then
				startDebounce = false
				refreshUI()
			end
		end)
	end)

	-- 6-Button Permanent Growth Dock (Reuses existing Stage 7.3 / 7.4 / 7.5 UI controllers cleanly)
	local dock = Instance.new("Frame")
	dock.Name = "GrowthDock"
	dock.AnchorPoint = Vector2.new(0.5, 1)
	dock.Position = UDim2.new(0.5, 0, 1, 0)
	dock.Size = UDim2.new(1, 0, 0, 48)
	dock.BackgroundTransparency = 1
	dock.Parent = bottom
	dockFrame = dock

	local grid = Instance.new("UIGridLayout")
	grid.CellPadding = UDim2.new(0, 8, 0, 8)
	grid.CellSize = UDim2.new(0.1666, -7, 0, 44)
	grid.HorizontalAlignment = Enum.HorizontalAlignment.Center
	grid.SortOrder = Enum.SortOrder.LayoutOrder
	grid.Parent = dock
	dockGrid = grid

	createDockButton(dock, 1, "👤 角色 (C)", Color3.fromRGB(184, 134, 255), function()
		openMetaModal("Character", nil)
	end)
	createDockButton(dock, 2, "🪄 武器 (V)", Color3.fromRGB(92, 206, 255), function()
		openMetaModal("Weapon", nil)
	end)
	local achBtn = createDockButton(dock, 3, "🏆 成就 (N)", Color3.fromRGB(255, 206, 84), function()
		openMetaModal("Codex", "Achievements")
	end)

	local badge = Instance.new("TextLabel")
	badge.Name = "AchCountBadge"
	badge.AnchorPoint = Vector2.new(1, 0)
	badge.Position = UDim2.new(1, -4, 0, -6)
	badge.Size = UDim2.new(0, 44, 0, 16)
	badge.BackgroundColor3 = Color3.fromRGB(54, 72, 114)
	badge.BorderSizePixel = 0
	badge.Font = Enum.Font.GothamBlack
	badge.Text = `0/{totalAchCount}`
	badge.TextColor3 = Color3.fromRGB(255, 255, 255)
	badge.TextSize = 10
	badge.Parent = achBtn
	addCorner(badge, 6)
	achBadgeLabel = badge

	createDockButton(dock, 4, "👾 怪物图鉴", Color3.fromRGB(255, 132, 120), function()
		openMetaModal("Codex", "Monsters")
	end)
	createDockButton(dock, 5, "🛡 装备图鉴", Color3.fromRGB(116, 232, 166), function()
		openMetaModal("Codex", "Equipments")
	end)
	createDockButton(dock, 6, "⚡ 流派图鉴", Color3.fromRGB(255, 168, 76), function()
		openMetaModal("Codex", "Synergies")
	end)

	applyResponsiveLayout()
	refreshUI()
end

local function handleLobbySync(payload: LobbyConfig.LobbySyncPayload)
	local prevGameState = currentGameState
	currentGameState = payload.GameState
	if
		payload.ProfileLoadStatus == "Loading"
		or payload.ProfileLoadStatus == "Loaded"
		or payload.ProfileLoadStatus == "ReadOnly"
		or payload.ProfileLoadStatus == "Failed"
	then
		currentProfileLoadStatus = payload.ProfileLoadStatus
	elseif payload.GameState == "LoadingProfile" then
		currentProfileLoadStatus = "Loading"
	else
		currentProfileLoadStatus = if payload.ProfileWritable then "Loaded" else "ReadOnly"
	end

	currentGems = math.max(0, math.floor(payload.Gems or 0))
	profileWritable = payload.ProfileWritable == true
	selectedCharacterId = payload.SelectedCharacter or CharacterConfig.DefaultCharacterId
	selectedWeaponId = payload.SelectedWeapon or WeaponUnlockConfig.DefaultWeaponId
	bestWave = math.max(0, math.floor(payload.BestWave or 0))
	bestScore = math.max(0, math.floor(payload.BestScore or 0))
	totalWins = math.max(0, math.floor(payload.TotalWins or 0))
	totalKills = math.max(0, math.floor(payload.TotalKills or 0))
	unlockedAchCount = math.max(0, math.floor(payload.UnlockedAchievementsCount or 0))
	totalAchCount = math.max(1, math.floor(payload.TotalAchievementsCount or #AchievementConfig.List))

	if currentGameState ~= "StartingRun" then
		startDebounce = false
	end
	if currentProfileLoadStatus ~= "Loading" then
		retryDebounce = false
	end

	StateLogger.Log({
		PlayerUserId = localPlayer.UserId,
		OldState = prevGameState,
		NewState = `{currentGameState}/{currentProfileLoadStatus}`,
		Operation = "LobbySyncReceived",
		Result = "OK",
		ErrorCode = "NONE",
	})

	-- Close any open Lobby modal when entering ActiveRun so combat view stays unobstructed
	if currentGameState == "ActiveRun" and playerGuiRef then
		if playerGuiRef:GetAttribute(ACTIVE_MODAL_ATTR) ~= "" then
			playerGuiRef:SetAttribute(ACTIVE_MODAL_ATTR, "")
		end
	end

	refreshUI()
end

local function onProgressionEvent(payload: any)
	if typeof(payload) ~= "table" then
		return
	end

	if payload.Type == "LobbySync" then
		handleLobbySync(payload :: LobbyConfig.LobbySyncPayload)
	elseif payload.Type == "OpenLobbyModal" then
		if currentGameState == "Lobby" and typeof(payload.Modal) == "string" then
			local tab = if typeof(payload.Tab) == "string" then payload.Tab else nil
			openMetaModal(payload.Modal, tab)
		end
	elseif payload.Type == "CharacterSync" then
		if typeof(payload.Gems) == "number" then
			currentGems = math.max(0, math.floor(payload.Gems))
		end
		if typeof(payload.SelectedCharacter) == "string" then
			selectedCharacterId = payload.SelectedCharacter
		end
		if typeof(payload.ProfileWritable) == "boolean" then
			profileWritable = payload.ProfileWritable
		end
		refreshUI()
	elseif payload.Type == "WeaponSync" then
		if typeof(payload.Gems) == "number" then
			currentGems = math.max(0, math.floor(payload.Gems))
		end
		if typeof(payload.SelectedWeapon) == "string" then
			selectedWeaponId = payload.SelectedWeapon
		end
		if typeof(payload.ProfileWritable) == "boolean" then
			profileWritable = payload.ProfileWritable
		end
		refreshUI()
	elseif payload.Type == "RunRewardStatus" or payload.Type == "AchievementClaimStatus" then
		if typeof(payload.GemsBalance) == "number" then
			currentGems = math.max(0, math.floor(payload.GemsBalance))
			refreshUI()
		end
	elseif payload.Type == "CodexAchievementSync" then
		if typeof(payload.Gems) == "number" then
			currentGems = math.max(0, math.floor(payload.Gems))
		end
		if typeof(payload.Achievements) == "table" then
			local unlocked = 0
			local unclaimed = 0
			for _, item in ipairs(payload.Achievements) do
				if typeof(item) == "table" and item.Unlocked then
					unlocked += 1
					if not item.RewardClaimed then
						unclaimed += 1
					end
				end
			end
			unlockedAchCount = unlocked
			unclaimedAchCount = unclaimed
		end
		refreshUI()
	end
end

function LobbyUIController.Init()
	if isInitialized then
		return
	end
	isInitialized = true

	local playerGui = localPlayer:WaitForChild("PlayerGui") :: PlayerGui
	playerGuiRef = playerGui
	buildUI(playerGui)

	local camera = workspace.CurrentCamera
	if camera then
		viewportConn = camera:GetPropertyChangedSignal("ViewportSize"):Connect(applyResponsiveLayout)
	end

	task.spawn(function()
		local remotesFolder = ReplicatedStorage:WaitForChild(RunConfig.Remotes.FolderName, 20)
		if not remotesFolder then
			warn(`[LobbyUIController] Remotes folder '{RunConfig.Remotes.FolderName}' not found after 20s; check server Bootstrap output.`)
			return
		end

		local eventsRemote = remotesFolder:WaitForChild(RunConfig.Remotes.RunEventsRemoteName, 15)
		if eventsRemote and eventsRemote:IsA("RemoteEvent") then
			eventsRemote.OnClientEvent:Connect(onProgressionEvent)
		end

		local actionRemote = remotesFolder:WaitForChild(RunConfig.Remotes.RunActionRemoteName, 15)
		if actionRemote and actionRemote:IsA("RemoteEvent") then
			runActionRemote = actionRemote
			actionRemote:FireServer("RequestLobbySync")
		end
	end)

	print("[LobbyUIController] Initialized (Stage 7.6 Lobby Top Status Bar, Start Run CTA & 6-Button Growth Dock)")
end

return LobbyUIController

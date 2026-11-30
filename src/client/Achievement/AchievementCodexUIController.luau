--!strict
--[[
	AchievementCodexUIController.luau
	Client-only presentation controller for ArenaGear Stage 7.5 Achievements & Codex UI.

	Features:
	- 4-Tab card-based modal (DisplayOrder = 26): 成就 / 怪物 / 装备 / 流派.
	- Conflict-free hotkey: N (C = Character, V = Weapon, B = In-Run Shop, N = Achievements & Codex).
	- Reuses PlayerGui attribute "ArenaGear_ActiveMetaModal" for strict 3-way mutual exclusion.
	- Silhouetted locked cards, clear progress bars, server-verified Gems reward claim button with
	  honest Pending / Saved / Failed / ReadOnly status badges, and throttled bottom unlock toast.
	- Strictly presentation-only: sends ONLY RequestSync or ClaimAchievement+AchievementId via CodexAction.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")

local SharedFolder = ReplicatedStorage:WaitForChild("Shared")
local AchievementSharedFolder = SharedFolder:WaitForChild("Achievement")
local AchievementConfig = require(AchievementSharedFolder:WaitForChild("AchievementConfig") :: ModuleScript)
local CodexSharedFolder = SharedFolder:WaitForChild("Codex")
local CodexConfig = require(CodexSharedFolder:WaitForChild("CodexConfig") :: ModuleScript)
local EquipmentSharedFolder = SharedFolder:WaitForChild("Equipment")
local EquipmentConfig = require(EquipmentSharedFolder:WaitForChild("EquipmentConfig") :: ModuleScript)
local SynergyConfig = require(EquipmentSharedFolder:WaitForChild("SynergyConfig") :: ModuleScript)

local AchievementCodexUIController = {}

local ACTIVE_MODAL_ATTR = "ArenaGear_ActiveMetaModal"

type TabId = "Achievements" | "Monsters" | "Equipments" | "Synergies"

local isInitialized = false
local localPlayer = Players.LocalPlayer
local playerGuiRef: PlayerGui? = nil
local codexActionRemote: RemoteEvent? = nil

-- Cached authoritative server state
local currentGems = 0
local profileWritable = false
local canShowTopPill = true
local isInLobbyMode = true
local isModalOpen = false
local activeTab: TabId = "Achievements"

local achById: { [string]: AchievementConfig.AchievementEntryDTO } = {}
local monsterById: { [string]: CodexConfig.MonsterCodexEntryDTO } = {}
local equipById: { [string]: CodexConfig.EquipmentCodexEntryDTO } = {}
local synergyById: { [string]: CodexConfig.SynergyCodexEntryDTO } = {}
local localPendingClaims: { [string]: boolean } = {}

-- UI references
local screenGui: ScreenGui? = nil
local toggleButton: TextButton? = nil
local toggleSubLabel: TextLabel? = nil
local backdropFrame: Frame? = nil
local modalCard: Frame? = nil
local modalGemsLabel: TextLabel? = nil
local modalReadOnlyLabel: TextLabel? = nil
local feedbackLabel: TextLabel? = nil
local contentScroll: ScrollingFrame? = nil
local contentGrid: UIGridLayout? = nil
local tabButtons: { [TabId]: TextButton } = {}

local toastFrame: Frame? = nil
local toastTitleLabel: TextLabel? = nil
local toastSubLabel: TextLabel? = nil
local toastToken = 0
local feedbackToken = 0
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

local function showFeedback(message: string, isSuccess: boolean)
	if not feedbackLabel then
		return
	end
	feedbackToken += 1
	local myToken = feedbackToken
	feedbackLabel.Text = message
	feedbackLabel.TextColor3 = if isSuccess
		then Color3.fromRGB(132, 248, 174)
		else Color3.fromRGB(255, 152, 158)
	task.delay(3.5, function()
		if myToken == feedbackToken and feedbackLabel then
			feedbackLabel.Text = ""
		end
	end)
end

local function showUnlockToast(payload: AchievementConfig.AchievementUnlockedToastPayload)
	if not toastFrame or not toastTitleLabel or not toastSubLabel then
		return
	end
	toastToken += 1
	local myToken = toastToken

	toastTitleLabel.Text = `🏆 成就达成：{payload.DisplayName}`
	toastSubLabel.Text = `可领取永久奖励 +{payload.RewardGems} 宝石（按 N 打开图鉴成就）`
	toastFrame.BackgroundTransparency = 0.08
	toastFrame.Visible = true

	task.delay(3.0, function()
		if myToken ~= toastToken or not toastFrame then
			return
		end
		TweenService:Create(
			toastFrame,
			TweenInfo.new(0.35, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
			{ BackgroundTransparency = 1 }
		):Play()
		task.delay(0.36, function()
			if myToken == toastToken and toastFrame then
				toastFrame.Visible = false
			end
		end)
	end)
end

local function applyResponsiveLayout()
	local camera = workspace.CurrentCamera
	local viewportW = if camera then camera.ViewportSize.X else 1280
	local viewportH = if camera then camera.ViewportSize.Y else 720
	local isNarrow = viewportW <= 860

	if toggleButton then
		if isNarrow then
			-- On narrow screens place cleanly on row 2 top-right below Character button
			toggleButton.AnchorPoint = Vector2.new(1, 0)
			toggleButton.Position = UDim2.new(1, -10, 0, 60)
			toggleButton.Size = UDim2.new(0, 126, 0, 38)
		else
			-- On PC place cleanly to the left of Weapon (V) & Character (C) pills
			toggleButton.AnchorPoint = Vector2.new(1, 0)
			toggleButton.Position = UDim2.new(1, -344, 0, 16)
			toggleButton.Size = UDim2.new(0, 154, 0, 48)
		end
	end

	if modalCard then
		if isNarrow then
			modalCard.Size = UDim2.new(0.95, 0, 0, math.min(560, math.floor(viewportH * 0.90)))
		else
			modalCard.Size = UDim2.new(0, 760, 0, math.min(580, math.floor(viewportH * 0.90)))
		end
	end

	if contentGrid then
		if isNarrow then
			contentGrid.CellSize = UDim2.new(1, 0, 0, 152)
		else
			contentGrid.CellSize = UDim2.new(0.5, -6, 0, 152)
		end
	end
end

local function countUnclaimedAndUnlocked(): (number, number)
	local unlocked = 0
	local unclaimed = 0
	for _, def in ipairs(AchievementConfig.List) do
		local entry = achById[def.Id]
		if entry and entry.Unlocked then
			unlocked += 1
			if not entry.RewardClaimed then
				unclaimed += 1
			end
		end
	end
	return unlocked, unclaimed
end

local function clearContentCards()
	if not contentScroll then
		return
	end
	for _, child in ipairs(contentScroll:GetChildren()) do
		if child:IsA("Frame") then
			child:Destroy()
		end
	end
end

local function renderAchievementsTab(parent: ScrollingFrame)
	for idx, def in ipairs(AchievementConfig.List) do
		local entry = achById[def.Id]
		local progress = if entry then entry.Progress else 0
		local target = def.TargetValue
		local unlocked = entry ~= nil and entry.Unlocked == true
		local claimed = entry ~= nil and entry.RewardClaimed == true
		local claimStatus: AchievementConfig.AchievementClaimSaveStatus = if localPendingClaims[def.Id]
			then "Pending"
			elseif entry then entry.ClaimStatus
			else "Idle"
		local ratio = math.clamp(if target > 0 then progress / target else 0, 0, 1)

		local card = Instance.new("Frame")
		card.Name = `Ach_{def.Id}`
		card.LayoutOrder = idx
		card.BackgroundColor3 = if unlocked then Color3.fromRGB(30, 35, 54) else Color3.fromRGB(24, 27, 40)
		card.BorderSizePixel = 0
		card.Parent = parent
		addCorner(card, 12)
		addStroke(
			card,
			if claimed then Color3.fromRGB(84, 212, 146) elseif unlocked then Color3.fromRGB(255, 208, 78) else Color3.fromRGB(64, 72, 102),
			if unlocked then 1.8 else 1.2,
			if unlocked then 0.08 else 0.35
		)

		local catLabel = AchievementConfig.CategoryLabels[def.Category] or def.Category
		local tagLbl = Instance.new("TextLabel")
		tagLbl.BackgroundColor3 = Color3.fromRGB(40, 46, 72)
		tagLbl.BorderSizePixel = 0
		tagLbl.Position = UDim2.new(0, 12, 0, 10)
		tagLbl.Size = UDim2.new(0, 96, 0, 20)
		tagLbl.Font = Enum.Font.GothamBold
		tagLbl.Text = `{catLabel} · {def.TierLabel}`
		tagLbl.TextColor3 = if unlocked then def.AccentColor else Color3.fromRGB(142, 152, 178)
		tagLbl.TextSize = 10
		tagLbl.Parent = card
		addCorner(tagLbl, 6)

		local rewardPill = Instance.new("TextLabel")
		rewardPill.AnchorPoint = Vector2.new(1, 0)
		rewardPill.Position = UDim2.new(1, -12, 0, 10)
		rewardPill.Size = UDim2.new(0, 82, 0, 20)
		rewardPill.BackgroundColor3 = Color3.fromRGB(44, 34, 68)
		rewardPill.BorderSizePixel = 0
		rewardPill.Font = Enum.Font.GothamBlack
		rewardPill.Text = `💎 +{def.RewardGems}`
		rewardPill.TextColor3 = Color3.fromRGB(255, 224, 112)
		rewardPill.TextSize = 11
		rewardPill.Parent = card
		addCorner(rewardPill, 6)

		local nameLbl = Instance.new("TextLabel")
		nameLbl.BackgroundTransparency = 1
		nameLbl.Position = UDim2.new(0, 12, 0, 34)
		nameLbl.Size = UDim2.new(1, -24, 0, 22)
		nameLbl.Font = Enum.Font.GothamBlack
		nameLbl.Text = def.DisplayName
		nameLbl.TextColor3 = if unlocked then Color3.fromRGB(248, 250, 255) else Color3.fromRGB(168, 178, 204)
		nameLbl.TextSize = 16
		nameLbl.TextXAlignment = Enum.TextXAlignment.Left
		nameLbl.Parent = card

		local descLbl = Instance.new("TextLabel")
		descLbl.BackgroundTransparency = 1
		descLbl.Position = UDim2.new(0, 12, 0, 56)
		descLbl.Size = UDim2.new(1, -24, 0, 18)
		descLbl.Font = Enum.Font.GothamMedium
		descLbl.Text = def.Description
		descLbl.TextColor3 = Color3.fromRGB(174, 188, 218)
		descLbl.TextSize = 11
		descLbl.TextXAlignment = Enum.TextXAlignment.Left
		descLbl.TextTruncate = Enum.TextTruncate.AtEnd
		descLbl.Parent = card

		-- Progress bar
		local barBg = Instance.new("Frame")
		barBg.Position = UDim2.new(0, 12, 0, 80)
		barBg.Size = UDim2.new(1, -24, 0, 16)
		barBg.BackgroundColor3 = Color3.fromRGB(18, 22, 34)
		barBg.BorderSizePixel = 0
		barBg.Parent = card
		addCorner(barBg, 6)

		local barFill = Instance.new("Frame")
		barFill.Size = UDim2.new(ratio, 0, 1, 0)
		barFill.BackgroundColor3 = if unlocked then Color3.fromRGB(82, 224, 146) else def.AccentColor
		barFill.BorderSizePixel = 0
		barFill.Parent = barBg
		addCorner(barFill, 6)

		local barTxt = Instance.new("TextLabel")
		barTxt.BackgroundTransparency = 1
		barTxt.Size = UDim2.fromScale(1, 1)
		barTxt.Font = Enum.Font.GothamBold
		barTxt.Text = `{progress} / {target}`
		barTxt.TextColor3 = Color3.fromRGB(246, 250, 255)
		barTxt.TextSize = 10
		barTxt.Parent = barBg

		-- Bottom status / claim button
		local btn = Instance.new("TextButton")
		btn.AnchorPoint = Vector2.new(0.5, 1)
		btn.Position = UDim2.new(0.5, 0, 1, -10)
		btn.Size = UDim2.new(1, -24, 0, 32)
		btn.BorderSizePixel = 0
		btn.Font = Enum.Font.GothamBlack
		btn.TextSize = 13
		btn.Parent = card
		addCorner(btn, 8)

		if claimed then
			btn.Text = "✓ 已完成 · 奖励已领取"
			btn.BackgroundColor3 = Color3.fromRGB(32, 78, 56)
			btn.TextColor3 = Color3.fromRGB(168, 252, 202)
			btn.AutoButtonColor = false
		elseif unlocked then
			if claimStatus == "Pending" then
				btn.Text = "⏳ 奖励保存中..."
				btn.BackgroundColor3 = Color3.fromRGB(46, 74, 118)
				btn.TextColor3 = Color3.fromRGB(190, 226, 255)
				btn.AutoButtonColor = false
			elseif not profileWritable or claimStatus == "ReadOnly" then
				btn.Text = "⚠ 已达成 · 只读档案不可领奖"
				btn.BackgroundColor3 = Color3.fromRGB(68, 54, 34)
				btn.TextColor3 = Color3.fromRGB(255, 214, 146)
				btn.AutoButtonColor = false
			elseif claimStatus == "Failed" then
				btn.Text = `✕ 保存失败 · 点击重试 (+{def.RewardGems} 宝石)`
				btn.BackgroundColor3 = Color3.fromRGB(148, 48, 58)
				btn.TextColor3 = Color3.fromRGB(255, 224, 228)
				btn.AutoButtonColor = true
				btn.Activated:Connect(function()
					if localPendingClaims[def.Id] or not codexActionRemote then
						return
					end
					localPendingClaims[def.Id] = true
					btn.Text = "⏳ 奖励保存中..."
					btn.AutoButtonColor = false
					codexActionRemote:FireServer("ClaimAchievement", def.Id)
					task.delay(4.0, function()
						if localPendingClaims[def.Id] then
							localPendingClaims[def.Id] = nil
						end
					end)
				end)
			else
				btn.Text = `领取 +{def.RewardGems} 宝石`
				btn.BackgroundColor3 = Color3.fromRGB(214, 152, 34)
				btn.TextColor3 = Color3.fromRGB(255, 255, 255)
				btn.AutoButtonColor = true
				btn.Activated:Connect(function()
					if localPendingClaims[def.Id] or not codexActionRemote then
						return
					end
					localPendingClaims[def.Id] = true
					btn.Text = "⏳ 奖励保存中..."
					btn.AutoButtonColor = false
					codexActionRemote:FireServer("ClaimAchievement", def.Id)
					task.delay(4.0, function()
						if localPendingClaims[def.Id] then
							localPendingClaims[def.Id] = nil
						end
					end)
				end)
			end
		else
			btn.Text = "未达成"
			btn.BackgroundColor3 = Color3.fromRGB(36, 40, 58)
			btn.TextColor3 = Color3.fromRGB(134, 144, 172)
			btn.AutoButtonColor = false
		end
	end
end

local function renderMonstersTab(parent: ScrollingFrame)
	for idx, def in ipairs(CodexConfig.Monsters) do
		local entry = monsterById[def.MonsterId]
		local discovered = entry ~= nil and entry.Discovered == true
		local kills = if entry then entry.KillCount else 0

		local card = Instance.new("Frame")
		card.Name = `Monster_{def.MonsterId}`
		card.LayoutOrder = idx
		card.BackgroundColor3 = if discovered then Color3.fromRGB(30, 34, 52) else Color3.fromRGB(22, 24, 34)
		card.BorderSizePixel = 0
		card.Parent = parent
		addCorner(card, 12)
		addStroke(
			card,
			if discovered then def.AccentColor else Color3.fromRGB(56, 62, 82),
			if discovered then 1.8 else 1.2,
			if discovered then 0.12 else 0.45
		)

		local badge = Instance.new("TextLabel")
		badge.Position = UDim2.new(0, 12, 0, 12)
		badge.Size = UDim2.new(0, 50, 0, 50)
		badge.BackgroundColor3 = if discovered then Color3.fromRGB(40, 44, 68) else Color3.fromRGB(30, 32, 42)
		badge.BorderSizePixel = 0
		badge.Font = Enum.Font.GothamBlack
		badge.Text = if discovered then def.BadgeText else "?"
		badge.TextColor3 = if discovered then def.AccentColor else Color3.fromRGB(96, 104, 126)
		badge.TextSize = if discovered then 13 else 24
		badge.Parent = card
		addCorner(badge, 10)
		addStroke(badge, if discovered then def.AccentColor else Color3.fromRGB(70, 76, 98), 1.4, 0.25)

		local nameLbl = Instance.new("TextLabel")
		nameLbl.BackgroundTransparency = 1
		nameLbl.Position = UDim2.new(0, 72, 0, 12)
		nameLbl.Size = UDim2.new(1, -150, 0, 22)
		nameLbl.Font = Enum.Font.GothamBlack
		nameLbl.Text = if discovered then def.DisplayName else "???（未发现怪物）"
		nameLbl.TextColor3 = if discovered then Color3.fromRGB(248, 250, 255) else Color3.fromRGB(122, 130, 154)
		nameLbl.TextSize = 16
		nameLbl.TextXAlignment = Enum.TextXAlignment.Left
		nameLbl.Parent = card

		local tierLbl = Instance.new("TextLabel")
		tierLbl.BackgroundTransparency = 1
		tierLbl.Position = UDim2.new(0, 72, 0, 36)
		tierLbl.Size = UDim2.new(1, -150, 0, 18)
		tierLbl.Font = Enum.Font.GothamBold
		tierLbl.Text = `{def.TierDisplay}  ·  {if discovered then "已发现" else "未发现"}`
		tierLbl.TextColor3 = if discovered then def.AccentColor else Color3.fromRGB(108, 116, 138)
		tierLbl.TextSize = 11
		tierLbl.TextXAlignment = Enum.TextXAlignment.Left
		tierLbl.Parent = card

		local killPill = Instance.new("TextLabel")
		killPill.AnchorPoint = Vector2.new(1, 0)
		killPill.Position = UDim2.new(1, -12, 0, 14)
		killPill.Size = UDim2.new(0, 74, 0, 24)
		killPill.BackgroundColor3 = Color3.fromRGB(46, 30, 42)
		killPill.BorderSizePixel = 0
		killPill.Font = Enum.Font.GothamBold
		killPill.Text = `击杀: {kills}`
		killPill.TextColor3 = Color3.fromRGB(255, 168, 168)
		killPill.TextSize = 11
		killPill.Parent = card
		addCorner(killPill, 7)

		local descLbl = Instance.new("TextLabel")
		descLbl.BackgroundTransparency = 1
		descLbl.Position = UDim2.new(0, 12, 0, 70)
		descLbl.Size = UDim2.new(1, -24, 0, 36)
		descLbl.Font = Enum.Font.GothamMedium
		descLbl.Text = if discovered then def.Description else "在竞技场战斗中首次遭遇该怪物后解锁档案信息。"
		descLbl.TextColor3 = if discovered then Color3.fromRGB(186, 198, 226) else Color3.fromRGB(110, 118, 140)
		descLbl.TextSize = 11
		descLbl.TextWrapped = true
		descLbl.TextXAlignment = Enum.TextXAlignment.Left
		descLbl.TextYAlignment = Enum.TextYAlignment.Top
		descLbl.Parent = card

		-- Base stats bar (STRICTLY base parameters from WaveConfig)
		local statsBox = Instance.new("Frame")
		statsBox.AnchorPoint = Vector2.new(0.5, 1)
		statsBox.Position = UDim2.new(0.5, 0, 1, -10)
		statsBox.Size = UDim2.new(1, -24, 0, 28)
		statsBox.BackgroundColor3 = Color3.fromRGB(18, 22, 34)
		statsBox.BorderSizePixel = 0
		statsBox.Parent = card
		addCorner(statsBox, 7)

		local statsLbl = Instance.new("TextLabel")
		statsLbl.BackgroundTransparency = 1
		statsLbl.Position = UDim2.new(0, 8, 0, 0)
		statsLbl.Size = UDim2.new(1, -16, 1, 0)
		statsLbl.Font = Enum.Font.GothamBold
		statsLbl.Text = if discovered
			then `基础生命 {def.BaseMaxHealth}  ·  基础攻击 {def.BaseDamage}  ·  移速 {string.format("%.1f", def.BaseMoveSpeed)}`
			else "基础生命 ???  ·  基础攻击 ???  ·  移速 ???"
		statsLbl.TextColor3 = if discovered then Color3.fromRGB(255, 224, 126) else Color3.fromRGB(104, 112, 134)
		statsLbl.TextSize = 11
		statsLbl.TextXAlignment = Enum.TextXAlignment.Left
		statsLbl.Parent = statsBox
	end
end

local function renderEquipmentsTab(parent: ScrollingFrame)
	for idx, def in ipairs(EquipmentConfig.Pool) do
		local entry = equipById[def.Id]
		local discovered = entry ~= nil and entry.Discovered == true
		local obtainCount = if entry then entry.ObtainCount else 0

		local card = Instance.new("Frame")
		card.Name = `Equip_{def.Id}`
		card.LayoutOrder = idx
		card.BackgroundColor3 = if discovered then Color3.fromRGB(30, 34, 52) else Color3.fromRGB(22, 24, 34)
		card.BorderSizePixel = 0
		card.Parent = parent
		addCorner(card, 12)
		addStroke(
			card,
			if discovered then def.AccentColor else Color3.fromRGB(56, 62, 82),
			if discovered then 1.6 else 1.2,
			if discovered then 0.12 else 0.45
		)

		local iconBox = Instance.new("TextLabel")
		iconBox.Position = UDim2.new(0, 12, 0, 12)
		iconBox.Size = UDim2.new(0, 48, 0, 48)
		iconBox.BackgroundColor3 = if discovered then Color3.fromRGB(40, 44, 68) else Color3.fromRGB(30, 32, 42)
		iconBox.BorderSizePixel = 0
		iconBox.Font = Enum.Font.GothamBlack
		iconBox.Text = if discovered then def.Icon else "?"
		iconBox.TextColor3 = if discovered then def.AccentColor else Color3.fromRGB(96, 104, 126)
		iconBox.TextSize = if discovered then 11 else 22
		iconBox.Parent = card
		addCorner(iconBox, 10)
		addStroke(iconBox, if discovered then def.AccentColor else Color3.fromRGB(70, 76, 98), 1.4, 0.25)

		local nameLbl = Instance.new("TextLabel")
		nameLbl.BackgroundTransparency = 1
		nameLbl.Position = UDim2.new(0, 70, 0, 12)
		nameLbl.Size = UDim2.new(1, -150, 0, 22)
		nameLbl.Font = Enum.Font.GothamBlack
		nameLbl.Text = if discovered then def.Name else "???（未获得装备）"
		nameLbl.TextColor3 = if discovered then Color3.fromRGB(248, 250, 255) else Color3.fromRGB(122, 130, 154)
		nameLbl.TextSize = 15
		nameLbl.TextXAlignment = Enum.TextXAlignment.Left
		nameLbl.Parent = card

		local tagNames: { string } = {}
		for _, tag in ipairs(def.Tags) do
			table.insert(tagNames, EquipmentConfig.TagDisplayNames[tag] or tag)
		end
		local syns = CodexConfig.GetSynergiesForEquipment(def.Id)
		local synNames: { string } = {}
		for _, s in ipairs(syns) do
			table.insert(synNames, s.Name)
		end
		local synStr = if #synNames > 0 then ` · 流派:{table.concat(synNames, "/")}` else ""

		local metaLbl = Instance.new("TextLabel")
		metaLbl.BackgroundTransparency = 1
		metaLbl.Position = UDim2.new(0, 70, 0, 35)
		metaLbl.Size = UDim2.new(1, -150, 0, 18)
		metaLbl.Font = Enum.Font.GothamBold
		metaLbl.Text = `{def.Rarity} · {table.concat(tagNames, "/")}{synStr}`
		metaLbl.TextColor3 = if discovered then (EquipmentConfig.RarityColors[def.Rarity] or def.AccentColor) else Color3.fromRGB(108, 116, 138)
		metaLbl.TextSize = 10
		metaLbl.TextXAlignment = Enum.TextXAlignment.Left
		metaLbl.TextTruncate = Enum.TextTruncate.AtEnd
		metaLbl.Parent = card

		local countPill = Instance.new("TextLabel")
		countPill.AnchorPoint = Vector2.new(1, 0)
		countPill.Position = UDim2.new(1, -12, 0, 14)
		countPill.Size = UDim2.new(0, 72, 0, 22)
		countPill.BackgroundColor3 = Color3.fromRGB(34, 48, 68)
		countPill.BorderSizePixel = 0
		countPill.Font = Enum.Font.GothamBold
		countPill.Text = if discovered then `获得: {obtainCount}次` else "未发现"
		countPill.TextColor3 = if discovered then Color3.fromRGB(168, 220, 255) else Color3.fromRGB(122, 130, 152)
		countPill.TextSize = 10
		countPill.Parent = card
		addCorner(countPill, 7)

		local descLbl = Instance.new("TextLabel")
		descLbl.BackgroundTransparency = 1
		descLbl.Position = UDim2.new(0, 12, 0, 68)
		descLbl.Size = UDim2.new(1, -24, 0, 36)
		descLbl.Font = Enum.Font.GothamMedium
		descLbl.Text = if discovered then def.Description else "在局内装备商店中首次购买获得后解锁该装备图鉴。"
		descLbl.TextColor3 = if discovered then Color3.fromRGB(186, 198, 226) else Color3.fromRGB(110, 118, 140)
		descLbl.TextSize = 11
		descLbl.TextWrapped = true
		descLbl.TextXAlignment = Enum.TextXAlignment.Left
		descLbl.TextYAlignment = Enum.TextYAlignment.Top
		descLbl.Parent = card

		local fxBox = Instance.new("Frame")
		fxBox.AnchorPoint = Vector2.new(0.5, 1)
		fxBox.Position = UDim2.new(0.5, 0, 1, -10)
		fxBox.Size = UDim2.new(1, -24, 0, 28)
		fxBox.BackgroundColor3 = Color3.fromRGB(18, 22, 34)
		fxBox.BorderSizePixel = 0
		fxBox.Parent = card
		addCorner(fxBox, 7)

		local fxLbl = Instance.new("TextLabel")
		fxLbl.BackgroundTransparency = 1
		fxLbl.Position = UDim2.new(0, 8, 0, 0)
		fxLbl.Size = UDim2.new(1, -16, 1, 0)
		fxLbl.Font = Enum.Font.GothamBold
		fxLbl.Text = if discovered then def.EffectText else "属性效果：???"
		fxLbl.TextColor3 = if discovered then Color3.fromRGB(255, 224, 126) else Color3.fromRGB(104, 112, 134)
		fxLbl.TextSize = 11
		fxLbl.TextXAlignment = Enum.TextXAlignment.Left
		fxLbl.TextTruncate = Enum.TextTruncate.AtEnd
		fxLbl.Parent = fxBox
	end
end

local function renderSynergiesTab(parent: ScrollingFrame)
	for idx, def in ipairs(SynergyConfig.List) do
		local entry = synergyById[def.Id]
		local discovered = entry ~= nil and entry.Discovered == true
		local activations = if entry then entry.ActivationCount else 0

		local card = Instance.new("Frame")
		card.Name = `Synergy_{def.Id}`
		card.LayoutOrder = idx
		card.BackgroundColor3 = if discovered then Color3.fromRGB(30, 34, 52) else Color3.fromRGB(22, 24, 34)
		card.BorderSizePixel = 0
		card.Parent = parent
		addCorner(card, 12)
		addStroke(
			card,
			if discovered then def.AccentColor else Color3.fromRGB(56, 62, 82),
			if discovered then 1.8 else 1.2,
			if discovered then 0.1 else 0.45
		)

		local iconBox = Instance.new("TextLabel")
		iconBox.Position = UDim2.new(0, 12, 0, 12)
		iconBox.Size = UDim2.new(0, 48, 0, 48)
		iconBox.BackgroundColor3 = if discovered then Color3.fromRGB(40, 44, 68) else Color3.fromRGB(30, 32, 42)
		iconBox.BorderSizePixel = 0
		iconBox.Font = Enum.Font.GothamBlack
		iconBox.Text = if discovered then (EquipmentConfig.TagDisplayNames[def.Tag] or def.Tag) else "?"
		iconBox.TextColor3 = if discovered then def.AccentColor else Color3.fromRGB(96, 104, 126)
		iconBox.TextSize = if discovered then 14 else 22
		iconBox.Parent = card
		addCorner(iconBox, 10)
		addStroke(iconBox, if discovered then def.AccentColor else Color3.fromRGB(70, 76, 98), 1.4, 0.25)

		local nameLbl = Instance.new("TextLabel")
		nameLbl.BackgroundTransparency = 1
		nameLbl.Position = UDim2.new(0, 70, 0, 12)
		nameLbl.Size = UDim2.new(1, -150, 0, 22)
		nameLbl.Font = Enum.Font.GothamBlack
		nameLbl.Text = if discovered then def.Name else "???（未激活流派）"
		nameLbl.TextColor3 = if discovered then Color3.fromRGB(248, 250, 255) else Color3.fromRGB(122, 130, 154)
		nameLbl.TextSize = 16
		nameLbl.TextXAlignment = Enum.TextXAlignment.Left
		nameLbl.Parent = card

		local condLbl = Instance.new("TextLabel")
		condLbl.BackgroundTransparency = 1
		condLbl.Position = UDim2.new(0, 70, 0, 35)
		condLbl.Size = UDim2.new(1, -150, 0, 18)
		condLbl.Font = Enum.Font.GothamBold
		local tagName = EquipmentConfig.TagDisplayNames[def.Tag] or def.Tag
		condLbl.Text = `激活条件：{def.RequiredCount} 件【{tagName}】装备`
		condLbl.TextColor3 = if discovered then def.AccentColor else Color3.fromRGB(108, 116, 138)
		condLbl.TextSize = 11
		condLbl.TextXAlignment = Enum.TextXAlignment.Left
		condLbl.Parent = card

		local actPill = Instance.new("TextLabel")
		actPill.AnchorPoint = Vector2.new(1, 0)
		actPill.Position = UDim2.new(1, -12, 0, 14)
		actPill.Size = UDim2.new(0, 72, 0, 22)
		actPill.BackgroundColor3 = Color3.fromRGB(48, 36, 68)
		actPill.BorderSizePixel = 0
		actPill.Font = Enum.Font.GothamBold
		actPill.Text = if discovered then `激活: {activations}次` else "未激活"
		actPill.TextColor3 = if discovered then Color3.fromRGB(214, 184, 255) else Color3.fromRGB(122, 130, 152)
		actPill.TextSize = 10
		actPill.Parent = card
		addCorner(actPill, 7)

		local effLbl = Instance.new("TextLabel")
		effLbl.BackgroundTransparency = 1
		effLbl.Position = UDim2.new(0, 12, 0, 68)
		effLbl.Size = UDim2.new(1, -24, 0, 34)
		effLbl.Font = Enum.Font.GothamMedium
		effLbl.Text = if discovered then def.Description else "在单局中凑齐对应标签装备激活该流派后解锁。"
		effLbl.TextColor3 = if discovered then Color3.fromRGB(186, 198, 226) else Color3.fromRGB(110, 118, 140)
		effLbl.TextSize = 11
		effLbl.TextWrapped = true
		effLbl.TextXAlignment = Enum.TextXAlignment.Left
		effLbl.TextYAlignment = Enum.TextYAlignment.Top
		effLbl.Parent = card

		local linkedEqs = CodexConfig.GetEquipmentsForSynergy(def.Id)
		local eqNames: { string } = {}
		for _, eq in ipairs(linkedEqs) do
			table.insert(eqNames, eq.Name)
		end

		local relBox = Instance.new("Frame")
		relBox.AnchorPoint = Vector2.new(0.5, 1)
		relBox.Position = UDim2.new(0.5, 0, 1, -10)
		relBox.Size = UDim2.new(1, -24, 0, 28)
		relBox.BackgroundColor3 = Color3.fromRGB(18, 22, 34)
		relBox.BorderSizePixel = 0
		relBox.Parent = card
		addCorner(relBox, 7)

		local relLbl = Instance.new("TextLabel")
		relLbl.BackgroundTransparency = 1
		relLbl.Position = UDim2.new(0, 8, 0, 0)
		relLbl.Size = UDim2.new(1, -16, 1, 0)
		relLbl.Font = Enum.Font.GothamBold
		relLbl.Text = `关联装备：{if #eqNames > 0 then table.concat(eqNames, "、") else "暂无"}`
		relLbl.TextColor3 = if discovered then Color3.fromRGB(255, 224, 126) else Color3.fromRGB(104, 112, 134)
		relLbl.TextSize = 11
		relLbl.TextXAlignment = Enum.TextXAlignment.Left
		relLbl.Parent = relBox
	end
end

local function refreshUI()
	local unlockedCount, unclaimedCount = countUnclaimedAndUnlocked()

	if toggleButton then
		toggleButton.Visible = canShowTopPill and not isInLobbyMode
	end
	if toggleSubLabel then
		if unclaimedCount > 0 then
			toggleSubLabel.Text = `待领奖励: {unclaimedCount} 项！`
			toggleSubLabel.TextColor3 = Color3.fromRGB(255, 224, 96)
		else
			toggleSubLabel.Text = `成就 {unlockedCount}/{#AchievementConfig.List}`
			toggleSubLabel.TextColor3 = Color3.fromRGB(190, 212, 255)
		end
	end

	if modalGemsLabel then
		modalGemsLabel.Text = `💎 永久宝石: {currentGems}`
	end
	if modalReadOnlyLabel then
		modalReadOnlyLabel.Visible = not profileWritable
	end

	for tId, btn in pairs(tabButtons) do
		local isSel = (tId == activeTab)
		btn.BackgroundColor3 = if isSel then Color3.fromRGB(64, 118, 214) else Color3.fromRGB(30, 36, 56)
		btn.TextColor3 = if isSel then Color3.fromRGB(255, 255, 255) else Color3.fromRGB(174, 188, 220)
	end

	if isModalOpen and contentScroll then
		clearContentCards()
		if activeTab == "Achievements" then
			renderAchievementsTab(contentScroll)
		elseif activeTab == "Monsters" then
			renderMonstersTab(contentScroll)
		elseif activeTab == "Equipments" then
			renderEquipmentsTab(contentScroll)
		else
			renderSynergiesTab(contentScroll)
		end
	end
end

local function setModalOpen(open: boolean)
	isModalOpen = open
	if backdropFrame then
		backdropFrame.Visible = open
	end
	if playerGuiRef then
		if open then
			playerGuiRef:SetAttribute(ACTIVE_MODAL_ATTR, "Codex")
		elseif playerGuiRef:GetAttribute(ACTIVE_MODAL_ATTR) == "Codex" then
			playerGuiRef:SetAttribute(ACTIVE_MODAL_ATTR, "")
		end
	end
	if open and codexActionRemote then
		codexActionRemote:FireServer("RequestSync")
	end
	refreshUI()
end

local function buildUI(playerGui: PlayerGui)
	local existing = playerGui:FindFirstChild("ArenaGear_AchievementCodexUI")
	if existing then
		existing:Destroy()
	end

	local gui = Instance.new("ScreenGui")
	gui.Name = "ArenaGear_AchievementCodexUI"
	gui.ResetOnSpawn = false
	gui.IgnoreGuiInset = true
	gui.DisplayOrder = 26
	gui.Parent = playerGui
	screenGui = gui

	-- Floating top-right toggle pill (Idle / Ended; N hotkey works anytime)
	local tBtn = Instance.new("TextButton")
	tBtn.Name = "CodexToggleButton"
	tBtn.BackgroundColor3 = Color3.fromRGB(42, 34, 24)
	tBtn.BorderSizePixel = 0
	tBtn.AutoButtonColor = true
	tBtn.Text = ""
	tBtn.Visible = false
	tBtn.Parent = gui
	addCorner(tBtn, 12)
	addStroke(tBtn, Color3.fromRGB(246, 198, 78), 2, 0.1)
	toggleButton = tBtn

	local tTitle = Instance.new("TextLabel")
	tTitle.BackgroundTransparency = 1
	tTitle.Position = UDim2.new(0, 10, 0, 5)
	tTitle.Size = UDim2.new(1, -20, 0, 18)
	tTitle.Font = Enum.Font.GothamBlack
	tTitle.Text = "📖 图鉴成就 (N)"
	tTitle.TextColor3 = Color3.fromRGB(255, 224, 114)
	tTitle.TextSize = 13
	tTitle.Parent = tBtn

	local tSub = Instance.new("TextLabel")
	tSub.BackgroundTransparency = 1
	tSub.Position = UDim2.new(0, 10, 0, 23)
	tSub.Size = UDim2.new(1, -20, 0, 15)
	tSub.Font = Enum.Font.GothamBold
	tSub.Text = "成就 0/20"
	tSub.TextColor3 = Color3.fromRGB(190, 212, 255)
	tSub.TextSize = 11
	tSub.Parent = tBtn
	toggleSubLabel = tSub

	tBtn.Activated:Connect(function()
		setModalOpen(not isModalOpen)
	end)

	-- Throttled bottom unlock toast
	local toast = Instance.new("Frame")
	toast.Name = "AchievementUnlockToast"
	toast.AnchorPoint = Vector2.new(0.5, 1)
	toast.Position = UDim2.new(0.5, 0, 1, -24)
	toast.Size = UDim2.new(0, 380, 0, 56)
	toast.BackgroundColor3 = Color3.fromRGB(30, 26, 46)
	toast.BackgroundTransparency = 0.08
	toast.BorderSizePixel = 0
	toast.Visible = false
	toast.ZIndex = 10
	toast.Parent = gui
	addCorner(toast, 12)
	addStroke(toast, Color3.fromRGB(255, 208, 76), 2, 0.08)
	toastFrame = toast

	local toastT = Instance.new("TextLabel")
	toastT.BackgroundTransparency = 1
	toastT.Position = UDim2.new(0, 14, 0, 7)
	toastT.Size = UDim2.new(1, -28, 0, 22)
	toastT.Font = Enum.Font.GothamBlack
	toastT.Text = ""
	toastT.TextColor3 = Color3.fromRGB(255, 226, 110)
	toastT.TextSize = 15
	toastT.ZIndex = 11
	toastT.Parent = toast
	toastTitleLabel = toastT

	local toastS = Instance.new("TextLabel")
	toastS.BackgroundTransparency = 1
	toastS.Position = UDim2.new(0, 14, 0, 30)
	toastS.Size = UDim2.new(1, -28, 0, 18)
	toastS.Font = Enum.Font.GothamMedium
	toastS.Text = ""
	toastS.TextColor3 = Color3.fromRGB(216, 226, 248)
	toastS.TextSize = 12
	toastS.ZIndex = 11
	toastS.Parent = toast
	toastSubLabel = toastS

	-- Modal backdrop & card (Active = true prevents PC/mobile touch & camera drag pass-through)
	local backdrop = Instance.new("Frame")
	backdrop.Name = "CodexModalBackdrop"
	backdrop.Size = UDim2.fromScale(1, 1)
	backdrop.BackgroundColor3 = Color3.fromRGB(6, 8, 16)
	backdrop.BackgroundTransparency = 0.34
	backdrop.BorderSizePixel = 0
	backdrop.Active = true
	backdrop.Visible = false
	backdrop.Parent = gui
	backdropFrame = backdrop

	local card = Instance.new("Frame")
	card.Name = "CodexModalCard"
	card.AnchorPoint = Vector2.new(0.5, 0.5)
	card.Position = UDim2.fromScale(0.5, 0.5)
	card.BackgroundColor3 = Color3.fromRGB(18, 22, 36)
	card.BorderSizePixel = 0
	card.Active = true
	card.Parent = backdrop
	addCorner(card, 16)
	addStroke(card, Color3.fromRGB(246, 198, 78), 2.2, 0.1)
	modalCard = card

	local title = Instance.new("TextLabel")
	title.BackgroundTransparency = 1
	title.Position = UDim2.new(0, 20, 0, 14)
	title.Size = UDim2.new(0.55, -20, 0, 28)
	title.Font = Enum.Font.GothamBlack
	title.Text = "图鉴与成就 · CODEX"
	title.TextColor3 = Color3.fromRGB(255, 224, 114)
	title.TextSize = 21
	title.TextXAlignment = Enum.TextXAlignment.Left
	title.Parent = card

	local gemsPill = Instance.new("TextLabel")
	gemsPill.AnchorPoint = Vector2.new(1, 0)
	gemsPill.Position = UDim2.new(1, -60, 0, 14)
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

	-- 4-Tab Bar
	local tabBar = Instance.new("Frame")
	tabBar.Name = "TabBar"
	tabBar.BackgroundTransparency = 1
	tabBar.Position = UDim2.new(0, 18, 0, 52)
	tabBar.Size = UDim2.new(1, -36, 0, 34)
	tabBar.Parent = card

	local tabLayout = Instance.new("UIListLayout")
	tabLayout.FillDirection = Enum.FillDirection.Horizontal
	tabLayout.Padding = UDim.new(0, 8)
	tabLayout.Parent = tabBar

	local tabs: { { Id: TabId, Label: string } } = {
		{ Id = "Achievements", Label = `成就 ({#AchievementConfig.List})` },
		{ Id = "Monsters", Label = `怪物 ({#CodexConfig.Monsters})` },
		{ Id = "Equipments", Label = `装备 ({#EquipmentConfig.Pool})` },
		{ Id = "Synergies", Label = `流派 ({#SynergyConfig.List})` },
	}

	for _, tabInfo in ipairs(tabs) do
		local tb = Instance.new("TextButton")
		tb.Name = `Tab_{tabInfo.Id}`
		tb.Size = UDim2.new(0.25, -6, 1, 0)
		tb.BackgroundColor3 = Color3.fromRGB(30, 36, 56)
		tb.BorderSizePixel = 0
		tb.Font = Enum.Font.GothamBlack
		tb.Text = tabInfo.Label
		tb.TextColor3 = Color3.fromRGB(174, 188, 220)
		tb.TextSize = 13
		tb.Parent = tabBar
		addCorner(tb, 9)
		tb.Activated:Connect(function()
			activeTab = tabInfo.Id
			refreshUI()
		end)
		tabButtons[tabInfo.Id] = tb
	end

	local roBanner = Instance.new("TextLabel")
	roBanner.BackgroundTransparency = 1
	roBanner.Position = UDim2.new(0, 20, 0, 90)
	roBanner.Size = UDim2.new(1, -40, 0, 16)
	roBanner.Font = Enum.Font.GothamBold
	roBanner.Text = "⚠ 当前为只读降级档案（未连接存档服务），成就宝石奖励暂不可领取"
	roBanner.TextColor3 = Color3.fromRGB(255, 204, 118)
	roBanner.TextSize = 11
	roBanner.TextXAlignment = Enum.TextXAlignment.Left
	roBanner.Visible = false
	roBanner.Parent = card
	modalReadOnlyLabel = roBanner

	local scroll = Instance.new("ScrollingFrame")
	scroll.Name = "CodexContentScroll"
	scroll.BackgroundTransparency = 1
	scroll.BorderSizePixel = 0
	scroll.Active = true
	scroll.ScrollingDirection = Enum.ScrollingDirection.Y
	scroll.ElasticBehavior = Enum.ElasticBehavior.WhenScrollable
	scroll.Position = UDim2.new(0, 18, 0, 110)
	scroll.Size = UDim2.new(1, -36, 1, -148)
	scroll.ScrollBarThickness = 5
	scroll.ScrollBarImageColor3 = Color3.fromRGB(130, 146, 194)
	scroll.CanvasSize = UDim2.new(0, 0, 0, 420)
	scroll.AutomaticCanvasSize = Enum.AutomaticSize.Y
	scroll.Parent = card
	contentScroll = scroll

	local grid = Instance.new("UIGridLayout")
	grid.CellPadding = UDim2.new(0, 12, 0, 10)
	grid.SortOrder = Enum.SortOrder.LayoutOrder
	grid.Parent = scroll
	contentGrid = grid

	local fb = Instance.new("TextLabel")
	fb.BackgroundTransparency = 1
	fb.Position = UDim2.new(0, 20, 1, -32)
	fb.Size = UDim2.new(1, -40, 0, 22)
	fb.Font = Enum.Font.GothamBold
	fb.Text = ""
	fb.TextColor3 = Color3.fromRGB(132, 248, 174)
	fb.TextSize = 12
	fb.TextXAlignment = Enum.TextXAlignment.Center
	fb.Parent = card
	feedbackLabel = fb

	applyResponsiveLayout()
	refreshUI()
end

local function handleSync(payload: CodexConfig.CodexAchievementSyncPayload)
	currentGems = math.max(0, math.floor(payload.Gems or 0))
	profileWritable = payload.ProfileWritable == true

	table.clear(achById)
	if typeof(payload.Achievements) == "table" then
		for _, item in ipairs(payload.Achievements) do
			achById[item.Id] = item
		end
	end

	table.clear(monsterById)
	if typeof(payload.Monsters) == "table" then
		for _, item in ipairs(payload.Monsters) do
			monsterById[item.MonsterId] = item
		end
	end

	table.clear(equipById)
	if typeof(payload.Equipments) == "table" then
		for _, item in ipairs(payload.Equipments) do
			equipById[item.EquipmentId] = item
		end
	end

	table.clear(synergyById)
	if typeof(payload.Synergies) == "table" then
		for _, item in ipairs(payload.Synergies) do
			synergyById[item.SynergyId] = item
		end
	end

	refreshUI()
end

local function handleClaimStatus(payload: AchievementConfig.AchievementClaimStatusPayload)
	if payload.Status ~= "Pending" then
		localPendingClaims[payload.AchievementId] = nil
	end
	if typeof(payload.GemsBalance) == "number" then
		currentGems = math.max(0, math.floor(payload.GemsBalance))
	end
	local entry = achById[payload.AchievementId]
	if entry then
		entry.ClaimStatus = payload.Status
		if payload.Status == "Saved" then
			entry.RewardClaimed = true
		end
	end
	showFeedback(payload.Message, payload.Status == "Saved" or payload.Status == "Pending")
	refreshUI()
end

local function onServerEvent(payload: any)
	if typeof(payload) ~= "table" then
		return
	end

	if payload.Type == "LobbySync" then
		local gs = payload.GameState
		isInLobbyMode = (gs == "Lobby" or gs == "LoadingProfile" or gs == "StartingRun" or gs == "ReturningToLobby")
		canShowTopPill = (gs ~= "ActiveRun" and gs ~= "StartingRun")
		if typeof(payload.Gems) == "number" then
			currentGems = math.max(0, math.floor(payload.Gems))
		end
		refreshUI()
	elseif payload.Type == "CodexAchievementSync" then
		handleSync(payload :: CodexConfig.CodexAchievementSyncPayload)
	elseif payload.Type == "AchievementUnlocked" then
		showUnlockToast(payload :: AchievementConfig.AchievementUnlockedToastPayload)
	elseif payload.Type == "AchievementClaimStatus" then
		handleClaimStatus(payload :: AchievementConfig.AchievementClaimStatusPayload)
	elseif payload.Type == "RunSync" then
		local nextShow = payload.RunStatus ~= "Active"
		if nextShow ~= canShowTopPill then
			canShowTopPill = nextShow
			refreshUI()
		end
	elseif payload.Type == "CharacterSync" or payload.Type == "WeaponSync" then
		if typeof(payload.Gems) == "number" then
			currentGems = math.max(0, math.floor(payload.Gems))
			refreshUI()
		end
	elseif payload.Type == "RunRewardStatus" then
		if typeof(payload.GemsBalance) == "number" then
			currentGems = math.max(0, math.floor(payload.GemsBalance))
			refreshUI()
		end
	end
end

function AchievementCodexUIController.Init()
	if isInitialized then
		return
	end
	isInitialized = true

	local playerGui = localPlayer:WaitForChild("PlayerGui") :: PlayerGui
	playerGuiRef = playerGui
	buildUI(playerGui)

	local function applyRequestedCodexTab()
		local reqTab = playerGui:GetAttribute("ArenaGear_CodexRequestedTab")
		if reqTab == "Achievements" or reqTab == "Monsters" or reqTab == "Equipments" or reqTab == "Synergies" then
			activeTab = reqTab :: TabId
		end
	end

	-- 3-way mutual exclusion & Lobby dock trigger (supports deep-linking to specific Codex tab)
	playerGui:GetAttributeChangedSignal(ACTIVE_MODAL_ATTR):Connect(function()
		local active = playerGui:GetAttribute(ACTIVE_MODAL_ATTR)
		if active == "Codex" then
			applyRequestedCodexTab()
			if not isModalOpen then
				setModalOpen(true)
			else
				refreshUI()
			end
		elseif isModalOpen then
			isModalOpen = false
			if backdropFrame then
				backdropFrame.Visible = false
			end
		end
	end)

	playerGui:GetAttributeChangedSignal("ArenaGear_CodexRequestedTab"):Connect(function()
		if isModalOpen then
			applyRequestedCodexTab()
			refreshUI()
		end
	end)

	local camera = workspace.CurrentCamera
	if camera then
		viewportConn = camera:GetPropertyChangedSignal("ViewportSize"):Connect(applyResponsiveLayout)
	end

	-- Conflict-free hotkey N (B is already bound to ShopUIController)
	UserInputService.InputBegan:Connect(function(input: InputObject, gameProcessed: boolean)
		if gameProcessed then
			return
		end
		if input.KeyCode == Enum.KeyCode.N then
			setModalOpen(not isModalOpen)
		elseif input.KeyCode == Enum.KeyCode.Escape and isModalOpen then
			setModalOpen(false)
		end
	end)

	task.spawn(function()
		local remotesFolder = ReplicatedStorage:WaitForChild(CodexConfig.Remotes.FolderName)
		local eventsRemote = remotesFolder:WaitForChild(CodexConfig.Remotes.CodexEventsRemoteName) :: RemoteEvent
		eventsRemote.OnClientEvent:Connect(onServerEvent)

		local actionRemote = remotesFolder:WaitForChild(CodexConfig.Remotes.CodexActionRemoteName) :: RemoteEvent
		codexActionRemote = actionRemote
		actionRemote:FireServer("RequestSync")
	end)

	print("[AchievementCodexUIController] Initialized (4-tab Codex & Achievements modal, hotkey N, 3-way modal mutex)")
end

return AchievementCodexUIController

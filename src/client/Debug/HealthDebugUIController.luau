--!strict
--[[
	HealthDebugUIController.luau
	Standalone, toggleable temporary character Health / MaxHealth debug HUD for Stage 5 testing.

	Behavior:
	- Controlled by ReplicatedStorage.Shared.Debug.DebugConfig.ShowHealthDebugHUD.
	- Reads Humanoid.Health and Humanoid.MaxHealth directly (zero changes to damage/stat logic).
	- Updates live on damage, heal, MaxHealth changes (VitalityGem / MaxHealthUp), death, and respawn.
	- Compact bottom-left bar on PC; automatically lifts above the virtual thumbstick on mobile screens.
	- DisplayOrder = 5 so ShopUI (10) and Level-Up UI (20) are never obscured.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")

local SharedFolder = ReplicatedStorage:WaitForChild("Shared")
local DebugSharedFolder = SharedFolder:WaitForChild("Debug")
local DebugConfig = require(DebugSharedFolder:WaitForChild("DebugConfig") :: ModuleScript)

local HealthDebugUIController = {}

local isInitialized = false
local isEnabled = DebugConfig.ShowHealthDebugHUD

-- UI References
local screenGui: ScreenGui? = nil
local containerFrame: Frame? = nil
local fillBar: Frame? = nil
local valueLabel: TextLabel? = nil

-- Active Character / Humanoid Connections (cleaned on respawn/removal)
local humanoidConnections: { RBXScriptConnection } = {}
local boundHumanoid: Humanoid? = nil
local characterBindToken = 0

local function disconnectHumanoid()
	for _, conn in ipairs(humanoidConnections) do
		conn:Disconnect()
	end
	table.clear(humanoidConnections)
	boundHumanoid = nil
end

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

local function isCompactTouchLayout(): boolean
	local cam = workspace.CurrentCamera
	local isSmallScreen = if cam then (cam.ViewportSize.X <= 820 or cam.ViewportSize.Y <= 520) else false
	return UserInputService.TouchEnabled and (not UserInputService.KeyboardEnabled or isSmallScreen)
end

local function applyResponsiveLayout()
	if not containerFrame then
		return
	end
	local cfg = DebugConfig.HealthDebugUI
	if isCompactTouchLayout() then
		containerFrame.Size = cfg.MobileSize
		containerFrame.Position = cfg.MobilePosition
	else
		containerFrame.Size = cfg.PCSize
		containerFrame.Position = cfg.PCPosition
	end
end

local function refreshHealthDisplay(health: number, maxHealth: number, instant: boolean?)
	local safeMax = math.max(1, maxHealth)
	local safeCur = math.clamp(health, 0, safeMax)
	local ratio = math.clamp(safeCur / safeMax, 0, 1)

	local cfg = DebugConfig.HealthDebugUI
	local barColor = if ratio > 0.5
		then cfg.HighHealthColor
		elseif ratio > 0.25 then cfg.MidHealthColor
		else cfg.LowHealthColor

	if valueLabel then
		local curText = math.floor(safeCur + 0.5)
		local maxText = math.floor(safeMax + 0.5)
		valueLabel.Text = `HP  {curText} / {maxText}`
	end

	if fillBar then
		local targetSize = UDim2.new(ratio, 0, 1, 0)
		if instant then
			fillBar.Size = targetSize
			fillBar.BackgroundColor3 = barColor
		else
			TweenService:Create(
				fillBar,
				TweenInfo.new(0.14, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
				{ Size = targetSize, BackgroundColor3 = barColor }
			):Play()
		end
	end
end

local function bindCharacter(character: Model)
	disconnectHumanoid()
	characterBindToken += 1
	local myToken = characterBindToken

	local humanoid = character:FindFirstChildOfClass("Humanoid") or character:WaitForChild("Humanoid", 10)
	if characterBindToken ~= myToken or not character.Parent or not humanoid or not humanoid:IsA("Humanoid") then
		return
	end

	boundHumanoid = humanoid
	refreshHealthDisplay(humanoid.Health, humanoid.MaxHealth, true)

	table.insert(humanoidConnections, humanoid.HealthChanged:Connect(function(newHealth: number)
		if boundHumanoid == humanoid then
			refreshHealthDisplay(newHealth, humanoid.MaxHealth, false)
		end
	end))

	table.insert(humanoidConnections, humanoid:GetPropertyChangedSignal("Health"):Connect(function()
		if boundHumanoid == humanoid then
			refreshHealthDisplay(humanoid.Health, humanoid.MaxHealth, false)
		end
	end))

	table.insert(humanoidConnections, humanoid:GetPropertyChangedSignal("MaxHealth"):Connect(function()
		if boundHumanoid == humanoid then
			refreshHealthDisplay(humanoid.Health, humanoid.MaxHealth, false)
		end
	end))

	table.insert(humanoidConnections, humanoid.Died:Connect(function()
		if boundHumanoid == humanoid then
			refreshHealthDisplay(0, humanoid.MaxHealth, false)
		end
	end))
end

local function buildUI(playerGui: PlayerGui)
	local existing = playerGui:FindFirstChild("ArenaGear_HealthDebugUI")
	if existing then
		existing:Destroy()
	end

	local gui = Instance.new("ScreenGui")
	gui.Name = "ArenaGear_HealthDebugUI"
	gui.ResetOnSpawn = false
	gui.IgnoreGuiInset = false
	gui.DisplayOrder = DebugConfig.HealthDebugUI.DisplayOrder
	gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	gui.Enabled = isEnabled
	gui.Parent = playerGui
	screenGui = gui

	local container = Instance.new("Frame")
	container.Name = "HealthDebugContainer"
	container.AnchorPoint = Vector2.new(0, 1)
	container.BackgroundColor3 = Color3.fromRGB(26, 36, 52)
	container.BackgroundTransparency = 0.12
	container.Parent = gui
	addCorner(container, 12)
	addStroke(container, Color3.fromRGB(244, 96, 118), 2)
	containerFrame = container

	local pad = Instance.new("UIPadding")
	pad.PaddingLeft = UDim.new(0, 6)
	pad.PaddingRight = UDim.new(0, 6)
	pad.PaddingTop = UDim.new(0, 6)
	pad.PaddingBottom = UDim.new(0, 6)
	pad.Parent = container

	local track = Instance.new("Frame")
	track.Name = "HealthTrack"
	track.Size = UDim2.fromScale(1, 1)
	track.BackgroundColor3 = Color3.fromRGB(18, 24, 36)
	track.ClipsDescendants = true
	track.Parent = container
	addCorner(track, 8)
	addStroke(track, Color3.fromRGB(54, 72, 96), 1.4)

	local fill = Instance.new("Frame")
	fill.Name = "HealthFill"
	fill.Size = UDim2.fromScale(1, 1)
	fill.BackgroundColor3 = DebugConfig.HealthDebugUI.HighHealthColor
	fill.BorderSizePixel = 0
	fill.Parent = track
	addCorner(fill, 8)
	fillBar = fill

	local label = Instance.new("TextLabel")
	label.Name = "HealthText"
	label.BackgroundTransparency = 1
	label.Size = UDim2.fromScale(1, 1)
	label.ZIndex = 2
	label.Font = Enum.Font.FredokaOne
	label.Text = "HP  100 / 100"
	label.TextScaled = true
	label.TextColor3 = Color3.new(1, 1, 1)
	label.Parent = track
	addStroke(label, Color3.fromRGB(16, 22, 32), 1.6)
	valueLabel = label

	applyResponsiveLayout()
end

function HealthDebugUIController.Init()
	if isInitialized then
		return
	end
	isInitialized = true

	-- Completely dormant when disabled via DebugConfig.ShowHealthDebugHUD = false
	if not DebugConfig.ShowHealthDebugHUD then
		return
	end

	local localPlayer = Players.LocalPlayer
	if not localPlayer then
		return
	end

	local playerGui = localPlayer:WaitForChild("PlayerGui") :: PlayerGui
	buildUI(playerGui)

	localPlayer.CharacterAdded:Connect(function(character: Model)
		task.spawn(bindCharacter, character)
	end)
	localPlayer.CharacterRemoving:Connect(function()
		disconnectHumanoid()
	end)

	if localPlayer.Character then
		task.spawn(bindCharacter, localPlayer.Character)
	end

	-- Re-adapt layout dynamically when switching resolutions or Device Emulator profiles
	local function bindCameraViewport(cam: Camera?)
		if cam then
			cam:GetPropertyChangedSignal("ViewportSize"):Connect(applyResponsiveLayout)
		end
	end
	bindCameraViewport(workspace.CurrentCamera)
	workspace:GetPropertyChangedSignal("CurrentCamera"):Connect(function()
		bindCameraViewport(workspace.CurrentCamera)
		applyResponsiveLayout()
	end)

	print("[HealthDebugUIController] Initialized (temporary bottom-left HP debug HUD, toggle in DebugConfig)")
end

function HealthDebugUIController.SetEnabled(enabled: boolean)
	isEnabled = enabled
	if screenGui then
		screenGui.Enabled = enabled
	end
end

return HealthDebugUIController

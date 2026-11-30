--!strict
--[[
	EnemyAttackEffectsController.luau
	Client-only lightweight visual feedback for enemy melee attacks and player hits.

	Features:
	- Reads replicated "AttackState" attributes on "Enemy" tagged models (zero RemoteEvent changes).
	- Windup: subtle body swell telegraph + amber warning ring.
	- Strike: snap-back + brief crimson melee impact ring.
	- Player hit: subtle red screen-edge flash when LocalPlayer's Humanoid.Health decreases.
]]

local CollectionService = game:GetService("CollectionService")
local Debris = game:GetService("Debris")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")

local SharedFolder = ReplicatedStorage:WaitForChild("Shared")
local CombatSharedFolder = SharedFolder:WaitForChild("Combat")
local CombatConfig = require(CombatSharedFolder:WaitForChild("CombatConfig") :: ModuleScript)
local EnemyCombatConfig = require(CombatSharedFolder:WaitForChild("EnemyCombatConfig") :: ModuleScript)

local EnemyAttackEffectsController = {}

local isInitialized = false
local vfxFolder: Folder? = nil
local enemyConnections: { [Model]: { RBXScriptConnection } } = {}
local originalTorsoSizes: { [Model]: Vector3 } = {}
local hitFlashBorders: { Frame } = {}
local playerHumConns: { RBXScriptConnection } = {}
local lastKnownHealth = 0
local charBindToken = 0

local function ensureVfxFolder(): Folder
	if vfxFolder and vfxFolder.Parent then
		return vfxFolder
	end
	local existing = workspace:FindFirstChild("ArenaGear_ClientVFX")
	if existing and existing:IsA("Folder") then
		vfxFolder = existing
		return existing
	end
	local folder = Instance.new("Folder")
	folder.Name = "ArenaGear_ClientVFX"
	folder.Parent = workspace
	vfxFolder = folder
	return folder
end

local function spawnGroundPulse(pos: Vector3, startSize: Vector3, endSize: Vector3, color: Color3, duration: number)
	local ring = Instance.new("Part")
	ring.Name = "EnemyMeleePulse"
	ring.Shape = Enum.PartType.Cylinder
	ring.Size = startSize
	ring.CFrame = CFrame.new(pos.X, 0.12, pos.Z) * CFrame.Angles(0, 0, math.rad(90))
	ring.Color = color
	ring.Material = Enum.Material.Neon
	ring.Transparency = 0.35
	ring.Anchored = true
	ring.CanCollide = false
	ring.CanQuery = false
	ring.CanTouch = false
	ring.CastShadow = false
	ring.Parent = ensureVfxFolder()

	TweenService:Create(ring, TweenInfo.new(duration, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
		Size = endSize,
		Transparency = 1,
	}):Play()
	Debris:AddItem(ring, duration + 0.06)
end

local function disconnectEnemy(model: Model)
	local conns = enemyConnections[model]
	if conns then
		for _, c in ipairs(conns) do
			c:Disconnect()
		end
		enemyConnections[model] = nil
	end
	originalTorsoSizes[model] = nil
end

local function onEnemyAttackStateChanged(model: Model)
	if not model.Parent or model:GetAttribute("IsDead") == true then
		return
	end

	local state = model:GetAttribute("AttackState")
	local torso = model:FindFirstChild("Torso")
	local root = model:FindFirstChild("HumanoidRootPart") or model.PrimaryPart
	local vis = EnemyCombatConfig.Visuals

	if torso and torso:IsA("BasePart") then
		if not originalTorsoSizes[model] then
			originalTorsoSizes[model] = torso.Size
		end
		local baseSize = originalTorsoSizes[model]

		if state == "Windup" then
			TweenService:Create(
				torso,
				TweenInfo.new(EnemyCombatConfig.Melee.AttackWindup * 0.85, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
				{ Size = baseSize * vis.WindupScaleMultiplier }
			):Play()
			if root and root:IsA("BasePart") then
				spawnGroundPulse(
					root.Position,
					Vector3.new(0.12, 3.0, 3.0),
					Vector3.new(0.12, 6.4, 6.4),
					vis.WindupColor,
					EnemyCombatConfig.Melee.AttackWindup
				)
			end
		elseif state == "Strike" then
			TweenService:Create(
				torso,
				TweenInfo.new(vis.StrikeDuration, Enum.EasingStyle.Back, Enum.EasingDirection.Out),
				{ Size = baseSize }
			):Play()
			if root and root:IsA("BasePart") then
				spawnGroundPulse(
					root.Position,
					Vector3.new(0.14, 3.5, 3.5),
					Vector3.new(0.14, 9.6, 9.6),
					vis.StrikeRingColor,
					vis.StrikeDuration + 0.06
				)
			end
		elseif state == "Idle" then
			TweenService:Create(torso, TweenInfo.new(0.12, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
				Size = baseSize,
			}):Play()
		end
	end
end

local function bindEnemy(inst: Instance)
	if not inst:IsA("Model") then
		return
	end
	local model = inst :: Model
	if enemyConnections[model] then
		return
	end

	local conns: { RBXScriptConnection } = {}
	table.insert(conns, model:GetAttributeChangedSignal("AttackState"):Connect(function()
		onEnemyAttackStateChanged(model)
	end))
	table.insert(conns, model.Destroying:Connect(function()
		disconnectEnemy(model)
	end))

	enemyConnections[model] = conns
end

-- =============================================================================
-- Subtle Player Hit Feedback (Screen-Edge Red Flash)
-- =============================================================================

local function buildPlayerHitOverlay(playerGui: PlayerGui)
	local existing = playerGui:FindFirstChild("ArenaGear_HitFeedbackUI")
	if existing then
		existing:Destroy()
	end

	local gui = Instance.new("ScreenGui")
	gui.Name = "ArenaGear_HitFeedbackUI"
	gui.ResetOnSpawn = false
	gui.IgnoreGuiInset = true
	gui.DisplayOrder = 4 -- Beneath DebugHUD (5), ShopUI (10), ProgressionUI (20)
	gui.Parent = playerGui

	table.clear(hitFlashBorders)
	local edgeSpecs = {
		{ Pos = UDim2.new(0, 0, 0, 0), Size = UDim2.new(1, 0, 0, 18) }, -- Top
		{ Pos = UDim2.new(0, 0, 1, -18), Size = UDim2.new(1, 0, 0, 18) }, -- Bottom
		{ Pos = UDim2.new(0, 0, 0, 18), Size = UDim2.new(0, 18, 1, -36) }, -- Left
		{ Pos = UDim2.new(1, -18, 0, 18), Size = UDim2.new(0, 18, 1, -36) }, -- Right
	}
	for idx, spec in ipairs(edgeSpecs) do
		local bar = Instance.new("Frame")
		bar.Name = `HitEdge_{idx}`
		bar.Position = spec.Pos
		bar.Size = spec.Size
		bar.BackgroundColor3 = EnemyCombatConfig.Visuals.PlayerHitFlashColor
		bar.BackgroundTransparency = 1
		bar.BorderSizePixel = 0
		bar.Active = false
		bar.Parent = gui
		table.insert(hitFlashBorders, bar)
	end
end

local function triggerPlayerHitFlash()
	local vis = EnemyCombatConfig.Visuals
	for _, bar in ipairs(hitFlashBorders) do
		if bar.Parent then
			bar.BackgroundTransparency = vis.PlayerHitFlashMaxTransparency
			TweenService:Create(
				bar,
				TweenInfo.new(vis.PlayerHitFlashDuration, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
				{ BackgroundTransparency = 1 }
			):Play()
		end
	end
end

local function disconnectPlayerHumanoid()
	for _, c in ipairs(playerHumConns) do
		c:Disconnect()
	end
	table.clear(playerHumConns)
end

local function bindLocalCharacter(character: Model)
	disconnectPlayerHumanoid()
	charBindToken += 1
	local myToken = charBindToken

	local hum = character:FindFirstChildOfClass("Humanoid") or character:WaitForChild("Humanoid", 10)
	if charBindToken ~= myToken or not character.Parent or not hum or not hum:IsA("Humanoid") then
		return
	end

	lastKnownHealth = hum.Health
	table.insert(playerHumConns, hum.HealthChanged:Connect(function(newHealth: number)
		if newHealth < lastKnownHealth - 0.1 then
			triggerPlayerHitFlash()
		end
		lastKnownHealth = newHealth
	end))
end

function EnemyAttackEffectsController.Init()
	if isInitialized then
		return
	end
	isInitialized = true

	ensureVfxFolder()

	for _, inst in ipairs(CollectionService:GetTagged(CombatConfig.Tags.Enemy)) do
		bindEnemy(inst)
	end
	CollectionService:GetInstanceAddedSignal(CombatConfig.Tags.Enemy):Connect(bindEnemy)
	CollectionService:GetInstanceRemovedSignal(CombatConfig.Tags.Enemy):Connect(function(inst: Instance)
		if inst:IsA("Model") then
			disconnectEnemy(inst :: Model)
		end
	end)

	local localPlayer = Players.LocalPlayer
	if localPlayer then
		local playerGui = localPlayer:WaitForChild("PlayerGui") :: PlayerGui
		buildPlayerHitOverlay(playerGui)

		localPlayer.CharacterAdded:Connect(function(character: Model)
			task.spawn(bindLocalCharacter, character)
		end)
		localPlayer.CharacterRemoving:Connect(disconnectPlayerHumanoid)
		if localPlayer.Character then
			task.spawn(bindLocalCharacter, localPlayer.Character)
		end
	end

	print("[EnemyAttackEffectsController] Initialized (enemy windup/strike rings + subtle player hit flash)")
end

return EnemyAttackEffectsController

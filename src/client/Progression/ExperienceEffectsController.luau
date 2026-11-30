--!strict
--[[
	ExperienceEffectsController.luau
	Client-only visual presentation for ArenaGear experience & coin drops.

	Responsibilities:
	- Renders glowing low-poly emerald XP crystal orbs with gold coin accents.
	- Smoothly bobs idle orbs and animates magnet pull toward attracting players.
	- Plays pickup absorption flash & floating "+XP / +Coins" popup on collection.
	- Strictly visual-only: never invokes server pickups or alters progression state.
]]

local Debris = game:GetService("Debris")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")

local SharedFolder = ReplicatedStorage:WaitForChild("Shared")
local ProgressionSharedFolder = SharedFolder:WaitForChild("Progression")
local ProgressionConfig = require(ProgressionSharedFolder:WaitForChild("ProgressionConfig") :: ModuleScript)

type VisualOrb = {
	DropId: number,
	Core: Part,
	Ring: Part,
	BasePosition: Vector3,
	Position: Vector3,
	SpawnTime: number,
	PhaseOffset: number,
	MagnetPlayer: Player?,
	MagnetSpeed: number,
}

local ExperienceEffectsController = {}

local isInitialized = false
local vfxFolder: Folder? = nil
local visualOrbs: { [number]: VisualOrb } = {}
local rng = Random.new()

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

local function destroyOrb(dropId: number)
	local orb = visualOrbs[dropId]
	if not orb then
		return
	end
	visualOrbs[dropId] = nil
	if orb.Core.Parent then
		orb.Core:Destroy()
	end
	if orb.Ring.Parent then
		orb.Ring:Destroy()
	end
end

local function spawnPickupPopup(worldPos: Vector3, xp: number, coins: number)
	local anchor = Instance.new("Part")
	anchor.Name = "PickupPopupAnchor"
	anchor.Size = Vector3.new(0.2, 0.2, 0.2)
	anchor.Position = worldPos + Vector3.new(0, 2.8, 0)
	anchor.Transparency = 1
	anchor.Anchored = true
	anchor.CanCollide = false
	anchor.CanQuery = false
	anchor.CanTouch = false
	anchor.Parent = ensureVfxFolder()

	local gui = Instance.new("BillboardGui")
	gui.Size = UDim2.fromOffset(135, 32)
	gui.AlwaysOnTop = true
	gui.LightInfluence = 0
	gui.MaxDistance = 120
	gui.Parent = anchor

	local label = Instance.new("TextLabel")
	label.BackgroundTransparency = 1
	label.Size = UDim2.fromScale(1, 1)
	label.Font = Enum.Font.FredokaOne
	label.TextScaled = true
	label.Text = if coins > 0 then `+{xp} XP  +{coins}G` else `+{xp} XP`
	label.TextColor3 = ProgressionConfig.Effects.OrbCoreColor
	label.Parent = gui

	local stroke = Instance.new("UIStroke")
	stroke.Color = Color3.fromRGB(20, 32, 26)
	stroke.Thickness = 2.2
	stroke.Parent = label

	local dur = 0.7
	TweenService:Create(anchor, TweenInfo.new(dur, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
		Position = anchor.Position + Vector3.new(0, 2.6, 0),
	}):Play()
	TweenService:Create(label, TweenInfo.new(dur, Enum.EasingStyle.Quad, Enum.EasingDirection.In), {
		TextTransparency = 1,
	}):Play()
	TweenService:Create(stroke, TweenInfo.new(dur, Enum.EasingStyle.Quad, Enum.EasingDirection.In), {
		Transparency = 1,
	}):Play()

	Debris:AddItem(anchor, dur + 0.08)
end

local function playCollectFlash(worldPos: Vector3)
	local flash = Instance.new("Part")
	flash.Name = "OrbCollectFlash"
	flash.Shape = Enum.PartType.Ball
	flash.Size = Vector3.new(1.0, 1.0, 1.0)
	flash.Position = worldPos + Vector3.new(0, 1.2, 0)
	flash.Color = ProgressionConfig.Effects.OrbCoreColor
	flash.Material = Enum.Material.Neon
	flash.Transparency = 0.15
	flash.Anchored = true
	flash.CanCollide = false
	flash.CanQuery = false
	flash.CanTouch = false
	flash.CastShadow = false
	flash.Parent = ensureVfxFolder()

	TweenService:Create(flash, TweenInfo.new(0.22, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
		Size = Vector3.new(3.8, 3.8, 3.8),
		Transparency = 1,
	}):Play()
	Debris:AddItem(flash, 0.28)
end

local function onOrbSpawned(payload: ProgressionConfig.OrbSpawnedPayload)
	if visualOrbs[payload.DropId] then
		return
	end

	local cfg = ProgressionConfig.Effects
	local s = cfg.OrbSize

	-- Faceted rotated low-poly emerald XP crystal core
	local core = Instance.new("Part")
	core.Name = `XPOrb_{payload.DropId}`
	core.Shape = Enum.PartType.Block
	core.Size = Vector3.new(s, s, s)
	core.CFrame = CFrame.new(payload.Position) * CFrame.Angles(math.rad(45), 0, math.rad(45))
	core.Color = cfg.OrbCoreColor
	core.Material = Enum.Material.Neon
	core.Anchored = true
	core.CanCollide = false
	core.CanQuery = false
	core.CanTouch = false
	core.CastShadow = false
	core.TopSurface = Enum.SurfaceType.Smooth
	core.BottomSurface = Enum.SurfaceType.Smooth
	core.Parent = ensureVfxFolder()

	-- Subtle golden coin halo accent
	local ring = Instance.new("Part")
	ring.Name = `XPOrbHalo_{payload.DropId}`
	ring.Shape = Enum.PartType.Ball
	ring.Size = Vector3.new(s * 1.45, s * 1.45, s * 1.45)
	ring.Position = payload.Position
	ring.Color = cfg.CoinAccentColor
	ring.Material = Enum.Material.ForceField
	ring.Transparency = 0.45
	ring.Anchored = true
	ring.CanCollide = false
	ring.CanQuery = false
	ring.CanTouch = false
	ring.CastShadow = false
	ring.Parent = ensureVfxFolder()

	local light = Instance.new("PointLight")
	light.Color = cfg.OrbCoreColor
	light.Brightness = 1.4
	light.Range = 8
	light.Shadows = false
	light.Parent = core

	visualOrbs[payload.DropId] = {
		DropId = payload.DropId,
		Core = core,
		Ring = ring,
		BasePosition = payload.Position,
		Position = payload.Position,
		SpawnTime = os.clock(),
		PhaseOffset = rng:NextNumber(0, math.pi * 2),
		MagnetPlayer = nil,
		MagnetSpeed = ProgressionConfig.Drops.MagnetSpeed,
	}
end

local function onOrbMagnetized(payload: ProgressionConfig.OrbMagnetizedPayload)
	local orb = visualOrbs[payload.DropId]
	if orb then
		orb.MagnetPlayer = payload.TargetPlayer
		orb.MagnetSpeed = payload.MagnetSpeed
	end
end

local function onOrbCollected(payload: ProgressionConfig.OrbCollectedPayload)
	destroyOrb(payload.DropId)
	playCollectFlash(payload.Position)

	if payload.Collector == Players.LocalPlayer then
		spawnPickupPopup(payload.Position, payload.XP, payload.Coins)
	end
end

local function stepVisualOrbs(dt: number)
	local now = os.clock()
	local clampedDt = math.clamp(dt, 0, 0.1)

	for dropId, orb in pairs(visualOrbs) do
		if not orb.Core.Parent then
			visualOrbs[dropId] = nil
			continue
		end

		if orb.MagnetPlayer and orb.MagnetPlayer.Parent and orb.MagnetPlayer.Character then
			local root = orb.MagnetPlayer.Character:FindFirstChild("HumanoidRootPart")
			if root and root:IsA("BasePart") then
				local targetPos = root.Position + Vector3.new(0, 1.2, 0)
				local toTarget = targetPos - orb.Position
				local dist = toTarget.Magnitude
				if dist > 0.25 then
					local step = math.min(dist, orb.MagnetSpeed * 1.1 * clampedDt)
					orb.Position += toTarget.Unit * step
				end
			end
		else
			local bob = math.sin((now - orb.SpawnTime) * 4.2 + orb.PhaseOffset) * 0.35
			orb.Position = orb.BasePosition + Vector3.new(0, bob, 0)
		end

		local spin = (now - orb.SpawnTime) * 2.8 + orb.PhaseOffset
		orb.Core.CFrame = CFrame.new(orb.Position) * CFrame.Angles(math.rad(45), spin, math.rad(45))
		orb.Ring.CFrame = CFrame.new(orb.Position) * CFrame.Angles(0, -spin * 0.7, 0)
	end
end

function ExperienceEffectsController.Init()
	if isInitialized then
		return
	end
	isInitialized = true

	ensureVfxFolder()

	task.spawn(function()
		local remotesFolder = ReplicatedStorage:WaitForChild(ProgressionConfig.Remotes.FolderName, 15)
		if not remotesFolder then
			warn("[ExperienceEffectsController] Remotes folder not found.")
			return
		end
		local remote = remotesFolder:WaitForChild(ProgressionConfig.Remotes.ExperienceOrbEventsName, 15)
		if not remote or not remote:IsA("RemoteEvent") then
			warn("[ExperienceEffectsController] ExperienceOrbEvents RemoteEvent not found.")
			return
		end

		remote.OnClientEvent:Connect(function(payload: any)
			if typeof(payload) ~= "table" then
				return
			end
			if payload.Type == "OrbSpawned" then
				onOrbSpawned(payload :: ProgressionConfig.OrbSpawnedPayload)
			elseif payload.Type == "OrbMagnetized" then
				onOrbMagnetized(payload :: ProgressionConfig.OrbMagnetizedPayload)
			elseif payload.Type == "OrbCollected" then
				onOrbCollected(payload :: ProgressionConfig.OrbCollectedPayload)
			elseif payload.Type == "OrbExpired" then
				destroyOrb((payload :: ProgressionConfig.OrbExpiredPayload).DropId)
			end
		end)
	end)

	RunService.RenderStepped:Connect(stepVisualOrbs)
	print("[ExperienceEffectsController] Initialized (XP crystal orbs, magnet pull & pickup popups)")
end

return ExperienceEffectsController

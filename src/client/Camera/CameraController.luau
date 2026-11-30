--!strict
--[[
	CameraController.luau
	Client-side free-orbit top-down combat camera for ArenaGear.

	Features:
	- Smooth player following keeping the character centered in screen space.
	- PC controls: Right-Mouse-Button drag to rotate yaw/pitch; Mouse Wheel to zoom (28–55 studs).
	  Uses LockCurrentPosition only while dragging (never LockCenter), preserving native WASD
	  movement logic without altering character facing or movement code.
	- Mobile controls: Right-screen single-finger drag to rotate; two-finger pinch to zoom.
	  Left-side virtual thumbstick region is strictly ignored (zero input conflict).
	- Pitch clamped to [40°, 75°] and floor guard + wall Raycast prevent ground/wall penetration.
	- Automatic character death/respawn rebinding and multi-resolution / portrait adaptation.
	- Zero RemoteEvents; zero per-frame allocations in RenderStepped.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")

local SharedFolder = ReplicatedStorage:WaitForChild("Shared")
local CameraSharedFolder = SharedFolder:WaitForChild("Camera")
local CameraConfig = require(CameraSharedFolder:WaitForChild("CameraConfig") :: ModuleScript)

local ArenaSharedFolder = SharedFolder:FindFirstChild("Arena")
local ArenaConfig = if ArenaSharedFolder and ArenaSharedFolder:FindFirstChild("ArenaConfig")
	then require(ArenaSharedFolder:FindFirstChild("ArenaConfig") :: ModuleScript)
	else nil

local CameraController = {}

local RENDER_STEP_NAME = "ArenaGear_TopDownCamera"

local MIN_PITCH_RAD = math.rad(CameraConfig.MinPitchDeg)
local MAX_PITCH_RAD = math.rad(CameraConfig.MaxPitchDeg)
local DEFAULT_PITCH_RAD = math.rad(CameraConfig.DefaultPitchDeg)

-- Lifecycle & Toggle State
local isInitialized = false
local isEnabled = true
local hasSnappedToCharacter = false
local hasInitializedYaw = false
local hasUserRotated = false

-- Bound Character References
local characterRoot: BasePart? = nil

-- Smooth Orbit & Follow State
local currentFocusPos: Vector3 = Vector3.new(0, CameraConfig.FocusHeightOffset, 0)
local targetYaw: number = math.rad(CameraConfig.FallbackYawDeg)
local currentYaw: number = targetYaw
local targetPitch: number = DEFAULT_PITCH_RAD
local currentPitch: number = DEFAULT_PITCH_RAD
local targetDistance: number = CameraConfig.DefaultDistance
local currentDistance: number = CameraConfig.DefaultDistance
local currentCollisionDistance: number = CameraConfig.DefaultDistance

-- PC & Mobile Input State
local isRightMouseDragging = false
local rotateTouchInput: InputObject? = nil
local isPinching = false
local pinchStartDistance: number = CameraConfig.DefaultDistance

-- Reusable RaycastParams (rebuilt only on character/map events, never per frame)
local wallRaycastParams = RaycastParams.new()
wallRaycastParams.FilterType = Enum.RaycastFilterType.Exclude
wallRaycastParams.IgnoreWater = true

local function getLocalCamera(): Camera?
	return workspace.CurrentCamera
end

local function computeYawFromLookVector(lookVector: Vector3): number
	local flatLenSq = lookVector.X * lookVector.X + lookVector.Z * lookVector.Z
	if flatLenSq < 1e-4 then
		return math.rad(CameraConfig.FallbackYawDeg)
	end
	-- Camera sits behind the character (-LookVector) looking forward along +LookVector
	return math.atan2(-lookVector.X, -lookVector.Z)
end

local function computeAspectDistanceScale(camera: Camera): number
	local viewport = camera.ViewportSize
	if viewport.X <= 0 or viewport.Y <= 0 then
		return 1.0
	end

	local aspect = viewport.X / viewport.Y
	if aspect >= CameraConfig.ReferenceAspect then
		return CameraConfig.MinAspectDistanceScale
	end

	-- Narrower screens (tablet / portrait phone) smoothly scale distance so combat visibility stays fair
	local rawScale = math.sqrt(CameraConfig.ReferenceAspect / math.max(aspect, 0.45))
	return math.clamp(rawScale, CameraConfig.MinAspectDistanceScale, CameraConfig.MaxAspectDistanceScale)
end

local function refreshRaycastFilter()
	local excludeList: { Instance } = {}

	-- Exclude all player characters so bodies never cause sudden camera pop-in
	for _, player in ipairs(Players:GetPlayers()) do
		if player.Character then
			table.insert(excludeList, player.Character)
		end
	end

	-- Exclude non-wall arena folders (decorations, enemies, spawn markers, invisible player barriers)
	local arenaRoot: Instance? = nil
	if ArenaConfig then
		arenaRoot = workspace:FindFirstChild(ArenaConfig.ArenaName)
		if not arenaRoot then
			for _, candidate in ipairs(ArenaConfig.ExistingArenaCandidateNames) do
				local found = workspace:FindFirstChild(candidate)
				if found then
					arenaRoot = found
					break
				end
			end
		end
	end

	if arenaRoot then
		for _, folderName in ipairs(CameraConfig.IgnoredArenaFolderNames) do
			local sub = arenaRoot:FindFirstChild(folderName)
			if sub then
				table.insert(excludeList, sub)
			end
		end
	end

	wallRaycastParams.FilterDescendantsInstances = excludeList
end

local function resetInputState()
	isRightMouseDragging = false
	rotateTouchInput = nil
	isPinching = false
	if UserInputService.MouseBehavior == Enum.MouseBehavior.LockCurrentPosition then
		UserInputService.MouseBehavior = Enum.MouseBehavior.Default
	end
end

local function applyRotationDelta(deltaX: number, deltaY: number, yawSens: number, pitchSens: number)
	hasUserRotated = true
	targetYaw -= math.rad(deltaX * yawSens)
	local ySign = if CameraConfig.InvertMouseY then -1 else 1
	targetPitch = math.clamp(targetPitch + math.rad(deltaY * pitchSens * ySign), MIN_PITCH_RAD, MAX_PITCH_RAD)
end

-- =============================================================================
-- Character Lifecycle (Initial Load, Death, Respawn)
-- =============================================================================

local function bindCharacter(character: Model)
	hasSnappedToCharacter = false
	characterRoot = nil
	resetInputState()

	local root = character:WaitForChild("HumanoidRootPart", 10)
	if not root or not root:IsA("BasePart") or not character.Parent then
		return
	end

	characterRoot = root
	local floorY = CameraConfig.GroundFloorY
	currentFocusPos = Vector3.new(
		root.Position.X,
		math.max(root.Position.Y, floorY) + CameraConfig.FocusHeightOffset,
		root.Position.Z
	)
	hasSnappedToCharacter = true

	if CameraConfig.UseCharacterInitialYaw and not hasInitializedYaw then
		local initialYaw = computeYawFromLookVector(root.CFrame.LookVector)
		targetYaw = initialYaw
		currentYaw = initialYaw
		hasInitializedYaw = true

		-- Re-sync once after server's deferred spawn pivot completes, unless user already rotated
		task.defer(function()
			if not hasUserRotated and root.Parent then
				local settledYaw = computeYawFromLookVector(root.CFrame.LookVector)
				targetYaw = settledYaw
				currentYaw = settledYaw
			end
		end)
	end

	refreshRaycastFilter()
end

local function onCharacterRemoving()
	characterRoot = nil
	resetInputState()
end

-- =============================================================================
-- Input Handlers (PC Mouse + Mobile Right-Side Touch & Pinch)
-- =============================================================================

local function connectInputs()
	UserInputService.InputBegan:Connect(function(input: InputObject, gameProcessed: boolean)
		if not isEnabled or gameProcessed then
			return
		end

		if input.UserInputType == Enum.UserInputType.MouseButton2 then
			isRightMouseDragging = true
			UserInputService.MouseBehavior = Enum.MouseBehavior.LockCurrentPosition
		elseif input.UserInputType == Enum.UserInputType.Touch then
			local camera = getLocalCamera()
			if not camera or isPinching or rotateTouchInput ~= nil then
				return
			end
			local viewportX = camera.ViewportSize.X
			if viewportX > 0 and input.Position.X >= viewportX * CameraConfig.TouchRotateMinScreenXRatio then
				rotateTouchInput = input
			end
		end
	end)

	UserInputService.InputChanged:Connect(function(input: InputObject, gameProcessed: boolean)
		if not isEnabled then
			return
		end

		if input.UserInputType == Enum.UserInputType.MouseMovement then
			if isRightMouseDragging then
				applyRotationDelta(
					input.Delta.X,
					input.Delta.Y,
					CameraConfig.MouseYawSensitivity,
					CameraConfig.MousePitchSensitivity
				)
			end
		elseif input.UserInputType == Enum.UserInputType.MouseWheel then
			if gameProcessed then
				return
			end
			targetDistance = math.clamp(
				targetDistance - input.Position.Z * CameraConfig.ScrollZoomStep,
				CameraConfig.MinDistance,
				CameraConfig.MaxDistance
			)
		elseif input.UserInputType == Enum.UserInputType.Touch then
			if input == rotateTouchInput and not isPinching then
				applyRotationDelta(
					input.Delta.X,
					input.Delta.Y,
					CameraConfig.TouchYawSensitivity,
					CameraConfig.TouchPitchSensitivity
				)
			end
		end
	end)

	UserInputService.InputEnded:Connect(function(input: InputObject, _gameProcessed: boolean)
		if input.UserInputType == Enum.UserInputType.MouseButton2 then
			isRightMouseDragging = false
			if UserInputService.MouseBehavior == Enum.MouseBehavior.LockCurrentPosition then
				UserInputService.MouseBehavior = Enum.MouseBehavior.Default
			end
		elseif input.UserInputType == Enum.UserInputType.Touch then
			if input == rotateTouchInput then
				rotateTouchInput = nil
			end
		end
	end)

	UserInputService.TouchPinch:Connect(
		function(_touchPositions: { Vector2 }, scale: number, _velocity: number, state: Enum.UserInputState, gameProcessed: boolean)
			if not isEnabled or gameProcessed then
				return
			end

			if state == Enum.UserInputState.Begin then
				isPinching = true
				rotateTouchInput = nil
				pinchStartDistance = targetDistance
			elseif state == Enum.UserInputState.Change then
				isPinching = true
				local safeScale = math.max(scale, CameraConfig.MinPinchScale)
				targetDistance = math.clamp(
					pinchStartDistance / safeScale,
					CameraConfig.MinDistance,
					CameraConfig.MaxDistance
				)
			else
				isPinching = false
			end
		end
	)

	UserInputService.WindowFocusReleased:Connect(resetInputState)
end

-- =============================================================================
-- RenderStep Update Loop (Zero Per-Frame Allocations)
-- =============================================================================

local function onRenderStep(dt: number)
	if not isEnabled then
		return
	end

	local camera = getLocalCamera()
	if not camera then
		return
	end

	if camera.CameraType ~= Enum.CameraType.Scriptable then
		camera.CameraType = Enum.CameraType.Scriptable
	end
	if math.abs(camera.FieldOfView - CameraConfig.FieldOfView) > 0.01 then
		camera.FieldOfView = CameraConfig.FieldOfView
	end

	local clampedDt = math.clamp(dt, 0, 0.1)

	-- 1. Smoothly follow player focus position
	local root = characterRoot
	if root and root.Parent then
		local targetFocus = Vector3.new(
			root.Position.X,
			math.max(root.Position.Y, CameraConfig.GroundFloorY) + CameraConfig.FocusHeightOffset,
			root.Position.Z
		)
		if not hasSnappedToCharacter then
			currentFocusPos = targetFocus
			hasSnappedToCharacter = true
		else
			local followAlpha = 1 - math.exp(-CameraConfig.FollowSmoothness * clampedDt)
			currentFocusPos = currentFocusPos:Lerp(targetFocus, followAlpha)
		end
	end

	-- 2. Smoothly interpolate yaw, pitch, and zoom distance
	local rotAlpha = 1 - math.exp(-CameraConfig.RotationSmoothness * clampedDt)
	currentYaw = currentYaw + (targetYaw - currentYaw) * rotAlpha
	currentPitch = currentPitch + (targetPitch - currentPitch) * rotAlpha

	local zoomAlpha = 1 - math.exp(-CameraConfig.ZoomSmoothness * clampedDt)
	currentDistance = currentDistance + (targetDistance - currentDistance) * zoomAlpha

	-- 3. Compute spherical orbit unit vector & aspect-adapted distance
	local aspectScale = computeAspectDistanceScale(camera)
	local desiredDistance = currentDistance * aspectScale

	local cosPitch = math.cos(currentPitch)
	local sinPitch = math.sin(currentPitch)
	local unitOffset = Vector3.new(
		math.sin(currentYaw) * cosPitch,
		sinPitch,
		math.cos(currentYaw) * cosPitch
	)

	-- 4. Wall & Ground Raycast anti-penetration
	local targetCollisionDist = desiredDistance
	local rayResult = workspace:Raycast(currentFocusPos, unitOffset * desiredDistance, wallRaycastParams)
	if rayResult then
		targetCollisionDist = math.max(
			rayResult.Distance - CameraConfig.WallCollisionPadding,
			CameraConfig.MinCollisionDistance
		)
	end

	local collRate = if targetCollisionDist < currentCollisionDistance
		then CameraConfig.CollisionPullInSmoothness
		else CameraConfig.CollisionEaseOutSmoothness
	local collAlpha = 1 - math.exp(-collRate * clampedDt)
	currentCollisionDistance = currentCollisionDistance + (targetCollisionDist - currentCollisionDistance) * collAlpha

	local finalCamPos = currentFocusPos + unitOffset * currentCollisionDistance

	-- Strict floor height guard so camera can never penetrate below ground
	local minAllowedY = CameraConfig.GroundFloorY + CameraConfig.MinHeightAboveGround
	if finalCamPos.Y < minAllowedY then
		finalCamPos = Vector3.new(finalCamPos.X, minAllowedY, finalCamPos.Z)
	end

	camera.CFrame = CFrame.lookAt(finalCamPos, currentFocusPos, Vector3.yAxis)
	camera.Focus = CFrame.new(currentFocusPos)
end

-- =============================================================================
-- Public API (Preserves Original Module Interface)
-- =============================================================================

function CameraController.Init()
	if isInitialized then
		return
	end
	isInitialized = true

	local localPlayer = Players.LocalPlayer
	if not localPlayer then
		warn("[CameraController] LocalPlayer unavailable; skipping client camera initialization.")
		return
	end

	connectInputs()

	localPlayer.CharacterAdded:Connect(bindCharacter)
	localPlayer.CharacterRemoving:Connect(onCharacterRemoving)
	if localPlayer.Character then
		task.spawn(bindCharacter, localPlayer.Character)
	end

	-- Keep Raycast filter updated when other players spawn or when the Arena folder replicates
	Players.PlayerAdded:Connect(function(otherPlayer: Player)
		otherPlayer.CharacterAdded:Connect(function()
			refreshRaycastFilter()
		end)
	end)
	workspace.ChildAdded:Connect(function(child: Instance)
		if ArenaConfig and child.Name == ArenaConfig.ArenaName then
			task.defer(refreshRaycastFilter)
		end
	end)

	workspace:GetPropertyChangedSignal("CurrentCamera"):Connect(function()
		local cam = getLocalCamera()
		if cam and isEnabled then
			cam.CameraType = Enum.CameraType.Scriptable
			cam.FieldOfView = CameraConfig.FieldOfView
		end
	end)

	refreshRaycastFilter()
	RunService:BindToRenderStep(RENDER_STEP_NAME, Enum.RenderPriority.Camera.Value + 1, onRenderStep)
	print(
		`[CameraController] Initialized free top-down camera (dist={CameraConfig.DefaultDistance} [{CameraConfig.MinDistance}-{CameraConfig.MaxDistance}], pitch={CameraConfig.DefaultPitchDeg}° [{CameraConfig.MinPitchDeg}°-{CameraConfig.MaxPitchDeg}°])`
	)
end

function CameraController.SetEnabled(enabled: boolean)
	isEnabled = enabled
	if not enabled then
		resetInputState()
	end
	local cam = getLocalCamera()
	if cam then
		cam.CameraType = if enabled then Enum.CameraType.Scriptable else Enum.CameraType.Custom
	end
end

function CameraController.GetFocusPosition(): Vector3
	return currentFocusPos
end

function CameraController.GetYawDeg(): number
	return math.deg(currentYaw)
end

function CameraController.GetPitchDeg(): number
	return math.deg(currentPitch)
end

function CameraController.GetDistance(): number
	return currentDistance
end

function CameraController.ResetView()
	targetPitch = DEFAULT_PITCH_RAD
	targetDistance = CameraConfig.DefaultDistance
	if characterRoot and characterRoot.Parent then
		targetYaw = computeYawFromLookVector(characterRoot.CFrame.LookVector)
	else
		targetYaw = math.rad(CameraConfig.FallbackYawDeg)
	end
end

return CameraController

--!strict
--[[
	CombatEffectsController.luau
	Client-only visual & audio feedback controller for ArenaGear Stage 3 Combat MVP.

	Responsibilities:
	- Renders stylized cartoon low-poly glowing blue energy projectiles with trail & sparks.
	- Plays muzzle flash, hit flash burst, brief enemy hit-tint, floating damage numbers,
	  and enemy death particles + shrink pop animation.
	- Provides clean sound configuration hook without emitting invalid asset warnings.
	- Strictly presentation-only: NEVER modifies Humanoid.Health or sends damage requests.
]]

local Debris = game:GetService("Debris")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")

local SharedFolder = ReplicatedStorage:WaitForChild("Shared")
local CombatSharedFolder = SharedFolder:WaitForChild("Combat")
local CombatConfig = require(CombatSharedFolder:WaitForChild("CombatConfig") :: ModuleScript)
local WeaponConfig = require(CombatSharedFolder:WaitForChild("WeaponConfig") :: ModuleScript)

type VisualProjectile = {
	Id: number,
	Core: Part,
	Aura: Part,
	Position: Vector3,
	Direction: Vector3,
	Speed: number,
	TargetModel: Model?,
	Age: number,
	MaxLifetime: number,
}

local CombatEffectsController = {}

local isInitialized = false
local vfxFolder: Folder? = nil
local visualProjectiles: { [number]: VisualProjectile } = {}
local enemyOriginalColors: { [Model]: { [BasePart]: Color3 } } = {}
local enemyFlashTokens: { [Model]: number } = {}
local rng = Random.new()

-- Runtime-configurable sound IDs (defaults come from CombatConfig.Effects.Sounds)
local soundConfig = {
	FireSoundId = CombatConfig.Effects.Sounds.FireSoundId,
	HitSoundId = CombatConfig.Effects.Sounds.HitSoundId,
	DeathSoundId = CombatConfig.Effects.Sounds.DeathSoundId,
	Volume = CombatConfig.Effects.Sounds.Volume,
}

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

local function makeVfxPart(name: string, size: Vector3, pos: Vector3, color: Color3, material: Enum.Material): Part
	local p = Instance.new("Part")
	p.Name = name
	p.Shape = Enum.PartType.Ball
	p.Size = size
	p.Position = pos
	p.Color = color
	p.Material = material
	p.Anchored = true
	p.CanCollide = false
	p.CanQuery = false
	p.CanTouch = false
	p.CastShadow = false
	p.TopSurface = Enum.SurfaceType.Smooth
	p.BottomSurface = Enum.SurfaceType.Smooth
	p.Parent = ensureVfxFolder()
	return p
end

local function playSoundAtPosition(soundId: string, position: Vector3, pitchJitter: number?)
	if soundId == "" then
		return
	end
	local anchor = Instance.new("Part")
	anchor.Name = "SoundAnchor"
	anchor.Size = Vector3.new(0.2, 0.2, 0.2)
	anchor.Position = position
	anchor.Transparency = 1
	anchor.Anchored = true
	anchor.CanCollide = false
	anchor.CanQuery = false
	anchor.CanTouch = false
	anchor.Parent = ensureVfxFolder()

	local sound = Instance.new("Sound")
	sound.SoundId = soundId
	sound.Volume = soundConfig.Volume
	sound.PlaybackSpeed = 1 + rng:NextNumber(-(pitchJitter or 0.06), (pitchJitter or 0.06))
	sound.RollOffMaxDistance = 120
	sound.Parent = anchor
	sound:Play()

	Debris:AddItem(anchor, 2.5)
end

-- =============================================================================
-- 1. Muzzle Flash & Stylized Glowing Blue Energy Orb
-- =============================================================================

local function playMuzzleFlash(origin: Vector3, coreColor: Color3)
	local flash = makeVfxPart("MuzzleFlash", Vector3.new(0.8, 0.8, 0.8), origin, coreColor, Enum.Material.Neon)
	flash.Transparency = 0.15
	local tween = TweenService:Create(
		flash,
		TweenInfo.new(CombatConfig.Effects.MuzzleFlashDuration, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
		{ Size = Vector3.new(2.8, 2.8, 2.8), Transparency = 1 }
	)
	tween:Play()
	Debris:AddItem(flash, CombatConfig.Effects.MuzzleFlashDuration + 0.05)
end

local function destroyVisualProjectile(projectileId: number)
	local vp = visualProjectiles[projectileId]
	if not vp then
		return
	end
	visualProjectiles[projectileId] = nil
	if vp.Core.Parent then
		vp.Core:Destroy()
	end
	if vp.Aura.Parent then
		vp.Aura:Destroy()
	end
end

local function onProjectileFired(payload: CombatConfig.ProjectileFiredPayload)
	local weapon = WeaponConfig.GetWeapon(payload.WeaponId)
	local coreColor = if weapon then weapon.OrbCoreColor else CombatConfig.Effects.OrbCoreColor
	local auraColor = if weapon then weapon.OrbAuraColor else CombatConfig.Effects.OrbAuraColor

	local coreSize = CombatConfig.Effects.OrbCoreSize
	local auraSize = CombatConfig.Effects.OrbAuraSize

	local core = makeVfxPart(`OrbCore_{payload.ProjectileId}`, Vector3.new(coreSize, coreSize, coreSize), payload.Origin, coreColor, Enum.Material.Neon)
	local aura = makeVfxPart(`OrbAura_{payload.ProjectileId}`, Vector3.new(auraSize, auraSize, auraSize), payload.Origin, auraColor, Enum.Material.ForceField)
	aura.Transparency = 0.35

	-- Sleek cyan-blue energy ribbon trail
	local att0 = Instance.new("Attachment")
	att0.Position = Vector3.new(0, coreSize * 0.35, 0)
	att0.Parent = core
	local att1 = Instance.new("Attachment")
	att1.Position = Vector3.new(0, -coreSize * 0.35, 0)
	att1.Parent = core

	local trail = Instance.new("Trail")
	trail.Attachment0 = att0
	trail.Attachment1 = att1
	trail.Lifetime = 0.18
	trail.MinLength = 0.1
	trail.FaceCamera = true
	trail.LightEmission = 1
	trail.Color = ColorSequence.new(coreColor, auraColor)
	trail.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.15),
		NumberSequenceKeypoint.new(1, 1),
	})
	trail.WidthScale = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 1),
		NumberSequenceKeypoint.new(1, 0.05),
	})
	trail.Parent = core

	-- Subtle orbiting electric cyan sparks
	local sparks = Instance.new("ParticleEmitter")
	sparks.Color = ColorSequence.new(Color3.new(1, 1, 1), coreColor)
	sparks.Size = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.35),
		NumberSequenceKeypoint.new(1, 0),
	})
	sparks.Lifetime = NumberRange.new(0.14, 0.24)
	sparks.Rate = 28
	sparks.Speed = NumberRange.new(2, 5)
	sparks.SpreadAngle = Vector2.new(180, 180)
	sparks.LightEmission = 1
	sparks.Parent = core

	local light = Instance.new("PointLight")
	light.Color = coreColor
	light.Brightness = 1.8
	light.Range = 10
	light.Shadows = false
	light.Parent = core

	local diff = payload.TargetPosition - payload.Origin
	local dir = if diff.Magnitude > 0.05 then diff.Unit else Vector3.new(0, 0, -1)

	visualProjectiles[payload.ProjectileId] = {
		Id = payload.ProjectileId,
		Core = core,
		Aura = aura,
		Position = payload.Origin,
		Direction = dir,
		Speed = payload.Speed,
		TargetModel = payload.TargetModel,
		Age = 0,
		MaxLifetime = payload.MaxLifetime,
	}

	playMuzzleFlash(payload.Origin, coreColor)
	playSoundAtPosition(soundConfig.FireSoundId, payload.Origin, 0.08)
end

-- =============================================================================
-- 2. Hit Flash, Enemy White Hit-Tint & Floating Damage Numbers
-- =============================================================================

local function playHitFlash(hitPos: Vector3)
	local cfg = CombatConfig.Effects
	local flash = makeVfxPart("HitFlash", Vector3.new(1.0, 1.0, 1.0), hitPos, cfg.HitFlashColor, Enum.Material.Neon)
	flash.Transparency = 0.05

	local sparks = Instance.new("ParticleEmitter")
	sparks.Color = ColorSequence.new(Color3.new(1, 1, 1), cfg.OrbCoreColor)
	sparks.Size = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.45),
		NumberSequenceKeypoint.new(1, 0),
	})
	sparks.Lifetime = NumberRange.new(0.18, 0.32)
	sparks.Speed = NumberRange.new(10, 20)
	sparks.SpreadAngle = Vector2.new(180, 180)
	sparks.Drag = 4
	sparks.LightEmission = 1
	sparks.Rate = 0
	sparks.Parent = flash
	sparks:Emit(8)

	local tween = TweenService:Create(
		flash,
		TweenInfo.new(cfg.HitFlashDuration, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
		{ Size = Vector3.new(4.2, 4.2, 4.2), Transparency = 1 }
	)
	tween:Play()
	Debris:AddItem(flash, 0.45)
end

local function flashEnemyHit(enemyModel: Model)
	if not enemyModel.Parent then
		return
	end

	-- Cache original part colors once so overlapping hit flashes always restore cleanly
	local origMap = enemyOriginalColors[enemyModel]
	if not origMap then
		origMap = {}
		for _, desc in ipairs(enemyModel:GetDescendants()) do
			if desc:IsA("BasePart") and desc.Transparency < 0.95 then
				origMap[desc] = desc.Color
			end
		end
		enemyOriginalColors[enemyModel] = origMap

		enemyModel.Destroying:Connect(function()
			enemyOriginalColors[enemyModel] = nil
			enemyFlashTokens[enemyModel] = nil
		end)
	end

	local token = (enemyFlashTokens[enemyModel] or 0) + 1
	enemyFlashTokens[enemyModel] = token

	local tintColor = CombatConfig.Effects.EnemyHitTintColor
	for part, _ in pairs(origMap) do
		if part.Parent then
			part.Color = tintColor
		end
	end

	task.delay(CombatConfig.Effects.EnemyHitTintDuration, function()
		if enemyFlashTokens[enemyModel] ~= token then
			return
		end
		local cached = enemyOriginalColors[enemyModel]
		if not cached then
			return
		end
		for part, origColor in pairs(cached) do
			if part.Parent then
				part.Color = origColor
			end
		end
	end)
end

local function spawnDamageNumber(hitPos: Vector3, damage: number, wasFatal: boolean, isCrit: boolean)
	local cfg = CombatConfig.Effects
	local jitter = Vector3.new(rng:NextNumber(-0.9, 0.9), 2.0, rng:NextNumber(-0.9, 0.9))
	local startPos = hitPos + jitter

	local anchor = makeVfxPart("DamageNumberAnchor", Vector3.new(0.2, 0.2, 0.2), startPos, Color3.new(1, 1, 1), Enum.Material.SmoothPlastic)
	anchor.Transparency = 1

	local gui = Instance.new("BillboardGui")
	gui.Name = "DamageNumberGui"
	gui.Size = if isCrit
		then UDim2.fromOffset(112, 48)
		elseif wasFatal then UDim2.fromOffset(92, 42)
		else UDim2.fromOffset(72, 34)
	gui.AlwaysOnTop = true
	gui.LightInfluence = 0
	gui.MaxDistance = 140
	gui.Parent = anchor

	local label = Instance.new("TextLabel")
	label.BackgroundTransparency = 1
	label.Size = UDim2.fromScale(1, 1)
	local rounded = math.floor(damage + 0.5)
	label.Text = if isCrit then `CRIT -{rounded}!` else `-{rounded}`
	label.Font = Enum.Font.FredokaOne
	label.TextScaled = true
	label.TextColor3 = if isCrit
		then cfg.DamageNumberCritColor
		elseif wasFatal then cfg.DamageNumberFatalColor
		else cfg.DamageNumberNormalColor
	label.TextTransparency = 0
	label.Parent = gui

	local stroke = Instance.new("UIStroke")
	stroke.Color = Color3.fromRGB(24, 32, 46)
	stroke.Thickness = 2.6
	stroke.Transparency = 0
	stroke.Parent = label

	local duration = cfg.DamageNumberDuration
	local riseTween = TweenService:Create(
		anchor,
		TweenInfo.new(duration, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
		{ Position = startPos + Vector3.new(0, cfg.DamageNumberRise, 0) }
	)
	local fadeTween = TweenService:Create(
		label,
		TweenInfo.new(duration, Enum.EasingStyle.Quad, Enum.EasingDirection.In),
		{ TextTransparency = 1 }
	)
	local strokeTween = TweenService:Create(
		stroke,
		TweenInfo.new(duration, Enum.EasingStyle.Quad, Enum.EasingDirection.In),
		{ Transparency = 1 }
	)

	riseTween:Play()
	fadeTween:Play()
	strokeTween:Play()
	Debris:AddItem(anchor, duration + 0.08)
end

local function onProjectileHit(payload: CombatConfig.ProjectileHitPayload)
	if payload.DestroyProjectile ~= false and payload.ProjectileId >= 0 then
		destroyVisualProjectile(payload.ProjectileId)
	end
	playHitFlash(payload.HitPosition)
	spawnDamageNumber(payload.HitPosition, payload.Damage, payload.WasFatal, payload.IsCrit == true)

	if payload.TargetModel and payload.TargetModel.Parent and not payload.WasFatal then
		flashEnemyHit(payload.TargetModel)
	end

	playSoundAtPosition(soundConfig.HitSoundId, payload.HitPosition, 0.1)
end

local function onChainLightning(payload: CombatConfig.ChainLightningPayload)
	local pts = payload.Points
	if #pts < 2 then
		return
	end

	local electricColor = Color3.fromRGB(96, 224, 255)
	for i = 1, #pts - 1 do
		local a = pts[i]
		local b = pts[i + 1]
		local mid = (a + b) * 0.5 + Vector3.new(rng:NextNumber(-1.0, 1.0), rng:NextNumber(0.3, 1.1), rng:NextNumber(-1.0, 1.0))

		for _, seg in ipairs({ { a, mid }, { mid, b } }) do
			local p0 = seg[1]
			local p1 = seg[2]
			local diff = p1 - p0
			local len = diff.Magnitude
			if len < 0.1 then
				continue
			end

			local bolt = Instance.new("Part")
			bolt.Name = "ThunderArc"
			bolt.Size = Vector3.new(0.28, 0.28, len)
			bolt.CFrame = CFrame.lookAt((p0 + p1) * 0.5, p1)
			bolt.Color = electricColor
			bolt.Material = Enum.Material.Neon
			bolt.Anchored = true
			bolt.CanCollide = false
			bolt.CanQuery = false
			bolt.CanTouch = false
			bolt.CastShadow = false
			bolt.Parent = ensureVfxFolder()

			TweenService:Create(bolt, TweenInfo.new(0.18, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
				Transparency = 1,
				Size = Vector3.new(0.05, 0.05, len),
			}):Play()
			Debris:AddItem(bolt, 0.22)
		end
	end
end

local function onStatusEffectTick(payload: CombatConfig.StatusEffectTickPayload)
	if payload.StatusType == "Burn" then
		local flame = makeVfxPart("BurnTickVFX", Vector3.new(1.2, 1.2, 1.2), payload.Position, Color3.fromRGB(255, 118, 42), Enum.Material.Neon)
		flame.Transparency = 0.2
		TweenService:Create(flame, TweenInfo.new(0.24, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
			Position = payload.Position + Vector3.new(0, 1.5, 0),
			Size = Vector3.new(2.4, 2.4, 2.4),
			Transparency = 1,
		}):Play()
		Debris:AddItem(flame, 0.28)

		if payload.Damage and payload.Damage > 0 then
			spawnDamageNumber(payload.Position, payload.Damage, payload.WasFatal == true, false)
		end
	elseif payload.StatusType == "Frost" then
		local frost = makeVfxPart("FrostRingVFX", Vector3.new(2.6, 0.4, 2.6), payload.Position - Vector3.new(0, 0.6, 0), Color3.fromRGB(110, 232, 255), Enum.Material.Neon)
		frost.Transparency = 0.25
		TweenService:Create(frost, TweenInfo.new(0.26, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
			Size = Vector3.new(4.4, 0.2, 4.4),
			Transparency = 1,
		}):Play()
		Debris:AddItem(frost, 0.30)
	end
end

-- =============================================================================
-- 3. Enemy Death Burst Particles & Cartoon Shrink Pop
-- =============================================================================

local function onEnemyDeath(payload: CombatConfig.EnemyDeathPayload)
	local cfg = CombatConfig.Effects
	local burstAnchor = makeVfxPart("DeathBurst", Vector3.new(1.4, 1.4, 1.4), payload.Position + Vector3.new(0, 1.2, 0), cfg.DeathBurstColor, Enum.Material.Neon)
	burstAnchor.Transparency = 0.15

	local emitter = Instance.new("ParticleEmitter")
	emitter.Color = ColorSequence.new(cfg.OrbCoreColor, Color3.fromRGB(255, 130, 115))
	emitter.Size = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.9),
		NumberSequenceKeypoint.new(1, 0),
	})
	emitter.Lifetime = NumberRange.new(0.28, 0.48)
	emitter.Speed = NumberRange.new(12, 24)
	emitter.SpreadAngle = Vector2.new(180, 180)
	emitter.Drag = 3.5
	emitter.LightEmission = 0.9
	emitter.Rate = 0
	emitter.Parent = burstAnchor
	emitter:Emit(14)

	local ringTween = TweenService:Create(
		burstAnchor,
		TweenInfo.new(0.28, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
		{ Size = Vector3.new(7.5, 1.2, 7.5), Transparency = 1 }
	)
	ringTween:Play()
	Debris:AddItem(burstAnchor, 0.65)

	-- Cartoon pop-and-shrink animation on the defeated enemy body
	local model = payload.EnemyModel
	if model and model.Parent then
		for _, desc in ipairs(model:GetDescendants()) do
			if desc:IsA("BasePart") and desc.Transparency < 0.95 then
				TweenService:Create(
					desc,
					TweenInfo.new(cfg.DeathShrinkDuration, Enum.EasingStyle.Back, Enum.EasingDirection.In),
					{ Size = Vector3.new(0.15, 0.15, 0.15), Transparency = 1 }
				):Play()
			end
		end
	end

	playSoundAtPosition(soundConfig.DeathSoundId, payload.Position, 0.1)
end

-- =============================================================================
-- RenderStep Animation for Active Visual Projectiles
-- =============================================================================

local function stepVisualProjectiles(dt: number)
	local clampedDt = math.clamp(dt, 0, 0.1)
	local homingRate = CombatConfig.Projectile.HomingTurnRate
	local aimOffset = Vector3.new(0, CombatConfig.Projectile.TargetAimHeightOffset, 0)
	local expiredIds: { number } = {}

	for id, vp in pairs(visualProjectiles) do
		vp.Age += clampedDt
		if vp.Age >= vp.MaxLifetime or not vp.Core.Parent then
			table.insert(expiredIds, id)
			continue
		end

		if vp.TargetModel and vp.TargetModel.Parent and vp.TargetModel:GetAttribute("IsDead") ~= true then
			local targetRoot = vp.TargetModel:FindFirstChild("HumanoidRootPart") or vp.TargetModel.PrimaryPart
			if targetRoot and targetRoot:IsA("BasePart") then
				local toTarget = (targetRoot.Position + aimOffset) - vp.Position
				if toTarget.Magnitude > 0.1 then
					local turnAlpha = 1 - math.exp(-homingRate * clampedDt)
					local blended = vp.Direction:Lerp(toTarget.Unit, turnAlpha)
					if blended.Magnitude > 0.01 then
						vp.Direction = blended.Unit
					end
				end
			end
		end

		vp.Position += vp.Direction * (vp.Speed * clampedDt)
		local spinAngle = vp.Age * 9.0
		local cf = CFrame.new(vp.Position) * CFrame.Angles(spinAngle, spinAngle * 1.3, 0)
		vp.Core.CFrame = cf
		vp.Aura.CFrame = cf
	end

	for _, id in ipairs(expiredIds) do
		destroyVisualProjectile(id)
	end
end

-- =============================================================================
-- Public API
-- =============================================================================

function CombatEffectsController.SetSounds(fireSoundId: string?, hitSoundId: string?, deathSoundId: string?, volume: number?)
	if fireSoundId ~= nil then
		soundConfig.FireSoundId = fireSoundId
	end
	if hitSoundId ~= nil then
		soundConfig.HitSoundId = hitSoundId
	end
	if deathSoundId ~= nil then
		soundConfig.DeathSoundId = deathSoundId
	end
	if volume ~= nil then
		soundConfig.Volume = volume
	end
end

function CombatEffectsController.Init()
	if isInitialized then
		return
	end
	isInitialized = true

	ensureVfxFolder()

	task.spawn(function()
		local remotesFolder = ReplicatedStorage:WaitForChild(CombatConfig.Remotes.FolderName, 15)
		if not remotesFolder then
			warn("[CombatEffectsController] Remotes folder not found; VFX listener inactive.")
			return
		end
		local remote = remotesFolder:WaitForChild(CombatConfig.Remotes.CombatEffectsEventName, 15)
		if not remote or not remote:IsA("RemoteEvent") then
			warn("[CombatEffectsController] CombatEffects RemoteEvent not found.")
			return
		end

		remote.OnClientEvent:Connect(function(payload: any)
			if typeof(payload) ~= "table" then
				return
			end
			if payload.Type == "ProjectileFired" then
				onProjectileFired(payload :: CombatConfig.ProjectileFiredPayload)
			elseif payload.Type == "ProjectileHit" then
				onProjectileHit(payload :: CombatConfig.ProjectileHitPayload)
			elseif payload.Type == "EnemyDeath" then
				onEnemyDeath(payload :: CombatConfig.EnemyDeathPayload)
			elseif payload.Type == "ChainLightning" then
				onChainLightning(payload :: CombatConfig.ChainLightningPayload)
			elseif payload.Type == "StatusEffectTick" then
				onStatusEffectTick(payload :: CombatConfig.StatusEffectTickPayload)
			end
		end)
	end)

	RunService.RenderStepped:Connect(stepVisualProjectiles)
	print("[CombatEffectsController] Initialized (energy orb VFX, hit flash, damage numbers, death burst)")
end

return CombatEffectsController

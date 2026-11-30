--!strict
--[[
	ArenaDecorations.luau
	Builds all outer-ring decorative assets (and the ground-flush central magic circle)
	strictly separated from combat logic.

	Features:
	- Unified non-blocking collision profile (CanCollide = false, CanQuery = false, CanTouch = false)
	- Strict central 90x90 combat-zone protection (rejects upright props inside keep-out radius)
	- Drop-in replacement for AI-generated / GLB-imported Models placed in:
	    ReplicatedStorage.Assets.ArenaModels
	- Procedural stylized low-poly Part placeholders when custom Models are not yet imported
]]

local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local SharedFolder = ReplicatedStorage:WaitForChild("Shared")
local ArenaSharedFolder = SharedFolder:WaitForChild("Arena")
local ArenaConfig = require(ArenaSharedFolder:WaitForChild("ArenaConfig") :: ModuleScript)

export type AssetType = ArenaConfig.AssetType
export type DecorationEntry = ArenaConfig.DecorationEntry
export type DecorationCollisionMode = ArenaConfig.DecorationCollisionMode
export type AssetFactory = (entry: DecorationEntry) -> Model

local ArenaDecorations = {}

local customFactories: { [AssetType]: AssetFactory } = {}

local function isPartSolidForMode(part: BasePart, mode: DecorationCollisionMode): boolean
	if mode == "NonBlocking" then
		return false
	end

	local lowerName = string.lower(part.Name)
	if lowerName == "originpivot" or string.find(lowerName, "rune", 1, true) or string.find(lowerName, "glow", 1, true) then
		return false
	end

	if mode == "TrunkOnly" then
		-- Only tree trunks collide; canopy/foliage puffs stay non-blocking so players/enemies never snag
		return string.find(lowerName, "trunk", 1, true) ~= nil
	end

	if mode == "SolidBase" then
		if string.find(lowerName, "pebble", 1, true) or string.find(lowerName, "spot", 1, true) then
			return false
		end
		return true
	end

	return false
end

local function applyDecorationCollision(root: Instance, mode: DecorationCollisionMode)
	local function configurePart(part: BasePart)
		local solid = isPartSolidForMode(part, mode)
		part.Anchored = true
		part.CanCollide = solid
		part.CanQuery = solid
		part.CanTouch = false
		part.TopSurface = Enum.SurfaceType.Smooth
		part.BottomSurface = Enum.SurfaceType.Smooth
	end

	if root:IsA("BasePart") then
		configurePart(root)
	end
	for _, desc in ipairs(root:GetDescendants()) do
		if desc:IsA("BasePart") then
			configurePart(desc)
		end
	end
end

function ArenaDecorations.ApplyCollisionRule(root: Instance, assetType: AssetType)
	local mode: DecorationCollisionMode = ArenaConfig.CollisionRules[assetType] or "NonBlocking"
	applyDecorationCollision(root, mode)
end

function ArenaDecorations.ApplyCollisionMode(root: Instance, mode: DecorationCollisionMode)
	applyDecorationCollision(root, mode)
end

local function makePart(
	name: string,
	size: Vector3,
	cf: CFrame,
	color: Color3,
	material: Enum.Material,
	shape: Enum.PartType?,
	parent: Instance
): Part
	local part = Instance.new("Part")
	part.Name = name
	part.Shape = shape or Enum.PartType.Block
	part.Size = size
	part.CFrame = cf
	part.Color = color
	part.Material = material
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.TopSurface = Enum.SurfaceType.Smooth
	part.BottomSurface = Enum.SurfaceType.Smooth
	part.Parent = parent
	return part
end

local function makePivotBase(model: Model): Part
	local pivot = makePart(
		"OriginPivot",
		Vector3.new(0.2, 0.2, 0.2),
		CFrame.new(0, 0, 0),
		Color3.new(1, 1, 1),
		Enum.Material.SmoothPlastic,
		Enum.PartType.Block,
		model
	)
	pivot.Transparency = 1
	pivot.CastShadow = false
	model.PrimaryPart = pivot
	return pivot
end

-- =============================================================================
-- Procedural Stylized Low-Poly Default Builders (Origin = Bottom Center 0,0,0)
-- =============================================================================

local function buildSmallFantasyTree(entry: DecorationEntry): Model
	local pal = ArenaConfig.Palette
	local model = Instance.new("Model")
	model.Name = entry.Id
	makePivotBase(model)

	makePart(
		"Trunk",
		Vector3.new(4.2, 2.2, 2.2),
		CFrame.new(0, 2.1, 0) * CFrame.Angles(0, 0, math.rad(90)),
		pal.BarkWarm,
		Enum.Material.SmoothPlastic,
		Enum.PartType.Cylinder,
		model
	)
	makePart("Canopy_Lower", Vector3.new(7.4, 5.4, 7.4), CFrame.new(0, 5.5, 0), pal.LeafDeep, Enum.Material.SmoothPlastic, Enum.PartType.Ball, model)
	makePart("Canopy_Mid", Vector3.new(5.8, 4.8, 5.8), CFrame.new(0.2, 8.6, -0.1), pal.LeafMid, Enum.Material.SmoothPlastic, Enum.PartType.Ball, model)
	makePart("Canopy_Top", Vector3.new(3.8, 3.6, 3.8), CFrame.new(-0.1, 11.2, 0.1), pal.LeafBright, Enum.Material.SmoothPlastic, Enum.PartType.Ball, model)
	return model
end

local function buildLargeFantasyTree(entry: DecorationEntry): Model
	local pal = ArenaConfig.Palette
	local model = Instance.new("Model")
	model.Name = entry.Id
	makePivotBase(model)

	makePart(
		"Trunk",
		Vector3.new(6.8, 3.6, 3.6),
		CFrame.new(0, 3.4, 0) * CFrame.Angles(0, 0, math.rad(90)),
		pal.BarkWarm,
		Enum.Material.SmoothPlastic,
		Enum.PartType.Cylinder,
		model
	)
	-- Lower foliage clusters
	makePart("Canopy_L1", Vector3.new(8.2, 6.2, 8.2), CFrame.new(-2.8, 8.4, 1.6), pal.LeafDeep, Enum.Material.SmoothPlastic, Enum.PartType.Ball, model)
	makePart("Canopy_L2", Vector3.new(8.0, 6.0, 8.0), CFrame.new(2.8, 8.8, 1.2), pal.LeafDeep, Enum.Material.SmoothPlastic, Enum.PartType.Ball, model)
	makePart("Canopy_L3", Vector3.new(8.4, 6.2, 8.4), CFrame.new(0.2, 8.3, -2.8), pal.LeafDeep, Enum.Material.SmoothPlastic, Enum.PartType.Ball, model)
	-- Mid & crown clusters
	makePart("Canopy_Mid", Vector3.new(9.8, 7.4, 9.8), CFrame.new(0, 11.8, 0.3), pal.LeafMid, Enum.Material.SmoothPlastic, Enum.PartType.Ball, model)
	makePart("Canopy_Crown", Vector3.new(6.8, 5.8, 6.8), CFrame.new(0.2, 15.6, 0), pal.LeafBright, Enum.Material.SmoothPlastic, Enum.PartType.Ball, model)
	return model
end

local function buildLowPolyRock(entry: DecorationEntry): Model
	local pal = ArenaConfig.Palette
	local model = Instance.new("Model")
	model.Name = entry.Id
	makePivotBase(model)

	makePart("Rock_Main", Vector3.new(6.4, 4.4, 5.4), CFrame.new(-0.6, 1.8, 0.2) * CFrame.Angles(0, math.rad(15), math.rad(6)), pal.RockLight, Enum.Material.SmoothPlastic, Enum.PartType.Ball, model)
	makePart("Rock_Side", Vector3.new(3.8, 2.8, 3.4), CFrame.new(2.6, 1.1, -1.0) * CFrame.Angles(0, math.rad(-25), 0), pal.RockMid, Enum.Material.SmoothPlastic, Enum.PartType.Ball, model)
	makePart("Rock_Pebble", Vector3.new(2.2, 1.6, 2.0), CFrame.new(1.8, 0.65, 1.9), pal.RockLight, Enum.Material.SmoothPlastic, Enum.PartType.Ball, model)
	return model
end

local function buildGlowingCrystal(entry: DecorationEntry, coreColor: Color3, deepColor: Color3): Model
	local pal = ArenaConfig.Palette
	local model = Instance.new("Model")
	model.Name = entry.Id
	makePivotBase(model)

	-- Stepped stone pedestal base
	makePart(
		"Pedestal_Base",
		Vector3.new(1.2, 6.4, 6.4),
		CFrame.new(0, 0.6, 0) * CFrame.Angles(0, 0, math.rad(90)),
		pal.StoneMid,
		Enum.Material.SmoothPlastic,
		Enum.PartType.Cylinder,
		model
	)
	makePart(
		"Pedestal_Upper",
		Vector3.new(1.6, 5.2, 5.2),
		CFrame.new(0, 1.9, 0) * CFrame.Angles(0, 0, math.rad(90)),
		pal.StoneCream,
		Enum.Material.SmoothPlastic,
		Enum.PartType.Cylinder,
		model
	)

	-- Hero glowing crystal core + angled companion shards
	makePart("Crystal_Core", Vector3.new(2.4, 7.6, 2.4), CFrame.new(0, 6.0, 0) * CFrame.Angles(0, math.rad(45), 0), coreColor, Enum.Material.Neon, Enum.PartType.Block, model)
	makePart("Crystal_Tip", Vector3.new(2.4, 2.4, 2.4), CFrame.new(0, 9.8, 0) * CFrame.Angles(math.rad(45), math.rad(45), 0), coreColor, Enum.Material.Neon, Enum.PartType.Block, model)

	local shardSpecs = {
		{ Pos = Vector3.new(1.8, 4.8, 0.8), Size = Vector3.new(1.5, 5.0, 1.5), Rot = Vector3.new(14, 25, -22) },
		{ Pos = Vector3.new(-1.7, 4.6, 1.0), Size = Vector3.new(1.4, 4.6, 1.4), Rot = Vector3.new(18, -30, 20) },
		{ Pos = Vector3.new(-0.3, 4.7, -1.9), Size = Vector3.new(1.5, 4.8, 1.5), Rot = Vector3.new(-22, 10, 6) },
	}
	for idx, spec in ipairs(shardSpecs) do
		makePart(
			`Crystal_Shard_{idx}`,
			spec.Size,
			CFrame.new(spec.Pos) * CFrame.Angles(math.rad(spec.Rot.X), math.rad(spec.Rot.Y), math.rad(spec.Rot.Z)),
			deepColor,
			Enum.Material.Neon,
			Enum.PartType.Block,
			model
		)
	end

	-- Soft local point light for gentle stylized glow
	local lightAnchor = model:FindFirstChild("Crystal_Core")
	if lightAnchor and lightAnchor:IsA("BasePart") then
		local light = Instance.new("PointLight")
		light.Color = coreColor
		light.Brightness = 1.6
		light.Range = 22
		light.Shadows = false
		light.Parent = lightAnchor
	end

	return model
end

local function buildAncientStonePillar(entry: DecorationEntry): Model
	local pal = ArenaConfig.Palette
	local model = Instance.new("Model")
	model.Name = entry.Id
	makePivotBase(model)

	makePart("Plinth_Low", Vector3.new(5.6, 1.2, 5.6), CFrame.new(0, 0.6, 0), pal.StoneMid, Enum.Material.SmoothPlastic, Enum.PartType.Block, model)
	makePart("Plinth_High", Vector3.new(4.6, 1.1, 4.6), CFrame.new(0, 1.75, 0), pal.StoneLight, Enum.Material.SmoothPlastic, Enum.PartType.Block, model)
	makePart("Shaft", Vector3.new(3.6, 9.2, 3.6), CFrame.new(0, 6.9, 0), pal.StoneLight, Enum.Material.SmoothPlastic, Enum.PartType.Block, model)
	makePart("Trim_Mid", Vector3.new(4.0, 0.5, 4.0), CFrame.new(0, 7.0, 0), pal.StoneCream, Enum.Material.SmoothPlastic, Enum.PartType.Block, model)
	makePart("Capital", Vector3.new(5.2, 1.3, 5.2), CFrame.new(0, 12.1, 0), pal.StoneCream, Enum.Material.SmoothPlastic, Enum.PartType.Block, model)

	-- Glowing rune inlays on 4 faces
	for i = 0, 3 do
		local ang = math.rad(i * 90)
		local cf = CFrame.Angles(0, ang, 0) * CFrame.new(0, 9.5, 1.85)
		makePart(`Rune_{i}`, Vector3.new(0.45, 2.2, 0.14), cf, pal.RuneGlow, Enum.Material.Neon, Enum.PartType.Block, model)
	end
	return model
end

local function buildSmallMushroom(entry: DecorationEntry): Model
	local pal = ArenaConfig.Palette
	local model = Instance.new("Model")
	model.Name = entry.Id
	makePivotBase(model)

	-- Main mushroom
	makePart(
		"Stem_Main",
		Vector3.new(1.8, 1.4, 1.4),
		CFrame.new(-0.4, 0.9, 0.1) * CFrame.Angles(0, 0, math.rad(90)),
		pal.MushroomStem,
		Enum.Material.SmoothPlastic,
		Enum.PartType.Cylinder,
		model
	)
	makePart("Cap_Main", Vector3.new(3.2, 2.1, 3.2), CFrame.new(-0.4, 2.1, 0.1), pal.MushroomCap, Enum.Material.SmoothPlastic, Enum.PartType.Ball, model)
	makePart("Spot_Top", Vector3.new(0.75, 0.35, 0.75), CFrame.new(-0.4, 3.1, 0.1), pal.MushroomStem, Enum.Material.SmoothPlastic, Enum.PartType.Ball, model)
	makePart("Spot_Side", Vector3.new(0.65, 0.45, 0.65), CFrame.new(0.7, 2.45, 0.75), pal.MushroomStem, Enum.Material.SmoothPlastic, Enum.PartType.Ball, model)

	-- Smaller companion mushroom
	makePart(
		"Stem_Small",
		Vector3.new(1.2, 0.95, 0.95),
		CFrame.new(1.4, 0.6, -0.6) * CFrame.Angles(0, 0, math.rad(90)),
		pal.MushroomStem,
		Enum.Material.SmoothPlastic,
		Enum.PartType.Cylinder,
		model
	)
	makePart("Cap_Small", Vector3.new(2.1, 1.4, 2.1), CFrame.new(1.4, 1.4, -0.6), pal.MushroomCap, Enum.Material.SmoothPlastic, Enum.PartType.Ball, model)
	return model
end

local function buildAncientPortal(entry: DecorationEntry): Model
	local pal = ArenaConfig.Palette
	local model = Instance.new("Model")
	model.Name = entry.Id
	makePivotBase(model)

	-- Threshold slab
	makePart("Threshold", Vector3.new(18.0, 0.6, 5.2), CFrame.new(0, 0.3, 0), pal.StoneCream, Enum.Material.SmoothPlastic, Enum.PartType.Block, model)
	makePart("Threshold_Glow", Vector3.new(11.0, 0.12, 0.8), CFrame.new(0, 0.62, 0), pal.RuneGlow, Enum.Material.Neon, Enum.PartType.Block, model)

	-- Left & right side pillars
	for _, side in ipairs({ -1, 1 }) do
		local x = side * 7.0
		makePart(`PillarBase_{side}`, Vector3.new(4.2, 1.4, 4.6), CFrame.new(x, 1.0, 0), pal.StoneMid, Enum.Material.SmoothPlastic, Enum.PartType.Block, model)
		makePart(`PillarBody_{side}`, Vector3.new(3.4, 8.6, 3.8), CFrame.new(x, 6.0, 0), pal.StoneLight, Enum.Material.SmoothPlastic, Enum.PartType.Block, model)
		-- Front & back pillar runes
		for _, zSign in ipairs({ -1, 1 }) do
			makePart(`PillarRune_{side}_{zSign}`, Vector3.new(0.6, 3.8, 0.16), CFrame.new(x, 5.8, zSign * 1.96), pal.RuneGlow, Enum.Material.Neon, Enum.PartType.Block, model)
		end
	end

	-- Archway voussoir segments + keystone
	local archCenterY = 9.8
	local archRadius = 7.0
	local segments = 7
	for i = 1, segments do
		local t = (i - 0.5) / segments
		local ang = t * math.pi
		local cx = math.cos(ang) * archRadius
		local cy = archCenterY + math.sin(ang) * archRadius
		local isKeystone = (i == 4)
		local size = if isKeystone then Vector3.new(3.6, 3.6, 4.2) else Vector3.new(3.1, 2.8, 3.6)
		local color = if isKeystone then pal.StoneCream else pal.StoneMid
		local cf = CFrame.new(cx, cy, 0) * CFrame.Angles(0, 0, ang - math.pi * 0.5)
		makePart(`ArchStone_{i}`, size, cf, color, Enum.Material.SmoothPlastic, Enum.PartType.Block, model)

		for _, zSign in ipairs({ -1, 1 }) do
			local runeSize = if isKeystone then Vector3.new(1.2, 1.2, 0.18) else Vector3.new(1.2, 0.45, 0.18)
			local runeCF = cf * CFrame.new(0, 0, zSign * (size.Z * 0.5 + 0.08))
			if isKeystone then
				runeCF = runeCF * CFrame.Angles(0, 0, math.rad(45))
			end
			makePart(`ArchRune_{i}_{zSign}`, runeSize, runeCF, pal.RuneGlow, Enum.Material.Neon, Enum.PartType.Block, model)
		end
	end

	return model
end

local function buildCircularMagicCircle(entry: DecorationEntry): Model
	local pal = ArenaConfig.Palette
	local model = Instance.new("Model")
	model.Name = entry.Id
	makePivotBase(model)

	-- Ultra-flat flush floor rings at Y = 0.02..0.06 (never obstructs movement)
	local ringRadii = { 18.0, 13.5, 7.6 }
	for idx, radius in ipairs(ringRadii) do
		local segments = 24
		local chord = 2 * radius * math.sin(math.pi / segments) + 0.15
		local thickness = if idx == 1 then 0.75 else 0.55
		for s = 0, segments - 1 do
			local ang = (s / segments) * math.pi * 2
			local x = math.cos(ang) * radius
			local z = math.sin(ang) * radius
			local cf = CFrame.new(x, 0.04, z) * CFrame.Angles(0, -ang + math.pi * 0.5, 0)
			makePart(`Ring_{idx}_{s}`, Vector3.new(chord, 0.06, thickness), cf, pal.RuneGlow, Enum.Material.Neon, Enum.PartType.Block, model)
		end
	end

	-- Inscribed rotated double-square (8-pointed arcane star)
	local sqRadius = 13.3
	local sideLen = sqRadius * math.sqrt(2)
	local offset = sqRadius * math.sqrt(2) * 0.5
	for sqIdx, rotOffset in ipairs({ 0, math.pi * 0.25 }) do
		for k = 0, 3 do
			local ang = rotOffset + k * (math.pi * 0.5)
			local cf = CFrame.Angles(0, ang, 0) * CFrame.new(0, 0.045, offset)
			makePart(`StarBar_{sqIdx}_{k}`, Vector3.new(sideLen, 0.05, 0.45), cf, pal.RuneGlow, Enum.Material.Neon, Enum.PartType.Block, model)
		end
	end

	-- 8 outer rune diamonds between outer & middle rings
	for i = 0, 7 do
		local ang = i * (math.pi * 0.25)
		local cf = CFrame.Angles(0, ang, 0) * CFrame.new(0, 0.05, 15.75) * CFrame.Angles(0, math.rad(45), 0)
		makePart(`RunePip_{i}`, Vector3.new(1.1, 0.05, 1.1), cf, pal.RuneGlow, Enum.Material.Neon, Enum.PartType.Block, model)
	end

	return model
end

local defaultBuilders: { [AssetType]: AssetFactory } = {
	SmallFantasyTree = buildSmallFantasyTree,
	LargeFantasyTree = buildLargeFantasyTree,
	LowPolyRock = buildLowPolyRock,
	BlueGlowingCrystal = function(e: DecorationEntry): Model
		return buildGlowingCrystal(e, ArenaConfig.Palette.CrystalBlue, ArenaConfig.Palette.CrystalBlueDeep)
	end,
	PurpleGlowingCrystal = function(e: DecorationEntry): Model
		return buildGlowingCrystal(e, ArenaConfig.Palette.CrystalPurple, ArenaConfig.Palette.CrystalPurpleDeep)
	end,
	AncientStonePillar = buildAncientStonePillar,
	SmallMushroom = buildSmallMushroom,
	AncientPortal = buildAncientPortal,
	CircularMagicCircle = buildCircularMagicCircle,
}

-- =============================================================================
-- AI / GLB Model Drop-In Replacement Lookup
-- =============================================================================

local function ensureAssetModelFolder(): Folder
	local rootName = ArenaConfig.Assets.RootFolderName
	local subName = ArenaConfig.Assets.ModelFolderName

	local assetsRoot = ReplicatedStorage:FindFirstChild(rootName)
	if not assetsRoot or not assetsRoot:IsA("Folder") then
		local created = Instance.new("Folder")
		created.Name = rootName
		created.Parent = ReplicatedStorage
		assetsRoot = created
	end

	local modelFolder = assetsRoot:FindFirstChild(subName)
	if not modelFolder or not modelFolder:IsA("Folder") then
		local createdSub = Instance.new("Folder")
		createdSub.Name = subName
		createdSub.Parent = assetsRoot
		modelFolder = createdSub
	end

	return modelFolder :: Folder
end

local function findImportedModelTemplate(assetType: AssetType): Instance?
	local modelFolder = ensureAssetModelFolder()
	local candidateNames = ArenaConfig.Assets.ModelNames[assetType]
	if candidateNames then
		for _, candidate in ipairs(candidateNames) do
			local found = modelFolder:FindFirstChild(candidate)
			if found and (found:IsA("Model") or found:IsA("BasePart")) then
				return found
			end
		end
	end
	return nil
end

local function instantiateFromTemplate(template: Instance, entry: DecorationEntry): Model
	local wrapper = Instance.new("Model")
	wrapper.Name = entry.Id

	local cloned = template:Clone()
	if cloned:IsA("Model") then
		if entry.Scale ~= 1 then
			cloned:ScaleTo(cloned:GetScale() * entry.Scale)
		end
		-- Ground bottom-center of imported model cleanly onto entry.Position
		local bbCF, bbSize = cloned:GetBoundingBox()
		local bottomCenter = bbCF.Position - Vector3.new(0, bbSize.Y * 0.5, 0)
		local currentPivot = cloned:GetPivot()
		local pivotOffsetFromBottom = bottomCenter - currentPivot.Position
		local targetCF = CFrame.new(entry.Position) * CFrame.Angles(0, math.rad(entry.RotationY), 0)
		cloned:PivotTo(targetCF * CFrame.new(-pivotOffsetFromBottom))
		cloned.Parent = wrapper
	elseif cloned:IsA("BasePart") then
		cloned.Size = cloned.Size * entry.Scale
		local targetCF = CFrame.new(entry.Position + Vector3.new(0, cloned.Size.Y * 0.5, 0))
			* CFrame.Angles(0, math.rad(entry.RotationY), 0)
		cloned.CFrame = targetCF
		cloned.Parent = wrapper
		wrapper.PrimaryPart = cloned
	end

	wrapper:SetAttribute("AssetSource", "ImportedModel")
	return wrapper
end

-- =============================================================================
-- Public API
-- =============================================================================

--[[
	Allows future modules to register a custom procedural or model-based factory for any AssetType.
]]
function ArenaDecorations.RegisterAssetFactory(assetType: AssetType, factory: AssetFactory)
	customFactories[assetType] = factory
end

function ArenaDecorations.GetModelFolder(): Folder
	return ensureAssetModelFolder()
end

function ArenaDecorations.Build(arenaRoot: Folder): Folder
	local decoFolder = Instance.new("Folder")
	decoFolder.Name = ArenaConfig.Folders.Decorations
	decoFolder.Parent = arenaRoot

	local keepOutRadius = ArenaConfig.Dimensions.CombatDecorationKeepOutRadius

	for _, entry in ipairs(ArenaConfig.Decorations) do
		local radialDist = math.sqrt(entry.Position.X * entry.Position.X + entry.Position.Z * entry.Position.Z)
		if not entry.AllowInCombatZone and radialDist < keepOutRadius then
			warn(
				`[ArenaDecorations] Blocked decoration '{entry.Id}' ({entry.AssetType}) at radius {string.format("%.1f", radialDist)} — intrudes into central 90x90 combat zone!`
			)
			continue
		end

		local instanceModel: Model? = nil

		-- Priority 1: Imported AI/GLB Model placed inside ReplicatedStorage.Assets.ArenaModels
		local template = findImportedModelTemplate(entry.AssetType)
		if template then
			instanceModel = instantiateFromTemplate(template, entry)
		-- Priority 2: Code-registered custom factory
		elseif customFactories[entry.AssetType] then
			instanceModel = customFactories[entry.AssetType](entry)
			instanceModel:SetAttribute("AssetSource", "CustomFactory")
		-- Priority 3: Built-in stylized low-poly Part placeholder
		else
			local builder = defaultBuilders[entry.AssetType]
			if builder then
				local built = builder(entry)
				if entry.Scale ~= 1 then
					built:ScaleTo(entry.Scale)
				end
				built:PivotTo(CFrame.new(entry.Position) * CFrame.Angles(0, math.rad(entry.RotationY), 0))
				built:SetAttribute("AssetSource", "ProceduralPlaceholder")
				instanceModel = built
			end
		end

		if instanceModel then
			instanceModel:SetAttribute("AssetType", entry.AssetType)
			instanceModel:SetAttribute("DecorationId", entry.Id)
			ArenaDecorations.ApplyCollisionRule(instanceModel, entry.AssetType)
			instanceModel.Parent = decoFolder
			CollectionService:AddTag(instanceModel, ArenaConfig.Tags.Decoration)
		end
	end

	return decoFolder
end

return ArenaDecorations

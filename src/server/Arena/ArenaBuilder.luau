--!strict
--[[
	ArenaBuilder.luau
	Idempotent procedural builder for the ArenaGear 180 x 180 studs low-poly fantasy arena.

	Workspace Hierarchy Created:
	Workspace
	└── ArenaGear_Arena [Tag: "Arena"]
	    ├── Ground        (180x180 grass floor + 90x90 circular stone combat plaza + gateway pads)
	    ├── Boundaries    (Stylized stone-and-timber perimeter walls with 4 open enemy gateways)
	    ├── Decorations   (Trees, rocks, glowing crystals, stone pillars, portal, magic circle)
	    └── SpawnPoints   (PlayerSpawn at 0,0,0 + 4-direction 55-65 stud EnemySpawn ring)
]]

local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local SharedFolder = ReplicatedStorage:WaitForChild("Shared")
local ArenaSharedFolder = SharedFolder:WaitForChild("Arena")
local ArenaConfig = require(ArenaSharedFolder:WaitForChild("ArenaConfig") :: ModuleScript)

local ArenaServerFolder = script.Parent :: Folder
local ArenaDecorations = require(ArenaServerFolder:WaitForChild("ArenaDecorations") :: ModuleScript)
local ArenaSpawnPoints = require(ArenaServerFolder:WaitForChild("ArenaSpawnPoints") :: ModuleScript)

export type ArenaHandle = {
	Root: Folder,
	Ground: Folder,
	Boundaries: Folder,
	Decorations: Folder,
	SpawnRegistry: ArenaSpawnPoints.SpawnRegistry,
}

type CollisionProfile = "GroundCollider" | "VisualBoundary" | "CosmeticFloor"

local ArenaBuilder = {}

local function applyCollisionProfile(part: BasePart, profile: CollisionProfile)
	part.Anchored = true
	part.TopSurface = Enum.SurfaceType.Smooth
	part.BottomSurface = Enum.SurfaceType.Smooth

	if profile == "GroundCollider" then
		part.CanCollide = true
		part.CanQuery = true
		part.CanTouch = true
	elseif profile == "VisualBoundary" then
		part.CanCollide = true
		part.CanQuery = true
		part.CanTouch = false
	elseif profile == "CosmeticFloor" then
		part.CanCollide = false
		part.CanQuery = false
		part.CanTouch = false
	end
end

local function createBlock(
	name: string,
	size: Vector3,
	cf: CFrame,
	color: Color3,
	material: Enum.Material,
	profile: CollisionProfile,
	parent: Instance
): Part
	local part = Instance.new("Part")
	part.Name = name
	part.Shape = Enum.PartType.Block
	part.Size = size
	part.CFrame = cf
	part.Color = color
	part.Material = material
	applyCollisionProfile(part, profile)
	part.Parent = parent
	return part
end

local function createFlatCylinder(
	name: string,
	diameter: number,
	height: number,
	topY: number,
	color: Color3,
	material: Enum.Material,
	profile: CollisionProfile,
	parent: Instance
): Part
	local part = Instance.new("Part")
	part.Name = name
	part.Shape = Enum.PartType.Cylinder
	-- Roblox Cylinder axis is X, so Size = (height, diameter, diameter) rotated 90 deg on Z
	part.Size = Vector3.new(height, diameter, diameter)
	part.CFrame = CFrame.new(0, topY - height * 0.5, 0) * CFrame.Angles(0, 0, math.rad(90))
	part.Color = color
	part.Material = material
	applyCollisionProfile(part, profile)
	part.Parent = parent
	return part
end

local function buildGround(arenaRoot: Folder): Folder
	local dim = ArenaConfig.Dimensions
	local pal = ArenaConfig.Palette

	local groundFolder = Instance.new("Folder")
	groundFolder.Name = ArenaConfig.Folders.Ground
	groundFolder.Parent = arenaRoot

	-- 1. Main 180 x 180 studs flat grass floor (top surface at Y = -0.05)
	createBlock(
		"GrassFloor",
		Vector3.new(dim.ArenaSize, dim.GroundThickness, dim.ArenaSize),
		CFrame.new(0, dim.GrassSurfaceY - dim.GroundThickness * 0.5, 0),
		pal.GrassMain,
		Enum.Material.SmoothPlastic,
		"GroundCollider",
		groundFolder
	)

	-- 2. Central 90 x 90 studs circular stone combat arena (top surface at Y = 0.0)
	-- Outer bevel stone rim (92 studs) + Main stone combat disk (90 studs)
	createFlatCylinder(
		"CombatStoneRim",
		dim.CombatCircleDiameter + 2.5,
		0.45,
		dim.StoneSurfaceY - 0.02,
		pal.StoneMid,
		Enum.Material.SmoothPlastic,
		"CosmeticFloor",
		groundFolder
	)
	createFlatCylinder(
		"CombatStoneFloor",
		dim.CombatCircleDiameter,
		0.5,
		dim.StoneSurfaceY,
		pal.StoneCream,
		Enum.Material.SmoothPlastic,
		"GroundCollider",
		groundFolder
	)

	-- Subtle concentric decorative stone rings inside the 90x90 combat area (non-colliding flush trim)
	createFlatCylinder(
		"CombatStoneRing_Outer",
		74,
		0.04,
		dim.StoneSurfaceY + 0.012,
		pal.StoneLight,
		Enum.Material.SmoothPlastic,
		"CosmeticFloor",
		groundFolder
	)
	createFlatCylinder(
		"CombatStoneRing_Inner",
		56,
		0.04,
		dim.StoneSurfaceY + 0.02,
		pal.StoneCream,
		Enum.Material.SmoothPlastic,
		"CosmeticFloor",
		groundFolder
	)

	-- 3. Four stone gateway entry pads (North, South, East, West) marking enemy approach lanes
	local padLength = 16
	local padWidth = dim.GatewayWidth - 2
	local padCenterDist = dim.ArenaHalfSize - padLength * 0.5 - 2
	local gatewayPads = {
		{ Name = "GatewayPad_North", Pos = Vector3.new(0, dim.GrassSurfaceY + 0.015, -padCenterDist), Size = Vector3.new(padWidth, 0.06, padLength) },
		{ Name = "GatewayPad_South", Pos = Vector3.new(0, dim.GrassSurfaceY + 0.015, padCenterDist), Size = Vector3.new(padWidth, 0.06, padLength) },
		{ Name = "GatewayPad_East", Pos = Vector3.new(padCenterDist, dim.GrassSurfaceY + 0.015, 0), Size = Vector3.new(padLength, 0.06, padWidth) },
		{ Name = "GatewayPad_West", Pos = Vector3.new(-padCenterDist, dim.GrassSurfaceY + 0.015, 0), Size = Vector3.new(padLength, 0.06, padWidth) },
	}
	for _, pad in ipairs(gatewayPads) do
		createBlock(pad.Name, pad.Size, CFrame.new(pad.Pos), pal.StoneLight, Enum.Material.SmoothPlastic, "CosmeticFloor", groundFolder)
	end

	return groundFolder
end

local function buildBoundaries(arenaRoot: Folder): Folder
	local pal = ArenaConfig.Palette
	local dim = ArenaConfig.Dimensions

	local boundaryFolder = Instance.new("Folder")
	boundaryFolder.Name = ArenaConfig.Folders.Boundaries
	boundaryFolder.Parent = arenaRoot

	-- Stylized low-poly stone-and-timber perimeter walls with open enemy gateways
	for _, seg in ipairs(ArenaConfig.Boundary.WallSegments) do
		-- Lower stone masonry wall
		createBlock(
			seg.Name,
			seg.Size,
			CFrame.new(seg.Position),
			pal.StoneLight,
			Enum.Material.SmoothPlastic,
			"VisualBoundary",
			boundaryFolder
		)

		-- Warm stylized timber cap beam along the top of each wall
		local capSize = Vector3.new(seg.Size.X + 0.4, 1.1, seg.Size.Z + 0.4)
		local capPos = Vector3.new(seg.Position.X, seg.Position.Y + seg.Size.Y * 0.5 + 0.45, seg.Position.Z)
		createBlock(
			`{seg.Name}_WoodCap`,
			capSize,
			CFrame.new(capPos),
			pal.WoodTrim,
			Enum.Material.SmoothPlastic,
			"VisualBoundary",
			boundaryFolder
		)

		-- Base stone plinth trim for visual grounding
		local baseSize = Vector3.new(seg.Size.X + 0.6, 1.0, seg.Size.Z + 0.6)
		local basePos = Vector3.new(seg.Position.X, 0.45, seg.Position.Z)
		createBlock(
			`{seg.Name}_BaseTrim`,
			baseSize,
			CFrame.new(basePos),
			pal.StoneMid,
			Enum.Material.SmoothPlastic,
			"CosmeticFloor",
			boundaryFolder
		)
	end

	-- Clear visual playable boundary curb inset slightly inside the walls (at PlayableHalfSize)
	local curbHalf = ArenaConfig.Boundary.PlayableHalfSize
	local curbSpan = curbHalf * 2
	local curbThickness = 0.7
	local curbY = dim.GrassSurfaceY + 0.025
	local curbs = {
		{ Name = "PlayableCurb_North", Pos = Vector3.new(0, curbY, -curbHalf), Size = Vector3.new(curbSpan, 0.05, curbThickness) },
		{ Name = "PlayableCurb_South", Pos = Vector3.new(0, curbY, curbHalf), Size = Vector3.new(curbSpan, 0.05, curbThickness) },
		{ Name = "PlayableCurb_East", Pos = Vector3.new(curbHalf, curbY, 0), Size = Vector3.new(curbThickness, 0.05, curbSpan) },
		{ Name = "PlayableCurb_West", Pos = Vector3.new(-curbHalf, curbY, 0), Size = Vector3.new(curbThickness, 0.05, curbSpan) },
	}
	for _, curb in ipairs(curbs) do
		createBlock(curb.Name, curb.Size, CFrame.new(curb.Pos), pal.BoundaryCurb, Enum.Material.SmoothPlastic, "CosmeticFloor", boundaryFolder)
	end

	return boundaryFolder
end

local function findExistingArena(): Folder?
	-- Check by name first, then by CollectionService tag to guarantee no duplicates
	local byName = workspace:FindFirstChild(ArenaConfig.ArenaName)
	if byName and byName:IsA("Folder") then
		return byName
	end

	for _, tagged in ipairs(CollectionService:GetTagged(ArenaConfig.Tags.Arena)) do
		if tagged:IsA("Folder") and tagged:IsDescendantOf(workspace) then
			return tagged
		end
	end

	return nil
end

function ArenaBuilder.DestroyExisting()
	local toDestroy: { Instance } = {}

	local byName = workspace:FindFirstChild(ArenaConfig.ArenaName)
	if byName then
		table.insert(toDestroy, byName)
	end

	for _, tagged in ipairs(CollectionService:GetTagged(ArenaConfig.Tags.Arena)) do
		if tagged:IsDescendantOf(workspace) and not table.find(toDestroy, tagged) then
			table.insert(toDestroy, tagged)
		end
	end

	for _, inst in ipairs(toDestroy) do
		inst:Destroy()
	end
end

--[[
	Builds the procedural ArenaGear arena idempotently.
	If an arena with the current version already exists in Workspace and forceRebuild is not true,
	it reuses and returns the existing arena without duplicating any instances.
]]
function ArenaBuilder.Build(forceRebuild: boolean?): ArenaHandle
	if forceRebuild then
		ArenaBuilder.DestroyExisting()
	else
		local existing = findExistingArena()
		if existing then
			local versionAttr = existing:GetAttribute("ArenaVersion")
			local ground = existing:FindFirstChild(ArenaConfig.Folders.Ground)
			local boundaries = existing:FindFirstChild(ArenaConfig.Folders.Boundaries)
			local decorations = existing:FindFirstChild(ArenaConfig.Folders.Decorations)
			local registry = ArenaSpawnPoints.HydrateFromExisting(existing)

			if
				versionAttr == ArenaConfig.ArenaVersion
				and ground and ground:IsA("Folder")
				and boundaries and boundaries:IsA("Folder")
				and decorations and decorations:IsA("Folder")
				and registry
			then
				return {
					Root = existing,
					Ground = ground,
					Boundaries = boundaries,
					Decorations = decorations,
					SpawnRegistry = registry,
				}
			end

			-- Existing arena was incomplete or outdated: replace cleanly
			ArenaBuilder.DestroyExisting()
		end
	end

	local arenaRoot = Instance.new("Folder")
	arenaRoot.Name = ArenaConfig.ArenaName
	arenaRoot:SetAttribute("ArenaVersion", ArenaConfig.ArenaVersion)
	arenaRoot:SetAttribute("ArenaSize", ArenaConfig.Dimensions.ArenaSize)
	arenaRoot:SetAttribute("CombatZoneSize", ArenaConfig.Dimensions.CombatZoneSize)
	arenaRoot.Parent = workspace

	CollectionService:AddTag(arenaRoot, ArenaConfig.Tags.Arena)

	local groundFolder = buildGround(arenaRoot)
	local boundariesFolder = buildBoundaries(arenaRoot)
	local decorationsFolder = ArenaDecorations.Build(arenaRoot)
	local spawnRegistry = ArenaSpawnPoints.Build(arenaRoot, groundFolder)

	return {
		Root = arenaRoot,
		Ground = groundFolder,
		Boundaries = boundariesFolder,
		Decorations = decorationsFolder,
		SpawnRegistry = spawnRegistry,
	}
end

return ArenaBuilder

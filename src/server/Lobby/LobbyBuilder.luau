--!strict
--[[
	LobbyBuilder.luau
	Procedural cartoon low-poly fantasy Lobby Plaza builder (100x100 studs at Z = +420) for ArenaGear Stage 7.6.

	Protection Guarantees:
	- Builds strictly under workspace.ArenaGear_Lobby (NEVER modifies or deletes workspace.Arena).
	- Bright, welcoming Asian-appeal low-poly fantasy aesthetic: warm sand & radial cobblestones,
	  glowing central cyan-blue magic portal crystal, left Hero pavilion, right Weapon armory stand,
	  rear Achievement monument wall, and surrounding Monster/Equipment/Synergy collector stalls.
	- Uses ArenaConfig.CollisionGroups.PlayerBarrier for perimeter containment barriers so players stay safely in plaza.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local SharedFolder = ReplicatedStorage:WaitForChild("Shared")
local ArenaSharedFolder = SharedFolder:WaitForChild("Arena")
local ArenaConfig = require(ArenaSharedFolder:WaitForChild("ArenaConfig") :: ModuleScript)
local LobbySharedFolder = SharedFolder:WaitForChild("Lobby")
local LobbyConfig = require(LobbySharedFolder:WaitForChild("LobbyConfig") :: ModuleScript)

export type LobbyBuildRefs = {
	Root: Folder,
	PortalPrompt: ProximityPrompt,
	CharacterPrompt: ProximityPrompt,
	WeaponPrompt: ProximityPrompt,
	AchievementPrompt: ProximityPrompt,
}

local LobbyBuilder = {}

local function makePart(
	parent: Instance,
	name: string,
	size: Vector3,
	cf: CFrame,
	color: Color3,
	material: Enum.Material?,
	canCollide: boolean?,
	shape: Enum.PartType?
): Part
	local p = Instance.new("Part")
	p.Name = name
	p.Size = size
	p.CFrame = cf
	p.Color = color
	p.Material = material or Enum.Material.SmoothPlastic
	p.Anchored = true
	p.CanCollide = if canCollide == nil then true else canCollide
	p.TopSurface = Enum.SurfaceType.Smooth
	p.BottomSurface = Enum.SurfaceType.Smooth
	if shape then
		p.Shape = shape
	end
	p.Parent = parent
	return p
end

local function addSignLabel(part: BasePart, text: string, accentColor: Color3, yOffset: number)
	local gui = Instance.new("BillboardGui")
	gui.Name = "ZoneLabel"
	gui.Size = UDim2.new(0, 180, 0, 38)
	gui.StudsOffset = Vector3.new(0, yOffset, 0)
	gui.AlwaysOnTop = false
	gui.MaxDistance = 85
	gui.Parent = part

	local bg = Instance.new("Frame")
	bg.Size = UDim2.fromScale(1, 1)
	bg.BackgroundColor3 = Color3.fromRGB(20, 26, 42)
	bg.BackgroundTransparency = 0.18
	bg.BorderSizePixel = 0
	bg.Parent = gui

	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 10)
	corner.Parent = bg

	local stroke = Instance.new("UIStroke")
	stroke.Color = accentColor
	stroke.Thickness = 1.6
	stroke.Parent = bg

	local lbl = Instance.new("TextLabel")
	lbl.BackgroundTransparency = 1
	lbl.Size = UDim2.fromScale(1, 1)
	lbl.Font = Enum.Font.GothamBlack
	lbl.Text = text
	lbl.TextColor3 = Color3.fromRGB(246, 250, 255)
	lbl.TextSize = 14
	lbl.Parent = bg
end

local function makePrompt(parent: Instance, actionText: string, objectText: string, distance: number): ProximityPrompt
	local prompt = Instance.new("ProximityPrompt")
	prompt.ActionText = actionText
	prompt.ObjectText = objectText
	prompt.KeyboardKeyCode = Enum.KeyCode.E
	prompt.HoldDuration = 0
	prompt.MaxActivationDistance = distance
	prompt.RequiresLineOfSight = false
	prompt.Parent = parent
	return prompt
end

local function buildPlazaFloorAndBoundaries(root: Folder)
	local center = LobbyConfig.Center
	local size = LobbyConfig.PlazaSize
	local half = LobbyConfig.PlazaHalfSize
	local pal = LobbyConfig.Palette

	local floorFolder = Instance.new("Folder")
	floorFolder.Name = "FloorAndPaths"
	floorFolder.Parent = root

	-- Main 100x100 bright sandy-stone plaza slab
	makePart(
		floorFolder,
		"PlazaBase",
		Vector3.new(size, 2, size),
		CFrame.new(center.X, -1, center.Z),
		pal.SandFloor,
		Enum.Material.SmoothPlastic,
		true
	)

	-- Outer bright grass trim strips framing the courtyard
	local trimWidth = 6
	for _, spec in ipairs({
		{ Size = Vector3.new(size, 0.14, trimWidth), Offset = Vector3.new(0, 0.07, -half + trimWidth * 0.5) },
		{ Size = Vector3.new(size, 0.14, trimWidth), Offset = Vector3.new(0, 0.07, half - trimWidth * 0.5) },
		{ Size = Vector3.new(trimWidth, 0.14, size - trimWidth * 2), Offset = Vector3.new(-half + trimWidth * 0.5, 0.07, 0) },
		{ Size = Vector3.new(trimWidth, 0.14, size - trimWidth * 2), Offset = Vector3.new(half - trimWidth * 0.5, 0.07, 0) },
	}) do
		makePart(
			floorFolder,
			"GrassTrim",
			spec.Size,
			CFrame.new(center + spec.Offset),
			pal.GrassBorder,
			Enum.Material.SmoothPlastic,
			false
		)
	end

	-- Central cobblestone circle + 4 radial pathways (inspired by reference town square)
	for i = 1, 20 do
		local angle = (i / 20) * math.pi * 2
		local r = 13.5
		local stonePos = center + Vector3.new(math.cos(angle) * r, 0.08, math.sin(angle) * r)
		makePart(
			floorFolder,
			`CobbleRing_{i}`,
			Vector3.new(3.4, 0.16, 2.4),
			CFrame.new(stonePos) * CFrame.Angles(0, -angle, 0),
			pal.CobbleStone,
			Enum.Material.Slate,
			false
		)
	end

	for _, dir in ipairs({
		Vector3.new(0, 0, 1),
		Vector3.new(0, 0, -1),
		Vector3.new(1, 0, 0),
		Vector3.new(-1, 0, 0),
	}) do
		for step = 1, 5 do
			local dist = 16 + step * 5.2
			local pos = center + dir * dist + Vector3.new(0, 0.08, 0)
			local rotY = if math.abs(dir.X) > 0.5 then math.rad(90) else 0
			makePart(
				floorFolder,
				"PathStone",
				Vector3.new(4.8, 0.16, 3.6),
				CFrame.new(pos) * CFrame.Angles(0, rotY, 0),
				if step % 2 == 0 then pal.LightStone else pal.CobbleStone,
				Enum.Material.Slate,
				false
			)
		end
	end

	-- Low decorative stone walls + tall invisible player containment barriers
	local wallFolder = Instance.new("Folder")
	wallFolder.Name = "LobbyBoundaries"
	wallFolder.Parent = root

	local wallH = LobbyConfig.WallHeight
	local barrierH = LobbyConfig.InvisibleBarrierHeight
	local wallGroup = ArenaConfig.CollisionGroups.PlayerBarrier

	local edges = {
		{ Size = Vector3.new(size + 2, wallH, 2), BSize = Vector3.new(size + 2, barrierH, 2), Offset = Vector3.new(0, wallH * 0.5, -half) },
		{ Size = Vector3.new(size + 2, wallH, 2), BSize = Vector3.new(size + 2, barrierH, 2), Offset = Vector3.new(0, wallH * 0.5, half) },
		{ Size = Vector3.new(2, wallH, size), BSize = Vector3.new(2, barrierH, size), Offset = Vector3.new(-half, wallH * 0.5, 0) },
		{ Size = Vector3.new(2, wallH, size), BSize = Vector3.new(2, barrierH, size), Offset = Vector3.new(half, wallH * 0.5, 0) },
	}
	for idx, edge in ipairs(edges) do
		local w = makePart(
			wallFolder,
			`StoneWall_{idx}`,
			edge.Size,
			CFrame.new(center + edge.Offset),
			pal.LightStone,
			Enum.Material.SmoothPlastic,
			true
		)
		w.CollisionGroup = wallGroup

		local cap = makePart(
			wallFolder,
			`WallCap_{idx}`,
			Vector3.new(edge.Size.X + 0.3, 0.55, edge.Size.Z + 0.3),
			CFrame.new(center + Vector3.new(edge.Offset.X, wallH + 0.25, edge.Offset.Z)),
			pal.WarmWood,
			Enum.Material.WoodPlanks,
			false
		)
		cap.CanQuery = false

		local barrier = makePart(
			wallFolder,
			`InvisibleBarrier_{idx}`,
			edge.BSize,
			CFrame.new(center + Vector3.new(edge.Offset.X, barrierH * 0.5, edge.Offset.Z)),
			pal.LightStone,
			Enum.Material.SmoothPlastic,
			true
		)
		barrier.Transparency = 1
		barrier.CanQuery = false
		barrier.CastShadow = false
		barrier.CollisionGroup = wallGroup
	end
end

local function buildCentralMagicPortal(root: Folder): ProximityPrompt
	local pos = LobbyConfig.Zones.PortalCenter
	local pal = LobbyConfig.Palette

	local portalModel = Instance.new("Model")
	portalModel.Name = "CentralMagicPortal"
	portalModel.Parent = root

	-- Octagonal stone base ring
	local base = makePart(
		portalModel,
		"PortalBase",
		Vector3.new(1.4, 11.5, 11.5),
		CFrame.new(pos + Vector3.new(0, 0.7, 0)) * CFrame.Angles(0, 0, math.rad(90)),
		pal.CobbleStone,
		Enum.Material.Slate,
		true,
		Enum.PartType.Cylinder
	)

	-- Glowing cyan magic circle disk
	local ring = makePart(
		portalModel,
		"PortalGlowDisk",
		Vector3.new(0.25, 8.8, 8.8),
		CFrame.new(pos + Vector3.new(0, 1.48, 0)) * CFrame.Angles(0, 0, math.rad(90)),
		pal.PortalCyan,
		Enum.Material.Neon,
		false,
		Enum.PartType.Cylinder
	)
	ring.Transparency = 0.2

	-- Vertical glowing blue light column (matching reference plaza crystal beacon)
	local beam = makePart(
		portalModel,
		"PortalBeam",
		Vector3.new(16, 6.2, 6.2),
		CFrame.new(pos + Vector3.new(0, 9.2, 0)) * CFrame.Angles(0, 0, math.rad(90)),
		pal.PortalCyan,
		Enum.Material.Neon,
		false,
		Enum.PartType.Cylinder
	)
	beam.Transparency = 0.68
	beam.CastShadow = false

	-- Floating central faceted magic crystal
	local crystal = makePart(
		portalModel,
		"PortalCrystal",
		Vector3.new(3.2, 7.2, 3.2),
		CFrame.new(pos + Vector3.new(0, 6.6, 0)) * CFrame.Angles(math.rad(6), math.rad(35), math.rad(8)),
		pal.PortalBlue,
		Enum.Material.Neon,
		false
	)
	crystal.Transparency = 0.15

	local light = Instance.new("PointLight")
	light.Color = pal.PortalCyan
	light.Brightness = 2.6
	light.Range = 36
	light.Parent = crystal

	addSignLabel(crystal, "⚔ 竞技场传送门 · 开始游戏", pal.PortalCyan, 6.5)
	return makePrompt(base, "开始游戏", "竞技场魔法传送门", 14)
end

local function buildCharacterPavilion(root: Folder): ProximityPrompt
	local pos = LobbyConfig.Zones.CharacterZone
	local pal = LobbyConfig.Palette

	local model = Instance.new("Model")
	model.Name = "CharacterShowcaseZone"
	model.Parent = root

	local dais = makePart(
		model,
		"HeroDais",
		Vector3.new(12, 1.0, 12),
		CFrame.new(pos + Vector3.new(0, 0.5, 0)),
		pal.LightStone,
		Enum.Material.SmoothPlastic,
		true
	)

	-- Wooden pavilion posts + warm fantasy awning roof
	for _, off in ipairs({
		Vector3.new(-5.2, 5.5, -5.2),
		Vector3.new(5.2, 5.5, -5.2),
		Vector3.new(-5.2, 5.5, 5.2),
		Vector3.new(5.2, 5.5, 5.2),
	}) do
		makePart(model, "Post", Vector3.new(0.9, 10, 0.9), CFrame.new(pos + off), pal.DarkTimber, Enum.Material.Wood, true)
	end

	makePart(
		model,
		"PavilionRoof",
		Vector3.new(13.5, 1.2, 13.5),
		CFrame.new(pos + Vector3.new(0, 10.8, 0)),
		pal.RoofBlue,
		Enum.Material.SmoothPlastic,
		false
	)

	-- Decorative stylized hero crest statue placeholder
	local crest = makePart(
		model,
		"HeroCrest",
		Vector3.new(2.2, 4.4, 2.2),
		CFrame.new(pos + Vector3.new(-2.4, 3.2, 0)) * CFrame.Angles(0, math.rad(25), 0),
		Color3.fromRGB(142, 122, 255),
		Enum.Material.Neon,
		false
	)
	crest.Transparency = 0.25

	addSignLabel(dais, "⚔ 角色展示区 (按 C)", Color3.fromRGB(186, 134, 255), 11.5)
	return makePrompt(dais, "选择 / 解锁角色", "角色展示区", 12)
end

local function buildWeaponArmory(root: Folder): ProximityPrompt
	local pos = LobbyConfig.Zones.WeaponZone
	local pal = LobbyConfig.Palette

	local model = Instance.new("Model")
	model.Name = "WeaponShowcaseZone"
	model.Parent = root

	local dais = makePart(
		model,
		"WeaponDais",
		Vector3.new(12, 1.0, 12),
		CFrame.new(pos + Vector3.new(0, 0.5, 0)),
		pal.LightStone,
		Enum.Material.SmoothPlastic,
		true
	)

	for _, off in ipairs({
		Vector3.new(-5.2, 5.5, -5.2),
		Vector3.new(5.2, 5.5, -5.2),
		Vector3.new(-5.2, 5.5, 5.2),
		Vector3.new(5.2, 5.5, 5.2),
	}) do
		makePart(model, "Post", Vector3.new(0.9, 10, 0.9), CFrame.new(pos + off), pal.DarkTimber, Enum.Material.Wood, true)
	end

	makePart(
		model,
		"ArmoryRoof",
		Vector3.new(13.5, 1.2, 13.5),
		CFrame.new(pos + Vector3.new(0, 10.8, 0)),
		pal.RoofOrange,
		Enum.Material.SmoothPlastic,
		false
	)

	-- 4 glowing elemental weapon crystal placeholders (Energy, Flame, Thunder, Frost)
	local weaponDisplays = {
		{ Offset = Vector3.new(2.2, 3.2, -3.2), Color = Color3.fromRGB(82, 244, 255) },
		{ Offset = Vector3.new(2.2, 3.2, -1.1), Color = Color3.fromRGB(255, 134, 52) },
		{ Offset = Vector3.new(2.2, 3.2, 1.1), Color = Color3.fromRGB(96, 182, 255) },
		{ Offset = Vector3.new(2.2, 3.2, 3.2), Color = Color3.fromRGB(178, 242, 255) },
	}
	for i, spec in ipairs(weaponDisplays) do
		makePart(
			model,
			`WeaponPedestal_{i}`,
			Vector3.new(1.5, 1.6, 1.5),
			CFrame.new(pos + Vector3.new(spec.Offset.X, 1.8, spec.Offset.Z)),
			pal.WarmWood,
			Enum.Material.WoodPlanks,
			false
		)
		local orb = makePart(
			model,
			`WeaponCrystal_{i}`,
			Vector3.new(1.1, 2.2, 1.1),
			CFrame.new(pos + spec.Offset) * CFrame.Angles(0, math.rad(20 * i), math.rad(12)),
			spec.Color,
			Enum.Material.Neon,
			false
		)
		orb.Transparency = 0.12
	end

	addSignLabel(dais, "🪄 武器展示区 (按 V)", Color3.fromRGB(96, 196, 255), 11.5)
	return makePrompt(dais, "选择 / 解锁武器", "武器展示区", 12)
end

local function buildAchievementWallAndCodexCorners(root: Folder): ProximityPrompt
	local pal = LobbyConfig.Palette
	local wallPos = LobbyConfig.Zones.AchievementWall

	-- Rear Achievement Monument Wall
	local achModel = Instance.new("Model")
	achModel.Name = "AchievementDisplayWall"
	achModel.Parent = root

	local wallBase = makePart(
		achModel,
		"MonumentWall",
		Vector3.new(18, 9.5, 2.4),
		CFrame.new(wallPos + Vector3.new(0, 4.75, 0)),
		pal.LightStone,
		Enum.Material.SmoothPlastic,
		true
	)

	makePart(
		achModel,
		"NoticeBoard",
		Vector3.new(14, 6.0, 0.5),
		CFrame.new(wallPos + Vector3.new(0, 5.0, 1.3)),
		pal.WarmWood,
		Enum.Material.WoodPlanks,
		false
	)

	local crest = makePart(
		achModel,
		"GoldEmblem",
		Vector3.new(2.8, 2.8, 0.6),
		CFrame.new(wallPos + Vector3.new(0, 9.6, 1.2)) * CFrame.Angles(0, 0, math.rad(45)),
		pal.GoldTrim,
		Enum.Material.Neon,
		false
	)

	addSignLabel(crest, "🏆 成就与荣誉墙 (按 N)", pal.GoldTrim, 3.2)
	local achPrompt = makePrompt(wallBase, "查看成就与图鉴", "荣誉成就墙", 14)

	-- 3 Surrounding Codex Collector Stalls (Monster, Equipment, Synergy)
	local stalls = {
		{ Name = "MonsterCodexStall", Pos = LobbyConfig.Zones.MonsterCorner, RoofColor = Color3.fromRGB(204, 86, 108), Label = "👾 怪物图鉴区" },
		{ Name = "EquipmentCodexStall", Pos = LobbyConfig.Zones.EquipmentCorner, RoofColor = pal.RoofGreen, Label = "🛡 装备图鉴区" },
		{ Name = "SynergyCodexStall", Pos = LobbyConfig.Zones.SynergyCorner, RoofColor = Color3.fromRGB(168, 102, 232), Label = "✨ 流派图鉴区" },
	}
	for _, stall in ipairs(stalls) do
		local sm = Instance.new("Model")
		sm.Name = stall.Name
		sm.Parent = root

		local counter = makePart(
			sm,
			"Counter",
			Vector3.new(8.5, 2.6, 4.5),
			CFrame.new(stall.Pos + Vector3.new(0, 1.3, 0)),
			pal.WarmWood,
			Enum.Material.WoodPlanks,
			true
		)
		makePart(
			sm,
			"Awning",
			Vector3.new(9.6, 0.9, 6.2),
			CFrame.new(stall.Pos + Vector3.new(0, 6.8, 0)),
			stall.RoofColor,
			Enum.Material.SmoothPlastic,
			false
		)
		for _, xOff in ipairs({ -3.8, 3.8 }) do
			makePart(
				sm,
				"Pole",
				Vector3.new(0.6, 6.8, 0.6),
				CFrame.new(stall.Pos + Vector3.new(xOff, 3.4, -1.8)),
				pal.DarkTimber,
				Enum.Material.Wood,
				true
			)
		end
		addSignLabel(counter, stall.Label, stall.RoofColor, 7.4)
	end

	-- 4 Cozy Warm Lantern Posts around the central cobblestone ring
	for i = 1, 4 do
		local angle = math.rad(45 + (i - 1) * 90)
		local lp = LobbyConfig.Center + Vector3.new(math.cos(angle) * 16.5, 0, math.sin(angle) * 16.5)
		makePart(root, `LanternPost_{i}`, Vector3.new(0.7, 7.5, 0.7), CFrame.new(lp + Vector3.new(0, 3.75, 0)), pal.DarkTimber, Enum.Material.Wood, true)
		local bulb = makePart(root, `LanternBulb_{i}`, Vector3.new(1.3, 1.3, 1.3), CFrame.new(lp + Vector3.new(0, 7.8, 0)), Color3.fromRGB(255, 224, 134), Enum.Material.Neon, false, Enum.PartType.Ball)
		local l = Instance.new("PointLight")
		l.Color = Color3.fromRGB(255, 214, 130)
		l.Brightness = 1.4
		l.Range = 24
		l.Parent = bulb
	end

	return achPrompt
end

function LobbyBuilder.EnsureLobby(): LobbyBuildRefs
	local existing = workspace:FindFirstChild(LobbyConfig.RootFolderName)
	if existing and existing:IsA("Folder") then
		existing:Destroy()
	end

	local root = Instance.new("Folder")
	root.Name = LobbyConfig.RootFolderName
	root.Parent = workspace

	buildPlazaFloorAndBoundaries(root)
	local portalPrompt = buildCentralMagicPortal(root)
	local charPrompt = buildCharacterPavilion(root)
	local weaponPrompt = buildWeaponArmory(root)
	local achPrompt = buildAchievementWallAndCodexCorners(root)

	return {
		Root = root,
		PortalPrompt = portalPrompt,
		CharacterPrompt = charPrompt,
		WeaponPrompt = weaponPrompt,
		AchievementPrompt = achPrompt,
	}
end

return LobbyBuilder

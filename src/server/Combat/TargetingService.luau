--!strict
--[[
	TargetingService.luau
	Server-authoritative auto-targeting service for ArenaGear.

	Features:
	- Event-driven enemy registry via CollectionService ("Enemy" tag) — zero per-frame workspace scans.
	- Default 45-stud range selecting the nearest alive enemy.
	- Immediately invalidates dead, removed, or out-of-range targets and reacquires seamlessly.
	- Throttled per-player rescan cache (ScanInterval) to minimize CPU cost.
	- Extensible TargetQueryOptions (Range, Priority, custom Filter) for future weapons.
]]

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local SharedFolder = ReplicatedStorage:WaitForChild("Shared")
local CombatSharedFolder = SharedFolder:WaitForChild("Combat")
local CombatConfig = require(CombatSharedFolder:WaitForChild("CombatConfig") :: ModuleScript)
local WeaponConfig = require(CombatSharedFolder:WaitForChild("WeaponConfig") :: ModuleScript)

local CombatServerFolder = script.Parent :: Folder
local EnemyHealthService = require(CombatServerFolder:WaitForChild("EnemyHealthService") :: ModuleScript)

export type TargetPriority = WeaponConfig.TargetPriority
export type TargetFilterFn = (enemy: Model, rootPart: BasePart, distSq: number) -> boolean

export type TargetQueryOptions = {
	Range: number?,
	Priority: TargetPriority?,
	Filter: TargetFilterFn?,
}

export type TargetInfo = {
	Model: Model,
	RootPart: BasePart,
	Distance: number,
}

type PlayerTargetCache = {
	TargetModel: Model?,
	TargetRoot: BasePart?,
	LastScanTime: number,
	LastRange: number,
}

local TargetingService = {}

local isInitialized = false
local trackedEnemies: { [Model]: BasePart } = {}
local playerCaches: { [Player]: PlayerTargetCache } = {}
local playerInCombatChecker: ((Player) -> boolean)? = nil

local function trackEnemyInstance(inst: Instance)
	if not inst:IsA("Model") then
		return
	end
	local model = inst :: Model
	local root = model:FindFirstChild("HumanoidRootPart") or model.PrimaryPart
	if root and root:IsA("BasePart") then
		trackedEnemies[model] = root
	end
end

local function untrackEnemyInstance(inst: Instance)
	if inst:IsA("Model") then
		trackedEnemies[inst :: Model] = nil
	end
end

local function isCandidateStillValid(
	originPos: Vector3,
	model: Model,
	root: BasePart,
	rangeSq: number,
	filter: TargetFilterFn?
): (boolean, number)
	if not model.Parent or not root.Parent then
		return false, math.huge
	end
	if not EnemyHealthService.IsAlive(model) then
		return false, math.huge
	end

	local pos = root.Position
	if math.abs(pos.Y - originPos.Y) > CombatConfig.Targeting.MaxVerticalDiff then
		return false, math.huge
	end

	local dx = pos.X - originPos.X
	local dz = pos.Z - originPos.Z
	local distSq = dx * dx + dz * dz
	if distSq > rangeSq then
		return false, distSq
	end

	if filter and not filter(model, root, distSq) then
		return false, distSq
	end

	return true, distSq
end

function TargetingService.Init()
	if isInitialized then
		return
	end
	isInitialized = true

	for _, inst in ipairs(CollectionService:GetTagged(CombatConfig.Tags.Enemy)) do
		trackEnemyInstance(inst)
	end

	CollectionService:GetInstanceAddedSignal(CombatConfig.Tags.Enemy):Connect(trackEnemyInstance)
	CollectionService:GetInstanceRemovedSignal(CombatConfig.Tags.Enemy):Connect(untrackEnemyInstance)

	Players.PlayerRemoving:Connect(function(player: Player)
		playerCaches[player] = nil
	end)

	print(`[TargetingService] Initialized (default range={CombatConfig.Targeting.DefaultRange} studs, scanInterval={CombatConfig.Targeting.ScanInterval}s)`)
end

--[[
	Returns the live dictionary of tracked enemy Models -> HumanoidRootParts.
	Used by WeaponService for fast swept projectile collision without scanning Workspace.
]]
function TargetingService.GetTrackedEnemies(): { [Model]: BasePart }
	return trackedEnemies
end

function TargetingService.AcquireTarget(originPos: Vector3, options: TargetQueryOptions?): TargetInfo?
	local range = if options and options.Range then options.Range else CombatConfig.Targeting.DefaultRange
	local priority: TargetPriority = if options and options.Priority then options.Priority else "Nearest"
	local filter = if options then options.Filter else nil
	local rangeSq = range * range

	local bestModel: Model? = nil
	local bestRoot: BasePart? = nil
	local bestMetric = math.huge
	local bestDistSq = math.huge
	local staleModels: { Model } = {}

	for model, root in pairs(trackedEnemies) do
		if not model.Parent or not root.Parent then
			table.insert(staleModels, model)
			continue
		end

		local valid, distSq = isCandidateStillValid(originPos, model, root, rangeSq, filter)
		if not valid then
			continue
		end

		local metric: number
		if priority == "LowestHealth" then
			local hp, _ = EnemyHealthService.GetHealth(model)
			metric = hp * 10000 + distSq
		elseif priority == "HighestHealth" then
			local hp, _ = EnemyHealthService.GetHealth(model)
			metric = -hp * 10000 + distSq
		else
			metric = distSq
		end

		if metric < bestMetric then
			bestMetric = metric
			bestDistSq = distSq
			bestModel = model
			bestRoot = root
		end
	end

	for _, stale in ipairs(staleModels) do
		trackedEnemies[stale] = nil
	end

	if bestModel and bestRoot then
		return {
			Model = bestModel,
			RootPart = bestRoot,
			Distance = math.sqrt(bestDistSq),
		}
	end

	return nil
end

--[[
	Returns the active valid target for a player, using a throttled cache so scans do not
	run every frame while still instantly switching if a target dies, disappears, or leaves range.
]]
function TargetingService.SetPlayerInCombatChecker(checker: ((Player) -> boolean)?)
	playerInCombatChecker = checker
end

function TargetingService.GetPlayerTarget(player: Player, options: TargetQueryOptions?): TargetInfo?
	if playerInCombatChecker and not playerInCombatChecker(player) then
		playerCaches[player] = nil
		return nil
	end

	local character = player.Character
	if not character then
		return nil
	end
	local playerRoot = character:FindFirstChild("HumanoidRootPart")
	if not playerRoot or not playerRoot:IsA("BasePart") then
		return nil
	end

	local range = if options and options.Range then options.Range else CombatConfig.Targeting.DefaultRange
	local rangeSq = range * range
	local filter = if options then options.Filter else nil
	local now = os.clock()
	local originPos = playerRoot.Position

	local cache = playerCaches[player]
	if cache and cache.TargetModel and cache.TargetRoot and cache.LastRange == range then
		local valid, distSq = isCandidateStillValid(originPos, cache.TargetModel, cache.TargetRoot, rangeSq, filter)
		if valid and (now - cache.LastScanTime) < CombatConfig.Targeting.ScanInterval then
			return {
				Model = cache.TargetModel,
				RootPart = cache.TargetRoot,
				Distance = math.sqrt(distSq),
			}
		end
	end

	local acquired = TargetingService.AcquireTarget(originPos, options)
	playerCaches[player] = {
		TargetModel = if acquired then acquired.Model else nil,
		TargetRoot = if acquired then acquired.RootPart else nil,
		LastScanTime = now,
		LastRange = range,
	}
	return acquired
end

function TargetingService.InvalidatePlayerTarget(player: Player)
	playerCaches[player] = nil
end

return TargetingService

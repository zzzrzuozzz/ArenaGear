--!strict
--[[
	EnemyHealthService.luau
	Server-authoritative health and death lifecycle manager for all tagged enemies.

	Features:
	- Initializes normal enemies with MaxHealth = 30, Health = 30 (reuses existing "Enemy" tag).
	- Tracks authoritative HP server-side so client tampering with Humanoid.Health is ignored.
	- Guarantees death triggers strictly once (idempotent IsDead guard).
	- Immediately halts enemy movement, removes "Enemy" tag, and cleans up resources on death.
	- Provides reserved death/XP-drop callback hook for future progression systems.
]]

local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local SharedFolder = ReplicatedStorage:WaitForChild("Shared")
local CombatSharedFolder = SharedFolder:WaitForChild("Combat")
local CombatConfig = require(CombatSharedFolder:WaitForChild("CombatConfig") :: ModuleScript)

local ServerFolder = (script.Parent :: Instance).Parent :: Folder
local ArenaServerFolder = ServerFolder:WaitForChild("Arena") :: Folder
local EnemyMovementService = require(ArenaServerFolder:WaitForChild("EnemyMovementService") :: ModuleScript)

export type EnemyDeathInfo = {
	EnemyModel: Model,
	Position: Vector3,
	Killer: Player?,
	EnemyType: string,
	ExpDropValue: number,
}

export type DeathHandler = (info: EnemyDeathInfo) -> ()

type HealthRecord = {
	Model: Model,
	Humanoid: Humanoid,
	RootPart: BasePart,
	MaxHealth: number,
	Health: number,
	IsDead: boolean,
	ExpDropValue: number,
	Connections: { RBXScriptConnection },
}

local EnemyHealthService = {}

local isInitialized = false
local records: { [Model]: HealthRecord } = {}
local deathHandlers: { DeathHandler } = {}

local function cleanupRecord(model: Model)
	local rec = records[model]
	if not rec then
		return
	end
	for _, conn in ipairs(rec.Connections) do
		conn:Disconnect()
	end
	table.clear(rec.Connections)
	records[model] = nil
end

local function triggerDeath(rec: HealthRecord, killer: Player?)
	-- Strict anti-double-death guard
	if rec.IsDead then
		return
	end
	rec.IsDead = true
	rec.Health = 0

	local model = rec.Model
	local humanoid = rec.Humanoid
	local rootPart = rec.RootPart
	local deathPos = if rootPart.Parent then rootPart.Position else model:GetPivot().Position

	model:SetAttribute("Health", 0)
	model:SetAttribute("IsDead", true)

	-- Immediately remove Enemy tag so TargetingService excludes this enemy on the very same frame
	if CollectionService:HasTag(model, CombatConfig.Tags.Enemy) then
		CollectionService:RemoveTag(model, CombatConfig.Tags.Enemy)
	end

	-- Immediately stop all movement & physics drift
	EnemyMovementService.UnregisterEnemy(model)
	if humanoid.Parent then
		humanoid.WalkSpeed = 0
		humanoid:Move(Vector3.zero, false)
	end
	if rootPart.Parent then
		rootPart.AssemblyLinearVelocity = Vector3.zero
		rootPart.AssemblyAngularVelocity = Vector3.zero
		rootPart.Anchored = true
		rootPart.CanCollide = false
	end

	-- Notify death listeners (VFX broadcast + reserved future XP drop handlers)
	local enemyTypeAttr = model:GetAttribute("EnemyType")
	local deathInfo: EnemyDeathInfo = {
		EnemyModel = model,
		Position = deathPos,
		Killer = killer,
		EnemyType = if typeof(enemyTypeAttr) == "string" then enemyTypeAttr else "NormalEnemy",
		ExpDropValue = rec.ExpDropValue,
	}

	for _, handler in ipairs(deathHandlers) do
		task.spawn(handler, deathInfo)
	end

	-- Sync Roblox Humanoid death so EnemySpawnService cleans up corpse & handles test respawn
	if humanoid.Parent and humanoid.Health > 0 then
		humanoid.Health = 0
	end
end

function EnemyHealthService.RegisterEnemy(instance: Instance, overrideMaxHealth: number?): boolean
	if not instance:IsA("Model") then
		return false
	end
	local model = instance :: Model
	if records[model] then
		return true
	end

	local humanoid = model:FindFirstChildOfClass("Humanoid")
	local rootPart = model:FindFirstChild("HumanoidRootPart") or model.PrimaryPart
	if not humanoid or not rootPart or not rootPart:IsA("BasePart") then
		return false
	end

	if model:GetAttribute("IsDead") == true then
		return false
	end

	local customMaxAttr = model:GetAttribute("CustomMaxHealth")
	local maxHp = overrideMaxHealth
		or (if typeof(customMaxAttr) == "number" and customMaxAttr > 0 then customMaxAttr else CombatConfig.EnemyDefaults.MaxHealth)

	local expAttr = model:GetAttribute("ExpDropValue")
	local expValue = if typeof(expAttr) == "number" and expAttr >= 0 then expAttr else CombatConfig.EnemyDefaults.BaseExpDrop

	humanoid.MaxHealth = maxHp
	humanoid.Health = maxHp

	model:SetAttribute("MaxHealth", maxHp)
	model:SetAttribute("Health", maxHp)
	model:SetAttribute("IsDead", false)
	model:SetAttribute("ExpDropValue", expValue)

	local rec: HealthRecord = {
		Model = model,
		Humanoid = humanoid,
		RootPart = rootPart,
		MaxHealth = maxHp,
		Health = maxHp,
		IsDead = false,
		ExpDropValue = expValue,
		Connections = {},
	}
	records[model] = rec

	-- Catch external/command-bar kills cleanly without duplicating death logic
	table.insert(rec.Connections, humanoid.Died:Connect(function()
		triggerDeath(rec, nil)
	end))

	table.insert(rec.Connections, model.Destroying:Connect(function()
		cleanupRecord(model)
	end))

	table.insert(rec.Connections, model.AncestryChanged:Connect(function(_, newParent: Instance?)
		if not newParent then
			cleanupRecord(model)
		end
	end))

	return true
end

function EnemyHealthService.Init()
	if isInitialized then
		return
	end
	isInitialized = true

	-- Register any enemies already spawned before CombatService initialized
	for _, tagged in ipairs(CollectionService:GetTagged(CombatConfig.Tags.Enemy)) do
		EnemyHealthService.RegisterEnemy(tagged)
	end

	CollectionService:GetInstanceAddedSignal(CombatConfig.Tags.Enemy):Connect(function(inst: Instance)
		EnemyHealthService.RegisterEnemy(inst)
	end)

	print(`[EnemyHealthService] Initialized (default enemy HP={CombatConfig.EnemyDefaults.MaxHealth})`)
end

function EnemyHealthService.IsAlive(model: Model?): boolean
	if not model or not model.Parent then
		return false
	end
	local rec = records[model]
	if not rec then
		-- Lazy-register if tagged after startup
		if CollectionService:HasTag(model, CombatConfig.Tags.Enemy) and EnemyHealthService.RegisterEnemy(model) then
			rec = records[model]
		else
			return false
		end
	end
	if not rec then
		return false
	end
	return (not rec.IsDead) and rec.Health > 0 and rec.RootPart.Parent ~= nil and rec.Humanoid.Parent ~= nil
end

function EnemyHealthService.GetHealth(model: Model): (number, number)
	local rec = records[model]
	if not rec then
		return 0, 0
	end
	return rec.Health, rec.MaxHealth
end

function EnemyHealthService.GetRootPart(model: Model): BasePart?
	local rec = records[model]
	if rec and not rec.IsDead and rec.RootPart.Parent then
		return rec.RootPart
	end
	return nil
end

--[[
	Applies authoritative server damage to an enemy.
	Returns: (appliedDamage, remainingHealth, maxHealth, wasFatal)
]]
function EnemyHealthService.ApplyDamage(model: Model, amount: number, attacker: Player?): (number, number, number, boolean)
	if amount <= 0 or amount ~= amount then
		return 0, 0, 0, false
	end

	if not EnemyHealthService.IsAlive(model) then
		return 0, 0, 0, false
	end

	local rec = records[model]
	if not rec or rec.IsDead then
		return 0, 0, 0, false
	end

	local prevHealth = rec.Health
	local applied = math.min(prevHealth, amount)
	local remaining = math.max(0, prevHealth - applied)

	rec.Health = remaining
	model:SetAttribute("Health", remaining)

	if remaining <= 0 then
		triggerDeath(rec, attacker)
		return applied, 0, rec.MaxHealth, true
	end

	if rec.Humanoid.Parent then
		rec.Humanoid.Health = remaining
	end

	return applied, remaining, rec.MaxHealth, false
end

--[[
	Registers a callback invoked exactly once whenever an enemy dies.
	Reserved for VFX notifications and future XP/loot drop systems.
]]
function EnemyHealthService.RegisterDeathHandler(handler: DeathHandler)
	table.insert(deathHandlers, handler)
end

return EnemyHealthService

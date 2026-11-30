--!strict
--[[
	WeaponService.luau
	Server-authoritative weapon firing, projectile simulation, piercing hit detection,
	equipment on-hit effects (FireCore Burn, ThunderCoil Chain Lightning, FrostEmblem Slow,
	SplitterLens Multi-Shot, VoidPrism Pierce), and VFX dispatch.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local SharedFolder = ReplicatedStorage:WaitForChild("Shared")
local ArenaSharedFolder = SharedFolder:WaitForChild("Arena")
local ArenaConfig = require(ArenaSharedFolder:WaitForChild("ArenaConfig") :: ModuleScript)

local CombatSharedFolder = SharedFolder:WaitForChild("Combat")
local CombatConfig = require(CombatSharedFolder:WaitForChild("CombatConfig") :: ModuleScript)
local WeaponConfig = require(CombatSharedFolder:WaitForChild("WeaponConfig") :: ModuleScript)

local EquipmentSharedFolder = SharedFolder:WaitForChild("Equipment")
local EquipmentConfig = require(EquipmentSharedFolder:WaitForChild("EquipmentConfig") :: ModuleScript)

local CombatServerFolder = script.Parent :: Folder
local DamageService = require(CombatServerFolder:WaitForChild("DamageService") :: ModuleScript)
local EnemyHealthService = require(CombatServerFolder:WaitForChild("EnemyHealthService") :: ModuleScript)
local EnemyStatusService = require(CombatServerFolder:WaitForChild("EnemyStatusService") :: ModuleScript)
local TargetingService = require(CombatServerFolder:WaitForChild("TargetingService") :: ModuleScript)

local ServerFolder = (script.Parent :: Instance).Parent :: Folder
local ProgressionServerFolder = ServerFolder:WaitForChild("Progression") :: Folder
local PlayerStatsService = require(ProgressionServerFolder:WaitForChild("PlayerStatsService") :: ModuleScript)

type ActiveProjectile = {
	Id: number,
	Owner: Player,
	Weapon: WeaponConfig.WeaponDefinition,
	Speed: number,
	Position: Vector3,
	Direction: Vector3,
	TargetModel: Model?,
	RemainingHits: number,
	HitEnemies: { [Model]: boolean },
	Age: number,
	MaxLifetime: number,
}

local WeaponService = {}

local isInitialized = false
local nextProjectileId = 1
local activeProjectiles: { ActiveProjectile } = {}
local effectsRemote: RemoteEvent? = nil
local heartbeatConnection: RBXScriptConnection? = nil
local rng = Random.new()
local playerInCombatChecker: ((Player) -> boolean)? = nil

local function ensureEffectsRemote(): RemoteEvent
	if effectsRemote and effectsRemote.Parent then
		return effectsRemote
	end

	local folderName = CombatConfig.Remotes.FolderName
	local remoteFolder = ReplicatedStorage:FindFirstChild(folderName)
	if not remoteFolder or not remoteFolder:IsA("Folder") then
		local created = Instance.new("Folder")
		created.Name = folderName
		created.Parent = ReplicatedStorage
		remoteFolder = created
	end

	local eventName = CombatConfig.Remotes.CombatEffectsEventName
	local existing = remoteFolder:FindFirstChild(eventName)
	if existing and existing:IsA("RemoteEvent") then
		effectsRemote = existing
		return existing
	end

	local remote = Instance.new("RemoteEvent")
	remote.Name = eventName
	remote.Parent = remoteFolder

	-- Strictly Server -> Client VFX only
	remote.OnServerEvent:Connect(function(player: Player)
		warn(`[WeaponService] Ignored unauthorized client call to {eventName} from {player.Name}`)
	end)

	effectsRemote = remote
	return remote
end

local function broadcastEffect(payload: CombatConfig.CombatEffectPayload)
	ensureEffectsRemote():FireAllClients(payload)
end

-- Returns (squaredDistance, segmentParameterT) for ordered swept-segment pierce hit detection
local function pointToSegmentDistSqAndT(p: Vector3, a: Vector3, b: Vector3): (number, number)
	local ab = b - a
	local abLenSq = ab:Dot(ab)
	if abLenSq < 1e-6 then
		local d = p - a
		return d:Dot(d), 0
	end
	local t = math.clamp((p - a):Dot(ab) / abLenSq, 0, 1)
	local closest = a + ab * t
	local diff = p - closest
	return diff:Dot(diff), t
end

type SweptHitCandidate = {
	Enemy: Model,
	HitPos: Vector3,
	SegmentT: number,
	DistSq: number,
}

-- Collects ALL unhit alive enemies intersecting segment [prevPos, nextPos], ordered along flight path
local function findSweptHitsOrdered(
	prevPos: Vector3,
	nextPos: Vector3,
	weapon: WeaponConfig.WeaponDefinition,
	alreadyHit: { [Model]: boolean }
): { SweptHitCandidate }
	local baseEnemyRadius = ArenaConfig.EnemySpawns.DefaultEnemy.BodyRadius
	local hitRadius = baseEnemyRadius + weapon.ProjectileRadius + CombatConfig.Projectile.HitRadiusPadding
	local hitRadiusSq = hitRadius * hitRadius
	local aimOffset = Vector3.new(0, CombatConfig.Projectile.TargetAimHeightOffset, 0)

	local hits: { SweptHitCandidate } = {}

	for model, root in pairs(TargetingService.GetTrackedEnemies()) do
		-- VoidPrism guard: never hit the same enemy twice with the same projectile
		if alreadyHit[model] then
			continue
		end
		if not EnemyHealthService.IsAlive(model) or not root.Parent then
			continue
		end

		local enemyCenter = root.Position + aimOffset
		local distSq, segT = pointToSegmentDistSqAndT(enemyCenter, prevPos, nextPos)
		if distSq <= hitRadiusSq then
			table.insert(hits, {
				Enemy = model,
				HitPos = enemyCenter,
				SegmentT = segT,
				DistSq = distSq,
			})
		end
	end

	if #hits > 1 then
		table.sort(hits, function(a: SweptHitCandidate, b: SweptHitCandidate): boolean
			if math.abs(a.SegmentT - b.SegmentT) > 1e-4 then
				return a.SegmentT < b.SegmentT
			end
			return a.DistSq < b.DistSq
		end)
	end

	return hits
end

-- =============================================================================
-- Unified On-Hit Weapon + Equipment Special Effects (Burn, Frost Slow, Thunder Chain)
-- =============================================================================

local MAX_COMBINED_THUNDER_CHAINS = 6
local MAX_COMBINED_THUNDER_CHANCE = 0.95
local MAX_COMBINED_FROST_DURATION = 5.0

local function triggerThunderChain(
	owner: Player,
	primaryEnemy: Model,
	primaryHitPos: Vector3,
	baseAppliedDamage: number,
	chainChance: number,
	maxChains: number,
	chainRadius: number,
	damageRatio: number,
	sourceTag: string
)
	if maxChains <= 0 or chainChance <= 0 or chainRadius <= 0 or damageRatio <= 0 then
		return
	end
	if rng:NextNumber() >= chainChance then
		return
	end

	local chainVisited: { [Model]: boolean } = {
		[primaryEnemy] = true,
	}
	local chainPoints: { Vector3 } = { primaryHitPos }
	local chainRadiusSq = chainRadius * chainRadius
	local aimOffset = Vector3.new(0, CombatConfig.Projectile.TargetAimHeightOffset, 0)
	local chainDamage = math.max(1, math.floor(baseAppliedDamage * damageRatio + 0.5))

	local currentOrigin = primaryHitPos
	local tracked = TargetingService.GetTrackedEnemies()

	for _ = 1, maxChains do
		local nextEnemy: Model? = nil
		local nextPos: Vector3? = nil
		local bestDistSq = chainRadiusSq

		for model, root in pairs(tracked) do
			if chainVisited[model] then
				continue
			end
			if not EnemyHealthService.IsAlive(model) or not root.Parent then
				continue
			end
			local pos = root.Position + aimOffset
			local diff = pos - currentOrigin
			local dSq = diff:Dot(diff)
			if dSq <= bestDistSq then
				bestDistSq = dSq
				nextEnemy = model
				nextPos = pos
			end
		end

		if not nextEnemy or not nextPos then
			break
		end

		chainVisited[nextEnemy] = true
		table.insert(chainPoints, nextPos)
		currentOrigin = nextPos

		local dmgResult = DamageService.ApplyDirectEffectDamage(owner, nextEnemy, chainDamage, sourceTag, nextPos)
		if dmgResult then
			broadcastEffect({
				Type = "ProjectileHit",
				ProjectileId = -1,
				HitPosition = dmgResult.HitPosition,
				TargetModel = dmgResult.Target,
				Damage = dmgResult.AppliedDamage,
				RemainingHealth = dmgResult.RemainingHealth,
				MaxHealth = dmgResult.MaxHealth,
				WasFatal = dmgResult.WasFatal,
				IsCrit = false,
				DestroyProjectile = false,
			})
		end
	end

	if #chainPoints >= 2 then
		broadcastEffect({
			Type = "ChainLightning",
			Points = chainPoints,
			Damage = chainDamage,
		})
	end
end

local function applyOnHitWeaponAndEquipmentEffects(
	owner: Player,
	weapon: WeaponConfig.WeaponDefinition,
	hitEnemy: Model,
	hitPos: Vector3,
	appliedDamage: number,
	wasFatal: boolean
)
	if not owner.Parent then
		return
	end
	local effects = PlayerStatsService.GetEquipmentEffects(owner)
	local special = weapon.SpecialEffect

	-- 1. Unified Thunder Chain (ThunderBow innate + ThunderCoil equipment; single server-validated chain pass)
	local weaponHasThunder = (special.Kind == "ChainLightning")
		and ((special.ChainChance or 0) > 0)
		and ((special.MaxChains or 0) > 0)
	local equipHasThunder = effects.ThunderEnabled and effects.ThunderChance > 0 and effects.ThunderMaxChains > 0

	if weaponHasThunder or equipHasThunder then
		local effChance: number
		local effMaxChains: number
		local effRadius: number
		local effRatio: number
		local sourceTag: string

		if weaponHasThunder and equipHasThunder then
			local wChance = special.ChainChance or 0
			effChance = math.min(MAX_COMBINED_THUNDER_CHANCE, 1 - (1 - wChance) * (1 - effects.ThunderChance))
			effMaxChains = math.min(MAX_COMBINED_THUNDER_CHAINS, (special.MaxChains or 0) + effects.ThunderMaxChains)
			effRadius = math.max(special.ChainRadius or 0, effects.ThunderChainRadius)
			effRatio = math.max(special.ChainDamageRatio or 0, effects.ThunderDamageRatio)
			sourceTag = "ThunderBow_ThunderCoil"
		elseif weaponHasThunder then
			effChance = math.clamp(special.ChainChance or 0, 0, MAX_COMBINED_THUNDER_CHANCE)
			effMaxChains = math.min(MAX_COMBINED_THUNDER_CHAINS, special.MaxChains or 0)
			effRadius = special.ChainRadius or 15.0
			effRatio = special.ChainDamageRatio or 0.55
			sourceTag = "ThunderBow"
		else
			effChance = effects.ThunderChance
			effMaxChains = effects.ThunderMaxChains
			effRadius = effects.ThunderChainRadius
			effRatio = effects.ThunderDamageRatio
			sourceTag = "ThunderCoil"
		end

		triggerThunderChain(owner, hitEnemy, hitPos, appliedDamage, effChance, effMaxChains, effRadius, effRatio, sourceTag)
	end

	if wasFatal or not EnemyHealthService.IsAlive(hitEnemy) then
		return
	end

	-- 2. Unified Burn DoT (FlameWand innate + FireCore equipment; single ApplyBurn call prevents overwrite bugs)
	local weaponHasBurn = (special.Kind == "Burn") and ((special.BurnDamagePerTick or 0) > 0)
	local equipHasBurn = effects.BurnEnabled and effects.BurnDamagePerTick > 0

	if weaponHasBurn or equipHasBurn then
		local combinedDamage = (if weaponHasBurn then (special.BurnDamagePerTick or 0) else 0)
			+ (if equipHasBurn then effects.BurnDamagePerTick else 0)
		local combinedDuration = math.max(
			if weaponHasBurn then (special.BurnDuration or 0) else 0,
			if equipHasBurn then effects.BurnDuration else 0
		)
		local combinedInterval = if weaponHasBurn and equipHasBurn
			then math.min(special.BurnTickInterval or 1.0, effects.BurnTickInterval)
			elseif weaponHasBurn then (special.BurnTickInterval or 1.0)
			else effects.BurnTickInterval

		EnemyStatusService.ApplyBurn(hitEnemy, owner, combinedDamage, combinedDuration, combinedInterval)
	end

	-- 3. Unified Frost Slow (FrostOrb innate + FrostEmblem equipment; strictly capped slow & duration)
	local weaponHasFrost = (special.Kind == "FrostSlow") and ((special.SlowPercent or 0) > 0)
	local equipHasFrost = effects.FrostEnabled and effects.FrostSlowPercent > 0

	if weaponHasFrost or equipHasFrost then
		local maxSlowCap = 1 - EquipmentConfig.Shop.MinEnemySpeedMultiplier
		local rawSlow = (if weaponHasFrost then (special.SlowPercent or 0) else 0)
			+ (if equipHasFrost then effects.FrostSlowPercent else 0)
		local combinedSlow = math.clamp(rawSlow, 0, maxSlowCap)
		local combinedDuration = math.min(
			MAX_COMBINED_FROST_DURATION,
			math.max(
				if weaponHasFrost then (special.SlowDuration or 0) else 0,
				if equipHasFrost then effects.FrostDuration else 0
			)
		)

		EnemyStatusService.ApplySlow(hitEnemy, owner, combinedSlow, combinedDuration)
		broadcastEffect({
			Type = "StatusEffectTick",
			StatusType = "Frost",
			Position = hitPos,
			TargetModel = hitEnemy,
			Damage = nil,
			WasFatal = false,
		})
	end
end

-- =============================================================================
-- Authoritative Projectile Simulation Loop
-- =============================================================================

local function stepProjectiles(dt: number)
	if #activeProjectiles == 0 then
		return
	end

	local arenaHalf = ArenaConfig.Dimensions.ArenaHalfSize
	local homingRate = CombatConfig.Projectile.HomingTurnRate
	local aimOffset = Vector3.new(0, CombatConfig.Projectile.TargetAimHeightOffset, 0)
	local clampedDt = math.clamp(dt, 0, 0.1)

	local i = 1
	while i <= #activeProjectiles do
		local proj = activeProjectiles[i]

		-- Clean up projectiles immediately if owning player disconnected or left ActiveRun (Lobby/Settling isolation)
		if not proj.Owner.Parent or (playerInCombatChecker and not playerInCombatChecker(proj.Owner)) then
			table.clear(proj.HitEnemies)
			table.remove(activeProjectiles, i)
			continue
		end

		proj.Age += clampedDt

		if proj.TargetModel and (not proj.HitEnemies[proj.TargetModel]) and EnemyHealthService.IsAlive(proj.TargetModel) then
			local targetRoot = EnemyHealthService.GetRootPart(proj.TargetModel)
			if targetRoot then
				local toTarget = (targetRoot.Position + aimOffset) - proj.Position
				if toTarget.Magnitude > 0.05 then
					local desiredDir = toTarget.Unit
					local turnAlpha = 1 - math.exp(-homingRate * clampedDt)
					local blended = proj.Direction:Lerp(desiredDir, turnAlpha)
					if blended.Magnitude > 0.01 then
						proj.Direction = blended.Unit
					end
				end
			end
		end

		local prevPos = proj.Position
		local nextPos = prevPos + proj.Direction * (proj.Speed * clampedDt)
		proj.Position = nextPos

		-- Swept-segment multi-hit loop: handles piercing through multiple closely spaced enemies in one tick
		local hits = findSweptHitsOrdered(prevPos, nextPos, proj.Weapon, proj.HitEnemies)
		local destroyedOnHit = false

		for _, hit in ipairs(hits) do
			local hitEnemy = hit.Enemy
			local hitPos = hit.HitPos

			-- Re-verify liveness & non-duplicate in case an earlier Thunder chain in this step killed it
			if proj.HitEnemies[hitEnemy] or not EnemyHealthService.IsAlive(hitEnemy) then
				continue
			end

			proj.HitEnemies[hitEnemy] = true
			proj.RemainingHits -= 1
			local shouldDestroy = (not proj.Weapon.Piercing) and (proj.RemainingHits <= 0)

			-- After piercing primary target, continue flying straight through enemies behind
			if not shouldDestroy and proj.TargetModel == hitEnemy then
				proj.TargetModel = nil
			end

			local dmgResult = DamageService.ApplyDamage({
				Attacker = proj.Owner,
				Target = hitEnemy,
				BaseDamage = proj.Weapon.Damage,
				WeaponId = proj.Weapon.Id,
				HitPosition = hitPos,
			})

			if dmgResult then
				broadcastEffect({
					Type = "ProjectileHit",
					ProjectileId = proj.Id,
					HitPosition = dmgResult.HitPosition,
					TargetModel = dmgResult.Target,
					Damage = dmgResult.AppliedDamage,
					RemainingHealth = dmgResult.RemainingHealth,
					MaxHealth = dmgResult.MaxHealth,
					WasFatal = dmgResult.WasFatal,
					IsCrit = dmgResult.IsCrit,
					DestroyProjectile = shouldDestroy,
				})

				applyOnHitWeaponAndEquipmentEffects(
					proj.Owner,
					proj.Weapon,
					hitEnemy,
					dmgResult.HitPosition,
					dmgResult.AppliedDamage,
					dmgResult.WasFatal
				)

				if dmgResult.WasFatal then
					TargetingService.InvalidatePlayerTarget(proj.Owner)
				end
			end

			if shouldDestroy then
				destroyedOnHit = true
				break
			end
		end

		if destroyedOnHit then
			table.clear(proj.HitEnemies)
			table.remove(activeProjectiles, i)
			continue
		end

		if
			proj.Age >= proj.MaxLifetime
			or math.abs(nextPos.X) > arenaHalf
			or math.abs(nextPos.Z) > arenaHalf
		then
			table.clear(proj.HitEnemies)
			table.remove(activeProjectiles, i)
			continue
		end

		i += 1
	end
end

function WeaponService.Init()
	if isInitialized then
		return
	end
	isInitialized = true

	ensureEffectsRemote()

	-- Wire FireCore Burn DoT ticks cleanly through DamageService & CombatEffects VFX
	EnemyStatusService.SetBurnTickHandler(function(enemy: Model, sourcePlayer: Player, damage: number, hitPos: Vector3)
		if playerInCombatChecker and not playerInCombatChecker(sourcePlayer) then
			return
		end
		local res = DamageService.ApplyDirectEffectDamage(sourcePlayer, enemy, damage, "FireCore_Burn", hitPos)
		if res then
			broadcastEffect({
				Type = "StatusEffectTick",
				StatusType = "Burn",
				Position = res.HitPosition,
				TargetModel = res.Target,
				Damage = res.AppliedDamage,
				WasFatal = res.WasFatal,
			})
			if res.WasFatal then
				TargetingService.InvalidatePlayerTarget(sourcePlayer)
			end
		end
	end)

	Players.PlayerRemoving:Connect(function(departingPlayer: Player)
		local idx = 1
		while idx <= #activeProjectiles do
			if activeProjectiles[idx].Owner == departingPlayer then
				table.clear(activeProjectiles[idx].HitEnemies)
				table.remove(activeProjectiles, idx)
			else
				idx += 1
			end
		end
	end)

	heartbeatConnection = RunService.Heartbeat:Connect(stepProjectiles)
	print(`[WeaponService] Initialized (default weapon={WeaponConfig.DefaultWeaponId}, equipment effects wired)`)
end

function WeaponService.SetPlayerInCombatChecker(checker: ((Player) -> boolean)?)
	playerInCombatChecker = checker
end

function WeaponService.ClearProjectilesByPlayer(player: Player)
	local idx = 1
	while idx <= #activeProjectiles do
		if activeProjectiles[idx].Owner == player then
			table.clear(activeProjectiles[idx].HitEnemies)
			table.remove(activeProjectiles, idx)
		else
			idx += 1
		end
	end
end

function WeaponService.TryAutoAttack(player: Player, weaponId: string): boolean
	if playerInCombatChecker and not playerInCombatChecker(player) then
		return false
	end

	local weapon = WeaponConfig.GetWeapon(weaponId)
	if not weapon then
		return false
	end

	local character = player.Character
	if not character then
		return false
	end
	local humanoid = character:FindFirstChildOfClass("Humanoid")
	local playerRoot = character:FindFirstChild("HumanoidRootPart")
	if not humanoid or humanoid.Health <= 0 or not playerRoot or not playerRoot:IsA("BasePart") then
		return false
	end

	local finalRange = PlayerStatsService.GetFinalRange(player, weapon.Range)
	local finalSpeed = PlayerStatsService.GetFinalProjectileSpeed(player, weapon.ProjectileSpeed)
	local finalCount = PlayerStatsService.GetFinalProjectileCount(player, weapon.ProjectileCount)
	local finalPierce = PlayerStatsService.GetFinalPierceCount(player, 0)

	local target = TargetingService.GetPlayerTarget(player, {
		Range = finalRange,
		Priority = weapon.TargetPriority,
	})
	if not target then
		return false
	end

	local aimPos = target.RootPart.Position + Vector3.new(0, CombatConfig.Projectile.TargetAimHeightOffset, 0)
	local baseOrigin = playerRoot.Position + Vector3.new(0, CombatConfig.Projectile.MuzzleHeightOffset, 0)
	local rawAim = aimPos - baseOrigin
	local flatAim = Vector3.new(rawAim.X, 0, rawAim.Z)
	local baseDir = if rawAim.Magnitude > 0.05 then rawAim.Unit else Vector3.new(0, 0, -1)
	local flatForward = if flatAim.Magnitude > 0.05 then flatAim.Unit else Vector3.new(0, 0, -1)
	local muzzleOrigin = baseOrigin + flatForward * CombatConfig.Projectile.MuzzleForwardOffset

	-- Use clean fan spread whenever SplitterLens increases projectile count > 1
	local spreadDeg = if weapon.SpreadAngleDeg > 0
		then weapon.SpreadAngleDeg
		else (if finalCount > 1 then EquipmentConfig.Shop.MultiProjectileSpreadDeg else 0)
	local spreadRad = math.rad(spreadDeg)

	for idx = 1, finalCount do
		local yawOffset = 0.0
		if finalCount > 1 and spreadRad > 0 then
			local alpha = (idx - 1) / (finalCount - 1) - 0.5
			yawOffset = alpha * spreadRad * (finalCount - 1)
		end

		local dir = if yawOffset ~= 0
			then (CFrame.Angles(0, yawOffset, 0):VectorToWorldSpace(baseDir)).Unit
			else baseDir

		local projId = nextProjectileId
		nextProjectileId += 1

		-- Only center/primary shot homes directly onto target; fan shots fly smoothly along spread angle
		local assignedTarget: Model? = if finalCount == 1 or math.abs(yawOffset) < 0.05 then target.Model else nil
		local visualTargetPos = if assignedTarget then aimPos else (muzzleOrigin + dir * finalRange)

		local proj: ActiveProjectile = {
			Id = projId,
			Owner = player,
			Weapon = weapon,
			Speed = finalSpeed,
			Position = muzzleOrigin,
			Direction = dir,
			TargetModel = assignedTarget,
			RemainingHits = 1 + finalPierce,
			HitEnemies = {},
			Age = 0,
			MaxLifetime = CombatConfig.Projectile.MaxLifetime,
		}
		table.insert(activeProjectiles, proj)

		broadcastEffect({
			Type = "ProjectileFired",
			ProjectileId = projId,
			WeaponId = weapon.Id,
			Origin = muzzleOrigin,
			TargetPosition = visualTargetPos,
			TargetModel = assignedTarget,
			Speed = finalSpeed,
			MaxLifetime = proj.MaxLifetime,
		})
	end

	return true
end

function WeaponService.BroadcastEnemyDeath(deathInfo: EnemyHealthService.EnemyDeathInfo)
	broadcastEffect({
		Type = "EnemyDeath",
		EnemyModel = deathInfo.EnemyModel,
		Position = deathInfo.Position,
		ExpDropValue = deathInfo.ExpDropValue,
	})
end

function WeaponService.GetActiveProjectileCount(): number
	return #activeProjectiles
end

return WeaponService

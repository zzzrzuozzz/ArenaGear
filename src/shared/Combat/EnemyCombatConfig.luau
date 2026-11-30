--!strict
--[[
	EnemyCombatConfig.luau
	Centralized server & client configuration for enemy melee combat (ArenaGear).
	All attack range, damage, interval, windup, and feedback timings live here.
]]

local EnemyCombatConfig = {
	Melee = table.freeze({
		AttackRange = 5.0, -- Studs (trigger & strike validation distance)
		AttackDamage = 8, -- HP per melee hit
		AttackInterval = 1.5, -- Seconds cooldown between attacks
		AttackWindup = 0.3, -- Seconds windup telegraph before damage resolves
		MaxVerticalDiff = 6.0, -- Max Y height difference to prevent vertical exploits
		UpdateHz = 20, -- Lightweight server state-machine tick rate
		RequireLineOfSight = true, -- Raycast wall check prevents hitting through walls
		LineOfSightHeightOffset = 1.5,
	}),

	Visuals = table.freeze({
		WindupScaleMultiplier = 1.15,
		WindupColor = Color3.fromRGB(255, 198, 72),
		StrikeRingColor = Color3.fromRGB(255, 92, 92),
		StrikeDuration = 0.16,
		PlayerHitFlashColor = Color3.fromRGB(235, 52, 64),
		PlayerHitFlashDuration = 0.24,
		PlayerHitFlashMaxTransparency = 0.68, -- Subtle red screen edge feedback
	}),
}

return table.freeze(EnemyCombatConfig)

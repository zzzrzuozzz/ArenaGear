--!strict
--[[
	CombatConfig.luau
	Centralized combat, targeting, enemy health, and visual-effect configuration
	shared between authoritative server combat services and client VFX controller.
]]

export type CombatEffectEventType = "ProjectileFired" | "ProjectileHit" | "EnemyDeath" | "ChainLightning" | "StatusEffectTick"

export type ProjectileFiredPayload = {
	Type: "ProjectileFired",
	ProjectileId: number,
	WeaponId: string,
	Origin: Vector3,
	TargetPosition: Vector3,
	TargetModel: Model?,
	Speed: number,
	MaxLifetime: number,
}

export type ProjectileHitPayload = {
	Type: "ProjectileHit",
	ProjectileId: number,
	HitPosition: Vector3,
	TargetModel: Model?,
	Damage: number,
	RemainingHealth: number,
	MaxHealth: number,
	WasFatal: boolean,
	IsCrit: boolean?,
	DestroyProjectile: boolean?,
}

export type EnemyDeathPayload = {
	Type: "EnemyDeath",
	EnemyModel: Model?,
	Position: Vector3,
	ExpDropValue: number,
}

export type ChainLightningPayload = {
	Type: "ChainLightning",
	Points: { Vector3 },
	Damage: number,
}

export type StatusEffectTickPayload = {
	Type: "StatusEffectTick",
	StatusType: "Burn" | "Frost",
	Position: Vector3,
	TargetModel: Model?,
	Damage: number?,
	WasFatal: boolean?,
}

export type CombatEffectPayload =
	ProjectileFiredPayload
	| ProjectileHitPayload
	| EnemyDeathPayload
	| ChainLightningPayload
	| StatusEffectTickPayload

local CombatConfig = {
	Remotes = table.freeze({
		FolderName = "Remotes",
		CombatEffectsEventName = "CombatEffects", -- Strictly Server -> Client VFX only
	}),

	Tags = table.freeze({
		Enemy = "Enemy",
	}),

	EnemyDefaults = table.freeze({
		MaxHealth = 30,
		Health = 30,
		BaseExpDrop = 5, -- Reserved for future XP gem drop system
		FallbackBodyRadius = 2.0,
	}),

	Targeting = table.freeze({
		DefaultRange = 45.0, -- studs
		ScanInterval = 0.12, -- Throttled target refresh (~8.3 Hz, avoids per-frame full scans)
		MaxVerticalDiff = 18.0,
		IdleRecheckDelay = 0.10, -- Wait before retrying auto-attack when no enemy is in range
	}),

	Projectile = table.freeze({
		HitRadiusPadding = 1.4, -- Generous top-down hit feel matching low-poly orb visual
		MaxLifetime = 2.2, -- Safety lifetime cap in seconds
		MuzzleHeightOffset = 1.6,
		MuzzleForwardOffset = 1.4,
		TargetAimHeightOffset = 1.1,
		HomingTurnRate = 10.0, -- Gentle steering toward living target for crisp top-down hits
	}),

	-- Cartoon low-poly blue energy orb palette matching ArenaGear visual reference
	Effects = table.freeze({
		OrbCoreColor = Color3.fromRGB(82, 244, 255),
		OrbAuraColor = Color3.fromRGB(24, 152, 255),
		OrbCoreSize = 1.35,
		OrbAuraSize = 1.95,
		MuzzleFlashDuration = 0.14,
		HitFlashColor = Color3.fromRGB(160, 248, 255),
		HitFlashDuration = 0.18,
		EnemyHitTintColor = Color3.fromRGB(255, 255, 255),
		EnemyHitTintDuration = 0.10,
		DamageNumberNormalColor = Color3.fromRGB(255, 255, 255),
		DamageNumberCritColor = Color3.fromRGB(255, 196, 48),
		DamageNumberFatalColor = Color3.fromRGB(255, 232, 92),
		DamageNumberDuration = 0.65,
		DamageNumberRise = 3.2,
		DeathBurstColor = Color3.fromRGB(90, 235, 255),
		DeathShrinkDuration = 0.28,
		-- Sound hook placeholders: fill with valid rbxassetid:// IDs or call CombatEffectsController.SetSounds()
		Sounds = table.freeze({
			FireSoundId = "",
			HitSoundId = "",
			DeathSoundId = "",
			Volume = 0.45,
		}),
	}),
}

return table.freeze(CombatConfig)

--!strict
--[[
	WeaponConfig.luau
	Declarative combat-only weapon definitions for ArenaGear (Stages 3 & 7.4).

	Design Separation:
	- WeaponConfig strictly holds COMBAT attributes & innate SpecialEffect parameters.
	- Permanent unlock prices and meta display metadata live separately in WeaponUnlockConfig.
	- EnergyProjectile retains its EXACT Stage 3 baseline parameters for full regression safety.
]]

export type TargetPriority = "Nearest" | "LowestHealth" | "HighestHealth"
export type WeaponAttackType = "EnergyProjectile" | "FlameProjectile" | "ThunderArrow" | "FrostOrb"

export type WeaponSpecialEffect = {
	Kind: "None" | "Burn" | "ChainLightning" | "FrostSlow",
	-- Burn parameters (FlameWand)
	BurnDamagePerTick: number?,
	BurnDuration: number?,
	BurnTickInterval: number?,
	-- ChainLightning parameters (ThunderBow)
	ChainChance: number?,
	MaxChains: number?,
	ChainRadius: number?,
	ChainDamageRatio: number?,
	-- FrostSlow parameters (FrostOrb)
	SlowPercent: number?,
	SlowDuration: number?,
}

export type WeaponDefinition = {
	Id: string,
	DisplayName: string,
	AttackType: WeaponAttackType,
	Damage: number,
	AttackInterval: number, -- Seconds between attacks
	Range: number, -- Auto-targeting & engagement range in studs
	ProjectileSpeed: number, -- Studs per second
	ProjectileCount: number, -- Projectiles fired per volley
	ProjectileRadius: number, -- Authoritative hit radius contribution
	SpreadAngleDeg: number, -- Fan angle when ProjectileCount > 1
	TargetPriority: TargetPriority,
	Piercing: boolean,
	OrbCoreColor: Color3,
	OrbAuraColor: Color3,
	WeaponTags: { string },
	SpecialEffect: WeaponSpecialEffect,
}

local WEAPONS: { [string]: WeaponDefinition } = {
	-- Baseline default weapon: EXACT Stage 3 parameters preserved untouched
	EnergyProjectile = table.freeze({
		Id = "EnergyProjectile",
		DisplayName = "Energy Projectile",
		AttackType = "EnergyProjectile" :: WeaponAttackType,
		Damage = 10,
		AttackInterval = 0.8,
		Range = 45.0,
		ProjectileSpeed = 65.0,
		ProjectileCount = 1,
		ProjectileRadius = 0.85,
		SpreadAngleDeg = 0.0,
		TargetPriority = "Nearest" :: TargetPriority,
		Piercing = false,
		OrbCoreColor = Color3.fromRGB(82, 244, 255),
		OrbAuraColor = Color3.fromRGB(24, 152, 255),
		WeaponTags = table.freeze({ "Energy", "Balanced" }),
		SpecialEffect = table.freeze({
			Kind = "None",
		}),
	}),

	-- FlameWand: ember projectile with innate Burn DoT (merges cleanly with FireCore equipment)
	FlameWand = table.freeze({
		Id = "FlameWand",
		DisplayName = "Flame Wand",
		AttackType = "FlameProjectile" :: WeaponAttackType,
		Damage = 8,
		AttackInterval = 0.85,
		Range = 44.0,
		ProjectileSpeed = 58.0,
		ProjectileCount = 1,
		ProjectileRadius = 0.90,
		SpreadAngleDeg = 0.0,
		TargetPriority = "Nearest" :: TargetPriority,
		Piercing = false,
		OrbCoreColor = Color3.fromRGB(255, 168, 56),
		OrbAuraColor = Color3.fromRGB(245, 76, 36),
		WeaponTags = table.freeze({ "Flame", "Magic" }),
		SpecialEffect = table.freeze({
			Kind = "Burn",
			BurnDamagePerTick = 3,
			BurnDuration = 3.0,
			BurnTickInterval = 1.0,
		}),
	}),

	-- ThunderBow: fast long-range electric arrow with innate Chain Lightning (merges cleanly with ThunderCoil)
	ThunderBow = table.freeze({
		Id = "ThunderBow",
		DisplayName = "Thunder Bow",
		AttackType = "ThunderArrow" :: WeaponAttackType,
		Damage = 8,
		AttackInterval = 0.72,
		Range = 50.0,
		ProjectileSpeed = 82.0,
		ProjectileCount = 1,
		ProjectileRadius = 0.78,
		SpreadAngleDeg = 0.0,
		TargetPriority = "Nearest" :: TargetPriority,
		Piercing = false,
		OrbCoreColor = Color3.fromRGB(164, 232, 255),
		OrbAuraColor = Color3.fromRGB(48, 138, 255),
		WeaponTags = table.freeze({ "Thunder", "Ranged" }),
		SpecialEffect = table.freeze({
			Kind = "ChainLightning",
			ChainChance = 0.45,
			MaxChains = 2,
			ChainRadius = 15.0,
			ChainDamageRatio = 0.55,
		}),
	}),

	-- FrostOrb: heavy frost sphere with innate Slow control (capped & merges cleanly with FrostEmblem)
	FrostOrb = table.freeze({
		Id = "FrostOrb",
		DisplayName = "Frost Orb",
		AttackType = "FrostOrb" :: WeaponAttackType,
		Damage = 9,
		AttackInterval = 0.90,
		Range = 43.0,
		ProjectileSpeed = 52.0,
		ProjectileCount = 1,
		ProjectileRadius = 1.05,
		SpreadAngleDeg = 0.0,
		TargetPriority = "Nearest" :: TargetPriority,
		Piercing = false,
		OrbCoreColor = Color3.fromRGB(214, 248, 255),
		OrbAuraColor = Color3.fromRGB(92, 198, 255),
		WeaponTags = table.freeze({ "Frost", "Control" }),
		SpecialEffect = table.freeze({
			Kind = "FrostSlow",
			SlowPercent = 0.28,
			SlowDuration = 2.5,
		}),
	}),
}

local WeaponConfig = {
	DefaultWeaponId = "EnergyProjectile",
	Weapons = table.freeze(WEAPONS),
}

function WeaponConfig.GetWeapon(weaponId: string): WeaponDefinition?
	if typeof(weaponId) ~= "string" then
		return nil
	end
	return WEAPONS[weaponId]
end

return table.freeze(WeaponConfig)

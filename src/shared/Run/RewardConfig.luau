--!strict
--[[
	RewardConfig.luau
	Centralized, configurable Stage 7.2 permanent Gems reward formula parameters.

	Balance & Safety Guarantees:
	- Every component produces a non-negative integer via math.floor.
	- Survival rewards are capped at 600s (20 Gems) to prevent AFK farming.
	- Wave progress rewards count each reached wave strictly once (monotonic 1..10 lookup).
	- Victory base & bonus require BOTH server Result == "Victory" AND BossKillCount > 0.
	- Defeat per-run cap (90 Gems) is strictly lower than minimum Victory reward (104 Gems).
]]

local WAVE_PROGRESS_GEMS: { number } = {
	1,  -- Wave 1
	2,  -- Wave 2
	3,  -- Wave 3
	5,  -- Wave 4
	7,  -- Wave 5
	10, -- Wave 6
	13, -- Wave 7
	17, -- Wave 8
	22, -- Wave 9
	28, -- Wave 10
}

local RewardConfig = {
	-- 1. Base participation rewards
	Base = table.freeze({
		DefeatGems = 5,
		VictoryGems = 15,
	}),

	-- 2. Kill rewards (server-attributed only; never client-reported)
	Kills = table.freeze({
		NormalGemsPerKill = 0.25, -- 4 normal kills = 1 Gem (math.floor)
		MaxNormalKillGems = 35,
		EliteGemsPerKill = 4,
		MaxEliteKillGems = 24,
		BossGemsPerKill = 25,
		MaxBossKillGems = 25,
	}),

	-- 3. Wave progress rewards (highest reached wave, counted once per wave)
	WaveProgressGems = table.freeze(WAVE_PROGRESS_GEMS),

	-- 4. Survival time rewards (capped against AFK farming)
	Survival = table.freeze({
		SecondsPerGem = 30,
		GemsPerInterval = 1,
		MaxSurvivalGems = 20, -- Reached at 600s (10 minutes)
	}),

	-- 5. Victory bonus (strictly requires server Victory + BossKillCount > 0)
	Victory = table.freeze({
		BossDefeatBonusGems = 30,
	}),

	-- 6. Hard per-run Gems caps
	Caps = table.freeze({
		MaxDefeatGemsPerRun = 90,
		MaxVictoryGemsPerRun = 180,
	}),
}

function RewardConfig.GetWaveProgressGems(highestWave: number): number
	if typeof(highestWave) ~= "number" or highestWave ~= highestWave then
		return 0
	end
	local w = math.floor(highestWave)
	if w <= 0 then
		return 0
	end
	local clamped = math.min(w, #WAVE_PROGRESS_GEMS)
	return WAVE_PROGRESS_GEMS[clamped] or 0
end

return table.freeze(RewardConfig)

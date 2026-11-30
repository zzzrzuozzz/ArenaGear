--!strict
--[[
	Bootstrap.server.luau
	Server entry point for ArenaGear (Stages 1–6).
	Coordinates arena, spawning, enemy locomotion, progression, run-scoped equipment shop,
	combat, enemy melee attacks, and the Stage 6 Run lifecycle & Wave combat system.
]]

local ServerFolder = script.Parent :: Folder
local ArenaFolder = ServerFolder:WaitForChild("Arena") :: Folder
local LobbyFolder = ServerFolder:WaitForChild("Lobby") :: Folder
local CombatFolder = ServerFolder:WaitForChild("Combat") :: Folder
local ProgressionFolder = ServerFolder:WaitForChild("Progression") :: Folder
local EquipmentFolder = ServerFolder:WaitForChild("Equipment") :: Folder
local RunFolder = ServerFolder:WaitForChild("Run") :: Folder
local ProfileFolder = ServerFolder:WaitForChild("Profile") :: Folder
local CodexFolder = ServerFolder:WaitForChild("Codex") :: Folder
local AchievementFolder = ServerFolder:WaitForChild("Achievement") :: Folder
local CharacterFolder = ServerFolder:WaitForChild("Character") :: Folder
local WeaponFolder = ServerFolder:WaitForChild("Weapon") :: Folder

local ArenaService = require(ArenaFolder:WaitForChild("ArenaService") :: ModuleScript)
local LobbyService = require(LobbyFolder:WaitForChild("LobbyService") :: ModuleScript)
local PlayerSpawnService = require(ArenaFolder:WaitForChild("PlayerSpawnService") :: ModuleScript)
local EnemyMovementService = require(ArenaFolder:WaitForChild("EnemyMovementService") :: ModuleScript)
local EnemySpawnService = require(ArenaFolder:WaitForChild("EnemySpawnService") :: ModuleScript)

local PlayerStatsService = require(ProgressionFolder:WaitForChild("PlayerStatsService") :: ModuleScript)
local PlayerProgressionService = require(ProgressionFolder:WaitForChild("PlayerProgressionService") :: ModuleScript)
local UpgradeService = require(ProgressionFolder:WaitForChild("UpgradeService") :: ModuleScript)
local ExperienceDropService = require(ProgressionFolder:WaitForChild("ExperienceDropService") :: ModuleScript)

local EquipmentService = require(EquipmentFolder:WaitForChild("EquipmentService") :: ModuleScript)
local EquipmentShopService = require(EquipmentFolder:WaitForChild("EquipmentShopService") :: ModuleScript)

local CombatService = require(CombatFolder:WaitForChild("CombatService") :: ModuleScript)
local EnemyAttackService = require(CombatFolder:WaitForChild("EnemyAttackService") :: ModuleScript)

local ProfileService = require(ProfileFolder:WaitForChild("ProfileService") :: ModuleScript)
local CodexService = require(CodexFolder:WaitForChild("CodexService") :: ModuleScript)
local AchievementService = require(AchievementFolder:WaitForChild("AchievementService") :: ModuleScript)
local CharacterService = require(CharacterFolder:WaitForChild("CharacterService") :: ModuleScript)
local WeaponUnlockService = require(WeaponFolder:WaitForChild("WeaponUnlockService") :: ModuleScript)
local RunService = require(RunFolder:WaitForChild("RunService") :: ModuleScript)

-- 1. Preserve/audit existing arena map, collisions, and invisible player containment barriers
ArenaService.Init()

-- 1b. Build isolated 100x100 Stage 7.6 Lobby Plaza (never modifies workspace.Arena)
LobbyService.Init()

-- 2. Bind unified central player spawn & respawn recovery
PlayerSpawnService.Init()

-- 3. Start adaptive server-authoritative enemy tracking & separation loop
EnemyMovementService.Init()

-- 4. Initialize isolated player stats, XP/level progression, and 3-choice upgrade validation
PlayerStatsService.Init()
PlayerProgressionService.Init()
UpgradeService.Init()

-- 5. Initialize run-scoped 6-slot equipment inventory, synergies, and 4-item shop
EquipmentService.Init()
EquipmentShopService.Init()

-- 6. Initialize authoritative auto-combat (health, status effects, targeting, weapon, damage)
CombatService.Init()

-- 7. Initialize authoritative enemy melee attacks (reuses EnemyHealthService, EnemyMovementService & DamageService)
EnemyAttackService.Init()

-- 8. Hook XP/coin drops onto EnemyHealthService deaths
ExperienceDropService.Init()

-- 9. Initialize enemy spawn ring (auto-respawn disabled; WaveService now drives all spawning)
EnemySpawnService.Init()
EnemySpawnService.SetAutoRespawn(false)

-- 10. Initialize Stage 7 Permanent Profile DataStore system (session lock, auto-save, atomic Gems/Character/Weapon/Achievement transactions)
ProfileService.Init()

-- 11. Initialize Stage 7.5 Event-driven Permanent Codex & Achievement services
CodexService.Init()
AchievementService.Init()

-- 12. Initialize Stage 7.3 Character unlock, selection & Run stat application service
CharacterService.Init()

-- 13. Initialize Stage 7.4 Weapon unlock, selection & Run starting weapon service
WeaponUnlockService.Init()

-- 14. Initialize Stage 6 Run lifecycle, 10-wave spawner, Elite/Boss schedule & Settlement system
RunService.Init()

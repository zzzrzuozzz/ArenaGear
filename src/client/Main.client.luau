--!strict
--[[
	Main.client.luau
	Client entry point for ArenaGear.
	Initializes client-only presentation controllers (camera, combat VFX, XP orbs, progression UI, shop UI).
]]

local ClientFolder = script.Parent :: Folder
local CameraFolder = ClientFolder:WaitForChild("Camera") :: Folder
local CombatFolder = ClientFolder:WaitForChild("Combat") :: Folder
local ProgressionFolder = ClientFolder:WaitForChild("Progression") :: Folder
local EquipmentFolder = ClientFolder:WaitForChild("Equipment") :: Folder
local RunFolder = ClientFolder:WaitForChild("Run") :: Folder
local CharacterFolder = ClientFolder:WaitForChild("Character") :: Folder
local WeaponFolder = ClientFolder:WaitForChild("Weapon") :: Folder
local AchievementFolder = ClientFolder:WaitForChild("Achievement") :: Folder
local LobbyFolder = ClientFolder:WaitForChild("Lobby") :: Folder
local DebugFolder = ClientFolder:WaitForChild("Debug") :: Folder

local CameraController = require(CameraFolder:WaitForChild("CameraController") :: ModuleScript)
local CombatEffectsController = require(CombatFolder:WaitForChild("CombatEffectsController") :: ModuleScript)
local EnemyAttackEffectsController = require(CombatFolder:WaitForChild("EnemyAttackEffectsController") :: ModuleScript)
local ExperienceEffectsController = require(ProgressionFolder:WaitForChild("ExperienceEffectsController") :: ModuleScript)
local ProgressionUIController = require(ProgressionFolder:WaitForChild("ProgressionUIController") :: ModuleScript)
local ShopUIController = require(EquipmentFolder:WaitForChild("ShopUIController") :: ModuleScript)
local RunHUDController = require(RunFolder:WaitForChild("RunHUDController") :: ModuleScript)
local CharacterSelectionUIController = require(CharacterFolder:WaitForChild("CharacterSelectionUIController") :: ModuleScript)
local WeaponSelectionUIController = require(WeaponFolder:WaitForChild("WeaponSelectionUIController") :: ModuleScript)
local AchievementCodexUIController = require(AchievementFolder:WaitForChild("AchievementCodexUIController") :: ModuleScript)
local LobbyUIController = require(LobbyFolder:WaitForChild("LobbyUIController") :: ModuleScript)
local HealthDebugUIController = require(DebugFolder:WaitForChild("HealthDebugUIController") :: ModuleScript)

CameraController.Init()
CombatEffectsController.Init()
EnemyAttackEffectsController.Init()
ExperienceEffectsController.Init()
ProgressionUIController.Init()
ShopUIController.Init()
RunHUDController.Init()
CharacterSelectionUIController.Init()
WeaponSelectionUIController.Init()
AchievementCodexUIController.Init()
LobbyUIController.Init()
HealthDebugUIController.Init()

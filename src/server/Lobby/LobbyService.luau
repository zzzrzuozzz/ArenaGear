--!strict
--[[
	LobbyService.luau
	Server-authoritative Lobby scene manager and portal interaction dispatcher (Stage 7.6).

	Responsibilities:
	- Builds and preserves the isolated 100x100 Lobby Plaza without touching workspace.Arena.
	- Computes Lobby spawn CFrame facing the central magic portal.
	- Teleports players safely into the Lobby plaza (zero velocity, ArenaPlayer collision group).
	- Routes central magic portal ProximityPrompt triggers cleanly to RunService.StartRunFromLobby.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local SharedFolder = ReplicatedStorage:WaitForChild("Shared")
local ArenaSharedFolder = SharedFolder:WaitForChild("Arena")
local ArenaConfig = require(ArenaSharedFolder:WaitForChild("ArenaConfig") :: ModuleScript)
local LobbySharedFolder = SharedFolder:WaitForChild("Lobby")
local LobbyConfig = require(LobbySharedFolder:WaitForChild("LobbyConfig") :: ModuleScript)

local LobbyServerFolder = script.Parent :: Folder
local LobbyBuilder = require(LobbyServerFolder:WaitForChild("LobbyBuilder") :: ModuleScript)

local ServerFolder = LobbyServerFolder.Parent :: Folder
local ProgressionFolder = ServerFolder:WaitForChild("Progression") :: Folder
local PlayerProgressionService = require(ProgressionFolder:WaitForChild("PlayerProgressionService") :: ModuleScript)

local LobbyService = {}

local isInitialized = false
local lobbyRefs: LobbyBuilder.LobbyBuildRefs? = nil
local lobbySpawnCFrame: CFrame = CFrame.lookAt(LobbyConfig.Spawn.Position, LobbyConfig.Spawn.LookTarget)
local portalHandlers: { (player: Player) -> () } = {}
local lastPromptTimeByPlayer: { [Player]: number } = {}
local playerInLobbyChecker: ((Player) -> boolean)? = nil

local PROMPT_DEBOUNCE_SECONDS = 0.6

local function canTriggerLobbyPrompt(player: Player): boolean
	if not player.Parent then
		return false
	end
	if playerInLobbyChecker and not playerInLobbyChecker(player) then
		return false
	end
	local now = os.clock()
	local prev = lastPromptTimeByPlayer[player] or 0
	if (now - prev) < PROMPT_DEBOUNCE_SECONDS then
		return false
	end
	lastPromptTimeByPlayer[player] = now
	return true
end

local function applyPlayerCollisionGroup(character: Model)
	local playerGroup = ArenaConfig.CollisionGroups.Player
	for _, desc in ipairs(character:GetDescendants()) do
		if desc:IsA("BasePart") then
			desc.CollisionGroup = playerGroup
		end
	end
end

function LobbyService.Init()
	if isInitialized then
		return
	end
	isInitialized = true

	local refs = LobbyBuilder.EnsureLobby()
	lobbyRefs = refs
	lobbySpawnCFrame = CFrame.lookAt(LobbyConfig.Spawn.Position, LobbyConfig.Spawn.LookTarget)

	refs.PortalPrompt.Triggered:Connect(function(player: Player)
		if not canTriggerLobbyPrompt(player) then
			return
		end
		for _, handler in ipairs(portalHandlers) do
			task.spawn(handler, player)
		end
	end)

	-- Zone showcase prompts smoothly open the matching client modal over ProgressionEvents
	refs.CharacterPrompt.Triggered:Connect(function(player: Player)
		if not canTriggerLobbyPrompt(player) then
			return
		end
		PlayerProgressionService.SendToPlayer(player, {
			Type = "OpenLobbyModal",
			Modal = "Character",
		})
	end)

	refs.WeaponPrompt.Triggered:Connect(function(player: Player)
		if not canTriggerLobbyPrompt(player) then
			return
		end
		PlayerProgressionService.SendToPlayer(player, {
			Type = "OpenLobbyModal",
			Modal = "Weapon",
		})
	end)

	refs.AchievementPrompt.Triggered:Connect(function(player: Player)
		if not canTriggerLobbyPrompt(player) then
			return
		end
		PlayerProgressionService.SendToPlayer(player, {
			Type = "OpenLobbyModal",
			Modal = "Codex",
			Tab = "Achievements",
		})
	end)

	Players.PlayerRemoving:Connect(function(player: Player)
		lastPromptTimeByPlayer[player] = nil
	end)

	print(`[LobbyService] Initialized 100x100 Lobby Plaza at {tostring(LobbyConfig.Center)} (Arena untouched)`)
end

function LobbyService.SetPlayerInLobbyChecker(checker: ((Player) -> boolean)?)
	playerInLobbyChecker = checker
end

function LobbyService.GetLobbySpawnCFrame(): CFrame
	return lobbySpawnCFrame
end

function LobbyService.RegisterPortalTriggeredHandler(handler: (player: Player) -> ())
	table.insert(portalHandlers, handler)
end

function LobbyService.PlacePlayerInLobby(player: Player)
	if not player.Parent then
		return
	end
	local character = player.Character
	if not character or not character.Parent then
		return
	end
	local root = character:FindFirstChild("HumanoidRootPart")
	if not root or not root:IsA("BasePart") then
		return
	end

	applyPlayerCollisionGroup(character)
	root.AssemblyLinearVelocity = Vector3.zero
	root.AssemblyAngularVelocity = Vector3.zero
	character:PivotTo(lobbySpawnCFrame)
end

return LobbyService

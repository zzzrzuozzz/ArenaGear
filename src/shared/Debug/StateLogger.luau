--!strict
--[[
	StateLogger.luau
	Lightweight structured server state-transition & error-recovery logger for ArenaGear (Stage 7.7 A8).

	Safety Guarantees:
	- Zero RemoteEvents, zero Heartbeat usage, zero secret/LockToken logging.
	- Controlled by DebugConfig.EnableStateLogs (errors/warnings always emit concisely for incident triage).
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local SharedFolder = ReplicatedStorage:WaitForChild("Shared")
local DebugSharedFolder = SharedFolder:WaitForChild("Debug")
local DebugConfig = require(DebugSharedFolder:WaitForChild("DebugConfig") :: ModuleScript)

export type StateLogEntry = {
	PlayerUserId: number?,
	RunId: number?,
	RunGuid: string?,
	OldState: string?,
	NewState: string?,
	Operation: string,
	Result: "OK" | "Rejected" | "Failed" | "Recovered",
	ErrorCode: string?,
}

local StateLogger = {}

local function formatEntry(entry: StateLogEntry): string
	local uid = if entry.PlayerUserId ~= nil then tostring(entry.PlayerUserId) else "-"
	local rid = if entry.RunId ~= nil then tostring(entry.RunId) else "-"
	local guid = if entry.RunGuid and #entry.RunGuid > 0 then entry.RunGuid else "-"
	local oldSt = entry.OldState or "-"
	local newSt = entry.NewState or "-"
	local code = entry.ErrorCode or "NONE"
	return `[ArenaGear][State] UserId={uid} RunId={rid} RunGuid={guid} OldState={oldSt} NewState={newSt} Op={entry.Operation} Result={entry.Result} ErrorCode={code}`
end

function StateLogger.Log(entry: StateLogEntry)
	if entry.Result == "Failed" or entry.Result == "Recovered" then
		warn(formatEntry(entry))
		return
	end

	if not DebugConfig.EnableStateLogs then
		return
	end

	if entry.Result == "Rejected" then
		warn(formatEntry(entry))
	else
		print(formatEntry(entry))
	end
end

return StateLogger

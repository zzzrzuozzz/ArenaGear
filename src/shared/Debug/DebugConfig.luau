--!strict
--[[
	DebugConfig.luau
	Central toggle switches for temporary ArenaGear Studio testing utilities.
	Flip ShowHealthDebugHUD to false to completely disable the temporary health bar.
]]

local DebugConfig = {
	-- Master switch for temporary Stage 5 character health debug bar
	ShowHealthDebugHUD = true,

	-- Master switch for structured state-transition & error-recovery logs (Stage 7.7 A8; set false in production to silence info logs)
	EnableStateLogs = true,

	HealthDebugUI = table.freeze({
		DisplayOrder = 5, -- Always beneath ShopUI (10) and ProgressionUI (20)
		PCSize = UDim2.new(0, 224, 0, 40),
		PCPosition = UDim2.new(0, 16, 1, -16), -- Bottom-left corner on PC
		MobileSize = UDim2.new(0, 192, 0, 36),
		MobilePosition = UDim2.new(0, 14, 1, -184), -- Bottom-left lifted above virtual thumbstick
		HighHealthColor = Color3.fromRGB(76, 222, 128),
		MidHealthColor = Color3.fromRGB(250, 196, 62),
		LowHealthColor = Color3.fromRGB(242, 82, 92),
	}),
}

return table.freeze(DebugConfig)

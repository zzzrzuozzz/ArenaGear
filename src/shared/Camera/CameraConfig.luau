--!strict
--[[
	CameraConfig.luau
	Centralized configuration for ArenaGear's free-orbit top-down combat camera.
	All distance, angle, sensitivity, smoothing, mobile touch zone, and anti-clipping
	parameters live here so CameraController contains zero scattered magic numbers.
]]

export type CameraConfigType = {
	-- Distance / Zoom (studs)
	DefaultDistance: number,
	MinDistance: number,
	MaxDistance: number,
	ScrollZoomStep: number,

	-- Pitch / Yaw Angles (degrees)
	DefaultPitchDeg: number,
	MinPitchDeg: number,
	MaxPitchDeg: number,
	UseCharacterInitialYaw: boolean,
	FallbackYawDeg: number,

	-- Interpolation Smoothing Rates (frame-rate independent exponential smoothing)
	FollowSmoothness: number,
	RotationSmoothness: number,
	ZoomSmoothness: number,
	CollisionPullInSmoothness: number,
	CollisionEaseOutSmoothness: number,

	-- PC Mouse Input
	MouseYawSensitivity: number,
	MousePitchSensitivity: number,
	InvertMouseY: boolean,

	-- Mobile Touch Input (right-side drag + two-finger pinch, zero conflict with left thumbstick)
	TouchRotateMinScreenXRatio: number,
	TouchYawSensitivity: number,
	TouchPitchSensitivity: number,
	MinPinchScale: number,

	-- Focus & Viewport Adaptation
	FocusHeightOffset: number,
	FieldOfView: number,
	ReferenceAspect: number,
	MinAspectDistanceScale: number,
	MaxAspectDistanceScale: number,

	-- Ground & Wall Anti-Penetration
	GroundFloorY: number,
	MinHeightAboveGround: number,
	WallCollisionPadding: number,
	MinCollisionDistance: number,
	IgnoredArenaFolderNames: { string },
}

local CameraConfig: CameraConfigType = {
	-- Initial distance & zoom bounds (studs)
	DefaultDistance = 42.0,
	MinDistance = 28.0,
	MaxDistance = 55.0,
	ScrollZoomStep = 4.0,

	-- Top-down pitch limits (degrees downward from horizon)
	DefaultPitchDeg = 55.0,
	MinPitchDeg = 40.0,
	MaxPitchDeg = 75.0,
	UseCharacterInitialYaw = true,
	FallbackYawDeg = 0.0,

	-- Smooth interpolation factors
	FollowSmoothness = 10.0,
	RotationSmoothness = 14.0,
	ZoomSmoothness = 12.0,
	CollisionPullInSmoothness = 22.0,
	CollisionEaseOutSmoothness = 8.0,

	-- PC mouse drag sensitivities (degrees per pixel)
	MouseYawSensitivity = 0.28,
	MousePitchSensitivity = 0.22,
	InvertMouseY = false,

	-- Mobile touch controls: right 55% of screen rotates; left 45% stays reserved for virtual thumbstick
	TouchRotateMinScreenXRatio = 0.45,
	TouchYawSensitivity = 0.32,
	TouchPitchSensitivity = 0.24,
	MinPinchScale = 0.25,

	-- Player focus & multi-resolution / portrait adaptation
	FocusHeightOffset = 2.0,
	FieldOfView = 50.0,
	ReferenceAspect = 16 / 9,
	MinAspectDistanceScale = 1.0,
	MaxAspectDistanceScale = 1.25,

	-- Anti-ground and anti-wall penetration
	GroundFloorY = 0.0,
	MinHeightAboveGround = 4.5,
	WallCollisionPadding = 1.6,
	MinCollisionDistance = 8.0,
	-- Exclude non-wall folders so camera Raycast only collides against Ground and large Walls
	IgnoredArenaFolderNames = table.freeze({
		"Decorations",
		"Enemies",
		"SpawnPoints",
		"PlayerBarriers",
	}),
}

return table.freeze(CameraConfig)

--!nonstrict
-- ============================================================================
-- Scenery — the "stylized cozy" environment pass: warm golden-hour lighting,
-- soft shadows, atmospheric haze, and post-processing (bloom, filmic color
-- grade, sun rays). This is the LIGHTING + POST layer only — it does not touch
-- the board/village Part materials.
--
-- Maps to the requested rendering techniques within Roblox's managed renderer:
--   soft directional shadows   -> Future lighting + ShadowSoftness
--   ambient occlusion          -> Future lighting's contact shadows (engine)
--   volumetric fog             -> Atmosphere (haze/glare/decay) + SunRays shafts
--   emissive bloom             -> BloomEffect (soft threshold)
--   ACES-ish filmic tonemapping-> Future tonemapper + ColorCorrectionEffect
--   planar reflections (approx) -> EnvironmentSpecularScale (image-based)
-- (Subsurface scattering, caustics, Fresnel and custom PBR maps are not native
-- to Roblox and are intentionally out of this pass — see roblox/README.md.)
--
-- Quality auto-scales: a tier is chosen from the device at startup, and a light
-- FPS watchdog drops one tier once if the frame rate stays low. setQuality()
-- lets a HUD control force a tier.
-- ============================================================================
local Lighting = game:GetService("Lighting")
local UserInputService = game:GetService("UserInputService")
local GuiService = game:GetService("GuiService")
local RunService = game:GetService("RunService")

local Scenery = {}

local TIERS = { "High", "Medium", "Low" }
local state = { tier = "High", auto = true, watchdog = nil }

-- Find-or-create a uniquely named effect under Lighting so setup is idempotent
-- (re-running setup reuses the same instances instead of stacking them).
local function ensure(className: string, name: string): Instance
  local e = Lighting:FindFirstChild(name)
  if e and not e:IsA(className) then
    e:Destroy()
    e = nil
  end
  if not e then
    e = Instance.new(className)
    e.Name = name
    e.Parent = Lighting
  end
  return e
end

-- Warm late-afternoon base, shared by every tier.
local function baseLighting()
  Lighting.ClockTime = 15.8
  Lighting.GeographicLatitude = 20
  Lighting.Brightness = 2.2
  Lighting.ExposureCompensation = 0.1
  Lighting.OutdoorAmbient = Color3.fromRGB(120, 108, 96)
  Lighting.Ambient = Color3.fromRGB(68, 64, 72)
  Lighting.ColorShift_Top = Color3.fromRGB(255, 226, 170) -- warm sun bounce
  Lighting.ColorShift_Bottom = Color3.fromRGB(78, 70, 92) -- cool shadow fill
  Lighting.EnvironmentDiffuseScale = 1
  -- Technology is also baked to Future in default.project.json; some engines
  -- reject the runtime assignment, so guard it (the baked value still applies).
  pcall(function()
    Lighting.Technology = Enum.Technology.Future
  end)
end

-- Apply one quality tier to the shadow settings + effects.
local function applyTier(tier: string)
  local atmos = ensure("Atmosphere", "SV_Atmosphere")
  local bloom = ensure("BloomEffect", "SV_Bloom")
  local cc = ensure("ColorCorrectionEffect", "SV_ColorGrade")
  local rays = ensure("SunRaysEffect", "SV_SunRays")

  -- A gentle cozy color grade on every tier (cheap, keeps the look consistent).
  cc.Enabled = true
  cc.Brightness = 0.02
  cc.Contrast = 0.12
  cc.Saturation = 0.08
  cc.TintColor = Color3.fromRGB(255, 246, 232)

  -- Warm haze colors, shared; density/strength vary by tier below.
  atmos.Color = Color3.fromRGB(226, 210, 190)
  atmos.Decay = Color3.fromRGB(120, 110, 150)

  if tier == "High" then
    Lighting.GlobalShadows = true
    pcall(function() Lighting.Technology = Enum.Technology.Future end)
    Lighting.ShadowSoftness = 0.5
    Lighting.EnvironmentSpecularScale = 1
    atmos.Density = 0.3
    atmos.Offset = 0.1
    atmos.Haze = 1.4
    atmos.Glare = 0.3
    bloom.Enabled = true
    bloom.Intensity = 0.9
    bloom.Size = 24
    bloom.Threshold = 0.85
    rays.Enabled = true
    rays.Intensity = 0.08
    rays.Spread = 0.6
  elseif tier == "Medium" then
    Lighting.GlobalShadows = true
    pcall(function() Lighting.Technology = Enum.Technology.ShadowMap end)
    Lighting.ShadowSoftness = 0.2
    Lighting.EnvironmentSpecularScale = 0.6
    atmos.Density = 0.24
    atmos.Offset = 0.05
    atmos.Haze = 1.0
    atmos.Glare = 0.1
    bloom.Enabled = true
    bloom.Intensity = 0.6
    bloom.Size = 20
    bloom.Threshold = 1.0
    rays.Enabled = false
  else -- Low
    Lighting.GlobalShadows = false
    pcall(function() Lighting.Technology = Enum.Technology.Voxel end)
    Lighting.EnvironmentSpecularScale = 0
    atmos.Density = 0.12
    atmos.Offset = 0
    atmos.Haze = 0.3
    atmos.Glare = 0
    bloom.Enabled = false
    rays.Enabled = false
  end
end

-- Choose a starting tier from the device.
local function detectTier(): string
  if GuiService:IsTenFootInterface() then
    return "Medium" -- console / TV
  end
  if UserInputService.TouchEnabled and not UserInputService.KeyboardEnabled then
    return "Medium" -- phone / tablet
  end
  return "High" -- desktop
end

-- Sample average FPS for a few seconds; if it stays low while still on auto,
-- drop one tier once. Never thrashes: it disconnects after a single verdict.
local function startWatchdog()
  if state.watchdog then
    state.watchdog:Disconnect()
    state.watchdog = nil
  end
  local acc, frames = 0, 0
  state.watchdog = RunService.RenderStepped:Connect(function(dt)
    acc += dt
    frames += 1
    if acc >= 4 then
      local fps = frames / acc
      if state.watchdog then
        state.watchdog:Disconnect()
        state.watchdog = nil
      end
      if state.auto and fps < 25 then
        local idx = table.find(TIERS, state.tier)
        if idx and idx < #TIERS then
          state.tier = TIERS[idx + 1]
          applyTier(state.tier)
        end
      end
    end
  end)
end

-- Force a specific tier ("High"/"Medium"/"Low"); turns auto off.
function Scenery.setQuality(tier: string)
  if not table.find(TIERS, tier) then
    return state.tier
  end
  state.auto = false
  state.tier = tier
  if state.watchdog then
    state.watchdog:Disconnect()
    state.watchdog = nil
  end
  applyTier(tier)
  return state.tier
end

-- Return to automatic (device-detected) quality + watchdog.
function Scenery.setAuto()
  state.auto = true
  state.tier = detectTier()
  applyTier(state.tier)
  startWatchdog()
  return state.tier
end

function Scenery.currentTier(): string
  return state.tier
end

function Scenery.isAuto(): boolean
  return state.auto
end

-- Configure the whole environment. Call once on the client after camera setup.
function Scenery.setup()
  baseLighting()
  state.auto = true
  state.tier = detectTier()
  applyTier(state.tier)
  startWatchdog()
  return Scenery
end

return Scenery

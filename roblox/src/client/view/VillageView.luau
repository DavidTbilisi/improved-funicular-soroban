--!nonstrict
-- ============================================================================
-- VillageView — the village as a 3D diorama in Workspace. The Roblox
-- counterpart of src/view/game/villageScene.js (a Phaser scene of emoji
-- sprites): a ground plane, a 9x6 grid of clickable plots, and a building
-- model per occupied cell. It is a pure renderer + tap surface — it holds no
-- game state; it takes village snapshots in and reports cell taps out.
--
--   renderVillage(village)   -- (re)paint buildings from the snapshot
--   onCellTap(idx)           -- injected; idx is 1-based (Economy port note)
--   flashPayout / pulseDay / celebrate / festival  -- effect hooks
-- ============================================================================
local RS = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Buildings = if script
  then require(RS.SorobanVillage.game.Buildings)
  else require("../../shared/game/Buildings")
local Effects = if script then require(script.Parent.Effects) else require("./Effects")

local GRID_COLS = Buildings.GRID_COLS
local GRID_ROWS = Buildings.GRID_ROWS
local PLOT = 6 -- studs per cell
local GROUND_Y = 0

local M = Enum.Material
local function rgb(r, g, b)
  return Color3.fromRGB(r, g, b)
end

-- Per-building visual recipe. `base` = the body {material, color}; `roof` =
-- the silhouette on top {kind, material, color} where kind is
-- "gable" | "torii" | "none"; `accent` (optional) = a small extra:
-- {"lantern", color} (Glass + warm PointLight) or {"water"} (reflective disc).
-- Colors keep the original per-type hues so buildings stay recognizable.
local BUILDING_STYLE = {
  hut = { base = { M.WoodPlanks, rgb(178, 124, 78) }, roof = { "gable", M.Wood, rgb(120, 70, 52) } },
  farm = { base = { M.LeafyGrass, rgb(150, 168, 78) }, roof = { "gable", M.Sand, rgb(198, 176, 74) } },
  well = { base = { M.Brick, rgb(150, 120, 104) }, roof = { "gable", M.Wood, rgb(110, 72, 52) }, accent = { "water" } },
  woodcutter = { base = { M.Wood, rgb(120, 92, 64) }, roof = { "gable", M.WoodPlanks, rgb(92, 64, 44) } },
  workshop = { base = { M.DiamondPlate, rgb(140, 140, 148) }, roof = { "gable", M.Metal, rgb(110, 110, 120) }, refl = 0.12 },
  market = { base = { M.Fabric, rgb(196, 132, 86) }, roof = { "gable", M.Fabric, rgb(212, 96, 78) }, accent = { "lantern", rgb(255, 180, 90) } },
  shrine = { base = { M.Marble, rgb(228, 120, 120) }, roof = { "torii", M.Wood, rgb(190, 60, 60) }, accent = { "lantern", rgb(255, 150, 120) } },
}
local DEFAULT_STYLE = { base = { M.SmoothPlastic, rgb(180, 180, 180) }, roof = { "none" } }

local VillageView = {}
VillageView.__index = VillageView

-- 1-based cellIdx -> (row, col), both 1-based.
local function rowcol(idx)
  local i0 = idx - 1
  return math.floor(i0 / GRID_COLS) + 1, (i0 % GRID_COLS) + 1
end

-- Stable per-cell noise in ~[-1,1] for procedural variation (same every render).
local function cellNoise(idx)
  local row, col = rowcol(idx)
  return math.noise(col * 0.37, row * 0.37)
end

-- Brighten (k>0) or darken (k<0) a color by a small factor.
local function tintColor(c, k)
  return Color3.new(
    math.clamp(c.R * (1 + k), 0, 1),
    math.clamp(c.G * (1 + k), 0, 1),
    math.clamp(c.B * (1 + k), 0, 1)
  )
end

local function mkPart(name, size, color, material, parent)
  local p = Instance.new("Part")
  p.Name = name
  p.Anchored = true
  p.CanCollide = false
  p.Size = size
  p.Color = color
  p.Material = material
  p.TopSurface = Enum.SurfaceType.Smooth
  p.BottomSurface = Enum.SurfaceType.Smooth
  p.Parent = parent
  return p
end

local function mkWedge(name, size, color, material, cframe, parent)
  local w = Instance.new("WedgePart")
  w.Name = name
  w.Anchored = true
  w.CanCollide = false
  w.Size = size
  w.Color = color
  w.Material = material
  w.CFrame = cframe
  w.Parent = parent
  return w
end

-- A gable roof: two wedges meeting at a ridge running along the building's X.
-- `topCenter` is the CFrame at the centre of the building's top face.
local function gableRoof(topCenter, foot, color, material, parent)
  local rh = foot * 0.5
  local half = foot / 2
  mkWedge("RoofA", Vector3.new(foot, rh, half), color, material, topCenter * CFrame.new(0, rh / 2, half / 2), parent)
  mkWedge(
    "RoofB",
    Vector3.new(foot, rh, half),
    color,
    material,
    topCenter * CFrame.new(0, rh / 2, -half / 2) * CFrame.Angles(0, math.pi, 0),
    parent
  )
end

-- A torii gate: two posts, a top beam (kasagi) and a lintel (nuki).
local function toriiRoof(topCenter, foot, color, material, parent)
  local postH = foot * 0.95
  local px = foot * 0.34
  mkPart("ToriiPostL", Vector3.new(0.35, postH, 0.35), color, material, parent).CFrame =
    topCenter * CFrame.new(px, postH / 2, 0)
  mkPart("ToriiPostR", Vector3.new(0.35, postH, 0.35), color, material, parent).CFrame =
    topCenter * CFrame.new(-px, postH / 2, 0)
  mkPart("ToriiBeam", Vector3.new(foot * 1.25, 0.42, 0.5), color, material, parent).CFrame =
    topCenter * CFrame.new(0, postH, 0)
  mkPart("ToriiLintel", Vector3.new(foot * 0.95, 0.3, 0.4), color, material, parent).CFrame =
    topCenter * CFrame.new(0, postH * 0.76, 0)
end

function VillageView.new(opts)
  local self = setmetatable({}, VillageView)
  self.onCellTap = opts.onCellTap or function() end
  self.parent = opts.parent or workspace
  self.origin = opts.cframe or CFrame.new(0, GROUND_Y, 40)

  self.model = Instance.new("Model")
  self.model.Name = "SorobanVillage"
  self.model.Parent = self.parent

  self.plots = {}
  self.buildingsFolder = Instance.new("Folder")
  self.buildingsFolder.Name = "Buildings"
  self.buildingsFolder.Parent = self.model
  self.cellParts = {}
  self.lanterns = {} -- idx -> PointLight, for festival brightening

  self:_buildGround()
  self:_buildPond()
  return self
end

function VillageView:_cellCFrame(idx)
  local row, col = rowcol(idx)
  local w = GRID_COLS * PLOT
  local d = GRID_ROWS * PLOT
  local x = (col - 0.5) * PLOT - w / 2
  local z = (row - 0.5) * PLOT - d / 2
  return self.origin * CFrame.new(x, 0, z)
end

function VillageView:centerWorld()
  return self.origin.Position + Vector3.new(0, 6, 0)
end

function VillageView:_buildGround()
  local w = GRID_COLS * PLOT
  local d = GRID_ROWS * PLOT
  local ground = Instance.new("Part")
  ground.Name = "Ground"
  ground.Anchored = true
  ground.Size = Vector3.new(w + 4, 1, d + 4)
  ground.Color = Color3.fromRGB(96, 148, 92)
  ground.Material = Enum.Material.Grass
  ground.CFrame = self.origin * CFrame.new(0, -0.5, 0)
  ground.Parent = self.model
  self.model.PrimaryPart = ground

  for idx = 1, GRID_COLS * GRID_ROWS do
    local plot = Instance.new("Part")
    plot.Name = "Plot" .. idx
    plot.Anchored = true
    plot.Size = Vector3.new(PLOT - 0.6, 0.3, PLOT - 0.6)
    -- procedural tint so the field isn't a flat green
    plot.Color = tintColor(Color3.fromRGB(120, 168, 112), cellNoise(idx) * 0.12)
    plot.Material = Enum.Material.Grass
    plot.Transparency = 0.25
    plot.CFrame = self:_cellCFrame(idx) * CFrame.new(0, 0.2, 0)
    plot.Parent = self.model

    local cd = Instance.new("ClickDetector")
    cd.MaxActivationDistance = 128
    cd.Parent = plot
    local i = idx
    cd.MouseClick:Connect(function()
      self.onCellTap(i)
    end)
    cd.MouseHoverEnter:Connect(function()
      if not self.cellParts[i] then
        plot.Transparency = 0.05
      end
    end)
    cd.MouseHoverLeave:Connect(function()
      plot.Transparency = 0.25
    end)
    self.plots[idx] = plot
  end
end

-- A decorative reflective pond beside the grid (front edge, off the plots so
-- placement/gameplay is untouched). Glass + reflectance gives real screen-space
-- reflections under Future lighting; a Heartbeat shimmer fakes caustics without
-- depending on an uploaded texture asset.
function VillageView:_buildPond()
  local d = GRID_ROWS * PLOT
  local pondW, pondD = 16, 10
  local zEdge = d / 2 + 3 + pondD / 2

  local bank = mkPart("PondBank", Vector3.new(pondW + 3, 1, pondD + 3), rgb(108, 138, 96), Enum.Material.Grass, self.model)
  bank.CFrame = self.origin * CFrame.new(0, -0.5, zEdge)

  local water = mkPart("Pond", Vector3.new(pondW, 0.6, pondD), rgb(64, 120, 150), Enum.Material.Glass, self.model)
  water.Transparency = 0.3
  water.Reflectance = 0.5
  water.CFrame = self.origin * CFrame.new(0, 0.15, zEdge)
  self.pond = water

  local lo, hi = rgb(56, 112, 146), rgb(92, 158, 192)
  self.pondConn = RunService.Heartbeat:Connect(function()
    if not water.Parent then
      return
    end
    local t = os.clock()
    local s = (math.noise(t * 0.3, 0) + 1) / 2 -- 0..1 drifting
    water.Reflectance = 0.42 + s * 0.14
    water.Color = lo:Lerp(hi, s)
  end)
end

-- Rebuild the building visuals from a village snapshot (cheap: 54 cells).
function VillageView:renderVillage(village)
  self.village = village
  for _, m in self.cellParts do
    if m then
      m:Destroy()
    end
  end
  self.cellParts = {}
  self.lanterns = {}
  for idx = 1, #village.grid do
    local cell = village.grid[idx]
    if cell then
      self.cellParts[idx] = self:_makeBuilding(idx, cell)
    end
  end
end

function VillageView:_makeBuilding(idx, cell)
  local def = Buildings.buildingById(cell.id)
  local style = BUILDING_STYLE[cell.id] or DEFAULT_STYLE
  local height = 2 + math.min(cell.level, 12) * 0.5
  local foot = PLOT - 1.6
  local n = cellNoise(idx)

  local model = Instance.new("Model")
  model.Name = "B" .. idx .. "_" .. cell.id

  -- Body: built-in material + procedural tint + a tiny per-cell rotation.
  local base = mkPart("Base", Vector3.new(foot, height, foot), tintColor(style.base[2], n * 0.08), style.base[1], model)
  base.CFrame = self:_cellCFrame(idx) * CFrame.new(0, height / 2 + 0.3, 0) * CFrame.Angles(0, n * 0.18, 0)
  if style.refl then
    base.Reflectance = style.refl
  end
  model.PrimaryPart = base

  -- Roof silhouette, built on the centre of the body's top face.
  local topCenter = base.CFrame * CFrame.new(0, height / 2, 0)
  local roof = style.roof
  if roof and roof[1] == "gable" then
    gableRoof(topCenter, foot, roof[3], roof[2], model)
  elseif roof and roof[1] == "torii" then
    toriiRoof(topCenter, foot, roof[3], roof[2], model)
  end

  -- Optional accent.
  local accent = style.accent
  if accent and accent[1] == "lantern" then
    local col = accent[2] or rgb(255, 180, 90)
    local lantern = mkPart("Lantern", Vector3.new(0.9, 1.2, 0.9), col, Enum.Material.Glass, model)
    lantern.Transparency = 0.25
    lantern.CFrame = topCenter * CFrame.new(0, 0.7, foot / 2 + 0.3)
    local light = Instance.new("PointLight")
    light.Color = col
    light.Brightness = 2
    light.Range = 10
    light.Parent = lantern
    self.lanterns[idx] = light
  elseif accent and accent[1] == "water" then
    local w = mkPart("WellWater", Vector3.new(foot * 0.5, 0.2, foot * 0.5), rgb(70, 120, 160), Enum.Material.Glass, model)
    w.Transparency = 0.35
    w.Reflectance = 0.4
    w.CFrame = self:_cellCFrame(idx) * CFrame.new(0, 0.55, 0)
  end

  -- Emoji + level label above the building.
  local bb = Instance.new("BillboardGui")
  bb.Size = UDim2.fromScale(3, 3)
  bb.StudsOffsetWorldSpace = Vector3.new(0, height / 2 + 1.4, 0)
  bb.AlwaysOnTop = false
  bb.Adornee = base
  bb.Parent = base
  local tl = Instance.new("TextLabel")
  tl.BackgroundTransparency = 1
  tl.Size = UDim2.fromScale(1, 1)
  tl.Font = Enum.Font.GothamBold
  tl.TextScaled = true
  tl.TextColor3 = Color3.fromRGB(255, 255, 255)
  tl.TextStrokeTransparency = 0.3
  tl.Text = (def and def.emoji or "🏠") .. " L" .. cell.level
  tl.Parent = bb

  model.Parent = self.buildingsFolder
  Effects.popModel(model, 1.15, 0.16)
  return model
end

-- A placement preview isn't state — just briefly light the plot.
function VillageView:previewCell(idx)
  local plot = self.plots[idx]
  if plot then
    Effects.pop(plot, 1.1, 0.12)
  end
end

function VillageView:flashPayout(cellIdx, text)
  local pos
  if cellIdx and self.plots[cellIdx] then
    pos = self.plots[cellIdx].Position + Vector3.new(0, 3, 0)
  else
    pos = self:centerWorld()
  end
  Effects.floatLabel(text, pos, Color3.fromRGB(255, 224, 130))
end

function VillageView:pulseDay(day)
  local p = self.model.PrimaryPart
  if p then
    Effects.pop(p, 1.02, 0.14)
  end
end

function VillageView:celebrate()
  for _, m in self.cellParts do
    if m then
      Effects.popModel(m, 1.2, 0.2)
    end
  end
end

function VillageView:festival()
  Effects.floatLabel("🏮 Festival! +50% sp", self:centerWorld(), Color3.fromRGB(255, 170, 90))
  for _, m in self.cellParts do
    if m then
      Effects.popModel(m, 1.12, 0.22)
    end
  end
  -- Flare the lantern glow during the festival.
  for _, light in self.lanterns do
    if light and light.Parent then
      local b0, r0 = light.Brightness, light.Range
      Effects.tween(light, 0.25, { Brightness = b0 * 2.6, Range = r0 + 6 })
      task.delay(1.2, function()
        if light.Parent then
          Effects.tween(light, 0.6, { Brightness = b0, Range = r0 })
        end
      end)
    end
  end
end

function VillageView:destroy()
  if self.pondConn then
    self.pondConn:Disconnect()
    self.pondConn = nil
  end
  if self.model then
    self.model:Destroy()
    self.model = nil
  end
end

return VillageView

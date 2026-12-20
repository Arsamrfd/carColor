--[[
  MMC Car Color Studio  -  CSP online script (client Lua)
  Dark-blue color panel: Body / Wheels / Interior, per-part colors,
  metallic / sharpness / clear-coat sliders, coating presets (incl. Chrome),
  and online sync so everyone on the server sees your colors.

  Install (AssettoServer):  put this file in your plugin's lua folder next to overtake.lua
  (or load it as a second online script). No server-side code is needed: sync uses
  CSP online events, which AssettoServer relays automatically.

  Open / close panel:  F7  or the small paint button on the left edge of the screen.
]]

---------------------------------------------------------------------------
-- CONFIG  (edit this part per car)
---------------------------------------------------------------------------
local OPEN_KEY = ui.KeyIndex.F7

-- Mesh name patterns for each part. Comma-separated, * and ? wildcards.
-- These are generic guesses: open the car's model in Content Manager (Show Mode ->
-- Meshes) or in the Lua debug app, and put the real mesh names in CAR_OVERRIDES.
local DEFAULT_MESHES = {
  body    = 'BODY*,CARPAINT*,SHELL*',
  doors   = 'DOOR*',
  fbumper = 'BUMPER_F*,FRONT_BUMPER*,BUMPER_FRONT*',
  trunk   = 'TRUNK*,BOOT*',
  rbumper = 'BUMPER_R*,REAR_BUMPER*,BUMPER_REAR*',
  hood    = 'HOOD*,BONNET*',
  rims    = 'RIM*,WHEEL_?_?*,*_RIM',
  dash    = 'DASH*',
  seats   = 'SEAT*',
  intAll  = 'INT_*,INTERIOR*,DASH*,SEAT*,DOORCARD*',
}

-- Example: CAR_OVERRIDES['peugeot_pars_elx'] = { hood = 'Hood_Paint', doors = 'Door_FL,Door_FR,Door_RL,Door_RR' }
local CAR_OVERRIDES = {
  -- ['your_car_id'] = { hood = '...', doors = '...' },
}

-- Original diffuse texture per part, used by DEFAULT / Stock to bring the original paint back.
-- Optional: ORIGINAL_TEX['carid']['hood'] = 'texture_filename.dds' (path as the skin sees it).
local ORIGINAL_TEX = {}

---------------------------------------------------------------------------
-- DATA
---------------------------------------------------------------------------
local TABS = {
  { id = 'body', name = 'Body', parts = {
      { 'body', 'ALL BODY' }, { 'doors', 'DOORS' }, { 'fbumper', 'FRONT BUMPER' },
      { 'trunk', 'TRUNK' }, { 'rbumper', 'REAR BUMPER' }, { 'hood', 'HOOD' } } },
  { id = 'wheels', name = 'Wheels', parts = { { 'rims', 'RIMS' } } },
  { id = 'interior', name = 'Interior', parts = {
      { 'intAll', 'ALL INTERIOR' }, { 'dash', 'DASH' }, { 'seats', 'SEATS' } } },
}

local PART_INDEX = {}  -- partId -> byte used on the network
do
  local n = 0
  for _, t in ipairs(TABS) do for _, p in ipairs(t.parts) do n = n + 1; PART_INDEX[p[1]] = n end end
end
local PART_BY_INDEX = {}
for id, i in pairs(PART_INDEX) do PART_BY_INDEX[i] = id end

-- Coating presets: { metallic, sharpness, clearcoat } in percent, plus a flag for the mirror look.
local COATINGS = {
  { 'Stock',    nil },
  { 'Matte',    { 5, 5, 0 } },
  { 'Satin',    { 25, 15, 30 } },
  { 'Glossy',   { 35, 40, 90 } },
  { 'Metallic', { 85, 45, 70 } },
  { 'Pearl',    { 60, 30, 100 } },
  { 'Chrome',   { 100, 100, 100 } },
}

---------------------------------------------------------------------------
-- THEME (dark blue)
---------------------------------------------------------------------------
local C = {
  bg      = rgbm(0.035, 0.06, 0.13, 0.96),
  panel   = rgbm(0.06, 0.10, 0.20, 1),
  chip    = rgbm(0.09, 0.15, 0.30, 1),
  chipHot = rgbm(0.14, 0.22, 0.42, 1),
  accent  = rgbm(0.16, 0.42, 1.00, 1),
  accentH = rgbm(0.28, 0.52, 1.00, 1),
  text    = rgbm(0.92, 0.95, 1.00, 1),
  dim     = rgbm(0.55, 0.64, 0.80, 1),
}

---------------------------------------------------------------------------
-- STATE
---------------------------------------------------------------------------
local carIndex0 = 0
local appliedBy = {}      -- [carIndex][partId] = table (what we applied; used to avoid reapplying)
local mine = {}           -- my own saved settings [partId] = { r,g,b, met, sharp, clear, coat, custom }
local panelOpen = false
local panelPos = nil
local curTab, curPart = 1, 'body'
local pickerColor = rgb(0.9, 0.4, 0.05)
local hexText = 'E6660D'
local store = ac.storage { data = '' }

local function defaultSettings()
  return { r = 220, g = 107, b = 16, met = 44, sharp = 20, clear = 85, coat = 1, custom = false }
end

local function carID(idx) return ac.getCarID(idx) end

local function meshQuery(idx, part)
  local o = CAR_OVERRIDES[carID(idx)]
  return (o and o[part]) or DEFAULT_MESHES[part]
end

---------------------------------------------------------------------------
-- APPLY COLORS TO A CAR
---------------------------------------------------------------------------
local function restoreStock(idx, part, refs)
  -- bring the original paint back if we know its texture; otherwise re-enable default shading values
  local t = ORIGINAL_TEX[carID(idx)] and ORIGINAL_TEX[carID(idx)][part]
  if t then refs:setMaterialTexture('txDiffuse', t) end
  refs:setMaterialProperty('ksDiffuse', 0.5)
  refs:setMaterialProperty('ksSpecular', 0.5)
  refs:setMaterialProperty('ksSpecularEXP', 80)
  refs:setMaterialProperty('fresnelMaxLevel', 0.5)
end

local function applyPart(idx, part, s)
  local q = meshQuery(idx, part)
  if not q then return end
  local root = ac.findNodes('carRoot:' .. idx)
  if not root then return end
  local refs = root:findMeshes(q)
  if not refs or #refs == 0 then return end
  refs:ensureUniqueMaterials()

  if not s or not s.custom then
    restoreStock(idx, part, refs)
    return
  end

  local col = rgb(s.r / 255, s.g / 255, s.b / 255)
  local met, sharp, clear = s.met / 100, s.sharp / 100, s.clear / 100

  refs:setMaterialTexture('txDiffuse', rgbm(col.r, col.g, col.b, 1))   -- solid paint color
  refs:setMaterialProperty('ksDiffuse', 0.55 * (1 - met * 0.6))
  refs:setMaterialProperty('ksAmbient', 0.35)
  refs:setMaterialProperty('ksSpecular', 0.15 + met * 1.1)                -- metallic
  refs:setMaterialProperty('ksSpecularEXP', 10 + sharp * 390)              -- sharpness
  refs:setMaterialProperty('fresnelEXP', 2 + clear * 6)                    -- clear coat
  refs:setMaterialProperty('fresnelMaxLevel', 0.1 + clear * 0.9)
  refs:setMaterialProperty('fresnelC', 0.05 + clear * 0.15)
end

local function applyAll(idx, data)
  for part, s in pairs(data) do applyPart(idx, part, s) end
end

---------------------------------------------------------------------------
-- ONLINE SYNC
---------------------------------------------------------------------------
local colorEvent = ac.OnlineEvent({
  part  = ac.StructItem.byte(),
  r     = ac.StructItem.byte(),
  g     = ac.StructItem.byte(),
  b     = ac.StructItem.byte(),
  met   = ac.StructItem.byte(),
  sharp = ac.StructItem.byte(),
  clear = ac.StructItem.byte(),
  custom = ac.StructItem.byte(),
}, function(sender, m)
  if not sender or sender.index == carIndex0 then return end
  local part = PART_BY_INDEX[m.part]
  if not part then return end
  local d = appliedBy[sender.index] or {}
  appliedBy[sender.index] = d
  d[part] = { r = m.r, g = m.g, b = m.b, met = m.met, sharp = m.sharp, clear = m.clear, custom = m.custom == 1, coat = 1 }
  applyPart(sender.index, part, d[part])
end, { processPostponed = true })

local function sendPart(part, s)
  colorEvent {
    part = PART_INDEX[part], r = s.r, g = s.g, b = s.b,
    met = s.met, sharp = s.sharp, clear = s.clear, custom = s.custom and 1 or 0,
  }
end

local function sendAllMine()
  for part, s in pairs(mine) do sendPart(part, s) end
end

-- late joiners: when somebody connects, resend everything we have
ac.onClientConnected(function() setTimeout(sendAllMine, 2) end)

---------------------------------------------------------------------------
-- SAVE / LOAD (per car id)
---------------------------------------------------------------------------
local function saveMine()
  local parts = {}
  for part, s in pairs(mine) do
    parts[#parts + 1] = string.format('%s,%d,%d,%d,%d,%d,%d,%d,%d', part, s.r, s.g, s.b, s.met, s.sharp, s.clear, s.coat, s.custom and 1 or 0)
  end
  store.data = table.concat(parts, ';')
end

local function loadMine()
  mine = {}
  for chunk in string.gmatch(store.data or '', '[^;]+') do
    local p, r, g, b, met, sharp, clear, coat, custom = chunk:match('([^,]+),(%d+),(%d+),(%d+),(%d+),(%d+),(%d+),(%d+),(%d+)')
    if p then
      mine[p] = { r = tonumber(r), g = tonumber(g), b = tonumber(b), met = tonumber(met), sharp = tonumber(sharp),
                  clear = tonumber(clear), coat = tonumber(coat), custom = custom == '1' }
    end
  end
end

---------------------------------------------------------------------------
-- UI HELPERS
---------------------------------------------------------------------------
local function cur()
  mine[curPart] = mine[curPart] or defaultSettings()
  return mine[curPart]
end

local function syncPickerFromSettings()
  local s = cur()
  pickerColor = rgb(s.r / 255, s.g / 255, s.b / 255)
  hexText = string.format('%02X%02X%02X', s.r, s.g, s.b)
end

local function commit(live)
  local s = cur()
  s.custom = true
  applyPart(carIndex0, curPart, s)
  if not live then sendPart(curPart, s) saveMine() end
end

local function chip(label, active, w)
  ui.pushStyleColor(ui.StyleColor.Button, active and C.accent or C.chip)
  ui.pushStyleColor(ui.StyleColor.ButtonHovered, active and C.accentH or C.chipHot)
  ui.pushStyleColor(ui.StyleColor.ButtonActive, C.accentH)
  ui.pushStyleColor(ui.StyleColor.Text, active and rgbm(1, 1, 1, 1) or C.text)
  local clicked = ui.button(label, vec2(w or 0, 26))
  ui.popStyleColor(4)
  return clicked
end

local function section(title)
  ui.offsetCursorY(6)
  ui.pushStyleColor(ui.StyleColor.Text, C.dim)
  ui.text(title)
  ui.popStyleColor()
end

---------------------------------------------------------------------------
-- THE PANEL
---------------------------------------------------------------------------
local function drawPanel()
  -- title (drag the title bar to move the panel)
  local titleCursor = ui.getCursor()
  ui.invisibleButton('##drag', vec2(ui.windowWidth() - 60, 28))
  if ui.itemActive() and ui.mouseDown(ui.MouseButton.Left) then
    panelPos = panelPos + ui.mouseDelta()
  end
  if ui.itemHovered() then ui.setMouseCursor(ui.MouseCursor.ResizeAll) end
  ui.setCursor(titleCursor)
  ui.pushFont(ui.Font.Title)
  ui.text('Pick New Color')
  ui.popFont()
  ui.sameLine(ui.windowWidth() - 36)
  if chip('X', false, 24) then panelOpen = false end
  ui.separator()

  -- tabs
  local tabW = (ui.windowWidth() - 24) / #TABS
  for i, t in ipairs(TABS) do
    if chip(t.name, curTab == i, tabW) then
      curTab = i; curPart = t.parts[1][1]; syncPickerFromSettings()
    end
    if i < #TABS then ui.sameLine(0, 4) end
  end

  -- part chips
  ui.offsetCursorY(4)
  local parts = TABS[curTab].parts
  for i, p in ipairs(parts) do
    if chip(p[2], curPart == p[1]) then curPart = p[1]; syncPickerFromSettings() end
    if i < #parts then ui.sameLine(0, 4) end
  end

  local s = cur()

  -- RGB + hex + default
  section('Color')
  ui.setNextItemWidth(ui.windowWidth() - 24)
  local changed = false
  local nr, c1 = ui.slider('##r', s.r, 0, 255, 'R: %.0f')
  local ng, c2 = ui.slider('##g', s.g, 0, 255, 'G: %.0f')
  local nb, c3 = ui.slider('##b', s.b, 0, 255, 'B: %.0f')
  if c1 or c2 or c3 then
    s.r, s.g, s.b = math.floor(nr), math.floor(ng), math.floor(nb)
    syncPickerFromSettings(); changed = true
  end

  ui.setNextItemWidth(90)
  local newHex, hexChanged = ui.inputText('##hex', hexText, ui.InputTextFlags.CharsHexadecimal)
  if hexChanged then
    hexText = newHex
    if #newHex == 6 then
      s.r, s.g, s.b = tonumber(newHex:sub(1, 2), 16), tonumber(newHex:sub(3, 4), 16), tonumber(newHex:sub(5, 6), 16)
      pickerColor = rgb(s.r / 255, s.g / 255, s.b / 255); changed = true
    end
  end
  ui.sameLine(0, 6)
  if chip('DEFAULT', false) then
    mine[curPart] = nil
    applyPart(carIndex0, curPart, nil)
    sendPart(curPart, { r = 0, g = 0, b = 0, met = 0, sharp = 0, clear = 0, custom = false })
    saveMine(); syncPickerFromSettings()
  end

  -- big picker
  ui.offsetCursorY(4)
  if ui.colorPicker('##picker', pickerColor, ui.ColorPickerFlags.PickerHueBar + ui.ColorPickerFlags.NoAlpha
      + ui.ColorPickerFlags.NoSidePreview + ui.ColorPickerFlags.NoInputs + ui.ColorPickerFlags.NoLabel) then
    s.r, s.g, s.b = math.floor(pickerColor.r * 255 + 0.5), math.floor(pickerColor.g * 255 + 0.5), math.floor(pickerColor.b * 255 + 0.5)
    hexText = string.format('%02X%02X%02X', s.r, s.g, s.b); changed = true
  end

  -- material shading
  section('Material Shading')
  local v, ch
  v, ch = ui.slider('##met', s.met, 0, 100, 'Metallic  %.0f%%');   if ch then s.met = math.floor(v); changed = true; s.coat = 0 end
  v, ch = ui.slider('##sharp', s.sharp, 0, 100, 'Sharpness  %.0f%%'); if ch then s.sharp = math.floor(v); changed = true; s.coat = 0 end
  v, ch = ui.slider('##clear', s.clear, 0, 100, 'Clear Coat  %.0f%%'); if ch then s.clear = math.floor(v); changed = true; s.coat = 0 end

  -- coatings
  section('Coating')
  for i, c in ipairs(COATINGS) do
    if chip(c[1], s.coat == i) then
      s.coat = i
      if c[2] then s.met, s.sharp, s.clear = c[2][1], c[2][2], c[2][3]; changed = true
      else
        s.met, s.sharp, s.clear = 44, 20, 85; changed = true   -- "Stock" shading values
      end
    end
    if i % 4 ~= 0 and i < #COATINGS then ui.sameLine(0, 4) end
  end

  if changed then commit(true) end    -- live preview on my own car

  -- bottom buttons
  ui.offsetCursorY(8)
  if chip('DEFAULT ALL', false) then
    for part in pairs(PART_INDEX) do
      applyPart(carIndex0, part, nil)
      sendPart(part, { r = 0, g = 0, b = 0, met = 0, sharp = 0, clear = 0, custom = false })
    end
    mine = {}; saveMine(); syncPickerFromSettings()
  end
  ui.sameLine(ui.windowWidth() - 110)
  if chip('CONFIRM', true, 96) then
    commit(false)           -- send to the server / everyone + save
    panelOpen = false
  end
end

---------------------------------------------------------------------------
-- MAIN
---------------------------------------------------------------------------
local firstRun = true

function script.update(dt)
  local car = ac.getCar(0)
  if not car then return end
  carIndex0 = car.index
  if firstRun then
    firstRun = false
    loadMine()
    -- wait a moment so the car model is fully loaded, then apply + broadcast
    setTimeout(function() applyAll(carIndex0, mine); sendAllMine(); syncPickerFromSettings() end, 3)
  end
  if ui.keyboardButtonPressed(OPEN_KEY, false) then panelOpen = not panelOpen end
end

function script.drawUI(dt)
  -- small paint button on the left edge (inputs = true so it can be clicked)
  ui.transparentWindow('mmcPaintBtn', vec2(8, ui.windowSize().y * 0.45), vec2(64, 34), true, true, function()
    ui.pushStyleColor(ui.StyleColor.Button, C.accent)
    ui.pushStyleColor(ui.StyleColor.ButtonHovered, C.accentH)
    ui.pushStyleColor(ui.StyleColor.Text, rgbm(1, 1, 1, 1))
    if ui.button('PAINT', vec2(64, 34)) then panelOpen = not panelOpen end
    ui.popStyleColor(3)
  end)

  if not panelOpen then return end
  ui.pushStyleColor(ui.StyleColor.WindowBg, C.bg)
  ui.pushStyleColor(ui.StyleColor.FrameBg, C.panel)
  ui.pushStyleColor(ui.StyleColor.SliderGrab, C.accentH)
  ui.pushStyleColor(ui.StyleColor.SliderGrabActive, C.accent)
  ui.pushStyleColor(ui.StyleColor.Text, C.text)
  ui.pushStyleVar(ui.StyleVar.WindowRounding, 14)
  ui.pushStyleVar(ui.StyleVar.FrameRounding, 8)
  ui.pushStyleVar(ui.StyleVar.WindowPadding, vec2(12, 10))
  if not panelPos then panelPos = vec2(ui.windowSize().x * 0.5 - 220, 60) end
  ui.toolWindow('mmcColorStudio', panelPos, vec2(440, 760), false, true, drawPanel)
  ui.popStyleVar(3)
  ui.popStyleColor(5)
end

--[[
  MMC Car Color Studio  -  CSP online script (client Lua)
  Body / Wheels / Interior tabs, per-part colors, metallic / sharpness / clear-coat sliders,
  coating presets, live 3D car preview, and online sync so everyone sees your colors.

  Install (AssettoServer): put this file in your plugin's lua folder (online script).
  No server-side code needed: sync uses CSP online events.

  Open / close panel:  F7  or the PAINT button on the left edge of the screen.

  FIRST THING TO DO FOR EACH CAR:
  Open the panel, click "MESH NAMES", find the real mesh names of your car (hood, doors...)
  and put them in CAR_OVERRIDES below. The "matched meshes" counter under the part buttons
  turns red when a part matches nothing (= nothing will change color).
]]

---------------------------------------------------------------------------
-- CONFIG  (edit this part per car)
---------------------------------------------------------------------------
local OPEN_KEY = ui.KeyIndex.F7
local DEBUG_INPUT = false   -- true = shows mouse position / hover state at the bottom of the panel

-- Mesh name patterns for each part. Comma-separated, * and ? wildcards.
-- (commas are wrapped in { } automatically, that is what CSP's mesh filter needs)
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

-- Example: CAR_OVERRIDES['lexus_lfa'] = { hood = 'Hood_Paint', doors = 'Door_FL,Door_FR,Door_RL,Door_RR' }
local CAR_OVERRIDES = {
  -- ['your_car_id'] = { hood = '...', doors = '...' },
}

-- Optional: force a specific original diffuse texture for DEFAULT / Stock.
-- Normally NOT needed: the script remembers each mesh's original texture and shading by itself.
-- ORIGINAL_TEX['carid'] = { hood = 'texture_filename.dds' }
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

-- "ALL" parts paint their children too
local GROUP_CHILDREN = {
  body   = { 'doors', 'fbumper', 'trunk', 'rbumper', 'hood' },
  intAll = { 'dash', 'seats' },
}

-- order used when re-applying everything (groups first, specific parts after)
local APPLY_ORDER = { 'body', 'intAll', 'rims', 'doors', 'fbumper', 'trunk', 'rbumper', 'hood', 'dash', 'seats' }

local PART_INDEX = {}
do
  local n = 0
  for _, t in ipairs(TABS) do for _, p in ipairs(t.parts) do n = n + 1; PART_INDEX[p[1]] = n end end
end
local PART_BY_INDEX = {}
for id, i in pairs(PART_INDEX) do PART_BY_INDEX[i] = id end

local COATINGS = {
  { 'Stock',    nil },
  { 'Matte',    { 5, 5, 0 } },
  { 'Satin',    { 25, 15, 30 } },
  { 'Glossy',   { 35, 40, 90 } },
  { 'Metallic', { 85, 45, 70 } },
  { 'Pearl',    { 60, 30, 100 } },
  { 'Chrome',   { 100, 100, 100 } },
}

-- preview camera presets (relative to the car: f = forward, s = sideways, u = up)
local ANGLES = {
  { name = 'Front 3/4', f = 4.6,  s = 2.4,  u = 0.9, fov = 34 },
  { name = 'Front',     f = 6.6,  s = 0,    u = 0.6, fov = 30 },
  { name = 'Side',      f = 0,    s = 6.4,  u = 0.5, fov = 32 },
  { name = 'Rear 3/4',  f = -4.6, s = -2.4, u = 0.9, fov = 34 },
  { name = 'Top',       f = 0.8,  s = 0,    u = 7.5, fov = 34, top = true },
}
local PART_ANGLE = {
  body = 1, doors = 3, fbumper = 2, trunk = 4, rbumper = 4, hood = 1,
  rims = 3, intAll = 5, dash = 5, seats = 5,
}

-- material props we remember per mesh so DEFAULT can really restore the original paint
local REMEMBER_PROPS = { 'ksDiffuse', 'ksAmbient', 'ksSpecular', 'ksSpecularEXP', 'fresnelEXP', 'fresnelMaxLevel', 'fresnelC' }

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
  bad     = rgbm(1.00, 0.40, 0.40, 1),
  good    = rgbm(0.45, 0.90, 0.55, 1),
  stage   = rgbm(0.02, 0.04, 0.09, 1),
}

local PANEL_W = 460

---------------------------------------------------------------------------
-- STATE
---------------------------------------------------------------------------
local carIndex0 = 0
local mine = {}              -- my settings [partId] = { r,g,b, met, sharp, clear, coat, custom }
local saved = {}             -- last confirmed copy of `mine` (X button reverts to this)
local remote = {}            -- remote[carIndex][partId] = settings (+ .applied flag)
local orig = {}              -- orig[carIndex] = { id = carID, [partId] = { {tex=..., props={...}}, ... } }
local uniqueDone = {}        -- materials already made unique
local panelOpen = false
local panelPos = nil
local panelH = 800
local curTab, curPart = 1, 'body'
local pickerColor = rgb(0.9, 0.4, 0.05)
local hexText = 'DC6B10'
local store = ac.storage { data = '' }
local uiTime = 0
local previewAngle = 1
local shot, shotFailed
local matchCache, matchCacheT = {}, -10
local meshNames, showMeshes = nil, false

local OFF = { r = 0, g = 0, b = 0, met = 0, sharp = 0, clear = 0, custom = false }

local function defaultSettings()
  return { r = 220, g = 107, b = 16, met = 44, sharp = 20, clear = 85, coat = 1, custom = false }
end

local function copy(t)
  if type(t) ~= 'table' then return t end
  local r = {}
  for k, v in pairs(t) do r[k] = copy(v) end
  return r
end

local function carID(idx) return ac.getCarID(idx) end

-- CSP mesh filters need { } around anything with commas
local function Q(s)
  if not s then return nil end
  s = s:gsub('^%s+', ''):gsub('%s+$', '')
  if s == '' then return nil end
  if s:find(',', 1, true) and s:sub(1, 1) ~= '{' then return '{ ' .. s .. ' }' end
  return s
end

local function meshQuery(idx, part)
  local o = CAR_OVERRIDES[carID(idx)]
  return Q((o and o[part]) or DEFAULT_MESHES[part])
end

local function getRoot(idx)
  local root = ac.findNodes('carRoot:' .. idx)
  if not root or #root == 0 then return nil end
  return root
end

local function getRefs(idx, part)
  local q = meshQuery(idx, part)
  if not q then return nil end
  local root = getRoot(idx)
  if not root then return nil end
  local refs = root:findMeshes(q)
  if not refs or #refs == 0 then return nil end
  return refs
end

---------------------------------------------------------------------------
-- APPLY COLORS TO A CAR
---------------------------------------------------------------------------
-- Remember original textures / shading of every part BEFORE the first change,
-- so DEFAULT can bring the real paint back (the old version could not).
local function ensureCaptured(idx)
  local id = carID(idx)
  local o = orig[idx]
  if o and o.id == id then return end
  if not getRoot(idx) then return end
  o = { id = id }
  orig[idx] = o
  for part in pairs(PART_INDEX) do
    local refs = getRefs(idx, part)
    if refs then
      local list = {}
      for i = 1, #refs do
        local e = { tex = refs:getTextureSlotFilename(i, 'txDiffuse'), props = {} }
        for _, p in ipairs(REMEMBER_PROPS) do
          if refs:getMaterialPropertyIndex(i, p) then e.props[p] = refs:getMaterialPropertyValue(i, p) end
        end
        list[i] = e
      end
      o[part] = list
    end
  end
end

local function restorePart(idx, part, refs)
  local forced = ORIGINAL_TEX[carID(idx)] and ORIGINAL_TEX[carID(idx)][part]
  if forced then refs:setMaterialTexture('txDiffuse', forced) end
  local list = orig[idx] and orig[idx][part]
  if not list then return end
  for i = 1, #refs do
    local e = list[i]
    if e then
      local r = refs:at(i)
      if not forced and e.tex and e.tex ~= '' then r:setMaterialTexture('txDiffuse', e.tex) end
      for p, v in pairs(e.props) do r:setMaterialProperty(p, v) end
    end
  end
end

-- returns true when the car + meshes were found (so the caller can retry later if not)
local function applyPart(idx, part, s)
  local refs = getRefs(idx, part)
  if not refs then return false end
  ensureCaptured(idx)

  local key = idx .. ':' .. part
  if not uniqueDone[key] then refs:ensureUniqueMaterials(); uniqueDone[key] = true end

  if not s or not s.custom then
    restorePart(idx, part, refs)
    return true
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
  return true
end

local function applyAll(idx, data)
  for _, part in ipairs(APPLY_ORDER) do
    if data[part] then applyPart(idx, part, data[part]) end
  end
end

local function reapplyMine() applyAll(carIndex0, mine) end

---------------------------------------------------------------------------
-- ONLINE SYNC
---------------------------------------------------------------------------
local colorEvent = ac.OnlineEvent({
  ac.StructItem.key('MMCColorStudio_v1'),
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
  local d = remote[sender.index] or {}
  remote[sender.index] = d
  d[part] = { r = m.r, g = m.g, b = m.b, met = m.met, sharp = m.sharp, clear = m.clear,
              custom = m.custom == 1, coat = 1, applied = false }
  -- try right away; if the car model is not ready yet, script.update retries every second
  d[part].applied = applyPart(sender.index, part, d[part])
end, { processPostponed = true })

local function sendPart(part, s)
  colorEvent {
    part = PART_INDEX[part], r = s.r, g = s.g, b = s.b,
    met = s.met, sharp = s.sharp, clear = s.clear, custom = s.custom and 1 or 0,
  }
end

local function sendAllMine()
  for part, s in pairs(mine) do
    if s.custom then sendPart(part, s) end
  end
end

-- late joiners: when somebody connects, forget stale data for that slot and resend ours
ac.onClientConnected(function(connectedIndex)
  if type(connectedIndex) == 'number' then
    remote[connectedIndex] = nil
    orig[connectedIndex] = nil
    for k in pairs(uniqueDone) do
      if k:match('^' .. connectedIndex .. ':') then uniqueDone[k] = nil end
    end
  end
  setTimeout(sendAllMine, 3)
end)

-- safety net: rebroadcast now and then so nobody stays uncolored
setInterval(function() if next(mine) then sendAllMine() end end, 30)

---------------------------------------------------------------------------
-- SAVE / LOAD
---------------------------------------------------------------------------
local function saveMine()
  local parts = {}
  for part, s in pairs(mine) do
    if s.custom then
      parts[#parts + 1] = string.format('%s,%d,%d,%d,%d,%d,%d,%d,%d', part, s.r, s.g, s.b, s.met, s.sharp, s.clear, s.coat or 1, 1)
    end
  end
  store.data = table.concat(parts, ';')
end

local function loadMine()
  mine = {}
  for chunk in string.gmatch(store.data or '', '[^;]+') do
    local p, r, g, b, met, sharp, clear, coat, custom = chunk:match('([^,]+),(%d+),(%d+),(%d+),(%d+),(%d+),(%d+),(%d+),(%d+)')
    if p and PART_INDEX[p] then
      mine[p] = { r = tonumber(r), g = tonumber(g), b = tonumber(b), met = tonumber(met), sharp = tonumber(sharp),
                  clear = tonumber(clear), coat = tonumber(coat), custom = custom == '1' }
    end
  end
  saved = copy(mine)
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

local function selectPart(part)
  curPart = part
  if PART_ANGLE[part] then previewAngle = PART_ANGLE[part] end
  syncPickerFromSettings()
end

local function commit(live)
  local s = cur()
  s.custom = true
  local kids = GROUP_CHILDREN[curPart]
  if kids then for _, k in ipairs(kids) do mine[k] = copy(s) end end
  applyPart(carIndex0, curPart, s)
  if kids then for _, k in ipairs(kids) do applyPart(carIndex0, k, mine[k]) end end
  if not live then
    for part, ps in pairs(mine) do if ps.custom then sendPart(part, ps) end end
    saveMine(); saved = copy(mine)
  end
end

local function resetPart(part)
  local list = { part }
  for _, k in ipairs(GROUP_CHILDREN[part] or {}) do list[#list + 1] = k end
  for _, p in ipairs(list) do
    mine[p] = nil
    applyPart(carIndex0, p, nil)
    sendPart(p, OFF)
  end
  reapplyMine()
  saveMine(); saved = copy(mine)
end

local function revertToSaved()
  mine = copy(saved)
  for part in pairs(PART_INDEX) do applyPart(carIndex0, part, mine[part]) end
  reapplyMine()
  syncPickerFromSettings()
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

-- row of chips that wraps to the next line instead of running off the panel
local function flowChips(items, iw, isActive, onClick)
  local x = 0
  for i, it in ipairs(items) do
    local w = ui.measureText(it.label).x + 22
    if i > 1 then
      if x + 4 + w <= iw then ui.sameLine(0, 4); x = x + 4 else x = 0 end
    end
    if chip(it.label, isActive(it, i), w) then onClick(it, i) end
    x = x + w
  end
end

local function matchCount(part)
  if uiTime - matchCacheT > 2 then matchCache = {}; matchCacheT = uiTime end
  local v = matchCache[part]
  if v == nil then
    local r = getRefs(carIndex0, part)
    v = r and #r or 0
    matchCache[part] = v
  end
  return v
end

local function loadMeshNames()
  meshNames = {}
  local root = getRoot(carIndex0)
  local all = root and root:findMeshes('*')
  if all then
    local seen = {}
    for i = 1, math.min(#all, 2000) do
      local n = all:name(i)
      if n and not seen[n] then seen[n] = true; meshNames[#meshNames + 1] = n end
    end
  end
  table.sort(meshNames)
end

---------------------------------------------------------------------------
-- 3D PREVIEW (renders your real car, so paint changes show instantly)
---------------------------------------------------------------------------
local function ensureShot()
  if shot or shotFailed then return end
  local ok, res = pcall(function()
    local ref = ac.findNodes('carRoot:' .. carIndex0)
    local s = ac.GeometryShot(ref, vec2(768, 384), 1, false, render.AntialiasingMode.CMAA)
    s:setClearColor(rgbm(0, 0, 0, 0)):setOpaqueAlphaFix(true):setTransparentPass(true):setClippingPlanes(0.3, 80)
    return s
  end)
  if ok then shot = res else shotFailed = true; ac.log('MMC preview failed: ' .. tostring(res)) end
end

local function drawPreview(iw)
  local size = vec2(iw, iw * 0.5)
  local c = ui.getCursor()
  ui.drawRectFilled(c, c + size, C.stage, 10)
  ensureShot()
  local drawn = false
  if shot then
    local ok = pcall(function()
      local car = ac.getCar(carIndex0)
      local a = ANGLES[previewAngle]
      local target = car.position + car.up * 0.5
      local cam = target + car.look * a.f + car.side * a.s + car.up * a.u
      shot:update(cam, (target - cam):normalize(), a.top and car.look or car.up, a.fov)
    end)
    if ok then ui.image(tostring(shot), size); drawn = true end
  end
  if not drawn then
    ui.dummy(size)
    ui.setCursor(c + vec2(12, 12))
    ui.pushStyleColor(ui.StyleColor.Text, C.dim)
    ui.text('Preview unavailable')
    ui.popStyleColor()
    ui.setCursor(c + vec2(0, size.y))
  end
end

---------------------------------------------------------------------------
-- THE PANEL
---------------------------------------------------------------------------
local function drawBody()
  local IW = ui.windowWidth() - 20
  local s = cur()
  local changed = false

  -- live preview + camera angle chips
  drawPreview(IW)
  ui.offsetCursorY(4)
  flowChips(ANGLES, IW, function(_, i) return previewAngle == i end, function(_, i) previewAngle = i end)

  -- tabs
  ui.offsetCursorY(6)
  local tabW = (IW - 8) / #TABS
  for i, t in ipairs(TABS) do
    if chip(t.name, curTab == i, tabW) then
      curTab = i; selectPart(t.parts[1][1]); s = cur()
    end
    if i < #TABS then ui.sameLine(0, 4) end
  end

  -- part chips
  ui.offsetCursorY(4)
  local parts = TABS[curTab].parts
  local items = {}
  for i, p in ipairs(parts) do items[i] = { id = p[1], label = p[2] } end
  flowChips(items, IW, function(it) return curPart == it.id end, function(it) selectPart(it.id); s = cur() end)

  -- how many meshes does this part actually match?
  local n = matchCount(curPart)
  ui.pushStyleColor(ui.StyleColor.Text, n > 0 and C.dim or C.bad)
  ui.text(n > 0 and string.format('matched meshes: %d', n)
          or 'matched meshes: 0 (wrong mesh names)')
  ui.popStyleColor()
  ui.pushStyleColor(ui.StyleColor.Text, C.dim)
  ui.text('car id: ' .. tostring(carID(carIndex0)))
  ui.popStyleColor()

  -- RGB sliders in one row
  section('Color')
  local sw = (IW - 8) / 3
  ui.setNextItemWidth(sw); local nr, c1 = ui.slider('##r', s.r, 0, 255, 'R: %.0f'); ui.sameLine(0, 4)
  ui.setNextItemWidth(sw); local ng, c2 = ui.slider('##g', s.g, 0, 255, 'G: %.0f'); ui.sameLine(0, 4)
  ui.setNextItemWidth(sw); local nb, c3 = ui.slider('##b', s.b, 0, 255, 'B: %.0f')
  if c1 or c2 or c3 then
    s.r, s.g, s.b = math.floor(nr), math.floor(ng), math.floor(nb)
    syncPickerFromSettings(); changed = true
  end

  -- hex + default
  ui.setNextItemWidth(110)
  local newHex, hexChanged = ui.inputText('##hex', hexText,
    ui.InputTextFlags.CharsHexadecimal + ui.InputTextFlags.CharsUppercase + ui.InputTextFlags.CharsNoBlank)
  if hexChanged then
    newHex = newHex:sub(1, 6)
    hexText = newHex
    if #newHex == 6 then
      s.r, s.g, s.b = tonumber(newHex:sub(1, 2), 16), tonumber(newHex:sub(3, 4), 16), tonumber(newHex:sub(5, 6), 16)
      pickerColor = rgb(s.r / 255, s.g / 255, s.b / 255); changed = true
    end
  end
  ui.sameLine(0, 6)
  if chip('DEFAULT', false) then
    resetPart(curPart)
    syncPickerFromSettings()
    s = cur(); changed = false
  end

  -- big picker
  ui.offsetCursorY(4)
  ui.setNextItemWidth(IW)
  if ui.colorPicker('##picker', pickerColor, ui.ColorPickerFlags.PickerHueBar + ui.ColorPickerFlags.NoAlpha
      + ui.ColorPickerFlags.NoSidePreview + ui.ColorPickerFlags.NoInputs + ui.ColorPickerFlags.NoLabel) then
    s.r, s.g, s.b = math.floor(pickerColor.r * 255 + 0.5), math.floor(pickerColor.g * 255 + 0.5), math.floor(pickerColor.b * 255 + 0.5)
    hexText = string.format('%02X%02X%02X', s.r, s.g, s.b); changed = true
  end

  -- material shading
  section('Material Shading')
  local v, ch
  ui.setNextItemWidth(IW); v, ch = ui.slider('##met', s.met, 0, 100, 'Metallic  %.0f%%')
  if ch then s.met = math.floor(v); changed = true; s.coat = 0 end
  ui.setNextItemWidth(IW); v, ch = ui.slider('##sharp', s.sharp, 0, 100, 'Sharpness  %.0f%%')
  if ch then s.sharp = math.floor(v); changed = true; s.coat = 0 end
  ui.setNextItemWidth(IW); v, ch = ui.slider('##clear', s.clear, 0, 100, 'Clear Coat  %.0f%%')
  if ch then s.clear = math.floor(v); changed = true; s.coat = 0 end

  -- coatings
  section('Coating')
  local coatItems = {}
  for i, c in ipairs(COATINGS) do coatItems[i] = { label = c[1], vals = c[2] } end
  flowChips(coatItems, IW, function(_, i) return s.coat == i end, function(it, i)
    s.coat = i
    if it.vals then s.met, s.sharp, s.clear = it.vals[1], it.vals[2], it.vals[3]
    else s.met, s.sharp, s.clear = 44, 20, 85 end   -- "Stock" shading values
    changed = true
  end)

  if changed then commit(true) end   -- live preview on my own car

  -- mesh name finder (to fill CAR_OVERRIDES)
  ui.offsetCursorY(10)
  if chip(showMeshes and 'HIDE MESH NAMES' or 'MESH NAMES', false) then
    showMeshes = not showMeshes
    if showMeshes then loadMeshNames() end
  end
  if showMeshes and meshNames then
    ui.sameLine(0, 4)
    if chip('COPY ALL', false) then
      ui.setClipboardText('CAR ID: ' .. tostring(carID(carIndex0)) .. '\n' .. table.concat(meshNames, '\n'))
    end
    ui.childWindow('##meshlist', vec2(IW, 150), true, ui.WindowFlags.None, function()
      for i = 1, math.min(#meshNames, 400) do ui.text(meshNames[i]) end
      if #meshNames > 400 then ui.text('... +' .. (#meshNames - 400) .. ' more (use COPY ALL)') end
    end)
  end

  if DEBUG_INPUT then
    local mp = ui.mousePos()
    ui.pushStyleColor(ui.StyleColor.Text, C.good)
    ui.text(string.format('mouse %.0f, %.0f  hovered: %s  down: %s', mp.x, mp.y,
      tostring(ui.windowHovered(ui.HoveredFlags.AnyWindow)), tostring(ui.mouseDown(ui.MouseButton.Left))))
    ui.popStyleColor()
  end
end

local function drawPanel()
  -- title bar: drag to move
  local titleCursor = ui.getCursor()
  ui.invisibleButton('##drag', vec2(ui.windowWidth() - 60, 28))
  if ui.itemActive() and ui.mouseDown(ui.MouseButton.Left) then
    panelPos = panelPos + ui.mouseDelta()
    local sz = ui.windowSize()
    panelPos.x = math.clamp(panelPos.x, 0, math.max(0, sz.x - PANEL_W))
    panelPos.y = math.clamp(panelPos.y, 0, math.max(0, sz.y - 60))
  end
  if ui.itemHovered() then ui.setMouseCursor(ui.MouseCursor.ResizeAll) end
  ui.setCursor(titleCursor)
  ui.pushFont(ui.Font.Title)
  ui.text('Pick New Color')
  ui.popFont()
  ui.sameLine(ui.windowWidth() - 36)
  if chip('X', false, 24) then revertToSaved(); panelOpen = false end
  ui.separator()

  -- scrollable body, fixed footer
  ui.childWindow('##body', vec2(ui.windowWidth() - 16, panelH - 135), false, ui.WindowFlags.None, drawBody)

  ui.offsetCursorY(6)
  if chip('DEFAULT ALL', false) then
    for part in pairs(PART_INDEX) do
      applyPart(carIndex0, part, nil)
      sendPart(part, OFF)
    end
    mine = {}; saveMine(); saved = {}; syncPickerFromSettings()
  end
  ui.sameLine(ui.windowWidth() - 118)
  if chip('CONFIRM', true, 100) then
    commit(false)           -- send ALL edited parts to everyone + save
    panelOpen = false
  end
end

---------------------------------------------------------------------------
-- MAIN
---------------------------------------------------------------------------
local firstRun = true
local retryT = 0

function script.update(dt)
  local car = ac.getCar(0)
  if not car then return end
  carIndex0 = car.index
  uiTime = uiTime + dt

  if firstRun then
    firstRun = false
    loadMine()
    -- wait a moment so the car model is fully loaded, then apply + broadcast
    setTimeout(function()
      reapplyMine(); sendAllMine(); syncPickerFromSettings()
    end, 3)
  end

  -- remote cars whose model was not ready when their colors arrived: retry once per second
  retryT = retryT + dt
  if retryT > 1 then
    retryT = 0
    for idx, d in pairs(remote) do
      for _, part in ipairs(APPLY_ORDER) do
        local s = d[part]
        if s and not s.applied then s.applied = applyPart(idx, part, s) end
      end
    end
  end

  if ui.keyboardButtonPressed(OPEN_KEY, false) then
    if panelOpen then revertToSaved() end
    panelOpen = not panelOpen
  end
end

function script.drawUI(dt)
  local screen = ui.windowSize()

  -- small paint button on the left edge (inputs = true so it can be clicked)
  ui.transparentWindow('mmcPaintBtn', vec2(8, screen.y * 0.45), vec2(64, 34), true, true, function()
    ui.pushStyleColor(ui.StyleColor.Button, C.accent)
    ui.pushStyleColor(ui.StyleColor.ButtonHovered, C.accentH)
    ui.pushStyleColor(ui.StyleColor.Text, rgbm(1, 1, 1, 1))
    if ui.button('PAINT', vec2(64, 34)) then
      if panelOpen then revertToSaved() end
      panelOpen = not panelOpen
    end
    ui.popStyleColor(3)
  end)

  if not panelOpen then return end

  -- never taller than the screen (the old fixed 760px panel put CONFIRM off-screen on small displays)
  panelH = math.clamp(screen.y - 40, 420, 900)
  if not panelPos then panelPos = vec2(screen.x * 0.5 - PANEL_W / 2, 20) end

  ui.pushStyleColor(ui.StyleColor.WindowBg, C.bg)
  ui.pushStyleColor(ui.StyleColor.FrameBg, C.panel)
  ui.pushStyleColor(ui.StyleColor.SliderGrab, C.accentH)
  ui.pushStyleColor(ui.StyleColor.SliderGrabActive, C.accent)
  ui.pushStyleColor(ui.StyleColor.Text, C.text)
  ui.pushStyleVar(ui.StyleVar.WindowRounding, 14)
  ui.pushStyleVar(ui.StyleVar.FrameRounding, 8)
  ui.pushStyleVar(ui.StyleVar.WindowPadding, vec2(12, 10))
  ui.toolWindow('mmcColorStudio', panelPos, vec2(PANEL_W, panelH), false, true, drawPanel)
  ui.popStyleVar(3)
  ui.popStyleColor(5)
end

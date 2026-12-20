--[[
  MMC Car Color Studio  -  CSP online script (client Lua)
  Body / Wheels / Interior tabs, per-part colors, metallic / sharpness / clear-coat sliders,
  coating presets, live 3D car preview, and online sync so everyone sees your colors.

  Install (AssettoServer): put this file in your plugin's lua folder (online script).
  No server-side code needed: sync uses CSP online events.

  Open / close panel:  F7  or the PAINT button on the left edge of the screen.

  NO PER-CAR SETUP NEEDED: parts (hood, doors, bumpers, trunk, rims, interior) are detected
  automatically from each car's mesh names. If a car uses odd names and a part is wrong,
  press MESH INFO / COPY INFO in the panel and add a fix to CAR_OVERRIDES for that car only.
]]

---------------------------------------------------------------------------
-- CONFIG  (edit this part per car)
---------------------------------------------------------------------------
local OPEN_KEY = ui.KeyIndex.F7
local DEBUG_INPUT = false   -- true = shows mouse position / hover state at the bottom of the panel

-- OPTIONAL, only for cars where auto-detection picks the wrong meshes.
-- Comma-separated names, * and ? wildcards, not case sensitive.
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
local showMeshes = false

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

local function getRoot(idx)
  local root = ac.findNodes('carRoot:' .. idx)
  if not root or #root == 0 then return nil end
  return root
end

---------------------------------------------------------------------------
-- MESH DATABASE  (finds every mesh of a car once, then detects parts by name - no per-car setup needed)
---------------------------------------------------------------------------
-- several ways to list all meshes; the first one that returns something wins
local ENUM_FILTERS = { '*', '?*', '{ * }', '{ lod:A }', '{ ?* }', '?' }

local meshDB = {}      -- meshDB[carIndex] = { id, all, names, low, sel, orig, uniq, tmp, filter }
local dbError = {}     -- dbError[carIndex] = text explaining why the list is empty

local function buildDB(idx)
  local id = carID(idx)
  local db = meshDB[idx]
  if db and db.id == id then return db end
  local root = getRoot(idx)
  if not root then dbError[idx] = 'car root node not found (carRoot:' .. idx .. ')'; return nil end
  local all, used
  for _, f in ipairs(ENUM_FILTERS) do
    local ok, r = pcall(function() return root:findMeshes(f) end)
    if ok and r and #r > 0 then all, used = r, f; break end
  end
  if not all then dbError[idx] = 'car root found, but no filter listed any mesh'; return nil end

  db = { id = id, all = all, filter = used, names = {}, low = {}, sel = {}, orig = {}, uniq = {},
         tmp = ac.emptySceneReference() }
  for i = 1, math.min(#all, 3000) do
    local n = all:name(i) or ''
    db.names[i] = n
    db.low[i] = n:lower()
    -- remember original texture + shading so DEFAULT can really restore the paint
    local e = { tex = all:getTextureSlotFilename(i, 'txDiffuse'), props = {} }
    for _, p in ipairs(REMEMBER_PROPS) do
      if all:getMaterialPropertyIndex(i, p) then e.props[p] = all:getMaterialPropertyValue(i, p) end
    end
    db.orig[i] = e
  end
  meshDB[idx] = db
  dbError[idx] = nil
  return db
end

-- name matching helpers (case-insensitive, plain text)
local function has(n, ...)
  for _, k in ipairs({ ... }) do if n:find(k, 1, true) then return true end end
  return false
end

local function hasList(n, list)
  for _, k in ipairs(list) do if n:find(k, 1, true) then return true end end
  return false
end

local NOT_PAINT = { 'glass', 'window', 'windscr', 'windsh', 'tyre', 'tire', 'brake', 'disc', 'disk', 'caliper',
  'light', 'lamp', 'lens', 'headl', 'taill', 'seat', 'dash', 'steer', 'cockpit', 'console', 'pedal', 'belt',
  'exhaust', 'plate', 'logo', 'badge', 'wiper', 'shadow', 'collider', 'dummy', 'driver', 'shifter', 'needle',
  'gauge', 'dial', 'display', 'blur', 'hub', 'suspens', 'engine', 'interior', 'carpet', 'floor', 'mirror_glass',
  'wheel', 'grill', 'vent', 'rubber', 'chrome_tip', 'undercar', 'underbody', 'sticker', 'decal' }

local function isRim(n)
  if has(n, 'tyre', 'tire', 'steer', 'brake', 'disc', 'disk', 'caliper', 'arch', 'well') then return false end
  return n:find('^rim') ~= nil or n:find('[_%.%- ]rim') ~= nil or n:find('rim$') ~= nil or has(n, 'wheel')
end
local function isInterior(n)
  return has(n, 'interior', 'dash', 'seat', 'steer', 'cockpit', 'console', 'doorcard', 'door_card', 'pedal')
      or n:find('^int[_%d]') ~= nil or n:find('[_%.%- ]int[_%d]') ~= nil
end

local AUTO = {
  hood    = function(n) return has(n, 'hood', 'bonnet', 'bonet') end,
  doors   = function(n) return has(n, 'door') and not has(n, 'card', 'int', 'handle', 'mirror', 'glass', 'window', 'lock') end,
  fbumper = function(n) return has(n, 'bump') and (has(n, 'front', '_f', 'frnt', 'fr_') or n:find('^f[_%d]') ~= nil) end,
  rbumper = function(n) return has(n, 'bump') and (has(n, 'rear', 'back', '_r', 'rr_') or n:find('^r[_%d]') ~= nil) end,
  trunk   = function(n) return has(n, 'trunk', 'boot', 'tailgate', 'hatch', 'decklid') end,
  rims    = isRim,
  dash    = function(n) return has(n, 'dash') end,
  seats   = function(n) return has(n, 'seat') end,
  intAll  = isInterior,
}

local function wildToLua(p)
  p = p:lower():gsub('%s+', '')
  p = p:gsub('[%^%$%(%)%%%.%[%]%+%-]', '%%%0'):gsub('%*', '.*'):gsub('%?', '.')
  return '^' .. p .. '$'
end


---------------------------------------------------------------------------
-- SHAPE-BASED DETECTION (used when names don't tell us what a mesh is)
--   rims   = meshes inside the car's wheel nodes that are smaller than the tyre
--   panels = classified by where their center sits on the car (front/rear, low/high, side)
---------------------------------------------------------------------------
local function geometry(db, idx)
  if db.geo then return db.geo end
  local geo = { lists = {}, info = 'not run' }
  db.geo = geo
  local ok, err = pcall(function()
    local root = getRoot(idx)
    local wn = root:findNodes('{ WHEEL_LF, WHEEL_RF, WHEEL_LR, WHEEL_RR }')
    if #wn == 0 then geo.info = 'no WHEEL_xx nodes found'; return end

    -- which db meshes live inside the wheel nodes
    local wm = wn:findMeshes(db.filter)
    local wheelSet, wheelList, maxR = {}, {}, 0
    for i = 1, #db.low do
      db.all:at(i, db.tmp)
      if db.tmp:countMatches(wm) > 0 then
        local _, r = db.all:boundingSphere(i)
        r = r or 0
        wheelSet[i] = true
        wheelList[#wheelList + 1] = { i = i, r = r }
        if r > maxR then maxR = r end
      end
    end
    local rims = {}
    for _, w in ipairs(wheelList) do
      local n = db.low[w.i]
      if w.r > 0.05 and w.r < maxR * 0.9 and not has(n, 'tyre', 'tire', 'brake', 'disc', 'disk', 'caliper') then
        rims[#rims + 1] = w.i
      end
    end
    geo.lists.rims = rims

    -- car axes from the wheel nodes: which way is "front"
    local lf, lr = root:findNodes('WHEEL_LF'), root:findNodes('WHEEL_LR')
    if #lf == 0 or #lr == 0 then geo.info = 'wheels: ' .. #rims .. ' rim meshes; no axle info for panels'; return end
    local pf, pr = lf:getPosition(), lr:getPosition()
    local lon, lat = 'z', 'x'
    if math.abs(pf.x - pr.x) > math.abs(pf.z - pr.z) then lon, lat = 'x', 'z' end
    local sign = (pf[lon] - pr[lon]) >= 0 and 1 or -1

    -- candidate body panels
    local cands = {}
    local L0, L1, H0, H1, W1 = 1e9, -1e9, 1e9, -1e9, 0
    for i = 1, #db.low do
      local n = db.low[i]
      if n ~= '' and not wheelSet[i] and not hasList(n, NOT_PAINT) and not isInterior(n) then
        local c, r = db.all:boundingSphere(i)
        if c and r and r > 0.04 then
          local l = c[lon] * sign
          cands[#cands + 1] = { i = i, l = l, y = c.y, w = math.abs(c[lat]), r = r }
          L0, L1 = math.min(L0, l - r), math.max(L1, l + r)
          H0, H1 = math.min(H0, c.y - r), math.max(H1, c.y + r)
          W1 = math.max(W1, math.abs(c[lat]) + r)
        end
      end
    end
    local len, hgt = L1 - L0, H1 - H0
    if #cands == 0 or len < 1 or hgt < 0.3 or W1 < 0.3 then geo.info = 'wheels ok; body shape unusable'; return end

    for _, k in ipairs({ 'fbumper', 'rbumper', 'hood', 'trunk', 'doors' }) do geo.lists[k] = {} end
    for _, m in ipairs(cands) do
      local u, v, w, size = (m.l - L0) / len, (m.y - H0) / hgt, m.w / W1, m.r / len
      local part
      if size < 0.42 then
        if u > 0.78 and v < 0.5 then part = 'fbumper'
        elseif u < 0.22 and v < 0.5 then part = 'rbumper'
        elseif u >= 0.5 and u <= 0.9 and v >= 0.45 and w < 0.65 then part = 'hood'
        elseif u <= 0.3 and v >= 0.5 and w < 0.65 then part = 'trunk'
        elseif u > 0.28 and u < 0.72 and w > 0.6 and v > 0.2 and v < 0.85 then part = 'doors' end
      end
      if part then local l = geo.lists[part]; l[#l + 1] = m.i end
    end
    geo.info = string.format('shape: %d candidate panels, axis %s%s', #cands, sign > 0 and '+' or '-', lon)
  end)
  if not ok then geo.info = 'shape detection error: ' .. tostring(err) end
  return geo
end

local function selectByOverride(db, spec)
  local pats = {}
  for tok in spec:gmatch('[^,]+') do pats[#pats + 1] = wildToLua(tok) end
  local out = {}
  for i, n in ipairs(db.low) do
    for _, p in ipairs(pats) do if n:find(p) then out[#out + 1] = i; break end end
  end
  return out
end

local function selectAuto(db, part, idx)
  local out = {}
  local srcLabel = 'name'
  local function add(fn) for i, n in ipairs(db.low) do if fn(n) then out[#out + 1] = i end end end
  if part == 'body' then
    local seen = {}
    for i, n in ipairs(db.low) do
      local paintish = has(n, 'body', 'carpaint', 'paint', 'shell', 'chassis', 'exterior', 'fender', 'wing', 'roof',
        'spoiler', 'skirt', 'diffuser', 'splitter', 'pillar', 'panel', 'quarter', 'sill')
        or AUTO.hood(n) or AUTO.doors(n) or AUTO.fbumper(n) or AUTO.rbumper(n) or AUTO.trunk(n)
      if paintish and not hasList(n, NOT_PAINT) then
        seen[i] = true; out[#out + 1] = i
      end
    end
    if #out == 0 then   -- fallback: every mesh that does not look like glass/tyre/interior/lights...
      for i, n in ipairs(db.low) do
        if n ~= '' and not hasList(n, NOT_PAINT) and not isInterior(n) then
          out[#out + 1] = i
        end
      end
    end
  elseif AUTO[part] then
    add(AUTO[part])
    if #out == 0 and (part == 'rims' or part == 'doors' or part == 'fbumper' or part == 'rbumper'
        or part == 'trunk' or part == 'hood') then
      local g = geometry(db, idx).lists[part]
      if g and #g > 0 then out = g; srcLabel = 'shape' end
    end
  end
  return out, srcLabel
end

-- meshes (as indices into db.all) that belong to a part
local function getSel(idx, part)
  local db = buildDB(idx)
  if not db then return nil end
  local list = db.sel[part]
  if not list then
    local o = CAR_OVERRIDES[carID(idx)]
    if o and o[part] then list = selectByOverride(db, o[part]); db.sel[part .. '_src'] = 'override'
    else local l, how = selectAuto(db, part, idx); list = l; db.sel[part .. '_src'] = how end
    db.sel[part] = list
  end
  return db, list
end

---------------------------------------------------------------------------
-- APPLY COLORS TO A CAR
---------------------------------------------------------------------------
-- returns true when the car + meshes were found (so the caller can retry later if not)
local function applyPart(idx, part, s)
  local db, list = getSel(idx, part)
  if not db then return false end
  local ref = db.tmp
  local forced = ORIGINAL_TEX[carID(idx)] and ORIGINAL_TEX[carID(idx)][part]

  local custom = s and s.custom
  local col, met, sharp, clear
  if custom then
    col = rgbm(s.r / 255, s.g / 255, s.b / 255, 1)
    met, sharp, clear = s.met / 100, s.sharp / 100, s.clear / 100
  end

  for _, i in ipairs(list) do
    db.all:at(i, ref)
    if not db.uniq[i] then ref:ensureUniqueMaterials(); db.uniq[i] = true end
    if not custom then
      local e = db.orig[i]
      local tex = forced or (e and e.tex)
      if tex and tex ~= '' then ref:setMaterialTexture('txDiffuse', tex) end
      if e then for p, v in pairs(e.props) do ref:setMaterialProperty(p, v) end end
    else
      ref:setMaterialTexture('txDiffuse', col)                                   -- solid paint color
      ref:setMaterialProperty('ksDiffuse', 0.55 * (1 - met * 0.6))
      ref:setMaterialProperty('ksAmbient', 0.35)
      ref:setMaterialProperty('ksSpecular', 0.15 + met * 1.1)                    -- metallic
      ref:setMaterialProperty('ksSpecularEXP', 10 + sharp * 390)                  -- sharpness
      ref:setMaterialProperty('fresnelEXP', 2 + clear * 6)                        -- clear coat
      ref:setMaterialProperty('fresnelMaxLevel', 0.1 + clear * 0.9)
      ref:setMaterialProperty('fresnelC', 0.05 + clear * 0.15)
    end
  end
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
    meshDB[connectedIndex] = nil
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
  local db, list = getSel(carIndex0, part)
  if not db then return 0, nil end
  return #list, db.sel[part .. '_src']
end

local function diagnostics()
  local lines = { 'CAR ID: ' .. tostring(carID(carIndex0)) }
  local db = buildDB(carIndex0)
  if not db then
    lines[#lines + 1] = 'PROBLEM: ' .. tostring(dbError[carIndex0] or 'unknown')
  else
    lines[#lines + 1] = 'mesh list filter that worked: ' .. db.filter
    lines[#lines + 1] = 'meshes: ' .. #db.names
    local det = {}
    for _, part in ipairs(APPLY_ORDER) do
      local _, list = getSel(carIndex0, part)
      det[#det + 1] = part .. '=' .. (list and #list or 0)
    end
    lines[#lines + 1] = 'detected: ' .. table.concat(det, ' ')
    lines[#lines + 1] = 'shape detection: ' .. tostring(geometry(db, carIndex0).info)
    lines[#lines + 1] = '--- mesh names ---'
    for _, n in ipairs(db.names) do lines[#lines + 1] = n end
  end
  return table.concat(lines, '\n')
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
  local n, how = matchCount(curPart)
  ui.pushStyleColor(ui.StyleColor.Text, n > 0 and C.dim or C.bad)
  ui.text(n > 0 and string.format('meshes found: %d (%s)', n, how or '?')
          or 'meshes found: 0  (press MESH INFO below)')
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

  -- diagnostics: shows what the script found on this car, and copies it for support
  ui.offsetCursorY(10)
  if chip(showMeshes and 'HIDE MESH INFO' or 'MESH INFO', false) then showMeshes = not showMeshes end
  ui.sameLine(0, 4)
  if chip('COPY INFO', false) then ui.setClipboardText(diagnostics()) end
  if showMeshes then
    local db = buildDB(carIndex0)
    ui.pushStyleColor(ui.StyleColor.Text, db and C.good or C.bad)
    ui.textWrapped(db and string.format('%d meshes found (filter "%s")', #db.names, db.filter)
                      or ('PROBLEM: ' .. tostring(dbError[carIndex0] or 'unknown')))
    ui.popStyleColor()
    if db then
      ui.childWindow('##meshlist', vec2(IW, 150), true, ui.WindowFlags.None, function()
        for i = 1, math.min(#db.names, 400) do ui.text(db.names[i]) end
      end)
    end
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

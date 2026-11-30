local _, KP = ...

local Fights = {}
KP.Fights = Fights

local CLOSE_AFTER = 2
local OPENER = 2
local REST_MAX = 120
local RULE = 3
local MANA = 0
local PLACES = { party = "dungeon", raid = "raid" }
local METERED = { "spells", "heals", "over", "absorbs", "hurt" }

local fight
local started = 0
local lastEnd
local opening = {}
local manaSeen = {}

local function Add(map, key, n) map[key] = (map[key] or 0) + n end
local function Round(n) return math.floor(n + 0.5) end
local function Tenths(n) return ("%.1f"):format(n) end

local function Number(v)
  if KP.Readable(v) and type(v) == "number" then return v end
end
local function Table(v)
  if KP.Readable(v) and type(v) == "table" then return v end
end

local function Mana()
  if (Number(UnitPowerMax("player", MANA)) or 0) > 0 then return Number(UnitPower("player", MANA)) end
end

local function ManaBefore(start)
  local mana
  for _, seen in ipairs(manaSeen) do
    if seen.at < start - OPENER then mana = seen.mana end
  end
  return mana
end

local function Bucket(level, key)
  local levels = KorkronPlannerCharDB.fights
  levels[level] = levels[level] or {}
  levels[level][key] = levels[level][key] or { fights = 0, sec = 0, rested = 0, rest = 0, mana = 0, before = 0,
    after = 0, metered = 0, msec = 0, mdur = 0, dealt = 0, taken = 0, enemy = 0, spells = {}, heals = {}, over = {},
    absorbs = {}, hurt = {}, casts = {}, out = {}, inn = {} }
  return levels[level][key]
end

local function Gear()
  return ("%d:%d:%d"):format(Number(GetShapeshiftFormID()) or 0, Number(GetInventoryItemID("player", 16)) or 0,
    Number(GetInventoryItemID("player", 17)) or 0)
end

local function Where()
  local inside, place = IsInInstance()
  if inside then return PLACES[KP.Text(place)] end
  return IsInGroup() and "group" or "alone"
end

local function EnemyKey(id)
  return ("%s:%s:%d:%s"):format(fight.gear, id, Number(UnitLevel("target")) or 0,
    ((KP.Text(UnitClassification("target")) or ""):gsub("%W", "")))
end

local function Enemy()
  local foe = UnitCanAttack("player", "target")
  if not KP.Readable(foe) or not foe then return nil end
  local guid = KP.Text(UnitGUID("target"))
  if not guid then
    fight.first = fight.first or EnemyKey(0)
    return nil
  end
  local key = fight.keys[guid]
  if key == nil then
    local kind, id = guid:match("^(%a+)%-%d+%-%d+%-%d+%-%d+%-(%d+)%-")
    key = false
    if kind == "Creature" or kind == "Vehicle" then
      key = EnemyKey(id)
      fight.enemies = fight.enemies + 1
      if not fight.first then fight.first, fight.creature = key, tonumber(id) end
    else
      fight.pvp = true
    end
    fight.keys[guid] = key
  end
  return key or nil
end

KP:On("PLAYER_REGEN_DISABLED", function()
  started = started + 1
  fight = nil
  local now, opener = GetTime(), opening
  opening = {}
  local level, where = Number(UnitLevel("player")), Where()
  if not level or not where or not KorkronPlannerDB.share then return end
  fight = { id = started, start = now, level = level, where = where, gear = Gear(), keys = {}, enemies = 0, casts = {},
    inn = {}, out = {}, before = ManaBefore(now) }
  if lastEnd and now - lastEnd <= REST_MAX then fight.rest = now - lastEnd end
  for _, cast in ipairs(opener) do
    if cast.at >= now - OPENER then Add(fight.casts, cast.spell, 1) end
  end
end)

KP:On("UNIT_COMBAT", function(unit, kind, mark)
  if not fight or not KP.Readable(unit) or (unit ~= "target" and unit ~= "player") then return end
  kind, mark = KP.Text(kind), KP.Text(mark) or ""
  if not kind then return end
  local outcome = kind:gsub("[^%w_]", "")
  if mark ~= "" then outcome = outcome .. "." .. mark:gsub("[^%w_]", "") end
  if unit == "player" then
    Add(fight.inn, outcome, 1)
    return
  end
  local key = Enemy()
  if key and fight.where == "alone" then
    fight.out[key] = fight.out[key] or {}
    Add(fight.out[key], outcome, 1)
  end
end)

KP:On("UNIT_SPELLCAST_SUCCEEDED", function(unit, _, spellID)
  if not KP.Readable(unit) or unit ~= "player" then return end
  spellID = Number(spellID)
  if not spellID then return end
  if fight then
    Add(fight.casts, spellID, 1)
  elseif not InCombatLockdown() then
    local now = GetTime()
    while opening[1] and opening[1].at < now - OPENER do table.remove(opening, 1) end
    opening[#opening + 1] = { at = now, spell = spellID }
  end
end)

local function ManaChanged(power)
  if not KP.Readable(power) or power ~= "MANA" then return end
  local mana = Mana()
  if not mana then return end
  local now = GetTime()
  while manaSeen[2] and manaSeen[2].at < now - OPENER do table.remove(manaSeen, 1) end
  manaSeen[#manaSeen + 1] = { at = now, mana = mana }
end

local power = CreateFrame("Frame")
power:RegisterUnitEvent("UNIT_POWER_UPDATE", "player")
power:SetScript("OnEvent", function(_, _, _, kind) KP.Safe(ManaChanged, kind) end)

local function Source(kind)
  return Table(C_DamageMeter.GetCombatSessionSourceFromType(Enum.DamageMeterSessionType.Current, kind,
    UnitGUID("player")))
end

local function BySpell(source, amounts, overs)
  for _, spell in ipairs(Table(source.combatSpells) or {}) do
    spell = Table(spell)
    local id, amount = spell and Number(spell.spellID), spell and Number(spell.totalAmount)
    if id and amount then
      Add(amounts, id, amount)
      local over = overs and Number(spell.overkillAmount)
      if over and over > 0 then Add(overs, id, over) end
    end
  end
end

local function Metered(done, won)
  local kinds, current = Enum.DamageMeterType, Enum.DamageMeterSessionType.Current
  local seconds = Number(C_DamageMeter.GetSessionDurationSeconds(current))
  if not seconds or seconds < done.sec - 1 or seconds > done.sec + 4 then return nil end
  local dealt, healed = Source(kinds.DamageDone), Source(kinds.HealingDone)
  local shields, hurt = Source(kinds.Absorbs), Source(kinds.DamageTaken)
  if not (dealt and healed and shields and hurt) then return nil end
  local meter = { seconds = seconds, dealt = Number(dealt.totalAmount) or 0, taken = Number(hurt.totalAmount) or 0,
    enemy = 0, spells = {}, heals = {}, over = {}, absorbs = {}, hurt = {} }
  BySpell(dealt, meter.spells)
  BySpell(healed, meter.heals, meter.over)
  BySpell(shields, meter.absorbs)
  BySpell(hurt, meter.hurt)
  if won then
    local session = Table(C_DamageMeter.GetCombatSessionFromType(current, kinds.EnemyDamageTaken))
    local enemies = session and Table(session.combatSources)
    local enemy = enemies and #enemies == 1 and Table(enemies[1])
    if not enemy or Number(enemy.sourceCreatureID) ~= done.creature then return nil end
    meter.enemy = Number(enemy.totalAmount) or 0
  end
  return meter
end

local function Won(done)
  local dead, guid = UnitIsDeadOrGhost("player"), KP.Text(UnitGUID("target"))
  if not KP.Readable(dead) or dead or not done.keys[guid] then return false end
  local killed = UnitIsDead("target")
  return KP.Readable(killed) and killed
end

local function Kind(done)
  if done.where ~= "alone" then return done.where end
  if done.enemies > 1 then return "more" end
  if done.enemies == 1 and (done.won or Won(done)) then return "won" end
  return "other"
end

local function Close(done)
  local kind = Kind(done)
  local b = Bucket(done.level, kind .. ":" .. (done.first or done.gear .. ":0:0:"))
  b.fights, b.sec = b.fights + 1, b.sec + done.sec
  if done.rest then b.rested, b.rest = b.rested + 1, b.rest + done.rest end
  for id, n in pairs(done.casts) do Add(b.casts, id, n) end
  for outcome, n in pairs(done.inn) do Add(b.inn, outcome, n) end
  for key, outcomes in pairs(done.out) do
    local enemy = Bucket(done.level, kind .. ":" .. key)
    for outcome, n in pairs(outcomes) do Add(enemy.out, outcome, n) end
  end
  if started ~= done.id or InCombatLockdown() then return end
  local after = Mana()
  if done.before and after then b.mana, b.before, b.after = b.mana + 1, b.before + done.before, b.after + after end
  local meter = Metered(done, kind == "won")
  if not meter then return end
  b.metered, b.msec, b.mdur = b.metered + 1, b.msec + done.sec, b.mdur + meter.seconds
  b.dealt, b.taken, b.enemy = b.dealt + meter.dealt, b.taken + meter.taken, b.enemy + meter.enemy
  for _, name in ipairs(METERED) do
    for id, amount in pairs(meter[name]) do Add(b[name], id, amount) end
  end
end

KP:On("PLAYER_REGEN_ENABLED", function()
  local done = fight
  fight = nil
  if not done or done.pvp or not (done.first or next(done.casts)) then return end
  local now = GetTime()
  done.sec, lastEnd = now - done.start, now
  done.won = done.where == "alone" and Won(done)
  KP.After(CLOSE_AFTER, function() Close(done) end)
end)

local function Sorted(map)
  local keys = {}
  for key in pairs(map) do keys[#keys + 1] = key end
  table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
  return keys
end

local function Map(map)
  local parts = {}
  for i, key in ipairs(Sorted(map)) do parts[i] = ("%s:%d"):format(key, Round(map[key])) end
  return table.concat(parts, ",")
end

function Fights.Flush(upTo)
  local _, class = UnitClass("player")
  local build = KorkronPlannerCharDB.build
  for _, level in ipairs(Sorted(KorkronPlannerCharDB.fights)) do
    if level <= upTo then
      local buckets = KorkronPlannerCharDB.fights[level]
      local fields = { "F" .. RULE, KP.Check.Version(), class, level, KP.Text(UnitGUID("player")) or "", build and build.key or "" }
      for _, key in ipairs(Sorted(buckets)) do
        local b = buckets[key]
        fields[#fields + 1] = table.concat({ key, b.fights, Tenths(b.sec), b.rested, Tenths(b.rest), b.mana,
          Round(b.before), Round(b.after), b.metered, Tenths(b.msec), Tenths(b.mdur), Round(b.dealt), Round(b.taken),
          Round(b.enemy), Map(b.spells), Map(b.heals), Map(b.over), Map(b.absorbs), Map(b.hurt), Map(b.casts),
          Map(b.out), Map(b.inn) }, "|")
      end
      KorkronPlannerCharDB.fights[level] = nil
      KP.Check.Add(table.concat(fields, "~"))
    end
  end
end

KP:On("PLAYER_LOGIN", function()
  if KorkronPlannerCharDB.fightsRule ~= RULE then
    KorkronPlannerCharDB.fights, KorkronPlannerCharDB.fightsRule = {}, RULE
  end
  Fights.Flush(math.huge)
end)
KP:On("PLAYER_LEVEL_UP", function(level)
  level = Number(level)
  if level then Fights.Flush(level - 1) end
end)

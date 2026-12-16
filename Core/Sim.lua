local _, KP = ...

local Sim = {}
KP.Sim = Sim

local DATA = KP.SimData.WARRIOR
local RULES = KP.SimData.rules

local function Data(ctx)
  return KP.SimData[ctx.class or "WARRIOR"]
end

function Sim.Knows(class)
  return KP.SimData[class] ~= nil
end

local function Clamp(diff) return math.max(0, math.min(3, diff)) end

local function MobDps(level)
  return math.max(math.min(level - 4, 21), 0.014 * level * level + 0.35 * level)
end

local function Formula(level)
  return (level < 20 and 0.9 or 1) * level * level + 12 * level
end

local function HealthFrom(points, level)
  local first, last = points[1], points[#points]
  if level <= first[1] then return Formula(level) * first[2] / Formula(first[1]) end
  if level >= last[1] then return Formula(level) * last[2] / Formula(last[1]) end
  for i = 2, #points do
    local l1, h1 = points[i][1], points[i][2]
    if l1 >= level then
      local l0, h0 = points[i - 1][1], points[i - 1][2]
      return h0 + (h1 - h0) * (level - l0) / (l1 - l0)
    end
  end
end

local function MobArmor(level)
  local points = RULES.mobArmor
  if level <= points[1][1] then return points[1][2] * level / points[1][1] end
  for i = 2, #points do
    local l1, a1 = points[i][1], points[i][2]
    if l1 >= level then
      local l0, a0 = points[i - 1][1], points[i - 1][2]
      return a0 + (a1 - a0) * (level - l0) / (l1 - l0)
    end
  end
  return points[#points][2]
end

local function Round(v) return math.floor(v + 0.5) end

function Sim.Targets(level)
  local armor, higher = Round(MobArmor(level)), Round(MobArmor(level + 3))
  return {
    same = { diff = 0, armor = armor, health = HealthFrom(RULES.mobHealth, level), hitMult = 1 },
    elite = { diff = 0, armor = armor, health = HealthFrom(RULES.eliteHealth, level), hitMult = RULES.eliteHit, ownSunder = true },
    elite3 = { diff = 3, armor = higher, health = HealthFrom(RULES.eliteHealth, level + 3), hitMult = RULES.eliteHit, ownSunder = true },
  }
end

local talentIndex = {}
local function TalentText(ctx, name)
  local class = ctx.class or "WARRIOR"
  if not talentIndex[class] then
    talentIndex[class] = {}
    for _, t in ipairs(KP.Talents[class]) do talentIndex[class][t.name] = t end
  end
  local rank = ctx.ranks[name]
  local t = talentIndex[class][name]
  return rank and rank > 0 and t and t.desc[rank] or nil
end

local function TalentNumber(ctx, name, pattern)
  local text = TalentText(ctx, name)
  return text and tonumber(text:match(pattern)) or 0
end

local function HasTalent(ctx, name)
  return (ctx.ranks[name] or 0) > 0
end

local function TalentValue(ctx, name)
  local rank = ctx.ranks[name] or 0
  return rank > 0 and DATA.values[name][rank] or 0
end

local function NeedsMet(needs, sheet)
  if not needs then return true end
  if needs.shield then return sheet.shield end
  if needs.offHand and not sheet.oh then return false end
  for _, key in ipairs({ "mh", "oh", "rg" }) do
    local w = sheet[key]
    if w and needs.weapons[w.subclass] then return true end
  end
  return false
end

local function TalentEffects(ctx)
  local data = Data(ctx)
  local sheet, stance = ctx.sheet, data.stances[ctx.stance]
  local out = { dmgPct = stance.damage, damageTaken = sheet.damageTaken + stance.taken, offhandPct = 0, armorIgnore = 0,
    extraAttack = 0, offhandHit = 0, mods = {}, threatMult = 1 + stance.threat / 100 }
  local function AddMods(mods)
    for _, m in ipairs(mods or {}) do
      local ability = out.mods[m[1]] or { flat = {}, pct = {} }
      out.mods[m[1]] = ability
      local kind = m[3] and ability.pct or ability.flat
      kind[m[2]] = (kind[m[2]] or 0) + m[4]
    end
  end
  local function More(pct, by) return ((1 + pct / 100) * (1 + by / 100) - 1) * 100 end
  local function Add(effect)
    out.dmgPct = More(out.dmgPct, effect.dmgPct or 0)
    out.damageTaken = out.damageTaken + (effect.damageTaken or 0)
    out.offhandPct = out.offhandPct + (effect.offhandPct or 0)
    out.armorIgnore = out.armorIgnore + (effect.armorIgnore or 0)
    out.extraAttack = out.extraAttack + (effect.extraAttack or 0)
    out.offhandHit = out.offhandHit + (effect.offhandHit or 0)
    if ctx.beingHit then out.dmgPct = More(out.dmgPct, effect.dmgPctHit or 0) end
    AddMods(effect.mods)
  end
  AddMods((data.racials[sheet.race] or {}).mods)
  for name, rank in pairs(ctx.ranks) do
    local t = rank > 0 and data.talents[name]
    if t and NeedsMet(t.needs, sheet) then
      local effect = t.ranks[rank] or {}
      Add(effect)
      if effect.threatPct and (not t.stances or t.stances[ctx.stance]) then
        out.threatMult = out.threatMult * (1 + effect.threatPct / 100)
      end
      local bySubclass = t.bySubclass and sheet.mh and t.bySubclass[rank]
      if bySubclass then Add(bySubclass[sheet.mh.subclass] or {}) end
    end
  end
  return out
end

local function BookRank(name, level, data)
  local best
  for _, r in ipairs((data or DATA).book[name].ranks) do
    if (r.level or 1) <= level then best = r end
  end
  return best
end

local function OwnSunder(ctx)
  local rank = ctx.target.ownSunder and (ctx.class or "WARRIOR") == "WARRIOR" and BookRank("Sunder Armor", ctx.level)
  if not rank then return nil end
  local T = ctx.fightSec or RULES.longFight
  local stacks = math.min(RULES.sunderStacks, math.ceil(T / 1.5))
  local uses = stacks + math.max(0, T - (stacks - 1) * 1.5) / (rank.durMs / 1000)
  local cost = rank.cost / 10 - TalentNumber(ctx, "Improved Sunder Armor", "by (%d+)")
  return { perStack = rank.armor, stacks = stacks, share = 1.5 / T, ragePerSec = uses * cost / T }
end

function Sim.CountsSunder(ctx)
  return OwnSunder(ctx) ~= nil
end

local function Mitigation(ctx, tal)
  local function Reduction(stacks, perStack)
    local armor = math.max(0, ctx.target.armor - stacks * perStack) * (1 - tal.armorIgnore / 100)
    return math.min(0.75, armor / (armor + 400 + 85 * ctx.level))
  end
  local own = OwnSunder(ctx)
  if not own then return Reduction(0, 0) end
  local total, left = 0, 1
  for k = 1, own.stacks - 1 do
    total = total + own.share * Reduction(k, own.perStack)
    left = left - own.share
  end
  return total + left * Reduction(own.stacks, own.perStack)
end

local function CritSuppression(ctx) return Clamp(ctx.target.diff) end

local function AttackTable(ctx, kind, moreMiss)
  local d, sheet = Clamp(ctx.target.diff), ctx.sheet
  if kind == "magic" then
    return { miss = math.max(1, RULES.spellMiss[d + 1] - sheet.spellHit), dodge = 0, parry = 0 }
  end
  return { miss = math.max(0, RULES.meleeMiss[d + 1] + (moreMiss or 0) - sheet.hit), dodge = math.max(0, 5 + d * 0.5 - sheet.expertise),
    parry = ctx.beingHit and math.max(0, RULES.meleeParry[d + 1] - sheet.expertise) or 0 }
end

function Sim.HitCaps(target)
  local d = Clamp(target.diff)
  local melee = RULES.meleeMiss[d + 1]
  return { melee = melee, dualWhite = melee + RULES.dualWieldMiss, spell = RULES.spellMiss[d + 1] - 1 }
end

local function WhiteHits(ctx, tal)
  local sheet, out = ctx.sheet, {}
  local d = Clamp(ctx.target.diff)
  local dual = sheet.mh and sheet.oh
  local mit = Mitigation(ctx, tal)
  local suppress = CritSuppression(ctx)
  local c = math.max(0, sheet.crit - suppress) / 100
  local haste = TalentValue(ctx, "Flurry") * (1 - (1 - c) ^ 4)
  local deepRate = sheet.mh and TalentValue(ctx, "Deep Wounds") / 100 or 0
  local function Swing(item, label, mult)
    local apBonus = (sheet.ap / 14) * item.speed
    local scale = mult * (1 + tal.dmgPct / 100) * (1 - mit)
    local avg = ((item.min + apBonus) * scale + (item.max + apBonus) * scale) / 2
    local t = AttackTable(ctx, "melee", (dual and RULES.dualWieldMiss or 0) - (label == "Off hand" and tal.offhandHit or 0))
    local miss = t.miss
    local glance = RULES.glanceChance[d + 1]
    local crit = math.max(0, math.min(sheet.crit - suppress, 100 - miss - t.dodge - t.parry - glance))
    local hit = math.max(0, 100 - miss - t.dodge - t.parry - glance - crit)
    local perSwing = avg * (hit + crit * 2 + glance * RULES.glanceDamage[d + 1]) / 100
    local effSpeed = item.speed / ((1 + haste / 100) * (1 + sheet.meleeHaste / 100))
    local swings = label == "Main hand" and 1 + tal.extraAttack or 1
    local deepWounds = deepRate * (item.min + item.max) / 2 * (crit / 100) * swings / effSpeed
    table.insert(out, { label = label, twoHand = item.twoHand, avg = avg, speed = item.speed, effSpeed = effSpeed, perSwing = perSwing,
      dps = perSwing * swings / effSpeed, miss = miss, dodge = t.dodge, parry = t.parry, glance = glance, crit = crit, hit = hit,
      deepWounds = deepWounds })
  end
  if sheet.mh then Swing(sheet.mh, "Main hand", 1) end
  if sheet.oh then Swing(sheet.oh, "Off hand", 0.5 * (1 + tal.offhandPct / 100)) end
  return out
end

local function PickRank(ability, level)
  local best
  for _, r in ipairs(ability.ranks) do
    if r.level <= level and (not best or r.level >= best.level) then best = r end
  end
  return best
end

local function EffectValue(e, rank, level)
  local L = rank.maxLevel and rank.maxLevel > 0 and math.min(level, rank.maxLevel) or level
  return e.base + (e.perLevel or 0) * math.max(0, L - rank.spellLevel)
end

local function NormalSpeed(item)
  if item.twoHand then return RULES.normalSpeed.twoHand end
  if item.subclass == 15 then return RULES.normalSpeed.dagger end
  return RULES.normalSpeed.oneHand
end

local ONE_TARGET = { [5] = true, [6] = true, [21] = true, [25] = true, [45] = true, [57] = true, [77] = true }
local function TargetsHit(e, rank, n)
  if n <= 1 or e.target == 1 then return 1, 1 end
  if ONE_TARGET[e.target] then
    if not (e.chain and e.chain > 1) then return 1, 1 end
    local hits, amp, mult = math.min(n, e.chain), e.chainAmp or 1, 0
    for k = 0, hits - 1 do mult = mult + amp ^ k end
    return hits, mult
  end
  local hits = math.min(n, rank.maxTargets or n)
  return hits, hits
end

local function EffectDamage(name, rank, ctx, durMs, hand, n)
  local sheet = ctx.sheet
  local ap, item = sheet.ap, hand == "offHand" and sheet.oh or sheet.mh
  local out = { dmin = 0, dmax = 0, dot = 0, ticks = 0, hasDirect = false, hits = 1 }
  local weapon, flat, wpct, wMult = nil, 0, 1, 1
  local textBonus = (not RULES.apDummy[name] and rank.textAP or 0) * ap
  for _, e in ipairs(rank.effects) do
    local isDamage = e.effect == 2 or e.effect == 17 or e.effect == 31 or e.effect == 58 or e.effect == 121 or
      (e.effect == 6 and (e.aura == 3 or e.aura == 53))
    if not (isDamage and e.target == 1) then
      local v = EffectValue(e, rank, ctx.level)
      local spread = (e.variance or 0) / 2
      local hits, m = TargetsHit(e, rank, n)
      local perCombo = (e.perResource or 0) * RULES.comboPoints
      if e.effect == 17 or e.effect == 58 or e.effect == 121 then
        local speed = e.effect == 121 and NormalSpeed(item) or item.speed
        weapon = { min = item.min + (ap / 14) * speed, max = item.max + (ap / 14) * speed }
        flat = flat + v
        out.hasDirect = true
        wMult, out.hits = math.max(wMult, m), math.max(out.hits, hits)
      elseif e.effect == 31 then
        wpct = wpct * v / 100
        weapon = weapon or { min = item.min + (ap / 14) * item.speed, max = item.max + (ap / 14) * item.speed }
        out.hasDirect = true
        wMult, out.hits = math.max(wMult, m), math.max(out.hits, hits)
      elseif e.effect == 2 then
        local bonus = (e.apCoef or 0) * ap + (RULES.unshownAp[name] or 0) * ap + (RULES.blockValueShare[name] or 0) * sheet.blockValue +
          (name == "Eviscerate" and ap * RULES.eviscerateApPerPoint * RULES.comboPoints or 0) + ((e.apCoef or 0) ~= 0 and 0 or textBonus)
        textBonus = 0
        out.dmin = out.dmin + (v * (1 - spread) + perCombo + bonus) * m
        out.dmax = out.dmax + (v * (1 + spread) + perCombo + bonus) * m
        out.hasDirect = true
        out.hits = math.max(out.hits, hits)
      elseif e.effect == 3 then
        if RULES.apDummy[name] == e.i then
          out.dmin = out.dmin + ap * v / 100 * m
          out.dmax = out.dmax + ap * v / 100 * m
          out.hasDirect = true
        elseif name == "Execute" and e.i == 0 then
          out.dmin = out.dmin + v
          out.dmax = out.dmax + v
          out.hasDirect = true
        end
      elseif e.effect == 6 and (e.aura == 3 or e.aura == 53) then
        local dur = durMs + (perCombo ~= 0 and (RULES.longerPerPoint[name] or 0) * RULES.comboPoints or 0)
        local ticks = (e.period or 0) > 0 and math.floor(dur / e.period) or 0
        out.ticks = math.max(out.ticks, ticks)
        out.dot = out.dot + ticks * (v + perCombo + (RULES.unshownApPerTick[name] or 0) * ap) * m
        out.hits = math.max(out.hits, hits)
      end
    end
  end
  if weapon then
    out.dmin = out.dmin + (weapon.min + flat) * wpct * wMult
    out.dmax = out.dmax + (weapon.max + flat) * wpct * wMult
  end
  return out
end

local NO_MODS = { flat = {}, pct = {} }

local function Ability(ctx, tal, name, n)
  local data = Data(ctx)
  local ability = data.abilities[name]
  if ability.talent and not HasTalent(ctx, ability.talent) then return nil end
  local rank = PickRank(ability, ctx.level)
  if not rank then return nil end
  if ability.needsShield and not ctx.sheet.shield then return nil end
  if ability.weapons and not ability.weapons[ctx.sheet.mh.subclass] then return nil end
  if ability.stances and not ability.stances[ctx.stance] then return nil end
  if ability.offHand and not ctx.sheet.oh then return nil end
  local mods = tal.mods[name] or NO_MODS
  local function Flat(op) return mods.flat[op] or 0 end
  local function Pct(op) return mods.pct[op] or 0 end
  local durMs = math.max(0, (rank.durMs + Flat(1)) * (1 + Pct(1) / 100))
  local r = EffectDamage(name, rank, ctx, durMs, ability.offHand and "offHand" or "mainHand", n)
  local bothHands = ability.bothHands and ctx.sheet.oh and true or false
  if bothHands then
    local oh = EffectDamage(name, rank, ctx, durMs, "offHand", n)
    local share = 0.5 * (1 + tal.offhandPct / 100)
    r.dmin, r.dmax = r.dmin + oh.dmin * share, r.dmax + oh.dmax * share
  end
  for _, strike in ipairs(rank.strikes or {}) do
    local sub = setmetatable({ effects = strike.effects, textAP = false }, { __index = rank })
    local s = EffectDamage(name, sub, ctx, durMs, strike.off and ctx.sheet.oh and "offHand" or "mainHand", n)
    r.dmin, r.dmax, r.dot = r.dmin + s.dmin, r.dmax + s.dmax, r.dot + s.dot
    r.hasDirect, r.hits = r.hasDirect or s.hasDirect, math.max(r.hits, s.hits)
  end
  local isSpell = rank.defense ~= 2
  local dmgMult = (1 + Pct(0) / 100) * (1 + Pct(8) / 100) * (1 + tal.dmgPct / 100)
  local dotMult = (1 + Pct(22) / 100) * (1 + tal.dmgPct / 100)
  local mit = 1 - Mitigation(ctx, tal)
  local stanceBack = 0
  if name == "Revenge" and rank.textAP then
    local stance = data.stances[ctx.stance].damage
    stanceBack = (-stance / 100) * rank.textAP * ctx.sheet.ap * (1 + Pct(0) / 100) * (1 + Pct(8) / 100) *
      (1 + tal.dmgPct / 100) / (1 + stance / 100)
  end
  local flatDmg = Flat(0)
  local dmin = r.hasDirect and ((r.dmin + flatDmg) * dmgMult + stanceBack) * mit or 0
  local dmax = r.hasDirect and ((r.dmax + flatDmg) * dmgMult + stanceBack) * mit or 0
  local dot = r.dot * dotMult
  local critChance = math.max(0, (isSpell and ctx.sheet.spellCrit or ctx.sheet.crit - CritSuppression(ctx)) + Flat(7))
  local critMult = 1 + (isSpell and 0.5 or 1) * (1 + Pct(15) / 100)
  local t = AttackTable(ctx, isSpell and "magic" or "melee")
  local miss = math.max(0, t.miss - Flat(16))
  local land = math.max(0, 100 - miss - t.dodge - t.parry) / 100
  local avg = (dmin + dmax) / 2
  local critFactor = 1 + math.min(100, critChance) / 100 * (critMult - 1)
  local closest = name == "Whirlwind" and
    TalentNumber(ctx, "Improved Whirlwind", "closest enemy by (%d+)%%") / 100 / math.max(1, r.hits) or 0
  local directExpected = land * avg * critFactor * (1 + closest)
  local dotExpected = land * dot * (rank.dotCrit and critFactor or 1)
  local expected = directExpected + dotExpected
  local amp
  for _, e in ipairs(rank.effects) do amp = amp or e.amp end
  return {
    name = name, expected = expected, directExpected = directExpected, dotExpected = dotExpected, ticks = r.ticks, durMs = durMs,
    perRage = amp and avg > 0 and amp * 10 * dmgMult * mit * (expected / avg) or 0,
    castMs = math.max(0, (rank.castMs + Flat(10)) * (1 + Pct(10) / 100)) / (1 + ctx.sheet.castHaste / 100),
    cdMs = math.max(0, (rank.cdMs + Flat(11)) * (1 + Pct(11) / 100)),
    cost = math.max(0, (rank.cost + Flat(14)) * (1 + Pct(14) / 100)) / (data.power == "rage" and 10 or 1),
    dmax = dmax, avg = avg, land = land, critChance = math.min(100, critChance), critMult = critMult, hits = r.hits,
    melee = not isSpell, bothHands = bothHands,
    extraPerRage = amp and amp * 10 * dmgMult * mit or 0, threatMult = tal.threatMult * (1 + Pct(2) / 100),
    energy = rank.energy or 0, rage = rank.rage or 0,
  }
end

local function Outcomes(sheet)
  local d = math.max(0, sheet.defense) * 0.0004
  return { miss = RULES.baseMiss + d, dodge = sheet.dodge / 100 + d, parry = sheet.parry / 100 + d,
    block = sheet.shield and sheet.block / 100 + d or 0 }
end

local function Avoidance(sheet)
  local o = Outcomes(sheet)
  return math.min(0.6, o.miss + o.dodge + o.parry)
end

local function ShieldBlockOf(ctx)
  if (ctx.class or "WARRIOR") ~= "WARRIOR" or not ctx.sheet.shield then return nil end
  local book = DATA.book["Shield Block"]
  local sb = book.stances[ctx.stance] and BookRank("Shield Block", ctx.level)
  if not sb or not book.max or (sb.cdMs or 0) == 0 then return nil end
  return { rank = sb, charges = book.max }
end

local function SwingShare(sheet, sb, diff, hit, sbUse)
  local o, landed = Outcomes(sheet), 1 - Avoidance(sheet)
  local keep = math.max(0, 1 - sheet.blockValue / hit)
  local block = math.min(landed, o.block)
  local crush = diff >= 3 and math.min(landed - block, RULES.crushChance) or 0
  local passive = landed - block * (1 - keep) + crush * (RULES.crushDamage - 1)
  local covered = sb and math.min(1, sb.charges * sbUse / ((sb.rank.cdMs / 1000 / RULES.mobSwing) * landed)) or 0
  return covered * landed * keep + (1 - covered) * passive
end

local function BossSwing(level)
  if level >= RULES.raidBoss.level then return RULES.raidBoss.swing end
  local low, high = RULES.bossSwing[1], RULES.bossSwing[2]
  local ratio = low[2] + (high[2] - low[2]) * math.min(high[1] - low[1], math.max(0, level - low[1])) / (high[1] - low[1])
  return ratio * MobDps(level) * RULES.mobSwing
end

local function MeleeTaken(sheet, tal, level, hitMult, diff)
  local armorDR = math.min(0.75, sheet.armor / (sheet.armor + 400 + 85 * level))
  local taken = 1 + tal.damageTaken / 100
  local through = MobDps(level) * hitMult * (1 - armorDR)
  return through * SwingShare(sheet, nil, diff, through * RULES.mobSwing * taken, 0) * taken
end

function Sim.Survival(ctx)
  local sheet, boss = ctx.sheet, ctx.level + 3
  local armorDR = math.min(0.75, sheet.armor / (sheet.armor + 400 + 85 * boss))
  local taken = 1 + TalentEffects(ctx).damageTaken / 100
  local share = SwingShare(sheet, ShieldBlockOf(ctx), 3, BossSwing(boss) * (1 - armorDR) * taken, RULES.shieldBlockUse)
  return sheet.health / ((1 - armorDR) * share) / taken
end

local function RageConversion(level)
  local c = RULES.rageC
  return c[1] * level * level + c[2] * level + c[3]
end

local function TankRage(ctx, tal)
  local sheet = ctx.sheet
  local o, swings = Outcomes(sheet), 1 / RULES.mobSwing
  local perBlock = (TalentNumber(ctx, "Shield Specialization", "(%d+)%% chance to generate") / 100) *
    TalentNumber(ctx, "Shield Specialization", "generate (%d+) Rage when you Block")
  local perDodge = sheet.shield and (TalentNumber(ctx, "Master of Defense", "(%d+)%% chance to generate") / 100) *
    TalentNumber(ctx, "Master of Defense", "generate (%d+) Rage when you Dodge") or 0
  local landed = swings * math.max(0, 1 - o.miss - o.dodge - o.parry)
  local mobLevel = ctx.level + math.max(0, ctx.target.diff)
  local hits = RULES.rageTakenPerC * MeleeTaken(sheet, tal, mobLevel, ctx.target.hitMult, mobLevel - ctx.level) / RageConversion(ctx.level) +
    RULES.ragePerHitTaken * landed
  local shieldRage = swings * (o.block * perBlock + (o.dodge + o.parry) * perDodge)
  return { o = o, swings = swings, perBlock = perBlock, rage = hits + shieldRage }
end

local function ShieldBlock(ctx, t, rage)
  local sb = ShieldBlockOf(ctx)
  if not sb then return { perSec = 0, rage = 0 } end
  local rank, cd = sb.rank, sb.rank.cdMs / 1000
  local swingsIn = math.min(rank.durMs / 1000, cd) * t.swings
  local blocked = math.min(sb.charges, swingsIn * math.max(0, 1 - t.o.miss - t.o.dodge - t.o.parry))
  local extra = math.max(0, blocked - swingsIn * t.o.block)
  local net = (rank.cost / 10 - extra * t.perBlock) / cd
  local f = net <= 0 and 1 or math.min(1, math.max(0, rage) / net)
  return { perSec = f * extra / cd, rage = f * net }
end

local function RevengeRate(t, moreBlocks, cd)
  local procs = t.swings * (t.o.dodge + t.o.parry + t.o.block) + moreBlocks
  return procs > 0 and 1 / (cd + math.exp(-procs * math.min(RULES.revengeWindow, cd)) / procs) or 0
end

local function FightMs(ctx) return ctx.fightSec and ctx.fightSec * 1000 or math.huge end

local function Attacks(ctx, white, use, state, add)
  local melee, mh = {}, nil
  for _, w in ipairs(white) do
    table.insert(melee, w)
    if w.label == "Main hand" then mh = w end
  end
  local function PerCd(a) return a and a.cdMs > 0 and 1000 / a.cdMs or 0 end
  local gcd = math.max(0, 1 - state.gcdUsed)
  local function Take(a, perSec, dmg)
    local needRage = perSec * a.cost
    local needTime = perSec * math.max(1.5, a.castMs / 1000)
    local f = math.max(0, math.min(1, needRage ~= 0 and state.rage / needRage or 1, needTime ~= 0 and gcd / needTime or 1))
    if f < 0.01 then return 0 end
    state.rage = state.rage - f * needRage
    gcd = gcd - f * needTime
    add(a.name, f * perSec * dmg, f * perSec)
    return f
  end
  local rend, op, slam = use("Rend"), use("Overpower"), use("Slam")
  local rendEvery, rendLost = 0, 0
  if rend and rend.durMs > 0 then
    local half = rend.ticks > 0 and rend.durMs / rend.ticks / 2 or 0
    local T = FightMs(ctx)
    local everyMs = math.max(0, math.min(rend.durMs, T))
    local landed = T >= rend.durMs and 1 or math.max(0, T - half) / (rend.durMs - half)
    rendEvery = 1000 / everyMs
    rendLost = rend.dotExpected * (1 - landed)
  end
  local bloodthrill = TalentNumber(ctx, "Bloodthrill", "a (%d+)%% chance to allow an activation of Overpower") / 100
  local rendUp = rend and rend.expected > 0 and bloodthrill > 0 and op and Take(rend, rendEvery, rend.expected - rendLost) > 0.99
  local list = {}
  local function Push(a, perSec, loss)
    if a and a.expected > 0 and perSec > 0 then
      table.insert(list, { a = a, perSec = perSec, dmg = a.expected - (loss or 0), order = #list })
    end
  end
  local main = use("Mortal Strike") or use("Bloodthirst")
  Push(main, PerCd(main))
  Push(use("Whirlwind"), PerCd(use("Whirlwind")))
  Push(use("Thunder Clap"), PerCd(use("Thunder Clap")))
  if rend and not rendUp then Push(rend, rendEvery, rendLost) end
  local slamText = TalentText(ctx, "Improved Slam")
  local slamFree = slamText and slamText:find("cooldown of your Slam ability by %d+ sec") and
    slamText:find("no longer interrupts or delays your melee swing")
  if slam then
    local swingDps = 0
    for _, w in ipairs(melee) do swingDps = swingDps + w.perSwing / w.effSpeed end
    Push(slam, PerCd(slam), slamFree and 0 or swingDps * (slam.castMs / 1000))
  end
  if op and op.cdMs > 0 then
    local dodges = 0
    for _, w in ipairs(melee) do dodges = dodges + w.dodge / 100 / w.effSpeed end
    local fromRend = rendUp and mh and bloodthrill * (math.max(0, 100 - mh.miss - mh.dodge - mh.parry) / 100) / mh.effSpeed or 0
    Push(op, math.min(1000 / op.cdMs, dodges + fromRend))
  end
  table.sort(list, function(x, y)
    local xr, yr = x.dmg / (x.a.cost > 0 and x.a.cost or 1e-9), y.dmg / (y.a.cost > 0 and y.a.cost or 1e-9)
    if xr ~= yr then return xr > yr end
    return x.order < y.order
  end)
  for _, c in ipairs(list) do Take(c.a, c.perSec, c.dmg) end
end

local function DeepWoundsLanded(ctx)
  local T = FightMs(ctx) / 1000
  if T == math.huge then return 1 end
  local p = RULES.deepWoundsTick
  local k = TalentNumber(ctx, "Deep Wounds", "over (%d+) sec") / p
  local n = T / p - 0.5
  return math.max(0, p * n - (k - 1) * p * (1 - (1 - 1 / k) ^ n)) / T
end

local function DeepWounds(ctx, white, use, parts)
  local share, sheet = TalentValue(ctx, "Deep Wounds") / 100, ctx.sheet
  if share <= 0 or not sheet.mh then return 0 end
  local function Avg(item) return (item.min + item.max) / 2 end
  local added = 0
  for _, w in ipairs(white) do added = added + w.deepWounds end
  for _, p in ipairs(parts) do
    local a = p.perSec and use(p.name)
    if a and a.melee and a.avg > 0 then
      added = added + p.perSec * a.land * a.critChance / 100 * share * (Avg(sheet.mh) + (a.bothHands and Avg(sheet.oh) or 0))
    end
  end
  return added * DeepWoundsLanded(ctx)
end

local function CooldownShare(durMs, cdMs) return math.min(1, durMs / cdMs) end

local function ProcAt(p, level)
  return p.value + (p.perLevel or 0) * math.max(0, math.min(level, p.maxLevel or level) - (p.spellLevel or p.level))
end

local function Shown(parts)
  local out = {}
  for _, p in ipairs(parts) do
    if p.dps > 0.05 then table.insert(out, p) end
  end
  return out
end

local function EnergyRegen(ctx)
  local ar = HasTalent(ctx, "Adrenaline Rush") and BookRank("Adrenaline Rush", ctx.level, Data(ctx))
  return 10 * (1 + (ar and CooldownShare(ar.durMs or 15000, ar.cdMs) or 0))
end

local function RogueRotation(ctx, white, Use)
  local data, level, sheet, CP = Data(ctx), ctx.level, ctx.sheet, RULES.comboPoints
  local whiteDps = 0
  for _, w in ipairs(white) do whiteDps = whiteDps + w.dps end
  local dagger = sheet.mh and sheet.mh.subclass == 15
  local names = { "Sinister Strike", "Hemorrhage" }
  if dagger then table.insert(names, "Backstab") end
  if dagger and sheet.oh and sheet.oh.subclass == 15 then table.insert(names, "Mutilate") end
  local builders = {}
  for _, n in ipairs(names) do
    local a = Use(n)
    if a and a.cost > 0 and a.expected > 0 then table.insert(builders, a) end
  end
  local evis = Use("Eviscerate")
  if #builders == 0 or not evis then return nil end
  local regen = EnergyRegen(ctx)
  local sealFate = TalentNumber(ctx, "Seal Fate", "(%d+)%% chance") / 100
  local ruthless = TalentNumber(ctx, "Ruthlessness", "(%d+)%% chance") / 100
  local rsChance = math.min(1, TalentNumber(ctx, "Relentless Strikes", "(%d+)%% chance per Combo Point") * CP / 100)
  local refund = rsChance * TalentNumber(ctx, "Relentless Strikes", "restore (%d+) Energy")
  local pick
  for _, b in ipairs(builders) do
    local cp = (b.name == "Mutilate" and 2 or 1) + (b.critChance / 100) * sealFate
    local n = math.max(0, (CP - ruthless) / cp)
    local p = { b = b, cp = cp, n = n, energy = n * b.cost + evis.cost - refund, dmg = n * b.expected + evis.expected }
    if not pick or p.dmg / p.energy > pick.dmg / pick.energy then pick = p end
  end
  local shank = Use("Shank")
  local shankEvery = shank and shank.expected > 0 and shank.cdMs / 1000 or 0
  local shankEnergy, replaced = 0, 0
  if shankEvery > 0 then
    local gain = shank.energy + TalentNumber(ctx, "Flash of Steel", "generated by your Shank ability by (%d+)")
    local points = (TalentNumber(ctx, "Boot Knife", "(%d+)%% chance to add %d+ Combo Points") / 100) *
      TalentNumber(ctx, "Boot Knife", "chance to add (%d+) Combo Points")
    replaced = points / shankEvery / pick.cp
    shankEnergy = (gain - shank.cost) / shankEvery + replaced * pick.b.cost
  end
  local energy = regen + shankEnergy
  local bfRank = HasTalent(ctx, "Blade Flurry") and BookRank("Blade Flurry", level, data)
  local bf = bfRank and 20 * CooldownShare(bfRank.durMs or 15000, bfRank.cdMs) or 0
  local whiteBf = whiteDps * (1 + bf / 100)
  local parts = { { name = "White hits", dps = whiteBf } }
  local snd = BookRank("Slice and Dice", level, data)
  local haste = 0
  for _, h in ipairs(data.book["Slice and Dice"].haste) do
    if h.level <= level then haste = math.max(haste, h.value) end
  end
  local shankDps = shankEvery > 0 and shank.expected / shankEvery or 0
  local poison
  for _, p in ipairs(data.poison) do
    if p.level <= level then poison = p end
  end
  local venomUp = shankEvery > 0 and math.min(1, TalentNumber(ctx, "Venom", "for (%d+) sec") / shankEvery) or 0
  local chance = (RULES.poisonChance + TalentNumber(ctx, "Improved Poisons", "apply Poisons to your target by (%d+)%%") +
    venomUp * TalentNumber(ctx, "Venom", "chance to apply Poisons by (%d+)%%")) / 100
  local vile = (1 + TalentNumber(ctx, "Vile Poisons", "dealt by your poisons by (%d+)%%") / 100) *
    (1 + venomUp * TalentNumber(ctx, "Venom", "Poison damage by (%d+)%%") / 100)
  local perHit = poison and chance * ProcAt(poison, level) * vile * (100 - AttackTable(ctx, "magic").miss) / 100 or 0
  local swings = 0
  for _, w in ipairs(white) do swings = swings + (math.max(0, 100 - w.miss - w.dodge - w.parry) / 100) / w.effSpeed end
  swings = swings * (1 + bf / 100)
  local function PoisonDps(casts, more)
    return perHit * (swings * (1 + more / 100) + math.max(0, casts) * 0.9 + (shankEvery > 0 and 1 / shankEvery or 0))
  end
  local noSndCasts = (energy / pick.energy) * (pick.n + 1) - replaced
  local noSnd = whiteBf + (energy / pick.energy) * pick.dmg - replaced * pick.b.expected + shankDps + PoisonDps(noSndCasts, 0)
  local poisonPart = PoisonDps(noSndCasts, 0)
  local dps
  if snd and haste > 0 then
    local longer = TalentNumber(ctx, "Improved Slice and Dice", "by (%d+)%%")
    local cp = pick.n > 0 and (CP - ruthless) / pick.n or 1
    local best
    for points = 1, CP do
      local D = ((snd.durMs + (snd.durPerPoint or 0) * points) / 1000) * (1 + longer / 100)
      local nSnd = math.max(0, (points - ruthless) / cp)
      local sndEnergy = nSnd * pick.b.cost + snd.cost - math.min(1, rsChance * points / CP) * (refund / (rsChance ~= 0 and rsChance or 1))
      local k = math.max(0, (energy * D - sndEnergy) / pick.energy)
      local builderDps = ((nSnd + pick.n * k) * pick.b.expected) / D - replaced * pick.b.expected
      local evisDps = (k * evis.expected) / D
      local poisoned = PoisonDps((nSnd + (pick.n + 1) * k) / D - replaced, haste)
      local total = whiteBf * (1 + haste / 100) + builderDps + evisDps + shankDps + poisoned
      if not best or total > best.total then
        best = { builderDps = builderDps, evisDps = evisDps, poisoned = poisoned, total = total }
      end
    end
    if best.total >= noSnd then
      dps, poisonPart = best.total, best.poisoned
      table.insert(parts, { name = ("Slice and Dice (+%g%% attack speed)"):format(haste), dps = whiteBf * haste / 100 })
      table.insert(parts, { name = pick.b.name .. " (builder)", dps = best.builderDps })
      table.insert(parts, { name = "Eviscerate (5 points)", dps = best.evisDps })
    end
  end
  if not dps then
    dps = noSnd
    table.insert(parts, { name = pick.b.name .. " (builder)", dps = ((energy / pick.energy) * pick.n - replaced) * pick.b.expected })
    table.insert(parts, { name = "Eviscerate (5 points)", dps = (energy / pick.energy) * evis.expected })
  end
  if shankDps > 0 then
    local every = ("%.1f"):format(shankEvery):gsub("%.0$", "")
    table.insert(parts, { name = ("Shank (every %s sec)"):format(every), dps = shankDps })
  end
  if poison then table.insert(parts, { name = "Instant Poison (both weapons)", dps = poisonPart }) end
  return { dps = dps, parts = Shown(parts), energy = energy }
end

local function ClassRotation(ctx)
  local tal = TalentEffects(ctx)
  local white = WhiteHits(ctx, tal)
  if #white == 0 then return nil end
  local parts, dps = {}, 0
  for _, w in ipairs(white) do
    table.insert(parts, { name = w.label .. " (white)", dps = w.dps })
    dps = dps + w.dps
  end
  local cache = {}
  local function Use(name)
    if cache[name] == nil then cache[name] = Ability(ctx, tal, name, 1) or false end
    return cache[name] or nil
  end
  if ctx.class == "ROGUE" then return RogueRotation(ctx, white, Use) or { dps = dps, parts = Shown(parts), energy = EnergyRegen(ctx) } end
  local level, tank = ctx.level, ctx.stance == "defensive"
  local unbridled = TalentValue(ctx, "Unbridled Wrath") / 100
  local offhandBonus = TalentNumber(ctx, "Dual Wield Specialization", "Rage generated by your off%-hand attacks by (%d+)%%") / 100
  local function SwingRage(w)
    local off = w.label == "Off hand"
    local perHit = (w.twoHand and RULES.ragePerSwingSec2H or RULES.ragePerSwingSec) * w.speed * (off and RULES.offhandRage or 1)
    return perHit * (w.hit + w.glance + w.crit * 2 + (off and offhandBonus * (w.hit + w.glance + w.crit) or 0)) / 100
  end
  local rage = 0
  for _, w in ipairs(white) do rage = rage + (SwingRage(w) + unbridled * (w.hit + w.glance + w.crit) / 100) / w.effSpeed end
  if HasTalent(ctx, "Anger Management") then rage = rage + 1 / 3 end
  local reckless = TalentNumber(ctx, "Reckless Swings", "next (%d+) melee attacks") *
    TalentNumber(ctx, "Reckless Swings", "generate (%d+) additional Rage")
  rage = rage + reckless * (1000 / (RULES.recklessCd * 1000))
  local blood = BookRank("Bloodrage", level)
  if blood then
    rage = rage + DATA.book.Bloodrage.rage * (1 + TalentNumber(ctx, "Improved Bloodrage", "by (%d+)%%") / 100) * (1000 / blood.cdMs)
  end
  local spear = Use("Spearing Strike")
  local spearRage = spear and spear.cdMs > 0 and spear.rage or 0
  if spearRage > 0 then rage = rage + spearRage * (1000 / spear.cdMs) end
  local charge = BookRank("Charge", level)
  local pullRage = charge and (ctx.stance == "battle" or (tank and HasTalent(ctx, "Vanguard"))) and
    (charge.rage or 0) + TalentNumber(ctx, "Improved Charge", "Charge ability by (%d+)") or 0
  if pullRage > 0 and ctx.fightSec then rage = rage + pullRage / ctx.fightSec end
  local t = ctx.beingHit and TankRage(ctx, tal) or nil
  if t then rage = rage + t.rage end
  local rageIncome, firstAbilityPart = rage, #parts + 1
  local state = { rage = rage, gcdUsed = 0 }
  if spearRage > 0 then
    local uses = 1000 / spear.cdMs
    state.gcdUsed = state.gcdUsed + 1.5 * uses
    table.insert(parts, { name = "Spearing Strike", dps = spear.expected * uses, perSec = uses })
    dps = dps + spear.expected * uses
  end
  local own = OwnSunder(ctx)
  if own then state.rage = math.max(0, state.rage - own.ragePerSec) end
  if t then
    local moreBlocks = ShieldBlock(ctx, t, state.rage)
    state.rage = state.rage - moreBlocks.rage
    local rv = Use("Revenge")
    if rv and rv.cdMs > 0 and state.rage > 0 then
      local r = RevengeRate(t, moreBlocks.perSec, rv.cdMs / 1000)
      local f = rv.cost > 0 and math.min(1, state.rage / (rv.cost * r)) or 1
      state.rage = state.rage - f * rv.cost * r
      state.gcdUsed = state.gcdUsed + f * r * 1.5
      table.insert(parts, { name = "Revenge", dps = f * r * rv.expected, perSec = f * r })
      dps = dps + f * r * rv.expected
    end
  end
  local slam = Use("Shield Slam")
  if slam and slam.cdMs > 0 and state.rage > 0 then
    local uses = 1000 / slam.cdMs
    local perSec = slam.cost * uses
    local f = perSec > 0 and math.min(1, state.rage / perSec) or 1
    state.rage = state.rage - perSec * f
    state.gcdUsed = state.gcdUsed + f * 1.5 * uses
    table.insert(parts, { name = "Shield Slam", dps = f * slam.expected * uses, perSec = f * uses })
    dps = dps + f * slam.expected * uses
  end
  Attacks(ctx, white, Use, state, function(name, d, perSec)
    table.insert(parts, { name = name, dps = d, perSec = perSec })
    dps = dps + d
  end)
  local hs, mh = Use("Heroic Strike"), white[1]
  if hs and state.rage > 0 then
    local perSec = math.min(state.rage / (hs.cost + SwingRage(mh)), 1 / mh.effSpeed)
    local d = perSec * math.max(0, hs.expected - mh.perSwing)
    table.insert(parts, { name = "Heroic Strike", dps = d })
    dps = dps + d
  end
  local ex = Use("Execute")
  if ex and ex.expected > 0 then
    local rate = ex.cost > 0 and math.min(1 / 1.5, rageIncome / ex.cost) or 1 / 1.5
    local leftover = math.max(0, rageIncome - rate * ex.cost)
    local exDps = rate * ex.expected + leftover * ex.perRage
    local normal = 0
    for i = firstAbilityPart, #parts do
      normal = normal + parts[i].dps
      parts[i].dps = parts[i].dps * (1 - RULES.executePhase)
      if parts[i].perSec then parts[i].perSec = parts[i].perSec * (1 - RULES.executePhase) end
    end
    dps = dps - normal * RULES.executePhase + exDps * RULES.executePhase
    table.insert(parts, { name = "Execute", dps = exDps * RULES.executePhase, perSec = rate * RULES.executePhase })
  end
  local bleed = DeepWounds(ctx, white, Use, parts)
  if bleed > 0 then
    table.insert(parts, { name = "Deep Wounds", dps = bleed })
    dps = dps + bleed
  end
  return { dps = dps, parts = Shown(parts), rageIncome = rageIncome }
end

local function DrainOnHits(ctx, R)
  local d = R and R.dps > 0 and (Data(ctx).racials[ctx.sheet.race] or {}).drain
  if not d then return R end
  local every = d.cdMs / 1000 + RULES.drainHitSec * (1 / d.chance - 0.5)
  local dps = d.pct * ctx.sheet.health / every
  table.insert(R.parts, { name = d.name, dps = dps })
  R.dps = R.dps + dps
  return R
end

local function Rotation(ctx)
  return DrainOnHits(ctx, ClassRotation(ctx))
end

function Sim.Compute(ctx)
  if ctx.fightSec then
    local R = Rotation(ctx)
    if R then R.fightSec = ctx.fightSec end
    return R
  end
  local function WithFight(T)
    local copy = {}
    for k, v in pairs(ctx) do copy[k] = v end
    copy.fightSec = T
    return Rotation(copy)
  end
  local long = WithFight(nil)
  if not long or long.dps <= 0 then return long end
  local hp = ctx.target.health
  local function Guess(T)
    local R = WithFight(T)
    return { T = T, R = R, miss = R.dps > 0 and hp / R.dps - T or math.huge }
  end
  local tried = { Guess(hp / long.dps) }
  if tried[1].miss ~= math.huge then table.insert(tried, Guess(tried[1].T + tried[1].miss)) end
  for _ = 1, 2 do
    if #tried < 2 then break end
    local last = tried[#tried]
    if last.miss == math.huge or math.abs(last.miss) <= 0.01 * last.T then break end
    local other = tried[#tried - 1]
    for i = #tried - 1, 1, -1 do
      if (tried[i].miss > 0) ~= (last.miss > 0) then
        other = tried[i]
        break
      end
    end
    local T = last.T - last.miss * (last.T - other.T) / (last.miss - other.miss)
    if not (T > 0 and T < math.huge) then break end
    table.insert(tried, Guess(T))
  end
  local best = tried[1]
  for _, p in ipairs(tried) do
    if math.abs(p.miss) < math.abs(best.miss) then best = p end
  end
  best.R.fightSec = best.T
  return best.R
end

local STANCE_ORDER = { "battle", "defensive", "berserker" }
local NEXT_SWING = { ["Heroic Strike"] = true, Cleave = true }

local function GridRow(name, ability, one, all, mh, stance)
  local total = all.directExpected + all.dotExpected
  local dps
  if NEXT_SWING[name] then
    dps = (total - mh.perSwing) / mh.effSpeed
  else
    dps = total / (math.max(all.cdMs, all.dotExpected > 0 and all.durMs or 0, 1500) / 1000)
  end
  local threat = total * all.threatMult
  return { name = name, stance = stance, rage = all.cost, cdMs = all.cdMs, land = one.land * 100, crit = one.critChance,
    perPress = all.directExpected, bleed = all.dotExpected, hits = all.hits, dps = dps, threat = threat,
    biggest = (one.dmax + one.extraPerRage * math.max(0, 100 - one.cost)) * one.critMult,
    perRage = all.cost > 0 and total / all.cost or nil, threatPerRage = all.cost > 0 and threat / all.cost or nil,
    moreThreat = ability.moreThreat, stealth = ability.stealth }
end

local function SunderRow(ctx, tal, stance)
  local book = DATA.book["Sunder Armor"]
  local rank = BookRank("Sunder Armor", ctx.level)
  if not rank or (book.stances and not book.stances[ctx.stance]) then return nil end
  local t = AttackTable(ctx, "melee")
  local land = math.max(0, 100 - t.miss - t.dodge - t.parry) / 100
  local cost = rank.cost / 10 - TalentNumber(ctx, "Improved Sunder Armor", "by (%d+)")
  local threat = land * rank.threat * tal.threatMult
  return { name = "Sunder Armor", stance = stance, rage = cost, cdMs = 0, land = land * 100, perPress = 0, bleed = 0, hits = 1,
    dps = 0, threat = threat, perRage = 0, threatPerRage = cost > 0 and threat / cost or nil }
end

function Sim.Grid(base, current, known, n)
  local data = Data(base)
  local rows, done = {}, {}
  local order = { current }
  for _, s in ipairs(STANCE_ORDER) do
    if s ~= current and known[s] then table.insert(order, s) end
  end
  for _, stance in ipairs(order) do
    local ctx = {}
    for k, v in pairs(base) do ctx[k] = v end
    ctx.stance, ctx.sheet = stance, stance == current and base.sheet or Sim.InStance(base.sheet, current, stance)
    local tal = TalentEffects(ctx)
    local mh = WhiteHits(ctx, tal)[1]
    local other = stance ~= current and stance or nil
    for name, ability in pairs(data.abilities) do
      local one = not done[name] and Ability(ctx, tal, name, 1)
      if one then
        done[name] = true
        table.insert(rows, GridRow(name, ability, one, Ability(ctx, tal, name, n), mh, other))
      end
    end
    local sunder = data.book["Sunder Armor"] and not done["Sunder Armor"] and SunderRow(ctx, tal, other)
    if sunder then
      done["Sunder Armor"] = true
      table.insert(rows, sunder)
    end
  end
  return rows
end

local STANCE_OF_FORM = { [17] = "battle", [18] = "defensive", [19] = "berserker" }
local STANCE_OF_SPELL = { [2457] = "battle", [71] = "defensive", [2458] = "berserker" }

function Sim.Stances()
  local _, class = UnitClass("player")
  if class ~= "WARRIOR" then return "none", {} end
  local known = {}
  for i = 1, GetNumShapeshiftForms() do
    local _, _, _, spellID = GetShapeshiftFormInfo(i)
    local stance = KP.Readable(spellID) and STANCE_OF_SPELL[spellID]
    if stance then known[stance] = true end
  end
  local form = GetShapeshiftFormID()
  return KP.Readable(form) and STANCE_OF_FORM[form] or nil, known
end

function Sim.Weapon(item)
  if not (item and item.w) then return nil end
  return { min = item.w[1], max = item.w[2], speed = item.w[3], subclass = item.w[4], twoHand = item[1] == "twoHand" }
end

local function Weapon(slot)
  local id = GetInventoryItemID("player", slot)
  return Sim.Weapon(KP.Readable(id) and KP.Items[id])
end

local function Number(v)
  return KP.Readable(v) and v or nil
end

local function Hands(class)
  local offHand = GetInventoryItemID("player", 17)
  local offItem = KP.Readable(offHand) and KP.Items[offHand]
  local _, _, raceID = UnitRace("player")
  return { mh = Weapon(16), oh = Weapon(17), rg = Weapon(18), shield = offItem and offItem[1] == "shield" or false,
    race = raceID, racial = Data({ class = class }).racials[raceID] or {} }
end

function Sim.Sheet()
  local base, plus, minus = UnitAttackPower("player")
  base, plus, minus = Number(base), Number(plus), Number(minus)
  local _, armor = UnitArmor("player")
  armor = Number(armor)
  local crit, dodge, parry, block = Number(GetCritChance()), Number(GetDodgeChance()), Number(GetParryChance()), Number(GetBlockChance())
  local attackSpeed = Number((UnitAttackSpeed("player")))
  local meleeHit, spellHit = Number(GetHitModifier()), Number(GetSpellHitModifier())
  local meleeRating, spellRating = Number(GetCombatRatingBonus(CR_HIT_MELEE)), Number(GetCombatRatingBonus(CR_HIT_SPELL))
  local expertise = Number((GetExpertise()))
  local spellCrit = Number(GetSpellCritChance(2))
  local health = Number(UnitHealthMax("player"))
  local strength = Number((select(2, UnitStat("player", 1))))
  if not (base and plus and minus and armor and crit and dodge and parry and block and attackSpeed and meleeHit and spellHit and
    meleeRating and spellRating and expertise and spellCrit and health and strength) then
    return nil
  end
  local _, class = UnitClass("player")
  local hands = Hands(class)
  local mh, oh, rg, shield, raceID, racial = hands.mh, hands.oh, hands.rg, hands.shield, hands.race, hands.racial
  local blockValue = shield and GetShieldBlock and Number(GetShieldBlock()) or 0
  local haste = mh and (mh.speed / attackSpeed - 1) * 100 or 0
  return {
    ap = (base + plus + minus) * (1 + (racial.apPct or 0) / 100), apPct = racial.apPct or 0,
    crit = crit + (racial.crit or 0), spellCrit = spellCrit + (racial.crit or 0),
    hit = meleeHit + meleeRating, spellHit = spellHit + spellRating, expertise = expertise, armor = armor, dodge = dodge, parry = parry, block = block,
    defense = 0, health = health, healthPct = racial.healthPct or 0, damageTaken = racial.damageTaken or 0,
    meleeHaste = haste + (racial.meleeHaste or 0),
    castHaste = racial.castHaste or 0, shield = shield, blockValue = blockValue, strength = strength, mh = mh, oh = oh, rg = rg,
    race = raceID,
  }
end

function Sim.Ranks()
  local byNode = KP.TalentRanks()
  if not byNode then return nil end
  local _, class = UnitClass("player")
  local ranks = {}
  for _, t in ipairs(KP.Talents[class]) do
    if (byNode[t.id] or 0) > 0 then ranks[t.name] = byNode[t.id] end
  end
  return ranks
end

function Sim.SurvivalInputs(class)
  if not Sim.Knows(class) then return 0, 0 end
  local stance, ranks = Sim.Stances(), Sim.Ranks()
  if not (stance and ranks) then return nil, nil end
  local hands = Hands(class)
  local sheet = { mh = hands.mh, oh = hands.oh, rg = hands.rg, shield = hands.shield, race = hands.race,
    damageTaken = hands.racial.damageTaken or 0 }
  local ctx = { class = class, level = UnitLevel("player"), stance = stance, ranks = ranks, sheet = sheet }
  local sb = ShieldBlockOf(ctx)
  return TalentEffects(ctx).damageTaken, sb and sb.charges or 0
end

function Sim.InStance(sheet, from, to)
  if from == to then return sheet end
  local copy = {}
  for k, v in pairs(sheet) do copy[k] = v end
  local change = DATA.stances[to].crit - DATA.stances[from].crit
  copy.crit, copy.spellCrit = sheet.crit + change, sheet.spellCrit + change
  return copy
end

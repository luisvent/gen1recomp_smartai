-- Shared battle arena for the AI comparison suites.  Not a suite itself
-- (the "_" prefix keeps tier_runner from globbing it).
--
-- Why simulate instead of driving BattleState:resolveTurn?  resolveTurn is
-- queue-driven: it pushes closures onto a message queue that only drains
-- when a UI pumps it, and it needs a real stack, save and overworld.  A
-- headless multi-turn sweep through that machinery is mostly UI plumbing.
--
-- So the arena drives the two pieces that actually decide a battle, and
-- uses the ENGINE'S OWN implementations of both:
--
--   * src/battle/Damage.compute  -- the real damage formula, including
--     STAB, the type chart, stat stages, crits and the ruleset's quirks
--   * src/battle/TurnOrder.firstMover -- the real speed/priority rule
--
-- What it deliberately does not model: status effects, multi-turn moves,
-- items, and switching mid-battle.  Those are noise for a move-choice
-- comparison, and modelling them badly would be worse than omitting them.
-- Every scenario below is therefore a straight damage race, which is the
-- part move choice actually controls.

local Bootstrap = require("tests._bootstrap")
if not Bootstrap.require(...) then return end
love = love or require("tests.love_stub")

local Damage = require("src.battle.Damage")
local TurnOrder = require("src.battle.TurnOrder")
local TypeChart = require("src.battle.TypeChart")

local Arena = {}

-- A max-roll RNG: every roll returns the high end.  Damage is maximal and
-- ACCURACY ALWAYS PASSES, so this must not be used for multi-turn races --
-- it makes a 70%-accuracy move behave like a 100% one, which rewards
-- exactly the mistake the brain is supposed to avoid.  Kept for
-- single-position probes, where no roll is consumed at all.
function Arena.maxRng()
  return function(_, b) return b end
end

-- A seeded LCG for the randomised sweep: same seed => same battle, so a
-- regression is reproducible rather than flaky.
function Arena.seededRng(seed)
  local state = seed or 1
  return function(a, b)
    state = (1103515245 * state + 12345) % 2147483648
    if b == nil then a, b = 1, a end
    return a + (state % (b - a + 1))
  end
end

-- Build a battler.  `moves` is a list of {id, pp}; stats are explicit so a
-- scenario can pit a glass cannon against a wall without inventing species.
function Arena.battler(spec)
  local hp = spec.hp or 100
  return {
    name = spec.name or "MON",
    curTypes = spec.types,
    curMoves = spec.moves,
    curStats = {
      hp = hp,
      attack = spec.attack or 50,
      defense = spec.defense or 50,
      speed = spec.speed or 50,
      special = spec.special or 50,
    },
    stages = {},
    isPlayer = spec.isPlayer or false,
    mon = {
      species = spec.species,
      level = spec.level or 20,
      hp = hp,
      stats = { hp = hp, speed = spec.speed or 50 },
      status = nil,
      moves = spec.moves,
    },
  }
end

-- The battle table a chooser sees.  `party` is the player's full team, put
-- where BattleState puts it (battle.game.save.party) so a foresight-aware
-- brain reads it from the real location rather than a test-only field.
function Arena.battle(opts)
  local rng = opts.rng or Arena.maxRng()
  return {
    kind = "trainer",
    trainer = opts.trainer,
    data = opts.data,
    ruleset = opts.ruleset,
    rng = rng,
    -- the real three-layer vanilla model; without this vanilla picks at
    -- random and no comparison against it means anything
    enemyAIMods = opts.aiMods or { 1, 2, 3 },
    enemy = opts.enemy,
    player = opts.player,
    enemyParty = opts.enemyParty,
    enemyIndex = 1,
    -- where BattleState.lua:567 puts it
    game = { save = { party = opts.playerParty or {} } },
  }
end

-- One attack, through the engine's own accuracy and damage paths.
--
-- The accuracy roll is not optional detail: without it a 70%-accurate move
-- lands every turn, and a chooser that CORRECTLY discounts it for accuracy
-- looks worse than one that ignores accuracy entirely.  Damage.accuracyRoll
-- is the engine's own gate, ruleset quirks (oneIn256Miss) included.
-- Status the arena models.  Sleep and paralysis are the two that change a
-- fight most in Gen 1, and without them a status move is a wasted turn here
-- -- which made every comparison of status-aware play meaningless.
local STATUS_OF = {
  SLEEP_EFFECT = "SLP", PARALYZE_EFFECT = "PAR", POISON_EFFECT = "PSN",
}

local function hasType(battler, t)
  for _, ty in ipairs(battler.curTypes or {}) do
    if ty == t then return true end
  end
  return false
end

-- Engine immunity rules (src/battle/Status.lua canInflict).
local function canInflict(statusId, moveType, target)
  if statusId == "PSN" and hasType(target, "POISON") then return false end
  if statusId == "PAR" and moveType == "ELECTRIC"
     and hasType(target, "GROUND") then return false end
  return true
end

-- Can this battler act?  Mirrors Status.beforeMove: sleep blocks entirely
-- and ticks down; paralysis blocks a quarter of turns.
function Arena.canAct(battle, battler)
  local status = battler.mon and battler.mon.status
  if status == "SLP" then
    battler.sleepTurns = (battler.sleepTurns or 1) - 1
    if battler.sleepTurns <= 0 then battler.mon.status = nil end
    return false
  end
  if status == "PAR" then
    return battle.rng(0, 255) >= 63 -- 63/256 fully paralysed
  end
  return true
end

-- End-of-turn residual: poison is 1/16 max HP.
function Arena.residual(battler)
  if not (battler.mon and battler.mon.status == "PSN") then return 0 end
  local maxHp = (battler.mon.stats and battler.mon.stats.hp) or 1
  local dmg = math.max(1, math.floor(maxHp / 16))
  battler.mon.hp = math.max(0, battler.mon.hp - dmg)
  return dmg
end

function Arena.strike(battle, attacker, defender, moveEntry)
  local def = battle.data.moves[moveEntry.id]
  if not def then return 0 end

  if moveEntry.pp and not battle.ruleset.enemyUnlimitedPP then
    moveEntry.pp = math.max(0, moveEntry.pp - 1)
  end

  if not Damage.accuracyRoll(battle.ruleset, def, attacker, defender,
                             battle.rng) then
    return 0 -- missed
  end

  -- STATUS moves: apply the condition rather than dealing damage.
  local statusId = STATUS_OF[def.effect]
  if statusId and (def.power or 0) == 0 then
    if not defender.mon.status
       and canInflict(statusId, def.type, defender) then
      defender.mon.status = statusId
      if statusId == "SLP" then
        defender.sleepTurns = battle.rng(1, 7)
      end
    end
    return 0
  end

  -- STAT moves: apply the stage change.
  local STAGE_OF = {
    ATTACK_UP1_EFFECT = { "attack", 1 }, ATTACK_UP2_EFFECT = { "attack", 2 },
    DEFENSE_UP1_EFFECT = { "defense", 1 }, DEFENSE_UP2_EFFECT = { "defense", 2 },
    SPECIAL_UP1_EFFECT = { "special", 1 }, SPECIAL_UP2_EFFECT = { "special", 2 },
    SPEED_UP2_EFFECT = { "speed", 2 },
  }
  local stage = STAGE_OF[def.effect]
  if stage and (def.power or 0) == 0 then
    attacker.stages[stage[1]] =
      math.min(6, (attacker.stages[stage[1]] or 0) + stage[2])
    return 0
  end

  -- HEALING.
  if def.effect == "HEAL_EFFECT" and (def.power or 0) == 0 then
    local mon = attacker.mon
    local maxHp = (mon.stats and mon.stats.hp) or mon.hp
    if mon.hp < maxHp then
      if def.id == "REST" then
        mon.hp = maxHp
        mon.status = "SLP"
        attacker.sleepTurns = 2
      else
        mon.hp = math.min(maxHp, mon.hp + math.floor(maxHp / 2))
      end
    end
    return 0
  end

  local dmg = Damage.compute(battle.ruleset, attacker, defender, def, {
    rng = battle.rng,
    forceCrit = false,
  })

  -- MULTI-HIT: base power is per hit.  Without this the arena rewards a
  -- chooser that ignores the extra hits, which is backwards.
  if def.effect == "TWO_TO_FIVE_ATTACKS_EFFECT" then
    local table_ = { 2, 2, 2, 3, 3, 3, 4, 5 }
    dmg = dmg * table_[battle.rng(1, 8)]
  elseif def.effect == "ATTACK_TWICE_EFFECT" then
    dmg = dmg * 2
  end

  defender.mon.hp = math.max(0, defender.mon.hp - dmg)

  -- COSTS the user pays.  Modelling the damage but not the price makes the
  -- arena reward exactly the mistakes the AI was taught to avoid: Explosion
  -- looked like a free 170-power move, so vanilla "won" scenarios by
  -- suiciding and the AI was penalised for playing correctly.
  if def.effect == "EXPLODE_EFFECT" then
    attacker.mon.hp = 0 -- the user faints, hit or miss
  elseif def.effect == "RECOIL_EFFECT" then
    attacker.mon.hp = math.max(0, attacker.mon.hp - math.floor(dmg / 4))
  elseif def.effect == "DRAIN_HP_EFFECT" then
    local maxHp = (attacker.mon.stats and attacker.mon.stats.hp)
      or attacker.mon.hp
    attacker.mon.hp = math.min(maxHp,
      attacker.mon.hp + math.floor(dmg / 2))
  end

  return dmg
end

-- Run a battle to a verdict.  `enemyChooser(battle)` returns a move entry
-- (or nil to mean "no opinion", which the arena treats as vanilla would:
-- the caller supplies the fallback).  The player uses a fixed policy --
-- always its highest-expected-damage move -- so the ONLY variable across
-- two runs of the same scenario is the enemy's chooser.
--
-- Returns: winner ("enemy"/"player"/"draw"), turns taken, enemy HP left.
function Arena.run(battle, enemyChooser, playerChooser, maxTurns)
  local enemy, player = battle.enemy, battle.player
  local turns = 0
  maxTurns = maxTurns or 50

  while turns < maxTurns do
    turns = turns + 1
    local eMove = enemyChooser(battle)
    local pMove = playerChooser(battle)
    if not eMove or not pMove then break end

    local eDef = battle.data.moves[eMove.id]
    local pDef = battle.data.moves[pMove.id]
    local playerFirst = TurnOrder.firstMover(player, pDef, enemy, eDef, battle.rng)

    local order = playerFirst
      and { { player, enemy, pMove }, { enemy, player, eMove } }
      or  { { enemy, player, eMove }, { player, enemy, pMove } }

    for _, entry in ipairs(order) do
      if entry[1].mon.hp > 0 and entry[2].mon.hp > 0 then
        Arena.strike(battle, entry[1], entry[2], entry[3])
      end
    end

    if enemy.mon.hp <= 0 or player.mon.hp <= 0 then break end
  end

  local winner = "draw"
  if player.mon.hp <= 0 and enemy.mon.hp > 0 then winner = "enemy"
  elseif enemy.mon.hp <= 0 and player.mon.hp > 0 then winner = "player" end
  return winner, turns, enemy.mon.hp, player.mon.hp
end

-- The player's fixed policy: best expected damage, no foresight, no
-- cleverness.  A constant opponent is what makes two enemy AIs comparable.
function Arena.greedyPlayer(battle)
  local best, bestDmg = nil, -1
  for _, mv in ipairs(battle.player.curMoves) do
    if (mv.pp or 1) > 0 then
      local def = battle.data.moves[mv.id]
      if def then
        local d = Arena.expected(battle, battle.player, battle.enemy, def)
        if d > bestDmg then best, bestDmg = mv, d end
      end
    end
  end
  return best
end

-- True expected damage, used both by the greedy player and by the scoring
-- of a chooser's pick.  Independent of the mod's own estimator on purpose:
-- if the mod's estimate were the yardstick, the mod would score 100% by
-- construction.
function Arena.expected(battle, attacker, defender, def)
  if not def or (def.power or 0) <= 0 then return 0 end
  local mult = TypeChart.effectiveness(def.type, defender.curTypes)
  local stab = 10
  for _, t in ipairs(attacker.curTypes) do
    if t == def.type then stab = 15 break end
  end
  local typeRec = battle.data.type_chart.types
    and battle.data.type_chart.types[def.type]
  local special = typeRec and typeRec.category == "special"
  local atk = attacker.curStats[special and "special" or "attack"]
  local dfn = defender.curStats[special and "special" or "defense"]
  local level = attacker.mon.level
  local base = math.floor(math.floor(math.floor(
    2 * level / 5 + 2) * def.power * atk / math.max(1, dfn)) / 50) + 2
  return base * mult / 10 * stab / 10 * (def.accuracy or 100) / 100
end

-- Deep-copy a battler spec list so each run starts from full HP/PP.
function Arena.freshMoves(moves)
  local out = {}
  for i, mv in ipairs(moves) do
    out[i] = { id = mv.id, pp = mv.pp }
  end
  return out
end

-- The mod's decision function, reached the way the ENGINE reaches it: through
-- the `battle.enemy_action` hook chain, not a `trainer.brain` field.
--
-- The mod used to patch every trainer with a brain field, and these suites
-- read it directly.  That coupled the tests to an implementation detail --
-- and hid a real bug, because a trainer registered after the mod loaded
-- never got patched and silently fell back to vanilla AI.  Going through the
-- hook means the tests exercise the same seam the game does.
function Arena.brainOf(run)
  local Runtime = require("src.mods.Runtime")
  return function(battle)
    -- vanilla link returns nil so "no opinion" is distinguishable from an
    -- action; callers supply their own fallback.
    return Runtime.call("battle.enemy_action", function() return nil end, battle)
  end
end

return Arena

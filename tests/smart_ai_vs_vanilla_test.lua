-- Standalone: luajit mods/smart_ai/tests/smart_ai_vs_vanilla_test.lua
--
-- Head-to-head: the SAME battle position decided by vanilla AI and by the
-- mod's brain, so the difference is attributable to the AI alone.
--
-- Two things make this a fair fight rather than a rigged demo:
--
--   1. Vanilla gets its real scoring layers.  TrainerAI.chooseMove only runs
--      the three-layer model when battle.enemyAIMods is set (BattleState
--      copies it from trainer.aiMods); with no aiMods it returns
--      usable[rng(1,#usable)] -- literally random.  Comparing against a coin
--      flip would prove nothing, so every position below sets aiMods = {1,2,3},
--      which is what a real scoring trainer carries.
--
--   2. Both sides see an identical position and an identical RNG.  The only
--      variable is which chooser runs.
--
-- Runs on the ROM-free fixture dataset, so it needs no imported ROM.
-- Locate this mod's own tests/ directory before anything else: run from the
-- game root (mods/smart_ai/tests/x.lua) `tests.` would resolve to the GAME's
-- tests/, not ours.  arg[0] is the suite path, so the mod root is two levels
-- up from it.
do
  local here = (arg and arg[0] or ""):match("^(.*)/tests/[^/]+$")
  if here and here ~= "" then
    package.path = here .. "/?.lua;" .. here .. "/?/init.lua;" .. package.path
  end
end
local Bootstrap = require("tests._bootstrap")
if not Bootstrap.require(...) then return end
love = love or require("tests.love_stub")

local T = require("tests.modkit")
local Arena = require("tests._arena")
local TrainerAI = require("src.battle.TrainerAI")
local TypeChart = require("src.battle.TypeChart")

local run = T.sdk.loadMod(Bootstrap.modPath())
T.eq(#run.errors, 0, "mod loads clean (" .. tostring(run.errors[1]) .. ")")

local Data = run.data
TypeChart.load(Data)

-- reached through the battle.enemy_action hook, the same seam the engine
-- uses -- not a trainer.brain field (see smart_ai_engine_test.lua for why)
local brain = Arena.brainOf(run)
T.check(type(brain) == "function", "the mod's brain is reachable")

-- ---------------------------------------------------------------- position

-- Only the fields both choosers read.  Fixture type chart is the
-- GRASS/FIRE/WATER triangle: FIRE->GRASS is 20 (2x), FIRE->WATER is 5 (0.5x).
local function battler(types, moves, hp, level)
  return {
    curTypes = types,
    curMoves = moves,
    curStats = { hp = 100, attack = 50, defense = 50, speed = 50, special = 50 },
    stages = {},
    mon = { level = level or 20, hp = hp or 100,
            stats = { hp = 100 }, status = nil },
  }
end

-- rng is fixed and deterministic: vanilla's tie-break and the brain both see
-- the same stream, so a difference in choice is a difference in reasoning.
local function position(enemyTypes, enemyMoves, playerTypes, playerHp)
  local battle
  battle = {
    kind = "trainer",
    trainer = Data.trainers.OPP_FIX_YOUNGSTER,
    data = Data,
    ruleset = { enemyUnlimitedPP = true },
    rng = function(a, _) return a end,
    -- the real three-layer model, the thing vanilla AI actually is
    enemyAIMods = { 1, 2, 3 },
    enemy = battler(enemyTypes, enemyMoves),
    player = battler(playerTypes, { { id = "FIX_TACKLE", pp = 35 } }, playerHp),
  }
  return battle
end

-- vanilla's answer for a position: the engine's own chooser, untouched.
local function vanillaPick(battle)
  -- aiLayer2 is per-send-out state chooseMove increments; reset so repeated
  -- probes of the same position are not perturbed by call order.
  battle.enemy.aiLayer2 = 0
  return TrainerAI.chooseMove(battle.enemy, battle.rng, battle)
end

local function brainPick(battle)
  return brain(battle)
end

-- ------------------------------------------------- 1. the type-matchup miss

-- Enemy is FIRE with a neutral 50-power move and a 2x 40-power move.
-- Vanilla layer 3 nudges the super-effective move by -1 (10 -> 9) and the
-- neutral one stays 10, so vanilla DOES find this one. This position is the
-- control: it proves the harness is not simply making vanilla look bad.
do
  local battle = position({ "FIRE" }, {
    { id = "FIX_CUT", pp = 30 },       -- NORMAL 50, neutral
    { id = "FIX_EMBERISH", pp = 25 },  -- FIRE 40, 2x into GRASS
  }, { "GRASS" })

  T.eq(vanillaPick(battle).id, "FIX_EMBERISH",
    "control: vanilla layer 3 DOES find a super-effective move")
  T.eq(brainPick(battle).id, "FIX_EMBERISH",
    "the brain agrees where vanilla is already right")
end

-- ------------------------------------------------- 2. resisted-move blunder

-- Now the type nudge points the WRONG way. Enemy is FIRE against a WATER
-- player: FIX_EMBERISH is resisted (0.5x, 20 power effective) while FIX_CUT
-- is neutral 50. Vanilla layer 3 discourages the resisted move only when a
-- "better move" is known, so it does avoid it here -- but it cannot tell that
-- FIX_TACKLE (40) and FIX_CUT (50) differ, because nothing in vanilla reads
-- power at all.
do
  local battle = position({ "FIRE" }, {
    { id = "FIX_TACKLE", pp = 35 },  -- NORMAL 40, neutral
    { id = "FIX_CUT", pp = 30 },     -- NORMAL 50, neutral, strictly better
  }, { "WATER" })

  local v = vanillaPick(battle)
  local b = brainPick(battle)

  -- Both moves score 10 for vanilla (same type, neither status, no better-move
  -- discouragement applies to a neutral move) so it takes the first minimum.
  T.eq(v.id, "FIX_TACKLE",
    "vanilla picks the WEAKER of two identical-type moves (it never reads power)")
  T.eq(b.id, "FIX_CUT",
    "the brain picks the strictly stronger move")
  T.check(v.id ~= b.id,
    "this position is a real disagreement, not a shared answer")
end

-- ------------------------------------------------- 3. accuracy weighting

-- FIX_CUT is 50 power at 95% accuracy = 47.5 expected.
-- FIX_TACKLE is 40 power at 100% = 40. The brain prefers Cut.
-- Vanilla scores both 10 and takes the first.
do
  local battle = position({ "NORMAL" }, {
    { id = "FIX_CUT", pp = 30 },
    { id = "FIX_TACKLE", pp = 35 },
  }, { "NORMAL" })

  T.eq(brainPick(battle).id, "FIX_CUT",
    "the brain weights power by accuracy (50x0.95 > 40x1.00)")
end

-- ------------------------------------------------- 4. the finisher

-- Player is at 8 HP. Under `brutal` the brain prefers a move that kills.
-- Vanilla has no concept of the target's remaining HP at all.
do
  run.loader.modOptions.smart_ai = { omniscient = false }
  local battle = position({ "FIRE" }, {
    { id = "FIX_CUT", pp = 30 },
    { id = "FIX_EMBERISH", pp = 25 },
  }, { "GRASS" }, 8)

  T.eq(brainPick(battle).id, "FIX_EMBERISH",
    "brutal reaches for the lethal move")
  run.loader.modOptions.smart_ai = { omniscient = false }
end

-- (the old "faithful is identical" case went with the AI SKILL option.)

-- ------------------------------------------------- 6. the scoreboard

-- Across a sweep of positions, count how often each chooser takes the move
-- with the highest true expected damage. This is the summary number: it says
-- how much better the brain is, rather than asserting one hand-picked case.

local function expectedDamage(battle, mv)
  local def = Data.moves[mv.id]
  if not def or (def.power or 0) <= 0 then return 0 end
  local mult = 10
  for _, row in ipairs(Data.type_chart.matchups) do
    if row.attacker == def.type then
      for _, dt in ipairs(battle.player.curTypes) do
        if row.defender == dt then
          mult = math.floor(mult * row.multiplier / 10)
          break
        end
      end
    end
  end
  local stab = 10
  for _, t in ipairs(battle.enemy.curTypes) do
    if t == def.type then stab = 15 break end
  end
  return def.power * mult / 10 * stab / 10 * (def.accuracy or 100) / 100
end

local function bestPossible(battle)
  local best = -1
  for _, mv in ipairs(battle.enemy.curMoves) do
    local d = expectedDamage(battle, mv)
    if d > best then best = d end
  end
  return best
end

local MOVE_SETS = {
  { { id = "FIX_CUT", pp = 30 }, { id = "FIX_EMBERISH", pp = 25 } },
  { { id = "FIX_TACKLE", pp = 35 }, { id = "FIX_CUT", pp = 30 } },
  { { id = "FIX_TACKLE", pp = 35 }, { id = "FIX_EMBERISH", pp = 25 } },
  { { id = "FIX_CUT", pp = 30 }, { id = "FIX_TACKLE", pp = 35 },
    { id = "FIX_EMBERISH", pp = 25 } },
}
local ENEMY_TYPES = { { "FIRE" }, { "NORMAL" }, { "WATER" } }
local PLAYER_TYPES = { { "GRASS" }, { "WATER" }, { "FIRE" }, { "NORMAL" } }

local vanillaOptimal, brainOptimal, total = 0, 0, 0
for _, moves in ipairs(MOVE_SETS) do
  for _, et in ipairs(ENEMY_TYPES) do
    for _, pt in ipairs(PLAYER_TYPES) do
      local battle = position(et, moves, pt)
      local ceiling = bestPossible(battle)
      total = total + 1
      if expectedDamage(battle, vanillaPick(battle)) >= ceiling then
        vanillaOptimal = vanillaOptimal + 1
      end
      if expectedDamage(battle, brainPick(battle)) >= ceiling then
        brainOptimal = brainOptimal + 1
      end
    end
  end
end

print(("\n  optimal-move rate over %d positions:"):format(total))
print(("    vanilla AI : %2d/%d  (%d%%)")
  :format(vanillaOptimal, total, math.floor(vanillaOptimal / total * 100)))
print(("    smart_ai   : %2d/%d  (%d%%)\n")
  :format(brainOptimal, total, math.floor(brainOptimal / total * 100)))

T.eq(brainOptimal, total,
  "the brain takes the highest-expected-damage move in every position")
T.check(brainOptimal > vanillaOptimal,
  ("the brain beats vanilla on the sweep (%d vs %d of %d)")
    :format(brainOptimal, vanillaOptimal, total))

run.release()
T.finish("smart_ai vs vanilla")

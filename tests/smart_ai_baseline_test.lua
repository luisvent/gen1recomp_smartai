-- Standalone: luajit mods/smart_ai/tests/smart_ai_baseline_test.lua
--
-- THE BASELINE.  Runs vanilla AI and the mod's brain through the same
-- scenario library and prints a scoreboard: single-position optimal-move
-- rate, and head-to-head multi-turn battle outcomes.
--
-- This is the number every later change is measured against.  Adding
-- foresight must not regress the no-foresight column.
--
-- Fairness rules, enforced by construction:
--   * vanilla runs the ENGINE'S OWN TrainerAI.chooseMove with aiMods set,
--     so it is the real three-layer model and not a random picker
--   * both choosers see an identical position and an identical RNG stream
--   * "optimal" is scored by Arena.expected, which is INDEPENDENT of the
--     mod's own estimator -- otherwise the mod would score 100% by
--     construction rather than by being right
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
local Scenarios = require("tests._scenarios")
local TrainerAI = require("src.battle.TrainerAI")
local TypeChart = require("src.battle.TypeChart")

local run = T.sdk.loadMod(Bootstrap.modPath())
T.eq(#run.errors, 0, "mod loads clean (" .. tostring(run.errors[1]) .. ")")

local Data = run.data
local ruleset = require("src.battle.rulesets.gen1_faithful")

-- add the arena's test moves to this run's dataset (a fresh per-load table)
Scenarios.register(Data)

TypeChart.load(Data)

local brain = Arena.brainOf(run)
T.check(type(brain) == "function", "the brain is attached")

-- ---------------------------------------------------------------- choosers

local function vanillaChooser(battle)
  battle.enemy.aiLayer2 = 0
  return TrainerAI.chooseMove(battle.enemy, battle.rng, battle)
end

local function brainChooser(battle)
  -- the brain returns nil to mean "defer"; the arena needs a move, so fall
  -- back to vanilla exactly as BattleState:vanillaEnemyAction would
  return brain(battle) or vanillaChooser(battle)
end

-- ---------------------------------------------------------------- single positions

local function buildPosition(scn, rng)
  local enemy = Arena.battler({
    name = "AI", types = scn.enemy.types,
    moves = Arena.freshMoves(scn.enemy.moves),
    hp = scn.enemy.hp, attack = scn.enemy.attack, defense = scn.enemy.defense,
    speed = scn.enemy.speed, special = scn.enemy.special,
  })
  local player = Arena.battler({
    name = "PLAYER", types = scn.player.types, isPlayer = true,
    moves = Arena.freshMoves(scn.player.moves or { { id = "AR_STRIKE", pp = 20 } }),
    hp = scn.player.hp, attack = scn.player.attack, defense = scn.player.defense,
    speed = scn.player.speed, special = scn.player.special,
  })
  return Arena.battle({
    data = Data, ruleset = ruleset, trainer = Data.trainers.OPP_FIX_YOUNGSTER,
    enemy = enemy, player = player, rng = rng or Arena.maxRng(),
  })
end

local function bestExpected(battle)
  local best = -1
  for _, m in ipairs(battle.enemy.curMoves) do
    local d = Arena.expected(battle, battle.enemy, battle.player,
                             battle.data.moves[m.id])
    if d > best then best = d end
  end
  return best
end

print("\n  ---- single positions: does the chooser take the best move? ----")
local vOpt, bOpt = 0, 0
for _, scn in ipairs(Scenarios.POSITIONS) do
  local vBattle = buildPosition(scn)
  local bBattle = buildPosition(scn)
  local ceiling = bestExpected(vBattle)

  local vPick = vanillaChooser(vBattle)
  local bPick = brainChooser(bBattle)
  local vGood = Arena.expected(vBattle, vBattle.enemy, vBattle.player,
                               Data.moves[vPick.id]) >= ceiling
  local bGood = Arena.expected(bBattle, bBattle.enemy, bBattle.player,
                               Data.moves[bPick.id]) >= ceiling
  if vGood then vOpt = vOpt + 1 end
  if bGood then bOpt = bOpt + 1 end

  print(("    %-22s vanilla %-9s %s   brain %-9s %s")
    :format(scn.name,
            vPick.id:gsub("^AR_", ""), vGood and "ok" or "MISS",
            bPick.id:gsub("^AR_", ""), bGood and "ok" or "MISS"))

  -- every position must be one the brain solves; a MISS here is a real
  -- regression in the estimator, not a scoreboard curiosity
  T.check(bGood, ("brain takes the best move: %s (%s)")
    :format(scn.name, scn.note))
end

local total = #Scenarios.POSITIONS
print(("\n    vanilla %d/%d (%d%%)   brain %d/%d (%d%%)")
  :format(vOpt, total, math.floor(vOpt / total * 100),
          bOpt, total, math.floor(bOpt / total * 100)))

T.eq(bOpt, total, "the brain is optimal on every single position")
T.check(bOpt > vOpt, ("the brain beats vanilla on positions (%d vs %d)")
  :format(bOpt, vOpt))

-- ---------------------------------------------------------------- multi-turn battles

local function buildBattle(scn, rng)
  local enemy = Arena.battler({
    name = "AI", types = scn.enemy.types,
    moves = Arena.freshMoves(scn.enemy.moves),
    hp = scn.enemy.hp, attack = scn.enemy.attack, defense = scn.enemy.defense,
    speed = scn.enemy.speed, special = scn.enemy.special,
  })
  local player = Arena.battler({
    name = "PLAYER", types = scn.player.types, isPlayer = true,
    moves = Arena.freshMoves(scn.player.moves),
    hp = scn.player.hp, attack = scn.player.attack, defense = scn.player.defense,
    speed = scn.player.speed, special = scn.player.special,
  })
  return Arena.battle({
    data = Data, ruleset = ruleset, trainer = Data.trainers.OPP_FIX_YOUNGSTER,
    enemy = enemy, player = player, rng = rng,
  })
end

-- Every battle is run over many seeds and reported as a win RATE.  A single
-- run would be one sample of a stochastic process (accuracy rolls, damage
-- rolls, speed ties) and could flip on noise; the per-scenario rate is what
-- actually says whether one chooser is better at that fight.
--
-- Both choosers get the SAME seed for the same run index, so they face the
-- same rolls in the same order -- paired sampling, not two independent draws.
local SEEDS = 60

local function winRate(scn, chooser)
  local wins = 0
  for seed = 1, SEEDS do
    local battle = buildBattle(scn, Arena.seededRng(seed * 7919))
    if (Arena.run(battle, chooser, Arena.greedyPlayer)) == "enemy" then
      wins = wins + 1
    end
  end
  return wins
end

print(("\n  ---- multi-turn battles: win rate over %d seeds each ----"):format(SEEDS))
print("    (identical player policy and identical seeds; only the AI differs)")

local vTotal, bTotal = 0, 0
for _, scn in ipairs(Scenarios.BATTLES) do
  local v = winRate(scn, vanillaChooser)
  local b = winRate(scn, brainChooser)
  vTotal, bTotal = vTotal + v, bTotal + b

  local delta = b - v
  print(("    %-20s vanilla %3d%%   brain %3d%%   %+d")
    :format(scn.name, math.floor(v / SEEDS * 100),
            math.floor(b / SEEDS * 100), delta))
end

local runs = #Scenarios.BATTLES * SEEDS
print(("\n    OVERALL  vanilla %d/%d (%d%%)   brain %d/%d (%d%%)")
  :format(vTotal, runs, math.floor(vTotal / runs * 100),
          bTotal, runs, math.floor(bTotal / runs * 100)))

T.check(bTotal > vTotal,
  ("the brain wins more battles than vanilla overall (%d vs %d of %d)")
    :format(bTotal, vTotal, runs))

-- ---------------------------------------------------------------- the pinned baseline
--
-- The recorded reference point, asserted as a FLOOR rather than an exact
-- value: the arena is stochastic, so pinning an exact win count would make
-- this suite flaky, while a floor still catches a real regression.
--
-- These are the numbers every later change is measured against.  Adding
-- foresight must not push the no-foresight brain below this line.
local BASELINE_BRAIN_FLOOR = 0.90   -- observed 100%
local BASELINE_VANILLA_CAP = 0.60   -- observed  44%

T.check(bTotal / runs >= BASELINE_BRAIN_FLOOR,
  ("brain win rate %.0f%% is at or above the pinned %.0f%% baseline")
    :format(bTotal / runs * 100, BASELINE_BRAIN_FLOOR * 100))
T.check(vTotal / runs <= BASELINE_VANILLA_CAP,
  ("vanilla stays at or below its pinned %.0f%% baseline (got %.0f%%) -- "
   .. "if this fails the SCENARIOS got easier, not vanilla smarter")
    :format(BASELINE_VANILLA_CAP * 100, vTotal / runs * 100))

-- Separation is the property that actually matters: at least a third of the
-- battle scenarios must be ones the two choosers genuinely disagree about.
-- Without this, a suite of scenarios both AIs win 100% of would "pass"
-- while measuring nothing at all -- which is exactly the state this suite
-- was in before the scenarios were tuned against measured engine damage.
local discriminating = 0
for _, scn in ipairs(Scenarios.BATTLES) do
  local v = winRate(scn, vanillaChooser)
  local b = winRate(scn, brainChooser)
  if b - v >= SEEDS * 0.25 then discriminating = discriminating + 1 end
end
T.check(discriminating >= #Scenarios.BATTLES / 3,
  ("%d of %d battle scenarios separate the two AIs")
    :format(discriminating, #Scenarios.BATTLES))

print("")
run.release()
T.finish("smart_ai baseline")

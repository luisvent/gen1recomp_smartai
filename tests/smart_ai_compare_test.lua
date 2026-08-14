-- Standalone: luajit mods/smart_ai/tests/smart_ai_compare_test.lua
--
-- VANILLA vs SMART_AI, measured. Two scenario sets, one report each:
--
--   TEAM      20 multi-Pokemon fights covering bench knowledge, switching,
--             move quality and attrition
--   FEATURE   10 fights each built so ONE capability decides it -- sleep,
--             paralysis, poison, setup, healing, multi-hit, Explosion,
--             recoil, drain
--
-- This replaces two suites that carried identical measure-and-report loops;
-- that loop now lives in Team.compare().  Every assertion is preserved.
--
-- Fairness rules, enforced by construction:
--   * vanilla runs the ENGINE'S OWN TrainerAI.chooseMove with aiMods set, so
--     it is the real three-layer model and not a random picker
--   * both choosers see identical seeds and an identical player policy
--   * separation is measured on win rate OR mons-remaining, because win rate
--     saturates on fights vanilla also wins but limps out of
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
local Team = require("tests._teamarena")
local Scenarios = require("tests._scenarios")
local TrainerAI = require("src.battle.TrainerAI")
local TypeChart = require("src.battle.TypeChart")

local run = T.sdk.loadMod(Bootstrap.modPath())
T.eq(#run.errors, 0, "mod loads clean (" .. tostring(run.errors[1]) .. ")")

local Data = run.data
Scenarios.register(Data)
TypeChart.load(Data)

local ruleset = require("src.battle.rulesets.gen1_faithful")
local brain = Arena.brainOf(run)

local function omniscient(on)
  run.loader.modOptions.smart_ai = { omniscient = on }
end

local function vanillaChooser(battle)
  battle.enemy.aiLayer2 = 0
  return TrainerAI.chooseMove(battle.enemy, battle.rng, battle)
end

local function brainChooser(battle)
  return brain(battle) or vanillaChooser(battle)
end

local function build(scn, rng)
  return Team.battle({
    data = Data, ruleset = ruleset,
    trainer = Data.trainers.OPP_FIX_YOUNGSTER,
    playerTeam = Team.fresh(scn.player),
    enemyTeam = Team.fresh(scn.enemy),
    rng = rng,
  })
end

local COLUMNS = {
  { label = "vanilla",    fn = vanillaChooser },
  { label = "blind",      fn = brainChooser, before = function() omniscient(false) end },
  { label = "omniscient", fn = brainChooser, before = function() omniscient(true) end },
}

-- Shared assertions for either report.
local function assertReport(r, tag)
  local v, b, o = r.totals.vanilla, r.totals.blind, r.totals.omniscient

  T.check(b > v,
    ("%s: smart_ai beats vanilla (%d vs %d of %d)"):format(tag, b, v, r.runs))
  T.check(o >= b,
    ("%s: omniscient is at least as good as blind (%d vs %d)")
      :format(tag, o, b))

  -- Separation on EITHER axis.  Win rate saturates: on several fights
  -- vanilla also wins but limps out a mon down, which is a real difference
  -- in play that a wins-only metric hides.
  local separated, flat = 0, {}
  for _, row in ipairs(r.rows) do
    local bestWin = math.max(row.blind.wins, row.omniscient.wins)
    local bestMons = math.max(row.blind.mons, row.omniscient.mons)
    if bestWin - row.vanilla.wins >= r.seeds * 0.15
       or bestMons - row.vanilla.mons >= 0.4 then
      separated = separated + 1
    end
    -- a scenario NEITHER side can win measures nothing at all; that is a
    -- broken scenario, not a hard one, and it is how a suite quietly stops
    -- testing anything
    if row.vanilla.wins == 0 and row.omniscient.wins == 0 then
      flat[#flat + 1] = row.name
    end
  end

  T.eq(#flat, 0,
    ("%s: no scenario is unwinnable for both AIs (flat: %s)")
      :format(tag, #flat > 0 and table.concat(flat, ", ") or "none"))

  T.check(separated >= math.ceil(r.scenarios * 0.25),
    ("%s: %d of %d scenarios separate the AIs (need %d)")
      :format(tag, separated, r.scenarios, math.ceil(r.scenarios * 0.25)))

  return separated
end

-- ---------------------------------------------------------------- team fights

local teams = Team.compare({
  title = "TEAM BATTLES (bench knowledge, switching, attrition)",
  scenarios = Scenarios.TEAMS, build = build, choosers = COLUMNS, seeds = 40,
})
assertReport(teams, "teams")

-- ---------------------------------------------------------------- feature fights

local features = Team.compare({
  title = "FEATURE SCENARIOS (one capability decides each)",
  scenarios = Scenarios.FEATURE_TEAMS, build = build, choosers = COLUMNS,
  seeds = 40,
})
assertReport(features, "features")

-- ---------------------------------------------------------------- behaviour checks
--
-- Things a win rate cannot show.

-- Blind must remain attack-only: switching is foresight-gated, so a blind
-- run must never emit a switch action.  Checked directly rather than
-- inferred from scores.
do
  omniscient(false)
  local battle = build(Scenarios.TEAMS[1], Arena.seededRng(4242))
  local sawSwitch = false
  for turn = 1, 30 do
    battle.turnCount = turn
    local action = brainChooser(battle)
    if type(action) == "table" and action.special == "aiSwitch" then
      sawSwitch = true
      break
    end
    Arena.strike(battle, battle.player, battle.enemy, Team.greedyPlayer(battle))
    if battle.enemy.mon.hp <= 0 then break end
  end
  T.check(not sawSwitch, "blind foresight never switches (attack-only)")
end

-- ...and omniscient DOES switch, or the gate above is vacuous.
do
  omniscient(true)
  local sawSwitch = false
  for _, scn in ipairs(Scenarios.TEAMS) do
    for seed = 1, 10 do
      local battle = build(scn, Arena.seededRng(seed * 31))
      for turn = 1, 20 do
        battle.turnCount = turn
        local action = brainChooser(battle)
        if type(action) == "table" and action.special == "aiSwitch" then
          sawSwitch = true
          break
        end
        Arena.strike(battle, battle.player, battle.enemy,
                     Team.greedyPlayer(battle))
        if battle.enemy.mon.hp <= 0 then break end
      end
      if sawSwitch then break end
    end
    if sawSwitch then break end
  end
  T.check(sawSwitch, "omniscient foresight does switch when outmatched")
end

-- No switch loop.  Before hysteresis the AI could ping-pong forever:
-- switching changes HP on both sides, which flips which candidate scores
-- best, which switches back.  Twelve turns of switching, not one attack.
do
  omniscient(true)
  local worst, worstName = 0, nil
  for _, scn in ipairs(Scenarios.TEAMS) do
    local battle = build(scn, Arena.seededRng(7919))
    local switches, turns = 0, 0
    for turn = 1, 20 do
      battle.turnCount = turn
      local action = brainChooser(battle)
      turns = turns + 1
      if type(action) == "table" and action.special == "aiSwitch" then
        switches = switches + 1
        Team.switchEnemyTo(battle, action.index)
      else
        Arena.strike(battle, battle.enemy, battle.player, action)
      end
      Arena.strike(battle, battle.player, battle.enemy,
                   Team.greedyPlayer(battle))
      if battle.enemy.mon.hp <= 0 or battle.player.mon.hp <= 0 then break end
    end
    local rate = switches / math.max(1, turns)
    if rate > worst then worst, worstName = rate, scn.name end
  end
  T.check(worst <= 0.5,
    ("the AI never loops on switching (worst: %.0f%% of turns in %s)")
      :format(worst * 100, tostring(worstName)))
end

-- A losing TYPE matchup must trigger a switch even when raw damage numbers
-- look close.  Reported in play: Victreebel stayed in against Charizard
-- because early-game Charizard carries a weak EMBER, so the raw comparison
-- was 60 out / 80 in -- under the damage threshold, but an obvious loss.
do
  omniscient(true)
  local losing = Team.member({
    name = "AI-GRASS", types = { "GRASS", "POISON" },
    moves = { { id = "AR_VINE", pp = 25 } }, hp = 120, level = 20,
  })
  local answer = Team.member({
    name = "AI-WATER", types = { "WATER" },
    moves = { { id = "AR_SPLASH", pp = 25 }, { id = "AR_STRIKE", pp = 20 } },
    hp = 120, level = 20,
  })
  local sweeper = Team.member({
    name = "PL-FIRE", types = { "FIRE" },
    -- deliberately WEAK, so the damage gate stays silent and only the
    -- matchup check can fire
    moves = { { id = "AR_SPARK", pp = 25 } }, hp = 120, level = 20,
  })

  local battle = Team.battle({
    data = Data, ruleset = ruleset,
    trainer = Data.trainers.OPP_FIX_YOUNGSTER,
    enemyTeam = { losing, answer }, playerTeam = { sweeper },
    rng = Arena.seededRng(99),
  })
  local action = brainChooser(battle)
  T.check(type(action) == "table" and action.special == "aiSwitch",
    "a losing TYPE matchup triggers a switch even when raw scores are close")

  omniscient(false)
  local blindAction = brainChooser(battle)
  T.check(not (type(blindAction) == "table"
               and blindAction.special == "aiSwitch"),
    "blind still never switches, matchup or not")
  omniscient(true)
end

-- The arena must actually APPLY status, or the feature tier is theatre.
do
  local battle = build(Scenarios.FEATURE_TEAMS[1], Arena.seededRng(7919))
  local sleeper
  for _, mv in ipairs(battle.enemy.curMoves) do
    if mv.id == "AR_SPORE" then sleeper = mv end
  end
  T.check(sleeper ~= nil, "the sleep scenario really carries a sleep move")

  Arena.strike(battle, battle.enemy, battle.player, sleeper)
  T.eq(battle.player.mon.status, "SLP",
    "the arena applies sleep rather than treating it as a wasted turn")
  T.check(not Arena.canAct(battle, battle.player),
    "a sleeping battler cannot act")
end

do
  local battle = build(Scenarios.FEATURE_TEAMS[4], Arena.seededRng(7919))
  battle.player.mon.status = "PSN"
  local before = battle.player.mon.hp
  Arena.residual(battle.player)
  T.check(battle.player.mon.hp < before,
    ("poison damages at end of turn (%d -> %d)")
      :format(before, battle.player.mon.hp))
end

omniscient(false)
run.release()
T.finish("smart_ai compare")

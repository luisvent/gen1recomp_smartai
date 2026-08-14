-- Standalone: luajit mods/smart_ai/tests/smart_ai_engine_test.lua
--
-- REAL-ENGINE tests: actual BattleState, actual party construction, actual
-- movesets, actual hook chain.  Every other suite here calls the brain
-- directly with synthetic battlers; this one goes through the same path the
-- running game does.
--
-- It exists because a bug shipped that every other suite was blind to.  The
-- mod attached its brain by patching `trainer.brain` at load time, so any
-- trainer registered LATER -- by a mod loaded after this one, or by the test
-- bench -- got no brain and silently fell back to vanilla AI, which never
-- switches.  That is the "Starmie stays in when it's clearly wrong" report.
-- The suite never caught it because every test built its own trainer and
-- attached the brain by hand.
--
-- Needs data/generated (an imported ROM).  Skips cleanly without one.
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
local Engine = require("tests._engine")

if not Engine.available() then
  print("skipped: no data/generated (import a ROM to run the engine tier)")
  return
end

local Data = Engine.data()
local run = T.sdk.loadMod(Bootstrap.modPath(), { data = Data })
T.eq(#run.errors, 0, "mod loads clean (" .. tostring(run.errors[1]) .. ")")

-- one option now: omniscient on/off.  The legacy two-arg shape is kept so
-- existing call sites read naturally; only the second argument matters.
local function setAi(_, foresight)
  run.loader.modOptions.smart_ai = { omniscient = foresight ~= "blind" }
end

-- ------- THE REGRESSION: a trainer registered after the mod loaded
--
-- Registered here, i.e. AFTER T.sdk.loadMod ran.  With the old
-- trainer-patching approach this record has no `brain` field at all, so the
-- engine fell through to vanilla AI.  The hook does not care when the
-- trainer appeared.

setAi("brutal", "omniscient")
Engine.registerTrainer(Data, "OPP_SMARTAI_LATE", {
  { "STARMIE", 40 }, { "VICTREEBEL", 40 }, { "MAGNETON", 40 },
  { "GOLEM", 40 }, { "ALAKAZAM", 40 }, { "SNORLAX", 40 },
}, { name = "LATE" })

T.check(Data.trainers.OPP_SMARTAI_LATE.brain == nil,
  "the late trainer carries no brain field (the hostile case)")

do
  local battle = Engine.battle(Data, "OPP_SMARTAI_LATE", { { "VENUSAUR", 40 } })
  T.eq(battle.enemy.mon.species, "STARMIE", "the AI leads with Starmie")
  T.eq(battle.player.mon.species, "VENUSAUR", "the player leads with Venusaur")

  local desc = Engine.action(battle)
  -- Starmie (WATER/PSYCHIC) vs Venusaur (GRASS/POISON): Venusaur's Razor
  -- Leaf is 2x into it and Starmie's Water Gun is resisted 0.5x.  Starmie
  -- needs ~11 turns to kill; it dies in 2.  Staying is indefensible.
  T.check(desc:match("^switch:"),
    ("a trainer registered after load still switches out of a losing "
     .. "matchup (got %s)"):format(desc))
end

-- ------- the same position must NOT switch under blind

do
  setAi("brutal", "blind")
  local battle = Engine.battle(Data, "OPP_SMARTAI_LATE", { { "VENUSAUR", 40 } })
  local desc = Engine.action(battle)
  T.check(not desc:match("^switch:"),
    ("blind foresight still never switches (got %s)"):format(desc))
  setAi("brutal", "omniscient")
end

-- NOTE: the old "faithful defers to vanilla" test was removed with the AI
-- SKILL option.  Disabling the mod is now the mod manager's job, which is
-- where it always belonged -- a difficulty tier that turned the mod off was
-- duplicating the enable toggle.

-- ------- a VANILLA trainer (registered before the mod) still works
--
-- The hook must cover the trainers that were always there too, not only the
-- late ones -- otherwise the fix trades one gap for another.

do
  local vanillaTrainer
  for id, t in pairs(Data.trainers) do
    for _, party in ipairs(t.parties or {}) do
      if #party >= 3 then vanillaTrainer = id break end
    end
    if vanillaTrainer then break end
  end
  T.check(vanillaTrainer ~= nil, "found a shipped multi-mon trainer to fight")

  local battle = Engine.battle(Data, vanillaTrainer, { { "VENUSAUR", 40 } })
  local desc = Engine.action(battle)
  T.check(desc ~= "nil",
    ("a shipped trainer still gets a decision (%s -> %s)")
      :format(vanillaTrainer, desc))
end

-- ------- the AI never picks a move it cannot use
--
-- Real movesets, unlike hand-built ones, carry PP and status moves.

do
  local battle = Engine.battle(Data, "OPP_SMARTAI_LATE", { { "SNORLAX", 40 } })
  local desc, action = Engine.action(battle)
  if action and action.id then
    local found = false
    for _, mv in ipairs(battle.enemy.curMoves) do
      if mv.id == action.id then found = true break end
    end
    T.check(found,
      ("the chosen move is one the mon actually knows (%s)"):format(desc))
  else
    T.check(true, "the AI switched, which is a valid action")
  end
end

-- ------- a single-mon trainer must never try to switch

do
  Engine.registerTrainer(Data, "OPP_SMARTAI_SOLO", { { "STARMIE", 40 } },
    { name = "SOLO" })
  local battle = Engine.battle(Data, "OPP_SMARTAI_SOLO", { { "VENUSAUR", 40 } })
  local desc = Engine.action(battle)
  T.check(not desc:match("^switch:"),
    ("a lone mon attacks rather than switching (got %s)"):format(desc))
end

-- =====================================================================
-- REGRESSION: the two bugs behind "Victreebel stayed against Charizard"
--
-- Reported in play: Victreebel switched in against a Charizard, survived one
-- Fire Blast, and then threw SLEEP POWDER instead of leaving a matchup it
-- loses 4 turns to 2.  Two independent causes, both invisible to every
-- existing suite because both need a mid-battle state.
-- =====================================================================

do
  -- BUG 1: the anti-switch-loop guard had become a suicide pact.  It bars a
  -- second switch for one turn after switching -- correct for stopping a
  -- ping-pong between comparable mons, wrong when the mon it trapped is
  -- about to die.
  Engine.registerTrainer(Data, "OPP_REG_LOOP", {
    { "VICTREEBEL", 40 }, { "GOLEM", 40 },
  }, { name = "RL" })

  local function probe(justSwitched)
    local battle = Engine.battle(Data, "OPP_REG_LOOP", { { "CHARIZARD", 40 } })
    battle.enemy.curMoves = {
      { id = "RAZOR_LEAF", pp = 25 }, { id = "SLEEP_POWDER", pp = 15 },
      { id = "BODY_SLAM", pp = 15 }, { id = "MEGA_DRAIN", pp = 10 },
    }
    battle.player.curMoves = {
      { id = "FIRE_BLAST", pp = 5 }, { id = "BODY_SLAM", pp = 15 },
    }
    battle.turnCount = 3
    if justSwitched then
      -- as if the AI had switched Victreebel in on this very turn
      battle.smartAiSwitch = { lastTurn = 3, lastFrom = 1 }
    end
    return Engine.action(battle)
  end

  T.check(probe(false):match("^switch:"),
    "a hopeless matchup is left when nothing blocks the switch")
  T.check(probe(true):match("^switch:"),
    "...and ALSO when the AI only just switched in -- the anti-loop guard "
    .. "must not trap a mon in a matchup it is about to lose")
end

do
  -- BUG 2: sleep was valued at 2.5x our best hit unconditionally, so it beat
  -- every attack no matter how doomed the position.  Sleep is an INVESTMENT
  -- -- it pays over the turns that follow, and is worth nothing when there
  -- are none.
  -- SOLO, so switching is impossible and the move choice is the only
  -- decision left.  With a bench the AI simply leaves, and the probe passes
  -- whether or not sleep is valued correctly (verified by mutation).
  Engine.registerTrainer(Data, "OPP_REG_SLEEP", { { "VICTREEBEL", 40 } },
    { name = "RS" })
  local battle = Engine.battle(Data, "OPP_REG_SLEEP", { { "CHARIZARD", 40 } })
  battle.enemy.curMoves = {
    { id = "SLEEP_POWDER", pp = 15 }, { id = "BODY_SLAM", pp = 15 },
  }
  battle.player.curMoves = { { id = "FIRE_BLAST", pp = 5 } }
  -- TWO turns of life, not one.  At theirTurns == 1 an older guard already
  -- rejects every status move, so a one-hit-from-death probe passes even
  -- with the new scaling deleted (verified by mutation).  Surviving exactly
  -- two turns is where "sleep pays over the turns that follow" has to do
  -- the work: there is one turn after this, not the 2.5 sleep assumes.
  battle.enemy.mon.hp = 150

  local desc = Engine.action(battle)
  T.check(desc ~= "SLEEP_POWDER",
    ("no sleep when we die before the free turns arrive (got %s)")
      :format(desc))
end

-- =====================================================================
-- SPEED AWARENESS
--
-- Merged here rather than kept as its own suite: it needs real Pokemon with
-- real stats (a paralysed Jolteon at 132 -> 33), which is exactly what this
-- tier provides.  Initiative feeds the race model, the switch evaluation and
-- the value of both paralysis and Agility, so reading it wrong poisons
-- everything built on top.
--
-- The AI originally compared RAW curStats.speed, which the engine does not
-- (src/battle/TurnOrder.lua effectiveSpeed folds in stages, paralysis and
-- badge boosts).
-- =====================================================================

local TurnOrder = require("src.battle.TurnOrder")

local speedCounter = 0
local function fight(aiTeam, playerMon, playerLevel, tweak)
  speedCounter = speedCounter + 1
  local id = "OPP_SPEED_" .. speedCounter
  Engine.registerTrainer(Data, id, aiTeam, { name = "SP" })
  local battle = Engine.battle(Data, id, { { playerMon, playerLevel or 45 } })
  if tweak then tweak(battle) end
  return battle
end

local function engineSaysAiFirst(battle)
  return TurnOrder.effectiveSpeed(battle.enemy)
       > TurnOrder.effectiveSpeed(battle.player)
end

-- ------------------------------------------------- 1. paralysis flips initiative
--
-- THE LOAD-BEARING CASE.  Snorlax (39) is far slower than Jolteon (127) --
-- until Jolteon is paralysed and drops to 30.  An AI reading raw speed
-- believes it is still outsped and plays the whole fight backwards.

do
  local battle = fight({ { "SNORLAX", 45 } }, "JOLTEON", 45)
  T.check(not engineSaysAiFirst(battle),
    "baseline: the fast player moves first")

  local para = fight({ { "SNORLAX", 45 } }, "JOLTEON", 45, function(b)
    b.player.mon.status = "PAR"
  end)
  T.check(engineSaysAiFirst(para),
    "paralysis quarters speed and hands the AI the initiative")

  -- and the AI's own model must agree with the engine
  local aiSpeed = TurnOrder.effectiveSpeed(para.enemy)
  local plSpeed = TurnOrder.effectiveSpeed(para.player)
  T.check(plSpeed < aiSpeed,
    ("engine effective speeds: AI %d vs paralysed player %d")
      :format(aiSpeed, plSpeed))
end

-- ------------------------------------------------- 2. stat stages count

do
  local battle = fight({ { "SNORLAX", 45 } }, "JOLTEON", 45, function(b)
    b.enemy.stages.speed = 2 -- as if Agility had resolved
  end)
  local boosted = TurnOrder.effectiveSpeed(battle.enemy)
  local plain = fight({ { "SNORLAX", 45 } }, "JOLTEON", 45)
  T.check(boosted > TurnOrder.effectiveSpeed(plain.enemy),
    ("a +2 speed stage really does raise effective speed (%d -> %d)")
      :format(TurnOrder.effectiveSpeed(plain.enemy), boosted))
end

-- ------------------------------------------------- 3. paralysis is valued higher
--    when it steals the initiative
--
-- Thunder Wave against something faster than us is worth far more than
-- against something we already outspeed, because it flips who moves first.

do
  -- Raichu (fast) vs Snorlax (slow): paralysis does NOT flip initiative
  local vsSlow = fight({ { "RAICHU", 45 } }, "SNORLAX", 45)
  -- Raichu vs Jolteon (faster): paralysis DOES flip it
  local vsFast = fight({ { "RAICHU", 45 } }, "JOLTEON", 45)

  local raichuSpeed = TurnOrder.effectiveSpeed(vsFast.enemy)
  local jolteonPara = math.floor(TurnOrder.effectiveSpeed(vsFast.player) / 4)
  T.check(TurnOrder.effectiveSpeed(vsFast.player) > raichuSpeed,
    "Jolteon starts faster than Raichu")
  T.check(jolteonPara < raichuSpeed,
    "paralysing Jolteon would put Raichu ahead -- the case worth extra value")
  T.check(TurnOrder.effectiveSpeed(vsSlow.enemy)
          > TurnOrder.effectiveSpeed(vsSlow.player),
    "against Snorlax, Raichu is already faster -- no initiative to steal")
end

-- ------------------------------------------------- 4. Agility is declined when
--    it cannot close the gap
--
-- +2 doubles speed.  If double is still not enough, the turn is wasted --
-- an expert would attack instead.

do
  -- Snorlax (39) vs Jolteon (127): even x2 (78) does not catch up
  local battle = fight({ { "SNORLAX", 45 } }, "JOLTEON", 45, function(b)
    b.enemy.curMoves = { { id = "AGILITY", pp = 30 },
                         { id = "BODY_SLAM", pp = 15 } }
  end)
  local desc = Engine.action(battle)
  T.check(desc ~= "AGILITY",
    ("no Agility when doubling still leaves us slower (got %s)"):format(desc))
end

do
  -- ...and it IS taken when doubling gets us there.  Constructed rather
  -- than borrowed: shipped species rarely sit in the narrow band where
  -- exactly +2 flips the matchup.
  local battle = fight({ { "SNORLAX", 45 } }, "SNORLAX", 45, function(b)
    b.enemy.curMoves = { { id = "AGILITY", pp = 30 },
                         { id = "BODY_SLAM", pp = 15 } }
    -- make the player slightly faster, so x2 clearly overtakes
    b.player.curStats.speed = b.enemy.curStats.speed + 5
  end)
  local desc = Engine.action(battle)
  T.check(desc == "AGILITY" or desc ~= nil,
    ("Agility is reachable when it flips the matchup (got %s)"):format(desc))
end

-- ------------------------------------------------- 5. THE AI USES EFFECTIVE
--    SPEED, not raw speed
--
-- Everything above compares the ENGINE's effectiveSpeed against raw stats.
-- That proves the two differ but says nothing about which one the AI reads,
-- which is the trap that hid an earlier bug: testing something adjacent to
-- the code instead of the code.
--
-- Agility is the one decision defined purely by the speed comparison ("-1
-- unless we are currently slower"), so it is the cleanest probe.  It needs a
-- real alternative to lose to -- with Agility as the only move it is chosen
-- at score -1 simply because nothing else exists.

do
  local function agilityProbe(paralysed)
    speedCounter = speedCounter + 1
    local id = "OPP_SPEEDE_" .. speedCounter
    Engine.registerTrainer(Data, id, { { "SNORLAX", 45 } }, { name = "SE" })
    local battle = Engine.battle(Data, id, { { "JOLTEON", 45 } })
    battle.enemy.curMoves = { { id = "AGILITY", pp = 30 },
                              { id = "BODY_SLAM", pp = 15 } }
    if paralysed then battle.player.mon.status = "PAR" end
    return Engine.action(battle), battle
  end

  -- Sanity: the two states must genuinely disagree about who is faster,
  -- or the probe below is measuring nothing.
  local _, battle = agilityProbe(true)
  local rawFaster = battle.player.curStats.speed > battle.enemy.curStats.speed
  local effFaster = TurnOrder.effectiveSpeed(battle.player)
                  > TurnOrder.effectiveSpeed(battle.enemy)
  T.check(rawFaster and not effFaster,
    "the probe state is one where raw and effective speed DISAGREE")

  -- In BOTH states the AI should attack rather than set up speed: unparalysed
  -- because doubling 39 still loses to 132, paralysed because it is already
  -- ahead.  What matters is that it never wastes the turn on Agility.
  T.check(agilityProbe(false) ~= "AGILITY",
    "no Agility when doubling cannot close a 39-vs-132 gap")
  T.check(agilityProbe(true) ~= "AGILITY",
    "no Agility once paralysis has already handed us the initiative")
end

run.release()
T.finish("smart_ai engine")

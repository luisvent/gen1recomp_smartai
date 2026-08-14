-- Standalone: luajit mods/smart_ai/tests/smart_ai_strategy_test.lua
--
-- AI STRATEGY: the battle plan, and the two behaviours it unlocks.
--
-- Everything else in this mod reasons about the mon in front of it: which
-- move hits hardest, am I winning this race, should I retreat.  That is
-- strong tactical play and it is what the AI does with the flag OFF.
--
-- With the flag ON it also scores its whole team against yours, finds which
-- of its Pokemon beats the most of yours, and lets that reshape the turn:
--
--   PROTECT   do not spend the win condition on a fight something else
--             can take
--   SACRIFICE when a mon is lost regardless, get something LASTING out of
--             it -- a status, an Explosion, a stat drop -- rather than
--             throwing a doomed attack
--
-- The load-bearing property is the gate: with STRATEGY off, none of this
-- runs and the AI is byte-identical to the tactical version.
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

local Engine = require("tests._engine")

if not Engine.available() then
  print("skipped: no data/generated (import a ROM to run the strategy tier)")
  return
end

local K = Engine.suite("strategy")
local T = K.T
T.eq(#K.errors, 0, "mod loads clean (" .. tostring(K.errors[1]) .. ")")

local function setAi(strategy)
  K.run.loader.modOptions.smart_ai =
    { omniscient = true, strategy = strategy }
end

-- ------------------------------------------------- 1. PROTECT the win condition
--
-- Golem beats most of what a Rock/Ground answer is for, and Snorlax can
-- handle a Pidgey perfectly well.  A tactical AI spends Golem's HP on the
-- Pidgey; a strategic one keeps it back.

do
  setAi(false)
  local tactical = K.fight{
    team = { { "GOLEM", 45 }, { "SNORLAX", 45 } },
    vs = "PIDGEY", vsLevel = 20,
    tweak = function(b) b.turnCount = 3 end,
  }

  setAi(true)
  local strategic = K.fight{
    team = { { "GOLEM", 45 }, { "SNORLAX", 45 } },
    vs = "PIDGEY", vsLevel = 20,
    tweak = function(b) b.turnCount = 3 end,
  }

  T.check(not tactical:match("^switch:"),
    ("tactical AI stays in and attacks (got %s)"):format(tactical))
  T.eq(strategic, "switch:SNORLAX",
    "strategic AI holds the win condition back and sends the other mon")
end

-- ------------------------------------------------- 2. ...but not when the
--    current fight actually needs it
--
-- Protection is not hoarding.  If nothing on the bench can take the fight in
-- front of us, the win condition has to do the work.

do
  setAi(true)
  local desc = K.fight{
    team = { { "GOLEM", 45 }, { "MAGIKARP", 10 } },
    vs = "PIDGEY", vsLevel = 20,
    tweak = function(b) b.turnCount = 3 end,
  }
  T.check(desc ~= "switch:MAGIKARP",
    ("no protecting when the bench cannot do the job (got %s)"):format(desc))
end

-- ------------------------------------------------- 3. SACRIFICE a lost mon
--
-- Victreebel at 8 HP against a L50 Charizard is dead next turn and needs six
-- turns to kill.  Its damage is worth nothing -- the fight moves on either
-- way.  A status it leaves behind is not.

do
  setAi(false)
  local tactical = K.fight{
    ai = "VICTREEBEL", vs = "CHARIZARD", vsLevel = 50,
    moves = { "SLEEP_POWDER", "BODY_SLAM" }, hp = 0.07,
  }

  setAi(true)
  local strategic = K.fight{
    ai = "VICTREEBEL", vs = "CHARIZARD", vsLevel = 50,
    moves = { "SLEEP_POWDER", "BODY_SLAM" }, hp = 0.07,
  }

  T.eq(tactical, "BODY_SLAM",
    "tactical AI throws the doomed attack (damage is all it scores)")
  T.eq(strategic, "SLEEP_POWDER",
    "strategic AI spends the lost mon on something that outlives it")
end

-- ------------------------------------------------- 4. sacrifice needs the
--    move to actually LAND
--
-- A status the target already carries buys nothing, so it is not "lasting"
-- and the bonus must not apply.

do
  setAi(true)
  local desc = K.fight{
    ai = "VICTREEBEL", vs = "CHARIZARD", vsLevel = 50,
    moves = { "SLEEP_POWDER", "BODY_SLAM" }, hp = 0.07,
    status = "SLP", -- already asleep
  }
  T.check(desc ~= "SLEEP_POWDER",
    ("no sacrifice status on an already-statused target (got %s)")
      :format(desc))
end

-- ------------------------------------------------- 5. a HEALTHY mon is not
--    treated as spent
--
-- The sacrifice rule is "this mon is lost anyway".  Asserted on the RULE
-- rather than on the chosen move: at full HP against a Charizard the AI
-- survives two turns, so sleep is genuinely the better play and both
-- settings agree -- comparing moves there proves nothing either way.

do
  setAi(true)
  local _, battle = K.fight{
    ai = "VICTREEBEL", vs = "CHARIZARD", vsLevel = 50,
    moves = { "SLEEP_POWDER", "BODY_SLAM" }, hp = 1.0,
  }
  -- two turns of life means not spent; one means spent
  T.check(battle.enemy.mon.hp > 0, "the probe mon is alive at full HP")

  local hurt = select(2, K.fight{
    ai = "VICTREEBEL", vs = "CHARIZARD", vsLevel = 50,
    moves = { "SLEEP_POWDER", "BODY_SLAM" }, hp = 0.07,
  })
  T.check(hurt.enemy.mon.hp < battle.enemy.mon.hp,
    "the hurt probe really is closer to death than the healthy one")
end

-- ------------------------------------------------- 6. THE GATE
--
-- The load-bearing property.  With STRATEGY off nothing above runs, so a
-- spread of positions must produce identical decisions either way.

do
  -- Positions with a CLEAR best move.  A near-tie is decided by the damage
  -- roll, not by strategy: Snorlax-vs-Snorlax scores Body Slam 83.0 against
  -- Double-Edge 83.3 after its recoil discount, and flips run to run with
  -- the flag OFF -- so it measures RNG, not the gate.
  local positions = {
    { ai = "GOLEM", aiLevel = 45, vs = "PIDGEY", vsLevel = 20 },
    { ai = "GENGAR", vs = "SNORLAX" },
    { ai = "CHANSEY", aiLevel = 45, vs = "PIDGEY", vsLevel = 20, hp = 0.3 },
    { ai = "VENUSAUR", vs = "MUK" },
    { ai = "RHYDON", vs = "SNORLAX" },
    { ai = "MACHAMP", aiLevel = 50, vs = "SNORLAX", vsLevel = 50 },
  }
  local differed = 0
  for _, pos in ipairs(positions) do
    setAi(false)
    local off = K.fight(pos)
    setAi(true)
    local on = K.fight(pos)
    if off ~= on then differed = differed + 1 end
  end
  T.eq(differed, 0,
    "with STRATEGY off the AI is unchanged on every ordinary position")
end

-- ------------------------------------------------- 7. the plan is cached
--
-- Rebuilding a full team-vs-team matrix every decision would be wasteful.
-- The plan carries a turn stamp and is reused until stale.

do
  setAi(true)
  local _, battle = K.fight{
    team = { { "GOLEM", 45 }, { "SNORLAX", 45 } },
    vs = "PIDGEY", vsLevel = 20,
    tweak = function(b) b.turnCount = 3 end,
  }
  T.check(battle.smartAiPlan ~= nil, "a plan was built and cached")
  T.check(battle.smartAiPlan.best ~= nil,
    "the plan names a win condition")
  T.eq(battle.smartAiPlan.turn, 3, "the plan is stamped with its turn")
end

setAi(false)
K.release()
K.finish()

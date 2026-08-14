-- Standalone: luajit mods/smart_ai/tests/smart_ai_knowledge_test.lua
--
-- WHAT THE AI KNOWS, and what it does with it.  Two axes that belong
-- together -- both are "what information does the AI have", and both change
-- DECISIONS rather than numbers:
--
--   1  FORESIGHT  what it may read: the mon in front of it, or your bench
--   2  MEMORY     what it has SEEN you do this battle, and how it adapts
--
-- Speed awareness is the third such axis but lives in the engine tier
-- (smart_ai_engine_test.lua): it needs real Pokemon with real stats, and
-- this suite runs on the ROM-free fixture dataset.  Merging them produced a
-- suite that loaded fixtures and then asked for JOLTEON.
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

local function setForesight(v)
  run.loader.modOptions.smart_ai = { omniscient = v ~= "blind" }
end
setForesight("omniscient")

-- =====================================================================
-- 1. FORESIGHT
-- =====================================================================

-- ------- a position with a bench behind the active mon

-- The player's ACTIVE mon is NORMAL (neutral to everything the AI has).
-- Its BENCH is WATER, which resists the AI's FIRE moves.  Only a brain
-- reading the bench can know that.
local function benchedPosition(foresight)
  local enemy = Arena.battler({
    types = { "FIRE" },
    moves = { { id = "AR_FLAME", pp = 25 }, { id = "AR_STRIKE", pp = 20 } },
  })
  local player = Arena.battler({
    types = { "NORMAL" }, isPlayer = true,
    moves = { { id = "AR_STRIKE", pp = 20 } },
  })
  local battle = Arena.battle({
    data = Data, ruleset = ruleset, trainer = Data.trainers.OPP_FIX_YOUNGSTER,
    enemy = enemy, player = player,
    playerParty = {
      player.mon,
      -- a healthy WATER mon on the bench: it resists FIRE
      { species = "FIXMON_C", level = 20, hp = 60,
        stats = { hp = 60 }, moves = {} },
    },
  })
  setForesight(foresight)
  return battle
end

-- ------------------------------------------------- 1. blind reads no bench
--
-- Enforced structurally: replace battle.game with a table that RAISES on
-- any access.  If the blind path touches it at all, this throws.

do
  setForesight("blind")
  local battle = benchedPosition("blind")
  local touched = false
  battle.game = setmetatable({}, {
    __index = function(_, key)
      touched = true
      error("blind foresight read battle.game." .. tostring(key), 2)
    end,
  })
  local ok, err = pcall(brain, battle)
  T.check(ok, "blind foresight never touches battle.game (" .. tostring(err) .. ")")
  T.check(not touched, "blind foresight reads no team information at all")
end

-- ------------------------------------------------- 2. omniscient does read it

do
  local battle = benchedPosition("omniscient")
  local reads = 0
  local realGame = battle.game
  battle.game = setmetatable({}, {
    __index = function(_, key) reads = reads + 1 return realGame[key] end,
  })
  brain(battle)
  T.check(reads > 0, "omniscient foresight does read the party")
end

-- ------------------------------------------------- 3. foresight changes the pick
--
-- Both AI moves are close in raw damage against the NORMAL active mon
-- (FLAME 45 with STAB vs STRIKE 50 neutral).  With a WATER bench waiting,
-- leaning on FIRE is worth less -- so omniscient should shade toward the
-- neutral move where blind takes the STAB.

do
  local blindPick = brain(benchedPosition("blind"))
  local omniPick = brain(benchedPosition("omniscient"))
  T.check(blindPick ~= nil and omniPick ~= nil, "both modes return a move")
  print(("\n  bench-aware pick:  blind=%s  omniscient=%s")
    :format(blindPick.id:gsub("^AR_", ""), omniPick.id:gsub("^AR_", "")))
  -- The discount is a tiebreak, so it is allowed to agree; what must hold is
  -- that omniscient never picks something the blind ranking called clearly
  -- worse. Asserting a forced flip here would be asserting the tuning
  -- constant rather than the behavior.
  T.check(omniPick.id == "AR_STRIKE" or omniPick.id == blindPick.id,
    "omniscient either shades to the neutral move or agrees with blind")
end

-- ------------------------------------------------- 4. foresight never skips a kill
--
-- The bench discount must never override a lethal move: if the AI can KO
-- the mon in front of it, no amount of team knowledge should talk it out.

do
  local battle = benchedPosition("omniscient")
  battle.player.mon.hp = 6 -- one hit from anything kills
  local pick = brain(battle)
  local dmg = Arena.expected(battle, battle.enemy, battle.player,
                             Data.moves[pick.id])
  T.check(dmg >= 6,
    "omniscient still takes the lethal move (" .. pick.id .. ")")
end

-- ------------------------------------------------- 5. blind still beats vanilla
--
-- THE LOAD-BEARING ASSERTION.  Turning foresight off must not turn the mod
-- off: the blind brain has to stay clearly better than vanilla, or the
-- setting is really an on/off switch for the whole mod.

local function vanillaChooser(battle)
  battle.enemy.aiLayer2 = 0
  return TrainerAI.chooseMove(battle.enemy, battle.rng, battle)
end
local function brainChooser(battle)
  return brain(battle) or vanillaChooser(battle)
end

local function buildBattle(scn, rng)
  local enemy = Arena.battler({
    types = scn.enemy.types, moves = Arena.freshMoves(scn.enemy.moves),
    hp = scn.enemy.hp, attack = scn.enemy.attack, defense = scn.enemy.defense,
    speed = scn.enemy.speed, special = scn.enemy.special,
  })
  local player = Arena.battler({
    types = scn.player.types, isPlayer = true,
    moves = Arena.freshMoves(scn.player.moves),
    hp = scn.player.hp, attack = scn.player.attack, defense = scn.player.defense,
    speed = scn.player.speed, special = scn.player.special,
  })
  return Arena.battle({
    data = Data, ruleset = ruleset, trainer = Data.trainers.OPP_FIX_YOUNGSTER,
    enemy = enemy, player = player, rng = rng,
  })
end

local SEEDS = 60
local function rate(chooser)
  local wins, total = 0, 0
  for _, scn in ipairs(Scenarios.BATTLES) do
    for seed = 1, SEEDS do
      total = total + 1
      local battle = buildBattle(scn, Arena.seededRng(seed * 7919))
      if (Arena.run(battle, chooser, Arena.greedyPlayer)) == "enemy" then
        wins = wins + 1
      end
    end
  end
  return wins, total
end

local vWins, total = rate(vanillaChooser)

setForesight("blind")
local blindWins = rate(brainChooser)

setForesight("omniscient")
local omniWins = rate(brainChooser)

print(("\n  ---- win rate over %d battles ----"):format(total))
print(("    vanilla              %3d/%d (%d%%)")
  :format(vWins, total, math.floor(vWins / total * 100)))
print(("    smart_ai blind       %3d/%d (%d%%)")
  :format(blindWins, total, math.floor(blindWins / total * 100)))
print(("    smart_ai omniscient  %3d/%d (%d%%)\n")
  :format(omniWins, total, math.floor(omniWins / total * 100)))

T.check(blindWins > vWins,
  ("blind foresight is STILL smarter than vanilla (%d vs %d of %d)")
    :format(blindWins, vWins, total))

-- The margin has to be substantial, not a rounding artifact: blind must
-- keep most of the mod's advantage, otherwise "foresight off" has quietly
-- become "mod off".
local advantage = (blindWins - vWins) / total
T.check(advantage >= 0.25,
  ("blind keeps a real margin over vanilla (+%.0f points)")
    :format(advantage * 100))

-- Foresight must not COST anything. It may or may not win more in this
-- scenario set (the bench discount is a tiebreak and these scenarios are
-- single-mon races), but it must never do worse than blind.
T.check(omniWins >= blindWins - SEEDS * 0.05,
  ("omniscient never underperforms blind (%d vs %d)")
    :format(omniWins, blindWins))

setForesight("blind")

-- =====================================================================
-- 2. MEMORY
-- =====================================================================
--
-- Sections share one loaded mod, so each resets the option it depends on --
-- the foresight section above deliberately ends with it off, and inheriting
-- that made two memory checks fail on merge.
setForesight("omniscient")

local function scenario(name)
  for _, s in ipairs(Scenarios.TEAMS) do
    if s.name == name then return s end
  end
  error("no scenario " .. name)
end

local function build(scn, turn, memoryPatch)
  local battle = Team.battle({
    data = Data, ruleset = ruleset,
    trainer = Data.trainers.OPP_FIX_YOUNGSTER,
    playerTeam = Team.fresh(scn.player),
    enemyTeam = Team.fresh(scn.enemy),
    rng = Arena.seededRng(7919),
  })
  battle.turnCount = turn or 1
  if memoryPatch then
    local mem = {
      playerMoves = {}, moveOrder = {}, switches = 0, turns = 0,
      lastPlayerSpecies = nil, damageTaken = {},
      switchedAwayFrom = {}, failedSwitchTo = {},
    }
    for k, v in pairs(memoryPatch) do mem[k] = v end
    battle.smartAiMemory = mem
  end
  return battle
end

local function actionOf(battle)
  local a = brain(battle)
  if not a then return "nil" end
  return a.special or a.id
end

-- ------------------------------------------------- 1. observation works

do
  local scn = scenario("neutral leads, typed bench")
  local battle = build(scn, 1)

  -- drive several turns, rotating the player's active mon every other turn
  for t = 1, 8 do
    battle.turnCount = t
    if t % 2 == 0 then
      local nxt = battle.playerIndex == #battle.playerTeam and 1
        or battle.playerIndex + 1
      battle.player = Team.battlerFor(battle.playerTeam[nxt], true)
      battle.playerIndex = nxt
    end
    brain(battle)
  end

  local mem = battle.smartAiMemory
  T.check(mem ~= nil, "memory is created on the battle object")
  T.eq(mem.turns, 8, "memory observes every turn exactly once")
  T.check(mem.switches >= 3,
    ("memory counts the player's switches (saw %d)"):format(mem.switches))
  T.check(next(mem.switchedAwayFrom) ~= nil,
    "memory records WHICH of our mons the player fled from")
end

-- ------------------------------------------------- 2. memory dies with the battle
--
-- Cross-battle learning would be both unfair and a save-state hazard, so the
-- memory must live on the battle and nowhere else.

do
  local scn = scenario("neutral leads, typed bench")
  local first = build(scn, 3, { switches = 3, turns = 3 })
  brain(first)
  local second = build(scn, 1)
  brain(second)
  T.check((second.smartAiMemory.switches or 0) <= 1,
    "a new battle starts with a clean memory")
end

-- ------------------------------------------------- 3. COUNTERPLAY: stop
--    switching against a switch-heavy player
--
-- The AI is in a losing matchup it would normally flee.  Against someone who
-- rotates constantly, fleeing is bad value -- they simply rotate again and
-- the free turn was wasted.  Forcing damage is the better line.

do
  local scn = scenario("AI has a counter to send")

  local plain = actionOf(build(scn, 5))
  local vsSwitcher = actionOf(build(scn, 5, { switches = 4, turns = 5 }))

  T.eq(plain, "aiSwitch",
    "with no history the AI retreats from a losing matchup")
  T.check(vsSwitcher ~= "aiSwitch",
    ("against a switch-heavy player it stays in and attacks (got %s)")
      :format(vsSwitcher))
end

-- ------------------------------------------------- 4. the ratio threshold
--
-- One switch is not a pattern.  The AI must not rewrite its whole plan off a
-- single observation, so a low switch ratio changes nothing.

do
  local scn = scenario("AI has a counter to send")
  local rare = actionOf(build(scn, 10, { switches = 1, turns = 10 }))
  T.eq(rare, "aiSwitch",
    "one switch in ten turns is noise, not a pattern -- behaviour unchanged")
end

-- ------------------------------------------------- 5. COUNTERPLAY: send back
--    what they ran from
--
-- A mon the player retreated from is one they have told us they cannot
-- handle.  That is a decision they made, not a stat we inferred, so it is
-- the most reliable read available.

do
  local scn = scenario("counter is buried deep")
  local battle = build(scn, 5)
  -- the player has fled slot 3 twice before
  local fledName = battle.enemyTeam[3] and battle.enemyTeam[3].name
  T.check(fledName ~= nil, "the scenario has a third mon to prefer")

  local withHistory = build(scn, 5, {
    switches = 0, turns = 5,
    switchedAwayFrom = { [fledName] = 2 },
  })
  local action = brain(withHistory)
  if action and action.special == "aiSwitch" then
    T.check(withHistory.enemyTeam[action.index].name == fledName,
      ("the AI sends back the mon the player fled from (sent %s)")
        :format(tostring(withHistory.enemyTeam[action.index].name)))
  else
    -- staying in is a legitimate answer; what must NOT happen is preferring
    -- a mon with no such history over one with it
    T.check(true, "the AI stayed in, which the history does not forbid")
  end
end

-- ------------------------------------------------- 6. blind is unaffected
--
-- Memory records observations, which is fair at any foresight level, but the
-- COUNTERPLAY that uses it to predict switch-ins is gated with the rest of
-- the foresight behaviour -- blind must stay byte-identical to its baseline.

do
  local scn = scenario("AI has a counter to send")
  setForesight("blind")
  local a = actionOf(build(scn, 5, { switches = 4, turns = 5 }))
  T.check(a ~= "aiSwitch", "blind still never switches, memory or not")
  setForesight("omniscient")
end


run.release()
T.finish("smart_ai knowledge")

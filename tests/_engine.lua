-- Real-engine test harness: build an actual BattleState and ask it for the
-- enemy's action, the same way the running game does.  Not a suite (the "_"
-- prefix keeps tier_runner from globbing it).
--
-- WHY THIS EXISTS.
--
-- Every other harness here builds synthetic battler tables and calls the
-- brain function directly.  That is fast and precise, but it tests the brain
-- in isolation from the ENGINE, and a whole class of bug lives in the gap:
--
--   * The mod attached its brain by patching `trainer.brain` on every
--     trainer that existed at load time.  Any trainer registered later --
--     by a mod loaded after this one, or by the test bench -- silently got
--     no brain and fell back to vanilla AI, which never switches.
--   * Every test passed the whole time, because every test built its own
--     trainer and attached the brain by hand.
--
-- The bug was found by playing the game, not by the suite.  This harness
-- closes that gap: it goes through BattleState.newTrainer and
-- battle:enemyAction(), so it exercises the real seam, the real party
-- construction, the real move sets, and the real hook chain.
--
-- Needs data/generated (an imported ROM).  Callers should skip when absent
-- rather than fail, so a ROM-free checkout still runs the rest of the suite.

local Bootstrap = require("tests._bootstrap")
if not Bootstrap.require(...) then return end
love = love or require("tests.love_stub")

local Engine = {}

-- Is a real dataset available?  T3-tier content only exists after a ROM
-- import; CI has none.
function Engine.available()
  local ok, Data = pcall(require, "src.core.Data")
  if not ok then return false end
  local loaded = pcall(function()
    if not Data.maps then Data:load() end
  end)
  return loaded and Data.pokemon ~= nil and Data.pokemon.VENUSAUR ~= nil
end

function Engine.data()
  local Data = require("src.core.Data")
  if not Data.maps then Data:load() end
  local Font = require("src.render.Font")
  pcall(Font.load, Data)
  local TypeChart = require("src.battle.TypeChart")
  TypeChart.load(Data)
  return Data
end

-- Register a trainer AFTER the mod has loaded.  This is deliberately the
-- hostile ordering: it is what the test bench does, and what broke.
function Engine.registerTrainer(Data, id, roster, opts)
  opts = opts or {}
  local parties = {}
  for _, entry in ipairs(roster) do
    parties[#parties + 1] = { species = entry[1], level = entry[2] or 40 }
  end
  Data.trainers[id] = {
    id = id, name = opts.name or "TEST",
    baseMoney = 100,
    -- the real three-layer vanilla model, so a brain-free fallback is the
    -- genuine Gen 1 AI rather than a random picker
    aiMods = { 1, 2, 3 },
    basePic = "OPP_COOLTRAINER_M",
    parties = { parties },
  }
  return Data.trainers[id]
end

-- Build a live battle: real save, real stack, real BattleState.
function Engine.battle(Data, trainerId, playerParty)
  local Pokemon = require("src.pokemon.Pokemon")
  local SaveData = require("src.core.SaveData")
  local StateStack = require("src.core.StateStack")
  local BattleState = require("src.battle.BattleState")

  local save = SaveData.newGame()
  save.party = {}
  for _, entry in ipairs(playerParty) do
    save.party[#save.party + 1] = Pokemon.new(Data, entry[1], entry[2] or 40)
  end

  local stack = setmetatable({ states = {} }, { __index = StateStack })
  local game = {
    data = Data, save = save, stack = stack,
    input = { wasPressed = function() return false end,
              isDown = function() return false end },
  }
  local battle = BattleState.newTrainer(game, trainerId, 1)
  battle.onFinish = function() end
  stack.states[1] = battle
  return battle, game
end

-- The enemy's chosen action, through the engine's own choke point.
-- Returns a short description for assertions: "switch:<SPECIES>" or the
-- move id.
function Engine.action(battle)
  local a = battle:enemyAction()
  if not a then return "nil" end
  if a.special == "aiSwitch" then
    local mon = battle.enemyParty[a.index]
    return "switch:" .. tostring(mon and mon.species), a
  end
  if a.special then return a.special, a end
  return tostring(a.id), a
end

-- ---------------------------------------------------------------- suite kit
--
-- Every real-engine suite was opening with the same 40 lines: load the mod,
-- define a `fight` helper that registers a throwaway trainer and reads the
-- AI's action, define `knows`, define an option setter.  Six near-identical
-- copies of `fight` had drifted into six different signatures.
--
-- Engine.suite() returns one kit with all of it, so a suite starts with its
-- first real assertion instead of its own boilerplate.
--
--   local K = Engine.suite("status")
--   local desc = K.fight{ ai = "GENGAR", vs = "SNORLAX" }
--   K.fight{ ai = "CHANSEY", vs = "PIDGEY", vsLevel = 20, hp = 0.3,
--            moves = { "SOFTBOILED", "POUND" } }
--
-- Named arguments, because the positional form grew to seven parameters and
-- callers could no longer be read without counting commas.
function Engine.suite(tag, opts)
  opts = opts or {}
  local T = require("tests.modkit")
  local Data = Engine.data()
  local run = T.sdk.loadMod(Bootstrap.modPath(), { data = Data })

  local K = { T = T, data = Data, run = run, errors = run.errors }
  local counter = 0

  -- the single option the mod still has
  function K.omniscient(on)
    run.loader.modOptions.smart_ai = { omniscient = on ~= false }
  end
  K.omniscient(opts.omniscient ~= false)

  -- Build a battle and return the AI's chosen action.
  --   ai / aiLevel     the AI's Pokemon (required) and level (default 40)
  --   vs / vsLevel     the player's Pokemon and level (default 40)
  --   moves            override the AI's moveset: a list of ids or entries
  --   hp / vsHp        HP as a FRACTION of max, for "hurt" probes
  --   team / vsTeam    full teams, when one mon is not enough
  --   status/aiStatus  pre-set a status condition
  --   tweak            last-resort access to the built battle
  -- Returns: description ("switch:X" or a move id), the battle, the action.
  function K.fight(a)
    counter = counter + 1
    local id = ("OPP_%s_%d"):format(tag:upper(), counter)
    local aiTeam = a.team or { { a.ai, a.aiLevel or 40 } }
    local plTeam = a.vsTeam or { { a.vs, a.vsLevel or 40 } }
    Engine.registerTrainer(Data, id, aiTeam, { name = tag:upper() })
    local battle = Engine.battle(Data, id, plTeam)

    if a.moves then
      local list = {}
      for _, m in ipairs(a.moves) do
        -- accept "MOVE_ID" or { id = ..., pp = ... }
        list[#list + 1] = type(m) == "string"
          and { id = m, pp = (Data.moves[m] and Data.moves[m].pp) or 10 } or m
      end
      battle.enemy.curMoves = list
    end
    if a.hp then
      battle.enemy.mon.hp =
        math.max(1, math.floor(battle.enemy.mon.stats.hp * a.hp))
    end
    if a.vsHp then
      battle.player.mon.hp =
        math.max(1, math.floor(battle.player.mon.stats.hp * a.vsHp))
    end
    if a.status then battle.player.mon.status = a.status end
    if a.aiStatus then battle.enemy.mon.status = a.aiStatus end
    if a.tweak then a.tweak(battle) end

    local desc, action = Engine.action(battle)
    return desc, battle, action
  end

  -- Does the AI's active mon know this move?
  function K.knows(battle, moveId)
    for _, mv in ipairs(battle.enemy.curMoves) do
      if mv.id == moveId then return true end
    end
    return false
  end

  function K.release() run.release() end
  function K.finish() T.finish("smart_ai " .. tag) end

  return K
end

return Engine

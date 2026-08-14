-- Standalone: luajit mods/smart_ai/tests/smart_ai_test.lua
--
-- Asserts the mod's STATED EFFECT, not just that it loaded: the brain lands
-- on the trainer records, and the action it returns is the type-aware choice
-- vanilla would not have made.
--
-- Runs against the ROM-free fixture dataset (Sdk.loadMod with no `data`), so
-- this is a T4 suite that works on a checkout with no imported ROM.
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

local T = require("tests.modkit")
local Arena = require("tests._arena")

local run = T.sdk.loadMod(Bootstrap.modPath())
T.eq(#run.errors, 0, "loads clean (" .. tostring(run.errors[1]) .. ")")

local Data = run.data

-- ------- the options schema is one the in-game manager can actually draw
--
-- Every suite here drives options by writing loader.modOptions directly, so
-- a schema the MANAGER cannot render still passes every behavioral test --
-- and the mod ships with an options page showing nothing but RESET
-- DEFAULTS.  That is exactly what happened: the rows used `kind` instead of
-- `type` and bare strings instead of {LABEL, value} pairs.
--
-- These mirror ManagerState:buildOptionRows' own validation (:984-1006).

do
  local OPTION_TYPES = { toggle = true, choice = true, number = true, text = true }
  local schema = run.loader.optionSchemas and run.loader.optionSchemas.smart_ai
  T.check(type(schema) == "table" and #schema > 0,
    "the mod registers an options schema")

  for _, row in ipairs(schema or {}) do
    T.check(type(row) == "table" and type(row.key) == "string" and row.key ~= ""
            and OPTION_TYPES[row.type],
      ("options row %s has a key and a renderable `type` (not `kind`)")
        :format(tostring(type(row) == "table" and row.key or row)))

    if row.type == "choice" then
      local pairsOk, defaultFound = true, false
      for _, choice in ipairs(row.choices or {}) do
        -- the manager shows choice[1] and stores choice[2]
        if not (type(choice) == "table" and choice[1] and choice[2]) then
          pairsOk = false
        elseif choice[2] == row.default then
          defaultFound = true
        end
      end
      T.check(pairsOk,
        ("%s: choices are {LABEL, value} pairs"):format(row.key))
      T.check(defaultFound,
        ("%s: default %q matches one of its choices")
          :format(row.key, tostring(row.default)))
    end
  end
end

-- ------- the brain reached the trainer records

local trainer = Data.trainers.OPP_FIX_YOUNGSTER
T.check(trainer ~= nil, "the fixture trainer survived the merge")
-- The brain is reached through the `battle.enemy_action` HOOK, not a field
-- on the trainer record.  Asserting a trainer.brain field here is what let a
-- real bug through: the mod used to patch trainers at load time, so any
-- trainer registered later got no brain and fell back to vanilla AI, and
-- every test passed because every test attached the brain by hand.
local brain = Arena.brainOf(run)
T.check(type(brain) == "function", "the brain is reachable through the hook")
T.eq(trainer.name, "FIX YOUNGSTER",
  "patch left the rest of the trainer record intact")
T.check(trainer.parties and #trainer.parties == 1,
  "the trainer's party survived the patch")

-- ------- a synthetic battle the brain can read
--
-- Only the fields the brain touches, which is the point of the seam: it
-- reads state, it does not drive the battle.  FIXMON_B is FIRE, so a GRASS
-- defender takes 2x from FIX_EMBERISH (fixture type_chart) while the
-- higher-power FIX_CUT is NORMAL and neutral.

local function battler(species, moves, hp)
  local def = Data.pokemon[species]
  return {
    curTypes = def.types,
    curMoves = moves,
    curStats = { hp = 100, attack = 50, defense = 50, speed = 50, special = 50 },
    stages = {},
    mon = { level = 20, hp = hp or 100, stats = { hp = 100 }, status = nil },
  }
end

local function makeBattle(enemyMoves, playerSpecies, playerHp)
  return {
    kind = "trainer",
    trainer = trainer,
    data = Data,
    ruleset = { enemyUnlimitedPP = true },
    rng = function(a, b) return a end,
    enemy = battler("FIXMON_B", enemyMoves),
    player = battler(playerSpecies or "FIXMON_A", { { id = "FIX_TACKLE", pp = 35 } },
                     playerHp),
  }
end

-- ------- it picks the super-effective move over the stronger neutral one

local battle = makeBattle({
  { id = "FIX_CUT", pp = 30 },        -- NORMAL, power 50, neutral
  { id = "FIX_EMBERISH", pp = 25 },   -- FIRE, power 40, 2x into GRASS
})
local action = brain(battle)
T.check(action ~= nil, "the brain returned an action")
T.eq(action.id, "FIX_EMBERISH",
  "super-effective 40-power beats neutral 50-power (vanilla ignores damage)")

-- ------- it does not pick a move it cannot use

local disabled = makeBattle({
  { id = "FIX_CUT", pp = 30 },
  { id = "FIX_EMBERISH", pp = 25 },
})
disabled.enemy.disabledSlot = 2
T.eq(brain(disabled).id, "FIX_CUT",
  "a disabled slot is never chosen")

-- ------- PP is respected when the ruleset depletes it

local noPp = makeBattle({
  { id = "FIX_CUT", pp = 30 },
  { id = "FIX_EMBERISH", pp = 0 },
})
noPp.ruleset = { enemyUnlimitedPP = false }
T.eq(brain(noPp).id, "FIX_CUT",
  "a 0-PP move is skipped when the ruleset depletes enemy PP")

-- ...and ignored when it does not, which is the faithful Gen 1 rule
local unlimited = makeBattle({
  { id = "FIX_CUT", pp = 30 },
  { id = "FIX_EMBERISH", pp = 0 },
})
T.eq(brain(unlimited).id, "FIX_EMBERISH",
  "0 PP is ignored under enemyUnlimitedPP, like vanilla Gen 1")

-- ------- with nothing usable it defers to the engine (Struggle)

local stuck = makeBattle({ { id = "FIX_CUT", pp = 0 } })
stuck.ruleset = { enemyUnlimitedPP = false }
T.eq(brain(stuck), nil,
  "no usable move returns nil so vanillaEnemyAction produces Struggle")

-- ------- the mod is always at full strength
--
-- The AI SKILL option (faithful/sharp/brutal) was removed: "faithful" only
-- duplicated the mod manager's own enable toggle, and sharp-vs-brutal
-- differed by one lethal-move bonus nobody could see in play.  The single
-- remaining option is how much the AI may KNOW.

-- a guaranteed KO is always preferred over a bigger average hit
run.loader.modOptions.smart_ai = { omniscient = false }
local finisher = makeBattle({
  { id = "FIX_CUT", pp = 30 },       -- neutral 50 power
  { id = "FIX_EMBERISH", pp = 25 },  -- 2x into GRASS
}, "FIXMON_A", 8)                    -- player is nearly dead
T.eq(brain(finisher).id, "FIX_EMBERISH",
  "the AI always takes the lethal move")

run.loader.modOptions.smart_ai = { omniscient = false }

run.release()
T.finish("smart_ai")

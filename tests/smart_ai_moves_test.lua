-- Standalone: luajit mods/smart_ai/tests/smart_ai_moves_test.lua
--
-- MOVE CHOICE, end to end: every class of move whose real value differs from
-- its base power, tested through the real BattleState with real Pokemon and
-- real movesets.
--
-- This replaces five separate suites (status / setup / healing / gen1 /
-- movecost) that had each grown their own copy of the same 40-line preamble
-- and six subtly different `fight` helpers.  Every assertion from all five
-- is preserved; the boilerplate is now Engine.suite().
--
-- Sections:
--   1  STATUS      sleep, paralysis, poison -- 41% of trainer mons carry one
--   2  SETUP       Swords Dance / Amnesia / Agility, gated on affordability
--   3  HEALING     Recover / Softboiled / Rest
--   4  FIXED       Seismic Toss, Night Shade, Super Fang, OHKO
--   5  LOCKS       trapping, Hyper Beam timing
--   6  COSTS       Explosion, recoil, multi-hit, charge, drain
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
  print("skipped: no data/generated (import a ROM to run the move tier)")
  return
end

local K = Engine.suite("moves")
local T = K.T
T.eq(#K.errors, 0, "mod loads clean (" .. tostring(K.errors[1]) .. ")")

-- =====================================================================
-- 1. STATUS
--
-- Every earlier version scored zero-power moves at a flat 1, so they were
-- picked only when nothing else existed.  In Gen 1 sleep is close to a win
-- condition: 1-7 turns of total incapacity, no free wake-up, no item cure.
-- =====================================================================

do
  local desc, battle = K.fight{ ai = "GENGAR", vs = "SNORLAX" }
  T.check(K.knows(battle, "HYPNOSIS"), "the AI actually has HYPNOSIS to use")
  T.eq(desc, "HYPNOSIS",
    "sleep is chosen over trading damage with a healthy threat")
end

do
  -- Setup only pays if the fight continues.
  local desc = K.fight{ ai = "GENGAR", vs = "MAGIKARP", vsLevel = 5 }
  T.check(desc ~= "HYPNOSIS",
    ("no sleep on a target about to faint (got %s)"):format(desc))
end

do
  -- Gen 1 allows one major status; a second application simply fails.
  local desc = K.fight{ ai = "GENGAR", vs = "SNORLAX", status = "SLP" }
  T.check(desc ~= "HYPNOSIS",
    ("no second sleep on an already-sleeping target (got %s)"):format(desc))
end

do
  -- Type immunity.  The attacking moves are stripped so ONLY the immunity
  -- can keep poison out -- with Razor Leaf present the AI prefers it on
  -- damage and the check passes whether or not the immunity is honoured
  -- (verified by mutation).
  local desc, battle = K.fight{
    ai = "VENUSAUR", vs = "MUK",
    moves = { "POISONPOWDER", "VINE_WHIP" },
  }
  T.check(K.knows(battle, "POISONPOWDER"), "the AI has POISONPOWDER to misuse")
  T.check(desc ~= "POISONPOWDER",
    ("never poison a POISON type (got %s)"):format(desc))
end

do
  -- The control: the same move against a poisonable target IS chosen, so
  -- the check above is an immunity test rather than "never uses the move".
  local desc = K.fight{
    ai = "VENUSAUR", vs = "SNORLAX",
    moves = { "POISONPOWDER", "VINE_WHIP" },
  }
  T.eq(desc, "POISONPOWDER",
    "against a poisonable target the same move IS chosen")
end

do
  -- THUNDER_WAVE cannot paralyse a GROUND type.
  local desc, battle = K.fight{ ai = "RAICHU", vs = "GOLEM" }
  if K.knows(battle, "THUNDER_WAVE") then
    T.check(desc ~= "THUNDER_WAVE",
      ("never Thunder Wave a GROUND type (got %s)"):format(desc))
  else
    T.check(true, "this Raichu has no THUNDER_WAVE; immunity untested here")
  end
end

do
  -- A kill beats any amount of setup.
  local desc = K.fight{ ai = "GENGAR", vs = "ABRA", vsLevel = 15 }
  T.check(desc ~= "HYPNOSIS",
    ("a lethal attack beats sleeping the target (got %s)"):format(desc))
end

do
  -- An AI that opens every fight with an accuracy drop is "optimal" and
  -- miserable.  Those effects keep the conservative flat score.
  local annoying = 0
  for _, ai in ipairs({ "PIDGEOT", "KOFFING", "MEOWTH" }) do
    local desc = K.fight{ ai = ai, vs = "SNORLAX" }
    if desc == "SAND_ATTACK" or desc == "SMOKESCREEN" or desc == "GROWL"
       or desc == "TAIL_WHIP" or desc == "LEER" then
      annoying = annoying + 1
    end
  end
  T.eq(annoying, 0, "the AI does not open with accuracy/stat-drop chip moves")
end

-- =====================================================================
-- 2. SETUP
--
-- The rule is affordability: set up only when you survive the turn AND live
-- long enough to spend what it bought.
-- =====================================================================

do
  local desc, battle = K.fight{ ai = "SLOWBRO", aiLevel = 45, vs = "SNORLAX" }
  T.check(K.knows(battle, "AMNESIA"), "the AI has AMNESIA available")
  T.eq(desc, "AMNESIA", "a healthy setup sweeper takes its free turn")
end

do
  local desc = K.fight{ ai = "SLOWBRO", aiLevel = 45, vs = "SNORLAX",
                        tweak = function(b) b.enemy.mon.hp = 8 end }
  T.check(desc ~= "AMNESIA",
    ("no setup when the next hit kills us (got %s)"):format(desc))
end

do
  -- TWO turns of life, not one: at theirTurns == 1 a stricter guard already
  -- fires, so a one-hit-from-death probe passes even with the affordability
  -- rule deleted (verified by mutation).
  local desc = K.fight{
    ai = "SLOWBRO", aiLevel = 45, vs = "SNORLAX",
    tweak = function(battle)
      local Damage = require("src.battle.Damage")
      local best = 0
      for _, mv in ipairs(battle.player.curMoves) do
        local def = battle.data.moves[mv.id]
        if def and (def.power or 0) > 0 then
          local d = Damage.compute(battle.ruleset, battle.player, battle.enemy,
            def, { rng = function(a, b) return math.floor((a + b) / 2) end,
                   forceCrit = false })
          if d > best then best = d end
        end
      end
      battle.enemy.mon.hp = math.max(2, best * 2 - 1)
    end,
  }
  T.check(desc ~= "AMNESIA",
    ("no setup with only two turns of life (got %s)"):format(desc))
end

do
  local desc, battle = K.fight{ ai = "SCYTHER", aiLevel = 45, vs = "SNORLAX" }
  if K.knows(battle, "SWORDS_DANCE") then
    T.eq(desc, "SWORDS_DANCE", "a PHYSICAL attacker does use Swords Dance")
  else
    T.check(true, "this Scyther has no SWORDS_DANCE at this level")
  end
end

do
  -- The mirror: a SPECIAL attacker handed Swords Dance must decline it.
  local desc = K.fight{ ai = "SLOWBRO", aiLevel = 45, vs = "SNORLAX",
                        moves = { "SWORDS_DANCE", "WATER_GUN" } }
  T.check(desc ~= "SWORDS_DANCE",
    ("a SPECIAL attacker declines Swords Dance (got %s)"):format(desc))
end

do
  local desc, battle = K.fight{ ai = "JOLTEON", aiLevel = 45, vs = "SNORLAX" }
  if K.knows(battle, "AGILITY") then
    T.check(desc ~= "AGILITY",
      ("no Agility when already faster (got %s)"):format(desc))
  else
    T.check(true, "this Jolteon has no AGILITY at this level")
  end
end

do
  local desc = K.fight{ ai = "SLOWBRO", aiLevel = 45, vs = "SNORLAX",
                        tweak = function(b) b.enemy.stages.special = 4 end }
  T.check(desc ~= "AMNESIA",
    ("no further setup once the stat is already high (got %s)"):format(desc))
end

do
  local desc = K.fight{ ai = "SLOWBRO", aiLevel = 45, vs = "MAGIKARP",
                        vsLevel = 5 }
  T.check(desc ~= "AMNESIA",
    ("killing now beats getting stronger (got %s)"):format(desc))
end

do
  -- Defensive setup against a target that cannot dent us is noise.
  local desc = K.fight{ ai = "SLOWBRO", aiLevel = 45, vs = "MAGIKARP",
                        vsLevel = 5, moves = { "WITHDRAW", "WATER_GUN" } }
  T.check(desc ~= "WITHDRAW",
    ("no defensive setup against a harmless target (got %s)"):format(desc))
end

-- =====================================================================
-- 3. HEALING
--
-- Not "heal when hurt": heal when the heal OUTPACES their damage, and only
-- when hurt enough for it not to be wasted.
-- =====================================================================

local HEAL = { "SOFTBOILED", "POUND" }

do
  local desc = K.fight{ ai = "CHANSEY", aiLevel = 45, vs = "PIDGEY",
                        vsLevel = 20, hp = 0.30, moves = HEAL }
  T.eq(desc, "SOFTBOILED",
    "a wall at 30% heals against an attacker it can outpace")
end

do
  local desc = K.fight{ ai = "CHANSEY", aiLevel = 45, vs = "PIDGEY",
                        vsLevel = 20, hp = 1.0, moves = HEAL }
  T.check(desc ~= "SOFTBOILED",
    ("never heal at full HP -- the move fails (got %s)"):format(desc))
end

do
  local desc = K.fight{ ai = "CHANSEY", aiLevel = 45, vs = "PIDGEY",
                        vsLevel = 20, hp = 0.90, moves = HEAL }
  T.check(desc ~= "SOFTBOILED",
    ("no healing at 90%% -- most of it would be wasted (got %s)"):format(desc))
end

do
  local desc = K.fight{ ai = "CHANSEY", aiLevel = 45, vs = "SNORLAX",
                        vsLevel = 45, hp = 0.30, moves = HEAL }
  T.check(desc ~= "SOFTBOILED",
    ("no healing when their damage outpaces the heal (got %s)"):format(desc))
end

do
  -- Positive control for the survival gate.
  local desc = K.fight{ ai = "CHANSEY", aiLevel = 45, vs = "PIDGEY",
                        vsLevel = 20, hp = 0.50, moves = HEAL }
  T.eq(desc, "SOFTBOILED",
    "at 50% against a harmless attacker the wall heals")
end

do
  -- Rest: full HP but two turns asleep, so only when those are affordable.
  local desc = K.fight{ ai = "CHANSEY", aiLevel = 45, vs = "SNORLAX",
                        vsLevel = 45, hp = 0.30,
                        moves = { "REST", "POUND" } }
  T.check(desc ~= "REST",
    ("no Rest when we cannot survive the sleep (got %s)"):format(desc))
end

do
  local desc = K.fight{ ai = "CHANSEY", aiLevel = 45, vs = "PIDGEY",
                        vsLevel = 20, hp = 0.30,
                        moves = { "REST", "POUND" } }
  T.eq(desc, "REST", "Rest is taken when the sleep turns are survivable")
end

do
  local desc = K.fight{ ai = "CHANSEY", aiLevel = 45, vs = "MAGIKARP",
                        vsLevel = 5, hp = 0.30, moves = HEAL }
  T.check(desc ~= "SOFTBOILED",
    ("finishing the target beats healing (got %s)"):format(desc))
end

-- =====================================================================
-- 4. FIXED DAMAGE AND OHKO
--
-- Base power 1 (or 0) on moves that deal the user's level, a flat amount, or
-- half the target's HP.
-- =====================================================================

do
  local desc = K.fight{ ai = "MACHAMP", aiLevel = 50, vs = "SNORLAX",
                        vsLevel = 50, moves = { "SEISMIC_TOSS", "KARATE_CHOP" } }
  T.eq(desc, "SEISMIC_TOSS",
    "level-based damage is preferred over a weak-looking real attack")
end

do
  -- Night Shade is base power ZERO, so an earlier version scored it as a
  -- status move and gave it the flat fallback of 1 -- the AI never used it.
  -- Gen 1 fixed damage also ignores type immunity (#616), so it hits Ghosts.
  local desc = K.fight{ ai = "GENGAR", vs = "GENGAR",
                        moves = { "NIGHT_SHADE", "LICK" } }
  T.eq(desc, "NIGHT_SHADE",
    "a 0-power fixed-damage move is priced by its REAL damage (40 > Lick's 24)")
end

do
  -- OHKO fails outright against a faster target.  The alternative is
  -- deliberately feeble so only the speed gate can keep Horn Drill out --
  -- with a real attack it wins on score anyway (verified by mutation).
  local desc = K.fight{ ai = "RHYDON", vs = "JOLTEON",
                        moves = { "HORN_DRILL", "TACKLE" } }
  T.check(desc ~= "HORN_DRILL",
    ("never use an OHKO move while outsped (got %s)"):format(desc))
end

do
  local desc = K.fight{ ai = "RHYDON", vs = "SNORLAX",
                        moves = { "HORN_DRILL", "HORN_ATTACK" } }
  T.eq(desc, "HORN_DRILL",
    "an OHKO move is taken when we outspeed the target")
end

do
  local desc = K.fight{ ai = "RATICATE", vs = "SNORLAX", vsLevel = 50,
                        moves = { "SUPER_FANG", "QUICK_ATTACK" } }
  T.eq(desc, "SUPER_FANG",
    "halving a big target's HP beats a weak real attack")
end

do
  local desc = K.fight{ ai = "RATICATE", vs = "SNORLAX", vsLevel = 50,
                        moves = { "SUPER_FANG", "QUICK_ATTACK" },
                        tweak = function(b) b.player.mon.hp = 12 end }
  T.check(desc ~= "SUPER_FANG",
    ("Super Fang is declined against a nearly-dead target (got %s)")
      :format(desc))
end

do
  -- Overkill is not value: fixed damage is capped by the target's remaining
  -- HP for scoring, so dealing 40 to something with 5 HP left is worth 5.
  local desc = K.fight{ ai = "GENGAR", aiLevel = 50, vs = "PIDGEY",
                        vsLevel = 5, moves = { "NIGHT_SHADE", "LICK" } }
  T.check(desc ~= "nil",
    ("a nearly-dead target still produces an action (got %s)"):format(desc))
end

-- =====================================================================
-- 5. LOCKS AND RECHARGE
-- =====================================================================

do
  -- Trapping holds the victim for 2-5 turns; base power 15 hides that.
  local desc = K.fight{ ai = "DRAGONAIR", vs = "SNORLAX",
                        moves = { "WRAP", "SLAM" } }
  T.eq(desc, "WRAP",
    "a trapping lock beats a stronger single hit (15 power, but 2-5 turns)")
end

do
  -- Under gen1_faithful the recharge is skipped when the target faints.
  local desc = K.fight{ ai = "SNORLAX", aiLevel = 50, vs = "PIDGEY",
                        vsLevel = 10, moves = { "HYPER_BEAM", "BODY_SLAM" } }
  T.eq(desc, "HYPER_BEAM",
    "Hyper Beam is taken when it KOs -- no recharge under gen1_faithful")
end

do
  local desc = K.fight{ ai = "SNORLAX", aiLevel = 50, vs = "SNORLAX",
                        vsLevel = 50, moves = { "HYPER_BEAM", "BODY_SLAM" } }
  T.check(desc ~= "HYPER_BEAM",
    ("Hyper Beam is declined when it will NOT KO (got %s)"):format(desc))
end

-- =====================================================================
-- 6. MOVES THAT COST SOMETHING
--
-- Explosion is the worst offender: highest base power in the game, and the
-- user faints.  Scored on power alone the AI suicides for chip damage.
-- =====================================================================

local BOOM = { "EXPLOSION", "ROCK_SLIDE" }

do
  local desc = K.fight{ ai = "GOLEM", aiLevel = 50, vs = "SNORLAX",
                        vsLevel = 50, moves = BOOM }
  T.check(desc ~= "EXPLOSION",
    ("a healthy mon does not suicide for chip damage (got %s)"):format(desc))
end

do
  -- The HEALTH guard alone: here Explosion WOULD kill, and a full-health mon
  -- should still decline because a normal attack also wins.  Above it is not
  -- even lethal, so an earlier branch rejects it and the health check never
  -- runs (verified by mutation).
  local desc = K.fight{ ai = "GOLEM", aiLevel = 50, vs = "PIDGEY",
                        vsLevel = 10, moves = BOOM }
  T.check(desc ~= "EXPLOSION",
    ("a FULL-HEALTH mon declines a lethal Explosion (got %s)"):format(desc))
end

do
  local desc = K.fight{ ai = "GOLEM", aiLevel = 50, vs = "PIDGEY",
                        vsLevel = 10, moves = BOOM, hp = 0.15 }
  T.eq(desc, "EXPLOSION",
    "a nearly-dead mon trades itself for a guaranteed kill")
end

do
  local desc = K.fight{ ai = "BEEDRILL", vs = "SNORLAX",
                        moves = { "FURY_ATTACK", "TACKLE" } }
  T.eq(desc, "FURY_ATTACK",
    "a 15-power move that hits ~3 times beats a 35-power single hit")
end

do
  local desc = K.fight{ ai = "TAUROS", aiLevel = 50, vs = "SNORLAX",
                        vsLevel = 50, moves = { "DOUBLE_EDGE", "TACKLE" },
                        tweak = function(b) b.enemy.mon.hp = 6 end }
  T.check(desc ~= "DOUBLE_EDGE",
    ("never use a recoil move whose recoil would kill us (got %s)")
      :format(desc))
end

do
  local desc = K.fight{ ai = "TAUROS", aiLevel = 50, vs = "SNORLAX",
                        vsLevel = 50, moves = { "DOUBLE_EDGE", "TACKLE" } }
  T.eq(desc, "DOUBLE_EDGE", "a healthy mon accepts recoil for the bigger hit")
end

do
  local desc = K.fight{ ai = "VICTREEBEL", aiLevel = 45, vs = "SNORLAX",
                        vsLevel = 45, hp = 0.35,
                        moves = { "MEGA_DRAIN", "VINE_WHIP" } }
  T.eq(desc, "MEGA_DRAIN",
    "a hurt mon prefers the draining move that heals it back")
end

do
  -- Discounted, not banned: 120 power halved still beats 55.
  local desc = K.fight{ ai = "VENUSAUR", aiLevel = 50, vs = "SNORLAX",
                        vsLevel = 50, moves = { "SOLARBEAM", "RAZOR_LEAF" } }
  T.eq(desc, "SOLARBEAM",
    "a charge move still wins when it is strong enough to pay for the turn")
end

do
  local desc = K.fight{ ai = "VENUSAUR", aiLevel = 50, vs = "SNORLAX",
                        vsLevel = 50, moves = { "SKULL_BASH", "RAZOR_LEAF" } }
  T.check(desc ~= "SKULL_BASH",
    ("a charge move loses when the instant option is better per turn "
     .. "(got %s)"):format(desc))
end

do
  local desc = K.fight{ ai = "ARCANINE", aiLevel = 45, vs = "SNORLAX",
                        vsLevel = 45, moves = { "ROAR", "EMBER" } }
  T.check(desc ~= "ROAR",
    ("Roar deals nothing and is never chosen over an attack (got %s)")
      :format(desc))
end

-- =====================================================================
-- 7. ROBUSTNESS
--
-- Edge cases a real battle produces that a hand-built probe never does.
-- Cheap to add now that Engine.suite() removed the per-case boilerplate.
-- =====================================================================

do
  -- A mon whose every move is out of PP must Struggle, not crash or stall.
  local desc = K.fight{
    ai = "SNORLAX", vs = "PIDGEY", vsLevel = 20,
    tweak = function(b)
      b.ruleset = { enemyUnlimitedPP = false }
      for _, mv in ipairs(b.enemy.curMoves) do mv.pp = 0 end
    end,
  }
  T.eq(desc, "STRUGGLE", "an out-of-PP mon Struggles")
end

do
  -- A disabled slot is never chosen.
  local desc, battle = K.fight{
    ai = "SNORLAX", vs = "PIDGEY", vsLevel = 20,
    tweak = function(b) b.enemy.disabledSlot = 1 end,
  }
  T.check(desc ~= battle.enemy.curMoves[1].id,
    ("a disabled slot is skipped (got %s, slot 1 was %s)")
      :format(desc, battle.enemy.curMoves[1].id))
end

do
  -- A single-move mon has no decision to make and must still act.
  local desc = K.fight{ ai = "SNORLAX", vs = "PIDGEY", vsLevel = 20,
                        moves = { "BODY_SLAM" } }
  T.eq(desc, "BODY_SLAM", "a one-move mon uses the move it has")
end

do
  -- A mon with ONLY status moves must still pick one rather than returning
  -- nothing: the engine has no fallback for a nil action here.
  local desc = K.fight{ ai = "GENGAR", vs = "SNORLAX",
                        moves = { "HYPNOSIS", "CONFUSE_RAY" } }
  T.check(desc ~= "nil",
    ("a status-only moveset still produces an action (got %s)"):format(desc))
end

do
  -- Level mismatch in the player's favour: the AI must not do something
  -- degenerate when hopelessly outclassed.
  local desc = K.fight{ ai = "MAGIKARP", aiLevel = 5, vs = "MEWTWO",
                        vsLevel = 70 }
  T.check(desc ~= "nil",
    ("a hopelessly outclassed mon still acts (got %s)"):format(desc))
end

do
  -- ...and the reverse: massively overlevelled, it should simply attack.
  local desc = K.fight{ ai = "MEWTWO", aiLevel = 70, vs = "MAGIKARP",
                        vsLevel = 5 }
  T.check(desc ~= "nil" and desc ~= "switch:MEWTWO",
    ("an overwhelming favourite just attacks (got %s)"):format(desc))
end

do
  -- Dual-type effectiveness must multiply, not take the first row.  Rock
  -- Slide into Charizard (FIRE/FLYING) is 2x * 2x = 4x, and the AI should
  -- prefer it over a neutral option of similar power.
  local desc = K.fight{ ai = "GOLEM", vs = "CHARIZARD",
                        moves = { "ROCK_SLIDE", "BODY_SLAM" } }
  T.eq(desc, "ROCK_SLIDE",
    "a 4x dual-type hit beats a neutral move of similar power")
end

do
  -- A move the target is IMMUNE to must never be chosen when anything else
  -- exists.  Normal into Ghost is a true zero in Gen 1.
  local desc = K.fight{ ai = "SNORLAX", vs = "GENGAR",
                        moves = { "BODY_SLAM", "EARTHQUAKE" } }
  T.check(desc ~= "BODY_SLAM",
    ("never use a move the target is immune to (got %s)"):format(desc))
end

K.release()
K.finish()

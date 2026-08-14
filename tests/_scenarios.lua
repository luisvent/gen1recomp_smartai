-- The scenario library the AI comparison runs on.  Not a suite (the "_"
-- prefix keeps tier_runner from globbing it).
--
-- The fixture dataset ships 3 species and 4 moves -- deliberately minimal,
-- and shared with every other T4 suite, so mutating it here would be a
-- cross-suite side effect.  Instead these scenarios declare their own moves
-- and battlers outright: the arena builds battlers from explicit stats
-- rather than species records, so a scenario can state exactly the position
-- it means to test.
--
-- Moves are registered into the dataset through the loader (see
-- register()), which is the supported path and keeps the fixture untouched.

local S = {}

-- ---------------------------------------------------------------- moves
--
-- A move set wide enough to separate "reads the type chart" from "reads
-- power" from "reads accuracy" from "reads the target's HP".  Types stay
-- inside the fixture's GRASS/FIRE/WATER triangle plus NORMAL, because that
-- is the whole matchup table the fixture defines.

S.MOVES = {
  -- NORMAL, neutral into everything the fixture defines
  AR_JAB      = { type = "NORMAL", power = 35, accuracy = 100, pp = 30 },
  AR_STRIKE   = { type = "NORMAL", power = 50, accuracy = 100, pp = 20 },
  AR_HAYMAKER = { type = "NORMAL", power = 90, accuracy = 70,  pp = 10 },
  -- a genuinely bad gamble: 100 power at 50% is 50 expected, clearly worse
  -- than AR_PERFECT's 60, and the gap survives the engine's integer floors
  AR_WILD     = { type = "NORMAL", power = 100, accuracy = 50, pp = 5 },
  AR_PERFECT  = { type = "NORMAL", power = 60, accuracy = 100, pp = 15 },
  -- typed
  AR_FLAME    = { type = "FIRE",  power = 45, accuracy = 100, pp = 25 },
  AR_INFERNO  = { type = "FIRE",  power = 80, accuracy = 85,  pp = 10 },
  AR_SPLASH   = { type = "WATER", power = 45, accuracy = 100, pp = 25 },
  AR_TORRENT  = { type = "WATER", power = 80, accuracy = 85,  pp = 10 },
  AR_VINE     = { type = "GRASS", power = 45, accuracy = 100, pp = 25 },
  AR_BLOOM    = { type = "GRASS", power = 80, accuracy = 85,  pp = 10 },
  -- A deliberately WEAK fire move, for the regression case where the type
  -- matchup is obvious but raw damage numbers stay close: this is what an
  -- early-game Charizard actually carries (EMBER, 40 power), and it is why
  -- a damage-only switch threshold missed the matchup entirely.
  AR_SPARK    = { type = "FIRE", power = 18, accuracy = 100, pp = 25 },
  -- ---- STATUS AND SETUP, so the arena can compare status-aware play.
  -- Without these every scenario is a pure damage race, and four of the AI's
  -- features (status, setup, healing, Gen 1 exploits) are invisible in the
  -- vanilla comparison -- the numbers looked fine while measuring nothing.
  AR_SLEEP    = { type = "GRASS",  power = 0, accuracy = 75, pp = 15,
                  effect = "SLEEP_EFFECT" },
  AR_SPORE    = { type = "GRASS",  power = 0, accuracy = 100, pp = 15,
                  effect = "SLEEP_EFFECT" },
  AR_ZAP      = { type = "ELECTRIC", power = 0, accuracy = 100, pp = 20,
                  effect = "PARALYZE_EFFECT" },
  AR_TOXIN    = { type = "POISON", power = 0, accuracy = 85, pp = 10,
                  effect = "POISON_EFFECT" },
  AR_DANCE    = { type = "NORMAL", power = 0, accuracy = 100, pp = 30,
                  effect = "ATTACK_UP2_EFFECT" },
  AR_MIND     = { type = "PSYCHIC_TYPE", power = 0, accuracy = 100, pp = 20,
                  effect = "SPECIAL_UP2_EFFECT" },
  AR_MEND     = { type = "NORMAL", power = 0, accuracy = 100, pp = 20,
                  effect = "HEAL_EFFECT" },
  -- Gen 1 exploit shapes
  AR_FLURRY   = { type = "NORMAL", power = 18, accuracy = 85, pp = 20,
                  effect = "TWO_TO_FIVE_ATTACKS_EFFECT" },
  AR_BOOM     = { type = "NORMAL", power = 170, accuracy = 100, pp = 5,
                  effect = "EXPLODE_EFFECT" },
  AR_CRASH    = { type = "NORMAL", power = 100, accuracy = 100, pp = 15,
                  effect = "RECOIL_EFFECT" },
  AR_SIPHON   = { type = "GRASS",  power = 40, accuracy = 100, pp = 10,
                  effect = "DRAIN_HP_EFFECT" },
  -- a status move: zero power, so damage-ranking must never pick it blind
  AR_GLARE    = { type = "NORMAL", power = 0, accuracy = 100, pp = 30,
                  effect = "PARALYZE_EFFECT" },
}

-- Add the arena's moves to a LOADED dataset table.
--
-- These are test fixtures, not mod content: they exist so the scenarios can
-- state a position precisely, and no shipped code ever sees them.  The
-- dataset handed back by Sdk.loadMod is a fresh per-call table
-- (tests/fixture_data/init.lua re-requires its modules every load), so
-- writing into it here cannot leak into another suite -- and the files on
-- disk are still never touched.
function S.register(data)
  local index = 200
  for id, def in pairs(S.MOVES) do
    index = index + 1
    data.moves[id] = {
      id = id,
      index = index,              -- outside the fixture's 1..4 range
      name = id:gsub("^AR_", ""),
      type = def.type,
      power = def.power,
      accuracy = def.accuracy,
      pp = def.pp,
      effect = def.effect or "NO_ADDITIONAL_EFFECT",
    }
  end
end

local function mv(id, pp) return { id = id, pp = pp or S.MOVES[id].pp } end

-- ---------------------------------------------------------------- single positions
--
-- Each entry states the position and WHAT IT DISCRIMINATES -- the reason it
-- earns a place in the suite.  `note` is printed in the scoreboard so a
-- failure says which capability regressed.

S.POSITIONS = {
  {
    name = "power blindness",
    note = "two same-type moves; only power separates them",
    enemy = { types = { "NORMAL" }, moves = { mv("AR_JAB"), mv("AR_STRIKE") } },
    player = { types = { "NORMAL" } },
  },
  {
    name = "accuracy tradeoff",
    note = "90 power at 70% vs 60 power at 100% (63 vs 60 expected)",
    enemy = { types = { "NORMAL" }, moves = { mv("AR_HAYMAKER"), mv("AR_PERFECT") } },
    player = { types = { "NORMAL" } },
  },
  {
    name = "type advantage",
    note = "super-effective 45 beats neutral 50",
    enemy = { types = { "FIRE" }, moves = { mv("AR_STRIKE"), mv("AR_FLAME") } },
    player = { types = { "GRASS" } },
  },
  {
    name = "type trap",
    note = "the typed move is RESISTED; the neutral one is better",
    enemy = { types = { "FIRE" }, moves = { mv("AR_FLAME"), mv("AR_STRIKE") } },
    player = { types = { "WATER" } },
  },
  {
    name = "STAB vs coverage",
    note = "STAB 45 (x1.5) vs neutral 50, both unresisted",
    enemy = { types = { "FIRE" }, moves = { mv("AR_FLAME"), mv("AR_STRIKE") } },
    player = { types = { "NORMAL" } },
  },
  {
    name = "status move present",
    note = "a 0-power move must never win a damage race",
    enemy = { types = { "NORMAL" }, moves = { mv("AR_GLARE"), mv("AR_STRIKE") } },
    player = { types = { "NORMAL" } },
  },
  {
    name = "double resist",
    note = "both moves resisted; the stronger resisted one still wins",
    enemy = { types = { "FIRE" }, moves = { mv("AR_FLAME"), mv("AR_INFERNO") } },
    player = { types = { "WATER" } },
  },
  {
    name = "risky nuke pays",
    note = "80 power at 85% (68) beats 45 at 100%",
    enemy = { types = { "WATER" }, moves = { mv("AR_SPLASH"), mv("AR_TORRENT") } },
    player = { types = { "NORMAL" } },
  },
  {
    name = "four-move spread",
    note = "a full moveset, one clear best",
    enemy = { types = { "GRASS" },
              moves = { mv("AR_JAB"), mv("AR_STRIKE"),
                        mv("AR_VINE"), mv("AR_BLOOM") } },
    player = { types = { "WATER" } },
  },
  {
    name = "defensive stat split",
    note = "special vs physical routing against an uneven wall",
    enemy = { types = { "FIRE" }, moves = { mv("AR_STRIKE"), mv("AR_FLAME") } },
    player = { types = { "NORMAL" }, defense = 90, special = 30 },
  },
}

-- ---------------------------------------------------------------- multi-turn battles
--
-- Full damage races. These are where move choice compounds: a chooser that
-- is 10% better per turn wins outright over six turns. `player` is a single
-- active mon; `party` is the bench the foresight setting will later read.

S.BATTLES = {
  {
    name = "even race",
    note = "mirror stats; only move choice separates them",
    enemy = { types = { "FIRE" }, hp = 105, attack = 50, speed = 50,
              moves = { mv("AR_JAB"), mv("AR_STRIKE"), mv("AR_FLAME") } },
    player = { types = { "GRASS" }, hp = 130, attack = 62, defense = 55,
               speed = 50, moves = { mv("AR_VINE"), mv("AR_STRIKE") } },
  },
  {
    name = "enemy outsped",
    note = "the AI moves second, so wasted turns cost more",
    enemy = { types = { "NORMAL" }, hp = 110, speed = 40,
              moves = { mv("AR_JAB"), mv("AR_STRIKE"), mv("AR_HAYMAKER") } },
    player = { types = { "NORMAL" }, hp = 110, speed = 80,
               moves = { mv("AR_STRIKE") } },
  },
  {
    name = "AI has the matchup",
    note = "a FIRE AI into GRASS should convert the advantage",
    -- player clock set to 5 turns: the brain's INFERNO (4t) wins, vanilla's
    -- weaker FLAME (5t) loses the race on the tie.
    enemy = { types = { "FIRE" }, hp = 105, attack = 45, speed = 45,
              moves = { mv("AR_STRIKE"), mv("AR_FLAME"), mv("AR_INFERNO") } },
    player = { types = { "GRASS" }, hp = 145, attack = 95, defense = 60,
               special = 95, speed = 60, moves = { mv("AR_VINE") } },
  },
  {
    -- Tuned so the fight is actually DECIDABLE: the player's output is
    -- close enough that abandoning the resisted STAB is what wins it.  An
    -- earlier version gave the player 33/turn against the AI's best 12,
    -- which no chooser can win -- a scenario neither AI can take measures
    -- nothing, so it was worth nothing as a datapoint.
    name = "AI is walled",
    note = "AI's STAB is resisted; it must abandon it for neutral damage",
    -- Balanced analytically, not by eye: the AI's best line (STRIKE, its
    -- neutral option) must kill in FEWER turns than the player needs, while
    -- its resisted STAB lines must lose the race.  The player's WATER STAB
    -- is special, so its special stat is the dial that sets its output.
    -- Tuned against MEASURED engine damage (Damage.compute at a mid roll),
    -- not an estimate: the estimator and the engine disagree once integer
    -- flooring bites, and tuning to the estimate produced a fight neither
    -- chooser could win.
    --   AI STRIKE  ~22/turn vs player 100hp -> 5 turns   (the right line)
    --   AI INFERNO ~16/turn at 85% acc      -> ~8 turns
    --   AI FLAME   ~9/turn  (resisted)      -> 12 turns
    --   player SPLASH ~22/turn vs AI 160hp  -> 8 turns
    enemy = { types = { "FIRE" }, hp = 160, attack = 105, speed = 55,
              moves = { mv("AR_FLAME"), mv("AR_INFERNO"), mv("AR_STRIKE") } },
    player = { types = { "WATER" }, hp = 100, defense = 50, special = 36,
               speed = 50, moves = { mv("AR_SPLASH") } },
  },
  {
    name = "glass cannon AI",
    note = "high attack, low HP: efficiency decides it",
    -- player clock ~5 turns: BLOOM (4t) converts, VINE (6t) does not.
    enemy = { types = { "GRASS" }, hp = 95, attack = 72, speed = 70,
              moves = { mv("AR_JAB"), mv("AR_VINE"), mv("AR_BLOOM") } },
    player = { types = { "WATER" }, hp = 150, attack = 58, defense = 68,
               special = 95, speed = 45, moves = { mv("AR_SPLASH") } },
  },
  {
    name = "long grind",
    note = "bulky both sides; small per-turn edges compound",
    -- player clock ~7 turns: TORRENT (6t) wins, SPLASH (8t) loses.
    enemy = { types = { "WATER" }, hp = 150, attack = 45, defense = 70,
              speed = 50,
              moves = { mv("AR_JAB"), mv("AR_SPLASH"), mv("AR_TORRENT") } },
    player = { types = { "FIRE" }, hp = 190, attack = 62, defense = 70,
               special = 115, speed = 50, moves = { mv("AR_FLAME") } },
  },
  {
    -- The AI is given a slight edge (more HP, a little more attack) so the
    -- fight is winnable IF it avoids the 0-power move and the weak one.
    -- The previous version was an exact mirror decided purely by speed-tie
    -- coin flips, so both choosers sat at 0% and the scenario said nothing.
    name = "status move trap",
    note = "a 0-power move in the set must not be chosen in a race",
    enemy = { types = { "NORMAL" }, hp = 140, attack = 60, speed = 55,
              moves = { mv("AR_GLARE"), mv("AR_JAB"), mv("AR_STRIKE") } },
    player = { types = { "NORMAL" }, hp = 120, speed = 50,
               moves = { mv("AR_STRIKE") } },
  },
  {
    -- AR_WILD is 100 power at 50% (50 expected) against AR_PERFECT's 60 at
    -- 100% (60 expected).  The earlier pairing (HAYMAKER 90x0.70 = 63 vs
    -- PERFECT 60x1.00 = 60) rounded to the SAME damage after the engine's
    -- integer floors, so both choosers scored identically and the scenario
    -- discriminated nothing.  This gap survives the flooring.
    name = "accuracy gamble",
    note = "a 50%-accurate nuke is WORSE than a reliable hit; AI must decline it",
    -- VARIANCE MATTERS HERE, and that is the point of the scenario.
    --
    -- AR_WILD is 100 power at 50% accuracy: 18/turn on average, but its
    -- outcome distribution is wide.  AR_PERFECT is 22/turn every turn.
    -- Expected value says take PERFECT, and over a long race it wins --
    -- but in a SHORT race with no slack, the gamble's upside tail can beat
    -- a steady line that needs every one of its turns.
    --
    -- The player is given enough slack (8 turns against the brain's 6)
    -- that expected value is genuinely the right call, so this scenario
    -- rewards the correct reasoning rather than a lucky streak.  An
    -- earlier tuning gave the brain exactly 6 turns to land 6 hits, where
    -- a single miss lost the race and vanilla's gamble won on variance --
    -- the brain was right and lost anyway.
    --   AI PERFECT 22/turn vs player 130hp -> 6 turns
    --   AI WILD    18/turn (50% acc)       -> 8 turns, high variance
    --   player STRIKE ~15/turn vs AI 125hp -> 8 turns
    enemy = { types = { "NORMAL" }, hp = 125, attack = 60, speed = 45,
              moves = { mv("AR_WILD"), mv("AR_PERFECT") } },
    player = { types = { "NORMAL" }, hp = 130, attack = 52, speed = 60,
               moves = { mv("AR_STRIKE") } },
  },
}


-- ---------------------------------------------------------------- team battles
--
-- Full 3v3 fights, where foresight can finally matter: the AI has a bench,
-- so knowing what the PLAYER has on theirs changes which move is worth
-- leaning on and when a switch pays.
--
-- Every team is built so the matchup ROTATES: the player's lead is beaten
-- by one AI mon and beats another, so choosing what to keep in and what to
-- send is a real decision rather than a fixed damage race.
--
-- `note` says what the scenario is meant to discriminate.

-- ---------------------------------------------------------------- team battles
--
-- Full multi-Pokemon fights: faints, replacements, and an AI that may spend
-- a turn switching.  This is the only tier where FORESIGHT can be measured
-- at all -- in a single-mon race, knowing what sits on the bench is worth
-- nothing because nothing ever switches in.
--
-- Team members are built from ONE statline so a fight is never decided by a
-- hidden stat edge.  Every mon has identical HP/attack/defense/special and
-- the same speed; only TYPES and MOVES differ.  That is the whole point: if
-- the AI wins, it won on decisions, because nothing else was different.
--
-- Speed ties are broken by a coin flip in TurnOrder, so identical speeds
-- keep turn order fair across seeds rather than handing one side a
-- permanent first strike.
--
-- Two deliberate exceptions to the mirror, both marked at their use site:
--   * `bulk` raises HP only, to make a fight decidable when the defender's
--     structural advantage (a fresh mon arriving against a worn-down one)
--     would otherwise make it unwinnable regardless of choice
--   * `fast` / `slow` shift speed, for scenarios about acting first
local function unit(name, types, moves, opts)
  opts = opts or {}
  return { name = name, types = types, moves = moves,
           hp = opts.hp or 120, attack = 60, defense = 55, special = 60,
           speed = opts.speed or 50, level = 20 }
end

-- shorthand move bundles, so a team reads as a role rather than a move list
local function stab_fire()  return { mv("AR_FLAME"), mv("AR_STRIKE") } end
local function stab_water() return { mv("AR_SPLASH"), mv("AR_STRIKE") } end
local function stab_grass() return { mv("AR_VINE"), mv("AR_STRIKE") } end
local function neutral()    return { mv("AR_STRIKE"), mv("AR_JAB") } end
local function nuke_fire()  return { mv("AR_INFERNO"), mv("AR_FLAME"), mv("AR_STRIKE") } end
local function nuke_water() return { mv("AR_TORRENT"), mv("AR_SPLASH"), mv("AR_STRIKE") } end
local function nuke_grass() return { mv("AR_BLOOM"), mv("AR_VINE"), mv("AR_STRIKE") } end

S.TEAMS = {
  -- ============================================================ A. bench knowledge
  -- The advantage sits on a bench the AI has not met.  Reading it is what
  -- separates the foresight tiers.

  {
    name = "neutral leads, typed bench",
    note = "turn 1 is a mirror; the advantage is entirely on the bench",
    enemy = {
      unit("E-NORM",  { "NORMAL" }, neutral()),
      unit("E-FIRE",  { "FIRE" },   stab_fire()),
      unit("E-WATER", { "WATER" },  stab_water()),
    },
    player = {
      unit("P-NORM",  { "NORMAL" }, neutral()),
      unit("P-GRASS", { "GRASS" },  stab_grass()),
      unit("P-WATER", { "WATER" },  stab_water()),
    },
  },
  {
    name = "bench counter waiting",
    note = "the player's bench resists the AI's STAB; leaning on it is a trap",
    -- 3v2 on COUNT: the defender's advantage in a team race is structural
    -- (a fresh mon arrives at full HP against a worn-down attacker), so a
    -- 2v2 here is unwinnable for the AI whatever it picks.  The third body
    -- makes the fight decidable, which is what lets the scenario measure
    -- choice instead of arrival arithmetic.
    enemy = {
      unit("E-FIRE", { "FIRE" },   stab_fire()),
      unit("E-NORM", { "NORMAL" }, neutral()),
      unit("E-WATR", { "WATER" },  stab_water()),
    },
    player = {
      unit("P-NORM",  { "NORMAL" }, neutral()),
      unit("P-WATER", { "WATER" },  stab_water()),
    },
  },
  {
    name = "two counters behind",
    note = "both benched player mons resist the AI's STAB, not just one",
    enemy = {
      unit("E-FIRE", { "FIRE" },  nuke_fire()),
      unit("E-NORM", { "NORMAL" }, neutral()),
      unit("E-GRSS", { "GRASS" }, stab_grass()),
    },
    player = {
      unit("P-NORM",  { "NORMAL" }, neutral()),
      unit("P-WATER", { "WATER" },  stab_water()),
      unit("P-WATR2", { "WATER" },  stab_water()),
    },
  },
  {
    name = "bench is harmless",
    note = "the bench does NOT resist; a bench-aware AI must not flinch",
    -- The control for the discount: reading the bench should change nothing
    -- when the bench holds no answer.  An AI that shades away from its STAB
    -- here is over-applying its team knowledge.
    enemy = {
      unit("E-FIRE", { "FIRE" },   stab_fire()),
      unit("E-NORM", { "NORMAL" }, neutral()),
    },
    player = {
      unit("P-GRASS", { "GRASS" }, stab_grass()),
      unit("P-GRSS2", { "GRASS" }, stab_grass()),
    },
  },
  {
    name = "mixed bench, one answer",
    note = "one of three benched mons resists; a mild discount, not a veto",
    enemy = {
      unit("E-FIRE", { "FIRE" },   nuke_fire()),
      unit("E-NORM", { "NORMAL" }, neutral()),
      unit("E-WATR", { "WATER" },  stab_water()),
    },
    player = {
      unit("P-NORM",  { "NORMAL" }, neutral()),
      unit("P-GRASS", { "GRASS" },  stab_grass()),
      unit("P-WATER", { "WATER" },  stab_water()),
    },
  },

  -- ============================================================ B. switching
  -- The AI holds an answer it must CHOOSE to send.  Retreating converts the
  -- position; refusing to retreat loses it.

  {
    name = "AI has a counter to send",
    note = "the AI must retreat its outmatched lead for the counter behind it",
    enemy = {
      unit("E-GRASS", { "GRASS" }, stab_grass()),
      unit("E-WATER", { "WATER" }, stab_water()),
    },
    player = {
      unit("P-FIRE", { "FIRE" },   stab_fire()),
      unit("P-NORM", { "NORMAL" }, neutral()),
    },
  },
  {
    name = "counter is buried deep",
    note = "the answer is in slot 3, so the AI must look past slot 2",
    enemy = {
      unit("E-GRASS", { "GRASS" }, stab_grass()),
      unit("E-GRSS2", { "GRASS" }, stab_grass()),
      unit("E-WATER", { "WATER" }, nuke_water()),
    },
    player = {
      unit("P-FIRE", { "FIRE" },  nuke_fire()),
      unit("P-NORM", { "NORMAL" }, neutral()),
    },
  },
  {
    name = "no counter to send",
    note = "every AI mon is outmatched; switching is pure loss, so do not",
    -- The control for switching: an AI that retreats when nothing behind it
    -- is better just donates free turns.  Staying in is correct here.
    -- bulk on the AI side: without it the player's FIRE pair kills in ~6
    -- turns whatever the AI does, so the scenario cannot show that staying
    -- in is the right call.
    enemy = {
      unit("E-GRASS", { "GRASS" }, stab_grass(), { hp = 400 }),
      unit("E-GRSS2", { "GRASS" }, stab_grass(), { hp = 400 }),
    },
    player = {
      unit("P-FIRE",  { "FIRE" }, { mv("AR_FLAME") }),
      unit("P-FIRE2", { "FIRE" }, { mv("AR_FLAME") }),
    },
  },
  {
    name = "switch costs the KO",
    note = "the AI can kill this turn; no bench knowledge may override that",
    -- The lethality guard, as a whole battle rather than a single position.
    enemy = {
      unit("E-FIRE", { "FIRE" },   nuke_fire()),
      unit("E-WATR", { "WATER" },  stab_water()),
    },
    player = {
      unit("P-GRASS", { "GRASS" }, stab_grass(), { hp = 40 }),  -- nearly dead
      unit("P-WATER", { "WATER" }, stab_water()),
    },
  },
  {
    name = "double switch bait",
    note = "retreating into the wrong mon is worse than staying in",
    enemy = {
      unit("E-WATER", { "WATER" }, stab_water()),
      unit("E-FIRE",  { "FIRE" },  stab_fire()),
      unit("E-NORM",  { "NORMAL" }, neutral()),
    },
    player = {
      unit("P-GRASS", { "GRASS" }, nuke_grass()),
      unit("P-FIRE",  { "FIRE" },  stab_fire()),
    },
  },

  -- ============================================================ C. move quality
  -- No type drama: these separate an AI that reads power and accuracy from
  -- one that does not, across a full team.

  {
    name = "power blind 3v3",
    note = "every mon carries a weak and a strong same-type move",
    -- The player gets ONE move, so it has no decision to make: the AI's
    -- choice quality is then the only variable in the fight.  A symmetric
    -- moveset would make this a mirror decided by the speed-tie coin flip.
    enemy = {
      unit("E-A", { "NORMAL" }, { mv("AR_JAB"), mv("AR_PERFECT") }),
      unit("E-B", { "NORMAL" }, { mv("AR_JAB"), mv("AR_PERFECT") }),
      unit("E-C", { "NORMAL" }, { mv("AR_JAB"), mv("AR_PERFECT") }),
    },
    -- the player throws STRIKE (50 pow); the AI's PERFECT is 60, so finding
    -- it is a genuine edge.  Picking JAB (35) instead loses the race.
    player = {
      unit("P-A", { "NORMAL" }, { mv("AR_STRIKE") }),
      unit("P-B", { "NORMAL" }, { mv("AR_STRIKE") }),
      unit("P-C", { "NORMAL" }, { mv("AR_STRIKE") }),
    },
  },
  {
    name = "accuracy discipline 3v3",
    note = "a 50%-accurate nuke is on every set and must be declined",
    enemy = {
      unit("E-A", { "NORMAL" }, { mv("AR_WILD"), mv("AR_PERFECT") }),
      unit("E-B", { "NORMAL" }, { mv("AR_WILD"), mv("AR_PERFECT") }),
      unit("E-C", { "NORMAL" }, { mv("AR_WILD"), mv("AR_PERFECT") }),
    },
    player = {
      unit("P-A", { "NORMAL" }, neutral()),
      unit("P-B", { "NORMAL" }, neutral()),
      unit("P-C", { "NORMAL" }, neutral()),
    },
  },
  {
    name = "status move on every set",
    note = "a 0-power move is always available and must never be chosen",
    enemy = {
      unit("E-A", { "NORMAL" }, { mv("AR_GLARE"), mv("AR_PERFECT") }),
      unit("E-B", { "NORMAL" }, { mv("AR_GLARE"), mv("AR_PERFECT") }),
      unit("E-C", { "NORMAL" }, { mv("AR_GLARE"), mv("AR_PERFECT") }),
    },
    -- PERFECT (60) beats the player's STRIKE (50); throwing the 0-power
    -- GLARE instead throws the whole race.
    player = {
      unit("P-A", { "NORMAL" }, { mv("AR_STRIKE") }),
      unit("P-B", { "NORMAL" }, { mv("AR_STRIKE") }),
      unit("P-C", { "NORMAL" }, { mv("AR_STRIKE") }),
    },
  },
  {
    name = "STAB vs raw power",
    note = "STAB 45 beats neutral 50; vanilla cannot see either number",
    enemy = {
      unit("E-A", { "FIRE" },  { mv("AR_FLAME"), mv("AR_JAB") }),
      unit("E-B", { "WATER" }, { mv("AR_SPLASH"), mv("AR_JAB") }),
      unit("E-C", { "GRASS" }, { mv("AR_VINE"), mv("AR_JAB") }),
    },
    player = {
      unit("P-A", { "NORMAL" }, { mv("AR_JAB") }),
      unit("P-B", { "NORMAL" }, { mv("AR_JAB") }),
      unit("P-C", { "NORMAL" }, { mv("AR_JAB") }),
    },
  },
  {
    name = "resisted STAB everywhere",
    note = "every AI mon's STAB is resisted; all must fall back to neutral",
    -- AI bulk again: FIRE into WATER is resisted both ways round, so
    -- without it the player simply out-damages every line the AI has.
    enemy = {
      unit("E-A", { "FIRE" }, nuke_fire(), { hp = 280 }),
      unit("E-B", { "FIRE" }, nuke_fire(), { hp = 280 }),
      unit("E-C", { "FIRE" }, stab_fire(), { hp = 280 }),
    },
    player = {
      unit("P-A", { "WATER" }, { mv("AR_SPLASH") }),
      unit("P-B", { "WATER" }, { mv("AR_SPLASH") }),
    },
  },

  -- ============================================================ D. attrition
  -- Long fights where small per-turn edges compound, and short ones where
  -- a single wasted turn is the whole margin.

  {
    name = "long 3v3 grind",
    note = "six mons, no free wins; per-turn edges compound",
    enemy = {
      unit("E-A", { "NORMAL" }, { mv("AR_STRIKE"), mv("AR_JAB"), mv("AR_HAYMAKER") }),
      unit("E-B", { "WATER" },  nuke_water()),
      unit("E-C", { "GRASS" },  nuke_grass()),
    },
    player = {
      unit("P-A", { "NORMAL" }, { mv("AR_STRIKE"), mv("AR_PERFECT") }),
      unit("P-B", { "FIRE" },   stab_fire()),
      unit("P-C", { "WATER" },  stab_water()),
    },
  },
  {
    name = "bulky 3v3 marathon",
    note = "double HP both sides: the longest fight, edges compound most",
    enemy = {
      unit("E-A", { "NORMAL" }, neutral(),   { hp = 240 }),
      unit("E-B", { "WATER" },  nuke_water(), { hp = 240 }),
      unit("E-C", { "GRASS" },  nuke_grass(), { hp = 240 }),
    },
    player = {
      unit("P-A", { "NORMAL" }, neutral(),   { hp = 240 }),
      unit("P-B", { "FIRE" },   stab_fire(), { hp = 240 }),
      unit("P-C", { "WATER" },  stab_water(), { hp = 240 }),
    },
  },
  {
    name = "fragile sprint",
    note = "half HP both sides: one wasted turn is the entire margin",
    enemy = {
      unit("E-A", { "NORMAL" }, neutral(),   { hp = 60 }),
      unit("E-B", { "FIRE" },   stab_fire(), { hp = 60 }),
      unit("E-C", { "WATER" },  stab_water(), { hp = 60 }),
    },
    player = {
      unit("P-A", { "NORMAL" }, { mv("AR_STRIKE") }, { hp = 60 }),
      unit("P-B", { "GRASS" },  { mv("AR_VINE") },   { hp = 60 }),
      unit("P-C", { "WATER" },  { mv("AR_SPLASH") }, { hp = 60 }),
    },
  },
  {
    name = "AI outsped throughout",
    note = "the AI moves second every turn, so wasted turns cost double",
    enemy = {
      unit("E-A", { "NORMAL" }, neutral(),   { speed = 40 }),
      unit("E-B", { "FIRE" },   stab_fire(), { speed = 40 }),
      unit("E-C", { "WATER" },  stab_water(), { speed = 40 }),
    },
    player = {
      unit("P-A", { "NORMAL" }, neutral(),   { speed = 70 }),
      unit("P-B", { "GRASS" },  stab_grass(), { speed = 70 }),
      unit("P-C", { "WATER" },  stab_water(), { speed = 70 }),
    },
  },
  {
    name = "AI outspeeds throughout",
    note = "the AI moves first every turn; the mirror of the above",
    enemy = {
      unit("E-A", { "NORMAL" }, neutral(),   { speed = 70 }),
      unit("E-B", { "FIRE" },   stab_fire(), { speed = 70 }),
      unit("E-C", { "WATER" },  stab_water(), { speed = 70 }),
    },
    player = {
      unit("P-A", { "NORMAL" }, neutral(),   { speed = 40 }),
      unit("P-B", { "GRASS" },  stab_grass(), { speed = 40 }),
      unit("P-C", { "WATER" },  stab_water(), { speed = 40 }),
    },
  },
}

-- ---------------------------------------------------------------- feature scenarios
--
-- The 20 team scenarios above are pure damage races: no status, no setup, no
-- healing, no Gen 1 exploits.  That made four of the AI's features invisible
-- in the vanilla comparison -- the win rates looked healthy while measuring
-- none of them.
--
-- These add teams built around each feature, so the comparison covers what
-- the AI actually does rather than only what it did first.
S.FEATURE_TEAMS = {
  {
    name = "sleep decides it",
    note = "a reliable sleep move: vanilla scores it 10 like anything else",
    -- The player OUT-DAMAGES the AI, so the only way to win is to buy turns
    -- with sleep.  Without that the scenario is a race the AI simply loses,
    -- and vanilla wins it too -- which is what made this measure nothing.
    enemy = {
      unit("E-SLEEP", { "GRASS" }, { mv("AR_SPORE"), mv("AR_VINE") },
           { hp = 130 }),
      unit("E-B", { "NORMAL" }, { mv("AR_JAB") }, { hp = 130 }),
    },
    player = {
      unit("P-A", { "NORMAL" }, { mv("AR_PERFECT") }, { hp = 120 }),
      unit("P-B", { "NORMAL" }, { mv("AR_PERFECT") }, { hp = 120 }),
    },
  },
  {
    name = "sleep on a wasted target",
    note = "control: the target is already asleep, so re-applying is a loss",
    enemy = {
      unit("E-SLEEP", { "GRASS" }, { mv("AR_SPORE"), mv("AR_VINE") }),
      unit("E-B", { "NORMAL" }, neutral()),
    },
    player = {
      unit("P-A", { "NORMAL" }, { mv("AR_STRIKE") }),
      unit("P-B", { "NORMAL" }, { mv("AR_STRIKE") }),
    },
  },
  {
    name = "paralysis for the initiative",
    note = "the player is faster; paralysis quarters that and flips the race",
    -- The player is faster AND hits harder, so the AI only survives by
    -- quartering that speed.  An even race lets vanilla win too.
    enemy = {
      unit("E-ZAP", { "NORMAL" }, { mv("AR_ZAP"), mv("AR_STRIKE") },
           { speed = 45, hp = 130 }),
      unit("E-B", { "NORMAL" }, { mv("AR_STRIKE") }, { speed = 45, hp = 130 }),
    },
    player = {
      unit("P-FAST", { "NORMAL" }, { mv("AR_PERFECT") }, { speed = 80, hp = 120 }),
      unit("P-B", { "NORMAL" }, { mv("AR_PERFECT") }, { speed = 80, hp = 120 }),
    },
  },
  {
    name = "poison in a long grind",
    note = "bulky both sides, so 1/16 per turn compounds into the win",
    -- Close enough that the residual tick is the margin: the player
    -- out-damages the AI slightly, so only poison closes the gap.
    enemy = {
      unit("E-TOX", { "POISON" }, { mv("AR_TOXIN"), mv("AR_JAB") },
           { hp = 240 }),
      unit("E-B", { "NORMAL" }, { mv("AR_JAB") }, { hp = 240 }),
    },
    player = {
      unit("P-A", { "NORMAL" }, { mv("AR_STRIKE") }, { hp = 200 }),
      unit("P-B", { "NORMAL" }, { mv("AR_STRIKE") }, { hp = 200 }),
    },
  },
  {
    name = "setup sweeper",
    note = "a free turn early doubles every hit after it",
    -- Without the buff the AI loses the race; with it, every later hit is
    -- doubled and it wins.  Tuned so the setup turn is affordable but the
    -- unbuffed damage is not enough.
    -- The AI's raw output must NOT be enough: AR_JAB alone loses the race,
    -- so only the doubled damage after AR_DANCE wins it.  Tuned by measuring
    -- rather than by eye -- an earlier version left the AI strong enough to
    -- win by attacking, so deleting setup scoring changed nothing.
    enemy = {
      unit("E-SETUP", { "NORMAL" }, { mv("AR_DANCE"), mv("AR_JAB") },
           { hp = 260, attack = 45 }),
      unit("E-B", { "NORMAL" }, { mv("AR_JAB") }, { hp = 120, attack = 45 }),
    },
    player = {
      unit("P-A", { "NORMAL" }, { mv("AR_STRIKE") }, { hp = 170, attack = 62 }),
      unit("P-B", { "NORMAL" }, { mv("AR_STRIKE") }, { hp = 170, attack = 62 }),
    },
  },
  {
    name = "wall that heals",
    note = "a heal that outpaces the chip damage wins by attrition alone",
    -- The wall must be LOSING the raw race, so only healing wins it: the
    -- player out-damages it, and a 50% heal outpaces that chip.  An earlier
    -- version gave the wall enough bulk to win by stats alone, so it never
    -- healed at all and the scenario measured nothing (the AI played eight
    -- straight attacks).
    enemy = {
      unit("E-WALL", { "NORMAL" }, { mv("AR_MEND"), mv("AR_JAB") },
           { hp = 150, defense = 70 }),
      unit("E-B", { "NORMAL" }, { mv("AR_JAB") }, { hp = 150 }),
    },
    player = {
      unit("P-A", { "NORMAL" }, { mv("AR_STRIKE") }, { hp = 150 }),
      unit("P-B", { "NORMAL" }, { mv("AR_STRIKE") }, { hp = 150 }),
    },
  },
  {
    name = "multi-hit beats big single",
    note = "18 power x ~3 hits vs a 50-power single: vanilla reads 18 < 50",
    -- The AI's multi-hit must clearly beat its own single-hit option AND
    -- the player's output, or accuracy variance decides the fight instead of
    -- move choice.  AR_FLURRY x~3 is ~54/turn against AR_JAB's 12.
    enemy = {
      unit("E-HITS", { "NORMAL" }, { mv("AR_FLURRY"), mv("AR_JAB") },
           { hp = 150 }),
      unit("E-B", { "NORMAL" }, neutral(), { hp = 150 }),
    },
    player = {
      unit("P-A", { "NORMAL" }, { mv("AR_JAB") }, { hp = 120 }),
      unit("P-B", { "NORMAL" }, { mv("AR_JAB") }, { hp = 120 }),
    },
  },
  {
    name = "explosion trap",
    note = "170 power looks best; using it at full health throws the mon away",
    -- Winnable by ATTACKING normally; Explosion throws the fight.  The AI
    -- has the better team, so the only way to lose is to suicide.
    enemy = {
      unit("E-BOOM", { "NORMAL" }, { mv("AR_BOOM"), mv("AR_PERFECT") },
           { hp = 170 }),
      unit("E-B", { "NORMAL" }, { mv("AR_PERFECT") }, { hp = 170 }),
      unit("E-C", { "NORMAL" }, { mv("AR_PERFECT") }, { hp = 170 }),
    },
    player = {
      unit("P-A", { "NORMAL" }, { mv("AR_JAB") }, { hp = 130 }),
      unit("P-B", { "NORMAL" }, { mv("AR_JAB") }, { hp = 130 }),
    },
  },
  {
    name = "recoil suicide",
    note = "a 100-power recoil move that can kill its own user",
    -- Enough bulk that the recoil is survivable and the big move is right,
    -- but a weak alternative so declining it entirely also loses.  The
    -- decision under test is WHEN to stop using it, not whether to ever.
    enemy = {
      unit("E-RECOIL", { "NORMAL" }, { mv("AR_CRASH"), mv("AR_JAB") },
           { hp = 200 }),
      unit("E-B", { "NORMAL" }, { mv("AR_JAB") }, { hp = 200 }),
    },
    player = {
      unit("P-A", { "NORMAL" }, { mv("AR_JAB") }, { hp = 130 }),
      unit("P-B", { "NORMAL" }, { mv("AR_JAB") }, { hp = 130 }),
    },
  },
  {
    name = "drain sustain",
    note = "a draining move that heals back half of what it deals",
    -- The healing is the margin: AR_SIPHON and AR_JAB deal similar damage,
    -- but only one gives HP back, and the fight is close enough that it
    -- decides the outcome.
    enemy = {
      unit("E-DRAIN", { "GRASS" }, { mv("AR_SIPHON"), mv("AR_JAB") },
           { hp = 120 }),
      unit("E-B", { "NORMAL" }, { mv("AR_JAB") }, { hp = 120 }),
    },
    player = {
      unit("P-A", { "WATER" }, { mv("AR_STRIKE") }, { hp = 130 }),
      unit("P-B", { "WATER" }, { mv("AR_STRIKE") }, { hp = 130 }),
    },
  },
}

return S

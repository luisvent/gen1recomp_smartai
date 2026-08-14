-- smart_ai: a full-brain trainer AI rework.
--
-- Vanilla Gen 1 trainer AI (engine/battle/trainer_ai.asm) never looks at
-- damage.  It starts every usable move at score 10, nudges by +/-1 through
-- three layers, and picks the MINIMUM -- so a Water trainer facing a Fire mon
-- picks Water Gun over Hydro Pump as readily as the reverse, and never notices
-- it has a lethal move in the slot.  It also never reads its own PP.
--
-- This mod replaces the decision entirely via the ai_classes "brain" seam
-- (src/mods/Schemas.lua R.ai_classes), which src/battle/BattleState.lua
-- vanillaEnemyAction consults BEFORE class item/switch logic and before move
-- scoring.  A brain returns the enemy's whole action for the turn.
--
-- Design constraints this respects:
--   * Wild battles are untouched -- a brain is per-trainer-class, and
--     BattleState only reaches brains when kind == "trainer".
--   * All game data is read from the merged registries through `mod`, never
--     by requiring src/battle/*, so this needs no engine_internals permission
--     and it composes with mods that patch moves or the type chart.
--   * The ruleset still owns the quirks.  We predict damage with the same
--     inputs the engine will use, but we never bypass the engine's own rolls.

-- Action shapes the engine accepts back from a brain, all observed at
-- src/battle/TrainerAI.lua and BattleState:resolveTurn:
--   { id = "THUNDERBOLT", pp = 15 }      -- use a move (a curMoves entry)
--   { id = "STRUGGLE", pp = 1, struggle = true }
--   { special = "aiItem",  item = "HYPER_POTION" }
--   { special = "aiSwitch", index = <enemyParty index> }

local BASE_SCORE = 10

return function(mod)
  -- Schema shape is what ManagerState:buildOptionRows reads: `type` (not
  -- `kind`), and a choice row's `choices` are {LABEL, value} pairs -- the
  -- manager shows choice[1] and stores choice[2].  A row that misses either
  -- is silently skipped as malformed, which shows up in game as an options
  -- page with nothing on it but RESET DEFAULTS.
  -- ONE option.
  --
  -- The mod used to carry AI SKILL (faithful/sharp/brutal) alongside
  -- foresight, which muddied what it was for: "faithful" was really an
  -- off switch duplicating the mod manager's own enable toggle, and
  -- "sharp" vs "brutal" differed only in whether a lethal move got a
  -- bonus -- a distinction nobody could see in play.
  --
  -- What remains is the axis that actually changes the AI's character:
  -- how much it is allowed to KNOW.  Everything else is always on, so the
  -- difference between vanilla and smart_ai is unambiguous.
  mod.options:define({
    -- OFF: the AI reasons only from what is on screen -- the mon in front
    --      of it -- which is what a human opponent can see.
    -- ON:  it also reads your bench, and may switch to answer it.  No
    --      human could know this, which is why it is opt-in.
    { key = "omniscient", label = "AI FORESIGHT", type = "toggle",
      default = false },
    -- STRATEGY: plan the whole battle instead of only the current turn.
    --
    -- Off, the AI is a strong tactical player -- it reads the race, prices
    -- moves correctly, and switches when outmatched, all judged against the
    -- mon in front of it.  On, it also scores its whole team against yours,
    -- identifies which of its Pokemon is the win condition, and lets that
    -- reshape the turn: protecting the answer, and spending mons that are
    -- lost anyway on something lasting.
    --
    -- Separate from foresight on purpose.  Foresight is what the AI may
    -- KNOW; this is what it does with it.  Kept opt-in so the tactical AI
    -- stays exactly as it is today.
    { key = "strategy", label = "AI STRATEGY", type = "toggle",
      default = false },
  })

  -- ---------------------------------------------------------------- helpers

  -- The merged view of a registry: other mods' patches are already folded in,
  -- which is the whole reason to read through `mod.content` instead of the
  -- shipped tables.
  local function moveDef(battle, id)
    return battle.data and battle.data.moves and battle.data.moves[id]
  end

  -- Type effectiveness as a x10 multiplier, read off the merged type_chart
  -- registry (shape: { matchups = {{attacker, defender, multiplier}, ...},
  -- types = {...} }, see src/battle/TypeChart.lua).  Each matching ROM row
  -- applies independently and we floor after every one, exactly as
  -- AdjustDamageForMoveType does -- so dual types multiply.
  local function effectiveness(battle, mvType, defender)
    local chart = battle.data and battle.data.type_chart
    local matchups = chart and chart.matchups
    if not matchups then return 10 end
    local mult = 10
    for _, row in ipairs(matchups) do
      if row.attacker == mvType then
        for _, defType in ipairs(defender.curTypes or {}) do
          if row.defender == defType then
            mult = math.floor(mult * (row.multiplier or 10) / 10)
            break
          end
        end
      end
    end
    return mult
  end

  local function stageMult(stage)
    -- engine/battle/core.asm ApplyStatMod: the x2/2 .. x8/2 ladder.
    local NUM = { [-6]=25, [-5]=28, [-4]=33, [-3]=40, [-2]=50, [-1]=66,
                  [0]=100, [1]=150, [2]=200, [3]=250, [4]=300, [5]=350, [6]=400 }
    return (NUM[stage or 0] or 100) / 100
  end

  -- A deterministic damage estimate for ranking moves.  This is NOT the
  -- engine's roll -- it uses the average of the 217..255 random factor and no
  -- crit -- because a brain that rolled its own RNG would desync the battle's
  -- RNG stream and break the fingerprint parity gates.
  local function estimateDamage(battle, user, target, def)
    if not def or (def.power or 0) <= 0 then return 0 end

    -- Gen 1 categorizes by TYPE, not per-move.  The merged type_chart's type
    -- records carry that category, so a mod that adds a type (or reclassifies
    -- one) is respected instead of being second-guessed by a local table.
    local chart = battle.data and battle.data.type_chart
    local typeRec = chart and chart.types and chart.types[def.type]
    local special = typeRec and typeRec.category == "special" or false

    local atkStat = special and "special" or "attack"
    local defStat = special and "special" or "defense"
    local atk = (user.curStats and user.curStats[atkStat] or 1)
                * stageMult(user.stages and user.stages[atkStat])
    local dfn = (target.curStats and target.curStats[defStat] or 1)
                * stageMult(target.stages and target.stages[defStat])
    if dfn < 1 then dfn = 1 end

    local level = (user.mon and user.mon.level) or 1
    local base = math.floor(math.floor(math.floor(
      2 * level / 5 + 2) * def.power * atk / dfn) / 50) + 2

    -- STAB
    for _, t in ipairs(user.curTypes or {}) do
      if t == def.type then base = math.floor(base * 3 / 2) break end
    end

    base = math.floor(base * effectiveness(battle, def.type, target) / 10)
    -- average of the 217/255 damage roll
    base = math.floor(base * 236 / 255)
    -- accuracy-weight it so a 70%-accurate nuke ranks below a reliable hit
    local acc = def.accuracy or 100
    if acc > 100 then acc = 100 end
    return base * acc / 100
  end

  -- ---------------------------------------------------------------- foresight
  --
  -- What the AI is allowed to know about the player's TEAM, as opposed to
  -- the active mon in front of it.
  --
  -- The engine hands a brain the whole battle object, and
  -- battle.game.save.party is the player's live party -- every benched mon,
  -- its species, level, HP, and exact moveset with current PP.  That is
  -- information no human opponent could have, so reading it is a deliberate
  -- choice and not something to do by default.
  --
  --   blind       reads only the active mon.  Nothing here runs.
  --   scouting    reads the bench's SPECIES/TYPES only -- roughly what a
  --               player reveals by sending mons out over a battle.
  --   omniscient  reads the bench outright, movesets included.
  --
  -- Everything below returns nil under "blind", so the blind path executes
  -- exactly the code it did before foresight existed.

  local function benchOf(battle)
    local party = battle.game and battle.game.save and battle.game.save.party
    if type(party) ~= "table" then return nil end
    local out, active = {}, battle.player and battle.player.mon
    for _, mon in ipairs(party) do
      -- the active mon is not "bench"; it is already fully visible
      if mon ~= active and (mon.hp or 0) > 0 then out[#out + 1] = mon end
    end
    return #out > 0 and out or nil
  end

  -- A party entry's types.  A real save entry carries only `species`, so the
  -- types come from the merged pokemon registry; the `types` fallback covers
  -- entries that carry them inline.
  local function typesOf(battle, mon)
    if type(mon.types) == "table" then return mon.types end
    local species = battle.data.pokemon and battle.data.pokemon[mon.species]
    return species and species.types or nil
  end

  -- ---------------------------------------------------------------- memory
  --
  -- WHAT THE PLAYER HAS ACTUALLY DONE THIS BATTLE.
  --
  -- Adapted from the Essentials AI's AIMemory object.  The idea worth taking
  -- is that a battle is a sequence, not a series of unrelated positions: a
  -- player who switched away from your Fire mon twice will do it again, and
  -- an AI that never notices keeps handing them the same free turn.
  --
  -- Only observations go in here -- what was actually played.  That keeps it
  -- honest under any foresight setting, and it is what lets the AI counter
  -- PATTERNS rather than just read stats.
  --
  -- Rides on the battle object so it dies with the battle: no cross-battle
  -- learning, which would be both unfair and a save-state hazard.
  local function memoryOf(battle)
    local mem = battle.smartAiMemory
    if not mem then
      mem = {
        playerMoves = {},      -- [species] = { [moveId] = true }
        moveOrder = {},        -- most recent player moves, newest first
        switches = 0,          -- how many times the player has switched
        turns = 0,             -- turns observed
        lastPlayerSpecies = nil,
        lastPlayerHp = nil,
        damageTaken = {},      -- per-turn damage the AI has taken
        switchedAwayFrom = {}, -- [aiSpecies] = times the player fled it
        failedSwitchTo = {},   -- [partyIndex] = times a switch there went badly
      }
      battle.smartAiMemory = mem
    end
    return mem
  end

  -- Observe the position at the top of each AI decision.  The engine has no
  -- lastMoveUsed field for us to read (checked: BattleState tracks none), so
  -- the memory infers what it can from state changes between turns.
  local function observe(battle)
    local mem = memoryOf(battle)
    local turn = battle.turnCount or 0
    if mem.turns == turn then return mem end -- already observed this turn
    mem.turns = turn

    local player = battle.player
    if not (player and player.mon) then return mem end

    -- Identify the mon in front of us.  A real save entry always carries a
    -- species; test battlers and mods may not, so fall back to the battler
    -- table itself -- identity is all this needs, not a readable name.
    local species = player.mon.species or player.name or player.mon

    -- A different species in front of us than last turn means the player
    -- switched (or ours fainted and theirs stayed -- close enough, and the
    -- false positive is harmless: it only makes the AI slightly warier).
    if mem.lastPlayerSpecies and species ~= mem.lastPlayerSpecies then
      mem.switches = mem.switches + 1
      -- remember WHICH of our mons they ran from: that mon is a threat they
      -- respect, and worth sending back out
      local ourMon = battle.enemy and battle.enemy.mon
      local ours = ourMon and (ourMon.species or battle.enemy.name)
      if ours then
        mem.switchedAwayFrom[ours] = (mem.switchedAwayFrom[ours] or 0) + 1
      end
    end
    mem.lastPlayerSpecies = species

    -- record the player's revealed moveset (their curMoves is what the
    -- engine will actually let them pick from)
    mem.playerMoves[species] = mem.playerMoves[species] or {}
    for _, mv in ipairs(player.curMoves or {}) do
      mem.playerMoves[species][mv.id] = true
    end

    return mem
  end

  -- Does the player switch often enough to be worth playing around?
  -- Essentials uses "more than 30% of turns"; the same ratio works here.
  local function playerSwitchesOften(mem)
    if mem.turns < 3 then return false end
    return (mem.switches / mem.turns) > 0.3
  end

  -- The risk that this move leaves the AI facing a bad switch-in: if the
  -- player has a healthy benched mon that RESISTS the move being judged,
  -- leaning on that move is worth less than its raw damage suggests.
  --
  -- Returns a multiplier in (0, 1]; 1 means "no reason to discount".
  local function switchInDiscount(battle, def, foresight)
    if foresight == "blind" or not def or (def.power or 0) <= 0 then return 1 end
    local bench = benchOf(battle)
    if not bench then return 1 end

    local resists, total = 0, 0
    for _, mon in ipairs(bench) do
      local types = typesOf(battle, mon)
      if types then
        total = total + 1
        -- effectiveness() takes a battler-shaped table; the bench mon only
        -- needs its types for this question
        if effectiveness(battle, def.type, { curTypes = types }) < 10 then
          resists = resists + 1
        end
      end
    end
    if total == 0 then return 1 end

    -- A move half the remaining team resists is worth ~15% less to lean on.
    -- Deliberately mild: this is a tiebreak between comparable moves, not a
    -- licence to override the damage ranking outright.
    return 1 - 0.30 * (resists / total)
  end
  -- ---------------------------------------------------------------- evaluation
  --
  -- HOW A HUMAN EXPERT ACTUALLY THINKS ABOUT A POSITION.
  --
  -- Earlier versions of this file compared raw move scores and asked "am I
  -- dealing more than I take?".  That model failed repeatedly in play, and
  -- the failures were not tuning problems -- they were the wrong question:
  --
  --   * Victreebel stayed in against Charizard because Charizard carried a
  --     weak EMBER, so the raw numbers looked close.
  --   * Starmie stayed in against Venusaur while needing ELEVEN turns to
  --     kill something that killed it in TWO.
  --
  -- Raw damage per turn is meaningless on its own.  What decides a fight is
  -- the RACE: how many turns do I need to kill you, versus how many turns
  -- until you kill me, and who moves first.  A player reads that instantly.
  -- Everything below is built on that one number.

  local HUGE = 999

  -- Turns for `attacker` to KO `defender`, using the best move it has.
  -- Returns turns, the move, and the per-turn damage.
  local function turnsToKO(battle, attacker, defender)
    local best, bestDmg = nil, 0
    for i, mv in ipairs(attacker.curMoves or {}) do
      local usable = attacker.disabledSlot ~= i
        and ((battle.ruleset and battle.ruleset.enemyUnlimitedPP)
             or (mv.pp == nil) or (mv.pp or 0) > 0)
      if usable then
        local def = moveDef(battle, mv.id)
        local dmg = estimateDamage(battle, attacker, defender, def)
        if dmg > bestDmg then best, bestDmg = mv, dmg end
      end
    end
    if bestDmg <= 0 then return HUGE, best, 0 end
    local hp = (defender.mon and defender.mon.hp) or 0
    return math.max(1, math.ceil(hp / bestDmg)), best, bestDmg
  end

  -- Same question for a PARTY ENTRY (a bench mon), which has no battler
  -- shape: it carries species/moves but no curStats.  Build the minimum
  -- shape estimateDamage needs from the species record.
  local function benchBattler(battle, mon)
    local species = battle.data.pokemon and battle.data.pokemon[mon.species]
    -- Real party entries always carry COMPUTED stats (verified: a Pokemon.new
    -- mon has mon.stats with level-scaled values).  The baseStats fallback is
    -- only for synthetic test mons; using it for a real one would badly
    -- understate speed and HP, so it is a fallback and not the normal path.
    local stats = mon.stats or (species and species.baseStats) or {}
    return {
      curTypes = typesOf(battle, mon) or {},
      curMoves = mon.moves or {},
      stages = {},
      curStats = {
        hp = stats.hp or 100,
        attack = stats.attack or 50, defense = stats.defense or 50,
        speed = stats.speed or 50, special = stats.special or 50,
      },
      mon = mon,
    }
  end

  -- EFFECTIVE speed, the number the engine actually compares.
  --
  -- Reading raw curStats.speed -- which this did originally -- is wrong in
  -- three ways that all matter in play, verified against
  -- src/battle/TurnOrder.lua effectiveSpeed:
  --
  --   * stat stages.  After its own Agility the AI is twice as fast and did
  --     not know it, so it kept playing the slow game it had just fixed.
  --   * paralysis, which QUARTERS speed.  A paralysed Jolteon drops from 132
  --     to 33 -- slower than a Snorlax at 39 -- but the AI still saw 132 and
  --     believed it was outsped.  Since this AI can inflict paralysis
  --     itself, it was misreading a position it had created.
  --   * badge boosts on the player's side (SOULBADGE lifts speed x9/8).
  --
  -- The stage and paralysis maths mirror the engine exactly; badge boosts
  -- are read off the battler when present.
  local function effectiveSpeed(battler)
    local spd = (battler.curStats and battler.curStats.speed) or 0
    spd = spd * stageMult(battler.stages and battler.stages.speed)

    -- SOULBADGE (and any mod-added speed badge) -- the same x9/8 the engine
    -- applies.  Only the player carries badges in practice.
    local badges = battler.badges
    if badges then
      for _, row in ipairs(battler.badgeBoosts or {}) do
        if row.stat == "speed" and badges[row.badge] then
          spd = math.floor(spd * (row.num or 9) / (row.den or 8))
          break
        end
      end
    end

    -- paralysis quarters speed (Status.PAR statPenalty div = 4).  hazeStatReset
    -- suppresses it, matching the engine's Haze behaviour.
    if battler.mon and battler.mon.status == "PAR"
       and not battler.hazeStatReset then
      spd = math.floor(spd / 4)
    end

    return spd
  end

  -- Who acts first.  Speed decides it in Gen 1 (priority moves aside, which
  -- this model does not attempt); ties are a coin flip, so treat a tie as
  -- NOT having the initiative -- assuming the worst is what keeps the AI
  -- from walking into a race it only wins on a 50/50.
  local function movesFirst(a, b)
    return effectiveSpeed(a) > effectiveSpeed(b)
  end

  -- Do I win this race?  `myTurns` to kill them, `theirTurns` to kill me.
  -- Having the initiative is worth exactly one turn.
  local function winsRace(myTurns, theirTurns, iMoveFirst)
    if iMoveFirst then return myTurns <= theirTurns end
    return myTurns < theirTurns
  end

  -- ---------------------------------------------------------------- status moves
  --
  -- WHAT A ZERO-POWER MOVE IS WORTH.
  --
  -- Every earlier version scored these at a flat 1, so they were picked only
  -- when literally nothing else existed.  That threw away a huge amount of
  -- play: 41% of all shipped trainer Pokemon carry a status or stat move, and
  -- in Gen 1 several of them are close to win conditions.
  --
  -- Sleep is the extreme case.  Gen 1 sleep lasts 1-7 turns during which the
  -- victim CANNOT ACT AT ALL -- no free wake-up turn, no held-item cure.
  -- A human expert opens with Sleep Powder before considering an attack.
  --
  -- Scores are returned on the same scale as estimateDamage (HP per turn),
  -- so they compete directly with attacking moves rather than living in a
  -- separate ranking that needs its own tuning.
  local STATUS_OF = {
    SLEEP_EFFECT = "SLP",
    POISON_EFFECT = "PSN",
    PARALYZE_EFFECT = "PAR",
  }

  -- Would this status actually land?  The engine's own status records carry
  -- canInflict (src/battle/Status.lua), which is the authority on immunities:
  -- Poison types cannot be poisoned, Ice cannot be frozen, and Electric moves
  -- cannot paralyse Ground types.  Reading it here means the AI never wastes
  -- a turn on a move the engine will refuse.
  local function hasType(battler, typeId)
    for _, t in ipairs(battler.curTypes or {}) do
      if t == typeId then return true end
    end
    return false
  end

  local function statusLands(battle, def, statusId, targetB)
    -- Prefer the merged registry: a mod may have changed what can be
    -- statused, and its canInflict is the authority.
    local statuses = battle.data and battle.data.statuses
    local record = statuses and statuses[statusId]
    if record and record.canInflict then
      local ok = record.canInflict(targetB, { moveType = def.type })
      if ok == false then return false end
      return true
    end

    -- data.statuses is only populated once a loader has run (verified: it is
    -- nil on a plain Data:load()), so the vanilla rules are restated here
    -- rather than silently skipping every immunity check in game.  These
    -- mirror src/battle/Status.lua exactly.
    if statusId == "PSN" and hasType(targetB, "POISON") then return false end
    if statusId == "BRN" and hasType(targetB, "FIRE") then return false end
    if statusId == "FRZ" and hasType(targetB, "ICE") then return false end
    if statusId == "PAR" and def.type == "ELECTRIC"
       and hasType(targetB, "GROUND") then
      return false
    end
    return true
  end

  -- The value of inflicting `statusId`, expressed as HP-per-turn so it can be
  -- compared against damage directly.
  local function statusValue(battle, statusId, user, target, theirTurns)
    local targetMaxHp = (target.mon and target.mon.stats and target.mon.stats.hp)
      or (target.mon and target.mon.hp) or 100

    if statusId == "SLP" then
      -- Sleep buys turns outright: the victim loses 1-7 (average ~4, but the
      -- AI should not bank on the tail) turns of action.  Value it as the
      -- damage we expect to land for free while they cannot answer.
      local freeTurns = 2.5
      local ourDamage = select(3, turnsToKO(battle, user, target))

      -- ...but only if we are alive to spend them.  Reported in play:
      -- Victreebel, losing 4 turns to 2 against a Charizard, chose Sleep
      -- Powder over its best attack -- because 2.5x free damage outscores
      -- one hit no matter how doomed the position is.
      --
      -- Sleep is an INVESTMENT.  It pays over the turns that follow, so it
      -- is worth nothing when there are no turns to follow.  Scale the
      -- payoff by the turns we can actually expect to survive.
      local theirTurns = turnsToKO(battle, target, user)
      local survivable = math.max(0, math.min(freeTurns, theirTurns - 1))
      return ourDamage * survivable
    end

    if statusId == "PAR" then
      -- Paralysis quarters speed (often flipping the initiative) and costs
      -- the victim ~25% of its turns.  Worth about a quarter of the damage
      -- race, plus a bonus when it steals the speed advantage.
      local ourDamage = select(3, turnsToKO(battle, user, target))
      local value = ourDamage * 0.9
      -- effective, not raw: stages and existing status already count
      local theirSpeed = effectiveSpeed(target)
      local ourSpeed = effectiveSpeed(user)
      if theirSpeed > ourSpeed and theirSpeed / 4 < ourSpeed then
        value = value + ourDamage -- we take the initiative
      end
      return value
    end

    if statusId == "PSN" then
      -- Poison is 1/16 max HP per turn.  Its value is entirely a function of
      -- how long the fight lasts, so it is worthless against something about
      -- to faint and strong in a long grind.
      local perTurn = targetMaxHp / 16
      local expected = math.min(theirTurns or 3, 8)
      return perTurn * expected
    end

    return 0
  end

  -- Score a zero-power move.  Returns nil when the move is not one this
  -- model understands, so the caller can fall back to its old behaviour.
  local function statusMoveScore(battle, def, user, target, theirTurns, myTurns)
    if not def or (def.power or 0) > 0 then return nil end

    local statusId = STATUS_OF[def.effect]
    if not statusId then return nil end

    -- Already statused?  Gen 1 allows only one major status, so a second
    -- application simply fails.  This is the one thing the old flat score
    -- got right and it must survive.
    if target.mon and target.mon.status then return -1 end

    if not statusLands(battle, def, statusId, target) then return -1 end

    local value = statusValue(battle, statusId, user, target, theirTurns)

    -- Accuracy matters more here than for an attack: a missed status move
    -- buys nothing at all, where a missed attack at least cost them nothing.
    value = value * ((def.accuracy or 100) / 100)

    -- Do not spend a turn on setup we will not live to use.  If they kill us
    -- next turn, the status never pays off.
    if (theirTurns or 99) <= 1 then return -1 end

    -- Nor when we are about to win anyway: killing now beats any status.
    if (myTurns or 99) <= 1 then return -1 end

    return value
  end

  -- ---------------------------------------------------------------- setup moves
  --
  -- WHEN TO SPEND A TURN GETTING STRONGER.
  --
  -- Setup is the move class that most separates an expert from a button
  -- masher: used at the right moment it wins a fight outright, used at the
  -- wrong one it is a free turn handed to the opponent.  The rule an expert
  -- follows is simple -- set up only when you can AFFORD the turn.
  --
  -- Gen 1 specifics that matter here:
  --   * There is ONE `special` stat, so AMNESIA raises special attack AND
  --     special defence together.  It is famously the strongest setup move
  --     in the generation and is scored accordingly.
  --   * Stat stages are the x1.5 / x2.0 ladder (stageMult above), so +2 is a
  --     doubling -- worth roughly a whole extra turn of damage.
  local SETUP = {
    ATTACK_UP1_EFFECT   = { stat = "attack",  stages = 1 },
    ATTACK_UP2_EFFECT   = { stat = "attack",  stages = 2 },
    DEFENSE_UP1_EFFECT  = { stat = "defense", stages = 1 },
    DEFENSE_UP2_EFFECT  = { stat = "defense", stages = 2 },
    SPECIAL_UP1_EFFECT  = { stat = "special", stages = 1 },
    SPECIAL_UP2_EFFECT  = { stat = "special", stages = 2 },
    SPEED_UP2_EFFECT    = { stat = "speed",   stages = 2 },
  }

  -- Which of our stats actually matters for the damage we deal?  Gen 1 splits
  -- physical from special by TYPE, so the answer depends on the moves we
  -- intend to use, not on the move being scored.
  local function offensiveStat(battle, user)
    local chart = battle.data and battle.data.type_chart
    local types = chart and chart.types
    local physical, special = 0, 0
    for _, mv in ipairs(user.curMoves or {}) do
      local def = moveDef(battle, mv.id)
      if def and (def.power or 0) > 0 then
        local rec = types and types[def.type]
        if rec and rec.category == "special" then special = special + def.power
        else physical = physical + def.power end
      end
    end
    if special > physical then return "special" end
    return "attack"
  end

  -- Score a setup move on the same HP-per-turn scale as everything else.
  -- Returns nil when the effect is not one this model understands.
  local function setupMoveScore(battle, def, user, target, theirTurns, myTurns)
    if not def or (def.power or 0) > 0 then return nil end
    local rec = SETUP[def.effect]
    if not rec then return nil end

    -- Already maxed (or close): another stage buys almost nothing.
    local current = (user.stages and user.stages[rec.stat]) or 0
    if current >= 4 then return -1 end

    -- THE AFFORDABILITY RULE.  A setup turn is only free if we survive it
    -- with room to use what it bought.  Needing at least three turns of life
    -- is the difference between "snowball" and "died holding a buff".
    if (theirTurns or 99) <= 2 then return -1 end

    -- Killing now beats getting stronger.
    if (myTurns or 99) <= 1 then return -1 end

    local ourDamage = select(3, turnsToKO(battle, user, target))

    if rec.stat == "attack" or rec.stat == "special" then
      -- Offensive setup only pays if it boosts the stat our moves actually
      -- use.  Swords Dance on a special attacker is a wasted turn, and an AI
      -- that does it looks broken.
      if rec.stat ~= offensiveStat(battle, user) then return -1 end

      -- Value: the extra damage across the turns we expect to survive.
      local before = stageMult(current)
      local after = stageMult(math.min(6, current + rec.stages))
      local gain = (after / before) - 1
      local turnsToUse = math.max(0, math.min(theirTurns or 3, 5) - 1)
      local value = ourDamage * gain * turnsToUse

      -- AMNESIA raises the single Gen 1 `special` stat, so it buys defence
      -- as well as offence.  That is why it is the generation's best setup
      -- move, and the model should know it.
      if rec.stat == "special" then value = value * 1.5 end
      return value
    end

    if rec.stat == "defense" then
      -- Defensive setup buys turns rather than damage: value it as the extra
      -- damage we get to deal because we lived longer.
      local incoming = select(3, turnsToKO(battle, target, user))
      if incoming <= 0 then return -1 end -- already untouchable
      local before = stageMult(current)
      local after = stageMult(math.min(6, current + rec.stages))
      local reduced = incoming * (before / after)
      local extraTurns = ((user.mon and user.mon.hp or 0) / math.max(1, reduced))
        - (theirTurns or 1)
      return ourDamage * math.max(0, extraTurns) * 0.5
    end

    if rec.stat == "speed" then
      -- Speed is worth a lot when it FLIPS the initiative and nothing
      -- otherwise: an already-faster mon gains nothing from Agility.
      local ourSpeed = effectiveSpeed(user)
      local theirSpeed = effectiveSpeed(target)
      if ourSpeed > theirSpeed then return -1 end
      -- effectiveSpeed already folded in our CURRENT stage, so project from
      -- the raw stat to avoid applying the multiplier twice
      local rawSpeed = (user.curStats and user.curStats.speed) or 0
      local after = rawSpeed * stageMult(math.min(6, current + rec.stages))
      if after <= theirSpeed then return -1 end -- still too slow to matter
      return ourDamage -- one full turn of tempo
    end

    return nil
  end

  -- ---------------------------------------------------------------- healing
  --
  -- WHEN TO HEAL INSTEAD OF ATTACKING.
  --
  -- Chansey with Softboiled is meant to be a wall; without this the AI
  -- suicides into attacks and the whole archetype is wasted.
  --
  -- The rule an expert uses: heal when the healing OUTPACES the incoming
  -- damage, and when you are hurt enough for the heal not to be wasted.
  -- Healing 50% while they hit for 60% is just dying slower with extra
  -- steps.
  --
  -- Gen 1 mechanics that matter (verified in src/battle/MoveEffects.lua):
  --   * RECOVER / SOFTBOILED restore HALF max HP
  --   * REST restores FULL HP but inflicts 2 turns of forced sleep, which is
  --     a completely different trade and is scored separately
  --   * both FAIL outright at full HP
  local function healMoveScore(battle, def, user, target, theirTurns)
    if not def or def.effect ~= "HEAL_EFFECT" then return nil end

    local mon = user.mon
    if not (mon and mon.stats and mon.stats.hp) then return nil end
    local maxHp, hp = mon.stats.hp, mon.hp or 0

    -- Both fail at full HP: the engine prints "But, it failed!" and the turn
    -- is gone.  Never spend a turn on that.
    if hp >= maxHp then return -1 end

    local incoming = select(3, turnsToKO(battle, target, user))
    local isRest = def.id == "REST"
    local restored = isRest and (maxHp - hp) or math.min(maxHp - hp,
      math.floor(maxHp / 2))

    -- Not hurt enough to be worth the turn: healing 20 HP off a 200 HP bar
    -- wastes the move and its PP.
    --
    -- This single gate also subsumes the "does the heal outpace their
    -- damage" question, which an earlier version checked separately.  That
    -- check was unreachable and is deliberately NOT restored: below 55% HP a
    -- 50% heal restores at least ~45% of the bar, so anything out-damaging
    -- it is killing us in two turns or fewer -- which the survival gate
    -- below already rejects.  Proved by algebra and confirmed by mutation
    -- (deleting the outpacing line changed no test outcome).
    if hp > maxHp * 0.55 then return -1 end

    -- Do not heal into death: if they kill us before the heal pays for
    -- itself, the turn is better spent attacking.
    if incoming > 0 and (hp / incoming) < 2 then return -1 end

    -- REST is a bigger commitment: full HP, but two turns asleep during
    -- which we cannot act at all.  Only worth it when we would otherwise
    -- survive those turns comfortably -- otherwise it is a slow suicide.
    if isRest then
      local survivable = incoming <= 0
        or (maxHp / math.max(1, incoming)) >= 4
      if not survivable then return -1 end
    end

    -- Value: the extra turns of life the heal buys, expressed as the damage
    -- we get to deal because we are still alive to deal it.
    local ourDamage = select(3, turnsToKO(battle, user, target))
    local extraTurns = incoming > 0 and (restored / incoming) or 3
    return ourDamage * math.min(extraTurns, 4)
  end

  -- ---------------------------------------------------------------- gen 1 exploits
  --
  -- MOVES THE DAMAGE FORMULA GETS WRONG.
  --
  -- estimateDamage computes the standard Gen 1 damage equation, which is
  -- correct for most moves and badly wrong for a handful that Gen 1 experts
  -- build whole strategies around.  Scoring those by base power alone makes
  -- the AI look ignorant of its own moveset:
  --
  --   SEISMIC_TOSS   base power 1   -> actually deals LEVEL damage
  --   NIGHT_SHADE    base power 0   -> actually deals LEVEL damage
  --   DRAGON_RAGE    base power 1   -> actually deals a flat 40
  --   SONICBOOM      base power 1   -> actually deals a flat 20
  --   WRAP/FIRE_SPIN base power 15  -> LOCKS the victim for 2-5 turns
  --   HYPER_BEAM     base power 150 -> free if it KOs, else a lost turn
  --
  -- Every value below is read from the engine rather than restated where
  -- possible, so a mod that retunes these stays consistent with the AI.

  -- Flat/level-based damage (src/battle/MoveEffects.lua FIXED_DAMAGE).
  -- Returns nil when the move is not one of them.
  local function fixedDamage(battle, def, user)
    local spec = def.fixedDamage
    if spec == nil then
      local ok, ME = pcall(require, "src.battle.MoveEffects")
      spec = ok and ME.FIXED_DAMAGE and ME.FIXED_DAMAGE[def.id] or nil
    end
    if spec == nil then return nil end
    local level = (user.mon and user.mon.level) or 1
    if spec == "level" then return level end
    if spec == "half_level_rand" then
      -- PSYWAVE rolls 1..(level*3/2 - 1); use the mean rather than gambling
      return math.max(1, math.floor(level * 3 / 2) - 1) / 2
    end
    if type(spec) == "number" then return spec end
    return nil
  end

  -- SUPER_FANG halves current HP -- and in Gen 1 it does so even to Ghosts,
  -- because SetDamageEffects skips the type check entirely.
  local function superFangDamage(def, target)
    if def.effect ~= "SUPER_FANG_EFFECT" then return nil end
    return math.max(1, math.floor((target.mon and target.mon.hp or 2) / 2))
  end

  -- The real expected damage of a move, overriding the standard formula for
  -- the effects it cannot express.  Returns nil to mean "the formula is
  -- fine, use it".
  local function exploitDamage(battle, def, user, target)
    if not def then return nil end

    local fixed = fixedDamage(battle, def, user)
    if fixed then
      -- Fixed damage ignores type effectiveness AND immunity (#616), so a
      -- Normal-type Night Shade hits a Ghost for full.  It is capped by the
      -- target's remaining HP for scoring purposes: overkill is not value.
      local hp = (target.mon and target.mon.hp) or fixed
      return math.min(fixed, hp) * ((def.accuracy or 100) / 100)
    end

    local fang = superFangDamage(def, target)
    if fang then return fang * ((def.accuracy or 100) / 100) end

    return nil
  end

  -- OHKO moves (Horn Drill, Fissure, Guillotine).  In Gen 1 they FAIL
  -- outright against a faster target (MoveEffects OHKO_EFFECT gate), so the
  -- AI must never throw one when outsped -- and they are worth a great deal
  -- when it is faster, because a hit ends the fight regardless of HP.
  local function ohkoScore(battle, def, user, target)
    if not def or def.effect ~= "OHKO_EFFECT" then return nil end
    -- the engine compares EFFECTIVE speed, so this must too
    if effectiveSpeed(user) < effectiveSpeed(target) then return -1 end
    -- immune types cannot be hit at all
    if effectiveness(battle, def.type, target) <= 0 then return -1 end
    local hp = (target.mon and target.mon.hp) or 100
    return hp * ((def.accuracy or 30) / 100)
  end

  -- TRAPPING (Wrap, Bind, Fire Spin, Clamp).  Base power 15 makes these look
  -- worthless; in Gen 1 they lock the victim out of acting for 2-5 turns
  -- total, which is the single most abusable mechanic in the generation.
  local function trappingScore(battle, def, user, target)
    if not def or def.effect ~= "TRAPPING_EFFECT" then return nil end
    -- already trapping: continuation is automatic, so choosing it again is
    -- not a decision the AI needs to make
    if user.trappingTurns then return nil end

    local perHit = estimateDamage(battle, user, target, def)
    -- TrappingEffect rolls 1-4 continuation attacks (weights 3/8 3/8 1/8
    -- 1/8), so 2-5 hits total, mean ~2.8.
    local hits = 2.8
    -- The lock is worth more than the damage: the victim loses those turns
    -- entirely.  Value the stolen turns at what our best move would have
    -- done unopposed.
    local ourBest = select(3, turnsToKO(battle, user, target))
    return (perHit * hits + ourBest * (hits - 1)) * ((def.accuracy or 100) / 100)
  end

  -- HYPER_BEAM.  Enormous power, but a wasted turn recharging afterwards --
  -- UNLESS the target faints, which skips the recharge entirely under
  -- gen1_faithful (ruleset.hyperBeamSkipRechargeOnKO).  An expert saves it
  -- for exactly the turn it kills.
  local function hyperBeamScore(battle, def, user, target)
    if not def or def.effect ~= "HYPER_BEAM_EFFECT" then return nil end
    local dmg = estimateDamage(battle, user, target, def)
    local hp = (target.mon and target.mon.hp) or math.huge
    local ruleset = battle.ruleset
    local skipsOnKO = not ruleset or ruleset.hyperBeamSkipRechargeOnKO ~= false

    if dmg >= hp and skipsOnKO then
      -- the dream: full damage and no downside
      return dmg * 1.5
    end
    -- otherwise we spend the NEXT turn doing nothing, so the move is worth
    -- roughly half its damage per turn spent
    return dmg * 0.5
  end

  -- MOVES WHOSE REAL VALUE IS NOT THEIR BASE POWER.
  --
  -- Found by auditing every effect the model did not name: ~25 shipped moves
  -- where scoring by the standard formula is materially wrong.  The worst is
  -- EXPLOSION -- 170 base power looks like the best move in the game, and the
  -- AI would happily suicide with a healthy mon to chip a full-health target.
  --
  -- Multipliers, not rewrites: the standard formula still computes the hit,
  -- and this adjusts what that hit is worth.
  local function costAdjustedScore(battle, def, user, target, dmg)
    if not def then return nil end
    local e = def.effect

    -- Multi-hit: base power is PER HIT.  Fury Attack at 15 power actually
    -- lands 2-5 times (mean 3.0 on the engine's 2,2,2,3,3,3,4,5 table).
    if e == "TWO_TO_FIVE_ATTACKS_EFFECT" then return dmg * 3.0 end
    if e == "ATTACK_TWICE_EFFECT" then return dmg * 2 end

    -- Charge moves spend a whole turn winding up, so their per-turn value is
    -- roughly halved -- and worse, the charge turn is a free hit for the
    -- opponent.  (DIG and FLY dodge during it, which is why they are less
    -- penalised than SOLARBEAM and SKULL_BASH.)
    if e == "CHARGE_EFFECT" then
      local dodges = def.id == "DIG" or def.id == "FLY"
      return dmg * (dodges and 0.65 or 0.5)
    end

    -- EXPLOSION / SELFDESTRUCT kill the user outright.  Only worth it when
    -- the trade is good: it must actually KO, and our mon must be worth less
    -- than theirs -- i.e. we are nearly dead anyway.
    if e == "EXPLODE_EFFECT" then
      local theirHp = (target.mon and target.mon.hp) or math.huge
      if dmg < theirHp then return dmg * 0.15 end -- does not even kill
      local ourHp = (user.mon and user.mon.hp) or 1
      local ourMax = (user.mon and user.mon.stats and user.mon.stats.hp) or ourHp
      -- trading a healthy mon for one kill is a bad deal; trading a nearly
      -- dead one is excellent
      local health = ourHp / math.max(1, ourMax)
      if health > 0.5 then return dmg * 0.3 end
      return dmg * 1.4
    end

    -- Recoil costs us a quarter of the damage dealt, which matters most when
    -- we are the one racing to survive.
    if e == "RECOIL_EFFECT" then
      local ourHp = (user.mon and user.mon.hp) or 1
      local recoil = dmg / 4
      if recoil >= ourHp then return dmg * 0.1 end -- recoil would kill us
      return dmg * 0.85
    end

    -- Jump Kick crashes for damage on a miss, so its accuracy hurts twice.
    if e == "JUMP_KICK_EFFECT" then return dmg * 0.9 end

    -- Draining moves heal half the damage dealt -- worth more when hurt.
    if e == "DRAIN_HP_EFFECT" then
      local ourHp = (user.mon and user.mon.hp) or 1
      local ourMax = (user.mon and user.mon.stats and user.mon.stats.hp) or ourHp
      local missing = ourMax - ourHp
      local healed = math.min(missing, dmg / 2)
      return dmg + healed
    end

    -- Thrash/Petal Dance lock us in for 2-3 turns and then confuse us.  The
    -- damage is real but the tail is a genuine cost.
    if e == "THRASH_PETAL_DANCE_EFFECT" then return dmg * 0.9 end

    -- Roar/Whirlwind/Teleport end the battle or force a switch and deal
    -- nothing.  In a trainer battle they are close to a wasted turn.
    if e == "SWITCH_AND_TELEPORT_EFFECT" then return -1 end

    return nil
  end

  -- One entry point for all of the above.  Returns nil when nothing special
  -- applies, so the caller keeps its normal scoring.
  local function gen1ExploitScore(battle, def, user, target)
    local ohko = ohkoScore(battle, def, user, target)
    if ohko then return ohko end
    local trap = trappingScore(battle, def, user, target)
    if trap then return trap end
    local beam = hyperBeamScore(battle, def, user, target)
    if beam then return beam end
    return exploitDamage(battle, def, user, target)
  end

  -- ---------------------------------------------------------------- battle plan
  --
  -- THE WHOLE FIGHT, not just this turn.
  --
  -- Everything above reasons about the mon in front of us: which move hits
  -- hardest, am I winning this race, should I retreat.  That is good
  -- tactical play and it is what the AI does with STRATEGY off.
  --
  -- A strategic player asks a different question: which of my six actually
  -- beats their six, and how do I get it in safely?  That reshapes the turn
  -- in two ways a per-turn model cannot reach:
  --
  --   * PROTECT the win condition -- do not send the one answer in early to
  --     eat chip damage it will need later
  --   * SPEND the mons that lose to everything -- when a Pokemon is lost
  --     regardless, an expert gets something lasting out of it rather than
  --     throwing a doomed attack
  --
  -- The plan is cached on the battle and rebuilt every few turns: often
  -- enough to track a changing fight, rarely enough that it is not a full
  -- matrix recompute per decision.
  local PLAN_TTL = 3

  -- How well does `mine` do against `theirs`?  Positive means we win that
  -- matchup.  Both are party entries, so this reuses benchBattler.
  local function matchupValue(battle, mine, theirs)
    local me = benchBattler(battle, mine)
    local them = benchBattler(battle, theirs)
    local myTurns = turnsToKO(battle, me, them)
    local theirTurns = turnsToKO(battle, them, me)
    -- a mon that cannot hurt them at all is not "slightly behind", it is out
    if myTurns >= 999 then return -10 end
    if theirTurns >= 999 then return 10 end
    return theirTurns - myTurns
  end

  -- Build the plan: score every one of our mons against every one of theirs.
  local function buildPlan(battle)
    local ours = battle.enemyParty
    local theirs = battle.game and battle.game.save and battle.game.save.party
    if type(ours) ~= "table" or type(theirs) ~= "table" then return nil end

    local plan = { scores = {}, best = nil, worst = nil, turn = battle.turnCount or 0 }

    for i, mine in ipairs(ours) do
      if (mine.hp or 0) > 0 then
        local total, beaten, lostTo = 0, 0, 0
        for _, opp in ipairs(theirs) do
          if (opp.hp or 0) > 0 then
            local v = matchupValue(battle, mine, opp)
            total = total + v
            if v > 0 then beaten = beaten + 1
            elseif v < 0 then lostTo = lostTo + 1 end
          end
        end
        plan.scores[i] = { total = total, beaten = beaten, lostTo = lostTo }

        -- The WIN CONDITION: the mon that beats the most of their team.
        -- Ties break on total margin, so "beats three comfortably" outranks
        -- "beats three barely".
        local bestEntry = plan.best and plan.scores[plan.best]
        if not bestEntry
           or beaten > bestEntry.beaten
           or (beaten == bestEntry.beaten and total > bestEntry.total) then
          plan.best = i
        end

        -- The LIABILITY: the mon that loses to the most of their team.  This
        -- is the one worth spending rather than protecting.
        local worstEntry = plan.worst and plan.scores[plan.worst]
        if not worstEntry
           or lostTo > worstEntry.lostTo
           or (lostTo == worstEntry.lostTo and total < worstEntry.total) then
          plan.worst = i
        end
      end
    end

    return plan
  end

  -- The cached plan, rebuilt when stale.
  local function planFor(battle)
    local turn = battle.turnCount or 0
    local plan = battle.smartAiPlan
    if plan and (turn - plan.turn) < PLAN_TTL then return plan end
    plan = buildPlan(battle)
    battle.smartAiPlan = plan
    return plan
  end

  -- Is the mon currently out one we should not be risking?  True when it is
  -- the win condition AND it is not needed for the mon in front of us --
  -- i.e. something else on the bench can handle this, so the answer should
  -- be kept in reserve.
  local function shouldProtect(battle, plan)
    if not plan or not plan.best then return false end
    if plan.best ~= battle.enemyIndex then return false end

    -- Only worth protecting if the current fight does not need it.
    local active, target = battle.enemy, battle.player
    local myTurns = turnsToKO(battle, active, target)
    local theirTurns = turnsToKO(battle, target, active)
    if not winsRace(myTurns, theirTurns, movesFirst(active, target)) then
      return false -- we are losing here; leaving is about survival, not plan
    end

    -- and only if someone else can do this job
    for i, mon in ipairs(battle.enemyParty) do
      if i ~= battle.enemyIndex and (mon.hp or 0) > 0 then
        local cand = benchBattler(battle, mon)
        local candTurns = turnsToKO(battle, cand, target)
        local candTaken = turnsToKO(battle, target, cand)
        if winsRace(candTurns, candTaken, movesFirst(cand, target)) then
          return true
        end
      end
    end
    return false
  end

  -- Is the mon currently out already lost?  A mon that dies next turn and
  -- cannot win its race is spent -- an expert gets something lasting out of
  -- it rather than throwing an attack that changes nothing.
  local function isSpent(battle)
    local active, target = battle.enemy, battle.player
    if not (active and target and active.mon) then return false end
    local myTurns = turnsToKO(battle, active, target)
    local theirTurns = turnsToKO(battle, target, active)
    -- dying next turn, and not about to win first
    return theirTurns <= 1 and myTurns > 1
  end

  -- ---------------------------------------------------------------- switching
  --
  -- Switching costs a turn AND concedes a free hit, so it must buy a real
  -- improvement in the RACE -- how many turns I need to kill them versus how
  -- many until they kill me.
  --
  -- NOT USED: the Essentials AI's graded band scoring (pbSwitchCounterScore,
  -- which scores a position in HP-fraction bands: +8 untouchable, +6 under
  -- 20%, -7 gets OHKO'd, and so on).  It was tried here and cost 18 points
  -- of team win rate (91% -> 73%).  Two reasons it does not transfer:
  --
  --   * Those bands score each HIT as a fraction of HP, which is blind to
  --     the race.  A mon dealing 11 into 120 while taking 29 scores as
  --     "mild chip both ways" when it is actually losing 11 turns to 5.
  --   * With mirrored teams the bands find phantom differences from HP
  --     totals after faints, so the AI switched itself to death -- two
  --     switches turned a 20/20 win into 12/20.
  --
  -- The turns-to-kill model already answers the question those bands are
  -- approximating, and answers it exactly.  Keeping it.
  --
  -- Foresight-gated: `blind` never switches, which keeps it identical to its
  -- pinned baseline.
  local function considerSwitch(battle, foresight)
    local party = battle.enemyParty
    if type(party) ~= "table" or #party < 2 then return nil end
    local active, target = battle.enemy, battle.player
    if not (active and target and active.mon and target.mon) then return nil end

    -- ANTI-LOOP.  Without this the AI can ping-pong between two mons
    -- forever: switching changes the HP on both sides, which flips which
    -- candidate scores best, which switches back.  Observed in the
    -- "resisted STAB everywhere" scenario -- twelve turns of switching and
    -- not one attack, while the player stood untouched.
    --
    -- Two rules, both of which an expert follows without thinking:
    --   * never switch twice in a row -- commit to the mon just sent in
    --   * never switch back to a mon that was just withdrawn
    --
    -- State rides on the battle object (not the mod) so it dies with the
    -- battle and never leaks into the next one.
    local memory = battle.smartAiSwitch
    if not memory then
      memory = { lastTurn = nil, lastFrom = nil }
      battle.smartAiSwitch = memory
    end
    local turn = battle.turnCount or 0
    local justSwitched = memory.lastTurn and turn <= memory.lastTurn + 1

    -- "Commit to the mon that just came in" is the right default, but it
    -- must not become a suicide pact.  Reported in play: Victreebel switched
    -- in against Charizard, survived one Fire Blast, and was then barred
    -- from leaving a matchup it loses 4 turns to 2 -- so it stood there and
    -- threw Sleep Powder.
    --
    -- The guard exists to stop ping-ponging between two comparable mons, not
    -- to trap a mon in a hopeless one.  Yield when the position is bad
    -- enough that one more turn is likely to be its last.
    if justSwitched then
      local myT = turnsToKO(battle, active, target)
      local theirT = turnsToKO(battle, target, active)
      local hopeless = theirT <= 2 and myT > theirT
      if not hopeless then
        return nil -- just switched; play the mon that came in
      end
    end

    local mem = observe(battle)

    local myTurns = turnsToKO(battle, active, target)
    local theirTurns = turnsToKO(battle, target, active)
    local iFirst = movesFirst(active, target)

    -- Winning the current race?  Stay.  A switch here throws away a won
    -- position, which is the mistake that makes an AI look erratic.
    if winsRace(myTurns, theirTurns, iFirst) then return nil end

    -- COUNTERPLAY 1: the player is a heavy switcher.
    --
    -- Against someone who rotates constantly, our own switch is far worse
    -- value: they will just answer it with another rotation, and we handed
    -- over a free turn to find out.  Staying in and forcing damage is the
    -- better line -- the AI equivalent of "stop dancing and hit something".
    --
    -- Only applies while we can still take a hit; at death's door the switch
    -- is about survival, not tempo.
    if playerSwitchesOften(mem) and theirTurns > 2 then return nil end

    -- We are LOSING this race.  Switch as soon as that is clear rather than
    -- waiting to be nearly dead: every turn spent in a lost matchup is a
    -- turn the replacement does not get, and the mon still takes the hit
    -- whenever it goes.
    local bestIndex, bestScore
    for i, mon in ipairs(party) do
      if i ~= battle.enemyIndex and (mon.hp or 0) > 0 then
        local cand = benchBattler(battle, mon)
        local candTurns = turnsToKO(battle, cand, target)
        -- the free hit conceded on the way in
        local incoming = select(3, turnsToKO(battle, target, cand))
        local hpAfter = (mon.hp or 0) - incoming
        if hpAfter > 0 then
          -- re-ask the race question from the candidate's position, with the
          -- free hit already taken
          local candTaken = math.max(1, math.ceil(hpAfter / math.max(1, incoming)))
          local candFirst = movesFirst(cand, target)
          local wins = winsRace(candTurns, candTaken, candFirst)

          local score
          if wins then
            score = 10000 - candTurns
          else
            -- Nothing on the bench wins outright, so this is damage control.
            -- The bar scales with how long we have: with 5 turns of life left
            -- a marginal swap wastes one of them, but with 2 turns left
            -- almost anything beats dying in place.
            local gain = (myTurns - candTurns) + (candTaken - theirTurns)
            local bar = math.max(2, theirTurns)
            if gain >= bar then score = gain end
          end

          -- COUNTERPLAY 2: send back what they ran from.
          --
          -- A mon the player has switched away from is one they have already
          -- told us they cannot handle -- that retreat is the most reliable
          -- read available, because it is a decision they made rather than a
          -- stat we inferred.  Worth a real bonus, but not enough to
          -- override a candidate that wins the race outright.
          if score then
            -- same key the observer used (species, or the name for test
            -- battlers that carry no species)
            local key = mon.species or mon.name
            local fled = key and mem.switchedAwayFrom[key]
            if fled and fled > 0 then
              score = score + 3 * fled
            end
          end

          if score and (not bestScore or score > bestScore) then
            bestScore, bestIndex = score, i
          end
        end
      end
    end

    -- never bounce straight back to the mon we just withdrew
    if bestIndex and memory.lastFrom == bestIndex then return nil end

    if not bestIndex then return nil end
    memory.lastTurn = turn
    memory.lastFrom = battle.enemyIndex
    return { special = "aiSwitch", index = bestIndex }
  end

  -- ---------------------------------------------------------------- the brain

  local function chooseAction(battle)
    -- Always at full strength: there is no half-measure difficulty any
    -- more, so the AI always takes a guaranteed KO when it has one.
    local foresight = mod.options:get("omniscient") and "omniscient" or "blind"

    local user, target = battle.enemy, battle.player
    if not (user and target and user.curMoves) then return nil end

    -- Proactive switching is FORESIGHT-GATED, not a free upgrade to every
    -- level.  Two reasons.  Practically: it keeps `blind` byte-identical to
    -- the pinned baseline, so turning foresight off is a real revert rather
    -- than a different AI that happens to score similarly.  Conceptually:
    -- deciding to retreat is a judgement about a position you have not been
    -- shown yet, which is exactly the kind of knowledge this axis governs.
    -- STRATEGY: reshape the turn around the whole fight, not just this
    -- exchange.  Entirely gated -- with the flag off nothing below runs and
    -- the tactical AI behaves exactly as it did before the plan existed.
    local strategic = mod.options:get("strategy") == true
    local plan = strategic and planFor(battle) or nil

    if foresight ~= "blind" then
      -- PROTECT THE WIN CONDITION.  If the mon out is the one that beats
      -- most of their team, and something else on the bench can handle what
      -- is in front of us, pull it back rather than spending its HP here.
      if plan and shouldProtect(battle, plan) then
        local bestIndex, bestTurns
        for i, mon in ipairs(battle.enemyParty) do
          if i ~= battle.enemyIndex and (mon.hp or 0) > 0 then
            local cand = benchBattler(battle, mon)
            local candTurns = turnsToKO(battle, cand, target)
            local candTaken = turnsToKO(battle, target, cand)
            if winsRace(candTurns, candTaken, movesFirst(cand, target))
               and (not bestTurns or candTurns < bestTurns) then
              bestTurns, bestIndex = candTurns, i
            end
          end
        end
        if bestIndex then
          return { special = "aiSwitch", index = bestIndex }
        end
      end

      local switchAction = considerSwitch(battle, foresight)
      if switchAction then return switchAction end
    end

    local unlimited = battle.ruleset and battle.ruleset.enemyUnlimitedPP
    local usable = {}
    for i, mv in ipairs(user.curMoves) do
      if battle.enemy.disabledSlot ~= i and (unlimited or (mv.pp or 0) > 0) then
        usable[#usable + 1] = mv
      end
    end
    if #usable == 0 then return nil end -- let vanilla produce Struggle

    -- Rank by predicted damage, then let the RACE decide the close calls.
    --
    -- Raw damage alone is what made earlier versions play badly: it answers
    -- "which move hits hardest" but never "am I winning, and does this move
    -- change that".  The race numbers are computed once here and used to
    -- shade the ranking below.
    local myTurns = turnsToKO(battle, user, target)
    local theirTurns = turnsToKO(battle, target, user)
    local losingRace = not winsRace(myTurns, theirTurns, movesFirst(user, target))
    -- this mon is lost: it dies next turn and will not win first
    local spent = strategic and isSpent(battle) or false

    -- COUNTERPLAY 3: punish the predictable switch.
    --
    -- When the player is about to rotate out -- they switch often, and the
    -- mon in front of us is losing its matchup -- the move that matters is
    -- the one that hurts whatever comes IN, not the one that hurts what is
    -- leaving.  Chip damage into a mon that is walking away is wasted.
    --
    -- This is the clearest case where memory changes a decision: without the
    -- switch history there is no way to tell "they are about to rotate" from
    -- "they are standing their ground".
    local mem = observe(battle)
    local expectSwitch = false
    if foresight ~= "blind" and playerSwitchesOften(mem) then
      -- they are losing this matchup and have somewhere to go
      local theyLose = winsRace(myTurns, theirTurns, movesFirst(user, target))
      expectSwitch = theyLose and benchOf(battle) ~= nil
    end

    local best, bestScore = nil, -1
    for _, mv in ipairs(usable) do
      local def = moveDef(battle, mv.id)
      -- Gen 1 exploits first: a handful of moves the standard damage
      -- formula scores badly wrong (fixed damage, OHKO, trapping locks,
      -- Hyper Beam's recharge).  nil means "the formula is fine".
      local exploit = gen1ExploitScore(battle, def, user, target)
      local dmg = exploit or estimateDamage(battle, user, target, def)
      -- ...then adjust for what the move COSTS us (recoil, a charge turn,
      -- fainting outright) or gives back (drain, extra hits).  Applied after
      -- the damage is known, since most of these are multipliers on it.
      if not exploit then
        dmg = costAdjustedScore(battle, def, user, target, dmg) or dmg
      end
      local score = dmg

      -- A KO right now settles it: nothing the bench might do later is worth
      -- more than removing the mon in front of you this turn.  Checked
      -- BEFORE the foresight discount so team knowledge can never talk the
      -- AI out of a kill.
      local lethal = dmg >= (target.mon and target.mon.hp or math.huge)

      -- Does this move shorten MY clock to beat theirs?  A move that turns a
      -- losing race into a won one is worth far more than its damage says --
      -- this is the "can I still win this" question a player asks when
      -- behind, and it is what makes the AI reach for its one real answer
      -- instead of chipping away with a safe move.
      if not lethal and dmg > 0 then
        local turnsWith = math.max(1,
          math.ceil((target.mon and target.mon.hp or 0) / dmg))
        if losingRace
           and winsRace(turnsWith, theirTurns, movesFirst(user, target)) then
          score = score + 5000
        end
      end

      -- When a switch is coming, score the move against WHO ARRIVES rather
      -- than who is leaving.  The healthiest benched mon is the usual
      -- switch-in, so judge against that.
      --
      -- Skipped when the move is lethal: killing what is in front of us
      -- beats predicting anything, and a KO cancels the switch outright.
      if expectSwitch and not lethal then
        local bench = benchOf(battle)
        local incomingMon
        for _, mon in ipairs(bench or {}) do
          if not incomingMon or (mon.hp or 0) > (incomingMon.hp or 0) then
            incomingMon = mon
          end
        end
        if incomingMon then
          local vsIncoming = estimateDamage(battle, user,
            { curTypes = typesOf(battle, incomingMon) or {},
              curStats = (incomingMon.stats or {}), stages = {},
              mon = incomingMon }, def)
          -- weight the two targets: the switch is likely, not certain
          score = dmg * 0.35 + vsIncoming * 0.65
        end
      end

      if not lethal then
        score = score * switchInDiscount(battle, def, foresight)
      end

      -- brutal: prefer a guaranteed KO even over a bigger average hit
      if lethal then
        score = score + 10000
      end
      -- Zero-power moves: score by what the status BUYS, on the same
      -- HP-per-turn scale as damage, so the two compete directly.
      --
      -- NIGHT_SHADE is why this is guarded on `not exploit`: it has base
      -- power 0 but deals LEVEL damage, so without the guard the zero-power
      -- branch overwrote its real value with the flat fallback of 1 and the
      -- AI never used it.  Any move the exploit model already priced keeps
      -- that price.
      if def and (def.power or 0) == 0 and not exploit then
        local statusScore =
          statusMoveScore(battle, def, user, target, theirTurns, myTurns)
          or setupMoveScore(battle, def, user, target, theirTurns, myTurns)
          or healMoveScore(battle, def, user, target, theirTurns)
        if statusScore then
          score = statusScore
        else
          -- an effect this model does not understand (stat drops, screens,
          -- Substitute...): keep the old conservative flat value so it is
          -- picked only when there is nothing better
          score = target.mon and target.mon.status and -1 or 1
        end
      end

      -- SACRIFICE.  Applied LAST, because the zero-power branch above
      -- rewrites `score` outright -- an earlier placement was silently
      -- discarded, and the AI kept throwing a doomed attack.
      --
      -- When this mon dies next turn regardless and cannot win its race, its
      -- damage is worth almost nothing: the fight moves on without it either
      -- way.  What DOES carry over is anything that outlives the mon -- a
      -- status the next Pokemon inherits the benefit of, an Explosion that
      -- takes the target with it, a stat drop on THEM.
      --
      -- An expert spends a lost mon.  A per-turn model throws the doomed
      -- attack instead, because damage is all it scores.
      if strategic and spent and def then
        local lasting = STATUS_OF[def.effect] ~= nil
          or def.effect == "EXPLODE_EFFECT"
          or (def.effect or ""):match("_DOWN%d_EFFECT$") ~= nil
        -- ...but only if it would actually LAND: a status the target is
        -- already carrying, or is immune to, buys nothing at all.
        if lasting and STATUS_OF[def.effect] then
          lasting = not (target.mon and target.mon.status)
            and statusLands(battle, def, STATUS_OF[def.effect], target)
        end
        if lasting then score = 500 + (def.accuracy or 100) end
      end

      if score > bestScore then best, bestScore = mv, score end
    end

    return best
  end

  -- Where to attach the brain: the `battle.enemy_action` HOOK, not a field
  -- on each trainer record.
  --
  -- The obvious approach -- patching every trainer with a `brain` field --
  -- has a load-order bug that took a real play session to surface.  A mod
  -- loaded AFTER this one (or any trainer registered later, including by the
  -- test bench) never gets patched, because the loop below only sees the
  -- trainers that exist at the moment it runs.  Those trainers then fall
  -- back to vanilla AI, which never switches -- exactly the "Starmie stays
  -- in when it's clearly wrong" report, and invisible to every test that
  -- built its own trainer.
  --
  -- BattleState:enemyAction wraps the whole decision in this hook
  -- (src/battle/BattleState.lua:2342), so it fires for EVERY trainer battle
  -- regardless of registration order.  `next` is the vanilla chain, which is
  -- what a nil return falls through to.
  mod.hooks:wrap("battle.enemy_action", function(next, battle)
    local action = chooseAction(battle)
    if action ~= nil then return action end
    return next(battle)
  end)
end

-- Multi-Pokemon, multi-turn battle arena.  Not a suite (the "_" prefix
-- keeps tier_runner from globbing it).
--
-- _arena.lua runs a single-mon damage race, which is enough to compare move
-- CHOICE but gives foresight nothing to prove: knowing what sits on the
-- bench is worthless when nothing ever switches in.  This file adds the
-- three things that make bench knowledge meaningful:
--
--   * full teams on both sides, with faints and replacements
--   * an AI that may spend its turn SWITCHING instead of attacking
--   * replacement rules taken from the engine, not invented here
--
-- Engine rules reproduced (verified against src/battle/BattleState.lua):
--
--   player faint  -> Party.firstHealthy: the FIRST living mon in party
--                    order (src/pokemon/Party.lua:15)
--   enemy faint   -> the first enemyParty slot with hp > 0
--                    (BattleState:enemyMonFainted, :3910-3917)
--   AI switch     -> TrainerAI.switchAction returns the first living
--                    non-active slot; the switching side loses its turn
--
-- Damage, accuracy and turn order all go through the engine's own modules,
-- exactly as _arena does.  What is still NOT modelled: status conditions,
-- multi-turn moves, held items and AI item use.  A team damage race with
-- switching is what move choice and foresight actually control, and
-- modelling the rest badly would be worse than leaving it out.

local Bootstrap = require("tests._bootstrap")
if not Bootstrap.require(...) then return end
love = love or require("tests.love_stub")

local Arena = require("tests._arena")
local Damage = require("src.battle.Damage")
local TurnOrder = require("src.battle.TurnOrder")
local TypeChart = require("src.battle.TypeChart")

local Team = {}

-- Build one team member.  Each carries its own moves and stats, so a team
-- can be a deliberate mix of roles (a wall, a counter, a sweeper) rather
-- than three copies of the same statline.
function Team.member(spec)
  local hp = spec.hp or 100
  return {
    name = spec.name or spec.species or "MON",
    types = spec.types,
    moves = spec.moves,
    maxHp = hp,
    hp = hp,
    attack = spec.attack or 50,
    defense = spec.defense or 50,
    speed = spec.speed or 50,
    special = spec.special or 50,
    level = spec.level or 20,
    species = spec.species,
  }
end

-- A battler view over a team member.  The mon table is SHARED with the
-- party entry, so HP written during the fight persists across switches --
-- which is what makes a team battle a team battle rather than a series of
-- fresh duels.
local function battlerFor(member, isPlayer)
  member.monRef = member.monRef or {
    species = member.species,
    level = member.level,
    hp = member.hp,
    stats = { hp = member.maxHp, speed = member.speed },
    status = nil,
    moves = member.moves,
  }
  member.monRef.hp = member.hp
  return {
    name = member.name,
    curTypes = member.types,
    curMoves = member.moves,
    curStats = {
      hp = member.maxHp, attack = member.attack, defense = member.defense,
      speed = member.speed, special = member.special,
    },
    stages = {},
    isPlayer = isPlayer or false,
    mon = member.monRef,
    member = member,
  }
end

Team.battlerFor = battlerFor

-- Sync HP from the live battler back onto the party member, so the next
-- switch-in sees the damage this mon actually took.
local function syncBack(battler)
  if battler and battler.member then
    battler.member.hp = battler.mon.hp
  end
end

local function firstHealthy(team, exceptIndex)
  for i, m in ipairs(team) do
    if m.hp > 0 and i ~= exceptIndex then return m, i end
  end
  return nil
end

-- The battle object a chooser sees.  Shaped like BattleState so the mod's
-- brain reads the same fields it reads in a real game:
--   battle.enemy / battle.player       active battlers
--   battle.enemyParty / battle.enemyIndex
--   battle.game.save.party             the player's FULL team (foresight)
function Team.battle(opts)
  local playerTeam, enemyTeam = opts.playerTeam, opts.enemyTeam
  local playerActive, playerIndex = firstHealthy(playerTeam)
  local enemyActive, enemyIndex = firstHealthy(enemyTeam)

  local battle = {
    kind = "trainer",
    trainer = opts.trainer,
    data = opts.data,
    ruleset = opts.ruleset,
    rng = opts.rng or Arena.seededRng(1),
    enemyAIMods = opts.aiMods or { 1, 2, 3 },
    player = battlerFor(playerActive, true),
    enemy = battlerFor(enemyActive, false),
    enemyIndex = enemyIndex,
    playerIndex = playerIndex,
  }

  -- enemyParty holds the mon tables (what TrainerAI.switchAction scans)
  battle.enemyParty = {}
  for _, m in ipairs(enemyTeam) do
    battlerFor(m, false) -- ensure monRef exists
    battle.enemyParty[#battle.enemyParty + 1] = m.monRef
  end

  -- where BattleState keeps the player's party, and where a foresight-aware
  -- brain reads it
  local party = {}
  for _, m in ipairs(playerTeam) do
    battlerFor(m, true)
    party[#party + 1] = m.monRef
  end
  battle.game = { save = { party = party } }

  battle.playerTeam, battle.enemyTeam = playerTeam, enemyTeam
  return battle
end

-- Bring in a replacement after a faint (engine rule: first living slot).
local function replaceEnemy(battle)
  syncBack(battle.enemy)
  local member, index = firstHealthy(battle.enemyTeam)
  if not member then return false end
  battle.enemy = battlerFor(member, false)
  battle.enemyIndex = index
  return true
end

local function replacePlayer(battle)
  syncBack(battle.player)
  local member, index = firstHealthy(battle.playerTeam)
  if not member then return false end
  battle.player = battlerFor(member, true)
  battle.playerIndex = index
  return true
end

-- Switch the enemy to a chosen party index (an aiSwitch action).  Costs the
-- turn, exactly as it does in the engine.
local function switchEnemyTo(battle, index)
  local member = battle.enemyTeam[index]
  if not member or member.hp <= 0 or index == battle.enemyIndex then
    return false
  end
  syncBack(battle.enemy)
  battle.enemy = battlerFor(member, false)
  battle.enemyIndex = index
  return true
end

Team.switchEnemyTo = switchEnemyTo

-- Run a full team battle.
--
-- enemyChooser(battle) returns either a move entry, or a switch action
-- { special = "aiSwitch", index = n }.  playerChooser(battle) returns a
-- move entry; the player never switches voluntarily, so the AI's switching
-- is the only extra degree of freedom and the comparison stays clean.
--
-- Returns winner, turns, enemy mons left, player mons left.
function Team.run(battle, enemyChooser, playerChooser, maxTurns)
  local turns = 0
  maxTurns = maxTurns or 200

  local function alive(team)
    local n = 0
    for _, m in ipairs(team) do if m.hp > 0 then n = n + 1 end end
    return n
  end

  while turns < maxTurns do
    turns = turns + 1
    -- BattleState:resolveTurn increments this every turn and choosers read
    -- it (smart_ai's anti-switch-loop guard keys off it), so the arena has
    -- to advance it too or a turn-aware chooser sees a frozen clock.
    battle.turnCount = turns

    local eAction = enemyChooser(battle)
    local pMove = playerChooser(battle)
    if not pMove then break end

    -- an AI switch spends the turn; the player still attacks
    if type(eAction) == "table" and eAction.special == "aiSwitch" then
      switchEnemyTo(battle, eAction.index)
      Arena.strike(battle, battle.player, battle.enemy, pMove)
      syncBack(battle.enemy)
      if battle.enemy.mon.hp <= 0 then
        if not replaceEnemy(battle) then break end
      end
      if alive(battle.playerTeam) == 0 or alive(battle.enemyTeam) == 0 then
        break
      end
      -- recompute liveness after the exchange
      goto continue
    end

    do
      local eMove = eAction
      if not eMove then break end
      local eDef = battle.data.moves[eMove.id]
      local pDef = battle.data.moves[pMove.id]
      local playerFirst = TurnOrder.firstMover(battle.player, pDef,
                                               battle.enemy, eDef, battle.rng)

      local first  = playerFirst and "player" or "enemy"
      local second = playerFirst and "enemy" or "player"

      local function act(side)
        local attacker = side == "player" and battle.player or battle.enemy
        local defender = side == "player" and battle.enemy or battle.player
        local move = side == "player" and pMove or eMove
        if attacker.mon.hp <= 0 or defender.mon.hp <= 0 then return end
        -- sleep and paralysis can take the turn away entirely, which is the
        -- whole point of a status move and what makes it comparable to
        -- damage
        if not Arena.canAct(battle, attacker) then return end
        Arena.strike(battle, attacker, defender, move)
        syncBack(attacker)
        syncBack(defender)
      end

      act(first)
      act(second)

      -- end-of-turn residual (poison), applied to both sides
      Arena.residual(battle.enemy)
      Arena.residual(battle.player)
      syncBack(battle.enemy)
      syncBack(battle.player)
    end

    -- replacements, enemy first (matching the engine's faint ordering)
    if battle.enemy.mon.hp <= 0 then
      if not replaceEnemy(battle) then break end
    end
    if battle.player.mon.hp <= 0 then
      if not replacePlayer(battle) then break end
    end

    ::continue::
    if alive(battle.playerTeam) == 0 or alive(battle.enemyTeam) == 0 then
      break
    end
  end

  local eLeft, pLeft = alive(battle.enemyTeam), alive(battle.playerTeam)
  local winner = "draw"
  if pLeft == 0 and eLeft > 0 then winner = "enemy"
  elseif eLeft == 0 and pLeft > 0 then winner = "player" end
  return winner, turns, eLeft, pLeft
end

-- The player's fixed policy for team battles: highest expected damage
-- against whatever is in front of it.  Identical across every run, so the
-- AI's chooser is the only variable.
function Team.greedyPlayer(battle)
  local best, bestDmg = nil, -1
  for _, mv in ipairs(battle.player.curMoves) do
    if (mv.pp or 1) > 0 then
      local def = battle.data.moves[mv.id]
      if def then
        local d = Arena.expected(battle, battle.player, battle.enemy, def)
        if d > bestDmg then best, bestDmg = mv, d end
      end
    end
  end
  -- every move out of PP: fall back to the first, so the race still ends
  return best or battle.player.curMoves[1]
end

-- Fresh copies, so each run starts from full HP and PP.
function Team.fresh(specs)
  local out = {}
  for i, spec in ipairs(specs) do
    local moves = {}
    for j, m in ipairs(spec.moves) do moves[j] = { id = m.id, pp = m.pp } end
    local copy = {}
    for k, v in pairs(spec) do copy[k] = v end
    copy.moves = moves
    copy.monRef = nil
    out[i] = Team.member(copy)
  end
  return out
end

-- ---------------------------------------------------------------- comparison kit
--
-- Three comparison suites (teams / features / baseline) each carried their
-- own copy of the same loop: run every scenario N times per chooser, tally
-- wins and mons-remaining, print a table, then assert on the totals.
--
-- Team.compare() is that loop, once.  A suite supplies the scenario list and
-- a title; it gets back the totals to assert on.
--
--   local r = Team.compare{
--     title = "FEATURE SCENARIOS", scenarios = S.FEATURE_TEAMS,
--     build = buildBattle, choosers = { ... }, seeds = 40 }
--   T.check(r.totals.blind > r.totals.vanilla, "...")
function Team.compare(opts)
  local scenarios = opts.scenarios
  local seeds = opts.seeds or 40
  local build = opts.build
  local run = opts.run or Team.run
  local player = opts.player or Team.greedyPlayer
  local Arena_ = require("tests._arena")

  -- choosers is an ordered list of { label, fn, before } so the table
  -- columns stay in a fixed, readable order
  local cols = opts.choosers

  local function measure(scn, col)
    if col.before then col.before() end
    local wins, mons = 0, 0
    for seed = 1, seeds do
      local battle = build(scn, Arena_.seededRng(seed * 7919))
      local winner, _, eLeft = run(battle, col.fn, player)
      if winner == "enemy" then wins = wins + 1 end
      mons = mons + eLeft
    end
    return wins, mons / seeds
  end

  print(("\n  ======== %s ========"):format(opts.title or "COMPARISON"))
  print(("  %d seeds each; identical seeds and player policy"):format(seeds))
  print("")
  local head = "  scenario                    "
  for _, c in ipairs(cols) do head = head .. ("%-13s"):format(c.label) end
  print(head)
  print("  " .. string.rep("-", 28 + 13 * #cols))

  local totals, monTotals = {}, {}
  for _, c in ipairs(cols) do totals[c.label] = 0; monTotals[c.label] = 0 end

  local rows = {}
  for _, scn in ipairs(scenarios) do
    local line = ("  %-26s"):format(scn.name)
    local row = { name = scn.name }
    for _, c in ipairs(cols) do
      local w, m = measure(scn, c)
      totals[c.label] = totals[c.label] + w
      monTotals[c.label] = monTotals[c.label] + m
      row[c.label] = { wins = w, mons = m }
      line = line .. ("%3d%% %4.1f   "):format(math.floor(w / seeds * 100), m)
    end
    rows[#rows + 1] = row
    print(line)
  end

  local n = #scenarios
  local runs = n * seeds
  local tail = ("  %-26s"):format("OVERALL")
  for _, c in ipairs(cols) do
    tail = tail .. ("%3d%% %4.1f   ")
      :format(math.floor(totals[c.label] / runs * 100), monTotals[c.label] / n)
  end
  print("  " .. string.rep("-", 28 + 13 * #cols))
  print(tail)
  print("")

  return { totals = totals, mons = monTotals, rows = rows,
           runs = runs, scenarios = n, seeds = seeds }
end

return Team

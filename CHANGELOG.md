# Changelog

All notable changes to this mod are documented here, following
[keep a changelog](https://keepachangelog.com/en/1.1.0/).

## [1.4.0] - 2026-08-14

### Added

- **`AI STRATEGY` option** (default off). The tactical AI is untouched when it
  is off -- verified by a gate test that runs a spread of positions both ways
  and requires identical decisions.
- **Battle plan**: scores every one of the AI's Pokemon against every one of
  yours, identifies which of its team beats the most of yours (the win
  condition) and which loses to the most (the liability). Cached on the battle
  and rebuilt every 3 turns rather than per decision.
- **Protect the win condition**: the AI no longer spends its one answer on a
  fight something else on the bench can take. It still uses it when nothing
  else can do the job -- protection is not hoarding.
- **Sacrifice**: when a Pokemon dies next turn regardless and cannot win its
  race, its damage is worth nothing -- the fight moves on either way. The AI
  now spends it on something LASTING (a status, an Explosion, a stat drop)
  instead of throwing a doomed attack. Only when the move would actually land:
  a status the target already carries buys nothing.

Kept separate from `AI FORESIGHT` on purpose. Foresight is what the AI may
KNOW; strategy is what it does with it.

### Changed

- The mod is now its own repository. `main.lua` requires nothing from the
  engine, so the package is self-contained; the tests still drive the real
  `BattleState` and are wired up by `tests/_bootstrap.lua`, which finds a
  gen1recomp checkout by content rather than by folder name.
- `README.md` and `mod.card` rewritten -- both still documented the removed
  `AI SKILL` option, a three-value `AI FORESIGHT`, and the `trainer.brain`
  attachment that the `battle.enemy_action` hook replaced.

## [1.3.0] - 2026-08-12

### Fixed

Two independent bugs behind one report: "Victreebel stayed against Charizard,
Fire Blast could not kill it, then Victreebel chose Sleep Powder."

- **The anti-switch-loop guard had become a suicide pact.** It bars a second
  switch for one turn after switching -- right for stopping a ping-pong
  between comparable mons, wrong when the mon it trapped is about to die.
  It now yields when the position is hopeless (dying in <= 2 turns while
  losing the race).
- **Sleep was valued at 2.5x the best attack unconditionally**, so it beat
  every attack no matter how doomed the position. Sleep is an INVESTMENT: it
  pays over the turns that follow, and is worth nothing when there are none.
  The payoff now scales by the turns we can expect to survive.

Both needed a mid-battle state to reproduce, which is why no existing suite
caught them. Regression tests added to the engine tier, both mutation-tested.

## [1.2.0] - 2026-08-12

### Changed (testing)

- **13 suite files consolidated to 6**, with no assertion lost. Five
  move-choice suites (status / setup / healing / gen1 / movecost) had each
  grown their own 40-line preamble and six subtly different copies of the
  same `fight` helper; two comparison suites carried identical
  measure-and-report loops.
- Added `Engine.suite()` -- one kit with the mod load, a named-argument
  `fight`, `knows` and the option setter -- and `Team.compare()` for the
  scenario-table reports. Suites now start at their first real assertion.
- Speed awareness moved into the engine tier rather than merged with
  foresight/memory: it needs real Pokemon with real stats, and the fixture
  dataset has no JOLTEON. Merging them produced a suite that loaded fixtures
  and then asked for one.

### Added

- 8 robustness cases: out-of-PP Struggle, disabled slots, single-move and
  status-only movesets, extreme level mismatches both ways, dual-type 4x
  effectiveness, and true type immunity (Normal into Ghost).

147 checks across 6 suites.

## [1.1.0] - 2026-08-12

### Fixed (testing)

- **The arena did not model status, stat stages or healing**, so four of the
  AI's features were invisible in every vanilla comparison -- the win rates
  looked healthy while measuring none of them. Worse, a sleep move was a
  wasted turn in the arena, so correct play would have scored as a mistake.
  Sleep/paralysis/poison, stage changes, healing and poison residual now
  follow the engine's own rules.
- **The arena treated Explosion as a free 170-power move.** Vanilla "won"
  scenarios by suiciding and smart_ai was penalised for declining -- it
  showed 100% vs 0% in the mod's favour, backwards. Multi-hit counts, recoil
  and drain are modelled too.

### Added

- 10 FEATURE scenarios, each built so ONE capability decides it: sleep,
  paralysis-for-initiative, poison attrition, setup sweeping, wall healing,
  multi-hit, the Explosion trap, recoil suicide, drain sustain.
- 11 new arena moves covering status, setup, healing and the Gen 1 exploit
  shapes.
- Separation is now measured on win rate OR mons-remaining: win rate
  saturates on several fights where vanilla also wins but limps out a mon
  down, which is a real difference in play that a wins-only metric hides.

Feature comparison: vanilla 79% (1.5 mons), smart_ai 100% (1.9 mons).

## [1.0.0] - 2026-08-12

### Changed

- **One option instead of two.** `AI SKILL` (faithful/sharp/brutal) is gone:
  "faithful" only duplicated the mod manager's own enable toggle, and
  sharp-vs-brutal differed by a single lethal-move bonus nobody could see in
  play. The AI is now always at full strength, so the difference between
  vanilla and smart_ai is unambiguous.
- `AI FORESIGHT` is now a simple on/off toggle (default off).

### Added

An audit of every move effect the model did not name found ~25 shipped moves
where the standard damage formula is materially wrong:

- **Explosion / Selfdestruct** treated as a trade, not a nuke. 170 base power
  is the highest in the game and the user faints -- unguarded, the AI
  suicides a healthy mon for chip damage. Now: declined at full health even
  when lethal, taken when nearly dead and it secures a kill.
- **Multi-hit** moves priced per-hit x the engine's own distribution (2-5,
  mean 3.0), so a 15-power Fury Attack correctly beats a 35-power single hit.
- **Recoil** moves refused when the recoil itself would kill us.
- **Draining** moves valued higher when hurt, since they heal half the damage.
- **Charge** moves discounted for the turn spent winding up -- discounted,
  not banned: Solarbeam still wins when 120 power halved beats the
  alternative.
- **Roar / Whirlwind / Teleport** recognised as dealing nothing.

## [0.9.0] - 2026-08-12

### Added

Gen 1 specific move handling. The standard damage formula prices these badly
wrong, and scoring them by base power made the AI look ignorant of its own
moveset:

- **Fixed damage** (Seismic Toss, Night Shade, Dragon Rage, Sonicboom,
  Psywave) priced by real output, not base power. Values come from the
  engine's own `MoveEffects.FIXED_DAMAGE`. Gen 1 fixed damage also ignores
  type immunity (#616), so Night Shade hits Ghosts for full.
- **Super Fang** priced as half the target's current HP -- strong against a
  tank, declined against something nearly dead.
- **OHKO moves** (Horn Drill, Fissure, Guillotine): never used while
  outsped, because Gen 1 fails them outright against a faster target;
  strongly preferred when faster, since a hit ends the fight.
- **Trapping** (Wrap, Bind, Fire Spin, Clamp) valued as a 2-5 turn LOCK
  rather than a 15-power attack -- the most abusable mechanic in Gen 1.
- **Hyper Beam** timed for the KO: under `gen1_faithful` the recharge is
  skipped when the target faints, so it is taken when lethal and declined
  otherwise.

### Fixed

- Night Shade (base power 0) was being scored by the zero-power status
  branch, which overwrote its real value with the flat fallback of 1 -- so
  the AI never used it. The status branch now defers to the exploit model.

## [0.8.0] - 2026-08-12

### Fixed

- **The AI read RAW speed where the engine reads EFFECTIVE speed.** Three
  consequences, all verified against `src/battle/TurnOrder.lua`:
  - stat stages were ignored, so after its own Agility the AI was twice as
    fast and did not know it
  - **paralysis was ignored**, which quarters speed. A paralysed Jolteon
    drops 132 -> 33, slower than a Snorlax at 39 -- but the AI still saw 132
    and believed it was outsped. Since this AI inflicts paralysis itself, it
    was misreading a position it had created.
  - badge boosts on the player's side (SOULBADGE, x9/8) were ignored

  Initiative feeds the race model, the switch evaluation, and the value of
  both paralysis and Agility, so this poisoned every decision built on it.

## [0.7.0] - 2026-08-12

### Added

Three move classes the AI previously threw away. 41% of all shipped trainer
Pokemon carry at least one of these, and every earlier version scored them at
a flat 1 -- picked only when nothing else existed.

- **Status moves** (sleep / paralysis / poison), scored by what the status
  BUYS on the same HP-per-turn scale as damage. Gen 1 sleep is close to a win
  condition (1-7 turns of total incapacity), so it is valued as free turns.
  Type immunities are honoured via the engine's own `canInflict`, with the
  vanilla rules restated as a fallback because `data.statuses` is nil until a
  loader runs. Never re-applied to an already-statused target.
- **Setup moves** (Swords Dance, Amnesia, Agility, Barrier...), gated on
  affordability: only when we survive the turn AND live to spend what it
  bought. Offensive setup must match the attacker's actual damage type, so
  Swords Dance on a special attacker is refused. Amnesia is weighted higher
  because Gen 1 has one `special` stat, so it buys offence and defence.
- **Healing** (Recover / Softboiled / Rest). Never at full HP (the move
  fails), never above 55% (mostly wasted), never when we die before it pays
  off. Rest is judged separately: full HP but two turns asleep.

### Removed

- A "does the heal outpace their damage" rule that was provably unreachable
  given the 55% gate. Documented in place rather than left as dead code.

## [0.6.0] - 2026-08-12

### Fixed

- **The AI ignored the mod entirely for any trainer registered after it
  loaded.** The brain was attached by patching `trainer.brain` on every
  trainer that existed at load time, so trainers added later -- by a mod
  loaded after this one, or by the test bench -- silently fell back to
  vanilla AI and never switched. Now attached via the `battle.enemy_action`
  hook, which fires for every trainer battle regardless of load order.

### Added

- Real-engine test tier (`smart_ai_engine_test.lua`): builds an actual
  `BattleState` and calls `battle:enemyAction()`, so the seam the game
  actually uses is under test. Every other suite calls the brain directly
  with synthetic battlers, which is why none of them caught the above.
- All suites now reach the brain through the hook rather than a
  `trainer.brain` field, so they can no longer pass while the game is broken.

## [0.5.0] - 2026-08-11

### Added

- Battle memory: the AI records what the player has actually done this battle
  (switch frequency, which of its mons the player fled from, revealed moves).
  Lives on the battle object, so nothing carries between battles.
- Counterplay 1: against a switch-heavy player the AI stops switching and
  forces damage instead of trading free turns.
- Counterplay 2: prefers sending back a mon the player has retreated from.
- Counterplay 3: when a switch is likely, scores moves against the mon that
  will arrive rather than the one leaving.

### Not adopted

- Graded band scoring from the Essentials-style AI (cost 18 points of team
  win rate: 91% -> 73%; the bands are blind to the turn race).
- Turn-1 switch restraint (cost 27 points: 91% -> 64%; it exists because that
  AI must observe to learn, which is false under omniscient foresight).

## [0.4.0] - 2026-08-11

### Added

- Team scenario library expanded from 4 to **20**, in four capability groups
  (bench knowledge, switching, move quality, attrition), each with a control
  scenario for the capability it probes.
- Suite guards: no scenario may be unwinnable for both AIs, and at least a
  quarter must separate vanilla from the mod.
- Team-battle results over 20 scenarios: vanilla 71%, blind 91%, omniscient 96%.

## [0.3.0] - 2026-08-11

### Added

- Proactive switching, gated on `AI FORESIGHT`: the AI may retreat an
  outmatched mon for a better matchup. `blind` remains attack-only.
- Team battle arena (`tests/_teamarena.lua`): full multi-Pokemon fights with
  faints, replacements and switching, using the engine's own replacement rules.
- Four 3v3 / 3v2 team scenarios built from one identical statline, so only
  types and moves differ.
- Team-battle results: vanilla 71%, blind 74%, omniscient 99%.

## [0.2.0] - 2026-08-11

### Added

- `AI FORESIGHT` option (`blind` / `scouting` / `omniscient`) separating what
  the AI *knows* from how well it *reasons*. Defaults to `blind`, which reads
  only the active mon.
- Bench-aware move discounting under `omniscient`: a move the player's
  remaining team resists is worth less to lean on. Applied only as a tiebreak,
  and never over a lethal move.
- Scenario library (`tests/_scenarios.lua`) and battle arena
  (`tests/_arena.lua`) driving both AIs through 10 single positions and 8
  multi-turn races via the engine's own damage and turn-order code.
- Pinned baseline: vanilla 44%, smart_ai 100% over 480 simulated battles.

## [0.1.0] - 2026-08-11

### Added

- Damage-aware trainer AI via the `ai_classes` brain seam: moves are ranked by
  predicted damage using type effectiveness, STAB, stat stages, and accuracy.
- `AI SKILL` option with `faithful` (vanilla AI), `sharp` (default), and
  `brutal` (prefers a guaranteed KO).

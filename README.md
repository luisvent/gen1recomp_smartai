# Smart AI

Trainers pick moves by predicted damage and type matchup instead of vanilla's
blind scoring — so a Fire trainer facing a Grass mon actually reaches for the
Fire move, and a nearly-dead player gets finished off.

## Try it

```sh
python3 tools/modkit.py validate mods/smart_ai --base fixture
luajit mods/smart_ai/tests/smart_ai_test.lua
luajit mods/smart_ai/tests/smart_ai_vs_vanilla_test.lua   # head-to-head
luajit mods/smart_ai/tests/smart_ai_baseline_test.lua     # the scoreboard
luajit mods/smart_ai/tests/smart_ai_foresight_test.lua    # foresight axis
luajit mods/smart_ai/tests/smart_ai_teams_test.lua        # 3v3 team battles
POKEPORT_DEV=1 love .        # F10 → enable Smart AI → fight any trainer
```

## Measured against vanilla

`smart_ai_baseline_test.lua` runs both choosers through a scenario library —
10 single positions and 8 multi-turn battles, each replayed over 60 seeds —
using the engine's own `Damage.compute` and `TurnOrder.firstMover`:

```
  ---- multi-turn battles: win rate over 60 seeds each ----
    even race            vanilla 100%   brain 100%   +0
    enemy outsped        vanilla  43%   brain 100%   +34
    AI has the matchup   vanilla   0%   brain 100%   +60
    AI is walled         vanilla 100%   brain 100%   +0
    glass cannon AI      vanilla   0%   brain 100%   +60
    long grind           vanilla   0%   brain 100%   +60
    status move trap     vanilla  13%   brain 100%   +52
    accuracy gamble      vanilla 100%   brain 100%   +0

    OVERALL  vanilla 214/480 (44%)   brain 480/480 (100%)
```

Four things keep that honest:

- **Vanilla gets its real scoring layers.** `TrainerAI.chooseMove` only runs
  the three-layer model when `battle.enemyAIMods` is set; without it, vanilla
  returns `usable[rng(1,#usable)]` — literally random. Every scenario sets
  `aiMods = {1,2,3}`, so the baseline is genuine Gen 1 AI, not a coin flip.
- **Paired seeds.** Both choosers face the same rolls in the same order, so a
  difference is a difference in reasoning, not in luck.
- **"Optimal" is scored independently** of the mod's own estimator — otherwise
  the mod would score 100% by construction rather than by being right.
- **Separation is asserted.** The suite fails if fewer than a third of the
  battles actually distinguish the two AIs, so a scenario set that both win
  100% of cannot quietly pass while measuring nothing.

Where vanilla loses is **power and accuracy**: nothing in `trainer_ai.asm`
reads either, so between two same-type moves it takes whichever comes first —
a 45-power Flame over an 80-power Inferno.

## AI FORESIGHT: smart vs cheating

The engine hands a brain the whole battle object, and `battle.game.save.party`
is the player's live team — every benched mon, its HP, and its exact moveset
with current PP. That is information no human opponent could have, so reading
it is a separate, opt-in axis from how well the AI reasons.

| Setting | What the AI may read |
| --- | --- |
| `blind` (default) | Only the mon in front of it. |
| `scouting` | Bench species/types. *(Currently treated as omniscient — per-battle reveal tracking is not implemented.)* |
| `omniscient` | The whole party, movesets included. |

Under `omniscient` the AI discounts a move the player's remaining team
resists. It is a **tiebreak between comparable moves**, applied after a
lethality check, so team knowledge can never talk the AI out of a kill.

### Measured in team battles

`smart_ai_teams_test.lua` runs **20 team scenarios** — full 3v3 / 3v2 / 2v2
fights with faints, replacements, and an AI that may spend a turn switching —
over 40 paired seeds each. This is where foresight can actually pay: in a
single-mon race, knowing what sits on the bench is worth nothing because
nothing ever switches in.

```
                            vanilla        blind          omniscient
  scenario                  win  mons      win  mons      win  mons
  ----------------------------------------------------------------
  neutral leads, typed bench  95%  0.9      97%  1.0      97%  1.0
  bench counter waiting      100%  1.0     100%  1.0     100%  1.0
  two counters behind        100%  1.0     100%  1.0     100%  3.0
  bench is harmless          100%  2.0     100%  2.0     100%  2.0
  mixed bench, one answer     15%  0.1     100%  1.8     100%  1.8
  AI has a counter to send      0%  0.0      0%  0.0     100%  1.0
  counter is buried deep        0%  0.0     95%  0.9     100%  2.1
  no counter to send         100%  1.0     100%  1.0     100%  1.0
  switch costs the KO        100%  1.0     100%  1.0     100%  1.0
  double switch bait         100%  1.0     100%  1.0     100%  2.0
  power blind 3v3               0%  0.0    100%  1.0     100%  1.0
  accuracy discipline 3v3    100%  1.9     100%  1.0     100%  1.0
  status move on every set      0%  0.0    100%  1.0     100%  1.0
  STAB vs raw power          100%  1.0     100%  1.0     100%  1.0
  resisted STAB everywhere   100%  1.0     100%  1.0     100%  1.0
  long 3v3 grind              97%  1.0     100%  1.9     100%  1.9
  bulky 3v3 marathon         100%  1.0     100%  2.0     100%  2.0
  fragile sprint              25%  0.2      27%  0.3      27%  0.3
  AI outsped throughout       97%  1.0     100%  1.0     100%  1.0
  AI outspeeds throughout    100%  1.0     100%  1.0     100%  1.0
  ----------------------------------------------------------------
  OVERALL                     71%  0.8      91%  1.1      96%  1.4
```

The 20 scenarios cover four capability groups:

| Group | Count | What it probes |
| --- | --- | --- |
| Bench knowledge | 5 | The advantage sits on a bench the AI has not met |
| Switching | 5 | The AI holds an answer it must choose to send |
| Move quality | 5 | Power, accuracy and STAB across a whole team |
| Attrition | 5 | Long grinds, sprints, and speed asymmetry |

Each group includes a **control**: "bench is harmless" (the bench holds no
answer, so a bench-aware AI must not flinch) and "no counter to send" (nothing
behind is better, so retreating is pure loss).

`mons` is the average number of AI Pokemon still standing — a win with two mons
left is a better win than a win with one, and it separates the tiers even where
the win rate saturates.

The decisive rows are **"AI has a counter to send"** and **"counter is buried
deep"**: the AI's lead is outmatched with a counter behind it. Vanilla loses
both outright; only omniscient wins both, because only it will retreat.

Every team is built from **one identical statline** — same HP, attack, defense,
special, and speed. Only types and moves differ. Where a scenario deviates
(extra bulk, shifted speed) it is marked and justified at the use site.

Proactive switching is **foresight-gated**, so `blind` stays attack-only and
byte-identical to its pinned single-mon baseline. Deciding to retreat is a
judgement about a position you have not been shown yet, which is exactly the
knowledge this axis governs.

Two guards keep the set honest as it grows:

- **No flat scenarios.** The suite fails, naming the offender, if any scenario
  is unwinnable for both AIs — that measures nothing and is how a suite
  quietly stops testing.
- **A quarter must discriminate.** At least 25% of scenarios must genuinely
  separate vanilla from the mod, so the headline rests on a spread of
  situations rather than one lucky matchup.

`blind` is the load-bearing case, and the suite enforces it two ways:

- **Structurally** — the test replaces `battle.game` with a table that raises
  on any access, so a blind path that reads the bench fails outright rather
  than being asserted about after the fact.
- **By outcome** — blind must keep a margin of at least 25 points over
  vanilla. Turning foresight off must not quietly turn the mod off.

## What it changes

Vanilla Gen 1 trainer AI (`engine/battle/trainer_ai.asm`) never looks at
damage. Every usable move starts at score 10, three layers nudge it by ±1, and
the **minimum** wins. It cannot tell a 2x hit from a resisted one except
through a single ±1 nudge, and it never notices it has a lethal move in the
slot.

This mod replaces the decision through the `ai_classes` **brain** seam, which
`BattleState:vanillaEnemyAction` consults before class item/switch logic and
before move scoring. The brain ranks every usable move by predicted damage —
type effectiveness (both defender types, floored per row like
`AdjustDamageForMoveType`), STAB, stat stages, and accuracy — and takes the
best.

The brain is attached to **trainer** records rather than `ai_classes` records.
`BattleState` reads `self.trainer.brain or class.brain`, so the trainer field
covers every trainer including the majority that have no AI class at all, and
it leaves each class's item/switch record untouched.

## AI SKILL option

| Setting | Behavior |
| --- | --- |
| `faithful` | Off. Defers to vanilla AI entirely — byte-for-byte unchanged. |
| `sharp` | Default. Ranks moves by predicted damage. |
| `brutal` | Also prefers a guaranteed KO over a bigger average hit. |

## What it deliberately does not do

- **Wild battles are untouched.** The brain seam is per-trainer.
- **It does not roll RNG.** Damage prediction uses the average of the 217–255
  factor and assumes no crit. A brain that rolled its own RNG would desync the
  battle's stream and break the fingerprint parity gates.
- **It does not change item or switch behavior.** Each trainer's vanilla
  `ai_classes` record still owns that.

## Working on this mod

This is a standalone repo. The shipped mod (`main.lua`) requires nothing from
the game, so the `.modpkg` is self-contained -- but the TESTS drive the real
`BattleState`, damage formula and type chart, because testing an AI against a
reimplementation of the engine only proves the reimplementation agrees with
itself.

So development needs a [gen1recomp](https://github.com/bryanthaboi/gen1recomp)
checkout beside this one:

```
Development/
  gen1recomp/     <- the game
  smart_ai/       <- this repo
```

### Link it into the game

```sh
./dev-link.sh                    # links into ../gen1recomp/mods/
./dev-link.sh /path/to/game      # or somewhere else
```

That creates a symlink, which the loader resolves -- so edits here take effect
in the game with no copying, and F5 reloads them.

### Run the tests

```sh
./run-tests.sh                          # finds ../gen1recomp
GEN1RECOMP=/path/to/game ./run-tests.sh # or point at it
```

Suites needing an imported ROM skip themselves rather than failing, so this is
safe on a fresh clone. Once linked, `luajit tests/run_modkit.lua` from the game
root also picks them up -- the suites resolve their own paths either way.

### Package it

```sh
python3 /path/to/gen1recomp/tools/modkit.py pack . -o smart_ai.modpkg
```


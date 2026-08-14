# Smart AI

A trainer AI for [gen1recomp](https://github.com/bryanthaboi/gen1recomp) that
plays Pokémon Red like someone who knows the game.

Vanilla Gen 1 AI never reads damage. Every usable move starts at score 10,
three layers nudge it by ±1, and the **minimum** wins — so it cannot tell a
45-power move from an 80-power one, never notices a lethal move in the slot,
and never switches. This replaces that decision entirely.

Measured over 480 simulated battles: **vanilla 45%, smart_ai 100%.**

## Install

Drop `smart_ai/` into your game's `mods/` folder, then **F10 → enable Smart
AI**. Two toggles live under **OPTIONS..** on its manager page.

## Options

| Option | Default | What it does |
| --- | --- | --- |
| **AI FORESIGHT** | off | Off, the AI reads only the Pokémon in front of it — what a human opponent can see. On, it also reads your bench and may switch to answer it. |
| **AI STRATEGY** | off | Off, the AI plays each turn on its merits. On, it scores its whole team against yours, protects its win condition, and spends doomed Pokémon on something lasting. |

Both are off by default, so enabling the mod gives you a strong tactical
opponent and nothing surprising. There is no difficulty slider: the AI is
always at full strength, and disabling it is the mod manager's job.

## What it does

**Reads damage properly.** Type effectiveness (both defender types, floored
per row like `AdjustDamageForMoveType`), STAB, stat stages, and accuracy — then
takes the best move rather than the first one that looks fine.

**Uses status moves.** 41% of shipped trainer Pokémon carry a status or setup
move that vanilla scores at a flat 1. Gen 1 sleep is close to a win condition
(1–7 turns of total incapacity, no free wake-up), so the AI opens with it
against a healthy threat — and never against something about to faint, never
on an already-statused target, never on a type that is immune.

**Sets up when it can afford to.** Swords Dance, Amnesia, Agility — only when
it survives the turn *and* lives to spend what it bought. A special attacker
handed Swords Dance declines it.

**Heals like a wall.** Chansey with Softboiled now behaves like the Pokémon it
was designed to be: heals at 30% against an attacker it can outpace, attacks at
90%, refuses when the heal cannot keep up.

**Knows the Gen 1 quirks.** Fixed damage (Seismic Toss, Night Shade — which
also ignores type immunity), Super Fang, OHKO moves (which fail outright when
outsped), trapping locks, and Hyper Beam's skipped recharge on a KO.

**Prices what a move costs.** Explosion is a trade, not a nuke — declined at
full health even when lethal, taken when nearly dead. Multi-hit moves are
priced per hit; recoil is refused when it would kill; charge moves are
discounted, not banned.

**Reads effective speed**, not the raw stat — stages, paralysis (which quarters
it) and badge boosts all count, so paralysing you actually changes how it
plays.

**Remembers this battle.** It tracks how often you switch and which of its
Pokémon you have run from, then adapts: it stops chasing a rotation-heavy
player, and sends back the mon you fled.

## What it deliberately does not do

- **Wild battles are untouched.** The seam is per-trainer.
- **It does not roll RNG.** Damage prediction uses the average roll and assumes
  no crit. A brain rolling its own RNG would desync the battle stream and break
  the fingerprint parity gates.
- **It does not use items.** Each trainer's vanilla `ai_classes` record still
  owns that.
- **Memory dies with the battle.** No cross-battle learning.

## Measured against vanilla

Three benchmarks, all run against the engine's own `Damage.compute`,
`TurnOrder.firstMover` and type chart — not a reimplementation.

| Benchmark | vanilla | foresight off | foresight on |
| --- | --- | --- | --- |
| Single-mon battles (480 runs) | **45%** | **100%** | 100% |
| Team battles (20 × 40 seeds) | **76%** / 0.9 | **91%** / 1.1 | **91%** / **1.9** |
| Feature scenarios (10 × 40 seeds) | **79%** / 1.5 | **100%** / 1.8 | **100%** / **1.9** |
| Optimal-move rate (10 positions) | **90%** | **100%** | 100% |

The second number is the average Pokémon still standing. It separates the
tiers where win rate saturates — several fights vanilla also wins, but it limps
out of them a Pokémon down.

Where vanilla loses outright:

```
  scenario                    vanilla   off       on
  setup sweeper                  0%     100%     100%
  wall that heals                0%     100%     100%
  power blind 3v3                0%     100%     100%
  counter is buried deep         0%      95%     100%
  mixed bench, one answer       15%     100%     100%
```

### What keeps the comparison honest

- **Vanilla gets its real scoring layers.** `TrainerAI.chooseMove` only runs
  the three-layer model when `battle.enemyAIMods` is set; without it, it
  returns `usable[rng(1,#usable)]` — literally random. Every scenario sets
  `aiMods = {1,2,3}`, so the baseline is genuine Gen 1 AI, not a coin flip.
- **Paired seeds.** Both choosers face the same rolls in the same order.
- **"Optimal" is scored independently** of the mod's own estimator, or it would
  score 100% by construction rather than by being right.
- **No flat scenarios.** The suite fails, naming the offender, if any scenario
  is unwinnable for both AIs — that measures nothing, and it is how a test set
  quietly stops testing.
- **A quarter must discriminate.** At least 25% of scenarios must genuinely
  separate the two, so the headline rests on a spread rather than one matchup.
- **Controls in every group.** "bench is harmless" (nothing to fear, so a
  bench-aware AI must not flinch) and "no counter to send" (nothing better
  behind, so retreating is pure loss).

## AI FORESIGHT: smart vs cheating

The engine hands a brain the whole battle object, and `battle.game.save.party`
is your live team — every benched Pokémon, its HP, and its exact moveset with
current PP. No human opponent could know that, so reading it is a separate,
opt-in axis from how well the AI reasons.

**Off**, it reasons only from what is on screen. **On**, it discounts moves
your remaining team resists and may switch to answer what is coming.

Off is the load-bearing case, and the suite enforces it two ways:

- **Structurally** — the test replaces `battle.game` with a table that raises
  on any access, so a blind path reading the bench fails outright rather than
  being asserted about afterwards.
- **By outcome** — it must keep a margin of at least 25 points over vanilla.
  Turning foresight off must not quietly turn the mod off.

## AI STRATEGY: the battle plan

With the flag on, the AI scores every one of its Pokémon against every one of
yours, identifies which of its team beats the most of yours, and lets that
reshape the turn. The plan is cached and rebuilt every three turns.

**Protect the win condition** — it stops spending its one answer on a fight
something else can take:

```
Golem + Snorlax vs Pidgey
  off  ->  EXPLOSION       (Golem burns itself on a Pidgey)
  on   ->  switch:SNORLAX  (Golem held back)
```

It still uses the answer when nothing else can do the job — protection is not
hoarding.

**Sacrifice a lost Pokémon** — when one dies next turn regardless and cannot
win its race, its damage is worth nothing:

```
Victreebel at 8 HP vs L50 Charizard
  off  ->  BODY_SLAM     (doomed attack)
  on   ->  SLEEP_POWDER  (leaves something behind)
```

Only when the move would actually land: a status the target already carries
buys nothing.

With the flag off, none of this runs — enforced by a gate test that plays a
spread of positions both ways and requires identical decisions.

## How it attaches

Through the **`battle.enemy_action` hook**, which `BattleState:enemyAction`
wraps around the whole decision. Returning `nil` falls through to vanilla.

Not by patching `trainer.brain` on each record — that has a load-order bug
that took a play session to surface. A mod loaded *after* this one, or any
trainer registered later, never gets patched and silently falls back to vanilla
AI. The hook fires for every trainer battle regardless of registration order.

## Working on this mod

Standalone repo. `main.lua` requires nothing from the game, so the `.modpkg`
is self-contained — but the **tests** drive the real `BattleState`, damage
formula and type chart, because testing an AI against a reimplementation of the
engine only proves the reimplementation agrees with itself.

So development needs a gen1recomp checkout beside this one:

```
Development/
  gen1recomp/            <- the game
  gen1recomp_smartai/    <- this repo
```

Neither folder name matters. Both `dev-link.sh` and the test bootstrap
identify a checkout by looking for `src/core/Data.lua`, and fall back to
scanning the parent directory — so a rename does not quietly turn every suite
into a skip.

### Link it into the game

```sh
./dev-link.sh                    # links into ../gen1recomp/mods/
./dev-link.sh /path/to/game      # or somewhere else
```

That creates a symlink, which the loader resolves — so edits here take effect
in the game with no copying, and F5 reloads them.

### Run the tests

```sh
./run-tests.sh                          # finds ../gen1recomp
GEN1RECOMP=/path/to/game ./run-tests.sh # or point at it
```

163 checks across six suites:

| Suite | Checks | Covers |
| --- | --- | --- |
| `smart_ai_moves_test` | 57 | status, setup, healing, fixed damage, locks, move costs, robustness |
| `smart_ai_engine_test` | 25 | the real-engine seam, speed awareness, regressions found in play |
| `smart_ai_knowledge_test` | 21 | foresight and battle memory |
| `smart_ai_baseline_test` | 18 | the pinned single-mon baseline |
| `smart_ai_compare_test` | 18 | team and feature comparisons against vanilla |
| `smart_ai_strategy_test` | 13 | the battle plan, and its gate |
| `smart_ai_vs_vanilla_test` | 11 | head-to-head positions |

Suites needing an imported ROM skip themselves rather than failing, so this is
safe on a fresh clone. Once linked, `luajit tests/run_modkit.lua` from the game
root picks them up too — the suites resolve their own paths either way.

### Package it

```sh
python3 /path/to/gen1recomp/tools/modkit.py pack . -o smart_ai.modpkg
```

## Changelog

See [CHANGELOG.md](CHANGELOG.md). Current version **1.4.0**.

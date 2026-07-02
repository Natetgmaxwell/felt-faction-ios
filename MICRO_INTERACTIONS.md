# Felt Faction — Micro-Interactions Plan

**Status:** Plan / not yet implemented
**Last updated:** 2026-06-26
**Companion to:** `VISION.md`

---

## The Thesis

> The act of playing the game IS the act of using the app. So every tap
> should feel like a physical chip action — money with weight.

Felt Faction already speaks like money. Felty's voice (`Lib/Felty/`) is
wired into every event surface and push. The **reflective** layer — The
House, The Bank, the Phoenix — is the strongest asset in the product.

What's underbuilt is the **visceral** and **behavioral** layers: the
moment-to-moment touch and motion that make an action *feel* like value
moving. The words feel like money. The touch doesn't yet.

This plan closes that gap, organized on Don Norman's three levels of
emotional design:

- **Visceral** — gut reaction, first impression, look and feel.
- **Behavioral** — sense of control, effortless and legible feedback.
- **Reflective** — identity, memory, the story you tell afterward.

### The governing principle: reward through weight, not celebration

Felt Faction is finance-noir: gold-on-dark, sharp, data-dense. The House
is patient, not sorry. The House tips its hat — it does not throw
confetti.

So the reward system is built on **weight, restraint, and asymmetry**,
never on cartoon delight. A win should feel like a heavy, clean, precise
*thunk* and gold resolving into place. A loss should feel like a sharp
drop. The drama lives in the contrast and in haptic magnitude, not in
fireworks. The House doesn't celebrate with you. It *acknowledges* you.
For this brand, being seen by The House is more rewarding than being
congratulated by an app.

This thesis resolves the two open design questions decisively:

1. **Settlement reveal → deadpan-with-weight.** No celebration UI.
   Maximal tactile weight, magnitude-scaled haptics, gold/red resolve.
   The peak memory is "The House saw my number land," not "the app
   cheered."
2. **Loan-at-zero → deliberately uncomfortable.** The Bank is the house
   edge; the interest is the rake. If taking credit is frictionless, the
   Phoenix redemption arc is hollow. The discomfort IS the product.

---

## Current State (grounded in the code)

**Exists and strong:**
- `FeltyVoice` / `FeltyMessage` / `FeltyTemplate` — full in-character
  copy, used across `BriefingView`, `BuyInView`, `CashoutView`,
  `LiveSettlementBoard`, `SessionViewModel`, and push.
- A few tight, on-brand springs (`response: 0.3–0.5, damping: 0.55–0.6`)
  in `CashoutView`, `StandingsView`, `BuyInView`.
- A custom press-scale `claimButton` style in `BriefingView`.

**Missing or ad-hoc (the opportunity):**
- **No Core Haptics.** All haptics are scattered
  `UIImpactFeedbackGenerator(.light/.medium/.heavy)` calls in 3 views.
  VISION.md promises "Core Haptics for Taptic Engine patterns" — it does
  not exist yet. Feedback is random intensity, not a vocabulary.
- **No shared motion system.** Good springs exist but aren't codified, so
  motion is inconsistent across views.
- **No Live Activity** — the "invisible at the table" promise is unbuilt.

---

## Layer 0 — Foundation (do this first)

Two small shared systems. Every beat below plugs into them. Skipping this
just produces more scattered one-offs.

### `FeltHaptics.swift` (in `Lib/`)

A `CHHapticEngine` wrapper exposing *named, meaningful* patterns — not raw
intensities. Each name maps to a real event in the economy.

| Pattern        | Feel                        | Fires when                                  |
|----------------|-----------------------------|---------------------------------------------|
| `tick`         | single light tap            | dialing an amount, selecting a denomination |
| `chipStack`    | rising burst of ticks       | seat claimed, chips added to the hand       |
| `cashConfirm`  | heavy, clean thunk          | buy-in committed, positive settle           |
| `loanWarning`  | ominous double-low pulse    | the Bank offers credit at zero              |
| `bust`         | sharp drop-off              | negative settle, insufficient funds, denial |
| `phoenixRise`  | long crescendo              | loan repaid in full / Phoenix reached       |

Replaces the ad-hoc generators in `BriefingView`, `BuyInView`,
`CashoutView`. Graceful no-op on devices without a Taptic Engine.

### `FeltMotion.swift` (in `Lib/`)

Codify the house motion language:
- `chipSettle` spring (`response: 0.35, damping: 0.6`) — the standard
  "value landed" spring, already the de-facto house style.
- A standard `.contentTransition(.numericText())` counter roll applied to
  *every* CC value that changes, so money always animates the same way.

### The two non-negotiable rules

1. **Every haptic maps to a real value change** — money moved, debt taken,
   a goal drawn closer. No decorative buzzing; it trains users to ignore
   feedback.
2. **Win and loss feel physically different in the hand.** Asymmetry is the
   product. `cashConfirm` and `bust` must never be confusable.

---

## Layer 1 — The Seven Beats of an Event

The core loop, beat by beat. Each tagged **[V]**isceral / **[B]**ehavioral
/ **[R]**eflective.

### 1. Claim seat — Briefing **[V][B]**
*Today:* press-scale + `.medium` impact.
*Add:* the chair fills with a gold settle (`chipSettle`); the "X of 12
seats" counter ticks up via numericText; `chipStack` haptic on success.
The reward is the felt sense of being *in the room*.

### 2. Buy-in **[V][B]**
*Today:* `.heavy` impact on confirm.
*Add:* chips visually stack as the amount is dialed (each step =
`tick`); confirm = `cashConfirm` thunk and the working-hand number rolls
up while net worth rolls down. The money must visibly *leave* one bucket
and *land* in another. This is the clearest place to make value feel
physical.

### 3. Loan at zero — The Bank **[V][R]**
The emotional fulcrum of the entire vision.
At working-hand 0: the screen desaturates and vignettes, Felty's offer
slides up under a `loanWarning` pulse, the interest rate counts up, and
acceptance is a **hold-to-confirm** — taking debt is a weighted decision,
not a tap. The Phoenix only means something because this moment had
gravity.

### 4. Cashout photo **[V][R]**
"The act of cashing out IS the photo." The shutter is a sealing ritual:
shutter haptic, then the photo *stamps* into a ledger card like a wax
seal. Irreversibility is communicated through weight, not a confirm
dialog. The night is closed.

### 5. Settlement reveal **[V][B][R]**
The single biggest dopamine beat — built deadpan-with-weight per the
thesis. A dedicated reveal: the P&L number rolls from 0, color resolves
(gold for +, red for −), `cashConfirm` on a win / `bust` on a loss, with
**haptic intensity scaled to magnitude**. No celebration UI. The House
acknowledges the number; it does not cheer.

### 6. Post-session — "X until Phoenix" **[B][R]**
The retention hook (distance-to-goal). A ring animates toward the Phoenix
threshold with a haptic ramp as it fills. Crossing it fires `phoenixRise`
and a full-screen House moment. Outstanding loans render as the ring's
"weight" pulling against progress.

### 7. Season awards **[R]**
Phoenix / Veteran / Whale / Drowning as a ceremonial card-flip reveal.
Each card flips under a tactile beat; the award then produces a **share
artifact** — the one outward-facing surface, and the article's "tell your
friends" lever. Even The Drowning is framed in-character, never as shame.

---

## Layer 2 — Friction as Character

Emotional design lives or dies in the error states. Felty already never
apologizes; extend that to every denial.

Failed RSVP, insufficient funds, the no-show tax: in-character wry copy +
a soft `bust` haptic, never a sterile system alert. Every refusal is a
House moment.

> Insufficient funds → "The table doesn't extend courtesy. The Bank
> does — at a price." + `loanWarning` (routes the user toward the loan
> flow, in voice).

---

## Stretch (v1.x) — Live Activity

The "invisible at the table" promise: working hand + current phase on the
Lock Screen, updating with subtle haptics so the phone stays pocketed
during play. Larger scope — needs a WidgetKit / ActivityKit target — so
it's tracked separately from the in-app beats above.

---

## Prioritization (reward per unit of effort)

| Tier | Work | Why |
|------|------|-----|
| **P0** | `FeltHaptics` + `FeltMotion` | Small; unlocks everything else |
| **P1** | Settlement reveal (5), Buy-in feel (2), Claim polish (1) | Highest emotion, touches the hottest paths |
| **P2** | Loan gravity (3), Cashout seal (4), Phoenix ring (6) | Deepens the core mythology |
| **P3** | Awards ceremony (7), friction-as-character (Layer 2) | Seasonal + edge polish |
| **Stretch** | Live Activity | Separate target, bigger lift |

---

## Design Guardrails

- **Restraint over delight.** Tight springs, no bounce, no confetti. The
  reward is precision and weight.
- **Every effect earns its place.** One signature moment per beat, not
  five. Decoration dilutes; weight compounds.
- **Asymmetry of outcome.** A win and a loss must feel different in the
  hand and on the screen.
- **Peak-end rule.** The settlement reveal (5) and the post-session line
  (6) are the "end" the night is remembered by — spend the most care
  there.
- **Honor the voice.** Every string follows `FeltyVoice`: The House
  capitalized, em dashes for emphasis, never apologetic.

---

## Architecture Notes

- New: `FeltFaction/Sources/Lib/FeltHaptics.swift`,
  `FeltFaction/Sources/Lib/FeltMotion.swift`.
- Refactor existing `UIImpactFeedbackGenerator` call sites
  (`BriefingView:1042`, `BuyInView:201`, `CashoutView:140`) onto
  `FeltHaptics` named patterns.
- Settlement reveal likely a new view component consumed by
  `LiveSettlementBoard` / the post-session flow.
- Per CLAUDE.md: structural changes go through `project.yml` + `xcodegen`,
  not hand-edited `.xcodeproj`.

---

## Open Questions (deferred, not blocking)

- Phoenix ring: does outstanding debt *subtract* from the ring, or render
  as a separate opposing arc? (Decide during P2.)
- Awards share artifact: static image vs. a short rendered card? (Decide
  during P3.)

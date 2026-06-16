# Felt Faction — iOS App Vision

**Status:** In active development (v1, Phase 0)
**Last updated:** 2026-06-16

---

## The One-Liner

> The act of playing the game IS the act of using the app.

The phone is just the ledger's witness. Not an interruption — a ritual.

## What This Is

A native iOS app for a private 12-person gaming + social club. The
club operates on a "run club" philosophy: casino is the *draw*,
networking is the *intent*, the Carwoola Credits (CC) ledger is
the *bypass* for small talk. The app replaces the existing
React/Vite web app for the member experience and adds:

- **Vision-based chip counting** — server-side vision reads the
  end-of-night chip stack photos and computes P&L
- **The Bank** — automatic loans at zero with steep interest, the
  "house edge" of the Felt Faction economy
- **The Phoenix** — redemption arc for members who took a loan and
  paid it back with interest
- **Felty's voice** — the in-app character who narrates the Bank,
  the House, the rake, the comeback
- **Push notifications** — full session lifecycle (Briefing, no-show
  tax, settlement, post-settle, season finale)
- **Role-aware admin** — Connor and Nathan manage invites, season
  config, chip sets, and the live settlement board from the same
  iOS app

## The Core Loop (Phase 1)

1. **48h before session** — Felty drops the Briefing via push.
   Members claim seats.
2. **Session start** — Connor hits "Start session." Felty auto-debits
   the no-show tax from members who claimed but didn't show.
   Members in the room self-buy-in.
3. **Phase I (Casino)** — Play. Members can rebuy ("add funds from
   net worth"). At zero, Felty offers a loan: "The House extends
   credit. 500 chips at 15%."
4. **Phase II (Social)** — Same working hand. CAH, Muffin Time, etc.
   Chips awarded by game.
5. **Settle** — Felty pushes: "Settle now. Photo your stack." All
   12 take photos. Server-side vision computes P&L. Live
   settlement board resolves on Connor's screen. Self-attest or
   dispute. Connor finalizes. Photos auto-delete.
6. **Post-session** — Felty: "Settled. +$237. **$223 left until
   Phoenix.**" Outstanding loans tracked. Season standings update.
7. **Season end** — Awards surface: Phoenix, Veteran, Whale,
   Drowning. New season starts.

## The Economy

| Bucket | What it is | Lifecycle |
|---|---|---|
| **Working hand** | Active chips at the table | Persists all night (across both phases) |
| **Net worth** | The persistent season CC balance | Grows / shrinks based on P&L; can be drawn down to refill the working hand |
| **Loan** | The bank's credit at zero | With interest; repaid from winnings; earns the Phoenix on full repayment |

The bank is the **house edge**. The interest is the rake. The
Phoenix is the redemption. The "Don't Fold, Finance" tagline is
literal.

## Design Principles

- **Finance-noir aesthetic** — gold-on-dark, data-dense, sharp.
  Maps to SwiftUI's `Material` + `.preferredColorScheme(.dark)`.
- **Felty speaks for the system** — every push, every in-app
  message, every narration. No "the system" impersonal voice.
- **The act of cashing out IS the photo** — no "log it later." The
  night is settled before the next one starts.
- **The app is invisible at the table** — Live Activity + Haptics
  + face ID do the work. The phone is in the pocket during play.
- **Invite-only** — personal access token, then Sign in with
  Apple. No public signup. "By invitation, app required."

## What v1 IS NOT

- **Not a wrapper** around the web app. Native SwiftUI from day one.
- **Not a content platform.** Felt Faction is the *opposite* of
  content. The currency is presence.
- **Not a requirement** for in-room play. Felty/Telegram stays the
  lowest-friction layer. iOS is the *deep* layer.
- **Not a watch app yet.** Live Activity on the phone covers
  glance-ability for v1. Watch app is v2.

## See also

- `../projects/felt-faction.md` (gbrain) — project hub with the
  full brainstorm lineage (v1–v9) and the v1 implementation plan.
- `../originals/felt-faction-ios-app-v9-invite-in-app-no-telegram.md`
  (gbrain) — the v9 design that crystallized the in-app invite flow.
- `../plans/felt-faction-ios-v1-plan.md` (gbrain) — the
  implementation plan with 11 decision points, data model, and
  phased build.

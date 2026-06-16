# Felt Faction iOS — CLAUDE.md

This is the codebase for **Felt Faction iOS**, a project you're
working on. Mirror the patterns of Hydrolyze 2's `ios-native/`
sibling project at `~/Documents/VS Code/Hydrolyze 2/ios-native/`.

## Conventions

- **Project source of truth is `project.yml`** (XcodeGen). Don't
  hand-edit `FeltFaction.xcodeproj` — regenerate with `xcodegen`
  after any structural change.
- **Swift code** lives in `FeltFaction/Sources/`, organized by
  `App/`, `Core/`, `Features/`, `Lib/`. Each Feature is a folder
  containing its Views, ViewModels, and Models.
- **Resources** in `FeltFaction/Resources/` — Info.plist, assets,
  fonts, strings.
- **Tests** in `FeltFaction/Tests/` — XCTest with `@testable import
  FeltFaction`.
- **Swift version:** 5.9 (per `project.yml`).
- **iOS deployment target:** 17.0.

## Stack

- **SwiftUI** for views (no UIKit unless absolutely needed)
- **Combine + `@Observable`** for state
- **Supabase Swift SDK** (`supabase-swift` from 2.0.0) for auth,
  DB, storage
- **Keychain** for token storage (the iOS app's Supabase SDK
  handles this internally)
- **Vision framework** for camera capture
- **WidgetKit + ActivityKit** for Live Activity + widgets
- **Core Haptics** for Taptic Engine patterns
- **Sign in with Apple** (primary) + Google OAuth (fallback)
- **APNs** for push notifications
- **Supabase Edge Functions** (Deno) for server-side vision calls,
  Felty message generation, push triggers

## Data model

Supabase schema is the canonical source. Lives in the gbrain
project hub. New tables for v1:

- `invites` — token, name, tier, is_used, expires_at
- `seasons` — config, length, start_at, end_at, status
- `loans` — bank loans, interest, debt, status
- `season_awards` — Phoenix, Veteran, Whale, Drowning
- `chip_sets` — preset chip configs (denominations, colors)

Extended existing tables: `members`, `transactions`, `events`,
`event_attendance`.

## Roles

- **Member mode** — Briefing, claim seat, buy-in, working hand,
  cashout, standings, settings
- **Admin mode** — invite generation, season config, chip set
  registration, live settlement board, member management

`members.role` drives the navigation. The same SwiftUI code shows
different tabs based on role.

## Felty (the system character)

Felty is the unified voice of the system. Every push, every in-app
message, every narration is Felty-voiced. Voice is finance-noir
sharp; "The House" terminology is the canonical framing.

For messaging: `FeltyMessage.swift` in `Lib/` will hold the message
templates + a system for composing personalized messages (member
name, current standing, debt-to-Phoenix distance, etc.).

## Important: do not break the web app

The web app at `~/clawd/felt-faction/` (if it exists) is still the
admin surface for v1. The iOS app is a *new* product, not a fork.
The web app gets new members via the same Supabase.

## Don't

- Don't hand-edit `FeltFaction.xcodeproj`. Use `xcodegen`.
- Don't bypass RLS policies in the iOS app. All database access
  goes through authenticated Supabase clients with proper RLS.
- Don't put secrets in the repo. The Supabase anon key is fine in
  `Info.plist`; service-role keys live only in Edge Functions.
- Don't replicate the web app. The iOS app is role-aware and has
  its own UI patterns. The web admin surface stays for whatever
  hasn't migrated to the iOS admin view.

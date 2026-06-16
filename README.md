# Felt Faction — iOS App

> Don't Fold, Finance.

The native iOS app for Felt Faction — a private 12-person gaming +
social club. This app replaces the React/Vite web app for members
and adds a Bank/Phoenix economy, vision-based chip counting, and
Felty's voice as the unified system personality.

**Tagline:** Don't Fold, Finance.

## Stack

- Swift / SwiftUI (iOS 17+)
- XcodeGen for project generation (`project.yml` → `.xcodeproj`)
- Supabase (auth, DB, storage, edge functions) — shared with the
  existing web app's Supabase instance
- Server-side vision via Supabase Edge Functions (Claude Sonnet /
  GPT-4V in v1, on-device Core ML in v2)
- Felty as the in-app house voice (push notifications, in-app
  messages, live settlement board, share-sheet invite text)

## Project layout

```
FeltFaction/
├── project.yml                          # XcodeGen spec (source of truth)
├── README.md
├── VISION.md                            # v1 product vision + design notes
├── CLAUDE.md                            # Agent operating instructions
└── FeltFaction/
    ├── Sources/
    │   ├── App/                         # @main, RootView, AppState
    │   ├── Core/                        # Supabase, Auth, Models
    │   ├── Features/                    # Auth, Briefing, Session, Settlement, Season, Settings
    │   └── Lib/                         # Shared utilities
    ├── Resources/
    │   ├── Info.plist
    │   └── Assets.xcassets/
    └── Tests/
```

## Build

```bash
# 1. Install XcodeGen if not present
brew install xcodegen

# 2. Generate the Xcode project from project.yml
cd ios-native
xcodegen

# 3. Open in Xcode
open FeltFaction.xcodeproj

# 4. Build & run on simulator/device from Xcode
```

## Architecture

The app has two roles in a single binary:
- **Member mode** — Briefing, claim seat, buy-in, working hand,
  cashout, standings, settings
- **Admin mode** — invite generation, season config, chip set
  registration, live settlement board, member management

Role is determined at auth time. `members.role` in Supabase drives
the navigation. Same code, role-gated UI.

## Design docs

- **Vision, design, and v1 plan** live in the gbrain project hub
  (`projects/felt-faction`). Read `VISION.md` for the local
  summary.
- **Brainstorm lineage** (`originals/felt-faction-ios-app-v1` …
  `v9`) documents the design decisions that shaped this codebase.
- **Implementation plan** lives at
  `plans/felt-faction-ios-v1-plan`.

## Related

- [Hydrolyze 2](https://github.com/nathanmaxwell/Hydrolyze) — the
  companion SwiftUI app this project is patterned on (same
  XcodeGen setup, same Supabase integration, same role-based
  structure).
- [Felt Faction Web App](https://github.com/nathanmaxwell/felt-faction-web) —
  the React/Vite app this will replace for the member experience
  (admin surface only remains on web for v1).

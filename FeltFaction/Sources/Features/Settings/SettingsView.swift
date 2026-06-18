import SwiftUI

/// The Settings view. Member-facing profile, sign out, app info.
/// The simplest of the v1 screens — the surface that lets the
/// user verify they're signed in as the right person and exit
/// cleanly.
struct SettingsView: View {
    @Environment(AppState.self) private var appState
    @State private var isSigningOut = false

    var body: some View {
        NavigationStack {
            List {
                profileSection
                adminSection
                signOutSection
                aboutSection
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(.black)
            .navigationTitle("Settings")
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbarBackground(.black, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
        }
        .tint(.gold)
    }

    @ViewBuilder
    private var profileSection: some View {
        Section {
            if let member = appState.currentMember {
                HStack(spacing: 16) {
                    Circle()
                        .fill(.gold.opacity(0.2))
                        .frame(width: 56, height: 56)
                        .overlay(
                            Text(initials(for: member.name))
                                .font(.title3.weight(.bold))
                                .foregroundStyle(.gold)
                        )
                    VStack(alignment: .leading, spacing: 2) {
                        Text(member.name)
                            .font(.headline)
                        if let tier = member.tier {
                            Text(tier.displayName)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        if let telegram = member.telegramUsername {
                            Text("@\(telegram)")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
                .padding(.vertical, 4)

                if let email = member.email {
                    LabeledContent("Email", value: email)
                }
                if let phone = member.phoneNumber {
                    LabeledContent("Phone", value: phone)
                }
                LabeledContent("Net worth", value: "\(member.netWorth ?? 0) CC")
                if member.oauthProvider != nil {
                    LabeledContent("Signed in with", value: member.oauthProvider?.capitalized ?? "")
                }
            } else {
                Text("No active session")
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Profile")
        }
    }

    @ViewBuilder
    private var adminSection: some View {
        if appState.currentMember?.isAdminMember == true {
            Section {
                // 2026-06-18 v10 refactor (commit 1 of the page
                // reorganization): LiveSettlementBoard moved
                // from SessionMainView's admin section to
                // here. The destination is a small wrapper that
                // looks up appState.activeSession and shows
                // LiveSettlementBoard when a session is live,
                // or a "no active session" placeholder when
                // not. The wrapper avoids threading session
                // through SettingsView's initializer (Settings
                // has no business knowing about a specific
                // session — it routes to the active one).
                NavigationLink {
                    LiveSettlementDestination()
                } label: {
                    Label("Live Settlement Board", systemImage: "tv")
                }
                // Phase 1.5: link to season config + chip set management
                NavigationLink {
                    GenerateInviteView()
                } label: {
                    Label("Invite Member", systemImage: "person.badge.plus")
                }
                // 2026-06-18 v10: new admin section for season
                // settings — member cap + season starting
                // amount. The cap drives the RSVP seat visual
                // on the Briefing. The starting amount is
                // the per-season reset for all members.
                seasonSettingsSection
                Text("Pending invitations list + cancel landed in commit 8. Standing badges land in commit 9. Felty voice for the new flows lands as a v10 follow-up.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            } header: {
                Text("Admin")
            }
        }
    }

    @ViewBuilder
    private var seasonSettingsSection: some View {
        Section {
            // Member cap — Stepper 2..50. v10 design.
            // The 2026-06-18 persistence fix: the cap is
            // now read from / written to seasons.member_cap
            // (the user ran the SQL migration). The
            // in-memory `appState.memberCap` is gone.
            if let active = appState.activeSeason {
                memberCapStepper(for: active)
            } else {
                Text("No active season. The House is between rounds.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            // Season starting amount — editable if there's
            // an active season. The save happens on a small
            // Done button (not on commit, to avoid a write
            // per keystroke).
            if let active = appState.activeSeason {
                seasonStartingAmountRow(for: active)
            } else {
                Text("No active season. The House is between rounds.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            // 2026-06-18 v11: season length picker.
            // User's design: "length (quartly, biannually,
            // annually) of season." The Picker uses
            // 3 standard presets — Quarterly (90 days),
            // Biannually (180), Annually (365) — bound
            // to `seasons.length_days`. The save fires
            // per-selection (each picker change = one
            // UPDATE). For v0 there's no custom-value
            // path; a Stepper could be added if the
            // user wants finer-grained control (e.g.,
            // "97 days for a custom season").
            if let active = appState.activeSeason {
                seasonLengthPicker(for: active)
            } else {
                Text("No active season. The House is between rounds.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Season settings")
        } footer: {
            Text("The cap limits RSVP seats per session. The starting amount is what each member gets when the season opens (or when a new member joins). Changes to the starting amount apply to FUTURE member additions, not retroactively to existing members' net worth.")
        }
    }

    @ViewBuilder
    private func seasonLengthPicker(for active: Season) -> some View {
        Picker(
            "Season length",
            selection: Binding(
                get: { active.lengthDays },
                set: { newValue in
                    Task {
                        do {
                            try await appState.updateSeasonLength(
                                seasonId: active.id,
                                newLengthDays: newValue
                            )
                        } catch {
                            appState.lastAuthError = "Failed to update season length: \(error.localizedDescription)"
                        }
                    }
                }
            )
        ) {
            Text("Quarterly (90 days)").tag(90)
            Text("Biannually (180 days)").tag(180)
            Text("Annually (365 days)").tag(365)
        }
        .pickerStyle(.menu)
    }

    @ViewBuilder
    private func memberCapStepper(for active: Season) -> some View {
        Stepper(value: Binding(
            get: { active.resolvedMemberCap },
            set: { newValue in
                Task {
                    do {
                        try await appState.updateMemberCap(
                            seasonId: active.id,
                            newCap: newValue
                        )
                    } catch {
                        appState.lastAuthError = "Failed to update member cap: \(error.localizedDescription)"
                    }
                }
            }
        ), in: 2...50) {
            HStack {
                Text("Member cap")
                Spacer()
                Text("\(active.resolvedMemberCap)")
                    .font(.system(.body, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func seasonStartingAmountRow(for active: Season) -> some View {
        HStack {
            Text("Season starting amount")
            Spacer()
            TextField(
                "Amount",
                value: Binding(
                    get: { active.startingChipAllocation },
                    set: { newValue in
                        Task {
                            do {
                                try await appState.updateSeasonStart(
                                    seasonId: active.id,
                                    newStart: newValue
                                )
                            } catch {
                                // Errors are surfaced via lastAuthError
                                // (the Settings field reuses the
                                // AppState error surface for now).
                                appState.lastAuthError = "Failed to update starting amount: \(error.localizedDescription)"
                            }
                        }
                    }
                ),
                format: .number
            )
            .multilineTextAlignment(.trailing)
            .keyboardType(.numberPad)
            .frame(maxWidth: 100)
            Text("CC").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var signOutSection: some View {
        Section {
            Button(role: .destructive) {
                Task {
                    isSigningOut = true
                    await appState.signOut()
                    isSigningOut = false
                }
            } label: {
                HStack {
                    if isSigningOut {
                        ProgressView().controlSize(.small)
                        Text("Signing out…")
                    } else {
                        Label("Sign Out", systemImage: "arrow.right.square")
                    }
                }
            }
            .disabled(isSigningOut)
        } footer: {
            Text("Signing out clears your local session. Your data (net worth, season rank, etc.) is preserved on the server.")
        }
    }

    @ViewBuilder
    private var aboutSection: some View {
        Section {
            LabeledContent("Version", value: appVersion)
            LabeledContent("Build", value: appBuild)
        } header: {
            Text("About")
        } footer: {
            Text("Felt Faction. Don't Fold, Finance. The House is watching.")
        }
    }

    // MARK: - Helpers

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
    }

    private var appBuild: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
    }

    private func initials(for name: String) -> String {
        let parts = name.split(separator: " ").prefix(2)
        return parts.map { String($0.prefix(1)).uppercased() }.joined()
    }
}

// MARK: - LiveSettlementDestination
//
// 2026-06-18 v10 refactor: small wrapper for the admin
// settlement board. Looks up the active session and shows
// LiveSettlementBoard if a session is live, or a "no active
// session" placeholder if not. Keeps SettingsView's
// initializer free of session parameters — Settings is
// session-agnostic; it routes to the currently active one.
private struct LiveSettlementDestination: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        if let session = appState.activeSession {
            LiveSettlementBoard(session: session)
        } else {
            VStack(spacing: 16) {
                Image(systemName: "tv.slash")
                    .font(.system(size: 48))
                    .foregroundStyle(.secondary)
                Text("No active session to settle")
                    .font(.headline)
                    .foregroundStyle(.secondary)
                Text("The settlement board appears when a session is live. The House is patient.")
                    .font(.subheadline)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.black)
            .navigationTitle("Live Settlement")
        }
    }
}

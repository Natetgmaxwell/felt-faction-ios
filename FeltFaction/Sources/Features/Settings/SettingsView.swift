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
                Text("Season configuration and chip set management land in 1.5 (admin-write Edge Functions). Pending invitations list + cancel + season starting amount fields land in the v10 batch.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            } header: {
                Text("Admin")
            }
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

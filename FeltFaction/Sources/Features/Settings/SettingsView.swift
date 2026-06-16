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
                NavigationLink {
                    GenerateInviteView()
                } label: {
                    Label("Invite Member", systemImage: "person.badge.plus")
                }
                // Phase 1.5: link to season config + chip set management
                Text("Season configuration and chip set management land in 1.5 (admin-write Edge Functions).")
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

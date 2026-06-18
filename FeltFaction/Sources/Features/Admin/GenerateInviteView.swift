import SwiftUI
import UIKit

/// The admin's "Invite Member" view. The flow:
/// 1. Admin types the member's name (optional)
/// 2. Picks expiry (default 7 days)
/// 3. Taps "Generate"
/// 4. App inserts a `felty_invite_codes` row + Universal Link
/// 5. App composes Felty's invite message
/// 6. System share sheet opens (Telegram, iMessage, email, copy, QR)
struct GenerateInviteView: View {
    @Environment(AppState.self) private var appState
    @State private var viewModel = AdminInviteViewModel()
    @State private var showShareSheet = false
    // 2026-06-18 v10: pending invites list + cancel. The
    // admin sees a list of all unused, unexpired invite
    // codes (not filtered to the current admin) and can
    // cancel any of them.
    @State private var pendingInvites: [Invite] = []
    @State private var isLoadingPending = true
    @State private var cancellingInviteId: UUID?

    var body: some View {
        Form {
            Section {
                TextField("Member name (optional)", text: $viewModel.memberName)
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
            } header: {
                Text("New member")
            } footer: {
                Text("Used in the share-sheet message. The member can still sign in with a different Apple ID.")
            }

            Section {
                Toggle("Expires", isOn: $viewModel.hasExpiry)
                if viewModel.hasExpiry {
                    Stepper(value: $viewModel.expiryDays, in: 1...90) {
                        HStack {
                            Text("Expires in")
                            Spacer()
                            Text("\(viewModel.expiryDays) days")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            } header: {
                Text("Validity")
            }

            if let error = viewModel.lastError {
                Section {
                    Text(error)
                        .font(.callout)
                        .foregroundStyle(.red)
                }
            }

            Section {
                Button {
                    Task {
                        await viewModel.generate()
                        if viewModel.generatedMessage != nil {
                            showShareSheet = true
                        }
                    }
                } label: {
                    if viewModel.isGenerating {
                        HStack {
                            ProgressView().controlSize(.small)
                            Text("Generating…")
                        }
                    } else {
                        Label("Generate Invitation", systemImage: "person.badge.plus")
                    }
                }
                .disabled(viewModel.isGenerating)
                .frame(maxWidth: .infinity)
            }

            if let invite = viewModel.generatedInvite,
               let url = viewModel.generatedInviteURL {
                Section {
                    LabeledContent("Code", value: invite.code)
                        .font(.system(.body, design: .monospaced))
                    LabeledContent("URL", value: url)
                        .font(.system(.caption, design: .monospaced))
                    if let msg = viewModel.generatedMessage {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Preview")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Text(msg)
                                .font(.callout)
                                .padding(8)
                                .background(.white.opacity(0.05))
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                        }
                    }
                    Button {
                        showShareSheet = true
                    } label: {
                        Label("Share Again", systemImage: "square.and.arrow.up")
                    }
                    Button(role: .destructive) {
                        viewModel.reset()
                    } label: {
                        Label("Generate Another", systemImage: "arrow.clockwise")
                    }
                } header: {
                    Text("Generated")
                }
            }

            pendingInvitesSection
        }
        .navigationTitle("Invite Member")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showShareSheet) {
            if let msg = viewModel.generatedMessage,
               let url = viewModel.generatedInviteURL {
                ShareSheet(items: [msg, URL(string: url)!])
            }
        }
        .task {
            await refreshPendingInvites()
        }
        .refreshable {
            await refreshPendingInvites()
        }
    }

    @ViewBuilder
    private var pendingInvitesSection: some View {
        Section {
            if isLoadingPending && pendingInvites.isEmpty {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Loading pending invites…")
                        .foregroundStyle(.secondary)
                }
            } else if pendingInvites.isEmpty {
                Text("No pending invites. The House is patient.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(pendingInvites) { invite in
                    pendingInviteRow(invite)
                }
            }
        } header: {
            Text("Pending invitations")
        } footer: {
            Text("Codes that have been generated but not yet claimed. Cancel a code to invalidate it (the recipient's link will reject).")
        }
    }

    @ViewBuilder
    private func pendingInviteRow(_ invite: Invite) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(invite.code)
                .font(.system(.body, design: .monospaced))
                .foregroundStyle(.gold)
            HStack(spacing: 8) {
                if let created = invite.createdAt {
                    Label(created.formatted(.relative(presentation: .named)),
                          systemImage: "clock")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                if let expires = invite.expiresAt {
                    Label("expires \(expires.formatted(.relative(presentation: .named)))",
                          systemImage: "hourglass")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            Button(role: .destructive) {
                Task {
                    cancellingInviteId = invite.id
                    await appState.cancelInvite(inviteId: invite.id)
                    await refreshPendingInvites()
                    cancellingInviteId = nil
                }
            } label: {
                if cancellingInviteId == invite.id {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("Cancelling…")
                    }
                } else {
                    Label("Cancel", systemImage: "xmark.circle")
                }
            }
            .disabled(cancellingInviteId != nil)
        }
        .padding(.vertical, 4)
    }

    private func refreshPendingInvites() async {
        isLoadingPending = true
        pendingInvites = await appState.loadPendingInvites()
        isLoadingPending = false
    }
}

// MARK: - System share sheet wrapper

/// Wraps `UIActivityViewController` for SwiftUI. The system
/// share sheet lets the admin pick the channel (Telegram,
/// iMessage, email, copy, QR, etc.) and Felty's voice carries
/// through.
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        return controller
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {
        // No-op
    }
}

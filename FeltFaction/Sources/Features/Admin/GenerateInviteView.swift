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
        }
        .navigationTitle("Invite Member")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showShareSheet) {
            if let msg = viewModel.generatedMessage,
               let url = viewModel.generatedInviteURL {
                ShareSheet(items: [msg, URL(string: url)!])
            }
        }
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

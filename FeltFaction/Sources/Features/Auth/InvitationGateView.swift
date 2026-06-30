import SwiftUI

/// The "vault." Shown when the user has a Supabase session but
/// their `members.invite_key` is nil. Full-screen, no escape —
/// the user must enter a valid invitation code to unlock the
/// rest of the app.
///
/// Replaces the previous "must enter the code BEFORE Sign in
/// with Apple" pattern. The new flow is:
/// 1. User signs in with Apple (WelcomeView, no gate)
/// 2. AppState routes: `vaultLocked` if no `invite_key`
/// 3. InvitationGateView prompts for the code (this view)
/// 4. On submit: `linkInvitationToMember` updates the DB,
///    state transitions to `signedIn`, MainTabView shows
///
/// Universal Link path: if `pendingInvite` is set (from a
/// link tap in iMessage), the code field pre-fills with the
/// invite code. The user just taps Unlock.
struct InvitationGateView: View {
    let role: AppState.Role
    @Environment(AppState.self) private var appState
    @FocusState private var codeFieldFocused: Bool
    @State private var code: String = ""

    var body: some View {
        ZStack {
            // Black background — the vault is full-screen, no
            // escape. The user must enter a valid code to
            // unlock. There is no "dismiss" or "back" button.
            Color.black
                .ignoresSafeArea()

            VStack(spacing: 24) {
                Spacer().frame(height: 60)

                // Brand at the top
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 64))
                    .foregroundStyle(.gold)
                    .accessibilityHidden(true)
                Text("Felt Faction")
                    .font(.largeTitle.weight(.bold))
                    .foregroundStyle(.white)
                Text("By invitation only.")
                    .font(.system(.title3, design: .serif).weight(.regular))
                    .tracking(2)
                    .foregroundStyle(.gold)
                    .textCase(.uppercase)

                Spacer().frame(height: 24)

                // The gate
                VStack(spacing: 16) {
                    Text("Your invitation code")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .textCase(.uppercase)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    HStack(spacing: 8) {
                        TextField("felt_xxxxxxxx", text: $code)
                            .textFieldStyle(.plain)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.go)
                            .focused($codeFieldFocused)
                            .padding(14)
                            .background(.white.opacity(0.08))
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                            .foregroundStyle(.white)
                            .accessibilityLabel("Invitation code")
                            .accessibilityHint("Enter the code from your invite message")
                            .onSubmit(submit)
                        Button {
                            submit()
                        } label: {
                            if appState.isSigningIn {
                                ProgressView().tint(.gold)
                                    .frame(width: 60, height: 28)
                            } else {
                                Text("Unlock")
                                    .fontWeight(.semibold)
                                    .frame(width: 80)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.gold)
                        .controlSize(.large)
                        .disabled(
                            code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || appState.isSigningIn
                        )
                        .accessibilityLabel("Unlock the vault")
                    }

                    if let error = appState.lastAuthError {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.red)
                            Text(error)
                                .font(.caption)
                                .foregroundStyle(.red)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityElement(children: .combine)
                    }
                }
                .padding(.horizontal, 24)

                if role == .admin {
                    Text("Admin note: codes you create are linked on submit.")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                }

                Spacer()

                // Footer — the "vault" is permanent; no escape.
                Text("The House is patient. The House is watching.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .padding(.bottom, 40)
            }
            .padding(.horizontal, 0)
        }
        .onAppear {
            // Pre-fill the code from a Universal Link if
            // `pendingInvite` is set. The user just taps Unlock.
            if code.isEmpty, let pending = appState.pendingInvite {
                code = pending.code
            }
            // Auto-focus the field if no pre-fill, so the
            // keyboard is ready for the user to type.
            if appState.pendingInvite == nil {
                codeFieldFocused = true
            }
        }
    }

    private func submit() {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        // Pass nil if the field is empty so AppState uses the
        // pendingInvite path instead of trying to validate ""
        Task {
            await appState.completeVaultUnlock(code: trimmed.isEmpty ? nil : trimmed)
        }
    }
}

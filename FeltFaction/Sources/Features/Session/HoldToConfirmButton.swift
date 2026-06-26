import SwiftUI

/// `HoldToConfirmButton` — the deliberate-tap primitive.
///
/// Used for any action whose weight should be felt, not flicked:
/// the loan-at-zero offer (Beat 3), the post-session cashout
/// finalize (Beat 4), the season-end award destruction
/// confirmation, etc. The plan (`MICRO_INTERACTIONS.md` Layer 2):
/// "Every effect earns its place. One signature moment per beat."
/// A hold-to-confirm *is* the signature moment — taking debt
/// should feel heavier than a tap, because the Phoenix redemption
/// arc only means something if the debt itself had gravity.
///
/// Mechanics:
/// - Press: the button fills over `holdDuration` (default 1.0s)
///   with `chipSettle` (Layer 0 codified house spring).
/// - Release early: the fill springs back. No haptic. No commit.
/// - Hold to completion: the fill resolves into the active color,
///   `cashConfirm` haptic fires, and `onConfirm` is called.
///
/// Tactile rationale: a tap is 100ms. A hold-to-confirm at 1.0s
/// is 10x longer. The user feels the weight of the decision in
/// the wrist. This is the only correct mechanic for actions
/// that should feel "expensive" — taps are too cheap, and
/// confirm-dialogs are sterile House-less copy.
struct HoldToConfirmButton: View {
    let title: String
    let confirmTitle: String
    let tint: Color
    let holdDuration: Double
    let hapticOnComplete: FeltHaptics.Pattern
    let onConfirm: () -> Void

    @State private var isPressing = false
    @State private var progress: Double = 0
    @State private var holdTask: Task<Void, Never>?

    init(
        title: String,
        confirmTitle: String? = nil,
        tint: Color = .gold,
        holdDuration: Double = 1.0,
        hapticOnComplete: FeltHaptics.Pattern = .cashConfirm,
        onConfirm: @escaping () -> Void
    ) {
        self.title = title
        self.confirmTitle = confirmTitle ?? "Hold to confirm"
        self.tint = tint
        self.holdDuration = holdDuration
        self.hapticOnComplete = hapticOnComplete
        self.onConfirm = onConfirm
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                // Background track — the "what would be filled."
                RoundedRectangle(cornerRadius: 12)
                    .fill(tint.opacity(0.15))

                // Progress fill — the "you're committing."
                RoundedRectangle(cornerRadius: 12)
                    .fill(tint.opacity(0.6))
                    .frame(width: geo.size.width * progress)
                    .animation(.linear(duration: 0.05), value: progress)

                // Label crossfades from idle → confirming as progress builds.
                HStack {
                    Spacer()
                    Text(isPressing ? confirmTitle : title)
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(tint)
                        .contentTransition(.opacity)
                    Spacer()
                }
            }
            .contentShape(Rectangle())
            // Tap-down starts the hold. Tap-up cancels (or commits).
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        guard !isPressing else { return }
                        startHold()
                    }
                    .onEnded { _ in
                        cancelHold()
                    }
            )
            // Accessibility: VoiceOver users can't hold. Expose
            // as a double-tap-to-confirm button with a "hold
            // required" hint.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(title). Hold to confirm.")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction {
                // VoiceOver fallback: tap-and-hold isn't possible
                // via .accessibilityAction; use a standard action
                // and let the user know the gesture was bypassed.
                FeltHaptics.shared.play(hapticOnComplete)
                onConfirm()
            }
        }
        .frame(height: 52)
    }

    private func startHold() {
        isPressing = true
        progress = 0
        // `linear` for the fill itself — the user should feel the
        // bar climbing at a constant rate, not a spring (springs
        // make the hold feel optional). The `chipSettle` lives
        // on the *label crossfade* and on the final *snap* —
        // those are the moments that should feel weighted.
        holdTask?.cancel()
        holdTask = Task { @MainActor in
            let steps = 30
            let stepInterval = holdDuration / Double(steps)
            for step in 1...steps {
                try? await Task.sleep(nanoseconds: UInt64(stepInterval * 1_000_000_000))
                guard !Task.isCancelled else { return }
                progress = Double(step) / Double(steps)
            }
            // Hold completed — fire haptic + commit.
            isPressing = false
            progress = 1.0
            FeltHaptics.shared.play(hapticOnComplete)
            onConfirm()
        }
    }

    private func cancelHold() {
        guard isPressing else { return }
        holdTask?.cancel()
        isPressing = false
        // Snap back. `chipSettle` here makes the cancel feel
        // like the chips were nearly dispensed and then
        // withdrawn — not a sterile jump.
        withAnimation(FeltMotion.chipSettle) {
            progress = 0
        }
    }
}
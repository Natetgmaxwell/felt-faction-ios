import CoreHaptics
import SwiftUI
import UIKit

/// `FeltHaptics` — The House's tactile vocabulary.
///
/// The plan (`MICRO_INTERACTIONS.md` Layer 0) commits the product to
/// a *named-pattern* haptic API rather than raw `UIImpactFeedbackGenerator`
/// intensities. Each name maps to a real value change in the economy
/// (money moved, debt taken, a goal drawn closer). Decorative buzzing
/// is not in the vocabulary — haptics that don't correspond to a real
/// event train users to ignore feedback.
///
/// `CHHapticEngine` (Core Haptics) is preferred because it gives us
/// temporal shaping (continuous events with dynamic parameters, multi-
/// event sequences, intensity curves) that the old `UIFeedbackGenerator`
/// family can't express. Devices without a Taptic Engine (simulator,
/// older iPads) get a graceful no-op via `UIFeedbackGenerator` fallbacks
/// where available — never a crash.
///
/// The win/loss asymmetry is non-negotiable: `cashConfirm` and `bust`
/// are intentionally physically distinct so a player can read the
/// outcome blind. Don't make them confusable.
@MainActor
final class FeltHaptics {
    static let shared = FeltHaptics()

    // MARK: - Pattern names
    //
    // Every public surface in the app goes through one of these names.
    // Adding a new name is a product decision (what new economy event
    // does it represent?), not a UI one. If you can't name a real value
    // change, don't add a haptic for it.

    enum Pattern: String, CaseIterable {
        /// Single light tap. Dialing an amount, selecting a denomination.
        /// Fires often; must be subtle enough not to fatigue.
        case tick
        /// Rising burst of ticks. Seat claimed, chips added to the hand.
        /// The "I am in the room" beat.
        case chipStack
        /// Heavy, clean thunk. Buy-in committed, positive settle,
        /// vision result confirmed. Value has landed.
        case cashConfirm
        /// Ominous double-low pulse. The Bank offers credit at zero.
        /// Friction is the product here — discomfort, not delight.
        case loanWarning
        /// Sharp drop-off. Negative settle, insufficient funds, denial.
        /// Must be physically distinct from `cashConfirm` — asymmetry is
        /// the rule.
        case bust
        /// Long crescendo. Loan repaid in full, Phoenix reached.
        /// The rarest beat in the vocabulary; the only one that builds.
        case phoenixRise
    }

    // MARK: - Engine lifecycle
    //
    // The Core Haptics engine is lazy-initialized on first play, then
    // reset on app foreground (battery / focus loss can stall it).
    // We tolerate device-without-Taptic-Engine by short-circuiting all
    // `play(_:)` calls on `isSupported == false`.

    private var engine: CHHapticEngine?
    // CHHapticEngine has no `isRunning` property, so we track started
    // state ourselves: set true after a successful `start()`, cleared by
    // the stopped handler (and on a failed restart). Lets `ensureEngine`
    // reuse a live engine and rebuild a stalled one.
    private var isStarted = false
    private let supportsHaptics: Bool

    private init() {
        self.supportsHaptics = CHHapticEngine.capabilitiesForHardware().supportsHaptics
    }

    private func ensureEngine() -> CHHapticEngine? {
        guard supportsHaptics else { return nil }
        if let engine, isStarted { return engine }

        do {
            let engine = try CHHapticEngine()
            // Reset on app foreground — the engine can stall across
            // backgrounding / AudioSession interruptions.
            engine.resetHandler = { [weak self] in
                self?.restartEngine()
            }
            engine.stoppedHandler = { [weak self] _ in
                self?.engine = nil
                self?.isStarted = false
            }
            try engine.start()
            self.engine = engine
            self.isStarted = true
            return engine
        } catch {
            // Engine failed to start (busy hardware, audio session
            // conflict). Drop the haptic silently — never block the
            // user-visible action on a tactile flourish.
            self.isStarted = false
            return nil
        }
    }

    private func restartEngine() {
        do {
            try engine?.start()
            self.isStarted = true
        } catch {
            self.engine = nil
            self.isStarted = false
        }
    }

    // MARK: - Public play API

    /// Play a named pattern at unit intensity. The default entry point
    /// for most call sites — e.g., `FeltHaptics.shared.play(.tick)`.
    func play(_ pattern: Pattern) {
        play(pattern, intensityScale: 1.0)
    }

    /// Play a named pattern with magnitude-scaled intensity. Reserved
    /// for the settlement reveal (Beat 5) where a `+12 CC` win and a
    /// `+1200 CC` win should feel physically different. The scale
    /// is clamped to `[0.4, 1.5]` — below 0.4 the haptic is
    /// imperceptible, above 1.5 the Taptic Engine clips.
    func play(_ pattern: Pattern, intensityScale: Double) {
        let clamped = min(1.5, max(0.4, intensityScale))

        // Always try the rich Core Haptics path first when supported.
        if supportsHaptics, let engine = ensureEngine() {
            do {
                let chPattern = try makeCHHapticPattern(for: pattern, intensityScale: Float(clamped))
                let player = try engine.makePlayer(with: chPattern)
                try player.start(atTime: 0)
                return
            } catch {
                // Fall through to the UIFeedbackGenerator fallback.
            }
        }

        playFallback(for: pattern, intensityScale: clamped)
    }

    // MARK: - Core Haptics pattern construction
    //
    // The pattern parameters below are the *house* tactile vocabulary.
    // Tuned for the iPhone Taptic Engine (which has a sharp attack and
    // a fast decay). Other engines (trackpads, game controllers) will
    // produce something close but not identical — fine for our purposes.

    private func makeCHHapticPattern(
        for pattern: Pattern,
        intensityScale: Float
    ) throws -> CHHapticPattern {
        switch pattern {
        case .tick:
            return try CHHapticPattern(events: [
                CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.35 * intensityScale),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.6)
                    ],
                    relativeTime: 0
                )
            ], parameters: [])

        case .chipStack:
            // Rising burst: three taps at increasing intensity over ~150ms.
            // The "I am in the room" beat — affirming but not celebratory.
            return try CHHapticPattern(events: [
                CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.45 * intensityScale),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.5)
                    ],
                    relativeTime: 0.00),
                CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.65 * intensityScale),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.5)
                    ],
                    relativeTime: 0.05),
                CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.85 * intensityScale),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.5)
                    ],
                    relativeTime: 0.10)
            ], parameters: [])

        case .cashConfirm:
            // Heavy, clean thunk. Single transient, low sharpness
            // (a "thud" not a "tick"). The win moment — a die landing
            // on the felt.
            return try CHHapticPattern(events: [
                CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.95 * intensityScale),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.25)
                    ],
                    relativeTime: 0)
            ], parameters: [])

        case .loanWarning:
            // Ominous double-low pulse. Two soft, *low-sharpness*
            // events spaced 120ms apart. The low sharpness is critical
            // — sharp + soft would read as a tap, not a warning.
            return try CHHapticPattern(events: [
                CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.7 * intensityScale),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.15)
                    ],
                    relativeTime: 0.00),
                CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.85 * intensityScale),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.15)
                    ],
                    relativeTime: 0.12)
            ], parameters: [])

        case .bust:
            // Sharp drop-off. A transient (the loss hitting) followed
            // by a *descending* continuous event — the value falling
            // away. The asymmetry with `cashConfirm` is the point: a
            // win lands (low sharpness, single thunk); a loss drops
            // (medium sharpness, descending tail).
            return try CHHapticPattern(events: [
                CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.9 * intensityScale),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.7)
                    ],
                    relativeTime: 0.00),
                CHHapticEvent(
                    eventType: .hapticContinuous,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.6 * intensityScale),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.5),
                        CHHapticEventParameter(parameterID: .attackTime, value: 0.0),
                        CHHapticEventParameter(parameterID: .decayTime, value: 0.25),
                        CHHapticEventParameter(parameterID: .sustained, value: 0)
                    ],
                    relativeTime: 0.02,
                    duration: 0.35)
            ], parameters: [])

        case .phoenixRise:
            // Long crescendo — the only building beat in the vocabulary.
            // Three events at increasing intensity over 600ms, ending on
            // a clean transient. The Phoenix only matters because this
            // moment had gravity.
            return try CHHapticPattern(events: [
                CHHapticEvent(
                    eventType: .hapticContinuous,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.3 * intensityScale),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.3),
                        CHHapticEventParameter(parameterID: .attackTime, value: 0.0),
                        CHHapticEventParameter(parameterID: .decayTime, value: 0.05)
                    ],
                    relativeTime: 0.00,
                    duration: 0.20),
                CHHapticEvent(
                    eventType: .hapticContinuous,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.65 * intensityScale),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.3),
                        CHHapticEventParameter(parameterID: .attackTime, value: 0.0),
                        CHHapticEventParameter(parameterID: .decayTime, value: 0.05)
                    ],
                    relativeTime: 0.20,
                    duration: 0.20),
                CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 1.0 * intensityScale),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.4)
                    ],
                    relativeTime: 0.45)
            ], parameters: [])
        }
    }

    // MARK: - UIFeedbackGenerator fallback
    //
    // Used when Core Haptics isn't available (simulator, unsupported
    // device) or when the engine fails to start. Lower fidelity but
    // better than silence — every beat still maps to *some* feedback
    // so the design intent is preserved across devices.

    private func playFallback(for pattern: Pattern, intensityScale: Double) {
        switch pattern {
        case .tick:
            UISelectionFeedbackGenerator().selectionChanged()
        case .chipStack:
            // UIFeedbackGenerator can't sequence — fire the strongest
            // single beat. The user gets "I am in the room" without the
            // rising texture.
            UIImpactFeedbackGenerator(style: .medium).impactOccurred(intensity: CGFloat(intensityScale))
        case .cashConfirm:
            UIImpactFeedbackGenerator(style: .heavy).impactOccurred(intensity: CGFloat(intensityScale))
        case .loanWarning:
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
        case .bust:
            UINotificationFeedbackGenerator().notificationOccurred(.error)
        case .phoenixRise:
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        }
    }

    // MARK: - Magnitude scaling helpers
    //
    // The plan calls for `cashConfirm` and `bust` to scale with the
    // magnitude of the settlement. The curve below is logarithmic —
    // a +12 CC win feels roughly proportional to a +120 CC win, not
    // 100x softer. The result is a *curve*, not a linear map, so the
    // haptic always feels earned but never overwhelming.

    /// Map a settlement CC value to an intensity scale in `[0.4, 1.5]`.
    /// Used by the settlement reveal (Beat 5) to make a small win and
    /// a big win feel physically different.
    ///
    /// - Parameter cc: The signed CC value of the settlement (positive
    ///   for a win, negative for a loss). Magnitude is what matters,
    ///   so callers should pass `abs(value)` for either direction.
    static func intensityScale(forMagnitudeCC cc: Int) -> Double {
        let magnitude = max(1, Double(abs(cc)))
        // log10(1)=0 → 0.55 (just above the floor). log10(100)=2 → 1.05.
        // log10(1000)=3 → 1.27. The curve flattens so 10k CC wins don't
        // feel 100x stronger than 100 CC wins.
        let raw = 0.55 + 0.25 * log10(magnitude)
        return min(1.5, max(0.4, raw))
    }
}

// MARK: - SwiftUI sugar

/// Drop-in view modifier for the common "fire a haptic on tap" case.
/// Keeps call sites short without hiding the pattern name — readers
/// still see which beat they're triggering.
extension View {
    /// Fire the named haptic when this view is tapped. For richer
    /// behavior (magnitude-scaled, conditional) use
    /// `FeltHaptics.shared.play(...)` directly in the action closure.
    func feltHapticOnTap(_ pattern: FeltHaptics.Pattern) -> some View {
        simultaneousGesture(
            TapGesture().onEnded {
                FeltHaptics.shared.play(pattern)
            }
        )
    }
}
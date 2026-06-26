import SwiftUI

/// `FeltMotion` — The House's motion vocabulary.
///
/// The plan (`MICRO_INTERACTIONS.md` Layer 0) commits the product to
/// a *named-spring* motion API and a universal counter transition so
/// money always animates the same way. Scattered `.spring(...)` calls
/// are a symptom of a missing system — the same beat (a value landing)
/// should produce the same curve in every view.
///
/// The two non-negotiable rules (from the plan):
/// 1. **Restraint over delight.** Tight springs, no bounce, no
///    confetti. The reward is precision and weight.
/// 2. **Every effect earns its place.** One signature moment per beat,
///    not five. Decoration dilutes; weight compounds.
///
/// The `chipSettle` curve below is the house standard. The two
/// pre-existing springs in the codebase (`response: 0.3, damping: 0.6`
/// in buy-in/settle; `response: 0.5, damping: 0.55` in standings)
/// average to `response: 0.35, damping: 0.6` — the plan calls this
/// out as the codified house spring. New code should reach for
/// `chipSettle` rather than reinventing the curve.
enum FeltMotion {
    /// The standard "value landed" spring. Codified per the plan.
    /// Use everywhere a CC value, a counter, or a confirm button
    /// resolves into place.
    static let chipSettle: Animation = .spring(response: 0.35, dampingFraction: 0.6)

    /// The softer standings spring. Reserved for rankings / leaderboard
    /// movement where a longer swing is appropriate (the data is more
    /// about position than transaction).
    static let standingsShift: Animation = .spring(response: 0.5, dampingFraction: 0.55)

    /// The snappy buy-in spring. Used by the buy-in form's
    /// `withAnimation` calls — short and decisive, the user just
    /// committed money.
    static let buyInConfirm: Animation = .spring(response: 0.3, dampingFraction: 0.6)
}

// MARK: - Universal CC counter transition
//
// Every CC value in the app should animate the same way: a numeric
// roll-up (or roll-down) using `.contentTransition(.numericText())`
// driven by `chipSettle`. This is the visual half of "money moves
// like a physical chip" — the number changing should feel like the
// digit physically shifting, not a hard cut.

extension Text {
    /// Apply the house counter transition to a numeric Text view.
    /// Pair with `.animation(FeltMotion.chipSettle, value: <value>)`
    /// on the parent so the roll fires when the value changes.
    ///
    /// Usage:
    /// ```swift
    /// Text("\(netWorth)")
    ///     .feltCCCounter()
    ///     .animation(FeltMotion.chipSettle, value: netWorth)
    /// ```
    func feltCCCounter() -> some View {
        self
            // SwiftUI's numericText transition auto-sizes the slot for
            // the incoming digit count. No placeholder hint needed —
            // over-specifying it (e.g. via .count on the Text) makes
            // the transition jumpy when the value goes from 99 → 100.
            .contentTransition(.numericText())
            .font(.system(.body, design: .monospaced))
    }
}

// MARK: - Press-scale button style
//
// The `claimButton` style in `BriefingView` already does this for
// one button. The plan generalizes it (Beat 1: "the chair fills
// with a gold settle") — any seat/confirm control in the app
// should share the press-scale + haptic combo. Codify it here so
// the pattern is one import, not duplicated per-view.

/// House-standard press-scale button. 0.96x on press, animates
/// back over `chipSettle`. Pair with `.feltHapticOnTap(.chipStack)`
/// (or another named pattern) on the same view for the full beat.
///
/// Why a separate style rather than the SwiftUI `ButtonStyle` API:
/// the existing `claimButton` in `BriefingView` is hand-rolled and
/// we'd rather not break that contract in v0.1. This style is the
/// canonical version for *new* buttons; refactoring the existing
/// claim button is a separate, smaller change.
struct FeltPressButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1.0)
            .animation(FeltMotion.chipSettle, value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == FeltPressButtonStyle {
    /// Convenience accessor — `.buttonStyle(.feltPress)`.
    static var feltPress: FeltPressButtonStyle { FeltPressButtonStyle() }
}
import SwiftUI

/// `FeltyDenialBanner` — friction-as-character, view-level surface.
///
/// Plan Layer 2 (`MICRO_INTERACTIONS.md`): "Failed RSVP,
/// insufficient funds, the no-show tax: in-character wry copy +
/// a soft `bust` haptic, never a sterile system alert. Every
/// refusal is a House moment."
///
/// A small inline banner that surfaces a Felty-voiced refusal
/// inline at the point of denial (in a form, on a button press,
/// over a section that just got rejected). The banner:
///
/// 1. Renders the Felty message in a sharp, restrained card —
///    not a system alert, not a toast. A House moment.
/// 2. Fires the appropriate haptic on appear:
///    - `.bust` for most denials (the asymmetric loss-class
///      pattern from the plan)
///    - `.loanWarning` for the insufficient-funds case, which
///      routes forward to The Bank's offer
/// 3. Auto-dismisses after a few seconds (the user shouldn't
///    have to dismiss Felty), unless an explicit dismiss
///    handler is wired (e.g. when the user has to make a
///    choice — decline the offer, retry the RSVP, etc).
///
/// This view is *the* surface for Layer 2 in v0.1. The plan
/// asks for it to be used at "every refusal point" in the app;
/// the obvious insertion points in the existing code are:
///
///   - `BuyInView`'s `lastError` path (insufficient net worth)
///   - `BriefingView`'s RSVP failure path
///   - The admin remove-claim dialog (no-show tax copy)
///   - Future: settlement disputes, season boundary failures
///
/// Each of those surfaces should render this banner instead of
/// (or in addition to) a `Text(error).foregroundStyle(.red)`
/// line. The visual + haptic upgrade is the entire Layer 2
/// commitment: never a sterile system alert.
struct FeltyDenialBanner: View {
    let message: String
    let kind: Kind
    let onDismiss: (() -> Void)?

    /// The denial categories — each picks its own haptic.
    /// `.insufficientFunds` routes to the Bank (`loanWarning`),
    /// everything else is a flat refusal (`bust`).
    enum Kind {
        /// A standard refusal. Soft `bust` haptic — the
        /// asymmetric loss-class pattern from
        /// `MICRO_INTERACTIONS.md`. The user feels the
        /// denial in the wrist, but it doesn't punish.
        case refusal
        /// The user tried to play without enough chips.
        /// Routes forward to The Bank's offer — `loanWarning`,
        /// not `bust`. Per the plan: this denial is the
        /// gateway to the loan flow, not a closed door.
        case insufficientFunds
        /// No-show tax applied. Slightly softer than `bust`
        /// (the user didn't really *do* anything wrong — they
        /// just didn't show). Still a denial.
        case noShowTax
    }

    @State private var visible = false
    @State private var dismissTask: Task<Void, Never>?

    init(message: String, kind: Kind = .refusal, autoDismissAfter seconds: Double = 4.5, onDismiss: (() -> Void)? = nil) {
        self.message = message
        self.kind = kind
        self.onDismiss = onDismiss
        // If no dismiss handler is wired, auto-dismiss after
        // `seconds`. If the user has to make a choice, the
        // caller provides `onDismiss` and the banner stays
        // until they tap.
        self._dismissTask = State(initialValue: nil)
        self.autoDismissInterval = onDismiss == nil ? seconds : 0
    }

    private let autoDismissInterval: Double

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            // Icon — a small Felty seal. Not a system exclamation
            // mark; the icon says "this is a House message,"
            // not "the OS is warning you."
            Image(systemName: iconName)
                .font(.callout)
                .foregroundStyle(iconTint)
                .padding(.top, 2)

            Text(message)
                .font(.callout)
                .foregroundStyle(.primary)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 4)

            // Dismiss chevron — only shown when there's an
            // explicit dismiss handler. Auto-dismiss banners
            // hide the chevron so the user isn't tempted to
            // tap something that's about to disappear anyway.
            if onDismiss != nil {
                Button {
                    onDismiss?()
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(6)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss")
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(backgroundTint.opacity(0.18))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(iconTint.opacity(0.4), lineWidth: 0.5)
                )
        )
        // The card itself fades + slides down slightly on
        // appear so the banner reads as arriving from the
        // House, not popping in.
        .opacity(visible ? 1 : 0)
        .offset(y: visible ? 0 : -8)
        .animation(FeltMotion.chipSettle, value: visible)
        .onAppear {
            visible = true
            // Fire the haptic on appear. The plan's asymmetry
            // rule: `bust` for denials, `loanWarning` for
            // insufficient-funds. Picking the right one here
            // is the entire Layer 2 commitment.
            switch kind {
            case .refusal, .noShowTax:
                FeltHaptics.shared.play(.bust)
            case .insufficientFunds:
                FeltHaptics.shared.play(.loanWarning)
            }
            // Auto-dismiss. `Task.sleep` rather than a Timer
            // so the task is cancellable when the view
            // disappears (e.g. user navigates away before
            // the timer fires).
            if autoDismissInterval > 0 {
                dismissTask = Task { @MainActor in
                    try? await Task.sleep(nanoseconds: UInt64(autoDismissInterval * 1_000_000_000))
                    guard !Task.isCancelled else { return }
                    withAnimation(FeltMotion.chipSettle) {
                        visible = false
                    }
                }
            }
        }
        .onDisappear {
            dismissTask?.cancel()
        }
    }

    private var iconName: String {
        switch kind {
        case .refusal: return "seal.fill"
        case .insufficientFunds: return "building.columns.fill"
        case .noShowTax: return "person.crop.circle.badge.xmark"
        }
    }

    private var iconTint: Color {
        switch kind {
        case .refusal: return .red
        case .insufficientFunds: return .gold
        case .noShowTax: return .orange
        }
    }

    private var backgroundTint: Color {
        iconTint
    }
}

// MARK: - Convenience extensions
//
// Most call sites want to drop the banner inline next to a
// button or form field. These extensions make the common
// shapes one-liners without forcing every call site to
// construct the message themselves.

extension FeltyDenialBanner {
    /// Insufficient working hand. Surfaces the loan offer
    /// forward path inside the refusal copy itself.
    static func insufficientFunds(amountNeeded: Int, workingHand: Int, onDismiss: (() -> Void)? = nil) -> FeltyDenialBanner {
        FeltyDenialBanner(
            message: FeltyMessage.insufficientFunds(amountNeeded: amountNeeded, workingHand: workingHand).render(),
            kind: .insufficientFunds,
            onDismiss: onDismiss
        )
    }

    /// RSVP failed — flat refusal, includes the reason.
    static func rsvpFailed(reason: String, onDismiss: (() -> Void)? = nil) -> FeltyDenialBanner {
        FeltyDenialBanner(
            message: FeltyMessage.rsvpFailed(reason: reason).render(),
            kind: .refusal,
            onDismiss: onDismiss
        )
    }

    /// No-show tax applied. Slightly softer refusal — the
    /// user didn't *do* anything wrong, they just didn't
    /// show up. The House charges the tax anyway.
    static func noShowTax(amount: Int, onDismiss: (() -> Void)? = nil) -> FeltyDenialBanner {
        FeltyDenialBanner(
            message: FeltyMessage.noShowTax(amount: amount).render(),
            kind: .noShowTax,
            onDismiss: onDismiss
        )
    }
}
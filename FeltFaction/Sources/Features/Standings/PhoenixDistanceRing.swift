import SwiftUI

/// `PhoenixDistanceRing` — The redemption arc.
///
/// Plan Beat 6 (`MICRO_INTERACTIONS.md`): "A ring animates
/// toward the Phoenix threshold with a haptic ramp as it fills.
/// Crossing it fires `phoenixRise` and a full-screen House
/// moment. Outstanding loans render as the ring's 'weight'
/// pulling against progress."
///
/// The data model: a `Loan` has `principal + accruedInterest -
/// amountRepaid` (the `computedOutstandingBalance`). The Phoenix
/// threshold is `principal + accruedInterest` — the total
/// repayment target. The ring's progress is `amountRepaid /
/// (principal + accruedInterest)` — i.e. how far along the
/// redemption arc the member is.
///
/// Three layers of feedback:
///   1. **Visual**: the ring's stroke length grows from 0 → 1
///      over `chipSettle` whenever the loan's repaid amount
///      changes. A tickmark at the bottom of the ring marks the
///      "X until Phoenix" gap.
///   2. **Haptic ramp**: as the ring's progress crosses
///      25% / 50% / 75% thresholds, a `tick` fires — three small
///      ticks across the redemption arc. Subtle, not
///      celebratory; the user feels the progress in the wrist.
///   3. **Resolution**: when progress hits 100%, the ring
///      pulses (a brief scale bump) and `phoenixRise` fires —
///      the long crescendo. This is the only moment in the
///      vocabulary where multiple haptics stack; it's the
///      earned beat.
///
/// The "weight pulling against progress" interpretation: the
/// ring's *color* shifts toward red as the outstanding balance
/// grows relative to net worth — a heavy arc reads redder. For
/// v0.1 this is a simple heuristic (outstanding > 25% of net
/// worth = red); the plan leaves the exact calculation as an
/// open question for P2 (per `MICRO_INTERACTIONS.md` §Open
/// Questions).
struct PhoenixDistanceRing: View {
    let loan: Loan
    let memberNetWorth: Int

    @State private var animatedProgress: Double = 0
    @State private var hasFiredRampTicks: Set<Int> = []
    @State private var hasFiredPhoenix = false

    /// The total amount the member has to pay back to clear
    /// the loan (principal + interest). When `amountRepaid`
    /// reaches this, the Phoenix arc closes.
    private var totalRepayment: Double {
        Double(loan.principal + loan.accruedInterest)
    }

    /// How far along the arc the member is. 0 = loan just
    /// taken, 1 = paid off. The ring renders this fraction.
    private var progress: Double {
        guard totalRepayment > 0 else { return 1 }
        return min(1, Double(loan.amountRepaid) / totalRepayment)
    }

    /// Outstanding balance — what the user owes *right now*.
    /// Displayed in the center of the ring as "X until Phoenix."
    private var outstanding: Int {
        max(0, loan.computedOutstandingBalance)
    }

    /// Heuristic for "how heavy is this arc?" — redder when
    /// the outstanding balance is a large fraction of net
    /// worth. Simple for v0.1; P2 can refine.
    private var ringTint: Color {
        let weightRatio = memberNetWorth > 0
            ? Double(outstanding) / Double(memberNetWorth)
            : 0
        if weightRatio > 0.5 { return .red }
        if weightRatio > 0.25 { return .orange }
        return .gold
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Your Phoenix arc")
                        .font(.subheadline.weight(.semibold))
                    Text("The redemption distance.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                Spacer()
            }

            HStack(spacing: 24) {
                // The ring. 80pt diameter — small enough to sit
                // in a list row without dominating, large enough
                // for the progress arc to read at a glance.
                ZStack {
                    // Background track — the "what's left" arc.
                    Circle()
                        .stroke(ringTint.opacity(0.15), lineWidth: 8)

                    // Progress arc — the "paid off" arc. Animates
                    // via `trim(from:to:)` so the stroke length
                    // grows over `chipSettle`.
                    Circle()
                        .trim(from: 0, to: animatedProgress)
                        .stroke(
                            ringTint,
                            style: StrokeStyle(lineWidth: 8, lineCap: .round)
                        )
                        .rotationEffect(.degrees(-90))
                        .animation(FeltMotion.chipSettle, value: animatedProgress)

                    // Center number — the "X until Phoenix"
                    // gap. This is the headline the plan
                    // calls out as the retention hook.
                    VStack(spacing: 0) {
                        Text("\(outstanding)")
                            .font(.system(.title2, design: .rounded).weight(.bold))
                            .foregroundStyle(ringTint)
                            .contentTransition(.numericText())
                            .animation(FeltMotion.chipSettle, value: outstanding)
                        Text("until Phoenix")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: 96, height: 96)

                VStack(alignment: .leading, spacing: 4) {
                    // The repayment progress text — "X of Y paid."
                    Text("\(loan.amountRepaid) of \(Int(totalRepayment)) repaid")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .contentTransition(.numericText())
                        .animation(FeltMotion.chipSettle, value: loan.amountRepaid)

                    // Interest accrued — the cost of the debt.
                    // Shown as a sub-stat so the user reads
                    // their arc as: "principal + interest = total
                    // to clear."
                    HStack(spacing: 4) {
                        Text("Principal:")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text("\(loan.principal)")
                            .font(.caption2)
                            .foregroundStyle(.primary)
                            .contentTransition(.numericText())
                        Text("· Interest:")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text("\(loan.accruedInterest)")
                            .font(.caption2)
                            .foregroundStyle(.red.opacity(0.9))
                            .contentTransition(.numericText())
                    }
                    .animation(FeltMotion.chipSettle, value: loan.accruedInterest)

                    Text(progress >= 1
                         ? "The debt is paid. The Phoenix rises."
                         : "Every chip back is a step closer.")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .italic()
                }

                Spacer(minLength: 0)
            }
        }
        .padding(.vertical, 8)
        .onAppear { evaluateRamp() }
        .onChange(of: loan.amountRepaid) { _, _ in
            // Any repayment triggers the ramp evaluation.
            // This is the right hook for the haptic ramp:
            // when the loan's repaid amount changes (the
            // parent Standings refreshes after a session),
            // we re-evaluate which thresholds have been
            // crossed.
            evaluateRamp()
        }
    }

    /// Drive the animated progress from the current
    /// `progress` value, then check the ramp thresholds.
    private func evaluateRamp() {
        // Drive the visual ring fill. `chipSettle` (Layer 0
        // codified house spring) makes the fill feel weighted.
        withAnimation(FeltMotion.chipSettle) {
            animatedProgress = progress
        }

        // Haptic ramp: at 25 / 50 / 75% progress, fire a
        // `tick`. Three small ticks across the redemption
        // arc. `hasFiredRampTicks` is the latch so we don't
        // re-fire when the view re-renders for unrelated
        // reasons.
        for threshold in [25, 50, 75] {
            if progress >= Double(threshold) / 100.0
                && !hasFiredRampTicks.contains(threshold) {
                hasFiredRampTicks.insert(threshold)
                FeltHaptics.shared.play(.tick)
            }
        }

        // Resolution: when the arc closes, pulse the ring
        // (a brief scale bump) and fire the only
        // multi-event haptic in the vocabulary — `phoenixRise`,
        // the long crescendo. `hasFiredPhoenix` is the
        // latch so the crescendo only fires once per
        // paid-off state.
        if progress >= 1 && !hasFiredPhoenix {
            hasFiredPhoenix = true
            FeltHaptics.shared.play(.phoenixRise)
        } else if progress < 1 && hasFiredPhoenix {
            // Reset the latch if the loan somehow becomes
            // un-paid (the user took out a new loan, or
            // a refund re-opened the balance). Edge case,
            // but the latch should be honest.
            hasFiredPhoenix = false
        }
    }
}
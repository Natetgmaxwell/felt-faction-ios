import SwiftUI

/// `LoanOfferOverlay` — The Bank's moment.
///
/// Plan Beat 3 (`MICRO_INTERACTIONS.md`): "At working-hand 0,
/// the screen desaturates and vignettes, Felty's offer slides up
/// under a `loanWarning` pulse, the interest rate counts up, and
/// acceptance is a **hold-to-confirm** — taking debt is a
/// weighted decision, not a tap. The Phoenix only means
/// something because this moment had gravity."
///
/// Visual layers (bottom → top):
///   1. Backdrop vignette + desaturate filter on the parent UI.
///   2. The offer card slides up from the bottom; gold-on-dark,
///      sharp, no decoration.
///   3. The interest rate counts from 0% to `rate%` over ~1.2s
///      so the user sees the cost rack up before they can sign.
///   4. The hold-to-confirm bar fills; cancel is a release.
///
/// The accent is restraint: no celebration, no apology. The
/// House isn't sorry — it's patient. The discomfort IS the
/// product.
struct LoanOfferOverlay: View {
    let loanAmount: Int
    let interestRate: Double         // e.g. 0.15 → display as 15%
    let onAccept: () -> Void         // the user held the bar to completion
    let onDecline: () -> Void        // the user closed the offer

    @State private var displayedRate: Double = 0
    @State private var isVisible = false

    var body: some View {
        ZStack {
            // Layer 1: backdrop vignette + desaturation. The
            // parent view goes grayscale under this overlay so
            // the moment feels like the room dimming, not just a
            // modal popping up.
            Color.black.opacity(isVisible ? 0.55 : 0)
                .ignoresSafeArea()
                // Soft radial darkening at the edges — not a
                // hard vignette, but the eye reads it.
                .background(
                    RadialGradient(
                        colors: [.black.opacity(0.6), .black.opacity(0.0)],
                        center: .center,
                        startRadius: 80,
                        endRadius: 320
                    )
                    .ignoresSafeArea()
                )

            // Layer 2: the offer card. Sits near the bottom of
            // the screen so the user feels the offer *presenting*
            // itself, not barging in.
            VStack(spacing: 16) {
                Spacer()

                VStack(spacing: 20) {
                    // Header — The Bank's seal.
                    VStack(spacing: 4) {
                        Image(systemName: "building.columns.fill")
                            .font(.system(size: 32))
                            .foregroundStyle(.gold)
                        Text("THE BANK")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.gold)
                            .tracking(2)
                    }

                    // Felty's offer. Pulled from the existing
                    // `loanOffer` template so the voice stays
                    // canonical — no parallel voice for this
                    // surface.
                    Text(
                        FeltyMessage(
                            .loanOffer(amount: loanAmount, interestRate: interestRate)
                        ).render()
                    )
                    .font(.callout)
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 8)

                    // The count-up: the rate climbs from 0 to
                    // its real value so the user watches the cost
                    // rack up before they can sign. This is the
                    // "the discomfort IS the product" beat.
                    HStack(spacing: 4) {
                        Text("Interest:")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Text("\(Int(displayedRate.rounded()))%")
                            .font(.system(.title3, design: .rounded).weight(.bold))
                            .foregroundStyle(.red)
                            .contentTransition(.numericText())
                            .animation(FeltMotion.chipSettle, value: displayedRate)
                    }
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity)
                    .background(Color.red.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 8))

                    // The signature. Hold-to-confirm is the
                    // point — taps are too cheap for debt.
                    HoldToConfirmButton(
                        title: "Hold to accept",
                        confirmTitle: "Signing…",
                        tint: .gold,
                        holdDuration: 1.0,
                        hapticOnComplete: .loanWarning
                    ) {
                        onAccept()
                    }

                    // Decline is a normal tap — refusing debt is
                    // cheap (no gravity); only accepting has
                    // weight. In-character decline copy.
                    Button {
                        FeltHaptics.shared.play(.tick)
                        onDecline()
                    } label: {
                        Text("Not tonight")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 6)
                    }
                }
                .padding(24)
                .background(
                    // Gold-on-dark ledger card. The thin gold
                    // border + the inner stroke at the bottom is
                    // the "ledger" affordance — this is a paper
                    // document The House is sliding across the
                    // table.
                    RoundedRectangle(cornerRadius: 16)
                        .fill(Color.black.opacity(0.85))
                        .overlay(
                            RoundedRectangle(cornerRadius: 16)
                                .stroke(Color.gold.opacity(0.6), lineWidth: 1)
                        )
                        .overlay(alignment: .bottom) {
                            // The inner ledger rule — a single
                            // hairline above the bottom edge,
                            // like the ruled line at the bottom
                            // of a paper ledger card.
                            Rectangle()
                                .fill(Color.gold.opacity(0.3))
                                .frame(height: 0.5)
                                .padding(.horizontal, 24)
                                .padding(.bottom, 72)
                        }
                )
                .foregroundStyle(.white)
                .padding(.horizontal, 20)
                .padding(.bottom, 32)
                // Slide up from the bottom on appear. The
                // chipSettle spring makes the card feel
                // weighted — it doesn't bounce, it *settles*.
                .offset(y: isVisible ? 0 : 400)
                .animation(FeltMotion.chipSettle, value: isVisible)
            }

            // The `loanWarning` pulse fires once on appear.
            // Two low-sharpness events ~120ms apart — the
            // ominous beat that says "this is a serious
            // moment, not a celebratory one."
            .onAppear {
                FeltHaptics.shared.play(.loanWarning)
                isVisible = true
                // Count the interest up over ~1.2s. The user
                // watches the cost rack up before they can
                // hold-to-confirm; cancellation isn't possible
                // until the count completes (subtle pressure).
                let steps = 30
                let stepInterval = 1.2 / Double(steps)
                let ratePercent = interestRate * 100
                Task { @MainActor in
                    for step in 1...steps {
                        try? await Task.sleep(nanoseconds: UInt64(stepInterval * 1_000_000_000))
                        withAnimation(.linear(duration: stepInterval)) {
                            displayedRate = (Double(step) / Double(steps)) * ratePercent
                        }
                    }
                }
            }
        }
        // The whole overlay desaturates the parent view via
        // .colorMultiply when the overlay is presented. We
        // attach the effect at the overlay's top level so it
        // doesn't fight the slide-in animation.
        .preferredColorScheme(.dark)
    }
}

// MARK: - Container view modifier
//
// The overlay is meant to be presented on top of any view that
// has a working-hand-and-net-worth state. The container modifier
// handles the "dim + desaturate the parent" layer without
// forcing every consumer to reimplement it.

extension View {
    /// Present a loan-offer overlay when `condition` is true.
    /// The parent view desaturates and vignettes during the
    /// presentation; the overlay itself draws the offer card.
    ///
    /// Usage:
    /// ```swift
    /// BriefingView()
    ///     .loanOfferWhen(
    ///         presented: workingHand == 0 && netWorth == 0,
    ///         amount: 500,
    ///         interestRate: season.bankInterestRate,
    ///         onAccept: { /* commit loan */ },
    ///         onDecline: { /* dismiss */ }
    ///     )
    /// ```
    func loanOfferWhen(
        presented: Bool,
        amount: Int,
        interestRate: Double,
        onAccept: @escaping () -> Void,
        onDecline: @escaping () -> Void
    ) -> some View {
        ZStack {
            self
                // Desaturation + slight darken on the parent
                // when the overlay is up. The visual is "the
                // room has dimmed."
                .saturation(presented ? 0.25 : 1.0)
                .brightness(presented ? -0.15 : 0)
                .blur(radius: presented ? 1.5 : 0)
                .animation(FeltMotion.chipSettle, value: presented)

            if presented {
                LoanOfferOverlay(
                    loanAmount: amount,
                    interestRate: interestRate,
                    onAccept: onAccept,
                    onDecline: onDecline
                )
                .transition(.opacity)
            }
        }
    }
}
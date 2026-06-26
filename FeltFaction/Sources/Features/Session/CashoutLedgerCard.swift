import SwiftUI

/// `CashoutLedgerCard` — the sealed receipt for the night's stack.
///
/// Plan Beat 4 (`MICRO_INTERACTIONS.md`): "The act of cashing out
/// IS the photo. The shutter is a sealing ritual: shutter haptic,
/// then the photo *stamps* into a ledger card like a wax seal.
/// Irreversibility is communicated through weight, not a confirm
/// dialog. The night is closed."
///
/// Visual: the captured chip-stack photo sits inside a paper-styled
/// ledger card. A thin gold rule above the bottom and a wax-seal
/// ring in the bottom-right corner mark it as a House document.
/// On first display the photo *stamps* in: starts oversized and
/// translucent, settles to its real size via `chipSettle`.
///
/// The seal doesn't *do* anything functional. It's a single
/// signature moment per the plan's "one effect per beat" rule —
/// the photo is already on its way to the vision API; the seal
/// is the user's read that this photo *commits* them to the
/// table's result.
struct CashoutLedgerCard: View {
    let image: UIImage
    let capturedAt: Date

    @State private var stampProgress: Double = 0   // 0..1; drives the stamp-in animation
    @State private var hasFiredShutterHaptic = false

    var body: some View {
        VStack(spacing: 8) {
            // The ledger card itself. The frame is paper-styled:
            // off-white card on a darker inset shadow, a thin gold
            // rule above the bottom edge, and the wax-seal mark in
            // the bottom-right corner. The night is closed.
            ZStack(alignment: .bottomTrailing) {
                VStack(spacing: 0) {
                    // The stamp — oversized + translucent at first,
                    // settles to the photo's real size via chipSettle.
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxHeight: 280)
                        .padding(.horizontal, 12)
                        .padding(.top, 12)
                        // The stamp-in: scale 1.15 → 1.0, opacity
                        // 0 → 1, both over `chipSettle`. The 15%
                        // overshoot mimics a physical stamp pressing
                        // down and being pulled back to flat.
                        .scaleEffect(1.0 + (1.0 - stampProgress) * 0.15)
                        .opacity(stampProgress)
                        .animation(FeltMotion.chipSettle, value: stampProgress)

                    Spacer(minLength: 8)

                    // The ledger rule — a single hairline gold
                    // line near the bottom of the card, like the
                    // ruled line at the foot of a paper receipt.
                    Rectangle()
                        .fill(Color.gold.opacity(0.4))
                        .frame(height: 0.5)
                        .padding(.horizontal, 12)
                }

                // The wax-seal mark. Static — once it's down,
                // it's down. Positioned bottom-right; the SF
                // symbol's gold tint matches the House palette.
                // This is the visual "closed" beat.
                Image(systemName: "seal.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(Color.gold)
                    .padding(8)
                    .background(
                        Circle()
                            .fill(Color.red.opacity(0.18))
                            .frame(width: 36, height: 36)
                    )
                    .padding(8)
                    .opacity(stampProgress)
                    .animation(FeltMotion.chipSettle.delay(0.15), value: stampProgress)
            }
            .background(
                // The paper-card background. Slightly off-white
                // (not pure white — pure white would feel sterile,
                // and Felty doesn't do sterile) with a subtle
                // border + shadow.
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color(.systemBackground))
                    .shadow(color: .black.opacity(0.35), radius: 4, y: 2)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color.gold.opacity(0.3), lineWidth: 0.5)
                    )
            )
            // The timestamp — "End of night: HH:mm." The
            // Felty-style footer reminds the user that this
            // is the moment the night is closed, not just a
            // photo upload.
            Text(captionText)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .tracking(0.5)
                .padding(.top, 2)
        }
        .onAppear {
            // Fire the shutter exactly once per capture. The
            // shutter haptic is the tactile start of the seal
            // ritual — it tells the wrist "the photo is in,
            // now the seal lands." Use `cashConfirm` (heavy,
            // clean thunk) — this is a value-locked moment.
            if !hasFiredShutterHaptic {
                hasFiredShutterHaptic = true
                FeltHaptics.shared.play(.cashConfirm)
            }
            // Drive the stamp-in from 0 → 1 over `chipSettle`.
            // The animation triggers as soon as the view appears
            // — i.e. when the user returns from the camera
            // sheet and the captured image first renders in
            // the form.
            stampProgress = 1.0
        }
    }

    private var captionText: String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return "End of night — \(formatter.string(from: capturedAt))"
    }
}
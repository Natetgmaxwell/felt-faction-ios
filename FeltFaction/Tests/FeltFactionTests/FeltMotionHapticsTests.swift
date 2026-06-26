import XCTest
@testable import FeltFaction

/// Tests for the Layer 0 motion/haptics vocabulary from
/// `MICRO_INTERACTIONS.md`. These tests guard the *contract* — the
/// named patterns and the magnitude curve — not the device-side
/// tactile output (Core Haptics can't be exercised in unit tests
/// without a real Taptic Engine; that's an integration-test concern).
///
/// A regression here is the system's tactile vocabulary breaking:
/// every chip action in the app routes through one of these names,
/// and the magnitude curve determines whether a +12 CC win feels
/// proportional to a +1200 CC win.
final class FeltMotionHapticsTests: XCTestCase {

    // MARK: - Pattern enum contract
    //
    // The pattern names are part of the public API. Renaming one is
    // a breaking change — the existing `UIImpactFeedbackGenerator`
    // call sites in BriefingView/BuyInView/CashoutView will be
    // refactored to reference these names by rawValue. Stable raw
    // values keep that refactor mechanical, not investigative.

    func testAllSixPatternsExist() {
        let all = FeltHaptics.Pattern.allCases
        XCTAssertEqual(all.count, 6, "Plan defines exactly 6 named patterns")
        XCTAssertTrue(all.contains(.tick))
        XCTAssertTrue(all.contains(.chipStack))
        XCTAssertTrue(all.contains(.cashConfirm))
        XCTAssertTrue(all.contains(.loanWarning))
        XCTAssertTrue(all.contains(.bust))
        XCTAssertTrue(all.contains(.phoenixRise))
    }

    func testPatternRawValuesAreStable() {
        // Raw values are the persisted identity — anything downstream
        // that looks up a pattern by string (telemetry, debug logs,
        // future analytics) needs these to be stable. Lock them in.
        XCTAssertEqual(FeltHaptics.Pattern.tick.rawValue, "tick")
        XCTAssertEqual(FeltHaptics.Pattern.chipStack.rawValue, "chipStack")
        XCTAssertEqual(FeltHaptics.Pattern.cashConfirm.rawValue, "cashConfirm")
        XCTAssertEqual(FeltHaptics.Pattern.loanWarning.rawValue, "loanWarning")
        XCTAssertEqual(FeltHaptics.Pattern.bust.rawValue, "bust")
        XCTAssertEqual(FeltHaptics.Pattern.phoenixRise.rawValue, "phoenixRise")
    }

    // MARK: - Magnitude scaling
    //
    // The settlement reveal (Beat 5) calls `cashConfirm` and `bust`
    // with an intensity scale derived from the CC value. The curve
    // is logarithmic so a +12 CC win feels proportional to a
    // +1200 CC win, not 100x softer. The test pins the curve at a
    // few canonical points so future tuning has to be intentional.

    func testIntensityScaleClampsToValidRange() {
        // Floor: even a +1 CC win should be perceptible.
        let low = FeltHaptics.intensityScale(forMagnitudeCC: 1)
        XCTAssertGreaterThanOrEqual(low, 0.4)

        // Ceiling: the Taptic Engine clips above ~1.5.
        let high = FeltHaptics.intensityScale(forMagnitudeCC: 100_000)
        XCTAssertLessThanOrEqual(high, 1.5)

        // Negative inputs are treated by their magnitude (the caller
        // passes `abs(value)` for a loss, but defensive clamping here
        // means a bug in the caller can't blow past the ceiling).
        let neg = FeltHaptics.intensityScale(forMagnitudeCC: -500)
        let pos = FeltHaptics.intensityScale(forMagnitudeCC: 500)
        XCTAssertEqual(neg, pos, accuracy: 0.001)
    }

    func testIntensityScaleIsLogarithmicNotLinear() {
        // If the curve were linear, a 10x magnitude would mean a 10x
        // intensity delta. The plan's "logarithmic, reward through
        // weight, not celebration" intent says a 10x magnitude
        // should mean a small additive delta. Verify.
        let small = FeltHaptics.intensityScale(forMagnitudeCC: 10)
        let big = FeltHaptics.intensityScale(forMagnitudeCC: 100)
        let ratio = big / small
        // Linear would be ~10x; logarithmic (base 10) should be ~1.5x.
        XCTAssertLessThan(ratio, 3.0, "Curve should be sub-linear; got \(ratio)x growth over 10x magnitude")
        XCTAssertGreaterThan(ratio, 1.0)
    }

    func testIntensityScaleMonotonicallyIncreases() {
        // Sanity check: bigger win → bigger haptic. No regressions
        // to "small wins feel stronger than big wins."
        let values = [1, 10, 100, 500, 1_000, 5_000]
        let scales = values.map { FeltHaptics.intensityScale(forMagnitudeCC: $0) }
        for i in 1..<scales.count {
            XCTAssertGreaterThan(
                scales[i], scales[i-1],
                "Scale should increase monotonically. At \(values[i]) CC: \(scales[i]); at \(values[i-1]) CC: \(scales[i-1])"
            )
        }
    }

    // MARK: - FeltMotion spring constants
    //
    // The springs are not deeply testable (SwiftUI `Animation` is
    // opaque), but identity checks catch accidental deletions or
    // type changes that would silently break every call site.

    func testChipSettleExists() {
        // Animation values are opaque — the test is "does the constant
        // exist and is it a Spring?". A future refactor that changes
        // chipSettle from a spring to a linear animation would slip
        // past type-erased checks but break the "tight, no bounce"
        // design intent. We can't enforce that here, so we at least
        // confirm the constant resolves.
        let _: Animation = FeltMotion.chipSettle
        let _: Animation = FeltMotion.standingsShift
        let _: Animation = FeltMotion.buyInConfirm
    }
}
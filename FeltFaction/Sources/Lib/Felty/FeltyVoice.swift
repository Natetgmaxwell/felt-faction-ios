import Foundation

/// Felty's voice. The unified character that speaks for the
/// system across every surface: push notifications, in-app
/// messages, the live settlement board, the share sheet, the
/// onboarding flow.
///
/// **Voice rules** (the canonical tone):
/// - The system is **The House**. Always capitalized. Never
///   "the app," "the system," "we."
/// - The Bank is **The Bank**. Always capitalized when referring
///   to the credit system.
/// - The Floor is **The Floor** for Phase II (social games).
/// - Awards are **The Phoenix** (loan paid back with interest),
///   **The Veteran** (most sessions attended), **The Whale**
///   (highest season-end net worth), **The Drowning** (most debt
///   at season end).
/// - Em dashes (—) for emphasis, never hyphen-minus.
/// - Periods are full stops, not haiku ellipses.
/// - Never apologetic. The House is patient, not sorry.
/// - The House tips its hat. The House acknowledges. The House
///   is watching.
/// - "Don't Fold, Finance." is the tagline, used at most once
///   per surface, never twice in the same string.
struct FeltyVoice {
    /// The voice variant. v1 ships with a single variant;
    /// future variants (per-context like "live-settlement" or
    /// "season-finale") might tighten the tone further.
    let variant: Variant

    enum Variant: String, CaseIterable {
        /// The default. Finance-noir sharp. Direct, dry, never
        /// apologetic. Used for 95% of messages.
        case financeNoir = "finance_noir"
    }

    static let `default` = FeltyVoice(variant: .financeNoir)

    // MARK: - Style rules

    /// Em dash for emphasis (U+2014, the typographic em dash).
    /// Not a hyphen-minus (-), not an en dash (–).
    static let emDash = "\u{2014}"

    /// The tagline, used at most once per surface.
    static let tagline = "Don't Fold, Finance."

    /// Universal acknowledgments Felty uses.
    enum Acknowledgment {
        case tipped
        case patient
        case watching
        case acknowledged
        case waiting

        var phrase: String {
            switch self {
            case .tipped: return "The House tips its hat."
            case .patient: return "The House is patient."
            case .watching: return "The House is watching."
            case .acknowledged: return "The House acknowledges."
            case .waiting: return "The House has been waiting."
            }
        }
    }
}

/// Personalizations for a Felty message. Keyed by the
/// `{\(name)}` placeholders in the template body.
struct FeltyPersonalizations {
    private(set) var values: [String: String] = [:]

    init() {}

    init(_ pairs: (String, String)...) {
        for (k, v) in pairs {
            values[k] = v
        }
    }

    /// Set a personalization by key.
    mutating func set(_ key: String, _ value: String) {
        values[key] = value
    }

    /// Set a personalization by key, but only if the value is
    /// non-empty (so `{placeholder}` doesn't render as blank).
    mutating func setIfPresent(_ key: String, _ value: String?) {
        guard let value = value, !value.isEmpty else { return }
        values[key] = value
    }
}

// MARK: - Builders from domain types

extension FeltyPersonalizations {
    /// Build a personalization set from a member (for any
    /// member-specific message).
    static func from(member: Member) -> FeltyPersonalizations {
        var p = FeltyPersonalizations()
        p.setIfPresent("name", member.name)
        p.setIfPresent("tier", member.tier?.displayName)
        p.setIfPresent("netWorth", member.netWorth.map { "\($0)" })
        return p
    }
}

extension Member.Tier {
    /// Human-readable display name for the tier.
    var displayName: String {
        switch self {
        case .vip: return "VIP"
        case .highRoller: return "High Roller"
        case .walkIn: return "Walk-In"
        }
    }
}

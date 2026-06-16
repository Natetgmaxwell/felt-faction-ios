import Foundation

/// A Felty message — a template + personalizations, rendered to
/// a final string. The system composes a `FeltyMessage` from
/// `FeltyTemplate` + `FeltyPersonalizations`, then renders it
/// for the surface (push notification, in-app message,
/// share-sheet text, live settlement board).
struct FeltyMessage {
    let template: FeltyTemplate
    var personalizations: FeltyPersonalizations
    let voice: FeltyVoice

    init(
        _ template: FeltyTemplate,
        personalizations: FeltyPersonalizations = FeltyPersonalizations(),
        voice: FeltyVoice = .default
    ) {
        self.template = template
        self.personalizations = personalizations
        self.voice = voice
    }

    /// Render the message to its final string. Substitutes
    /// personalizations; cleans up any unfilled placeholders.
    func render() -> String {
        let body = template.body
        var result = body

        // Substitute personalizations: `{key}` → value
        for (key, value) in personalizations.values {
            result = result.replacingOccurrences(of: "{\(key)}", with: value)
        }

        // Clean up any unfilled placeholders (e.g., `{tier}` with no
        // value) so they don't show as raw braces in the output.
        result = result.replacingOccurrences(
            of: #"\{\w+\}"#,
            with: "",
            options: .regularExpression
        )

        // Collapse any double spaces from the cleanup
        while result.contains("  ") {
            result = result.replacingOccurrences(of: "  ", with: " ")
        }

        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Convenience builders

extension FeltyMessage {
    /// Build a Briefing message for a session.
    static func briefing(
        session: Session,
        season: Season?,
        chips: Int
    ) -> FeltyMessage {
        var p = FeltyPersonalizations()
        p.set("date", session.date.formatted(.dateTime.weekday(.wide).day().month(.wide)))
        p.set("chips", "\(chips)")
        p.setIfPresent("theme", session.theme)
        p.setIfPresent("location", session.location)
        return FeltyMessage(.briefing(
            theme: session.theme ?? "regular table",
            sessionDate: session.date,
            startingChips: chips,
            location: session.location
        ), personalizations: p)
    }

    /// Build a Welcome message for a new member.
    static func welcome(member: Member) -> FeltyMessage {
        var p = FeltyPersonalizations()
        p.set("tier", member.tier?.displayName ?? "Walk-In")
        p.set("name", member.name)
        return FeltyMessage(.welcome(tier: member.tier?.displayName ?? "Walk-In"), personalizations: p)
    }

    /// Build a no-show tax message.
    static func noShowTax(member: Member, amount: Int) -> FeltyMessage {
        var p = FeltyPersonalizations()
        p.set("name", member.name)
        p.set("amount", "\(amount)")
        return FeltyMessage(.noShowTax(amount: amount), personalizations: p)
    }

    /// Build a loan offer message.
    static func loanOffer(amount: Int, interestRate: Double) -> FeltyMessage {
        var p = FeltyPersonalizations()
        p.set("amount", "\(amount)")
        p.set("rate", "\(Int(interestRate * 100))")
        return FeltyMessage(.loanOffer(amount: amount, interestRate: interestRate), personalizations: p)
    }

    /// Build a loan paid-off message (Phoenix arc).
    static func loanPaidOff(loan: Loan) -> FeltyMessage {
        var p = FeltyPersonalizations()
        p.set("principal", "\(loan.principal)")
        p.set("interest", "\(loan.accruedInterest)")
        return FeltyMessage(.loanPaidOff(
            principal: loan.principal,
            interestPaid: loan.accruedInterest
        ), personalizations: p)
    }

    /// Build an invite-generated message (for the share sheet).
    static func inviteGenerated(inviteURL: String, memberName: String?) -> FeltyMessage {
        var p = FeltyPersonalizations()
        p.set("url", inviteURL)
        p.setIfPresent("name", memberName)
        return FeltyMessage(.inviteGenerated(
            inviteCode: "",  // the code is in the URL
            inviteURL: inviteURL,
            memberName: memberName
        ), personalizations: p)
    }
}

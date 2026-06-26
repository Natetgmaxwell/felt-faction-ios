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
//
// Each builder wires the personalizations its template body
// references. Builders are pure — they take domain types
// (Member, Session, Loan, etc.) and return a `FeltyMessage`
// ready to `render()`. The rule: every `{key}` in the template
// body must be set by the builder, OR the call site must
// accept that the cleanup regex will strip it to empty.

extension FeltyMessage {

    // MARK: Pre-session

    /// Build a Briefing message for a session.
    static func briefing(
        session: Session,
        chips: Int,
        season: Season? = nil
    ) -> FeltyMessage {
        var p = FeltyPersonalizations()
        p.set("date", session.date.formatted(.dateTime.weekday(.wide).day().month(.wide)))
        p.set("time", session.date.formatted(date: .omitted, time: .shortened))
        p.set("chips", "\(chips)")
        p.setIfPresent("theme", session.theme)
        p.setIfPresent("location", session.location)
        if let seasonName = season?.name {
            p.set("season", seasonName)
        }
        return FeltyMessage(.briefing(
            theme: session.theme ?? "regular table",
            sessionDate: session.date,
            startingChips: chips,
            location: session.location
        ), personalizations: p)
    }

    /// Build a Reminder message for the morning of the session.
    static func reminder(session: Session) -> FeltyMessage {
        var p = FeltyPersonalizations()
        p.set("time", session.date.formatted(date: .omitted, time: .shortened))
        p.setIfPresent("theme", session.theme)
        p.setIfPresent("location", session.location)
        return FeltyMessage(.reminder(
            theme: session.theme ?? "regular table",
            sessionDate: session.date,
            location: session.location
        ), personalizations: p)
    }

    /// Build a session-start message.
    static func sessionStart(session: Session, attendingCount: Int) -> FeltyMessage {
        var p = FeltyPersonalizations()
        p.set("count", "\(attendingCount)")
        p.setIfPresent("theme", session.theme)
        return FeltyMessage(.sessionStart(
            theme: session.theme ?? "table",
            attendingCount: attendingCount
        ), personalizations: p)
    }

    // MARK: Working hand

    /// Working hand refilled (from net worth, rebuy, etc.).
    static func workingHandRefilled(amount: Int, source: String) -> FeltyMessage {
        var p = FeltyPersonalizations()
        p.set("amount", "\(amount)")
        p.set("source", source)
        return FeltyMessage(.workingHandRefilled(amount: amount, source: source), personalizations: p)
    }

    /// Rebuy from net worth.
    static func rebuy(amount: Int) -> FeltyMessage {
        var p = FeltyPersonalizations()
        p.set("amount", "\(amount)")
        return FeltyMessage(.rebuy(amount: amount), personalizations: p)
    }

    // MARK: The Bank (loans)

    /// Loan offer when working hand hits zero.
    static func loanOffer(amount: Int, interestRate: Double) -> FeltyMessage {
        var p = FeltyPersonalizations()
        p.set("amount", "\(amount)")
        p.set("rate", "\(Int(interestRate * 100))")
        return FeltyMessage(.loanOffer(amount: amount, interestRate: interestRate), personalizations: p)
    }

    /// Loan accepted.
    static func loanAccepted(loan: Loan) -> FeltyMessage {
        var p = FeltyPersonalizations()
        p.set("amount", "\(loan.principal)")
        p.set("rate", "\(Int(loan.interestRate * 100))")
        return FeltyMessage(.loanAccepted(amount: loan.principal, interestRate: loan.interestRate), personalizations: p)
    }

    /// Loan repayment (partial). The "remaining" is the loan's
    /// current outstanding balance after this repayment.
    static func loanRepayment(loan: Loan, amount: Int) -> FeltyMessage {
        let remaining = max(0, loan.computedOutstandingBalance - amount)
        var p = FeltyPersonalizations()
        p.set("amount", "\(amount)")
        p.set("remaining", "\(remaining)")
        return FeltyMessage(.loanRepayment(amount: amount, remaining: remaining), personalizations: p)
    }

    /// Loan paid off (full repayment → Phoenix arc complete).
    static func loanPaidOff(loan: Loan) -> FeltyMessage {
        var p = FeltyPersonalizations()
        p.set("principal", "\(loan.principal)")
        p.set("interest", "\(loan.accruedInterest)")
        return FeltyMessage(.loanPaidOff(
            principal: loan.principal,
            interestPaid: loan.accruedInterest
        ), personalizations: p)
    }

    /// Bank debits interest.
    static func bankInterestDebit(loan: Loan, amount: Int) -> FeltyMessage {
        let remaining = max(0, loan.computedOutstandingBalance - amount)
        var p = FeltyPersonalizations()
        p.set("amount", "\(amount)")
        p.set("remaining", "\(remaining)")
        return FeltyMessage(.bankInterestDebit(amount: amount, remaining: remaining), personalizations: p)
    }

    // MARK: Settlement

    /// Session end — kickoff for cashouts.
    static func sessionEnd(session: Session) -> FeltyMessage {
        var p = FeltyPersonalizations()
        p.set("time", session.date.formatted(date: .omitted, time: .shortened))
        p.setIfPresent("theme", session.theme)
        return FeltyMessage(.sessionEnd, personalizations: p)
    }

    /// No-show (member didn't show up after claiming).
    static func noShow() -> FeltyMessage {
        FeltyMessage(.noShow)
    }

    /// No-show tax applied.
    static func noShowTax(amount: Int) -> FeltyMessage {
        var p = FeltyPersonalizations()
        p.set("amount", "\(amount)")
        return FeltyMessage(.noShowTax(amount: amount), personalizations: p)
    }

    // MARK: - Denials (P2 Layer 2)
    //
    // Convenience builders for in-character refusals.
    // The FeltyDenialBanner view picks the right one and
    // pairs it with the correct haptic (most denials =
    // `bust`; insufficient-funds = `loanWarning`, which
    // routes forward to the Bank).

    /// Insufficient working hand for an action. The copy
    /// carries the loan offer inside the refusal itself
    /// — the user reads the door that closed and the
    /// door that opened in the same beat.
    static func insufficientFunds(amountNeeded: Int, workingHand: Int) -> FeltyMessage {
        var p = FeltyPersonalizations()
        p.set("amount", "\(amountNeeded)")
        return FeltyMessage(
            .insufficientFunds(amountNeeded: amountNeeded, workingHand: workingHand),
            personalizations: p
        )
    }

    /// RSVP failed — table full / network error / season
    /// closed / etc. A flat refusal. The reason is shown
    /// in the copy for diagnostic clarity (the user
    /// shouldn't be guessing why the RSVP didn't stick).
    static func rsvpFailed(reason: String) -> FeltyMessage {
        var p = FeltyPersonalizations()
        p.set("reason", reason)
        return FeltyMessage(.rsvpFailed(reason: reason), personalizations: p)
    }

    /// Chip stack photo received, vision is processing.
    static func stackReceived() -> FeltyMessage {
        FeltyMessage(.stackReceived)
    }

    /// Chip stack vision confirmed.
    static func stackConfirmed(calculatedValue: Int, confidence: Double) -> FeltyMessage {
        var p = FeltyPersonalizations()
        p.set("value", "\(calculatedValue)")
        p.set("conf", "\(Int(confidence * 100))")
        return FeltyMessage(.stackConfirmed(calculatedValue: calculatedValue, confidence: confidence), personalizations: p)
    }

    /// Cashout pending Connor's review.
    static func cashoutPending() -> FeltyMessage {
        FeltyMessage(.cashoutPending)
    }

    /// Member disputes their calculated value.
    static func settlementDispute() -> FeltyMessage {
        FeltyMessage(.settlementDispute)
    }

    /// Settlement finalized for the member.
    static func settlementFinalized(pnl: Int, totalCCExchanged: Int) -> FeltyMessage {
        var p = FeltyPersonalizations()
        p.set("sign", pnl >= 0 ? "+" : "")
        p.set("pnl", "\(pnl)")
        p.set("total", "\(totalCCExchanged)")
        return FeltyMessage(.settlementFinalized(pnl: pnl, totalCCExchanged: totalCCExchanged), personalizations: p)
    }

    // MARK: Standings

    /// Live standings update (mid-session).
    static func standingsUpdate(top3: [LeaderboardEntry]) -> FeltyMessage {
        // The template body formats top3 directly from the enum
        // case's associated values. No personalizations needed —
        // but we expose the data for future reformat hooks.
        return FeltyMessage(.standingsUpdate(top3: top3))
    }

    // MARK: Season

    /// Season start.
    static func seasonStart(season: Season) -> FeltyMessage {
        var p = FeltyPersonalizations()
        p.set("number", "\(season.number)")
        p.set("label", season.name ?? "")
        return FeltyMessage(.seasonStart(seasonNumber: season.number, seasonName: season.name), personalizations: p)
    }

    /// Season finale (with award winners).
    static func seasonFinale(
        season: Season,
        phoenix: String? = nil,
        veteran: String? = nil,
        whale: String? = nil,
        drowning: String? = nil
    ) -> FeltyMessage {
        var p = FeltyPersonalizations()
        p.set("number", "\(season.number)")
        p.setIfPresent("phoenix", phoenix)
        p.setIfPresent("veteran", veteran)
        p.setIfPresent("whale", whale)
        p.setIfPresent("drowning", drowning)
        return FeltyMessage(.seasonFinale(
            phoenix: phoenix,
            veteran: veteran,
            whale: whale,
            drowning: drowning
        ), personalizations: p)
    }

    // MARK: Admin / invite

    /// Invite generated by admin (for share-sheet text). The
    /// `{name}` and `{url}` placeholders are both wired — the
    /// template body is "The House has called{name}. The Felt
    /// Faction awaits. Tap to join: {url}".
    static func inviteGenerated(inviteURL: String, memberName: String? = nil) -> FeltyMessage {
        var p = FeltyPersonalizations()
        p.set("url", inviteURL)
        p.setIfPresent("name", memberName)
        return FeltyMessage(.inviteGenerated(
            inviteCode: "",  // the code is in the URL
            inviteURL: inviteURL,
            memberName: memberName
        ), personalizations: p)
    }

    /// Invite accepted by a new member.
    static func inviteAccepted(memberName: String, totalMembers: Int) -> FeltyMessage {
        var p = FeltyPersonalizations()
        p.set("name", memberName)
        p.set("total", "\(totalMembers)")
        return FeltyMessage(.inviteAccepted(memberName: memberName, totalMembers: totalMembers), personalizations: p)
    }

    // MARK: Onboarding

    /// Welcome to the House (first sign-in).
    static func welcome(tier: String) -> FeltyMessage {
        var p = FeltyPersonalizations()
        p.set("tier", tier)
        return FeltyMessage(.welcome(tier: tier), personalizations: p)
    }

    /// Tier change.
    static func tierChange(oldTier: String, newTier: String) -> FeltyMessage {
        var p = FeltyPersonalizations()
        p.set("old", oldTier)
        p.set("new", newTier)
        return FeltyMessage(.tierChange(oldTier: oldTier, newTier: newTier), personalizations: p)
    }

    // MARK: Generic

    /// Generic House acknowledgment with a custom message.
    static func theHouseAcknowledges(_ message: String) -> FeltyMessage {
        FeltyMessage(.theHouseAcknowledges(message: message))
    }
}

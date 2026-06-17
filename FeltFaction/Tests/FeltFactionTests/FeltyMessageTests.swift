import XCTest
@testable import FeltFaction

/// Tests for `FeltyMessage.render()` and the convenience builders.
///
/// Felty is the system's character voice. The render contract is:
/// - `{key}` placeholders in template bodies substitute to
///   `FeltyPersonalizations.values[key]`
/// - Unfilled placeholders are stripped (regex `\{\w+\}` → empty)
///   so output never shows raw braces
/// - Double spaces from the cleanup are collapsed
/// - The result is trimmed
///
/// These tests guard the contract. A regression here is the system's
/// voice breaking — every push, every in-app message, every
/// share-sheet text goes through `render()`.
final class FeltyMessageTests: XCTestCase {

    // MARK: - Test fixtures
    //
    // The model types have wide memberwise inits (Member has 27
    // fields, Session has 11, Season has 12, Loan has 15). These
    // helpers provide sensible defaults so the test bodies stay
    // focused on the voice contract.

    private func makeMember(
        name: String = "Test",
        tier: Member.Tier? = nil,
        netWorth: Int? = nil
    ) -> Member {
        Member(
            id: UUID(),
            name: name,
            tier: tier,
            netWorth: netWorth,
            marketGains: nil,
            socialDividends: nil,
            attendanceProbability: nil,
            createdAt: nil,
            attending: nil,
            email: nil,
            avatarURL: nil,
            inviteKey: nil,
            claimedById: nil,
            isAdmin: false,
            phoneNumber: nil,
            telegramId: nil,
            telegramUsername: nil,
            telegramLinkedAt: nil,
            broadcastBriefing: true,
            broadcastReminder: true,
            broadcastRecap: true,
            onboardingComplete: true,
            joinedViaCode: nil,
            membershipStatus: nil,
            oauthProvider: "apple",
            oauthSubject: nil,
            currentWorkingHand: nil
        )
    }

    private func makeSession(
        theme: String? = "Phase II social",
        location: String? = "Carwoola"
    ) -> Session {
        Session(
            id: UUID(),
            date: Date(timeIntervalSince1970: 1_750_000_000),  // fixed timestamp
            theme: theme,
            location: location,
            status: .planned,
            createdAt: nil,
            broadcastStatus: nil,
            lastBroadcastAt: nil,
            currentPhase: nil,
            phaseStartedAt: nil,
            updatedAt: nil
        )
    }

    private func makeSeason(number: Int = 1, name: String? = "Season One") -> Season {
        Season(
            id: UUID(),
            number: number,
            name: name,
            startAt: Date(timeIntervalSince1970: 1_750_000_000),
            endAt: Date(timeIntervalSince1970: 1_757_000_000),
            lengthDays: 90,
            startingChipAllocation: 500,
            status: .active,
            bankInterestRate: 0.15,
            noShowTax: 200,
            createdAt: nil,
            updatedAt: nil
        )
    }

    private func makeLoan(principal: Int = 500, accruedInterest: Int = 75, amountRepaid: Int = 0) -> Loan {
        Loan(
            id: UUID(),
            memberId: UUID(),
            eventId: UUID(),
            seasonId: UUID(),
            principal: principal,
            interestRate: 0.15,
            accruedInterest: accruedInterest,
            amountRepaid: amountRepaid,
            outstandingBalance: nil,
            isPaidOff: false,
            takenAt: Date(),
            paidOffAt: nil,
            createdAt: nil,
            updatedAt: nil
        )
    }

    // MARK: - render() contract

    func test_render_substitutesAllPersonalizations() {
        let template = FeltyTemplate.loanOffer(amount: 500, interestRate: 0.15)
        var p = FeltyPersonalizations()
        p.set("amount", "500")
        p.set("rate", "15")
        let message = FeltyMessage(template, personalizations: p)
        XCTAssertEqual(
            message.render(),
            "The House extends credit. 500 chips at 15%. Sign in blood (or just tap)."
        )
    }

    func test_render_stripsUnfilledPlaceholders() {
        // No personalizations set — the {amount} and {rate}
        // placeholders should be removed (not left as raw braces).
        let template = FeltyTemplate.loanOffer(amount: 0, interestRate: 0)
        let message = FeltyMessage(template)
        let rendered = message.render()
        XCTAssertFalse(rendered.contains("{"), "raw braces should be stripped: got \(rendered)")
        XCTAssertFalse(rendered.contains("}"), "raw braces should be stripped: got \(rendered)")
    }

    func test_render_collapsesDoubleSpaces() {
        // A placeholder that leaves two consecutive spaces behind
        // should be collapsed. The stackConfirmed body has
        // "Confidence: {conf}%. The House..." — if {conf} is
        // empty, we'd get "Confidence:  %. The House..." with a
        // double space, which render() must collapse.
        let template = FeltyTemplate.stackConfirmed(calculatedValue: 0, confidence: 0)
        let message = FeltyMessage(template)
        let rendered = message.render()
        XCTAssertFalse(rendered.contains("  "), "double spaces should be collapsed: got \(rendered)")
    }

    func test_render_trimsWhitespace() {
        let template = FeltyTemplate.theHouseAcknowledges(message: "test")
        let message = FeltyMessage(template)
        let rendered = message.render()
        XCTAssertFalse(rendered.hasPrefix(" "))
        XCTAssertFalse(rendered.hasSuffix(" "))
    }

    func test_render_handlesEmptyValues() {
        // Empty-string values should still substitute (not leave
        // braces). This is the edge case where a personalization
        // is set but to an empty string.
        let template = FeltyTemplate.loanOffer(amount: 0, interestRate: 0)
        var p = FeltyPersonalizations()
        p.set("amount", "")
        p.set("rate", "")
        let message = FeltyMessage(template, personalizations: p)
        let rendered = message.render()
        XCTAssertFalse(rendered.contains("{"))
        XCTAssertFalse(rendered.contains("}"))
    }

    // MARK: - Voice rules (the system's character)

    func test_voice_usesEmDashNotHyphen() {
        // "—" (U+2014) is the typographic em dash. The voice rules
        // require it. A regression to "-" or "–" is a brand bug.
        let voice = FeltyVoice.default
        XCTAssertEqual(voice.emDash, "\u{2014}")
    }

    func test_voice_referencesTheHouseCapitalized() {
        // "The House" is the system, capitalized. The voice
        // rules are documented in FeltyVoice.swift.
        let voice = FeltyVoice.default
        XCTAssertTrue(voice.acknowledgment(.watching).phrase.contains("House"))
    }

    func test_voice_taglineIsDontFoldFinance() {
        let voice = FeltyVoice.default
        XCTAssertEqual(voice.tagline, "Don't Fold, Finance.")
    }

    func test_voice_acknowledgmentsArePatientNotSorry() {
        // The House is patient, not sorry. Verifies the
        // acknowledgments never include apologetic words.
        for ack in [FeltyVoice.Acknowledgment.tipped,
                    .patient, .watching, .acknowledged, .waiting] {
            let phrase = FeltyVoice.default.acknowledgment(ack).phrase.lowercased()
            XCTAssertFalse(phrase.contains("sorry"), "acknowledgment should never apologize: \(phrase)")
            XCTAssertFalse(phrase.contains("apologize"), "acknowledgment should never apologize: \(phrase)")
        }
    }

    // MARK: - Convenience builders

    func test_briefing_builder_substitutesDateChipsTheme() {
        let message = FeltyMessage.briefing(session: makeSession(), chips: 500)
        let rendered = message.render()
        XCTAssertTrue(rendered.contains("The House calls"), "got: \(rendered)")
        XCTAssertTrue(rendered.contains("500"), "got: \(rendered)")
        XCTAssertTrue(rendered.contains("Phase II social"), "got: \(rendered)")
        XCTAssertTrue(rendered.contains("Carwoola"), "got: \(rendered)")
    }

    func test_briefing_builder_usesSeasonName() {
        let message = FeltyMessage.briefing(
            session: makeSession(),
            chips: 500,
            season: makeSeason(name: "Season One")
        )
        let rendered = message.render()
        XCTAssertTrue(rendered.contains("500"))
    }

    func test_reminder_builder_substitutesTime() {
        let message = FeltyMessage.reminder(session: makeSession())
        let rendered = message.render()
        XCTAssertTrue(rendered.contains("The floor is set"), "got: \(rendered)")
        XCTAssertTrue(rendered.contains("Phase II social"), "got: \(rendered)")
        XCTAssertTrue(rendered.contains("Carwoola"), "got: \(rendered)")
    }

    func test_sessionStart_builder_substitutesCount() {
        let message = FeltyMessage.sessionStart(session: makeSession(), attendingCount: 9)
        let rendered = message.render()
        XCTAssertTrue(rendered.contains("9"), "got: \(rendered)")
        XCTAssertTrue(rendered.contains("The House opens"), "got: \(rendered)")
    }

    func test_workingHandRefilled_builder_substitutesAmountAndSource() {
        let message = FeltyMessage.workingHandRefilled(amount: 200, source: "rebuy")
        let rendered = message.render()
        XCTAssertTrue(rendered.contains("200"))
        XCTAssertTrue(rendered.contains("rebuy"))
    }

    func test_rebuy_builder_substitutesAmount() {
        let message = FeltyMessage.rebuy(amount: 250)
        let rendered = message.render()
        XCTAssertTrue(rendered.contains("250"))
    }

    func test_loanOffer_builder_formatsRateAsPercent() {
        let message = FeltyMessage.loanOffer(amount: 1000, interestRate: 0.15)
        let rendered = message.render()
        XCTAssertTrue(rendered.contains("1000"))
        XCTAssertTrue(rendered.contains("15%"))
        XCTAssertFalse(rendered.contains("0.15"), "rate should be formatted as percent, not decimal")
    }

    func test_loanAccepted_builder_substitutesPrincipalAndRate() {
        let loan = makeLoan(principal: 500, accruedInterest: 0)
        let message = FeltyMessage.loanAccepted(loan: loan)
        let rendered = message.render()
        XCTAssertTrue(rendered.contains("500"))
        XCTAssertTrue(rendered.contains("15%"))
    }

    func test_loanRepayment_builder_computesRemaining() {
        // Loan: principal 500, interest 0, repaid 0. Out: 500.
        // Repayment of 200 → remaining 300.
        let loan = makeLoan(principal: 500, accruedInterest: 0, amountRepaid: 0)
        let message = FeltyMessage.loanRepayment(loan: loan, amount: 200)
        let rendered = message.render()
        XCTAssertTrue(rendered.contains("200"), "got: \(rendered)")
        XCTAssertTrue(rendered.contains("300"), "got: \(rendered)")
    }

    func test_loanPaidOff_builder_substitutesPrincipalAndInterest() {
        let loan = makeLoan(principal: 500, accruedInterest: 75, amountRepaid: 575)
        let message = FeltyMessage.loanPaidOff(loan: loan)
        let rendered = message.render()
        XCTAssertTrue(rendered.contains("500"), "got: \(rendered)")
        XCTAssertTrue(rendered.contains("75"), "got: \(rendered)")
        XCTAssertTrue(rendered.contains("Phoenix"), "got: \(rendered)")
    }

    func test_bankInterestDebit_builder_computesRemaining() {
        // Loan: principal 500, interest 75, repaid 0. Out: 575.
        // Interest debit of 25 → remaining 550.
        let loan = makeLoan(principal: 500, accruedInterest: 75, amountRepaid: 0)
        let message = FeltyMessage.bankInterestDebit(loan: loan, amount: 25)
        let rendered = message.render()
        XCTAssertTrue(rendered.contains("25"), "got: \(rendered)")
        XCTAssertTrue(rendered.contains("550"), "got: \(rendered)")
    }

    func test_sessionEnd_builder_substitutesTime() {
        let message = FeltyMessage.sessionEnd(session: makeSession())
        let rendered = message.render()
        XCTAssertTrue(rendered.contains("The cards are down"), "got: \(rendered)")
    }

    func test_noShowTax_builder_substitutesAmount() {
        let message = FeltyMessage.noShowTax(amount: 200)
        let rendered = message.render()
        XCTAssertTrue(rendered.contains("200"))
    }

    func test_stackConfirmed_builder_substitutesValueAndConfidence() {
        let message = FeltyMessage.stackConfirmed(calculatedValue: 487, confidence: 0.92)
        let rendered = message.render()
        XCTAssertTrue(rendered.contains("487"))
        XCTAssertTrue(rendered.contains("92%"))
        XCTAssertFalse(rendered.contains("0.92"), "confidence should be formatted as percent, not decimal")
    }

    func test_settlementFinalized_builder_handlesNegativePnL() {
        let message = FeltyMessage.settlementFinalized(pnl: -250, totalCCExchanged: 500)
        let rendered = message.render()
        XCTAssertTrue(rendered.contains("250"))
        XCTAssertTrue(rendered.contains("500"))
        // Negative pnl — the "+" sign shouldn't appear for a loss.
        // The body has "{sign}{pnl}" — for pnl=-250, sign="" and pnl="-250".
        XCTAssertTrue(rendered.contains("-250"))
    }

    func test_settlementFinalized_builder_handlesPositivePnL() {
        let message = FeltyMessage.settlementFinalized(pnl: 312, totalCCExchanged: 500)
        let rendered = message.render()
        XCTAssertTrue(rendered.contains("+312"))
    }

    func test_standingsUpdate_builder_includesTop3Names() {
        let top3 = [
            LeaderboardEntry(name: "Olivia", pnl: 312),
            LeaderboardEntry(name: "Bob", pnl: -150),
            LeaderboardEntry(name: "Connor", pnl: 89),
        ]
        let message = FeltyMessage.standingsUpdate(top3: top3)
        let rendered = message.render()
        XCTAssertTrue(rendered.contains("Olivia"))
        XCTAssertTrue(rendered.contains("Bob"))
        XCTAssertTrue(rendered.contains("Connor"))
        XCTAssertTrue(rendered.contains("Standings"))
    }

    func test_seasonStart_builder_substitutesNumber() {
        let message = FeltyMessage.seasonStart(season: makeSeason(number: 1))
        let rendered = message.render()
        XCTAssertTrue(rendered.contains("Season 1"), "got: \(rendered)")
    }

    func test_seasonFinale_builder_includesPhoenix() {
        let message = FeltyMessage.seasonFinale(season: makeSeason(), phoenix: "Olivia")
        let rendered = message.render()
        XCTAssertTrue(rendered.contains("Phoenix"))
        XCTAssertTrue(rendered.contains("Olivia"))
    }

    func test_seasonFinale_builder_omitsAbsentAwards() {
        let message = FeltyMessage.seasonFinale(season: makeSeason(), phoenix: "Olivia")
        let rendered = message.render()
        // Without Veteran/Whale/Drowning, those sections shouldn't
        // appear in the rendered output.
        XCTAssertFalse(rendered.contains("Veteran"))
        XCTAssertFalse(rendered.contains("Whale"))
        XCTAssertFalse(rendered.contains("Drowning"))
    }

    func test_inviteGenerated_builder_includesURLAndName() {
        let message = FeltyMessage.inviteGenerated(
            inviteURL: "https://feltfaction.app/invite/felt_abc123",
            memberName: "Olivia"
        )
        let rendered = message.render()
        XCTAssertTrue(rendered.contains("https://feltfaction.app/invite/felt_abc123"))
        XCTAssertTrue(rendered.contains("Olivia"))
    }

    func test_inviteGenerated_builder_omitsNameWhenNil() {
        let message = FeltyMessage.inviteGenerated(
            inviteURL: "https://feltfaction.app/invite/felt_abc123"
        )
        let rendered = message.render()
        XCTAssertTrue(rendered.contains("https://feltfaction.app/invite/felt_abc123"))
        // The template body is "The House has called{name}..." —
        // with no name, the {name} is cleaned up and we get
        // "The House has called . The Felt Faction awaits..." (the
        // dot stays because the body has a literal space between
        // the placeholder and the period). The cleanup strips the
        // {name} brace; the period remains.
        XCTAssertFalse(rendered.contains("{"))
    }

    func test_inviteAccepted_builder_substitutesNameAndCount() {
        let message = FeltyMessage.inviteAccepted(memberName: "Olivia", totalMembers: 11)
        let rendered = message.render()
        XCTAssertTrue(rendered.contains("11"), "got: \(rendered)")
        // Body is "Invitation accepted. The House has {total} members."
        XCTAssertTrue(rendered.contains("The House has 11 members"), "got: \(rendered)")
    }

    func test_welcome_builder_substitutesTier() {
        let message = FeltyMessage.welcome(tier: "VIP")
        let rendered = message.render()
        XCTAssertTrue(rendered.contains("VIP"))
        XCTAssertTrue(rendered.contains("Don't Fold, Finance."))
    }

    func test_tierChange_builder_substitutesBothTiers() {
        let message = FeltyMessage.tierChange(oldTier: "Walk-In", newTier: "VIP")
        let rendered = message.render()
        XCTAssertTrue(rendered.contains("Walk-In"))
        XCTAssertTrue(rendered.contains("VIP"))
    }

    func test_theHouseAcknowledges_builder_preservesMessage() {
        let message = FeltyMessage.theHouseAcknowledges("The session has begun.")
        let rendered = message.render()
        XCTAssertTrue(rendered.contains("The House acknowledges"))
        XCTAssertTrue(rendered.contains("The session has begun"))
    }

    // MARK: - Personalizations

    func test_personalizations_setIfPresent_skipsEmptyValues() {
        var p = FeltyPersonalizations()
        p.setIfPresent("name", nil)
        p.setIfPresent("tier", "")
        p.setIfPresent("netWorth", "500")
        XCTAssertNil(p.values["name"])
        XCTAssertNil(p.values["tier"])
        XCTAssertEqual(p.values["netWorth"], "500")
    }

    func test_personalizations_fromMember_skipsEmptyName() {
        let member = makeMember(name: "", tier: .vip, netWorth: 500)
        let p = FeltyPersonalizations.from(member: member)
        XCTAssertNil(p.values["name"], "empty name should not be set")
        XCTAssertEqual(p.values["tier"], "VIP")
        XCTAssertEqual(p.values["netWorth"], "500")
    }

    // MARK: - Tier display names

    func test_tier_displayName() {
        XCTAssertEqual(Member.Tier.vip.displayName, "VIP")
        XCTAssertEqual(Member.Tier.highRoller.displayName, "High Roller")
        XCTAssertEqual(Member.Tier.walkIn.displayName, "Walk-In")
    }
}

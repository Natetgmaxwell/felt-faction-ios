import XCTest
@testable import FeltFaction

/// Tests for `AuthService`'s new post-sign-in invite-linking
/// payload (`MemberInviteLink`). The contract is critical because
/// a wrong column name silently fails the whole vault unlock —
/// Supabase's `update` returns success but writes 0 rows if the
/// `CodingKeys` map is wrong. These tests catch that.
final class AuthServicePayloadTests: XCTestCase {

    func test_memberInviteLink_encodesSnakeCaseColumns() throws {
        let payload = MemberInviteLink(
            inviteKey: "felt_abc123",
            joinedViaCode: "felt_abc123",
            claimedById: "9b72e5d7-ffcd-4a77-abe3-e0d2b209df54"
        )
        let encoder = JSONEncoder()
        let encoded = try encoder.encode(payload)
        let json = String(data: encoded, encoding: .utf8) ?? ""

        // The wire format must use snake_case to match the
        // `members` table columns. The previous codebase had a
        // similar bug where OAuthResult's `subject` was sent
        // before `email` in the JSON; this test guards the
        // same class of mistake for the new payload.
        XCTAssertTrue(json.contains("\"invite_key\":\"felt_abc123\""),
                      "missing snake_case invite_key: \(json)")
        XCTAssertTrue(json.contains("\"joined_via_code\":\"felt_abc123\""),
                      "missing snake_case joined_via_code: \(json)")
        XCTAssertTrue(json.contains("\"claimed_by_id\":\"9b72e5d7-ffcd-4a77-abe3-e0d2b209df54\""),
                      "missing snake_case claimed_by_id: \(json)")

        // And the camelCase keys must NOT appear (a regression
        // that would mean the encoder isn't honoring CodingKeys).
        XCTAssertFalse(json.contains("\"inviteKey\""),
                       "camelCase inviteKey leaked: \(json)")
        XCTAssertFalse(json.contains("\"joinedViaCode\""),
                       "camelCase joinedViaCode leaked: \(json)")
        XCTAssertFalse(json.contains("\"claimedById\""),
                       "camelCase claimedById leaked: \(json)")
    }

    func test_memberInviteLink_allowsNilClaimedById() throws {
        // For the rare path where an admin created an invite
        // but their `createdBy` UUID isn't recorded (e.g., a
        // legacy invite from before the v1 migration). The
        // payload's `claimedById` is optional and should encode
        // as null.
        let payload = MemberInviteLink(
            inviteKey: "felt_legacy",
            joinedViaCode: "felt_legacy",
            claimedById: nil
        )
        let encoded = try JSONEncoder().encode(payload)
        let json = String(data: encoded, encoding: .utf8) ?? ""
        XCTAssertTrue(json.contains("\"claimed_by_id\":null"),
                      "nil claimed_by_id should encode as null: \(json)")
    }

    func test_memberWorkingHandUpdate_encodesBothColumns() throws {
        // Companion to MemberInviteLink — the buy-in fix's
        // payload (commit d6879b4). Verifies the same
        // snake_case discipline applies to the new columns.
        let payload = MemberWorkingHandUpdate(
            currentWorkingHand: 500,
            netWorth: 1000
        )
        let encoded = try JSONEncoder().encode(payload)
        let json = String(data: encoded, encoding: .utf8) ?? ""
        XCTAssertTrue(json.contains("\"current_working_hand\":500"),
                      "missing snake_case current_working_hand: \(json)")
        XCTAssertTrue(json.contains("\"net_worth\":1000"),
                      "missing snake_case net_worth: \(json)")
    }
}

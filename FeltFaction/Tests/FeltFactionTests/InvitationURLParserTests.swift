import XCTest
@testable import FeltFaction

/// Tests for `InvitationURLParser` — the function that decides
/// whether a Universal Link / custom URL scheme counts as an
/// invitation, and extracts the token.
///
/// The frictionless distribution flow (v8) depends on this
/// parser: a tap on `https://feltfaction.app/invite/<code>`
/// must always produce the right token. If extraction is wrong,
/// the WelcomeView's gate never opens and the user can't sign in.
final class InvitationURLParserTests: XCTestCase {

    func test_extractsToken_fromUniversalLink() throws {
        let url = try XCTUnwrap(URL(string: "https://feltfaction.app/invite/felt_8a2f9c4b7e1d"))
        let token = InvitationURLParser.extractToken(from: url)
        XCTAssertEqual(token, "felt_8a2f9c4b7e1d")
    }

    func test_extractsToken_fromUniversalLink_ignoringQueryString() throws {
        // Defensive: AASA-bound hosts may add tracking params
        // (utm_source, ref, etc.) that the parser must strip.
        let url = try XCTUnwrap(URL(string: "https://feltfaction.app/invite/felt_abc123?ref=sms&utm_source=telegram"))
        let token = InvitationURLParser.extractToken(from: url)
        XCTAssertEqual(token, "felt_abc123")
    }

    func test_extractsToken_fromCustomURLScheme() throws {
        let url = try XCTUnwrap(URL(string: "feltfaction://invite/felt_custom_001"))
        let token = InvitationURLParser.extractToken(from: url)
        XCTAssertEqual(token, "felt_custom_001")
    }

    func test_extractsToken_preservesDashesAndUnderscoresInCode() throws {
        // The invite code format is `felt_<token>`. Token part may
        // contain alphanumeric + dashes/underscores.
        let url = try XCTUnwrap(URL(string: "https://feltfaction.app/invite/felt_AbC-123_xYz"))
        let token = InvitationURLParser.extractToken(from: url)
        XCTAssertEqual(token, "felt_AbC-123_xYz")
    }

    func test_returnsNil_forUniversalLinkWithoutInvitePath() throws {
        let url = try XCTUnwrap(URL(string: "https://feltfaction.app/about"))
        XCTAssertNil(InvitationURLParser.extractToken(from: url))
    }

    func test_returnsNil_forCustomURLSchemeWithoutInviteHost() throws {
        let url = try XCTUnwrap(URL(string: "feltfaction://settings"))
        XCTAssertNil(InvitationURLParser.extractToken(from: url))
    }

    func test_returnsNil_forRandomURL() throws {
        let url = try XCTUnwrap(URL(string: "https://example.com/foo/bar"))
        XCTAssertNil(InvitationURLParser.extractToken(from: url))
    }
}

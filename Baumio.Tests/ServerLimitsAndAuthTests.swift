import XCTest
@testable import Baumio_

final class ServerLimitsAndAuthTests: XCTestCase {
    // MARK: - Fehlerübersetzung (Login)

    func testInvalidCredentials() {
        XCTAssertEqual(AuthErrorTranslator.message(errorCode: "invalid_credentials", message: nil, status: 400), "E-Mail oder Passwort falsch.")
    }

    func testEmailNotConfirmed() {
        XCTAssertEqual(AuthErrorTranslator.message(errorCode: "email_not_confirmed", message: nil, status: 400), AuthErrorTranslator.emailNotConfirmedText)
    }

    func testRateLimit() {
        XCTAssertEqual(AuthErrorTranslator.message(errorCode: "over_request_rate_limit", message: nil, status: 429), "Zu viele Versuche, bitte kurz warten.")
    }

    func testNeverOnlyHTTPStatus() {
        let text = AuthErrorTranslator.message(errorCode: nil, message: nil, status: 400)
        XCTAssertFalse(text.contains("HTTP"))
    }

    // MARK: - plan_limit

    func testPlanLimitParsesHint() {
        let result = PlanLimit.parse(message: "plan_limit:projects", hint: "Im kostenlosen Plan ist 1 Projekt enthalten.")
        XCTAssertEqual(result?.table, "projects")
        XCTAssertEqual(result?.text, "Im kostenlosen Plan ist 1 Projekt enthalten.")
    }

    func testPlanLimitIgnoresOtherErrors() {
        XCTAssertNil(PlanLimit.parse(message: "duplicate key", hint: nil))
    }

    func testPlanLimitTextFromError() {
        let error = SupabaseError.planLimit(table: "costs", text: "Text")
        XCTAssertEqual(PlanLimit.text(from: error), "Text")
        XCTAssertNil(PlanLimit.text(from: SupabaseError.unauthorized))
    }

    // MARK: - Testscans, Adresse, Heute

    func testRemainingScansFormats() {
        XCTAssertEqual(SupabaseService.remainingScans(in: 2), 2)
        XCTAssertEqual(SupabaseService.remainingScans(in: ["remaining": 1]), 1)
        XCTAssertEqual(SupabaseService.remainingScans(in: [["verbleibend": 0]]), 0)
    }

    func testAddressFormat() {
        let suggestion = AddressSuggestion(street: "Musterweg", postalCode: "12345", city: "Stadt")
        XCTAssertEqual(suggestion.formatted(houseNumber: "7a"), "Musterweg 7a, 12345 Stadt")
        XCTAssertEqual(suggestion.formatted(houseNumber: ""), "Musterweg, 12345 Stadt")
    }

    func testStreetQueryStripsNumber() {
        XCTAssertEqual(AddressAutofillField.streetQuery(from: "Musterweg 7, 12345 Stadt"), "Musterweg 12345 Stadt")
        XCTAssertEqual(AddressAutofillField.streetQuery(from: "76877 Offenbach, landauer strasse"), "76877 Offenbach landauer strasse")
    }

    func testAddressStem() {
        XCTAssertEqual(AddressSearchService.stem(of: "Landauerstrasse"), "Landauer")
        XCTAssertEqual(AddressSearchService.stem(of: "Landauer Straße"), "Landauer")
        XCTAssertEqual(AddressSearchService.stem(of: "Landauer Str."), "Landauer")
        XCTAssertNil(AddressSearchService.stem(of: "Str"))
    }

    func testAddressParseUsesLocality() {
        let data = Data(#"[{"street":"Landauer Str.","postal_code":"76887","locality":"Bad Bergzabern"}]"#.utf8)
        let parsed = AddressSearchService.parse(data)
        XCTAssertEqual(parsed.first?.formatted(houseNumber: "10"), "Landauer Str. 10, 76887 Bad Bergzabern")
    }

    func testTodayOverview() {
        let now = Date()
        let defect = DefectItem(title: "Riss", description: "", trade: "", responsible: "", deadline: now, status: "offen", priority: .high, severity: "deutlich")
        let overview = TodayOverview(schedule: [], tasks: [], costs: [], defects: [defect], now: now)
        XCTAssertEqual(overview.severeDefects.count, 1)
        XCTAssertFalse(overview.isEmpty)
        XCTAssertTrue(TodayOverview(schedule: [], tasks: [], costs: [], defects: [], now: now).isEmpty)
    }
}

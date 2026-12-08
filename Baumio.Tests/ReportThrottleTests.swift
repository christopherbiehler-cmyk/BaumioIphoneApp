import XCTest
@testable import Baumio_

final class ReportThrottleTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var throttle: ReportThrottle!
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUp() {
        super.setUp()
        suiteName = "ReportThrottleTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        throttle = ReportThrottle(defaults: defaults)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    // MARK: - Nutzung (6 Stunden)

    func testPlatformFirstReportIsSent() {
        XCTAssertTrue(throttle.shouldSend(key: "p", interval: ReportThrottle.platformInterval, now: start))
    }

    func testPlatformIsThrottledWithinSixHours() {
        throttle.markSent(key: "p", now: start)
        let almost = start.addingTimeInterval(6 * 3600 - 1)
        XCTAssertFalse(throttle.shouldSend(key: "p", interval: ReportThrottle.platformInterval, now: almost))
    }

    func testPlatformIsSentAgainAfterSixHours() {
        throttle.markSent(key: "p", now: start)
        let later = start.addingTimeInterval(6 * 3600)
        XCTAssertTrue(throttle.shouldSend(key: "p", interval: ReportThrottle.platformInterval, now: later))
    }

    func testPlatformKeyIsPerUser() {
        let a = ReportThrottle.platformKey(userID: UUID())
        let b = ReportThrottle.platformKey(userID: UUID())
        throttle.markSent(key: a, now: start)
        XCTAssertFalse(throttle.shouldSend(key: a, interval: ReportThrottle.platformInterval, now: start.addingTimeInterval(60)))
        XCTAssertTrue(throttle.shouldSend(key: b, interval: ReportThrottle.platformInterval, now: start.addingTimeInterval(60)))
    }

    func testClockMovedBackwardsDoesNotBlock() {
        throttle.markSent(key: "p", now: start)
        let earlier = start.addingTimeInterval(-3600)
        XCTAssertTrue(throttle.shouldSend(key: "p", interval: ReportThrottle.platformInterval, now: earlier))
    }

    // MARK: - Transaktionen (12 Stunden, neue ID umgeht die Drosselung)

    func testTransactionIsThrottledWithinTwelveHours() {
        let key = ReportThrottle.transactionKey(originalTransactionID: 100)
        throttle.markSent(key: key, id: 1, now: start)
        let almost = start.addingTimeInterval(12 * 3600 - 1)
        XCTAssertFalse(throttle.shouldSend(key: key, id: 1, interval: ReportThrottle.transactionInterval, now: almost))
    }

    func testTransactionIsSentAgainAfterTwelveHours() {
        let key = ReportThrottle.transactionKey(originalTransactionID: 100)
        throttle.markSent(key: key, id: 1, now: start)
        let later = start.addingTimeInterval(12 * 3600)
        XCTAssertTrue(throttle.shouldSend(key: key, id: 1, interval: ReportThrottle.transactionInterval, now: later))
    }

    func testNewTransactionIDBypassesThrottle() {
        // Verlängerung oder Ende der Testphase: gleiche originalTransactionID, neue Transaktions-ID.
        let key = ReportThrottle.transactionKey(originalTransactionID: 100)
        throttle.markSent(key: key, id: 1, now: start)
        XCTAssertTrue(throttle.shouldSend(key: key, id: 2, interval: ReportThrottle.transactionInterval, now: start.addingTimeInterval(60)))
    }

    func testThrottleIsTrackedPerOriginalTransactionID() {
        let first = ReportThrottle.transactionKey(originalTransactionID: 100)
        let second = ReportThrottle.transactionKey(originalTransactionID: 200)
        throttle.markSent(key: first, id: 1, now: start)
        XCTAssertTrue(throttle.shouldSend(key: second, id: 1, interval: ReportThrottle.transactionInterval, now: start.addingTimeInterval(60)))
    }

    func testFailedSendIsNotThrottled() {
        // Ohne markSent (Senden fehlgeschlagen) bleibt die Meldung beim nächsten Anlass fällig.
        let key = ReportThrottle.transactionKey(originalTransactionID: 100)
        XCTAssertTrue(throttle.shouldSend(key: key, id: 1, interval: ReportThrottle.transactionInterval, now: start))
        XCTAssertTrue(throttle.shouldSend(key: key, id: 1, interval: ReportThrottle.transactionInterval, now: start.addingTimeInterval(60)))
    }
}

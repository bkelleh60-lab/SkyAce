import XCTest
@testable import SkyAce

/// SKY-127: the local gates in front of Apple's system rating prompt.
final class ReviewPromptManagerTests: XCTestCase {

    private let suiteName = "skyace.tests.reviewPrompt"
    private var defaults: UserDefaults!   // Safe: assigned in setUp before every test.

    override func setUp() {
        super.setUp()
        UserDefaults().removePersistentDomain(forName: suiteName)
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        UserDefaults().removePersistentDomain(forName: suiteName)
        defaults = nil
        super.tearDown()
    }

    private func makeManager(version: String = "1.3") -> ReviewPromptManager {
        ReviewPromptManager(defaults: defaults, appVersion: version)
    }

    private func record(sessions: Int, goodMoments: Int, on manager: ReviewPromptManager) {
        for _ in 0..<sessions { manager.recordSession() }
        for _ in 0..<goodMoments { manager.recordGoodMoment() }
    }

    func testFreshInstallDoesNotRequest() {
        XCTAssertFalse(makeManager().shouldRequestReview)
    }

    func testTooFewSessionsDoesNotRequest() {
        let manager = makeManager()
        record(sessions: ReviewPromptManager.minimumSessions - 1,
               goodMoments: ReviewPromptManager.minimumGoodMoments,
               on: manager)
        XCTAssertFalse(manager.shouldRequestReview)
    }

    func testTooFewGoodMomentsDoesNotRequest() {
        let manager = makeManager()
        record(sessions: ReviewPromptManager.minimumSessions,
               goodMoments: ReviewPromptManager.minimumGoodMoments - 1,
               on: manager)
        XCTAssertFalse(manager.shouldRequestReview)
    }

    func testMeetingBothMinimumsRequests() {
        let manager = makeManager()
        record(sessions: ReviewPromptManager.minimumSessions,
               goodMoments: ReviewPromptManager.minimumGoodMoments,
               on: manager)
        XCTAssertTrue(manager.shouldRequestReview)
    }

    func testOnlyOneRequestPerVersion() {
        let manager = makeManager(version: "1.3")
        record(sessions: 5, goodMoments: 5, on: manager)
        manager.markRequested()
        manager.recordGoodMoment()
        XCTAssertFalse(manager.shouldRequestReview)
    }

    func testNewVersionAllowsAnotherRequest() {
        let first = makeManager(version: "1.3")
        record(sessions: 5, goodMoments: 5, on: first)
        first.markRequested()

        let next = makeManager(version: "1.4")
        XCTAssertTrue(next.shouldRequestReview)
    }

    func testCountersPersistAcrossInstances() {
        record(sessions: 2, goodMoments: 1, on: makeManager())
        let reloaded = makeManager()
        XCTAssertEqual(reloaded.sessionCount, 2)
        XCTAssertEqual(reloaded.goodMomentCount, 1)
    }

    func testMissingVersionNeverRequests() {
        let manager = makeManager(version: "")
        record(sessions: 5, goodMoments: 5, on: manager)
        XCTAssertFalse(manager.shouldRequestReview)
    }

    func testRequestWithoutWindowSceneDoesNotUseUpTheVersion() {
        let manager = makeManager()
        record(sessions: 5, goodMoments: 5, on: manager)
        manager.requestReviewIfEligible(in: nil)
        XCTAssertNil(manager.lastRequestedVersion)
        XCTAssertTrue(manager.shouldRequestReview)
    }
}

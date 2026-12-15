import XCTest
@testable import SkyAce

/// Tests the star rating contract: stars are derived from the percentage of
/// available coins collected (SKY-37), with no time condition (SKY-128).
/// Persistence (best-only) is also covered.
final class StarRatingTests: XCTestCase {

    // MARK: - Failure case

    func testZeroStarsWhenLevelNotCompleted() {
        XCTAssertEqual(
            StarRating.stars(completed: false, coinsCollected: 0, totalCoins: 10),
            0
        )
        XCTAssertEqual(
            StarRating.stars(completed: false, coinsCollected: 10, totalCoins: 10),
            0,
            "An incomplete run earns no stars even with a full coin sweep."
        )
    }

    // MARK: - One star (completed, low coin %)

    func testOneStarForCompletionWithNoCoins() {
        XCTAssertEqual(
            StarRating.stars(completed: true, coinsCollected: 0, totalCoins: 20),
            1
        )
    }

    func testOneStarJustBelowTwoStarThreshold() {
        // 49% — below the 50% two-star threshold.
        XCTAssertEqual(
            StarRating.stars(completed: true, coinsCollected: 49, totalCoins: 100),
            1
        )
    }

    func testOneStarWhenLevelHasNoCoins() {
        // Defensive: total=0 should not crash and should fall through to the
        // completion-only floor.
        XCTAssertEqual(
            StarRating.stars(completed: true, coinsCollected: 0, totalCoins: 0),
            1
        )
    }

    // MARK: - Two stars (≥50% coins)

    func testTwoStarsAtFiftyPercentCoins() {
        XCTAssertEqual(
            StarRating.stars(completed: true, coinsCollected: 10, totalCoins: 20),
            2
        )
    }

    func testTwoStarsAtSeventyNinePercentCoins() {
        // 79% — just below the 80% three-star threshold.
        XCTAssertEqual(
            StarRating.stars(completed: true, coinsCollected: 79, totalCoins: 100),
            2
        )
    }

    // MARK: - Three stars (≥80% coins)

    func testThreeStarsAtEightyPercentCoins() {
        XCTAssertEqual(
            StarRating.stars(completed: true, coinsCollected: 80, totalCoins: 100),
            3
        )
    }

    func testThreeStarsForFlawlessCoinSweep() {
        XCTAssertEqual(
            StarRating.stars(completed: true, coinsCollected: 20, totalCoins: 20),
            3
        )
    }

    // MARK: - GameState-driven results (SKY-128)

    /// Runs a `GameState` for `challenge` the way `GameScene` does: registers
    /// `spawned` coins, collects `collected` of them, then ticks 60 fps frames
    /// until the run ends. A time trial is never finished by hand: it has to
    /// end itself by running its clock down to zero, so a broken countdown
    /// fails the tests. Finish-line levels are finished by hand at
    /// `levelDuration`, standing in for the finish-line contact.
    private func playedState(for challenge: Challenge, spawned: Int, collected: Int) -> GameState {
        let state = GameState(challenge: challenge)
        state.registerCoinSpawned(count: spawned)
        for _ in 0..<collected { state.collectCoin() }

        let frame: TimeInterval = 1.0 / 60.0
        var frames = 0
        let isTimeTrial = challenge.type == .timeTrial
        // Generous cap so a time trial has room to run its whole clock down.
        let maxFrames = Int((max(challenge.levelDuration, challenge.timeTrialDuration) + 5) * 60)
        while !state.isGameOver
                && (isTimeTrial || state.elapsedTime < challenge.levelDuration)
                && frames < maxFrames {
            state.advanceTime(frame)
            frames += 1
        }
        if !isTimeTrial {
            state.finish(won: true)
        }
        return state
    }

    func testTimeTrialWinWithEightyPercentCoinsEarnsThreeStars() throws {
        // Regression for SKY-128: a time trial only ends when its clock hits
        // zero, so a rule requiring time left on the clock made 3★ unreachable
        // on levels 3 and 6.
        let timeTrials = ChallengeCatalog.all.filter { $0.type == .timeTrial }
        XCTAssertFalse(timeTrials.isEmpty, "Catalog is expected to contain time-trial levels.")

        for challenge in timeTrials {
            let state = playedState(for: challenge, spawned: 100, collected: 80)
            XCTAssertEqual(state.timeRemaining, 0, "Level \(challenge.id): the clock should run out.")
            XCTAssertTrue(state.isGameOver, "Level \(challenge.id): the run should end itself at zero.")
            XCTAssertTrue(state.didWin, "Level \(challenge.id): running out the clock is a win.")
            XCTAssertEqual(state.starsEarned, 3, "Level \(challenge.id) should award 3★ at 80% coins.")
        }
    }

    func testEveryLevelTypeUsesTheSameCoinOnlyRule() {
        for challenge in ChallengeCatalog.all {
            XCTAssertEqual(playedState(for: challenge, spawned: 100, collected: 80).starsEarned, 3,
                           "Level \(challenge.id): 80% coins is 3★.")
            XCTAssertEqual(playedState(for: challenge, spawned: 100, collected: 79).starsEarned, 2,
                           "Level \(challenge.id): 79% coins is 2★.")
            XCTAssertEqual(playedState(for: challenge, spawned: 100, collected: 49).starsEarned, 1,
                           "Level \(challenge.id): 49% coins is 1★.")
        }
    }

    // MARK: - Best-score persistence

    func testBestStarRatingNotOverwrittenByLowerScore() {
        let progress = ProgressManager.shared
        let testLevelID = 9_001 // outside the real catalog so we don't pollute play state
        let key = "skyace.starRatings"
        let defaults = UserDefaults.standard
        let originalRatings = defaults.dictionary(forKey: key)
        defer {
            if let original = originalRatings {
                defaults.set(original, forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
            // Also pull the test ID out of the completed-levels list.
            let completedKey = "skyace.completedLevels"
            if let arr = defaults.array(forKey: completedKey) as? [Int] {
                defaults.set(arr.filter { $0 != testLevelID }, forKey: completedKey)
            }
        }

        progress.markLevelCompleted(testLevelID, stars: 3)
        XCTAssertEqual(progress.starsForLevel(testLevelID), 3)

        progress.markLevelCompleted(testLevelID, stars: 1)
        XCTAssertEqual(progress.starsForLevel(testLevelID), 3,
                       "A lower star result must not overwrite a higher saved best.")
    }

    func testHigherStarRatingOverwritesLowerScore() {
        let progress = ProgressManager.shared
        let testLevelID = 9_002
        let key = "skyace.starRatings"
        let defaults = UserDefaults.standard
        let originalRatings = defaults.dictionary(forKey: key)
        defer {
            if let original = originalRatings {
                defaults.set(original, forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
            let completedKey = "skyace.completedLevels"
            if let arr = defaults.array(forKey: completedKey) as? [Int] {
                defaults.set(arr.filter { $0 != testLevelID }, forKey: completedKey)
            }
        }

        progress.markLevelCompleted(testLevelID, stars: 1)
        XCTAssertEqual(progress.starsForLevel(testLevelID), 1)

        progress.markLevelCompleted(testLevelID, stars: 3)
        XCTAssertEqual(progress.starsForLevel(testLevelID), 3)
    }
}

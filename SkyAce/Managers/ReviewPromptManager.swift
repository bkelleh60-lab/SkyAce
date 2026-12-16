import StoreKit
import UIKit

/// SKY-127: decides when to ask Apple's system rating prompt to appear.
///
/// Kids Category notes:
/// - This is the only StoreKit use in the app. It is the system review request,
///   not a purchase flow. There is no custom rating screen, no link out of the
///   app, and no reward for rating.
/// - Counters live in UserDefaults on the device. Nothing is transmitted.
/// - The system decides whether the prompt actually appears, so nothing in the
///   app may assume it was shown.
final class ReviewPromptManager {

    static let shared = ReviewPromptManager()

    // MARK: - Gating rules

    /// App launches required before the first request.
    static let minimumSessions = 3
    /// Good moments (3-star clear or smooth landing) required before a request.
    static let minimumGoodMoments = 2

    // MARK: - Keys
    private enum Key {
        static let sessionCount         = "skyace.review.sessionCount"
        static let goodMomentCount      = "skyace.review.goodMomentCount"
        static let lastRequestedVersion = "skyace.review.lastRequestedVersion"
    }

    private let defaults: UserDefaults
    private let appVersion: String

    /// - Parameters:
    ///   - defaults: store for the counters. Tests pass an isolated suite.
    ///   - appVersion: the marketing version. Defaults to the bundle's
    ///     `CFBundleShortVersionString`.
    init(defaults: UserDefaults = .standard, appVersion: String? = nil) {
        self.defaults = defaults
        self.appVersion = appVersion
            ?? (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
            ?? ""
    }

    // MARK: - Counters

    var sessionCount: Int { defaults.integer(forKey: Key.sessionCount) }
    var goodMomentCount: Int { defaults.integer(forKey: Key.goodMomentCount) }
    var lastRequestedVersion: String? { defaults.string(forKey: Key.lastRequestedVersion) }

    /// Call once per app launch.
    func recordSession() {
        defaults.set(sessionCount + 1, forKey: Key.sessionCount)
        log("session recorded")
    }

    /// Call when the player earns a good moment: a 3-star mission clear or a
    /// smooth Runway Challenge landing. Never call it for a fail or a crash.
    func recordGoodMoment() {
        defaults.set(goodMomentCount + 1, forKey: Key.goodMomentCount)
        log("good moment recorded")
    }

    // MARK: - Decision

    /// True when every local gate passes: enough sessions, enough good moments,
    /// and no request made yet for this app version.
    var shouldRequestReview: Bool {
        guard !appVersion.isEmpty else { return false }
        return sessionCount >= Self.minimumSessions
            && goodMomentCount >= Self.minimumGoodMoments
            && lastRequestedVersion != appVersion
    }

    /// Records that a request was made for the current app version, which
    /// blocks further requests until the version changes.
    func markRequested() {
        defaults.set(appVersion, forKey: Key.lastRequestedVersion)
    }

    // MARK: - Request

    /// Asks the system for the rating prompt if the local gates pass. Safe to
    /// call at any good moment; it does nothing when a gate fails or there is no
    /// window scene to present in.
    func requestReviewIfEligible(in windowScene: UIWindowScene?) {
        guard shouldRequestReview else {
            log("request skipped, gates not met")
            return
        }
        guard let windowScene = windowScene else {
            log("request skipped, no window scene")
            return
        }
        markRequested()
        log("requesting system review prompt")
        Task { @MainActor in
            AppStore.requestReview(in: windowScene)
        }
    }

    // MARK: - Debug

    private func log(_ message: String) {
        #if DEBUG
        print("[ReviewPrompt] \(message) | sessions=\(sessionCount) "
              + "goodMoments=\(goodMomentCount) "
              + "lastRequested=\(lastRequestedVersion ?? "none") version=\(appVersion)")
        #endif
    }
}

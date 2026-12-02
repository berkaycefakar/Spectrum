import Foundation
import Combine

/// Decides when to show Apple's own "rate this app" sheet.
///
/// Asked only right after a log is saved (a good moment), once someone has saved at least
/// five logs and has had the app for three days, and at most once per app version. iOS adds
/// its own cap on top (three times a year) and may still choose not to show it. There is no
/// "do you like Spectrum?" pre-question: steering only happy people to the review sheet
/// breaks App Review guideline 5.6.1.
@MainActor
final class ReviewPrompter: ObservableObject {
    static let shared = ReviewPrompter()

    /// Flips to a new value when the sheet should be requested; `ContentView` watches it.
    @Published private(set) var askToken = 0

    private let defaults = UserDefaults.standard
    private let logsKey = "spectrum.review.logsSaved"
    private let firstKey = "spectrum.review.firstSeen"
    private let versionKey = "spectrum.review.askedVersion"

    static let minLogs = 5
    static let minDays: TimeInterval = 3 * 24 * 3600

    private init() {
        if defaults.object(forKey: firstKey) == nil { defaults.set(Date(), forKey: firstKey) }
    }

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    #if DEBUG
    /// UI tests: request the sheet without the five-logs/three-days wait.
    func debugAsk() { askToken += 1 }
    #endif

    func noteLogSaved() {
        let count = defaults.integer(forKey: logsKey) + 1
        defaults.set(count, forKey: logsKey)
        guard count >= Self.minLogs,
              let first = defaults.object(forKey: firstKey) as? Date,
              Date().timeIntervalSince(first) >= Self.minDays,
              defaults.string(forKey: versionKey) != version else { return }
        defaults.set(version, forKey: versionKey)
        askToken += 1
    }
}

import UIKit
import UserNotifications
import Combine
import Supabase

/// Push notifications: asks once, registers with APNs and stores this device's token in
/// `device_tokens` so the backend can reach the signed-in user.
@MainActor
final class PushManager: NSObject, UNUserNotificationCenterDelegate {
    static let shared = PushManager()

    /// Asks for permission the first time (later calls just re-register, which is how iOS
    /// hands back a token that may have changed).
    func registerIfSignedIn() async {
        if DemoMode.isOn { return }
        guard (try? await SupabaseManager.shared.getCurrentUser()) != nil else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .notDetermined:
            let granted = (try? await center.requestAuthorization(options: [.alert, .badge, .sound])) ?? false
            guard granted else { return }
        case .authorized, .provisional, .ephemeral:
            break
        default:
            return
        }
        UIApplication.shared.registerForRemoteNotifications()
    }

    func didRegister(token data: Data) {
        let token = data.map { String(format: "%02x", $0) }.joined()
        Task { await SupabaseManager.shared.saveDeviceToken(token) }
    }

    /// A tapped notification: open the screen it is about.
    ///
    /// The completion-handler form on purpose. The `async` overload let Swift call UIKit's
    /// completion handler from a background thread, which trips an assertion in
    /// `UIApplication` and kills the app — so tapping any notification crashed Spectrum.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let info = response.notification.request.content.userInfo
        let route = info["route"] as? String
        let comment = (info["comment"] as? String).flatMap(UUID.init(uuidString:))
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                PushRouter.shared.focusComment = comment
                PushRouter.shared.open(route)
            }
            completionHandler()
        }
    }

    /// Show banners while the app is open too.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        DispatchQueue.main.async { completionHandler([.banner, .sound, .list]) }
    }
}

/// Hands a tapped notification's destination to the UI. `ContentView` switches to Activity and
/// `ActivityView` pushes the route onto its stack. Held until consumed, so a tap that launched
/// the app still lands once the screens exist.
@MainActor
final class PushRouter: ObservableObject {
    static let shared = PushRouter()
    @Published var pending: AppRoute?
    /// A comment the tapped notification was about; the log screen scrolls to it and
    /// highlights it, then clears this.
    var focusComment: UUID?

    /// Routes come from the `push` Edge Function: `user:<uuid>`, `log:<reviewId>:<trackId>`,
    /// `album:<collectionId>`, `artist:<name>`, `shares`.
    func open(_ raw: String?) {
        guard let raw else { return }
        let parts = raw.split(separator: ":", maxSplits: 2).map(String.init)
        switch parts.first {
        case "user":
            if parts.count > 1, let id = UUID(uuidString: parts[1]) { pending = .user(id) }
        case "log":
            if parts.count > 2, let id = UUID(uuidString: parts[1]), let track = Int64(parts[2]) {
                pending = .activityLog(reviewId: id, trackId: track)
            }
        case "album":
            if parts.count > 1, let id = Int64(parts[1]) { pending = .activityAlbum(id) }
        case "artist":
            if parts.count > 1 { pending = .artist(name: parts[1].removingPercentEncoding ?? parts[1], id: nil) }
        case "shares":
            pending = .shares
        default:
            break
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    /// The delegate has to be in place before launch finishes, or a tap that cold-starts the
    /// app is delivered to nobody.
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = PushManager.shared
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        Task { @MainActor in PushManager.shared.didRegister(token: deviceToken) }
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        debugLog("APNs registration failed: \(error)")
    }
}

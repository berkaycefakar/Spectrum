import SwiftUI
import UserNotifications

/// One switch per kind of push. Stored in `notification_prefs`; the `push` Edge Function reads
/// it before sending. Defaults match the server: everything on except friends' new logs.
nonisolated struct NotificationPrefs: Codable, Sendable, Equatable {
    var follows = true
    var likes = true
    var comments = true
    var replies = true
    var comment_likes = true
    var shares = true
    var friend_logs = false
}

struct NotificationSettingsView: View {
    @State private var prefs = NotificationPrefs()
    @State private var loaded = false
    @State private var systemAllowed = true
    @State private var saveError = false
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            ScrollView {
                VStack(spacing: 22) {
                    if !systemAllowed { systemOffBanner }

                    settingsGroup(String(localized: "People", bundle: appStringsBundle)) {
                        toggle("person.badge.plus", "#5AC8FA",
                               String(localized: "New followers", bundle: appStringsBundle),
                               String(localized: "When someone follows you", bundle: appStringsBundle), \.follows)
                        divider
                        toggle("paperplane.fill", "#34DC78",
                               String(localized: "Songs sent to you", bundle: appStringsBundle),
                               String(localized: "When a friend sends you a song or album", bundle: appStringsBundle), \.shares)
                        divider
                        toggle("music.note.list", "#9652FF",
                               String(localized: "Friends' new logs", bundle: appStringsBundle),
                               String(localized: "When someone you follow logs a song or album", bundle: appStringsBundle), \.friend_logs)
                    }

                    settingsGroup(String(localized: "Your logs", bundle: appStringsBundle)) {
                        toggle("heart.fill", "#FF2D55",
                               String(localized: "Likes", bundle: appStringsBundle),
                               String(localized: "When someone likes your log", bundle: appStringsBundle), \.likes)
                        divider
                        toggle("bubble.left.fill", "#FF9500",
                               String(localized: "Comments", bundle: appStringsBundle),
                               String(localized: "When someone comments on your log", bundle: appStringsBundle), \.comments)
                    }

                    settingsGroup(String(localized: "Conversations", bundle: appStringsBundle)) {
                        toggle("bubble.left.and.bubble.right.fill", "#0A84FF",
                               String(localized: "Replies", bundle: appStringsBundle),
                               String(localized: "New comments on logs you commented on", bundle: appStringsBundle), \.replies)
                        divider
                        toggle("hand.thumbsup.fill", "#FFD60A",
                               String(localized: "Comment likes", bundle: appStringsBundle),
                               String(localized: "When someone likes your comment", bundle: appStringsBundle), \.comment_likes)
                    }

                    if saveError {
                        Text("Couldn't save. Check your connection.", bundle: appStringsBundle)
                            .font(.footnote)
                            .foregroundStyle(Color(hex: "#FF453A"))
                    }
                }
                .padding(.vertical, 20)
            }
            .opacity(loaded ? 1 : 0.4)
            .disabled(!loaded)
        }
        .navigationTitle(Text("Notifications", bundle: appStringsBundle))
        .navigationBarTitleDisplayMode(.inline)
        .task {
            prefs = await SupabaseManager.shared.fetchNotificationPrefs()
            loaded = true
            await refreshSystemStatus()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await refreshSystemStatus() } }
        }
        .onChange(of: prefs) { old, new in
            guard loaded, old != new else { return }
            Task {
                do {
                    try await SupabaseManager.shared.saveNotificationPrefs(new)
                    saveError = false
                } catch {
                    saveError = true
                }
            }
        }
    }

    private func refreshSystemStatus() async {
        let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        systemAllowed = status != .denied
    }

    /// Switched off in iOS Settings: none of the toggles below can do anything until then.
    private var systemOffBanner: some View {
        Button {
            if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "bell.slash.fill")
                    .foregroundStyle(Color(hex: "#FF9500"))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Notifications are off for Spectrum", bundle: appStringsBundle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                    Text("Turn them on in iOS Settings", bundle: appStringsBundle)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.6))
                }
                Spacer()
                Image(systemName: "arrow.up.right")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white.opacity(0.4))
            }
            .padding(14)
            .background(Color(hex: "#FF9500").opacity(0.14), in: RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color(hex: "#FF9500").opacity(0.35), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .padding(.horizontal)
    }

    private func settingsGroup<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.footnote.weight(.semibold))
                .textCase(.uppercase)
                .tracking(0.4)
                .foregroundStyle(.white.opacity(0.45))
                .padding(.horizontal, 6)
            VStack(spacing: 0) { content() }
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
                .overlay(RoundedRectangle(cornerRadius: 20).stroke(.white.opacity(0.1), lineWidth: 1))
        }
        .padding(.horizontal)
    }

    private var divider: some View {
        Divider().overlay(.white.opacity(0.08)).padding(.leading, 58)
    }

    private func toggle(_ icon: String, _ tint: String, _ title: String, _ detail: String,
                        _ key: WritableKeyPath<NotificationPrefs, Bool>) -> some View {
        Toggle(isOn: Binding(get: { prefs[keyPath: key] }, set: { prefs[keyPath: key] = $0 })) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(Color(hex: tint), in: RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.body).foregroundStyle(.white)
                    Text(detail).font(.caption).foregroundStyle(.white.opacity(0.5))
                }
            }
        }
        .tint(Color(hex: "#34C759"))
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

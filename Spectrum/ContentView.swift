import SwiftUI
import StoreKit
import UIKit
import UserNotifications

struct ContentView: View {
    @StateObject private var sessionStore = SessionStore.shared
    @StateObject private var musicAuth = MusicAuthorizationStore.shared
    @State private var selectedTab = 0
    @State private var showAuthView = false
    @ObservedObject private var audioManager = AudioManager.shared
    @ObservedObject private var pushRouter = PushRouter.shared
    @ObservedObject private var reviewPrompter = ReviewPrompter.shared
    @Environment(\.requestReview) private var requestReview
    /// Set when the mini-player is tapped; presents that track's page over whatever tab the
    /// user is on.
    @State private var nowPlayingTrack: Track?
    
    init() {
        // Customize Tab Bar Appearance for Glassmorphism.
        // Kept for the system bar — `SpectrumTabBar` currently stands in for it, but this is
        // what the bar looks like the moment the custom one is taken back out.
        let appearance = UITabBarAppearance()
        appearance.configureWithTransparentBackground()
        
        // Glass Effect Background
        appearance.backgroundEffect = UIBlurEffect(style: .systemUltraThinMaterialDark)
        appearance.backgroundColor = UIColor.black.withAlphaComponent(0.3)
        
        // Item Colors
        let itemAppearance = UITabBarItemAppearance()
        itemAppearance.normal.iconColor = UIColor.white.withAlphaComponent(0.5)
        itemAppearance.normal.titleTextAttributes = [.foregroundColor: UIColor.white.withAlphaComponent(0.5)]
        
        itemAppearance.selected.iconColor = UIColor(Color.spectrumAccent)
        itemAppearance.selected.titleTextAttributes = [.foregroundColor: UIColor(Color.spectrumAccent)]
        
        appearance.stackedLayoutAppearance = itemAppearance
        appearance.inlineLayoutAppearance = itemAppearance
        appearance.compactInlineLayoutAppearance = itemAppearance
        
        UITabBar.appearance().standardAppearance = appearance
        UITabBar.appearance().scrollEdgeAppearance = appearance
    }
    
    var body: some View {
        Group {
            if DemoMode.isOn {
                mainTabView
            } else if sessionStore.isLoading {
                // Branded splash while the session is being restored.
                SplashView()
            } else if sessionStore.isAuthenticated {
                // User is logged in - show main app
                mainTabView
            } else {
                // User is not logged in - show welcome/auth flow
                if showAuthView {
                    AuthView(isAuthenticated: .constant(false), onSuccess: {
                        // After successful auth, SessionStore is already updated
                        showAuthView = false
                    })
                } else {
                    LandingView(onGetStarted: {
                        showAuthView = true
                    })
                }
            }
        }
        // Every screen paints its own black background, so a light-mode device rendered
        // system alerts, action sheets and the photo picker light-on-black.
        .preferredColorScheme(.dark)
        .task {
            launchTrace("first frame (ContentView task)")
            #if DEBUG
            // UI tests: lets a demo-mode run receive `simctl push` banners.
            if ProcessInfo.processInfo.arguments.contains("-askReview") {
                try? await Task.sleep(for: .seconds(4))
                ReviewPrompter.shared.debugAsk()
            }
            if ProcessInfo.processInfo.arguments.contains("-askPush") {
                _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
            }
            #endif
            await sessionStore.checkSession()
        }
        .fullScreenCover(isPresented: musicAccessBinding) {
            MusicAccessView {
                musicAuth.hasDismissedExplainer = true
            }
        }
        .fullScreenCover(isPresented: usernameBinding) {
            UsernameSetupView()
                .interactiveDismissDisabled()
        }
        // Sits above everything, signed in or not: the reset link has already established a
        // session, so this has to be the thing the user lands on.
        .fullScreenCover(isPresented: $sessionStore.isPasswordRecovery) {
            NewPasswordView(mode: .recovery) {
                sessionStore.endPasswordRecovery()
            }
        }
    }

    /// No way out but picking one: an unnamed account can't be found, followed or credited.
    private var usernameBinding: Binding<Bool> {
        Binding(get: {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-forceUsernameSetup") { return true }
            #endif
            return !DemoMode.isOn && sessionStore.needsUsername
        }, set: { _ in })
    }

    /// Only worth interrupting a signed-in user — the landing and auth screens work fine
    /// without catalog access.
    private var musicAccessBinding: Binding<Bool> {
        Binding(
            get: { sessionStore.isAuthenticated && !sessionStore.needsUsername && musicAuth.shouldShowExplainer },
            set: { isPresented in
                if !isPresented { musicAuth.hasDismissedExplainer = true }
            }
        )
    }
    
    // MARK: - Main Tab View
    /// The system bar is hidden and `SpectrumTabBar` stands in for it: the system one can't
    /// drop its labels or shrink on scroll. Note the scroll state is observed inside the bar,
    /// not here — observing it at this level rebuilt all four screens on every collapse.
    private var mainTabView: some View {
        ZStack(alignment: .bottom) {
            TabView(selection: $selectedTab) {
                // 1. Home Feed
                FeedView()
                    .toolbar(.hidden, for: .tabBar)
                    .tag(0)

                // 2. Search & Discovery
                SearchDiscoveryView()
                    .toolbar(.hidden, for: .tabBar)
                    .tag(1)

                // 3. Activity / Notifications
                ActivityView()
                    .toolbar(.hidden, for: .tabBar)
                    .tag(2)

                // 4. Profile
                ProfileView()
                    .toolbar(.hidden, for: .tabBar)
                    .tag(3)
            }
            .tint(Color.spectrumAccent) // Neon Purple Tint

            VStack(spacing: 8) {
                // Sits above the tab bar rather than inside a screen: a preview started in
                // the feed keeps playing after you switch to Discover, and the control has
                // to follow it. Animated on `currentTrackId` so it slides rather than pops.
                MiniPlayer { track in
                    // Route into whichever tab is open, so tapping it doesn't also teleport
                    // the user somewhere else.
                    nowPlayingTrack = track
                }
                .padding(.horizontal, 22)

                SpectrumTabBar(selection: $selectedTab)
                    .padding(.bottom, 6)
            }
            // Stays put when the search keyboard comes up instead of riding above it.
            .ignoresSafeArea(.keyboard, edges: .bottom)
            .animation(.spring(response: 0.34, dampingFraction: 0.85), value: audioManager.currentTrackId)
        }
        .onChange(of: selectedTab) { _, newTab in
            TabBarScrollState.shared.activate(tab: newTab)
        }
        // A tapped notification: Activity is where social news lives, and its stack opens it.
        .onReceive(pushRouter.$pending) { route in
            if route != nil { selectedTab = 2 }
        }
        // After a log is saved: wait for its sheet to finish closing, then ask.
        .onChange(of: reviewPrompter.askToken) { _, _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                requestReview()
            }
        }
        // Presented rather than pushed: the mini-player is above every tab's navigation
        // stack, so there is no one stack to push onto.
        .sheet(item: $nowPlayingTrack) { track in
            NavigationStack {
                TrackDetailView(track: track)
            }
            .preferredColorScheme(.dark)
        }
    }
}

#Preview {
    ContentView()
}

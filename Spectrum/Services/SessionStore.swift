import Foundation
import Supabase
import SwiftUI
import Combine

/// App-wide authentication state manager
/// Provides reactive auth state via @Published properties
@MainActor
class SessionStore: ObservableObject {
    static let shared = SessionStore()
    
    // MARK: - Published State
    @Published var currentUser: User?
    @Published var currentProfile: Profile?
    @Published var isLoading: Bool = true
    @Published var errorMessage: String?
    /// True from the moment a password-recovery link is opened until a new password is saved
    /// (or the user backs out).
    @Published var isPasswordRecovery: Bool = false
    
    /// Returns true if user is authenticated
    var isAuthenticated: Bool {
        currentUser != nil
    }
    
    private init() {
        Task { await startAuthStateListener() }
    }
    
    /// Listens to Supabase auth changes so we auto-update after email confirmation / login.
    private func startAuthStateListener() async {
        for await (event, session) in SupabaseManager.shared.client.auth.authStateChanges {
            launchTrace("auth event \(event) expired=\(session?.isExpired ?? false)")
            // Second signal for password recovery. The SDK only emits this from the
            // implicit-flow handler, so `AuthDeepLink` covers the PKCE case from the URL.
            if event == .passwordRecovery {
                if let session { self.currentUser = session.user }
                self.isPasswordRecovery = true
                self.isLoading = false
                continue
            }

            // Whoever is signed in now, the previous account's blocked-user list must not
            // survive into their session: it silently filters the feed, and the Settings
            // screen would disagree with what the feed shows.
            if event == .signedIn || event == .signedOut {
                await SupabaseManager.shared.invalidateBlockedCache()
            }

            guard [.initialSession, .signedIn, .tokenRefreshed].contains(event) else {
                if event == .signedOut {
                    self.currentUser = nil
                    self.currentProfile = nil
                }
                continue
            }
            if let session = session {
                self.currentUser = session.user
                await loadProfile()
            } else {
                self.currentUser = nil
                self.currentProfile = nil
            }
            self.isLoading = false
        }
    }
    
    // MARK: - Session Check
    
    /// Check for existing session on app launch
    func checkSession() async {
        launchTrace("checkSession start")
        isLoading = true
        errorMessage = nil
        
        do {
            if let user = try await SupabaseManager.shared.getCurrentUser() {
                self.currentUser = user
                launchTrace("session found")
                // The profile loads behind the feed: nothing on the first screen needs it,
                // and waiting for it kept the splash up for another round trip.
                isLoading = false
                Task { await loadProfile() }
            } else {
                self.currentUser = nil
                self.currentProfile = nil
            }
        } catch {
            debugLog("Session check error: \(error)")
            self.currentUser = nil
            self.currentProfile = nil
        }
        
        isLoading = false
    }
    
    // MARK: - Sign In
    
    /// - Important: this must NOT set `isLoading`.
    ///
    /// `ContentView` renders `SplashView` whenever `isLoading` is true, so flipping it here
    /// tore `AuthView` off the screen the instant the user tapped Log In. The error was then
    /// assigned to a view that no longer existed, and when the request finished SwiftUI built
    /// a *fresh* `AuthView` with an empty `errorMessage` — which is why a wrong password
    /// looked like nothing happening at all. `isLoading` means "restoring the session at
    /// launch"; an in-flight form submission is the form's own local state.
    func signIn(email: String, password: String) async throws {
        errorMessage = nil

        do {
            try await SupabaseManager.shared.signIn(email: email, password: password)

            // After successful sign in, get the user
            if let user = try await SupabaseManager.shared.getCurrentUser() {
                self.currentUser = user
                // Covers accounts created while email confirmation was on, whose profile row
                // could not be written at sign-up time.
                _ = try? await SupabaseManager.shared.ensureProfile(
                    userId: user.id,
                    preferredUsername: user.email
                )
                await loadProfile()
            }
        } catch {
            errorMessage = error.localizedDescription
            throw error
        }
    }

    // MARK: - Social sign-in

    func signInWithApple(idToken: String, nonce: String, fullName: String?) async throws {
        errorMessage = nil
        do {
            suggestedUsername = fullName
            try await SupabaseManager.shared.signInWithApple(idToken: idToken, nonce: nonce, fullName: fullName)
            await refreshAfterExternalSignIn()
        } catch {
            errorMessage = error.localizedDescription
            throw error
        }
    }

    func signInWithGoogle() async throws {
        errorMessage = nil
        do {
            try await SupabaseManager.shared.signInWithGoogle()
            await refreshAfterExternalSignIn()
        } catch {
            errorMessage = error.localizedDescription
            throw error
        }
    }

    private func refreshAfterExternalSignIn() async {
        if let user = try? await SupabaseManager.shared.getCurrentUser() {
            self.currentUser = user
            await loadProfile()
        }
    }

    // MARK: - Password reset

    func sendPasswordReset(email: String) async throws {
        try await SupabaseManager.shared.sendPasswordReset(email: email)
    }

    /// Called when a `type=recovery` callback arrives, so the UI can put the "choose a new
    /// password" screen in front of everything else.
    func beginPasswordRecovery() {
        isPasswordRecovery = true
    }

    func endPasswordRecovery() {
        isPasswordRecovery = false
    }

    /// Sets a new password for the signed-in account.
    ///
    /// The recovery link signs the user in first, which is what makes this authorised — it is
    /// also why the recovery screen must be shown: without it the link would log someone in
    /// and leave the password they'd forgotten still in place.
    func updatePassword(_ newPassword: String) async throws {
        try await SupabaseManager.shared.updatePassword(newPassword)
        isPasswordRecovery = false
    }

    /// An ordinary change from Settings: the current password has to be right first.
    func changePassword(current: String, new newPassword: String) async throws {
        try await SupabaseManager.shared.changePassword(current: current, new: newPassword)
    }
    
    // MARK: - Sign Up
    
    /// Same `isLoading` rule as `signIn` — see the note there.
    @discardableResult
    func signUp(email: String, password: String, username: String) async throws -> SupabaseManager.SignUpOutcome {
        errorMessage = nil

        do {
            let outcome = try await SupabaseManager.shared.signUp(
                email: email,
                password: password,
                username: username
            )

            // Straight into the app — no "now go and log in with the details you just typed".
            if outcome == .signedIn, let user = try await SupabaseManager.shared.getCurrentUser() {
                self.currentUser = user
                await loadProfile()
            }

            return outcome
        } catch {
            errorMessage = error.localizedDescription
            throw error
        }
    }
    
    // MARK: - Sign Out
    
    func signOut() async {
        isLoading = true
        errorMessage = nil
        
        do {
            try await SupabaseManager.shared.signOut()
        } catch {
            // Logged, not surfaced. The local state is cleared either way below: a failed
            // network round-trip used to leave `currentUser` set, so the app kept showing the
            // signed-in tabs after the user asked to leave — and after deleting their
            // account, where the second sign-out call naturally fails because the session is
            // already gone.
            debugLog("Sign out request failed (clearing local session anyway):", error)
        }

        self.currentUser = nil
        self.currentProfile = nil
        // Silence any preview still running. The mini-player is only drawn inside the signed-
        // in tabs, so without this the sound carries on over the login screen with nothing
        // left on screen to stop it.
        AudioManager.shared.stop()
        ActivityBadgeStore.shared.reset()
        // The cached home feed belongs to the account that just left.
        FeedCache.clear()
        isLoading = false
    }
    
    /// Apple and Google sign-ups arrive with no username: the database creates the profile
    /// row empty before the app gets a chance to name it. Until one is picked the person is
    /// unsearchable and shows up as "Anonymous", so the app asks before anything else.
    var needsUsername: Bool {
        guard isAuthenticated, let profile = currentProfile else { return false }
        return (profile.username ?? "").trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// The name Apple shares on the very first sign-in only, kept to prefill the picker.
    var suggestedUsername: String?

    // MARK: - Profile Loading
    
    func loadProfile() async {
        guard let userId = currentUser?.id else { return }
        
        do {
            let profile = try await SupabaseManager.shared.getProfile(userId: userId)
            self.currentProfile = profile
        } catch {
            debugLog("Failed to load profile: \(error)")
            // Don't set error message - profile might not exist yet
        }
    }
    
    /// Refresh profile after updates
    func refreshProfile() async {
        await loadProfile()
    }
}

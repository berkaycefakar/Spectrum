import Foundation
import Supabase

final class SupabaseManager {
    static let shared = SupabaseManager()
    
    // Configuration Placeholders
    private let supabaseURL = URL(string: "https://ysgbqlltzdhgsezukxxm.supabase.co")!
    // FIX: Ensure the key is on a single line without breaks
    private let supabaseKey = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6InlzZ2JxbGx0emRoZ3NlenVreHhtIiwicm9sZSI6ImFub24iLCJpYXQiOjE3NjkwMDU2NTYsImV4cCI6MjA4NDU4MTY1Nn0.C6cpEojPrZw4DEHNTePMEhrn0cikqfZ9oUvCEN63LLQ"
    
    /// Deep link used by Supabase email confirmations / magic links.
    /// You must also add this to Supabase Dashboard → Auth → URL Configuration → Redirect URLs.
    private let authRedirectURL = URL(string: "spectrum://auth-callback")!
    
    let client: SupabaseClient

    /// Rows per page for the lists that grow without limit — profile logs and the feed.
    /// Sized so the first page fills a screen with room to spare, because that page also
    /// decides how many ids get sent to MusicKit for artwork.
    static let pageSize = 30

    /// Blocked-user ids, cached for a minute: the feed, search, activity and profile screens
    /// all need this on every load, and it only changes when the user blocks someone.
    ///
    /// An actor rather than two stored properties. Every method here is `nonisolated async`,
    /// so each one resumes on an arbitrary cooperative thread — and the feed refresh, the
    /// activity tab's `.task` and the four parallel searches in Discover routinely overlap.
    /// Concurrent writes to a plain `Set<UUID>?` are a torn write on a refcounted box, i.e. a
    /// crash in `swift_release`, not just a stale read.
    private let blockedCache = BlockedIdsCache()

    private init() {
        let options = SupabaseClientOptions(
            auth: SupabaseClientOptions.AuthOptions(
                redirectToURL: authRedirectURL,
                emitLocalSessionAsInitialSession: true
            )
        )
        self.client = SupabaseClient(supabaseURL: supabaseURL, supabaseKey: supabaseKey, options: options)
    }
    
    // MARK: - Auth
    
    /// Returns the currently authenticated user, or nil if not logged in.
    /// In Supabase Swift 2.x, session is accessed via currentSession (sync) or session (async).
    func getCurrentUser() async throws -> User? {
        // Use currentSession for synchronous access - returns nil if not logged in
        return client.auth.currentSession?.user
    }
    
    func signIn(email: String, password: String) async throws {
        try await client.auth.signIn(email: email, password: password)
    }
    
    /// What happened after a sign-up attempt — the caller needs to know whether it can send
    /// the user straight into the app or has to ask them to check their inbox.
    enum SignUpOutcome {
        /// A session exists: the user is already logged in, no second trip through the form.
        case signedIn
        /// The Supabase project has "Confirm email" switched on, so there is no session yet.
        case needsEmailConfirmation
    }

    @discardableResult
    func signUp(email: String, password: String, username: String) async throws -> SignUpOutcome {
        // 1. Create Auth User
        let response = try await client.auth.signUp(
            email: email,
            password: password,
            data: ["username": .string(username)],
            redirectTo: authRedirectURL
        )

        // 2. With email confirmation enabled there is no session yet, so we are still an
        //    anonymous caller — writing the profile row here would be refused by RLS and the
        //    user would see a scary error for an account that was actually created fine.
        //    `ensureProfile` runs on their first real sign-in instead.
        guard response.session != nil else {
            return .needsEmailConfirmation
        }

        try await ensureProfile(userId: response.user.id, preferredUsername: username)
        return .signedIn
    }

    /// Creates the `profiles` row if this account doesn't have one yet.
    ///
    /// Needed on every entry path, not just sign-up: Apple and Google hand us an account with
    /// no username at all, and email sign-ups whose profile insert was deferred (see above)
    /// arrive here on their first sign-in. Safe to call repeatedly.
    @discardableResult
    func ensureProfile(userId: UUID, preferredUsername: String?) async throws -> Profile {
        if let existing = try? await getProfile(userId: userId) {
            return existing
        }

        // No usable name: create the row unnamed and let `UsernameSetupView` ask for one.
        guard let base = Self.sanitizedUsername(preferredUsername) else {
            let profile = Profile(id: userId, username: nil, avatarUrl: nil, bio: nil)
            try await client.from("profiles").insert(profile).execute()
            return profile
        }

        // `profiles.username` is unique, so a taken name has to be nudged rather than retried
        // forever — three attempts is plenty and keeps sign-in from hanging on a bad day.
        for attempt in 0..<3 {
            let candidate = attempt == 0 ? base : "\(base)\(Int.random(in: 1000...9999))"
            let profile = Profile(id: userId, username: candidate, avatarUrl: nil, bio: nil)
            do {
                try await client.from("profiles").insert(profile).execute()
                return profile
            } catch {
                let message = error.localizedDescription
                let isDuplicate = message.contains("duplicate key") || message.contains("profiles_username_key")
                guard isDuplicate, attempt < 2 else { throw error }
            }
        }

        return try await getProfile(userId: userId)
    }

    /// Turns an email address or a person's name into something usable as a username.
    private static func sanitizedUsername(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        let localPart = raw.split(separator: "@").first.map(String.init) ?? raw
        let allowed = localPart.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "_" }
        let trimmed = String(allowed.prefix(20))
        return trimmed.count >= 3 ? trimmed : nil
    }

    // MARK: - Social sign-in

    /// Exchanges an Apple identity token for a Supabase session.
    ///
    /// Apple only discloses the user's name on the *very first* authorization, so the caller
    /// passes it through here — after that it is gone for good and we fall back to the email.
    func signInWithApple(idToken: String, nonce: String, fullName: String?) async throws {
        let session = try await client.auth.signInWithIdToken(
            credentials: .init(provider: .apple, idToken: idToken, nonce: nonce)
        )
        try await ensureProfile(
            userId: session.user.id,
            // Never the email: a username is public.
            preferredUsername: fullName
        )
    }

    /// Google sign-in through the system browser sheet.
    ///
    /// Deliberately the OAuth web flow rather than the GoogleSignIn SDK: it needs no extra
    /// dependency, no client-id in the bundle, and Supabase already owns the redirect.
    /// Requires Google to be enabled in Supabase → Auth → Providers, and
    /// `spectrum://auth-callback` listed under Redirect URLs.
    func signInWithGoogle() async throws {
        let session = try await client.auth.signInWithOAuth(
            provider: .google,
            redirectTo: authRedirectURL
        )
        try await ensureProfile(
            userId: session.user.id,
            preferredUsername: nil
        )
    }

    // MARK: - Password reset

    /// Sends the "reset your password" email. Always report success to the caller even for an
    /// address with no account — telling a stranger which emails are registered is a
    /// disclosure we don't need to make.
    func sendPasswordReset(email: String) async throws {
        try await client.auth.resetPasswordForEmail(email, redirectTo: authRedirectURL)
    }

    /// Replaces the password on the currently signed-in account.
    ///
    /// Only for a session a recovery link just created. An ordinary change from Settings goes
    /// through `changePassword(current:new:)`, so a borrowed unlocked phone or a stolen token
    /// can't swap the password and keep the account.
    func updatePassword(_ newPassword: String) async throws {
        try await client.auth.update(user: UserAttributes(password: newPassword))
    }

    enum PasswordChangeError: LocalizedError {
        case wrongCurrent
        var errorDescription: String? {
            String(localized: "Your current password isn't right.", bundle: appStringsBundle)
        }
    }

    /// Checks the current password by signing in with it again, then sets the new one.
    func changePassword(current: String, new newPassword: String) async throws {
        guard let email = client.auth.currentSession?.user.email else { throw PasswordChangeError.wrongCurrent }
        do {
            _ = try await client.auth.signIn(email: email, password: current)
        } catch {
            // Being offline isn't a wrong password; let the caller say so.
            if (error as NSError).domain == NSURLErrorDomain { throw error }
            throw PasswordChangeError.wrongCurrent
        }
        try await client.auth.update(user: UserAttributes(password: newPassword))
    }

    /// True when the account signs in with email and password (not only Apple or Google), so
    /// there is a current password to change.
    var hasPasswordSignIn: Bool {
        client.auth.currentSession?.user.identities?.contains { $0.provider == "email" } ?? false
    }
    
    func signOut() async throws {
        // Stop pushes to this phone for the account that's leaving. Best effort: a failed
        // delete must never block signing out.
        if let token = UserDefaults.standard.string(forKey: "spectrum.apnsToken") {
            _ = try? await client.from("device_tokens").delete().eq("token", value: token).execute()
        }
        try await client.auth.signOut()
    }

    // MARK: - Push

    /// Stores this phone's APNs token against the signed-in account (one row per token; a
    /// phone that changes hands moves to the new account).
    func saveDeviceToken(_ token: String) async {
        guard let user = try? await getCurrentUser() else { return }
        nonisolated struct Row: Encodable, Sendable {
            let token: String
            let user_id: UUID
            let environment: String
            let updated_at: Date
            /// Push text is written on the server, so it needs to know which language to use.
            let lang: String
        }
        #if DEBUG
        let env = "development"
        #else
        let env = "production"
        #endif
        do {
            try await client.from("device_tokens")
                .upsert(Row(token: token, user_id: user.id, environment: env, updated_at: Date(), lang: Self.pushLanguage), onConflict: "token")
                .execute()
            UserDefaults.standard.set(token, forKey: "spectrum.apnsToken")
        } catch {
            debugLog("Saving device token failed: \(error)")
        }
    }

    /// The app's language if one was picked in Settings, else the phone's.
    nonisolated static var pushLanguage: String {
        switch UserDefaults.standard.string(forKey: "spectrum.language") {
        case "turkish": return "tr"
        case "english": return "en"
        default: return (Locale.preferredLanguages.first ?? "en").hasPrefix("tr") ? "tr" : "en"
        }
    }

    // MARK: - Notification preferences

    func fetchNotificationPrefs() async -> NotificationPrefs {
        guard let user = try? await getCurrentUser() else { return NotificationPrefs() }
        let rows: [NotificationPrefs] = (try? await client.from("notification_prefs")
            .select("follows, likes, comments, replies, comment_likes, shares, friend_logs")
            .eq("user_id", value: user.id).limit(1).execute().value) ?? []
        return rows.first ?? NotificationPrefs()
    }

    func saveNotificationPrefs(_ prefs: NotificationPrefs) async throws {
        guard let user = try await getCurrentUser() else { return }
        nonisolated struct Row: Encodable, Sendable {
            let user_id: UUID
            let prefs: NotificationPrefs
            let updated_at: Date
            func encode(to encoder: Encoder) throws {
                try prefs.encode(to: encoder)
                var c = encoder.container(keyedBy: K.self)
                try c.encode(user_id, forKey: .user_id)
                try c.encode(updated_at, forKey: .updated_at)
            }
            enum K: String, CodingKey { case user_id, updated_at }
        }
        try await client.from("notification_prefs")
            .upsert(Row(user_id: user.id, prefs: prefs, updated_at: Date()), onConflict: "user_id")
            .execute()
    }

    // MARK: - Account Deletion

    /// Erases everything this account owns, then signs out.
    ///
    /// App Store Review Guideline 5.1.1(v) requires any app that lets a user *create* an
    /// account to let them delete it from inside the app. Spectrum had sign-up but no way
    /// out, which is a straightforward rejection.
    ///
    /// Prefers the `delete-user` Edge Function (`supabase/functions/delete-user`), which is the
    /// only thing that can remove the `auth.users` row — that needs the service-role key, and
    /// shipping that key inside the app would hand every user full admin access to the
    /// database. If the function isn't deployed yet, this falls back to clearing everything the
    /// app itself owns, which leaves an orphaned auth row holding only the email address.
    func deleteAccount() async throws {
        do {
            try await client.functions.invoke("delete-user")
            // The server has already destroyed the account; all that's left is the local
            // session. Sign-out failures are ignored: the account is gone either way, and
            // `SessionStore` clears local state regardless.
            try? await client.auth.signOut()
            return
        } catch {
            // Only a *missing* function is a reason to fall back. Any other status means the
            // function ran and failed partway — swallowing that told the user their account
            // was deleted while the auth.users row survived, so they could never re-register
            // with the same address. That is exactly the 5.1.1(v) rejection this code exists
            // to prevent, and it was invisible because the error was only printed.
            guard Self.isFunctionMissing(error) else { throw error }
            debugLog("delete-user Edge Function not deployed, falling back to client-side deletion:", error)
        }

        try await deleteAccountClientSide()
    }

    /// True when the Edge Function simply isn't deployed, as opposed to having failed.
    private static func isFunctionMissing(_ error: Error) -> Bool {
        if let functionsError = error as? FunctionsError,
           case let .httpError(code, _) = functionsError {
            return code == 404
        }
        // No network at all: the function may well be there, but the client-side path can't
        // reach the database either, so it will surface its own error a moment later.
        let urlError = error as? URLError
        return urlError?.code == .notConnectedToInternet || urlError?.code == .cannotFindHost
    }

    /// Fallback path: erases everything the app owns, then signs out.
    ///
    /// Order matters. Owned content goes first, then the follow graph, then the avatar, then
    /// the profile row — so that if the run is interrupted we never leave a profile pointing
    /// at content that no longer exists (a half-deleted profile still reads as a live user).
    private func deleteAccountClientSide() async throws {
        guard let user = try await getCurrentUser() else {
            throw NSError(
                domain: "Spectrum",
                code: 401,
                userInfo: [NSLocalizedDescriptionKey: String(localized: "User not logged in", bundle: appStringsBundle)]
            )
        }
        let userId = user.id

        // 1. Everything the user wrote.
        for table in ["reviews", "album_reviews", "artist_reviews"] {
            try await client.from(table).delete().eq("user_id", value: userId).execute()
        }

        // 2. The follow graph, in both directions — otherwise other people keep a follower
        //    that no longer exists and their counts stay wrong forever.
        try await client.from("follows").delete().eq("follower_id", value: userId).execute()
        try await client.from("follows").delete().eq("following_id", value: userId).execute()

        // 3. Likes they gave. Rows where *their* log was liked by somebody else are removed
        //    by the review deletes above, via the triggers in the likes migration.
        try? await client.from("review_likes").delete().eq("user_id", value: userId).execute()

        // 4. Their own block list. Rows where they are the *blocked* party can't be removed
        //    from here — RLS scopes deletes to the blocker — and don't need to be: the
        //    foreign key cascades once the Edge Function removes the auth row.
        try? await client.from("user_blocks").delete().eq("blocker_id", value: userId).execute()

        // 5. The avatar. Best-effort: a storage failure must not block the deletion, and a
        //    user who never uploaded one has nothing at this path.
        do {
            _ = try await client.storage
                .from("avatars")
                .remove(paths: ["\(userId.uuidString.lowercased())/avatar.jpg"])
        } catch {
            debugLog("Account deletion: couldn't remove avatar object:", error)
        }

        // 6. The profile row — the last thing that makes the account visible to anyone else.
        try await client.from("profiles").delete().eq("id", value: userId).execute()

        // 7. Drop the local session.
        try await client.auth.signOut()
    }
    
    // MARK: - Profiles
    
    func getProfile(userId: UUID) async throws -> Profile {
        let response: Profile = try await client
            .from("profiles")
            .select()
            .eq("id", value: userId)
            .single()
            .execute()
            .value
        return response
    }
    
    func updateProfile(userId: UUID, username: String, bio: String) async throws {
        try Self.rejectProfanity(username: username, bio: bio)
        let updateData = ProfileUpdate(username: username, bio: bio)
        try await client
            .from("profiles")
            .update(updateData)
            .eq("id", value: userId)
            .execute()
    }

    /// Updates username, bio, and (optionally) the avatar URL in one call.
    func updateProfile(userId: UUID, username: String, bio: String, avatarUrl: String?) async throws {
        try Self.rejectProfanity(username: username, bio: bio)
        let updateData = ProfileUpdateFull(username: username, bio: bio, avatar_url: avatarUrl)
        try await client
            .from("profiles")
            .update(updateData)
            .eq("id", value: userId)
            .execute()
    }

    /// Usernames: 3–20 characters, lowercase letters, digits, "_" and ".". Returns the
    /// problem to show, or nil when the name is well formed (taken or not is the server's call).
    static func usernameProblem(_ name: String) -> String? {
        if name.count < 3 { return String(localized: "Your username needs at least 3 characters.", bundle: appStringsBundle) }
        if name.count > 20 { return String(localized: "Keep it to 20 characters or fewer.", bundle: appStringsBundle) }
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789_.")
        if !name.allSatisfy({ allowed.contains($0) }) {
            return String(localized: "Use only letters, numbers, \"_\" and \".\".", bundle: appStringsBundle)
        }
        return nil
    }

    /// Case-insensitive, like the unique index: "Berkay" and "berkay" are the same name.
    func isUsernameAvailable(_ name: String, excluding userId: UUID) async throws -> Bool {
        struct Row: Decodable { let id: UUID }
        let rows: [Row] = try await client
            .from("profiles")
            .select("id")
            .ilike("username", pattern: Self.literalPattern(name))
            .neq("id", value: userId)
            .limit(1)
            .execute()
            .value
        return rows.isEmpty
    }

    func setUsername(userId: UUID, username: String) async throws {
        try Self.rejectProfanity(username: username, bio: "")
        struct UsernameUpdate: Encodable { let username: String }
        try await client
            .from("profiles")
            .update(UsernameUpdate(username: username))
            .eq("id", value: userId)
            .execute()
    }

    /// The profile showcase: the favourite-four shelf and which album fills the banner.
    /// Written together because the banner can only show an album that is on the shelf.
    func updateShowcase(userId: UUID, favoriteAlbumIds: [Int64], coverAlbumId: Int64?) async throws {
        struct ShowcaseUpdate: Encodable {
            let favorite_album_ids: [Int64]
            let cover_album_id: Int64?

            // Explicit so a nil cover is sent as null and actually clears the column.
            func encode(to encoder: Encoder) throws {
                var c = encoder.container(keyedBy: CodingKeys.self)
                try c.encode(favorite_album_ids, forKey: .favorite_album_ids)
                try c.encode(cover_album_id, forKey: .cover_album_id)
            }
            enum CodingKeys: String, CodingKey { case favorite_album_ids, cover_album_id }
        }
        let ids = Array(favoriteAlbumIds.prefix(4))
        let cover = coverAlbumId.flatMap { ids.contains($0) ? $0 : nil }
        try await client
            .from("profiles")
            .update(ShowcaseUpdate(favorite_album_ids: ids, cover_album_id: cover))
            .eq("id", value: userId)
            .execute()
    }

    /// Usernames and bios are user-generated content too: they render on every card in the
    /// feed and in search results, and a bio is what a profile report quotes. Guideline 1.2
    /// makes no distinction between a review and a display name, so both go through the same
    /// filter that `writeReview` applies.
    /// `context` names the thing being rejected. The message used to say "your profile"
    /// unconditionally, which was correct for the two callers that existed and wrong the
    /// moment lists started using the same filter.
    private static func rejectProfanity(
        username: String,
        bio: String,
        context: String = String(localized: "your profile", bundle: appStringsBundle)
    ) throws {
        let offending = ProfanityFilter.firstMatch(in: username)
            ?? ProfanityFilter.firstMatch(in: bio)
        guard let offending else { return }
        throw NSError(
            domain: "Spectrum",
            code: 422,
            userInfo: [NSLocalizedDescriptionKey:
                String(localized: "Please take out “\(offending)” — \(context) can't contain offensive language.", bundle: appStringsBundle)]
        )
    }

    /// Uploads avatar image data to the `avatars` storage bucket and returns its public URL.
    /// Requires a public bucket named `avatars` to exist in Supabase Storage.
    func uploadAvatar(userId: UUID, imageData: Data) async throws -> String {
        // Per-user folder so a storage policy can restrict writes to a user's own folder.
        // Stable filename so a new upload overwrites the old avatar instead of piling up.
        // Lowercase: the storage policy compares the folder with `auth.uid()::text`, which
        // Postgres prints lowercase, while `uuidString` is uppercase. Uppercase uploads were
        // rejected by RLS, so avatar changes silently failed after the 4 Nov hardening.
        let path = "\(userId.uuidString.lowercased())/avatar.jpg"

        try await client.storage
            .from("avatars")
            .upload(
                path,
                data: imageData,
                options: FileOptions(cacheControl: "3600", contentType: "image/jpeg", upsert: true)
            )

        // Cache-buster: the public URL is stable across uploads, so without this the UI would
        // keep showing the previous image from cache.
        let publicURL = try client.storage.from("avatars").getPublicURL(path: path)
        return publicURL.absoluteString + "?v=\(Int(Date().timeIntervalSince1970))"
    }
    
    // MARK: - Reviews
    
    /// One page of a user's song logs, newest first.
    ///
    /// This used to be unbounded. A profile with several hundred logs pulled every row and
    /// then asked MusicKit to resolve every distinct track id in one request — the slowest
    /// screen in the app, growing with use, for a list nobody scrolls to the bottom of.
    /// Newest first, for the diary. Separate from `getUserReviews`, which ranks by rating.
    func getUserReviewsByDate(userId: UUID, limit: Int = SupabaseManager.pageSize, offset: Int = 0) async throws -> [Review] {
        try await client.from("reviews").select()
            .eq("user_id", value: userId)
            .order("created_at", ascending: false)
            .order("id", ascending: false)
            .range(from: offset, to: offset + limit - 1)
            .execute().value
    }

    /// Newest first, for the diary.
    func getUserAlbumReviewsByDate(userId: UUID, limit: Int = SupabaseManager.pageSize, offset: Int = 0) async throws -> [AlbumReview] {
        try await client.from("album_reviews").select()
            .eq("user_id", value: userId)
            .order("created_at", ascending: false)
            .order("id", ascending: false)
            .range(from: offset, to: offset + limit - 1)
            .execute().value
    }

    func getUserReviews(userId: UUID, limit: Int = SupabaseManager.pageSize, offset: Int = 0) async throws -> [Review] {
        let response: [Review] = try await client
            .from("reviews")
            .select()
            .eq("user_id", value: userId)
            // Ordered the way the profile displays them — highest rated first. Sorting a
            // *page* client-side would let a five-star log from page two jump above a
            // three-star one already on screen.
            .order("rating", ascending: false)
            .order("created_at", ascending: false)
            // `id` breaks ties: two logs saved in the same second would otherwise be free to
            // swap places between pages, showing one twice and hiding the other.
            .order("id", ascending: false)
            .range(from: offset, to: offset + limit - 1)
            .execute()
            .value
        return response
    }
    
    /// Total logs per category, for the profile's tab labels.
    ///
    /// Needed once the lists became paged: `reviews.count` is now "how many are loaded",
    /// which would have shown "Songs 30" to somebody with two hundred. These are head
    /// requests — the server returns the count and no rows.
    func countUserLogs(userId: UUID) async -> (songs: Int, albums: Int, artists: Int) {
        async let songs = countRows(table: "reviews", userId: userId)
        async let albums = countRows(table: "album_reviews", userId: userId)
        async let artists = countRows(table: "artist_reviews", userId: userId)
        return await (songs, albums, artists)
    }

    private func countRows(table: String, userId: UUID) async -> Int {
        let response = try? await client
            .from(table)
            .select("id", head: true, count: .exact)
            .eq("user_id", value: userId)
            .execute()
        return response?.count ?? 0
    }

    /// The two numbers the profile header summarises, over the user's whole history:
    /// every vibe colour and every rating. Two short columns, no rows of review text.
    ///
    /// "Your Spectrum" and the average score describe a lifetime of logs. Computing them from
    /// the loaded page would silently have turned them into a summary of the most recent
    /// thirty, with nothing on screen to say so.
    struct UserLogSummary {
        /// One entry per song log: the three columns every statistic on the profile is
        /// derived from. Deliberately not the whole row — no review text, no ids.
        struct Entry {
            let vibeColor: String
            let rating: Double
            let createdAt: Date
        }

        let entries: [Entry]

        var vibeColors: [String] { entries.map(\.vibeColor) }
        var ratings: [Double] { entries.map(\.rating) }

        /// 0...5, averaged from the stored 0...10 scores.
        var averageRating: Double {
            guard !entries.isEmpty else { return 0 }
            return Double(entries.reduce(0) { $0 + $1.rating }) / Double(entries.count) / 2.0
        }

        static let empty = UserLogSummary(entries: [])
    }

    func fetchUserLogSummary(userId: UUID) async -> UserLogSummary {
        struct Row: Decodable {
            let vibe_color: String
            let rating: Double
            let created_at: Date
        }
        guard let rows: [Row] = try? await client
            .from("reviews")
            .select("vibe_color,rating,created_at")
            .eq("user_id", value: userId)
            .order("created_at", ascending: false)
            .execute()
            .value
        else { return .empty }

        return UserLogSummary(entries: rows.map {
            .init(vibeColor: $0.vibe_color, rating: $0.rating, createdAt: $0.created_at)
        })
    }

    func saveReview(trackId: Int, rating: Double, text: String, vibeColor: String) async throws {
        guard let user = try await getCurrentUser() else {
            throw NSError(domain: "Spectrum", code: 401, userInfo: [NSLocalizedDescriptionKey: String(localized: "User not logged in", bundle: appStringsBundle)])
        }

        let newReview = NewReview(
            user_id: user.id,
            itunes_track_id: Int64(trackId),
            rating: rating,
            review_text: text,
            vibe_color: vibeColor
        )

        // Look the row up and edit it in place rather than `upsert(onConflict:)`. Postgres
        // rejects ON CONFLICT outright ("no unique or exclusion constraint matching the ON
        // CONFLICT specification") unless a matching unique index exists, so re-logging a
        // song failed on any database where that migration hadn't been run.
        try await writeReview(
            table: "reviews",
            existingIds: try await existingReviewIds(
                table: "reviews",
                userId: user.id,
                targetColumn: "itunes_track_id",
                targetValue: Int(trackId)
            ),
            insert: newReview,
            rating: rating,
            text: text,
            vibeColor: vibeColor
        )
    }

    // MARK: - Review write helpers

    /// Ids of the current user's existing rows for one target, newest first.
    private func existingReviewIds(
        table: String,
        userId: UUID,
        targetColumn: String,
        targetValue: any PostgrestFilterValue
    ) async throws -> [UUID] {
        struct Row: Decodable { let id: UUID }
        let rows: [Row] = try await client
            .from(table)
            .select("id")
            .eq("user_id", value: userId)
            .eq(targetColumn, value: targetValue)
            .order("created_at", ascending: false)
            .execute()
            .value
        return rows.map(\.id)
    }

    /// Same as above but matching the target case-insensitively. Only used for artists, which
    /// are keyed by name: MusicKit isn't perfectly consistent about capitalisation between
    /// endpoints, so an exact match would let one artist become two rows.
    private func existingReviewIdsIgnoringCase(
        table: String,
        userId: UUID,
        targetColumn: String,
        targetValue: String
    ) async throws -> [UUID] {
        struct Row: Decodable {
            let id: UUID
            let artist_name: String
        }
        let rows: [Row] = try await client
            .from(table)
            .select("id, \(targetColumn)")
            .eq("user_id", value: userId)
            .ilike(targetColumn, pattern: Self.literalPattern(targetValue))
            .order("created_at", ascending: false)
            .execute()
            .value
        // The pattern is a superset (see `literalPattern`), so the name is compared here to
        // make the match exact. Updating the wrong row would overwrite another rating.
        return rows.filter { Self.matches($0.artist_name, targetValue) }.map(\.id)
    }

    /// Escapes a value so it can be used as an `ilike` pattern that matches it literally.
    /// Without this, an artist called "_" or one with a "%" in their name would match rows
    /// belonging to somebody else entirely.
    ///
    /// `*` cannot be escaped: PostgREST rewrites it to `%` on the server, *after* whatever
    /// escaping we do here, so a backslash never reaches it. It is mapped to `_` instead,
    /// which matches exactly one character and so always still matches the literal `*`. That
    /// makes the pattern a superset rather than a wildcard, and callers narrow it with
    /// `matches(_:_:)`. Left alone, an artist named `N*E*R*D` searched as `N%E%R%D` and could
    /// select a *different* review by the same user — which `writeReview` would then update
    /// and delete the rest of, losing a rating silently.
    static func literalPattern(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
            .replacingOccurrences(of: "*", with: "_")
    }

    /// Pattern for a user-typed search box, where `*` carries no meaning worth preserving.
    /// Dropped entirely rather than mapped: `%_%` still matches every row, so typing a single
    /// `*` would keep listing the whole user table.
    static func searchPattern(_ value: String) -> String {
        value
            .replacingOccurrences(of: "*", with: "")
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
    }

    /// Exact, case-insensitive name comparison. The `ilike` filters above are deliberately
    /// permissive so no row is missed; this is what makes the result exact again.
    static func matches(_ lhs: String, _ rhs: String) -> Bool {
        lhs.compare(rhs, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
    }

    /// Updates the newest existing row, or inserts when there is none.
    ///
    /// Also deletes any older rows for the same target: the album path used to `upsert`
    /// without a conflict target, which Postgres resolves against the primary key — and since
    /// the payload carries no `id`, every save inserted a *fresh* row. Users ended up with a
    /// pile of duplicate ratings for one album and edits appeared to do nothing. Cleaning the
    /// extras up here heals the rows that bug already created.
    private func writeReview(
        table: String,
        existingIds: [UUID],
        insert: some Encodable,
        rating: Double,
        text: String,
        vibeColor: String
    ) async throws {
        // The single choke point every review write goes through — song, album and artist. The
        // check lives here rather than in each sheet so a screen added later can't skip it.
        // App Store Review Guideline 1.2 requires filtering objectionable user content.
        if let offending = ProfanityFilter.firstMatch(in: text) {
            throw NSError(
                domain: "Spectrum",
                code: 422,
                userInfo: [NSLocalizedDescriptionKey:
                    String(localized: "Please take out “\(offending)” — reviews can't contain offensive language.", bundle: appStringsBundle)]
            )
        }

        guard let keeper = existingIds.first else {
            try await client.from(table).insert(insert).execute()
            return
        }

        try await client
            .from(table)
            .update(ReviewUpdate(rating: rating, review_text: text, vibe_color: vibeColor))
            .eq("id", value: keeper)
            .execute()

        // Best-effort: the edit itself has already landed, so a missing RLS delete policy
        // shouldn't surface to the user as "couldn't save".
        let stale = existingIds.dropFirst().map(\.uuidString)
        if !stale.isEmpty {
            do {
                try await client.from(table).delete().in("id", values: stale).execute()
            } catch {
                debugLog("Couldn't clean up \(stale.count) duplicate \(table) row(s):", error)
            }
        }
    }

    /// Deletes one of the current user's logs by row id. `table` is `reviews`,
    /// `album_reviews` or `artist_reviews`; RLS only lets anyone delete their own rows, and the
    /// user filter makes that explicit here too.
    func deleteLog(table: String, id: UUID) async throws {
        guard ["reviews", "album_reviews", "artist_reviews"].contains(table) else { return }
        guard let user = try await getCurrentUser() else {
            throw NSError(domain: "Spectrum", code: 401, userInfo: [NSLocalizedDescriptionKey: String(localized: "User not logged in", bundle: appStringsBundle)])
        }
        try await client
            .from(table)
            .delete()
            .eq("id", value: id)
            .eq("user_id", value: user.id)
            .execute()
    }

    /// Deletes the current user's log for a track.
    func deleteReview(trackId: Int64) async throws {
        guard let user = try await getCurrentUser() else {
            throw NSError(domain: "Spectrum", code: 401, userInfo: [NSLocalizedDescriptionKey: String(localized: "User not logged in", bundle: appStringsBundle)])
        }
        try await client
            .from("reviews")
            .delete()
            .eq("user_id", value: user.id)
            .eq("itunes_track_id", value: Int(trackId))
            .execute()
    }
    
    /// Track ids that the community has logged most recently, de-duplicated, newest first.
    /// Used to drive a real "trending" row on Discover instead of a hardcoded artist list.
    ///
    /// De-duplication happens client-side because PostgREST has no `DISTINCT ON`, so we
    /// over-fetch and collapse. The window scales with what the caller actually wants rather
    /// than always pulling a flat 200 rows: Discover asks for 12, which now costs 120 rows
    /// instead of 200. If Discover ever needs to be cheaper than this, the right fix is a
    /// Postgres view (`create view trending_tracks as select distinct on (itunes_track_id)
    /// ...`) — noted in APP_STORE_READINESS.md.
    func fetchTrendingTrackIds(limit: Int = 20) async throws -> [Int64] {
        struct Row: Decodable { let itunes_track_id: Int64 }
        let window = min(max(limit * 10, 50), 200)
        let rows: [Row] = try await client
            .from("reviews")
            .select("itunes_track_id")
            .order("created_at", ascending: false)
            .limit(window)
            .execute()
            .value

        // Preserve recency order while removing repeats.
        var seen = Set<Int64>()
        var ordered: [Int64] = []
        for row in rows where !seen.contains(row.itunes_track_id) {
            seen.insert(row.itunes_track_id)
            ordered.append(row.itunes_track_id)
            if ordered.count >= limit { break }
        }
        return ordered
    }

    func getTrackReviews(trackId: Int64) async throws -> [Review] {
        let response: [Review] = try await client
            .from("reviews")
            .select()
            .eq("itunes_track_id", value: Int(trackId))
            .order("created_at", ascending: false)
            .execute()
            .value
        let blocked = await blockedUserIds()
        return response.filter { !blocked.contains($0.userId) }
    }
    
    // MARK: - Album Reviews
    
    func saveAlbumReview(collectionId: Int64, rating: Double, text: String, vibeColor: String) async throws {
        guard let user = try await getCurrentUser() else {
            throw NSError(domain: "Spectrum", code: 401, userInfo: [NSLocalizedDescriptionKey: String(localized: "User not logged in", bundle: appStringsBundle)])
        }
        
        let newReview = NewAlbumReview(
            user_id: user.id,
            itunes_collection_id: collectionId,
            rating: rating,
            review_text: text,
            vibe_color: vibeColor
        )

        try await writeReview(
            table: "album_reviews",
            existingIds: try await existingReviewIds(
                table: "album_reviews",
                userId: user.id,
                targetColumn: "itunes_collection_id",
                targetValue: Int(collectionId)
            ),
            insert: newReview,
            rating: rating,
            text: text,
            vibeColor: vibeColor
        )
    }

    /// The current user's rating for one album, newest first — cheaper and more correct than
    /// pulling their whole album history and filtering it client-side.
    func getUserAlbumReview(collectionId: Int64) async throws -> AlbumReview? {
        guard let user = try await getCurrentUser() else { return nil }
        let rows: [AlbumReview] = try await client
            .from("album_reviews")
            .select()
            .eq("user_id", value: user.id)
            .eq("itunes_collection_id", value: Int(collectionId))
            .order("created_at", ascending: false)
            .limit(1)
            .execute()
            .value
        return rows.first
    }

    func getUserAlbumReviews(userId: UUID, limit: Int = SupabaseManager.pageSize, offset: Int = 0) async throws -> [AlbumReview] {
        let response: [AlbumReview] = try await client
            .from("album_reviews")
            .select()
            .eq("user_id", value: userId)
            .order("rating", ascending: false) // Highest first
            // Ratings are 0...10, so ties are the norm, not the exception. Without a unique
            // tie-break the server is free to order them differently per request and paging
            // duplicates and drops rows.
            .order("created_at", ascending: false)
            .order("id", ascending: false)
            .range(from: offset, to: offset + limit - 1)
            .execute()
            .value
        return response
    }
    
    func getAlbumReviews(collectionId: Int64) async throws -> [AlbumReview] {
        let response: [AlbumReview] = try await client
            .from("album_reviews")
            .select()
            .eq("itunes_collection_id", value: Int(collectionId))
            .order("created_at", ascending: false)
            .execute()
            .value
        let blocked = await blockedUserIds()
        return response.filter { !blocked.contains($0.userId) }
    }
    
    // MARK: - Artist Reviews
    
    func saveArtistReview(artistName: String, rating: Double, text: String, vibeColor: String) async throws {
        guard let user = try await getCurrentUser() else {
            throw NSError(domain: "Spectrum", code: 401, userInfo: [NSLocalizedDescriptionKey: String(localized: "User not logged in", bundle: appStringsBundle)])
        }
        
        let newReview = NewArtistReview(
            user_id: user.id,
            artist_name: artistName,
            rating: rating,
            review_text: text,
            vibe_color: vibeColor
        )

        try await writeReview(
            table: "artist_reviews",
            existingIds: try await existingReviewIdsIgnoringCase(
                table: "artist_reviews",
                userId: user.id,
                targetColumn: "artist_name",
                targetValue: artistName
            ),
            insert: newReview,
            rating: rating,
            text: text,
            vibeColor: vibeColor
        )
    }

    /// The current user's rating for one artist.
    func getUserArtistReview(artistName: String) async throws -> ArtistReview? {
        guard let user = try await getCurrentUser() else { return nil }
        let rows: [ArtistReview] = try await client
            .from("artist_reviews")
            .select()
            .eq("user_id", value: user.id)
            .ilike("artist_name", pattern: Self.literalPattern(artistName))
            .order("created_at", ascending: false)
            .execute()
            .value
        // No `.limit(1)`: the pattern is a superset, so the first row back isn't necessarily
        // this artist. Narrow first, then take the newest.
        return rows.first { Self.matches($0.artistName, artistName) }
    }

    func getUserArtistReviews(userId: UUID, limit: Int = SupabaseManager.pageSize, offset: Int = 0) async throws -> [ArtistReview] {
        let response: [ArtistReview] = try await client
            .from("artist_reviews")
            .select()
            .eq("user_id", value: userId)
            .order("rating", ascending: false) // Highest first
            .order("created_at", ascending: false)
            .order("id", ascending: false)
            .range(from: offset, to: offset + limit - 1)
            .execute()
            .value
        return response
    }
    
    /// Everyone's ratings for one artist.
    ///
    /// Matched case-insensitively on purpose. Artists are keyed by *name* here (there is no
    /// artist id column), so an exact match split "Tyler, The Creator" from "TYLER, THE
    /// CREATOR" into two separate artists with two separate community averages. Casing is the
    /// variation this can fix; differing punctuation still can't be reconciled without
    /// storing the MusicKit artist id — see the note in HANDOFF.md.
    func getArtistReviews(artistName: String) async throws -> [ArtistReview] {
        let response: [ArtistReview] = try await client
            .from("artist_reviews")
            .select()
            .ilike("artist_name", pattern: Self.literalPattern(artistName))
            .order("created_at", ascending: false)
            .execute()
            .value
        let blocked = await blockedUserIds()
        return response.filter {
            Self.matches($0.artistName, artistName) && !blocked.contains($0.userId)
        }
    }
    
    // MARK: - User Search
    
    func searchUsers(query: String) async throws -> [Profile] {
        // Escaped: an unescaped `%`, `_` or `*` typed into the search field is a wildcard, so
        // searching for any one of them used to return every user in the database.
        let response: [Profile] = try await client
            .from("profiles")
            .select()
            .ilike("username", pattern: "%\(Self.searchPattern(query))%")
            .limit(30)
            .execute()
            .value

        let blocked = await blockedUserIds()
        return response.filter { !blocked.contains($0.id) }
    }
    
    // MARK: - Follows
    
    func followUser(userId: UUID) async throws {
        guard let currentUser = try await getCurrentUser() else {
            throw NSError(domain: "Spectrum", code: 401, userInfo: [NSLocalizedDescriptionKey: String(localized: "User not logged in", bundle: appStringsBundle)])
        }
        
        // Check first to avoid duplicate insert
        let already = try await isFollowing(userId: userId)
        if already { return }
        
        struct FollowInsert: Encodable {
            let follower_id: UUID
            let following_id: UUID
        }
        
        let follow = FollowInsert(follower_id: currentUser.id, following_id: userId)
        
        try await client
            .from("follows")
            .insert(follow)
            .execute()
    }
    
    func unfollowUser(userId: UUID) async throws {
        guard let currentUser = try await getCurrentUser() else {
            throw NSError(domain: "Spectrum", code: 401, userInfo: [NSLocalizedDescriptionKey: String(localized: "User not logged in", bundle: appStringsBundle)])
        }
        
        try await client
            .from("follows")
            .delete()
            .eq("follower_id", value: currentUser.id)
            .eq("following_id", value: userId)
            .execute()
    }
    
    // MARK: - Highest rated

    nonisolated struct TopRatedRow: Decodable, Hashable, Sendable {
        /// Track or collection id; nil for artists.
        let itemId: Int64?
        let artistName: String?
        let avgRating: Double
        let ratingCount: Int
        enum CodingKeys: String, CodingKey {
            case itemId = "item_id", artistName = "artist_name"
            case avgRating = "avg_rating", ratingCount = "rating_count"
        }
    }

    enum TopRatedKind: String, CaseIterable, Identifiable {
        case songs, albums, artists
        var id: String { rawValue }
        fileprivate var function: String {
            switch self {
            case .songs: "top_rated_tracks"
            case .albums: "top_rated_albums"
            case .artists: "top_rated_artists"
            }
        }
    }

    /// Bayesian-ranked items with at least `minRatings` ratings (Supabase_migration_top_rated.sql).
    func topRated(_ kind: TopRatedKind, minRatings: Int, limit: Int = 20) async throws -> [TopRatedRow] {
        nonisolated struct Params: Encodable, Sendable { let min_ratings: Int; let lim: Int }
        return try await client
            .rpc(kind.function, params: Params(min_ratings: minRatings, lim: limit))
            .execute()
            .value
    }

    // MARK: - Comments

    static let commentMaxLength = 500

    /// Comments under a log, oldest first, without anyone the viewer has blocked.
    func fetchComments(contentType: ReportedContentType, contentId: UUID) async throws -> [ReviewComment] {
        let rows: [ReviewComment] = try await client
            .from("review_comments")
            .select()
            .eq("content_type", value: contentType.rawValue)
            .eq("content_id", value: contentId)
            .order("created_at", ascending: true)
            .limit(200)
            .execute()
            .value
        let blocked = await blockedUserIds()
        return rows.filter { !blocked.contains($0.userId) }
    }

    enum CommentError: LocalizedError {
        case empty, tooLong, offensive, signedOut
        var errorDescription: String? {
            switch self {
            case .empty: String(localized: "Write something first.", bundle: appStringsBundle)
            case .tooLong: String(localized: "Comments can be up to 500 characters.", bundle: appStringsBundle)
            case .offensive: String(localized: "This comment contains language that isn't allowed.", bundle: appStringsBundle)
            case .signedOut: String(localized: "Sign in to comment.", bundle: appStringsBundle)
            }
        }
    }

    func addComment(contentType: ReportedContentType, contentId: UUID, body: String) async throws -> ReviewComment {
        let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw CommentError.empty }
        guard text.count <= Self.commentMaxLength else { throw CommentError.tooLong }
        guard !ProfanityFilter.contains(text) else { throw CommentError.offensive }
        guard let user = try await getCurrentUser() else { throw CommentError.signedOut }
        struct NewComment: Encodable {
            let user_id: UUID
            let content_type: String
            let content_id: UUID
            let body: String
        }
        return try await client
            .from("review_comments")
            .insert(NewComment(user_id: user.id, content_type: contentType.rawValue, content_id: contentId, body: text))
            .select()
            .single()
            .execute()
            .value
    }

    /// Comment counts for a page of logs; ids with no comments are absent.
    func commentCounts(contentType: ReportedContentType, contentIds: [UUID]) async -> [UUID: Int] {
        guard !contentIds.isEmpty else { return [:] }
        nonisolated struct Row: Decodable, Sendable { let content_id: UUID }
        let rows: [Row] = (try? await client
            .from("review_comments")
            .select("content_id")
            .eq("content_type", value: contentType.rawValue)
            .in("content_id", values: contentIds.map(\.uuidString))
            .limit(1000)
            .execute()
            .value) ?? []
        return rows.reduce(into: [:]) { $0[$1.content_id, default: 0] += 1 }
    }

    func deleteComment(id: UUID) async throws {
        try await client.from("review_comments").delete().eq("id", value: id).execute()
    }

    /// One song log by id. Nil when it was deleted (or is hidden from the reader by RLS).
    func fetchReview(id: UUID) async throws -> Review? {
        let rows: [Review] = try await client
            .from("reviews")
            .select()
            .eq("id", value: id)
            .limit(1)
            .execute()
            .value
        return rows.first
    }

    func followingIds(userId: UUID) async throws -> [UUID] {
        struct FollowRow: Decodable { let following_id: UUID }
        let rows: [FollowRow] = try await client
            .from("follows")
            .select("following_id")
            .eq("follower_id", value: userId)
            .execute()
            .value
        return rows.map(\.following_id)
    }

    /// Ids of everyone who follows `userId`. Just the ids, for "Follows you" tags.
    func followerIds(userId: UUID) async throws -> [UUID] {
        struct FollowRow: Decodable { let follower_id: UUID }
        let rows: [FollowRow] = try await client
            .from("follows")
            .select("follower_id")
            .eq("following_id", value: userId)
            .execute()
            .value
        return rows.map(\.follower_id)
    }

    func getFollowing(userId: UUID) async throws -> [Profile] {
        struct FollowRow: Codable {
            let following_id: UUID
        }

        let response: [FollowRow] = try await client
            .from("follows")
            .select("following_id")
            .eq("follower_id", value: userId)
            .execute()
            .value

        guard !response.isEmpty else { return [] }
        let ids = response.map { $0.following_id.uuidString }
        return try await batchGetProfiles(ids: ids)
    }

    func getFollowers(userId: UUID) async throws -> [Profile] {
        struct FollowRow: Codable {
            let follower_id: UUID
        }

        let response: [FollowRow] = try await client
            .from("follows")
            .select("follower_id")
            .eq("following_id", value: userId)
            .execute()
            .value

        guard !response.isEmpty else { return [] }
        let ids = response.map { $0.follower_id.uuidString }
        return try await batchGetProfiles(ids: ids)
    }

    /// Batch fetch profiles by IDs in a single query (avoids N+1)
    func batchGetProfiles(ids: [String]) async throws -> [Profile] {
        guard !ids.isEmpty else { return [] }
        let response: [Profile] = try await client
            .from("profiles")
            .select()
            .in("id", values: ids)
            .execute()
            .value
        return response
    }
    
    func isFollowing(userId: UUID) async throws -> Bool {
        guard let currentUser = try await getCurrentUser() else {
            return false
        }
        
        struct FollowCheck: Codable {
            let follower_id: UUID
        }
        
        let response: [FollowCheck] = try await client
            .from("follows")
            .select("follower_id")
            .eq("follower_id", value: currentUser.id)
            .eq("following_id", value: userId)
            .limit(1)
            .execute()
            .value
        
        return !response.isEmpty
    }
    
    // MARK: - Feed

    /// One page of the feed, plus whether there is another one behind it.
    struct ReviewPage {
        let reviews: [Review]
        /// False once the server ran out of rows. The feed uses this to stop asking.
        let hasMore: Bool

        static let empty = ReviewPage(reviews: [], hasMore: false)
    }

    /// Everyone's recent logs, one page at a time.
    ///
    /// `hasMore` is judged on the number of rows the *server* returned, not on the number
    /// left after blocked users are filtered out — otherwise a page consisting entirely of
    /// blocked users would look like the end of the feed. The visible page can therefore come
    /// back short; the next page picks up right after it.
    func fetchRecentReviews(limit: Int = SupabaseManager.pageSize, offset: Int = 0) async throws -> ReviewPage {
        let response: [Review] = try await client
            .from("reviews")
            .select()
            .order("created_at", ascending: false)
            // Unique tie-break: without it two logs saved in the same second can swap between
            // pages, which shows one of them twice and hides the other entirely.
            .order("id", ascending: false)
            .range(from: offset, to: offset + limit - 1)
            .execute()
            .value

        let blocked = await blockedUserIds()
        return ReviewPage(
            reviews: response.filter { !blocked.contains($0.userId) },
            hasMore: response.count == limit
        )
    }

    /// The most liked logs from everyone in the last month, for the feed's Popular tab. Likes
    /// count most, then whether the log has a written review, then how recent it is. One
    /// ranked page; there's no meaningful "next page" of a popularity ranking this small.
    func fetchPopularReviews(days: Int = 30, pool: Int = 200, limit: Int = 60) async throws -> ReviewPage {
        let since = Date().addingTimeInterval(-Double(days) * 86_400)
        let rows: [Review] = try await client
            .from("reviews")
            .select()
            .gte("created_at", value: ISO8601DateFormatter().string(from: since))
            .order("created_at", ascending: false)
            .order("id", ascending: false)
            .limit(pool)
            .execute()
            .value
        let blocked = await blockedUserIds()
        let visible = rows.filter { !blocked.contains($0.userId) }
        let likes = await likeStates(contentType: .songReview, contentIds: visible.map(\.id))
        func score(_ r: Review) -> Int {
            (likes[r.id]?.count ?? 0) * 3 + ((r.reviewText ?? "").isEmpty ? 0 : 1)
        }
        let ranked = visible.sorted {
            let a = score($0), b = score($1)
            return a != b ? a > b : $0.createdAt > $1.createdAt
        }
        return ReviewPage(reviews: Array(ranked.prefix(limit)), hasMore: false)
    }

    /// Logs from the people this user follows, one page at a time.
    ///
    /// Blocked users are removed from the id list *before* the query here rather than after
    /// it, so unlike `fetchRecentReviews` this page is never short.
    func fetchFollowingReviews(
        userId: UUID,
        limit: Int = SupabaseManager.pageSize,
        offset: Int = 0
    ) async throws -> ReviewPage {
        // Only the ids are needed here, and the two reads don't depend on each other. This
        // used to fetch every followed profile first and then the blocked list, one after
        // the other, before the reviews query could even start.
        async let followingIds = followingIds(userId: userId)
        async let blockedIds = blockedUserIds()
        let blocked = await blockedIds
        let userIdStrings = try await followingIds
            .filter { !blocked.contains($0) }
            .map(\.uuidString)

        guard !userIdStrings.isEmpty else { return .empty }

        let response: [Review] = try await client
            .from("reviews")
            .select()
            .in("user_id", values: userIdStrings)
            .order("created_at", ascending: false)
            .order("id", ascending: false)
            .range(from: offset, to: offset + limit - 1)
            .execute()
            .value

        return ReviewPage(reviews: response, hasMore: response.count == limit)
    }

    // MARK: - Activity Feed
    
    /// Fetches a mixed activity feed for the current user:
    /// - track and album reviews from people they follow
    /// - new followers (people who started following them)
    func fetchActivityFeed(limitPerType: Int = 30) async throws -> [ActivityItem] {
        guard let currentUser = try await getCurrentUser() else {
            throw NSError(domain: "Spectrum", code: 401, userInfo: [NSLocalizedDescriptionKey: String(localized: "User not logged in", bundle: appStringsBundle)])
        }
        
        struct FollowRelation: Codable {
            let follower_id: UUID
            let following_id: UUID
            let created_at: Date
        }
        
        // 1. Load follow relationships
        let followingRelations: [FollowRelation]
        do {
            followingRelations = try await client
                .from("follows")
                .select("follower_id,following_id,created_at")
                .eq("follower_id", value: currentUser.id)
                .execute()
                .value
        } catch {
            debugLog("Activity: failed to load following relations:", error)
            followingRelations = []
        }
        
        let followerRelations: [FollowRelation]
        do {
            followerRelations = try await client
                .from("follows")
                .select("follower_id,following_id,created_at")
                .eq("following_id", value: currentUser.id)
                .execute()
                .value
        } catch {
            debugLog("Activity: failed to load follower relations:", error)
            followerRelations = []
        }
        
        let followingIds = followingRelations.map { $0.following_id }
        let followerIds = followerRelations.map { $0.follower_id }
        
        // 2. Load profiles for all related users in a single query
        let allActorIds = Array(Set(followingIds + followerIds))
        let actorIdStrings = allActorIds.map { $0.uuidString }
        
        var profilesById: [UUID: Profile] = [:]
        if !actorIdStrings.isEmpty {
            do {
                let profileResponse: [Profile] = try await client
                    .from("profiles")
                    .select()
                    .in("id", values: actorIdStrings)
                    .execute()
                    .value
                for profile in profileResponse {
                    profilesById[profile.id] = profile
                }
            } catch {
                debugLog("Activity: failed to load profiles:", error)
            }
        }
        
        // 3. Load reviews from people the user follows
        var activityItems: [ActivityItem] = []
        if !followingIds.isEmpty {
            let followingIdStrings = followingIds.map { $0.uuidString }
            
            // Track reviews
            let trackReviews: [Review]
            do {
                trackReviews = try await client
                    .from("reviews")
                    .select()
                    .in("user_id", values: followingIdStrings)
                    .order("created_at", ascending: false)
                    .limit(limitPerType)
                    .execute()
                    .value
            } catch {
                debugLog("Activity: failed to load track reviews:", error)
                trackReviews = []
            }
            
            for review in trackReviews {
                let profile = profilesById[review.userId]
                let item = ActivityItem(
                    id: review.id,
                    type: .trackReview,
                    actorId: review.userId,
                    actorUsername: profile?.username,
                    actorAvatarUrl: profile?.avatarUrl,
                    targetId: String(review.itunesTrackId),
                    targetName: nil,
                    rating: review.rating,
                    vibeColor: review.vibeColor,
                    reviewText: review.reviewText,
                    createdAt: review.createdAt
                )
                activityItems.append(item)
            }
            
            // Album reviews
            let albumReviews: [AlbumReview]
            do {
                albumReviews = try await client
                    .from("album_reviews")
                    .select()
                    .in("user_id", values: followingIdStrings)
                    .order("created_at", ascending: false)
                    .limit(limitPerType)
                    .execute()
                    .value
            } catch {
                debugLog("Activity: failed to load album reviews:", error)
                albumReviews = []
            }
            
            for review in albumReviews {
                let profile = profilesById[review.userId]
                let item = ActivityItem(
                    id: review.id,
                    type: .albumReview,
                    actorId: review.userId,
                    actorUsername: profile?.username,
                    actorAvatarUrl: profile?.avatarUrl,
                    targetId: String(review.itunesCollectionId),
                    targetName: nil,
                    rating: review.rating,
                    vibeColor: review.vibeColor,
                    reviewText: review.reviewText,
                    createdAt: review.createdAt
                )
                activityItems.append(item)
            }
        }
        
        // 4. New followers
        for relation in followerRelations {
            guard relation.follower_id != currentUser.id else { continue }
            let profile = profilesById[relation.follower_id]
            let item = ActivityItem(
                id: UUID(),
                type: .newFollower,
                actorId: relation.follower_id,
                actorUsername: profile?.username,
                actorAvatarUrl: profile?.avatarUrl,
                targetId: currentUser.id.uuidString,
                targetName: nil,
                rating: nil,
                vibeColor: nil,
                reviewText: nil,
                createdAt: relation.created_at
            )
            activityItems.append(item)
        }
        
        // 5. Sort by date, newest first, minus anyone the user has blocked.
        let blocked = await blockedUserIds()
        return activityItems
            .filter { !blocked.contains($0.actorId) }
            .sorted { $0.createdAt > $1.createdAt }
    }

    /// Timestamp of the newest thing that would appear in this user's activity feed.
    ///
    /// The point is the dot on the Activity tab. Building the whole feed just to find out
    /// whether anything is new would cost four queries and a profile join every time the app
    /// came to the foreground; this is three `limit 1` reads of a single column.
    ///
    /// Returns nil when there is nothing at all — which reads as "no badge", not as an error.
    func latestActivityTimestamp(userId: UUID) async -> Date? {
        struct TimeRow: Decodable { let created_at: Date }

        func newest(_ table: String, column: String, values: [String]) async -> Date? {
            guard !values.isEmpty else { return nil }
            let rows: [TimeRow]? = try? await client
                .from(table)
                .select("created_at")
                .in(column, values: values)
                .order("created_at", ascending: false)
                .limit(1)
                .execute()
                .value
            return rows?.first?.created_at
        }

        // Someone following you is activity in its own right, and needs no follow list.
        async let newFollower = newest("follows", column: "following_id", values: [userId.uuidString])

        let following = (try? await getFollowing(userId: userId)) ?? []
        let blocked = await blockedUserIds()
        let followingIds = following
            .map(\.id)
            .filter { !blocked.contains($0) }
            .map(\.uuidString)

        async let newTrackLog = newest("reviews", column: "user_id", values: followingIds)
        async let newAlbumLog = newest("album_reviews", column: "user_id", values: followingIds)

        return await [newFollower, newTrackLog, newAlbumLog]
            .compactMap { $0 }
            .max()
    }

    // MARK: - Lists

    /// Lists belonging to one user, newest activity first.
    ///
    /// RLS decides what comes back: your own profile returns private lists too, somebody
    /// else's returns only the public ones. The client never filters on `is_public` itself —
    /// a client-side filter is a suggestion, and the anon key is extractable from the IPA.
    func fetchLists(userId: UUID) async throws -> [MusicListSummary] {
        let lists: [MusicList] = try await client
            .from("lists")
            .select()
            .eq("user_id", value: userId)
            .order("updated_at", ascending: false)
            .execute()
            .value

        guard !lists.isEmpty else { return [] }

        let counts = await listItemCounts(listIds: lists.map(\.id))
        return lists.map { MusicListSummary(list: $0, itemCount: counts[$0.id] ?? 0) }
    }

    /// Item counts for a set of lists, grouped in Postgres.
    ///
    /// Downloading the items just to count them would mean a profile with ten lists pulling
    /// every record in all ten to print ten numbers.
    private func listItemCounts(listIds: [UUID]) async -> [UUID: Int] {
        guard !listIds.isEmpty else { return [:] }

        struct CountRow: Decodable {
            let list_id: UUID
            let item_count: Int
        }
        nonisolated struct Params: Encodable, Sendable {
            let p_list_ids: [UUID]
        }

        let rows: [CountRow]? = try? await client
            .rpc("list_item_counts", params: Params(p_list_ids: listIds))
            .execute()
            .value

        return Dictionary(uniqueKeysWithValues: (rows ?? []).map { ($0.list_id, $0.item_count) })
    }

    func fetchListItems(listId: UUID) async throws -> [MusicListItem] {
        try await client
            .from("list_items")
            .select()
            .eq("list_id", value: listId)
            .order("position", ascending: true)
            // Everything added in one go shares position 0 until the list is reordered, so
            // creation time is what keeps that batch in a stable order.
            .order("created_at", ascending: true)
            .execute()
            .value
    }

    @discardableResult
    func createList(title: String, description: String?, isPublic: Bool) async throws -> MusicList {
        guard let user = try await getCurrentUser() else {
            throw NSError(
                domain: "Spectrum",
                code: 401,
                userInfo: [NSLocalizedDescriptionKey: String(localized: "You need to be signed in to make a list.", bundle: appStringsBundle)]
            )
        }

        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanDescription = description?.trimmingCharacters(in: .whitespacesAndNewlines)

        // A list title and blurb are public the moment `is_public` is set, so they go through
        // the same filter as a username or a review rather than a looser one.
        try Self.rejectProfanity(
            username: cleanTitle,
            bio: cleanDescription ?? "",
            context: String(localized: "a list", bundle: appStringsBundle)
        )

        let created: MusicList = try await client
            .from("lists")
            .insert(NewMusicList(
                user_id: user.id,
                title: cleanTitle,
                description: (cleanDescription?.isEmpty == false) ? cleanDescription : nil,
                is_public: isPublic
            ))
            .select()
            .single()
            .execute()
            .value
        return created
    }

    /// Uploads a cover photo for a list and stores its URL on the list. One file per list
    /// (`{user}/{list}.jpg`, lowercase to match `auth.uid()::text` in the storage policy),
    /// overwritten on change so covers don't pile up.
    func setListCover(listId: UUID, imageData: Data) async throws -> String {
        guard let user = try await getCurrentUser() else { throw CommentError.signedOut }
        let path = "\(user.id.uuidString.lowercased())/\(listId.uuidString.lowercased()).jpg"
        try await client.storage
            .from("list-covers")
            .upload(path, data: imageData,
                    options: FileOptions(cacheControl: "3600", contentType: "image/jpeg", upsert: true))
        let url = try client.storage.from("list-covers").getPublicURL(path: path).absoluteString
            + "?v=\(Int(Date().timeIntervalSince1970))"
        nonisolated struct Patch: Encodable, Sendable { let cover_url: String? }
        try await client.from("lists").update(Patch(cover_url: url)).eq("id", value: listId).execute()
        return url
    }

    /// Removes a list's cover photo; the list goes back to showing its records.
    func removeListCover(listId: UUID) async throws {
        guard let user = try await getCurrentUser() else { throw CommentError.signedOut }
        let path = "\(user.id.uuidString.lowercased())/\(listId.uuidString.lowercased()).jpg"
        _ = try? await client.storage.from("list-covers").remove(paths: [path])
        nonisolated struct Patch: Encodable, Sendable { let cover_url: String? }
        try await client.from("lists").update(Patch(cover_url: nil)).eq("id", value: listId).execute()
    }

    func updateList(
        listId: UUID,
        title: String,
        description: String?,
        isPublic: Bool
    ) async throws {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanDescription = description?.trimmingCharacters(in: .whitespacesAndNewlines)
        try Self.rejectProfanity(
            username: cleanTitle,
            bio: cleanDescription ?? "",
            context: String(localized: "a list", bundle: appStringsBundle)
        )

        try await client
            .from("lists")
            .update(MusicListUpdate(
                title: cleanTitle,
                description: (cleanDescription?.isEmpty == false) ? cleanDescription : nil,
                is_public: isPublic,
                updated_at: Date()
            ))
            .eq("id", value: listId)
            .execute()
    }

    /// Deletes a list. Its items go with it via `on delete cascade`.
    func deleteList(listId: UUID) async throws {
        // The cover file first, through the Storage API: Postgres can't delete storage
        // objects, so a database trigger isn't an option, and a cover left behind would
        // outlive the (possibly private) list. Best effort: most lists have no cover.
        if let user = try await getCurrentUser() {
            let path = "\(user.id.uuidString.lowercased())/\(listId.uuidString.lowercased()).jpg"
            _ = try? await client.storage.from("list-covers").remove(paths: [path])
        }
        try await client.from("lists").delete().eq("id", value: listId).execute()
    }

    /// Appends one record to a list.
    ///
    /// Adding the same thing twice is not an error — the unique index collapses it, and the
    /// caller should read that as "already in this list" rather than showing a failure.
    func addToList(
        listId: UUID,
        kind: ListItemKind,
        contentRef: String,
        note: String? = nil
    ) async throws {
        let cleanNote = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let cleanNote, !cleanNote.isEmpty {
            try Self.rejectProfanity(username: "", bio: cleanNote, context: String(localized: "a list note", bundle: appStringsBundle))
        }

        // Append rather than insert at the top: a list is read in the order it was built.
        let existing = (try? await fetchListItems(listId: listId)) ?? []
        let nextPosition = (existing.map(\.position).max() ?? -1) + 1

        do {
            try await client
                .from("list_items")
                .insert(NewListItem(
                    list_id: listId,
                    content_type: kind.rawValue,
                    content_ref: contentRef,
                    note: (cleanNote?.isEmpty == false) ? cleanNote : nil,
                    position: nextPosition
                ))
                .execute()
        } catch {
            guard Self.isDuplicateKeyError(error) else { throw error }
        }
    }

    func removeFromList(itemId: UUID) async throws {
        try await client.from("list_items").delete().eq("id", value: itemId).execute()
    }

    /// Writes a new manual order.
    ///
    /// Sent as one request per row rather than a bulk upsert: `list_items` has a unique index
    /// on (list_id, content_type, content_ref) and no conflict target for the primary key on
    /// this payload shape, which is the exact trap the review tables fell into — an upsert
    /// there silently inserted duplicates instead of updating.
    func reorderList(items: [MusicListItem]) async throws {
        struct PositionUpdate: Encodable { let position: Int }

        for (index, item) in items.enumerated() where item.position != index {
            try await client
                .from("list_items")
                .update(PositionUpdate(position: index))
                .eq("id", value: item.id)
                .execute()
        }
    }

    // MARK: - Likes

    /// Likes one log. Liking something twice is not an error — the unique index collapses it.
    func like(contentType: LikeableContentType, contentId: UUID) async throws {
        guard let user = try await getCurrentUser() else {
            throw NSError(
                domain: "Spectrum",
                code: 401,
                userInfo: [NSLocalizedDescriptionKey: String(localized: "You need to be signed in to like a log.", bundle: appStringsBundle)]
            )
        }

        struct NewLike: Encodable {
            let user_id: UUID
            let content_type: String
            let content_id: UUID
        }

        do {
            try await client
                .from("review_likes")
                .insert(NewLike(
                    user_id: user.id,
                    content_type: contentType.rawValue,
                    content_id: contentId
                ))
                .execute()
        } catch {
            // 23505 = unique violation: already liked, which is the state the caller wanted.
            guard Self.isDuplicateKeyError(error) else { throw error }
        }
    }

    /// Removes this user's like. Unliking something that isn't liked is a no-op, not an error.
    func unlike(contentType: LikeableContentType, contentId: UUID) async throws {
        guard let user = try await getCurrentUser() else { return }

        try await client
            .from("review_likes")
            .delete()
            .eq("user_id", value: user.id)
            .eq("content_type", value: contentType.rawValue)
            .eq("content_id", value: contentId)
            .execute()
    }

    /// Like counts and "did I like it" for a screenful of logs, in two requests total.
    ///
    /// The counts come from a `group by` in Postgres rather than by downloading every like
    /// row: a popular log would otherwise cost one row per like, every time it scrolled past.
    /// Ids missing from the result simply have no likes.
    func likeStates(
        contentType: LikeableContentType,
        contentIds: [UUID]
    ) async -> [UUID: LikeState] {
        guard !contentIds.isEmpty else { return [:] }

        struct CountRow: Decodable {
            let content_id: UUID
            let like_count: Int
        }
        struct MineRow: Decodable {
            let content_id: UUID
        }

        // `nonisolated` because the project defaults to MainActor isolation, and the RPC
        // parameter has to cross into the Supabase client's own executor as a Sendable value.
        nonisolated struct CountParams: Encodable, Sendable {
            let p_content_type: String
            let p_content_ids: [UUID]
        }

        async let countsTask: [CountRow]? = try? await client
            .rpc("review_like_counts", params: CountParams(
                p_content_type: contentType.rawValue,
                p_content_ids: contentIds
            ))
            .execute()
            .value

        async let mineTask: [MineRow]? = await likedByCurrentUser(
            contentType: contentType,
            contentIds: contentIds
        )

        let (counts, mine) = await (countsTask, mineTask)

        var states: [UUID: LikeState] = [:]
        for id in contentIds { states[id] = .unknown }
        for row in counts ?? [] {
            states[row.content_id, default: .unknown].count = row.like_count
        }
        for row in mine ?? [] {
            states[row.content_id, default: .unknown].likedByMe = true
        }
        return states
    }

    private func likedByCurrentUser<Row: Decodable>(
        contentType: LikeableContentType,
        contentIds: [UUID]
    ) async -> [Row]? {
        guard let user = try? await getCurrentUser() else { return nil }
        return try? await client
            .from("review_likes")
            .select("content_id")
            .eq("user_id", value: user.id)
            .eq("content_type", value: contentType.rawValue)
            .in("content_id", values: contentIds.map(\.uuidString))
            .execute()
            .value
    }

    // MARK: - Moderation: reports

    /// Files a report against a piece of content.
    ///
    /// Required by App Store Review Guideline 1.2 for user-generated content. The reporter is
    /// taken from the session, never from the caller — the RLS policy checks the same thing,
    /// so a tampered client can't file reports as somebody else.
    ///
    /// Reporting the same thing twice is not an error: a unique index collapses it, and the UI
    /// should read that as "already reported" rather than showing a failure.
    func submitReport(
        contentType: ReportedContentType,
        contentRef: String?,
        reportedUserId: UUID?,
        reason: ReportReason,
        details: String?,
        reportedText: String?
    ) async throws {
        guard let user = try await getCurrentUser() else {
            throw NSError(
                domain: "Spectrum",
                code: 401,
                userInfo: [NSLocalizedDescriptionKey: String(localized: "You need to be signed in to report content.", bundle: appStringsBundle)]
            )
        }

        let trimmedDetails = details?.trimmingCharacters(in: .whitespacesAndNewlines)
        let payload = NewContentReport(
            reporter_id: user.id,
            reported_user_id: reportedUserId,
            content_type: contentType.rawValue,
            content_ref: contentRef,
            reason: reason.rawValue,
            details: (trimmedDetails?.isEmpty == false) ? trimmedDetails : nil,
            reported_text: reportedText
        )

        do {
            try await client.from("content_reports").insert(payload).execute()
        } catch {
            // 23505 = unique violation: this user already reported this content.
            guard Self.isDuplicateKeyError(error) else { throw error }
        }
    }

    private static func isDuplicateKeyError(_ error: Error) -> Bool {
        let description = String(describing: error).lowercased()
        return description.contains("23505") || description.contains("duplicate key")
    }

    // MARK: - Moderation: blocks

    /// Blocks a user. The database trigger tears down the follow relationship in both
    /// directions, so that can't be left half-done by a dropped connection.
    func blockUser(_ userId: UUID) async throws {
        guard let user = try await getCurrentUser() else {
            throw NSError(
                domain: "Spectrum",
                code: 401,
                userInfo: [NSLocalizedDescriptionKey: String(localized: "You need to be signed in to block someone.", bundle: appStringsBundle)]
            )
        }
        guard user.id != userId else {
            throw NSError(
                domain: "Spectrum",
                code: 400,
                userInfo: [NSLocalizedDescriptionKey: String(localized: "You can't block yourself.", bundle: appStringsBundle)]
            )
        }

        do {
            try await client
                .from("user_blocks")
                .insert(NewUserBlock(blocker_id: user.id, blocked_id: userId))
                .execute()
        } catch {
            // Already blocked — the caller asked for a state, and it's already the state.
            guard Self.isDuplicateKeyError(error) else { throw error }
        }
        await invalidateBlockedCache()
    }

    func unblockUser(_ userId: UUID) async throws {
        guard let user = try await getCurrentUser() else { return }
        try await client
            .from("user_blocks")
            .delete()
            .eq("blocker_id", value: user.id)
            .eq("blocked_id", value: userId)
            .execute()
        await invalidateBlockedCache()
    }

    /// The ids the current user has blocked. Cached briefly because the feed, search, activity
    /// and profile screens all need it and it changes only when the user blocks someone.
    ///
    /// Two things this must get right, because a block that quietly stops applying is worse
    /// than no block at all:
    ///
    /// * **A failed query is not an empty block list.** Losing the network used to produce an
    ///   empty set that was then cached as authoritative, so for the next minute every blocked
    ///   user reappeared across the feed, search and activity.
    /// * **The cache belongs to one account.** Signing out and back in as somebody else used
    ///   to inherit the previous user's list until it expired.
    func blockedUserIds() async -> Set<UUID> {
        guard let user = try? await getCurrentUser() else {
            await blockedCache.clear()
            return []
        }

        if let cached = await blockedCache.value(for: user.id) { return cached }

        struct BlockRow: Decodable { let blocked_id: UUID }
        do {
            let rows: [BlockRow] = try await client
                .from("user_blocks")
                .select("blocked_id")
                .eq("blocker_id", value: user.id)
                .execute()
                .value
            let ids = Set(rows.map(\.blocked_id))
            await blockedCache.store(ids, for: user.id)
            return ids
        } catch {
            // Serve the last known good list rather than "nobody is blocked", and don't let
            // the failure become the cached answer.
            return await blockedCache.lastKnown(for: user.id) ?? []
        }
    }

    func isBlocked(_ userId: UUID) async -> Bool {
        await blockedUserIds().contains(userId)
    }

    /// Blocked users with their profiles, for the management screen in Settings. Apple expects
    /// a block to be reversible, so this list has to exist.
    func fetchBlockedUsers() async throws -> [BlockedUser] {
        guard let user = try await getCurrentUser() else { return [] }

        struct BlockRow: Decodable {
            let blocked_id: UUID
            let created_at: Date?
        }
        let rows: [BlockRow] = try await client
            .from("user_blocks")
            .select("blocked_id, created_at")
            .eq("blocker_id", value: user.id)
            .order("created_at", ascending: false)
            .execute()
            .value

        guard !rows.isEmpty else { return [] }

        let profiles = try await batchGetProfiles(ids: rows.map { $0.blocked_id.uuidString })
        let profilesById = Dictionary(uniqueKeysWithValues: profiles.map { ($0.id, $0) })

        return rows.compactMap { row in
            guard let profile = profilesById[row.blocked_id] else { return nil }
            return BlockedUser(profile: profile, blockedAt: row.created_at)
        }
    }

    func invalidateBlockedCache() async {
        await blockedCache.clear()
    }
}

/// The blocked-id cache, isolated so the overlapping loads across tabs can't race on it.
///
/// Keyed by owner: `value(for:)` returns nothing when the id doesn't match, which is what
/// stops one account's block list from applying to the next person who signs in on the
/// same device.
actor BlockedIdsCache {
    private var ownerId: UUID?
    private var ids: Set<UUID>?
    private var stamp = Date.distantPast

    private let lifetime: TimeInterval = 60

    /// The cached list, but only while it is fresh *and* belongs to this user.
    func value(for owner: UUID) -> Set<UUID>? {
        guard ownerId == owner, Date().timeIntervalSince(stamp) < lifetime else { return nil }
        return ids
    }

    /// The cached list regardless of age, used when a refresh fails and stale beats empty.
    func lastKnown(for owner: UUID) -> Set<UUID>? {
        ownerId == owner ? ids : nil
    }

    func store(_ newIds: Set<UUID>, for owner: UUID) {
        ownerId = owner
        ids = newIds
        stamp = Date()
    }

    func clear() {
        ownerId = nil
        ids = nil
        stamp = .distantPast
    }
}

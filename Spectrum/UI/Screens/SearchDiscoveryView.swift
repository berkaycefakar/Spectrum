import SwiftUI
import Supabase

/// Static ambient glow behind the discovery screen. Kept separate from `SearchDiscoveryView`
/// so typing in the search field doesn't force these blurs to redraw.
private struct SearchAmbientBackground: View {
    var body: some View {
        ZStack {
            Circle()
                .fill(Color.spectrumAccent.opacity(0.15))
                .frame(width: 300, height: 300)
                .blur(radius: 80)
                .offset(x: -150, y: -300)

            Circle()
                .fill(Color(hex: "#00FFFF").opacity(0.15))
                .frame(width: 250, height: 250)
                .blur(radius: 60)
                .offset(x: 150, y: 100)
        }
        .allowsHitTesting(false)
    }
}

/// Search & Discovery Screen
/// Purpose: Find songs to log with visual recommendations before searching
struct SearchDiscoveryView: View {
    @State private var searchText = ""
    @State private var trackResults: [Track] = []
    @State private var albumResults: [Album] = []
    @State private var artistResults: [Artist] = []
    @State private var userResults: [Profile] = []
    @State private var selectedTrack: Track?
    @State private var isSearching = false
    @State private var showAllTrackResults = false
    @State private var showAllAlbumResults = false
    @State private var showAllArtistResults = false
    @State private var searchTask: Task<Void, Never>?
    
    // A rotating selection is shown each launch (see `.task`) so Discover doesn't feel static.
    @State private var trendingVibes: [TrendingVibe] = []
    @FocusState private var searchFocused: Bool
    @StateObject private var reselection = TabReselectionState.shared
    /// Value-based navigation so tapping Discover while already on it returns to the root.
    @State private var path = NavigationPath()

    /// Full pool of mood shortcuts to sample from.
    private static let vibePool: [TrendingVibe] = [
        TrendingVibe(name: String(localized: "Late Night Drive", bundle: appStringsBundle), gradient: [Color(hex: "#1a1a2e"), Color(hex: "#16213e")], icon: "car.fill", query: "late night driving"),
        TrendingVibe(name: String(localized: "Gym Hype", bundle: appStringsBundle), gradient: [Color(hex: "#ff416c"), Color(hex: "#ff4b2b")], icon: "bolt.fill", query: "workout"),
        TrendingVibe(name: String(localized: "Heartbreak", bundle: appStringsBundle), gradient: [Color(hex: "#667eea"), Color(hex: "#764ba2")], icon: "heart.slash.fill", query: "heartbreak"),
        TrendingVibe(name: String(localized: "Chill Vibes", bundle: appStringsBundle), gradient: [Color(hex: "#11998e"), Color(hex: "#38ef7d")], icon: "leaf.fill", query: "chill"),
        TrendingVibe(name: String(localized: "Party Mode", bundle: appStringsBundle), gradient: [Color(hex: "#f12711"), Color(hex: "#f5af19")], icon: "sparkles", query: "party"),
        TrendingVibe(name: String(localized: "Focus Flow", bundle: appStringsBundle), gradient: [Color(hex: "#4776E6"), Color(hex: "#8E54E9")], icon: "brain.head.profile", query: "focus"),
        TrendingVibe(name: String(localized: "Rainy Day", bundle: appStringsBundle), gradient: [Color(hex: "#3a6073"), Color(hex: "#16222a")], icon: "cloud.rain.fill", query: "rainy day"),
        TrendingVibe(name: String(localized: "Summer Heat", bundle: appStringsBundle), gradient: [Color(hex: "#f7971e"), Color(hex: "#ffd200")], icon: "sun.max.fill", query: "summer hits"),
        TrendingVibe(name: String(localized: "Throwback", bundle: appStringsBundle), gradient: [Color(hex: "#8E2DE2"), Color(hex: "#4A00E0")], icon: "backward.fill", query: "2000s hits"),
        TrendingVibe(name: String(localized: "Deep Focus", bundle: appStringsBundle), gradient: [Color(hex: "#000428"), Color(hex: "#004e92")], icon: "headphones", query: "deep focus"),
        TrendingVibe(name: String(localized: "Feel Good", bundle: appStringsBundle), gradient: [Color(hex: "#f857a6"), Color(hex: "#ff5858")], icon: "face.smiling.fill", query: "feel good"),
        TrendingVibe(name: String(localized: "Midnight Mood", bundle: appStringsBundle), gradient: [Color(hex: "#232526"), Color(hex: "#414345")], icon: "moon.stars.fill", query: "late night r&b")
    ]
    
    /// What this app's own users have logged recently. Empty until the community is active.
    @State private var discoverTracks: [Track] = []
    /// Apple Music's most-played chart — the half of Discover that is full on day one.
    @State private var chartTracks: [Track] = []
    
    var body: some View {
        NavigationStack(path: $path) {
            ZStack {
                // Background
                Color.black.ignoresSafeArea()
                
                // Extracted into its own view: these large blurs are expensive, and inline
                // they were re-rendered on every keystroke because `searchText` lives in
                // this view's state. As a separate input-free view, SwiftUI skips them.
                SearchAmbientBackground()

                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        // Header
                        Text("Discover")
                            .font(.largeTitle)
                            .fontWeight(.bold)
                            .foregroundStyle(.white)
                            .padding(.horizontal)
                        
                        // Floating Search Bar
                        searchBar
                            .padding(.horizontal)
                        
                        if searchText.isEmpty {
                            // Show discovery content when not searching
                            DiscoveryContentView(
                                trendingVibes: trendingVibes,
                                chartTracks: chartTracks,
                                discoverTracks: discoverTracks,
                                searchText: $searchText,
                                selectedTrack: $selectedTrack
                            )
                        } else {
                            // Show search results
                            searchResultsView
                        }
                    }
                    .padding(.top, 20)
                    .padding(.bottom, 100)
                }
                .scrollDismissesKeyboard(.immediately)
                .onTapGesture { searchFocused = false }
                .tracksTabBarScroll(tab: 1)
            }
            .appRouteDestinations()
            .navigationBarHidden(true)
            .task {
                if trendingVibes.isEmpty {
                    trendingVibes = Array(Self.vibePool.shuffled().prefix(6))
                }
                await loadDiscoverTracks()
            }
            .sheet(item: $selectedTrack) { track in
                AddLogView(track: track, isPresented: Binding(
                    get: { selectedTrack != nil },
                    set: { if !$0 { selectedTrack = nil } }
                ))
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
            }
        }
        .onChange(of: reselection.token(for: 1)) { _, _ in
            path = NavigationPath()
        }
    }
    
    // MARK: - Search Bar
    private var searchBar: some View {
        HStack(spacing: 12) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(.white.opacity(0.6))
            
            TextField("Songs, albums, artists, users...", text: $searchText)
                .focused($searchFocused)
                .foregroundStyle(.white)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .onSubmit {
                    Task { await performSearch(query: searchText) }
                }
                .onChange(of: searchText) { oldValue, newValue in
                    searchTask?.cancel()
                    guard newValue.count >= 2 else {
                        trackResults = []
                        albumResults = []
                        artistResults = []
                        userResults = []
                        isSearching = false
                        return
                    }
                    searchTask = Task {
                        // 350ms: long enough to coalesce a burst of typing, short enough
                        // that results don't feel like they lag behind the keyboard.
                        try? await Task.sleep(nanoseconds: 350_000_000)
                        guard !Task.isCancelled else { return }
                        await performSearch(query: newValue)
                    }
                }
            
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                    trackResults = []
                    albumResults = []
                    artistResults = []
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.white.opacity(0.5))
                }
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(.white.opacity(0.15), lineWidth: 1)
        )
    }
    
    // MARK: - Search Results
    private var searchResultsView: some View {
        VStack(alignment: .leading, spacing: 16) {
            if isSearching {
                HStack {
                    Spacer()
                    ProgressView()
                        .tint(.white)
                    Spacer()
                }
                .padding(.top, 40)
            } else if trackResults.isEmpty && albumResults.isEmpty && artistResults.isEmpty && userResults.isEmpty && !searchText.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 40))
                        .foregroundStyle(.white.opacity(0.3))
                    Text("No tracks found")
                        .foregroundStyle(.white.opacity(0.5))
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 60)
            } else {
                Text("\(trackResults.count) Songs • \(albumResults.count) Albums • \(artistResults.count) Artists • \(userResults.count) Users")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.5))
                    .padding(.horizontal)
                
                // Tracks
                if !trackResults.isEmpty {
                    Text("Songs")
                        .font(.headline)
                        .foregroundStyle(.white)
                        .padding(.horizontal)
                    
                    let tracksToShow = showAllTrackResults ? trackResults : Array(trackResults.prefix(5))
                    
                    LazyVStack(spacing: 12) {
                        ForEach(tracksToShow) { track in
                            QuickAddTrackRow(track: track) {
                                selectedTrack = track
                            }
                        }
                        
                        if trackResults.count > 5 {
                            Button(showAllTrackResults ? "Show less" : "See more") {
                                withAnimation(.spring()) {
                                    showAllTrackResults.toggle()
                                }
                            }
                            .font(.subheadline)
                            .foregroundStyle(Color.spectrumAccent)
                            .padding(.top, 4)
                        }
                    }
                    .padding(.horizontal)
                }
                
                // Albums
                if !albumResults.isEmpty {
                    Text("Albums")
                        .font(.headline)
                        .foregroundStyle(.white)
                        .padding(.horizontal)
                        .padding(.top, 8)
                    
                    let albumsToShow = showAllAlbumResults ? albumResults : Array(albumResults.prefix(5))
                    
                    LazyVStack(spacing: 12) {
                        ForEach(albumsToShow) { album in
                            AlbumRow(album: album)
                        }
                        
                        if albumResults.count > 5 {
                            Button(showAllAlbumResults ? "Show less" : "See more") {
                                withAnimation(.spring()) {
                                    showAllAlbumResults.toggle()
                                }
                            }
                            .font(.subheadline)
                            .foregroundStyle(Color.spectrumAccent)
                            .padding(.top, 4)
                        }
                    }
                    .padding(.horizontal)
                }
                
                // Artists
                if !artistResults.isEmpty {
                    Text("Artists")
                        .font(.headline)
                        .foregroundStyle(.white)
                        .padding(.horizontal)
                        .padding(.top, 8)

                    let artistsToShow = showAllArtistResults ? artistResults : Array(artistResults.prefix(5))

                    LazyVStack(spacing: 12) {
                        ForEach(artistsToShow) { artist in
                            ArtistRow(artist: artist)
                        }

                        if artistResults.count > 5 {
                            Button(showAllArtistResults ? "Show less" : "See more") {
                                withAnimation(.spring()) {
                                    showAllArtistResults.toggle()
                                }
                            }
                            .font(.subheadline)
                            .foregroundStyle(Color.spectrumAccent)
                            .padding(.top, 4)
                        }
                    }
                    .padding(.horizontal)
                }

                // Users
                if !userResults.isEmpty {
                    Text("Users")
                        .font(.headline)
                        .foregroundStyle(.white)
                        .padding(.horizontal)
                        .padding(.top, 8)

                    LazyVStack(spacing: 12) {
                        ForEach(userResults) { user in
                            UserRow(profile: user)
                        }
                    }
                    .padding(.horizontal)
                }
            }
        }
    }
    
    // MARK: - Data Loading
    private func loadDiscoverTracks() async {
        // Two independent rows, loaded in parallel so a slow chart doesn't hold up the
        // community list (or the other way round).
        async let charts = MusicService.shared.fetchTopSongs(limit: 20)
        async let community = Self.communityTrendingTracks()

        let (chartResult, communityResult) = await (charts, community)

        await MainActor.run {
            chartTracks = chartResult
            // Fall back to the chart rather than to a hardcoded seed list: before this, a
            // fresh install showed the same six artists to everybody, forever.
            discoverTracks = communityResult.isEmpty
                ? Array(chartResult.prefix(10))
                : communityResult
        }
    }

    /// Recently logged tracks, resolved back into catalog entries. Empty when nobody has
    /// logged anything yet, or when the lookup fails.
    private static func communityTrendingTracks() async -> [Track] {
        guard
            let trendingIds = try? await SupabaseManager.shared.fetchTrendingTrackIds(limit: 12),
            !trendingIds.isEmpty
        else { return [] }

        let byId = await MusicService.shared.fetchTracks(ids: trendingIds)
        // Keep the recency order from the query.
        return trendingIds.compactMap { byId[$0] }
    }

    private func performSearch(query: String) async {
        guard !query.isEmpty else {
            await MainActor.run {
                trackResults = []
                albumResults = []
                artistResults = []
                userResults = []
                isSearching = false
                showAllTrackResults = false
                showAllAlbumResults = false
                showAllArtistResults = false
            }
            return
        }

        await MainActor.run {
            isSearching = true
        }

        guard !Task.isCancelled else { return }

        // Each source fails on its own. They used to be awaited as one tuple, so a single
        // throw — a MusicKit request while catalog access is denied, say — discarded the
        // three results that *had* come back. Searching for a friend's username returned
        // nothing simply because Apple Music was unavailable.
        // (`MusicService` already logs its own failures; `searchUsers` is logged here.)
        async let tracks = (try? await MusicService.shared.search(query: query)) ?? []
        async let albums = (try? await MusicService.shared.searchAlbums(query: query)) ?? []
        async let artists = (try? await MusicService.shared.searchArtists(query: query)) ?? []
        async let users = Self.searchUsersOrEmpty(query)

        var (trackRes, albumRes, artistRes, userRes) = await (tracks, albums, artists, users)

        // A slower request from an earlier keystroke must not overwrite newer results.
        guard !Task.isCancelled else { return }

        let normalizedQuery = query.lowercased().trimmingCharacters(in: .whitespaces)

        // Prefer rows whose *artist* matches what was typed: searching "radiohead" should
        // lead with Radiohead's own records, not a compilation that happens to rank higher.
        albumRes.sort { Self.artistMatchRank($0.artist, normalizedQuery) > Self.artistMatchRank($1.artist, normalizedQuery) }
        trackRes.sort { Self.artistMatchRank($0.artist, normalizedQuery) > Self.artistMatchRank($1.artist, normalizedQuery) }

        await MainActor.run {
            self.trackResults = trackRes
            self.albumResults = albumRes
            self.artistResults = artistRes
            self.userResults = userRes
            self.isSearching = false
            self.showAllTrackResults = false
            self.showAllAlbumResults = false
            self.showAllArtistResults = false
        }
    }

    /// 1 when the credited artist relates to the query, 0 otherwise. Deliberately a rank
    /// rather than a comparison: the previous predicate returned `false` for equal elements
    /// *and* for "b before a", which isn't a strict weak ordering — `sort` is free to produce
    /// any arrangement from that, so the same search could come back in a different order.
    private static func artistMatchRank(_ artist: String, _ normalizedQuery: String) -> Int {
        guard !normalizedQuery.isEmpty else { return 0 }
        let lowered = artist.lowercased()
        return (lowered.contains(normalizedQuery) || normalizedQuery.contains(lowered)) ? 1 : 0
    }

    private static func searchUsersOrEmpty(_ query: String) async -> [Profile] {
        do {
            return try await SupabaseManager.shared.searchUsers(query: query)
        } catch {
            debugLog("User search failed for '\(query)':", error)
            return []
        }
    }
}

// MARK: - Supporting Models

struct TrendingVibe: Identifiable {
    let id = UUID()
    let name: String
    let gradient: [Color]
    let icon: String
    /// Musical search term this mood maps to. Tapping the vibe searches for real tracks
    /// (e.g. "synthwave") instead of the literal label ("Late Night Drive"), which returned
    /// nothing.
    let query: String
}

// MARK: - Discovery Content (extracted to prevent unnecessary recomputation)

struct DiscoveryContentView: View {
    let trendingVibes: [TrendingVibe]
    /// Apple Music's most-played chart.
    let chartTracks: [Track]
    /// What Spectrum's own users logged recently.
    let discoverTracks: [Track]
    @Binding var searchText: String
    @Binding var selectedTrack: Track?

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            // Trending Vibes Section
            VStack(alignment: .leading, spacing: 16) {
                Text("Trending Vibes")
                    .font(.headline)
                    .foregroundStyle(.white)
                    .padding(.horizontal)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(trendingVibes) { vibe in
                            NavigationLink {
                                VibeDetailView(vibe: vibe, selectedTrack: $selectedTrack)
                            } label: {
                                TrendingVibeCard(vibe: vibe)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal)
                }
            }

            // Top Charts — Apple Music's own most-played songs. Horizontal so it reads as
            // a chart rather than competing with the list below it.
            if !chartTracks.isEmpty {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Top Charts")
                        .font(.headline)
                        .foregroundStyle(.white)
                        .padding(.horizontal)

                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 14) {
                            ForEach(Array(chartTracks.enumerated()), id: \.element.id) { index, track in
                                ChartTrackCard(rank: index + 1, track: track)
                            }
                        }
                        .padding(.horizontal)
                    }
                }
            }

            // Community ranking; hidden until there are enough ratings to mean something.
            TopRatedSection()

            // Quick Add Section.
            //
            // The "See All" button here did nothing — it carried a `TODO: Navigate to full
            // list` and no destination. This list is already the whole list, so the control
            // is gone rather than left as a dead tap target.
            VStack(alignment: .leading, spacing: 16) {
                Text(discoverTracks.isEmpty ? "Quick Add" : "Logged Recently")
                    .font(.headline)
                    .foregroundStyle(.white)
                    .padding(.horizontal)

                // Track list
                LazyVStack(spacing: 12) {
                    ForEach(discoverTracks) { track in
                        QuickAddTrackRow(track: track) {
                            selectedTrack = track
                        }
                    }
                }
                .padding(.horizontal)
            }
        }
    }
}

// MARK: - Trending Vibe Card

struct TrendingVibeCard: View {
    let vibe: TrendingVibe

    @State private var covers: [URL] = []

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            LinearGradient(colors: vibe.gradient, startPoint: .topLeading, endPoint: .bottomTrailing)

            // Fanned covers from the mood's playlist; the icon stands in until they load.
            ZStack {
                if covers.isEmpty {
                    Image(systemName: vibe.icon)
                        .font(.system(size: 34, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.35))
                }
                ForEach(Array(covers.prefix(3).enumerated()), id: \.offset) { i, url in
                    AsyncImage(url: url) { phase in
                        if let image = phase.image {
                            image.resizable().scaledToFill()
                        } else {
                            Color.white.opacity(0.08)
                        }
                    }
                    .frame(width: 58, height: 58)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .shadow(color: .black.opacity(0.35), radius: 6, y: 3)
                    .rotationEffect(.degrees(Double(i - 1) * 10))
                    .offset(x: CGFloat(i - 1) * 26, y: i == 1 ? -6 : 2)
                    .zIndex(i == 1 ? 1 : 0)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            .padding(.top, 14)
            .padding(.trailing, 40)

            LinearGradient(colors: [.clear, .black.opacity(0.45)], startPoint: .center, endPoint: .bottom)

            HStack(spacing: 6) {
                Image(systemName: vibe.icon).font(.caption.weight(.bold))
                Text(vibe.name)
                    .font(.subheadline.weight(.bold))
                    .lineLimit(1)
            }
            .foregroundStyle(.white)
            .padding(12)
        }
        .frame(width: 176, height: 118)
        .clipShape(RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(.white.opacity(0.15), lineWidth: 1))
        .contentShape(RoundedRectangle(cornerRadius: 18))
        .task(id: vibe.query) {
            guard let result = await VibeStore.shared.tracks(for: vibe.query) else { return }
            var seen = Set<String>()
            covers = result.tracks.filter { seen.insert($0.artworkUrl100).inserted }
                .prefix(3)
                .compactMap { URL(string: $0.artworkUrl100.replacingOccurrences(of: "100x100", with: "200x200")) }
        }
    }
}

/// One fetch per mood per session, shared by the card's covers and the mood's page.
@MainActor
final class VibeStore {
    static let shared = VibeStore()
    private var cache: [String: (playlist: String?, tracks: [Track])] = [:]

    func tracks(for query: String) async -> (playlist: String?, tracks: [Track])? {
        if let hit = cache[query] { return hit }
        guard let result = try? await MusicService.shared.vibeTracks(query: query), !result.tracks.isEmpty else { return nil }
        cache[query] = result
        return result
    }
}

// MARK: - Vibe Detail

/// A mood's own page: its colors up top, then the songs from Apple Music's playlist for it.
struct VibeDetailView: View {
    let vibe: TrendingVibe
    @Binding var selectedTrack: Track?

    @State private var tracks: [Track] = []
    @State private var playlist: String?
    @State private var loading = true

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ZStack(alignment: .bottomLeading) {
                    LinearGradient(colors: vibe.gradient, startPoint: .topLeading, endPoint: .bottomTrailing)
                    LinearGradient(colors: [.clear, .black], startPoint: .center, endPoint: .bottom)
                    VStack(alignment: .leading, spacing: 6) {
                        Image(systemName: vibe.icon)
                            .font(.system(size: 30, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.85))
                        Text(vibe.name)
                            .font(.system(size: 36, weight: .heavy))
                            .foregroundStyle(.white)
                        if let playlist {
                            Text("From \(playlist) on Apple Music")
                                .font(.subheadline)
                                .foregroundStyle(.white.opacity(0.7))
                        }
                    }
                    .padding(20)
                }
                .frame(height: 260)

                if loading {
                    ProgressView().tint(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 40)
                } else if tracks.isEmpty {
                    Text("Couldn't load songs for this vibe.")
                        .foregroundStyle(.white.opacity(0.5))
                        .frame(maxWidth: .infinity)
                        .padding(.top, 40)
                } else {
                    LazyVStack(spacing: 12) {
                        ForEach(tracks) { track in
                            QuickAddTrackRow(track: track) { selectedTrack = track }
                        }
                    }
                    .padding(.horizontal)
                    .padding(.top, 16)
                }
            }
            .padding(.bottom, 120)
        }
        .background(Color.black.ignoresSafeArea())
        .ignoresSafeArea(edges: .top)
        .toolbarBackground(.hidden, for: .navigationBar)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarHidden(false)
        .task {
            if let result = await VibeStore.shared.tracks(for: vibe.query) {
                tracks = result.tracks
                playlist = result.playlist
            }
            loading = false
        }
    }
}

// MARK: - Quick Add Track Row

/// One entry in the Apple Music chart row: ranked artwork, title, artist.
///
/// A `NavigationLink(value:)` rather than a sheet — tapping a chart entry should open the
/// track's page (community score, preview, log button), and value-based links are what lets
/// "tap Discover again" pop back out of it.
struct ChartTrackCard: View {
    let rank: Int
    let track: Track

    var body: some View {
        NavigationLink(value: AppRoute.track(track)) {
            VStack(alignment: .leading, spacing: 8) {
                ZStack(alignment: .bottomLeading) {
                    AsyncImage(url: track.artworkUrl600) { phase in
                        switch phase {
                        case .success(let image):
                            image.resizable().aspectRatio(contentMode: .fill)
                        case .failure:
                            Color.white.opacity(0.08)
                        default:
                            Color.white.opacity(0.08)
                        }
                    }
                    .frame(width: 140, height: 140)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14)
                            .stroke(.white.opacity(0.12), lineWidth: 1)
                    )

                    Text("\(rank)")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(.black.opacity(0.55), in: Capsule())
                        .padding(8)
                }

                Text(track.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)

                Text(track.artist)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(1)
            }
            .frame(width: 140, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // One label for the whole card: VoiceOver otherwise reads the rank, title and artist
        // as three separate unlabelled elements.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Number \(rank), \(track.title) by \(track.artist)")
        .accessibilityAddTraits(.isButton)
    }
}

struct QuickAddTrackRow: View {
    let track: Track
    let onAddTapped: () -> Void
    
    var body: some View {
        HStack(spacing: 12) {
            // Tappable area for track detail navigation
            NavigationLink(value: AppRoute.track(track)) {
                HStack(spacing: 12) {
                    // Album Art
                    AsyncImage(url: URL(string: track.artworkUrl100)) { phase in
                        if let image = phase.image {
                            image
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                        } else {
                            Color.gray.opacity(0.3)
                        }
                    }
                    .frame(width: 56, height: 56)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    
                    // Track Info
                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.title)
                            .font(.subheadline)
                            .fontWeight(.semibold)
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        
                        Text(track.artist)
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.6))
                            .lineLimit(1)
                    }
                    
                    Spacer()
                }
                // The card background is on the outer HStack, outside this link, so the gap
                // between the title and the add button was not tappable without this.
                .contentShape(Rectangle())
            }
            .buttonStyle(PlainButtonStyle())
            
            // Add Button (separate from navigation)
            Button(action: onAddTapped) {
                Image(systemName: "plus.circle.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(
                        LinearGradient(
                            colors: [Color.spectrumAccent, Color.spectrumAccent],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .shadow(color: Color.spectrumAccent.opacity(0.4), radius: 6)
            }
        }
        .padding(12)
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(.white.opacity(0.1), lineWidth: 1)
        )
    }
}

// MARK: - Album Row

struct AlbumRow: View {
    let album: Album
    
    var body: some View {
        NavigationLink(value: AppRoute.album(album)) {
            HStack(spacing: 12) {
                AsyncImage(url: URL(string: album.artworkUrl100)) { phase in
                    if let image = phase.image {
                        image
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                    } else {
                        Color.gray.opacity(0.3)
                    }
                }
                .frame(width: 56, height: 56)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                
                VStack(alignment: .leading, spacing: 2) {
                    Text(album.title)
                        .font(.subheadline)
                        .fontWeight(.semibold)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    
                    Text(album.artist)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.6))
                        .lineLimit(1)
                    
                    if let count = album.trackCount {
                        Text("\(count) tracks")
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.4))
                    }
                }
                
                Spacer()
            }
            .padding(12)
            .background(.ultraThinMaterial)
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .stroke(.white.opacity(0.1), lineWidth: 1)
            )
        }
        .buttonStyle(PlainButtonStyle())
    }
}

// MARK: - Artist Row

struct ArtistRow: View {
    let artist: Artist

    var body: some View {
        NavigationLink(value: AppRoute.artist(name: artist.name, id: artist.id)) {
            HStack(spacing: 12) {
                // Artist artwork or initial
                ZStack {
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [Color.spectrumAccent.opacity(0.4), Color(hex: "#8B00FF").opacity(0.2)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 56, height: 56)

                    if let artworkUrl = artist.artworkUrl {
                        AsyncImage(url: artworkUrl) { phase in
                            if let image = phase.image {
                                image
                                    .resizable()
                                    .aspectRatio(contentMode: .fill)
                            } else {
                                Text(String(artist.name.prefix(1)).uppercased())
                                    .font(.title3)
                                    .fontWeight(.bold)
                                    .foregroundStyle(.white)
                            }
                        }
                        .frame(width: 52, height: 52)
                        .clipShape(Circle())
                    } else {
                        Text(String(artist.name.prefix(1)).uppercased())
                            .font(.title3)
                            .fontWeight(.bold)
                            .foregroundStyle(.white)
                    }
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(artist.name)
                        .font(.subheadline)
                        .fontWeight(.semibold)
                        .foregroundStyle(.white)
                        .lineLimit(1)

                    if !artist.genres.isEmpty {
                        Text(artist.genres.prefix(2).joined(separator: ", "))
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.6))
                            .lineLimit(1)
                    } else {
                        Text(String(localized: "Artist", bundle: appStringsBundle))
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.4))
                    }
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.3))
            }
            .padding(12)
            .background(.ultraThinMaterial)
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .stroke(.white.opacity(0.1), lineWidth: 1)
            )
        }
        .buttonStyle(PlainButtonStyle())
    }
}

// MARK: - User Row

struct UserRow: View {
    let profile: Profile
    /// Shows a "Follows you" tag under the name.
    var followsYou: Bool = false
    
    var body: some View {
        NavigationLink(value: AppRoute.user(profile.id)) {
            HStack(spacing: 12) {
                // Avatar. The accent circle used to sit 4pt wider than the photo, which drew
                // an orange ring around every picture; now it's only the no-photo fallback.
                ZStack {
                    Circle()
                        .fill(profile.avatarUrl == nil ? Color.spectrumAccent : Color.white.opacity(0.08))
                        .frame(width: 50, height: 50)
                    
                    if let avatarUrl = profile.avatarUrl, let url = URL(string: avatarUrl) {
                        AsyncImage(url: url) { phase in
                            if let image = phase.image {
                                image
                                    .resizable()
                                    .aspectRatio(contentMode: .fill)
                            } else {
                                Image(systemName: "person.fill")
                                    .foregroundStyle(.white)
                            }
                        }
                        .frame(width: 50, height: 50)
                        .clipShape(Circle())
                    } else if let name = profile.username, !name.isEmpty {
                        Text(String(name.prefix(1)).uppercased())
                            .font(.headline)
                            .fontWeight(.bold)
                            .foregroundStyle(.white)
                    } else {
                        // No username yet: a person glyph, not a "U" that reads as an initial.
                        Image(systemName: "person.fill")
                            .foregroundStyle(.white)
                    }
                }
                
                VStack(alignment: .leading, spacing: 2) {
                    Text(profile.username ?? String(localized: "Anonymous", bundle: appStringsBundle))
                        .font(.subheadline)
                        .fontWeight(.semibold)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    
                    if let bio = profile.bio, !bio.isEmpty {
                        Text(bio)
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.6))
                            .lineLimit(1)
                    }

                    if followsYou {
                        Text("Follows you", bundle: appStringsBundle)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.75))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(.white.opacity(0.12), in: Capsule())
                            .padding(.top, 2)
                    }
                }
                
                Spacer()
                
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.3))
            }
            .padding(12)
            .background(.ultraThinMaterial)
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .stroke(.white.opacity(0.1), lineWidth: 1)
            )
        }
        .buttonStyle(PlainButtonStyle())
    }
}

// MARK: - User Profile View (other users: follow/unfollow; self: edit)

struct UserProfileView: View {
    let userId: UUID
    @State private var profile: Profile?
    @State private var isLoading = true
    @State private var isCurrentUser = false
    @State private var isFollowing = false
    @State private var isFollowLoading = false
    @State private var totalLogs = 0
    @State private var averageRating: Double = 0
    @State private var followersCount = 0
    @State private var followingCount = 0
    @State private var followersList: [Profile] = []
    @State private var followingList: [Profile] = []
    @State private var showFollowers = false
    @State private var showFollowing = false
    @State private var showEditProfile = false
    @State private var showReportProfile = false
    @State private var showBlockConfirm = false
    @State private var didBlock = false
    @State private var blockError: String?
    @Environment(\.dismiss) private var dismiss

    @State private var userReviews: [Review] = []
    @State private var userAlbumReviews: [AlbumReview] = []
    @State private var userArtistReviews: [ArtistReview] = []
    @State private var userTracks: [Int64: Track] = [:]
    @State private var userAlbums: [Int64: Album] = [:]
    @State private var userArtistBriefs: [String: ArtistBrief] = [:]
    @State private var selectedUserCategory: ProfileCategory = .songs
    /// Lifetime totals. The three lists are paged, so their counts mean "loaded so far".
    @State private var totals: (songs: Int, albums: Int, artists: Int) = (0, 0, 0)
    @State private var isLoadingMore = false

    // Best-rated first, most recent breaking ties — now applied by the server (rating,
    // created_at, id) rather than here. Re-sorting client-side worked for a single unbounded
    // fetch but breaks under paging: it only sees the rows loaded so far, so a five-star log
    // from page two would jump above a three-star one already on screen.
    private var sortedUserReviews: [Review] { userReviews }
    private var sortedUserAlbumReviews: [AlbumReview] { userAlbumReviews }
    private var sortedUserArtistReviews: [ArtistReview] { userArtistReviews }
    
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            
            if isLoading {
                ProgressView().tint(.white)
            } else if let currentProfile = profile {
                ScrollView {
                    VStack(spacing: 24) {
                        UserProfileHeader(
                            profile: currentProfile,
                            totalLogs: totalLogs,
                            averageRating: averageRating,
                            followersCount: followersCount,
                            followingCount: followingCount,
                            isCurrentUser: isCurrentUser,
                            isFollowing: isFollowing,
                            isFollowLoading: isFollowLoading,
                            onEditTapped: { showEditProfile = true },
                            onFollowTapped: { Task { await toggleFollow() } },
                            onFollowersTapped: { showFollowers = true },
                            onFollowingTapped: { showFollowing = true }
                        )
                        
                        // RLS returns only public lists here; on your own profile it also
                        // returns the private ones. The view draws whatever it is given.
DiaryEntryRow(userId: userId, isOwner: isCurrentUser, count: totals.songs + totals.albums)
                            .padding(.horizontal)
                                                ProfileListsSection(userId: userId, isOwner: isCurrentUser)
                            .padding(.horizontal)

                        VStack(alignment: .leading, spacing: 16) {
                            HStack(spacing: 0) {
                                ProfileCategoryButton(
                                    title: String(localized: "Songs", bundle: appStringsBundle),
                                    count: totals.songs,
                                    isSelected: selectedUserCategory == .songs
                                ) {
                                    withAnimation(.spring()) { selectedUserCategory = .songs }
                                }
                                ProfileCategoryButton(
                                    title: String(localized: "Albums", bundle: appStringsBundle),
                                    count: totals.albums,
                                    isSelected: selectedUserCategory == .albums
                                ) {
                                    withAnimation(.spring()) { selectedUserCategory = .albums }
                                }
                                ProfileCategoryButton(
                                    title: String(localized: "Artists", bundle: appStringsBundle),
                                    count: totals.artists,
                                    isSelected: selectedUserCategory == .artists
                                ) {
                                    withAnimation(.spring()) { selectedUserCategory = .artists }
                                }
                            }
                            .padding(.horizontal)
                            
                            if selectedUserCategory == .songs {
                                if sortedUserReviews.isEmpty {
                                    Text("No songs logged yet")
                                        .font(.subheadline)
                                        .foregroundStyle(.white.opacity(0.5))
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 32)
                                } else {
                                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 14) {
                                        ForEach(sortedUserReviews) { review in
                                            if let track = userTracks[review.itunesTrackId] {
                                                NavigationLink(destination: LogDetailView(track: track, review: review, authorUsername: profile?.username)) {
                                                    LogCoverCell(artworkUrl: track.artworkUrl600, title: track.title, rating: Double(review.rating) / 2.0, vibeColor: Color(hex: review.vibeColor))
                                                }
                                            } else {
                                                RoundedRectangle(cornerRadius: 16)
                                                    .fill(.white.opacity(0.05))
                                                    .aspectRatio(1, contentMode: .fit)
                                                    .overlay(ProgressView().tint(.white))
                                            }
                                        }
                                    }
                                }
                            } else if selectedUserCategory == .albums {
                                if sortedUserAlbumReviews.isEmpty {
                                    Text("No albums rated yet")
                                        .font(.subheadline)
                                        .foregroundStyle(.white.opacity(0.5))
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 32)
                                } else {
                                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 14) {
                                        ForEach(sortedUserAlbumReviews) { review in
                                            if let album = userAlbums[review.itunesCollectionId] {
                                                NavigationLink(destination: AlbumDetailView(album: album)) {
                                                    LogCoverCell(artworkUrl: album.artworkUrl600, title: album.title, rating: Double(review.rating) / 2.0, vibeColor: Color(hex: review.vibeColor), cornerRadius: 4)
                                                }
                                            } else {
                                                RoundedRectangle(cornerRadius: 16)
                                                    .fill(.white.opacity(0.05))
                                                    .aspectRatio(1, contentMode: .fit)
                                                    .overlay(ProgressView().tint(.white))
                                            }
                                        }
                                    }
                                }
                            } else {
                                // This tab used to be hardcoded empty: another user's artist
                                // ratings existed in the database and on their own profile,
                                // but were invisible to everyone else.
                                if sortedUserArtistReviews.isEmpty {
                                    Text("No artists rated yet")
                                        .font(.subheadline)
                                        .foregroundStyle(.white.opacity(0.5))
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 32)
                                } else {
                                    LazyVStack(spacing: 12) {
                                        ForEach(sortedUserArtistReviews) { review in
                                            ArtistReviewRow(
                                                review: review,
                                                brief: userArtistBriefs[review.artistName]
                                            )
                                        }
                                    }
                                }
                            }

                            if hasMoreInCategory {
                                // Scrolling it into view starts the next page.
                                ProgressView()
                                    .tint(.white)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 24)
                                    .task(id: pagingToken) { await loadMoreInCategory() }
                            }
                        }
                        .padding(.horizontal)
                    }
                    .padding(.top, 20)
                    .padding(.bottom, 40)
                }
                .sheet(isPresented: $showEditProfile) {
                    if let profileToEdit = profile {
                        EditProfileView(
                            isPresented: $showEditProfile,
                            currentUsername: profileToEdit.username ?? "",
                            currentBio: profileToEdit.bio ?? "",
                            currentAvatarUrl: profileToEdit.avatarUrl,
                            onSave: {
                                Task { await loadUserProfile() }
                            }
                        )
                        .presentationDetents([.medium, .large])
                    }
                }
            }
        }
        .navigationTitle(profile?.username ?? String(localized: "Profile", bundle: appStringsBundle))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let profile {
                ToolbarItem(placement: .topBarTrailing) {
                    ShareLink(item: profile.shareURL, message: Text(profile.shareMessage)) {
                        Image(systemName: "square.and.arrow.up")
                            .foregroundStyle(.white)
                    }
                    .accessibilityLabel(Text("Share Profile", bundle: appStringsBundle))
                }
            }
            // Report / block on someone else's profile — Guideline 1.2 wants both reachable
            // from the person, not only from an individual post.
            if !isCurrentUser, profile != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            showReportProfile = true
                        } label: {
                            Label("Report", systemImage: "flag")
                        }
                        Button(role: .destructive) {
                            showBlockConfirm = true
                        } label: {
                            Label("Block", systemImage: "hand.raised")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .foregroundStyle(.white)
                    }
                    .accessibilityLabel("More options")
                }
            }
        }
        .sheet(isPresented: $showFollowers) {
            FollowersFollowingListView(title: String(localized: "Followers", bundle: appStringsBundle), profiles: followersList)
        }
        .sheet(isPresented: $showFollowing) {
            FollowersFollowingListView(title: String(localized: "Following", bundle: appStringsBundle), profiles: followingList)
        }
        .sheet(isPresented: $showReportProfile) {
            ReportContentView(
                contentType: .profile,
                contentRef: userId.uuidString,
                reportedUserId: userId,
                reportedUsername: profile?.username,
                reportedText: profile?.bio,
                onBlockRequested: { Task { await blockThisUser() } }
            )
        }
        .alert("Block \(profile?.username.map { "@\($0)" } ?? String(localized: "this user", bundle: appStringsBundle))?", isPresented: $showBlockConfirm) {
            Button("Cancel", role: .cancel) { }
            Button("Block", role: .destructive) { Task { await blockThisUser() } }
        } message: {
            Text("You won't see their logs or reviews, and you'll stop following each other. You can undo this in Settings.")
        }
        .alert("Blocked", isPresented: $didBlock) {
            Button("OK", role: .cancel) { dismiss() }
        } message: {
            Text("You won't see this user's content any more.")
        }
        // Without this the catch below wrote `blockError` and nothing ever read it: tapping
        // Block while offline looked identical to a block that worked.
        .alert("Couldn't block", isPresented: Binding(
            get: { blockError != nil },
            set: { if !$0 { blockError = nil } }
        )) {
            Button("OK", role: .cancel) { blockError = nil }
        } message: {
            Text(blockError ?? "")
        }
        .task {
            await loadUserProfile()
        }
    }

    private func blockThisUser() async {
        do {
            try await SupabaseManager.shared.blockUser(userId)
            didBlock = true
        } catch {
            blockError = error.localizedDescription
        }
    }

    private func loadUserProfile() async {
        do {
            let currentUser = try await SupabaseManager.shared.getCurrentUser()
            let profileData = try await SupabaseManager.shared.getProfile(userId: userId)
            
            let isSelf = currentUser?.id == userId
            var following = false
            if !isSelf, let _ = currentUser {
                following = (try? await SupabaseManager.shared.isFollowing(userId: userId)) ?? false
            }
            
            // Five independent reads. Chained, opening a profile cost five round-trips
            // back to back before anything rendered.
            async let reviewsLoad = (try? await SupabaseManager.shared.getUserReviews(userId: userId)) ?? []
            async let albumReviewsLoad = (try? await SupabaseManager.shared.getUserAlbumReviews(userId: userId)) ?? []
            async let artistReviewsLoad = (try? await SupabaseManager.shared.getUserArtistReviews(userId: userId)) ?? []
            async let followersLoad = (try? await SupabaseManager.shared.getFollowers(userId: userId)) ?? []
            async let followingLoad = (try? await SupabaseManager.shared.getFollowing(userId: userId)) ?? []
            // The header's log count and average describe the whole profile; the lists below
            // are only the first page, so neither can be derived from them any more.
            async let totalsLoad = SupabaseManager.shared.countUserLogs(userId: userId)
            async let summaryLoad = SupabaseManager.shared.fetchUserLogSummary(userId: userId)

            let reviews = await reviewsLoad
            let albumReviews = await albumReviewsLoad
            let artistReviews = await artistReviewsLoad
            let followers = await followersLoad
            let followingList = await followingLoad
            let totals = await totalsLoad
            let summary = await summaryLoad

            await MainActor.run {
                self.profile = profileData
                self.isCurrentUser = isSelf
                self.isFollowing = following
                self.totals = totals
                self.totalLogs = totals.songs
                self.averageRating = summary.averageRating
                self.followersCount = followers.count
                self.followingCount = followingList.count
                self.followersList = followers
                self.followingList = followingList
                self.userReviews = reviews
                self.userAlbumReviews = albumReviews
                self.userArtistReviews = artistReviews
                self.isLoading = false
            }

            // Batched detail lookups instead of one request per row, all three at once.
            async let tracksLoad = MusicService.shared.fetchTracks(ids: Array(Set(reviews.map { $0.itunesTrackId })))
            async let albumsLoad = MusicService.shared.fetchAlbums(ids: Array(Set(albumReviews.map { $0.itunesCollectionId })))
            async let briefsLoad = MusicService.shared.fetchArtistBriefs(names: artistReviews.map { $0.artistName })

            let tracks = await tracksLoad
            let albums = await albumsLoad
            let briefs = await briefsLoad

            await MainActor.run {
                self.userTracks = tracks
                self.userAlbums = albums
                self.userArtistBriefs = briefs
            }
        } catch {
            await MainActor.run { self.isLoading = false }
            debugLog("Failed to load user profile: \(error)")
        }
    }
    
    // MARK: - Paging

    private var loadedCount: Int {
        switch selectedUserCategory {
        case .songs: userReviews.count
        case .albums: userAlbumReviews.count
        case .artists: userArtistReviews.count
        }
    }

    private var totalCount: Int {
        switch selectedUserCategory {
        case .songs: totals.songs
        case .albums: totals.albums
        case .artists: totals.artists
        }
    }

    private var hasMoreInCategory: Bool { loadedCount < totalCount }

    private var pagingToken: String { "\(selectedUserCategory)-\(loadedCount)" }

    /// Appends the next page of whichever tab is open.
    private func loadMoreInCategory() async {
        guard hasMoreInCategory, !isLoadingMore else { return }
        await MainActor.run { self.isLoadingMore = true }
        defer { Task { @MainActor in self.isLoadingMore = false } }

        let offset = loadedCount

        switch selectedUserCategory {
        case .songs:
            let page = (try? await SupabaseManager.shared.getUserReviews(userId: userId, offset: offset)) ?? []
            let tracks = await MusicService.shared.fetchTracks(ids: Array(Set(page.map(\.itunesTrackId))))
            await MainActor.run {
                // De-duplicated by id: a log saved while the reader was scrolling shifts
                // every later row down by one and the boundary row would arrive twice.
                let known = Set(self.userReviews.map(\.id))
                self.userReviews.append(contentsOf: page.filter { !known.contains($0.id) })
                for (id, track) in tracks { self.userTracks[id] = track }
            }

        case .albums:
            let page = (try? await SupabaseManager.shared.getUserAlbumReviews(userId: userId, offset: offset)) ?? []
            let albums = await MusicService.shared.fetchAlbums(ids: Array(Set(page.map(\.itunesCollectionId))))
            await MainActor.run {
                let known = Set(self.userAlbumReviews.map(\.id))
                self.userAlbumReviews.append(contentsOf: page.filter { !known.contains($0.id) })
                for (id, album) in albums { self.userAlbums[id] = album }
            }

        case .artists:
            let page = (try? await SupabaseManager.shared.getUserArtistReviews(userId: userId, offset: offset)) ?? []
            let briefs = await MusicService.shared.fetchArtistBriefs(names: page.map(\.artistName))
            await MainActor.run {
                let known = Set(self.userArtistReviews.map(\.id))
                self.userArtistReviews.append(contentsOf: page.filter { !known.contains($0.id) })
                for (name, brief) in briefs { self.userArtistBriefs[name] = brief }
            }
        }
    }

    private func toggleFollow() async {
        guard !isCurrentUser, !isFollowLoading else { return }
        await MainActor.run { isFollowLoading = true }
        
        do {
            if isFollowing {
                try await SupabaseManager.shared.unfollowUser(userId: userId)
                await MainActor.run {
                    isFollowing = false
                    followersCount = max(0, followersCount - 1)
                }
                followersList = (try? await SupabaseManager.shared.getFollowers(userId: userId)) ?? followersList
            } else {
                try await SupabaseManager.shared.followUser(userId: userId)
                await MainActor.run {
                    isFollowing = true
                    followersCount += 1
                }
                followersList = (try? await SupabaseManager.shared.getFollowers(userId: userId)) ?? followersList
            }
        } catch {
            debugLog("Follow error: \(error)")
        }
        
        // Re-verify from server to be sure
        let serverFollowing = (try? await SupabaseManager.shared.isFollowing(userId: userId)) ?? isFollowing
        await MainActor.run {
            isFollowing = serverFollowing
            isFollowLoading = false
        }
    }
}

// MARK: - User Profile Header (with Follow / Edit)

struct UserProfileHeader: View {
    let profile: Profile
    let totalLogs: Int
    let averageRating: Double
    let followersCount: Int
    let followingCount: Int
    let isCurrentUser: Bool
    let isFollowing: Bool
    let isFollowLoading: Bool
    let onEditTapped: () -> Void
    let onFollowTapped: () -> Void
    var onFollowersTapped: (() -> Void)? = nil
    var onFollowingTapped: (() -> Void)? = nil
    
    var body: some View {
        VStack(spacing: 20) {
            ZStack {
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [Color.spectrumAccent, Color.spectrumAccent],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 104, height: 104)
                
                if let avatarUrl = profile.avatarUrl, let url = URL(string: avatarUrl) {
                    AsyncImage(url: url) { phase in
                        if let image = phase.image {
                            image.resizable().aspectRatio(contentMode: .fill)
                        } else {
                            Image(systemName: "person.fill")
                                .font(.system(size: 40))
                                .foregroundStyle(.white)
                        }
                    }
                    .frame(width: 96, height: 96)
                    .clipShape(Circle())
                } else {
                    Text(String((profile.username ?? "U").prefix(1)).uppercased())
                        .font(.title)
                        .fontWeight(.bold)
                        .foregroundStyle(.white)
                }
            }
            
            VStack(spacing: 8) {
                Text(profile.username ?? String(localized: "Anonymous", bundle: appStringsBundle))
                    .font(.title2)
                    .fontWeight(.bold)
                    .foregroundStyle(.white)
                
                if let bio = profile.bio, !bio.isEmpty {
                    Text(bio)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.7))
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                }
            }
            
            HStack(spacing: 32) {
                UserProfileStatItem(value: "\(totalLogs)", label: String(localized: "Logs", bundle: appStringsBundle))
                UserProfileStatItem(value: String(format: "%.1f", averageRating), label: String(localized: "Avg", bundle: appStringsBundle))
                // Tappable, like on your own profile: other people's follow lists were
                // counted here but there was no way to open them.
                Button { onFollowersTapped?() } label: {
                    UserProfileStatItem(value: "\(followersCount)", label: String(localized: "Followers", bundle: appStringsBundle))
                }
                .buttonStyle(.plain)
                .disabled(onFollowersTapped == nil)
                Button { onFollowingTapped?() } label: {
                    UserProfileStatItem(value: "\(followingCount)", label: String(localized: "Following", bundle: appStringsBundle))
                }
                .buttonStyle(.plain)
                .disabled(onFollowingTapped == nil)
            }
            .padding(.top, 8)
            
            if isCurrentUser {
                Button(action: onEditTapped) {
                    HStack(spacing: 6) {
                        Image(systemName: "pencil")
                        Text("Edit Profile")
                    }
                    .font(.subheadline)
                    .fontWeight(.medium)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
                    .background(.ultraThinMaterial)
                    .clipShape(Capsule())
                    .overlay(Capsule().stroke(.white.opacity(0.2), lineWidth: 1))
                }
            } else {
                Button(action: onFollowTapped) {
                    // The label stays in the layout while loading (just hidden under the
                    // spinner) and the button has a fixed width that fits both "Follow" and
                    // "Following", so tapping it no longer shifts the profile underneath.
                    HStack(spacing: 6) {
                        Image(systemName: isFollowing ? "person.fill.checkmark" : "person.badge.plus")
                            .contentTransition(.symbolEffect(.replace))
                        Text(isFollowing ? "Following" : "Follow")
                            .contentTransition(.interpolate)
                    }
                    .opacity(isFollowLoading ? 0 : 1)
                    .overlay {
                        if isFollowLoading {
                            ProgressView().tint(.white).controlSize(.small)
                        }
                    }
                    .font(.subheadline)
                    .fontWeight(.medium)
                    .foregroundStyle(isFollowing ? .white.opacity(0.8) : .white)
                    // Fixed height too: the two icons differ by a point or two, which nudged
                    // the whole page up and down on every tap.
                    .frame(minWidth: 124, minHeight: 20, maxHeight: 20)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 10)
                    .background(
                        Group {
                            if isFollowing {
                                Color.white.opacity(0.15)
                            } else {
                                LinearGradient(
                                    colors: [Color.spectrumAccent, Color.spectrumAccent],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            }
                        }
                    )
                    .clipShape(Capsule())
                    .animation(.smooth(duration: 0.25), value: isFollowing)
                    .animation(.smooth(duration: 0.2), value: isFollowLoading)
                }
                .disabled(isFollowLoading)
            }
        }
        .padding(.vertical, 20)
    }
}

struct UserProfileStatItem: View {
    let value: String
    let label: String
    
    var body: some View {
        VStack(spacing: 4) {
            Text(value)
                .font(.title3)
                .fontWeight(.bold)
                .monospacedDigit()
                .foregroundStyle(.white)
                .contentTransition(.numericText())
                .animation(.smooth, value: value)
            Text(label)
                .font(.caption)
                .foregroundStyle(.white.opacity(0.5))
        }
    }
}

// MARK: - Preview

#Preview {
    SearchDiscoveryView()
}

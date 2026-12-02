import SwiftUI
import Supabase

/// The album page: details, then community ratings, then the track list. Rating and review
/// happen in a separate Log sheet.
struct AlbumDetailView: View {
    let album: Album
    
    @State private var showArtwork = false
    @State private var showSend = false
    @State private var tracks: [Track] = []
    @State private var tracksLoading = true
    @State private var albumRating: Double = 0
    @State private var reviewText: String = ""
    @FocusState private var reviewFieldFocused: Bool
    @State private var isSaving = false
    @State private var errorMessage: String?
    @State private var userAlbumReview: AlbumReview?
    @State private var communityReviews: [AlbumReview] = []
    @State private var reviewProfiles: [UUID: Profile] = [:]
    @State private var profileToOpen: UUID?
    @State private var showLogSheet = false
    @State private var artworkColor: ArtworkColor
    @State private var showAddToList = false
    /// Album logs used to hard-code gold, which made "what vibe did people give this?"
    /// unanswerable. Users pick it from the prism now, same as songs.
    @State private var selectedVibeHex: String = "#FFCC00"
    @State private var hasPickedVibe = false

    init(album: Album) {
        self.album = album
        _artworkColor = State(initialValue: ArtworkColorLoader.cached(album.artworkUrl600) ?? .placeholder)
    }

    private var communityStats: CommunityStats {
        CommunityStats(
            ratings: communityReviews.map(\.rating),
            vibeHexes: communityReviews.map(\.vibeColor)
        )
    }
    
    var body: some View {
        ZStack {
            // The page takes the cover's colour, the way Apple Music tints an album page.
            ZStack {
                Color.black
                LinearGradient(
                    colors: [artworkColor.accent.opacity(0.55), artworkColor.accent.opacity(0.32), artworkColor.accent.opacity(0.2)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .ignoresSafeArea()
            .animation(.easeInOut(duration: 0.45), value: artworkColor.accent)

            ScrollView {
                VStack(spacing: 28) {
                    heroSection
                    // Under the cover, where the song page has its Log button.
                    rateButton
                    communitySection
                    trackListSection
                }
                // The tab bar — and the mini-player above it when something is playing — float
                // over this scroll view, and 40pt left the rate button underneath them at the
                // bottom of the page. 120 is what the other detail screens clear them with.
                .padding(.bottom, 120)
            }
            // Under the status bar, so the blurred cover behind the hero runs to the top edge.
            .ignoresSafeArea(edges: .top)
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showSend = true
                } label: {
                    Image(systemName: "paperplane")
                        .foregroundStyle(.white)
                }
                .accessibilityLabel(Text("Send to a friend", bundle: appStringsBundle))
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showAddToList = true
                } label: {
                    Image(systemName: "text.badge.plus")
                        .foregroundStyle(.white)
                }
                .accessibilityLabel("Add to List")
            }
        }
        .fullScreenCover(isPresented: $showArtwork) { ArtworkViewer(url: album.artworkUrl600) }
        .navigationDestination(item: $profileToOpen) { UserProfileView(userId: $0) }
        .sheet(isPresented: $showSend) {
            SendToFriendView(kind: .album, contentRef: String(album.id), title: album.title,
                             subtitle: album.artist, artworkURL: album.artworkUrl600)
        }
        .sheet(isPresented: $showAddToList) {
            AddToListView(kind: .album, contentRef: String(album.id), displayTitle: album.title)
        }
        .task {
            // Four independent loads (artwork colour, track list, community ratings, the
            // user's own rating). Run in parallel — sequentially the page took as long as
            // all four combined before anything below the hero appeared.
            async let colorLoad: ArtworkColor = ArtworkColorLoader.shared.color(for: album.artworkUrl600)
            async let trackLoad: Void = loadTracks()
            async let communityLoad: Void = loadCommunityReviews()
            async let ownReviewLoad: Void = loadUserAlbumReview()

            // The colour goes on as soon as it's known: it used to wait for the track list
            // and ratings too, which is why the page stayed black for a second.
            let color = await colorLoad
            withAnimation(.easeInOut(duration: 0.3)) { artworkColor = color }
            _ = await (trackLoad, communityLoad, ownReviewLoad)

            // Pre-select the palette entry closest to the cover, but only when the cover
            // actually has a colour — a monochrome sleeve would just be a guess — and never
            // over the top of the vibe the user already saved.
            if !hasPickedVibe, !color.isNeutral {
                selectedVibeHex = VibePalette.nearest(to: color.accent)
            }
        }
        .sheet(isPresented: $showLogSheet) {
            albumLogSheet
        }
    }
    
    // MARK: - Hero (album details)
    private var heroSection: some View {
        VStack(spacing: 16) {
            if let url = album.artworkUrl600 {
                Color.clear
                    .aspectRatio(1, contentMode: .fit)
                    .overlay {
                        AsyncImage(url: url) { phase in
                            switch phase {
                            case .success(let image):
                                image
                                    .resizable()
                                    .aspectRatio(contentMode: .fill)
                            default:
                                Color.gray.opacity(0.3)
                            }
                        }
                    }
                .containerRelativeFrame(.horizontal) { width, _ in width - 80 }
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .shadow(color: .black.opacity(0.5), radius: 24, y: 12)
                .onTapGesture { showArtwork = true }
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel(Text("Show cover full screen", bundle: appStringsBundle))
            }
            
            VStack(spacing: 6) {
                Text(album.title)
                    .font(.title2)
                    .fontWeight(.bold)
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)

                // Tappable: album → artist page.
                NavigationLink(destination: ArtistDetailView(artistName: album.artist, artistId: album.artistId)) {
                    HStack(spacing: 5) {
                        Text(album.artist)
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.85))
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.4))
                    }
                }
                .buttonStyle(.plain)

                CatalogBadgeRow(
                    isExplicit: album.isExplicit,
                    audioBadges: album.audioBadges,
                    tint: artworkColor.isNeutral ? .white : artworkColor.accent
                )
                .padding(.top, 2)

                AppleMusicBadge(url: album.appleMusicLink, height: 19)
                    .padding(.top, 4)

                // Label and year, the way a sleeve credits itself. Only drawn when MusicKit
                // actually returned them — a lone bullet with nothing on either side is worse
                // than no line at all.
                if let footnote = releaseFootnote {
                    Text(footnote)
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.45))
                        .multilineTextAlignment(.center)
                        .padding(.top, 2)
                }
            }
        }
        .padding(.top, 110)
        .frame(maxWidth: .infinity)
        .background(alignment: .top) {
            // Blurred copy of the cover behind the hero, fading into the page.
            if let url = album.artworkUrl600 {
                AsyncImage(url: url) { phase in
                    if let image = phase.image {
                        image.resizable().aspectRatio(contentMode: .fill)
                    } else {
                        Color.clear
                    }
                }
                .blur(radius: 60)
                .overlay(Color.black.opacity(0.35))
                .mask(LinearGradient(colors: [.black, .black, .clear], startPoint: .top, endPoint: .bottom))
                .clipped()
            }
        }
    }

    /// "Columbia · 2024 · 14 songs", minus whatever is missing.
    private var releaseFootnote: String? {
        var parts: [String] = []
        if let label = album.recordLabel, !label.isEmpty { parts.append(label) }
        if let date = album.releaseDate {
            parts.append(date.formatted(.dateTime.year()))
        }
        if let count = album.trackCount, count > 0 {
            parts.append(count == 1 ? String(localized: "1 song", bundle: appStringsBundle) : String(localized: "\(count) songs", bundle: appStringsBundle))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    // MARK: - Community ratings
    private var communitySection: some View {
        VStack(alignment: .leading, spacing: 16) {
            CommunityStatsCard(stats: communityStats)
                .padding(.horizontal)
            if !writtenReviews.isEmpty {
                albumReviewsList
            }
        }
    }

    /// Reviews with words in them, newest first. A bare rating already counts in the card above.
    private var writtenReviews: [AlbumReview] {
        communityReviews
            .filter { !($0.reviewText ?? "").trimmingCharacters(in: .whitespaces).isEmpty }
            .sorted { $0.createdAt > $1.createdAt }
    }

    /// The written reviews, side by side like on the song page. They used to be missing:
    /// the page showed the score but not what anyone wrote.
    private var albumReviewsList: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Reviews")
                .font(.title3.weight(.bold))
                .foregroundStyle(.white)
                .padding(.horizontal)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(writtenReviews) { review in
                        TrackReviewCard(
                            review: Review(
                                id: review.id,
                                userId: review.userId,
                                itunesTrackId: review.itunesCollectionId,
                                spotifyTrackId: nil,
                                rating: review.rating,
                                reviewText: review.reviewText,
                                vibeColor: review.vibeColor,
                                createdAt: review.createdAt
                            ),
                            profile: reviewProfiles[review.userId],
                            onTapAuthor: { profileToOpen = review.userId },
                            contentType: .albumReview
                        )
                        .containerRelativeFrame(.horizontal) { width, _ in
                            writtenReviews.count == 1 ? width - 32 : width * 0.78
                        }
                    }
                }
                .scrollTargetLayout()
                .padding(.horizontal)
            }
            .scrollTargetBehavior(.viewAligned)
        }
    }
    
    // MARK: - Track list
    private var trackListSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Tracks")
                .font(.headline)
                .foregroundStyle(.white)
                .padding(.horizontal)
            
            if tracksLoading {
                HStack {
                    Spacer()
                    ProgressView().tint(.white)
                    Spacer()
                }
                .padding(.vertical, 40)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                        NavigationLink(destination: TrackDetailView(track: track)) {
                            VStack(spacing: 0) {
                                HStack(spacing: 14) {
                                    // Track number
                                    Text("\(index + 1)")
                                        .font(.subheadline)
                                        .fontWeight(.medium)
                                        .foregroundStyle(.white.opacity(0.35))
                                        .frame(width: 24)

                                    // Artwork thumbnail
                                    AsyncImage(url: track.artworkUrl600) { phase in
                                        if let image = phase.image {
                                            image.resizable().aspectRatio(contentMode: .fill)
                                        } else {
                                            Color.white.opacity(0.1)
                                        }
                                    }
                                    .frame(width: 40, height: 40)
                                    .clipShape(RoundedRectangle(cornerRadius: 8))

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(track.title)
                                            .font(.subheadline)
                                            .fontWeight(.medium)
                                            .foregroundStyle(.white)
                                            .lineLimit(1)
                                        Text(track.artist)
                                            .font(.caption)
                                            .foregroundStyle(.white.opacity(0.5))
                                            .lineLimit(1)
                                    }

                                    Spacer()

                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(.white.opacity(0.25))
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 12)
                                // The card background sits on the LazyVStack, outside the
                                // link, so without this the row's empty middle was not
                                // hit-testable — only the text and the chevron were.
                                .contentShape(Rectangle())

                                if index < tracks.count - 1 {
                                    Divider()
                                        .background(.white.opacity(0.06))
                                        .padding(.leading, 54)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .background(.ultraThinMaterial)
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .overlay(
                    RoundedRectangle(cornerRadius: 16)
                        .stroke(.white.opacity(0.1), lineWidth: 1)
                )
                .padding(.horizontal)
            }
        }
    }
    
    // MARK: - Rate / Log button (opens the sheet)
    private var rateButton: some View {
        Button {
            showLogSheet = true
        } label: {
            HStack(spacing: 8) {
                Image(systemName: userAlbumReview != nil ? "star.circle.fill" : "star.circle")
                    .font(.system(size: 18, weight: .semibold))
                Text(userAlbumReview != nil ? "Edit your rating" : "Rate this album")
                    .fontWeight(.semibold)
            }
            // The cover's colour, like the song page's Log button (it was always gold).
            .foregroundStyle(artworkColor.accent.contrastingForeground)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 15)
            .background(
                LinearGradient(
                    colors: [artworkColor.accent, artworkColor.accent.opacity(0.75)],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )
            .clipShape(Capsule())
            .shadow(color: artworkColor.accent.opacity(0.4), radius: 12, y: 4)
            .animation(.easeInOut(duration: 0.45), value: artworkColor.accent)
        }
        .padding(.horizontal)
    }
    
    // MARK: - Sheet: rating + review (Log)
    private var albumLogSheet: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        // The cover, like the song log sheet: without it the sheet was a
                        // title and some controls, with nothing to show what you're rating.
                        VStack(spacing: 10) {
                            AsyncImage(url: album.artworkUrl600) { phase in
                                if let image = phase.image {
                                    image.resizable().aspectRatio(contentMode: .fill)
                                } else {
                                    artworkColor.accent.opacity(0.3)
                                }
                            }
                            .frame(width: 150, height: 150)
                            .clipShape(RoundedRectangle(cornerRadius: 14))
                            .shadow(color: artworkColor.accent.opacity(0.45), radius: 18, y: 6)
                            Text(album.artist)
                                .font(.subheadline)
                                .foregroundStyle(.white.opacity(0.6))
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)

                        HStack {
                            Text("Your rating")
                                .font(.caption)
                                .textCase(.uppercase)
                                .foregroundStyle(.white.opacity(0.5))
                            Spacer()
                        }
                        
                        SpectrumRatingControl(
                            rating: $albumRating,
                            accentColor: Color(hex: "#FFCC00")
                        )
                        
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Your vibe")
                                .font(.caption)
                                .textCase(.uppercase)
                                .foregroundStyle(.white.opacity(0.5))

                            SpectrumPrismPicker(
                                selectedHex: $selectedVibeHex,
                                vibeColors: VibePalette.colors,
                                onManualPick: { hasPickedVibe = true },
                                beamHeight: 130
                            )
                        }

                        VStack(alignment: .leading, spacing: 8) {
                            Text("Your thoughts")
                                .font(.caption)
                                .textCase(.uppercase)
                                .foregroundStyle(.white.opacity(0.5))
                            TextField("Add a short review...", text: $reviewText, axis: .vertical)
                                .focused($reviewFieldFocused)
                                .returnDismissesKeyboard($reviewText, focus: $reviewFieldFocused)
                                .lineLimit(3...6)
                                .padding()
                                .background(.ultraThinMaterial)
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                                .foregroundStyle(.white)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12)
                                        .stroke(Color(hex: "#FFCC00").opacity(0.35), lineWidth: 1)
                                )
                        }
                        
                        if isSaving {
                            HStack {
                                ProgressView().tint(.white)
                                Text("Saving...")
                                    .font(.caption)
                                    .foregroundStyle(.white.opacity(0.6))
                            }
                        } else if let errorMessage {
                            HStack(spacing: 8) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                Text(errorMessage)
                            }
                            .font(.footnote)
                            .foregroundStyle(Color(hex: "#FF3B30"))
                        } else if userAlbumReview != nil {
                            Text("Saved")
                                .font(.footnote)
                                .foregroundStyle(Color(hex: "#FFCC00"))
                        }

                        Button {
                            saveAlbumRating()
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "checkmark.circle.fill")
                                Text("Save")
                                    .fontWeight(.semibold)
                            }
                            .foregroundStyle(.black)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(Color(hex: "#FFCC00"))
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                        }
                        // Deliberately NOT disabled when the rating is empty: a dead button
                        // told the user nothing. Tapping it now explains what's missing.
                        .disabled(isSaving)
                    }
                    .padding(24)
                }
                .scrollDismissesKeyboard(.interactively)
            }
            .navigationTitle(album.title)
            .navigationBarTitleDisplayMode(.inline)
            // Solid bar: scrolled, the cover slid under a see-through Done button.
            .toolbarBackground(Color.black, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") {
                        showLogSheet = false
                    }
                    .foregroundStyle(Color(hex: "#FFCC00"))
                }
                // A vertical TextField makes Return a newline, so the keyboard needs its own
                // way out — it sits on top of the save button otherwise.
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { reviewFieldFocused = false; Keyboard.dismiss() }
                        .fontWeight(.semibold)
                }
            }
        }
        // Tap anywhere off the field to close the keyboard. Unconditional: the FocusState lives
        // on the album page, outside this sheet, so it never reads true for the field in here,
        // which is also why the keyboard's Done used to do nothing. Simultaneous so the rating
        // control and the prism still get their taps.
        .simultaneousGesture(TapGesture().onEnded { Keyboard.dismiss() })
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .onAppear {
            // Nothing to do: `loadUserAlbumReview` has already filled in the saved values.
        }
    }
    
    private func loadTracks() async {
        do {
            let fetched = try await MusicService.shared.fetchTracksForAlbum(albumId: album.id)
            await MainActor.run {
                self.tracks = fetched
                self.tracksLoading = false
            }
        } catch {
            await MainActor.run { self.tracksLoading = false }
            debugLog("Failed to load album tracks: \(error)")
        }
    }
    
    private func loadCommunityReviews() async {
        guard let list = try? await SupabaseManager.shared.getAlbumReviews(collectionId: album.id) else { return }
        let ids = Set(list.map(\.userId)).map(\.uuidString)
        let fetched = (try? await SupabaseManager.shared.batchGetProfiles(ids: ids)) ?? []
        await MainActor.run {
            self.communityReviews = list
            self.reviewProfiles = Dictionary(fetched.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        }
    }
    
    private func loadUserAlbumReview() async {
        do {
            guard let review = try await SupabaseManager.shared.getUserAlbumReview(collectionId: album.id) else { return }
            await MainActor.run {
                self.userAlbumReview = review
                self.albumRating = Double(review.rating) / 2.0
                self.reviewText = review.reviewText ?? ""
                // Their own saved vibe wins over the artwork guess.
                self.selectedVibeHex = VibePalette.snap(review.vibeColor)
                self.hasPickedVibe = true
            }
        } catch {
            debugLog("Failed to load user album review: \(error)")
        }
    }
    
    private func saveAlbumRating() {
        guard !isSaving else { return }

        // Picking only a vibe used to hit the `albumRating > 0` guard and return silently.
        guard albumRating > 0 else {
            errorMessage = String(localized: "Add a rating before saving.", bundle: appStringsBundle)
            return
        }

        isSaving = true
        errorMessage = nil

        Task {
            do {
                let storedRating = (albumRating * 20).rounded() / 10
                try await SupabaseManager.shared.saveAlbumReview(
                    collectionId: album.id,
                    rating: storedRating,
                    text: reviewText,
                    vibeColor: selectedVibeHex
                )
                await MainActor.run { ReviewPrompter.shared.noteLogSaved() }
                await loadUserAlbumReview()
                await loadCommunityReviews()
                await MainActor.run {
                    self.isSaving = false
                    self.showLogSheet = false
                }
            } catch {
                await MainActor.run {
                    self.isSaving = false
                    self.errorMessage = String(localized: "Couldn't save: \(error.localizedDescription)", bundle: appStringsBundle)
                }
                debugLog("Failed to save album rating: \(error)")
            }
        }
    }
}

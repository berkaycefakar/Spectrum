import SwiftUI

struct LogDetailView: View {
    let track: Track
    let review: Review
    /// Only the log's owner sees edit/delete controls. Others viewing this log from a profile
    /// see it read-only.
    var isOwner: Bool = false
    /// Shown in the Report / Block wording when someone else's log is open.
    var authorUsername: String? = nil
    /// Called after the owner edits or deletes, so the presenting screen can refresh.
    var onChanged: (() -> Void)? = nil
    /// Off when this log was opened from the song's own page, where the link would loop back.
    var showsSongLink: Bool = true

    @Environment(\.dismiss) private var dismiss
    @State private var showEditSheet = false
    @State private var showDeleteAlert = false
    @State private var isDeleting = false
    /// Nil until the count comes back, so the heart doesn't flash "0" before it knows.
    @State private var likeState: LikeState?
    /// Scales with the reader's text size; a bare `.system(size: 28)` would not.
    @ScaledMetric(relativeTo: .title) private var titleSize: CGFloat = 28
    /// The rendered share card. Nil until it has been built — rendering downloads the
    /// artwork, so it can't happen inline in the toolbar action.
    @State private var shareImage: ShareCardImage?
    @State private var isRenderingShare = false
    /// The author's name for the byline; starts from what the caller passed, else loaded.
    @State private var authorName: String?

    /// Wraps `content` in a link to the song page, unless this log was opened from that page.
    @ViewBuilder
    private func songLink<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        if showsSongLink {
            NavigationLink { AppRouteView(route: .track(track)) } label: { content() }
                .buttonStyle(.plain)
                .accessibilityHint(Text("Opens the song", bundle: appStringsBundle))
        } else {
            content()
        }
    }

    var vibeColor: Color {
        Color(hex: review.vibeColor)
    }

    var body: some View {
        ZStack {
            // 1. Dynamic Background
            Color.black.ignoresSafeArea()
            
            // Ambient Glow
            Circle()
                .fill(vibeColor.opacity(0.4))
                .frame(width: 400, height: 400)
                .blur(radius: 120)
                .offset(y: -200)
            
            ScrollViewReader { scrollProxy in
            ScrollView {
                VStack(spacing: 30) {
                    // Artwork — tapping it (or the title) opens the song.
                    songLink {
                    AsyncImage(url: track.artworkUrl600) { phase in
                        if let image = phase.image {
                            image
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                        } else {
                            Color.gray.opacity(0.3)
                        }
                    }
                    .frame(width: 250, height: 250)
                    .clipShape(RoundedRectangle(cornerRadius: 24))
                    .overlay(
                        RoundedRectangle(cornerRadius: 24)
                            .stroke(.white.opacity(0.2), lineWidth: 1)
                    )
                    .shadow(color: vibeColor.opacity(0.6), radius: 30)
                    }
                    .padding(.top, 40)
                    
                    // Title & Artist
                    VStack(spacing: 8) {
                        songLink {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(track.title)
                                    .font(.system(size: titleSize, weight: .bold))
                                    .foregroundStyle(.white)
                                    .multilineTextAlignment(.center)
                                if showsSongLink {
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: titleSize * 0.55, weight: .bold))
                                        .foregroundStyle(.white.opacity(0.4))
                                }
                            }
                        }
                        
                        Text(track.artist)
                            .font(.title3)
                            .foregroundStyle(.white.opacity(0.7))


                        // Someone else's log: the byline opens their profile.
                        if !isOwner {
                            NavigationLink {
                                AppRouteView(route: .user(review.userId))
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "person.crop.circle")
                                    Text(authorName ?? authorUsername ?? String(localized: "View profile", bundle: appStringsBundle))
                                        .fontWeight(.semibold)
                                    Image(systemName: "chevron.right")
                                        .font(.caption2.weight(.bold))
                                }
                                .font(.subheadline)
                                .foregroundStyle(vibeColor)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(Capsule().fill(vibeColor.opacity(0.15)))
                            }
                            .buttonStyle(.plain)
                            .padding(.top, 4)
                            .accessibilityHint("Opens their profile")
                        }
                    }
                    
                    // The Glass Card (Review Details)
                    VStack(spacing: 24) {
                        // Rating (stored as 0-10, display as 0-5)
                        HStack(spacing: 8) {
                            let displayRating = Double(review.rating) / 2.0
                            ForEach(1...5, id: \.self) { index in
                                Image(systemName: Double(index) <= displayRating ? "star.fill" : (Double(index) - 0.5 <= displayRating ? "star.leadinghalf.filled" : "star"))
                                    .font(.title2)
                                    .foregroundStyle(Double(index) <= displayRating + 0.5 ? .yellow : .gray.opacity(0.5))
                            }
                            Text(String(format: "%.1f", displayRating))
                                .font(.title3)
                                .fontWeight(.semibold)
                                .foregroundStyle(.white.opacity(0.7))
                        }
                        
                        Divider().background(.white.opacity(0.2))
                        
                        // Review Text
                        if let text = review.reviewText, !text.isEmpty {
                            Text(ProfanityFilter.masked(text))
                                .font(.body)
                                .foregroundStyle(.white)
                                .multilineTextAlignment(.center)
                                .lineSpacing(6)
                        } else {
                            Text("No written review.")
                                .font(.body)
                                .foregroundStyle(.white.opacity(0.5))
                                .italic()
                        }
                        
                        // Date
                        Text("Logged on \(review.createdAt.displayString(date: .abbreviated, time: .shortened))")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.4))
                            .padding(.top, 10)

                        if let likeState {
                            LikeButton(
                                state: likeState,
                                // Hidden on your own log, same as in the feed.
                                onToggle: isOwner ? nil : { toggleLike() }
                            )
                        }
                    }
                    .padding(30)
                    .background(.ultraThinMaterial)
                    .clipShape(RoundedRectangle(cornerRadius: 30))
                    .overlay(
                        RoundedRectangle(cornerRadius: 30)
                            .stroke(
                                LinearGradient(
                                    colors: [vibeColor.opacity(0.5), .white.opacity(0.1)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: 1.5
                            )
                    )
                    .padding(.horizontal, 20)

                    LogCommentsSection(
                        contentType: .songReview,
                        contentId: review.id,
                        logOwnerId: review.userId,
                        accent: vibeColor,
                        scrollProxy: scrollProxy
                    )
                    .padding(.horizontal, 24)

                    Spacer(minLength: 50)
                }
            }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .task { await loadLikeState() }
        .task {
            guard !isOwner, authorUsername == nil else { return }
            authorName = try? await SupabaseManager.shared.getProfile(userId: review.userId).username
        }
        .toolbar {
            // Someone else's log: this screen shows their review full-width, so it carries the
            // app's visible Report / Block control. The feed and activity cards keep the
            // long-press shortcut only — a permanent badge on every card in a scrolling list
            // is noise, and this is where a reviewer looking for the mechanism ends up.
            if !isOwner {
                ToolbarItem(placement: .topBarTrailing) {
                    ModerationMenu(
                        target: ModerationTarget(
                            contentType: .songReview,
                            contentRef: review.id.uuidString,
                            authorId: review.userId,
                            authorUsername: authorUsername,
                            reportedText: review.reviewText
                        ),
                        onBlocked: { dismiss() }
                    )
                }
            }

            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await buildShareCard() }
                } label: {
                    if isRenderingShare {
                        ProgressView().tint(.white)
                    } else {
                        Image(systemName: "square.and.arrow.up")
                            .foregroundStyle(.white)
                    }
                }
                .disabled(isRenderingShare)
                .accessibilityLabel("Share this log")
            }

            if isOwner {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            showEditSheet = true
                        } label: {
                            Label("Edit Log", systemImage: "pencil")
                        }
                        Button(role: .destructive) {
                            showDeleteAlert = true
                        } label: {
                            Label("Delete Log", systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .foregroundStyle(.white)
                    }
                    .accessibilityLabel("Log options")
                }
            }
        }
        .sheet(item: $shareImage) { card in
            // The link rides along with the image: the picture is what gets seen, the link
            // is what turns a viewer into a listener.
            ShareSheet(items: [card.image, track.appleMusicLink as Any].compactMap { $0 })
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showEditSheet) {
            AddLogView(track: track, isPresented: $showEditSheet, editing: review, onSaved: {
                // The edited values live in `review` (a let), so the simplest correct refresh
                // is to pop back and let the profile reload.
                onChanged?()
                dismiss()
            })
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
        .alert("Delete Log", isPresented: $showDeleteAlert) {
            Button("Cancel", role: .cancel) { }
            Button("Delete", role: .destructive) { deleteLog() }
        } message: {
            Text("This will remove your log for \"\(track.title)\". This can't be undone.")
        }
    }

    private func deleteLog() {
        guard !isDeleting else { return }
        isDeleting = true
        Task {
            do {
                try await SupabaseManager.shared.deleteReview(trackId: Int64(track.id))
                await MainActor.run {
                    onChanged?()
                    dismiss()
                }
            } catch {
                await MainActor.run { isDeleting = false }
                debugLog("Failed to delete log: \(error)")
            }
        }
    }

    private func loadLikeState() async {
        let states = await SupabaseManager.shared.likeStates(
            contentType: .songReview,
            contentIds: [review.id]
        )
        await MainActor.run { self.likeState = states[review.id] ?? .unknown }
    }

    /// Optimistic, reverting only if the write fails — same contract as the feed.
    private func toggleLike() {
        let previous = likeState ?? .unknown
        let next = previous.toggled()
        likeState = next

        Task {
            do {
                if next.likedByMe {
                    try await SupabaseManager.shared.like(contentType: .songReview, contentId: review.id)
                } else {
                    try await SupabaseManager.shared.unlike(contentType: .songReview, contentId: review.id)
                }
            } catch {
                debugLog("Like toggle failed: \(error)")
                await MainActor.run { self.likeState = previous }
            }
        }
    }

    /// Builds the card, then presents the system share sheet with it.
    ///
    /// Rendering is a download plus an `ImageRenderer` pass, so the button shows a spinner
    /// rather than appearing to do nothing for a second on a slow connection.
    private func buildShareCard() async {
        guard !isRenderingShare else { return }
        isRenderingShare = true
        defer { isRenderingShare = false }

        let username = try? await SupabaseManager.shared
            .getProfile(userId: review.userId)
            .username

        guard let image = await ShareCardRenderer.render(
            track: track,
            rating: review.rating,
            vibeHex: review.vibeColor,
            reviewText: review.reviewText,
            username: username ?? nil
        ) else {
            debugLog("Share card: renderer returned nothing")
            return
        }

        shareImage = ShareCardImage(image: image)
    }
}

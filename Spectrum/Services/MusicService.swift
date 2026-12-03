import Foundation
import MusicKit

/// MusicKit-based service replacing iTunesService.
/// Uses Apple MusicKit framework for catalog search and lookup.
class MusicService {
    static let shared = MusicService()

    private init() {}

    private let artistBriefCache = ArtistBriefCache()

    // MARK: - Search: Tracks

    func search(query: String) async throws -> [Track] {
        do {
            var request = MusicCatalogSearchRequest(term: query, types: [Song.self])
            request.limit = 20
            let response = try await request.response()

            // Search responses don't include relationships, so `song.albums` / `song.artists`
            // are always nil here and every result would map with a nil collectionId —
            // breaking navigation into the album. One batched resource request fills them in.
            let songs = await withRelationships(Array(response.songs))
            return songs.map { mapSongToTrack($0) }
        } catch {
            logFailure("search(query: \(query))", error)
            throw error
        }
    }

    // MARK: - Vibes

    /// Songs for a Discover mood: the tracks of Apple Music's own editorial playlist for it,
    /// rather than songs whose *title* happens to contain the mood's words.
    /// Falls back to any matching playlist, then to a plain song search.
    func vibeTracks(query: String) async throws -> (playlist: String?, tracks: [Track]) {
        do {
            var request = MusicCatalogSearchRequest(term: query, types: [Playlist.self])
            request.limit = 10
            let playlists = Array(try await request.response().playlists)
            let pick = playlists.first { $0.curatorName == "Apple Music" } ?? playlists.first
            if let pick {
                let detailed = try await pick.with([.tracks])
                let songs: [Song] = (detailed.tracks ?? []).compactMap {
                    if case .song(let song) = $0 { return song } else { return nil }
                }
                if !songs.isEmpty {
                    let full = await withRelationships(Array(songs.prefix(50)))
                    return (pick.name, full.map { mapSongToTrack($0) })
                }
            }
            return (nil, try await search(query: query))
        } catch {
            logFailure("vibeTracks(query: \(query))", error)
            throw error
        }
    }

    /// Refetches songs with their album and artist relationships populated.
    /// Falls back to the originals if the follow-up request fails — partial data beats none.
    private func withRelationships(_ songs: [Song]) async -> [Song] {
        guard !songs.isEmpty else { return [] }

        do {
            var request = MusicCatalogResourceRequest<Song>(matching: \.id, memberOf: songs.map(\.id))
            request.properties = [.albums, .artists]
            let response = try await request.response()

            // Preserve the relevance order the search returned; the resource request doesn't
            // guarantee it.
            let byId = Dictionary(uniqueKeysWithValues: response.items.map { ($0.id, $0) })
            return songs.map { byId[$0.id] ?? $0 }
        } catch {
            logFailure("withRelationships", error)
            return songs
        }
    }

    private func logFailure(_ context: String, _ error: Error) {
        debugLog("MusicKit failure in \(context): \(error)")
        if MusicAuthorization.currentStatus != .authorized {
            debugLog("  → authorization is \(MusicAuthorization.currentStatus). This is the likely cause.")
        }
    }

    // MARK: - Charts

    /// Apple Music's own most-played chart.
    ///
    /// Discover's "trending" row is built from what *this app's* users have logged, which on
    /// a fresh install is nothing at all — it fell back to a hardcoded list of fifteen
    /// artists, so every new user saw the same six songs. The real chart fills the screen on
    /// day one and keeps changing without anybody editing the app.
    ///
    /// Returns an empty array rather than throwing: this is supplementary content, and a
    /// chart outage should leave the rest of Discover alone.
    func fetchTopSongs(limit: Int = 20) async -> [Track] {
        do {
            var request = MusicCatalogChartsRequest(kinds: [.mostPlayed], types: [Song.self])
            request.limit = limit
            let response = try await request.response()

            guard let chart = response.songCharts.first else { return [] }
            // Charts come back without relationships, same as search — without this every
            // track maps with a nil collectionId and tapping through to the album is dead.
            let songs = await withRelationships(Array(chart.items))
            return songs.map { mapSongToTrack($0) }
        } catch {
            logFailure("fetchTopSongs", error)
            return []
        }
    }

    /// Apple Music's most-played albums. Same contract as `fetchTopSongs`.
    func fetchTopAlbums(limit: Int = 20) async -> [Album] {
        do {
            var request = MusicCatalogChartsRequest(kinds: [.mostPlayed], types: [MusicKit.Album.self])
            request.limit = limit
            let response = try await request.response()

            guard let chart = response.albumCharts.first else { return [] }
            return chart.items.map { mapMusicKitAlbumToAlbum($0) }
        } catch {
            logFailure("fetchTopAlbums", error)
            return []
        }
    }

    // MARK: - Search: Albums

    func searchAlbums(query: String) async throws -> [Album] {
        do {
            var request = MusicCatalogSearchRequest(term: query, types: [MusicKit.Album.self])
            request.limit = 20
            let response = try await request.response()
            return response.albums.compactMap { mapMusicKitAlbumToAlbum($0) }
        } catch {
            logFailure("searchAlbums(query: \(query))", error)
            throw error
        }
    }

    // MARK: - Search: Artists

    func searchArtists(query: String) async throws -> [Artist] {
        do {
            var request = MusicCatalogSearchRequest(term: query, types: [MusicKit.Artist.self])
            request.limit = 20
            let response = try await request.response()
            return response.artists.compactMap { mapMusicKitArtistToArtist($0) }
        } catch {
            logFailure("searchArtists(query: \(query))", error)
            throw error
        }
    }

    // MARK: - Lookup: Artists by name

    /// Resolves artist names to their photo + catalog id.
    ///
    /// `artist_reviews` rows only carry a name, so anything listing them (the profile's
    /// Artists tab) has no artwork to show. MusicKit has no batch "match by name" request, so
    /// this fans out one search per name concurrently and caches the results — the profile
    /// reloads on every save and would otherwise re-search the same handful of names forever.
    func fetchArtistBriefs(names: [String]) async -> [String: ArtistBrief] {
        let unique = Array(Set(names.filter { !$0.isEmpty }))
        guard !unique.isEmpty else { return [:] }

        var result: [String: ArtistBrief] = [:]
        var missing: [String] = []
        for name in unique {
            if let cached = await artistBriefCache.value(for: name) {
                result[name] = cached
            } else {
                missing.append(name)
            }
        }
        guard !missing.isEmpty else { return result }

        let fetched = await withTaskGroup(of: (String, ArtistBrief?).self) { group in
            for name in missing {
                group.addTask { (name, await self.searchArtistBrief(name: name)) }
            }
            var found: [String: ArtistBrief] = [:]
            for await (name, brief) in group {
                if let brief { found[name] = brief }
            }
            return found
        }

        for (name, brief) in fetched {
            await artistBriefCache.store(brief, for: name)
            result[name] = brief
        }
        return result
    }

    private func searchArtistBrief(name: String) async -> ArtistBrief? {
        do {
            var request = MusicCatalogSearchRequest(term: name, types: [MusicKit.Artist.self])
            request.limit = 5
            let response = try await request.response()

            // Prefer an exact name match: searching "Muse" also returns "Museum of Love", and
            // the top hit isn't always the artist the user actually logged.
            let artists = Array(response.artists)
            let match = artists.first { $0.name.compare(name, options: .caseInsensitive) == .orderedSame }
                ?? artists.first
            guard let match else { return nil }

            return ArtistBrief(
                id: match.id.rawValue,
                name: match.name,
                artworkUrl: match.artwork?.url(width: 300, height: 300)
            )
        } catch {
            logFailure("searchArtistBrief(name: \(name))", error)
            return nil
        }
    }

    // MARK: - Fetch: Single Track by ID

    func fetchTrack(id: Int64) async throws -> Track? {
        #if DEBUG
        if DemoMode.isOn { return DemoData.tracksById[id] }
        #endif
        let musicItemId = MusicItemID(String(id))
        var request = MusicCatalogResourceRequest<Song>(matching: \.id, equalTo: musicItemId)
        request.properties = [.artists, .albums]
        let response = try await request.response()
        guard let song = response.items.first else { return nil }
        return mapSongToTrack(song)
    }

    // MARK: - Batch Fetch: Tracks by IDs

    /// Fetches many tracks in a single request instead of one round-trip per id.
    /// Feeds and profiles were fetching sequentially, which made them slow to populate.
    func fetchTracks(ids: [Int64]) async -> [Int64: Track] {
        guard !ids.isEmpty else { return [:] }
        #if DEBUG
        if DemoMode.isOn { return DemoData.tracksById.filter { ids.contains($0.key) } }
        #endif
        // The public iTunes lookup goes first: one request, no token, usually well under a
        // second. MusicKit's first catalog request after launch waits on a developer token and
        // held every feed card back for seconds. It only fills what iTunes didn't return.
        launchTrace("music: iTunes lookup start (\(ids.count))")
        var result = await Self.withDeadline(seconds: 6) { await self.fetchTracksFromITunes(ids: ids) } ?? [:]
        launchTrace("music: iTunes lookup done \(result.count)/\(ids.count)")
        let missing = ids.filter { result[$0] == nil }
        if !missing.isEmpty {
            let catalog = await Self.withDeadline(seconds: 4) { await self.fetchTracksFromCatalog(ids: missing) } ?? [:]
            for (id, track) in catalog { result[id] = track }
        }
        return result
    }

    /// Catalog-only lookup, for upgrading tracks already on screen: the catalog adds the
    /// credited artists that let collaborations link to each artist's page.
    func fetchCatalogTracks(ids: [Int64]) async -> [Int64: Track] {
        guard !ids.isEmpty else { return [:] }
        #if DEBUG
        if DemoMode.isOn { return [:] }
        #endif
        return await Self.withDeadline(seconds: 10) { await self.fetchTracksFromCatalog(ids: ids) } ?? [:]
    }

    private func fetchTracksFromCatalog(ids: [Int64]) async -> [Int64: Track] {
        do {
            let itemIds = ids.map { MusicItemID(String($0)) }
            var request = MusicCatalogResourceRequest<Song>(matching: \.id, memberOf: itemIds)
            request.properties = [.artists, .albums]
            let response = try await request.response()

            var result: [Int64: Track] = [:]
            for song in response.items {
                if let numericId = Int64(song.id.rawValue) {
                    result[numericId] = mapSongToTrack(song)
                }
            }
            return result
        } catch {
            logFailure("fetchTracks(ids:)", error)
            return [:]
        }
    }

    /// The public lookup endpoint: no token, no authorization, one request for the batch.
    /// Thinner than a catalog response (no credited-artist list), which is fine for a card.
    private func fetchTracksFromITunes(ids: [Int64]) async -> [Int64: Track] {
        var components = URLComponents(string: "https://itunes.apple.com/lookup")
        components?.queryItems = [
            URLQueryItem(name: "id", value: ids.map(String.init).joined(separator: ",")),
            URLQueryItem(name: "entity", value: "song"),
            // Without a country the lookup reads the US store, and a song only sold in the
            // user's own storefront came back missing.
            URLQueryItem(name: "country", value: Locale.current.region?.identifier.lowercased() ?? "us"),
        ]
        guard let url = components?.url else { return [:] }
        do {
            let (data, _) = try await URLSession.shared.data(from: url)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            // The lookup mixes in collection rows; only rows that decode as a track are kept.
            struct Loose: Decodable { let results: [FailableTrack] }
            struct FailableTrack: Decodable {
                let track: Track?
                init(from decoder: Decoder) throws { track = try? Track(from: decoder) }
            }
            let rows = try decoder.decode(Loose.self, from: data).results.compactMap(\.track)
            return Dictionary(rows.map { (Int64($0.id), $0) }, uniquingKeysWith: { first, _ in first })
        } catch {
            debugLog("iTunes lookup failed: \(error)")
            return [:]
        }
    }

    /// Runs `operation` but stops waiting after `seconds`, returning nil. The operation is left
    /// to finish on its own — a task group would wait for it, which is the hang being avoided.
    static func withDeadline<T>(seconds: Double, _ operation: @escaping () async -> T) async -> T? {
        let once = DeadlineOnce()
        return await withCheckedContinuation { continuation in
            Task {
                let value = await operation()
                if once.claim() { continuation.resume(returning: value) }
            }
            Task {
                try? await Task.sleep(for: .seconds(seconds))
                if once.claim() { continuation.resume(returning: nil) }
            }
        }
    }

    /// Batch album lookup, keyed by collection id.
    func fetchAlbums(ids: [Int64]) async -> [Int64: Album] {
        guard !ids.isEmpty else { return [:] }
        #if DEBUG
        if DemoMode.isOn { return DemoData.albumsById.filter { ids.contains($0.key) } }
        #endif
        do {
            let itemIds = ids.map { MusicItemID(String($0)) }
            let request = MusicCatalogResourceRequest<MusicKit.Album>(matching: \.id, memberOf: itemIds)
            let response = try await request.response()

            var result: [Int64: Album] = [:]
            for album in response.items {
                if let numericId = Int64(album.id.rawValue) {
                    result[numericId] = mapMusicKitAlbumToAlbum(album)
                }
            }
            return result
        } catch {
            logFailure("fetchAlbums(ids:)", error)
            return [:]
        }
    }

    // MARK: - Fetch: Single Album by ID

    func fetchAlbum(collectionId: Int64) async throws -> Album? {
        #if DEBUG
        if DemoMode.isOn { return DemoData.albumsById[collectionId] }
        #endif
        let musicItemId = MusicItemID(String(collectionId))
        let request = MusicCatalogResourceRequest<MusicKit.Album>(matching: \.id, equalTo: musicItemId)
        let response = try await request.response()
        guard let album = response.items.first else { return nil }
        return mapMusicKitAlbumToAlbum(album)
    }

    // MARK: - Fetch: Single Artist by ID

    func fetchArtist(id: String) async throws -> Artist? {
        let musicItemId = MusicItemID(id)
        var request = MusicCatalogResourceRequest<MusicKit.Artist>(matching: \.id, equalTo: musicItemId)
        request.properties = [.topSongs, .albums, .genres, .similarArtists, .latestRelease]
        let response = try await request.response()
        guard let artist = response.items.first else { return nil }
        return mapMusicKitArtistToArtistDetailed(artist)
    }

    // MARK: - Fetch: Tracks for Album

    func fetchTracksForAlbum(albumId: Int64) async throws -> [Track] {
        let musicItemId = MusicItemID(String(albumId))
        var request = MusicCatalogResourceRequest<MusicKit.Album>(matching: \.id, equalTo: musicItemId)
        request.properties = [.tracks]
        let response = try await request.response()
        guard let album = response.items.first, let tracks = album.tracks else { return [] }
        return tracks.compactMap { mapMusicKitTrackToTrack($0, albumId: albumId) }
    }

    // MARK: - Mapping: MusicKit.Track (album track) -> Track

    private func mapMusicKitTrackToTrack(_ mkTrack: MusicKit.Track, albumId: Int64? = nil) -> Track {
        let artworkUrl100 = mkTrack.artwork?.url(width: 100, height: 100)?.absoluteString ?? ""
        let previewUrl = mkTrack.previewAssets?.first?.url?.absoluteString

        return Track(
            id: Int(mkTrack.id.rawValue) ?? 0,
            title: mkTrack.title,
            artist: mkTrack.artistName,
            artworkUrl100: artworkUrl100,
            previewUrl: previewUrl,
            collectionId: albumId,
            durationInMillis: mkTrack.duration.map { Int($0 * 1000) },
            appleMusicUrl: mkTrack.url?.absoluteString,
            // No composer here: `MusicKit.Track` is the union of Song and MusicVideo and
            // doesn't surface it. Album track lists therefore have no composer; the song's
            // own page, which maps from `Song`, does.
            isExplicit: mkTrack.contentRating.map { $0 == .explicit }
        )
    }

    // MARK: - Mapping: MusicKit Song -> Track

    private func mapSongToTrack(_ song: Song) -> Track {
        // Build artwork URL string (100x100 for base, artworkUrl600 computed property handles upscale)
        let artworkUrl100 = song.artwork?.url(width: 100, height: 100)?.absoluteString ?? ""

        // Preview URL from MusicKit
        let previewUrl = song.previewAssets?.first?.url?.absoluteString

        // Collection (album) ID: MusicKit stores album relationship
        let collectionId: Int64? = {
            if let albumIdStr = song.albums?.first?.id.rawValue, let numericId = Int64(albumIdStr) {
                return numericId
            }
            return nil
        }()

        // Individual credited artists (collaborations/features). Requires the `.artists`
        // relationship to be loaded; empty otherwise and the UI falls back to artistName.
        let artistRefs: [ArtistRef] = song.artists?.map {
            ArtistRef(artistId: $0.id.rawValue, name: $0.name)
        } ?? []
        let artistId: String? = song.artists?.first?.id.rawValue

        return Track(
            id: Int(song.id.rawValue) ?? 0,
            title: song.title,
            artist: song.artistName,
            artworkUrl100: artworkUrl100,
            previewUrl: previewUrl,
            collectionId: collectionId,
            genreNames: song.genreNames,
            durationInMillis: song.duration.map { Int($0 * 1000) },
            releaseDate: song.releaseDate,
            artistId: artistId,
            artists: artistRefs,
            appleMusicUrl: song.url?.absoluteString,
            composerName: song.composerName,
            isExplicit: song.contentRating.map { $0 == .explicit }
        )
    }

    // MARK: - Mapping: MusicKit Album -> Album

    private func mapMusicKitAlbumToAlbum(_ mkAlbum: MusicKit.Album) -> Album {
        let artworkUrl100 = mkAlbum.artwork?.url(width: 100, height: 100)?.absoluteString ?? ""
        let artistId: String? = mkAlbum.artists?.first?.id.rawValue

        return Album(
            id: Int64(mkAlbum.id.rawValue) ?? 0,
            title: mkAlbum.title,
            artist: mkAlbum.artistName,
            artworkUrl100: artworkUrl100,
            trackCount: mkAlbum.trackCount,
            releaseDate: mkAlbum.releaseDate,
            genreNames: mkAlbum.genreNames,
            editorialNotes: mkAlbum.editorialNotes?.standard ?? mkAlbum.editorialNotes?.short,
            artistId: artistId,
            isExplicit: mkAlbum.contentRating.map { $0 == .explicit },
            audioBadges: Self.audioBadges(for: mkAlbum.audioVariants),
            recordLabel: mkAlbum.recordLabelName
        )
    }

    /// Maps MusicKit's audio variants to the three badges worth putting on screen.
    ///
    /// The raw list also carries `.lossyStereo` (i.e. "normal"), which is not a badge — it's
    /// the absence of one. Spatial audio comes in two flavours and only Atmos is a name
    /// anybody recognises, so `.dolbyAudio` folds into it rather than getting its own chip.
    private static func audioBadges(for variants: [AudioVariant]?) -> [AudioBadge] {
        guard let variants else { return [] }
        var badges: [AudioBadge] = []
        if variants.contains(.dolbyAtmos) || variants.contains(.dolbyAudio) {
            badges.append(.dolbyAtmos)
        }
        if variants.contains(.lossless) { badges.append(.lossless) }
        if variants.contains(.highResolutionLossless) { badges.append(.hiRes) }
        return badges
    }

    // MARK: - Mapping: MusicKit Artist -> Artist (basic, from search)

    private func mapMusicKitArtistToArtist(_ mkArtist: MusicKit.Artist) -> Artist {
        let artworkUrl = mkArtist.artwork?.url(width: 600, height: 600)

        return Artist(
            id: mkArtist.id.rawValue,
            name: mkArtist.name,
            artworkUrl: artworkUrl,
            genres: mkArtist.genres?.map(\.name) ?? [],
            editorialNotes: mkArtist.editorialNotes?.standard ?? mkArtist.editorialNotes?.short
        )
    }

    /// A richer genre list than MusicKit's artist relationship gives on its own.
    ///
    /// `artist.genres` is usually a single broad bucket ("Pop"), because that's how Apple
    /// files the *artist*. The detail lives on their catalogue: the top songs and albums each
    /// carry their own genre names. Those get folded in, ranked by how often they appear, so
    /// an artist's page shows what they actually make rather than one generic label.
    private func combinedGenres(artistGenres: [String], songs: [Track], albums: [Album]) -> [String] {
        var ordered: [String] = []
        var seen = Set<String>()

        func add(_ name: String) {
            // "Music" is Apple's catch-all parent genre — true of every record ever released.
            guard name.caseInsensitiveCompare("Music") != .orderedSame else { return }
            if seen.insert(name.lowercased()).inserted { ordered.append(name) }
        }

        // The artist's own genres stay pinned to the front — they're the most authoritative.
        artistGenres.forEach(add)

        // Everything else is ranked by frequency: a genre on 8 of 10 top songs describes the
        // artist far better than one that shows up on a single b-side.
        let catalogGenres = songs.flatMap { $0.genreNames ?? [] } + albums.flatMap { $0.genreNames ?? [] }
        var counts: [String: Int] = [:]
        var firstSpelling: [String: String] = [:]
        for name in catalogGenres {
            let key = name.lowercased()
            counts[key, default: 0] += 1
            if firstSpelling[key] == nil { firstSpelling[key] = name }
        }

        counts
            .sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
            .compactMap { firstSpelling[$0.key] }
            .forEach(add)

        return Array(ordered.prefix(8))
    }

    // MARK: - Mapping: MusicKit Artist -> Artist (detailed, with songs and albums)

    private func mapMusicKitArtistToArtistDetailed(_ mkArtist: MusicKit.Artist) -> Artist {
        let artworkUrl = mkArtist.artwork?.url(width: 600, height: 600)

        let topSongs: [Track] = mkArtist.topSongs?.prefix(10).compactMap { mapSongToTrack($0) } ?? []

        // Newest first. MusicKit returns the albums relationship in its own editorial order,
        // which put decade-old records ahead of a release from last month — the opposite of
        // what someone opening an artist page is looking for. Sorted *before* the cap so the
        // twenty we keep are genuinely the twenty most recent.
        let albums: [Album] = Array(
            (mkArtist.albums?.compactMap { mapMusicKitAlbumToAlbum($0) } ?? [])
                .sorted(by: Album.newestFirst)
                .prefix(20)
        )

        // "Fans also like". Requires the `.similarArtists` property on the request; empty
        // otherwise, and the artist page simply hides the section.
        let similar: [ArtistBrief] = mkArtist.similarArtists?.prefix(20).map {
            ArtistBrief(
                id: $0.id.rawValue,
                name: $0.name,
                artworkUrl: $0.artwork?.url(width: 300, height: 300)
            )
        } ?? []

        return Artist(
            id: mkArtist.id.rawValue,
            name: mkArtist.name,
            artworkUrl: artworkUrl,
            genres: combinedGenres(
                artistGenres: mkArtist.genres?.map(\.name) ?? [],
                songs: topSongs,
                albums: albums
            ),
            topSongs: topSongs,
            albums: albums,
            editorialNotes: mkArtist.editorialNotes?.standard ?? mkArtist.editorialNotes?.short,
            similarArtists: similar,
            latestRelease: mkArtist.latestRelease.map { mapMusicKitAlbumToAlbum($0) }
        )
    }
}

// MARK: - Artist Brief Cache

/// Name → artist lookups, kept for the process lifetime. An actor because `MusicService` is a
/// plain shared class that gets hit from several concurrent screen loads.
private actor ArtistBriefCache {
    private var storage: [String: ArtistBrief] = [:]

    func value(for name: String) -> ArtistBrief? { storage[name] }
    func store(_ brief: ArtistBrief, for name: String) { storage[name] = brief }
}

/// First-caller-wins flag for `MusicService.withDeadline`.
private final class DeadlineOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}

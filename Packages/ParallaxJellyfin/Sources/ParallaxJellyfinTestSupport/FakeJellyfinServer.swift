import Foundation
import ParallaxCoreTestSupport
import Get
import JellyfinAPI
import Observation
import ParallaxJellyfin
import Synchronization
import Testing

/// An in-memory Jellyfin server. It answers through `StubURLProtocol`, so the real jellyfin-sdk
/// request building and response decoding run end to end, and it keeps state across requests:
/// users sign in, tokens are issued and can be revoked, and a favorite or a watched mark the app
/// writes shows up in the next fetch.
///
/// Any client built on `StubHTTPTransport.configuration` reaches it at `url`. It serves only the
/// routes the scenarios have needed so far; anything else records a test issue naming the method
/// and path, which is the next route to add.
///
/// Items are named, and every seeding and progress call addresses them by that name. An episode is
/// named after its series and position, "Severance S1E2", so names stay unique.
public final class FakeJellyfinServer: Observable, Sendable {
    public let name: String
    /// The server's Jellyfin id, which `SessionManager` adopts as the persisted `ServerID`.
    public let id: String

    /// What a library declares itself to hold. `untyped` declares nothing, as a mixed-content
    /// library does; the rest are the kinds Jellyfin serves that hold no films or shows.
    public enum LibraryKind: Sendable { case movies, shows, untyped, music, musicVideos, books, photos, liveTV, playlists }

    /// How the server hands a title to the player: the file as it is, or an HLS transcode.
    public enum Delivery: Sendable { case directPlay, transcode }

    /// One audio track of a title, in the order the file carries them. `title` is the label
    /// the server composes (its `DisplayTitle`); `streamTitle` is the name the file gives the
    /// track, which most files leave out.
    public struct AudioTrack: Sendable {
        public let language: String?
        public let title: String?
        public let codec: String
        public let streamTitle: String?
        public let channels: Int
        public let profile: String?

        public init(
            language: String?, title: String?, codec: String = "aac",
            streamTitle: String? = nil, channels: Int = 2, profile: String? = nil
        ) {
            self.language = language
            self.title = title
            self.codec = codec
            self.streamTitle = streamTitle
            self.channels = channels
            self.profile = profile
        }
    }

    /// A subtitle track. Text is an external SRT the server serves verbatim; an image track
    /// (PGS) can only reach the player burned into a transcode.
    public struct SubtitleTrack: Sendable {
        public enum Content: Sendable {
            case srt(String)
            /// An authored ASS script, served as written. This server converts it to nothing else.
            case ass(String)
            /// An SRT the server serves as bytes that aren't UTF-8 text: it answers, and nothing
            /// can draw what it sent.
            case garbledSRT
            case image
        }

        public let language: String
        public let title: String
        public let content: Content
        /// A stream inside the video file, which a player that opens the file also finds. The
        /// server still serves a text one on request.
        public let isEmbedded: Bool
        /// The stream the server itself names as the one to show.
        public let isServerDefault: Bool
        /// The name the file gives the track, which most files leave out. `title` is the label
        /// the server composes.
        public let streamTitle: String?

        public init(
            language: String, title: String, _ content: Content, isEmbedded: Bool = false, isServerDefault: Bool = false,
            streamTitle: String? = nil
        ) {
            self.streamTitle = streamTitle
            self.language = language
            self.title = title
            self.content = content
            self.isEmbedded = isEmbedded
            self.isServerDefault = isServerDefault
        }
    }

    /// One subtitle file the player asked for.
    public struct SubtitleRequest: Equatable, Sendable {
        public let item: String
        public let streamIndex: Int
        public let format: String
        /// How many PlaybackInfo negotiations the server had seen when this arrived.
        public let afterPlaybackRequests: Int

        public init(item: String, streamIndex: Int, format: String, afterPlaybackRequests: Int) {
            self.item = item
            self.streamIndex = streamIndex
            self.format = format
            self.afterPlaybackRequests = afterPlaybackRequests
        }
    }

    /// One PlaybackInfo negotiation the player asked for.
    public struct PlaybackRequest: Equatable, Sendable {
        public let item: String
        public let startSeconds: Int?
        public let audioStreamIndex: Int?
        public let subtitleStreamIndex: Int?
        /// Whether the device profile accepted bare Dolby Vision HEVC, which only a device that
        /// decodes it in hardware declares.
        public let acceptsDolbyVision: Bool
        /// The media source a reload names, so the server reopens the one it already chose.
        public let mediaSourceID: String?
        /// Whether the server may pass the video through untouched. It can't when it has to
        /// paint a subtitle into the picture.
        public let allowsVideoStreamCopy: Bool

        public init(
            item: String, startSeconds: Int?, audioStreamIndex: Int? = nil, subtitleStreamIndex: Int? = nil,
            acceptsDolbyVision: Bool = false, mediaSourceID: String? = nil, allowsVideoStreamCopy: Bool = true
        ) {
            self.item = item
            self.startSeconds = startSeconds
            self.audioStreamIndex = audioStreamIndex
            self.subtitleStreamIndex = subtitleStreamIndex
            self.acceptsDolbyVision = acceptsDolbyVision
            self.mediaSourceID = mediaSourceID
            self.allowsVideoStreamCopy = allowsVideoStreamCopy
        }
    }

    /// One playback report the player sent, at the position it reported.
    public struct PlaybackReport: Equatable, Sendable {
        public enum Kind: Sendable { case started, progress, stopped }
        public let kind: Kind
        public let item: String
        public let seconds: Int

        public init(_ kind: Kind, _ item: String, at seconds: Int) {
            self.kind = kind
            self.item = item
            self.seconds = seconds
        }
    }

    struct User {
        let id: String
        let name: String
        let password: String
    }

    struct PendingQuickConnect {
        let code: String
        var approvedUserID: String?
    }

    struct Library {
        let name: String
        let kind: LibraryKind
        var id: String { "library-\(name)" }
    }

    struct CatalogItem {
        let id: String
        let kind: BaseItemKind
        let name: String
        var libraryID: String?
        var seriesID: String?
        var seriesName: String?
        var seasonID: String?
        var seasonNumber: Int?
        var episodeNumber: Int?
        var genres: [String] = []
        var year: Int?
        var minutes: Int?
        var positionTicks = 0
        var played = false
        var isFavorite = false
        var lastPlayed: Date?
        var delivery = Delivery.directPlay
        var audio = [AudioTrack(language: "eng", title: "English")]
        var subtitles: [SubtitleTrack] = []
        var picture = (width: 1920, height: 1080, aspectRatio: "16:9", isAnamorphic: false)
        var declinesBurnIn = false
        var intro: (start: Int, end: Int)?
        var playbackInfoAnswer: String?
        var extras = CatalogExtras()
        var overview: String?
        var markers: [(type: MediaSegmentType, start: Int, end: Int)] = []
    }

    struct State {
        var version = "12.2.0"
        var sendsName = true
        var users: [User] = []
        var libraries: [Library] = []
        var catalog: [CatalogItem] = []
        var tokens: [String: String] = [:]
        var quickConnects: [String: PendingQuickConnect] = [:]
        var issuedQuickConnects = 0
        var quickConnectOff = false
        var unreachable: URLError.Code?
        var configurations: [String: UserConfiguration] = [:]
        var playSessions = 0
        var playbackRequests: [PlaybackRequest] = []
        var searchTerms: [String] = []
        var subtitleRequests: [SubtitleRequest] = []
        var failingPlaybackInfos = 0
        var playbackReports: [PlaybackReport] = []
        var configurationReads = 0
        var configurationWrites = 0
        var failsConfigurationReads = false
        var playbackDeviceProfiles: [DeviceProfile] = []
        var fidelity = Fidelity()
    }

    private let transport = StubHTTPTransport()
    let state = Mutex(State())
    /// Tells `Observations` a request was answered, so a wait on the server's ledgers re-reads them.
    private let registrar = ObservationRegistrar()

    public init(name: String = "Jellyfin") {
        self.name = name
        self.id = "server-\(UUID().uuidString.lowercased())"
        transport.respond { [weak self] exchange in
            guard let self else { return StubHTTPTransport.Reply(status: 503) }
            let reply = answer(exchange)
            // On the main actor, where the waits observe: `Observations` installs its tracking
            // after its read returns, so a change announced from this loading thread in that gap
            // would be lost.
            Task { @MainActor in
                registrar.withMutation(of: self, keyPath: \.playbackReports) {}
                registrar.withMutation(of: self, keyPath: \.playbackRequests) {}
                registrar.withMutation(of: self, keyPath: \.subtitleRequests) {}
                registrar.withMutation(of: self, keyPath: \.pings) {}
                registrar.withMutation(of: self, keyPath: \.encodingKills) {}
                registrar.withMutation(of: self, keyPath: \.trickplayRequests) {}
            }
            return reply
        }
    }

    public var url: URL { transport.baseURL }

    // MARK: - Seeding

    @discardableResult
    public func user(_ name: String, password: String = "") -> Self {
        state.withLock { $0.users.append(User(id: "user-\(name)", name: name, password: password)) }
        return self
    }

    /// `username` prefers subtitles in `language`, always shown, as an earlier remembered pick leaves it.
    @discardableResult
    public func subtitleLanguage(_ language: String, for username: String) -> Self {
        state.withLock { state in
            let id = state.users.first { $0.name == username }!.id
            var configuration = state.configurations[id] ?? UserConfiguration()
            configuration.subtitleLanguagePreference = language
            configuration.subtitleMode = .always
            state.configurations[id] = configuration
        }
        return self
    }

    /// `username`'s subtitle settings: the language, how subtitles show by default, and whether
    /// the server remembers the subtitle a player picks.
    @discardableResult
    public func subtitleSettings(
        language: String?, mode: SubtitlePlaybackMode?, remembersPicks: Bool = true, for username: String
    ) -> Self {
        state.withLock { state in
            let id = state.users.first { $0.name == username }!.id
            var configuration = state.configurations[id] ?? UserConfiguration()
            configuration.subtitleLanguagePreference = language
            configuration.subtitleMode = mode
            configuration.isRememberSubtitleSelections = remembersPicks
            state.configurations[id] = configuration
        }
        return self
    }

    /// How `username`'s subtitles show by default, as the server stores it.
    public func subtitleMode(of username: String) -> SubtitlePlaybackMode? {
        state.withLock { state in
            state.users.first { $0.name == username }.flatMap { state.configurations[$0.id]?.subtitleMode }
        }
    }

    /// How many times a client read the signed-in user's configuration.
    public var configurationReads: Int { state.withLock { $0.configurationReads } }

    /// How many times a client wrote the signed-in user's configuration back.
    public var configurationWrites: Int { state.withLock { $0.configurationWrites } }

    /// Every read of the signed-in user's configuration from now on answers a server error.
    public func failConfigurationReads() {
        state.withLock { $0.failsConfigurationReads = true }
    }

    /// The device profile each PlaybackInfo negotiation carried, in order.
    public var playbackDeviceProfiles: [DeviceProfile] { state.withLock { $0.playbackDeviceProfiles } }

    /// `title`'s PlaybackInfo negotiations answer `json`, a body as a Jellyfin server writes it,
    /// for stream shapes this server does not model. The negotiation is still recorded.
    @discardableResult
    public func playbackInfo(of title: String, answers json: String) -> Self {
        mutate(title) { $0.playbackInfoAnswer = json }
        return self
    }

    /// `username`'s subtitle language preference as the server stores it.
    public func subtitleLanguage(of username: String) -> String? {
        state.withLock { state in
            state.users.first { $0.name == username }.flatMap { state.configurations[$0.id]?.subtitleLanguagePreference }
        }
    }

    /// `username`'s audio language preference as the server stores it.
    public func audioLanguage(of username: String) -> String? {
        state.withLock { state in
            state.users.first { $0.name == username }.flatMap { state.configurations[$0.id]?.audioLanguagePreference }
        }
    }

    /// The Jellyfin version the server reports, 12.2.0 unless set. Settable mid-test, as a server
    /// that was upgraded or rolled back is.
    @discardableResult
    public func version(_ version: String) -> Self {
        state.withLock { $0.version = version }
        return self
    }

    /// The server's public info leaves its name out, as a server whose admin never set one may.
    @discardableResult
    public func sendingNoName() -> Self {
        state.withLock { $0.sendsName = false }
        return self
    }

    @discardableResult
    public func library(_ name: String, of kind: LibraryKind = .movies) -> Self {
        state.withLock { $0.libraries.append(Library(name: name, kind: kind)) }
        return self
    }

    @discardableResult
    public func movie(
        _ title: String,
        in library: String,
        year: Int? = nil,
        genres: [String] = [],
        minutes: Int = 120
    ) -> Self {
        state.withLock { state in
            state.catalog.append(CatalogItem(
                id: Self.itemID(title),
                kind: .movie,
                name: title,
                libraryID: Library(name: library, kind: .movies).id,
                genres: genres,
                year: year,
                minutes: minutes
            ))
        }
        return self
    }

    @discardableResult
    public func album(_ title: String, in library: String, genres: [String]) -> Self {
        state.withLock { state in
            state.catalog.append(CatalogItem(
                id: Self.itemID(title), kind: .musicAlbum, name: title,
                libraryID: Library(name: library, kind: .music).id, genres: genres
            ))
        }
        return self
    }

    /// A series with `episodes[n]` episodes in season n + 1, each `minutes` long.
    @discardableResult
    public func series(_ title: String, in library: String, genres: [String] = [], episodes: [Int], minutes: Int = 50) -> Self {
        state.withLock { state in
            let seriesID = Self.itemID(title)
            state.catalog.append(CatalogItem(
                id: seriesID, kind: .series, name: title, libraryID: Library(name: library, kind: .shows).id, genres: genres
            ))
            for (offset, count) in episodes.enumerated() {
                let season = offset + 1
                let seasonID = "\(seriesID)-season-\(season)"
                state.catalog.append(CatalogItem(
                    id: seasonID, kind: .season, name: "Season \(season)",
                    seriesID: seriesID, seriesName: title, seasonNumber: season
                ))
                for episode in 1 ... max(count, 1) where count > 0 {
                    let name = "\(title) S\(season)E\(episode)"
                    state.catalog.append(CatalogItem(
                        id: Self.itemID(name), kind: .episode, name: name,
                        seriesID: seriesID, seriesName: title, seasonID: seasonID,
                        seasonNumber: season, episodeNumber: episode, minutes: minutes
                    ))
                }
            }
        }
        return self
    }

    /// Someone watched `title` up to `minutes` in, just now — as a player reporting progress does.
    @discardableResult
    public func watch(_ title: String, minutes: Int) -> Self {
        mutate(title) { item in
            item.positionTicks = minutes * 60 * 10_000_000
            item.played = false
            item.lastPlayed = Self.nextPlayDate()
        }
        return self
    }

    /// Someone finished `title`, just now. A server can keep the position the last session
    /// stopped at, `leavingPositionAt` minutes in.
    @discardableResult
    public func finish(_ title: String, leavingPositionAt minutes: Int = 0) -> Self {
        mutate(title) { item in
            item.positionTicks = minutes * 60 * 10_000_000
            item.played = true
            item.lastPlayed = Self.nextPlayDate()
        }
        return self
    }

    /// How `title` plays: its delivery, its audio tracks (English alone unless named) and its
    /// subtitles. Stream indices follow the file: the video is 0, then each audio track, then
    /// each subtitle.
    @discardableResult
    public func streams(
        _ title: String,
        by delivery: Delivery = .directPlay,
        audio: [AudioTrack]? = nil,
        subtitles: [SubtitleTrack] = []
    ) -> Self {
        mutate(title) { item in
            item.delivery = delivery
            if let audio { item.audio = audio }
            item.subtitles = subtitles
        }
        return self
    }

    /// The size `title`'s video is stored at, and the shape the server says it is shown at.
    @discardableResult
    public func picture(
        of title: String, width: Int, height: Int, aspectRatio: String, isAnamorphic: Bool
    ) -> Self {
        mutate(title) { item in item.picture = (width, height, aspectRatio, isAnamorphic) }
        return self
    }

    /// `title` opens with an intro from `start` to `end` seconds in.
    @discardableResult
    public func intro(of title: String, from start: Int, to end: Int) -> Self {
        mutate(title) { item in item.intro = (start, end) }
        return self
    }

    /// `title` closes on credits from `start` to `end` seconds in.
    @discardableResult
    public func outro(of title: String, from start: Int, to end: Int) -> Self {
        mutate(title) { item in item.markers.append((.outro, start, end)) }
        return self
    }

    /// `title` opens on a recap of what came before, from `start` to `end` seconds in.
    @discardableResult
    public func recap(of title: String, from start: Int, to end: Int) -> Self {
        mutate(title) { item in item.markers.append((.recap, start, end)) }
        return self
    }

    /// The play session of every keepalive ping, in order.
    public var pings: [String] {
        registrar.access(self, keyPath: \.pings)
        return sessionIDs(of: Paths.pingPlaybackSession(playSessionID: ""))
    }

    /// The play session of every transcode kill, in order.
    public var encodingKills: [String] {
        registrar.access(self, keyPath: \.encodingKills)
        return sessionIDs(of: Paths.stopEncodingProcess(deviceID: "", playSessionID: ""))
    }

    private func sessionIDs<Response>(of request: Request<Response>) -> [String] {
        requests(to: Self.path(of: request)).map { $0.values("playSessionId").first ?? "" }
    }

    @discardableResult
    public func favorite(_ title: String) -> Self {
        mutate(title) { item in item.isFavorite = true }
        return self
    }

    /// `title`'s overview, as its metadata provider wrote it.
    @discardableResult
    public func overview(_ text: String, of title: String) -> Self {
        mutate(title) { item in item.overview = text }
        return self
    }

    /// Deletes `title` from the server, as removing its file from the library does.
    public func remove(_ title: String) {
        state.withLock { state in state.catalog.removeAll { $0.name == title } }
    }

    /// The Jellyfin id the server gave `title`.
    public func itemID(of title: String) -> String {
        Self.itemID(title)
    }

    /// Every PlaybackInfo negotiation so far, in order.
    public var playbackRequests: [PlaybackRequest] {
        registrar.access(self, keyPath: \.playbackRequests)
        return state.withLock { $0.playbackRequests }
    }

    /// Every search term asked for so far, in order, one per query the client sent.
    public var searchTerms: [String] {
        state.withLock { $0.searchTerms }
    }

    /// Every subtitle file asked for so far, in order.
    public var subtitleRequests: [SubtitleRequest] {
        registrar.access(self, keyPath: \.subtitleRequests)
        return state.withLock { $0.subtitleRequests }
    }

    /// Every trickplay sprite-sheet tile requested so far, in order.
    public var trickplayRequests: [ReceivedRequest] {
        registrar.access(self, keyPath: \.trickplayRequests)
        return requests.filter { $0.path.contains("/Trickplay/") }
    }

    /// The server takes a burn-in request for `title` and answers with a stream that has no
    /// subtitle painted in, as Jellyfin does when it can't encode one.
    @discardableResult
    public func declineBurnIn(of title: String) -> Self {
        mutate(title) { $0.declinesBurnIn = true }
        return self
    }

    /// The next PlaybackInfo negotiation answers a server error.
    public func failNextPlaybackInfo() {
        state.withLock { $0.failingPlaybackInfos += 1 }
    }

    /// Every playing, progress and stopped report so far, in order.
    public var playbackReports: [PlaybackReport] {
        registrar.access(self, keyPath: \.playbackReports)
        return state.withLock { $0.playbackReports }
    }

    /// Whether `title` is a favorite on the server right now.
    public func isFavorite(_ title: String) -> Bool {
        state.withLock { state in state.catalog.first { $0.name == title }?.isFavorite ?? false }
    }

    /// The server is unreachable until `comeBackOnline()`: every request throws the transport
    /// `URLError(failure)`, as `URLSession` does against a host that is down (`.cannotConnectToHost`),
    /// a name that doesn't resolve (`.cannotFindHost`), a host that never answers (`.timedOut`), or a
    /// device with no network (`.notConnectedToInternet`). It never answers an HTTP status.
    public func goOffline(failingWith failure: URLError.Code = .cannotConnectToHost) {
        state.withLock { $0.unreachable = failure }
    }

    public func comeBackOnline() {
        state.withLock { $0.unreachable = nil }
    }

    /// Which requests `holdResponses(to:)` leaves unanswered.
    public enum HeldRequests: Sendable {
        case all
        /// All but the playback reports, so a player still closes.
        case allButPlaybackReports
        /// Only the library list (`/UserViews`).
        case libraryList
        /// Only the PlaybackStopped reports.
        case playbackStops
        /// Only the transcode kills (`/Videos/ActiveEncodings`).
        case encodingKills
        /// Only the subtitle streams, as a server still extracting them answers.
        case subtitles
        /// Only the PlaybackInfo negotiations, as a server slow to open a stream answers.
        case playbackInfo
        /// Only a season's episode list, as a series page asks for it (`/Items?parentId=<season>`).
        case episodes
        /// Only the PlaybackInfo negotiations for one title, so another title still opens.
        case playbackInfoOf(String)
        /// Only the item images.
        case images
        /// Only trickplay sprite-sheet tiles (`/Trickplay/`).
        case trickplay
        /// Only the favorite writes, marking or unmarking.
        case favorites
        /// Only the search queries (`/Items?searchTerm=`).
        case search
        /// Only the pages of a library or of the favorites (`/Items?startIndex=`).
        case libraryPages
        /// Only the HLS master and variant playlists (`.m3u8`).
        case hlsPlaylists
        /// Only the HLS media segments (`/hls1/`).
        case hlsSegments
        /// Only the item detail lookup (`/Items?ids=`).
        case itemDetail
        /// Both the item detail lookup (`/Items?ids=`) and PlaybackInfo negotiations.
        case itemDetailOrPlaybackInfo
    }

    /// Leaves the chosen requests from now on unanswered until `releaseResponses()`, which answers
    /// them from the state at that moment.
    public func holdResponses(to held: HeldRequests = .all) {
        switch held {
        case .all:
            transport.holdReplies()
        case .allButPlaybackReports:
            let reports = Self.path(of: Paths.reportPlaybackStart())
            transport.holdReplies { !$0.hasPrefix(reports) }
        case .libraryList:
            transport.holdReplies { $0 == Self.path(of: Paths.getUserViews()) }
        case .playbackStops:
            transport.holdReplies { $0 == Self.path(of: Paths.reportPlaybackStopped()) }
        case .encodingKills:
            transport.holdReplies { $0 == Self.path(of: Paths.stopEncodingProcess(deviceID: "", playSessionID: "")) }
        case .subtitles:
            transport.holdReplies { $0.contains("/Subtitles/") }
        case .playbackInfo:
            transport.holdReplies { $0.hasSuffix("/PlaybackInfo") }
        case .episodes:
            let items = Self.path(of: Paths.getItems())
            transport.holdReplies(toURLs: { url in
                let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                return url.path == items
                    && query.contains { $0.name == "parentId" }
                    && query.contains { $0.name == "includeItemTypes" && $0.value == "Episode" }
            })
        case .playbackInfoOf(let title):
            let path = Self.path(of: Paths.getPostedPlaybackInfo(itemID: Self.itemID(title)))
            transport.holdReplies { $0 == path }
        case .images:
            transport.holdReplies { $0.contains("/Images/") }
        case .trickplay:
            transport.holdReplies { $0.contains("/Trickplay/") }
        case .favorites:
            let favorites = Self.path(of: Paths.markFavoriteItem(itemID: Self.pathID)).replacing(Self.pathID, with: "")
            transport.holdReplies { $0.hasPrefix(favorites) }
        case .search:
            let items = Self.path(of: Paths.getItems())
            transport.holdReplies(toURLs: { url in
                url.path == items
                    && (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).contains { $0.name == "searchTerm" }
            })
        case .libraryPages:
            let items = Self.path(of: Paths.getItems())
            transport.holdReplies(toURLs: { url in
                url.path == items
                    && (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).contains { $0.name == "startIndex" }
            })
        case .hlsPlaylists:
            transport.holdReplies { $0.hasSuffix(".m3u8") }
        case .hlsSegments:
            transport.holdReplies { $0.contains("/hls1/") }
        case .itemDetail:
            let items = Self.path(of: Paths.getItems())
            transport.holdReplies(toURLs: { url in
                url.path == items
                    && (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).contains { $0.name == "ids" }
            })
        case .itemDetailOrPlaybackInfo:
            let items = Self.path(of: Paths.getItems())
            transport.holdReplies(toURLs: { url in
                if url.path.hasSuffix("/PlaybackInfo") { return true }
                guard url.path == items else { return false }
                let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                return query.contains { $0.name == "ids" }
            })
        }
    }

    public func releaseResponses() {
        transport.releaseReplies()
    }

    /// Answers the held requests and keeps holding the ones that follow, so a request the
    /// client sends in reaction to an answer is held too.
    public func answerHeldResponses() {
        transport.answerHeldReplies()
    }

    /// Ends the held requests as timed out, and keeps holding the ones that follow.
    public func timeOutHeldResponses() {
        transport.timeOutHeldReplies()
    }

    /// How many requests `holdResponses(to:)` has left unanswered so far.
    public var heldResponseCount: Int { transport.heldReplyCount }

    /// How many parked requests were cancelled by the client before a response was released.
    public var cancelledHeldResponseCount: Int { transport.cancelledReplyCount }

    /// The session a sign-in as `username` would produce, with its token already issued. Seeds a
    /// device that signed in on an earlier launch.
    public func session(signedInAs username: String) -> Session {
        let (user, token) = state.withLock { state in
            let user = state.users.first { $0.name == username }!
            return (user, issueToken(for: user, in: &state))
        }
        return Session(
            id: ServerID(rawValue: id),
            data: JellyfinServerData(
                serverURL: url,
                serverName: name,
                user: UserSnapshot(id: user.id, name: user.name, serverLastUpdatedAt: nil)
            ),
            accessToken: token
        )
    }

    /// The server's side of Quick Connect: someone already signed in enters `code` under their user
    /// menu. The device that asked for the code gets its token on the next poll.
    /// The server's admin turns Quick Connect off: asking for a code, or for the state of one,
    /// is refused as Jellyfin 12.4 refuses it.
    public func turnOffQuickConnect() {
        state.withLock { $0.quickConnectOff = true }
    }

    private static let quickConnectDisabled = StubHTTPTransport.Reply.json("\"Quick connect is disabled\"", status: 401)

    public func approveQuickConnect(code: String, as username: String) {
        state.withLock { state in
            guard let user = state.users.first(where: { $0.name == username }),
                  let secret = state.quickConnects.first(where: { $0.value.code == code })?.key
            else {
                Issue.record("FakeJellyfinServer has no pending Quick Connect code \(code) for \(username)")
                return
            }
            state.quickConnects[secret]?.approvedUserID = user.id
        }
    }

    /// Forgets every issued token, the way an admin clearing devices does: the next authenticated
    /// request answers 401.
    public func revokeAllTokens() {
        state.withLock { $0.tokens.removeAll() }
    }

    // MARK: - Routing

    typealias Handler = @Sendable (FakeJellyfinServer, StubHTTPTransport.Exchange, _ pathID: String) -> StubHTTPTransport.Reply

    /// `Self.pathID` stands in for the one path parameter a route can carry.
    private static let routes: [(route: String, needsUser: Bool, handler: Handler)] = [
        (route(Paths.getPublicSystemInfo), false, { server, _, _ in server.publicSystemInfo() }),
        (route(Paths.authenticateUserByName(AuthenticateUserByName())), false, { server, exchange, _ in server.authenticate(exchange) }),
        (route(Paths.initiateQuickConnect), false, { server, _, _ in server.initiateQuickConnect() }),
        (route(Paths.getQuickConnectState(secret: "")), false, { server, exchange, _ in server.quickConnectState(exchange) }),
        (route(Paths.authenticateWithQuickConnect(QuickConnectDto(secret: ""))), false, { server, exchange, _ in server.authenticateWithQuickConnect(exchange) }),
        (route(Paths.revokeKey(key: pathID)), false, { server, _, token in server.revoke(token) }),
        (route(Paths.getUserViews()), true, { server, _, _ in server.userViews() }),
        (route(Paths.getItems()), true, { server, exchange, _ in server.items(exchange) }),
        (route(Paths.getResumeItems()), true, { server, _, _ in server.resumeItems() }),
        (route(Paths.getNextUp()), true, { server, exchange, _ in server.nextUp(exchange) }),
        (route(Paths.getLatestMedia()), true, { _, _, _ in .encoded([BaseItemDto]()) }),
        (route(Paths.getSeasons(seriesID: pathID)), true, { server, exchange, seriesID in server.seasons(of: seriesID, exchange) }),
        (route(Paths.getGenres()), true, { server, exchange, _ in server.genres(exchange) }),
        (route(Paths.markFavoriteItem(itemID: pathID)), true, { server, _, itemID in server.setUserData(itemID) { $0.isFavorite = true } }),
        (route(Paths.unmarkFavoriteItem(itemID: pathID)), true, { server, _, itemID in server.setUserData(itemID) { $0.isFavorite = false } }),
        (route(Paths.markPlayedItem(itemID: pathID)), true, { server, _, itemID in server.setPlayed(itemID, true) }),
        (route(Paths.markUnplayedItem(itemID: pathID)), true, { server, _, itemID in server.setPlayed(itemID, false) }),
        (route(Paths.getCurrentUser), true, { server, exchange, _ in server.currentUser(exchange) }),
        (route(Paths.updateUserConfiguration(UserConfiguration())), true, { server, exchange, _ in server.updateConfiguration(exchange) }),
        (route(Paths.getPostedPlaybackInfo(itemID: pathID)), true, { server, exchange, itemID in server.playbackInfo(itemID, exchange) }),
        (route(Paths.reportPlaybackStart()), true, { server, exchange, _ in server.report(.started, exchange) }),
        (route(Paths.reportPlaybackProgress()), true, { server, exchange, _ in server.report(.progress, exchange) }),
        (route(Paths.reportPlaybackStopped()), true, { server, exchange, _ in server.reportStopped(exchange) }),
        (route(Paths.pingPlaybackSession(playSessionID: "")), true, { _, _, _ in .noContent }),
        (route(Paths.stopEncodingProcess(deviceID: "", playSessionID: "")), true, { _, _, _ in .noContent }),
        (route(Paths.getSessions()), true, { _, _, _ in .encoded([SessionInfoDto]()) }),
        (route(Paths.getItemSegments(itemID: pathID)), true, { server, exchange, itemID in server.segments(of: itemID, exchange) }),
        (route(Paths.getEpisodes(seriesID: pathID)), true, { server, exchange, seriesID in server.episodes(of: seriesID, exchange) }),
        (route(Paths.getSubtitle(routeItemID: pathID, routeMediaSourceID: pathID, routeIndex: indexPlaceholder, routeFormat: pathID))
            .replacing(String(indexPlaceholder), with: pathID), true, { server, exchange, _ in server.subtitle(exchange) }),
    ]

    private func answer(_ exchange: StubHTTPTransport.Exchange) -> StubHTTPTransport.Reply {
        if let failure = state.withLock({ $0.unreachable }) { return .failure(failure) }
        record(exchange)
        if let failure = failure(for: exchange) { return failure }
        let requested = "\(exchange.method) \(exchange.path)"
        for entry in Self.extendedRoutes + Self.routes {
            guard let pathID = Self.match(requested, entry.route) else { continue }
            if entry.needsUser, authenticatedUser(exchange) == nil { return StubHTTPTransport.Reply(status: 401) }
            return entry.handler(self, exchange, pathID)
        }
        Issue.record("FakeJellyfinServer has no route for \(requested)")
        return StubHTTPTransport.Reply(status: 501)
    }

    static let pathID = "PATHID"
    /// Stands in for an integer path parameter, which `Paths` can't take as `pathID`.
    private static let indexPlaceholder = Int.min

    static func route<Response>(_ request: Request<Response>) -> String {
        "\(request.method.rawValue) \(path(of: request))"
    }

    static func path<Response>(of request: Request<Response>) -> String {
        request.url?.path ?? ""
    }

    /// The last path parameter when `requested` fits `route` ("" when the route has none), else
    /// nil. A parameter can share its segment with fixed text (`Stream.PATHID`).
    private static func match(_ requested: String, _ route: String) -> String? {
        let lhs = requested.split(separator: "/", omittingEmptySubsequences: false)
        let rhs = route.split(separator: "/", omittingEmptySubsequences: false)
        guard lhs.count == rhs.count else { return nil }
        var captured = ""
        for (part, pattern) in zip(lhs, rhs) {
            if let range = pattern.range(of: Self.pathID) {
                let prefix = pattern[..<range.lowerBound], suffix = pattern[range.upperBound...]
                guard part.hasPrefix(prefix), part.hasSuffix(suffix), part.count > prefix.count + suffix.count
                else { return nil }
                captured = String(part.dropFirst(prefix.count).dropLast(suffix.count))
            } else if part != pattern {
                return nil
            }
        }
        return captured
    }

    // MARK: - System and sign-in

    private func publicSystemInfo() -> StubHTTPTransport.Reply {
        let (sendsName, version) = state.withLock { ($0.sendsName, $0.version) }
        return .encoded(PublicSystemInfo(id: id, serverName: sendsName ? name : nil, version: version))
    }

    private func authenticate(_ exchange: StubHTTPTransport.Exchange) -> StubHTTPTransport.Reply {
        guard let body = try? exchange.decodedBody(AuthenticateUserByName.self) else {
            return StubHTTPTransport.Reply(status: 400)
        }
        let signedIn = state.withLock { state -> (User, String)? in
            guard let user = state.users.first(where: { $0.name == body.username && $0.password == (body.pw ?? "") })
            else { return nil }
            return (user, issueToken(for: user, in: &state))
        }
        guard case let (user, token)? = signedIn else { return StubHTTPTransport.Reply(status: 401) }
        return .encoded(AuthenticationResult(
            accessToken: token,
            serverID: id,
            user: UserDto(id: user.id, name: user.name)
        ))
    }

    private func initiateQuickConnect() -> StubHTTPTransport.Reply {
        if state.withLock({ $0.quickConnectOff }) { return Self.quickConnectDisabled }
        let (code, secret) = state.withLock { state in
            state.issuedQuickConnects += 1
            let code = String(format: "%06d", 100_000 + state.issuedQuickConnects)
            let secret = "secret-\(UUID().uuidString.lowercased())"
            state.quickConnects[secret] = PendingQuickConnect(code: code)
            return (code, secret)
        }
        return .encoded(QuickConnectResult(code: code, isAuthenticated: false, secret: secret))
    }

    private func quickConnectState(_ exchange: StubHTTPTransport.Exchange) -> StubHTTPTransport.Reply {
        if state.withLock({ $0.quickConnectOff }) { return Self.quickConnectDisabled }
        guard let secret = exchange.query("secret"),
              let pending = state.withLock({ $0.quickConnects[secret] })
        else { return .json("\"Unknown secret\"", status: 404) }
        return .encoded(QuickConnectResult(
            code: pending.code, isAuthenticated: pending.approvedUserID != nil, secret: secret
        ))
    }

    private func authenticateWithQuickConnect(_ exchange: StubHTTPTransport.Exchange) -> StubHTTPTransport.Reply {
        guard let body = try? exchange.decodedBody(QuickConnectDto.self) else {
            return StubHTTPTransport.Reply(status: 400)
        }
        let signedIn = state.withLock { state -> (User, String)? in
            guard let userID = state.quickConnects[body.secret]?.approvedUserID,
                  let user = state.users.first(where: { $0.id == userID })
            else { return nil }
            return (user, issueToken(for: user, in: &state))
        }
        guard case let (user, token)? = signedIn else { return StubHTTPTransport.Reply(status: 401) }
        return .encoded(AuthenticationResult(
            accessToken: token,
            serverID: id,
            user: UserDto(id: user.id, name: user.name)
        ))
    }

    private func revoke(_ token: String) -> StubHTTPTransport.Reply {
        state.withLock { _ = $0.tokens.removeValue(forKey: token) }
        return .noContent
    }

    // MARK: - Library

    private func userViews() -> StubHTTPTransport.Reply {
        let libraries = state.withLock { $0.libraries }
        return .encoded(BaseItemDtoQueryResult(
            items: libraries.map { library in
                BaseItemDto(
                    collectionType: Self.collectionType(of: library.kind),
                    id: library.id,
                    name: library.name
                )
            },
            totalRecordCount: libraries.count
        ))
    }

    private static func collectionType(of kind: LibraryKind) -> JellyfinAPI.CollectionType? {
        switch kind {
        case .movies: .movies
        case .shows: .tvshows
        case .untyped: nil
        case .music: .music
        case .musicVideos: .musicvideos
        case .books: .books
        case .photos: .photos
        case .liveTV: .livetv
        case .playlists: .playlists
        }
    }

    private func items(_ exchange: StubHTTPTransport.Exchange) -> StubHTTPTransport.Reply {
        let catalog = state.withLock { state in
            if let term = exchange.query("searchTerm") { state.searchTerms.append(term) }
            return state.catalog
        }
        let kinds = Set(exchange.queryValues("includeItemTypes"))
        let ids = Set(exchange.queryValues("ids"))
        let genres = Set(exchange.queryValues("genres"))
        var matched = catalog.filter { item in
            if !ids.isEmpty, !ids.contains(item.id) { return false }
            if !kinds.isEmpty, !kinds.contains(item.kind.rawValue) { return false }
            if let parent = exchange.query("parentId"), item.libraryID != parent, item.seasonID != parent { return false }
            if exchange.queryValues("filters").contains(ItemFilter.isFavorite.rawValue), !item.isFavorite { return false }
            if !genres.isEmpty, genres.isDisjoint(with: item.genres) { return false }
            if let term = exchange.query("searchTerm"), !item.name.localizedCaseInsensitiveContains(term) { return false }
            return true
        }
        if let sortBy = exchange.queryValues("sortBy").first {
            matched = Self.sorted(matched, by: sortBy, descending: exchange.queryValues("sortOrder").first == SortOrder.descending.rawValue)
        }
        let start = exchange.query("startIndex").flatMap(Int.init) ?? 0
        let limit = exchange.query("limit").flatMap(Int.init) ?? matched.count
        let page = matched.dropFirst(start).prefix(limit)
        return .encoded(BaseItemDtoQueryResult(
            items: page.map { withRequestedFields(dto($0), of: $0, exchange) },
            totalRecordCount: matched.count + overReportedTotal
        ))
    }

    static func sorted(_ items: [CatalogItem], by field: String, descending: Bool) -> [CatalogItem] {
        let ascending: [CatalogItem] = switch field {
        case ItemSortBy.sortName.rawValue:
            items.sorted { sortName($0) < sortName($1) }
        case ItemSortBy.premiereDate.rawValue:
            items.sorted { ($0.year ?? 0, $0.name) < ($1.year ?? 0, $1.name) }
        case ItemSortBy.indexNumber.rawValue:
            items.sorted { ($0.seasonNumber ?? 0, $0.episodeNumber ?? 0) < ($1.seasonNumber ?? 0, $1.episodeNumber ?? 0) }
        default:
            extendedSorted(items, by: field) ?? items
        }
        return descending ? ascending.reversed() : ascending
    }

    /// Jellyfin sorts a title in lower case and without its leading article.
    private static func sortName(_ item: CatalogItem) -> String {
        let name = item.name.lowercased()
        return ["the ", "a ", "an "].first(where: name.hasPrefix).map { String(name.dropFirst($0.count)) } ?? name
    }

    private func resumeItems() -> StubHTTPTransport.Reply {
        let resumable = state.withLock { $0.catalog }
            .filter { $0.positionTicks > 0 && !$0.played }
            .sorted { ($0.lastPlayed ?? .distantPast) > ($1.lastPlayed ?? .distantPast) }
        return .encoded(BaseItemDtoQueryResult(items: resumable.map(dto), totalRecordCount: resumable.count))
    }

    /// The episode after the last one played, per series, most recently played series first. Asked
    /// about one series, a series with nothing played offers its first episode.
    private func nextUp(_ exchange: StubHTTPTransport.Exchange) -> StubHTTPTransport.Reply {
        let catalog = state.withLock { $0.catalog }
        let seriesFilter = exchange.query("seriesId")
        let candidates: [(next: CatalogItem, lastPlayed: Date)] = catalog
            .filter { $0.kind == .series && (seriesFilter == nil || $0.id == seriesFilter) }
            .compactMap { series in
                let episodes = Self.sorted(catalog.filter { $0.kind == .episode && $0.seriesID == series.id }, by: ItemSortBy.indexNumber.rawValue, descending: false)
                guard let lastPlayedIndex = episodes.lastIndex(where: \.played) else {
                    guard seriesFilter != nil, let first = episodes.first, !first.played else { return nil }
                    return (first, .distantPast)
                }
                guard let next = episodes[(lastPlayedIndex + 1)...].first(where: { !$0.played }) else { return nil }
                return (next, episodes.compactMap(\.lastPlayed).max() ?? .distantPast)
            }
            .sorted { $0.lastPlayed > $1.lastPlayed }
        return .encoded(BaseItemDtoQueryResult(items: candidates.map { dto($0.next) }, totalRecordCount: candidates.count))
    }

    /// A season carries its episode count only on a request that asks for it.
    private func seasons(of seriesID: String, _ exchange: StubHTTPTransport.Exchange) -> StubHTTPTransport.Reply {
        let catalog = state.withLock { $0.catalog }
        let countsEpisodes = Self.requestedFields(exchange).contains(ItemFields.childCount.rawValue)
        let seasons = catalog.filter { $0.kind == .season && $0.seriesID == seriesID }.map { season in
            var dto = dto(season)
            guard countsEpisodes else { return dto }
            dto.childCount = catalog.count { $0.kind == .episode && $0.seasonID == season.id }
            return dto
        }
        return .encoded(BaseItemDtoQueryResult(items: seasons, totalRecordCount: seasons.count))
    }

    /// `isFavorite` asks for the genres starred themselves, whatever titles are. No call stars a
    /// genre here, so it lists none.
    private func genres(_ exchange: StubHTTPTransport.Exchange) -> StubHTTPTransport.Reply {
        let catalog = state.withLock { $0.catalog }
        let parent = exchange.query("parentId")
        let starredOnly = exchange.query("isFavorite") == "true"
        let names = starredOnly ? [] : Set(catalog
            .filter { parent == nil || $0.libraryID == parent }
            .flatMap(\.genres))
            .sorted()
        return .encoded(BaseItemDtoQueryResult(items: names.map { BaseItemDto(name: $0) }, totalRecordCount: names.count))
    }

    // MARK: - User data

    private func setUserData(_ itemID: String, _ change: (inout CatalogItem) -> Void) -> StubHTTPTransport.Reply {
        let updated = state.withLock { state -> CatalogItem? in
            guard let index = state.catalog.firstIndex(where: { $0.id == itemID }) else { return nil }
            change(&state.catalog[index])
            return state.catalog[index]
        }
        guard let updated else { return StubHTTPTransport.Reply(status: 404) }
        return .encoded(userData(updated))
    }

    /// Marking a series cascades to every one of its episodes, as Jellyfin does.
    private func setPlayed(_ itemID: String, _ played: Bool) -> StubHTTPTransport.Reply {
        state.withLock { state in
            for index in state.catalog.indices where state.catalog[index].seriesID == itemID && state.catalog[index].kind == .episode {
                state.catalog[index].played = played
                state.catalog[index].positionTicks = 0
            }
        }
        return setUserData(itemID) { item in
            item.played = played
            item.positionTicks = 0
        }
    }

    // MARK: - Playback

    private func currentUser(_ exchange: StubHTTPTransport.Exchange) -> StubHTTPTransport.Reply {
        guard let userID = authenticatedUser(exchange) else { return StubHTTPTransport.Reply(status: 401) }
        let (user, configuration, fails) = state.withLock { state in
            state.configurationReads += 1
            return (state.users.first { $0.id == userID }, state.configurations[userID] ?? UserConfiguration(),
                    state.failsConfigurationReads)
        }
        if fails { return StubHTTPTransport.Reply(status: 500) }
        return .encoded(UserDto(configuration: configuration, id: userID, name: user?.name))
    }

    private func updateConfiguration(_ exchange: StubHTTPTransport.Exchange) -> StubHTTPTransport.Reply {
        guard let userID = authenticatedUser(exchange),
              let configuration = try? exchange.decodedBody(UserConfiguration.self)
        else { return StubHTTPTransport.Reply(status: 400) }
        state.withLock { state in
            state.configurations[userID] = configuration
            state.configurationWrites += 1
        }
        return .noContent
    }

    /// Plays the requested audio track, else the first; the subtitle is left for the client to
    /// pick. A transcode answers with an HLS playlist, direct play with the file.
    private func playbackInfo(_ itemID: String, _ exchange: StubHTTPTransport.Exchange) -> StubHTTPTransport.Reply {
        guard let body = try? exchange.decodedBody(PlaybackInfoDto.self) else { return StubHTTPTransport.Reply(status: 400) }
        let hevcRanges = body.deviceProfile?.codecProfiles?
            .first { $0.codec == "hevc" }?.conditions?
            .first { $0.property == .videoRangeType }?.value ?? ""
        let userID = authenticatedUser(exchange)
        let answer = state.withLock { state -> (CatalogItem, String, fails: Bool, audioLanguage: String?)? in
            guard let item = state.catalog.first(where: { $0.id == itemID }) else { return nil }
            state.playSessions += 1
            if let profile = body.deviceProfile { state.playbackDeviceProfiles.append(profile) }
            state.playbackRequests.append(PlaybackRequest(
                item: item.name,
                startSeconds: body.startTimeTicks.map { $0 / 10_000_000 },
                audioStreamIndex: body.audioStreamIndex,
                subtitleStreamIndex: body.subtitleStreamIndex,
                acceptsDolbyVision: hevcRanges.split(separator: "|").contains("DOVI"),
                mediaSourceID: body.mediaSourceID,
                allowsVideoStreamCopy: body.allowVideoStreamCopy ?? true
            ))
            let fails = state.failingPlaybackInfos > 0
            if fails { state.failingPlaybackInfos -= 1 }
            let audioLanguage = userID.flatMap { state.configurations[$0]?.audioLanguagePreference }
            return (item, "play-session-\(state.playSessions)", fails, audioLanguage)
        }
        guard let (item, playSessionID, fails, audioLanguage) = answer else { return StubHTTPTransport.Reply(status: 404) }
        let delivery = negotiated(item, for: body.deviceProfile)
        let presented = credentials(of: exchange)
        if fails { return StubHTTPTransport.Reply(status: 500) }
        if let json = item.playbackInfoAnswer { return .json(json) }
        let audioIndices = item.audio.indices.map { $0 + 1 }
        let streams = [Self.videoStream(of: item)]
            + zip(audioIndices, item.audio).map { index, track in
                MediaStream(channels: track.channels, codec: track.codec, displayTitle: track.title, index: index,
                            isDefault: index == 1, isExternal: false, language: track.language,
                            profile: track.profile, title: track.streamTitle, type: .audio)
            }
            + item.subtitles.enumerated().map { offset, track in
                let isText = if case .image = track.content { false } else { true }
                let isAuthored = if case .ass = track.content { true } else { false }
                let index = 1 + item.audio.count + offset
                let declined = item.declinesBurnIn && body.subtitleStreamIndex == index
                return MediaStream(
                    codec: isAuthored ? "ass" : isText ? "subrip" : "pgssub",
                    deliveryMethod: isText ? .external : declined ? .drop : .encode,
                    displayTitle: track.title, index: index, isDefault: false,
                    isExternal: isText && !track.isEmbedded, isForced: false, isTextSubtitleStream: isText,
                    language: track.language, title: track.streamTitle, type: .subtitle
                )
            }
        let source = MediaSourceInfo(
            container: item.delivery == .directPlay ? "mov,mp4,m4a,3gp,3g2,mj2" : "mkv",
            defaultAudioStreamIndex: body.audioStreamIndex
                ?? zip(audioIndices, item.audio).first { $0.1.language == audioLanguage }?.0
                ?? audioIndices.first,
            defaultSubtitleStreamIndex: item.subtitles.firstIndex { $0.isServerDefault }.map { 1 + item.audio.count + $0 },
            id: "source-\(item.id)",
            mediaStreams: streams,
            runTimeTicks: item.minutes.map { $0 * 60 * 10_000_000 },
            transcodingURL: delivery == .transcode
                ? "/videos/\(item.id)/master.m3u8?DeviceId=\(presented.deviceID)&MediaSourceId=source-\(item.id)"
                    + "&PlaySessionId=\(playSessionID)&ApiKey=\(presented.token)"
                    + "&TranscodeReasons=\(item.extras.transcodeReasons.joined(separator: ","))" : nil
        )
        return .encoded(PlaybackInfoResponse(mediaSources: [source], playSessionID: playSessionID))
    }

    /// A report moves the item's saved position, as Jellyfin's session tracking does: it keeps none
    /// in the first 5 %, and past 90 %, or anywhere else in a title under five minutes, it keeps none
    /// and marks the title watched.
    private func report(_ kind: PlaybackReport.Kind, _ exchange: StubHTTPTransport.Exchange) -> StubHTTPTransport.Reply {
        guard let info = try? exchange.decodedBody(PlaybackStateInfo.self), let itemID = info.itemID else {
            return StubHTTPTransport.Reply(status: 400)
        }
        notePause(info.isPaused, of: itemID)
        return record(kind, itemID: itemID, positionTicks: info.positionTicks ?? 0)
    }

    private func reportStopped(_ exchange: StubHTTPTransport.Exchange) -> StubHTTPTransport.Reply {
        guard let info = try? exchange.decodedBody(PlaybackStopInfo.self), let itemID = info.itemID else {
            return StubHTTPTransport.Reply(status: 400)
        }
        return record(.stopped, itemID: itemID, positionTicks: info.positionTicks ?? 0)
    }

    private func record(_ kind: PlaybackReport.Kind, itemID: String, positionTicks: Int) -> StubHTTPTransport.Reply {
        state.withLock { state in
            guard let index = state.catalog.firstIndex(where: { $0.id == itemID }) else { return }
            state.catalog[index].positionTicks = positionTicks
            if let minutes = state.catalog[index].minutes {
                let share = Double(positionTicks) / Double(minutes * 60 * 10_000_000)
                let isWatched = share > 0.9 || (share >= 0.05 && minutes < 5)
                if isWatched { state.catalog[index].played = true }
                if isWatched || share < 0.05 { state.catalog[index].positionTicks = 0 }
            }
            state.catalog[index].lastPlayed = Self.nextPlayDate()
            state.playbackReports.append(PlaybackReport(
                kind, state.catalog[index].name, at: positionTicks / 10_000_000
            ))
        }
        return .noContent
    }

    /// Jellyfin answers only the types `includeSegmentTypes` names, and every type when it names none.
    private func segments(of itemID: String, _ exchange: StubHTTPTransport.Exchange) -> StubHTTPTransport.Reply {
        let item = state.withLock { state in state.catalog.first { $0.id == itemID } }
        let segments = (item?.intro.map { intro in
            [MediaSegmentDto(endTicks: intro.end * 10_000_000, id: "intro-\(itemID)", itemID: itemID,
                             startTicks: intro.start * 10_000_000, type: .intro)]
        } ?? []) + (item?.markers ?? []).map { marker in
            MediaSegmentDto(endTicks: marker.end * 10_000_000, id: "\(marker.type.rawValue.lowercased())-\(itemID)",
                            itemID: itemID, startTicks: marker.start * 10_000_000, type: marker.type)
        }
        let asked = Set(exchange.queryValues("includeSegmentTypes").flatMap { $0.split(separator: ",").map(String.init) })
        let answered = asked.isEmpty ? segments : segments.filter { $0.type.map { asked.contains($0.rawValue) } ?? false }
        return .encoded(MediaSegmentDtoQueryResult(items: answered, totalRecordCount: answered.count))
    }

    /// Asked for the episodes `adjacentTo` one, answers it with its neighbors in airing order,
    /// across seasons.
    private func episodes(of seriesID: String, _ exchange: StubHTTPTransport.Exchange) -> StubHTTPTransport.Reply {
        let catalog = state.withLock { $0.catalog }
        let season = exchange.query("seasonId")
        let episodes = Self.sorted(catalog.filter { $0.kind == .episode && $0.seriesID == seriesID && (season == nil || $0.seasonID == season) },
                                   by: ItemSortBy.indexNumber.rawValue, descending: false)
        guard let adjacentTo = exchange.query("adjacentTo") else {
            return .encoded(BaseItemDtoQueryResult(items: episodes.map(dto), totalRecordCount: episodes.count))
        }
        guard let index = episodes.firstIndex(where: { $0.id == adjacentTo }) else {
            return .encoded(BaseItemDtoQueryResult(items: [], totalRecordCount: 0))
        }
        let window = Array(episodes[max(index - 1, 0) ... min(index + 1, episodes.count - 1)])
        return .encoded(BaseItemDtoQueryResult(items: window.map(dto), totalRecordCount: window.count))
    }

    /// `/Videos/{item}/{source}/Subtitles/{index}/Stream.{format}`: the subtitle file at that
    /// stream index, as written.
    private func subtitle(_ exchange: StubHTTPTransport.Exchange) -> StubHTTPTransport.Reply {
        let parts = exchange.path.split(separator: "/").map(String.init)
        guard parts.count == 6, let streamIndex = Int(parts[4]) else { return StubHTTPTransport.Reply(status: 400) }
        let format = String(parts[5].dropFirst("Stream.".count))
        let content = state.withLock { state -> SubtitleTrack.Content? in
            guard let item = state.catalog.first(where: { $0.id == parts[1] }) else { return nil }
            state.subtitleRequests.append(SubtitleRequest(
                item: item.name, streamIndex: streamIndex, format: format,
                afterPlaybackRequests: state.playbackRequests.count))
            let offset = streamIndex - 1 - item.audio.count
            return item.subtitles.indices.contains(offset) ? item.subtitles[offset].content : nil
        }
        switch content {
        case .srt(let srt)?:
            return StubHTTPTransport.Reply(headers: ["Content-Type": "text/plain"], body: Data(srt.utf8))
        case .garbledSRT?:
            return StubHTTPTransport.Reply(headers: ["Content-Type": "text/plain"], body: Data([0xC3, 0x28, 0xA0, 0xA1]))
        case .ass(let script)? where format == "ass":
            return StubHTTPTransport.Reply(headers: ["Content-Type": "text/plain"], body: Data(script.utf8))
        case .ass?, .image?, nil:
            return StubHTTPTransport.Reply(status: 404)
        }
    }

    // MARK: - Encoding

    func dto(_ item: CatalogItem) -> BaseItemDto {
        decorated(BaseItemDto(
            id: item.id,
            indexNumber: item.kind == .season ? item.seasonNumber : item.episodeNumber,
            name: item.name,
            overview: item.overview,
            parentID: item.libraryID ?? item.seasonID ?? item.seriesID,
            parentIndexNumber: item.kind == .episode ? item.seasonNumber : nil,
            premiereDate: item.year.flatMap { DateComponents(calendar: .init(identifier: .gregorian), year: $0, month: 1, day: 1).date },
            productionYear: item.year,
            runTimeTicks: item.minutes.map { $0 * 60 * 10_000_000 },
            seasonID: item.seasonID,
            seriesID: item.seriesID,
            seriesName: item.seriesName,
            type: item.kind,
            userData: userData(item)
        ), with: item)
    }

    func userData(_ item: CatalogItem) -> UserItemDataDto {
        UserItemDataDto(
            isFavorite: item.isFavorite,
            isPlayed: item.played,
            itemID: item.id,
            key: item.id,
            lastPlayedDate: item.lastPlayed,
            playCount: item.played ? 1 : 0,
            playbackPositionTicks: item.positionTicks
        )
    }

    // MARK: - State

    func mutate(_ title: String, _ change: (inout CatalogItem) -> Void) {
        state.withLock { state in
            guard let index = state.catalog.firstIndex(where: { $0.name == title }) else {
                Issue.record("FakeJellyfinServer has no item named \(title)")
                return
            }
            change(&state.catalog[index])
        }
    }

    /// The token rides the `MediaBrowser` Authorization header, or the `ApiKey` query on the URLs a
    /// player fetches without headers (streams, subtitles). Like Jellyfin 12 with legacy
    /// authorization off, nothing else counts: no `X-Emby-*` headers, no `api_key`.
    func authenticatedUser(_ exchange: StubHTTPTransport.Exchange) -> String? {
        let header = exchange.headers["Authorization"]
            .flatMap { $0.hasPrefix("MediaBrowser ") ? $0.firstMatch(of: /Token="?([^,\s"]+)"?/) : nil }
            .map { String($0.1) }
        guard let token = header ?? exchange.query("ApiKey") else { return nil }
        return state.withLock { $0.tokens[token] }
    }

    func issueToken(for user: User, in state: inout State) -> String {
        let token = "token-\(UUID().uuidString.lowercased())"
        state.tokens[token] = user.id
        return token
    }

    static func itemID(_ name: String) -> String {
        "item-" + name.lowercased().map { $0.isLetter || $0.isNumber ? String($0) : "-" }.joined()
    }

    /// Plays happen in order, a minute apart and across every server, so "most recently played"
    /// is unambiguous even between two servers.
    private static let plays = Mutex(0)

    private static func nextPlayDate() -> Date {
        let play = plays.withLock { count in
            count += 1
            return count
        }
        return Date(timeIntervalSince1970: 1_800_000_000 + Double(play) * 60)
    }
}

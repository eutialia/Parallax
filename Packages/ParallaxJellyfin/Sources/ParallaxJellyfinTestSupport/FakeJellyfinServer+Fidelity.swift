import Foundation
import JellyfinAPI
import ParallaxCoreTestSupport
import Testing

/// What a real Jellyfin also does that the first routes left out: it remembers every request, says
/// when an item was added and how it is rated, carries artwork (an episode its series' poster too),
/// chapters, credits and the detail's streams, answers the newest items and the live transcode,
/// signs a device out, refuses what only an administrator may do, lets a Quick Connect code lapse,
/// and can fail a route with a status.
extension FakeJellyfinServer {
    /// One request the server received, as it arrived.
    public struct ReceivedRequest: Sendable {
        public let method: String
        public let path: String
        public let query: [URLQueryItem]
        /// The `DeviceId` the request's `MediaBrowser` header named, if it carried one.
        public let deviceID: String?
        /// The token the request presented, in its header or its `ApiKey` query.
        public let token: String?
        /// The HTTP `User-Agent` header the request presented, if any.
        public let userAgent: String?

        /// Every value of the query item `name`, comma lists split.
        public func values(_ name: String) -> [String] {
            query.filter { $0.name == name }.compactMap(\.value).flatMap { $0.split(separator: ",").map(String.init) }
        }
    }

    /// Which requests `fail(_:status:challenge:)` answers with an error.
    public enum FailingRequests: Sendable {
        case all
        /// The library list (`/UserViews`).
        case libraryList
        /// Every `/Items` query: a library's page, a detail, a search, a lookup by id.
        case items
        /// The newest items (`/Items/Latest`).
        case latest
        /// The live sessions (`/Sessions`).
        case sessions
        /// The sign-in by name.
        case signIn
        /// The exchange of an approved Quick Connect secret for a token.
        case quickConnectSignIn
        /// The HLS master playlist (`/videos/<id>/master.m3u8`).
        case hlsMaster
        /// The HLS variant playlist (`/videos/<id>/main.m3u8`).
        case hlsVariant
        /// Trickplay sprite-sheet tiles (`/Videos/<id>/Trickplay/...`).
        case trickplay
        /// The next episode to watch (`/Shows/NextUp`).
        case nextUp
        /// The genres of a library (`/Genres`) or of the favorites (`/Items?fields=Genres`).
        case genres
        /// One season's episodes, as a series page asks for them (`/Items?parentId=<season>`).
        case episodes(season: Int)

        func matches(_ exchange: StubHTTPTransport.Exchange) -> Bool {
            let path = exchange.path
            return switch self {
            case .all: true
            case .libraryList: path == "/UserViews"
            case .items: path == "/Items"
            case .latest: path == "/Items/Latest"
            case .sessions: path == "/Sessions"
            case .signIn: path == "/Users/AuthenticateByName"
            case .quickConnectSignIn: path == "/Users/AuthenticateWithQuickConnect"
            case .hlsMaster: path.hasSuffix("/master.m3u8")
            case .hlsVariant: path.hasSuffix("/main.m3u8")
            case .trickplay: path.contains("/Trickplay/")
            case .nextUp: path == "/Shows/NextUp"
            case .genres: path == "/Genres" || path == "/Items" && exchange.query("ids") == nil && exchange.queryValues("fields").contains("Genres")
            case .episodes(let season): path == "/Items" && exchange.query("parentId")?.hasSuffix("-season-\(season)") == true
            }
        }
    }

    /// One transcode the server runs for a device, as `/Sessions` reports it.
    public struct TranscodeJob: Sendable {
        public let copiesVideo: Bool?
        public let copiesAudio: Bool?
        public let videoCodec: String?
        public let audioCodec: String?
        public let reasons: [TranscodeReason]

        public init(
            copiesVideo: Bool?, copiesAudio: Bool?, videoCodec: String? = "h264", audioCodec: String? = "aac",
            reasons: [TranscodeReason] = [.containerNotSupported]
        ) {
            self.copiesVideo = copiesVideo
            self.copiesAudio = copiesAudio
            self.videoCodec = videoCodec
            self.audioCodec = audioCodec
            self.reasons = reasons
        }
    }

    struct Fidelity {
        var requests: [ReceivedRequest] = []
        var failures: [(requests: FailingRequests, status: Int, challenge: String?)] = []
        var overReportedTotal = 0
        var administrators: Set<String> = []
        var pausedByItemID: [String: Bool] = [:]
    }

    /// One trickplay resolution seeded on a fake item: its grid manifest and the tile JPEGs by
    /// zero-based tile index.
    public struct TrickplaySet: Sendable {
        public let mediaSourceID: String?
        public let width: Int
        public let height: Int
        public let tileWidth: Int
        public let tileHeight: Int
        public let thumbnailCount: Int
        public let intervalMilliseconds: Int
        public let tiles: [Int: Data]

        public init(
            mediaSourceID: String? = nil,
            width: Int,
            height: Int,
            tileWidth: Int,
            tileHeight: Int,
            thumbnailCount: Int,
            intervalMilliseconds: Int,
            tiles: [Int: Data]
        ) {
            self.mediaSourceID = mediaSourceID
            self.width = width
            self.height = height
            self.tileWidth = tileWidth
            self.tileHeight = tileHeight
            self.thumbnailCount = thumbnailCount
            self.intervalMilliseconds = intervalMilliseconds
            self.tiles = tiles
        }
    }

    struct CatalogExtras {
        var dateAdded: Date?
        var communityRating: Float?
        var officialRating: String?
        var hasArtwork = false
        var artwork: Data?
        var chapters: [(name: String?, seconds: Int)] = []
        /// The server's picture tag for each chapter, in order; nil where it made none.
        var chapterImageTags: [String?] = []
        var transcodeReasons = ["ContainerNotSupported"]
        var transcodeJob: TranscodeJob?
        var tagline: String?
        var directors: [String] = []
        var cast: [String] = []
        var studios: [String] = []
        var hlsSegmentDurations: [Double]?
        var hlsMasterBody: String?
        var hlsVariantBody: String?
        var trickplay: [TrickplaySet] = []
    }

    // MARK: - Reading back

    /// Every request so far, in order, including the ones answered with an error.
    public var requests: [ReceivedRequest] { state.withLock { $0.fidelity.requests } }

    /// Every request so far to `path`.
    public func requests(to path: String) -> [ReceivedRequest] {
        requests.filter { $0.path == path }
    }

    /// Where the server would resume `title`, in whole seconds, as the last report left it.
    public func resumeSeconds(of title: String) -> Int {
        state.withLock { state in (state.catalog.first { $0.name == title }?.positionTicks ?? 0) / 10_000_000 }
    }

    /// Whether the last report for `title` had it paused, as the server's session shows it; nil
    /// before any report says.
    public func reportedPaused(_ title: String) -> Bool? {
        state.withLock { state in state.catalog.first { $0.name == title }.flatMap { state.fidelity.pausedByItemID[$0.id] } }
    }

    func notePause(_ isPaused: Bool?, of itemID: String) {
        state.withLock { $0.fidelity.pausedByItemID[itemID] = isPaused }
    }

    // MARK: - Seeding

    /// `username` may do what only an administrator may: revoke another device's key.
    @discardableResult
    public func administrator(_ username: String) -> Self {
        state.withLock { state in
            guard let user = state.users.first(where: { $0.name == username }) else { return }
            state.fidelity.administrators.insert(user.id)
        }
        return self
    }

    /// `title` was added to the server at `date`.
    @discardableResult
    public func added(_ title: String, at date: Date) -> Self {
        mutate(title) { $0.extras.dateAdded = date }
        return self
    }

    /// `title`'s community score and its age rating.
    @discardableResult
    public func rating(of title: String, community: Float?, official: String?) -> Self {
        mutate(title) { item in
            item.extras.communityRating = community
            item.extras.officialRating = official
        }
        return self
    }

    /// `title` has a primary picture, which the server serves at its image route.
    @discardableResult
    public func artwork(_ title: String) -> Self {
        mutate(title) { $0.extras.hasArtwork = true }
        return self
    }

    /// `title`'s primary picture is `bytes`, which the server serves at its image route.
    @discardableResult
    public func artwork(of title: String, _ bytes: Data) -> Self {
        mutate(title) { item in
            item.extras.hasArtwork = true
            item.extras.artwork = bytes
        }
        return self
    }

    /// `title`'s chapters, each starting `seconds` in; one the file leaves unnamed has no name.
    @discardableResult
    public func chapters(of title: String, _ chapters: [(name: String?, seconds: Int)]) -> Self {
        mutate(title) { $0.extras.chapters = chapters }
        return self
    }

    /// The server made a picture of `title`'s chapters, each tagged as `tags` has it in chapter
    /// order; a nil tag is a chapter it made no picture of.
    @discardableResult
    public func chapterImages(of title: String, _ tags: [String?]) -> Self {
        mutate(title) { $0.extras.chapterImageTags = tags }
        return self
    }

    /// `title`'s tagline, which its detail carries.
    @discardableResult
    public func tagline(of title: String, _ tagline: String) -> Self {
        mutate(title) { $0.extras.tagline = tagline }
        return self
    }

    /// Who made `title` and who is in it, which its detail carries in the order given.
    @discardableResult
    public func credits(of title: String, directors: [String] = [], cast: [String] = [], studios: [String] = []) -> Self {
        mutate(title) { item in
            item.extras.directors = directors
            item.extras.cast = cast
            item.extras.studios = studios
        }
        return self
    }

    /// Why the server transcodes `title`, as its transcoding URL names it.
    @discardableResult
    public func transcodeReasons(of title: String, _ reasons: [String]) -> Self {
        mutate(title) { $0.extras.transcodeReasons = reasons }
        return self
    }

    /// The transcode the server runs once a device opens `title` by transcode, as `/Sessions`
    /// reports it to that device.
    @discardableResult
    public func transcodeJob(of title: String, _ job: TranscodeJob) -> Self {
        mutate(title) { $0.extras.transcodeJob = job }
        return self
    }

    /// Custom segment lengths (in seconds) that `title`'s HLS variant playlist declares.
    @discardableResult
    public func hlsSegmentDurations(of title: String, _ durations: [Double]) -> Self {
        mutate(title) { $0.extras.hlsSegmentDurations = durations }
        return self
    }

    /// Overrides the raw HLS master playlist body returned for `title`.
    @discardableResult
    public func hlsMasterBody(of title: String, _ body: String) -> Self {
        mutate(title) { $0.extras.hlsMasterBody = body }
        return self
    }

    /// Overrides the raw HLS variant playlist body returned for `title`.
    @discardableResult
    public func hlsVariantBody(of title: String, _ body: String) -> Self {
        mutate(title) { $0.extras.hlsVariantBody = body }
        return self
    }

    /// Seeds one or more trickplay resolutions on `title`. When a set omits `mediaSourceID`, it
    /// binds to the item's default media source (`source-<itemID>`).
    @discardableResult
    public func trickplay(of title: String, _ sets: [TrickplaySet]) -> Self {
        mutate(title) { $0.extras.trickplay.append(contentsOf: sets) }
        return self
    }

    /// `username`'s audio settings: the language and whether the server remembers the track a
    /// player picks.
    @discardableResult
    public func audioSettings(language: String?, remembersPicks: Bool = true, for username: String) -> Self {
        state.withLock { state in
            let id = state.users.first { $0.name == username }!.id
            var configuration = state.configurations[id] ?? UserConfiguration()
            configuration.audioLanguagePreference = language
            configuration.isRememberAudioSelections = remembersPicks
            state.configurations[id] = configuration
        }
        return self
    }

    // MARK: - Misbehaving

    /// From now on the chosen requests answer `status`, with a `WWW-Authenticate` challenge when
    /// one is named, as an auth gateway in front of Jellyfin answers. Before the route is matched,
    /// so a token is not checked first.
    public func fail(_ requests: FailingRequests, status: Int, challenge: String? = nil) {
        state.withLock { $0.fidelity.failures.append((requests, status, challenge)) }
    }

    public func stopFailing() {
        state.withLock { $0.fidelity.failures.removeAll() }
    }

    /// Every page's total counts `extra` items more than the server has, as a total taken before
    /// a deletion does.
    public func overReportTotals(by extra: Int) {
        state.withLock { $0.fidelity.overReportedTotal = extra }
    }

    /// The server forgets every Quick Connect code nobody approved, as Jellyfin does ten minutes
    /// after a code was asked for. A poll for one answers 404, as for a secret it never issued.
    public func expirePendingQuickConnects() {
        state.withLock { state in state.quickConnects = state.quickConnects.filter { $0.value.approvedUserID != nil } }
    }

    // MARK: - Routing

    static let extendedRoutes: [(route: String, needsUser: Bool, handler: Handler)] = [
        (route(Paths.getLatestMedia()), true, { server, exchange, _ in server.latest(exchange) }),
        (route(Paths.getSessions()), true, { server, exchange, _ in server.sessions(exchange) }),
        (route(Paths.reportSessionEnded), true, { server, exchange, _ in server.logout(exchange) }),
        (route(Paths.revokeKey(key: pathID)), true, { server, exchange, key in server.revokeKey(key, exchange) }),
        (route(Paths.getItemImage(itemID: pathID, imageType: "Primary")), false, { server, _, itemID in server.image(of: itemID) }),
        ("GET /Items/\(pathID)/Images/Chapter/\(pathID)", false, { server, exchange, _ in server.chapterImage(exchange) }),
        (route(Paths.getVideoStreamByContainer(itemID: pathID, container: directPlayContainer)), false, { server, _, itemID in
            server.stream(of: itemID)
        }),
        ("GET /videos/\(pathID)/master.m3u8", true, { server, exchange, itemID in server.hlsMaster(of: itemID, exchange) }),
        ("GET /videos/\(pathID)/main.m3u8", true, { server, exchange, itemID in server.hlsVariant(of: itemID, exchange) }),
        ("GET /videos/\(pathID)/hls1/main/\(pathID).mp4", true, { server, exchange, segment in server.hlsSegment(segment, exchange) }),
        ("GET /Videos/\(pathID)/Trickplay/\(pathID)/\(pathID).jpg", true, { server, exchange, _ in server.trickplayTile(exchange) }),
    ]

    var overReportedTotal: Int { state.withLock { $0.fidelity.overReportedTotal } }

    func record(_ exchange: StubHTTPTransport.Exchange) {
        let header = exchange.headers["Authorization"]
        let deviceID = header?.firstMatch(of: /DeviceId="?([^,"]+)"?/).map { String($0.1) }
        let token = header?.firstMatch(of: /Token="?([^,\s"]+)"?/).map { String($0.1) } ?? exchange.query("ApiKey")
        let query = URLComponents(url: exchange.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let userAgent = exchange.headers["User-Agent"]
        let request = ReceivedRequest(
            method: exchange.method, path: exchange.path, query: query,
            deviceID: deviceID, token: token, userAgent: userAgent
        )
        state.withLock { $0.fidelity.requests.append(request) }
    }

    func failure(for exchange: StubHTTPTransport.Exchange) -> StubHTTPTransport.Reply? {
        let failure = state.withLock { state in
            state.fidelity.failures.last { $0.requests.matches(exchange) }
        }
        return failure.map { failure in
            StubHTTPTransport.Reply(
                status: failure.status,
                headers: failure.challenge.map { ["WWW-Authenticate": $0] } ?? [:],
                body: Data()
            )
        }
    }

    static func extendedSorted(_ items: [CatalogItem], by field: String) -> [CatalogItem]? {
        switch field {
        case ItemSortBy.dateCreated.rawValue:
            items.sorted { ($0.extras.dateAdded ?? .distantPast, $0.name) < ($1.extras.dateAdded ?? .distantPast, $1.name) }
        case ItemSortBy.communityRating.rawValue:
            items.sorted { ($0.extras.communityRating ?? -1, $0.name) < ($1.extras.communityRating ?? -1, $1.name) }
        case ItemSortBy.officialRating.rawValue:
            items.sorted { ($0.extras.officialRating ?? "", $0.name) < ($1.extras.officialRating ?? "", $1.name) }
        default:
            nil
        }
    }

    // MARK: - Encoding

    func decorated(_ dto: BaseItemDto, with item: CatalogItem) -> BaseItemDto {
        var dto = dto
        dto.communityRating = item.extras.communityRating
        dto.officialRating = item.extras.officialRating
        dto.hasSubtitles = item.subtitles.isEmpty ? nil : true
        if item.extras.hasArtwork {
            let tag = "primary-\(item.id)"
            dto.imageTags = ["Primary": tag]
            dto.imageBlurHashes = ImageBlurHashes(primary: [tag: "LEHV6nWB2yk8pyo0adR*.7kCMdnj"])
        }
        if let seriesID = item.seriesID, item.kind == .episode,
           state.withLock({ $0.catalog.first { $0.id == seriesID }?.extras.hasArtwork }) == true {
            dto.seriesPrimaryImageTag = "primary-\(seriesID)"
        }
        return dto
    }

    static func requestedFields(_ exchange: StubHTTPTransport.Exchange) -> Set<String> {
        Set(exchange.queryValues("fields").flatMap { $0.split(separator: ",").map(String.init) })
    }

    /// The date added, chapters, taglines, credits and media streams ride only on the requests whose `fields`
    /// ask for them.
    func withRequestedFields(_ dto: BaseItemDto, of item: CatalogItem, _ exchange: StubHTTPTransport.Exchange) -> BaseItemDto {
        let fields = Self.requestedFields(exchange)
        var dto = dto
        if fields.contains(ItemFields.genres.rawValue) {
            dto.genres = item.genres
        }
        if fields.contains(ItemFields.dateCreated.rawValue) {
            dto.dateCreated = item.extras.dateAdded
        }
        if fields.contains(ItemFields.chapters.rawValue), !item.extras.chapters.isEmpty {
            let tags = item.extras.chapterImageTags
            dto.chapters = item.extras.chapters.enumerated().map { index, chapter in
                ChapterInfo(imageTag: tags.indices.contains(index) ? tags[index] : nil,
                            name: chapter.name, startPositionTicks: chapter.seconds * 10_000_000)
            }
        }
        if fields.contains(ItemFields.taglines.rawValue) {
            dto.taglines = item.extras.tagline.map { [$0] } ?? []
        }
        if fields.contains(ItemFields.people.rawValue) {
            dto.people = item.extras.directors.map { BaseItemPerson(name: $0, type: .director) }
                + item.extras.cast.map { BaseItemPerson(name: $0, type: .actor) }
        }
        if fields.contains(ItemFields.studios.rawValue) {
            dto.studios = item.extras.studios.map { NameIDPair(name: $0) }
        }
        if fields.contains(ItemFields.mediaStreams.rawValue), item.kind == .movie || item.kind == .episode {
            dto.mediaStreams = mediaStreams(of: item)
        }
        if fields.contains(ItemFields.trickplay.rawValue), !item.extras.trickplay.isEmpty {
            var manifest: [String: [String: TrickplayInfoDto]] = [:]
            for set in item.extras.trickplay {
                let sourceID = set.mediaSourceID ?? "source-\(item.id)"
                var widths = manifest[sourceID] ?? [:]
                widths[String(set.width)] = TrickplayInfoDto(
                    height: set.height,
                    interval: set.intervalMilliseconds,
                    thumbnailCount: set.thumbnailCount,
                    tileHeight: set.tileHeight,
                    tileWidth: set.tileWidth,
                    width: set.width
                )
                manifest[sourceID] = widths
            }
            dto.trickplay = manifest
        }
        return dto
    }

    private func mediaStreams(of item: CatalogItem) -> [MediaStream] {
        let audio = item.audio.enumerated().map { offset, track in
            MediaStream(channels: track.channels, codec: track.codec, displayTitle: track.title, index: offset + 1,
                        language: track.language, type: .audio)
        }
        let subtitles = item.subtitles.enumerated().map { offset, track in
            let isText = if case .image = track.content { false } else { true }
            return MediaStream(codec: isText ? "subrip" : "pgssub", displayTitle: track.title,
                               index: 1 + item.audio.count + offset, isTextSubtitleStream: isText,
                               language: track.language, type: .subtitle)
        }
        var video = Self.videoStream(of: item)
        video.videoRange = .sdr
        return [video] + audio + subtitles
    }

    static func videoStream(of item: CatalogItem) -> MediaStream {
        MediaStream(aspectRatio: item.picture.aspectRatio, codec: "h264", height: item.picture.height, index: 0,
                    isAnamorphic: item.picture.isAnamorphic, type: .video, width: item.picture.width)
    }

    // MARK: - Negotiation

    /// The container ffprobe names an MP4 or MOV source by, which Jellyfin keeps as the source's.
    static let directPlayContainer = "mov,mp4,m4a,3gp,3g2,mj2"

    /// Jellyfin direct-plays a source only for a device whose profile plays one of its containers,
    /// where a profile that names no container plays any; any other device gets the transcode.
    func negotiated(_ item: CatalogItem, for profile: DeviceProfile?) -> Delivery {
        guard item.delivery == .directPlay, let profile else { return item.delivery }
        let source = Set(Self.directPlayContainer.split(separator: ",").map(String.init))
        let plays = (profile.directPlayProfiles ?? [])
            .filter { $0.type == .video }
            .map { Set(($0.container ?? "").split(separator: ",").map(String.init)) }
            .contains { $0.isEmpty || !$0.isDisjoint(with: source) }
        return plays ? .directPlay : .transcode
    }

    /// The device and token a request presents, by header or by `ApiKey`.
    func credentials(of exchange: StubHTTPTransport.Exchange) -> (deviceID: String, token: String) {
        let header = exchange.headers["Authorization"]
        let deviceID = header?.firstMatch(of: /DeviceId="?([^,"]+)"?/).map { String($0.1) } ?? ""
        let token = header?.firstMatch(of: /Token="?([^,\s"]+)"?/).map { String($0.1) } ?? exchange.query("ApiKey") ?? ""
        return (deviceID, token)
    }

    // MARK: - Handlers

    /// The newest movies or episodes, newest first, as `/Items/Latest` answers with grouping off.
    private func latest(_ exchange: StubHTTPTransport.Exchange) -> StubHTTPTransport.Reply {
        let kinds = Set(exchange.queryValues("includeItemTypes"))
        let limit = exchange.query("limit").flatMap(Int.init) ?? 20
        let newest = state.withLock { $0.catalog }
            .filter { $0.extras.dateAdded != nil && (kinds.isEmpty || kinds.contains($0.kind.rawValue)) }
            .sorted { $0.extras.dateAdded! > $1.extras.dateAdded! }
            .prefix(limit)
        return .encoded(newest.map { withRequestedFields(dto($0), of: $0, exchange) })
    }

    /// The device's session, with the transcode it runs for the last title it opened by transcode.
    private func sessions(_ exchange: StubHTTPTransport.Exchange) -> StubHTTPTransport.Reply {
        guard let deviceID = exchange.query("deviceId") else { return .encoded([SessionInfoDto]()) }
        let (requests, catalog) = state.withLock { ($0.fidelity.requests, $0.catalog) }
        let opened = requests.last { $0.deviceID == deviceID && $0.method == "POST" && $0.path.hasSuffix("/PlaybackInfo") }
        let item = opened.flatMap { request in catalog.first { request.path == "/Items/\($0.id)/PlaybackInfo" } }
        let job = item.flatMap { $0.delivery == .transcode ? $0.extras.transcodeJob : nil }
        let info = job.map { job in
            TranscodingInfo(
                audioCodec: job.audioCodec, isAudioDirect: job.copiesAudio, isVideoDirect: job.copiesVideo,
                transcodeReasons: job.reasons, videoCodec: job.videoCodec
            )
        }
        return .encoded([SessionInfoDto(deviceID: deviceID, transcodingInfo: info)])
    }

    /// Ends the session of the token that asks, as a device signing out does.
    private func logout(_ exchange: StubHTTPTransport.Exchange) -> StubHTTPTransport.Reply {
        let token = exchange.headers["Authorization"]?.firstMatch(of: /Token="?([^,\s"]+)"?/).map { String($0.1) }
        state.withLock { state in
            if let token { state.tokens.removeValue(forKey: token) }
        }
        return .noContent
    }

    /// Only an administrator may revoke a key; anyone else is forbidden, their own key included.
    private func revokeKey(_ key: String, _ exchange: StubHTTPTransport.Exchange) -> StubHTTPTransport.Reply {
        let user = authenticatedUser(exchange)
        return state.withLock { state in
            guard let user, state.fidelity.administrators.contains(user) else { return StubHTTPTransport.Reply(status: 403) }
            state.tokens.removeValue(forKey: key)
            return .noContent
        }
    }

    /// The file itself, by range and without a token, as Jellyfin serves a static stream.
    private func stream(of itemID: String) -> StubHTTPTransport.Reply {
        let known = state.withLock { state in state.catalog.contains { $0.id == itemID } }
        guard known else { return StubHTTPTransport.Reply(status: 404) }
        return StubHTTPTransport.Reply(status: 206, headers: ["Content-Type": "video/mp4"], body: Data("film-\(itemID)".utf8))
    }

    /// The picture of an item that has artwork, or a few bytes standing in for one, served to
    /// anyone, as Jellyfin serves images.
    private func image(of itemID: String) -> StubHTTPTransport.Reply {
        let extras = state.withLock { state in state.catalog.first { $0.id == itemID }?.extras }
        guard let extras, extras.hasArtwork else { return StubHTTPTransport.Reply(status: 404) }
        return StubHTTPTransport.Reply(headers: ["Content-Type": "image/jpeg"], body: extras.artwork ?? Data("picture-\(itemID)".utf8))
    }

    /// `/Items/{itemID}/Images/Chapter/{index}` — served without a token whenever the server made
    /// a picture for that chapter (i.e. carried a non-nil `imageTag`).
    private func chapterImage(_ exchange: StubHTTPTransport.Exchange) -> StubHTTPTransport.Reply {
        let parts = exchange.path.split(separator: "/").map(String.init)
        guard parts.count == 5, let index = Int(parts[4]) else { return StubHTTPTransport.Reply(status: 400) }
        let itemID = parts[1]
        let hasTag = state.withLock { state -> Bool in
            guard let tags = state.catalog.first(where: { $0.id == itemID })?.extras.chapterImageTags,
                  tags.indices.contains(index)
            else { return false }
            return tags[index] != nil
        }
        guard hasTag else { return StubHTTPTransport.Reply(status: 404) }
        return StubHTTPTransport.Reply(headers: ["Content-Type": "image/jpeg"], body: Data("chapter-\(itemID)-\(index)".utf8))
    }

    private func hlsMaster(of itemID: String, _ exchange: StubHTTPTransport.Exchange) -> StubHTTPTransport.Reply {
        guard let item = state.withLock({ state in state.catalog.first { $0.id == itemID } }) else {
            return StubHTTPTransport.Reply(status: 404)
        }
        if let custom = item.extras.hlsMasterBody {
            return StubHTTPTransport.Reply(headers: ["Content-Type": "application/x-mpegURL"], body: Data(custom.utf8))
        }
        let query = exchange.url.query.map { "?\($0)" } ?? ""
        let playlist = """
        #EXTM3U
        #EXT-X-STREAM-INF:BANDWIDTH=8000000,CODECS="avc1.640028,mp4a.40.2",RESOLUTION=1920x1080
        main.m3u8\(query)
        """
        return StubHTTPTransport.Reply(headers: ["Content-Type": "application/x-mpegURL"], body: Data(playlist.utf8))
    }

    private func hlsVariant(of itemID: String, _ exchange: StubHTTPTransport.Exchange) -> StubHTTPTransport.Reply {
        guard let item = state.withLock({ state in state.catalog.first { $0.id == itemID } }) else {
            return StubHTTPTransport.Reply(status: 404)
        }
        if let custom = item.extras.hlsVariantBody {
            return StubHTTPTransport.Reply(headers: ["Content-Type": "application/x-mpegURL"], body: Data(custom.utf8))
        }
        let query = exchange.url.query.map { "?\($0)" } ?? ""
        let durations: [Double]
        if let configured = item.extras.hlsSegmentDurations {
            durations = configured
        } else {
            let totalSeconds = max((item.minutes ?? 10) * 60, 6)
            let segmentLength = 6
            let count = max(1, (totalSeconds + segmentLength - 1) / segmentLength)
            durations = Array(repeating: Double(segmentLength), count: count)
        }
        let targetDuration = Int(ceil(durations.max() ?? 6))
        var playlist = """
        #EXTM3U
        #EXT-X-VERSION:6
        #EXT-X-TARGETDURATION:\(targetDuration)
        #EXT-X-MEDIA-SEQUENCE:0
        #EXT-X-PLAYLIST-TYPE:VOD
        #EXT-X-MAP:URI="hls1/main/-1.mp4\(query)"

        """
        playlist.reserveCapacity(playlist.utf8.count + durations.count * (36 + query.utf8.count) + 16)
        for (index, duration) in durations.enumerated() {
            playlist += "#EXTINF:\(duration),\nhls1/main/\(index).mp4\(query)\n"
        }
        playlist += "#EXT-X-ENDLIST"
        return StubHTTPTransport.Reply(
            headers: ["Content-Type": "application/x-mpegURL"],
            body: Data(playlist.utf8)
        )
    }

    private func hlsSegment(_ segment: String, _ exchange: StubHTTPTransport.Exchange) -> StubHTTPTransport.Reply {
        let parts = exchange.path.split(separator: "/")
        guard parts.count >= 2,
              let itemID = parts.dropFirst().first.map(String.init),
              state.withLock({ state in state.catalog.contains { $0.id == itemID } })
        else { return StubHTTPTransport.Reply(status: 404) }
        return StubHTTPTransport.Reply(headers: ["Content-Type": "video/mp4"], body: Data("segment-\(segment)".utf8))
    }

    /// `/Videos/{itemID}/Trickplay/{width}/{index}.jpg?mediaSourceId=...`
    private func trickplayTile(_ exchange: StubHTTPTransport.Exchange) -> StubHTTPTransport.Reply {
        let parts = exchange.path.split(separator: "/").map(String.init)
        guard parts.count == 5,
              let width = Int(parts[3]),
              parts[4].hasSuffix(".jpg"),
              let tileIndex = Int(parts[4].dropLast(".jpg".count))
        else { return StubHTTPTransport.Reply(status: 400) }
        let itemID = parts[1]
        let requestedSource = exchange.query("mediaSourceId")
        let tileData: Data? = state.withLock { state in
            guard let item = state.catalog.first(where: { $0.id == itemID }) else { return nil }
            let set = item.extras.trickplay.first { set in
                let sourceID = set.mediaSourceID ?? "source-\(item.id)"
                let sourceMatches = requestedSource.map { $0 == sourceID } ?? true
                return sourceMatches && set.width == width
            }
            return set?.tiles[tileIndex]
        }
        guard let tileData else { return StubHTTPTransport.Reply(status: 404) }
        return StubHTTPTransport.Reply(headers: ["Content-Type": "image/jpeg"], body: tileData)
    }
}

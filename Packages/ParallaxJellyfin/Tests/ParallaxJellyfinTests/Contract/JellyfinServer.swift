import AVFoundation
import Foundation
import ImageIO
import Synchronization

/// A real Jellyfin, in a container started once per test process, that the contract cases hold
/// the fake to.
///
/// Set up as a new install is: the startup wizard with a throwaway administrator, a `viewer`
/// account, a film library over a clip written at launch, and a show library over a show with one short
/// season and shows with none. The server reaches no metadata provider, so the titles, years and genres are the ones
/// their files give.
final class JellyfinServer: Sendable {
    static let image = "jellyfin/jellyfin:12.4.20261026-211555"
    static let viewer = Account(username: "viewer", password: "viewer-pass")
    private static let administrator = Account(username: "contract-admin", password: "contract-admin-pass")

    struct Account: Sendable {
        let username: String
        let password: String
    }

    struct Unavailable: Error, CustomStringConvertible {
        let description: String
    }

    let url: URL
    private let administratorToken: String

    static var shared: JellyfinServer {
        get async throws { try await start.value }
    }

    private static let start = Task { try await JellyfinServer.launch() }

    private init(url: URL, administratorToken: String) {
        self.url = url
        self.administratorToken = administratorToken
    }

    /// Approves a pending Quick Connect code as the viewer, from another device of theirs.
    func approveQuickConnect(code: String) async throws {
        let token = try await Self.signIn(Self.viewer, at: url, device: "contract-approver")
        try await Self.send("POST", "/QuickConnect/Authorize?code=\(code)", at: url, token: token)
    }

    /// Ends every token the device holds, as an administrator removing it from Devices does.
    func revokeTokens(ofDevice deviceID: String) async throws {
        let id = deviceID.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? deviceID
        try await Self.send("DELETE", "/Devices?id=\(id)", at: url, token: administratorToken)
    }

    /// Gives the item a primary picture, as an administrator uploading one does.
    func setArtwork(ofItem itemID: String) async throws {
        try await Self.send("POST", "/Items/\(itemID)/Images/Primary", at: url, token: administratorToken,
                            body: ContractFilm.poster().base64EncodedData(), contentType: "image/jpeg")
    }

    // MARK: - Launch

    private static func launch() async throws -> JellyfinServer {
        do {
            try await run("docker", "image", "inspect", image)
        } catch {
            do {
                try await run("docker", "pull", "-q", image)
            } catch {
                throw Unavailable(description: """
                    The Jellyfin contract cases need Docker and \(image). Start OrbStack and run again. (\(error))
                    """)
            }
        }
        let media = FileManager.default.temporaryDirectory.appending(path: "parallax-jellyfin-\(UUID().uuidString)")
        let films = media.appending(path: "movies")
        try FileManager.default.createDirectory(at: films, withIntermediateDirectories: true)
        try await ContractFilm.write(to: films.appending(path: "\(ContractFilm.title) (\(ContractFilm.year)).mp4"))
        try nfo("movie", title: ContractFilm.title, year: ContractFilm.year, genres: ContractFilm.genres)
            .write(to: films.appending(path: "\(ContractFilm.title) (\(ContractFilm.year)).nfo"), atomically: true, encoding: .utf8)
        let show = media.appending(path: "shows/\(ContractShow.title)")
        try FileManager.default.createDirectory(at: show, withIntermediateDirectories: true)
        try nfo("tvshow", title: ContractShow.title, year: ContractShow.year, genres: ContractShow.genres)
            .write(to: show.appending(path: "tvshow.nfo"), atomically: true, encoding: .utf8)
        let season = show.appending(path: "Season 01")
        try FileManager.default.createDirectory(at: season, withIntermediateDirectories: true)
        let episode = season.appending(path: "Episode S01E01.mp4")
        try await ContractFilm.write(to: episode, minutes: ContractShow.minutes, chapters: [("Opening", 0)])
        try FileManager.default.copyItem(at: episode, to: season.appending(path: "Episode S01E02.mp4"))
        for title in ContractShow.others {
            let folder = media.appending(path: "shows/\(title)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try nfo("tvshow", title: title, year: ContractShow.year, genres: [])
                .write(to: folder.appending(path: "tvshow.nfo"), atomically: true, encoding: .utf8)
        }

        let container = "parallax-jellyfin-contract-\(ProcessInfo.processInfo.processIdentifier)"
        // The container ends itself after half an hour, so a test process that dies leaves none.
        try await run("docker", "run", "-d", "--rm", "--name", container, "-p", "127.0.0.1:0:8096",
                      "-v", "\(media.path(percentEncoded: false)):/media:ro",
                      "--entrypoint", "timeout", image, "1800", "/jellyfin/jellyfin")
        containerToRemove.withLock { $0 = container }
        atexit {
            guard let name = JellyfinServer.containerToRemove.withLock({ $0 }) else { return }
            let remove = Process()
            remove.executableURL = URL(filePath: "/usr/bin/env")
            remove.arguments = ["docker", "rm", "-f", name]
            remove.standardOutput = FileHandle.nullDevice
            remove.standardError = FileHandle.nullDevice
            try? remove.run()
            remove.waitUntilExit()
        }
        let mapping = try await run("docker", "port", container, "8096/tcp")
        guard let port = mapping.split(separator: "\n").first?.split(separator: ":").last.flatMap({ Int($0) }) else {
            throw Unavailable(description: "docker reported no port for Jellyfin: \(mapping)")
        }
        let url = URL(string: "http://127.0.0.1:\(port)")!
        try await waitUntilAnswering(url)
        let token = try await setUp(url)
        try await waitUntilScanned(url, token: token)
        return JellyfinServer(url: url, administratorToken: token)
    }

    /// The metadata file a media manager leaves beside a title.
    private static func nfo(_ kind: String, title: String, year: Int, genres: [String]) -> String {
        "<\(kind)><title>\(title)</title><year>\(year)</year>\(genres.map { "<genre>\($0)</genre>" }.joined())</\(kind)>"
    }

    private static let containerToRemove = Mutex<String?>(nil)

    /// The public info answers while the server is still starting, and the wizard answers 503 until
    /// it is done, so the wizard's own first question is the one to wait on.
    private static func waitUntilAnswering(_ url: URL) async throws {
        for _ in 0 ..< 240 {
            if (try? await send("GET", "/Startup/Configuration", at: url)) != nil { return }
            try await Task.sleep(for: .milliseconds(500))
        }
        throw Unavailable(description: "Jellyfin at \(url) did not start answering")
    }

    /// The startup wizard, then the viewer and the two libraries. Answers the administrator's token.
    private static func setUp(_ url: URL) async throws -> String {
        try await send("POST", "/Startup/Configuration", at: url, json: [
            "UICulture": "en-US", "MetadataCountryCode": "US", "PreferredMetadataLanguage": "en",
        ])
        try await send("GET", "/Startup/User", at: url)
        try await send("POST", "/Startup/User", at: url, json: [
            "Name": administrator.username, "Password": administrator.password,
        ])
        try await send("POST", "/Startup/RemoteAccess", at: url, json: [
            "EnableRemoteAccess": false, "EnableAutomaticPortMapping": false,
        ])
        try await send("POST", "/Startup/Complete", at: url)
        let token = try await signIn(administrator, at: url, device: "contract-admin")
        try await send("POST", "/Users/New", at: url, token: token, json: [
            "Name": viewer.username, "Password": viewer.password,
        ])
        func noProviders(for type: String) -> [String: Any] {
            ["Type": type, "MetadataFetchers": [String](), "ImageFetchers": [String]()]
        }
        try await send("POST", "/Library/VirtualFolders?name=Films&collectionType=movies&paths=%2Fmedia%2Fmovies&refreshLibrary=false",
                       at: url, token: token, json: [
                           "LibraryOptions": [
                               "EnableInternetProviders": false,
                               "MetadataSavers": [String](),
                               "TypeOptions": [noProviders(for: "Movie")],
                               "EnableChapterImageExtraction": true,
                               "ExtractChapterImagesDuringLibraryScan": true,
                           ] as [String: Any],
                       ])
        try await send("POST", "/Library/VirtualFolders?name=Shows&collectionType=tvshows&paths=%2Fmedia%2Fshows&refreshLibrary=false",
                       at: url, token: token, json: [
                           "LibraryOptions": [
                               "EnableInternetProviders": false,
                               "MetadataSavers": [String](),
                               "TypeOptions": ["Series", "Season", "Episode"].map(noProviders),
                           ] as [String: Any],
                       ])
        try await send("POST", "/Library/Refresh", at: url, token: token)
        return token
    }

    /// The scan is done once the film is listed with the runtime its file gives it and its
    /// chapter pictures extracted, every show and the runtime of each episode, and the genres of the
    /// film and the show, which the server lists last.
    private static func waitUntilScanned(_ url: URL, token: String) async throws {
        for _ in 0 ..< 240 {
            let (body, status) = try await send("GET", "/Items?recursive=true&includeItemTypes=Movie&fields=Chapters", at: url, token: token)
            let items = listed(in: body)
            let genres = try await listed(in: send("GET", "/Genres", at: url, token: token).0)
            let shows = try await listed(in: send("GET", "/Items?recursive=true&includeItemTypes=Series", at: url, token: token).0)
            let episodes = try await listed(in: send("GET", "/Items?recursive=true&includeItemTypes=Episode", at: url, token: token).0)
            if status == 200,
               let film = items?.first,
               film["RunTimeTicks"] != nil,
               film["Name"] as? String == ContractFilm.title,
               let chapters = film["Chapters"] as? [[String: Any]],
               chapters.count == ContractFilm.chapters.count,
               chapters.allSatisfy({ ($0["ImageTag"] as? String)?.isEmpty == false }),
               shows?.count == ContractShow.others.count + 1,
               episodes?.filter({ $0["RunTimeTicks"] != nil }).count == ContractShow.episodes,
               genres?.count == Set(ContractFilm.genres + ContractShow.genres).count {
                return
            }
            try await Task.sleep(for: .milliseconds(500))
        }
        throw Unavailable(description: "Jellyfin at \(url) never listed \(ContractFilm.title) with chapter images and its genres, and every show")
    }

    private static func listed(in body: Data) -> [[String: Any]]? {
        (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["Items"] as? [[String: Any]]
    }

    // MARK: - HTTP

    private static func signIn(_ account: Account, at url: URL, device: String) async throws -> String {
        let (body, _) = try await send("POST", "/Users/AuthenticateByName", at: url, device: device, json: [
            "Username": account.username, "Pw": account.password,
        ])
        guard let token = (try JSONSerialization.jsonObject(with: body) as? [String: Any])?["AccessToken"] as? String else {
            throw Unavailable(description: "Jellyfin issued \(account.username) no token")
        }
        return token
    }

    @discardableResult
    private static func send(
        _ method: String, _ path: String, at url: URL, token: String? = nil, device: String = "contract-harness",
        json: [String: Any]? = nil, body: Data? = nil, contentType: String? = nil
    ) async throws -> (Data, Int) {
        var request = URLRequest(url: URL(string: url.absoluteString + path)!)
        request.httpMethod = method
        let credential = token.map { #", Token="\#($0)""# } ?? ""
        request.setValue(
            #"MediaBrowser Client="Parallax Contract", Device="\#(device)", DeviceId="\#(device)", Version="1"\#(credential)"#,
            forHTTPHeaderField: "Authorization"
        )
        if let json {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: json)
        }
        if let body, let contentType {
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        let (body, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200 ..< 300).contains(status) else {
            throw Unavailable(description: "\(method) \(path) answered \(status): \(String(decoding: body, as: UTF8.self))")
        }
        return (body, status)
    }

    @discardableResult
    private static func run(_ arguments: String...) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = URL(filePath: "/usr/bin/env")
            process.arguments = arguments
            var environment = ProcessInfo.processInfo.environment
            environment["PATH"] = "/usr/local/bin:/opt/homebrew/bin:" + (environment["PATH"] ?? "/usr/bin:/bin")
            process.environment = environment
            let output = Pipe()
            let errors = Pipe()
            process.standardOutput = output
            process.standardError = errors
            process.terminationHandler = { finished in
                let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                if finished.terminationStatus == 0 {
                    continuation.resume(returning: text)
                } else {
                    let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                    continuation.resume(throwing: Unavailable(
                        description: "\(arguments.prefix(3).joined(separator: " ")) failed: \(message)"))
                }
            }
            do { try process.run() } catch { continuation.resume(throwing: error) }
        }
    }
}

/// The show of the contract library with episodes, each four minutes long: too short for Jellyfin
/// to keep a resume point in.
enum ContractShow {
    static let title = "Parallax Contract Show"
    static let year = 2002
    static let genres = ["Western"]
    static let episodes = 2
    static let minutes = 4

    /// Shows with no episodes, listed in the order their titles sort as text. Jellyfin sorts them
    /// in another.
    static let others = ["A Fog", "An Eel", "Heat", "The Bell", "arrival"]
}

/// The one film of the contract library: ten minutes of gray H.264, long enough that a position
/// two minutes in is one Jellyfin keeps as a resume point (between 5% and 90%).
enum ContractFilm {
    static let title = "Parallax Contract Reel"
    static let year = 2001
    static let minutes = 10
    static let genres = ["Crime", "Drama"]
    static let chapters: [(name: String, seconds: Int)] = [("Opening", 0), ("Act Two", 300)]

    /// Stored 4:3 with pixels a third wider than they are tall, and so shown 16:9.
    static let width = 240
    static let height = 180
    static let aspectRatio = "16:9"

    struct WriteFailed: Error {}

    static func write(
        to url: URL, minutes: Int = minutes, chapters: [(name: String, seconds: Int)] = chapters
    ) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoPixelAspectRatioKey: [
                AVVideoPixelAspectRatioHorizontalSpacingKey: 4, AVVideoPixelAspectRatioVerticalSpacingKey: 3,
            ]],
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        guard writer.canAdd(input) else { throw WriteFailed() }
        writer.add(input)

        let chapterDescription = try chapterTrackFormatDescription()
        let chapterInput = AVAssetWriterInput(mediaType: .text, outputSettings: nil, sourceFormatHint: chapterDescription)
        chapterInput.expectsMediaDataInRealTime = false
        chapterInput.marksOutputTrackAsEnabled = false
        guard writer.canAdd(chapterInput) else { throw WriteFailed() }
        writer.add(chapterInput)
        input.addTrackAssociation(withTrackOf: chapterInput, type: AVAssetTrack.AssociationType.chapterList.rawValue)

        guard writer.startWriting() else { throw writer.error ?? WriteFailed() }
        writer.startSession(atSourceTime: .zero)

        let totalSeconds = minutes * 60
        let chapterSamples = try chapters.enumerated().map { index, chapter in
            let nextStart = index + 1 < chapters.count ? chapters[index + 1].seconds : totalSeconds
            let duration = max(1, nextStart - chapter.seconds)
            return try chapterSample(
                title: chapter.name,
                start: CMTime(value: CMTimeValue(chapter.seconds), timescale: 1),
                duration: CMTime(value: CMTimeValue(duration), timescale: 1),
                formatDescription: chapterDescription
            )
        }
        let frame = try gray()
        var nextFrame = 0
        var nextChapter = 0
        while nextFrame <= totalSeconds || nextChapter < chapterSamples.count {
            guard writer.status == .writing else { throw writer.error ?? WriteFailed() }
            var progressed = false
            if nextChapter < chapterSamples.count, chapterInput.isReadyForMoreMediaData {
                guard chapterInput.append(chapterSamples[nextChapter]) else { throw writer.error ?? WriteFailed() }
                nextChapter += 1
                if nextChapter == chapterSamples.count { chapterInput.markAsFinished() }
                progressed = true
            }
            if nextFrame <= totalSeconds, input.isReadyForMoreMediaData {
                guard adaptor.append(frame, withPresentationTime: CMTime(value: CMTimeValue(nextFrame), timescale: 1)) else {
                    throw writer.error ?? WriteFailed()
                }
                nextFrame += 1
                if nextFrame > totalSeconds { input.markAsFinished() }
                progressed = true
            }
            if !progressed { try await Task.sleep(for: .milliseconds(1)) }
        }

        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? WriteFailed() }
    }

    /// Minimal ISO/3GPP `tx3g` sample description (`TextSampleEntry` + `ftab`) for MP4 chapter tracks.
    private static func chapterTrackFormatDescription() throws -> CMFormatDescription {
        let desc = Data([
            0x00, 0x00, 0x00, 0x40, // size = 64
            0x74, 0x78, 0x33, 0x67, // 'tx3g'
            0x00, 0x00, 0x00, 0x00, 0x00, 0x00, // reserved
            0x00, 0x01, // dataReferenceIndex = 1
            0x00, 0x00, 0x00, 0x00, // displayFlags
            0x00, 0x00, // horizontal / vertical justification
            0x00, 0x00, 0x00, 0x00, // backgroundColorRGBA
            0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, // defaultTextBox
            0x00, 0x00, 0x00, 0x00, // startChar, endChar
            0x00, 0x01, // fontID = 1
            0x00, // faceStyleFlags
            0x0C, // fontSize = 12
            0xFF, 0xFF, 0xFF, 0xFF, // textColorRGBA
            // 'ftab' FontTableBox (18 bytes)
            0x00, 0x00, 0x00, 0x12, // size = 18
            0x66, 0x74, 0x61, 0x62, // 'ftab'
            0x00, 0x01, // entryCount = 1
            0x00, 0x01, // fontID = 1
            0x05, 0x41, 0x72, 0x69, 0x61, 0x6C, // "Arial"
        ])
        var formatDescription: CMFormatDescription?
        let status = desc.withUnsafeBytes { raw -> OSStatus in
            CMTextFormatDescriptionCreateFromBigEndianTextDescriptionData(
                allocator: kCFAllocatorDefault,
                bigEndianTextDescriptionData: raw.baseAddress!,
                size: raw.count,
                flavor: nil,
                mediaType: kCMMediaType_Text,
                formatDescriptionOut: &formatDescription
            )
        }
        guard status == noErr, let formatDescription else {
            throw JellyfinServer.Unavailable(description: "CMTextFormatDescription failed with status \(status)")
        }
        return formatDescription
    }

    private static func chapterSample(
        title: String, start: CMTime, duration: CMTime, formatDescription: CMFormatDescription
    ) throws -> CMSampleBuffer {
        let utf8 = Array(title.utf8)
        var payload = Data(capacity: 2 + utf8.count)
        let length = UInt16(utf8.count).bigEndian
        withUnsafeBytes(of: length) { payload.append(contentsOf: $0) }
        payload.append(contentsOf: utf8)

        var blockBuffer: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: payload.count,
            blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
            dataLength: payload.count, flags: 0, blockBufferOut: &blockBuffer
        ) == kCMBlockBufferNoErr, let blockBuffer else { throw WriteFailed() }
        let replaceStatus = payload.withUnsafeBytes { raw in
            CMBlockBufferReplaceDataBytes(
                with: raw.baseAddress!, blockBuffer: blockBuffer, offsetIntoDestination: 0, dataLength: payload.count
            )
        }
        guard replaceStatus == kCMBlockBufferNoErr else { throw WriteFailed() }

        var timing = CMSampleTimingInfo(duration: duration, presentationTimeStamp: start, decodeTimeStamp: .invalid)
        var sampleSize = payload.count
        var sampleBuffer: CMSampleBuffer?
        let status = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault, dataBuffer: blockBuffer, formatDescription: formatDescription,
            sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
            sampleSizeEntryCount: 1, sampleSizeArray: &sampleSize, sampleBufferOut: &sampleBuffer
        )
        guard status == noErr, let sampleBuffer else { throw WriteFailed() }
        return sampleBuffer
    }

    /// A small gray JPEG, for the film's primary picture.
    static func poster() throws -> Data {
        guard let context = CGContext(data: nil, width: 40, height: 60, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw WriteFailed() }
        context.setFillColor(gray: 0.5, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 40, height: 60))
        let jpeg = NSMutableData()
        guard let image = context.makeImage(),
              let destination = CGImageDestinationCreateWithData(jpeg, "public.jpeg" as CFString, 1, nil)
        else { throw WriteFailed() }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw WriteFailed() }
        return jpeg as Data
    }

    private static func gray() throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
        guard CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, attributes, &buffer)
            == kCVReturnSuccess, let buffer else { throw WriteFailed() }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { throw WriteFailed() }
        memset(base, 0x80, CVPixelBufferGetBytesPerRow(buffer) * height)
        return buffer
    }
}

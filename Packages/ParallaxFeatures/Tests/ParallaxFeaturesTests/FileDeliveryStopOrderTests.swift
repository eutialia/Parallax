// No end reaches: a request to a film's local URL arriving while its reader is being released. Only AVPlayer requests that URL, and the scenario engine never does, so the case asks for it from inside the reader's close.
import Foundation
import os
import Testing
import ParallaxCore
import ParallaxCoreTestSupport
import ParallaxFileBrowse
import ParallaxPlayback
import ParallaxPlaybackTestSupport
@testable import ParallaxFeatures

@Suite("FileDelivery stop order", .timeLimit(.minutes(1)))
struct FileDeliveryStopOrderTests {

    /// Records how its borrow was ended and runs a test-supplied check at release time.
    private actor FakeReader: RemoteFile {
        private let data: Data
        private var atDrain: (@Sendable () async -> Void)?
        private(set) var releases: [String] = []

        let hadTransportFault = false

        init(data: Data) {
            self.data = data
        }

        func setAtDrain(_ check: @escaping @Sendable () async -> Void) { atDrain = check }

        var fileSize: UInt64 { get async throws { UInt64(data.count) } }

        func read(offset: UInt64, length: Int) async throws -> Data {
            guard offset < UInt64(data.count), length > 0 else { return Data() }
            let start = Int(offset)
            return data.subdata(in: start..<min(start + length, data.count))
        }

        func close() async {
            releases.append("close")
            await atDrain?()
        }

        func markUnreusable() async { releases.append("markUnreusable") }
    }

    private static func fetch(_ url: URL) async -> Bool {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        return (try? await URLSession(configuration: configuration).data(from: url)) != nil
    }

    @Test("stop closes the URL before the reader is released")
    func stopClosesTheURLBeforeReleasingTheReader() async throws {
        let reader = FakeReader(data: AppWorld.mp4Bytes)
        let delivery = try await FileDelivery.start(
            reader: reader, fileName: "clip.mp4", support: .baseline, clock: TestClock())
        #expect(await Self.fetch(delivery.url))

        let servedAtDrain = OSAllocatedUnfairLock<Bool?>(initialState: nil)
        await reader.setAtDrain { [url = delivery.url] in
            let served = await Self.fetch(url)
            servedAtDrain.withLock { $0 = served }
        }

        await delivery.stop()

        #expect(await reader.releases == ["close"])
        #expect(servedAtDrain.withLock { $0 } == false)
    }
}

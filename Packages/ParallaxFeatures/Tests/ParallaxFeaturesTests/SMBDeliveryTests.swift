import Foundation
import os
import Testing
import ParallaxCore
import ParallaxCoreTestSupport
import ParallaxFileBrowse
import ParallaxPlayback
import ParallaxPlaybackTestSupport
@testable import ParallaxFeatures

/// What `SMBDelivery` adds over `MediaDelivery` is who releases the pooled reader, and when.
@Suite("SMBDelivery", .timeLimit(.minutes(1)))
struct SMBDeliveryTests {

    /// Records how its borrow was ended and runs a test-supplied check at release time. With
    /// `hangs` set, its reads never return, cancellation included.
    private actor FakeReader: SMBShareReading {
        private let data: Data
        private let hangs: Bool
        private var atDrain: (@Sendable () async -> Void)?
        private(set) var releases: [String] = []
        let hadTransportFault: Bool

        init(data: Data, hangs: Bool = false, hadTransportFault: Bool = false) {
            self.data = data
            self.hangs = hangs
            self.hadTransportFault = hadTransportFault
        }

        func setAtDrain(_ check: @escaping @Sendable () async -> Void) { atDrain = check }

        var fileSize: UInt64 { get async throws { UInt64(data.count) } }

        func read(offset: UInt64, length: Int) async throws -> Data {
            if hangs { await withUnsafeContinuation { (_: UnsafeContinuation<Void, Never>) in } }
            guard offset < UInt64(data.count), length > 0 else { return Data() }
            let start = Int(offset)
            return data.subdata(in: start..<min(start + length, data.count))
        }

        func disconnect() async {
            releases.append("disconnect")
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
        let delivery = try await SMBDelivery.start(
            reader: reader, fileName: "clip.mp4", support: .baseline, clock: TestClock())
        #expect(await Self.fetch(delivery.url))

        let servedAtDrain = OSAllocatedUnfairLock<Bool?>(initialState: nil)
        await reader.setAtDrain { [url = delivery.url] in
            let served = await Self.fetch(url)
            servedAtDrain.withLock { $0 = served }
        }

        await delivery.stop()

        #expect(await reader.releases == ["disconnect"])
        #expect(servedAtDrain.withLock { $0 } == false)
    }

    @Test("a Matroska file the bridge refuses releases the reader before the reason is thrown")
    func refusedFileReleasesTheReader() async {
        let reader = FakeReader(data: AppWorld.mkvBytes)

        await #expect {
            _ = try await SMBDelivery.start(
                reader: reader, fileName: "clip.mkv", support: .baseline, clock: TestClock())
        } throws: {
            if case Unplayable.refused(.unreadable) = $0 { true } else { false }
        }

        #expect(await reader.releases == ["disconnect"])
    }

    @Test("a reader whose read is stuck past the probe deadline is released without waiting on it, and the failure says whether the link faulted",
          arguments: [false, true])
    func stuckReaderIsReleasedAtTheDeadline(linkFaulted: Bool) async throws {
        let reader = FakeReader(data: AppWorld.mp4Bytes, hangs: true, hadTransportFault: linkFaulted)
        let clock = TestClock()
        let start = Task {
            try await SMBDelivery.start(
                reader: reader, fileName: "clip.mp4", support: .baseline, clock: clock)
        }
        try await clock.waitForSleep(dueIn: .seconds(4))
        clock.advance(by: .seconds(4))

        await #expect { _ = try await start.value } throws: {
            if case SMBDelivery.ProbeFailure.timedOut(let transportFault) = $0 { transportFault == linkFaulted } else { false }
        }
        #expect(await reader.releases == ["disconnect"])
    }
}

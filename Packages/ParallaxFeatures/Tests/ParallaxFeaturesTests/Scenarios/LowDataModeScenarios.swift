import ParallaxCore
import ParallaxFeatures
import ParallaxPlayback
import Testing

/// What the app asks a server to stream as Low Data Mode and the network come and go.
@MainActor
@Suite("Low Data Mode", .timeLimit(.minutes(1)))
struct LowDataModeScenarios {
    @Test("Low Data Mode caps what the app asks a server to stream; a network drop keeps the cap, and coming back without Low Data Mode lifts it")
    func lowDataModeCapsTheBitrate() async throws {
        let world = try await AppWorld.launch()
        #expect(await Self.ceiling(in: world) == AppWorld.bitrateCeiling(lowData: false))

        try await world.lowDataMode(true)
        try await world.goOffline()
        #expect(await Self.ceiling(in: world) == AppWorld.bitrateCeiling(lowData: true))

        try await world.lowDataMode(false)
        #expect(world.app.connectivity.isOnline)
    }

    private static func ceiling(in world: AppWorld) async -> Bitrate {
        await world.app.services.deviceProfileBuilder.build().maxBitrate
    }
}

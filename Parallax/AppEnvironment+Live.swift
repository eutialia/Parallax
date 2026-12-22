import AVFoundation
import Foundation
import UIKit
import ParallaxCore
import ParallaxFeatures
import ParallaxJellyfin
import ParallaxFileBrowse
import ParallaxPlayback

extension AppEnvironment {
    /// Public because it is the app's end: the adapters ParallaxFeatures calls are reached
    /// through it, and the app's tests enter here as `AppModel` does. Its retained log is not
    /// started: the app starts it, once, at launch.
    public static func live() -> AppEnvironment {
        let clock = ContinuousClock()
        let urlSessionConfig = URLSessionConfiguration.default
        // Every subsystem owns its own explicit cache (SnapshotStore for JSON, Nuke DataCache for
        // images, FileThumbnailCache for SMB/WebDAV frames). Disabling URLCache avoids SQLite
        // lookup/write overhead and double disk caching on every API and image request.
        urlSessionConfig.urlCache = nil
        urlSessionConfig.requestCachePolicy = .reloadIgnoringLocalCacheData
        // Raise per-host concurrency above iOS/tvOS's default of 4 so HTTP/1.1 LAN Jellyfin
        // servers don't serialize poster walls and concurrent Home/Library requests.
        urlSessionConfig.httpMaximumConnectionsPerHost = 12
        #if os(tvOS)
        // tvOS's Library/Application Support is read-only (EPERM on mkdir), and Library/Caches/Snapshots
        // collides with the OS's protected app-switcher snapshots folder (EPERM on renameat/open).
        // Nesting under Caches/Parallax puts SnapshotStore at Caches/Parallax/Snapshots/v1/...
        // while keeping iOS's Application Support/Snapshots untouched across upgrades.
        let storageDirectory: URL = .cachesDirectory.appending(path: "Parallax", directoryHint: .isDirectory)
        // Apple TV 4K has tighter Jetsam headroom alongside 4K HDR video decode buffers than iOS.
        let imageMemoryCacheCostLimit = 128 * 1024 * 1024
        #else
        let storageDirectory: URL = .applicationSupportDirectory
        let imageMemoryCacheCostLimit = 256 * 1024 * 1024
        #endif
        return AppEnvironment(
            keychain: Keychain(service: "com.lhdev.parallax"),
            defaults: .standard,
            storageDirectory: storageDirectory,
            cachesDirectory: .cachesDirectory,
            imageMemoryCacheCostLimit: imageMemoryCacheCostLimit,
            urlSessionConfiguration: urlSessionConfig,
            clock: clock,
            now: { Date() },
            reachability: NWPathReachabilityMonitor(),
            capabilityProbe: LiveCapabilityProbe(),
            lanBroadcaster: LANServerDiscovery.broadcast,
            audioSession: LiveAudioSession(),
            smbConnections: .live(clock: clock),
            browseSMBServices: SMBBonjourDiscovery.liveServiceNames,
            // `AVPlayer.eligibleForHDRPlayback` is not KVO-observable; this notification is the
            // supported way to learn it moved.
            hdrEligibilityChanges: {
                AsyncStream { continuation in
                    let relay = Task {
                        for await _ in NotificationCenter.default.notifications(
                            named: AVPlayer.eligibleForHDRPlaybackDidChangeNotification
                        ) {
                            continuation.yield()
                        }
                        continuation.finish()
                    }
                    continuation.onTermination = { _ in relay.cancel() }
                }
            },
            thumbnailer: MediaThumbnailer(),
            makePlaybackEngine: {
                #if os(tvOS)
                AVKitEngine(
                    tuning: .fastStart,
                    clock: clock,
                    prepareDisplay: DisplayCriteriaMatcher.prepare(for:hint:)
                )
                #else
                AVKitEngine(tuning: .fastStart, clock: clock)
                #endif
            },
            makeNowPlaying: { NowPlayingController() },
            clientName: "Parallax",
            deviceName: UIDevice.current.model,
            appVersion: AppInfo.shortVersion,
            appBuild: AppInfo.build,
            launchReveal: {
                #if os(tvOS)
                .homeAndLibraries
                #else
                .home
                #endif
            }(),
            diagnosticsLog: liveDiagnosticsLog(),
            makeDiagnosticsHandoff: { DiagnosticsHandoffServer(payload: $0.payload, fileName: $0.fileName) }
        )
    }

    /// The retained log under Caches, on the clock that keeps running while the device sleeps.
    private static func liveDiagnosticsLog() -> DiagnosticsLog {
        DiagnosticsLog(
            directory: .cachesDirectory.appending(path: "Diagnostics", directoryHint: .isDirectory),
            exportDirectory: FileManager.default.temporaryDirectory,
            defaults: .standard,
            clock: ContinuousClock(),
            now: { Date() }
        )
    }
}

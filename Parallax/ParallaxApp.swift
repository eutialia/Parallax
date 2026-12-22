//
//  ParallaxApp.swift
//  Parallax
//
//  Created by Linghao Hsu on 2026-05-26.
//

import SwiftUI
import os
import ParallaxCore
import ParallaxFeatures
import ParallaxJellyfin
import ParallaxFileBrowse
import ParallaxPlayback
import ParallaxSubtitles

@main
struct ParallaxApp: App {
    // Vends `OrientationController`'s mask to UIKit — the only orientation hook a SwiftUI
    // lifecycle app reaches. iOS only: tvOS has no interface orientation.
    #if !os(tvOS)
    @UIApplicationDelegateAdaptor(OrientationAppDelegate.self) private var orientationDelegate
    #endif

    @State private var app: AppModel
    /// Whether the Subtitles menu is open — drives the floating preview "lights" overlay.
    @State private var subtitlePreview: SubtitlePreviewState = .init()

    init() {
        // FIRST, before dependencies: the retained log has to be open before anything it might want
        // to record runs, and arming `CrashSentinel` early is the difference between a crash during
        // startup leaving a stack behind and leaving nothing.
        let environment = AppEnvironment.live()
        environment.diagnosticsLog.becomeProcessLog()
        environment.diagnosticsLog.start()
        AppDiagnostics.lifecycle.mark("launch")

        Task.detached(priority: .utility) {
            RetiredCaches.prune()
            // Defer subtitle font warm-up (Latin libass registration + Latin metrics) past the
            // initial Home launch burst so it doesn't contend with launch UI, JSON decoding, or
            // hero artwork. `warmUp()` itself runs at `.userInitiated` so it never holds the
            // libass lock at utility priority.
            try? await Task.sleep(for: .seconds(3))
            SubtitleFontBundle.warmUp()
        }

        let app = AppModel(environment: environment)
        _app = State(initialValue: app)
    }

    var body: some Scene {
        WindowGroup {
            appRoot
        }
    }

    private var appRoot: some View {
        RootView()
            .environment(app)
            .environment(app.router)
            .environment(app.playback)
            .environment(app.launchGate)
            .environment(app.subtitlePreferences)
            .environment(subtitlePreview)
            // The subtitle-preview "lights" float above EVERYTHING and fade in while the Subtitles menu
            // is open — only the cue + dim/spotlight float, not the menu itself. Isolated in
            // `SubtitleStageLightsHost` so toggling the preview or editing subtitle styles never
            // invalidates `ParallaxApp.body` or `RootView`.
            #if os(tvOS)
            .overlay {
                SubtitleStageLightsHost(preferences: app.subtitlePreferences, preview: subtitlePreview)
            }
            #else
            .background {
                SubtitleStageLightsHost(preferences: app.subtitlePreferences, preview: subtitlePreview)
            }
            #endif
            // tvOS: measure the true window height here, OUTSIDE the TabView, so a full-bleed hero
            // inside a `.sidebarAdaptable` tab (Home) fills the whole screen instead of its
            // overscan-short tab region (see `\.heroViewportHeight`). No-op on iOS.
            .measuresHeroViewport()
            // Unconditional scene-phase record for the retained log — see the modifier for why the
            // per-screen refresh modifiers can't stand in for it.
            .recordsScenePhaseForDiagnostics(into: app.services.diagnosticsLog)
            .forwardsScenePhase(to: app.lifecycle)
            .task {
                await app.bootstrap()

                #if DEBUG
                // Scripted sign-in for simulator screenshot runs (same family as
                // `-openSettingsTab`): `-uiSignIn <serverURL> <username> [password]`
                // drives the exact SessionManager path the Connect button uses,
                // then re-routes onto the signed-in tabs.
                let args = CommandLine.arguments
                if let i = args.firstIndex(of: "-uiSignIn"),
                   args.indices.contains(i + 2),
                   let serverURL = URL(string: args[i + 1]) {
                    let password = args.indices.contains(i + 3) && !args[i + 3].hasPrefix("-")
                        ? args[i + 3] : ""
                    do {
                        try await app.signIn(server: serverURL, username: args[i + 2], password: password)
                    } catch {
                        ParallaxCore.Log.persistence.error("uiSignIn failed: \(error.localizedDescription)")
                    }
                }

                // Playback Lab: `-playbackLab <config.json path>` runs a scripted,
                // UI-free SMB playback session for autonomous debugging — see
                // PlaybackLabRunner.
                if let labRunner = PlaybackLabRunner.makeIfRequested(
                    services: app.services, playback: app.playback
                ) {
                    await labRunner.run()
                }
                #endif
            }
            // The app-lifetime flows: token rejections, the launch reveal following the route,
            // closing the player on a server switch, reachability, HDR eligibility. Its own `.task` because it
            // never returns; it shares the view's cancellation.
            .task { await app.run() }
    }
}

/// Isolated host for the floating subtitle stage lights so observing `subtitlePreview.isActive`
/// and `subtitlePreferences.style` never re-evaluates `ParallaxApp` or `RootView`.
private struct SubtitleStageLightsHost: View {
    let preferences: SubtitlePreferences
    let preview: SubtitlePreviewState

    var body: some View {
        #if os(tvOS)
        ZStack {
            if preview.isActive {
                LiveSubtitleStageLights(preferences: preferences)
                    .transition(.opacity)
            }
        }
        .animation(.smooth(duration: 0.45), value: preview.isActive)
        #else
        WindowOverlay(isPresented: preview.isActive) {
            LiveSubtitleStageLights(preferences: preferences)
        }
        #endif
    }
}

import ParallaxSubtitles

/// What the app does once behind its first screen.
nonisolated enum LaunchUpkeep {
    static func run() async {
        RetiredCaches.prune()
        // Subtitle fonts (Latin libass registration and metrics) wait until Home has loaded, so they
        // don't contend with launch UI, JSON decoding, or hero artwork. `warmUp()` itself runs at
        // `.userInitiated` so it never holds the libass lock at utility priority.
        try? await Task.sleep(for: .seconds(3))
        SubtitleFontBundle.warmUp()
    }
}

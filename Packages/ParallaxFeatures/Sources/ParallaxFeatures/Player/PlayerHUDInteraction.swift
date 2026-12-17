import Foundation

/// The HUD's track panels, one per chip.
nonisolated public enum PlayerTrackMenuKind: Hashable, Sendable {
    case audio, subtitles, speed
    /// The Episodes shelf's seasons, opened from the word at the end of the tab row.
    case seasons

    /// VoiceOver name for the open panel. The panel has no header row, so its container carries
    /// the menu's name instead — the opening chip is disabled (hence hidden from VoiceOver) while
    /// the panel is up.
    public var accessibilityTitle: String {
        switch self {
        case .audio: "Audio"
        case .subtitles: "Subtitles"
        case .speed: "Playback speed"
        case .seasons: "Season"
        }
    }
}

/// The lists the shelf under the bar holds, one per tab.
nonisolated public enum PlayerShelfTab: Hashable, Sendable, Identifiable {
    case episodes, videos, chapters

    public var id: Self { self }

    /// The tab's one word, which VoiceOver reads too.
    public var title: String {
        switch self {
        case .episodes: "Episodes"
        case .videos: "Videos"
        case .chapters: "Chapters"
        }
    }
}

/// An open panel: which menu, and WHICH OPEN of it. Kind alone is stable across a close/reopen,
/// which is exactly the case that has to produce a new view, so every value mints a fresh token —
/// construction IS the generation bump, with no counter a caller can forget to advance.
nonisolated public struct PlayerPanel: Hashable, Sendable {
    public let kind: PlayerTrackMenuKind
    private let token = UUID()

    init(kind: PlayerTrackMenuKind) { self.kind = kind }
}

/// The menus open inside the mounted HUD: a track panel, the shelf or the debug sheet. One owner — the
/// player surface — so the facts the surface reads (pull-to-dismiss, the idle timer) and the
/// facts the controls draw from are the same storage. The panels die with the controls; whoever
/// unmounts them owns resetting this.
public struct PlayerHUDInteraction: Equatable, Sendable {
    public internal(set) var panel: PlayerPanel?
    /// The open shelf. A chip's panel never opens over it; the seasons panel does.
    public internal(set) var shelf: PlayerShelfTab?
    public internal(set) var debugOpen = false

    init() {}

    /// A panel, the shelf or the debug sheet owns the screen.
    public var menuOpen: Bool { panel != nil || shelf != nil || debugOpen }
}

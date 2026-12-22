import Foundation
import Observation
import ParallaxFileBrowse
import ParallaxJellyfin
import ParallaxCore

/// App-level "play this item now" coordinator. Every play intent — episode taps
/// (Home, Search, a library grid, a season's episode list) and the detail pages'
/// Play buttons — lands here, and ONE root-level host presents the player (see
/// `RootView`): an overlay layer on iOS, a `fullScreenCover` on tvOS. Playback
/// is never tied to a tab's navigation stack, and on iOS the app's live UI stays
/// genuinely underneath the player — that's what the pull-to-dismiss reveals.
@Observable
@MainActor
public final class PlaybackPresenter {
    public struct Request: Identifiable {
        /// Optional resume-time expectation carried when the caller already holds the `Item`
        /// (Home, Hero, Season shelves, Search) so `PlayerViewModel.start(itemID:)` can overlap
        /// `PlaybackInfo` with the `ItemDetail` fetch instead of paying two sequential RTTs.
        public enum ResumeHint: Equatable, Sendable {
            case unknown
            case known(positionTicks: Int64, runtime: Duration?)
        }

        public enum Target {
            /// Detail already in hand (a detail page's Play button) — no refetch.
            /// Carries its Jellyfin `Session`; a file server has none (`.file` below).
            case detail(ItemDetail, Session)
            /// Play by id — the player resolves it under its loading veil. Carries
            /// the Jellyfin `Session` it resolves against and the restart intent: true for the
            /// tile menu's "Play from Beginning", which skips any saved resume position.
            case itemID(ItemID, Session, fromBeginning: Bool, resumeHint: ResumeHint = .unknown)
            /// Play a browsed file-server file — the player resolves the `FilePlaybackItem`
            /// (Keychain + sidecar subs) under its loading veil, no `Session` involved.
            /// `folder`, the browsed folder it was picked in, gives the player the videos around it
            /// and lets sidecar subtitle discovery run on that folder's listing instead of listing
            /// it again. No restart intent: file servers track no server-side resume state.
            case file(Item, FileServerRef, folder: FileBrowsePath? = nil)
        }

        public let id = UUID()
        public let target: Target

        /// The Jellyfin session this plays from; nil for a share film.
        public var session: Session? {
            switch target {
            case .detail(_, let session), .itemID(_, let session, _, _): session
            case .file: nil
            }
        }
    }

    public private(set) var request: Request?

    /// The presented session's exit hand-off (`PlayerViewModel.beginExit`), registered by
    /// `AppModel.runPlayer` for its request and consumed by the `dismiss()` that clears it, so a
    /// session that resumes late can't hand its exit to a newer player.
    ///
    /// Not every dismissal goes through the player's own close button: the tvOS cover
    /// dismisses itself through its item binding, a server switch closes the player from
    /// `AppModel`, and the debug lab dismisses from a script. Those paths used to drop
    /// straight into the slide-out with the engine still running, so audio played on for
    /// the whole animation: exactly the bug `beginExit()` fixes for the close button.
    /// Routing the hand-off through here means the presenter is the one place that has to
    /// know.
    ///
    /// Weak-captured at the registration site: the presenter outlives every session.
    /// `@ObservationIgnored` because it is a wire, not state; no view reads it.
    @ObservationIgnored private var exitHandler: (@MainActor () -> Void)?

    /// Registers `handler` as the exit of the request `requestID`. Ignored unless that request is
    /// the one presented.
    public func setExitHandler(for requestID: Request.ID, _ handler: @escaping @MainActor () -> Void) {
        guard request?.id == requestID else { return }
        exitHandler = handler
    }

    /// The presented request, once its player has logically settled (ready to play & pull).
    private var settledRequest: Request.ID?

    /// The presented request, once its present animation has been removed (0 pt offset remaining)
    /// so the opaque player physically covers 100% of the screen beneath it.
    private var coveredRequest: Request.ID?

    /// What the newest session does once its player has arrived (`AppModel.runPlayer` registers
    /// it). Weak-captured there, so one left behind by a closed player is inert.
    @ObservationIgnored private var settleHandler: (@MainActor () -> Void)?

    /// True once the presented player has logically settled: its video may start, and the surface
    /// can be pulled.
    public var isPresentationSettled: Bool { settledRequest != nil }

    /// True once the presented player's entrance animation has been removed (no remaining spring
    /// tail uncovering the screen beneath it). Used for work that must wait until the slide-in is
    /// physically finished (attaching PiP, hiding the underlying tab host).
    public var isPresentationFullyCovered: Bool { coveredRequest != nil }

    /// True while an interactive iOS pull-to-dismiss drag (or its spring-back tail) is uncovering
    /// the browse UI underneath.
    private var isPullDragging = false

    /// True ONLY while the opaque player completely covers the browse UI underneath (entrance
    /// animation removed, not being pulled down or springing back, and not sliding out). Ambient
    /// animations and the underlying tab host pause/hide on this so they neither burn GPU behind
    /// an opaque surface nor flash/freeze while uncovered during present, pull, or dismiss.
    public var isPlayerCoveringScreen: Bool { isPresentationFullyCovered && !isPullDragging }

    /// Reports whether the iOS overlay host is interactively dragged or springing back (revealing
    /// the UI beneath).
    public func setPullDragging(_ dragging: Bool) {
        isPullDragging = dragging
    }

    /// The host's present motion for `requestID` has logically settled. Counted once, and only for
    /// the request presented: a present that a dismissal retargeted still reports its landing, by
    /// then to no player or to the next one's.
    public func presentationSettled(for requestID: Request.ID) {
        guard request?.id == requestID, settledRequest != requestID else { return }
        settledRequest = requestID
        settleHandler?()
    }

    /// The host's present motion for `requestID` has been removed (0 pt remaining). Counted once,
    /// and only for the request presented.
    public func presentationCoveredScreen(for requestID: Request.ID) {
        guard request?.id == requestID, coveredRequest != requestID else { return }
        coveredRequest = requestID
    }

    /// Runs `handler` once the player for `requestID` has finished arriving, now when it
    /// already has.
    func whenPresentationSettles(for requestID: Request.ID, _ handler: @escaping @MainActor () -> Void) {
        if settledRequest == requestID { handler() } else { settleHandler = handler }
    }

    /// True while the player owns the screen — presented OR still sliding out during the
    /// teardown grace. The iOS overlay leaves the live UI mounted and tappable underneath
    /// for the whole slide-out (see `isTearingDown`), so anything that must stay inert
    /// beneath the player (e.g. RootView disabling the tab host so the iPad sidebar
    /// gesture can't steal taps) has to gate on THIS, not the raw `request` — which clears
    /// the instant dismiss begins, re-arming those gestures mid-dismissal.
    public var isPlayerPresent: Bool { request != nil || isTearingDown }

    /// True while a dismissed player's removal transition is still on screen.
    /// On iOS the outgoing PlayerView stays mounted for the whole slide-out, and the
    /// live UI underneath is already tappable — so without this latch a play() in that
    /// window would slide a second player in over the outgoing one. The audio session
    /// is `deviceHolds`' business, not this latch's.
    private var isTearingDown = false

    /// A play that arrived during the teardown grace or while a closed session still holds the
    /// device. The underlying UI is already live while the old player slides out, so a tap there
    /// is a deliberate next pick, not a stray touch — dropping it read as a dead button. Held
    /// (latest wins) and presented once the grace expires and the device is free.
    private var pendingRequest: Request?

    /// Sessions whose engines are still draining or whose audio session is still active. The next
    /// player activates that same audio session, so a pick opens only once this is empty: an
    /// engine teardown has no fixed length, and a deactivation landing
    /// after the next activation silences the new player.
    private var deviceHolds: Set<DeviceHold> = []

    /// Latch hold: the host's dismiss spring (0.45s) plus headroom, so the next player never
    /// slides in over the outgoing one. The device itself is `deviceHolds`'s. Pure state
    /// here: the present/dismiss ANIMATION is `PlayerPresentationHost`'s
    /// business — this class never knows how the player moves.
    private static let teardownGrace: Duration = .milliseconds(600)
    private let clock: any Clock<Duration>

    public init(clock: any Clock<Duration>) {
        self.clock = clock
    }

    /// `fromBeginning` defaults false so every existing tap-to-resume call site is
    /// unaffected — only the context menu's "Play from Beginning" (Task 4) passes true.
    public func play(
        _ itemID: ItemID,
        in session: Session,
        fromBeginning: Bool = false,
        resumeHint: Request.ResumeHint = .unknown
    ) {
        present(.init(target: .itemID(itemID, session, fromBeginning: fromBeginning, resumeHint: resumeHint)))
    }

    /// Play a Jellyfin `Item` already in hand from a browse/Home/Hero/Search tile, carrying its
    /// known resume state so detail fetch and `PlaybackInfo` run in parallel.
    public func play(_ item: Item, in session: Session, fromBeginning: Bool = false) {
        let hint: Request.ResumeHint = switch item {
        case .movie(let m): .known(positionTicks: m.userData.playbackPositionTicks, runtime: m.runtime)
        case .episode(let e): .known(positionTicks: e.userData.playbackPositionTicks, runtime: e.runtime)
        case .series: .unknown
        }
        play(item.id, in: session, fromBeginning: fromBeginning, resumeHint: hint)
    }

    /// Play a Jellyfin `Episode` already in hand from a season shelf, overlapping detail fetch and
    /// `PlaybackInfo`.
    public func play(_ episode: Episode, in session: Session, fromBeginning: Bool = false) {
        play(
            episode.id,
            in: session,
            fromBeginning: fromBeginning,
            resumeHint: .known(positionTicks: episode.userData.playbackPositionTicks, runtime: episode.runtime)
        )
    }

    /// Play an already-loaded detail (e.g. the movie detail's Play button), from its saved
    /// position.
    public func play(_ detail: ItemDetail, in session: Session) {
        present(.init(target: .detail(detail, session)))
    }

    /// Play a browsed file-server file. The player resolves the `FilePlaybackItem` under its
    /// loading veil (via `AppServices.filePlaybackResolver`), so a resolution
    /// failure lands on the failure scrim like the Jellyfin id path.
    public func playFile(_ item: Item, ref: FileServerRef, folder: FileBrowsePath? = nil) {
        present(.init(target: .file(item, ref, folder: folder)))
    }

    /// One player session's claim on the engines and the audio session.
    struct DeviceHold: Hashable {
        private let id = UUID()
    }

    /// A session holds the engines and the audio session from here until `releaseDevice(_:)`.
    func holdDevice() -> DeviceHold {
        let hold = DeviceHold()
        deviceHolds.insert(hold)
        return hold
    }

    /// The session has drained its engines and released audio. Repeat calls are no-ops, so a
    /// session can release early and again when it returns.
    func releaseDevice(_ hold: DeviceHold) {
        guard deviceHolds.remove(hold) != nil else { return }
        presentPendingIfSettled()
    }

    public func dismiss() {
        guard request != nil else { return }
        // Fence + end audio BEFORE the request clears: clearing it is what starts the
        // slide-out, and audio must already be gone by then. Consumed here so a second
        // dismiss (the tvOS cover's binding firing after the close button's) can't call
        // into a session that's already handed off (`beginExit()` is idempotent anyway).
        exitHandler?()
        exitHandler = nil
        settledRequest = nil
        coveredRequest = nil
        isPullDragging = false
        request = nil
        isTearingDown = true
        Task { [weak self, clock] in
            try? await clock.sleep(for: Self.teardownGrace)
            guard let self else { return }
            self.isTearingDown = false
            self.presentPendingIfSettled()
        }
    }

    private func presentPendingIfSettled() {
        guard !isTearingDown, deviceHolds.isEmpty, let pending = pendingRequest else { return }
        pendingRequest = nil
        present(pending)
    }

    private func present(_ new: Request) {
        // Ignore a play() while a player is already presented — a fresh
        // Request.id would tear it down and re-present (flicker + duplicate
        // stop). That can only come from a tap race; drop it, like the old
        // cover dropped mid-dismissal touches.
        guard request == nil else { return }
        // During the slide-out, or while a closed session still drains: mounting a second
        // player now would have its audio killed by the first one's deactivate(). Hold the
        // pick and present it once both are over.
        guard !isTearingDown, deviceHolds.isEmpty else {
            pendingRequest = new
            return
        }
        request = new
    }
}

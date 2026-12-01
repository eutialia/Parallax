import ParallaxCoreTestSupport
import Testing
@testable import ParallaxFeatures

/// The remote HUD's reducer and the shell's pending click step, over every state, every event,
/// the bar's ends and lengths a click step overshoots or that never resolved.
@MainActor
@Suite("Remote HUD reducer")
struct PlayerHUDProperties {
    private static let cases = 3000
    private static let step = PlayerHUDTuning.clickStepSeconds

    private static let states: [PlayerHUDState] = [
        .floor, .clickSeek, .fullHUD, .swipeScrub(chrome: false), .swipeScrub(chrome: true),
    ]

    private static func shown(_ random: inout SeededGenerator) -> Double {
        switch Int.random(in: 0..<6, using: &random) {
        case 0: 0
        case 1: 1
        case 2: Double.random(in: 0...0.01, using: &random)
        case 3: Double.random(in: 0.99...1, using: &random)
        default: Double.random(in: 0...1, using: &random)
        }
    }

    /// Lengths a step fits in, a step overshoots, and ones that never resolved.
    private static func known(_ random: inout SeededGenerator) -> Double {
        switch Int.random(in: 0..<4, using: &random) {
        case 0: Double.random(in: 0.001...step, using: &random)
        case 1: Double.random(in: step...(3 * step), using: &random)
        case 2: Double.random(in: 60...20_000, using: &random)
        default: [1, 100, 10_200].randomElement(using: &random)!
        }
    }

    private static func unknown(_ random: inout SeededGenerator) -> Double {
        [.nan, 0, -0.0, -1, -.infinity].randomElement(using: &random)!
    }

    private static func delta(_ random: inout SeededGenerator) -> Double {
        switch Int.random(in: 0..<5, using: &random) {
        case 0: 0
        case 1: [1e-9, -1e-9, 1, -1, 2, -2].randomElement(using: &random)!
        default: Double.random(in: -1.2...1.2, using: &random)
        }
    }

    private static func event(_ random: inout SeededGenerator) -> RemoteEvent {
        switch Int.random(in: 0..<10, using: &random) {
        case 0, 1: .swipeHorizontal(deltaProgress: delta(&random))
        case 2: .swipeVertical
        case 3: .click(.left)
        case 4: .click(.right)
        case 5: .click([.up, .down].randomElement(using: &random)!)
        case 6: .select
        case 7: .menu
        case 8: .playPause
        default: .idle
        }
    }

    private static func clamped(_ value: Double) -> Double { min(max(value, 0), 1) }

    private static func reduced(_ random: inout SeededGenerator, duration: Double)
        -> (PlayerHUDState, RemoteEvent, Double, PlayerHUDState, [PlayerEffect]) {
        let state = states.randomElement(using: &random)!
        let event = event(&random)
        let shown = shown(&random)
        let (next, effects) = reduce(state, event, ReduceContext(shownProgress: shown, durationSeconds: duration))
        return (state, event, shown, next, effects)
    }

    @Test("with no known length a swipe and a left or right click change nothing, in every state")
    func noLengthNoSeek() {
        var random = SeededGenerator(seed: 0x6E6F_6C65)
        for _ in 0..<Self.cases {
            let duration = Self.unknown(&random)
            let (state, event, _, next, effects) = Self.reduced(&random, duration: duration)
            switch event {
            case .swipeHorizontal, .click(.left), .click(.right):
                #expect(next == state, "\(state) \(event) \(duration)")
                #expect(effects.isEmpty, "\(state) \(event) \(duration)")
            default:
                let known = reduce(state, event, ReduceContext(shownProgress: 0.5, durationSeconds: 100))
                #expect(next == known.0, "\(state) \(event) \(duration)")
            }
        }
    }

    @Test("a preview stays on the track and lands where the swipe or the step points; a commit seeks to what the bar shows")
    func previewsAndSeeksFollowTheBar() {
        var random = SeededGenerator(seed: 0x7072_6576)
        for _ in 0..<Self.cases {
            let duration = Self.known(&random)
            let (state, event, shown, _, effects) = Self.reduced(&random, duration: duration)
            let context: Comment = "\(state) \(event) shown \(shown) of \(duration)"
            let previews = effects.compactMap { if case .preview(let p) = $0 { p } else { nil } }
            let seeks = effects.compactMap { if case .seek(let p) = $0 { p } else { nil } }

            switch event {
            case .swipeHorizontal(let delta):
                #expect(previews == [Self.clamped(shown + delta)], context)
            case .click(.left) where state != .swipeScrub(chrome: false) && state != .swipeScrub(chrome: true):
                #expect(previews == [Self.clamped(shown - Self.step / duration)], context)
            case .click(.right) where state != .swipeScrub(chrome: false) && state != .swipeScrub(chrome: true):
                #expect(previews == [Self.clamped(shown + Self.step / duration)], context)
            default:
                #expect(previews.isEmpty, context)
            }
            #expect(previews.allSatisfy { (0...1).contains($0) }, context)
            #expect(seeks.allSatisfy { $0 == shown }, context)
        }
    }

    @Test("a swipe holds the frame only as it starts a scrub, and the scrub keeps to the surface it began on")
    func aSwipeStartsAScrubOnItsSurface() {
        var random = SeededGenerator(seed: 0x7377_6970)
        for _ in 0..<Self.cases {
            let (state, event, _, next, effects) = Self.reduced(&random, duration: Self.known(&random))
            let context: Comment = "\(state) \(event)"
            guard case .swipeHorizontal = event else {
                #expect(!effects.contains(.holdStillFrame), context)
                if next.isAnalogScrub { Issue.record("\(context) scrubbed with no swipe") }
                continue
            }
            #expect(next == .swipeScrub(chrome: state.chromeUp), context)
            #expect(effects.filter { $0 == .holdStillFrame }.count == (state.isAnalogScrub ? 0 : 1), context)
        }
    }

    @Test("every way out of a swipe scrub ends the hold exactly once: Back cancels, anything else commits, and Play/Pause also toggles after the commit")
    func everyExitFromAScrubEndsTheHold() {
        var random = SeededGenerator(seed: 0x6578_6974)
        for _ in 0..<Self.cases {
            let chrome = Bool.random(using: &random)
            let event = Self.event(&random)
            let shown = Self.shown(&random)
            let (next, effects) = reduce(.swipeScrub(chrome: chrome), event,
                                         ReduceContext(shownProgress: shown, durationSeconds: Self.known(&random)))
            let home: PlayerHUDState = chrome ? .fullHUD : .floor
            let context: Comment = "chrome \(chrome) \(event)"
            switch event {
            case .swipeHorizontal:
                continue
            case .menu:
                #expect(next == home, context)
                #expect(effects == [.cancelPreview, .releaseHold], context)
            case .playPause:
                #expect(next == home, context)
                #expect(effects == [.seek(progress: shown), .togglePlayPause], context)
            case .select, .idle:
                #expect(next == home, context)
                #expect(effects == [.seek(progress: shown)], context)
            case .swipeVertical, .click:
                #expect(next == .fullHUD, context)
                #expect(effects == [.seek(progress: shown)], context)
            }
        }
    }

    @Test("over any run of presses the picture is held exactly while a swipe scrub is up, and never twice")
    func theHoldMatchesTheScrub() {
        var random = SeededGenerator(seed: 0x686F_6C64)
        for run in 0..<Self.cases {
            var state = Self.states.randomElement(using: &random)!
            var held = state.isAnalogScrub
            let duration = Self.known(&random)
            for _ in 0..<Int.random(in: 1...20, using: &random) {
                let event = Self.event(&random)
                let (next, effects) = reduce(state, event, ReduceContext(shownProgress: Self.shown(&random),
                                                                         durationSeconds: duration))
                for effect in effects {
                    switch effect {
                    case .holdStillFrame:
                        #expect(!held, "run \(run): \(state) \(event) held twice")
                        held = true
                    case .seek, .releaseHold:
                        #expect(held, "run \(run): \(state) \(event) ended a hold nothing took")
                        held = false
                    case .preview, .cancelPreview, .togglePlayPause, .exit:
                        break
                    }
                }
                state = next
                #expect(held == state.isAnalogScrub, "run \(run): \(event) left \(state) with held \(held)")
            }
        }
    }

    @Test("off a scrub, up, down and a vertical swipe lift the chrome and do nothing else; Select under the chrome does nothing")
    func revealsLiftTheChrome() {
        var random = SeededGenerator(seed: 0x7570_7570)
        for _ in 0..<Self.cases {
            let state = [PlayerHUDState.floor, .clickSeek, .fullHUD].randomElement(using: &random)!
            let event = [RemoteEvent.swipeVertical, .click(.up), .click(.down)].randomElement(using: &random)!
            let duration = Bool.random(using: &random) ? Self.known(&random) : Self.unknown(&random)
            let context = ReduceContext(shownProgress: Self.shown(&random), durationSeconds: duration)
            let (next, effects) = reduce(state, event, context)
            #expect(next == .fullHUD, "\(state) \(event)")
            #expect(effects.isEmpty, "\(state) \(event)")
            let select = reduce(.fullHUD, .select, context)
            #expect(select.0 == .fullHUD)
            #expect(select.1.isEmpty)
        }
    }

    @Test("Play/Pause toggles in every state and Select toggles off the chrome and off a scrub; nothing else toggles")
    func whatToggles() {
        var random = SeededGenerator(seed: 0x746F_6767)
        for _ in 0..<Self.cases {
            let duration = Bool.random(using: &random) ? Self.known(&random) : Self.unknown(&random)
            let (state, event, _, _, effects) = Self.reduced(&random, duration: duration)
            let toggles = event == .playPause || (event == .select && (state == .floor || state == .clickSeek))
            #expect(effects.filter { $0 == .togglePlayPause }.count == (toggles ? 1 : 0), "\(state) \(event)")
        }
    }

    @Test("only Back on the clean floor leaves the player; Back and idle fold a click seek or the chrome to the floor")
    func whatExitsAndWhatFolds() {
        var random = SeededGenerator(seed: 0x6261_636B)
        for _ in 0..<Self.cases {
            let duration = Bool.random(using: &random) ? Self.known(&random) : Self.unknown(&random)
            let (state, event, _, next, effects) = Self.reduced(&random, duration: duration)
            let context: Comment = "\(state) \(event)"
            #expect(effects.contains(.exit) == (state == .floor && event == .menu), context)
            switch (state, event) {
            case (.floor, .menu):
                #expect(next == .floor, context)
                #expect(effects == [.exit], context)
            case (.floor, .idle), (.clickSeek, .menu), (.clickSeek, .idle), (.fullHUD, .menu), (.fullHUD, .idle):
                #expect(next == .floor, context)
                #expect(effects.isEmpty, context)
            default:
                break
            }
        }
    }

    @Test("a left or right click steps a click seek from the floor and stays on the chrome's scrubber; Select or Play/Pause ends a click seek on the floor")
    func clickStepsKeepTheirSurface() {
        var random = SeededGenerator(seed: 0x636C_6963)
        for _ in 0..<Self.cases {
            let (state, event, _, next, _) = Self.reduced(&random, duration: Self.known(&random))
            let context: Comment = "\(state) \(event)"
            switch (state, event) {
            case (.floor, .click(.left)), (.floor, .click(.right)), (.clickSeek, .click(.left)), (.clickSeek, .click(.right)):
                #expect(next == .clickSeek, context)
            case (.fullHUD, .click(.left)), (.fullHUD, .click(.right)), (.fullHUD, .playPause):
                #expect(next == .fullHUD, context)
            case (.floor, .select), (.floor, .playPause), (.clickSeek, .select), (.clickSeek, .playPause):
                #expect(next == .floor, context)
            default:
                break
            }
        }
    }

    @Test("the floor's lone bar never shows with the chrome, always shows under a dimmed video, and on the bare floor only for a landing out from under the reload cover")
    func theFloorBarAndTheChrome() {
        for state in Self.states {
            for landing in [false, true] {
                for loading in [false, true] {
                    let shows = state.showsFloorScrubBar(landing: landing, loading: loading)
                    let context: Comment = "\(state) landing \(landing) loading \(loading)"
                    if state.chromeUp { #expect(!shows, context) }
                    if state.dimsVideo { #expect(shows && !state.chromeUp, context) }
                    if state == .floor { #expect(shows == (landing && !loading), context) }
                    for flight in [false, true] {
                        let springs = state.animatesDiscreteStep(flightAlive: flight)
                        #expect(!springs || (flight && !state.isAnalogScrub), context)
                    }
                }
            }
        }
    }

    // MARK: The pending click step

    private static func pressContext(_ random: inout SeededGenerator, pending: Bool) -> PlayerTVHUDContext {
        PlayerTVHUDContext(shownProgress: shown(&random), durationSeconds: known(&random),
                           acceptsPlaybackCommands: true, isPlaying: true, segmentPromptShowing: false,
                           hasPendingSeek: pending)
    }

    @Test("a step's one commit is armed with the step's target, dropped by a swipe that takes over, landed by a fold to the floor or Select on the chrome's scrubber, and kept while the steps go on")
    func thePendingStep() {
        var random = SeededGenerator(seed: 0x7374_6570)
        for run in 0..<Self.cases {
            var hud = PlayerTVHUD()
            _ = hud.acceptanceChanged(to: true)
            var pending = false
            for _ in 0..<Int.random(in: 1...20, using: &random) {
                let before = hud.state
                let event = Self.event(&random)
                let effects = hud.send(event, Self.pressContext(&random, pending: pending))
                let next = hud.state
                let context: Comment = "run \(run): \(before) \(event) → \(next), pending \(pending): \(effects)"
                let dropped = effects.contains(.dropPendingSeek), flushed = effects.contains(.flushPendingSeek)
                let batch = effects.flatMap { effect -> [PlayerEffect] in if case .player(let batch) = effect { batch } else { [] } }
                let previews = batch.compactMap { if case .preview(let p) = $0 { p } else { nil } }
                let armed = effects.compactMap { if case .scheduleClickSeek(let p) = $0 { p } else { nil } }

                #expect(!(dropped && flushed), context)
                #expect(armed == (next.isAnalogScrub ? [] : previews), context)
                #expect(effects.last == .restartIdleTimer, context)
                if pending {
                    let landsNow = next == .floor || (next == .fullHUD && event == .select)
                    #expect(dropped == next.isAnalogScrub, context)
                    #expect(flushed == landsNow, context)
                } else {
                    #expect(!dropped && !flushed, context)
                }
                if dropped || flushed { pending = false }
                if !armed.isEmpty { pending = true }
                if pending, next == .floor { Issue.record("\(context): a step outlived the fold") }
            }
        }
    }
}

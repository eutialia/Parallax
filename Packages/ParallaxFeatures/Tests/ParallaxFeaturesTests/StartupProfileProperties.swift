import ParallaxCoreTestSupport
import ParallaxPlayback
import Testing
@testable import ParallaxFeatures

@Suite("Which startup profile a stored value picks")
struct StartupProfileProperties {
    @Test("every profile reads back as itself from the value it is stored as")
    func profilesRoundTrip() {
        for profile in StartupProfile.allCases {
            #expect(StartupProfile.stored(profile.rawValue) == profile)
        }
    }

    @Test("the profile picked in the player's debug overlay is the one every later player buffers with")
    @MainActor
    func pickedProfileIsKept() {
        let defaults = InMemoryDefaults()
        #expect(StartupTuningStore(defaults: defaults).selected.tuning == StartupTuning(preferredForwardBufferSeconds: 3))
        for profile in StartupProfile.allCases {
            StartupTuningStore(defaults: defaults).selected = profile
            #expect(StartupTuningStore(defaults: defaults).selected == profile)
        }
        #expect(StartupProfile.system.tuning == .systemDefault)
        #expect(StartupProfile.fastStart.tuning == StartupTuning(preferredForwardBufferSeconds: 3))
    }

    @Test("nothing stored, the deleted Eager profile, or any value that names no profile reads Fast Start")
    func anythingElseReadsFastStart() {
        var random = SeededGenerator(seed: 0x7374_6172)
        let names = Set(StartupProfile.allCases.map(\.rawValue))
        let alphabet = Array("abcdefghijklmnopqrstuvwxyzASFT_. ")
        let generated = (0..<500).map { _ in
            String((0..<Int.random(in: 0...14, using: &random)).map { _ in alphabet.randomElement(using: &random)! })
        }
        let values: [String?] = [nil, "", "fastStartEager", "FastStart", "system "] + generated
        for value in values where value.map({ !names.contains($0) }) ?? true {
            #expect(StartupProfile.stored(value) == .fastStart, "\(String(describing: value))")
        }
    }
}

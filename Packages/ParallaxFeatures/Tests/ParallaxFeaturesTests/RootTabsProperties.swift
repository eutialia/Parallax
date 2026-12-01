import ParallaxCore
import ParallaxCoreTestSupport
import ParallaxFeatures
import ParallaxJellyfin
import Testing

@Suite("Where a root's tab lands when its libraries change")
struct RootTabsProperties {
    private static let cases = 2_000

    private static let libraries: [LibraryEntry] = ["nas.local", "attic.local"].flatMap { host in
        ["Films", "Shows", "Anime"].map { share in
            LibraryEntry(
                source: .fileServer(makeSMBRef(makeSMBServerData(host: host, shares: [share]))),
                collection: MediaCollection(id: CollectionID(rawValue: share), name: share, collectionType: .movies, primaryTag: nil)
            )
        }
    }

    private static let fixedTabs: [AppTab] = [.home, .library, .search, .settings, .favorites]

    @Test("a library tab whose library left the list lands on Home, and every other tab stays where it is")
    func staleLibraryTabLandsOnHome() {
        var random = SeededGenerator(seed: 0x7461_6273)
        for _ in 0..<Self.cases {
            let entries = Self.libraries.filter { _ in Bool.random(using: &random) }
            let tab = Bool.random(using: &random)
                ? AppTab.collection(Self.libraries.randomElement(using: &random)!.id)
                : Self.fixedTabs.randomElement(using: &random)!

            let snapped = tab.snappedIfStale(against: entries)

            if case .collection(let ref) = tab, !entries.contains(where: { $0.id == ref }) {
                #expect(snapped == .home, "\(tab) against \(entries.map(\.id))")
            } else {
                #expect(snapped == tab, "\(tab) against \(entries.map(\.id))")
            }
            #expect(snapped.snappedIfStale(against: entries) == snapped)
        }
    }
}

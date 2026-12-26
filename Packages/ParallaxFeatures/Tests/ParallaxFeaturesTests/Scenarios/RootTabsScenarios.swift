import ParallaxCore
import ParallaxFeatures
import ParallaxJellyfinTestSupport
import Testing

/// The tabs each navigation root offers, and where its selection lands as libraries and layouts change.
@MainActor
@Suite("Root tabs", .timeLimit(.minutes(1)))
struct RootTabsScenarios {
    @Test("an iPhone offers Library, Favorites and Settings, an iPad sidebar Favorites and the library sections, Apple TV both Favorites and Settings, and Search and Favorites need a Jellyfin server")
    func tabsPerLayout() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
        let mixed = try await AppWorld.launch(signedIn: [(den, "ana")], savedSMB: [(AppWorld.smbServer, "hunter2")])
        try await mixed.openHome()

        #expect(Self.titles(mixed.app.rootTabs(layout: .compact)) == ["Home", "Library", "Search", "Favorites", "Settings"])
        #expect([.compact, .sidebar].map { mixed.app.rootTabs(layout: $0).pinsFavoritesInTabBar } == [true, false])
        #expect(Self.titles(mixed.app.rootTabs(layout: .sidebar)) == ["Home", "Search", "Favorites"])
        #expect(Self.titles(mixed.app.rootTabs(layout: .tv)) == ["Home", "Search", "Favorites", "Settings"])
        #expect([.compact, .sidebar, .tv].map { mixed.app.rootTabs(layout: $0).showsLibrarySections } == [false, true, true])

        let smbOnly = try await AppWorld.launch(savedSMB: [(AppWorld.smbServer, "hunter2")])
        try await smbOnly.openHome()
        #expect(Self.titles(smbOnly.app.rootTabs(layout: .compact)) == ["Home", "Library", "Settings"])
        #expect(Self.titles(smbOnly.app.rootTabs(layout: .tv)) == ["Home", "Settings"])
    }

    @Test("a library or Favorites opened from the sidebar is the one the collapsed tab bar keeps, a hidden library's tab falls back to Home, and crossing layouts lands on a tab the new layout has")
    func selectionFollowsLibrariesAndLayout() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films").library("Shows", of: .shows)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        try await world.openHome()
        let entries = world.app.libraries.groups.allEntries
        let films = AppTab.collection(try #require(entries.first { $0.collection.name == "Films" }).id)
        let shows = AppTab.collection(try #require(entries.first { $0.collection.name == "Shows" }).id)

        var selection = RootTabSelection()
        selection.select(films)
        selection.select(.home)
        #expect(selection.showsInTabBar(films))
        selection.select(shows)
        #expect(!selection.showsInTabBar(films))
        #expect(selection.showsInTabBar(shows))

        let picker = VisibleLibrariesModel(session: try await world.session(on: den), app: world.app)
        await picker.load()
        await picker.toggle(try #require(picker.rows.last).collection)
        try await world.until { world.sidebar == [AppWorld.SidebarSection(title: "Libraries", libraries: ["Films"])] }
        selection.snapIfStale(against: world.app.libraries.groups.allEntries, tabs: world.app.rootTabs(layout: .sidebar))
        #expect(selection.selected == .home)

        selection.select(films)
        selection.crossLayout(toSidebar: false)
        #expect(selection.selected == .library)
        selection.select(.settings)
        selection.crossLayout(toSidebar: true)
        #expect(selection.selected == .home)

        selection.select(.favorites)
        selection.select(.search)
        #expect(selection.showsInTabBar(.favorites))
        selection.crossLayout(toSidebar: false)
        #expect(selection.selected == .search)
        selection.select(.favorites)
        selection.crossLayout(toSidebar: false)
        #expect(selection.selected == .favorites)
    }

    @Test("signing out of the last Jellyfin server beside a file server takes me from Favorites or Search to Home", arguments: [AppTab.favorites, .search])
    func lastJellyfinSignOutLeavesItsTabs(tab: AppTab) async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Films")
        let world = try await AppWorld.launch(signedIn: [(den, "ana")], savedSMB: [(AppWorld.smbServer, "hunter2")])
        try await world.openHome()
        var selection = RootTabSelection()
        selection.select(tab)
        let before = world.app.rootTabs(layout: .sidebar)
        selection.snapIfStale(against: world.app.libraries.groups.allEntries, tabs: before)
        #expect(selection.selected == tab)

        let settings = SettingsViewModel(app: world.app)
        await settings.refresh()
        await settings.signOut(try #require(settings.sessions.first))
        try await world.until { !world.app.rootTabs(layout: .sidebar).showsFavorites && !world.app.rootTabs(layout: .sidebar).showsSearch }
        selection.snapIfStale(against: world.app.libraries.groups.allEntries, tabs: world.app.rootTabs(layout: .sidebar))

        #expect(selection.selected == .home)
    }

    @Test("a Settings request on Apple TV is taken once, as a switch to the Settings tab")
    func settingsRequestIsTakenOnce() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana")
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        world.app.router.presentingSettings = true

        #expect(world.app.router.takeSettingsRequest())
        #expect(!world.app.router.presentingSettings)
        #expect(!world.app.router.takeSettingsRequest())
    }

    /// The titled tabs a root draws for `tabs`, in order; Search is the system's search tab.
    private static func titles(_ tabs: RootTabs) -> [String] {
        [
            (true, RootTabs.homeTitle), (tabs.showsLibrary, RootTabs.libraryTitle), (tabs.showsSearch, "Search"),
            (tabs.showsFavorites, RootTabs.favoritesTitle), (tabs.showsSettings, RootTabs.settingsTitle),
        ].filter(\.0).map(\.1)
    }
}

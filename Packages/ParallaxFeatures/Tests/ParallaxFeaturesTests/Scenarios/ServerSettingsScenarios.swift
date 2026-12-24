import ParallaxFeatures
import ParallaxJellyfin
import ParallaxJellyfinTestSupport
import Testing

@MainActor
@Suite("Server settings", .timeLimit(.minutes(1)))
struct ServerSettingsScenarios {
    @Test("signing out of one of two servers keeps the other active, and the signed-out row offers sign-in again")
    func signOutKeepsTheOtherServer() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana")
        let attic = FakeJellyfinServer(name: "Attic").user("bo")
        let world = try await AppWorld.launch(signedIn: [(den, "ana"), (attic, "bo")])
        let settings = SettingsViewModel(app: world.app)
        await settings.refresh()
        let session = try #require(settings.sessions.first { $0.serverName == "Den" })

        #expect(await settings.signOut(session) == nil)

        #expect(world.app.router.destination == .home)
        #expect(world.app.router.activeServerID == ServerID(rawValue: attic.id))
        #expect(settings.sessions.map(\.serverName) == ["Attic"])
        #expect(await world.serverRows() == [
            AppWorld.ServerRow(name: "Attic", signedIn: true),
        ])
    }

    // Changed: the error was kept on the settings list, so the list and every other server's page
    // showed it until the next sign-out.
    @Test("A server that could not be removed says so on its own page, and no other page or the list says it")
    func failedRemovalStaysOnItsPage() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana")
        let attic = FakeJellyfinServer(name: "Attic").user("bo")
        let world = try await AppWorld.launch(signedIn: [(den, "ana"), (attic, "bo")])
        world.keychainRefusesToForget(ServerID(rawValue: den.id))
        let settings = SettingsViewModel(app: world.app)
        await settings.refresh()
        let denPage = ServerSettingsModel(
            session: try #require(settings.sessions.first { $0.serverName == "Den" }), app: world.app)

        #expect(await !denPage.remove(from: settings))

        #expect(denPage.removeError == "Couldn’t fully sign out of Den: Something went wrong. Try again.")
        // Den had already revoked the token, so a request still on its way can move it to Signed Out.
        let listed = settings.sessions.map(\.serverName) + settings.signedOutRows.map(\.title)
        #expect(listed.sorted() == ["Attic", "Den"])
        let atticPage = ServerSettingsModel(
            session: try #require(settings.sessions.first { $0.serverName == "Attic" }), app: world.app)
        #expect(atticPage.removeError == nil)
    }

    @Test("a server signed out by its token being revoked offers its own address to sign in again")
    func signedOutRowOffersSignInAgain() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana")
        let attic = FakeJellyfinServer(name: "Attic").user("bo")
        let world = try await AppWorld.launch(signedIn: [(den, "ana"), (attic, "bo")])
        den.revokeAllTokens()
        await world.relaunch()
        try await world.until { world.app.router.activeServerID == ServerID(rawValue: attic.id) }
        let settings = SettingsViewModel(app: world.app)
        await settings.refresh()

        #expect(settings.signedOutServers.map(\.id) == [ServerID(rawValue: den.id)])
        guard case .jellyfin(let data)? = settings.signedOutServers.first?.kind else {
            Issue.record("the signed-out row is not a Jellyfin server")
            return
        }
        let login = LoginViewModel(app: world.app, prefilledServerURL: data.serverURL.absoluteString)
        login.username = "ana"
        await login.submit()

        #expect(await world.serverRows() == [
            AppWorld.ServerRow(name: "Den", signedIn: true),
            AppWorld.ServerRow(name: "Attic", signedIn: true),
        ])
    }

    @Test("removing the last server returns to login and its row is gone")
    func removingTheLastServerReturnsToLogin() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana")
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let settings = SettingsViewModel(app: world.app)
        await settings.refresh()
        let session = try #require(settings.sessions.first)

        await settings.signOut(session)

        #expect(world.app.router.destination == .login)
        #expect(settings.sessions.isEmpty)
        #expect(settings.signedOutServers.isEmpty)
        #expect(await world.serverRows() == [])
    }

    @Test("The server page names the server and its account, says it is checking, then Connected with the server's version")
    func serverPageShowsConnection() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana")
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let session = try #require(await world.app.services.serverStore.active)
        let page = ServerSettingsModel(session: session, app: world.app)
        #expect(page.title == "Den")
        #expect(page.heroMeta == "Jellyfin · ana")
        #expect(page.host == session.serverURL.host())
        #expect(page.removeMessage == "Den will be removed from your servers.")
        #expect(page.status == .checking)
        #expect(page.statusText == "Checking…")
        #expect(page.versionText == "—")

        await page.probeServer()

        #expect(page.status == .connected)
        #expect(page.statusText == "Connected")
        #expect(page.versionText == "Jellyfin 12.2.0")
    }

    @Test("A server page whose server does not answer says Offline, with no version")
    func serverPageOffline() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana")
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let page = ServerSettingsModel(session: try #require(await world.app.services.serverStore.active), app: world.app)
        den.goOffline(failingWith: .cannotConnectToHost)

        await page.probeServer()

        #expect(page.status == .offline)
        #expect(page.statusText == "Offline")
        #expect(page.versionText == "—")
    }

    @Test("hiding a library shows N of M on the server page and survives a relaunch, and showing it again brings All back")
    func hiddenLibraryChangesSummaryAndPersists() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana").library("Movies").library("Shows", of: .shows)
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let session = try #require(await world.app.services.serverStore.active)
        let page = ServerSettingsModel(session: session, app: world.app)
        world.mount { await page.run() }
        #expect(page.visibleSummary == "All")

        let picker = VisibleLibrariesModel(session: session, app: world.app)
        await picker.load()
        #expect(VisibleLibrariesModel.title == "Visible Libraries")
        #expect(picker.rows.map(\.title) == ["Movies", "Shows"])
        #expect(picker.rows.map(\.symbolName) == ["film", "tv"])
        #expect(VisibleLibrariesModel.footer == "Hidden libraries won’t appear in your library list.")
        #expect(picker.rows.map(\.isVisible) == [true, true])
        let tokenBefore = world.app.router.libraryReloadToken
        await picker.toggle(try #require(picker.rows.last).collection)
        #expect(picker.rows.map(\.isVisible) == [true, false])
        #expect(world.app.router.libraryReloadToken != tokenBefore)
        try await world.until { page.visibleSummary == "1 of 2" }

        await world.relaunch()
        let reopened = ServerSettingsModel(session: try #require(await world.app.services.serverStore.active), app: world.app)
        world.mount { await reopened.run() }
        try await world.until { reopened.visibleSummary == "1 of 2" }

        let reopenedPicker = VisibleLibrariesModel(session: session, app: world.app)
        await reopenedPicker.load()
        await reopenedPicker.toggle(try #require(reopenedPicker.rows.last).collection)
        #expect(reopenedPicker.rows.map(\.isVisible) == [true, true])
        try await world.until { reopened.visibleSummary == "All" }
    }

    @Test("Visible Libraries waits while it lists, says so when a server has no library, and says it couldn't when the server doesn't answer, until it does")
    func visibleLibrariesStates() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana")
        let world = try await AppWorld.launch(signedIn: [(den, "ana")])
        let picker = VisibleLibrariesModel(session: try await world.session(on: den), app: world.app)
        #expect(picker.phase == .loading)

        await picker.load()
        #expect(picker.phase == .empty)
        #expect(VisibleLibrariesModel.emptyTitle == "No Libraries")
        #expect(VisibleLibrariesModel.emptyMessage == "This server has no libraries.")

        den.goOffline()
        await picker.load()
        #expect(VisibleLibrariesModel.failureTitle == "Couldn’t Load Libraries")
        #expect(picker.phase == .failed("Couldn’t load this server’s libraries."))

        den.comeBackOnline()
        await picker.load()
        #expect(picker.phase == .empty)
    }
}

extension VisibleLibrariesModel {
    /// The picker's rows, or none while it loads, fails or finds no library.
    var rows: [Row] {
        if case .rows(let rows) = phase { rows } else { [] }
    }
}

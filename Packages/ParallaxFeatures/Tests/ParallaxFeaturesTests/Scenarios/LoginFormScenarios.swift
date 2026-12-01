import Foundation
import ParallaxFeatures
import ParallaxJellyfinTestSupport
import Testing

/// One state of the three Connect fields and whether the button is live.
struct ConnectGateCase: Sendable, CustomTestStringConvertible {
    let name: String
    let server: String
    let username: String
    let password: String
    let canSubmit: Bool
    var testDescription: String { name }
}

private let demoServer = "demo.jellyfin.org/stable"

private let connectGateCases: [ConnectGateCase] = [
    // THE case this suite exists for: the official demo account has no password, and it's the
    // account an App Store reviewer signs in with.
    ConnectGateCase(name: "passwordless account", server: demoServer, username: "demo", password: "", canSubmit: true),
    ConnectGateCase(name: "everything filled", server: demoServer, username: "demo", password: "hunter2", canSubmit: true),
    // Whitespace-only, not merely empty: the field is trimmed before the gate reads it.
    ConnectGateCase(name: "whitespace username", server: demoServer, username: "   ", password: "hunter2", canSubmit: false),
    ConnectGateCase(name: "empty username", server: demoServer, username: "", password: "hunter2", canSubmit: false),
    ConnectGateCase(name: "no server", server: "", username: "demo", password: "hunter2", canSubmit: false),
    ConnectGateCase(name: "whitespace server", server: "  ", username: "demo", password: "hunter2", canSubmit: false),
    ConnectGateCase(name: "nothing at all", server: "", username: "", password: "", canSubmit: false),
]

/// The Connect gate must not require a password. Jellyfin accounts can be passwordless
/// (`HasPassword: false`) and `AuthenticateByName` issues a token for an empty `Pw` — the official
/// demo server's `demo` user is exactly that, and it's the account an App Store reviewer signs in
/// with. The gate used to require a filled password, which locked every such account out of the app
/// with a permanently disabled button and no error to explain it.
@Suite("Login form · Connect gate", .timeLimit(.minutes(1)))
@MainActor
struct LoginFormScenarios {
    @Test("Connect is on with a server and a username, and nothing else", arguments: connectGateCases)
    func canConnect(_ gate: ConnectGateCase) async throws {
        let world = try await AppWorld.launch()
        let vm = LoginViewModel(app: world.app)
        vm.serverURLInput = gate.server
        vm.username = gate.username
        vm.password = gate.password
        #expect(vm.canConnect == gate.canSubmit)
    }

    @Test("The return key on an incomplete form signs nothing in, and on a complete one signs in")
    func returnKeySubmitsOnlyWhenReady() async throws {
        let den = FakeJellyfinServer(name: "Den").user("ana", password: "hunter2")
        let world = try await AppWorld.launch()
        let vm = LoginViewModel(app: world.app)
        vm.serverURLInput = den.url.absoluteString

        await vm.submitIfReady()
        #expect(vm.errorMessage == nil)
        #expect(await world.serverRows() == [])

        vm.username = "ana"
        vm.password = "hunter2"
        await vm.submitIfReady()

        #expect(world.app.router.destination == .home)
        #expect(await world.serverRows() == [AppWorld.ServerRow(name: "Den", signedIn: true)])
    }
}

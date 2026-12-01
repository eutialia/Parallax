import Testing
@testable import ParallaxFeatures

@Suite("SMB Bonjour names")
struct SMBBonjourDiscoveryProperties {
    @Test(
        "A Bonjour service name is the row's id and name verbatim, and the host is the name with .local",
        arguments: [
            ("MyNAS", "MyNAS.local"),
            // `.local` resolution takes the literal instance name, so spaces and punctuation stay.
            ("Alice's NAS", "Alice's NAS.local"),
            ("", ".local"),
        ]
    )
    func mapsServiceName(name: String, expectedHost: String) {
        let server = SMBBonjourDiscovery.discoveredServer(forServiceName: name)
        #expect(server.id == name)
        #expect(server.name == name)
        #expect(server.host == expectedHost)
    }
}

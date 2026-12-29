import dnssd
import Foundation
import ParallaxFeatures
import Testing

/// What `AppWorld`'s scripted Bonjour stands in for, held to the device's own Bonjour service.
@MainActor
@Suite("SMB servers over Bonjour", .timeLimit(.minutes(1)))
struct SMBServiceBrowseTests {
    @Test("A server Bonjour advertises under a name that is not its hostname is found with its hostname and port, and is gone once it leaves")
    func findsTheHostnameOfAnAdvertisedServer() async throws {
        let name = "Ana's Mac \(UUID().uuidString.prefix(8))"
        let advertised = try AdvertisedSMBService(name: name, host: "anas-mac.local", port: 4450)
        var seen: [SMBService?] = []

        for await services in SMBBonjourDiscovery.liveServices() {
            let service = services.first { $0.name == name }
            if seen.last != service { seen.append(service) }
            if service?.target != nil { advertised.withdraw() }
            if service == nil, seen.contains(where: { $0?.target != nil }) { break }
        }

        #expect(seen.drop { $0 == nil } == [
            SMBService(name: name, target: nil),
            SMBService(name: name, target: .init(host: "anas-mac.local.", port: 4450)),
            nil,
        ])
    }
}

/// An SMB service this machine's Bonjour advertises to this machine alone.
@MainActor
private final class AdvertisedSMBService {
    private var registration: DNSServiceRef?

    init(name: String, host: String, port: UInt16) throws {
        let error = DNSServiceRegister(
            &registration, 0, kDNSServiceInterfaceIndexLocalOnly, name, "_smb._tcp", "local.", host, port.bigEndian,
            0, nil, nil, nil)
        try #require(error == kDNSServiceErr_NoError)
    }

    func withdraw() {
        guard let registration else { return }
        DNSServiceRefDeallocate(registration)
        self.registration = nil
    }
}

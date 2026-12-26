import Foundation
import JellyfinAPI
@testable import ParallaxJellyfin
import Testing

@Suite("FastJellyfinDecoder properties")
struct FastJellyfinDecoderProperties {
    @Test("Decodes BaseItemDto JSON payloads containing Jellyfin 7-digit fractional timestamps")
    func decodesBaseItemDtoPayload() throws {
        let json = Data("""
        {
          "Id": "item-1",
          "Name": "Heat",
          "Type": "Movie",
          "DateCreated": "2024-03-15T12:34:56.1234567Z",
          "PremiereDate": "1968-12-15T00:00:00.0000000Z",
          "UserData": {
            "Key": "heat",
            "LastPlayedDate": "2026-01-10T20:15:00+05:30",
            "PlaybackPositionTicks": 1200000000
          }
        }
        """.utf8)
        let dto = try FastJellyfinDecoder.decode(BaseItemDto.self, from: json)
        #expect(dto.name == "Heat")
        #expect(abs((dto.dateCreated?.timeIntervalSince1970 ?? 0) - 1_710_506_096.1234567) < 0.000_001)
        #expect((dto.premiereDate?.timeIntervalSince1970 ?? 0) < 0)
        #expect(abs((dto.userData?.lastPlayedDate?.timeIntervalSince1970 ?? 0) - 1_768_056_300) < 0.000_001)
    }
}

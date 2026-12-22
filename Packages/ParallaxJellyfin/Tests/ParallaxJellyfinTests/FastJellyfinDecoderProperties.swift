import Foundation
import JellyfinAPI
@testable import ParallaxJellyfin
import Testing

@Suite("FastJellyfinDecoder properties")
struct FastJellyfinDecoderProperties {
    @Test("ISO-8601 timestamps across pre-1970, leap days, fractional precisions, and offsets round-trip identically to Foundation")
    func roundTripsAcrossDateSpace() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let offsets: [(seconds: Int, suffix: String)] = [
            (0, "Z"),
            (0, "+00:00"),
            (5 * 3600 + 30 * 60, "+05:30"),
            (5 * 3600 + 30 * 60, "+0530"),
            (-7 * 3600, "-07:00"),
            (-3 * 3600 - 45 * 60, "-0345"),
            (2 * 3600, "+02"),
        ]
        let years = [1900, 1969, 1970, 1999, 2000, 2023, 2024, 2026, 2099]
        let fractions: [(String, Double)] = [
            ("", 0),
            (".5", 0.5),
            (".123", 0.123),
            (".1234567", 0.1234567),
            (".0000000", 0),
        ]

        var state: UInt64 = 0x5EED_CAFE_1234_5678
        func nextInt(_ upper: Int) -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int((state >> 33) % UInt64(upper))
        }

        for year in years {
            for month in 1...12 {
                let isLeap = (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0)
                let maxDay = [31, isLeap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][month - 1]
                let day = (month == 2 && isLeap) ? 29 : (1 + nextInt(maxDay))
                let hour = nextInt(24)
                let minute = nextInt(60)
                let second = nextInt(60)
                let tz = offsets[nextInt(offsets.count)]
                let frac = fractions[nextInt(fractions.count)]

                let raw = String(
                    format: "%04d-%02d-%02dT%02d:%02d:%02d%@%@",
                    year, month, day, hour, minute, second, frac.0, tz.suffix
                )
                let parsed = try #require(FastJellyfinDecoder.parseISO8601(raw), "Failed to parse \(raw)")
                var comps = DateComponents()
                comps.year = year; comps.month = month; comps.day = day
                comps.hour = hour; comps.minute = minute; comps.second = second
                comps.timeZone = TimeZone(secondsFromGMT: tz.seconds)
                let expected = try #require(calendar.date(from: comps)).timeIntervalSince1970 + frac.1
                #expect(abs(parsed.timeIntervalSince1970 - expected) < 0.000_001, "Mismatch for \(raw)")
            }
        }
    }

    @Test("Invalid calendar dates (including non-leap century Feb 29) and malformed strings are rejected")
    func rejectsInvalidCalendarDates() {
        let invalid = [
            "",
            "not-a-date",
            "1900-02-29T00:00:00Z",   // century non-leap year
            "2023-02-29T00:00:00Z",   // non-leap year
            "2100-02-29T00:00:00Z",   // century non-leap year
            "2024-13-01T00:00:00Z",   // month 13
            "2024-04-31T00:00:00Z",   // April 31
            "2024-03-15T24:00:00Z",   // hour 24
            "2024-03-15T12:60:00Z",   // minute 60
            "2024-03-15T12:34:56.Z",  // empty fraction
            "2024-03-15T12:34:56",    // missing timezone
            "2024-03-15T12:34:56Zextra",
        ]
        for raw in invalid {
            #expect(FastJellyfinDecoder.parseISO8601(raw) == nil, "Should reject \(raw)")
        }
    }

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

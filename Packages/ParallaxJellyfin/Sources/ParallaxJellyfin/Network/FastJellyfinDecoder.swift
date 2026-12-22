import Foundation

/// High-speed JSON decoder for Jellyfin API responses.
///
/// `jellyfin-sdk-swift`'s default `JSONDecoder` uses `OpenISO8601DateFormatter` (two ObjC/ICU
/// `DateFormatter`s per field), which dominated Jellyfin JSON decode CPU on hardware.
/// This decoder parses ISO-8601 timestamps directly from UTF-8 ASCII bytes using integer
/// civil-calendar math with zero ICU calls, zero `DateFormatter` locking, and zero ObjC bridging.
enum FastJellyfinDecoder {
    /// Decodes a Jellyfin API response payload using the fast ASCII ISO-8601 date strategy.
    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom(decodeDate)
        return try decoder.decode(type, from: data)
    }

    /// Parses an ISO-8601 timestamp (`YYYY-MM-DDTHH:MM:SS[.fff...][Z|±HH:MM|±HHMM|±HH]`)
    /// directly from UTF-8 bytes, returning `nil` if the input is malformed or an invalid date.
    static func parseISO8601(_ string: String) -> Date? {
        string.utf8.withContiguousStorageIfAvailable { parseUTF8($0) }
            ?? Array(string.utf8).withUnsafeBufferPointer { parseUTF8($0) }
    }

    private static func decodeDate(_ decoder: any Decoder) throws -> Date {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        if let parsed = parseISO8601(raw) {
            return parsed
        }
        throw DecodingError.dataCorruptedError(
            in: container,
            debugDescription: "Expected ISO-8601 date string, got '\(raw)'"
        )
    }

    private static func parseUTF8(_ buf: UnsafeBufferPointer<UInt8>) -> Date? {
        let count = buf.count
        // Minimum: "YYYY-MM-DDTHH:MM:SSZ" (20 bytes)
        guard count >= 20 else { return nil }
        guard buf[4] == 0x2D, buf[7] == 0x2D,                    // '-'
              buf[10] == 0x54 || buf[10] == 0x74,                // 'T' or 't'
              buf[13] == 0x3A, buf[16] == 0x3A                   // ':'
        else { return nil }

        guard let year = digits4(buf, 0),
              let month = digits2(buf, 5), (1...12).contains(month),
              let day = digits2(buf, 8), (1...daysInMonth(year: year, month: month)).contains(day),
              let hour = digits2(buf, 11), (0...23).contains(hour),
              let minute = digits2(buf, 14), (0...59).contains(minute),
              let second = digits2(buf, 17), (0...59).contains(second)
        else { return nil }

        var idx = 19
        var fractionalSeconds = 0.0
        if idx < count, buf[idx] == 0x2E { // '.'
            idx += 1
            let fracStart = idx
            var numerator: Int64 = 0
            var scale: Double = 1.0
            while idx < count {
                let c = buf[idx]
                guard c >= 0x30 && c <= 0x39 else { break }
                // Up to 9 digits (nanosecond precision); ignore extra trailing digits.
                if idx - fracStart < 9 {
                    numerator = numerator * 10 + Int64(c - 0x30)
                    scale *= 10.0
                }
                idx += 1
            }
            guard idx > fracStart else { return nil }
            fractionalSeconds = Double(numerator) / scale
        }

        // Timezone: 'Z'/'z' or '+/-HH[:MM]' / '+/-HHMM'
        guard idx < count else { return nil }
        let tzOffsetSeconds: Int
        let tzChar = buf[idx]
        if tzChar == 0x5A || tzChar == 0x7A { // 'Z' or 'z'
            guard idx + 1 == count else { return nil }
            tzOffsetSeconds = 0
        } else if tzChar == 0x2B || tzChar == 0x2D { // '+' or '-'
            let tzSign = tzChar == 0x2B ? 1 : -1
            idx += 1
            guard idx + 2 <= count, let tzHour = digits2(buf, idx), (0...23).contains(tzHour) else { return nil }
            idx += 2
            let tzMinute: Int
            if idx == count {
                tzMinute = 0
            } else if buf[idx] == 0x3A { // ':MM'
                idx += 1
                guard idx + 2 == count, let m = digits2(buf, idx), (0...59).contains(m) else { return nil }
                tzMinute = m
            } else { // 'MM'
                guard idx + 2 == count, let m = digits2(buf, idx), (0...59).contains(m) else { return nil }
                tzMinute = m
            }
            tzOffsetSeconds = tzSign * (tzHour * 3600 + tzMinute * 60)
        } else {
            return nil
        }

        let days = daysFromCivil(year: year, month: month, day: day)
        let wholeSeconds = days * 86_400 + Int64(hour * 3600 + minute * 60 + second - tzOffsetSeconds)
        return Date(timeIntervalSince1970: Double(wholeSeconds) + fractionalSeconds)
    }

    @inline(__always)
    private static func digits2(_ buf: UnsafeBufferPointer<UInt8>, _ offset: Int) -> Int? {
        let a = buf[offset]
        let b = buf[offset + 1]
        guard a >= 0x30 && a <= 0x39 && b >= 0x30 && b <= 0x39 else { return nil }
        return Int(a - 0x30) * 10 + Int(b - 0x30)
    }

    @inline(__always)
    private static func digits4(_ buf: UnsafeBufferPointer<UInt8>, _ offset: Int) -> Int? {
        guard let hi = digits2(buf, offset), let lo = digits2(buf, offset + 2) else { return nil }
        return hi * 100 + lo
    }

    @inline(__always)
    private static func daysInMonth(year: Int, month: Int) -> Int {
        switch month {
        case 1, 3, 5, 7, 8, 10, 12: return 31
        case 4, 6, 9, 11: return 30
        case 2:
            let leap = (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0)
            return leap ? 29 : 28
        default: return 0
        }
    }

    /// Howard Hinnant's civil-to-days algorithm (days since 1970-01-01 UTC).
    @inline(__always)
    private static func daysFromCivil(year: Int, month: Int, day: Int) -> Int64 {
        let y = Int64(year - (month <= 2 ? 1 : 0))
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = Int64((153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1)
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }
}

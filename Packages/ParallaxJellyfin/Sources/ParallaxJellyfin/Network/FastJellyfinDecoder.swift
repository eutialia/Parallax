import Foundation

/// The SDK's own decoder parses dates with two `DateFormatter`s, which took 230 ms of Home's load on
/// an Apple TV.
enum FastJellyfinDecoder {
    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(type, from: data)
    }
}

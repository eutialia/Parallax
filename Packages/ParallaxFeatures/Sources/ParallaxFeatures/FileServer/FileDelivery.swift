import CoreGraphics
import Foundation
import ParallaxCore
import ParallaxFileBrowse
import ParallaxPlayback
import ParallaxSubtitles

/// One file-server file being delivered to AVPlayer: the pooled reader and the
/// delivery reading through it. The reader is this type's from `start` on, whatever happens;
/// no caller releases it.
nonisolated struct FileDelivery: Sendable {
    private let reader: any RemoteFile
    private let delivery: MediaDelivery

    var url: URL { delivery.url }
    var facts: DeliveryFacts { delivery.facts }
    var chapters: [Chapter] { delivery.chapters }
    var previewAspectRatio: Double? { delivery.previewAspectRatio }
    var displayHint: PlayableAsset.DisplayCriteriaHint? { delivery.displayHint }
    var linkSample: LinkSample? { delivery.linkSample }
    var estimatedBitrateBitsPerSecond: Double? { delivery.estimatedBitrateBitsPerSecond }

    func previewBucket(for time: Duration) -> Int64 { delivery.previewBucket(for: time) }
    func previewFrame(at time: Duration) async -> CGImage? { await delivery.previewFrame(at: time) }
    func previewFrame(at time: Duration, within deadline: Duration) async -> CGImage? {
        await delivery.previewFrame(at: time, within: deadline)
    }

    func bridgeActivity() async -> BridgeActivity? { await delivery.bridgeActivity() }

    var emptyStretches: AsyncStream<[EmptyStretch]> { delivery.emptyStretches }

    /// The text subtitles stored in the file, each with the lines the delivery reads out of it.
    var subtitles: [FileSubtitle] {
        delivery.subtitles.map { subtitle in
            let (format, lineFormat): (FileSubtitle.Format, SubtitleLineFormat) = switch subtitle.format {
            case .ass(let header): (.ass, .ass(header: header))
            case .srt: (.srt, .srt)
            }
            return FileSubtitle(
                stream: subtitle.id, format: format, title: subtitle.title, language: subtitle.language,
                isForced: subtitle.isForced, isHearingImpaired: subtitle.isHearingImpaired,
                lines: SubtitleLineStream(format: lineFormat) { [delivery] in
                    let read = delivery.lines(of: subtitle.id)
                    return AsyncStream { continuation in
                        let forwarding = Task {
                            for await lines in read {
                                continuation.yield(lines.map {
                                    SubtitleLine(start: $0.start, duration: $0.duration, content: $0.content)
                                })
                            }
                            continuation.finish()
                        }
                        continuation.onTermination = { _ in forwarding.cancel() }
                    }
                })
        }
    }

    /// The probe gave no verdict on the file. `transportFault` is whether the link, not the
    /// file, is to blame.
    enum ProbeFailure: Error {
        case timedOut(transportFault: Bool)
        case unreadable(any Error, transportFault: Bool)
    }

    static func start(
        reader: any RemoteFile,
        fileName: String,
        support: AVPlayerSupport,
        showsHDR: Bool = true,
        clock: any Clock<Duration>
    ) async throws -> FileDelivery {
        do {
            let delivery = try await MediaDelivery.start(
                reading: reader, fileName: fileName, support: support, showsHDR: showsHDR,
                clock: clock)
            return FileDelivery(reader: reader, delivery: delivery)
        } catch MediaDelivery.ProbeFailure.timedOut {
            let transportFault = await reader.hadTransportFault
            await reader.close()
            throw ProbeFailure.timedOut(transportFault: transportFault)
        } catch MediaDelivery.ProbeFailure.unreadable(let underlying) {
            let transportFault = await reader.hadTransportFault
            await reader.close()
            throw ProbeFailure.unreadable(underlying, transportFault: transportFault)
        } catch {
            await reader.close()
            throw error
        }
    }

    /// Idempotent. The server stops first and the reader is released second: the other order
    /// would hand a live serve loop a connection already checked back into the pool.
    ///
    /// - Parameter discardingConnection: the connection is dropped instead of returning to the
    ///   pool. An hours-long playback socket may be degraded without a read ever throwing, so
    ///   the pool's taint rule cannot catch it.
    func stop(discardingConnection: Bool = false) async {
        await delivery.stop()
        if discardingConnection { await reader.markUnreusable() }
        await reader.close()
    }
}

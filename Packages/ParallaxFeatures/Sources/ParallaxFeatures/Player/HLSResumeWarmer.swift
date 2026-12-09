import Foundation
import ParallaxCore
import ParallaxJellyfin
import Synchronization

/// Pre-warms a resumed or reloaded Jellyfin fMP4 HLS stream by fetching its playlists and waiting
/// for response headers on the segment at `seconds` before AVPlayer opens `master.m3u8` and asks
/// for `-1.mp4` (jellyfin/jellyfin#18758).
///
/// Waiting for headers (rather than fire-and-forget) guarantees the request reaches Jellyfin's
/// per-playlist lock and writes the init segment (`-1.mp4`) and target segment into the server's
/// transcode cache before AVPlayer requests `-1.mp4`; cancelling on `didReceive response` avoids
/// downloading the segment body.
nonisolated final class HLSResumeWarmer: Sendable {
    /// How long to wait for the two text playlists before handing the stream straight to AVPlayer.
    static let playlistDeadline: Duration = .seconds(2)
    /// How long to wait for the target segment's response headers before cancelling and falling
    /// back to AVPlayer.
    static let segmentDeadline: Duration = .seconds(5)

    private let playlistSession: URLSession
    private let segmentSession: URLSession
    private let segmentDelegate: HeadersOnlyDelegate
    private let userAgent: String
    private let clock: any Clock<Duration>

    init(session: URLSession, userAgent: String, clock: any Clock<Duration>) {
        self.playlistSession = session
        self.userAgent = userAgent
        let delegate = HeadersOnlyDelegate()
        self.segmentDelegate = delegate
        let copy = session.configuration.copy() as! URLSessionConfiguration
        self.segmentSession = URLSession(configuration: copy, delegate: delegate, delegateQueue: nil)
        self.clock = clock
    }

    deinit {
        segmentSession.finishTasksAndInvalidate()
    }

    /// Best-effort: resolves the segment covering `seconds` within `playlistDeadline` and waits
    /// for its response headers within `segmentDeadline`, cancelling the body transfer on arrival.
    func warm(masterURL: URL, at seconds: Double) async {
        guard seconds.isFinite, seconds > 0 else { return }
        guard let segmentURL = await resolveSegmentURL(masterURL: masterURL, at: seconds) else { return }
        guard !Task.isCancelled else { return }
        await warmSegment(at: segmentURL)
    }

    private func resolveSegmentURL(masterURL: URL, at seconds: Double) async -> URL? {
        await withTaskGroup(of: URL?.self) { group in
            group.addTask { [playlistSession, userAgent] in
                guard let master = await Self.fetchText(masterURL, userAgent: userAgent, over: playlistSession),
                      let variantURL = HLSResumeTarget.firstVariantURL(in: master, relativeTo: masterURL),
                      let variant = await Self.fetchText(variantURL, userAgent: userAgent, over: playlistSession)
                else { return nil }
                return HLSResumeTarget.segmentURL(in: variant, at: seconds, relativeTo: variantURL)
            }
            group.addTask { [clock] in
                try? await clock.sleep(for: Self.playlistDeadline)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    private func warmSegment(at segmentURL: URL) async {
        var request = URLRequest(url: segmentURL)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let task = segmentSession.dataTask(with: request)
        let waiter = SegmentWaiter()
        let taskID = task.taskIdentifier
        segmentDelegate.attach(waiter, for: taskID)
        defer { segmentDelegate.detach(taskIdentifier: taskID) }

        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                await withTaskCancellationHandler {
                    await withCheckedContinuation { continuation in
                        if waiter.park(continuation) {
                            task.resume()
                        }
                    }
                } onCancel: {
                    task.cancel()
                    waiter.complete()
                }
            }
            group.addTask { [clock] in
                try? await clock.sleep(for: Self.segmentDeadline)
            }
            _ = await group.next()
            group.cancelAll()
        }
    }

    private static func fetchText(_ url: URL, userAgent: String, over session: URLSession) async -> String? {
        do {
            var request = URLRequest(url: url)
            request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  !data.isEmpty
            else { return nil }
            return String(decoding: data, as: UTF8.self)
        } catch {
            return nil
        }
    }
}

private nonisolated final class SegmentWaiter: Sendable {
    private enum State {
        case idle
        case waiting(CheckedContinuation<Void, Never>)
        case done
    }

    private let state = Mutex(State.idle)

    /// Parks `continuation` and returns true when the caller should start the task, or resumes it
    /// immediately and returns false when cancellation already raced ahead.
    func park(_ continuation: CheckedContinuation<Void, Never>) -> Bool {
        let shouldStart = state.withLock { state -> Bool in
            switch state {
            case .idle:
                state = .waiting(continuation)
                return true
            case .done:
                return false
            case .waiting:
                return false
            }
        }
        if !shouldStart { continuation.resume() }
        return shouldStart
    }

    func complete() {
        let continuation = state.withLock { state -> CheckedContinuation<Void, Never>? in
            switch state {
            case .waiting(let continuation):
                state = .done
                return continuation
            case .idle:
                state = .done
                return nil
            case .done:
                return nil
            }
        }
        continuation?.resume()
    }
}

/// Completes each segment pre-warm waiter as soon as response headers arrive and cancels the body
/// transfer: Jellyfin has already started ffmpeg at the target segment and written `-1.mp4` and
/// the target segment to its transcode cache, so downloading the body would waste bandwidth.
private nonisolated final class HeadersOnlyDelegate: NSObject, URLSessionDataDelegate, Sendable {
    private let waiters = Mutex<[Int: SegmentWaiter]>([:])

    func attach(_ waiter: SegmentWaiter, for taskIdentifier: Int) {
        waiters.withLock { $0[taskIdentifier] = waiter }
    }

    func detach(taskIdentifier: Int) {
        _ = waiters.withLock { $0.removeValue(forKey: taskIdentifier) }
    }

    private func complete(taskIdentifier: Int) {
        let waiter = waiters.withLock { $0.removeValue(forKey: taskIdentifier) }
        waiter?.complete()
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        complete(taskIdentifier: dataTask.taskIdentifier)
        completionHandler(.cancel)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        complete(taskIdentifier: task.taskIdentifier)
    }
}

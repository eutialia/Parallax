/// Where a video span's read stands, packet by packet: what it takes, and where it stops.
///
/// It takes every video packet from the first keyframe at or after the span's start. At the
/// first keyframe at or after its end it stops if the sink is satisfied. A sink that decodes may
/// not be: a decoder can give the span's last picture only when handed a later packet. The read
/// then goes on until the sink is satisfied, but not to the first keyframe `runOn` past the end:
/// a decoder that gives nothing more must not read the rest of the file.
struct VideoSpanRead: Sendable {
    enum Step: Equatable, Sendable {
        case skip
        case take
        case stop
    }

    /// Nanoseconds a video read goes on past its span for a sink that decodes. A decoder holds
    /// back the pictures it is still reordering and those its threads are working on, a second
    /// of video at most.
    static let runOn: Int64 = 2_000_000_000

    private let lower: Int64
    private let upper: Int64
    private var started = false
    private var passedUpper = false

    /// `lower` and `upper` are the span time of its keyframe and of the next one.
    init(from lower: Int64, to upper: Int64) {
        self.lower = lower
        self.upper = upper
    }

    /// The step for the next packet read. `keyframeTime` is a video keyframe's span time, nil for
    /// any other packet or a keyframe without one. `satisfied` is the sink's, as the packet comes.
    mutating func next(isVideo: Bool, keyframeTime: Int64?, satisfied: Bool) -> Step {
        if passedUpper, satisfied { return .stop }
        guard isVideo else { return .skip }
        if let time = keyframeTime {
            if time >= upper {
                if satisfied || time - upper >= Self.runOn { return .stop }
                passedUpper = true
            }
            if time >= lower { started = true }
        }
        return started ? .take : .skip
    }
}

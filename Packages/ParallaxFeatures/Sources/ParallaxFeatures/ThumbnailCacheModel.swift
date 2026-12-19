import Foundation
import Observation

/// Backs Settings' Storage card: the generated file-server thumbnail cache's on-disk size, and clearing it.
@Observable
@MainActor
public final class ThumbnailCacheModel {
    private var card = CacheCard()

    private let size: @Sendable () async -> Int64
    private let wipe: @Sendable () async -> Void

    init(size: @escaping @Sendable () async -> Int64, clear: @escaping @Sendable () async -> Void) {
        self.size = size
        self.wipe = clear
    }

    /// The size the card shows, or what it is doing instead.
    public var sizeLabel: String {
        switch card.shown {
        case .calculating: "Calculating…"
        case .clearing: "Clearing…"
        case .size(0): "Empty"
        case .size(let bytes): bytes.formatted(.byteCount(style: .file))
        }
    }

    /// Clear is offered only while there is something measured to remove.
    public var canClear: Bool {
        if case .size(let bytes) = card.shown { bytes > 0 } else { false }
    }

    /// What the confirmation says Clear removes: what Parallax generated for files on every kind of
    /// file server.
    public var clearMessage: String {
        "Removes the thumbnails and durations Parallax generated for files on your file servers. They regenerate as you browse."
    }

    /// What the card's `.task` runs: reads the cache's size.
    public func measure() async {
        let ticket = card.ticket
        let bytes = await size()
        card.measured(bytes, ticket: ticket)
    }

    /// A no-op while a clear is already running.
    public func clear() async {
        guard card.beginClear() else { return }
        await wipe()
        card.endClear()
    }
}

/// What the Storage card shows as size reads and clears start and land in any order.
nonisolated struct CacheCard: Equatable {
    enum Shown: Equatable { case calculating, size(Int64), clearing }

    private(set) var shown = Shown.calculating
    /// Moves when a clear starts and again when it lands, so a read that overlapped any part of
    /// one can tell it measured what the clear removed.
    private var clearEdges = 0

    /// Taken when a size read starts, and handed back with its result.
    var ticket: Int { clearEdges }

    /// A read a clear overtook is dropped.
    mutating func measured(_ bytes: Int64, ticket: Int) {
        guard clearEdges == ticket, shown != .clearing else { return }
        shown = .size(bytes)
    }

    /// Whether a wipe should run: not while one already is.
    mutating func beginClear() -> Bool {
        guard shown != .clearing else { return false }
        clearEdges += 1
        shown = .clearing
        return true
    }

    mutating func endClear() {
        clearEdges += 1
        shown = .size(0)
    }
}

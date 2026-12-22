import SwiftUI
import UIKit
import AVKit
import ParallaxPlayback

/// Hosts the AVPlayer's video via a layer-backed AVPlayerLayer view and owns an
/// AVPictureInPictureController so PiP works when the engine supports it.
/// `onPiPReady` pushes the PiP start action back to the VM.
/// App target (UIKit/AVKit allowed here).
struct AVKitVideoLayerHost: UIViewRepresentable {
    let engine: any PlaybackEngine
    /// True once the player's presentation animation has been removed (0 pt remaining). On
    /// iOS/iPadOS, creating `AVPictureInPictureController` triggers a background
    /// `VisualIntelligenceCore` `dlopen` that holds the Objective-C runtime lock for ~90–115 ms,
    /// hitching the slide-in if run during `makeUIView` or while the spring tail is still moving.
    /// Deferring attachment until `.removed` moves that stall completely off the slide-in
    /// animation (while `onPiPReady` still attaches lazily if the user taps PiP first). Ignored
    /// on tvOS, where PiP is not offered.
    var canAttachPiP: Bool
    var onPiPReady: (@MainActor (@escaping @MainActor () -> Void) -> Void)?
    /// Pushes freeze/unfreeze actions back to the VM (like `onPiPReady`):
    /// freeze snapshots the current video frame OVER the layer, unfreeze crossfades it
    /// away. The VM brackets engine-reusing reloads with them — `AVPlayerLayer` makes
    /// no hold-the-last-frame guarantee across `replaceCurrentItem` (device-observed:
    /// a subtitle-toggle reload held the frame, a scrub re-anchor flushed to black —
    /// same code path, AVFoundation race), so the snapshot makes the hold deterministic.
    var onFreezeReady: (@MainActor (@escaping @MainActor () -> Void, @escaping @MainActor () -> Void) -> Void)?

    func makeUIView(context: Context) -> PlayerLayerView {
        let view = PlayerLayerView()
        view.backgroundColor = UIColor(Color.videoFloor)
        if let hosting = engine as? AVPlayerHosting {
            view.playerLayer.player = hosting.avPlayer
        }
        view.playerLayer.videoGravity = .resizeAspect
        #if !os(tvOS)
        if canAttachPiP {
            context.coordinator.attachIfNeeded(to: view)
        }
        if let onPiPReady {
            let coordinator = context.coordinator
            onPiPReady { [weak view] in
                if let view { coordinator.attachIfNeeded(to: view) }
                coordinator.startPiP()
            }
        }
        #endif
        if let onFreezeReady {
            onFreezeReady({ [weak view] in view?.freezeFrame() }, { [weak view] in view?.unfreezeFrame() })
        }
        return view
    }

    func updateUIView(_ uiView: PlayerLayerView, context: Context) {
        if let hosting = engine as? AVPlayerHosting,
           uiView.playerLayer.player !== hosting.avPlayer {
            uiView.playerLayer.player = hosting.avPlayer
        }
        #if !os(tvOS)
        if canAttachPiP {
            context.coordinator.attachIfNeeded(to: uiView)
        }
        #endif
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    /// A UIView whose backing layer IS an AVPlayerLayer (auto-sizes; no frame sync).
    /// Freeze/unfreeze come from `FreezableVideoView`.
    final class PlayerLayerView: FreezableVideoView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    @MainActor
    final class Coordinator {
        #if !os(tvOS)
        private var pip: AVPictureInPictureController?
        private var unsupported = false

        func attachIfNeeded(to view: PlayerLayerView) {
            guard pip == nil, !unsupported else { return }
            guard AVPictureInPictureController.isPictureInPictureSupported() else {
                unsupported = true
                return
            }
            guard let controller = AVPictureInPictureController(playerLayer: view.playerLayer) else { return }
            controller.canStartPictureInPictureAutomaticallyFromInline = true
            pip = controller
        }

        func startPiP() { pip?.startPictureInPicture() }
        #endif
    }
}

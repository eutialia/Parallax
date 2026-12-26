#if os(tvOS)
import AVFoundation
import AVKit
import CoreMedia
import UIKit
import ParallaxCore
import ParallaxPlayback

/// Drives the TV's Match Content display-mode switch (HDR / native frame rate)
/// for the custom player. `AVPlayerViewController` does this automatically; a
/// bare `AVPlayerLayer` host must load the asset's `preferredDisplayCriteria`
/// and set it on the key window's `AVDisplayManager` — Apple's documented
/// custom-player path. Without it the TV stays in the UI's SDR mode for HDR
/// content while other apps (system player, YouTube) switch correctly
/// (device-diagnosed 2026-06-11: "the HDR is gone on tvOS").
///
/// TIMING IS THE CONTRACT: `AVKitEngine` runs `prepare` after it builds the
/// asset and before the item reaches the player. A display-mode switch blanks
/// and re-handshakes HDMI (HDCP re-auth at HDR bandwidths) for seconds. Applied
/// while AVPlayer chose its variant, it failed the item with
/// `AVErrorNoCompatibleAlternatesForExternalDisplay` (device-confirmed on an
/// Apple TV 4K switching frame rate, 2026-11-15); applied mid-render, it wedged
/// the video pipeline (black video with live audio, or a frozen frame).
///
/// The system only honors the hint when the user's Match Content settings
/// allow; `nil` hands mode selection back to the system, so `clear()` runs on
/// player exit — NOT on transient phase dips (a track-switch re-buffer must
/// not flap the TV's display mode).
@MainActor
enum DisplayCriteriaMatcher {
    /// Hint the asset's native display mode and wait (bounded) for the TV's
    /// mode switch to settle, so the item reaches the player on a stable display.
    /// When `hint` carries known frame rate + non-Dolby-Vision dynamic range, constructs
    /// `AVDisplayCriteria` directly instead of probing the remote URL via `asset.load`.
    static func prepare(for asset: AVAsset, hint: PlayableAsset.DisplayCriteriaHint?) async {
        guard let manager = keyDisplayManager() else { return }
        guard manager.isDisplayCriteriaMatchingEnabled else {
            log.notice("display: matching off")
            return
        }
        let criteria: AVDisplayCriteria
        let usedHint: Bool
        if let hint, let direct = makeCriteria(from: hint) {
            criteria = direct
            usedHint = true
        } else if let loaded = try? await asset.load(.preferredDisplayCriteria) {
            criteria = loaded
            usedHint = false
        } else {
            log.notice("display: no criteria")
            return
        }
        // The load finishes even when the player closed under it, and nothing would clear this then.
        guard !Task.isCancelled else { return }
        let clock = ContinuousClock()
        let applied = clock.now
        manager.preferredDisplayCriteria = criteria
        let switched = await settleModeSwitch(manager)
        log.notice("display: \(switched ? "switched" : "no switch") (\(usedHint ? "hint" : "probed")) in \(Int((clock.now - applied) / .milliseconds(1))) ms")
    }

    private static let log = Log.retained(category: "Display")

    /// Back to the system's UI-appropriate mode (player dismissed).
    static func clear() {
        keyDisplayManager()?.preferredDisplayCriteria = nil
    }

    /// Synthesizes `AVDisplayCriteria(refreshRate:formatDescription:)` from known SDR/HDR10/HLG
    /// metadata so the HDMI switch can begin without waiting for `AVURLAsset` to open the URL.
    private static func makeCriteria(from hint: PlayableAsset.DisplayCriteriaHint) -> AVDisplayCriteria? {
        let extensions: [CFString: CFTypeRef] = switch hint.dynamicRange {
        case .sdr:
            [
                kCMFormatDescriptionExtension_ColorPrimaries: kCMFormatDescriptionColorPrimaries_ITU_R_709_2,
                kCMFormatDescriptionExtension_TransferFunction: kCMFormatDescriptionTransferFunction_ITU_R_709_2,
                kCMFormatDescriptionExtension_YCbCrMatrix: kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2,
            ]
        case .hdr10:
            [
                kCMFormatDescriptionExtension_ColorPrimaries: kCMFormatDescriptionColorPrimaries_ITU_R_2020,
                kCMFormatDescriptionExtension_TransferFunction: kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ,
                kCMFormatDescriptionExtension_YCbCrMatrix: kCMFormatDescriptionYCbCrMatrix_ITU_R_2020,
            ]
        case .hlg:
            [
                kCMFormatDescriptionExtension_ColorPrimaries: kCMFormatDescriptionColorPrimaries_ITU_R_2020,
                kCMFormatDescriptionExtension_TransferFunction: kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG,
                kCMFormatDescriptionExtension_YCbCrMatrix: kCMFormatDescriptionYCbCrMatrix_ITU_R_2020,
            ]
        }
        var format: CMVideoFormatDescription?
        let status = CMVideoFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            codecType: kCMVideoCodecType_HEVC,
            width: 3840,
            height: 2160,
            extensions: extensions as CFDictionary,
            formatDescriptionOut: &format
        )
        guard status == noErr, let format else { return nil }
        return AVDisplayCriteria(refreshRate: hint.refreshRate, formatDescription: format)
    }

    /// Observes `isDisplayModeSwitchInProgress` via KVO instead of fixed polling so completion
    /// resumes the exact millisecond HDMI locks. Still bounded by deadlines so a TV that never
    /// reports completion cannot stall playback forever; cancellation bails immediately.
    private static func settleModeSwitch(_ manager: AVDisplayManager) async -> Bool {
        if !manager.isDisplayModeSwitchInProgress {
            let started = await FlagWaiter().wait(on: manager, target: true, timeout: .milliseconds(800))
            guard started, !Task.isCancelled else { return false }
        }
        guard !Task.isCancelled else { return false }
        _ = await FlagWaiter().wait(on: manager, target: false, timeout: .seconds(8))
        return true
    }

    @MainActor
    private final class FlagWaiter {
        private var continuation: CheckedContinuation<Bool, Never>?
        private var observation: NSKeyValueObservation?
        private var timeoutTask: Task<Void, Never>?

        func wait(
            on manager: AVDisplayManager,
            target: Bool,
            timeout: Duration
        ) async -> Bool {
            if manager.isDisplayModeSwitchInProgress == target { return true }
            return await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    self.continuation = continuation
                    if Task.isCancelled {
                        finish(false)
                        return
                    }
                    observation = manager.observe(\.isDisplayModeSwitchInProgress, options: [.new]) { [weak self] mgr, _ in
                        DispatchQueue.main.async {
                            MainActor.assumeIsolated {
                                if mgr.isDisplayModeSwitchInProgress == target {
                                    self?.finish(true)
                                }
                            }
                        }
                    }
                    if manager.isDisplayModeSwitchInProgress == target {
                        finish(true)
                        return
                    }
                    timeoutTask = Task { @MainActor [weak self] in
                        try? await Task.sleep(for: timeout)
                        self?.finish(false)
                    }
                }
            } onCancel: {
                Task { @MainActor in
                    self.finish(false)
                }
            }
        }

        private func finish(_ matched: Bool) {
            guard let continuation else { return }
            self.continuation = nil
            observation?.invalidate()
            observation = nil
            timeoutTask?.cancel()
            timeoutTask = nil
            continuation.resume(returning: matched)
        }
    }

    private static func keyDisplayManager() -> AVDisplayManager? {
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
        return (scene?.keyWindow ?? scene?.windows.first)?.avDisplayManager
    }
}
#endif

import SwiftUI
import UIKit

/// What a view put on the screen, one pixel to a point.
struct RenderedPixels {
    let width: Int
    let height: Int
    private let bytes: [UInt8]

    func color(x: Int, y: Int) -> (red: Int, green: Int, blue: Int) {
        let i = (y * width + x) * 4
        return (Int(bytes[i]), Int(bytes[i + 1]), Int(bytes[i + 2]))
    }

    /// What `read` finds in the view once it has stopped changing. `nil` when it finds nothing in
    /// ten seconds.
    @MainActor
    static func settled<Reading>(
        _ view: some View, on screen: CGSize, in style: UIUserInterfaceStyle = .dark, read: (RenderedPixels) -> Reading?
    ) async throws -> Reading? {
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return nil }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: screen)
        window.overrideUserInterfaceStyle = style
        window.rootViewController = UIHostingController(rootView: view)
        window.isHidden = false
        defer { window.isHidden = true }

        var last: RenderedPixels?
        for _ in 0..<100 {
            try await Task.sleep(for: .milliseconds(100))
            let pixels = RenderedPixels(of: window)
            if let pixels, pixels.bytes == last?.bytes, let reading = read(pixels) { return reading }
            last = pixels
        }
        return nil
    }

    @MainActor
    private init?(of window: UIWindow) {
        let width = Int(window.bounds.width), height = Int(window.bounds.height)
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        guard let drawn = image.cgImage, let context = CGContext(
            data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.draw(drawn, in: CGRect(x: 0, y: 0, width: width, height: height))
        self.width = width
        self.height = height
        self.bytes = bytes
    }
}

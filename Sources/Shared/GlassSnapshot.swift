#if os(macOS)
import AppKit
import ImageIO
import SwiftUI

@MainActor
package enum GlassSnapshot {
    enum SnapshotError: LocalizedError {
        case renderFailed, backdropUnavailable

        var errorDescription: String? {
            switch self {
            case .renderFailed: return "Could not render the view as a PNG."
            case .backdropUnavailable: return "Could not crop the QA backdrop. Run from the repository root."
            }
        }
    }

    package static func write<Content: View>(_ view: Content, to output: URL,
                                             lightBackground: Bool = false) throws {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        guard let panel = renderer.cgImage else { throw SnapshotError.renderFailed }

        guard let canvas = CGContext(data: nil, width: panel.width, height: panel.height,
                                     bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw SnapshotError.renderFailed
        }
        let bounds = CGRect(x: 0, y: 0, width: panel.width, height: panel.height)
        if lightBackground {
            drawLightWallpaper(in: canvas, bounds: bounds)
        } else {
            canvas.interpolationQuality = .high
            canvas.draw(try darkWallpaper(for: panel), in: bounds)
        }
        canvas.draw(panel, in: bounds)
        guard let image = canvas.makeImage(),
              let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw SnapshotError.renderFailed
        }
        try data.write(to: output, options: .atomic)
    }

    private static func drawLightWallpaper(in canvas: CGContext, bounds: CGRect) {
        let colors = [
            CGColor(red: 0.75, green: 0.62, blue: 0.82, alpha: 1),
            CGColor(red: 0.89, green: 0.78, blue: 0.88, alpha: 1),
            CGColor(red: 0.93, green: 0.89, blue: 0.86, alpha: 1),
            CGColor(red: 0.81, green: 0.86, blue: 0.94, alpha: 1)
        ]
        guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                        colors: colors as CFArray, locations: [0, 0.26, 0.57, 1]) else { return }
        canvas.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: bounds.width, y: bounds.height),
                                  options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }

    private static func darkWallpaper(for panel: CGImage) throws -> CGImage {
        let reference = URL(fileURLWithPath: "qa/cc-ref.png")
        guard let source = CGImageSourceCreateWithURL(reference as CFURL, nil),
              let screenshot = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw SnapshotError.backdropUnavailable
        }

        // Crop the unobstructed edge of the wallpaper reference.
        let cropWidth = 500
        let cropX = screenshot.width - cropWidth
        let cropY = 80
        let proportionalHeight = panel.height * cropWidth / panel.width
        let wallpaperHeight = panel.width > panel.height ? 1_000 : proportionalHeight
        let cropHeight = min(screenshot.height - cropY, wallpaperHeight)
        guard let backdrop = screenshot.cropping(to: CGRect(
            x: cropX, y: cropY, width: cropWidth, height: cropHeight
        )), backdrop.width == cropWidth, backdrop.height == cropHeight else {
            throw SnapshotError.backdropUnavailable
        }

        // Shrink the wallpaper with smoothing, then interpolate it across the canvas.
        let reduction = 10
        let previewWidth = max(1, cropWidth / reduction)
        let previewHeight = max(1, cropHeight / reduction)
        guard let preview = CGContext(data: nil, width: previewWidth, height: previewHeight,
                                      bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw SnapshotError.renderFailed
        }
        preview.interpolationQuality = .high
        preview.draw(backdrop, in: CGRect(x: 0, y: 0, width: previewWidth, height: previewHeight))
        guard let background = preview.makeImage() else { throw SnapshotError.renderFailed }
        return background
    }
}
#endif

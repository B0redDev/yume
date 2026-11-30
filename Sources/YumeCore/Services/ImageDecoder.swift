import AppKit
import Foundation
import ImageIO

/// ImageIO utilities for memory-bounded thumbnail downsampling and off-main-thread page decoding.
public enum ImageDecoder {
    public static func downsample(data: Data, maxPixelSize: CGFloat) -> NSImage? {
        guard !data.isEmpty else { return nil }
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions) else {
            return NSImage(data: data)
        }
        return createThumbnail(from: source, maxPixelSize: maxPixelSize) ?? NSImage(data: data)
    }

    public static func downsample(url: URL, maxPixelSize: CGFloat) -> NSImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions) else {
            return NSImage(contentsOf: url)
        }
        return createThumbnail(from: source, maxPixelSize: maxPixelSize) ?? NSImage(contentsOf: url)
    }

    /// Fully decompresses a page bitmap on the caller's background thread (`kCGImageSourceShouldCacheImmediately`)
    /// so SwiftUI/Core Animation does not stall the main thread during frame commit.
    public static func decodeFullPage(data: Data) -> NSImage? {
        guard !data.isEmpty else { return nil }
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions) else {
            return NSImage(data: data)
        }
        if CGImageSourceGetCount(source) > 1 {
            return NSImage(data: data)
        }
        let decodeOptions = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        guard let cgImage = CGImageSourceCreateImageAtIndex(source, 0, decodeOptions) else {
            return NSImage(data: data)
        }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }

    public static func pixelCost(of image: NSImage) -> Int {
        if let rep = image.representations.first, rep.pixelsWide > 0, rep.pixelsHigh > 0 {
            return max(1, rep.pixelsWide * rep.pixelsHigh * 4)
        }
        if let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            return max(1, cg.width * cg.height * 4)
        }
        let w = max(1, Int(image.size.width))
        let h = max(1, Int(image.size.height))
        return w * h * 4
    }

    private static func createThumbnail(from source: CGImageSource, maxPixelSize: CGFloat) -> NSImage? {
        let targetMax = max(32, Int(maxPixelSize.rounded(.up)))
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: targetMax
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }
}

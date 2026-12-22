import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum ImageLimits {
    public static let maxBytes = 25 * 1024 * 1024
    public static let maxPixels = 16_000_000
}

public struct ImageInfo: Sendable, Equatable {
    public var mimeType: String
    public var fileExtension: String
    public var pixelWidth: Int
    public var pixelHeight: Int
}

public enum ImageTools {
    /// Validates PNG/JPEG by magic bytes and reads pixel size from headers without decoding pixels.
    public static func inspect(_ data: Data) throws -> ImageInfo {
        guard data.count <= ImageLimits.maxBytes else {
            throw ArrakisError.tooLarge("image is \(data.count) bytes; limit is \(ImageLimits.maxBytes)")
        }
        let (mime, ext): (String, String)
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) {
            (mime, ext) = ("image/png", "png")
        } else if data.starts(with: [0xFF, 0xD8, 0xFF]) {
            (mime, ext) = ("image/jpeg", "jpg")
        } else {
            throw ArrakisError.invalidImage("only PNG and JPEG are accepted")
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              var w = props[kCGImagePropertyPixelWidth] as? Int,
              var h = props[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0 else {
            throw ArrakisError.invalidImage("cannot read image dimensions")
        }
        // EXIF orientations 5–8 swap width and height once normalized.
        if let o = props[kCGImagePropertyOrientation] as? Int, (5...8).contains(o) { swap(&w, &h) }
        guard w * h <= ImageLimits.maxPixels else {
            throw ArrakisError.tooLarge("image is \(w)×\(h) pixels; limit is \(ImageLimits.maxPixels)")
        }
        return ImageInfo(mimeType: mime, fileExtension: ext, pixelWidth: w, pixelHeight: h)
    }

    /// Decodes with EXIF orientation applied (normalized once, per docs/canvas-and-storage.md).
    public static func decodeOriented(_ data: Data) throws -> CGImage {
        _ = try inspect(data)
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            throw ArrakisError.invalidImage("cannot decode")
        }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 16384,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary) else {
            throw ArrakisError.invalidImage("cannot decode")
        }
        return image
    }

    public static func pngData(_ image: CGImage) throws -> Data {
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else {
            throw ArrakisError.io("cannot create PNG encoder")
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw ArrakisError.io("PNG encode failed") }
        return out as Data
    }

    /// Crops `data` to `pixelRect` (clamped to the image) and returns PNG bytes.
    public static func crop(_ data: Data, to pixelRect: Rect) throws -> Data {
        let image = try decodeOriented(data)
        let bounds = Rect(x: 0, y: 0, width: Double(image.width), height: Double(image.height))
        guard let r = bounds.intersection(pixelRect), r.width >= 1, r.height >= 1 else {
            throw ArrakisError.invalidImage("region is outside the image")
        }
        let cg = CGRect(x: r.x.rounded(.down), y: r.y.rounded(.down),
                        width: r.width.rounded(.up), height: r.height.rounded(.up))
        guard let cropped = image.cropping(to: cg) else { throw ArrakisError.invalidImage("crop failed") }
        return try pngData(cropped)
    }

    /// Downscaled JPEG for UI thumbnails, never model input.
    public static func thumbnail(_ data: Data, maxPixel: Int = 320) throws -> Data {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            throw ArrakisError.invalidImage("cannot decode")
        }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary) else {
            throw ArrakisError.invalidImage("thumbnail failed")
        }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw ArrakisError.io("cannot create JPEG encoder")
        }
        CGImageDestinationAddImage(dest, thumb, [kCGImageDestinationLossyCompressionQuality: 0.7] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw ArrakisError.io("JPEG encode failed") }
        return out as Data
    }
}

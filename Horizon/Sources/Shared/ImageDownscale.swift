import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// Shrink an image before it is uploaded to Supabase Storage. Copied from Orbit.
///
/// The photo pickers already downscale (`PhotosPickerItem.loadUploadJPEG`), but a
/// photo chosen through the Files importer (trip documents, a block's "File")
/// went up at full camera resolution and was re-downloaded in full by every
/// device that showed it. `prepared` is for those raw-file paths; a non-image
/// (PDF, text) returns nil and is uploaded untouched.
enum ImageDownscale {
    /// Re-encodes `data` as JPEG with its longest side at most `maxSide`.
    ///
    /// Returns nil when the bytes aren't a decodable image — a PDF, a zip, any
    /// non-image attachment — so callers upload the original untouched. Also
    /// returns the original when it is already small enough AND already JPEG,
    /// so a modest screenshot isn't needlessly re-compressed.
    static func jpeg(_ data: Data, maxSide: CGFloat = 1600, quality: CGFloat = 0.8) -> Data? {
        #if os(iOS)
        guard let img = UIImage(data: data) else { return nil }
        let longest = max(img.size.width, img.size.height)
        guard longest > maxSide else { return nil }
        let scale = maxSide / longest
        let size = CGSize(width: img.size.width * scale, height: img.size.height * scale)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let resized = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            img.draw(in: CGRect(origin: .zero, size: size))
        }
        return resized.jpegData(compressionQuality: quality)
        #else
        guard let src = NSImage(data: data) else { return nil }
        let longest = max(src.size.width, src.size.height)
        // `size` is in points: a Retina screenshot is half its pixel size there.
        let pixels = src.representations.map { max($0.pixelsWide, $0.pixelsHigh) }.max() ?? 0
        guard max(longest, CGFloat(pixels)) > maxSide else { return nil }
        let scale = maxSide / longest
        let size = NSSize(width: src.size.width * scale, height: src.size.height * scale)
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return nil }
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        src.draw(in: NSRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .jpeg, properties: [.compressionFactor: quality])
        #endif
    }

    /// An image ready to upload: the bytes, and the extension and content type
    /// that describe exactly those bytes.
    struct Prepared {
        let data: Data
        let fileExtension: String
        let contentType: String

    }

    /// Downscales a large image; keeps a small PNG or JPEG byte for byte; and
    /// re-encodes anything else (HEIC, TIFF) so the label is never wrong. nil
    /// when the bytes aren't a decodable image.
    static func prepared(_ data: Data) -> Prepared? {
        if let small = jpeg(data) { return Prepared(data: small, fileExtension: "jpg", contentType: "image/jpeg") }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let type = CGImageSourceGetType(source).flatMap({ UTType($0 as String) })
        else { return nil }
        if type == .png { return Prepared(data: data, fileExtension: "png", contentType: "image/png") }
        if type == .jpeg { return Prepared(data: data, fileExtension: "jpg", contentType: "image/jpeg") }

        let opaque: [CGImageAlphaInfo] = [.none, .noneSkipFirst, .noneSkipLast]
        let target: UTType = opaque.contains(image.alphaInfo) ? .jpeg : .png
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, target.identifier as CFString, 1, nil)
        else { return nil }
        // From the source, so the orientation tag travels with the pixels.
        CGImageDestinationAddImageFromSource(destination, source, 0, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return target == .png
            ? Prepared(data: output as Data, fileExtension: "png", contentType: "image/png")
            : Prepared(data: output as Data, fileExtension: "jpg", contentType: "image/jpeg")
    }
}

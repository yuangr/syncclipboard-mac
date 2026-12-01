import Foundation
import AppKit
import ImageIO
import UniformTypeIdentifiers
import OSLog

private final class LazyTIFFPasteboardProvider: NSObject, NSPasteboardItemDataProvider {
    private let pngData: Data

    init(pngData: Data) {
        self.pngData = pngData
    }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        guard type == .tiff,
              let imageSource = CGImageSourceCreateWithData(pngData as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(imageSource, 0, nil) else {
            return
        }

        autoreleasepool {
            let representation = NSBitmapImageRep(cgImage: cgImage)
            if let tiffData = representation.tiffRepresentation {
                item.setData(tiffData, forType: .tiff)
            }
        }
    }
}

public enum ImageProcessor {
    private static let logger = Logger(subsystem: "xyz.jericx.syncclipboard.mac", category: "ImageProcessor")
    private static let maxDecodedImageBytes: Int64 = 128 * 1024 * 1024

    private static var tempDirectory: URL {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("SyncClipboardTmp", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true, attributes: nil)
        return tempDir
    }

    /// Generates standard time-based image file name matching official SyncClipboard:
    /// e.g. "Image_20260921_231530_123.png"
    public static func createTimeBasedImageFileName() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd_HHmmss_SSS"
        return "Image_\(formatter.string(from: Date())).png"
    }

    public static func makeTemporaryFileURL(fileExtension: String) -> URL {
        let suffix = fileExtension.isEmpty ? "" : ".\(fileExtension)"
        return tempDirectory.appendingPathComponent("\(UUID().uuidString)\(suffix)")
    }

    /// Extracts clipboard image to a temporary PNG file using zero-decompression / ImageIO single-pass conversion.
    /// Returns (fileURL, fileName, fileSize, contentHash, profileHash) if valid image found.
    public static func processClipboardImage(pasteboard: NSPasteboard) -> (url: URL, fileName: String, size: Int64, contentHash: String, profileHash: String)? {
        let pngData = pasteboard.data(forType: .png)
        let tiffData = pngData == nil ? pasteboard.data(forType: .tiff) : nil
        return processClipboardImage(pngData: pngData, tiffData: tiffData)
    }

    public static func processClipboardImage(pngData: Data?, tiffData: Data?) -> (url: URL, fileName: String, size: Int64, contentHash: String, profileHash: String)? {
        return autoreleasepool {
            let maxSize = Preferences.shared.maxFileSizeBytes

            // 1. Try PNG first (direct passthrough, absolutely zero decoding)
            if let pngData = pngData {
                if Int64(pngData.count) > maxSize {
                    logger.warning("Clipboard PNG exceeds size limit (\(pngData.count) > \(maxSize))")
                    return nil
                }

                let fileName = createTimeBasedImageFileName()
                let targetURL = tempDirectory.appendingPathComponent(fileName)
                do {
                    try pngData.write(to: targetURL, options: .atomic)
                    let hashes = try HashHelper.fileProfileHashes(fileName: fileName, fileURL: targetURL)
                    return (url: targetURL, fileName: fileName, size: Int64(pngData.count), contentHash: hashes.contentHash, profileHash: hashes.profileHash)
                } catch {
                    logger.error("Failed to write clipboard PNG to temp file: \(error.localizedDescription)")
                    try? FileManager.default.removeItem(at: targetURL)
                    return nil
                }
            }

            // 2. Try TIFF (convert directly via ImageIO to PNG in a single pass)
            if let tiffData = tiffData {
                guard Int64(tiffData.count) <= maxDecodedImageBytes else {
                    logger.warning("Clipboard TIFF exceeds the decoded-memory safety limit.")
                    return nil
                }
                let fileName = createTimeBasedImageFileName()
                let targetURL = tempDirectory.appendingPathComponent(fileName)

                guard let imageSource = CGImageSourceCreateWithData(tiffData as CFData, nil) else {
                    logger.error("ImageIO failed to create image source from TIFF data")
                    return nil
                }

                guard isWithinDecodedMemoryLimit(imageSource) else {
                    logger.warning("Clipboard image dimensions exceed the decoded-memory safety limit.")
                    return nil
                }

                guard let destination = CGImageDestinationCreateWithURL(targetURL as CFURL, UTType.png.identifier as CFString, 1, nil) else {
                    logger.error("ImageIO failed to create image destination for PNG")
                    return nil
                }

                CGImageDestinationAddImageFromSource(destination, imageSource, 0, nil)
                guard CGImageDestinationFinalize(destination) else {
                    logger.error("ImageIO failed to finalize PNG destination")
                    try? FileManager.default.removeItem(at: targetURL)
                    return nil
                }

                guard let attr = try? FileManager.default.attributesOfItem(atPath: targetURL.path),
                      let fileSize = attr[.size] as? Int64 else {
                    try? FileManager.default.removeItem(at: targetURL)
                    return nil
                }

                if fileSize > maxSize {
                    logger.warning("Converted PNG exceeds size limit (\(fileSize) > \(maxSize))")
                    try? FileManager.default.removeItem(at: targetURL)
                    return nil
                }

                do {
                    let hashes = try HashHelper.fileProfileHashes(fileName: fileName, fileURL: targetURL)
                    return (url: targetURL, fileName: fileName, size: fileSize, contentHash: hashes.contentHash, profileHash: hashes.profileHash)
                } catch {
                    logger.error("Failed to calculate hashes for converted PNG: \(error.localizedDescription)")
                    try? FileManager.default.removeItem(at: targetURL)
                    return nil
                }
            }

            return nil
        }
    }

    /// Writes a downloaded image file to the local macOS pasteboard as PNG
    public static func writeImageToPasteboard(fileURL: URL, pasteboard: NSPasteboard) -> Bool {
        return autoreleasepool {
            guard let data = try? Data(contentsOf: fileURL, options: .mappedIfSafe) else {
                return false
            }

            pasteboard.clearContents()
            let item = NSPasteboardItem()
            item.setData(data, forType: .png)

            // TIFF can be many times larger than the compressed PNG. Generate it
            // only when a receiving application explicitly asks for that type.
            let provider = LazyTIFFPasteboardProvider(pngData: data)
            item.setDataProvider(provider, forTypes: [.tiff])
            return pasteboard.writeObjects([item])
        }
    }

    /// Cleans up any temporary files created by ImageProcessor
    public static func cleanupTempFiles() {
        let tempDir = tempDirectory
        if let files = try? FileManager.default.contentsOfDirectory(at: tempDir, includingPropertiesForKeys: nil) {
            for file in files {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    private static func isWithinDecodedMemoryLimit(_ source: CGImageSource) -> Bool {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
              let height = properties[kCGImagePropertyPixelHeight] as? NSNumber else {
            return false
        }

        let (pixels, pixelOverflow) = width.int64Value.multipliedReportingOverflow(by: height.int64Value)
        let (decodedBytes, byteOverflow) = pixels.multipliedReportingOverflow(by: 4)
        return !pixelOverflow && !byteOverflow && decodedBytes > 0 && decodedBytes <= maxDecodedImageBytes
    }

    /// Computes a lightweight pixel-content fingerprint (`<width>x<height>:<sha256>`)
    /// so visually identical images re-encoded by third-party tools (e.g. Logi Flow) can be deduplicated.
    public static func imageFingerprint(fileURL: URL) -> String? {
        return autoreleasepool {
            guard let imageSource = CGImageSourceCreateWithURL(fileURL as CFURL, nil),
                  isWithinDecodedMemoryLimit(imageSource),
                  let properties = CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
                  let height = properties[kCGImagePropertyPixelHeight] as? NSNumber,
                  let cgImage = CGImageSourceCreateImageAtIndex(imageSource, 0, nil) else {
                return nil
            }

            let sampleSide = 64
            let bytesPerRow = sampleSide * 4
            let byteCount = sampleSide * bytesPerRow
            var rgbaBytes = [UInt8](repeating: 0, count: byteCount)

            guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB() as CGColorSpace?,
                  let context = CGContext(
                      data: &rgbaBytes,
                      width: sampleSide,
                      height: sampleSide,
                      bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow,
                      space: colorSpace,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else {
                return nil
            }

            context.interpolationQuality = .low
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: sampleSide, height: sampleSide))

            let hash = HashHelper.sha256(data: Data(rgbaBytes))
            return "\(width.intValue)x\(height.intValue):\(hash)"
        }
    }
}

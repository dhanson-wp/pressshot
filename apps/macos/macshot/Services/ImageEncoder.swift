import Cocoa
import UniformTypeIdentifiers
import ImageIO
import WebP

/// Shared image encoding with user-configurable format, quality, and resolution.
enum ImageEncoder {

    enum Format: String, CaseIterable, Sendable {
        case png = "png"
        case jpeg = "jpeg"
        case heic = "heic"
        case webp = "webp"
        case avif = "avif"

        nonisolated var fileExtension: String {
            switch self {
            case .png: return "png"
            case .jpeg: return "jpg"
            case .heic: return "heic"
            case .webp: return "webp"
            case .avif: return "avif"
            }
        }

        nonisolated var utType: UTType {
            switch self {
            case .png: return .png
            case .jpeg: return .jpeg
            case .heic: return .heic
            case .webp: return .webP
            case .avif: return UTType("public.avif") ?? .image
            }
        }

        nonisolated var hasQuality: Bool {
            switch self {
            case .png: return false
            case .jpeg, .heic, .webp, .avif: return true
            }
        }

        /// Parses a file extension (`jpg` and `jpeg` both mean JPEG).
        nonisolated init?(fileExtension: String) {
            switch fileExtension.lowercased() {
            case "png": self = .png
            case "jpg", "jpeg": self = .jpeg
            case "webp": self = .webp
            case "heic": self = .heic
            case "avif": self = .avif
            default: return nil
            }
        }

        nonisolated var mimeType: String {
            switch self {
            case .png: return "image/png"
            case .jpeg: return "image/jpeg"
            case .heic: return "image/heic"
            case .webp: return "image/webp"
            case .avif: return "image/avif"
            }
        }

        /// Hosts only take PNG, JPEG and WebP; HEIC and AVIF upload as WebP.
        nonisolated var uploadFormat: Format {
            switch self {
            case .heic, .avif: return .webp
            case .png, .jpeg, .webp: return self
            }
        }

        /// WebP can't exceed 16,383 px on a side; larger output uses JPEG at the same quality.
        nonisolated func fitting(width: Int, height: Int) -> Format {
            guard self == .webp, width > ImageEncoder.webPMaximumDimension || height > ImageEncoder.webPMaximumDimension else { return self }
            return .jpeg
        }

        nonisolated var displayName: String {
            switch self {
            case .png: return "PNG"
            case .jpeg: return "JPEG"
            case .heic: return "HEIC"
            case .webp: return "WebP"
            case .avif: return "AVIF"
            }
        }
    }

    nonisolated static let defaultFormat: Format = .webp

    static var format: Format {
        if let raw = UserDefaults.standard.string(forKey: "imageFormat"),
           let fmt = Format(rawValue: raw),
           isFormatAvailable(fmt) {
            return fmt
        }
        return defaultFormat
    }

    /// Lossy quality 0.0–1.0 (used for JPEG, HEIC, WebP, and AVIF)
    static var quality: CGFloat {
        if let q = UserDefaults.standard.object(forKey: "imageQuality") as? Double {
            return q.isFinite ? CGFloat(max(0.1, min(1.0, q))) : 0.85
        }
        return 0.85
    }

    /// Whether to downscale Retina (2x) screenshots to standard (1x) resolution.
    static var downscaleRetina: Bool {
        UserDefaults.standard.object(forKey: "downscaleRetina") as? Bool ?? true
    }

    static var fileExtension: String { format.fileExtension }
    static var utType: UTType { format.utType }

    nonisolated static var availableFormats: [Format] {
        Format.allCases.filter { isFormatAvailable($0) }
    }

    nonisolated static func isFormatAvailable(_ format: Format) -> Bool {
        switch format {
        case .png, .jpeg, .heic, .webp:
            return true
        case .avif:
            // Native ImageIO AVIF encode support is OS-provided. Keep the UI and
            // saved default gated so older supported macOS versions never expose
            // a format that cannot be written.
            guard #available(macOS 13.0, *) else { return false }
            let identifiers = CGImageDestinationCopyTypeIdentifiers() as NSArray
            return identifiers.contains("public.avif")
        }
    }

    /// Owns immutable pixels and settings from the instant the user requests
    /// output. AppKit stays on the main actor; encoding can run on a worker.
    struct PreparedImage: Sendable {
        let image: HistoryImageSnapshot.Image
        let format: Format
        let quality: CGFloat
        let downscaleRetina: Bool

        /// `format` is the requested format; the stored one can be JPEG when
        /// WebP can't hold the output size, so extension, MIME type and bytes agree.
        nonisolated private init(image: HistoryImageSnapshot.Image, format: Format, quality: CGFloat, downscaleRetina: Bool) {
            self.image = image
            let size = Self.outputSize(of: image, downscaleRetina: downscaleRetina)
            self.format = format.fitting(width: size.width, height: size.height)
            self.quality = quality
            self.downscaleRetina = downscaleRetina
        }

        /// Same pixels, quality and resolution choice, in a format upload hosts accept.
        nonisolated func forUpload() -> PreparedImage {
            PreparedImage(image: image, format: format.uploadFormat, quality: quality, downscaleRetina: downscaleRetina)
        }

        @MainActor init(_ source: NSImage) throws {
            self.init(image: try HistoryImageSnapshot.Image(source), format: ImageEncoder.format,
                      quality: ImageEncoder.quality, downscaleRetina: ImageEncoder.downscaleRetina)
        }

        /// Pixel size `pixelsForEncoding()` produces: halved to the point size
        /// for Retina captures when 1x is on, otherwise the captured pixels.
        nonisolated private static func outputSize(of image: HistoryImageSnapshot.Image, downscaleRetina: Bool) -> (width: Int, height: Int) {
            let pixels = image.pixels
            guard downscaleRetina, Double(pixels.width) > image.pointSize.width,
                  Double(pixels.height) > image.pointSize.height else { return (pixels.width, pixels.height) }
            // Clamp before converting to Int; malformed point sizes must not
            // trap, overflow a row stride or allocate an enormous bitmap.
            return (max(1, Int(min(Double(pixels.width), image.pointSize.width))),
                    max(1, Int(min(Double(pixels.height), image.pointSize.height))))
        }

        nonisolated func pixelsForEncoding() throws -> CGImage {
            let pixels = image.pixels
            let size = Self.outputSize(of: image, downscaleRetina: downscaleRetina)
            guard size.width != pixels.width || size.height != pixels.height else { return pixels }
            return try HistoryImageSnapshot.Image.render(pixels, width: size.width, height: size.height)
        }

        /// Encodes into a private temp file (`pressshot_upload_<UUID>.<ext>`, 0o600) for the caller to delete.
        nonisolated func writeTemporaryUploadFile() throws -> URL {
            guard let data = encode() else { throw CocoaError(.fileWriteUnknown) }
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("pressshot_upload_" + UUID().uuidString + "." + format.fileExtension)
            do {
                try data.write(to: file, options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            } catch { try? FileManager.default.removeItem(at: file); throw error }
            return file
        }

        nonisolated func encode() -> Data? {
            guard let pixels = try? pixelsForEncoding() else { return nil }
            return encode(pixels: pixels)
        }

        nonisolated func encode(pixels: CGImage) -> Data? {
            switch format {
            case .png: return ImageEncoder.encodeWithCGImageDestination(cgImage: pixels, type: "public.png", lossyQuality: nil)
            case .jpeg: return ImageEncoder.encodeWithCGImageDestination(cgImage: pixels, type: "public.jpeg", lossyQuality: quality)
            case .heic: return ImageEncoder.encodeWithCGImageDestination(cgImage: pixels, type: "public.heic", lossyQuality: quality)
            case .avif: return ImageEncoder.encodeWithCGImageDestination(cgImage: pixels, type: "public.avif", lossyQuality: quality)
            case .webp: return ImageEncoder.encodeWebP(cgImage: pixels, quality: quality)
            }
        }
    }

    static func encode(_ image: NSImage) -> Data? {
        (try? PreparedImage(image))?.encode()
    }

    /// Encodes with the current settings and returns the extension that
    /// matches the bytes, which can differ from `fileExtension` (WebP too
    /// large for the format is written as JPEG).
    static func encodeFile(_ image: NSImage) -> (data: Data, fileExtension: String)? {
        guard let prepared = try? PreparedImage(image), let data = prepared.encode() else { return nil }
        return (data, prepared.format.fileExtension)
    }

    /// Encode WebP via Swift-WebP (libwebp).
    /// Uses a raw RGBA buffer: the library's NSImage path has a bug
    /// (assumes RGB stride and logical size instead of pixel size).
    nonisolated private static func encodeWebP(cgImage srcImage: CGImage, quality: CGFloat) -> Data? {
        let w = srcImage.width
        let h = srcImage.height
        // WebP cannot exceed 16383 px per side; refuse before allocating.
        guard w > 0, h > 0, w <= webPMaximumDimension, h <= webPMaximumDimension else { return nil }
        let stride = w * 4
        let (byteCount, overflow) = stride.multipliedReportingOverflow(by: h)
        // Fallible allocation: a huge capture must fail the save, not the app.
        guard !overflow, let memory = calloc(byteCount, 1) else { return nil }
        defer { free(memory) }
        // CGContext only draws premultiplied RGBA, but libwebp expects straight
        // alpha: without undoing it, semi-transparent edges encode darker.
        let cs = srcImage.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(
            data: memory, width: w, height: h,
            bitsPerComponent: 8, bytesPerRow: stride,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.draw(srcImage, in: CGRect(x: 0, y: 0, width: w, height: h))
        let pixels = memory.bindMemory(to: UInt8.self, capacity: byteCount)
        unpremultiplyRGBA(UnsafeMutableBufferPointer(start: pixels, count: byteCount))

        let config = WebPEncoderConfig.preset(.picture, quality: Float(quality * 100))
        return try? WebPEncoder().encode(RGBA: pixels, config: config, originWidth: w, originHeight: h, stride: stride)
    }

    nonisolated static let webPMaximumDimension = 16_383

    /// Converts premultiplied RGBA8 to straight alpha in place, rounding to nearest.
    nonisolated static func unpremultiplyRGBA(_ pixels: UnsafeMutableBufferPointer<UInt8>) {
        var index = 0
        while index + 3 < pixels.count {
            let alpha = Int(pixels[index + 3])
            if alpha > 0 && alpha < 255 {
                for channel in 0..<3 {
                    let value = (Int(pixels[index + channel]) * 255 + alpha / 2) / alpha
                    pixels[index + channel] = UInt8(min(255, value))
                }
            }
            index += 4
        }
    }

    /// Generic CGImageDestination encoder — embeds the source color profile.
    /// The CGImage already carries its display's ICC profile (e.g. Display P3).
    /// CGImageDestination embeds it automatically — no pixel conversion needed.
    nonisolated static func encodeWithCGImageDestination(cgImage: CGImage, type: String, lossyQuality: CGFloat?) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data as CFMutableData, type as CFString, 1, nil) else { return nil }

        var properties: [String: Any] = [:]
        if let q = lossyQuality {
            properties[kCGImageDestinationLossyCompressionQuality as String] = q
        }

        CGImageDestinationAddImage(dest, cgImage, properties as CFDictionary)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }

    // MARK: - Clipboard

    private static let clipboardGenerationLock = NSLock()
    private static var clipboardGeneration = 0

    /// No file URL: it points into our sandbox, which Teams/RDP/web apps prefer but can't read (#309, #393).
    /// Opt-in: also offer the configured format (e.g. AVIF) to apps that read it (#373).
    static var clipboardIncludesImageFormat: Bool {
        UserDefaults.standard.bool(forKey: "clipboardIncludesImageFormat")
    }

    static func copyToClipboard(_ image: NSImage) {
        let pasteboard = NSPasteboard.general
        let generation = beginClipboardCopy()
        let changeCount = pasteboard.changeCount
        let includeFormat = clipboardIncludesImageFormat
        guard let prepared = try? PreparedImage(image) else { return }

        DispatchQueue.global(qos: .userInitiated).async {
            let representations = clipboardRepresentations(for: prepared, includeConfiguredFormat: includeFormat)
            guard !representations.isEmpty else { return }

            DispatchQueue.main.async {
                guard isCurrentClipboardCopy(generation), pasteboard.changeCount == changeCount else { return }
                writeImagePasteboard(pasteboard, representations: representations)
            }
        }
    }

    /// Pasteboard flavors in preference order. PNG and TIFF are always present
    /// so apps that only read those (Teams, browsers, RDP) keep working; the
    /// configured format goes first when opted in so apps that read it get the
    /// smaller file. Returns nothing only if PNG encoding fails.
    nonisolated static func clipboardRepresentations(for prepared: PreparedImage,
                                                     includeConfiguredFormat: Bool) -> [(type: NSPasteboard.PasteboardType, data: Data)] {
        guard let pixels = try? prepared.pixelsForEncoding(),
              let pngData = encodeWithCGImageDestination(cgImage: pixels, type: "public.png", lossyQuality: nil) else {
            return []
        }
        var representations: [(type: NSPasteboard.PasteboardType, data: Data)] = []
        if includeConfiguredFormat, prepared.format != .png,
           let data = prepared.encode(pixels: pixels) {
            representations.append((NSPasteboard.PasteboardType(prepared.format.utType.identifier), data))
        }
        representations.append((.png, pngData))
        if let tiffData = encodeWithCGImageDestination(cgImage: pixels, type: "public.tiff", lossyQuality: nil) {
            representations.append((.tiff, tiffData))
        }
        return representations
    }

    private static func beginClipboardCopy() -> Int {
        clipboardGenerationLock.lock()
        defer { clipboardGenerationLock.unlock() }
        clipboardGeneration += 1
        return clipboardGeneration
    }

    private static func isCurrentClipboardCopy(_ generation: Int) -> Bool {
        clipboardGenerationLock.lock()
        defer { clipboardGenerationLock.unlock() }
        return generation == clipboardGeneration
    }

    static func writeImagePasteboard(
        _ pasteboard: NSPasteboard,
        representations: [(type: NSPasteboard.PasteboardType, data: Data)]
    ) {
        // declareTypes clears the pasteboard itself. A clearContents() before it
        // counts as a second change, and clipboard managers that watch
        // changeCount recorded every copy twice (#483).
        pasteboard.declareTypes(representations.map(\.type), owner: nil)
        for representation in representations {
            pasteboard.setData(representation.data, forType: representation.type)
        }
    }
}

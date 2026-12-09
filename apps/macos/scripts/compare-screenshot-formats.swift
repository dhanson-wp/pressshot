// Compares screenshot file sizes by format on a synthetic 2880 x 1800 Retina capture.
// Run: swiftc -O scripts/compare-screenshot-formats.swift -o /tmp/compare-formats && /tmp/compare-formats <output-dir>
// PNG and JPEG go through ImageIO with the app's properties (JPEG quality 0.85).
// WebP is encoded with the cwebp CLI (-preset picture -q 85), the same libwebp
// preset and quality the app uses via Swift-WebP, because the package can't be
// linked into a standalone script. 1x is a high-quality downscale to half size,
// as HistoryImageSnapshot.Image.render does. Each variant also gets a crop of the
// small-text region, decoded from the written file and scaled to one display size.
import Foundation
import CoreGraphics
import CoreText
import ImageIO
import UniformTypeIdentifiers

struct RNG { var s: UInt64
    mutating func next() -> UInt64 { s &+= 0x9E3779B97F4A7C15; var z = s; z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9; z = (z ^ (z >> 27)) &* 0x94D049BB133111EB; return z ^ (z >> 31) }
    mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }
}

let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
func makeContext(_ w: Int, _ h: Int) -> CGContext {
    CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: srgb,
              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
}
func color(_ r: Int, _ g: Int, _ b: Int, _ a: Double = 1) -> CGColor {
    CGColor(colorSpace: srgb, components: [CGFloat(r) / 255, CGFloat(g) / 255, CGFloat(b) / 255, CGFloat(a)])!
}

let W = 1440.0, H = 900.0 // points
func drawCapture() -> CGImage {
    let ctx = makeContext(2880, 1800)
    ctx.scaleBy(x: 2, y: 2)
    // y helper: top-based rect to CG rect
    func rect(_ x: Double, _ top: Double, _ w: Double, _ h: Double) -> CGRect { CGRect(x: x, y: H - top - h, width: w, height: h) }
    func fill(_ c: CGColor, _ r: CGRect) { ctx.setFillColor(c); ctx.fill(r) }
    func text(_ s: String, _ x: Double, _ top: Double, size: CGFloat, bold: Bool = false, _ c: CGColor) {
        let font = CTFontCreateUIFontForLanguage(bold ? .emphasizedSystem : .system, size, nil)!
        let attrs: [NSAttributedString.Key: Any] = [.init(kCTFontAttributeName as String): font, .init(kCTForegroundColorAttributeName as String): c]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: attrs))
        ctx.textPosition = CGPoint(x: x, y: H - top - Double(size) * 0.8)
        CTLineDraw(line, ctx)
    }
    ctx.setShouldSmoothFonts(true); ctx.setShouldAntialias(true)

    fill(color(236, 236, 238), rect(0, 0, W, H))
    // title bar and toolbar
    fill(color(246, 246, 247), rect(0, 0, W, 52))
    for (i, c) in [color(255, 95, 87), color(254, 188, 46), color(40, 200, 64)].enumerated() {
        ctx.setFillColor(c); ctx.fillEllipse(in: rect(16 + Double(i) * 20, 18, 12, 12))
    }
    text("Quarterly report - Editor", 600, 18, size: 13, bold: true, color(40, 40, 44))
    fill(color(230, 230, 232), rect(0, 52, W, 36))
    for i in 0..<9 {
        fill(color(210 - i * 3, 214, 222), rect(16 + Double(i) * 44, 58, 32, 24))
        text(["B", "I", "U", "S", "A", "#", "<>", "=", "~"][i], 28 + Double(i) * 44, 64, size: 11, color(60, 60, 66))
    }
    // sidebar
    fill(color(226, 228, 233), rect(0, 88, 260, H - 88))
    let names = ["Overview", "Posts", "Media library", "Pages", "Comments", "Appearance", "Plugins", "Users", "Tools", "Settings"]
    for (i, n) in names.enumerated() {
        if i == 1 { fill(color(60, 110, 220), rect(8, 100 + Double(i) * 30, 244, 26)) }
        text(n, 24, 107 + Double(i) * 30, size: 13, color(i == 1 ? 255 : 40, i == 1 ? 255 : 40, i == 1 ? 255 : 46))
    }
    // main: small-text rows (11 pt and 13 pt), the crop region lives here
    fill(color(255, 255, 255), rect(260, 88, 640, H - 88))
    let words = ["render", "frame", "buffer", "request", "config", "update", "index", "value", "total", "status", "queue", "token"]
    var rng = RNG(s: 42)
    for row in 0..<34 {
        let top = 104 + Double(row) * 21
        let size: CGFloat = row % 3 == 0 ? 13 : 11
        var line = "\(String(format: "%02d", row + 1))  "
        for _ in 0..<(8 + Int(rng.unit() * 6)) { line += words[Int(rng.unit() * Double(words.count))] + " " }
        text(line, 280, top, size: size, bold: row % 3 == 0, color(30, 30, 34))
        if row % 4 == 0 { fill(color(225, 225, 230), rect(280, top + 17, 600, 1)) } // thin 1 px line (2 device px)
    }
    // right column: flat fills, cards, thin lines
    fill(color(244, 246, 250), rect(900, 88, 540, H - 88))
    for i in 0..<4 {
        fill(color(255, 255, 255), rect(920, 108 + Double(i) * 70, 500, 56))
        fill(color(220, 224, 232), rect(920, 108 + Double(i) * 70, 500, 0.5))
        fill([color(60, 110, 220), color(40, 170, 120), color(240, 160, 50), color(200, 70, 90)][i], rect(932, 120 + Double(i) * 70, 32, 32))
        text("Metric \(i + 1)   \(1200 + i * 317) events", 980, 126 + Double(i) * 70, size: 13, color(30, 30, 34))
        text("Updated \(i + 2) minutes ago", 980, 144 + Double(i) * 70, size: 11, color(110, 110, 118))
    }
    // gradient plus seeded noise "photo"
    let photo = rect(920, 410, 500, 340)
    ctx.saveGState(); ctx.clip(to: photo)
    let grad = CGGradient(colorsSpace: srgb, colors: [color(30, 60, 140), color(220, 120, 80), color(250, 220, 140)] as CFArray, locations: [0, 0.6, 1])!
    ctx.drawLinearGradient(grad, start: CGPoint(x: 920, y: H - 410), end: CGPoint(x: 1420, y: H - 750), options: [])
    for _ in 0..<26000 {
        let x = 920 + rng.unit() * 500, y = 410 + rng.unit() * 340, r = 0.5 + rng.unit() * 2.2
        let v = Int(rng.unit() * 255)
        ctx.setFillColor(color(v, (v * 3 / 4) & 255, 255 - v, 0.18))
        ctx.fillEllipse(in: CGRect(x: x, y: H - y, width: r, height: r))
    }
    ctx.restoreGState()
    return ctx.makeImage()!
}

func downscale(_ img: CGImage, to w: Int, _ h: Int) -> CGImage {
    let ctx = makeContext(w, h); ctx.interpolationQuality = .high
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h)); return ctx.makeImage()!
}
func imageIO(_ img: CGImage, _ type: UTType, quality: Double?) -> Data {
    let data = NSMutableData()
    let dest = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)!
    var props: [String: Any] = [:]
    if let q = quality { props[kCGImageDestinationLossyCompressionQuality as String] = q }
    CGImageDestinationAddImage(dest, img, props as CFDictionary)
    precondition(CGImageDestinationFinalize(dest)); return data as Data
}
func run(_ tool: String, _ args: [String]) -> Bool {
    let p = Process(); p.executableURL = URL(fileURLWithPath: tool); p.arguments = args
    p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
    try? p.run(); p.waitUntilExit(); return p.terminationStatus == 0
}
func webP(_ img: CGImage, quality: Int, dir: URL, name: String) -> Data {
    let png = dir.appendingPathComponent(name + ".src.png"), out = dir.appendingPathComponent(name + ".webp")
    try! imageIO(img, .png, quality: nil).write(to: png)
    guard run("/opt/homebrew/bin/cwebp", ["-quiet", "-preset", "picture", "-q", "\(quality)", png.path, "-o", out.path]) else { fatalError("cwebp failed") }
    try? FileManager.default.removeItem(at: png)
    return try! Data(contentsOf: out)
}

// MARK: main
guard CommandLine.arguments.count > 1 else { print("usage: compare-formats <output-dir>"); exit(2) }
let dir = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
let full = drawCapture(), half = downscale(full, to: 1440, 900)

struct Variant { let name: String; let ext: String; let scale: Int; let data: Data; let pixels: CGImage }
let variants = [
    Variant(name: "png-2x", ext: "png", scale: 2, data: imageIO(full, .png, quality: nil), pixels: full),
    Variant(name: "png-1x", ext: "png", scale: 1, data: imageIO(half, .png, quality: nil), pixels: half),
    Variant(name: "jpeg85-1x", ext: "jpg", scale: 1, data: imageIO(half, .jpeg, quality: 0.85), pixels: half),
    Variant(name: "webp85-1x", ext: "webp", scale: 1, data: webP(half, quality: 85, dir: dir, name: "webp85-1x"), pixels: half),
    Variant(name: "webp85-2x", ext: "webp", scale: 2, data: webP(full, quality: 85, dir: dir, name: "webp85-2x"), pixels: full),
]

// Small-text region in points (top-based): x 280...520, y 104...184.
let cropPts = CGRect(x: 280, y: 104, width: 240, height: 80)
print("Synthetic capture 2880x1800 px (1440x900 pt). WebP: cwebp -preset picture -q 85.")
print("variant".padding(toLength: 12, withPad: " ", startingAt: 0) + "pixels".padding(toLength: 12, withPad: " ", startingAt: 0)
      + "bytes".padding(toLength: 10, withPad: " ", startingAt: 0) + "KB".padding(toLength: 9, withPad: " ", startingAt: 0) + "% of PNG 2x")
let base = Double(variants[0].data.count)
for v in variants {
    let file = dir.appendingPathComponent("\(v.name).\(v.ext)")
    try v.data.write(to: file)
    // Decode the written file, crop the text region, scale to one display size (nearest neighbour keeps pixels visible).
    if let src = CGImageSourceCreateWithURL(file as CFURL, nil), let decoded = CGImageSourceCreateImageAtIndex(src, 0, nil) {
        let s = Double(decoded.width) / W
        let r = CGRect(x: cropPts.minX * s, y: cropPts.minY * s, width: cropPts.width * s, height: cropPts.height * s)
        if let cropped = decoded.cropping(to: r) {
            let ctx = makeContext(960, 320); ctx.interpolationQuality = .none
            ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: 960, height: 320))
            try imageIO(ctx.makeImage()!, .png, quality: nil).write(to: dir.appendingPathComponent("\(v.name)-crop.png"))
        }
    }
    let px = "\(v.pixels.width)x\(v.pixels.height)"
    let kb = String(format: "%.1f", Double(v.data.count) / 1024)
    let pct = String(format: "%.1f%%", Double(v.data.count) / base * 100)
    print(v.name.padding(toLength: 12, withPad: " ", startingAt: 0) + px.padding(toLength: 12, withPad: " ", startingAt: 0)
          + "\(v.data.count)".padding(toLength: 10, withPad: " ", startingAt: 0) + kb.padding(toLength: 9, withPad: " ", startingAt: 0) + pct)
}
print("Files and *-crop.png written to \(dir.path)")

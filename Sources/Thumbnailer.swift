import AppKit
import ImageIO
import Photos

/// Everything we learn from decoding one picture once.
struct Decoded {
    var width: Int, height: Int
    var mini: [UInt16]      // 64px square, RGB565, full mip chain
    var jpeg: Data          // up to 320px, for close-ups
    var L: Float, a: Float, b: Float, hue: Float
}

enum Mini {
    static let side = 64
    static let levels = 7
    static let texels = 5461            // 64² + 32² + … + 1
    static let bytes = texels * 2
}

let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

enum Thumbnailer {
    static let hiSide = 320

    /// Print-size files take seconds each; the library gives them their own lane.
    static func isHuge(_ path: String) -> Bool {
        guard !path.hasPrefix(PhotosSource.scheme),
              let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int else { return false }
        return w * h > 30_000_000
    }

    static func decode(path: String) -> Decoded? {
        if path.hasPrefix(PhotosSource.scheme) {
            guard let (img, w, h) = PhotosSource.thumbnail(path, side: hiSide) else { return nil }
            return finish(img, w, h)
        }
        let url = URL(fileURLWithPath: path)
        if url.pathExtension.lowercased() == "svg" { return decodeSVG(url) }

        let opts = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let src = CGImageSourceCreateWithURL(url as CFURL, opts),
              CGImageSourceGetCount(src) > 0 else { return nil }
        // Icon files hold several sizes; the primary one is the picture itself.
        let index = CGImageSourceGetPrimaryImageIndex(src)
        guard let props = CGImageSourceCopyPropertiesAtIndex(src, index, opts) as? [CFString: Any],
              var w = props[kCGImagePropertyPixelWidth] as? Int,
              var h = props[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0 else { return nil }
        if let o = props[kCGImagePropertyOrientation] as? Int, o >= 5 { swap(&w, &h) }

        guard let img = downsample(src, index, side: hiSide, raw: isRaw(url)) else { return nil }
        return finish(img, w, h)
    }

    static func isRaw(_ url: URL) -> Bool {
        ["cr2", "cr3", "nef", "arw", "dng", "raf", "orf", "rw2"].contains(url.pathExtension.lowercased())
    }

    static func downsample(_ src: CGImageSource, _ index: Int, side: Int, raw: Bool) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(src, index, [
            // Camera RAW files carry a full preview; developing them would take seconds each.
            (raw ? kCGImageSourceCreateThumbnailFromImageIfAbsent : kCGImageSourceCreateThumbnailFromImageAlways): true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: side,
        ] as CFDictionary)
    }

    /// Large version for the opened print.
    static func full(path: String, side: Int) -> CGImage? {
        if path.hasPrefix(PhotosSource.scheme) { return PhotosSource.thumbnail(path, side: side, network: true)?.0 }
        let url = URL(fileURLWithPath: path)
        if url.pathExtension.lowercased() == "svg" { return rasterSVG(url, side: side)?.0 }
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return downsample(src, CGImageSourceGetPrimaryImageIndex(src), side: side, raw: isRaw(url))
    }

    private static func rasterSVG(_ url: URL, side: Int) -> (CGImage, Int, Int)? {
        guard let ns = NSImage(contentsOf: url), ns.size.width > 0, ns.size.height > 0,
              ns.size.width.isFinite, ns.size.height.isFinite else { return nil }
        let k = CGFloat(side) / max(ns.size.width, ns.size.height)
        let w = max(1, Int(ns.size.width * k)), h = max(1, Int(ns.size.height * k))
        guard let ctx = context(w, h) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        ns.draw(in: CGRect(x: 0, y: 0, width: w, height: h))
        NSGraphicsContext.restoreGraphicsState()
        guard let out = ctx.makeImage() else { return nil }
        return (out, Int(ns.size.width.rounded(.up)), Int(ns.size.height.rounded(.up)))
    }

    private static func decodeSVG(_ url: URL) -> Decoded? {
        guard let (img, w, h) = rasterSVG(url, side: hiSide) else { return nil }
        return finish(img, w, h)
    }

    static func context(_ w: Int, _ h: Int) -> CGContext? {
        let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: sRGB,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        c?.interpolationQuality = .high
        return c
    }

    private static func finish(_ img: CGImage, _ w: Int, _ h: Int) -> Decoded? {
        let s = Mini.side
        guard let ctx = context(s, s) else { return nil }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: s, height: s))
        guard let raw = ctx.data else { return nil }
        let px = raw.bindMemory(to: UInt8.self, capacity: s * s * 4)

        // Transparent art needs a backing: white normally, dark when the art itself is pale.
        var alpha: Float = 0, luma: Float = 0
        for i in 0..<(s * s) {
            alpha += Float(px[i*4+3]) / 255
            luma += (Float(px[i*4]) * 0.3 + Float(px[i*4+1]) * 0.59 + Float(px[i*4+2]) * 0.11) / 255
        }
        let coverage = alpha / Float(s * s)
        if coverage < 0.002 { return nil }      // nothing visible in it
        let backing: Float = (coverage < 0.95 && luma / alpha > 0.78) ? 0.11 : 1

        var level = [SIMD3<Float>](repeating: .zero, count: s * s)
        for i in 0..<(s * s) {
            let under = backing * (1 - Float(px[i*4+3]) / 255)
            level[i] = SIMD3(Float(px[i*4]), Float(px[i*4+1]), Float(px[i*4+2])) / 255 + under
        }
        let (L, a, b, hue) = tone(level)

        var mini = [UInt16](); mini.reserveCapacity(Mini.texels)
        var side = s
        while true {
            for c in level {
                let q = simd_clamp(c, .zero, .one)
                mini.append(UInt16(q.x * 31 + 0.5) << 11 | UInt16(q.y * 63 + 0.5) << 5 | UInt16(q.z * 31 + 0.5))
            }
            if side == 1 { break }
            let n = side / 2
            var next = [SIMD3<Float>](repeating: .zero, count: n * n)
            for y in 0..<n { for x in 0..<n {
                let i = y * 2 * side + x * 2
                next[y*n + x] = (level[i] + level[i+1] + level[i+side] + level[i+side+1]) * 0.25
            } }
            level = next; side = n
        }

        guard let out = context(img.width, img.height) else { return nil }
        let r = CGRect(x: 0, y: 0, width: img.width, height: img.height)
        let g = CGFloat(backing)
        out.setFillColor(CGColor(colorSpace: sRGB, components: [g, g, g, 1])!)
        out.fill(r); out.draw(img, in: r)
        guard let flat = out.makeImage() else { return nil }
        let data = NSMutableData()
        guard let dst = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dst, flat, [kCGImageDestinationLossyCompressionQuality: 0.66] as CFDictionary)
        guard CGImageDestinationFinalize(dst) else { return nil }
        return Decoded(width: w, height: h, mini: mini, jpeg: data as Data, L: L, a: a, b: b, hue: hue)
    }

    /// Mean colour in OKLab, with hue taken from the most colourful parts so that
    /// a red coat on a grey street still files under red.
    private static func tone(_ px: [SIMD3<Float>]) -> (Float, Float, Float, Float) {
        var sum = SIMD3<Float>.zero, vivid = SIMD2<Float>.zero
        for i in stride(from: 0, to: px.count, by: 3) {
            let lab = oklab(px[i])
            sum += lab
            let c = (lab.y * lab.y + lab.z * lab.z).squareRoot()
            vivid += SIMD2(lab.y, lab.z) * c
        }
        let m = sum / Float((px.count + 2) / 3)
        return (m.x, m.y, m.z, atan2(vivid.y, vivid.x))
    }

    static func oklab(_ c: SIMD3<Float>) -> SIMD3<Float> {
        func lin(_ v: Float) -> Float { v <= 0.04045 ? v / 12.92 : powf((v + 0.055) / 1.055, 2.4) }
        let r = lin(c.x), g = lin(c.y), b = lin(c.z)
        let l = cbrtf(0.4122214708*r + 0.5363325363*g + 0.0514459929*b)
        let m = cbrtf(0.2119034982*r + 0.6806995451*g + 0.1073969566*b)
        let s = cbrtf(0.0883024619*r + 0.2817188376*g + 0.6299787005*b)
        return SIMD3(0.2104542553*l + 0.7936177850*m - 0.0040720468*s,
                     1.9779984951*l - 2.4285922050*m + 0.4505937099*s,
                     0.0259040371*l + 0.7827717662*m - 0.8086757660*s)
    }
}

/// Apple Photos, only touched after the user opts in.
enum PhotosSource {
    static let scheme = "photos://"

    static func list() -> [Found] {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard status == .authorized || status == .limited else { return [] }
        var out = [Found]()
        PHAsset.fetchAssets(with: .image, options: nil).enumerateObjects { a, _, _ in
            out.append(Found(path: scheme + a.localIdentifier, size: 0,
                             modified: a.modificationDate?.timeIntervalSince1970 ?? 0,
                             created: a.creationDate?.timeIntervalSince1970 ?? 0))
        }
        return out
    }

    static func thumbnail(_ path: String, side: Int, network: Bool = false) -> (CGImage, Int, Int)? {
        let id = String(path.dropFirst(scheme.count))
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else { return nil }
        let o = PHImageRequestOptions()
        o.isSynchronous = true; o.isNetworkAccessAllowed = network
        o.deliveryMode = .highQualityFormat; o.resizeMode = .exact
        var out: CGImage?
        PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: side, height: side),
                                              contentMode: .aspectFit, options: o) { img, _ in
            out = img?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        }
        return out.map { ($0, asset.pixelWidth, asset.pixelHeight) }
    }
}

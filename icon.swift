// Draws the app icon: a small globe of colour prints, held up with blue tape.
import AppKit
let S = 1024.0
let ctx = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
let plate = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 186, cornerHeight: 186, transform: nil)
ctx.saveGState(); ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: CGColor(gray: 0, alpha: 0.28))
ctx.addPath(plate); ctx.setFillColor(CGColor(srgbRed: 0.988, green: 0.988, blue: 0.984, alpha: 1)); ctx.fillPath(); ctx.restoreGState()
ctx.addPath(plate); ctx.clip()
let R = 300.0, tilt = 0.34, cell = 0.30
func project(_ lat: Double, _ lon: Double) -> (CGPoint, Double) {
    let x = cos(lat) * sin(lon), y = sin(lat), z = cos(lat) * cos(lon)
    let y2 = y * cos(tilt) - z * sin(tilt), z2 = y * sin(tilt) + z * cos(tilt)
    let k = 4.2 / (4.2 - z2)
    return (CGPoint(x: 512 + x * R * k * 0.97, y: 490 + y2 * R * k * 0.97), z2)
}
for front in [false, true] {
    for r in -4...4 {
        let lat = Double(r) * cell * 1.08
        let n = max(3, Int((2 * Double.pi * cos(lat) / cell).rounded()))
        for j in 0..<n {
            let lon = Double(j) / Double(n) * 2 * .pi
            let (_, z) = project(lat, lon)
            guard (z > 0.12) == front else { continue }
            let h = cell * 0.41, w = h / cos(lat)
            let p = [(-1.0, -1.0), (1.0, -1.0), (1.0, 1.0), (-1.0, 1.0)].map { project(lat + $0.1 * h, lon + $0.0 * w).0 }
            var c = NSColor(hue: (lon / (2 * .pi) + 0.55).truncatingRemainder(dividingBy: 1), saturation: 0.72 - Double(abs(r)) * 0.05, brightness: min(1, 0.80 + Double(r) * 0.055), alpha: 1)
            if !front { c = c.withAlphaComponent(0.10) }
            ctx.move(to: p[0]); p.dropFirst().forEach { ctx.addLine(to: $0) }; ctx.closePath()
            ctx.setFillColor(c.cgColor); ctx.fillPath()
        }
    }
}
ctx.saveGState(); ctx.translateBy(x: 512, y: 796); ctx.rotate(by: 0.05)
ctx.setFillColor(CGColor(srgbRed: 0.188, green: 0.447, blue: 0.937, alpha: 1))
let t: [(Double, Double)] = [(-108, -44), (-40, -48), (30, -43), (106, -47), (100, -10), (110, 16), (103, 46), (20, 43), (-50, 48), (-110, 44), (-102, 10)]
ctx.move(to: CGPoint(x: t[0].0, y: t[0].1)); t.dropFirst().forEach { ctx.addLine(to: CGPoint(x: $0.0, y: $0.1)) }; ctx.closePath(); ctx.fillPath(); ctx.restoreGState()
let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))

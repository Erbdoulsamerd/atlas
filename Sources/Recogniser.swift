import CoreML
import CoreGraphics
import Accelerate

/// SigLIP 2, for what the recogniser in macOS does not know: garments, mockups, logos and design work.
/// `tags.txt` lists each tag as "name;cut-off|description|description…"; `words.bin` holds the descriptions
/// already turned into numbers, so only the half of the model that reads pictures is needed.
final class Recogniser {
    private struct Tag { var name: String; var cutoff: Float; var rows: Range<Int> }
    private static let width = 768, side = 256
    private let model: MLModel
    private let words: [Float]
    private let tags: [Tag]

    /// Takes a few seconds; make one when there are pictures to look at and let it go afterwards.
    init?() {
        let config = MLModelConfiguration(); config.computeUnits = .cpuAndNeuralEngine
        guard let dir = Bundle.main.resourceURL?.appendingPathComponent("Model"),
              let list = try? String(contentsOf: dir.appendingPathComponent("tags.txt"), encoding: .utf8),
              let data = try? Data(contentsOf: dir.appendingPathComponent("words.bin")),
              let model = try? MLModel(contentsOf: dir.appendingPathComponent("Pictures.mlmodelc"), configuration: config) else { return nil }
        var tags = [Tag](), row = 0
        for line in list.split(separator: "\n") {
            let parts = line.split(separator: "|"), head = parts[0].split(separator: ";")
            guard head.count == 2, let cut = Float(head[1]) else { return nil }
            tags.append(Tag(name: String(head[0]), cutoff: cut, rows: row..<(row + parts.count - 1)))
            row += parts.count - 1
        }
        words = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        guard words.count == row * Self.width else { return nil }
        self.model = model; self.tags = tags
    }

    /// Best match first.
    func tags(_ img: CGImage) -> [String] {
        let s = Self.side, n = s * s
        guard let c = CGContext(data: nil, width: s, height: s, bitsPerComponent: 8, bytesPerRow: s * 4, space: sRGB,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return [] }
        c.interpolationQuality = .high
        c.draw(img, in: CGRect(x: 0, y: 0, width: s, height: s))
        guard let px = c.data?.bindMemory(to: UInt8.self, capacity: n * 4),
              let input = try? MLMultiArray(shape: [1, 3, s as NSNumber, s as NSNumber], dataType: .float32) else { return [] }
        let p = input.dataPointer.bindMemory(to: Float.self, capacity: n * 3)
        for i in 0..<n { for k in 0..<3 { p[k * n + i] = Float(px[i * 4 + k]) / 127.5 - 1 } }
        guard let features = try? MLDictionaryFeatureProvider(dictionary: ["pixel_values": input]),
              let out = try? model.prediction(from: features).featureValue(for: "image_embeds")?.multiArrayValue else { return [] }
        let picture = (0..<Self.width).map { out[$0].floatValue }

        var hits = [(String, Float)]()
        for t in tags {
            var best = -Float.infinity
            for r in t.rows {
                var dot: Float = 0
                words.withUnsafeBufferPointer { vDSP_dotpr(picture, 1, $0.baseAddress! + r * Self.width, 1, &dot, vDSP_Length(Self.width)) }
                best = max(best, dot * 112.9012 - 16.7718)      // the model's own scale
            }
            if best >= t.cutoff { hits.append((t.name, best - t.cutoff)) }
        }
        return hits.sorted { $0.1 > $1.1 }.map(\.0)
    }
}

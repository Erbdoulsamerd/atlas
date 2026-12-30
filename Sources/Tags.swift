import Vision
import ImageIO
import CoreGraphics

/// Works out what is in a picture: everyday things with the recogniser built into macOS, design work with `Recogniser`.
/// Both run entirely on this Mac.
enum Tagger {
    /// Raise this when the rules below change; every picture is then looked at again.
    static let version = 3

    /// Labels too vague to be worth filtering by, or repeated by a better one.
    private static let ignored: Set<String> = [
        "adult", "structure", "material", "outdoor", "wood_processed", "optical_equipment", "conveyance", "decoration",
        "tool", "container", "liquid", "daytime", "textile", "machine", "art", "housewares", "frame", "printed_page",
        "engine_vehicle", "utensil", "ungulates", "water_body", "celestial_body", "celestial_body_other", "wood_natural",
        "land", "path", "rim", "portal", "cord", "recreation", "basket_container",
        "diskette", "media", "illustrations", "sign", "polka_dots", "cloudy", "dice", "keypad", "grater", "games", "arch"]
    private static let renamed: [String: String] = [
        "people": "People", "carton": "Packaging", "cardboard_box": "Packaging", "consumer_electronics": "Electronics", "interior_room": "Room",
        "interior_shop": "Shop", "house_single": "House", "alligator_crocodile": "Crocodile", "coyote_wolf": "Wolf",
        "bathroom_room": "Bathroom", "kitchen_room": "Kitchen", "raw_glass": "Glass", "sunset_sunrise": "Sunset",
        "balloon_hotair": "Hot air balloon", "speakers_music": "Speakers", "crane_construction": "Crane",
        "cake_regular": "Cake", "orchestra": "Orchestra", "tea_drink": "Tea", "straw_drinking": "Straw",
        "straw_hay": "Hay", "slide_toy": "Slide", "submarine_water": "Submarine", "iron_clothing": "Iron",
        "drone_machine": "Drone", "baseball_hat": "Cap", "oranges": "Orange", "blocks": "Toy blocks"]
    /// Flat artwork never scores as high as photographs do.
    private static let lenient: [String: Float] = ["document": 0.5, "screenshot": 0.6, "people": 0.45]

    static func name(_ id: String) -> String {
        if let r = renamed[id] { return r }
        var s = id
        for end in ["_other", "_real", "_sport"] where s.hasSuffix(end) { s.removeLast(end.count) }
        s = s.replacingOccurrences(of: "_", with: " ")
        return s.prefix(1).uppercased() + s.dropFirst()
    }

    static func tags(_ url: URL, _ recogniser: Recogniser?) -> [String] {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil), min(img.width, img.height) > 8 else { return [] }
        let labels = VNClassifyImageRequest(), faces = VNDetectFaceRectanglesRequest(), text = VNDetectTextRectanglesRequest()
        try? VNImageRequestHandler(cgImage: img).perform([labels, faces, text])

        var out = [String](), seen = Set<String>()
        func add(_ t: String) { if seen.insert(t).inserted { out.append(t) } }

        let people = (faces.results ?? []).filter { $0.confidence > 0.55 }
        if !people.isEmpty { add("People") }
        if people.contains(where: { $0.boundingBox.height > 0.22 }) { add("Close-up face") }
        if people.count >= 3 { add("Group") }

        recogniser?.tags(img).forEach(add)

        for o in (labels.results ?? []).sorted(by: { $0.confidence > $1.confidence }) {
            if o.confidence < 0.3 { break }
            guard !ignored.contains(o.identifier), o.confidence >= lenient[o.identifier] ?? 0.5 else { continue }
            add(name(o.identifier))
        }
        let words = (text.results ?? []).filter { $0.boundingBox.width > 0.06 }
        if words.count >= 2 || words.contains(where: { $0.boundingBox.width > 0.3 && $0.boundingBox.height < 0.5 }) { add("Text") }
        if people.isEmpty && isFlat(img) { add("Flat graphic") }
        return out
    }

    /// Logos, marks and plain artwork: nearly every pixel is one of a few exact colours.
    private static func isFlat(_ img: CGImage) -> Bool {
        let s = 96
        guard let c = Thumbnailer.context(s, s) else { return false }
        c.interpolationQuality = .none
        c.draw(img, in: CGRect(x: 0, y: 0, width: s, height: s))
        guard let p = c.data?.bindMemory(to: UInt8.self, capacity: s * s * 4) else { return false }
        var bins = [Int](repeating: 0, count: 4096)
        for i in 0..<(s * s) {
            func q(_ k: Int) -> Int { min(15, (Int(p[i*4+k]) + 8) / 17) }
            bins[q(0) << 8 | q(1) << 4 | q(2)] += 1
        }
        let top = bins.sorted(by: >).prefix(4).reduce(0, +)
        return Float(top) / Float(s * s) > 0.9
    }
}

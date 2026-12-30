import simd
import Foundation

enum ViewMode: Int, CaseIterable, Identifiable {
    case globe, inside, gradient, ring, cube, helix, galaxy, wave
    var id: Int { rawValue }
    var title: String { ["Globe", "Inside", "Gradient", "Ring", "Cube", "Helix", "Galaxy", "Wave"][rawValue] }

    /// Shapes seen from outside that you orbit and fly towards.
    var isObject: Bool { rawValue >= ViewMode.ring.rawValue }
    /// Pictures run behind the corner text.
    var fillsWindow: Bool { self == .inside || self == .gradient }
    /// Both sides of every picture are shown, instead of the far side being faint.
    var isOpen: Bool { self == .gradient || self == .helix || self == .galaxy || self == .wave }
    /// Pictures are cropped square and packed edge to edge.
    var isTight: Bool { self == .gradient || self == .ring || self == .cube || self == .wave }
    /// How much distance fades a picture into the background.
    var fog: Float { self == .helix ? 0.8 : self == .galaxy ? 0.45 : self == .wave ? 0.3 : 0 }
    /// Starting angle and distance.
    var stance: (yaw: Float, pitch: Float, c: Float) {
        switch self {
        case .ring: return (0.3, 0.62, 4.5)
        case .cube: return (2.2, 0.42, 4.8)
        case .helix: return (0.2, 0.12, 5.7)
        case .galaxy: return (0.3, 0.82, 4.5)
        case .wave: return (-0.5, 0.2, 4.7)
        default: return (0, 0, 4)
        }
    }
}

enum SortMode: Int, CaseIterable, Identifiable {
    case colour, date, folder
    var id: Int { rawValue }
    var title: String { ["Colour", "Date", "Folder"][rawValue] }
}

struct Place { var pos: SIMD3<Float>; var normal: SIMD3<Float>; var size: Float }

/// Where every picture goes, for one arrangement.
struct Arrangement {
    var order: [Int] = []           // slots, in reading order
    var places: [Place] = []        // parallel to `order`
    var cell: Float = 0.1
    var wall = SIMD2<Float>(1, 1)   // gradient only: width and height
    static let bend: Float = 2.1    // radius the gradient wall curves around

    static func wallPoint(_ x: Float, _ y: Float) -> (SIMD3<Float>, Float) {
        let a = x / bend
        return (SIMD3(bend * sin(a), y, bend * (1 - cos(a))), a)
    }

    static func make(_ items: [Item], _ slots: [Int], mode: ViewMode, sort: SortMode) -> Arrangement {
        guard !slots.isEmpty else { return Arrangement() }
        switch mode {
        case .globe, .inside: return globe(items, slots, sort)
        case .gradient: return gradient(items, slots, sort)
        case .ring: return ring(items, slots, sort)
        case .cube: return cube(items, slots, sort)
        case .helix: return helix(items, slots, sort)
        case .galaxy: return galaxy(items, slots, sort)
        case .wave: return wave(items, slots, sort)
        }
    }

    private static func sorted(_ items: [Item], _ slots: [Int], _ sort: SortMode) -> [Int] {
        switch sort {
        case .date: return slots.sorted { items[$0].created > items[$1].created }
        case .folder:
            let keys = Dictionary(uniqueKeysWithValues: slots.map { ($0, items[$0].folder.lowercased()) })
            return slots.sorted { keys[$0]! == keys[$1]! ? items[$0].created > items[$1].created : keys[$0]! < keys[$1]! }
        case .colour: return slots.sorted { items[$0].L > items[$1].L }
        }
    }

    /// Greys first, then around the colour wheel starting from red.
    private static func hueKey(_ i: Item) -> Float {
        if i.chroma < 0.018 { return -1 + i.chroma }
        var h = i.hue - 0.1
        if h < 0 { h += 2 * .pi }
        return h
    }

    /// Rows of latitude. By colour, this becomes a colour sphere: light at the north pole,
    /// dark at the south, hue running around the equator.
    private static func globe(_ items: [Item], _ slots: [Int], _ sort: SortMode) -> Arrangement {
        let n = slots.count
        let cell = min(0.42, (4 * Float.pi / Float(n)).squareRoot())
        // Few pictures form a band around the equator rather than large distorted caps.
        let span = min(Float.pi, max(cell, asin(min(1, Float(n) * cell * cell / (4 * .pi))) * 2))
        let rings = max(1, Int((span / cell).rounded()))
        let lat = (0..<rings).map { span / 2 - (Float($0) + 0.5) * span / Float(rings) }
        let weight = lat.map { cos($0) }, total = weight.reduce(0, +)
        var order = sorted(items, slots, sort)
        var places = [Place](); places.reserveCapacity(n)
        var acc: Float = 0, start = 0
        for r in 0..<rings {
            acc += weight[r]
            let end = r == rings - 1 ? n : min(n, Int((Float(n) * acc / total).rounded()))
            guard end > start else { continue }
            if sort == .colour { order[start..<end].sort { hueKey(items[$0]) < hueKey(items[$1]) } }
            for j in start..<end {
                let lon = Float(j - start) / Float(end - start) * 2 * .pi
                let nrm = SIMD3(cos(lat[r]) * sin(lon), sin(lat[r]), cos(lat[r]) * cos(lon))
                // Prints float at slightly different heights.
                let lift = 1 + (hash(order[j]) - 0.5) * min(0.05, cell * 0.8)
                places.append(Place(pos: nrm * lift, normal: nrm, size: cell))
            }
            start = end
        }
        return Arrangement(order: order, places: places, cell: cell)
    }

    /// One wall. By colour, hue runs left to right and each column falls from light to dark.
    private static func gradient(_ items: [Item], _ slots: [Int], _ sort: SortMode) -> Arrangement {
        let n = slots.count
        let cols = max(1, Int((Float(n) * 1.9).squareRoot().rounded(.up)))
        let cell = min(0.3, 2.6 / Float(cols))
        let rows = Int((Float(n) / Float(cols)).rounded(.up))
        let size = SIMD2(Float(cols) * cell, Float(rows) * cell)
        var order = [Int](), places = [Place]()
        order.reserveCapacity(n); places.reserveCapacity(n)
        func put(_ c: Int, _ r: Float) {
            let x = (Float(c) + 0.5) * cell - size.x / 2, y = size.y / 2 - (r + 0.5) * cell
            let (p, a) = wallPoint(x, y)
            places.append(Place(pos: p, normal: SIMD3(-sin(a), 0, cos(a)), size: cell))
        }
        if sort == .colour {
            order = slots.sorted { hueKey(items[$0]) < hueKey(items[$1]) }
            for c in 0..<cols {
                let s = n * c / cols, e = n * (c + 1) / cols
                order[s..<e].sort { items[$0].L > items[$1].L }
                for j in s..<e { put(c, Float(j - s) + Float(rows - (e - s)) / 2) }
            }
        } else {
            order = sorted(items, slots, sort)
            for j in 0..<n { put(j % cols, Float(j / cols)) }
        }
        return Arrangement(order: order, places: places, cell: cell, wall: size)
    }

    /// Splits pictures into columns. By colour, hue runs across and each column falls from light to dark.
    private static func columns(_ items: [Item], _ slots: [Int], _ sort: SortMode, _ cols: Int, across: Bool = false) -> [[Int]] {
        let n = slots.count
        if sort != .colour {
            let o = sorted(items, slots, sort)
            if across { return (0..<cols).map { c in stride(from: c, to: n, by: cols).map { o[$0] } } }
            return (0..<cols).map { Array(o[(n * $0 / cols)..<(n * ($0 + 1) / cols)]) }
        }
        let o = slots.sorted { hueKey(items[$0]) < hueKey(items[$1]) }
        return (0..<cols).map { c in o[(n * c / cols)..<(n * (c + 1) / cols)].sorted { items[$0].L > items[$1].L } }
    }

    /// A doughnut: hue around it, light on top, dark underneath.
    private static func ring(_ items: [Item], _ slots: [Int], _ sort: SortMode) -> Arrangement {
        let R: Float = 0.92, r: Float = 0.38, n = slots.count
        var cell = min(0.4, (4 * Float.pi * .pi * R * r / Float(n)).squareRoot())
        var rows = max(1, Int((2 * .pi * r / cell).rounded()))
        var angles = (0..<rows).map { (Float($0) + 0.5) / Float(rows) * 2 * Float.pi }
        if n < 40 { rows = 1; angles = [0]; cell = min(0.4, 2 * .pi * (R + r) / Float(n)) }
        angles.sort { sin($0) > sin($1) }
        let weight = angles.map { R + r * cos($0) }, total = weight.reduce(0, +)
        var order = sorted(items, slots, sort), places = [Place](), acc: Float = 0, start = 0
        for k in 0..<rows {
            acc += weight[k]
            let end = k == rows - 1 ? n : min(n, Int((Float(n) * acc / total).rounded()))
            guard end > start else { continue }
            if sort == .colour { order[start..<end].sort { hueKey(items[$0]) < hueKey(items[$1]) } }
            let v = angles[k]
            for j in start..<end {
                let u = Float(j - start) / Float(end - start) * 2 * .pi
                places.append(Place(pos: SIMD3(weight[k] * sin(u), r * sin(v), weight[k] * cos(u)),
                                    normal: SIMD3(cos(v) * sin(u), sin(v), cos(v) * cos(u)), size: cell))
            }
            start = end
        }
        return Arrangement(order: order, places: places, cell: cell)
    }

    /// Lightest pictures on the lid, darkest on the base, hue around the four sides.
    private static func cube(_ items: [Item], _ slots: [Int], _ sort: SortMode) -> Arrangement {
        let half: Float = 0.8, n = slots.count, cap = n < 24 ? 0 : n / 6
        let o = sorted(items, slots, sort)
        var order = [Int](), places = [Place](), largest: Float = 0
        func side(_ group: [[Int]], _ origin: SIMD3<Float>, _ right: SIMD3<Float>, _ up: SIMD3<Float>) {
            let cols = group.count, rows = max(1, group.map(\.count).max() ?? 1), size = min(0.5, 2 * half / Float(max(cols, rows)))
            largest = max(largest, size)
            for (c, column) in group.enumerated() {
                for (r, slot) in column.enumerated() {
                    let x = (Float(c) + 0.5) / Float(cols) * 2 - 1, y = 1 - (Float(r) + 0.5) / Float(column.count) * 2
                    order.append(slot)
                    places.append(Place(pos: origin * half + (right * x + up * y) * half, normal: origin, size: size))
                }
            }
        }
        func edge(_ k: Int) -> Int { max(1, Int(Float(k).squareRoot().rounded(.up))) }
        if cap > 0 { side(columns(items, Array(o[0..<cap]), sort, edge(cap), across: true), SIMD3(0, 1, 0), SIMD3(1, 0, 0), SIMD3(0, 0, -1)) }
        let middle = Array(o[cap..<(n - cap)]), per = edge(Int((Float(middle.count) / 4).rounded(.up)))
        let around = columns(items, middle, sort, per * 4)
        for f in 0..<4 {
            let a = Float(f) * .pi / 2, nrm = SIMD3(sin(a), 0, cos(a)), right = SIMD3(cos(a), 0, -sin(a))
            side(Array(around[(f * per)..<((f + 1) * per)]), nrm, right, SIMD3(0, 1, 0))
        }
        if cap > 0 { side(columns(items, Array(o[(n - cap)...]), sort, edge(cap), across: true), SIMD3(0, -1, 0), SIMD3(1, 0, 0), SIMD3(0, 0, 1)) }
        return Arrangement(order: order, places: places, cell: largest)
    }

    /// Two ribbons winding around each other.
    private static func helix(_ items: [Item], _ slots: [Int], _ sort: SortMode) -> Arrangement {
        let R: Float = 0.68, height: Float = 2.35, turns: Float = 2.25, ribbon: Float = 0.3, n = slots.count
        let slope = height / (turns * 2 * .pi), arc = turns * 2 * .pi * (R * R + slope * slope).squareRoot()
        let cell = min(0.24, (2 * arc * ribbon / Float(n)).squareRoot())
        let rows = max(1, Int((ribbon / cell).rounded()))
        let cols = max(1, Int((Float(n) / Float(rows)).rounded(.up))), perStrand = max(1, (cols + 1) / 2)
        let step = min(arc / Float(perStrand), cell * 1.15) / arc * turns * 2 * .pi
        var order = [Int](), places = [Place]()
        for (c, column) in columns(items, slots, sort, cols).enumerated() {
            let strand = c / perStrand, k = Float(c % perStrand) - Float(perStrand - 1) / 2
            // The second strand runs back down, so colours meet where the ribbons do.
            let t = (strand == 0 ? k : -k) * step, a = t + (strand == 0 ? 0 : .pi)
            let nrm = SIMD3(sin(a), 0, cos(a))
            for (r, slot) in column.enumerated() {
                let y = -t * slope + (Float(column.count - 1) / 2 - Float(r)) * cell
                order.append(slot)
                places.append(Place(pos: nrm * R + SIMD3(0, y, 0), normal: nrm, size: cell))
            }
        }
        return Arrangement(order: order, places: places, cell: cell)
    }

    /// A spiral disc: bright core, dark rim, hue sweeping around it.
    private static func galaxy(_ items: [Item], _ slots: [Int], _ sort: SortMode) -> Arrangement {
        let n = slots.count, R: Float = min(1.45, 0.2 * Float(n).squareRoot())
        let cell = min(0.3, R * (Float.pi / Float(n)).squareRoot())
        var order = sorted(items, slots, sort), places = [Place]()
        let shells = max(1, min(40, n / 60))
        for s in 0..<shells {
            let a = n * s / shells, b = n * (s + 1) / shells
            var spots = (a..<b).map { i -> (Float, Float) in
                let turn = (Double(i) * 2.399963229728653).truncatingRemainder(dividingBy: 2 * .pi)
                return (Float(turn), R * ((Float(i) + 0.5) / Float(n)).squareRoot())
            }
            if sort == .colour {
                spots.sort { $0.0 < $1.0 }
                order[a..<b].sort { hueKey(items[$0]) < hueKey(items[$1]) }
            }
            for (k, (turn, r)) in spots.enumerated() {
                let wind = r / R * 5.2, phase = 3 * turn
                let angle = turn - 0.88 / 3 * sin(phase) + wind                 // gathers pictures into three arms
                let bulge = 0.05 + 0.26 * exp(-r * r / 0.16)
                let y = (hash(order[a + k]) + hash(order[a + k] &+ 31) - 1) * bulge * min(1, Float(n) / 200)
                places.append(Place(pos: SIMD3(r * sin(angle), y, r * cos(angle)), normal: SIMD3(0, 0, 1), size: cell))
            }
        }
        return Arrangement(order: order, places: places, cell: cell)
    }

    /// A sheet caught in the wind.
    private static func wave(_ items: [Item], _ slots: [Int], _ sort: SortMode) -> Arrangement {
        let n = slots.count, cols = max(1, Int((Float(n) * 1.75).squareRoot().rounded(.up)))
        let cell = min(0.3, 3.1 / Float(cols)), group = columns(items, slots, sort, cols, across: true)
        let rows = group.map(\.count).max() ?? 1
        var order = [Int](), places = [Place]()
        for (c, column) in group.enumerated() {
            let x = (Float(c) + 0.5 - Float(cols) / 2) * cell
            for (r, slot) in column.enumerated() {
                let drop = sort == .colour ? Float(rows - column.count) / 2 : 0
                let y = (Float(rows) / 2 - Float(r) - 0.5 - drop) * cell
                let p = 2.9 * x + 1.3 * y, q = 1.7 * x - 2.4 * y
                let z = 0.27 * sin(p) + 0.09 * sin(q)
                let dx = 0.27 * 2.9 * cos(p) + 0.09 * 1.7 * cos(q), dy = 0.27 * 1.3 * cos(p) - 0.09 * 2.4 * cos(q)
                order.append(slot)
                places.append(Place(pos: SIMD3(x, y, z), normal: simd_normalize(SIMD3(-dx, -dy, 1)), size: cell * (1 + 0.32 * abs(dx))))
            }
        }
        return Arrangement(order: order, places: places, cell: cell)
    }

    static func hash(_ i: Int) -> Float {
        var x = UInt32(truncatingIfNeeded: i) &* 2654435761
        x ^= x >> 15; x = x &* 2246822519; x ^= x >> 13
        return Float(x) / Float(UInt32.max)
    }
}

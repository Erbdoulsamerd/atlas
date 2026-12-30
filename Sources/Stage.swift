import AppKit
import MetalKit
import SwiftUI
import simd

private struct Inst { var a, an, b, bn: SIMD4<Float>; var id: SIMD4<Int32> }
private struct Live { var hi: Float = -1, hiFade: Float = 0, hover: Float = 0, pad: Float = 0 }
private struct Uniforms {
    var vp: simd_float4x4; var eye, bg, accent: SIMD4<Float>
    var view, cursor: SIMD2<Float>
    var t, square, inside, veil: Float
    var lens, lensR, night, px: Float
    var bill, fog, fogAt, pad: Float
}

/// Orbit around `pivot` at distance `c`. One description covers every view:
/// outside the globe (c > 1), inside it (c < 1), facing a point on the wall, or circling a shape.
struct Camera {
    var yaw: Float = 0, pitch: Float = 0, c: Float = 4
    var pivot = SIMD3<Float>.zero
    static let tanHalf: Float = 0.325

    func view(_ sway: SIMD2<Float> = .zero) -> simd_float4x4 {
        let y = yaw + sway.x, p = pitch + sway.y
        let ry = simd_float4x4(columns: (SIMD4(cos(y),0,-sin(y),0), SIMD4(0,1,0,0), SIMD4(sin(y),0,cos(y),0), SIMD4(0,0,0,1)))
        let rx = simd_float4x4(columns: (SIMD4(1,0,0,0), SIMD4(0,cos(p),sin(p),0), SIMD4(0,-sin(p),cos(p),0), SIMD4(0,0,0,1)))
        var back = matrix_identity_float4x4; back.columns.3 = SIMD4(0, 0, -c, 1)
        var pv = matrix_identity_float4x4; pv.columns.3 = SIMD4(-pivot, 1)
        return back * rx * ry * pv
    }
    static func projection(_ aspect: Float) -> simd_float4x4 {
        let n: Float = 0.004, f: Float = 24, t = 1 / tanHalf
        return simd_float4x4(columns: (SIMD4(t/aspect,0,0,0), SIMD4(0,t,0,0), SIMD4(0,0,f/(n-f),-1), SIMD4(0,0,n*f/(n-f),0)))
    }
}

final class Stage: NSObject, MTKViewDelegate, ObservableObject {
    // Shared with the interface
    @Published var mode: ViewMode = .globe { didSet { if mode != oldValue { modeChanged(oldValue) } } }
    @Published var sort: SortMode = .colour { didSet { if sort != oldValue { relayout(animated: true) } } }
    @Published var query = "" { didSet { if query != oldValue { relayout(animated: true) } } }
    @Published var showGraphics = UserDefaults.standard.bool(forKey: "showGraphics") {
        didSet { UserDefaults.standard.set(showGraphics, forKey: "showGraphics"); relayout(animated: true) }
    }
    @Published var night = UserDefaults.standard.bool(forKey: "night") {
        didSet { UserDefaults.standard.set(night, forKey: "night") }
    }
    /// Pictures must have every one of these.
    @Published var tags: [String] = [] { didSet { if tags != oldValue { relayout(animated: true) } } }
    /// What is in the pictures now shown, most common first.
    @Published private(set) var tagCounts: [TagCount] = []
    @Published private(set) var shown = 0
    @Published private(set) var hiddenGraphics = 0
    @Published private(set) var hover: Hover?
    @Published var opened: Opened?

    struct TagCount: Equatable, Identifiable { var name: String; var count: Int; var id: String { name } }
    struct Hover: Equatable { var slot: Int; var point: CGPoint }
    struct Opened: Equatable { var slot: Int; var from: CGRect }

    let library: Library
    let device: MTLDevice
    weak var view: StageView?
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let depth: MTLDepthStencilState

    // Pictures on the GPU
    private static let pageSize = 2048, maxPages = 24
    private var pages: [MTLTexture] = []
    private let blank: MTLTexture
    private let his: MTLTexture
    private static let hiCount = 224
    private var hiOwner = [Int](repeating: -1, count: hiCount)
    private var hiUsed = [Int](repeating: 0, count: hiCount)
    private var hiBorn = [Double](repeating: 0, count: hiCount)
    private var hiOf: [Int: Int] = [:]
    private var hiLoading = Set<Int>()
    private let hiQueue = OperationQueue()

    // Arrangement and the transition into it
    private var arrangement = Arrangement()
    private var insts: [Inst] = []
    private var instBuf: MTLBuffer?
    private var liveBufs: [MTLBuffer] = []
    private var frame = 0
    private let inflight = DispatchSemaphore(value: 3)
    private var moveStart = 0.0, moveLength = 1.0
    private var dirty = false, lastLayout = 0.0

    // Motion
    private var cam = Camera(), goal = Camera()
    private var globeYaw: Float = 0.6, globePitch: Float = 0.32
    private var spin = SIMD2<Float>.zero
    private var sway = SIMD2<Float>.zero
    private var openness: Float = 0, bill: Float = 0, fog: Float = 0
    private var square: Float = 0, veil: Float = 0, lens: Float = 0, lensAllowedAt = 0.0
    private var bg = SIMD4<Float>(1, 1, 1, 1)
    private var last = CACurrentMediaTime(), lastTouch = 0.0
    private var hasFitted = false
    var cursor: CGPoint? { didSet { lastMove = CACurrentMediaTime() } }
    private var lastMove = 0.0
    var isDragging = false
    private var size = CGSize(width: 1280, height: 820)
    private let calm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

    static let paper = SIMD4<Float>(0.988, 0.988, 0.984, 1)
    static let dark = SIMD4<Float>(0.055, 0.057, 0.063, 1)
    static let tape = SIMD4<Float>(0.188, 0.447, 0.937, 1)

    init(library: Library) {
        self.library = library
        let device = MTLCreateSystemDefaultDevice()!
        self.device = device
        queue = device.makeCommandQueue()!
        let lib = try! device.makeLibrary(source: shaderSource, options: nil)
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = lib.makeFunction(name: "vtx"); d.fragmentFunction = lib.makeFunction(name: "frag")
        d.colorAttachments[0].pixelFormat = .bgra8Unorm
        d.depthAttachmentPixelFormat = .depth32Float
        d.rasterSampleCount = 4; d.isAlphaToCoverageEnabled = true
        pipeline = try! device.makeRenderPipelineState(descriptor: d)
        let ds = MTLDepthStencilDescriptor(); ds.depthCompareFunction = .lessEqual; ds.isDepthWriteEnabled = true
        depth = device.makeDepthStencilState(descriptor: ds)!

        func array(_ fmt: MTLPixelFormat, _ side: Int, _ count: Int, _ mips: Int) -> MTLTexture {
            let t = MTLTextureDescriptor()
            t.textureType = .type2DArray; t.pixelFormat = fmt; t.width = side; t.height = side
            t.arrayLength = count; t.mipmapLevelCount = mips; t.storageMode = .shared
            t.usage = [.shaderRead, .pixelFormatView]
            return device.makeTexture(descriptor: t)!
        }
        blank = array(.b5g6r5Unorm, 1, 1, 1)
        his = array(.rgba8Unorm, Thumbnailer.hiSide, Self.hiCount, 6)
        hiQueue.maxConcurrentOperationCount = 4; hiQueue.qualityOfService = .userInitiated
        super.init()
        bg = night ? Self.dark : Self.paper
        library.onMini = { [unowned self] in upload($0, $1) }
        library.onChange = { [unowned self] in dirty = true }
        library.onTags = { [unowned self] in if tags.isEmpty && query.isEmpty { countTags(arrangement.order) } else { dirty = true } }
        cam.c = 9; cam.yaw = globeYaw - 1.6; cam.pitch = globePitch
        goal = home(.globe)
    }

    // MARK: Textures

    private func upload(_ slot: Int, _ bytes: UnsafeRawPointer) {
        let page = slot / Self.pageSize
        guard page < Self.maxPages else { return }
        while pages.count <= page {
            let t = MTLTextureDescriptor()
            t.textureType = .type2DArray; t.pixelFormat = .b5g6r5Unorm; t.width = Mini.side; t.height = Mini.side
            t.arrayLength = Self.pageSize; t.mipmapLevelCount = Mini.levels; t.storageMode = .shared; t.usage = .shaderRead
            pages.append(device.makeTexture(descriptor: t)!)
        }
        var p = bytes, side = Mini.side
        for level in 0..<Mini.levels {
            pages[page].replace(region: MTLRegionMake2D(0, 0, side, side), mipmapLevel: level, slice: slot % Self.pageSize,
                                withBytes: p, bytesPerRow: side * 2, bytesPerImage: 0)
            p += side * side * 2; side = max(1, side / 2)
        }
        // A replaced picture must not keep showing its old close-up.
        if let h = hiOf.removeValue(forKey: slot) { hiOwner[h] = -1 }
    }

    private func loadHi(_ slot: Int) {
        guard hiLoading.insert(slot).inserted else { return }
        let url = library.hiURL(slot), side = Thumbnailer.hiSide
        hiQueue.addOperation { [weak self] in
            var ctx: CGContext?
            if let src = CGImageSourceCreateWithURL(url as CFURL, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil) {
                ctx = Thumbnailer.context(side, side)
                ctx?.draw(img, in: CGRect(x: 0, y: 0, width: side, height: side))
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.hiLoading.remove(slot)
                guard let data = ctx?.data, self.hiOf[slot] == nil else { return }
                let h = (0..<Self.hiCount).min { self.hiUsed[$0] < self.hiUsed[$1] }!
                guard self.hiUsed[h] < self.frame - 20 || self.frame < 20 else { return }     // everything is in use
                if self.hiOwner[h] >= 0 { self.hiOf[self.hiOwner[h]] = nil }
                self.hiOwner[h] = slot; self.hiOf[slot] = h; self.hiUsed[h] = self.frame; self.hiBorn[h] = CACurrentMediaTime()
                self.his.replace(region: MTLRegionMake2D(0, 0, side, side), mipmapLevel: 0, slice: h,
                                 withBytes: data, bytesPerRow: side * 4, bytesPerImage: 0)
                if let one = self.his.makeTextureView(pixelFormat: .rgba8Unorm, textureType: .type2DArray, levels: 0..<6, slices: h..<(h+1)),
                   let cb = self.queue.makeCommandBuffer(), let blit = cb.makeBlitCommandEncoder() {
                    blit.generateMipmaps(for: one); blit.endEncoding(); cb.commit()
                }
            }
        }
    }

    // MARK: Arranging

    private func visibleSlots() -> [Int] {
        let words = query.lowercased().split(separator: " ").map(String.init)
        var graphics = 0
        let limit = Self.pageSize * Self.maxPages
        let out = library.items.indices.filter { i in
            let it = library.items[i]
            guard it.ready, !it.gone, i < limit else { return false }
            if it.isGraphic { graphics += 1; if !showGraphics { return false } }
            if !tags.isEmpty {
                guard let has = it.tags, tags.allSatisfy(has.contains) else { return false }
            }
            if words.isEmpty { return true }
            let hay = it.path.lowercased() + "\n" + (it.tags ?? []).joined(separator: "\n").lowercased()
            return words.allSatisfy { hay.contains($0) }
        }
        hiddenGraphics = showGraphics ? 0 : graphics
        return out
    }

    private func countTags(_ slots: [Int]) {
        var n = [String: Int]()
        for s in slots { for t in library.items[s].tags ?? [] { n[t, default: 0] += 1 } }
        for t in tags where n[t] == nil { n[t] = 0 }
        tagCounts = n.map { TagCount(name: $0.key, count: $0.value) }
            .sorted { $0.count == $1.count ? $0.name < $1.name : $0.count > $1.count }
    }
    func toggle(tag: String) { if let i = tags.firstIndex(of: tag) { tags.remove(at: i) } else { tags.append(tag) } }

    private func progress(_ now: Double) -> Float { Float(min(1, (now - moveStart) / moveLength)) }
    private static func ease(_ v: Float) -> Float { let x = min(1, max(0, v)); return x*x*x*(x*(x*6-15)+10) }

    private func current(_ i: Inst, _ t: Float) -> (SIMD4<Float>, SIMD3<Float>) {
        let k = Self.ease(t * 1.35 - i.an.w * 0.35)
        let n = i.an.xyz + (i.bn.xyz - i.an.xyz) * k + SIMD3(0, 0, 1e-4)
        return (i.a + (i.b - i.a) * k, simd_normalize(n))
    }

    func relayout(animated: Bool, length: Double = 1.25) {
        let now = CACurrentMediaTime(), t = progress(now)
        dirty = false; lastLayout = now
        let next = Arrangement.make(library.items, visibleSlots(), mode: mode, sort: sort)
        var was = [Int: (SIMD4<Float>, SIMD3<Float>)](minimumCapacity: insts.count)
        for i in insts { let c = current(i, t); if c.0.w > 1e-5 { was[Int(i.id.x)] = c } }

        var out = [Inst](); out.reserveCapacity(next.order.count)
        for (slot, p) in zip(next.order, next.places) {
            let b = SIMD4(p.pos, p.size)
            let from = was.removeValue(forKey: slot) ?? (SIMD4(p.pos * (mode == .gradient || mode == .wave ? 1 : 0.82), 0), p.normal)
            out.append(Inst(a: from.0, an: SIMD4(from.1, Arrangement.hash(slot &+ 7)), b: b,
                            bn: SIMD4(p.normal, max(0.02, library.items[slot].aspect)), id: SIMD4(Int32(slot), 0, 0, 0)))
        }
        // Whatever left the selection shrinks away in place.
        for (slot, c) in was where library.items[slot].ready {
            out.append(Inst(a: c.0, an: SIMD4(c.1, 0), b: SIMD4(c.0.xyz, 0),
                            bn: SIMD4(c.1, max(0.02, library.items[slot].aspect)), id: SIMD4(Int32(slot), 0, 0, 0)))
        }
        arrangement = next; insts = out; shown = next.order.count
        countTags(next.order)
        instBuf = out.isEmpty ? nil : device.makeBuffer(bytes: out, length: MemoryLayout<Inst>.stride * out.count, options: .storageModeShared)
        liveBufs = out.isEmpty ? [] : (0..<3).map { _ in device.makeBuffer(length: MemoryLayout<Live>.stride * out.count, options: .storageModeShared)! }
        moveStart = now; moveLength = animated ? (calm ? 0.01 : length) : 0.01
        hover = nil
        let r = zoomRange
        if !hasFitted || mode == .gradient && !isZoomedIn { goal = home(mode); hasFitted = true }
        else { goal.c = min(max(goal.c, r.lowerBound), r.upperBound) }
    }

    // MARK: Camera

    private var aspect: Float { Float(max(1, size.width) / max(1, size.height)) }
    private var zoomRange: ClosedRange<Float> {
        let s = max(0.004, arrangement.cell)
        switch mode {
        case .globe: return (1 + min(1.2, s * 2.2 + 0.02))...7
        case .inside: return (-1 + min(0.8, s * 2.2 + 0.02))...0.15
        case .gradient: return (s * 1.9)...max(s * 2, fitGradient * 1.25)
        default: return max(0.02, s * 2.2)...(home(mode).c * 1.6)
        }
    }
    private var fitGradient: Float {
        // The wall curves towards you, so its ends decide how far back to stand.
        let end = Arrangement.wallPoint(arrangement.wall.x / 2, 0).0
        return max(end.z + end.x / (Camera.tanHalf * aspect) * 1.07,
                   end.z + arrangement.wall.y / 2 / Camera.tanHalf * 1.3, arrangement.cell * 2)
    }
    private var isZoomedIn: Bool { mode == .gradient ? goal.c < fitGradient * 0.9 : mode.isObject && goal.c < home(mode).c * 0.9 }
    /// Close to a shape, dragging slides along it; further away, dragging turns it.
    private var slides: Bool { mode.isObject && goal.c < home(mode).c * 0.5 }

    private func home(_ m: ViewMode) -> Camera {
        switch m {
        case .globe: return Camera(yaw: globeYaw, pitch: globePitch, c: 3.95 * max(1, 1 / aspect))
        case .inside: return Camera(yaw: globeYaw, pitch: globePitch * 0.4, c: -0.12)
        case .gradient: return Camera(yaw: 0, pitch: 0, c: fitGradient, pivot: .zero)
        default: let s = m.stance; return Camera(yaw: s.yaw, pitch: s.pitch, c: s.c * max(1, 1.15 / aspect))
        }
    }

    private func modeChanged(_ old: ViewMode) {
        if old == .globe || old == .inside { globeYaw = goal.yaw.remainder(dividingBy: 2 * .pi) }
        cam.yaw = cam.yaw.remainder(dividingBy: 2 * .pi)
        spin = .zero
        let sphere: Set<ViewMode> = [.globe, .inside]
        if !sphere.isSuperset(of: [old, mode]) { relayout(animated: true, length: 1.7) }
        goal = home(mode)
        lensAllowedAt = CACurrentMediaTime() + 1.2
        hover = nil
    }

    func resetView() { spin = .zero; goal = home(mode) }

    /// World units covered by one point on the surface being looked at.
    private var reach: Float {
        let d: Float = mode == .globe ? goal.c - 1 : mode == .inside ? goal.c + 1 : slides || mode == .gradient ? goal.c : goal.c - 1
        return max(0.003, d) * Camera.tanHalf * 2 / Float(size.height)
    }

    func pan(_ d: SIMD2<Float>, inertia: Bool) {
        lastTouch = CACurrentMediaTime()
        let k = d * reach
        apply(k)
        if inertia { spin = spin * 0.5 + k * 0.5 }
    }

    private func apply(_ k: SIMD2<Float>) {
        switch mode {
        case .globe: goal.yaw += k.x; goal.pitch = min(1.5, max(-1.5, goal.pitch + k.y))
        case .inside: goal.yaw -= k.x; goal.pitch = min(1.45, max(-1.45, goal.pitch - k.y))
        case .gradient:
            wallAt.x -= k.x; wallAt.y += k.y
        default:
            if slides {
                let (right, up) = axes(goal)
                goal.pivot = simd_clamp(goal.pivot - right * k.x + up * k.y, SIMD3(repeating: -1.6), SIMD3(repeating: 1.6))
            } else { goal.yaw += k.x; goal.pitch = min(1.5, max(-1.5, goal.pitch + k.y)) }
        }
    }

    private func axes(_ c: Camera) -> (SIMD3<Float>, SIMD3<Float>) {
        let m = c.view().inverse
        return (m.columns.0.xyz, m.columns.1.xyz)
    }

    /// Point of the wall under the camera, in wall coordinates.
    private var wallAt: SIMD2<Float> {
        get { SIMD2(goal.yaw * Arrangement.bend, goal.pivot.y) }
        set {
            // Fully zoomed out the wall stays centred; zoomed in you can reach the edges.
            let half = arrangement.wall / 2 * max(0, min(1, (1 - goal.c / fitGradient) * 1.6))
            let p = simd_clamp(newValue, -half, half)
            goal.pivot = Arrangement.wallPoint(p.x, p.y).0
            goal.yaw = p.x / Arrangement.bend
        }
    }

    func zoom(_ factor: Float, at point: CGPoint?) {
        lastTouch = CACurrentMediaTime()
        let r = zoomRange
        if mode.isObject {
            let c = min(max(goal.c / factor, r.lowerBound), r.upperBound), k = c / goal.c, far = home(mode).c
            if k < 1 {
                // Fly towards the picture under the cursor, keeping it there.
                var target = goal.pivot
                let point = point ?? CGPoint(x: size.width / 2, y: size.height / 2)
                if let s = pick(at: point), let i = insts.first(where: { Int($0.id.x) == s }) { target = i.b.xyz }
                else {
                    let (right, up) = axes(goal), w = goal.c * Camera.tanHalf * 2 / Float(size.height)
                    let dx = Float(point.x - size.width / 2) * w, dy = Float(point.y - size.height / 2) * w
                    target += right * dx
                    target -= up * dy
                }
                goal.pivot = target + (goal.pivot - target) * k
            } else { goal.pivot *= c >= far ? 0 : max(0, (far - c) / max(1e-4, far - goal.c)) }
            goal.c = c
            return
        }
        let base: Float = mode == .globe ? 1 : mode == .inside ? -1 : 0
        let before = reach
        let c = min(max(base + (goal.c - base) / factor, r.lowerBound), r.upperBound)
        goal.c = c
        guard let point else { if mode == .gradient { wallAt = wallAt }; return }
        // Keep whatever is under the cursor under the cursor.
        let off = SIMD2(Float(point.x - size.width / 2), Float(point.y - size.height / 2))
        let shift = off * (before - reach)
        if mode == .globe && c > 2.6 { return }
        apply(-shift)
    }

    private func face(_ slot: Int) {
        guard let i = arrangement.order.firstIndex(of: slot) else { return }
        let p = arrangement.places[i]
        spin = .zero
        if mode == .gradient {
            goal.c = min(goal.c, max(zoomRange.lowerBound, arrangement.cell * 9))
            wallAt = SIMD2(asin(min(1, max(-1, p.pos.x / Arrangement.bend))) * Arrangement.bend, p.pos.y)
            return
        }
        let lon = atan2(p.normal.x, p.normal.z), lat = asin(p.normal.y)
        if mode == .galaxy { return }
        if slides { goal.pivot = p.pos }
        let want = mode == .inside ? .pi - lon : -lon
        goal.yaw += (want - goal.yaw).remainder(dividingBy: 2 * .pi)
        goal.pitch = mode == .inside ? -lat : lat
    }

    // MARK: Opening pictures

    func click() {
        if opened != nil { close(); return }
        guard let h = pick() else { return }
        open(h)
    }

    func open(_ slot: Int) {
        spin = .zero
        opened = Opened(slot: slot, from: rect(slot) ?? CGRect(x: size.width/2 - 20, y: size.height/2 - 20, width: 40, height: 40))
        hover = nil
    }
    func close() { opened = nil; lensAllowedAt = CACurrentMediaTime() + 0.5 }

    func step(_ d: Int) {
        guard let o = opened, let i = arrangement.order.firstIndex(of: o.slot) else { return }
        let n = arrangement.order.count
        let s = arrangement.order[(i + d + n) % n]
        opened = Opened(slot: s, from: o.from)
        face(s)
    }

    func position(of slot: Int) -> Int? { arrangement.order.firstIndex(of: slot).map { $0 + 1 } }

    // MARK: Projection on the CPU, for hit testing and streaming

    private var matrix: simd_float4x4 { Camera.projection(aspect) * cam.view(sway) }
    private var eye: SIMD3<Float> { (cam.view(sway).inverse * SIMD4(0, 0, 0, 1)).xyz }
    /// 1 when both sides of a picture count as its front.
    private var wantOpen: Float {
        if mode.isOpen { return 1 }
        return mode.isObject ? 0 : 1 - min(1, max(0, (cam.c - 0.95) / 0.35))
    }
    private func turned(_ n: SIMD3<Float>, _ toEye: SIMD3<Float>) -> SIMD3<Float> {
        bill < 0.001 ? n : simd_normalize(n + (simd_normalize(toEye) - n) * bill + SIMD3(0, 0, 1e-4))
    }

    private func halfSize(_ aspect: Float) -> SIMD2<Float> {
        let ar = min(2.2, max(0.45, aspect))
        var f = SIMD2(ar.squareRoot(), 1 / ar.squareRoot()) * 0.9
        f /= max(1, max(f.x, f.y) / 1.02)
        return (f + (SIMD2(repeating: 0.97) - f) * square) * 0.5
    }

    private func toPoints(_ c: SIMD4<Float>) -> SIMD2<Float> {
        SIMD2((c.x / c.w * 0.5 + 0.5) * Float(size.width), (0.5 - c.y / c.w * 0.5) * Float(size.height))
    }

    private func pick(at spot: CGPoint? = nil) -> Int? {
        guard let cursor = spot ?? cursor else { return nil }
        let m = matrix, e = eye, t = progress(CACurrentMediaTime()), inside = openness > 0.5
        let at = SIMD2(Float(cursor.x), Float(cursor.y))
        var best: (Int, Float)?
        for i in insts {
            let (p, flat) = t >= 1 ? (i.b, i.bn.xyz) : current(i, t)
            guard p.w > 1e-4 else { continue }
            let n = turned(flat, e - p.xyz)
            if !inside, simd_dot(n, e - p.xyz) < 0.05 * simd_length(e - p.xyz) { continue }
            let c = m * SIMD4(p.xyz, 1)
            guard c.w > 0.004, best == nil || c.w < best!.1 else { continue }
            let s = toPoints(c), reach = p.w / c.w / Camera.tanHalf * Float(size.height)
            guard abs(s.x - at.x) < reach, abs(s.y - at.y) < reach else { continue }
            let right = simd_normalize(simd_cross(SIMD3(0, 1, 0), n) + SIMD3(1e-5, 0, 0)), up = simd_cross(n, right)
            let h = halfSize(i.bn.w) * p.w
            let u = toPoints(m * SIMD4(p.xyz + right * h.x, 1)) - s, v = toPoints(m * SIMD4(p.xyz + up * h.y, 1)) - s
            let det = u.x * v.y - u.y * v.x
            guard abs(det) > 1e-6 else { continue }
            let q = at - s
            if abs((q.x * v.y - q.y * v.x) / det) <= 1.08, abs((u.x * q.y - u.y * q.x) / det) <= 1.08 { best = (Int(i.id.x), c.w) }
        }
        return best?.0
    }

    /// Where a picture currently sits in the window.
    func rect(_ slot: Int) -> CGRect? {
        guard let i = insts.first(where: { Int($0.id.x) == slot }) else { return nil }
        let (p, _) = current(i, progress(CACurrentMediaTime())), c = matrix * SIMD4(p.xyz, 1)
        guard c.w > 0.004 else { return nil }
        let s = toPoints(c), h = halfSize(i.bn.w) * p.w / c.w / Camera.tanHalf * Float(size.height) / 2
        return CGRect(x: CGFloat(s.x - h.x), y: CGFloat(s.y - h.y), width: CGFloat(h.x * 2), height: CGFloat(h.y * 2))
    }

    private func stream() {
        let m = matrix, e = eye, t = progress(CACurrentMediaTime()), inside = openness > 0.5
        let W = Float(size.width), H = Float(size.height), cur = cursor.map { SIMD2(Float($0.x), Float($0.y)) }
        var want: [(Int, Float)] = []
        for i in insts {
            let (p, n) = t >= 1 ? (i.b, i.bn.xyz) : current(i, t)
            if !inside, simd_dot(n, e - p.xyz) < 0 { continue }
            let c = m * SIMD4(p.xyz, 1)
            guard c.w > 0.004 else { continue }
            var px = p.w / c.w / Camera.tanHalf * H / 2
            let s = toPoints(c)
            guard s.x > -px, s.y > -px, s.x < W + px, s.y < H + px else { continue }
            if let cur, lens > 0.01 {
                let r = simd_length(s - cur) / Self.lensRadius
                if r < 1 { px *= (lens + 1) / (lens * r + 1) }
            }
            if px > 36 { want.append((Int(i.id.x), px)) }
        }
        want.sort { $0.1 > $1.1 }
        var loads = 0
        for (slot, _) in want.prefix(Self.hiCount - 24) {
            if let h = hiOf[slot] { hiUsed[h] = frame } else if loads < 24, hiLoading.count < 40 { loadHi(slot); loads += 1 }
        }
    }

    // MARK: Frame

    static let lensRadius: Float = 210

    func mtkView(_ view: MTKView, drawableSizeWillChange s: CGSize) {
        let was = isZoomedIn
        size = view.bounds.size
        if !was || !hasFitted { goal.c = mode == .inside ? goal.c : home(mode).c }
    }

    func draw(in view: MTKView) {
        let now = CACurrentMediaTime(), dt = Float(min(0.05, now - last)); last = now
        frame += 1
        // Half the frames when nobody is interacting saves battery and looks the same.
        let resting = now - max(lastTouch, lastMove) > 4 && progress(now) >= 1 && opened == nil
        let fps = resting ? 30 : 60
        if view.preferredFramesPerSecond != fps { view.preferredFramesPerSecond = fps }
        if view.bounds.size != size { size = view.bounds.size }
        if dirty {
            // While scanning, regroup in calm steps rather than on every file.
            let wait = (library.isScanning || library.untagged > 0) && !insts.isEmpty ? (insts.count > 3000 ? 2.4 : 1.3) : 0
            if now - lastLayout > wait { relayout(animated: true) }
        }

        // Motion
        func follow(_ rate: Float) -> Float { calm ? 1 : 1 - exp(-rate * dt) }
        if !isDragging && opened == nil {
            if simd_length(spin) > 1e-6 { apply(spin * dt * 60); spin *= exp(-3.4 * dt) }
            let idle = now - lastTouch > 1.5 && hover == nil && mode != .gradient && mode != .wave && !calm
            let far = mode == .inside || (mode.isObject ? !isZoomedIn : goal.c > 2.2)
            if idle && far { goal.yaw += dt * (mode == .inside ? 0.02 : mode == .globe ? 0.055 : 0.09) }
        }
        let f = follow(isDragging ? 26 : opened != nil ? 5 : 7)
        let slow = follow(4.2)
        cam.yaw += (goal.yaw - cam.yaw) * f; cam.pitch += (goal.pitch - cam.pitch) * f
        cam.c += (goal.c - cam.c) * (abs(goal.c - cam.c) > 0.6 ? slow : f)
        cam.pivot += (goal.pivot - cam.pivot) * f
        if simd_length(cam.pivot) < 1e-5 { cam.pivot = .zero }
        square += ((mode.isTight ? 1 : 0) - square) * slow
        openness += (wantOpen - openness) * follow(8)
        bill += ((mode == .galaxy ? 1 : 0) - bill) * slow; if bill < 0.001 && mode != .galaxy { bill = 0 }
        fog += (mode.fog - fog) * slow
        veil += ((opened != nil ? (night ? 0.86 : 0.9) : 0) - veil) * follow(9)
        bg += ((night ? Self.dark : Self.paper) - bg) * follow(8)

        var tilt = SIMD2<Float>.zero
        if let c = cursor, !calm, opened == nil {
            tilt = SIMD2(Float(c.x / size.width - 0.5), Float(c.y / size.height - 0.5)) * (mode == .gradient ? SIMD2(-0.07, -0.05) : SIMD2(0.10, 0.07))
            if mode == .gradient { tilt *= min(1, goal.c / fitGradient) } else if mode.isObject { tilt *= min(1, goal.c / home(mode).c) }
        }
        sway += (tilt - sway) * follow(4)

        // Lens strength depends on how small the pictures are right now
        let away = min(1, cam.c / 4)
        let surface: Float = mode == .globe ? cam.c - 1 : mode == .inside ? cam.c + 1 : mode == .gradient ? cam.c : cam.c - 0.7 * away * away
        let tile = arrangement.cell / max(0.01, surface) / Camera.tanHalf * Float(size.height) / 2
        var wantLens: Float = 0
        if cursor != nil, hover != nil, !isDragging, opened == nil, now > lensAllowedAt { wantLens = min(6.5, max(0, 92 / tile - 1)) }
        lens += (wantLens - lens) * follow(wantLens > lens ? 6 : 10)

        if frame % 2 == 0 { updateHover(now) }
        if frame % 6 == 0 { stream() }

        guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable else { return }
        pass.colorAttachments[0].clearColor = MTLClearColor(red: Double(bg.x), green: Double(bg.y), blue: Double(bg.z), alpha: 1)
        inflight.wait()
        let cb = queue.makeCommandBuffer()!
        cb.addCompletedHandler { [inflight] _ in inflight.signal() }
        let enc = cb.makeRenderCommandEncoder(descriptor: pass)!
        if let instBuf, !insts.isEmpty {
            let live = liveBufs[frame % 3], ptr = live.contents().bindMemory(to: Live.self, capacity: insts.count)
            let hovered = hover?.slot ?? -1
            for k in insts.indices {
                let slot = Int(insts[k].id.x)
                var l = Live()
                if let h = hiOf[slot] { l.hi = Float(h); l.hiFade = Float(min(1, (now - hiBorn[h]) / 0.25)) }
                if slot == hovered { l.hover = 1 }
                ptr[k] = l
            }
            let e = eye, k = Float(view.drawableSize.height) / Camera.tanHalf / 2
            var u = Uniforms(vp: matrix, eye: SIMD4(e, 1), bg: bg, accent: Self.tape,
                             view: SIMD2(Float(size.width), Float(size.height)),
                             cursor: cursor.map { SIMD2(Float($0.x), Float($0.y)) } ?? SIMD2(-9999, -9999),
                             t: progress(now), square: square, inside: openness, veil: veil,
                             lens: lens, lensR: Self.lensRadius, night: night ? 1 : 0, px: k,
                             bill: bill, fog: fog, fogAt: cam.c - 0.15, pad: 0)
            enc.setRenderPipelineState(pipeline); enc.setDepthStencilState(depth)
            enc.setVertexBuffer(instBuf, offset: 0, index: 0); enc.setVertexBuffer(live, offset: 0, index: 1)
            enc.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 2)
            enc.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 2)
            enc.setFragmentTextures((0..<Self.maxPages).map { $0 < pages.count ? pages[$0] : blank }, range: 0..<Self.maxPages)
            enc.setFragmentTexture(his, index: Self.maxPages)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: insts.count)
        }
        enc.endEncoding()
        cb.present(drawable); cb.commit()
    }

    private func updateHover(_ now: Double) {
        guard opened == nil, !isDragging, let c = cursor, progress(now) > 0.95 else {
            if hover != nil { hover = nil }
            return
        }
        let next = pick().map { Hover(slot: $0, point: c) }
        if next != hover { hover = next }
    }
}

extension SIMD4 where Scalar == Float { var xyz: SIMD3<Float> { SIMD3(x, y, z) } }

// MARK: - Input

final class StageView: MTKView {
    var stage: Stage!
    private var down: CGPoint?, before = CGPoint.zero, moved: CGFloat = 0
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
        super.updateTrackingAreas()
    }
    private func at(_ e: NSEvent) -> CGPoint { let p = convert(e.locationInWindow, from: nil); return CGPoint(x: p.x, y: bounds.height - p.y) }
    override func mouseMoved(with e: NSEvent) { stage.cursor = at(e) }
    override func mouseEntered(with e: NSEvent) { stage.cursor = at(e) }
    override func mouseExited(with e: NSEvent) { stage.cursor = nil }
    override func mouseDown(with e: NSEvent) { window?.makeFirstResponder(self); down = at(e); before = at(e); moved = 0; stage.cursor = down }
    override func mouseDragged(with e: NSEvent) {
        let p = at(e), dx = p.x - before.x, dy = p.y - before.y
        before = p; moved += abs(dx) + abs(dy)
        stage.cursor = p
        guard moved > 4, stage.opened == nil else { return }
        if !stage.isDragging { stage.isDragging = true; NSCursor.closedHand.push() }
        stage.pan(SIMD2(Float(dx), Float(dy)), inertia: true)
    }
    override func mouseUp(with e: NSEvent) {
        if stage.isDragging { stage.isDragging = false; NSCursor.pop() } else if down != nil { stage.click() }
        down = nil
    }
    override func scrollWheel(with e: NSEvent) {
        guard stage.opened == nil else { return }
        stage.cursor = at(e)
        if e.hasPreciseScrollingDeltas && !e.modifierFlags.contains(.command) {
            stage.pan(SIMD2(Float(e.scrollingDeltaX), Float(e.scrollingDeltaY)), inertia: false)
        } else {
            stage.zoom(exp(Float(e.scrollingDeltaY) * (e.hasPreciseScrollingDeltas ? 0.01 : 0.12)), at: at(e))
        }
    }
    override func magnify(with e: NSEvent) {
        guard stage.opened == nil else { return }
        stage.zoom(1 + Float(e.magnification) * 1.5, at: at(e))
    }
    override func keyDown(with e: NSEvent) {
        let step: Float = 60
        switch e.keyCode {
        case 53: if stage.opened != nil { stage.close() } else if !stage.query.isEmpty { stage.query = "" } else if !stage.tags.isEmpty { stage.tags = [] } else { stage.resetView() }
        case 123: stage.opened != nil ? stage.step(-1) : stage.pan(SIMD2(step, 0), inertia: false)
        case 124: stage.opened != nil ? stage.step(1) : stage.pan(SIMD2(-step, 0), inertia: false)
        case 125: if stage.opened == nil { stage.pan(SIMD2(0, -step), inertia: false) }
        case 126: if stage.opened == nil { stage.pan(SIMD2(0, step), inertia: false) }
        case 49, 36: stage.click()
        default: super.keyDown(with: e)
        }
    }
}

struct StageHost: NSViewRepresentable {
    let stage: Stage
    func makeNSView(context: Context) -> StageView {
        let v = StageView(frame: .zero, device: stage.device)
        v.stage = stage; v.delegate = stage; stage.view = v
        v.colorPixelFormat = .bgra8Unorm; v.depthStencilPixelFormat = .depth32Float; v.sampleCount = 4
        v.preferredFramesPerSecond = 60
        (v.layer as? CAMetalLayer)?.colorspace = sRGB
        DispatchQueue.main.async { v.window?.makeFirstResponder(v) }
        return v
    }
    func updateNSView(_ v: StageView, context: Context) {}
}

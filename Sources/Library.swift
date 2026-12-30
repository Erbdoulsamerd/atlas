import AppKit
import Photos
import simd

struct Found { var path: String; var size: Int64; var modified: Double; var created: Double }

/// One picture. Its position in `Library.items` is also its slot on disk and on the GPU.
struct Item: Codable {
    var path: String
    var size: Int64
    var modified: Double, created: Double
    var width = 0, height = 0
    var L: Float = 0, a: Float = 0, b: Float = 0, hue: Float = 0
    var ready = false       // thumbnail exists
    var gone = false        // file no longer there; slot can be reused
    var failed = false      // could not be decoded
    var tags: [String]?     // what is in it; nil until looked at

    var chroma: Float { (a * a + b * b).squareRoot() }
    var aspect: Float { height > 0 ? Float(width) / Float(height) : 1 }
    var isPhotos: Bool { path.hasPrefix(PhotosSource.scheme) }
    var name: String { isPhotos ? "Photo" : (path as NSString).lastPathComponent }
    var folder: String {
        if isPhotos { return "Apple Photos" }
        return ((path as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath
    }
    /// Icons, vector glyphs and other interface scraps.
    var isGraphic: Bool {
        if min(width, height) < 128 { return true }
        return ["svg", "ico", "icns", "xbm"].contains((path as NSString).pathExtension.lowercased())
    }
}

final class Library: ObservableObject {
    private(set) var items: [Item] = []
    private var slots: [String: Int] = [:]
    private var free: [Int] = []

    @Published private(set) var isScanning = false
    @Published private(set) var pending = 0
    @Published private(set) var blocked: [String] = []
    @Published private(set) var photosDenied = false
    @Published private(set) var untagged = 0

    /// Called on the main thread.
    var onMini: ((Int, UnsafeRawPointer) -> Void)?
    var onChange: (() -> Void)?
    var onTags: (() -> Void)?

    let dir: URL
    private let minis: FileHandle
    private let decodeQueue = OperationQueue()
    private let hugeQueue = OperationQueue()
    private let ioQueue = DispatchQueue(label: "atlas.io", qos: .utility)
    private var stream: FSEventStreamRef?
    private var rescanWanted = false
    private var unsaved = 0

    static let types: Set<String> = [
        "jpg", "jpeg", "jfif", "png", "heic", "heif", "webp", "gif", "tif", "tiff", "bmp", "avif", "jp2", "psd",
        "cr2", "cr3", "nef", "arw", "dng", "raf", "orf", "rw2", "svg", "ico", "icns", "xbm"]
    /// Folders that hold software, not someone's pictures.
    static let skipped: Set<String> = [
        "node_modules", "bower_components", "site-packages", "__pycache__", "venv", "Pods", "DerivedData", "Carthage"]

    init() {
        dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("local.atlas.images")
        try? FileManager.default.createDirectory(at: dir.appendingPathComponent("h"), withIntermediateDirectories: true)
        let m = dir.appendingPathComponent("minis.bin")
        if !FileManager.default.fileExists(atPath: m.path) { FileManager.default.createFile(atPath: m.path, contents: nil) }
        minis = try! FileHandle(forUpdating: m)
        decodeQueue.maxConcurrentOperationCount = max(2, min(6, ProcessInfo.processInfo.activeProcessorCount - 2))
        decodeQueue.qualityOfService = .userInitiated
        hugeQueue.maxConcurrentOperationCount = 2; hugeQueue.qualityOfService = .utility
    }

    func hiURL(_ slot: Int) -> URL { dir.appendingPathComponent("h/\(slot).jpg") }

    // MARK: Start up

    func start() {
        load()
        startTagging()
        rescan()
        watch()
    }

    private func load() {
        guard let d = try? Data(contentsOf: dir.appendingPathComponent("index.json")),
              let saved = try? JSONDecoder().decode([Item].self, from: d) else { return }
        items = saved
        if UserDefaults.standard.integer(forKey: "tagVersion") != Tagger.version {
            for i in items.indices { items[i].tags = nil }
            UserDefaults.standard.set(Tagger.version, forKey: "tagVersion")
        }
        let blob = (try? Data(contentsOf: dir.appendingPathComponent("minis.bin"), options: .alwaysMapped)) ?? Data()
        blob.withUnsafeBytes { raw in
            for i in items.indices {
                if items[i].gone { free.append(i); continue }
                slots[items[i].path] = i
                guard items[i].ready else { continue }
                if (i + 1) * Mini.bytes <= raw.count { onMini?(i, raw.baseAddress! + i * Mini.bytes) }
                else { items[i].ready = false }
            }
        }
        onChange?()
    }

    func save() {
        unsaved = 0
        let snapshot = items, url = dir.appendingPathComponent("index.json")
        ioQueue.async { if let d = try? JSONEncoder().encode(snapshot) { try? d.write(to: url, options: .atomic) } }
    }

    func saveNow() {
        ioQueue.sync {}
        if let d = try? JSONEncoder().encode(items) { try? d.write(to: dir.appendingPathComponent("index.json"), options: .atomic) }
    }

    // MARK: Finding files

    var extraFolders: [String] {
        get { UserDefaults.standard.stringArray(forKey: "extraFolders") ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: "extraFolders") }
    }
    var usesPhotos: Bool {
        get { UserDefaults.standard.bool(forKey: "usesPhotos") }
        set { UserDefaults.standard.set(newValue, forKey: "usesPhotos") }
    }

    private var roots: [URL] {
        let fm = FileManager.default, home = fm.homeDirectoryForCurrentUser
        var r = ((try? fm.contentsOfDirectory(at: home, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? [])
            .filter { $0.lastPathComponent != "Library" }
        r.append(home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs"))
        r.append(URL(fileURLWithPath: "/Users/Shared"))
        return r + extraFolders.map { URL(fileURLWithPath: $0) }
    }

    func rescan() {
        if isScanning { rescanWanted = true; return }
        isScanning = true
        let roots = self.roots, photos = usesPhotos
        DispatchQueue.global(qos: .userInitiated).async {
            var (found, denied, failedRoots) = Self.enumerate(roots)
            if photos { found += PhotosSource.list() }
            DispatchQueue.main.async { self.merge(found, denied, failedRoots) }
        }
    }

    private static func enumerate(_ roots: [URL]) -> ([Found], [String], [String]) {
        var out = [Found](), seen = Set<String>(), denied = [String](), failed = [String]()
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey, .creationDateKey]

        func add(_ url: URL) {
            guard types.contains(url.pathExtension.lowercased()), seen.insert(url.path).inserted else { return }
            // Reading a file that only lives in iCloud would download it. Leave those alone.
            var st = stat()
            guard lstat(url.path, &st) == 0, st.st_flags & 0x4000_0000 == 0, st.st_mode & S_IFMT == S_IFREG, st.st_size > 0 else { return }
            out.append(Found(path: url.path, size: st.st_size,
                             modified: Double(st.st_mtimespec.tv_sec), created: Double(st.st_birthtimespec.tv_sec)))
        }

        for root in roots {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDir) else { continue }
            guard isDir.boolValue else { add(root); continue }
            if skipped.contains(root.lastPathComponent) { continue }
            do { _ = try FileManager.default.contentsOfDirectory(atPath: root.path) }
            catch {
                failed.append(root.path)
                if ["Desktop", "Documents", "Downloads", "Pictures"].contains(root.lastPathComponent) { denied.append(root.lastPathComponent) }
                continue
            }
            guard let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { _, _ in true }) else { continue }
            for case let url as URL in walk {
                autoreleasepool {
                    if skipped.contains(url.lastPathComponent) { walk.skipDescendants(); return }
                    add(url)
                }
            }
        }
        return (out, denied, failed)
    }

    private func merge(_ found: [Found], _ denied: [String], _ failedRoots: [String]) {
        blocked = denied
        var alive = Set<Int>(minimumCapacity: found.count), todo = [Int]()
        for f in found {
            if let i = slots[f.path] {
                alive.insert(i)
                let changed = items[i].size != f.size || items[i].modified != f.modified
                if changed {
                    items[i].size = f.size; items[i].modified = f.modified; items[i].failed = false
                }
                if changed || (!items[i].ready && !items[i].failed) { todo.append(i) }
            } else {
                let item = Item(path: f.path, size: f.size, modified: f.modified, created: f.created)
                let i: Int
                if let r = free.popLast() { i = r; items[i] = item } else { i = items.count; items.append(item) }
                slots[f.path] = i; alive.insert(i); todo.append(i)
            }
        }
        // A folder we could not open is not the same as a folder that is empty.
        for (path, i) in slots where !alive.contains(i) && !failedRoots.contains(where: { path.hasPrefix($0 + "/") }) {
            items[i].gone = true; items[i].ready = false
            slots[path] = nil; free.append(i)
        }
        todo.sort { items[$0].created > items[$1].created }     // newest pictures arrive first
        pending = todo.count
        onChange?()
        todo.forEach(enqueue)
        if todo.isEmpty { finishScan() }
    }

    private func enqueue(_ i: Int) {
        let path = items[i].path
        let work = { [self] in
            autoreleasepool {
                let d = Thumbnailer.decode(path: path)
                if let d { try? d.jpeg.write(to: hiURL(i)) }
                DispatchQueue.main.async { self.finished(i, path, d) }
            }
        }
        decodeQueue.addOperation { [hugeQueue] in
            // RAW files are large on paper but carry a ready-made preview.
            let raw = Thumbnailer.isRaw(URL(fileURLWithPath: path))
            if !raw && autoreleasepool(invoking: { Thumbnailer.isHuge(path) }) { hugeQueue.addOperation(work) } else { work() }
        }
    }

    private var holds = 0
    func holdIndexing(_ on: Bool) {
        holds += on ? 1 : -1
        decodeQueue.isSuspended = holds > 0; hugeQueue.isSuspended = holds > 0
    }

    private func finished(_ i: Int, _ path: String, _ d: Decoded?) {
        pending -= 1
        if items[i].path == path, !items[i].gone {
            if let d {
                items[i].width = d.width; items[i].height = d.height
                items[i].L = d.L; items[i].a = d.a; items[i].b = d.b; items[i].hue = d.hue
                items[i].ready = true; items[i].tags = nil
                d.mini.withUnsafeBytes { onMini?(i, $0.baseAddress!) }
                ioQueue.async { [minis] in
                    d.mini.withUnsafeBytes { raw in
                        _ = pwrite(minis.fileDescriptor, raw.baseAddress!, Mini.bytes, off_t(i * Mini.bytes))
                    }
                }
            } else { items[i].ready = false; items[i].failed = true }
        }
        onChange?()
        unsaved += 1
        if pending == 0 { finishScan() } else if unsaved > 1500 { save() }
    }

    private func finishScan() {
        isScanning = false
        save()
        if rescanWanted { rescanWanted = false; rescan() } else { startTagging() }
    }

    // MARK: Looking at what is in them

    private var tagTodo: [Int] = [], isTagging = false
    private var recogniser: Recogniser?      // only in memory while there is something to look at

    private func startTagging() {
        // Newest pictures sit at the end and are taken first.
        tagTodo = items.indices.filter { items[$0].ready && !items[$0].gone && items[$0].tags == nil }
            .sorted { items[$0].created < items[$1].created }
        untagged = tagTodo.count
        tagNext()
    }

    private func tagNext() {
        guard !isTagging, pending == 0, !tagTodo.isEmpty else { return }
        if holds > 0 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self.tagNext() }; return }
        isTagging = true
        let batch = Array(tagTodo.suffix(48)); tagTodo.removeLast(batch.count)
        let jobs = batch.map { ($0, items[$0].path, items[$0].modified, hiURL($0)) }
        let ready = recogniser
        DispatchQueue.global(qos: .utility).async {
            let recogniser = ready ?? Recogniser()
            var found = [[String]](repeating: [], count: jobs.count)
            let lock = NSLock()
            DispatchQueue.concurrentPerform(iterations: 4) { lane in
                for k in stride(from: lane, to: jobs.count, by: 4) {
                    let t = autoreleasepool { Tagger.tags(jobs[k].3, recogniser) }
                    lock.lock(); found[k] = t; lock.unlock()
                }
            }
            DispatchQueue.main.async {
                for (k, j) in jobs.enumerated() where self.items[j.0].path == j.1 && self.items[j.0].modified == j.2 {
                    self.items[j.0].tags = found[k]
                }
                self.isTagging = false
                self.recogniser = self.tagTodo.isEmpty ? nil : recogniser
                self.untagged = self.tagTodo.count
                self.unsaved += jobs.count
                if self.tagTodo.isEmpty || self.unsaved > 3000 { self.save() }
                self.onTags?()
                self.tagNext()
            }
        }
    }

    // MARK: Staying current

    private func watch() {
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let paths = ([FileManager.default.homeDirectoryForCurrentUser.path] + extraFolders) as CFArray
        let cb: FSEventStreamCallback = { _, info, n, paths, _, _ in
            let list = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            let library = NSHomeDirectory() + "/Library/"
            let relevant = list.contains { p in
                (!p.hasPrefix(library) || p.hasPrefix(library + "Mobile Documents/"))
                    && Library.types.contains((p as NSString).pathExtension.lowercased())
                    && !p.split(separator: "/").contains { Library.skipped.contains(String($0)) || $0.hasPrefix(".") }
            }
            if relevant { Unmanaged<Library>.fromOpaque(info!).takeUnretainedValue().rescan() }
        }
        guard let s = FSEventStreamCreate(nil, cb, &ctx, paths, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 6,
            FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes)) else { return }
        FSEventStreamSetDispatchQueue(s, .main)
        FSEventStreamStart(s)
        stream = s
    }

    func addFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.allowsMultipleSelection = true
        p.prompt = "Add"; p.message = "Choose folders or drives to include"
        guard p.runModal() == .OK else { return }
        extraFolders = Array(Set(extraFolders + p.urls.map(\.path)))
        if let s = stream { FSEventStreamStop(s); FSEventStreamInvalidate(s); FSEventStreamRelease(s); stream = nil }
        watch(); rescan()
    }

    func connectPhotos() {
        PHPhotoLibrary.requestAuthorization(for: .readWrite) { status in
            DispatchQueue.main.async {
                let ok = status == .authorized || status == .limited
                self.usesPhotos = ok; self.photosDenied = !ok
                if ok { self.rescan() }
            }
        }
    }
}

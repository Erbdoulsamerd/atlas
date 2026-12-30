import SwiftUI
import AppKit

extension Font {
    static func product(_ size: CGFloat, bold: Bool = false) -> Font {
        let name = bold ? "ProductSans-Bold" : "ProductSans-Regular"
        return NSFont(name: name, size: size) != nil ? .custom(name, fixedSize: size) : .system(size: size, weight: bold ? .bold : .regular)
    }
}

struct Theme {
    let night: Bool
    var ink: Color { night ? Color(white: 0.95) : Color(white: 0.07) }
    var soft: Color { night ? Color(white: 0.66) : Color(white: 0.36) }
    var paper: Color { night ? Color(red: 0.055, green: 0.057, blue: 0.063) : Color(red: 0.988, green: 0.988, blue: 0.984) }
    var chip: Color { night ? Color(white: 0.13) : .white }
    static let tape = Color(red: 0.188, green: 0.447, blue: 0.937)
}

struct RootView: View {
    @ObservedObject var stage: Stage
    @ObservedObject var library: Library
    @FocusState private var searching: Bool
    @State private var showTags = false
    private var theme: Theme { Theme(night: stage.night) }

    var body: some View {
        ZStack {
            StageHost(stage: stage).ignoresSafeArea()
            if stage.shown == 0 { empty }
            chrome
                .opacity(stage.opened == nil ? 1 : 0)
                .allowsHitTesting(stage.opened == nil)
                .animation(.easeOut(duration: 0.2), value: stage.opened == nil)
            if let h = stage.hover { HoverLabel(item: library.items[h.slot], point: h.point) }
            if let o = stage.opened {
                PrintView(stage: stage, slot: o.slot, from: o.from, theme: theme).transition(.identity)
            }
        }
        .ignoresSafeArea()
        .frame(minWidth: 760, minHeight: 540)
        .background(theme.paper)
        .preferredColorScheme(stage.night ? .dark : .light)
        .onReceive(NotificationCenter.default.publisher(for: .find)) { _ in searching = true }
        .onReceive(NotificationCenter.default.publisher(for: .tags)) { _ in showTags.toggle() }
    }

    private var chrome: some View {
        VStack {
            ZStack(alignment: .top) {
                ViewThatFits(in: .horizontal) {
                    Picker3(options: ViewMode.allCases, title: \.title, selection: $stage.mode, theme: theme)
                    shapeMenu
                }.padding(.horizontal, 204)
                HStack(alignment: .top) {
                    TagFilter(stage: stage, library: library, theme: theme, open: $showTags).padding(.leading, 66)
                    Spacer()
                    search
                }
            }
            Spacer()
            HStack(alignment: .bottom) {
                count
                Spacer()
                HStack(spacing: 8) {
                    Picker3(options: SortMode.allCases, title: \.title, selection: $stage.sort, theme: theme)
                    options
                }
            }
        }
        .padding(.horizontal, 22).padding(.top, 14).padding(.bottom, 20)
    }

    /// Narrow windows get the shapes as a menu.
    private var shapeMenu: some View {
        Menu {
            Picker("Shape", selection: $stage.mode) { ForEach(ViewMode.allCases) { Text($0.title).tag($0) } }.pickerStyle(.inline).labelsHidden()
        } label: {
            HStack(spacing: 6) {
                Text(stage.mode.title).font(.product(13))
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
            }.foregroundStyle(theme.ink).padding(.horizontal, 15).frame(height: 34).contentShape(Capsule())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().chip(theme).accessibilityLabel("Shape")
    }

    private var search: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .medium)).foregroundStyle(theme.soft)
            TextField("", text: $stage.query, prompt: Text("Name, folder or tag").foregroundColor(theme.soft))
                .textFieldStyle(.plain).font(.product(13)).foregroundStyle(theme.ink)
                .focused($searching)
                .onSubmit { release() }
                .onExitCommand { stage.query = ""; release() }
                .accessibilityLabel("Search by name, folder or tag")
            if !stage.query.isEmpty {
                Button { stage.query = ""; release() } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)) }
                    .buttonStyle(.plain).foregroundStyle(theme.soft).accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 13).frame(width: 190, height: 34)
        .chip(theme)
    }
    private func release() { searching = false; stage.view?.window?.makeFirstResponder(stage.view) }

    private var count: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(stage.shown.formatted()).font(.product(52)).tracking(-1.5).foregroundStyle(theme.ink)
                .contentTransition(.numericText()).animation(.snappy, value: stage.shown)
            Text(status).font(.product(13)).foregroundStyle(theme.soft).monospacedDigit()
            if !library.blocked.isEmpty {
                Button {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders")!)
                } label: {
                    Text("\(library.blocked.formatted(.list(type: .and))) can’t be read. Allow access")
                        .font(.product(13)).foregroundStyle(Theme.tape)
                }.buttonStyle(.plain).padding(.top, 3)
            }
        }
        .padding(.horizontal, stage.mode.fillsWindow ? 16 : 0).padding(.vertical, stage.mode.fillsWindow ? 10 : 0)
        .background(RoundedRectangle(cornerRadius: 18).fill(theme.paper.opacity(stage.mode.fillsWindow ? 0.94 : 0)))
    }

    private var status: String {
        if library.pending > 0 && stage.query.isEmpty && stage.tags.isEmpty { return "images so far, \(library.pending.formatted()) to go" }
        if !stage.query.isEmpty || !stage.tags.isEmpty { return stage.shown == 1 ? "image matches" : "images match" }
        if library.isScanning { return stage.shown == 0 ? "Looking through your folders" : "images, checking for new ones" }
        return stage.shown == 1 ? "image on this Mac" : "images on this Mac"
    }

    private var options: some View {
        Menu {
            Button(stage.night ? "Paper background" : "Night background") { stage.night.toggle() }
            Button(stage.showGraphics ? "Hide icons and tiny graphics"
                   : "Show icons and tiny graphics" + (stage.hiddenGraphics > 0 ? " (\(stage.hiddenGraphics.formatted()))" : "")) { stage.showGraphics.toggle() }
            Divider()
            Button("Add folder or drive…") { library.addFolder() }
            if !library.usesPhotos { Button("Include Apple Photos…") { library.connectPhotos() } }
            if library.photosDenied { Text("Photos access is off in System Settings") }
            Button("Look for new images") { library.rescan() }
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 14, weight: .semibold)).foregroundStyle(theme.ink).frame(width: 34, height: 34)
                .contentShape(Circle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .chip(theme).accessibilityLabel("Options")
    }

    private var empty: some View {
        Group {
            if !stage.query.isEmpty { Text("Nothing matches “\(stage.query)”") }
            else if !stage.tags.isEmpty { Text("Nothing has all of those tags") }
            else if library.isScanning { Text("Gathering your images") }
            else { Text("No images found yet") }
        }.font(.product(22)).foregroundStyle(theme.soft).allowsHitTesting(false)
    }
}

extension View {
    func chip(_ t: Theme) -> some View {
        background(Capsule().fill(t.chip))
            .overlay(Capsule().strokeBorder(t.ink.opacity(0.09), lineWidth: 1).allowsHitTesting(false))
            .shadow(color: .black.opacity(0.07), radius: 8, y: 3)
    }
}

struct Picker3<T: Identifiable & Equatable>: View {
    let options: [T]
    let title: KeyPath<T, String>
    @Binding var selection: T
    let theme: Theme
    @Namespace private var space
    var body: some View {
        HStack(spacing: 0) {
            ForEach(options) { o in
                Button { selection = o } label: {
                    Text(o[keyPath: title]).font(.product(13))
                        .foregroundStyle(o == selection ? theme.paper : theme.ink)
                        .padding(.horizontal, 14).frame(height: 28)
                        .background { if o == selection { Capsule().fill(theme.ink).matchedGeometryEffect(id: "on", in: space) } }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(o == selection ? .isSelected : [])
            }
        }
        .padding(3).chip(theme)
        .animation(.snappy(duration: 0.28), value: options.firstIndex(of: selection))
    }
}

/// Filter by what is in the pictures. Every tag you pick narrows the rest of the list.
struct TagFilter: View {
    @ObservedObject var stage: Stage
    @ObservedObject var library: Library
    let theme: Theme
    @Binding var open: Bool
    @State private var find = ""

    private var rows: [Stage.TagCount] {
        let rest = stage.tagCounts.filter { !stage.tags.contains($0.name) && (find.isEmpty || $0.name.localizedCaseInsensitiveContains(find)) }
        return stage.tags.compactMap { t in stage.tagCounts.first { $0.name == t } } + rest
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { open.toggle(); find = "" } label: {
                HStack(spacing: 7) {
                    Text("Tags").font(.product(13))
                    if !stage.tags.isEmpty { Text("\(stage.tags.count)").font(.product(12, bold: true)) }
                    Image(systemName: open ? "chevron.up" : "chevron.down").font(.system(size: 9, weight: .bold))
                }
                .foregroundStyle(theme.ink).padding(.horizontal, 15).frame(height: 34).contentShape(Capsule())
            }
            .buttonStyle(.plain).chip(theme)

            if open { panel.transition(.scale(scale: 0.96, anchor: .topLeading).combined(with: .opacity)) }
            else { ForEach(stage.tags, id: \.self) { picked($0) } }
        }
        .animation(.snappy(duration: 0.22), value: open)
    }

    private func picked(_ t: String) -> some View {
        Button { stage.toggle(tag: t) } label: {
            HStack(spacing: 7) { Text(t).font(.product(13)); Image(systemName: "xmark").font(.system(size: 8, weight: .bold)) }
                .foregroundStyle(theme.paper).padding(.horizontal, 13).frame(height: 28)
                .background(Capsule().fill(theme.ink)).contentShape(Capsule())
        }.buttonStyle(.plain).accessibilityLabel("Remove \(t)")
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                TextField("", text: $find, prompt: Text("Find a tag").foregroundColor(theme.soft))
                    .textFieldStyle(.plain).font(.product(13)).foregroundStyle(theme.ink).accessibilityLabel("Find a tag")
                if !stage.tags.isEmpty {
                    Button("Clear") { stage.tags = [] }.buttonStyle(.plain).font(.product(13)).foregroundStyle(Theme.tape)
                }
            }.padding(.horizontal, 16).frame(height: 42)
            Rectangle().fill(theme.ink.opacity(0.09)).frame(height: 1)
            if rows.isEmpty {
                Text(!find.isEmpty ? "No tag called “\(find)”" : library.untagged > 0 || library.isScanning ? "Tags appear here shortly" : "No tags yet")
                    .font(.product(13)).foregroundStyle(theme.soft).padding(16)
            }
            ScrollView {
                LazyVStack(spacing: 1) {
                    ForEach(rows) { r in
                        TagRow(tag: r, on: stage.tags.contains(r.name), theme: theme) { stage.toggle(tag: r.name) }
                    }
                }.padding(6)
            }.frame(height: rows.isEmpty ? 0 : min(380, CGFloat(rows.count) * 31 + 12))
            if library.untagged > 0 {
                Text("Still looking at \(library.untagged.formatted()) images").font(.product(12)).foregroundStyle(theme.soft)
                    .monospacedDigit().padding(.horizontal, 16).padding(.bottom, 11).padding(.top, 4)
            }
        }
        .frame(width: 236)
        .background(RoundedRectangle(cornerRadius: 18).fill(theme.chip))
        .clipShape(RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(theme.ink.opacity(0.09), lineWidth: 1).allowsHitTesting(false))
        .shadow(color: .black.opacity(0.1), radius: 16, y: 6)
    }
}

private struct TagRow: View {
    let tag: Stage.TagCount
    let on: Bool
    let theme: Theme
    let act: () -> Void
    @State private var over = false
    var body: some View {
        Button(action: act) {
            HStack {
                Text(tag.name).font(.product(13)).lineLimit(1)
                Spacer()
                Text(tag.count.formatted()).font(.product(12)).monospacedDigit().opacity(on ? 0.8 : 0.65)
            }
            .foregroundStyle(on ? theme.paper : theme.ink)
            .padding(.horizontal, 10).frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 12).fill(theme.ink.opacity(on ? 1 : over ? 0.07 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { over = $0 }
        .accessibilityLabel("\(tag.name), \(tag.count) images").accessibilityAddTraits(on ? .isSelected : [])
    }
}

struct HoverLabel: View {
    let item: Item
    let point: CGPoint
    var body: some View {
        GeometryReader { g in
            Text(item.name).font(.product(12)).lineLimit(1).truncationMode(.middle)
                .foregroundStyle(.white).padding(.horizontal, 10).padding(.vertical, 5)
                .background(Capsule().fill(Color(white: 0.07)))
                .frame(maxWidth: 260, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .offset(x: point.x > g.size.width - 290 ? point.x - 274 : point.x + 14,
                        y: point.y > g.size.height - 60 ? point.y - 38 : point.y + 18)
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// Torn painter's tape.
struct Tape: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        let pts: [(CGFloat, CGFloat)] = [(0.03, 0.06), (0.35, 0.0), (0.7, 0.05), (0.98, 0.02), (0.95, 0.3), (1.0, 0.55), (0.96, 0.97),
                                         (0.6, 1.0), (0.3, 0.95), (0.0, 0.99), (0.04, 0.7), (0.0, 0.4)]
        for (i, q) in pts.enumerated() {
            let c = CGPoint(x: r.minX + q.0 * r.width, y: r.minY + q.1 * r.height)
            if i == 0 { p.move(to: c) } else { p.addLine(to: c) }
        }
        p.closeSubpath(); return p
    }
}

/// The opened picture: a white print taped to the wall.
struct PrintView: View {
    @ObservedObject var stage: Stage
    let slot: Int
    let from: CGRect
    let theme: Theme
    @State private var image: NSImage?
    @State private var out = false
    @State private var copied = false

    private var item: Item { stage.library.items[slot] }

    var body: some View {
        GeometryReader { g in
            let a = CGFloat(min(8, max(0.12, item.aspect)))
            let border: CGFloat = 12
            let room = CGSize(width: g.size.width - 160, height: g.size.height - 236)
            // Small pictures are not blown up past twice their size.
            let limit = CGFloat(max(item.width, item.height)) * 2 / max(a, 1)
            let h = min(room.height, room.width / a, max(80, limit))
            let print = CGSize(width: h * a, height: h)
            let center = CGPoint(x: g.size.width / 2, y: (g.size.height - 98) / 2 + 6)
            ZStack {
                Color.clear.contentShape(Rectangle()).onTapGesture { leave() }

                ZStack(alignment: .top) {
                    Group {
                        if let image { Image(nsImage: image).resizable().interpolation(.high) } else { Color(white: 0.9) }
                    }
                    .frame(width: print.width, height: print.height)
                    .padding(border).background(Color.white)
                    .shadow(color: .black.opacity(out ? 0.22 : 0), radius: 26, y: 14)
                    .shadow(color: .black.opacity(out ? 0.14 : 0), radius: 2, y: 1)
                    Tape().fill(Theme.tape).frame(width: 62, height: 25).rotationEffect(.degrees(-3)).offset(y: -15)
                        .scaleEffect(out ? 1 : 0.2, anchor: .bottom).opacity(out ? 1 : 0)
                }
                .rotationEffect(.degrees(out ? Double(Arrangement.hash(slot)) * 1.8 - 0.9 : 0))
                .scaleEffect(out ? 1 : max(0.01, from.height / (print.height + border * 2)))
                .position(out ? center : CGPoint(x: from.midX, y: from.midY))

                HStack(alignment: .center, spacing: 24) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.name).font(.product(17, bold: true)).foregroundStyle(theme.ink).lineLimit(1).truncationMode(.middle)
                        Text(details).font(.product(13)).foregroundStyle(theme.soft).lineLimit(1).truncationMode(.middle)
                        if let tags = item.tags, !tags.isEmpty {
                            HStack(spacing: 6) {
                                ForEach(tags.prefix(6), id: \.self) { t in
                                    Button { stage.tags = [t]; leave() } label: {
                                        Text(t).font(.product(12)).foregroundStyle(theme.paper).lineLimit(1).fixedSize()
                                            .padding(.horizontal, 10).frame(height: 23)
                                            .background(Capsule().fill(theme.ink)).contentShape(Capsule())
                                    }.buttonStyle(.plain).help("Show everything tagged \(t)")
                                }
                            }.padding(.top, 5)
                        }
                    }
                    Spacer(minLength: 0)
                    HStack(spacing: 8) {
                        action("chevron.left", "Previous") { stage.step(-1) }
                        action("chevron.right", "Next") { stage.step(1) }
                        if !item.isPhotos {
                            text(copied ? "Copied" : "Copy") { copy() }
                            text("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.path)]) }
                            text("Open") { NSWorkspace.shared.open(URL(fileURLWithPath: item.path)) }
                        }
                        action("xmark", "Close") { leave() }
                    }.fixedSize()
                }
                .padding(.horizontal, 28)
                .frame(width: g.size.width)
                .position(x: g.size.width / 2, y: g.size.height - 56)
                .opacity(out ? 1 : 0)
            }
        }
        .onAppear { withAnimation(.spring(duration: 0.48, bounce: 0.14)) { out = true } }
        .task(id: slot) { await load() }
        .onChange(of: slot) { copied = false }
    }

    private var details: String {
        var p = [item.folder]
        if item.created > 0 { p.append(Date(timeIntervalSince1970: item.created).formatted(date: .long, time: .omitted)) }
        p.append("\(item.width) × \(item.height)")
        if item.size > 0 { p.append(item.size.formatted(.byteCount(style: .file))) }
        return p.joined(separator: "   ")
    }

    private func load() async {
        let path = item.path, s = slot
        if let quick = NSImage(contentsOf: stage.library.hiURL(s)) { image = quick }
        stage.library.holdIndexing(true)        // the picture you asked for comes first
        let big = await Task.detached(priority: .userInitiated) { Thumbnailer.full(path: path, side: 2600) }.value
        stage.library.holdIndexing(false)
        if !Task.isCancelled, s == slot, let big { image = NSImage(cgImage: big, size: .zero) }
    }

    private func leave() { stage.close() }

    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([URL(fileURLWithPath: item.path) as NSURL])
        copied = true
    }
    private func action(_ icon: String, _ label: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Image(systemName: icon).font(.system(size: 12, weight: .semibold)).foregroundStyle(theme.ink)
                .frame(width: 34, height: 34).contentShape(Circle())
        }.buttonStyle(.plain).chip(theme).help(label).accessibilityLabel(label)
    }
    private func text(_ label: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Text(label).font(.product(13)).foregroundStyle(theme.ink).padding(.horizontal, 15).frame(height: 34).contentShape(Capsule())
        }.buttonStyle(.plain).chip(theme)
    }
}

extension Notification.Name { static let find = Notification.Name("atlas.find"), tags = Notification.Name("atlas.tags") }

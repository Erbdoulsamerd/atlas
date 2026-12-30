import SwiftUI
import AppKit

@main
struct AtlasApp: App {
    @NSApplicationDelegateAdaptor(Delegate.self) private var delegate
    @StateObject private var stage: Stage
    private let library: Library

    init() {
        let l = Library()
        library = l
        let s = Stage(library: l)
        _stage = StateObject(wrappedValue: s)
        Delegate.stage = s
    }

    var body: some Scene {
        Window("Atlas", id: "main") { RootView(stage: stage, library: library) }
            .windowStyle(.hiddenTitleBar)
            .defaultSize(width: 1320, height: 860)
            .commands {
                CommandGroup(replacing: .newItem) {
                    Button("Add Folder or Drive…") { library.addFolder() }.keyboardShortcut("o")
                    Button("Look for New Images") { library.rescan() }.keyboardShortcut("r")
                }
                CommandGroup(after: .textEditing) {
                    Button("Find") { NotificationCenter.default.post(name: .find, object: nil) }.keyboardShortcut("f")
                }
                CommandGroup(before: .toolbar) {
                    ForEach(ViewMode.allCases) { m in
                        Button(m.title) { stage.mode = m }.keyboardShortcut(KeyEquivalent(Character("\(m.rawValue + 1)")))
                    }
                    Divider()
                    Button("Zoom In") { stage.zoom(1.5, at: nil) }.keyboardShortcut("=")
                    Button("Zoom Out") { stage.zoom(1 / 1.5, at: nil) }.keyboardShortcut("-")
                    Button("Reset View") { stage.resetView() }.keyboardShortcut("0")
                    Divider()
                    Button(stage.night ? "Paper Background" : "Night Background") { stage.night.toggle() }.keyboardShortcut("d")
                    Divider()
                }
                CommandMenu("Tags") {
                    Button("Show or Hide Tags") { NotificationCenter.default.post(name: .tags, object: nil) }.keyboardShortcut("t")
                    Button("Clear Tags") { stage.tags = [] }.keyboardShortcut("t", modifiers: [.command, .shift]).disabled(stage.tags.isEmpty)
                    Divider()
                    ForEach(stage.tagCounts.prefix(15)) { t in
                        Toggle(t.name, isOn: Binding(get: { stage.tags.contains(t.name) }, set: { _ in stage.toggle(tag: t.name) }))
                    }
                }
            }
    }
}

final class Delegate: NSObject, NSApplicationDelegate {
    static var stage: Stage!
    func applicationDidFinishLaunching(_ n: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        Self.stage.library.start()
        // Draw nothing while nobody can see it.
        NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: nil, queue: .main) { n in
            guard let w = n.object as? NSWindow, w === Self.stage.view?.window else { return }
            Self.stage.view?.isPaused = !w.occlusionState.contains(.visible)
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ n: Notification) { Self.stage.library.saveNow() }
}

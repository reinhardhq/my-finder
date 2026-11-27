import AppKit
import MyFinderCore
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    var onTerminate: (() -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        onTerminate?()
    }
}

enum SessionStore {
    static var url: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("my-finder/session.json")
    }

    /// MYFINDER_FRESH=1: 保存内容を読まず、書き換えもしない（普段使いのタブやお気に入りを壊さずに試せる）
    static let isFresh = ProcessInfo.processInfo.environment["MYFINDER_FRESH"] == "1"

    @MainActor
    static func save(_ state: AppState) {
        guard !isFresh else { return }
        try? state.saveSession(to: url)
    }
}

@main
struct MyFinderApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var state: AppState
    @State private var ui = UIModel()

    init() {
        let session = SessionStore.isFresh ? nil : AppState.loadSession(from: SessionStore.url)
        _state = State(initialValue: AppState(session: session, pasteboard: SystemPasteboard()))
    }

    var body: some Scene {
        Window("my-finder", id: "main") {
            ContentView()
                .environment(state)
                .environment(ui)
                .frame(minWidth: 900, minHeight: 560)
                .onAppear {
                    let state = state
                    delegate.onTerminate = { SessionStore.save(state) }
                }
        }
        .defaultSize(width: 1280, height: 820)
        .commands { FinderCommands(state: state, ui: ui) }
    }
}

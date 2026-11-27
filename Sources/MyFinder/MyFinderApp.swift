import AppKit
import MyFinderCore
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    var onTerminate: (() -> Void)?
    /// 他のアプリから「開く」「Finder で表示」で渡された場所を受け取る。画面ができる前に届いた分は溜めておく
    var onOpenURLs: (([URL]) -> Void)? {
        didSet {
            guard let onOpenURLs, !pendingURLs.isEmpty else { return }
            let urls = pendingURLs
            pendingURLs = []
            onOpenURLs(urls)
        }
    }
    private var pendingURLs: [URL] = []

    func applicationWillFinishLaunching(_ notification: Notification) {
        DefaultFileViewer.keepOwnRevealInFinder()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if let onOpenURLs {
            onOpenURLs(urls)
        } else {
            pendingURLs += urls
        }
        if let window = NSApp.windows.first(where: { $0.canBecomeMain }) {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        }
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
                    delegate.onOpenURLs = { urls in state.openExternal(urls) }
                    ui.isDefaultFileViewer = DefaultFileViewer.isEnabled
                }
        }
        .defaultSize(width: 1280, height: 820)
        .commands { FinderCommands(state: state, ui: ui) }
    }
}

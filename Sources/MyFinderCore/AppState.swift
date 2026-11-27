import Foundation
import Observation

/// クリップボードとのやりとり。アプリでは NSPasteboard、テストではメモリ上の実装を使う
public protocol PasteboardProviding: AnyObject {
    var changeCount: Int { get }
    func writeFileURLs(_ urls: [URL])
    func readFileURLs() -> [URL]
    func writeString(_ string: String)
}

public final class MemoryPasteboard: PasteboardProviding {
    public private(set) var changeCount = 0
    public private(set) var urls: [URL] = []
    public private(set) var string: String?
    public init() {}
    public func writeFileURLs(_ urls: [URL]) { self.urls = urls; string = nil; changeCount += 1 }
    public func readFileURLs() -> [URL] { urls }
    public func writeString(_ string: String) { self.string = string; urls = []; changeCount += 1 }
}

public enum PathCopyStyle: CaseIterable {
    case full, tilde, name, parent
}

/// お気に入りの色（Finder のタグと同じ 7 色）
public enum FavoriteColor: String, Codable, CaseIterable, Sendable {
    case blue, red, orange, yellow, green, purple, gray
    public static let `default` = FavoriteColor.blue
}

/// 保存する状態（次回起動時に復元）
public struct Session: Codable, Equatable {
    public struct Tab: Codable, Equatable {
        public var path: String
        public var sortOrder: SortOrder
    }
    public struct Pane: Codable, Equatable {
        public var tabs: [Tab]
        public var activeIndex: Int
    }
    public var panes: [Pane]
    public var activePaneIndex: Int
    public var isDualPane: Bool
    public var showHidden: Bool
    public var favorites: [String]
    /// パス → 色名。古いセッションには無いので省略可。知らない色名は読み飛ばす
    public var favoriteColors: [String: String]?
    public var recents: [String]
}

@MainActor
@Observable
public final class AppState {
    public private(set) var panes: [PaneState]
    public private(set) var activePaneIndex = 0
    public private(set) var isDualPane = true
    public private(set) var showHidden = false
    public private(set) var favorites: [URL]
    /// パス → 色。既定（青）のものは持たない
    public private(set) var favoriteColors: [String: FavoriteColor] = [:]
    public private(set) var recents = RecentLocations()
    /// 画面に出すエラー
    public var errorMessage: String?
    /// 切り取り中の項目（ペーストで移動する）
    public private(set) var cutItems: [URL] = []

    @ObservationIgnored public let pasteboard: PasteboardProviding
    @ObservationIgnored public let completer: PathCompleter
    @ObservationIgnored public let resolver: PathResolver
    @ObservationIgnored let operations: FileOperations
    @ObservationIgnored private var cutChangeCount: Int?
    @ObservationIgnored let home: URL

    public init(
        session: Session? = nil,
        pasteboard: PasteboardProviding = MemoryPasteboard(),
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileManager: FileManager = .default
    ) {
        self.pasteboard = pasteboard
        self.home = home.standardizedFileURL
        self.resolver = PathResolver(homeDirectory: home, fileManager: fileManager)
        self.completer = PathCompleter(resolver: resolver)
        self.operations = FileOperations(fileManager: fileManager)
        let fm = fileManager

        func existingDir(_ path: String) -> URL? {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { return nil }
            return URL(fileURLWithPath: path, isDirectory: true)
        }

        let defaults = [home, home.appendingPathComponent("Downloads")]
        if let session {
            showHidden = session.showHidden
            isDualPane = session.isDualPane
            var restored: [PaneState] = []
            for (i, p) in session.panes.prefix(2).enumerated() {
                let tabs = p.tabs.compactMap { t -> TabState? in
                    guard let url = existingDir(t.path) else { return nil }
                    return TabState(url: url, sortOrder: t.sortOrder, showHidden: session.showHidden)
                }
                let fallback = TabState(url: existingDir(defaults[i].path) ?? home, showHidden: session.showHidden)
                restored.append(PaneState(tabs: tabs.isEmpty ? [fallback] : tabs, activeIndex: p.activeIndex))
            }
            while restored.count < 2 {
                restored.append(PaneState(tabs: [TabState(url: home, showHidden: session.showHidden)]))
            }
            panes = restored
            activePaneIndex = min(max(session.activePaneIndex, 0), 1)
            favorites = session.favorites.compactMap(existingDir)
            let favoritePaths = Set(favorites.map(\.path))
            for (path, name) in session.favoriteColors ?? [:] {
                let key = URL(fileURLWithPath: path).asDirectory.path
                if favoritePaths.contains(key), let color = FavoriteColor(rawValue: name) {
                    favoriteColors[key] = color
                }
            }
            for r in session.recents.reversed() {
                if let u = existingDir(r) { recents.record(u) }
            }
        } else {
            panes = defaults.map { url in
                PaneState(tabs: [TabState(url: existingDir(url.path) ?? home)])
            }
            favorites = [
                home,
                home.appendingPathComponent("Desktop"),
                home.appendingPathComponent("Documents"),
                home.appendingPathComponent("Downloads"),
            ].compactMap { existingDir($0.path) }
        }
        if !isDualPane { activePaneIndex = 0 }

        for pane in panes {
            pane.configureTab = { [weak self] tab in self?.configure(tab) }
            for tab in pane.tabs { configure(tab) }
        }
        updateVisibility()
    }

    private func configure(_ tab: TabState) {
        tab.onNavigate = { [weak self] url in self?.recents.record(url) }
    }

    // MARK: - ペイン / タブ

    public var activePane: PaneState { panes[activePaneIndex] }
    public var activeTab: TabState { activePane.activeTab }
    public var otherPane: PaneState { panes[activePaneIndex == 0 ? 1 : 0] }

    public func activatePane(_ index: Int) {
        guard panes.indices.contains(index), isDualPane || index == 0 else { return }
        activePaneIndex = index
    }

    public func switchPane() {
        guard isDualPane else { return }
        activePaneIndex = activePaneIndex == 0 ? 1 : 0
    }

    public func toggleDualPane() {
        isDualPane.toggle()
        if !isDualPane { activePaneIndex = 0 }
        updateVisibility()
    }

    private func updateVisibility() {
        panes[0].setVisible(true)
        panes[1].setVisible(isDualPane)
    }

    public func newTab(at url: URL? = nil) {
        activePane.newTab(at: url ?? activeTab.url, showHidden: showHidden)
    }

    /// 他のアプリから渡された場所を開く（既定のフォルダ表示アプリにした時の「開く」「Finder で表示」）。
    /// フォルダはその中を、ファイルやパッケージ（.app など）は親フォルダを開いてそれを選ぶ。
    /// 開く先ごとに作業中のペインでタブを 1 つ使い、同じ場所を出しているタブがあればそれを使う
    @discardableResult
    public func openExternal(_ urls: [URL]) -> [Task<Void, Never>] {
        var groups: [(directory: URL, files: [URL])] = []
        for raw in urls where raw.isFileURL {
            let url = raw.standardizedFileURL
            guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]) else { continue }
            let isFolder = values.isDirectory == true && values.isPackage != true
            let directory = isFolder ? url.asDirectory : url.deletingLastPathComponent().asDirectory
            let files = isFolder ? [] : [url]
            if let i = groups.firstIndex(where: { $0.directory.path == directory.path }) {
                groups[i].files += files
            } else {
                groups.append((directory, files))
            }
        }
        let pane = activePane
        return groups.map { group in
            let tab: TabState
            if let existing = pane.tabs.first(where: { $0.url.path == group.directory.path }) {
                pane.select(existing.id)
                tab = existing
            } else {
                tab = pane.newTab(at: group.directory, showHidden: showHidden)
            }
            return tab.navigate(to: group.directory, selecting: group.files)
        }
    }

    public func closeActiveTab() {
        activePane.close(activePane.activeTabID)
    }

    public func reopenClosedTab() {
        activePane.reopenClosedTab(showHidden: showHidden)
    }

    public func setShowHidden(_ value: Bool) {
        showHidden = value
        for pane in panes { for tab in pane.tabs { tab.setShowHidden(value) } }
    }

    // MARK: - パスバー

    /// パスバーの入力で移動する。成功したら true
    @discardableResult
    public func go(toInput input: String, in tab: TabState? = nil) -> Bool {
        let tab = tab ?? activeTab
        switch resolver.resolve(input, relativeTo: tab.url) {
        case .empty:
            return false
        case .directory(let url):
            tab.navigate(to: url)
            return true
        case .file(let directory, let file):
            tab.navigate(to: directory, select: file)
            return true
        case .notFound:
            return false
        }
    }

    public func completions(for input: String, in tab: TabState? = nil) -> [PathCompletion] {
        completer.completions(for: input, relativeTo: (tab ?? activeTab).url, showHidden: showHidden)
    }

    public func pathString(for url: URL, style: PathCopyStyle) -> String {
        switch style {
        case .full: return url.standardizedFileURL.path
        case .tilde: return PathDisplay.tildePath(url, home: home)
        case .name: return url.lastPathComponent
        case .parent: return url.deletingLastPathComponent().standardizedFileURL.path
        }
    }

    /// 選択中の項目（なければ今いるフォルダ）のパスをコピー。複数は改行区切り
    public func copyPath(style: PathCopyStyle = .full) {
        let tab = activeTab
        let urls = tab.selection.isEmpty ? [tab.url] : tab.selectedItems.map(\.url)
        copyPath(of: urls, style: style)
    }

    public func copyPath(of urls: [URL], style: PathCopyStyle) {
        pasteboard.writeString(urls.map { pathString(for: $0, style: style) }.joined(separator: "\n"))
        clearCut()
    }

    // MARK: - お気に入り

    public func addFavorite(_ url: URL) {
        let u = url.asDirectory
        guard !favorites.contains(where: { $0.path == u.path }) else { return }
        favorites.append(u)
    }

    public func removeFavorite(_ url: URL) {
        let key = url.asDirectory.path
        favorites.removeAll { $0.path == key }
        favoriteColors[key] = nil
    }

    public func favoriteColor(for url: URL) -> FavoriteColor {
        favoriteColors[url.asDirectory.path] ?? .default
    }

    public func setFavoriteColor(_ color: FavoriteColor, for url: URL) {
        let key = url.asDirectory.path
        guard favorites.contains(where: { $0.path == key }) else { return }
        favoriteColors[key] = color == .default ? nil : color
    }

    public func moveFavorites(from source: IndexSet, to destination: Int) {
        // SwiftUI の Array.move(fromOffsets:toOffset:) と同じ規則
        let moving = source.map { favorites[$0] }
        let insertAt = destination - source.filter { $0 < destination }.count
        var rest = favorites.enumerated().filter { !source.contains($0.offset) }.map(\.element)
        rest.insert(contentsOf: moving, at: min(max(insertAt, 0), rest.count))
        favorites = rest
    }

    // MARK: - ファイル操作

    public func copySelection() {
        let urls = activeTab.selectedItems.map(\.url)
        guard !urls.isEmpty else { return }
        pasteboard.writeFileURLs(urls)
        clearCut()
    }

    public func cutSelection() {
        let urls = activeTab.selectedItems.map(\.url)
        guard !urls.isEmpty else { return }
        pasteboard.writeFileURLs(urls)
        cutItems = urls
        cutChangeCount = pasteboard.changeCount
    }

    private func clearCut() {
        cutItems = []
        cutChangeCount = nil
    }

    /// 貼り付け。直前に自分で切り取ったものなら移動、それ以外はコピー
    @discardableResult
    public func paste(into directory: URL? = nil) -> Task<Void, Never>? {
        let urls = pasteboard.readFileURLs()
        guard !urls.isEmpty else { return nil }
        let dest = directory ?? activeTab.url
        let isMove = cutChangeCount == pasteboard.changeCount && !cutItems.isEmpty
        if isMove { clearCut() }
        return perform(on: dest) { ops in
            isMove ? try ops.move(urls, to: dest) : try ops.copy(urls, to: dest)
        }
    }

    /// 反対側のペインへコピー（F5）/ 移動（F6）
    @discardableResult
    public func transferSelectionToOtherPane(move: Bool) -> Task<Void, Never>? {
        guard isDualPane else { return nil }
        let urls = activeTab.selectedItems.map(\.url)
        guard !urls.isEmpty else { return nil }
        let dest = otherPane.activeTab.url
        return perform(on: dest) { ops in
            move ? try ops.move(urls, to: dest) : try ops.copy(urls, to: dest)
        }
    }

    /// ドロップ。同じボリュームなら移動、違えばコピー（`forceCopy` で常にコピー）
    @discardableResult
    public func drop(_ urls: [URL], into directory: URL, forceCopy: Bool) -> Task<Void, Never>? {
        let sources = urls.filter { $0.standardizedFileURL.path != directory.standardizedFileURL.path }
        guard !sources.isEmpty else { return nil }
        let ops = operations
        let move = !forceCopy && sources.allSatisfy { ops.isSameVolume($0, directory) }
        return perform(on: directory) { ops in
            move ? try ops.move(sources, to: directory) : try ops.copy(sources, to: directory)
        }
    }

    @discardableResult
    public func trashSelection() -> Task<Void, Never>? {
        let urls = activeTab.selectedItems.map(\.url)
        guard !urls.isEmpty else { return nil }
        return perform(on: nil) { ops in try ops.trash(urls) }
    }

    @discardableResult
    public func duplicateSelection() -> Task<Void, Never>? {
        let urls = activeTab.selectedItems.map(\.url)
        guard !urls.isEmpty else { return nil }
        return perform(on: activeTab.url) { ops in try ops.duplicate(urls) }
    }

    @discardableResult
    public func rename(_ url: URL, to name: String) -> Bool {
        do {
            let renamed = try operations.rename(url, to: name)
            refreshTabs(showing: url.deletingLastPathComponent(), select: [renamed])
            reloadVisible()
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    @discardableResult
    public func createFolder() -> URL? {
        do {
            let url = try operations.createFolder(in: activeTab.url)
            refreshTabs(showing: activeTab.url, select: [url])
            reloadVisible()
            return url
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    public func availableCapacity() -> Int64? {
        operations.availableCapacity(at: activeTab.url)
    }

    /// ファイル操作は時間がかかることがあるので裏で実行し、終わったら関係するタブを読み直す
    private func perform(on destination: URL?, _ body: @escaping @Sendable (FileOperations) throws -> [URL]) -> Task<Void, Never> {
        let ops = operations
        return Task { [weak self] in
            let result: Result<[URL], Error> = await Task.detached(priority: .userInitiated) {
                Result { try body(ops) }
            }.value
            guard let self else { return }
            switch result {
            case .success(let created):
                if let destination {
                    self.refreshTabs(showing: destination, select: created)
                }
                // 移動元・削除元も含め、見えているタブはすべて読み直す
                await self.reloadVisibleTabs()
            case .failure(let error):
                self.errorMessage = error.localizedDescription
                await self.reloadVisibleTabs()
            }
        }
    }

    private func refreshTabs(showing directory: URL, select: [URL]) {
        let tab = activeTab
        if tab.url.path == directory.asDirectory.path, let first = select.first {
            tab.selection = Set(select.map(\.standardizedFileURL))
            tab.revealTarget = first.standardizedFileURL
        }
    }

    /// 同期的な操作（名前変更・新規フォルダ）の後に、見えているタブを読み直す
    @discardableResult
    public func reloadVisible() -> Task<Void, Never> {
        Task { await reloadVisibleTabs() }
    }

    private func reloadVisibleTabs() async {
        var tasks: [Task<Void, Never>] = []
        for (i, pane) in panes.enumerated() where i == 0 || isDualPane {
            tasks.append(pane.activeTab.reload())
        }
        for t in tasks { await t.value }
        completer.invalidate()
    }

    // MARK: - セッション

    public func makeSession() -> Session {
        Session(
            panes: panes.map { pane in
                Session.Pane(
                    tabs: pane.tabs.map { Session.Tab(path: $0.url.path, sortOrder: $0.sortOrder) },
                    activeIndex: pane.activeIndex
                )
            },
            activePaneIndex: activePaneIndex,
            isDualPane: isDualPane,
            showHidden: showHidden,
            favorites: favorites.map(\.path),
            favoriteColors: favoriteColors.isEmpty ? nil : favoriteColors.mapValues(\.rawValue),
            recents: recents.items.map(\.path)
        )
    }

    public static func loadSession(from url: URL) -> Session? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Session.self, from: data)
    }

    public func saveSession(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(makeSession())
        try data.write(to: url, options: .atomic)
    }
}

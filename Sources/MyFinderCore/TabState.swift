import Foundation
import Observation

/// 1 つのタブ = 1 つの場所
@MainActor
@Observable
public final class TabState: Identifiable {
    public let id = UUID()
    public private(set) var url: URL
    /// 表示中の項目（隠し項目の絞り込みと並べ替え済み）
    public private(set) var items: [FileItem] = []
    public var selection: Set<URL> = []
    public private(set) var sortOrder: SortOrder
    public private(set) var showHidden: Bool
    public private(set) var history = NavigationHistory()
    public private(set) var loadError: String?
    public private(set) var isLoading = false
    /// 読み込み完了時にスクロールして見せたい項目
    public var revealTarget: URL?

    // 検索（開いているフォルダの下を名前で探す）
    /// 検索中の条件。nil なら通常の一覧
    public private(set) var searchQuery: SearchQuery?
    public private(set) var searchResults: [FileItem] = []
    /// 探している最中か
    public private(set) var isSearching = false
    /// 上限に達して打ち切ったか
    public private(set) var searchTruncated = false
    /// 調べた項目の数
    public private(set) var searchScanned = 0

    /// AI への問い合わせ（nil なら使っていない）。結果は一覧に出す
    public private(set) var aiAsk: AIAsk?

    @ObservationIgnored private var allItems: [FileItem] = []
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var currentLoad: Task<Void, Never>?
    @ObservationIgnored private var pendingSelection: [URL] = []
    @ObservationIgnored private var watcher: DirectoryWatcher?
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var searchGeneration = 0
    @ObservationIgnored private var aiTask: Task<Void, Never>?
    @ObservationIgnored public private(set) var isActive = false
    /// 移動のたびに呼ばれる（最近の場所の記録用）
    @ObservationIgnored public var onNavigate: ((URL) -> Void)?

    public init(url: URL, sortOrder: SortOrder = SortOrder(), showHidden: Bool = false) {
        self.url = url.asDirectory
        self.sortOrder = sortOrder
        self.showHidden = showHidden
    }

    public var title: String {
        let path = url.path
        if path == "/" { return "/" }
        return FileManager.default.displayName(atPath: path)
    }

    public var isSearchActive: Bool { searchQuery != nil }

    /// 検索か AI の結果を一覧に出しているか（置き場所の列などを出す）
    public var isShowingResults: Bool { isSearchActive || aiAsk != nil }

    /// 一覧に出す項目（AI に聞いている間はその結果、検索中は検索結果）
    public var displayedItems: [FileItem] {
        if let aiAsk { return aiAsk.items }
        return isSearchActive ? searchResults : items
    }

    /// 選択中の項目。末尾 `/` などの表記揺れがあってもパスで突き合わせる
    public var selectedItems: [FileItem] {
        let paths = Set(selection.map(\.path))
        return displayedItems.filter { paths.contains($0.url.path) }
    }

    /// フォルダを監視中か
    public var isWatching: Bool { watcher?.url != nil }

    public var canGoUp: Bool { url.path != "/" }

    // MARK: - 移動

    @discardableResult
    public func navigate(to newURL: URL, select file: URL? = nil) -> Task<Void, Never> {
        navigate(to: newURL, selecting: file.map { [$0] } ?? [])
    }

    /// 移動して、読み込み後に files を選択する（同じ場所なら読み直して選び直す）
    @discardableResult
    public func navigate(to newURL: URL, selecting files: [URL]) -> Task<Void, Never> {
        let target = newURL.asDirectory
        clearSearch()
        clearAI()
        if target.path != url.path {
            history.push(url)
            url = target
            updateSelection([])
            items = []
            allItems = []
        }
        pendingSelection = files.map(\.standardizedFileURL)
        onNavigate?(target)
        if isActive { watcher?.watch(target) }
        return reload()
    }

    @discardableResult
    public func goBack() -> Task<Void, Never>? {
        guard let target = history.back(from: url) else { return nil }
        return jump(to: target)
    }

    @discardableResult
    public func goForward() -> Task<Void, Never>? {
        guard let target = history.forward(from: url) else { return nil }
        return jump(to: target)
    }

    /// 親へ。元いたフォルダを選択状態にする
    @discardableResult
    public func goUp() -> Task<Void, Never>? {
        guard canGoUp else { return nil }
        let child = url
        return navigate(to: url.deletingLastPathComponent(), select: child)
    }

    private func jump(to target: URL) -> Task<Void, Never> {
        clearSearch()
        clearAI()
        let previous = url
        url = target
        updateSelection([])
        items = []
        allItems = []
        pendingSelection = previous.deletingLastPathComponent().path == target.path ? [previous] : []
        onNavigate?(target)
        if isActive { watcher?.watch(target) }
        return reload()
    }

    // MARK: - 読み込み

    @discardableResult
    public func reload() -> Task<Void, Never> {
        generation += 1
        let gen = generation
        let dir = url
        let order = sortOrder
        isLoading = true
        let task = Task { [weak self] in
            let result: Result<[FileItem], Error> = await Task.detached(priority: .userInitiated) {
                do {
                    let loaded = try DirectoryLoader.load(dir)
                    return .success(FileSorter.sorted(loaded, by: order))
                } catch {
                    return .failure(error)
                }
            }.value
            guard let self else { return }
            guard gen == self.generation else {
                // 後から始まった読み込みがある。待つ側が古い結果で戻らないよう、それを待つ
                await self.currentLoad?.value
                return
            }
            self.apply(result)
        }
        currentLoad = task
        return task
    }

    private func apply(_ result: Result<[FileItem], Error>) {
        isLoading = false
        let previousCount = allItems.count
        defer {
            // 大きなフォルダを読み直すと、捨てた小さなオブジェクトで malloc の空き領域が断片化して
            // OS に返らないまま残る（2 万件を繰り返し開くと 100 MB 超）。数千件以上を入れ替えたら返却を促す
            if max(previousCount, allItems.count) >= Self.largeDirectoryThreshold {
                MemoryRelief.schedule()
            }
        }
        switch result {
        case .success(let loaded):
            loadError = nil
            allItems = loaded
            rebuildVisible()
            pruneSearchResults()
        case .failure(let error):
            allItems = []
            items = []
            loadError = Self.describe(error)
        }
        if !pendingSelection.isEmpty {
            let targets = Set(pendingSelection.map(\.path))
            pendingSelection = []
            let found = items.filter { targets.contains($0.url.path) }
            if !found.isEmpty {
                selection = Set(found.map(\.url))
                revealTarget = found.first?.url
            }
        } else {
            // 消えた項目は選択から外し、残りは項目の URL 表記にそろえる
            updateSelection(Set(selectedItems.map(\.url)))
        }
    }

    /// 同じ値の再代入でも監視側（表）が再描画されるので、変わったときだけ書く
    private func updateSelection(_ new: Set<URL>) {
        if selection != new { selection = new }
    }

    private func rebuildVisible() {
        items = showHidden ? allItems : allItems.filter { !$0.isHidden }
    }

    static let largeDirectoryThreshold = 5_000

    static func describe(_ error: Error) -> String {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain {
            switch ns.code {
            case NSFileReadNoPermissionError: return "このフォルダを開く権限がありません"
            case NSFileReadNoSuchFileError, NSFileNoSuchFileError: return "フォルダが見つかりません"
            default: break
            }
        }
        return ns.localizedDescription
    }

    // MARK: - 表示設定

    public func setSort(_ order: SortOrder) {
        guard order != sortOrder else { return }
        sortOrder = order
        allItems = FileSorter.sorted(allItems, by: order)
        rebuildVisible()
        if isSearchActive { searchResults = FileSorter.sorted(searchResults, by: order) }
        if let aiAsk { aiAsk.items = FileSorter.sorted(aiAsk.items, by: order) }
    }

    public func setShowHidden(_ value: Bool) {
        guard value != showHidden else { return }
        showHidden = value
        rebuildVisible()
        if let query = searchQuery {
            search(query.text, kind: query.kind)
        } else {
            updateSelection(Set(selectedItems.map(\.url)))
        }
    }

    // MARK: - 検索

    /// 開いているフォルダの下を名前で探す。結果は見つかった分から順に `searchResults` に入る。
    /// 空の検索語なら検索をやめる（nil を返す）
    @discardableResult
    public func search(_ text: String, kind: SearchKind = .all) -> Task<Void, Never>? {
        let query = SearchQuery(text, kind: kind)
        guard !query.isEmpty else {
            clearSearch()
            return nil
        }
        clearAI()
        searchTask?.cancel()
        searchGeneration += 1
        let gen = searchGeneration
        searchQuery = query
        searchResults = []
        isSearching = true
        searchTruncated = false
        searchScanned = 0
        updateSelection([])

        let root = url
        let hidden = showHidden
        let progress = AsyncStream<SearchProgress> { continuation in
            let worker = Task.detached(priority: .userInitiated) {
                let result = FileSearcher.run(in: root, query: query, showHidden: hidden) { batch, scanned in
                    continuation.yield(.found(batch, scanned: scanned))
                }
                continuation.yield(.finished(truncated: result.truncated, scanned: result.scanned))
                continuation.finish()
            }
            continuation.onTermination = { _ in worker.cancel() }
        }
        let task = Task { [weak self] in
            for await event in progress {
                // 後から始めた検索やキャンセルがあれば、古い結果は捨てる
                guard let self, gen == self.searchGeneration else { return }
                switch event {
                case .found(let batch, let scanned):
                    self.searchResults = FileSorter.sorted(self.searchResults + batch, by: self.sortOrder)
                    self.searchScanned = scanned
                case .finished(let truncated, let scanned):
                    self.isSearching = false
                    self.searchTruncated = truncated
                    self.searchScanned = scanned
                }
            }
        }
        searchTask = task
        return task
    }

    /// 検索をやめて通常の一覧に戻す
    public func clearSearch() {
        guard isSearchActive || searchTask != nil else { return }
        searchTask?.cancel()
        searchTask = nil
        searchGeneration += 1
        searchQuery = nil
        searchResults = []
        isSearching = false
        searchTruncated = false
        searchScanned = 0
        updateSelection(Set(selectedItems.map(\.url)))
    }

    // MARK: - AI に聞く

    /// 開いているフォルダの下を AI に探してもらう。名前の検索はやめる。空の質問なら何もしない
    @discardableResult
    public func askAI(_ question: String, using finder: any AIFinding) -> Task<Void, Never>? {
        let text = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        clearSearch()
        clearAI()
        let folder = url
        let ask = AIAsk(question: text, folder: folder)
        aiAsk = ask
        updateSelection([])
        let stream = finder.ask(text, in: folder)
        let task = Task { [weak self] in
            for await event in stream {
                // やめた・次の質問をした後に届いたものは捨てる
                guard let self, self.aiAsk === ask else { return }
                switch event {
                case .step(let step):
                    ask.steps.append(step)
                case .finished(let answer, let paths):
                    ask.answer = answer
                    let found = await Self.loadAIItems(paths, in: folder)
                    guard self.aiAsk === ask else { return }
                    ask.items = found.items
                    ask.missing = found.missing
                    ask.isRunning = false
                case .failed(let message):
                    ask.errorMessage = message
                    ask.isRunning = false
                }
            }
            if self?.aiAsk === ask, ask.isRunning {
                ask.isRunning = false
                if ask.answer == nil, ask.errorMessage == nil, !Task.isCancelled {
                    ask.errorMessage = "AI から結果が返りませんでした"
                }
            }
        }
        aiTask = task
        return task
    }

    /// AI の結果をやめて通常の一覧に戻す（処理中なら止める）
    public func clearAI() {
        guard aiAsk != nil || aiTask != nil else { return }
        aiTask?.cancel()
        aiTask = nil
        aiAsk = nil
        updateSelection(Set(selectedItems.map(\.url)))
    }

    /// AI が挙げたパスを項目にする。重複と存在しないものは除き、挙げた順を保つ
    nonisolated static func loadAIItems(_ paths: [String], in folder: URL) async -> (items: [FileItem], missing: [String]) {
        await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            var seen = Set<String>()
            var items: [FileItem] = []
            var missing: [String] = []
            for raw in paths {
                let url = resolveAIPath(raw, in: folder)
                guard seen.insert(url.path).inserted else { continue }
                guard fm.fileExists(atPath: url.path) else {
                    missing.append(raw)
                    continue
                }
                items.append(DirectoryLoader.item(at: url, in: url.deletingLastPathComponent(), fileManager: fm))
            }
            return (items, missing)
        }.value
    }

    /// 名前の変更や削除で消えた結果を外す（読み直しのたびに呼ぶ。結果は上限があるので軽い）
    private func pruneSearchResults() {
        if let aiAsk, !aiAsk.items.isEmpty {
            let alive = aiAsk.items.filter { FileManager.default.fileExists(atPath: $0.url.path) }
            if alive.count != aiAsk.items.count {
                aiAsk.items = alive
                updateSelection(Set(selectedItems.map(\.url)))
            }
        }
        guard isSearchActive, !searchResults.isEmpty else { return }
        let alive = searchResults.filter { FileManager.default.fileExists(atPath: $0.url.path) }
        if alive.count != searchResults.count {
            searchResults = alive
            updateSelection(Set(selectedItems.map(\.url)))
        }
    }

    /// アクティブなタブだけフォルダを監視する（ファイル記述子を節約）
    public func setActive(_ active: Bool) {
        guard active != isActive else { return }
        isActive = active
        if active {
            if watcher == nil {
                watcher = DirectoryWatcher { [weak self] in
                    MainActor.assumeIsolated { _ = self?.reload() }
                }
            }
            watcher?.watch(url)
            reload()
        } else {
            watcher?.stop()
        }
    }

    /// タブを閉じるときに呼ぶ
    public func close() {
        searchTask?.cancel()
        aiTask?.cancel()
        watcher?.stop()
        watcher = nil
        isActive = false
        generation += 1
    }

    /// 選択を名前の先頭一致で移す（タイプセレクト用の補助）
    public func firstItem(matchingPrefix prefix: String) -> FileItem? {
        let p = prefix.lowercased()
        return displayedItems.first { $0.name.lowercased().hasPrefix(p) }
    }
}

private enum SearchProgress: Sendable {
    case found([FileItem], scanned: Int)
    case finished(truncated: Bool, scanned: Int)
}

/// 使い終わった malloc の空き領域を OS に返す。連続して呼ばれても 1 回にまとめる
@MainActor
enum MemoryRelief {
    private static var pending: Task<Void, Never>?

    static func schedule() {
        pending?.cancel()
        pending = Task {
            // 表の更新で古い配列が解放され終わるのを待つ
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            await Task.detached(priority: .background) {
                _ = malloc_zone_pressure_relief(nil, 0)
            }.value
        }
    }
}

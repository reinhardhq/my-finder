import AppKit
import MyFinderCore
import SwiftUI
import UniformTypeIdentifiers

struct FileListView: View {
    let tab: TabState
    let paneIndex: Int
    let isActivePane: Bool
    @Environment(AppState.self) private var state
    @Environment(UIModel.self) private var ui
    @FocusState private var focused: Bool
    @State private var sortOrder: [KeyPathComparator<FileItem>] = []
    @State private var typeBuffer = ""
    @State private var typeResetTask: Task<Void, Never>?
    @State private var dropTargeted = false

    init(tab: TabState, paneIndex: Int, isActivePane: Bool) {
        self.tab = tab
        self.paneIndex = paneIndex
        self.isActivePane = isActivePane
        // 並べ替え条件は初期値で渡す（表示後に書き換えると表の更新が 1 回余分に走る）
        _sortOrder = State(initialValue: [Self.comparator(for: tab.sortOrder)])
    }

    var body: some View {
        let selection = Binding<Set<URL>>(
            get: { tab.selection },
            set: { newValue in
                // 表は再読み込みのたびに同じ選択を書き戻してくる。変化がなければ何もしない
                guard tab.selection != newValue else { return }
                tab.selection = newValue
                // 表の更新処理の最中にペイン切替で再描画させない
                if state.activePaneIndex != paneIndex {
                    DispatchQueue.main.async { state.activatePane(paneIndex) }
                }
            }
        )
        ScrollViewReader { proxy in
            Table(of: FileItem.self, selection: selection, sortOrder: $sortOrder) {
                TableColumn("名前", value: \.name) { item in
                    NameCell(
                        item: item,
                        isCut: state.cutItems.contains(item.url),
                        location: tab.isShowingResults ? SearchLocation.relativeFolder(of: item.url, under: tab.url) : nil
                    )
                }
                .width(min: 140, ideal: 220)
                TableColumn("サイズ", value: \.sortSize) { item in
                    Text(item.isDirectory ? "—" : Formatters.size(item.size))
                        .font(Theme.list)
                        .monospacedDigit()
                        .foregroundStyle(Theme.secondary)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .width(min: 56, ideal: 72)
                TableColumn("更新日", value: \.sortDate) { item in
                    Text(Formatters.date(item.modified))
                        .font(Theme.list)
                        .monospacedDigit()
                        .foregroundStyle(Theme.secondary)
                }
                .width(min: 118, ideal: 124)
                TableColumn("種類", value: \.kindDescription) { item in
                    Text(item.kindDescription)
                        .font(Theme.list)
                        .foregroundStyle(Theme.secondary)
                        .lineLimit(1)
                }
                .width(min: 60, ideal: 100)
            } rows: {
                ForEach(tab.displayedItems) { item in
                    TableRow(item)
                        .itemProvider { NSItemProvider(object: item.url as NSURL) }
                        .dropDestination(for: URL.self) { urls in
                            let target = item.isDirectory ? item.url : tab.url
                            state.drop(urls, into: target, forceCopy: NSEvent.modifierFlags.contains(.option))
                        }
                }
            }
            .tableStyle(.inset(alternatesRowBackgrounds: false))
            .scrollContentBackground(.hidden)
            .background(TableScrollTuner())
            // 横にはみ出していない時は、横方向に弾ませない（縦スクロール中に横へずれない）
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .background(Theme.background)
            .environment(\.defaultMinListRowHeight, 26)
            .focused($focused)
            .contextMenu(forSelectionType: URL.self) { urls in
                contextMenu(for: urls)
            } primaryAction: { urls in
                open(urls)
            }
            .onKeyPress(.space) {
                QuickLookController.shared.toggle(tab.selectedItems.map(\.url))
                return .handled
            }
            .onKeyPress(.tab) {
                guard state.isDualPane else { return .ignored }
                state.switchPane()
                ui.requestTableFocus(pane: state.activePaneIndex)
                return .handled
            }
            .onKeyPress(.return) {
                open(tab.selection)
                return .handled
            }
            .onKeyPress(phases: .down) { press in
                typeSelect(press)
            }
            .onChange(of: tab.revealTarget) { _, target in
                guard let target else { return }
                proxy.scrollTo(target, anchor: .center)
                tab.revealTarget = nil
            }
        }
        .overlay {
            if let error = tab.loadError {
                ContentUnavailableView(error, systemImage: "lock.fill")
                    .foregroundStyle(Theme.secondary)
            } else if let ask = tab.aiAsk {
                if ask.items.isEmpty, ask.errorMessage == nil {
                    Text(ask.isRunning ? "AI が探しています…" : "見つかりませんでした")
                        .font(Theme.ui)
                        .foregroundStyle(Theme.secondary)
                }
            } else if tab.isSearchActive {
                if tab.searchResults.isEmpty {
                    Text(tab.isSearching ? "検索中…" : "見つかりません")
                        .font(Theme.ui)
                        .foregroundStyle(Theme.secondary)
                }
            } else if tab.items.isEmpty && !tab.isLoading {
                Text("空のフォルダ")
                    .font(Theme.ui)
                    .foregroundStyle(Theme.secondary)
            }
        }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(Theme.accent, lineWidth: 2)
                    .padding(2)
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            loadURLs(from: providers) { urls in
                state.drop(urls, into: tab.url, forceCopy: NSEvent.modifierFlags.contains(.option))
            }
            return true
        }
        .onAppear {
            // 表が画面に載ってからフォーカスを移す
            if isActivePane { DispatchQueue.main.async { focused = true } }
        }
        .onChange(of: sortOrder) { _, newValue in
            guard let first = newValue.first else { return }
            tab.setSort(MyFinderCore.SortOrder(key: key(for: first), ascending: first.order == .forward))
        }
        .onChange(of: focused) { _, isFocused in
            if isFocused, state.activePaneIndex != paneIndex {
                DispatchQueue.main.async { state.activatePane(paneIndex) }
            }
        }
        .onChange(of: ui.focusTableRequest?.nonce) { _, _ in
            if ui.focusTableRequest?.pane == paneIndex { focused = true }
        }
    }

    // MARK: - 開く

    private func open(_ urls: Set<URL>) {
        let items = tab.displayedItems.filter { urls.contains($0.url) }
        if items.count == 1, items[0].isDirectory {
            tab.navigate(to: items[0].url)
            return
        }
        for item in items {
            if item.isDirectory {
                state.activePane.newTab(at: item.url, showHidden: state.showHidden)
            } else {
                Workspace.open(item.url)
            }
        }
    }

    @ViewBuilder
    private func contextMenu(for urls: Set<URL>) -> some View {
        let items = tab.displayedItems.filter { urls.contains($0.url) }
        if items.isEmpty {
            Button("新規フォルダ") {
                if let url = state.createFolder() { ui.beginRename(url) }
            }
            Button("ペースト") { state.paste() }
            Divider()
            Button("ターミナルで開く") { Workspace.openInTerminal(tab.url) }
            Button("このフォルダのパスをコピー") { state.copyPath(of: [tab.url], style: .full) }
        } else {
            Button("開く") { open(urls) }
            if tab.isShowingResults, items.count == 1 {
                // 検索結果から、その項目のあるフォルダへ移って選択する
                Button("この項目のあるフォルダを開く") {
                    tab.navigate(to: items[0].url.deletingLastPathComponent(), select: items[0].url)
                }
            }
            if items.count == 1, items[0].isDirectory {
                Button("新規タブで開く") { state.activePane.newTab(at: items[0].url, showHidden: state.showHidden) }
                if state.isDualPane {
                    Button("反対側のペインで開く") { state.otherPane.activeTab.navigate(to: items[0].url) }
                }
                Button("ターミナルで開く") { Workspace.openInTerminal(items[0].url) }
                Button("お気に入りに追加") { state.addFavorite(items[0].url) }
            }
            Button("Quick Look") { QuickLookController.shared.toggle(items.map(\.url)) }
            Divider()
            Button("カット") { tab.selection = urls; state.cutSelection() }
            Button("コピー") { tab.selection = urls; state.copySelection() }
            Button("複製") { tab.selection = urls; state.duplicateSelection() }
            if items.count == 1 {
                Button("名前を変更") { ui.beginRename(items[0].url) }
            }
            if state.isDualPane {
                Button("反対側のペインへコピー") { tab.selection = urls; state.transferSelectionToOtherPane(move: false) }
                Button("反対側のペインへ移動") { tab.selection = urls; state.transferSelectionToOtherPane(move: true) }
            }
            Divider()
            Menu("パスをコピー") {
                Button("フルパス") { state.copyPath(of: items.map(\.url), style: .full) }
                Button("~ 表記") { state.copyPath(of: items.map(\.url), style: .tilde) }
                Button("名前のみ") { state.copyPath(of: items.map(\.url), style: .name) }
                Button("親フォルダ") { state.copyPath(of: items.map(\.url), style: .parent) }
            }
            Button("Finder で表示") { Workspace.revealInFinder(items.map(\.url)) }
            Divider()
            Button("ゴミ箱に入れる") { tab.selection = urls; state.trashSelection() }
        }
    }

    // MARK: - 文字を打って選ぶ

    private func typeSelect(_ press: KeyPress) -> KeyPress.Result {
        guard press.modifiers.isDisjoint(with: [.command, .control, .option]) else { return .ignored }
        let chars = press.characters
        guard chars.count == 1, let scalar = chars.unicodeScalars.first,
              !CharacterSet.controlCharacters.contains(scalar),
              !CharacterSet.whitespaces.contains(scalar),
              scalar.value < 0xF700 // 矢印キーなどの機能キーは除く
        else { return .ignored }
        typeBuffer += chars
        if let match = tab.firstItem(matchingPrefix: typeBuffer) {
            tab.selection = [match.url]
            tab.revealTarget = match.url
        }
        typeResetTask?.cancel()
        typeResetTask = Task {
            try? await Task.sleep(for: .milliseconds(900))
            if !Task.isCancelled { typeBuffer = "" }
        }
        return .handled
    }

    // MARK: - 並べ替え

    private static func comparator(for order: MyFinderCore.SortOrder) -> KeyPathComparator<FileItem> {
        let o: Foundation.SortOrder = order.ascending ? .forward : .reverse
        switch order.key {
        case .name: return KeyPathComparator(\FileItem.name, order: o)
        case .size: return KeyPathComparator(\FileItem.sortSize, order: o)
        case .modified: return KeyPathComparator(\FileItem.sortDate, order: o)
        case .kind: return KeyPathComparator(\FileItem.kindDescription, order: o)
        }
    }

    private func key(for c: KeyPathComparator<FileItem>) -> SortKey {
        switch c.keyPath {
        case \FileItem.sortSize: return .size
        case \FileItem.sortDate: return .modified
        case \FileItem.kindDescription: return .kind
        default: return .name
        }
    }

    private func loadURLs(from providers: [NSItemProvider], completion: @escaping ([URL]) -> Void) {
        var urls: [URL] = []
        let group = DispatchGroup()
        let lock = NSLock()
        for p in providers where p.canLoadObject(ofClass: URL.self) {
            group.enter()
            _ = p.loadObject(ofClass: URL.self) { url, _ in
                if let url {
                    lock.lock(); urls.append(url); lock.unlock()
                }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            if !urls.isEmpty { completion(urls) }
        }
    }
}

struct NameCell: View {
    let item: FileItem
    let isCut: Bool
    /// 検索結果のとき、検索したフォルダから見た置き場所（直下なら空）
    var location: String? = nil

    var body: some View {
        HStack(spacing: 8) {
            Image(nsImage: IconCache.icon(for: item))
                .resizable()
                .interpolation(.high)
                .frame(width: 18, height: 18)
            Text(item.name)
                .font(Theme.list)
                .foregroundStyle(item.isHidden ? Theme.secondary : Theme.text)
                .lineLimit(1)
                .truncationMode(.middle)
                .layoutPriority(1)
            if let location, !location.isEmpty {
                Text(location)
                    .font(Theme.monoSmall)
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .help(item.url.path)
            }
            if item.isSymbolicLink {
                Image(systemName: "arrow.turn.up.right")
                    .font(.system(size: 9))
                    .foregroundStyle(Theme.secondary)
            }
        }
        .opacity(isCut ? 0.45 : 1)
        // 行の高さはこのセルで決まる（デザイン案の行間に合わせる）
        .padding(.vertical, 4)
    }
}

/// SwiftUI の Table は作られた直後、各列を理想の幅で並べるだけで、ペインより広くても縮めない
/// （列の自動調整はウィンドウの大きさが変わった時にしか働かない）。そのまま横にはみ出し、
/// 縦スクロールに指の横の動きが混ざると一覧が右へずれていく。
/// 下の NSTableView を探して、作られた時点で列を幅に収める
private struct TableScrollTuner: NSViewRepresentable {
    func makeNSView(context: Context) -> ProbeView { ProbeView() }
    func updateNSView(_ view: ProbeView, context: Context) {}

    final class ProbeView: NSView {
        private weak var tuned: NSTableView?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return }
            // Table の NSTableView が組み上がってから探す
            DispatchQueue.main.async { [weak self] in self?.tune() }
        }

        private func tune() {
            guard let window, let table = findTable(in: window), table !== tuned else { return }
            tuned = table
            table.sizeToFit()
        }

        /// 自分（Table の背面）と重なる位置にある NSTableView
        private func findTable(in window: NSWindow) -> NSTableView? {
            let center = convert(NSPoint(x: bounds.midX, y: bounds.midY), to: nil)
            var ancestor = superview
            while let view = ancestor {
                if let table = descendantTable(of: view, containing: center) { return table }
                ancestor = view.superview
            }
            return nil
        }

        private func descendantTable(of view: NSView, containing point: NSPoint) -> NSTableView? {
            for sub in view.subviews {
                if let scroll = sub as? NSScrollView, let table = scroll.documentView as? NSTableView,
                   scroll.convert(scroll.bounds, to: nil).contains(point) {
                    return table
                }
                if let found = descendantTable(of: sub, containing: point) { return found }
            }
            return nil
        }
    }
}

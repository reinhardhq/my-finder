import Foundation
import Testing
@testable import MyFinderCore

@MainActor
@Suite("タブの状態")
struct TabStateTests {
    let tmp = TempDir()

    init() {
        tmp.dir("Projects/my-finder/src")
        tmp.file("Projects/my-finder/README.md")
        tmp.file("Projects/my-finder/.env")
        tmp.file("Projects/notes.txt")
    }

    @Test func 移動と戻る進む上へ() async {
        let tab = TabState(url: tmp.url)
        await tab.reload().value
        #expect(tab.names == ["Projects"])

        await tab.navigate(to: tmp.url.appendingPathComponent("Projects")).value
        await tab.navigate(to: tmp.url.appendingPathComponent("Projects/my-finder")).value
        #expect(tab.names == ["src", "README.md"])
        #expect(tab.title == "my-finder")

        await tab.goBack()?.value
        #expect(tab.url.lastPathComponent == "Projects")
        // 1 つ下から戻ってきたら、そのフォルダを選んでおく
        #expect(tab.selection.map(\.path) == [tmp.url.appendingPathComponent("Projects/my-finder").path])

        await tab.goForward()?.value
        #expect(tab.url.lastPathComponent == "my-finder")

        await tab.goUp()?.value
        #expect(tab.url.lastPathComponent == "Projects")
        #expect(tab.selectedItems.map(\.name) == ["my-finder"])
        #expect(tab.revealTarget != nil)
    }

    @Test func ファイルを選んだ状態で開く() async {
        let tab = TabState(url: tmp.url)
        let file = tmp.url.appendingPathComponent("Projects/notes.txt")
        await tab.navigate(to: file.deletingLastPathComponent(), select: file).value
        #expect(tab.selectedItems.map(\.name) == ["notes.txt"])
    }

    @Test func 隠しファイルの表示切替() async {
        let tab = TabState(url: tmp.url.appendingPathComponent("Projects/my-finder"))
        await tab.reload().value
        #expect(!tab.names.contains(".env"))
        tab.setShowHidden(true)
        #expect(tab.names.contains(".env"))
        tab.selection = [tmp.url.appendingPathComponent("Projects/my-finder/.env").standardizedFileURL]
        tab.setShowHidden(false)
        #expect(tab.selection.isEmpty) // 見えなくなった項目は選択から外れる
    }

    @Test func 並べ替え() async {
        tmp.file("sort/b.txt", bytes: 10)
        tmp.file("sort/a.txt", bytes: 100)
        let tab = TabState(url: tmp.url.appendingPathComponent("sort"))
        await tab.reload().value
        #expect(tab.names == ["a.txt", "b.txt"])
        tab.setSort(SortOrder(key: .size, ascending: true))
        #expect(tab.names == ["b.txt", "a.txt"])
    }

    @Test func 開けないフォルダはエラー表示() async {
        let tab = TabState(url: tmp.url)
        await tab.navigate(to: tmp.url.appendingPathComponent("missing")).value
        #expect(tab.loadError == "フォルダが見つかりません")
        #expect(tab.items.isEmpty)

        let locked = tmp.dir("locked")
        try? FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        await tab.navigate(to: locked).value
        #expect(tab.loadError == "このフォルダを開く権限がありません")
    }

    @Test func アクティブなタブはフォルダの変更を自動で反映() async {
        let dir = tmp.dir("watch")
        let tab = TabState(url: dir)
        tab.setActive(true)
        #expect(await waitUntil { !tab.isLoading })
        tmp.file("watch/new.txt")
        #expect(await waitUntil { tab.names == ["new.txt"] })
        try? FileManager.default.removeItem(at: dir.appendingPathComponent("new.txt"))
        #expect(await waitUntil { tab.names.isEmpty })
        tab.close()
    }

    @Test func 古い読み込み結果で上書きしない() async {
        tmp.file("one/1.txt")
        tmp.file("two/2.txt")
        let tab = TabState(url: tmp.url)
        let first = tab.navigate(to: tmp.url.appendingPathComponent("one"))
        let second = tab.navigate(to: tmp.url.appendingPathComponent("two"))
        await first.value
        await second.value
        #expect(tab.names == ["2.txt"])
    }

    @Test func 先頭一致で探す() async {
        let tab = TabState(url: tmp.url.appendingPathComponent("Projects/my-finder"))
        await tab.reload().value
        #expect(tab.firstItem(matchingPrefix: "re")?.name == "README.md")
        #expect(tab.firstItem(matchingPrefix: "zz") == nil)
    }
}

@MainActor
@Suite("ペインとタブ")
struct PaneStateTests {
    let tmp = TempDir()

    @Test func タブの追加と切り替えと閉じる() async {
        let a = tmp.dir("a"), b = tmp.dir("b")
        let pane = PaneState(tabs: [TabState(url: a)])
        pane.setVisible(true)
        let t2 = pane.newTab(at: b, showHidden: false)
        #expect(pane.tabs.count == 2)
        #expect(pane.activeTabID == t2.id)
        pane.selectNext()
        #expect(pane.activeIndex == 0)
        pane.selectPrevious()
        #expect(pane.activeIndex == 1)
        pane.close(t2.id)
        #expect(pane.tabs.count == 1)
        #expect(pane.closedTabs == [b.standardizedFileURL])
        pane.close(pane.tabs[0].id)
        #expect(pane.tabs.count == 1) // 最後の 1 枚は閉じない
        let reopened = pane.reopenClosedTab(showHidden: false)
        #expect(reopened?.url == b.standardizedFileURL)
        #expect(pane.closedTabs.isEmpty)
    }

    @Test func 閉じたタブの記録は上限付き() {
        let pane = PaneState(tabs: [TabState(url: tmp.url)])
        for _ in 0..<50 {
            let t = pane.newTab(at: tmp.url, showHidden: false)
            pane.close(t.id)
        }
        #expect(pane.closedTabs.count == pane.closedTabsLimit)
    }

    @Test func 監視は見えている選択中タブだけ() {
        // 他のテストと並列に動くので、全体の数ではなくタブごとの状態で確かめる
        let pane = PaneState(tabs: [TabState(url: tmp.url)])
        pane.setVisible(true)
        for _ in 0..<5 { pane.newTab(at: tmp.url, showHidden: false) }
        #expect(pane.tabs.filter(\.isWatching).map(\.id) == [pane.activeTabID])
        pane.selectNext()
        #expect(pane.tabs.filter(\.isWatching).map(\.id) == [pane.activeTabID])
        pane.setVisible(false)
        #expect(pane.tabs.allSatisfy { !$0.isWatching })
        pane.setVisible(true)
        let closing = pane.activeTab
        pane.close(closing.id)
        #expect(!closing.isWatching)
        #expect(pane.activeTab.isWatching)
        pane.tabs.forEach { $0.close() }
        #expect(pane.tabs.allSatisfy { !$0.isWatching })
    }

    @Test func タブの並べ替え() {
        let pane = PaneState(tabs: [TabState(url: tmp.dir("a")), TabState(url: tmp.dir("b")), TabState(url: tmp.dir("c"))])
        pane.moveTab(from: 0, to: 2)
        #expect(pane.tabs.map { $0.url.lastPathComponent } == ["b", "c", "a"])
    }
}

@MainActor
@Suite("アプリ全体の操作")
struct AppStateTests {
    let tmp = TempDir()
    let fm = NoTrashFileManager()
    let pb = MemoryPasteboard()

    init() {
        tmp.dir("Downloads")
        tmp.dir("Desktop")
        tmp.dir("Projects/my-finder/src")
        tmp.file("Projects/my-finder/README.md", bytes: 20)
        tmp.file("Downloads/report.pdf", bytes: 30)
    }

    func makeState() async -> AppState {
        let s = AppState(pasteboard: pb, home: tmp.url, fileManager: fm)
        for p in s.panes { await p.activeTab.reload().value }
        return s
    }

    @Test func 初期状態は2ペイン() async {
        let s = await makeState()
        #expect(s.isDualPane)
        #expect(s.panes[0].activeTab.url == tmp.url)
        #expect(s.panes[1].activeTab.url.lastPathComponent == "Downloads")
        #expect(s.favorites.map(\.lastPathComponent).contains("Desktop"))
    }

    @Test func 他のアプリから渡されたフォルダは新しいタブで開き_同じ場所なら使い回す() async {
        let s = await makeState()
        let pane = s.activePane
        let before = pane.tabs.count
        for t in s.openExternal([tmp.url.appendingPathComponent("Projects/my-finder")]) { await t.value }
        #expect(pane.tabs.count == before + 1)
        #expect(s.activeTab.url.path == tmp.url.appendingPathComponent("Projects/my-finder").path)
        #expect(s.activeTab.selection.isEmpty)
        // 別のタブに移ってから同じ場所を渡しても、タブは増やさずそのタブに戻る
        pane.selectPrevious()
        for t in s.openExternal([tmp.url.appendingPathComponent("Projects/my-finder/")]) { await t.value }
        #expect(pane.tabs.count == before + 1)
        #expect(s.activeTab.url.lastPathComponent == "my-finder")
    }

    @Test func 他のアプリから渡されたファイルは親を開いて選ぶ() async {
        let s = await makeState()
        tmp.file("Projects/my-finder/Package.swift")
        tmp.file("Projects/Tool.app/Contents/Info.plist")
        let dir = tmp.url.appendingPathComponent("Projects/my-finder")
        let files = [dir.appendingPathComponent("README.md"), dir.appendingPathComponent("Package.swift")]
        let before = s.activePane.tabs.count
        // 同じフォルダのファイルはまとめて 1 つのタブで選ぶ。存在しないものは無視する
        let tasks = s.openExternal(files + [dir.appendingPathComponent("missing.txt")])
        #expect(tasks.count == 1)
        for t in tasks { await t.value }
        #expect(s.activePane.tabs.count == before + 1)
        #expect(s.activeTab.url.path == dir.path)
        #expect(Set(s.activeTab.selectedItems.map(\.name)) == ["README.md", "Package.swift"])
        // アプリなどのパッケージは中に入らず、親で選ぶ
        for t in s.openExternal([tmp.url.appendingPathComponent("Projects/Tool.app")]) { await t.value }
        #expect(s.activeTab.url.lastPathComponent == "Projects")
        #expect(s.activeTab.selectedItems.map(\.name) == ["Tool.app"])
    }

    @Test func パスバーで移動() async {
        let s = await makeState()
        #expect(s.go(toInput: "~/Projects/my-finder"))
        await s.activeTab.reload().value
        #expect(s.activeTab.url.lastPathComponent == "my-finder")
        #expect(s.recents.items.first?.lastPathComponent == "my-finder")

        #expect(s.go(toInput: "\"\(tmp.url.path)/Downloads/report.pdf\""))
        await s.activeTab.reload().value
        #expect(s.activeTab.url.lastPathComponent == "Downloads")

        #expect(!s.go(toInput: "~/nope"))
        #expect(!s.go(toInput: ""))
        #expect(s.completions(for: "~/Proj").map(\.text) == ["~/Projects/"])
    }

    @Test func ペイン切替と1ペイン表示() async {
        let s = await makeState()
        s.switchPane()
        #expect(s.activePaneIndex == 1)
        s.toggleDualPane()
        #expect(!s.isDualPane)
        #expect(s.activePaneIndex == 0)
        s.switchPane()
        #expect(s.activePaneIndex == 0)
        s.activatePane(1)
        #expect(s.activePaneIndex == 0)
        s.toggleDualPane()
        s.activatePane(1)
        #expect(s.activePaneIndex == 1)
    }

    @Test func 右ペインを閉じても中身は残り_1ペインのまま次回も始まる() async throws {
        let s = await makeState()
        await s.panes[1].activeTab.navigate(to: tmp.url.appendingPathComponent("Desktop")).value
        s.panes[1].newTab(at: tmp.url.appendingPathComponent("Projects"), showHidden: false)
        s.toggleDualPane()                       // 右ペインを閉じる
        #expect(!s.isDualPane)
        #expect(await waitUntil { !s.panes[1].activeTab.isWatching })  // 隠れたペインは監視しない

        // 次回の起動も 1 ペイン
        let file = tmp.url.appendingPathComponent("session/single.json")
        try s.saveSession(to: file)
        let r = AppState(session: try #require(AppState.loadSession(from: file)), pasteboard: pb, home: tmp.url, fileManager: fm)
        #expect(!r.isDualPane)
        #expect(r.activePaneIndex == 0)

        // 開き直すと、閉じる前の右ペインのタブがそのまま戻る
        r.toggleDualPane()
        #expect(r.isDualPane)
        #expect(r.panes[1].tabs.map { $0.url.lastPathComponent } == ["Desktop", "Projects"])
    }

    @Test func コピーして貼り付け() async {
        let s = await makeState()
        await s.activeTab.navigate(to: tmp.url.appendingPathComponent("Projects/my-finder")).value
        s.activeTab.selection = [tmp.url.appendingPathComponent("Projects/my-finder/README.md").standardizedFileURL]
        s.copySelection()
        await s.activeTab.navigate(to: tmp.url.appendingPathComponent("Desktop")).value
        await s.paste()?.value
        #expect(tmp.exists("Desktop/README.md"))
        #expect(tmp.exists("Projects/my-finder/README.md"))
        #expect(s.activeTab.names == ["README.md"])
        #expect(s.activeTab.selectedItems.map(\.name) == ["README.md"])
    }

    @Test func 切り取って貼り付けると移動() async {
        let s = await makeState()
        await s.activeTab.navigate(to: tmp.url.appendingPathComponent("Downloads")).value
        s.activeTab.selection = [tmp.url.appendingPathComponent("Downloads/report.pdf").standardizedFileURL]
        s.cutSelection()
        #expect(s.cutItems.count == 1)
        await s.activeTab.navigate(to: tmp.url.appendingPathComponent("Desktop")).value
        await s.paste()?.value
        #expect(tmp.exists("Desktop/report.pdf"))
        #expect(!tmp.exists("Downloads/report.pdf"))
        #expect(s.cutItems.isEmpty)
    }

    @Test func 切り取り後に他でコピーされたらコピー扱い() async {
        let s = await makeState()
        await s.activeTab.navigate(to: tmp.url.appendingPathComponent("Downloads")).value
        s.activeTab.selection = [tmp.url.appendingPathComponent("Downloads/report.pdf").standardizedFileURL]
        s.cutSelection()
        // 他のアプリがクリップボードを書き換えた
        pb.writeFileURLs([tmp.url.appendingPathComponent("Projects/my-finder/README.md")])
        await s.activeTab.navigate(to: tmp.url.appendingPathComponent("Desktop")).value
        await s.paste()?.value
        #expect(tmp.exists("Downloads/report.pdf"))
        #expect(tmp.exists("Desktop/README.md"))
        #expect(tmp.exists("Projects/my-finder/README.md"))
    }

    @Test func 反対側のペインへコピーと移動() async {
        let s = await makeState()
        await s.panes[0].activeTab.navigate(to: tmp.url.appendingPathComponent("Projects/my-finder")).value
        await s.panes[1].activeTab.navigate(to: tmp.url.appendingPathComponent("Desktop")).value
        s.activeTab.selection = [tmp.url.appendingPathComponent("Projects/my-finder/README.md").standardizedFileURL]
        await s.transferSelectionToOtherPane(move: false)?.value
        #expect(tmp.exists("Desktop/README.md"))
        #expect(s.panes[1].activeTab.names == ["README.md"])

        s.activeTab.selection = [tmp.url.appendingPathComponent("Projects/my-finder/src").standardizedFileURL]
        await s.transferSelectionToOtherPane(move: true)?.value
        #expect(tmp.exists("Desktop/src"))
        #expect(!tmp.exists("Projects/my-finder/src"))
        #expect(s.panes[0].activeTab.names == ["README.md"])
    }

    @Test func ドロップは同じボリュームなら移動() async {
        let s = await makeState()
        let src = tmp.url.appendingPathComponent("Downloads/report.pdf")
        await s.drop([src], into: tmp.url.appendingPathComponent("Desktop"), forceCopy: false)?.value
        #expect(tmp.exists("Desktop/report.pdf") && !tmp.exists("Downloads/report.pdf"))
        await s.drop([tmp.url.appendingPathComponent("Desktop/report.pdf")], into: tmp.url.appendingPathComponent("Downloads"), forceCopy: true)?.value
        #expect(tmp.exists("Desktop/report.pdf") && tmp.exists("Downloads/report.pdf"))
    }

    @Test func 名前変更と新規フォルダと複製とゴミ箱() async {
        let s = await makeState()
        await s.activeTab.navigate(to: tmp.url.appendingPathComponent("Desktop")).value
        let folder = s.createFolder()
        #expect(folder?.lastPathComponent == "名称未設定フォルダ")
        await s.activeTab.reload().value
        #expect(s.rename(folder!, to: "設計"))
        #expect(!s.rename(tmp.url.appendingPathComponent("Desktop/設計"), to: "a/b"))
        #expect(s.errorMessage != nil)
        s.errorMessage = nil
        await s.activeTab.reload().value
        #expect(s.activeTab.names == ["設計"])

        s.activeTab.selection = [tmp.url.appendingPathComponent("Desktop/設計").standardizedFileURL]
        await s.duplicateSelection()?.value
        #expect(s.activeTab.names == ["設計", "設計 のコピー"])

        s.activeTab.selection = Set(s.activeTab.items.map(\.url))
        await s.trashSelection()?.value
        #expect(s.activeTab.names.isEmpty)
        #expect(fm.trashed.count == 2)
    }

    @Test func 失敗はエラーメッセージに出る() async {
        let s = await makeState()
        await s.activeTab.navigate(to: tmp.url.appendingPathComponent("Projects")).value
        s.activeTab.selection = [tmp.url.appendingPathComponent("Projects/my-finder").standardizedFileURL]
        s.cutSelection()
        await s.activeTab.navigate(to: tmp.url.appendingPathComponent("Projects/my-finder/src")).value
        await s.paste()?.value
        #expect(s.errorMessage?.contains("自分自身") == true)
    }

    @Test func パスのコピー() async {
        let s = await makeState()
        let readme = tmp.url.appendingPathComponent("Projects/my-finder/README.md")
        await s.activeTab.navigate(to: readme.deletingLastPathComponent(), select: readme).value
        s.copyPath(style: .full)
        #expect(pb.string == readme.path)
        s.copyPath(style: .tilde)
        #expect(pb.string == "~/Projects/my-finder/README.md")
        s.copyPath(style: .name)
        #expect(pb.string == "README.md")
        s.copyPath(style: .parent)
        #expect(pb.string == readme.deletingLastPathComponent().path)
        s.activeTab.selection = []
        s.copyPath(style: .tilde)
        #expect(pb.string == "~/Projects/my-finder")
        s.activeTab.selection = Set(s.activeTab.items.map(\.url))
        s.copyPath(style: .name)
        #expect(pb.string == "src\nREADME.md")
    }

    @Test func お気に入り() async {
        let s = await makeState()
        let p = tmp.url.appendingPathComponent("Projects")
        s.addFavorite(p)
        s.addFavorite(p)
        #expect(s.favorites.filter { $0 == p.standardizedFileURL }.count == 1)
        let count = s.favorites.count
        s.moveFavorites(from: IndexSet(integer: count - 1), to: 0)
        #expect(s.favorites.first == p.standardizedFileURL)
        s.removeFavorite(p)
        #expect(!s.favorites.contains(p.standardizedFileURL))
    }

    @Test func お気に入りの色() async throws {
        let s = await makeState()
        let p = tmp.url.appendingPathComponent("Projects")
        s.addFavorite(p)
        #expect(s.favoriteColor(for: p) == .blue)          // 既定は青
        s.setFavoriteColor(.red, for: p)
        #expect(s.favoriteColor(for: p) == .red)
        #expect(s.favoriteColor(for: URL(fileURLWithPath: p.path + "/")) == .red)  // 末尾の / の有無は問わない

        // 保存して復元しても色が残る
        let file = tmp.url.appendingPathComponent("session/colors.json")
        try s.saveSession(to: file)
        let loaded = try #require(AppState.loadSession(from: file))
        let r = AppState(session: loaded, pasteboard: pb, home: tmp.url, fileManager: fm)
        #expect(r.favoriteColor(for: p) == .red)

        // お気に入りから外すと色も消え、もう一度入れると既定に戻る
        s.removeFavorite(p)
        #expect(s.makeSession().favoriteColors?[p.path] == nil)
        s.addFavorite(p)
        #expect(s.favoriteColor(for: p) == .blue)
    }

    @Test func 色のない古いセッションや知らない色名も読める() async throws {
        let projects = tmp.url.appendingPathComponent("Projects").path
        let json = """
        {"panes":[{"tabs":[{"path":"\(projects)","sortOrder":{"key":"name","ascending":true}}],"activeIndex":0}],
         "activePaneIndex":0,"isDualPane":false,"showHidden":false,"favorites":["\(projects)"],"recents":[]}
        """
        let old = try JSONDecoder().decode(Session.self, from: Data(json.utf8))
        #expect(old.favoriteColors == nil)
        let r = AppState(session: old, pasteboard: pb, home: tmp.url, fileManager: fm)
        #expect(r.favoriteColor(for: URL(fileURLWithPath: projects)) == .blue)

        var future = old
        future.favoriteColors = [projects: "ultraviolet"]
        let r2 = AppState(session: future, pasteboard: pb, home: tmp.url, fileManager: fm)
        #expect(r2.favoriteColor(for: URL(fileURLWithPath: projects)) == .blue)
    }

    @Test func タブ操作() async {
        let s = await makeState()
        s.newTab()
        #expect(s.activePane.tabs.count == 2)
        s.closeActiveTab()
        #expect(s.activePane.tabs.count == 1)
        s.reopenClosedTab()
        #expect(s.activePane.tabs.count == 2)
        s.setShowHidden(true)
        #expect(s.activePane.tabs.allSatisfy { $0.showHidden })
    }

    @Test func セッションの保存と復元() async throws {
        let s = await makeState()
        await s.panes[0].activeTab.navigate(to: tmp.url.appendingPathComponent("Projects")).value
        s.panes[0].newTab(at: tmp.url.appendingPathComponent("Desktop"), showHidden: false)
        s.panes[0].activeTab.setSort(SortOrder(key: .size, ascending: false))
        s.switchPane()
        s.setShowHidden(true)
        s.addFavorite(tmp.url.appendingPathComponent("Projects"))
        let file = tmp.url.appendingPathComponent("session/session.json")
        try s.saveSession(to: file)

        let loaded = try #require(AppState.loadSession(from: file))
        #expect(loaded == s.makeSession())
        let r = AppState(session: loaded, pasteboard: pb, home: tmp.url, fileManager: fm)
        #expect(r.panes[0].tabs.map { $0.url.lastPathComponent } == ["Projects", "Desktop"])
        #expect(r.panes[0].activeTab.url.lastPathComponent == "Desktop")
        #expect(r.panes[0].activeTab.sortOrder == SortOrder(key: .size, ascending: false))
        #expect(r.activePaneIndex == 1)
        #expect(r.showHidden)
        #expect(r.favorites.contains(tmp.url.appendingPathComponent("Projects").standardizedFileURL))
        #expect(r.recents.items.first?.lastPathComponent == "Desktop")
    }

    @Test func 消えたフォルダは復元時に除く() {
        let gone = Session(
            panes: [Session.Pane(tabs: [Session.Tab(path: "/nonexistent/x", sortOrder: SortOrder())], activeIndex: 0)],
            activePaneIndex: 5, isDualPane: true, showHidden: false,
            favorites: ["/nonexistent/y"], recents: ["/nonexistent/z"]
        )
        let r = AppState(session: gone, pasteboard: pb, home: tmp.url, fileManager: fm)
        #expect(r.panes.count == 2)
        #expect(r.panes[0].activeTab.url == tmp.url)
        #expect(r.favorites.isEmpty)
        #expect(r.recents.items.isEmpty)
        #expect(r.activePaneIndex == 1)
        #expect(AppState.loadSession(from: tmp.url.appendingPathComponent("none.json")) == nil)
    }
}

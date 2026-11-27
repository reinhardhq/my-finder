import Foundation
import Testing
@testable import MyFinderCore

@Suite("検索の条件")
struct SearchQueryTests {
    @Test func 大文字小文字と全角半角を区別しない() {
        let q = SearchQuery("Report")
        #expect(q.matches(name: "monthly-REPORT.pdf", isDirectory: false))
        #expect(SearchQuery("ＡＢＣ").matches(name: "abc.txt", isDirectory: false))
        #expect(SearchQuery("abc").matches(name: "ＡＢＣ.txt", isDirectory: false))
        #expect(!q.matches(name: "summary.pdf", isDirectory: false))
    }

    @Test func 濁点の合成と分解の違いを吸収する() {
        // macOS のファイル名は濁点が分解された形（NFD）のことがある
        let decomposed = "ダウンロード".decomposedStringWithCanonicalMapping
        #expect(SearchQuery("ダウン").matches(name: decomposed, isDirectory: true))
        #expect(SearchQuery(decomposed).matches(name: "ダウンロード", isDirectory: true))
    }

    @Test func スペース区切りはすべて含むもの() {
        let q = SearchQuery("invoice  2026")
        #expect(q.matches(name: "invoice-2026-11.pdf", isDirectory: false))
        #expect(!q.matches(name: "invoice-2025.pdf", isDirectory: false))
        // 全角スペースでも区切る
        #expect(SearchQuery("invoice　2026").matches(name: "2026_invoice.xlsx", isDirectory: false))
    }

    @Test func 種類で絞り込む() {
        #expect(SearchQuery("src", kind: .folders).matches(name: "src", isDirectory: true))
        #expect(!SearchQuery("src", kind: .folders).matches(name: "src.zip", isDirectory: false))
        #expect(SearchQuery("src", kind: .files).matches(name: "src.zip", isDirectory: false))
        #expect(!SearchQuery("src", kind: .files).matches(name: "src", isDirectory: true))
    }

    @Test func 空白だけは空の検索() {
        #expect(SearchQuery("  　 ").isEmpty)
        #expect(!SearchQuery(" a ").isEmpty)
    }
}

@Suite("フォルダ内の検索")
struct FileSearcherTests {
    let tmp = TempDir()

    init() {
        tmp.file("notes.txt")
        tmp.file("docs/Notes-2026.md")
        tmp.file("docs/deep/a/b/notes-old.txt")
        tmp.dir("docs/notes-folder")
        tmp.file(".secret/notes.txt")
        tmp.file(".hidden-notes")
        tmp.file("Tool.app/Contents/notes.txt")
        tmp.file("other/readme.md")
    }

    private func names(_ items: [FileItem]) -> [String] {
        items.map { String($0.url.path.dropFirst(tmp.url.path.count + 1)) }.sorted()
    }

    @Test func サブフォルダまで名前で探す() async {
        let r = await FileSearcher.collect(in: tmp.url, query: SearchQuery("notes"), showHidden: false)
        #expect(names(r.items) == [
            "docs/Notes-2026.md", "docs/deep/a/b/notes-old.txt", "docs/notes-folder", "notes.txt",
        ])
        #expect(!r.truncated)
        // フォルダは中に入れる項目として返す
        let folder = r.items.first { $0.name == "notes-folder" }
        #expect(folder?.isDirectory == true)
        #expect(folder?.size == nil)
        let file = r.items.first { $0.name == "notes.txt" }
        #expect(file?.size == 1)
        #expect(file?.modified != nil)
    }

    @Test func 隠し項目は表示設定に従う() async {
        let r = await FileSearcher.collect(in: tmp.url, query: SearchQuery("notes"), showHidden: true)
        #expect(names(r.items).contains(".secret/notes.txt"))
        #expect(names(r.items).contains(".hidden-notes"))
    }

    @Test func 属性で隠したフォルダ_Libraryのような_の中は探さない() async throws {
        let lib = tmp.dir("Library")
        tmp.file("Library/notes-cache.txt")
        // ~/Library と同じく、名前ではなく属性（UF_HIDDEN）で隠す
        #expect(chflags(lib.path, UInt32(UF_HIDDEN)) == 0)
        let hidden = await FileSearcher.collect(in: tmp.url, query: SearchQuery("notes-cache"), showHidden: false)
        #expect(hidden.items.isEmpty)
        let shown = await FileSearcher.collect(in: tmp.url, query: SearchQuery("notes-cache"), showHidden: true)
        #expect(names(shown.items) == ["Library/notes-cache.txt"])
    }

    @Test func アプリなどのパッケージの中は探さない() async {
        let r = await FileSearcher.collect(in: tmp.url, query: SearchQuery("tool"), showHidden: false)
        #expect(names(r.items) == ["Tool.app"])
        #expect(r.items.first?.isPackage == true)
        let inside = await FileSearcher.collect(in: tmp.url, query: SearchQuery("notes"), showHidden: false)
        #expect(!names(inside.items).contains("Tool.app/Contents/notes.txt"))
    }

    @Test func 件数の上限で打ち切る() async {
        for i in 0..<30 { tmp.file("many/item-\(i).txt") }
        let r = await FileSearcher.collect(in: tmp.url, query: SearchQuery("item"), showHidden: false, limit: 10)
        #expect(r.items.count == 10)
        #expect(r.truncated)
    }

    @Test func 取り消せる() async {
        for i in 0..<2_000 { tmp.file("bulk/\(i % 20)/file-\(i).txt") }
        let task = Task.detached {
            await FileSearcher.collect(in: self.tmp.url, query: SearchQuery("file"), showHidden: false)
        }
        task.cancel()
        let r = await task.value
        #expect(r.items.count < 2_000)
    }

    @Test func 開けないフォルダがあっても続ける() async throws {
        let locked = tmp.dir("locked")
        tmp.file("locked/notes-in-locked.txt")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        let r = await FileSearcher.collect(in: tmp.url, query: SearchQuery("notes"), showHidden: false)
        #expect(names(r.items).contains("notes.txt"))
    }
}

@Suite("タブでの検索")
@MainActor
struct TabSearchTests {
    let tmp = TempDir()

    init() {
        tmp.file("alpha.txt", bytes: 30)
        tmp.file("sub/alpha-2.txt", bytes: 10)
        tmp.dir("sub/alpha-dir")
        tmp.file("beta.txt")
    }

    private func loadedTab() async -> TabState {
        let tab = TabState(url: tmp.url)
        await tab.reload().value
        return tab
    }

    @Test func 検索すると結果を一覧に出し_やめると元に戻る() async {
        let tab = await loadedTab()
        #expect(!tab.isSearchActive)
        await tab.search("alpha")?.value
        #expect(tab.isSearchActive)
        #expect(!tab.isSearching)
        // フォルダが先、その中で名前順（通常の一覧と同じ規則）
        #expect(tab.displayedItems.map(\.name) == ["alpha-dir", "alpha-2.txt", "alpha.txt"])
        tab.clearSearch()
        #expect(!tab.isSearchActive)
        #expect(tab.displayedItems.map(\.name) == tab.items.map(\.name))
    }

    @Test func 種類を切り替えると探し直す() async {
        let tab = await loadedTab()
        await tab.search("alpha", kind: .files)?.value
        #expect(tab.displayedItems.map(\.name) == ["alpha-2.txt", "alpha.txt"])
        await tab.search("alpha", kind: .folders)?.value
        #expect(tab.displayedItems.map(\.name) == ["alpha-dir"])
    }

    @Test func 結果の選択と並べ替え() async {
        let tab = await loadedTab()
        await tab.search("alpha", kind: .files)?.value
        let deep = tab.displayedItems.first { $0.name == "alpha-2.txt" }!
        tab.selection = [deep.url]
        #expect(tab.selectedItems.map(\.name) == ["alpha-2.txt"])
        tab.setSort(SortOrder(key: .size, ascending: false))
        #expect(tab.displayedItems.map(\.name) == ["alpha.txt", "alpha-2.txt"])
    }

    @Test func 移動すると検索をやめる() async {
        let tab = await loadedTab()
        await tab.search("alpha")?.value
        await tab.navigate(to: tmp.url.appendingPathComponent("sub")).value
        #expect(!tab.isSearchActive)
        #expect(tab.displayedItems.map(\.name) == ["alpha-dir", "alpha-2.txt"])
    }

    @Test func 新しい検索が古い検索の結果で上書きされない() async {
        let tab = await loadedTab()
        let first = tab.search("alpha")
        let second = tab.search("beta")
        await first?.value
        await second?.value
        #expect(tab.displayedItems.map(\.name) == ["beta.txt"])
    }

    @Test func 消えた結果は読み直しで外れる() async throws {
        let tab = await loadedTab()
        await tab.search("alpha", kind: .files)?.value
        try FileManager.default.removeItem(at: tmp.url.appendingPathComponent("sub/alpha-2.txt"))
        await tab.reload().value
        #expect(tab.displayedItems.map(\.name) == ["alpha.txt"])
    }

    @Test func 空の検索語は検索しない() async {
        let tab = await loadedTab()
        #expect(tab.search("   ") == nil)
        #expect(!tab.isSearchActive)
    }
}

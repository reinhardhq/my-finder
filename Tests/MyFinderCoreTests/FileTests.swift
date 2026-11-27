import Foundation
import Testing
@testable import MyFinderCore

@Suite("フォルダの読み込みと並べ替え")
struct DirectoryLoaderTests {
    let tmp = TempDir()

    @Test func 種類と隠し属性() throws {
        tmp.dir("folder")
        tmp.file("a.txt", bytes: 10)
        tmp.file(".hidden")
        tmp.dir("Tool.app/Contents")
        try FileManager.default.createSymbolicLink(at: tmp.url.appendingPathComponent("link"), withDestinationURL: tmp.url.appendingPathComponent("folder"))

        let items = try DirectoryLoader.load(tmp.url)
        let byName = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0) })
        #expect(byName["folder"]?.isDirectory == true)
        #expect(byName["folder"]?.size == nil)
        #expect(byName["a.txt"]?.isDirectory == false)
        #expect(byName["a.txt"]?.size == 10)
        #expect(byName[".hidden"]?.isHidden == true)
        #expect(byName["Tool.app"]?.isPackage == true)
        #expect(byName["Tool.app"]?.isDirectory == false)
        #expect(byName["link"]?.isSymbolicLink == true)
        #expect(byName["link"]?.isDirectory == true)
        #expect(byName["a.txt"]?.kindDescription.isEmpty == false)
        #expect(byName["folder"]?.kindDescription == "フォルダ")
    }

    @Test func 存在しないフォルダはエラー() {
        #expect(throws: (any Error).self) {
            try DirectoryLoader.load(tmp.url.appendingPathComponent("none"))
        }
    }

    @Test func フォルダが先で自然順() throws {
        for n in ["file10.txt", "file2.txt", "File1.txt"] { tmp.file(n) }
        tmp.dir("zeta"); tmp.dir("alpha")
        let sorted = FileSorter.sorted(try DirectoryLoader.load(tmp.url), by: SortOrder())
        #expect(sorted.map(\.name) == ["alpha", "zeta", "File1.txt", "file2.txt", "file10.txt"])
        let desc = FileSorter.sorted(try DirectoryLoader.load(tmp.url), by: SortOrder(key: .name, ascending: false))
        #expect(desc.map(\.name) == ["zeta", "alpha", "file10.txt", "file2.txt", "File1.txt"])
    }

    @Test func サイズ順と日付順() throws {
        let now = Date()
        tmp.file("small", bytes: 1, modified: now.addingTimeInterval(-10))
        tmp.file("big", bytes: 500, modified: now.addingTimeInterval(-1000))
        tmp.file("mid", bytes: 50, modified: now)
        let items = try DirectoryLoader.load(tmp.url)
        #expect(FileSorter.sorted(items, by: SortOrder(key: .size, ascending: false)).map(\.name) == ["big", "mid", "small"])
        #expect(FileSorter.sorted(items, by: SortOrder(key: .modified, ascending: true)).map(\.name) == ["big", "small", "mid"])
        #expect(FileSorter.sorted(items, by: SortOrder(key: .kind, ascending: true)).count == 3)
    }

    @Test func 表示用の整形() {
        #expect(Formatters.size(nil) == "—")
        #expect(Formatters.size(0).isEmpty == false)
        #expect(Formatters.date(Date(timeIntervalSince1970: 0)).count == 16)
    }
}

@Suite("履歴")
struct HistoryTests {
    let a = URL(fileURLWithPath: "/a"), b = URL(fileURLWithPath: "/b"), c = URL(fileURLWithPath: "/c")

    @Test func 戻る進む() {
        var h = NavigationHistory()
        h.push(a)          // a → b
        h.push(b)          // b → c
        #expect(h.back(from: c) == b)
        #expect(h.back(from: b) == a)
        #expect(h.back(from: a) == nil)
        #expect(h.forward(from: a) == b)
        h.push(b)          // 新しい移動で「進む」は消える
        #expect(!h.canGoForward)
    }

    @Test func 上限() {
        var h = NavigationHistory(limit: 5)
        for i in 0..<50 { h.push(URL(fileURLWithPath: "/\(i)")) }
        #expect(h.backStack.count == 5)
        #expect(h.backStack.last?.path == "/49")
    }

    @Test func 最近の場所は重複なし新しい順で上限付き() {
        var r = RecentLocations(limit: 3)
        r.record(a); r.record(b); r.record(a); r.record(c)
        #expect(r.items.map(\.path) == ["/c", "/a", "/b"])
        r.record(URL(fileURLWithPath: "/d"))
        #expect(r.items.count == 3)
        #expect(!r.items.contains(b))
        r.remove(a)
        #expect(!r.items.contains(a))
    }
}

@Suite("ファイル操作")
struct FileOperationsTests {
    let tmp = TempDir()
    let ops = FileOperations()

    @Test func 同名を避けた名前() {
        tmp.file("a.txt"); tmp.file("a 2.txt"); tmp.dir("folder")
        #expect(ops.uniqueDestination(for: "a.txt", in: tmp.url).lastPathComponent == "a 3.txt")
        #expect(ops.uniqueDestination(for: "folder", in: tmp.url).lastPathComponent == "folder 2")
        #expect(ops.uniqueDestination(for: "new", in: tmp.url).lastPathComponent == "new")
    }

    @Test func コピーと移動() throws {
        let src = tmp.file("src/a.txt", bytes: 3)
        let dest = tmp.dir("dest")
        try ops.copy([src], to: dest)
        try ops.copy([src], to: dest)
        #expect(tmp.exists("dest/a.txt") && tmp.exists("dest/a 2.txt") && tmp.exists("src/a.txt"))
        try ops.move([src], to: dest)
        #expect(!tmp.exists("src/a.txt") && tmp.exists("dest/a 3.txt"))
    }

    @Test func 同じ場所への移動は何もしない() throws {
        let f = tmp.file("a.txt")
        let r = try ops.move([f], to: tmp.url)
        #expect(r == [f])
        #expect(tmp.exists("a.txt"))
    }

    @Test func 自分の中へは移動できない() {
        let d = tmp.dir("parent/child")
        #expect(throws: FileOperationError.moveIntoItself("parent")) {
            try ops.move([d.deletingLastPathComponent()], to: d)
        }
    }

    @Test func 名前変更() throws {
        let f = tmp.file("a.txt")
        tmp.file("b.txt")
        #expect(throws: FileOperationError.alreadyExists("b.txt")) { try ops.rename(f, to: "b.txt") }
        #expect(throws: FileOperationError.invalidName("x/y")) { try ops.rename(f, to: "x/y") }
        #expect(throws: FileOperationError.invalidName("  ")) { try ops.rename(f, to: "  ") }
        let r = try ops.rename(f, to: "A.txt") // 大文字小文字だけの変更
        #expect(r.lastPathComponent == "A.txt")
        let names = try FileManager.default.contentsOfDirectory(atPath: tmp.url.path)
        #expect(names.contains("A.txt"))
    }

    @Test func 新規フォルダと複製() throws {
        let f1 = try ops.createFolder(in: tmp.url)
        let f2 = try ops.createFolder(in: tmp.url)
        #expect(f1.lastPathComponent == "名称未設定フォルダ")
        #expect(f2.lastPathComponent == "名称未設定フォルダ 2")
        let file = tmp.file("report.pdf")
        let d1 = try ops.duplicate([file])
        let d2 = try ops.duplicate([file])
        #expect(d1.first?.lastPathComponent == "report のコピー.pdf")
        #expect(d2.first?.lastPathComponent == "report のコピー 2.pdf")
    }

    @Test func ゴミ箱() throws {
        let fm = NoTrashFileManager()
        let f = tmp.file("a.txt")
        try FileOperations(fileManager: fm).trash([f])
        #expect(!tmp.exists("a.txt"))
        #expect(fm.trashed == [f])
    }

    @Test func ボリュームと空き容量() {
        let a = tmp.dir("x"), b = tmp.dir("y")
        #expect(ops.isSameVolume(a, b))
        #expect((ops.availableCapacity(at: tmp.url) ?? 0) > 0)
    }
}

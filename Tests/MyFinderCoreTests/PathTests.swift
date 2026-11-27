import Foundation
import Testing
@testable import MyFinderCore

@Suite("パスの解釈")
struct PathResolverTests {
    let tmp = TempDir()
    var resolver: PathResolver {
        PathResolver(homeDirectory: tmp.url, environment: ["PROJ": tmp.url.appendingPathComponent("Projects").path])
    }

    init() {
        tmp.dir("Projects/my-finder/src")
        tmp.dir("My Folder")
        tmp.file("Projects/my-finder/README.md")
    }

    @Test func チルダとホーム() {
        #expect(resolver.resolve("~", relativeTo: nil) == .directory(tmp.url))
        #expect(resolver.resolve("~/Projects", relativeTo: nil) == .directory(tmp.url.appendingPathComponent("Projects", isDirectory: true)))
    }

    @Test func 環境変数() {
        let projects = tmp.url.appendingPathComponent("Projects", isDirectory: true)
        #expect(resolver.resolve("$HOME/Projects", relativeTo: nil) == .directory(projects))
        #expect(resolver.resolve("${PROJ}/my-finder", relativeTo: nil) == .directory(projects.appendingPathComponent("my-finder", isDirectory: true)))
        // 未定義の変数はそのまま残す（→ 見つからない）
        if case .notFound = resolver.resolve("$NOPE/x", relativeTo: tmp.url) {} else { Issue.record("未定義変数は notFound のはず") }
    }

    @Test func 絶対パスと末尾スラッシュ() {
        let p = tmp.url.appendingPathComponent("Projects/my-finder").path
        #expect(resolver.resolve(p + "/", relativeTo: nil) == .directory(URL(fileURLWithPath: p, isDirectory: true)))
        #expect(resolver.resolve("  \(p)  \n", relativeTo: nil) == .directory(URL(fileURLWithPath: p, isDirectory: true)))
    }

    @Test(arguments: ["\"", "'", "“", "「"])
    func 引用符付きの貼り付け(open: String) {
        let close = ["\"": "\"", "'": "'", "“": "”", "「": "」"][open]!
        let p = tmp.url.appendingPathComponent("My Folder").path
        #expect(resolver.resolve(open + p + close, relativeTo: nil) == .directory(URL(fileURLWithPath: p, isDirectory: true)))
    }

    @Test func fileURL() {
        let u = tmp.url.appendingPathComponent("My Folder", isDirectory: true)
        #expect(resolver.resolve(u.absoluteString, relativeTo: nil) == .directory(u))
        // パーセントエンコードされた日本語
        let jp = tmp.dir("資料 2026")
        #expect(resolver.resolve(jp.absoluteString, relativeTo: nil) == .directory(jp))
    }

    @Test func シェルのエスケープ() {
        let p = tmp.url.appendingPathComponent("My\\ Folder").path
        #expect(resolver.resolve(p, relativeTo: nil) == .directory(tmp.url.appendingPathComponent("My Folder", isDirectory: true)))
    }

    @Test func 相対パスとドット() {
        let base = tmp.url.appendingPathComponent("Projects/my-finder/src", isDirectory: true)
        #expect(resolver.resolve("..", relativeTo: base) == .directory(tmp.url.appendingPathComponent("Projects/my-finder", isDirectory: true)))
        #expect(resolver.resolve("../../my-finder/./src", relativeTo: base) == .directory(base))
    }

    @Test func ファイルを指すと親を開いて選択() {
        let file = tmp.url.appendingPathComponent("Projects/my-finder/README.md")
        #expect(resolver.resolve(file.path, relativeTo: nil) == .file(directory: file.deletingLastPathComponent(), file: file))
    }

    @Test func 見つからない時は存在する親を返す() {
        let r = resolver.resolve("~/Projects/my-finder/nope/deeper", relativeTo: nil)
        #expect(r == .notFound(nearestExisting: tmp.url.appendingPathComponent("Projects/my-finder")))
    }

    @Test func 空入力と複数行() {
        #expect(resolver.resolve("   ", relativeTo: nil) == .empty)
        let p = tmp.url.appendingPathComponent("Projects").path
        #expect(resolver.resolve(p + "\n/other/line", relativeTo: nil) == .directory(URL(fileURLWithPath: p, isDirectory: true)))
    }
}

@Suite("パスの表示")
struct PathDisplayTests {
    let home = URL(fileURLWithPath: "/Users/kazu", isDirectory: true)

    @Test func チルダ表記() {
        #expect(PathDisplay.tildePath(home, home: home) == "~")
        #expect(PathDisplay.tildePath(URL(fileURLWithPath: "/Users/kazu/Projects/a"), home: home) == "~/Projects/a")
        #expect(PathDisplay.tildePath(URL(fileURLWithPath: "/Users/kazuya"), home: home) == "/Users/kazuya")
        #expect(PathDisplay.tildePath(URL(fileURLWithPath: "/Applications"), home: home) == "/Applications")
    }

    @Test func パンくずはホーム配下でもルートからのフルパス() {
        // `~` で略すと、どこからの相対パスかわからなく見える。常に / から並べる
        let crumbs = PathDisplay.crumbs(for: URL(fileURLWithPath: "/Users/kazu/Projects/my-finder"))
        #expect(crumbs.map(\.title) == ["/", "Users", "kazu", "Projects", "my-finder"])
        #expect(crumbs.map(\.url.path) == [
            "/", "/Users", "/Users/kazu", "/Users/kazu/Projects", "/Users/kazu/Projects/my-finder",
        ])
        // 実際のホーム配下でも `~` にしない
        let home = FileManager.default.homeDirectoryForCurrentUser
        let underHome = PathDisplay.crumbs(for: home.appendingPathComponent("Projects/a"))
        #expect(underHome.first?.title == "/")
        #expect(!underHome.map(\.title).contains("~"))
        #expect(underHome.last?.url.path == home.appendingPathComponent("Projects/a").path)
        let root = PathDisplay.crumbs(for: URL(fileURLWithPath: "/Library/Fonts"))
        #expect(root.map(\.title) == ["/", "Library", "Fonts"])
        #expect(PathDisplay.crumbs(for: URL(fileURLWithPath: "/")).map(\.title) == ["/"])
    }
}

@Suite("パスの補完")
struct PathCompleterTests {
    let tmp = TempDir()
    let completer: PathCompleter

    init() {
        tmp.dir("Projects/my-finder")
        tmp.dir("Projects/my-files")
        tmp.dir("Projects/My-Figures")
        tmp.dir("Projects/other-my-fork")
        tmp.dir("Projects/.secret")
        tmp.file("Projects/my-file.txt")
        completer = PathCompleter(resolver: PathResolver(homeDirectory: tmp.url))
    }

    @Test func 前方一致は大文字小文字を区別しない() {
        let c = completer.completions(for: "~/Projects/my-fi", relativeTo: nil)
        #expect(c.map(\.text) == ["~/Projects/My-Figures/", "~/Projects/my-files/", "~/Projects/my-finder/"])
        #expect(c.allSatisfy { $0.isDirectory })
    }

    @Test func 部分一致は前方一致の後ろに並ぶ() {
        let c = completer.completions(for: "~/Projects/my-fo", relativeTo: nil)
        #expect(c.map(\.text) == ["~/Projects/other-my-fork/"])
    }

    @Test func スラッシュで終われば中身を全部() {
        let c = completer.completions(for: "~/Projects/", relativeTo: nil)
        #expect(c.count == 4) // 隠しフォルダとファイルは出さない
    }

    @Test func ドットで始めると隠しフォルダも出す() {
        let c = completer.completions(for: "~/Projects/.s", relativeTo: nil)
        #expect(c.map(\.text) == ["~/Projects/.secret/"])
    }

    @Test func ファイルも含められる() {
        let c = completer.completions(for: "~/Projects/my-file", relativeTo: nil, includeFiles: true)
        #expect(c.map(\.text).contains("~/Projects/my-file.txt"))
    }

    @Test func 相対入力は今いるフォルダ基準() {
        let base = tmp.url.appendingPathComponent("Projects", isDirectory: true)
        let c = completer.completions(for: "my-fin", relativeTo: base)
        #expect(c.map(\.text) == ["my-finder/"])
        #expect(c.first?.url.path == base.appendingPathComponent("my-finder").path)
    }

    @Test func 打った表記を保つ() {
        let abs = tmp.url.appendingPathComponent("Projects").path
        let c = completer.completions(for: abs + "/my-fin", relativeTo: nil)
        #expect(c.map(\.text) == [abs + "/my-finder/"])
    }

    @Test func キャッシュの上限と無効化() {
        let small = PathCompleter(resolver: PathResolver(homeDirectory: tmp.url), maxCachedDirectories: 2)
        for name in ["a", "b", "c", "d"] {
            tmp.dir("many/\(name)")
            _ = small.completions(for: "~/many/\(name)/", relativeTo: nil)
        }
        #expect(small.cachedDirectoryCount == 2)
        small.invalidate()
        #expect(small.cachedDirectoryCount == 0)
    }

    @Test func 新しいフォルダは無効化後に出る() {
        _ = completer.completions(for: "~/Projects/", relativeTo: nil)
        tmp.dir("Projects/zz-new")
        completer.invalidate()
        #expect(completer.completions(for: "~/Projects/zz", relativeTo: nil).map(\.text) == ["~/Projects/zz-new/"])
    }

    @Test func 存在しない親は空() {
        #expect(completer.completions(for: "~/nope/x", relativeTo: nil).isEmpty)
        #expect(completer.completions(for: "", relativeTo: nil).isEmpty)
    }
}

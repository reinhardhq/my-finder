import Foundation
import Testing
@testable import MyFinderCore

@Suite("AI の出力の読み取り")
struct ClaudeStreamParserTests {
    @Test func 道具の使用を途中経過にする() {
        let line = #"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Grep","input":{"pattern":"invoice","-i":true}},{"type":"tool_use","name":"Read","input":{"file_path":"/tmp/a/b/report.md"}},{"type":"tool_use","name":"StructuredOutput","input":{}},{"type":"text","text":"探します"}]}}"#
        #expect(ClaudeStreamParser.events(fromLine: line) == [.step("中身を探す: invoice"), .step("読む: report.md")])
    }

    @Test func 結果から答えとパスを取り出す() {
        let line = #"{"type":"result","subtype":"success","is_error":false,"result":"","structured_output":{"answer":"scripts にあります","files":[{"path":"/p/scripts/make-icon.py","reason":"生成"},{"path":"README.md","reason":"説明"}]}}"#
        #expect(ClaudeStreamParser.events(fromLine: line) == [.finished(answer: "scripts にあります", paths: ["/p/scripts/make-icon.py", "README.md"])])
    }

    @Test func 失敗とログイン切れを伝える() {
        let failed = #"{"type":"result","subtype":"success","is_error":true,"result":"Not logged in · Please run /login"}"#
        #expect(ClaudeStreamParser.events(fromLine: failed) == [.failed("Not logged in · Please run /login")])
        let maxTurns = #"{"type":"result","subtype":"error_max_turns","is_error":true}"#
        #expect(ClaudeStreamParser.events(fromLine: maxTurns) == [.failed("AI の処理に失敗しました（error_max_turns）")])
    }

    @Test func 関係ない行や壊れた行は無視する() {
        #expect(ClaudeStreamParser.events(fromLine: #"{"type":"system","subtype":"init"}"#).isEmpty)
        #expect(ClaudeStreamParser.events(fromLine: "not json").isEmpty)
        #expect(ClaudeStreamParser.events(fromLine: "").isEmpty)
    }

    @Test func 呼び出しは読み取り専用でサブスクリプションを使う() {
        let cli = ClaudeCLI(executable: URL(fileURLWithPath: "/x/claude"))
        let args = cli.arguments(for: URL(fileURLWithPath: "/Users/me/docs"))
        #expect(args.first == "-p")
        #expect(args[args.firstIndex(of: "--tools")! + 1] == "Glob,Grep,Read")
        #expect(args[args.firstIndex(of: "--model")! + 1] == "claude-sonnet-5-5")
        #expect(args[args.firstIndex(of: "--setting-sources")! + 1] == "")
        #expect(args.contains("--strict-mcp-config"))
        #expect(args.last?.contains("/Users/me/docs") == true)
        let env = ClaudeCLI.environment(from: ["ANTHROPIC_API_KEY": "sk", "CLAUDECODE": "1", "HOME": "/Users/me", "PATH": "/usr/bin"])
        #expect(env["ANTHROPIC_API_KEY"] == nil)
        #expect(env["CLAUDECODE"] == nil)
        #expect(env["HOME"] == "/Users/me")
        #expect(env["PATH"]?.hasPrefix("/usr/bin:") == true)
        #expect(env["PATH"]?.contains("/opt/homebrew/bin") == true)
    }
}

/// 決まった出来事を返す偽の AI
struct FakeFinder: AIFinding {
    var events: [AIEvent]
    var delay: Duration = .zero

    func ask(_ question: String, in folder: URL) -> AsyncStream<AIEvent> {
        let events = events, delay = delay
        return AsyncStream { continuation in
            let task = Task {
                for event in events {
                    if delay > .zero { try? await Task.sleep(for: delay) }
                    if Task.isCancelled { break }
                    continuation.yield(event)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

@Suite("タブで AI に聞く")
@MainActor
struct TabAITests {
    let tmp = TempDir()

    init() {
        tmp.file("docs/invoice-2026-11.pdf", bytes: 10)
        tmp.file("docs/notes.txt")
        tmp.dir("projects/alpha")
        tmp.file("readme.md")
    }

    private func loadedTab() async -> TabState {
        let tab = TabState(url: tmp.url)
        await tab.reload().value
        return tab
    }

    @Test func 答えと見つけた項目を挙げた順に出し_存在しないものは分けて持つ() async {
        let tab = await loadedTab()
        let finder = FakeFinder(events: [
            .step("名前で探す: **/*invoice*"),
            .finished(answer: "docs にあります", paths: [
                tmp.url.appendingPathComponent("docs/invoice-2026-11.pdf").path,
                "projects/alpha",            // 相対パスは作業フォルダ基準
                "docs/invoice-2026-11.pdf",  // 重複は 1 つに
                "docs/missing.pdf",
            ]),
        ])
        await tab.askAI("請求書はどこ？", using: finder)?.value
        let ask = try! #require(tab.aiAsk)
        #expect(!ask.isRunning)
        #expect(ask.steps == ["名前で探す: **/*invoice*"])
        #expect(ask.answer == "docs にあります")
        #expect(tab.displayedItems.map(\.name) == ["invoice-2026-11.pdf", "alpha"])
        #expect(tab.displayedItems.last?.isDirectory == true)
        #expect(ask.missing == ["docs/missing.pdf"])
        #expect(tab.isShowingResults)
        #expect(!tab.isSearchActive)
    }

    @Test func 失敗を伝える() async {
        let tab = await loadedTab()
        await tab.askAI("どこ？", using: FakeFinder(events: [.failed("Not logged in")]))?.value
        #expect(tab.aiAsk?.errorMessage == "Not logged in")
        #expect(tab.aiAsk?.isRunning == false)
        #expect(tab.displayedItems.isEmpty)
    }

    @Test func やめる・移動する・名前で検索すると通常の一覧に戻る() async {
        let tab = await loadedTab()
        let finder = FakeFinder(events: [.finished(answer: "", paths: ["readme.md"])])
        await tab.askAI("readme", using: finder)?.value
        #expect(tab.displayedItems.map(\.name) == ["readme.md"])
        tab.clearAI()
        #expect(tab.aiAsk == nil)
        #expect(tab.displayedItems.map(\.name) == tab.items.map(\.name))

        await tab.askAI("readme", using: finder)?.value
        await tab.navigate(to: tmp.url.appendingPathComponent("docs")).value
        #expect(tab.aiAsk == nil)

        await tab.askAI("notes", using: FakeFinder(events: [.finished(answer: "", paths: ["notes.txt"])]))?.value
        await tab.search("invoice")?.value
        #expect(tab.aiAsk == nil)
        #expect(tab.displayedItems.map(\.name) == ["invoice-2026-11.pdf"])
    }

    @Test func 処理中にやめると後から届いた結果を捨てる() async {
        let tab = await loadedTab()
        let slow = FakeFinder(events: [.step("名前で探す: *"), .finished(answer: "遅い", paths: ["readme.md"])], delay: .milliseconds(100))
        let task = tab.askAI("readme", using: slow)
        #expect(tab.aiAsk?.isRunning == true)
        tab.clearAI()
        await task?.value
        #expect(tab.aiAsk == nil)
        #expect(tab.displayedItems.map(\.name) == tab.items.map(\.name))
    }

    @Test func 空の質問は聞かない() async {
        let tab = await loadedTab()
        #expect(tab.askAI("  \n ", using: FakeFinder(events: [])) == nil)
        #expect(tab.aiAsk == nil)
    }

    @Test func 消えた結果は読み直しで外れる() async throws {
        let tab = await loadedTab()
        await tab.askAI("docs", using: FakeFinder(events: [.finished(answer: "", paths: ["docs/notes.txt", "readme.md"])]))?.value
        try FileManager.default.removeItem(at: tmp.url.appendingPathComponent("readme.md"))
        await tab.reload().value
        #expect(tab.displayedItems.map(\.name) == ["notes.txt"])
    }
}

/// 実際の claude CLI を呼ぶ（サブスクリプションの利用枠を使うので MYFINDER_AI=1 の時だけ）
@Suite("Claude Code CLI との結合", .enabled(if: ProcessInfo.processInfo.environment["MYFINDER_AI"] == "1"))
@MainActor
struct ClaudeCLIIntegrationTests {
    let tmp = TempDir()

    @Test func フォルダの下から中身でファイルを見つける() async throws {
        tmp.file("2026/receipts/a1.txt")
        tmp.file("2026/receipts/b2.txt")
        try "東京駅 タクシー代 3,200 円の領収書".write(to: tmp.url.appendingPathComponent("2026/receipts/b2.txt"), atomically: true, encoding: .utf8)
        try "ランチ 1,100 円".write(to: tmp.url.appendingPathComponent("2026/receipts/a1.txt"), atomically: true, encoding: .utf8)
        let exe = try #require(ClaudeCLI.locate())
        let tab = TabState(url: tmp.url)
        await tab.reload().value
        await tab.askAI("タクシー代の領収書のファイルはどれ？", using: ClaudeCLI(executable: exe))?.value
        let ask = try #require(tab.aiAsk)
        #expect(ask.errorMessage == nil)
        #expect(!ask.steps.isEmpty)
        #expect(tab.displayedItems.first?.name == "b2.txt")
        #expect(ask.answer?.isEmpty == false)
    }
}

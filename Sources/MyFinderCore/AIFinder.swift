import Foundation
import Observation

/// AI に聞いたときに届く出来事
public enum AIEvent: Sendable, Equatable {
    /// 道具を使った（「中身を検索: invoice」など）
    case step(String)
    /// 答えと、見つけたファイル・フォルダのパス（関連の高い順。相対パスのこともある）
    case finished(answer: String, paths: [String])
    case failed(String)
}

/// 質問を受けてフォルダの下を探す相手。テストでは差し替える
public protocol AIFinding: Sendable {
    func ask(_ question: String, in folder: URL) -> AsyncStream<AIEvent>
}

/// AI への問い合わせ 1 回分の状態（タブが持つ）
@Observable
@MainActor
public final class AIAsk {
    public let question: String
    public let folder: URL
    public internal(set) var steps: [String] = []
    public internal(set) var answer: String?
    public internal(set) var errorMessage: String?
    public internal(set) var isRunning = true
    /// 見つけた項目（AI が挙げた順）
    public internal(set) var items: [FileItem] = []
    /// AI が挙げたが存在しなかったパス
    public internal(set) var missing: [String] = []

    init(question: String, folder: URL) {
        self.question = question
        self.folder = folder
    }
}

// MARK: - Claude Code CLI

/// Claude Code の CLI（`claude -p`）をサブスクリプションのログインのまま呼ぶ。
/// 道具は読み取り専用（Glob / Grep / Read）に絞り、ユーザー設定のフック・プラグイン・MCP は読まない
public struct ClaudeCLI: AIFinding {
    public var executable: URL
    public var model: String
    public var effort: String

    public init(executable: URL, model: String = "claude-sonnet-5-5", effort: String = "medium") {
        self.executable = executable
        self.model = model
        self.effort = effort
    }

    /// claude の実行ファイルを探す。アプリから起動すると PATH がほぼ空なので、よくある場所を順に見て、
    /// 最後にログインシェルに聞く
    public static func locate(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                              fileManager: FileManager = .default) -> URL? {
        let candidates = [
            home.appendingPathComponent(".local/bin/claude"),
            home.appendingPathComponent(".claude/local/claude"),
            URL(fileURLWithPath: "/opt/homebrew/bin/claude"),
            URL(fileURLWithPath: "/usr/local/bin/claude"),
        ]
        if let found = candidates.first(where: { fileManager.isExecutableFile(atPath: $0.path) }) {
            return found
        }
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/zsh")
        shell.arguments = ["-lc", "command -v claude"]
        let out = Pipe()
        shell.standardOutput = out
        shell.standardError = FileHandle.nullDevice
        shell.standardInput = FileHandle.nullDevice
        guard (try? shell.run()) != nil else { return nil }
        shell.waitUntilExit()
        let path = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return !path.isEmpty && fileManager.isExecutableFile(atPath: path) ? URL(fileURLWithPath: path) : nil
    }

    static let outputSchema = #"{"type":"object","properties":{"answer":{"type":"string"},"files":{"type":"array","items":{"type":"object","properties":{"path":{"type":"string"},"reason":{"type":"string"}},"required":["path","reason"]}}},"required":["answer","files"]}"#

    static func instructions(for folder: URL) -> String {
        """
        あなたはファイラー MyFinder の中で、ファイルやフォルダを探す手伝いをする。
        探す範囲は作業フォルダ \(folder.path) とその下。ファイルの作成・変更・削除はしない。
        質問に合うファイル・フォルダを Glob / Grep / Read で探し、結果を files に絶対パスで、関連の高い順に最大 50 件入れる。
        answer には、何がどこにあったか・そう判断した根拠を日本語で短く書く。見つからなければ files を空にして、そう書く。
        """
    }

    /// 質問は標準入力で渡す（引数にすると、値を複数とるオプションに吸い込まれることがある）
    public func arguments(for folder: URL) -> [String] {
        [
            "-p",
            "--model", model,
            "--effort", effort,
            "--tools", "Glob,Grep,Read",
            "--permission-mode", "dontAsk",
            "--setting-sources", "",
            "--strict-mcp-config",
            "--no-session-persistence",
            "--output-format", "stream-json",
            "--verbose",
            "--json-schema", Self.outputSchema,
            "--append-system-prompt", Self.instructions(for: folder),
        ]
    }

    /// サブスクリプションで動かすため API キーは渡さない。入れ子の Claude Code と見なされる印も外す
    static func environment(from base: [String: String]) -> [String: String] {
        var env = base
        for key in ["ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "CLAUDECODE", "CLAUDE_CODE_ENTRYPOINT"] {
            env.removeValue(forKey: key)
        }
        let extra = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        let current = (env["PATH"] ?? "").split(separator: ":").map(String.init)
        env["PATH"] = (current + extra.filter { !current.contains($0) }).joined(separator: ":")
        return env
    }

    public func ask(_ question: String, in folder: URL) -> AsyncStream<AIEvent> {
        let executable = executable
        let arguments = arguments(for: folder)
        return AsyncStream { continuation in
            let process = Process()
            process.executableURL = executable
            process.arguments = arguments
            process.currentDirectoryURL = folder
            process.environment = Self.environment(from: ProcessInfo.processInfo.environment)
            let input = Pipe(), output = Pipe(), errors = Pipe()
            process.standardInput = input
            process.standardOutput = output
            process.standardError = errors
            // 標準エラーは読みながら溜める（最後にまとめて読むと、量が多いときにパイプが詰まって止まる）
            let errorLog = ErrorLog()
            errors.fileHandleForReading.readabilityHandler = { handle in
                errorLog.append(handle.availableData)
            }

            let worker = Task.detached(priority: .userInitiated) {
                do {
                    try process.run()
                } catch {
                    continuation.yield(.failed("claude を起動できませんでした: \(error.localizedDescription)"))
                    continuation.finish()
                    return
                }
                input.fileHandleForWriting.write(Data(question.utf8))
                try? input.fileHandleForWriting.close()

                var finished = false
                do {
                    for try await line in output.fileHandleForReading.bytes.lines {
                        for event in ClaudeStreamParser.events(fromLine: line) {
                            if case .step = event {} else { finished = true }
                            continuation.yield(event)
                        }
                    }
                } catch {}
                process.waitUntilExit()
                errors.fileHandleForReading.readabilityHandler = nil
                if !finished, !Task.isCancelled {
                    let message = errorLog.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    continuation.yield(.failed(message.isEmpty ? "claude が結果を返さずに終了しました（終了コード \(process.terminationStatus)）" : message))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in
                worker.cancel()
                if process.isRunning { process.terminate() }
            }
        }
    }
}

/// 子プロセスの標準エラーを溜める（読み取りは別スレッドから届く。長くなりすぎないよう末尾だけ残す）
private final class ErrorLog: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func append(_ chunk: Data) {
        guard !chunk.isEmpty else { return }
        lock.lock()
        data.append(chunk)
        if data.count > 64_000 { data = data.suffix(16_000) }
        lock.unlock()
    }

    var text: String {
        lock.lock()
        defer { lock.unlock() }
        return String(decoding: data, as: UTF8.self)
    }
}

/// `--output-format stream-json` の 1 行ずつを読む
public enum ClaudeStreamParser {
    public static func events(fromLine line: String) -> [AIEvent] {
        guard let data = line.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = object["type"] as? String else { return [] }
        switch type {
        case "assistant":
            guard let message = object["message"] as? [String: Any],
                  let content = message["content"] as? [[String: Any]] else { return [] }
            return content.compactMap { block in
                guard block["type"] as? String == "tool_use", let name = block["name"] as? String else { return nil }
                return describe(tool: name, input: block["input"] as? [String: Any] ?? [:]).map(AIEvent.step)
            }
        case "result":
            let isError = object["is_error"] as? Bool ?? false
            if isError || object["subtype"] as? String != "success" {
                let text = (object["result"] as? String)
                    ?? (object["errors"] as? [String])?.joined(separator: "\n")
                    ?? "AI の処理に失敗しました（\(object["subtype"] as? String ?? "不明")）"
                return [.failed(text)]
            }
            if let structured = object["structured_output"] as? [String: Any] {
                let answer = structured["answer"] as? String ?? ""
                let files = (structured["files"] as? [[String: Any]] ?? []).compactMap { $0["path"] as? String }
                return [.finished(answer: answer, paths: files)]
            }
            return [.finished(answer: object["result"] as? String ?? "", paths: [])]
        default:
            return []
        }
    }

    static func describe(tool: String, input: [String: Any]) -> String? {
        func string(_ key: String) -> String { input[key] as? String ?? "" }
        switch tool {
        case "Glob": return "名前で探す: \(string("pattern"))"
        case "Grep": return "中身を探す: \(string("pattern"))"
        case "Read": return "読む: \((string("file_path") as NSString).lastPathComponent)"
        case "StructuredOutput": return nil
        default: return tool
        }
    }
}

// MARK: - タブでの扱い

extension TabState {
    /// AI に結果が返したパスを、作業フォルダ基準で絶対パスにする
    nonisolated static func resolveAIPath(_ raw: String, in folder: URL) -> URL {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let expanded = (trimmed as NSString).expandingTildeInPath
        let url = expanded.hasPrefix("/")
            ? URL(fileURLWithPath: expanded)
            : folder.appendingPathComponent(expanded)
        return url.standardizedFileURL
    }
}

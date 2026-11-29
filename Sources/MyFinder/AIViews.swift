import AppKit
import MyFinderCore
import SwiftUI

/// claude CLI を一度だけ探して使い回す
@MainActor
enum AIService {
    private static var cached: ClaudeCLI?

    static func finder() async -> any AIFinding {
        if let cached { return cached }
        guard let executable = await Task.detached(operation: { ClaudeCLI.locate() }).value else {
            return UnavailableFinder(message: "claude（Claude Code の CLI）が見つかりません。インストールしてから、ターミナルで claude を起動してログインしてください。")
        }
        let cli = ClaudeCLI(executable: executable)
        cached = cli
        return cli
    }
}

/// CLI が無いときに、理由をそのまま結果として返す
struct UnavailableFinder: AIFinding {
    let message: String

    func ask(_ question: String, in folder: URL) -> AsyncStream<AIEvent> {
        AsyncStream { continuation in
            continuation.yield(.failed(message))
            continuation.finish()
        }
    }
}

/// 検索欄の右のボタン。押すと質問欄が開く（⌘K）
struct AIAskButton: View {
    let tab: TabState
    let paneIndex: Int
    @Environment(AppState.self) private var state
    @Environment(UIModel.self) private var ui
    @State private var showing = false
    @State private var question = ""

    var body: some View {
        Button(action: open) {
            Image(systemName: "sparkles")
                .font(.system(size: 13))
                .foregroundStyle(tab.aiAsk != nil ? Theme.accent : Theme.secondary)
                .frame(width: 30, height: 30)
                .background(RoundedRectangle(cornerRadius: 7).fill(Theme.surface))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.divider, lineWidth: 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("AI に聞いて、このフォルダの下を探してもらう（⌘K）")
        .accessibilityLabel("AI に聞く")
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            AIAskForm(folder: tab.url, question: $question, submit: submit)
        }
        .onChange(of: ui.aiAskRequest?.nonce) { _, _ in
            if ui.aiAskRequest?.pane == paneIndex { open() }
        }
    }

    private func open() {
        state.activatePane(paneIndex)
        question = tab.aiAsk?.question ?? ""
        showing = true
    }

    private func submit() {
        let text = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        showing = false
        let tab = tab
        Task {
            let finder = await AIService.finder()
            tab.askAI(text, using: finder)
        }
    }
}

private struct AIAskForm: View {
    let folder: URL
    @Binding var question: String
    let submit: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(folder.path + " の下を探します")
                .font(Theme.monoSmall)
                .foregroundStyle(Theme.secondary)
                .lineLimit(1)
                .truncationMode(.head)
                .help(folder.path)
            TextField("例: 先月の請求書の PDF / ログイン処理を書いているファイル", text: $question, axis: .vertical)
                .textFieldStyle(.plain)
                .font(Theme.ui)
                .lineLimit(2...6)
                .focused($focused)
                .onSubmit(submit)
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 7).fill(Theme.surface))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.accent, lineWidth: 1))
            HStack {
                Text("Claude Sonnet 5.5（Claude Code のサブスクリプション）が名前と中身を読んで探します。ファイルは変更しません")
                    .font(Theme.uiSmall)
                    .foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button("聞く", action: submit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(14)
        .frame(width: 420)
        .onAppear { focused = true }
    }
}

/// AI に聞いている間・聞いた後に一覧の上に出す帯（質問・途中経過・答え）
struct AIStatusPanel: View {
    let tab: TabState
    let ask: AIAsk
    let paneIndex: Int
    @Environment(UIModel.self) private var ui
    @State private var answerHeight: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .foregroundStyle(Theme.accent)
                Text(ask.question)
                    .font(Theme.ui)
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(ask.question)
                Spacer(minLength: 8)
                if ask.isRunning {
                    ProgressView().controlSize(.small)
                    Text("探しています（\(ask.steps.count) 手目）")
                } else if ask.errorMessage == nil {
                    Text("\(ask.items.count) 件")
                }
                Button {
                    tab.clearAI()
                    ui.requestTableFocus(pane: paneIndex)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.plain)
                .help(ask.isRunning ? "止めて一覧に戻る" : "結果を閉じて一覧に戻る")
                .accessibilityLabel("AI の結果を閉じる")
            }
            if ask.isRunning {
                Text(ask.steps.last ?? "準備しています…")
                    .font(Theme.monoSmall)
                    .lineLimit(1)
                    .truncationMode(.middle)
            } else if let error = ask.errorMessage {
                Text(error + Self.hint(for: error))
                    .foregroundStyle(Theme.danger)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let answer = ask.answer, !answer.isEmpty {
                // 答えの高さに合わせ、長いときだけ 130pt で止めてスクロールさせる
                ScrollView {
                    answerText(answer)
                        .background(GeometryReader { geo in
                            Color.clear.preference(key: AnswerHeightKey.self, value: geo.size.height)
                        })
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: min(max(answerHeight, 16), 130))
                .onPreferenceChange(AnswerHeightKey.self) { answerHeight = $0 }
            }
            if !ask.isRunning, !ask.missing.isEmpty {
                Text("AI が挙げたが見つからなかったもの: \(ask.missing.count) 件")
                    .help(ask.missing.joined(separator: "\n"))
            }
        }
        .font(Theme.uiSmall)
        .foregroundStyle(Theme.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface.opacity(0.5))
    }

    private func answerText(_ answer: String) -> some View {
        Text(Self.markdown(answer))
            .font(Theme.ui)
            .foregroundStyle(Theme.text)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    static func markdown(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }

    static func hint(for error: String) -> String {
        let lower = error.lowercased()
        if lower.contains("login") || lower.contains("logged in") || lower.contains("auth") {
            return "\nターミナルで claude を起動し、/login でログインしてください。"
        }
        return ""
    }
}

private struct AnswerHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

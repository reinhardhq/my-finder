import AppKit
import MyFinderCore
import SwiftUI

/// ペインごとのパス編集状態。パスバー本体と、表の上に重ねる候補一覧の両方から使う
@MainActor
@Observable
final class PathEditor {
    var isEditing = false
    var text = ""
    var completions: [PathCompletion] = []
    var highlighted = 0
    var errorMessage: String?
    /// 値が変わるとテキスト欄にフォーカスを移す
    var focusNonce = 0

    var hasPopup: Bool { isEditing && (!completions.isEmpty || errorMessage != nil) }

    func begin(at url: URL) {
        // パンくずと同じくフルパスで始める（`~` で打ち始めることもできる）
        text = url.path + (url.path == "/" ? "" : "/")
        completions = []
        highlighted = 0
        errorMessage = nil
        isEditing = true
        focusNonce += 1
    }

    func end() {
        isEditing = false
        completions = []
        errorMessage = nil
    }

    func refresh(state: AppState, tab: TabState) {
        completions = state.completions(for: text, in: tab)
        highlighted = 0
        errorMessage = nil
    }

    /// Tab: 選んでいる候補で補完する
    func acceptHighlighted(state: AppState, tab: TabState) {
        guard completions.indices.contains(highlighted) else {
            refresh(state: state, tab: tab)
            return
        }
        text = completions[highlighted].text
        refresh(state: state, tab: tab)
    }

    func moveHighlight(_ delta: Int) {
        guard !completions.isEmpty else { return }
        highlighted = (highlighted + delta + completions.count) % completions.count
    }

    /// Enter: 矢印で候補を選んでいればそれ、打ちかけで存在しなければ先頭候補、それ以外は入力そのもの
    func commit(state: AppState, tab: TabState) -> Bool {
        if highlighted > 0, completions.indices.contains(highlighted) {
            return go(completions[highlighted].text, state: state, tab: tab)
        }
        if case .notFound = state.resolver.resolve(text, relativeTo: tab.url), let first = completions.first {
            return go(first.text, state: state, tab: tab)
        }
        return go(text, state: state, tab: tab)
    }

    func go(_ input: String, state: AppState, tab: TabState) -> Bool {
        if state.go(toInput: input, in: tab) {
            end()
            return true
        }
        completions = []
        if case .notFound(let nearest) = state.resolver.resolve(input, relativeTo: tab.url), let nearest {
            errorMessage = "見つかりません。存在する親: \(PathDisplay.tildePath(nearest))"
        } else {
            errorMessage = "見つかりません"
        }
        NSSound.beep()
        return false
    }
}

/// 通常はパンくず、クリック / ⌘L でフルパスの編集。Tab で補完、Enter で移動
struct PathBarView: View {
    let tab: TabState
    let paneIndex: Int
    let isActivePane: Bool
    @Environment(AppState.self) private var state
    @Environment(UIModel.self) private var ui
    /// パンくず全体の幅（入りきらない時に「«」を出す判断に使う）
    @State private var crumbsWidth: CGFloat = 0

    private var editor: PathEditor { ui.editors[paneIndex] }

    var body: some View {
        HStack(spacing: 0) {
            if editor.isEditing {
                PathTextField(
                    text: Binding(get: { editor.text }, set: { editor.text = $0 }),
                    focusNonce: editor.focusNonce,
                    onChange: { editor.refresh(state: state, tab: tab) },
                    onCommand: handle,
                    onEndEditing: { if editor.isEditing { editor.end() } }
                )
                .padding(.horizontal, 10)
            } else {
                breadcrumbs
            }
            historyMenu
        }
        .frame(height: 30)
        .background(RoundedRectangle(cornerRadius: 7).fill(Theme.surface))
        .overlay(
            RoundedRectangle(cornerRadius: 7)
                .strokeBorder(borderColor, lineWidth: editor.isEditing ? 1.5 : 1)
        )
        .onChange(of: ui.pathEditRequest?.nonce) { _, _ in
            if ui.pathEditRequest?.pane == paneIndex { beginEditing() }
        }
        .onChange(of: tab.id) { _, _ in
            if editor.isEditing { editor.end() }
        }
        // お気に入り・戻るなど、パスバー以外で場所が変わったら打ちかけの編集を閉じて新しい場所を見せる
        // （サイドバーのボタンは押してもフォーカスを奪わないので、入力欄が開いたまま古い文字が残る）
        .onChange(of: tab.url) { _, _ in
            if editor.isEditing { editor.end() }
        }
    }

    private var borderColor: Color {
        if editor.isEditing && editor.errorMessage != nil { return Theme.danger }
        if editor.isEditing { return Theme.accent }
        return isActivePane ? Theme.accent.opacity(0.35) : Theme.divider
    }

    private func handle(_ command: PathTextField.Command) -> Bool {
        switch command {
        case .tab:
            editor.acceptHighlighted(state: state, tab: tab)
        case .up:
            editor.moveHighlight(-1)
        case .down:
            editor.moveHighlight(1)
        case .escape:
            editor.end()
            ui.requestTableFocus(pane: paneIndex)
        case .enter:
            if editor.commit(state: state, tab: tab) { ui.requestTableFocus(pane: paneIndex) }
        }
        return true
    }

    private func beginEditing() {
        state.activatePane(paneIndex)
        editor.begin(at: tab.url)
    }

    // MARK: パンくず

    private var breadcrumbs: some View {
        let crumbs = PathDisplay.crumbs(for: tab.url)
        return GeometryReader { geo in
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(Array(crumbs.enumerated()), id: \.element.id) { i, crumb in
                        if i > 0 {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(Theme.secondary.opacity(0.7))
                        }
                        Button {
                            state.activatePane(paneIndex)
                            tab.navigate(to: crumb.url)
                        } label: {
                            Text(crumb.title)
                                .font(Theme.mono)
                                .foregroundStyle(i == crumbs.count - 1 ? Theme.text : Theme.secondary)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 3)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(CrumbButtonStyle())
                        .help(crumb.url.path)
                        .id(crumb.id)
                    }
                }
                .padding(.horizontal, 6)
                .background(GeometryReader { g in
                    Color.clear.preference(key: CrumbsWidthKey.self, value: g.size.width)
                })
                // パンくずの余白をクリックすると編集に切り替える。
                // ScrollView がクリックを受け取るため、背後ではなく中身を表示幅いっぱいに広げてそこで受ける
                // （パンくずのボタンは子なので、そちらのクリックが優先される）
                .frame(minWidth: geo.size.width, minHeight: geo.size.height, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture { beginEditing() }
            }
            .onAppear { proxy.scrollTo(crumbs.last?.id, anchor: .trailing) }
            .onChange(of: tab.url) { _, _ in
                proxy.scrollTo(PathDisplay.crumbs(for: tab.url).last?.id, anchor: .trailing)
            }
            .onPreferenceChange(CrumbsWidthKey.self) { crumbsWidth = $0 }
            // 入りきらない時は末尾を見せるため先頭が隠れる。相対パスに見えないよう、
            // 左端に「«」を出して隠れた上の階層を選べるようにする（Windows のアドレスバーと同じ）
            .overlay(alignment: .leading) {
                if crumbsWidth > geo.size.width + 0.5 {
                    hiddenAncestorsMenu(crumbs)
                }
            }
        }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func hiddenAncestorsMenu(_ crumbs: [PathDisplay.Crumb]) -> some View {
        Menu {
            ForEach(crumbs.dropLast().reversed()) { crumb in
                Button(crumb.url.path) {
                    state.activatePane(paneIndex)
                    tab.navigate(to: crumb.url)
                }
            }
        } label: {
            Text("«")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.text)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .padding(.leading, 8)
        .padding(.trailing, 14)
        .frame(maxHeight: .infinity)
        .background(
            LinearGradient(
                stops: [.init(color: Theme.surface, location: 0.6), .init(color: Theme.surface.opacity(0), location: 1)],
                startPoint: .leading, endPoint: .trailing
            )
        )
        .help("先頭が隠れています: \(tab.url.path)")
    }

    private var historyMenu: some View {
        Menu {
            if tab.history.canGoBack {
                Section("このタブの履歴") {
                    ForEach(Array(tab.history.backStack.reversed().prefix(12).enumerated()), id: \.offset) { _, url in
                        Button(PathDisplay.tildePath(url)) { tab.navigate(to: url) }
                    }
                }
            }
            Section("最近") {
                ForEach(state.recents.items.prefix(12), id: \.self) { url in
                    Button(PathDisplay.tildePath(url)) { tab.navigate(to: url) }
                }
            }
        } label: {
            Image(systemName: "chevron.down")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Theme.secondary)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .frame(width: 26)
        .help("履歴と最近の場所")
    }
}

/// 表の上に重ねる候補一覧（パスバーの真下に出す）
struct PathSuggestionsView: View {
    let editor: PathEditor
    let tab: TabState
    let paneIndex: Int
    @Environment(AppState.self) private var state
    @Environment(UIModel.self) private var ui

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let errorMessage = editor.errorMessage {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.danger)
                    Text(errorMessage)
                        .foregroundStyle(Theme.text)
                }
                .font(Theme.ui)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
            }
            ForEach(Array(editor.completions.prefix(12).enumerated()), id: \.element.id) { i, c in
                HStack(spacing: 8) {
                    Image(systemName: c.isDirectory ? "folder.fill" : "doc")
                        .font(.system(size: 12))
                        .foregroundStyle(c.isDirectory ? Theme.accent.opacity(0.8) : Theme.secondary)
                    Text(c.text)
                        .font(Theme.mono)
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                        .truncationMode(.head)
                    Spacer(minLength: 12)
                    if i == editor.highlighted {
                        KeyHint(key: "Tab", label: "補完")
                        KeyHint(key: "↵", label: "移動")
                    }
                }
                .font(Theme.uiSmall)
                .foregroundStyle(Theme.secondary)
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 5)
                        .fill(i == editor.highlighted ? Theme.accent.opacity(0.18) : .clear)
                )
                .contentShape(Rectangle())
                .onTapGesture {
                    editor.highlighted = i
                    if editor.go(c.text, state: state, tab: tab) { ui.requestTableFocus(pane: paneIndex) }
                }
            }
            if editor.completions.count > 12 {
                Text("ほか \(editor.completions.count - 12) 件")
                    .font(Theme.uiSmall)
                    .foregroundStyle(Theme.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
            }
        }
        .padding(4)
        .frame(minWidth: 360, maxWidth: 620, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.surfaceHover))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.divider))
        .shadow(color: .black.opacity(0.35), radius: 12, y: 6)
    }
}

/// Tab / ↑↓ / Esc / Enter を確実に受け取るため AppKit の NSTextField を使う
struct PathTextField: NSViewRepresentable {
    enum Command { case tab, up, down, escape, enter }

    @Binding var text: String
    let focusNonce: Int
    let onChange: () -> Void
    let onCommand: (Command) -> Bool
    let onEndEditing: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        field.textColor = NSColor(Theme.text)
        field.placeholderString = "パスを入力（~ や file:// も可）"
        field.usesSingleLineMode = true
        field.cell?.lineBreakMode = .byTruncatingHead
        field.cell?.isScrollable = true
        field.delegate = context.coordinator
        field.stringValue = text
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text {
            if let editor = field.currentEditor() {
                editor.string = text
                editor.selectedRange = NSRange(location: (text as NSString).length, length: 0)
            } else {
                field.stringValue = text
            }
        }
        if context.coordinator.lastFocusNonce != focusNonce {
            context.coordinator.lastFocusNonce = focusNonce
            DispatchQueue.main.async {
                guard let window = field.window else { return }
                // 全体を選択しておく。打てば置き換わり、→ で末尾から続きを打てる（Windows のアドレスバーと同じ）
                window.makeFirstResponder(field)
                field.currentEditor()?.selectAll(nil)
            }
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: PathTextField
        var lastFocusNonce = -1

        init(_ parent: PathTextField) {
            self.parent = parent
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            parent.text = field.stringValue
            parent.onChange()
        }

        func controlTextDidEndEditing(_ obj: Notification) {
            parent.onEndEditing()
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertTab(_:)): return parent.onCommand(.tab)
            case #selector(NSResponder.moveUp(_:)): return parent.onCommand(.up)
            case #selector(NSResponder.moveDown(_:)): return parent.onCommand(.down)
            case #selector(NSResponder.cancelOperation(_:)): return parent.onCommand(.escape)
            case #selector(NSResponder.insertNewline(_:)): return parent.onCommand(.enter)
            default: return false
            }
        }
    }
}

struct CrumbButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: 4)
                    .fill(configuration.isPressed ? Theme.surfaceHover : .clear)
            )
    }
}

private struct CrumbsWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

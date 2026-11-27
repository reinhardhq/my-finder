import AppKit
import MyFinderCore
import SwiftUI

enum SearchLocation {
    /// 検索したフォルダから見た、項目の親フォルダの相対パス（直下なら空）
    static func relativeFolder(of item: URL, under root: URL) -> String {
        let parent = item.deletingLastPathComponent().path
        let base = root.path
        guard parent != base else { return "" }
        let prefix = base == "/" ? "/" : base + "/"
        return parent.hasPrefix(prefix) ? String(parent.dropFirst(prefix.count)) : parent
    }
}

/// パスバーの右の検索欄。打つと少し待ってから、開いているフォルダの下を探す
struct SearchField: View {
    let tab: TabState
    let paneIndex: Int
    @Environment(AppState.self) private var state
    @Environment(UIModel.self) private var ui
    @State private var text: String
    @State private var pending: Task<Void, Never>?
    @FocusState private var focused: Bool

    init(tab: TabState, paneIndex: Int) {
        self.tab = tab
        self.paneIndex = paneIndex
        _text = State(initialValue: tab.searchQuery?.text ?? "")
    }

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11))
                .foregroundStyle(focused || tab.isSearchActive ? Theme.accent : Theme.secondary)
            TextField("", text: $text, prompt: Text("フォルダ内を検索").foregroundStyle(Theme.secondary))
                .textFieldStyle(.plain)
                .font(Theme.ui)
                .focused($focused)
                .onSubmit(submit)
                .onExitCommand(perform: cancel)
            if !text.isEmpty {
                Button(action: cancel) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.secondary)
                }
                .buttonStyle(.plain)
                .help("検索をやめる（Esc）")
            }
        }
        .padding(.horizontal, 8)
        // パスバー（フルパス）を広く見せたいので、使っていない間は細くしておく
        .frame(width: isInUse ? 220 : 150, height: 30)
        .animation(.easeOut(duration: 0.15), value: isInUse)
        .background(RoundedRectangle(cornerRadius: 7).fill(Theme.surface))
        .overlay(
            RoundedRectangle(cornerRadius: 7)
                .strokeBorder(focused ? Theme.accent : Theme.divider, lineWidth: focused ? 1.5 : 1)
        )
        .help("開いているフォルダとその下のサブフォルダを名前で探す（⌘F）")
        .onChange(of: text) { _, newValue in schedule(newValue) }
        .onChange(of: focused) { _, isFocused in
            if isFocused { state.activatePane(paneIndex) }
        }
        .onChange(of: ui.searchFocusRequest?.nonce) { _, _ in
            if ui.searchFocusRequest?.pane == paneIndex { focused = true }
        }
        // 別の場所へ移る・帯の × で検索をやめたら欄も空にする
        .onChange(of: tab.isSearchActive) { _, active in
            if !active, pending == nil { text = "" }
        }
    }

    private var kind: SearchKind { tab.searchQuery?.kind ?? .all }

    private var isInUse: Bool { focused || tab.isSearchActive || !text.isEmpty }

    /// 打つたびに探し直さないよう、少し待ってから探す
    private func schedule(_ value: String) {
        pending?.cancel()
        pending = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            pending = nil
            if value != tab.searchQuery?.text { tab.search(value, kind: kind) }
        }
    }

    /// Enter: すぐに探し、一覧に移って先頭を選ぶ
    private func submit() {
        pending?.cancel()
        pending = nil
        if text != tab.searchQuery?.text { tab.search(text, kind: kind) }
        guard tab.isSearchActive else { return }
        ui.requestTableFocus(pane: paneIndex)
        Task {
            // 結果が届くのを少し待ってから先頭を選ぶ
            for _ in 0..<20 where tab.searchResults.isEmpty && tab.isSearching {
                try? await Task.sleep(for: .milliseconds(50))
            }
            if tab.selection.isEmpty, let first = tab.searchResults.first {
                tab.selection = [first.url]
            }
        }
    }

    /// Esc / ×: 検索をやめて一覧に戻る
    private func cancel() {
        pending?.cancel()
        pending = nil
        text = ""
        tab.clearSearch()
        ui.requestTableFocus(pane: paneIndex)
    }
}

/// 検索中に一覧の上に出す帯（範囲・種類・件数）
struct SearchStatusBar: View {
    let tab: TabState
    let paneIndex: Int
    @Environment(UIModel.self) private var ui

    var body: some View {
        HStack(spacing: 10) {
            Text(tab.url.path + " 以下")
                .font(Theme.monoSmall)
                .foregroundStyle(Theme.secondary)
                .lineLimit(1)
                .truncationMode(.head)
                .help(tab.url.path)
            Picker("種類", selection: Binding(
                get: { tab.searchQuery?.kind ?? .all },
                set: { kind in tab.search(tab.searchQuery?.text ?? "", kind: kind) }
            )) {
                Text("すべて").tag(SearchKind.all)
                Text("ファイル").tag(SearchKind.files)
                Text("フォルダ").tag(SearchKind.folders)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .fixedSize()
            Spacer(minLength: 8)
            if tab.isSearching {
                ProgressView().controlSize(.small)
                Text("\(tab.searchResults.count) 件（\(tab.searchScanned.formatted()) 項目を確認）")
            } else if tab.searchTruncated {
                Text("\(tab.searchResults.count.formatted()) 件で打ち切り。語を足して絞り込んでください")
                    .foregroundStyle(Theme.danger)
            } else {
                Text("\(tab.searchResults.count.formatted()) 件")
            }
            Button {
                tab.clearSearch()
                ui.requestTableFocus(pane: paneIndex)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.secondary)
            .help("検索をやめる（Esc）")
        }
        .font(Theme.uiSmall)
        .foregroundStyle(Theme.secondary)
        .padding(.horizontal, 12)
        .frame(height: 30)
        .background(Theme.surface.opacity(0.5))
    }
}

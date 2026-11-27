import AppKit
import MyFinderCore
import SwiftUI

struct FinderCommands: Commands {
    let state: AppState
    let ui: UIModel

    private var tab: TabState { state.activeTab }

    private func setDefaultFileViewer(_ enabled: Bool) {
        DefaultFileViewer.setEnabled(enabled)
        ui.isDefaultFileViewer = DefaultFileViewer.isEnabled
    }

    var body: some Commands {
        CommandGroup(after: .appSettings) {
            if ui.isDefaultFileViewer {
                Button("「Finder で表示」を Finder に戻す") { setDefaultFileViewer(false) }
            } else {
                Button("他のアプリの「Finder で表示」を MyFinder で開く") { setDefaultFileViewer(true) }
                    .disabled(!DefaultFileViewer.isAvailable)
            }
        }

        CommandGroup(replacing: .newItem) {
            Button("新規タブ") { state.newTab() }
                .keyboardShortcut("t")
            Button("タブを閉じる") { state.closeActiveTab() }
                .keyboardShortcut("w")
            Button("閉じたタブを開き直す") { state.reopenClosedTab() }
                .keyboardShortcut("t", modifiers: [.command, .shift])
            Divider()
            Button("新規フォルダ") {
                if let url = state.createFolder() { ui.beginRename(url) }
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])
            Button("複製") { state.duplicateSelection() }
                .keyboardShortcut("d")
            Button("名前を変更") {
                if let item = tab.selectedItems.first { ui.beginRename(item.url) }
            }
            .keyboardShortcut(functionKey(NSF2FunctionKey), modifiers: [])
            Button("ゴミ箱に入れる") {
                if Workspace.forwardToTextIfEditing(#selector(NSResponder.deleteToBeginningOfLine(_:))) { return }
                state.trashSelection()
            }
            .keyboardShortcut(.delete)
            Divider()
            Button("Quick Look") { QuickLookController.shared.toggle(tab.selectedItems.map(\.url)) }
                .keyboardShortcut("y")
            Button("ターミナルで開く") { Workspace.openInTerminal(tab.url) }
                .keyboardShortcut("t", modifiers: [.command, .option])
            Button("Finder で表示") {
                let urls = tab.selectedItems.map(\.url)
                Workspace.revealInFinder(urls.isEmpty ? [tab.url] : urls)
            }
            .keyboardShortcut("r", modifiers: [.command, .option])
        }

        CommandGroup(replacing: .pasteboard) {
            Button("カット") {
                if Workspace.forwardToTextIfEditing(#selector(NSText.cut(_:))) { return }
                state.cutSelection()
            }
            .keyboardShortcut("x")
            Button("コピー") {
                if Workspace.forwardToTextIfEditing(#selector(NSText.copy(_:))) { return }
                state.copySelection()
            }
            .keyboardShortcut("c")
            Button("ペースト") {
                if Workspace.forwardToTextIfEditing(#selector(NSText.paste(_:))) { return }
                state.paste()
            }
            .keyboardShortcut("v")
            Button("すべてを選択") {
                if Workspace.forwardToTextIfEditing(#selector(NSText.selectAll(_:))) { return }
                tab.selection = Set(tab.displayedItems.map(\.url))
            }
            .keyboardShortcut("a")
            Divider()
            Button("パスをコピー") { state.copyPath(style: .full) }
                .keyboardShortcut("c", modifiers: [.command, .option])
            Button("パスを ~ 表記でコピー") { state.copyPath(style: .tilde) }
                .keyboardShortcut("c", modifiers: [.command, .option, .shift])
            Button("名前をコピー") { state.copyPath(style: .name) }
            Divider()
            Button("反対側のペインへコピー") { state.transferSelectionToOtherPane(move: false) }
                .keyboardShortcut(functionKey(NSF5FunctionKey), modifiers: [])
            Button("反対側のペインへ移動") { state.transferSelectionToOtherPane(move: true) }
                .keyboardShortcut(functionKey(NSF6FunctionKey), modifiers: [])
        }

        CommandGroup(replacing: .textEditing) {
            Button("このフォルダ内を検索") { ui.requestSearchFocus(pane: state.activePaneIndex) }
                .keyboardShortcut("f")
            Button("AI に聞いて探す") { ui.requestAIAsk(pane: state.activePaneIndex) }
                .keyboardShortcut("k")
        }

        CommandMenu("移動") {
            Button("パスを入力") { ui.requestPathEdit(pane: state.activePaneIndex) }
                .keyboardShortcut("l")
            Button("フォルダへ移動…") { ui.requestPathEdit(pane: state.activePaneIndex) }
                .keyboardShortcut("g", modifiers: [.command, .shift])
            Divider()
            Button("戻る") { tab.goBack() }
                .keyboardShortcut("[")
            Button("進む") { tab.goForward() }
                .keyboardShortcut("]")
            Button("上の階層へ") {
                if Workspace.forwardToTextIfEditing(#selector(NSResponder.moveToBeginningOfDocument(_:))) { return }
                tab.goUp()
            }
                .keyboardShortcut(.upArrow)
            Button("開く") {
                if Workspace.forwardToTextIfEditing(#selector(NSResponder.moveToEndOfDocument(_:))) { return }
                openSelection()
            }
                .keyboardShortcut(.downArrow)
            Divider()
            Button("ホーム") { tab.navigate(to: FileManager.default.homeDirectoryForCurrentUser) }
                .keyboardShortcut("h", modifiers: [.command, .shift])
            Button("デスクトップ") {
                tab.navigate(to: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop"))
            }
            .keyboardShortcut("d", modifiers: [.command, .shift])
            Button("ダウンロード") {
                tab.navigate(to: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads"))
            }
            .keyboardShortcut("l", modifiers: [.command, .option])
        }

        CommandGroup(after: .toolbar) {
            // メニューは状態の変化で作り直されないので、表示名は固定にする
            Button("隠しファイルの表示を切り替え") {
                state.setShowHidden(!state.showHidden)
            }
            .keyboardShortcut(".", modifiers: [.command, .shift])
            Button("1 ペイン / 2 ペインを切り替え") { state.toggleDualPane() }
                .keyboardShortcut("\\")
            Button("ペインを切り替え") {
                state.switchPane()
                ui.requestTableFocus(pane: state.activePaneIndex)
            }
            Divider()
            Button("次のタブ") { state.activePane.selectNext() }
                .keyboardShortcut("]", modifiers: [.command, .shift])
            Button("前のタブ") { state.activePane.selectPrevious() }
                .keyboardShortcut("[", modifiers: [.command, .shift])
            Button("再読み込み") { tab.reload() }
                .keyboardShortcut("r")
            Divider()
        }
    }

    private func openSelection() {
        let items = tab.selectedItems
        if items.count == 1, items[0].isDirectory {
            tab.navigate(to: items[0].url)
        } else {
            items.forEach { Workspace.open($0.url) }
        }
    }
}

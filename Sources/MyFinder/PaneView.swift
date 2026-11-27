import AppKit
import MyFinderCore
import SwiftUI

struct PaneView: View {
    let index: Int
    @Environment(AppState.self) private var state
    @Environment(UIModel.self) private var ui

    var body: some View {
        let pane = state.panes[index]
        let tab = pane.activeTab
        let isActive = state.activePaneIndex == index
        VStack(spacing: 0) {
            TabStripView(pane: pane, paneIndex: index, isActivePane: isActive)
            HStack(spacing: 6) {
                NavButton(systemImage: "chevron.left", help: "戻る ⌘[", enabled: tab.history.canGoBack) {
                    state.activatePane(index); tab.goBack()
                }
                NavButton(systemImage: "chevron.right", help: "進む ⌘]", enabled: tab.history.canGoForward) {
                    state.activatePane(index); tab.goForward()
                }
                NavButton(systemImage: "arrow.up", help: "上の階層へ ⌘↑", enabled: tab.canGoUp) {
                    state.activatePane(index); tab.goUp()
                }
                PathBarView(tab: tab, paneIndex: index, isActivePane: isActive)
                CopyPathButton(url: tab.url)
                SearchField(tab: tab, paneIndex: index)
                    .id(tab.id)
                AIAskButton(tab: tab, paneIndex: index)
                    .id(tab.id)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            if let ask = tab.aiAsk {
                Rectangle().fill(Theme.divider).frame(height: 1)
                AIStatusPanel(tab: tab, ask: ask, paneIndex: index)
            } else if tab.isSearchActive {
                Rectangle().fill(Theme.divider).frame(height: 1)
                SearchStatusBar(tab: tab, paneIndex: index)
            }
            Rectangle().fill(Theme.divider).frame(height: 1)
            FileListView(tab: tab, paneIndex: index, isActivePane: isActive)
                .id(tab.id)
                // 候補一覧は表そのものに重ねる（パスバー側に重ねると表の裏に隠れる）
                .overlay(alignment: .topLeading) {
                    if ui.editors[index].hasPopup {
                        PathSuggestionsView(editor: ui.editors[index], tab: tab, paneIndex: index)
                            .padding(.leading, 104)
                            .padding(.trailing, 44)
                            .padding(.top, 2)
                    }
                }
        }
        .background(Theme.background)
    }
}

struct NavButton: View {
    let systemImage: String
    let help: String
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 12, weight: .medium))
                .frame(width: 26, height: 26)
                .background(RoundedRectangle(cornerRadius: 6).fill(Theme.surface))
                .foregroundStyle(enabled ? Theme.text : Theme.secondary.opacity(0.5))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .help(help)
    }
}

struct CopyPathButton: View {
    let url: URL
    @Environment(AppState.self) private var state
    @State private var copied = false

    var body: some View {
        Button {
            state.copyPath(of: [url], style: .full)
            flash()
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(.system(size: 12))
                .frame(width: 26, height: 26)
                .background(RoundedRectangle(cornerRadius: 6).fill(Theme.surface))
                .foregroundStyle(copied ? Theme.accent : Theme.text)
        }
        .buttonStyle(.plain)
        .help("フルパスをコピー（右クリックで他の形式）")
        .contextMenu {
            Button("フルパス") { state.copyPath(of: [url], style: .full); flash() }
            Button("~ 表記") { state.copyPath(of: [url], style: .tilde); flash() }
            Button("名前のみ") { state.copyPath(of: [url], style: .name); flash() }
            Button("親フォルダ") { state.copyPath(of: [url], style: .parent); flash() }
        }
    }

    private func flash() {
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(1.2))
            copied = false
        }
    }
}

struct TabStripView: View {
    let pane: PaneState
    let paneIndex: Int
    let isActivePane: Bool
    @Environment(AppState.self) private var state

    /// 右ペインのタブ列の右端に「右ペインを閉じる」、1 ペインの時は左ペインの右端に「右ペインを開く」を出す
    @ViewBuilder
    private var paneToggleButton: some View {
        if paneIndex == 1 || !state.isDualPane {
            let closing = paneIndex == 1
            Rectangle().fill(Theme.divider).frame(width: 1, height: 18)
            Button {
                state.toggleDualPane()
            } label: {
                Image(systemName: closing ? "xmark.rectangle" : "rectangle.split.2x1")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.secondary)
                    .frame(width: 34, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(closing ? "右ペインを閉じる（⌘\\）" : "右ペインを開く（⌘\\）")
            .accessibilityLabel(closing ? "右ペインを閉じる" : "右ペインを開く")
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    ForEach(pane.tabs) { tab in
                        TabChip(
                            title: tab.title,
                            fullPath: tab.url.path,
                            isSelected: tab.id == pane.activeTabID,
                            showAccent: isActivePane && tab.id == pane.activeTabID,
                            canClose: pane.tabs.count > 1,
                            onSelect: {
                                state.activatePane(paneIndex)
                                pane.select(tab.id)
                            },
                            onClose: { pane.close(tab.id) }
                        )
                        .contextMenu {
                            Button("タブを複製") {
                                state.activatePane(paneIndex)
                                pane.newTab(at: tab.url, showHidden: state.showHidden)
                            }
                            Button("パスをコピー") { state.copyPath(of: [tab.url], style: .full) }
                            Button("閉じる") { pane.close(tab.id) }
                                .disabled(pane.tabs.count <= 1)
                        }
                    }
                }
            }
            Button {
                state.activatePane(paneIndex)
                state.newTab()
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.secondary)
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("新規タブ ⌘T")
            Spacer(minLength: 0)
            paneToggleButton
        }
        .frame(height: 34)
        .background(Theme.sidebar)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.divider).frame(height: 1)
        }
    }
}

struct TabChip: View {
    let title: String
    let fullPath: String
    let isSelected: Bool
    let showAccent: Bool
    let canClose: Bool
    let onSelect: () -> Void
    let onClose: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "folder.fill")
                .font(.system(size: 11))
                .foregroundStyle(isSelected ? Theme.accent.opacity(showAccent ? 1 : 0.5) : Theme.secondary)
            Text(title)
                .font(Theme.ui)
                .lineLimit(1)
                .foregroundStyle(isSelected ? Theme.text : Theme.secondary)
            if canClose {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Theme.secondary)
                        .frame(width: 16, height: 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .opacity(isSelected || hovering ? 1 : 0)
                .help("タブを閉じる ⌘W")
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, canClose ? 6 : 12)
        .frame(height: 34)
        .frame(maxWidth: 200)
        .background(isSelected ? Theme.background : (hovering ? Theme.surface.opacity(0.6) : .clear))
        .overlay(alignment: .bottom) {
            if showAccent {
                Rectangle().fill(Theme.accent).frame(height: 2)
            }
        }
        .overlay(alignment: .trailing) {
            Rectangle().fill(Theme.divider).frame(width: 1, height: 16)
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .onHover { hovering = $0 }
        .help(fullPath)
        // アクセシビリティ操作（押す）でもタブを選べるようにする
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { onSelect() }
    }
}

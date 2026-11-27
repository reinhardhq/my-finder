import AppKit
import MyFinderCore
import SwiftUI

struct ContentView: View {
    @Environment(AppState.self) private var state
    @Environment(UIModel.self) private var ui
    @AppStorage("sidebarWidth") private var sidebarWidth = SidebarWidth.default

    var body: some View {
        HStack(spacing: 0) {
            SidebarView()
                .frame(width: SidebarWidth.clamp(sidebarWidth))
            SidebarResizeHandle(width: $sidebarWidth)
            VStack(spacing: 0) {
                PaneSplitView(isDual: state.isDualPane) {
                    PaneView(index: 0)
                } second: {
                    PaneView(index: 1)
                }
                Rectangle().fill(Theme.divider).frame(height: 1)
                StatusBarView()
            }
        }
        .background(Theme.background)
        .preferredColorScheme(.dark)
        .tint(Theme.accent)
        .navigationTitle(state.activeTab.url.path)
        .alert(
            "エラー",
            isPresented: Binding(
                get: { state.errorMessage != nil },
                set: { if !$0 { state.errorMessage = nil } }
            )
        ) {
            Button("OK") { state.errorMessage = nil }
        } message: {
            Text(state.errorMessage ?? "")
        }
        .sheet(item: Binding(
            get: { ui.renameTarget.map(RenameRequest.init) },
            set: { ui.renameTarget = $0?.url }
        )) { request in
            RenameSheet(url: request.url) { newName in
                if let newName { state.rename(request.url, to: newName) }
                ui.renameTarget = nil
                ui.requestTableFocus(pane: state.activePaneIndex)
            }
        }
        .onChange(of: state.makeSession()) { _, _ in
            scheduleSave()
        }
    }

    @State private var saveTask: Task<Void, Never>?

    private func scheduleSave() {
        saveTask?.cancel()
        let state = state
        saveTask = Task {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            SessionStore.save(state)
        }
    }
}

struct RenameRequest: Identifiable {
    var id: URL { url }
    let url: URL
}

/// 名前変更。開いた時点で元の名前を入れ、拡張子より前を選択しておく（Finder と同じ）
struct RenameSheet: View {
    let url: URL
    let onFinish: (String?) -> Void
    @State private var name: String

    init(url: URL, onFinish: @escaping (String?) -> Void) {
        self.url = url
        self.onFinish = onFinish
        _name = State(initialValue: url.lastPathComponent)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("名前を変更")
                .font(.headline)
            RenameField(text: $name, onSubmit: { onFinish(name) })
                .frame(width: 320, height: 24)
            HStack {
                Spacer()
                Button("キャンセル", role: .cancel) { onFinish(nil) }
                    .keyboardShortcut(.cancelAction)
                Button("変更") { onFinish(name) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
    }
}

struct RenameField: NSViewRepresentable {
    @Binding var text: String
    let onSubmit: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(string: text)
        field.delegate = context.coordinator
        field.font = .systemFont(ofSize: 13)
        DispatchQueue.main.async {
            field.window?.makeFirstResponder(field)
            let ns = field.stringValue as NSString
            let ext = ns.pathExtension
            let length = ext.isEmpty || ns.length == ext.count + 1 ? ns.length : ns.length - ext.count - 1
            field.currentEditor()?.selectedRange = NSRange(location: 0, length: length)
        }
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: RenameField
        init(_ parent: RenameField) { self.parent = parent }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            parent.text = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            if selector == #selector(NSResponder.insertNewline(_:)) {
                parent.onSubmit()
                return true
            }
            return false
        }
    }
}

enum SidebarWidth {
    static let `default`: Double = 208
    static let range: ClosedRange<Double> = 150...420
    static func clamp(_ w: Double) -> Double { min(max(w, range.lowerBound), range.upperBound) }
}

/// サイドバーと一覧の境目。ドラッグで幅を変え、ダブルクリックで既定の幅に戻す
struct SidebarResizeHandle: View {
    @Binding var width: Double
    @State private var dragStart: Double?

    var body: some View {
        Rectangle()
            .fill(Theme.divider)
            .frame(width: 1)
            .overlay(
                Color.clear
                    .frame(width: 8)
                    .contentShape(Rectangle())
                    .onHover { inside in
                        if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { value in
                                if dragStart == nil { dragStart = SidebarWidth.clamp(width) }
                                width = SidebarWidth.clamp((dragStart ?? width) + value.translation.width)
                            }
                            .onEnded { _ in dragStart = nil }
                    )
                    .onTapGesture(count: 2) { width = SidebarWidth.default }
            )
            .help("ドラッグでサイドバーの幅を変更（ダブルクリックで元の幅）")
    }
}

/// 左右のペイン。比率を自分で持ち、2 ペインに戻した時も半々から始める
struct PaneSplitView<First: View, Second: View>: View {
    let isDual: Bool
    @ViewBuilder let first: First
    @ViewBuilder let second: Second
    @State private var ratio: CGFloat = 0.5
    @State private var dragStart: CGFloat?
    private let minWidth: CGFloat = 320

    var body: some View {
        GeometryReader { geo in
            let total = geo.size.width
            let leftWidth = isDual ? clampedLeft(total: total) : total
            HStack(spacing: 0) {
                first.frame(width: leftWidth)
                if isDual {
                    Rectangle()
                        .fill(Theme.divider)
                        .frame(width: 1)
                        .overlay(
                            Color.clear
                                .frame(width: 8)
                                .contentShape(Rectangle())
                                .onHover { inside in
                                    if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
                                }
                                .gesture(
                                    DragGesture(minimumDistance: 1)
                                        .onChanged { value in
                                            let start = dragStart ?? ratio
                                            if dragStart == nil { dragStart = ratio }
                                            ratio = start + value.translation.width / max(total, 1)
                                        }
                                        .onEnded { _ in
                                            ratio = clampedLeft(total: total) / max(total, 1)
                                            dragStart = nil
                                        }
                                )
                                .onTapGesture(count: 2) { ratio = 0.5 }
                        )
                    second.frame(width: max(total - leftWidth - 1, 0))
                }
            }
        }
    }

    private func clampedLeft(total: CGFloat) -> CGFloat {
        guard total > minWidth * 2 else { return (total - 1) / 2 }
        return min(max(total * ratio, minWidth), total - minWidth - 1)
    }
}

struct StatusBarView: View {
    @Environment(AppState.self) private var state
    @State private var freeSpace: Int64?

    var body: some View {
        let tab = state.activeTab
        let selected = tab.selectedItems
        let selectedSize = selected.compactMap(\.size).reduce(0, +)
        HStack(spacing: 16) {
            if let ask = tab.aiAsk {
                Text(ask.isRunning ? "AI が探しています" : "AI が \(ask.items.count) 件挙げました")
            } else if tab.isSearchActive {
                Text("\(tab.searchResults.count) 件見つかりました" + (tab.isSearching ? "（検索中）" : ""))
            } else {
                Text("\(tab.items.count) 項目")
            }
            if !selected.isEmpty {
                Text("\(selected.count) 選択" + (selectedSize > 0 ? "  \(Formatters.size(selectedSize))" : ""))
            }
            if let freeSpace {
                Text("空き \(Formatters.size(freeSpace))")
            }
            Spacer()
            KeyHint(key: "⌘T", label: "新規タブ")
            KeyHint(key: "⌘L", label: "パス入力")
            KeyHint(key: "Tab", label: "ペイン切替")
            KeyHint(key: "⌥⌘C", label: "パスをコピー")
        }
        .font(Theme.uiSmall)
        .foregroundStyle(Theme.secondary)
        .padding(.horizontal, 14)
        .frame(height: 30)
        .background(Theme.background)
        .task(id: tab.url) {
            freeSpace = state.availableCapacity()
        }
    }
}

struct KeyHint: View {
    let key: String
    let label: String

    var body: some View {
        HStack(spacing: 5) {
            Text(key)
                .font(Theme.monoSmall)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(RoundedRectangle(cornerRadius: 4).fill(Theme.surface))
            Text(label)
        }
    }
}

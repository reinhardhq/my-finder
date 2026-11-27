import AppKit
import MyFinderCore
import Observation
import QuickLookUI
import SwiftUI
import UniformTypeIdentifiers

enum Theme {
    static let background = Color(red: 0.106, green: 0.114, blue: 0.129)      // #1B1D21
    static let sidebar = Color(red: 0.090, green: 0.098, blue: 0.110)         // #17191C
    static let surface = Color(red: 0.145, green: 0.157, blue: 0.176)         // #25282D
    static let surfaceHover = Color(red: 0.180, green: 0.192, blue: 0.212)
    static let divider = Color(red: 0.180, green: 0.196, blue: 0.220)         // #2E3238
    static let text = Color(red: 0.902, green: 0.910, blue: 0.922)
    static let secondary = Color(red: 0.565, green: 0.592, blue: 0.627)
    static let accent = Color(red: 0.373, green: 0.886, blue: 0.706)          // ミント
    static let danger = Color(red: 0.937, green: 0.412, blue: 0.412)
    static let selection = Color(red: 0.373, green: 0.886, blue: 0.706).opacity(0.16)
    static let selectionInactive = Color.white.opacity(0.07)

    static let ui = Font.system(size: 13)
    /// 一覧とサイドバーの本文（デザイン案に合わせて少し大きめ）
    static let list = Font.system(size: 14)
    static let uiSmall = Font.system(size: 11)
    static let mono = Font.system(size: 13, design: .monospaced)
    static let monoSmall = Font.system(size: 11, design: .monospaced)
}

/// 画面だけで使う状態（どのペインのパスバーを編集するか等）
@MainActor
@Observable
final class UIModel {
    /// 編集を始めたいペイン。値が変わるたびに反応させるため nonce を持つ
    var pathEditRequest: (pane: Int, nonce: Int)?
    var focusTableRequest: (pane: Int, nonce: Int)?
    var searchFocusRequest: (pane: Int, nonce: Int)?
    var aiAskRequest: (pane: Int, nonce: Int)?
    /// ペインごとのパス編集状態
    let editors = [PathEditor(), PathEditor()]
    var renameTarget: URL?
    /// Finder の代わりにフォルダを開く既定のアプリになっているか
    var isDefaultFileViewer = false
    private var nonce = 0

    func requestPathEdit(pane: Int) {
        nonce += 1
        pathEditRequest = (pane, nonce)
    }

    func requestTableFocus(pane: Int) {
        nonce += 1
        focusTableRequest = (pane, nonce)
    }

    func requestSearchFocus(pane: Int) {
        nonce += 1
        searchFocusRequest = (pane, nonce)
    }

    func requestAIAsk(pane: Int) {
        nonce += 1
        aiAskRequest = (pane, nonce)
    }

    func beginRename(_ url: URL) {
        renameTarget = url
    }
}

final class SystemPasteboard: PasteboardProviding {
    private let pb = NSPasteboard.general
    var changeCount: Int { pb.changeCount }

    func writeFileURLs(_ urls: [URL]) {
        pb.clearContents()
        pb.writeObjects(urls.map { $0 as NSURL })
    }

    func readFileURLs() -> [URL] {
        let objs = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        return (objs as? [URL]) ?? []
    }

    func writeString(_ string: String) {
        pb.clearContents()
        pb.setString(string, forType: .string)
    }
}

/// アイコンは種類ごとにキャッシュ（ファイルごとに作るとメモリが膨らむ）
@MainActor
enum IconCache {
    private static var byType: [String: NSImage] = [:]
    private static let byPath = NSCache<NSString, NSImage>()
    private static let folder: NSImage = NSWorkspace.shared.icon(for: .folder)
    private static let generic: NSImage = NSWorkspace.shared.icon(for: .data)

    static func icon(for item: FileItem) -> NSImage {
        if item.isDirectory { return folder }
        if item.isPackage {
            byPath.countLimit = 300
            let key = item.url.path as NSString
            if let hit = byPath.object(forKey: key) { return hit }
            let img = NSWorkspace.shared.icon(forFile: item.url.path)
            byPath.setObject(img, forKey: key)
            return img
        }
        guard let id = item.contentTypeIdentifier else { return generic }
        if let hit = byType[id] { return hit }
        let img = UTType(id).map { NSWorkspace.shared.icon(for: $0) } ?? generic
        if byType.count > 1000 { byType.removeAll() }
        byType[id] = img
        return img
    }

    static func icon(forPath path: String) -> NSImage {
        let key = path as NSString
        if let hit = byPath.object(forKey: key) { return hit }
        let img = NSWorkspace.shared.icon(forFile: path)
        byPath.setObject(img, forKey: key)
        return img
    }
}

/// Space で開く Quick Look
@MainActor
final class QuickLookController: NSObject, QLPreviewPanelDataSource {
    static let shared = QuickLookController()
    private var urls: [URL] = []

    func toggle(_ urls: [URL]) {
        guard let panel = QLPreviewPanel.shared() else { return }
        if panel.isVisible {
            panel.orderOut(nil)
            return
        }
        guard !urls.isEmpty else { return }
        self.urls = urls
        panel.dataSource = self
        panel.reloadData()
        panel.makeKeyAndOrderFront(nil)
    }

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated { urls.count }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        MainActor.assumeIsolated { urls[index] as NSURL }
    }
}

enum Workspace {
    static func open(_ url: URL) {
        NSWorkspace.shared.open(url)
    }

    static func revealInFinder(_ urls: [URL]) {
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    static func openInTerminal(_ directory: URL) {
        guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else { return }
        NSWorkspace.shared.open([directory], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
    }

    /// 文字入力中（パスバー編集中など）か
    static var isEditingText: Bool {
        NSApp.keyWindow?.firstResponder is NSText
    }

    /// 文字入力中は標準の編集操作をそのまま流す
    static func forwardToTextIfEditing(_ selector: Selector) -> Bool {
        guard isEditingText else { return false }
        NSApp.sendAction(selector, to: nil, from: nil)
        return true
    }
}

extension FileItem {
    var sortSize: Int64 { size ?? -1 }
    var sortDate: Date { modified ?? .distantPast }
}

func functionKey(_ code: Int) -> KeyEquivalent {
    KeyEquivalent(Character(UnicodeScalar(UInt16(code))!))
}

extension FavoriteColor {
    var title: String {
        switch self {
        case .blue: "青"
        case .red: "赤"
        case .orange: "オレンジ"
        case .yellow: "黄"
        case .green: "緑"
        case .purple: "紫"
        case .gray: "グレー"
        }
    }

    var nsColor: NSColor {
        switch self {
        case .blue: .systemBlue
        case .red: .systemRed
        case .orange: .systemOrange
        case .yellow: .systemYellow
        case .green: .systemGreen
        case .purple: .systemPurple
        case .gray: .systemGray
        }
    }

    var color: Color { Color(nsColor: nsColor) }

    /// メニュー用の色付きの丸。メニューは画像を単色に塗り替えるため、テンプレートでない画像にする
    var swatch: NSImage {
        let image = NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
            self.nsColor.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
            return true
        }
        image.isTemplate = false
        return image
    }
}

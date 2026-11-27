import Foundation
@testable import MyFinderCore

/// テストごとに使い捨ての作業フォルダを作る
final class TempDir {
    let url: URL

    init(_ name: String = #function) {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("myfinder-tests", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try! FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        // /var → /private/var のようなシンボリックリンクを解いておく
        url = base.resolvingSymlinksInPath().standardizedFileURL
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
    }

    @discardableResult
    func dir(_ path: String) -> URL {
        let u = url.appendingPathComponent(path, isDirectory: true)
        try! FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    @discardableResult
    func file(_ path: String, bytes: Int = 1, modified: Date? = nil) -> URL {
        let u = url.appendingPathComponent(path)
        try! FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! Data(repeating: 0x61, count: bytes).write(to: u)
        if let modified {
            try! FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: u.path)
        }
        return u
    }

    func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: url.appendingPathComponent(path).path)
    }
}

/// 実際のゴミ箱を汚さないよう、ゴミ箱への移動を削除に置き換える
final class NoTrashFileManager: FileManager, @unchecked Sendable {
    private(set) var trashed: [URL] = []

    override func trashItem(at url: URL, resultingItemURL outResultingURL: AutoreleasingUnsafeMutablePointer<NSURL?>?) throws {
        try removeItem(at: url)
        trashed.append(url)
    }
}

extension TabState {
    var names: [String] { items.map(\.name) }
}

/// 条件が満たされるまで待つ（フォルダ監視など非同期の反映待ち）
@MainActor
func waitUntil(timeout: TimeInterval = 3, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return condition()
}

import Foundation

/// タブごとの「戻る / 進む」。長く使っても増え続けないよう上限を持つ。
public struct NavigationHistory: Codable, Equatable, Sendable {
    public private(set) var backStack: [URL] = []
    public private(set) var forwardStack: [URL] = []
    public let limit: Int

    public init(limit: Int = 100) {
        self.limit = limit
    }

    public var canGoBack: Bool { !backStack.isEmpty }
    public var canGoForward: Bool { !forwardStack.isEmpty }

    /// 新しい場所へ移動した。`current` は移動前の場所
    public mutating func push(_ current: URL) {
        if backStack.last?.path != current.path { backStack.append(current) }
        if backStack.count > limit { backStack.removeFirst(backStack.count - limit) }
        forwardStack.removeAll()
    }

    public mutating func back(from current: URL) -> URL? {
        guard let target = backStack.popLast() else { return nil }
        forwardStack.append(current)
        if forwardStack.count > limit { forwardStack.removeFirst(forwardStack.count - limit) }
        return target
    }

    public mutating func forward(from current: URL) -> URL? {
        guard let target = forwardStack.popLast() else { return nil }
        backStack.append(current)
        if backStack.count > limit { backStack.removeFirst(backStack.count - limit) }
        return target
    }
}

/// 最近開いた場所（新しい順、重複なし、上限付き）
public struct RecentLocations: Codable, Equatable, Sendable {
    public private(set) var items: [URL] = []
    public let limit: Int

    public init(limit: Int = 30) {
        self.limit = limit
    }

    public mutating func record(_ url: URL) {
        let u = url.asDirectory
        items.removeAll { $0.path == u.path }
        items.insert(u, at: 0)
        if items.count > limit { items.removeLast(items.count - limit) }
    }

    public mutating func remove(_ url: URL) {
        items.removeAll { $0.path == url.asDirectory.path }
    }
}

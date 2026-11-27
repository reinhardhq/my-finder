import Foundation

public struct PathCompletion: Hashable, Identifiable {
    public var id: String { text }
    /// 補完後にパスバーへ入れる文字列（ユーザーが打った表記を保つ。フォルダは末尾 `/`）
    public let text: String
    public let url: URL
    public let isDirectory: Bool
}

/// パスバーの入力から候補を出す。直近に読んだフォルダの一覧はキャッシュし、
/// 1 文字打つごとにディスクを読み直さない。
public final class PathCompleter {
    private struct Entry {
        let name: String
        let lowered: String
        let isDirectory: Bool
        let isHidden: Bool
    }

    private struct CacheItem {
        let entries: [Entry]
        let loadedAt: Date
    }

    public var resolver: PathResolver
    public var cacheLifetime: TimeInterval = 3
    public let maxCachedDirectories: Int
    private var cache: [String: CacheItem] = [:]
    private var cacheOrder: [String] = []
    private let lock = NSLock()

    public init(resolver: PathResolver = PathResolver(), maxCachedDirectories: Int = 4) {
        self.resolver = resolver
        self.maxCachedDirectories = maxCachedDirectories
    }

    public var cachedDirectoryCount: Int {
        lock.lock(); defer { lock.unlock() }
        return cache.count
    }

    /// - Parameters:
    ///   - input: パスバーの現在の文字列
    ///   - base: 相対パスの基準（現在のフォルダ）
    ///   - includeFiles: ファイルも候補に含めるか
    ///   - showHidden: 隠し項目を含めるか（`.` で始まる入力では常に含める）
    public func completions(
        for input: String,
        relativeTo base: URL?,
        includeFiles: Bool = false,
        showHidden: Bool = false,
        limit: Int = 50
    ) -> [PathCompletion] {
        let trimmed = input.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return [] }

        // 入力を「親の部分」と「打ちかけの名前」に分ける
        let typedParent: String
        let prefix: String
        if trimmed == "~" {
            typedParent = "~/"
            prefix = ""
        } else if let slash = trimmed.lastIndex(of: "/") {
            typedParent = String(trimmed[...slash])
            prefix = String(trimmed[trimmed.index(after: slash)...])
        } else {
            typedParent = ""
            prefix = trimmed
        }

        let parentPath: String
        if typedParent.isEmpty {
            guard let base else { return [] }
            parentPath = base.standardizedFileURL.path
        } else {
            guard let p = resolver.normalize(typedParent, relativeTo: base) else { return [] }
            parentPath = p
        }

        let entries = listing(of: parentPath)
        let lowerPrefix = prefix.lowercased()
        let wantHidden = showHidden || prefix.hasPrefix(".")

        var starts: [Entry] = []
        var contains: [Entry] = []
        for e in entries {
            if !includeFiles && !e.isDirectory { continue }
            if e.isHidden && !wantHidden { continue }
            if lowerPrefix.isEmpty || e.lowered.hasPrefix(lowerPrefix) {
                starts.append(e)
            } else if lowerPrefix.count >= 2 && e.lowered.contains(lowerPrefix) {
                contains.append(e)
            }
        }
        let byName: (Entry, Entry) -> Bool = {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        starts.sort(by: byName)
        contains.sort(by: byName)

        let shownParent = typedParent == "~" ? "~/" : typedParent
        let parentURL = URL(fileURLWithPath: parentPath, isDirectory: true)
        return (starts + contains).prefix(limit).map { e in
            PathCompletion(
                text: shownParent + e.name + (e.isDirectory ? "/" : ""),
                url: parentURL.appendingPathComponent(e.name, isDirectory: e.isDirectory),
                isDirectory: e.isDirectory
            )
        }
    }

    public func invalidate() {
        lock.lock(); defer { lock.unlock() }
        cache.removeAll()
        cacheOrder.removeAll()
    }

    private func listing(of path: String) -> [Entry] {
        lock.lock()
        if let hit = cache[path], Date().timeIntervalSince(hit.loadedAt) < cacheLifetime {
            lock.unlock()
            return hit.entries
        }
        lock.unlock()

        let url = URL(fileURLWithPath: path, isDirectory: true)
        let keys: [URLResourceKey] = [.isDirectoryKey, .isHiddenKey, .isPackageKey]
        let urls = (try? resolver.fileManager.contentsOfDirectory(
            at: url, includingPropertiesForKeys: keys, options: []
        )) ?? []
        let entries: [Entry] = urls.map { u in
            let v = try? u.resourceValues(forKeys: Set(keys))
            let name = u.lastPathComponent
            let isPackage = v?.isPackage ?? false
            return Entry(
                name: name,
                lowered: name.lowercased(),
                isDirectory: (v?.isDirectory ?? false) && !isPackage,
                isHidden: name.hasPrefix(".") || (v?.isHidden ?? false)
            )
        }

        lock.lock()
        cache[path] = CacheItem(entries: entries, loadedAt: Date())
        cacheOrder.removeAll { $0 == path }
        cacheOrder.append(path)
        while cacheOrder.count > maxCachedDirectories {
            cache.removeValue(forKey: cacheOrder.removeFirst())
        }
        lock.unlock()
        return entries
    }
}

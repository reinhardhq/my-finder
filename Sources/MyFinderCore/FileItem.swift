import Foundation
import UniformTypeIdentifiers

public struct FileItem: Identifiable, Hashable, Sendable {
    public var id: URL { url }
    public let url: URL
    public let name: String
    /// フォルダとして中に入れるか（.app などのパッケージは false）
    public let isDirectory: Bool
    public let isPackage: Bool
    public let isHidden: Bool
    public let isSymbolicLink: Bool
    /// ファイルのサイズ（バイト）。フォルダは nil
    public let size: Int64?
    public let modified: Date?
    public let contentTypeIdentifier: String?

    public init(
        url: URL, name: String, isDirectory: Bool, isPackage: Bool, isHidden: Bool,
        isSymbolicLink: Bool, size: Int64?, modified: Date?, contentTypeIdentifier: String?
    ) {
        self.url = url
        self.name = name
        self.isDirectory = isDirectory
        self.isPackage = isPackage
        self.isHidden = isHidden
        self.isSymbolicLink = isSymbolicLink
        self.size = size
        self.modified = modified
        self.contentTypeIdentifier = contentTypeIdentifier
    }

    /// 種類の表示名（UTType ごとにキャッシュ）
    public var kindDescription: String {
        if isDirectory { return "フォルダ" }
        return KindCache.shared.description(for: contentTypeIdentifier, isPackage: isPackage)
    }
}

/// UTType の説明文を型ごとに 1 回だけ引く。種類は数百程度なので上限付きで保持する。
final class KindCache: @unchecked Sendable {
    static let shared = KindCache()
    private var map: [String: String] = [:]
    private let lock = NSLock()
    private let limit = 2000

    func description(for identifier: String?, isPackage: Bool) -> String {
        guard let identifier else { return isPackage ? "パッケージ" : "書類" }
        lock.lock()
        if let hit = map[identifier] { lock.unlock(); return hit }
        lock.unlock()
        let desc = UTType(identifier)?.localizedDescription ?? "書類"
        lock.lock()
        if map.count >= limit { map.removeAll(keepingCapacity: true) }
        map[identifier] = desc
        lock.unlock()
        return desc
    }
}

public enum DirectoryLoader {
    static let keys: [URLResourceKey] = [
        .isDirectoryKey, .isPackageKey, .isHiddenKey, .isSymbolicLinkKey,
        .fileSizeKey, .contentModificationDateKey, .contentTypeKey,
    ]

    /// フォルダの中身を読む（隠し項目を含めて全部返す。表示の絞り込みは呼び出し側）
    public static func load(_ directory: URL, fileManager: FileManager = .default) throws -> [FileItem] {
        let urls = try fileManager.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: keys, options: []
        )
        return urls.map { item(at: $0, in: directory, fileManager: fileManager) }
    }

    /// 1 項目分の情報を読む。URL は親フォルダの表記を引き継ぐ（/var と /private/var のような揺れを防ぐ）
    static func item(at u: URL, in directory: URL, fileManager: FileManager) -> FileItem {
        let v = try? u.resourceValues(forKeys: keySet)
        let name = u.lastPathComponent
        var isDir = v?.isDirectory ?? false
        let isSymlink = v?.isSymbolicLink ?? false
        if isSymlink {
            // フォルダへのシンボリックリンクはフォルダとして扱う
            var d: ObjCBool = false
            if fileManager.fileExists(atPath: u.path, isDirectory: &d) { isDir = d.boolValue }
        }
        let isPackage = v?.isPackage ?? false
        return FileItem(
            url: directory.appendingPathComponent(name, isDirectory: isDir && !isPackage),
            name: name,
            isDirectory: isDir && !isPackage,
            isPackage: isPackage,
            isHidden: name.hasPrefix(".") || (v?.isHidden ?? false),
            isSymbolicLink: isSymlink,
            size: (isDir && !isPackage) ? nil : v?.fileSize.map(Int64.init),
            modified: v?.contentModificationDate,
            contentTypeIdentifier: v?.contentType?.identifier
        )
    }

    private static let keySet = Set(keys)
}

public enum SortKey: String, Codable, CaseIterable, Sendable {
    case name, size, modified, kind
}

public struct SortOrder: Codable, Equatable, Sendable {
    public var key: SortKey
    public var ascending: Bool
    public init(key: SortKey = .name, ascending: Bool = true) {
        self.key = key
        self.ascending = ascending
    }
}

public enum FileSorter {
    /// フォルダを先、その中で指定の順に並べる。
    /// 比較のたびに辞書を引くと URL のハッシュ計算で極端に遅くなる（2 万件で数秒）ため、
    /// 比較に使う値を先に配列へ取り出して添字で比べる
    public static func sorted(_ items: [FileItem], by order: SortOrder) -> [FileItem] {
        let kinds: [String] = order.key == .kind ? items.map(\.kindDescription) : []
        var indices = Array(items.indices)
        indices.sort { i, j in
            let a = items[i], b = items[j]
            if a.isDirectory != b.isDirectory { return a.isDirectory }
            let r: ComparisonResult
            switch order.key {
            case .name:
                r = a.name.localizedStandardCompare(b.name)
            case .size:
                let sa = a.size ?? -1, sb = b.size ?? -1
                r = sa == sb ? .orderedSame : (sa < sb ? .orderedAscending : .orderedDescending)
            case .modified:
                let da = a.modified ?? .distantPast, db = b.modified ?? .distantPast
                r = da == db ? .orderedSame : (da < db ? .orderedAscending : .orderedDescending)
            case .kind:
                r = kinds[i] == kinds[j] ? .orderedSame : kinds[i].localizedStandardCompare(kinds[j])
            }
            if r == .orderedSame {
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
            return order.ascending ? r == .orderedAscending : r == .orderedDescending
        }
        return indices.map { items[$0] }
    }
}

public enum Formatters {
    public static func size(_ bytes: Int64?) -> String {
        guard let bytes else { return "—" }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ja_JP")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    public static func date(_ date: Date?) -> String {
        guard let date else { return "—" }
        return dateFormatter.string(from: date)
    }
}

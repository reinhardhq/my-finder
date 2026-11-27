import Foundation

/// 検索で探す種類
public enum SearchKind: String, CaseIterable, Sendable {
    case all, files, folders
}

/// 名前の検索条件。スペース（全角も可）で区切った語をすべて含むものに当たる。
/// 大文字小文字・全角半角・濁点の合成/分解（NFC/NFD）の違いは区別しない
public struct SearchQuery: Equatable, Sendable {
    public let text: String
    public let kind: SearchKind
    let terms: [String]
    /// 検索語がすべて英数字・記号（ASCII）なら小文字のバイト列。名前も ASCII なら文字列を作らずに比べる
    private let asciiTerms: [[UInt8]]?

    public init(_ text: String, kind: SearchKind = .all) {
        self.text = text
        self.kind = kind
        terms = text.split(whereSeparator: \.isWhitespace).map { Self.fold(String($0)) }
        asciiTerms = terms.allSatisfy { $0.utf8.allSatisfy { $0 < 0x80 } }
            ? terms.map { Array($0.utf8).map(Self.lower) }
            : nil
    }

    public var isEmpty: Bool { terms.isEmpty }

    public func matches(name: String, isDirectory: Bool) -> Bool {
        matchesKind(isDirectory: isDirectory) && matchesName(name)
    }

    func matchesName(_ name: String) -> Bool {
        guard !terms.isEmpty else { return false }
        if let asciiTerms {
            var bytes = Array(name.utf8)
            if bytes.allSatisfy({ $0 < 0x80 }) {
                for i in bytes.indices { bytes[i] = Self.lower(bytes[i]) }
                return asciiTerms.allSatisfy { Self.contains(bytes, $0) }
            }
        }
        let folded = Self.fold(name)
        return terms.allSatisfy { folded.contains($0) }
    }

    private static func lower(_ b: UInt8) -> UInt8 { (b >= 0x41 && b <= 0x5A) ? b + 0x20 : b }

    private static func contains(_ haystack: [UInt8], _ needle: [UInt8]) -> Bool {
        guard !needle.isEmpty else { return true }
        guard haystack.count >= needle.count else { return false }
        let first = needle[0]
        var i = 0
        let last = haystack.count - needle.count
        while i <= last {
            if haystack[i] == first {
                var j = 1
                while j < needle.count, haystack[i + j] == needle[j] { j += 1 }
                if j == needle.count { return true }
            }
            i += 1
        }
        return false
    }

    func matchesKind(isDirectory: Bool) -> Bool {
        switch kind {
        case .all: true
        case .files: !isDirectory
        case .folders: isDirectory
        }
    }

    static func fold(_ s: String) -> String {
        s.precomposedStringWithCanonicalMapping
            .folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
    }
}

public struct SearchResult: Sendable {
    public var items: [FileItem] = []
    /// 上限に達して打ち切ったか
    public var truncated = false
    /// 調べた項目の数
    public var scanned = 0
}

/// フォルダの下をたどって名前で探す。
/// - アプリなどのパッケージの中には入らず、シンボリックリンクの先もたどらない（循環を避ける）
/// - 隠し項目（`.` で始まる名前と、~/Library のように属性で隠されたもの）は `showHidden` のときだけ探し、
///   隠しフォルダの中にも入らない
/// - 開けないフォルダは飛ばして続ける
/// - 名前と種類は readdir で読み、名前が当たった項目だけ詳しい情報を読む。
///   項目ごとに URL を作って属性を問い合わせると、ホーム全体（500 万項目）で 8 分・500 MB かかった
/// - 時間の大半はディスクの読み出し待ちなので、複数のスレッドで手分けしてフォルダをたどる
public enum FileSearcher {
    public static let defaultLimit = 5_000
    public static let defaultParallelism = min(max(ProcessInfo.processInfo.activeProcessorCount / 2, 2), 6)

    /// ほかのボリュームの入口。検索の起点でなければ中に入らない
    static let mountContainers: Set<String> = ["/Volumes", "/System/Volumes", "/dev"]

    /// 同期で探す。見つかった分は `onBatch`（新しく見つかった項目, 調べた数）で少しずつ渡す。
    /// 呼び出し元の Task が取り消されたら途中で止める
    public static func run(
        in root: URL,
        query: SearchQuery,
        showHidden: Bool,
        limit: Int = defaultLimit,
        parallelism: Int = defaultParallelism,
        fileManager: FileManager = .default,
        onBatch: @escaping ([FileItem], Int) -> Void = { _, _ in }
    ) -> SearchResult {
        guard !query.isEmpty else { return SearchResult() }
        // URL が返すパスの表記（/private/var など）をそのまま使い、表示中のフォルダと表記をそろえる
        let walk = Walk(rootPath: root.path, query: query, showHidden: showHidden, limit: limit, onBatch: onBatch)
        let helpers = max(parallelism, 1) - 1
        let group = DispatchGroup()
        for _ in 0..<helpers {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                walk.work(isCancelled: { false }, fileManager: fileManager)
                group.leave()
            }
        }
        // 呼び出し元のスレッドも手伝う。取り消しはここで見て全体に伝える
        walk.work(isCancelled: { Task.isCancelled }, fileManager: fileManager)
        group.wait()
        return walk.finish()
    }

    /// まとめて結果を返す（テスト・一括処理用）。呼び出し元の Task の取り消しに従う
    public static func collect(
        in root: URL, query: SearchQuery, showHidden: Bool, limit: Int = defaultLimit
    ) async -> SearchResult {
        run(in: root, query: query, showHidden: showHidden, limit: limit)
    }

    /// 複数スレッドで共有する、たどり途中の状態
    private final class Walk: @unchecked Sendable {
        let rootPath: String
        let query: SearchQuery
        let showHidden: Bool
        let limit: Int
        let onBatch: ([FileItem], Int) -> Void

        private let cond = NSCondition()
        private var stack: [String]
        private var busy = 0
        private var stopped = false
        private var result = SearchResult()
        private var pending: [FileItem] = []
        private var lastFlush = Date()

        init(rootPath: String, query: SearchQuery, showHidden: Bool, limit: Int, onBatch: @escaping ([FileItem], Int) -> Void) {
            self.rootPath = rootPath
            self.query = query
            self.showHidden = showHidden
            self.limit = limit
            self.onBatch = onBatch
            stack = [rootPath]
        }

        func work(isCancelled: () -> Bool, fileManager: FileManager) {
            while true {
                cond.lock()
                while stack.isEmpty && busy > 0 && !stopped { cond.wait() }
                if stopped || stack.isEmpty {
                    // 仕事が尽きた（または止めた）。待っている仲間も起こして終わらせる
                    stopped = true
                    cond.broadcast()
                    cond.unlock()
                    return
                }
                let dir = stack.removeLast()
                busy += 1
                cond.unlock()

                if isCancelled() {
                    cond.lock(); stopped = true; busy -= 1; cond.broadcast(); cond.unlock()
                    return
                }
                let (subdirs, found, scanned) = autoreleasepool { scan(dir, fileManager: fileManager) }

                cond.lock()
                stack.append(contentsOf: subdirs)
                result.scanned += scanned
                for item in found where !stopped {
                    if result.items.count >= limit {
                        result.truncated = true
                        stopped = true
                        break
                    }
                    result.items.append(item)
                    pending.append(item)
                }
                if pending.count >= 200 || (!pending.isEmpty && Date().timeIntervalSince(lastFlush) > 0.1) {
                    onBatch(pending, result.scanned)
                    pending.removeAll(keepingCapacity: true)
                    lastFlush = Date()
                }
                busy -= 1
                cond.broadcast()
                cond.unlock()
            }
        }

        func finish() -> SearchResult {
            cond.lock()
            defer { cond.unlock() }
            if !pending.isEmpty {
                onBatch(pending, result.scanned)
                pending.removeAll()
            }
            return result
        }

        /// 1 フォルダ分を読む。返すのは中に入るフォルダ・名前の当たった項目・調べた数
        private func scan(_ dir: String, fileManager: FileManager) -> ([String], [FileItem], Int) {
            guard let handle = opendir(dir) else { return ([], [], 0) }  // 開けないフォルダは飛ばす
            defer { closedir(handle) }
            var subdirs: [String] = []
            var found: [FileItem] = []
            var scanned = 0
            var dirURL: URL?
            while let entry = readdir(handle) {
                let name = withUnsafeBytes(of: entry.pointee.d_name) { raw in
                    String(decoding: raw.prefix(Int(entry.pointee.d_namlen)), as: UTF8.self)
                }
                if name == "." || name == ".." { continue }
                scanned += 1
                if !showHidden && name.hasPrefix(".") { continue }
                let path = dir == "/" ? "/" + name : dir + "/" + name

                var type = entry.pointee.d_type
                if type == DT_UNKNOWN || type == DT_DIR {
                    // フォルダは隠し属性（~/Library など）を見るため lstat する。ファイルは当たった時だけ
                    var st = stat()
                    guard lstat(path, &st) == 0 else { continue }
                    switch st.st_mode & S_IFMT {
                    case S_IFDIR: type = UInt8(DT_DIR)
                    case S_IFLNK: type = UInt8(DT_LNK)
                    default: type = UInt8(DT_REG)
                    }
                    if type == DT_DIR, !showHidden, st.st_flags & UInt32(UF_HIDDEN) != 0 { continue }
                }
                let isDirEntry = type == DT_DIR
                if isDirEntry, !(FileSearcher.mountContainers.contains(path) && path != rootPath),
                   !FileSearcher.isPackage(path, name: name) {
                    subdirs.append(path)
                }

                // 名前で先にふるい、当たったものだけ詳しい情報を読む
                guard query.matchesName(name) else { continue }
                if !showHidden, !isDirEntry {
                    var st = stat()
                    if lstat(path, &st) == 0, st.st_flags & UInt32(UF_HIDDEN) != 0 { continue }
                }
                if dirURL == nil { dirURL = URL(fileURLWithPath: dir, isDirectory: true) }
                let item = DirectoryLoader.item(at: URL(fileURLWithPath: path), in: dirURL!, fileManager: fileManager)
                if query.matchesKind(isDirectory: item.isDirectory) { found.append(item) }
            }
            return (subdirs, found, scanned)
        }
    }

    /// .app などのパッケージか。拡張子のないフォルダはパッケージにならないので問い合わせない
    static func isPackage(_ path: String, name: String) -> Bool {
        guard name.contains(".") else { return false }
        return (try? URL(fileURLWithPath: path, isDirectory: true).resourceValues(forKeys: [.isPackageKey]))?.isPackage ?? false
    }
}

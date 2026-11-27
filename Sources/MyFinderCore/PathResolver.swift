import Foundation

/// パスバーに入力・貼り付けされた文字列を、移動先の URL に解釈する。
public enum PathResolution: Equatable {
    /// フォルダへ移動する
    case directory(URL)
    /// ファイルを指していた。親フォルダへ移動してそのファイルを選択する
    case file(directory: URL, file: URL)
    /// 見つからなかった。存在する最も深い親（あれば）を添える
    case notFound(nearestExisting: URL?)
    /// 空入力
    case empty
}

public struct PathResolver {
    public var homeDirectory: URL
    public var environment: [String: String]
    public var fileManager: FileManager

    public init(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        fileManager: FileManager = .default
    ) {
        self.homeDirectory = homeDirectory.standardizedFileURL
        self.environment = environment
        self.fileManager = fileManager
    }

    /// 入力文字列を正規化した絶対パス文字列にする（存在確認はしない）。
    /// - 前後の空白・改行・引用符を除く
    /// - `file://` URL をパスに戻す
    /// - `~` / `~/...` / `$HOME` / `${VAR}` を展開
    /// - シェルのエスケープ（`\ `）を戻す
    /// - 相対パスは `base` 基準で解決
    public func normalize(_ raw: String, relativeTo base: URL?) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // 複数行が貼られた場合は 1 行目だけを使う
        if let firstLine = s.split(whereSeparator: \.isNewline).first {
            s = String(firstLine).trimmingCharacters(in: .whitespaces)
        }
        guard !s.isEmpty else { return nil }

        // 引用符で囲まれていれば外す
        for (open, close) in [("\"", "\""), ("'", "'"), ("“", "”"), ("‘", "’"), ("「", "」")] {
            if s.count >= 2, s.hasPrefix(open), s.hasSuffix(close) {
                s = String(s.dropFirst(open.count).dropLast(close.count))
                break
            }
        }

        if s.lowercased().hasPrefix("file://") {
            if let url = URL(string: s), url.isFileURL {
                s = url.path(percentEncoded: false)
            } else {
                s = String(s.dropFirst("file://".count))
                s = s.removingPercentEncoding ?? s
            }
        }

        s = expandVariables(s)

        // シェル向けのバックスラッシュエスケープを戻す（例: `My\ Folder`）
        if s.contains("\\") {
            var out = ""
            var escaping = false
            for ch in s {
                if escaping { out.append(ch); escaping = false }
                else if ch == "\\" { escaping = true }
                else { out.append(ch) }
            }
            if escaping { out.append("\\") }
            s = out
        }

        if s == "~" {
            s = homeDirectory.path
        } else if s.hasPrefix("~/") {
            s = homeDirectory.path + "/" + s.dropFirst(2)
        }

        if !s.hasPrefix("/") {
            guard let base else { return nil }
            s = base.standardizedFileURL.path + "/" + s
        }

        return (URL(fileURLWithPath: s).standardizedFileURL.path as NSString).standardizingPath
    }

    public func resolve(_ raw: String, relativeTo base: URL?) -> PathResolution {
        guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .empty }
        guard let path = normalize(raw, relativeTo: base) else {
            return .notFound(nearestExisting: nil)
        }
        var isDir: ObjCBool = false
        if fileManager.fileExists(atPath: path, isDirectory: &isDir) {
            let url = URL(fileURLWithPath: path, isDirectory: isDir.boolValue)
            if isDir.boolValue {
                return .directory(url)
            }
            return .file(directory: url.deletingLastPathComponent(), file: url)
        }
        return .notFound(nearestExisting: nearestExistingDirectory(for: path))
    }

    /// 存在する最も深い親フォルダ
    public func nearestExistingDirectory(for path: String) -> URL? {
        var url = URL(fileURLWithPath: path)
        while url.path != "/" {
            url = url.deletingLastPathComponent()
            var isDir: ObjCBool = false
            if fileManager.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                return url
            }
        }
        return URL(fileURLWithPath: "/")
    }

    private func expandVariables(_ s: String) -> String {
        guard s.contains("$") else { return s }
        var env = environment
        env["HOME"] = env["HOME"] ?? homeDirectory.path
        var out = ""
        var i = s.startIndex
        while i < s.endIndex {
            let ch = s[i]
            guard ch == "$" else { out.append(ch); i = s.index(after: i); continue }
            var j = s.index(after: i)
            var name = ""
            if j < s.endIndex, s[j] == "{" {
                j = s.index(after: j)
                while j < s.endIndex, s[j] != "}" { name.append(s[j]); j = s.index(after: j) }
                if j < s.endIndex { j = s.index(after: j) }
            } else {
                while j < s.endIndex, s[j].isLetter || s[j].isNumber || s[j] == "_" {
                    name.append(s[j]); j = s.index(after: j)
                }
            }
            if let value = env[name], !name.isEmpty {
                out += value
            } else {
                out += s[i..<j]
            }
            i = j
        }
        return out
    }
}

/// 表示用のパス整形
public enum PathDisplay {
    /// ホーム配下なら `~/...` 表記にする
    public static func tildePath(_ url: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String {
        let path = url.standardizedFileURL.path
        let homePath = home.standardizedFileURL.path
        if path == homePath { return "~" }
        if path.hasPrefix(homePath + "/") {
            return "~" + path.dropFirst(homePath.count)
        }
        return path
    }

    public struct Crumb: Hashable, Identifiable {
        public var id: String { url.path }
        public let title: String
        public let url: URL
    }

    /// パンくずの要素。ホーム配下でも `~` で略さず、常に `/` から並べる
    /// （`~ › app-projects` のような表示は、どこからの相対パスかわからなく見えるため）
    public static func crumbs(for url: URL) -> [Crumb] {
        let path = url.standardizedFileURL.path
        var result = [Crumb(title: "/", url: URL(fileURLWithPath: "/", isDirectory: true))]
        var current = URL(fileURLWithPath: "/", isDirectory: true)
        for comp in path.split(separator: "/").map(String.init) {
            current = current.appendingPathComponent(comp, isDirectory: true)
            result.append(Crumb(title: comp, url: current))
        }
        return result
    }
}

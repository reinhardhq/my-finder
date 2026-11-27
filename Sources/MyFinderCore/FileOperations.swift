import Foundation

public enum FileOperationError: LocalizedError, Equatable {
    case invalidName(String)
    case alreadyExists(String)
    case moveIntoItself(String)

    public var errorDescription: String? {
        switch self {
        case .invalidName(let n): return "「\(n)」は名前に使えません"
        case .alreadyExists(let n): return "「\(n)」は既にあります"
        case .moveIntoItself(let n): return "「\(n)」を自分自身の中へは移動できません"
        }
    }
}

public struct FileOperations {
    public var fileManager: FileManager

    public init(fileManager: FileManager = .default) {
        self.fileManager = fileManager
    }

    /// 重ならない名前を作る（`name 2.ext`, `name 3.ext` ...）
    public func uniqueDestination(for name: String, in directory: URL) -> URL {
        let first = directory.appendingPathComponent(name)
        if !fileManager.fileExists(atPath: first.path) { return first }
        let ns = name as NSString
        let ext = ns.pathExtension
        let stem = ext.isEmpty ? name : ns.deletingPathExtension
        var n = 2
        while true {
            let candidate = ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)"
            let url = directory.appendingPathComponent(candidate)
            if !fileManager.fileExists(atPath: url.path) { return url }
            n += 1
        }
    }

    /// コピー。同名があれば番号を付ける。作成先を返す
    @discardableResult
    public func copy(_ sources: [URL], to directory: URL) throws -> [URL] {
        var created: [URL] = []
        for src in sources {
            let dest = uniqueDestination(for: src.lastPathComponent, in: directory)
            try fileManager.copyItem(at: src, to: dest)
            created.append(dest)
        }
        return created
    }

    /// 移動。同じ場所への移動は何もしない。同名があれば番号を付ける
    @discardableResult
    public func move(_ sources: [URL], to directory: URL) throws -> [URL] {
        var moved: [URL] = []
        let destDir = directory.standardizedFileURL.path
        for src in sources {
            let srcPath = src.standardizedFileURL.path
            if src.deletingLastPathComponent().standardizedFileURL.path == destDir {
                moved.append(src)
                continue
            }
            if destDir == srcPath || destDir.hasPrefix(srcPath + "/") {
                throw FileOperationError.moveIntoItself(src.lastPathComponent)
            }
            let dest = uniqueDestination(for: src.lastPathComponent, in: directory)
            try fileManager.moveItem(at: src, to: dest)
            moved.append(dest)
        }
        return moved
    }

    /// ゴミ箱へ。ゴミ箱に入った後の URL を返す
    @discardableResult
    public func trash(_ items: [URL]) throws -> [URL] {
        var result: [URL] = []
        for item in items {
            var resulting: NSURL?
            try fileManager.trashItem(at: item, resultingItemURL: &resulting)
            if let r = resulting as URL? { result.append(r) }
        }
        return result
    }

    public func rename(_ item: URL, to newName: String) throws -> URL {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.contains("/"), name != ".", name != ".." else {
            throw FileOperationError.invalidName(newName)
        }
        if name == item.lastPathComponent { return item }
        let dest = item.deletingLastPathComponent().appendingPathComponent(name)
        // 大文字小文字だけの変更は同じ実体なので許す
        if fileManager.fileExists(atPath: dest.path),
           name.lowercased() != item.lastPathComponent.lowercased() {
            throw FileOperationError.alreadyExists(name)
        }
        try fileManager.moveItem(at: item, to: dest)
        return dest
    }

    public func createFolder(in directory: URL, name: String = "名称未設定フォルダ") throws -> URL {
        let dest = uniqueDestination(for: name, in: directory)
        try fileManager.createDirectory(at: dest, withIntermediateDirectories: false)
        return dest
    }

    /// 複製（`名前 のコピー`）
    @discardableResult
    public func duplicate(_ items: [URL]) throws -> [URL] {
        var created: [URL] = []
        for item in items {
            let ns = item.lastPathComponent as NSString
            let ext = ns.pathExtension
            let stem = ext.isEmpty ? item.lastPathComponent : ns.deletingPathExtension
            let name = ext.isEmpty ? "\(stem) のコピー" : "\(stem) のコピー.\(ext)"
            let dest = uniqueDestination(for: name, in: item.deletingLastPathComponent())
            try fileManager.copyItem(at: item, to: dest)
            created.append(dest)
        }
        return created
    }

    /// 同じボリューム上か（ドロップ時に移動かコピーかを決める）
    public func isSameVolume(_ a: URL, _ b: URL) -> Bool {
        let ka = try? a.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier as? NSObject
        let kb = try? b.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier as? NSObject
        guard let ka, let kb else { return false }
        return ka.isEqual(kb)
    }

    /// 空き容量
    public func availableCapacity(at url: URL) -> Int64? {
        let v = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        if let c = v?.volumeAvailableCapacityForImportantUsage, c > 0 { return c }
        return v?.volumeAvailableCapacity.map(Int64.init)
    }
}

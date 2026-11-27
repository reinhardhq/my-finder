import Foundation

/// 1 つのフォルダの変更（作成・削除・名前変更）を監視する。
/// ファイル記述子を 1 つ使うので、移動やタブを閉じるときは必ず `stop()` する。
public final class DirectoryWatcher {
    private var source: DispatchSourceFileSystemObject?
    private var pending: DispatchWorkItem?
    private let queue: DispatchQueue
    private let debounce: TimeInterval
    private let onChange: () -> Void
    public private(set) var url: URL?

    /// 現在開いている監視の数（リーク検査用）
    public static var activeCount: Int {
        countLock.lock(); defer { countLock.unlock() }
        return _activeCount
    }
    private static var _activeCount = 0
    private static let countLock = NSLock()

    public init(debounce: TimeInterval = 0.15, queue: DispatchQueue = .main, onChange: @escaping () -> Void) {
        self.debounce = debounce
        self.queue = queue
        self.onChange = onChange
    }

    deinit {
        stop()
    }

    public func watch(_ url: URL) {
        stop()
        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .delete, .rename, .extend, .link],
            queue: queue
        )
        src.setEventHandler { [weak self] in
            self?.scheduleChange()
        }
        src.setCancelHandler {
            close(fd)
            DirectoryWatcher.countLock.lock()
            DirectoryWatcher._activeCount -= 1
            DirectoryWatcher.countLock.unlock()
        }
        DirectoryWatcher.countLock.lock()
        DirectoryWatcher._activeCount += 1
        DirectoryWatcher.countLock.unlock()
        source = src
        self.url = url
        src.resume()
    }

    public func stop() {
        pending?.cancel()
        pending = nil
        source?.cancel()
        source = nil
        url = nil
    }

    private func scheduleChange() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.onChange() }
        pending = work
        queue.asyncAfter(deadline: .now() + debounce, execute: work)
    }
}

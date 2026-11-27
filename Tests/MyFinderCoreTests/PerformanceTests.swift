import Darwin
import Foundation
import Testing
@testable import MyFinderCore

/// 非機能テスト（性能・長時間利用での資源使用量）。
/// 時間がかかるので通常の `swift test` では動かさない。
///   MYFINDER_PERF=1 swift test -c release --filter Performance
/// 計測値は標準出力に `[perf]` 付きで出す。
let perfEnabled = ProcessInfo.processInfo.environment["MYFINDER_PERF"] == "1"

enum Resource {
    /// 物理メモリの使用量（Activity Monitor の「メモリ」と同じ phys_footprint）
    static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return -1 }
        return Double(info.phys_footprint) / 1_048_576
    }

    /// 開いているファイル記述子の数
    static func openFDs() -> Int {
        (try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count) ?? -1
    }
}

func measure(_ body: () throws -> Void) rethrows -> Double {
    let start = DispatchTime.now().uptimeNanoseconds
    try body()
    return Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
}

@MainActor
func measureAsync(_ body: () async -> Void) async -> Double {
    let start = DispatchTime.now().uptimeNanoseconds
    await body()
    return Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
}

func median(_ xs: [Double]) -> Double {
    let s = xs.sorted()
    return s[s.count / 2]
}

func log(_ s: String) {
    print("[perf] " + s)
}

/// 大量のファイルを持つフォルダを作る（中身は空ファイル）
func makeLargeDirectory(_ tmp: TempDir, name: String, count: Int) -> URL {
    let dir = tmp.dir(name)
    let fm = FileManager.default
    let exts = ["txt", "pdf", "png", "swift", "md", "json", "zip", "jpg"]
    for i in 0..<count {
        let path = dir.appendingPathComponent("file-\(i).\(exts[i % exts.count])").path
        fm.createFile(atPath: path, contents: nil)
    }
    for i in 0..<(count / 100) {
        try? fm.createDirectory(at: dir.appendingPathComponent("folder-\(i)"), withIntermediateDirectories: false)
    }
    return dir
}

@Suite("Performance", .serialized, .enabled(if: perfEnabled))
@MainActor
struct PerformanceTests {
    @Test func 大きなフォルダの読み込みと並べ替え() throws {
        let tmp = TempDir()
        for count in [20_000, 100_000] {
            let dir = makeLargeDirectory(tmp, name: "big-\(count)", count: count)
            var loads: [Double] = [], sorts: [Double] = [], kinds: [Double] = []
            var items: [FileItem] = []
            for _ in 0..<5 {
                loads.append(try measure { items = try DirectoryLoader.load(dir) })
                sorts.append(measure { _ = FileSorter.sorted(items, by: SortOrder()) })
                kinds.append(measure { _ = FileSorter.sorted(items, by: SortOrder(key: .kind, ascending: true)) })
            }
            let total = items.count
            log("\(total) 項目: 読み込み 中央値 \(Int(median(loads))) ms / 名前順 \(Int(median(sorts))) ms / 種類順 \(Int(median(kinds))) ms")
            // 体感の目安: 2 万件で 1 秒未満、10 万件で 5 秒未満
            let budget: Double = count <= 20_000 ? 1000 : 5000
            #expect(median(loads) + median(sorts) < budget)
        }
    }

    @Test func タブで大きなフォルダを開くまで() async {
        let tmp = TempDir()
        let dir = makeLargeDirectory(tmp, name: "big", count: 20_000)
        let tab = TabState(url: tmp.url)
        await tab.reload().value
        var times: [Double] = []
        for _ in 0..<5 {
            times.append(await measureAsync { await tab.navigate(to: dir).value })
            await tab.navigate(to: tmp.url).value
        }
        log("タブで 2 万件のフォルダを開く: 中央値 \(Int(median(times))) ms")
        #expect(tab.items.count == 1)
        #expect(median(times) < 1000)
    }

    @Test func フォルダの下の検索() async {
        // 200 フォルダ × 500 件 = 10 万件のツリー
        let tmp = TempDir()
        let fm = FileManager.default
        for d in 0..<200 {
            let dir = tmp.dir("tree/group-\(d)/inner")
            for i in 0..<500 {
                fm.createFile(atPath: dir.appendingPathComponent("doc-\(d)-\(i).txt").path, contents: nil)
            }
        }
        let root = tmp.url.appendingPathComponent("tree")
        var oneHit: [Double] = [], parallel1: [Double] = []
        var scanned = 0
        for _ in 0..<3 {
            oneHit.append(measure {
                let r = FileSearcher.run(in: root, query: SearchQuery("doc-123-45"), showHidden: false)
                scanned = r.scanned
                #expect(r.items.map(\.name).sorted() == ["doc-123-45.txt", "doc-123-450.txt", "doc-123-451.txt", "doc-123-452.txt",
                                                       "doc-123-453.txt", "doc-123-454.txt", "doc-123-455.txt", "doc-123-456.txt",
                                                       "doc-123-457.txt", "doc-123-458.txt", "doc-123-459.txt"])
            })
            parallel1.append(measure {
                _ = FileSearcher.run(in: root, query: SearchQuery("doc-123-45"), showHidden: false, parallelism: 1)
            })
        }
        let many = measure {
            let r = FileSearcher.run(in: root, query: SearchQuery("doc"), showHidden: false)
            #expect(r.truncated && r.items.count == FileSearcher.defaultLimit)
        }
        log("検索（\(scanned) 項目）: 中央値 \(Int(median(oneHit))) ms（1 スレッドなら \(Int(median(parallel1))) ms）/ 上限まで当たる語 \(Int(many)) ms")
        #expect(median(oneHit) < 2000)

        // タブでの検索: 結果が届き終わるまで
        let tab = TabState(url: root)
        await tab.reload().value
        let viaTab = await measureAsync { await tab.search("doc-7-")?.value }
        log("タブで検索して結果を出すまで: \(Int(viaTab)) ms / \(tab.searchResults.count) 件")
        #expect(tab.searchResults.count == 500)

        // 検索を繰り返しても、途中で打ち切っても、メモリ・記述子・スレッドが増え続けない
        let fds0 = Resource.openFDs()
        var marks: [Double] = []
        for round in 0..<8 {
            for i in 0..<40 {
                let task = tab.search(i % 2 == 0 ? "doc" : "doc-\(i)-")
                if i % 4 == 1 { task?.cancel() } else { await task?.value }  // 打ちかけで次の語に変わる想定
                tab.clearSearch()
            }
            _ = malloc_zone_pressure_relief(nil, 0)
            marks.append(Resource.footprintMB())
            log("検索 40 回 × \(round + 1): メモリ \(String(format: "%.1f", marks.last!)) MB / 記述子 \(Resource.openFDs())")
        }
        #expect(marks.last! - marks.first! < 10)
        #expect(Resource.openFDs() <= fds0 + 2)
    }

    @Test func 補完の反応時間() {
        let tmp = TempDir()
        let dir = makeLargeDirectory(tmp, name: "big", count: 20_000)
        let completer = PathCompleter(resolver: PathResolver(homeDirectory: tmp.url))
        let input = dir.path + "/fold"
        let cold = measure { _ = completer.completions(for: input, relativeTo: nil, includeFiles: true) }
        var warm: [Double] = []
        // 1 文字ずつ打つ想定
        for prefix in ["f", "fo", "fol", "fold", "folde", "folder", "folder-", "folder-1", "file-19", "file-199"] {
            warm.append(measure { _ = completer.completions(for: dir.path + "/" + prefix, relativeTo: nil, includeFiles: true) })
        }
        log("補完（2 万件）: 初回 \(Int(cold)) ms / 2 回目以降 中央値 \(String(format: "%.1f", median(warm))) ms, 最大 \(String(format: "%.1f", warm.max()!)) ms")
        #expect(cold < 1000)
        #expect(median(warm) < 50)
    }

    @Test func 長時間利用でメモリとファイル記述子が増え続けない() async {
        let tmp = TempDir()
        // 普通のフォルダを 6 つ（各 500 件）
        let dirs = (0..<6).map { makeLargeDirectory(tmp, name: "d\($0)", count: 500) }
        let pb = MemoryPasteboard()
        let watchersBefore = DirectoryWatcher.activeCount
        let state = AppState(pasteboard: pb, home: tmp.url)

        func cycle(_ n: Int) async {
            for i in 0..<n {
                let tab = state.activeTab
                await tab.navigate(to: dirs[i % dirs.count]).value
                if i % 3 == 0 { await tab.goBack()?.value }
                if i % 5 == 0 { await tab.goUp()?.value }
                if i % 7 == 0 { tab.setSort(SortOrder(key: [.name, .size, .modified, .kind][i % 4], ascending: i % 2 == 0)) }
                if i % 10 == 0 {
                    state.newTab(at: dirs[(i + 1) % dirs.count])
                    await state.activeTab.reload().value
                    state.closeActiveTab()
                }
                if i % 11 == 0 { state.switchPane() }
                if i % 13 == 0 { state.setShowHidden(i % 2 == 0) }
                _ = state.completions(for: dirs[i % dirs.count].path + "/file-1")
                state.activeTab.selection = Set(state.activeTab.items.prefix(20).map(\.url))
                state.copyPath(style: .full)
            }
        }

        // 慣らし（キャッシュ類が埋まるまで）
        await cycle(300)
        let fdBase = Resource.openFDs()
        let memBase = Resource.footprintMB()
        await cycle(1500)
        let memMid = Resource.footprintMB()
        await cycle(1500)
        let memEnd = Resource.footprintMB()
        let fdEnd = Resource.openFDs()

        log("3,300 回の移動・タブ開閉など: メモリ \(String(format: "%.1f", memBase)) → \(String(format: "%.1f", memMid)) → \(String(format: "%.1f", memEnd)) MB")
        log("ファイル記述子: \(fdBase) → \(fdEnd) / フォルダ監視: \(DirectoryWatcher.activeCount - watchersBefore)（2 ペインの選択中タブ分）")
        log("履歴: \(state.activeTab.history.backStack.count) 件（上限 \(state.activeTab.history.limit)）/ 最近: \(state.recents.items.count) 件 / 閉じたタブ: \(state.activePane.closedTabs.count) 件")

        // 後半 1,500 回でメモリがほぼ増えないこと（リークがあれば線形に増える）
        #expect(memEnd - memMid < 5)
        #expect(memEnd - memBase < 15)
        #expect(abs(fdEnd - fdBase) <= 2)
        // 見えているのは 2 ペインの選択中タブだけ
        #expect(DirectoryWatcher.activeCount - watchersBefore <= 2)
        #expect(state.activeTab.history.backStack.count <= state.activeTab.history.limit)
        #expect(state.recents.items.count <= state.recents.limit)

        for pane in state.panes { pane.tabs.forEach { $0.close() } }
        // 停止（fd を閉じる処理）は監視キューで非同期に走るので待つ
        #expect(await waitUntil { DirectoryWatcher.activeCount == watchersBefore })
    }

    @Test func 大きなフォルダを何度開き直してもメモリが増え続けない() async {
        let tmp = TempDir()
        let big = makeLargeDirectory(tmp, name: "big", count: 20_000)
        let small = tmp.dir("small")
        let state = AppState(pasteboard: MemoryPasteboard(), home: tmp.url)
        let tab = state.activeTab
        func roundTrip(_ n: Int) async {
            for _ in 0..<n {
                await tab.navigate(to: big).value
                tab.selection = Set(tab.items.prefix(100).map(\.url))
                await tab.navigate(to: small).value
            }
        }
        await roundTrip(5)
        let m0 = Resource.footprintMB()
        await roundTrip(20)
        let m1 = Resource.footprintMB()
        await roundTrip(20)
        let m2 = Resource.footprintMB()
        log("2 万件のフォルダを 45 回開き直す: メモリ \(String(format: "%.1f", m0)) → \(String(format: "%.1f", m1)) → \(String(format: "%.1f", m2)) MB")
        #expect(m2 - m1 < 10)
        for pane in state.panes { pane.tabs.forEach { $0.close() } }
    }

    @Test func 監視の開始と停止を繰り返しても記述子が漏れない() async {
        let tmp = TempDir()
        let dir = tmp.dir("w")
        let fdBase = Resource.openFDs()
        for _ in 0..<2000 {
            let w = DirectoryWatcher {}
            w.watch(dir)
            w.watch(tmp.url) // 付け替え
            w.stop()
        }
        // cancel ハンドラは非同期で fd を閉じるので少し待つ
        _ = await waitUntil { Resource.openFDs() - fdBase <= 2 }
        let fdEnd = Resource.openFDs()
        log("監視 2,000 回の開始・停止: ファイル記述子 \(fdBase) → \(fdEnd)")
        #expect(fdEnd - fdBase <= 2)
    }
}

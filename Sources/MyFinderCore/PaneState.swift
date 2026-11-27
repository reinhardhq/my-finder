import Foundation
import Observation

/// ペイン = タブの束
@MainActor
@Observable
public final class PaneState: Identifiable {
    public let id = UUID()
    public private(set) var tabs: [TabState]
    public private(set) var activeTabID: UUID
    /// 閉じたタブの場所（新しいものが末尾）
    public private(set) var closedTabs: [URL] = []
    public let closedTabsLimit = 20
    @ObservationIgnored public private(set) var isActivePane = false
    @ObservationIgnored var configureTab: ((TabState) -> Void)?

    public init(tabs: [TabState], activeIndex: Int = 0) {
        precondition(!tabs.isEmpty)
        self.tabs = tabs
        self.activeTabID = tabs[min(max(activeIndex, 0), tabs.count - 1)].id
    }

    public var activeTab: TabState {
        tabs.first { $0.id == activeTabID } ?? tabs[0]
    }

    public var activeIndex: Int {
        tabs.firstIndex { $0.id == activeTabID } ?? 0
    }

    /// ペインが画面に出ているか。出ているペインの選択中タブだけを監視する
    public func setVisible(_ visible: Bool) {
        isActivePane = visible
        for tab in tabs { tab.setActive(visible && tab.id == activeTabID) }
    }

    @discardableResult
    public func newTab(at url: URL, sortOrder: SortOrder? = nil, showHidden: Bool) -> TabState {
        let tab = TabState(url: url, sortOrder: sortOrder ?? activeTab.sortOrder, showHidden: showHidden)
        configureTab?(tab)
        tab.onNavigate?(tab.url)
        let insertAt = activeIndex + 1
        tabs.insert(tab, at: min(insertAt, tabs.count))
        select(tab.id)
        if !isActivePane { tab.reload() }
        return tab
    }

    public func select(_ id: UUID) {
        guard tabs.contains(where: { $0.id == id }) else { return }
        activeTabID = id
        for tab in tabs { tab.setActive(isActivePane && tab.id == id) }
    }

    public func selectNext() {
        let i = (activeIndex + 1) % tabs.count
        select(tabs[i].id)
    }

    public func selectPrevious() {
        let i = (activeIndex - 1 + tabs.count) % tabs.count
        select(tabs[i].id)
    }

    /// 最後の 1 枚は閉じない
    public func close(_ id: UUID) {
        guard tabs.count > 1, let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        let tab = tabs.remove(at: index)
        tab.close()
        closedTabs.append(tab.url)
        if closedTabs.count > closedTabsLimit { closedTabs.removeFirst(closedTabs.count - closedTabsLimit) }
        if activeTabID == id {
            select(tabs[min(index, tabs.count - 1)].id)
        }
    }

    @discardableResult
    public func reopenClosedTab(showHidden: Bool) -> TabState? {
        guard let url = closedTabs.popLast() else { return nil }
        return newTab(at: url, showHidden: showHidden)
    }

    public func moveTab(from source: Int, to destination: Int) {
        guard tabs.indices.contains(source) else { return }
        let tab = tabs.remove(at: source)
        tabs.insert(tab, at: min(max(destination, 0), tabs.count))
    }
}

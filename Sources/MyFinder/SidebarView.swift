import AppKit
import MyFinderCore
import SwiftUI

struct Volume: Identifiable, Hashable {
    var id: URL { url }
    let url: URL
    let name: String
    let isEjectable: Bool
}

struct SidebarView: View {
    @Environment(AppState.self) private var state
    @State private var volumes: [Volume] = []

    var body: some View {
        let current = state.activeTab.url
        List {
            Section("お気に入り") {
                ForEach(state.favorites, id: \.self) { url in
                    SidebarRow(
                        title: displayName(url),
                        systemImage: symbol(for: url),
                        isCurrent: url == current,
                        iconColor: state.favoriteColor(for: url).color
                    ) { go(url) }
                    .contextMenu {
                        Button("新規タブで開く") { state.newTab(at: url) }
                        Picker("色", selection: Binding(
                            get: { state.favoriteColor(for: url) },
                            set: { state.setFavoriteColor($0, for: url) }
                        )) {
                            ForEach(FavoriteColor.allCases, id: \.self) { color in
                                Label { Text(color.title) } icon: { Image(nsImage: color.swatch) }
                                    .tag(color)
                            }
                        }
                        Divider()
                        Button("お気に入りから外す") { state.removeFavorite(url) }
                    }
                }
                .onMove { state.moveFavorites(from: $0, to: $1) }
            }
            .dropDestination(for: URL.self) { urls, _ in
                for url in urls where url.hasDirectoryPath || isDirectory(url) {
                    state.addFavorite(url)
                }
                return true
            }

            Section("場所") {
                ForEach(volumes) { volume in
                    SidebarRow(
                        title: volume.name,
                        systemImage: volume.isEjectable ? "externaldrive" : "internaldrive",
                        isCurrent: volume.url == current,
                        trailing: volume.isEjectable ? AnyView(ejectButton(volume)) : nil
                    ) { go(volume.url) }
                }
            }

            if !state.recents.items.isEmpty {
                Section("最近") {
                    ForEach(state.recents.items.prefix(8), id: \.self) { url in
                        SidebarRow(
                            title: displayName(url),
                            systemImage: "clock",
                            isCurrent: url == current
                        ) { go(url) }
                        .help(url.path)
                        .contextMenu {
                            Button("新規タブで開く") { state.newTab(at: url) }
                            Button("お気に入りに追加") { state.addFavorite(url) }
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .background(Theme.sidebar)
        .environment(\.defaultMinListRowHeight, 26)
        .onAppear {
            // 表示処理の最中に中身を書き換えず、次の周回で読む
            DispatchQueue.main.async(execute: reloadVolumes)
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in reloadVolumes() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in reloadVolumes() }
    }

    private func go(_ url: URL) {
        state.activeTab.navigate(to: url)
    }

    private func ejectButton(_ volume: Volume) -> some View {
        Button {
            do {
                try NSWorkspace.shared.unmountAndEjectDevice(at: volume.url)
            } catch {
                state.errorMessage = "取り出せませんでした: \(error.localizedDescription)"
            }
        } label: {
            Image(systemName: "eject")
                .font(.system(size: 11))
                .foregroundStyle(Theme.secondary)
        }
        .buttonStyle(.plain)
        .help("取り出す")
    }

    private func reloadVolumes() {
        let keys: [URLResourceKey] = [.volumeLocalizedNameKey, .volumeIsEjectableKey, .volumeIsRemovableKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        volumes = urls.map { url in
            let v = try? url.resourceValues(forKeys: Set(keys))
            return Volume(
                url: url,
                name: v?.volumeLocalizedName ?? url.lastPathComponent,
                isEjectable: (v?.volumeIsEjectable ?? false) || (v?.volumeIsRemovable ?? false)
            )
        }
    }

    private func displayName(_ url: URL) -> String {
        FileManager.default.displayName(atPath: url.path)
    }

    private func isDirectory(_ url: URL) -> Bool {
        var d: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &d) && d.boolValue
    }

    private func symbol(for url: URL) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
        // お気に入りは色が見分けやすいよう塗りの記号にする
        switch url.standardizedFileURL {
        case home: return "house.fill"
        case home.appendingPathComponent("Desktop"): return "menubar.dock.rectangle"
        case home.appendingPathComponent("Documents"): return "doc.fill"
        case home.appendingPathComponent("Downloads"): return "arrow.down.circle.fill"
        default: return "folder.fill"
        }
    }
}

struct SidebarRow: View {
    let title: String
    let systemImage: String
    let isCurrent: Bool
    /// 指定があれば常にこの色（お気に入り）。無ければ表示中の場所だけアクセント色
    var iconColor: Color? = nil
    var trailing: AnyView? = nil
    let action: () -> Void

    var body: some View {
        // ボタンにしておくと、VoiceOver などのアクセシビリティ操作（押す）でも移動できる
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: systemImage)
                    .font(.system(size: 13))
                    .foregroundStyle(iconColor ?? (isCurrent ? Theme.accent : Theme.secondary))
                    .frame(width: 18)
                Text(title)
                    .font(Theme.list)
                    .foregroundStyle(isCurrent ? Theme.text : Theme.text.opacity(0.85))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                trailing
            }
            .padding(.vertical, 4)
            .padding(.horizontal, 6)
            .background(
                RoundedRectangle(cornerRadius: 6).fill(isCurrent ? Theme.surface : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

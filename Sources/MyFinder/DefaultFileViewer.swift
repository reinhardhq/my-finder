import AppKit

/// 他のアプリの「Finder で表示」（NSWorkspace の activateFileViewerSelecting / selectFile、`open -R` など）を
/// MyFinder で受ける設定。全体設定の NSFileViewer に自分の識別子を書く。
/// macOS 26 ではフォルダを開く既定のアプリ（public.folder）は Finder 以外に変えられない
/// （LSSetDefaultRoleHandlerForContentType も NSWorkspace.setDefaultApplication も -50 で断られる）ため、
/// `open ~/Downloads` や Finder・Dock の中の操作は Finder のまま
enum DefaultFileViewer {
    private static let key = "NSFileViewer" as CFString

    /// .app として起動している時だけ設定できる（swift run の実行ファイルでは不可）
    static var isAvailable: Bool {
        Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app"
    }

    private static var globalValue: String? {
        CFPreferencesCopyValue(key, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? String
    }

    static var isEnabled: Bool {
        guard isAvailable, let id = Bundle.main.bundleIdentifier else { return false }
        return globalValue == id
    }

    /// 有効にすると自分の識別子を書き、無効にすると項目を消して Finder に戻す
    static func setEnabled(_ enabled: Bool) {
        guard isAvailable, let id = Bundle.main.bundleIdentifier else { return }
        let value: CFString? = enabled ? id as CFString : nil
        CFPreferencesSetValue(key, value, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        CFPreferencesSynchronize(kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    }

    /// このアプリ自身の「Finder で表示」は、上の設定を有効にしていても本物の Finder で表示する。
    /// アプリ単位の設定は全体設定より優先されるので、ここで上書きする。
    /// com.apple.finder と書くと Finder に「開く」として届き、ファイルが既定のアプリで開いてしまう。
    /// 空の値は「代わりのアプリが見つからない」扱いになり、通常の Finder の表示に戻る（その旨の 1 行がログに出る）
    static func keepOwnRevealInFinder() {
        guard isAvailable else { return }
        UserDefaults.standard.set("", forKey: key as String)
    }
}

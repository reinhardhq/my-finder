import Foundation

extension URL {
    /// フォルダの URL を 1 つの表記にそろえる（`.` `..` を解き、末尾 `/` 付き）。
    /// URL の == は文字列比較なので、末尾 `/` の有無で別物扱いになるのを防ぐ
    public var asDirectory: URL {
        URL(fileURLWithPath: standardizedFileURL.path, isDirectory: true)
    }
}

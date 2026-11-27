# my-finder

フルパスが常に見え、パスを打つ・貼るだけで移動できる、自分用の軽量ファイラー（macOS 14 以降）。

- ペインごとのパスバー: 通常はパンくず、`⌘L` でフルパス編集。`Tab` で補完、`Enter` で移動
- `~` / `file://` / 引用符付き / シェルのエスケープ付きのパスをそのまま貼れる。ファイルのパスなら親を開いて選択
- 2 ペイン + ペインごとのタブ（右ペインはタブ列右端のボタンか `⌘\` で閉じて 1 ペインにできる）、Windows 式の切り取り＆貼り付け、反対ペインへのコピー・移動
- 開いているフォルダとその下を名前で検索（`⌘F`）。ファイル / フォルダの絞り込み付き

設計: [docs/design/spec.md](docs/design/spec.md) / テストと計測: [docs/testing.md](docs/testing.md)

## ビルドと起動

```bash
./scripts/install.sh         # ビルドして /Applications/MyFinder.app に置き、LaunchServices に登録
open -a MyFinder             # 以後は Launchpad / Spotlight / Dock からも起動できる

./scripts/bundle.sh          # build/MyFinder.app を作るだけ（release ビルド）
```

- `install.sh` は MyFinder を終了してから実行する（起動中なら止まる）。置き先は `DEST=~/Applications ./scripts/install.sh` で変えられる
- 署名はアドホックなので、別の Mac に持っていくと初回は右クリック →「開く」が必要な場合がある

### アイコン

`assets/icon/icon-art.png`（元の絵）から `assets/icon/AppIcon.icns` を作り、`bundle.sh` が `.app` に入れる。絵を差し替えたら作り直す（Pillow が必要）。

```bash
python3 scripts/make-icon.py
./scripts/install.sh
```

### Finder の代わりに使う

アプリのメニュー（MyFinder）→「他のアプリの「Finder で表示」を MyFinder で開く」を選ぶと、他のアプリの「Finder で表示」や `open -R` が MyFinder に届く。フォルダならそれを、ファイルなら親フォルダを開いて選んだ状態にする（作業中のペインに新しいタブを足し、同じ場所のタブがあればそれを使う）。同じメニューの「「Finder で表示」を Finder に戻す」で元に戻る。

- 中身は全体設定の `NSFileViewer` を書き換えるだけ。手で戻すなら `defaults delete -g NSFileViewer`
- フォルダを開く既定のアプリは macOS 26 では Finder から変えられない（API が拒否する）ため、`open ~/Downloads`・Dock・デスクトップ・Finder のウィンドウ内の操作は Finder のまま
- MyFinder 自身の「Finder で表示」（`⌥⌘R`）は、有効にしていても本物の Finder で表示する
- Finder の右クリック「このアプリケーションで開く」にも MyFinder が出る

前回のタブ・お気に入り・最近の場所は `~/Library/Application Support/my-finder/session.json` に保存される。`MYFINDER_FRESH=1` を付けて起動すると保存内容を読まずに始め、終了しても書き換えない（試し用）。

## 主なショートカット

| 操作 | キー |
| --- | --- |
| パスを入力 | `⌘L` / `⌘⇧G` |
| 補完 / 候補選択 / 移動 / 取り消し | `Tab` / `↑↓` / `Enter` / `Esc` |
| 開く / 上の階層 / 戻る / 進む | `Enter`・`⌘↓` / `⌘↑` / `⌘[` / `⌘]` |
| 新規タブ / 閉じる / 閉じたタブを開く | `⌘T` / `⌘W` / `⌘⇧T` |
| 次のタブ / 前のタブ | `⌘⇧]` / `⌘⇧[` |
| ペイン切替 / 1・2 ペイン | `Tab`（一覧で）/ `⌘\` |
| コピー / 切り取り / 貼り付け | `⌘C` / `⌘X` / `⌘V` |
| 反対ペインへコピー / 移動 | `F5` / `F6` |
| パスをコピー / `~` 表記でコピー | `⌥⌘C` / `⌥⇧⌘C` |
| 名前変更 / 新規フォルダ / 複製 / ゴミ箱 | `F2` / `⌘⇧N` / `⌘D` / `⌘⌫` |
| Quick Look / 隠しファイル | `Space` / `⌘⇧.` |
| フォルダ内を検索 / 結果へ移る / やめる | `⌘F` / `Enter` / `Esc` |
| ターミナルで開く / Finder で表示 | `⌥⌘T` / `⌥⌘R` |

## テスト

```bash
swift test                                                   # 機能テスト
MYFINDER_PERF=1 swift test -c release --filter Performance   # 性能・長時間利用
```

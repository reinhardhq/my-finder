# my-finder

フルパスが常に見え、パスを打つ・貼るだけで移動できる、自分用の軽量ファイラー（macOS 14 以降）。

- ペインごとのパスバー: 通常はパンくず、`⌘L` でフルパス編集。`Tab` で補完、`Enter` で移動
- `~` / `file://` / 引用符付き / シェルのエスケープ付きのパスをそのまま貼れる。ファイルのパスなら親を開いて選択
- 2 ペイン + ペインごとのタブ（右ペインはタブ列右端のボタンか `⌘\` で閉じて 1 ペインにできる）、Windows 式の切り取り＆貼り付け、反対ペインへのコピー・移動
- 開いているフォルダとその下を名前で検索（`⌘F`）。ファイル / フォルダの絞り込み付き
- AI に聞いて探す（`⌘K`）。「先月の請求書の PDF」のように聞くと、Claude Sonnet 5.5 が名前と中身を読んで探し、答えと見つけたファイルを一覧に出す

設計: [docs/design/spec.md](docs/design/spec.md) / テストと計測: [docs/testing.md](docs/testing.md)

## スクリーンショット

2 ペイン + ペインごとのタブ。パスバーはルートからのフルパス（入りきらない時は左端の `«` で上の階層を選べる）

![2 ペインとタブ](docs/images/dual-pane.png)

`⌘L` でフルパスを編集。`Tab` で補完、`Enter` で移動

![パス入力と補完候補](docs/images/path-input.png)

`⌘F` で開いているフォルダの下を名前で検索。見つけた項目の置き場所も出る

![フォルダ内の検索](docs/images/search.png)

`⌘K` で AI に聞いて探す。答えと根拠、見つけたファイルを一覧に出す

![AI に聞いて探す](docs/images/ai-search.png)

画像はデモ用の架空のフォルダ（`/Users/Shared/my-finder-demo`）で撮影した。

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

### AI に聞いて探す

検索欄の右の ✨ か `⌘K` で質問欄を開き、Enter で送る。開いているフォルダとその下を探す。

- Claude Code の CLI（`claude -p`）を、サブスクリプションのログインのまま呼ぶ。API キーは使わない（環境変数にあっても渡さない）。先にターミナルで `claude` を起動してログインしておく
- 使う道具は読み取り専用の Glob / Grep / Read だけ。ユーザー設定のフック・プラグイン・MCP は読み込まない。ファイル名と、読んだファイルの中身は Anthropic に送られる
- 1 回あたり数秒〜数十秒。途中経過（どんな語で探しているか）が帯に出る。× で止めて一覧に戻る
- モデルは `claude-sonnet-5-5`、effort は `medium`（`Sources/MyFinderCore/AIFinder.swift` の `ClaudeCLI`）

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
| AI に聞いて探す | `⌘K` |
| ターミナルで開く / Finder で表示 | `⌥⌘T` / `⌥⌘R` |

## テスト

```bash
swift test                                                   # 機能テスト
MYFINDER_PERF=1 swift test -c release --filter Performance   # 性能・長時間利用
MYFINDER_AI=1 swift test --filter ClaudeCLIIntegrationTests  # 実際の claude CLI を呼ぶ（利用枠を使う）
```

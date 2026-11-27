#!/usr/bin/env bash
# build/MyFinder.app を作り直して /Applications に置き、Launchpad・Spotlight・Dock から起動できるようにする
set -euo pipefail
cd "$(dirname "$0")/.."

./scripts/bundle.sh
DEST="${DEST:-/Applications}/MyFinder.app"

if pgrep -xq MyFinder; then
  echo "MyFinder を終了してから実行してください" >&2
  exit 1
fi

# 古い版のファイルが残らないよう、置き換える前に消す（消すのはこのアプリの .app だけ）
if [ -d "$DEST" ]; then rm -rf "$DEST"; fi
ditto build/MyFinder.app "$DEST"
touch "$DEST"   # Finder / Dock のアイコンキャッシュを更新させる

LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
"$LSREGISTER" -f "$DEST"
echo "installed: $DEST"

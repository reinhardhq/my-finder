#!/usr/bin/env python3
"""assets/icon/icon-art.png（正方形の絵）から macOS 用の AppIcon.icns を作る。

macOS のアイコン規格に合わせ、1024px の画面の中央に 824px の角丸で切り抜き、
下向きの柔らかい影を付ける。Pillow が必要:
    python3 -m pip install Pillow   # または任意の venv
使い方:
    python3 scripts/make-icon.py
"""
import subprocess
import sys
import tempfile
from pathlib import Path

from PIL import Image, ImageChops, ImageDraw, ImageFilter

ROOT = Path(__file__).resolve().parent.parent
SRC = ROOT / "assets/icon/icon-art.png"
OUT_PNG = ROOT / "assets/icon/AppIcon-1024.png"
OUT_ICNS = ROOT / "assets/icon/AppIcon.icns"

CANVAS = 1024
BODY = 824            # Apple の macOS アイコンテンプレートの本体サイズ
OFFSET = (CANVAS - BODY) // 2
CORNER_RATIO = 0.224  # 角の半径 / 本体サイズ（Apple のテンプレート 185/824 に合わせる）
SUPERSAMPLE = 4


def squircle_mask(size: int) -> Image.Image:
    """macOS アイコンの角丸（本体の約 22.4% の半径）。縁はスーパーサンプリングで滑らかに"""
    big = size * SUPERSAMPLE
    mask = Image.new("L", (big, big), 0)
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, big - 1, big - 1), radius=int(big * CORNER_RATIO), fill=255)
    return mask.resize((size, size), Image.LANCZOS)


def build_master() -> Image.Image:
    art = Image.open(SRC).convert("RGBA").resize((BODY, BODY), Image.LANCZOS)
    mask = squircle_mask(BODY)
    body = Image.new("RGBA", (BODY, BODY), (0, 0, 0, 0))
    body.paste(art, (0, 0), mask)

    # 縁にごく薄いハイライト（暗い背景の上でも輪郭が見えるように）
    edge = ImageChops.subtract(mask, mask.filter(ImageFilter.MinFilter(5)))
    highlight = Image.new("RGBA", (BODY, BODY), (255, 255, 255, 0))
    highlight.putalpha(edge.point(lambda v: v * 40 // 255))
    body = Image.alpha_composite(body, highlight)

    canvas = Image.new("RGBA", (CANVAS, CANVAS), (0, 0, 0, 0))
    shadow = Image.new("RGBA", (CANVAS, CANVAS), (0, 0, 0, 0))
    shadow_mask = Image.new("L", (CANVAS, CANVAS), 0)
    shadow_mask.paste(mask, (OFFSET, OFFSET + 12))
    shadow.putalpha(shadow_mask.filter(ImageFilter.GaussianBlur(14)).point(lambda v: v * 0.45))
    canvas = Image.alpha_composite(canvas, shadow)
    canvas.alpha_composite(body, (OFFSET, OFFSET))
    return canvas


def main() -> int:
    if not SRC.exists():
        print(f"見つかりません: {SRC}", file=sys.stderr)
        return 1
    master = build_master()
    master.save(OUT_PNG)

    with tempfile.TemporaryDirectory() as tmp:
        iconset = Path(tmp) / "AppIcon.iconset"
        iconset.mkdir()
        for points in (16, 32, 128, 256, 512):
            for scale in (1, 2):
                px = points * scale
                name = f"icon_{points}x{points}{'@2x' if scale == 2 else ''}.png"
                master.resize((px, px), Image.LANCZOS).save(iconset / name)
        subprocess.run(["iconutil", "-c", "icns", str(iconset), "-o", str(OUT_ICNS)], check=True)
    print(f"作成: {OUT_ICNS}")
    return 0


if __name__ == "__main__":
    sys.exit(main())

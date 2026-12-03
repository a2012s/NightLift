#!/usr/bin/env python3
"""从定稿主 Logo 无锯齿导出 AppIcon / BrandLogo 各倍率。

- 定稿源：assets/NightLift-logo.png（1536²，自带圆角与外围白边/投影）
- 产物：满铺深靛蓝方底，去掉圆角外的白边与黑投影，主体（光圈星夜 + N 字标）保留
- 缩放：仅从定稿源单向 LANCZOS，不做二次放大，避免字标边缘锯齿/白晕

用法：
    python3 assets/make_logo_assets.py
"""

from PIL import Image, ImageDraw

SRC = "assets/NightLift-logo.png"

# 底板垂直渐变（取自定稿源内部采样：上偏亮、下偏暗）
BG_TOP = (17, 24, 54)
BG_BOTTOM = (10, 18, 42)

# 定稿源为 1536²；圆角内接边距源边缘约 55px，圆角半径按此估算
INSSET = 55
CORNER_RADIUS = 170

# 目标产物：(输出路径, 边长)
TARGETS = [
    ("NightLift/Assets.xcassets/BrandLogo.imageset/BrandLogo-1x.png", 512),
    ("NightLift/Assets.xcassets/BrandLogo.imageset/BrandLogo-2x.png", 1024),
    ("NightLift/Assets.xcassets/BrandLogo.imageset/BrandLogo-3x.png", 1536),
    ("NightLift/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png", 1024),
]


def vertical_gradient(size: int) -> Image.Image:
    """生成与定稿源一致的垂直深蓝渐变底板。"""
    grad = Image.new("RGB", (1, size))
    px = grad.load()
    for y in range(size):
        t = y / (size - 1)
        px[0, y] = tuple(
            round(BG_TOP[c] + (BG_BOTTOM[c] - BG_TOP[c]) * t) for c in range(3)
        )
    return grad.resize((size, size))


def main() -> None:
    src = Image.open(SRC).convert("RGBA")
    side = src.size[0]
    assert src.size == (side, side), "定稿源应为正方形"

    # 圆角蒙版：圆角外（含白边/黑投影带）透明，由渐变底板透出
    mask = Image.new("L", (side, side), 0)
    draw = ImageDraw.Draw(mask)
    box = (INSSET, INSSET, side - INSSET, side - INSSET)
    draw.rounded_rectangle(box, radius=CORNER_RADIUS, fill=255)

    # 底板渐变 + 主体合成
    bg = vertical_gradient(side).convert("RGBA")
    composed = bg.copy()
    composed.paste(src, (0, 0), mask)

    for path, size in TARGETS:
        if size == side:
            out = composed.copy()
        else:
            out = composed.resize((size, size), Image.LANCZOS)
        out.save(path, optimize=True)
        print(f"saved {path} ({size}x{size})")


if __name__ == "__main__":
    main()

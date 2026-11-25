#!/usr/bin/env python3
"""用 Swift 精确复刻的菜单栏图形，合成浅/深/透明三版应用图标 + 对比图。

前置：先跑 gen_menubar_glyph.swift 生成 icon-menubar-exact-glyph.png
（竖线/药丸的几何直接来自 App.swift，含 1.35 倍放大与 +1.7 偏移）。
"""
from PIL import Image, ImageDraw, ImageFont
from pathlib import Path

HERE = Path(__file__).resolve().parent
N = 1024
BOX = (102, 102, 922, 922)
RAD = 196

glyph = Image.open(HERE / "icon-menubar-exact-glyph.png").convert("RGBA").resize((N, N), Image.LANCZOS)
gp = glyph.load()


def recolor(ink, dim):
    """按亮度区分实心(ink)与淡(dim)两部分，重新染色，alpha 原样保留。"""
    out = Image.new("RGBA", (N, N), (0, 0, 0, 0))
    op = out.load()
    for y in range(N):
        for x in range(N):
            r, g, b, a = gp[x, y]
            if a == 0:
                continue
            lum = (r + g + b) / 3
            c = dim if lum > 110 else ink
            op[x, y] = (c[0], c[1], c[2], a)
    return out


def rounded_mask():
    m = Image.new("L", (N, N), 0)
    ImageDraw.Draw(m).rounded_rectangle(BOX, radius=RAD, fill=255)
    return m


def base_gradient(top, bottom):
    grad = Image.new("RGB", (N, N))
    d = ImageDraw.Draw(grad)
    for y in range(BOX[1], BOX[3]):
        p = (y - BOX[1]) / (BOX[3] - BOX[1])
        c = tuple(int(top[i] * (1 - p) + bottom[i] * p) for i in range(3))
        d.line([(BOX[0], y), (BOX[2], y)], fill=c)
    rgba = grad.convert("RGBA")
    rgba.putalpha(rounded_mask())
    d = ImageDraw.Draw(rgba)
    d.rounded_rectangle(BOX, radius=RAD, outline=(255, 255, 255, 60), width=3)
    return rgba


def make_light():
    img = base_gradient((250, 251, 253), (228, 232, 239))
    img.alpha_composite(recolor((28, 34, 44), (168, 176, 190)))
    return img


def make_dark():
    img = base_gradient((60, 66, 76), (20, 23, 29))
    img.alpha_composite(recolor((255, 255, 255), (150, 156, 168)))
    return img


def make_clear():
    # 透明底：把图形整体放大约 1.25 倍，四周仍留透明边
    g = glyph.resize((int(N * 1.22), int(N * 1.22)), Image.LANCZOS)
    out = Image.new("RGBA", (N, N), (0, 0, 0, 0))
    out.paste(g, (-(int(N * 1.22) - N) // 2, -(int(N * 1.22) - N) // 2))
    return out


def make_compare():
    items = [
        ("icon.png", "现在", "三层元素，偏复杂"),
        ("icon-menubar-light.png", "菜单栏款 · 浅", "白底深图"),
        ("icon-menubar-dark.png", "菜单栏款 · 深", "黑底白图"),
        ("icon-menubar-clear.png", "菜单栏款 · 透明", "纯图形"),
    ]
    cw, thumb = 560, 520
    sheet = Image.new("RGB", (cw * 4, 620), (238, 239, 242))
    d = ImageDraw.Draw(sheet)
    try:
        f1 = ImageFont.truetype("/System/Library/Fonts/STHeiti Medium.ttc", 26)
        f2 = ImageFont.truetype("/System/Library/Fonts/STHeiti Medium.ttc", 18)
    except OSError:
        f1 = f2 = ImageFont.load_default()
    for i, (name, title, sub) in enumerate(items):
        im = Image.open(HERE / name).convert("RGBA").resize((thumb, thumb), Image.LANCZOS)
        cell = Image.new("RGBA", (cw, 540), (238, 239, 242, 255))
        cell.alpha_composite(im, ((cw - thumb) // 2, 6))
        sheet.paste(cell.convert("RGB"), (i * cw, 0))
        d.text((i * cw + 24, 552), title, font=f1, fill=(30, 32, 36))
        d.text((i * cw + 24, 586), sub, font=f2, fill=(110, 114, 122))
    sheet.save(HERE / "icon-menubar-compare.png")
    print("saved icon-menubar-compare.png")


if __name__ == "__main__":
    for name, img in [
        ("icon-menubar-light.png", make_light()),
        ("icon-menubar-dark.png", make_dark()),
        ("icon-menubar-clear.png", make_clear()),
    ]:
        img.save(HERE / name)
        print("saved", name)
    make_compare()

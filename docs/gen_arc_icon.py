#!/usr/bin/env python3
"""按小夭 2026-11-25 01.43 截图的造型做应用图标：
左侧圆弧刻度 + 三颗带圆点的药丸 + 每颗左侧短刻度。

相对截图的两处修正：
1) 圆弧反向：截图是中间往左凸的 "("，改成跟真机拨盘一致的中间往右凸 ")"；
2) 更圆润：用真正的圆弧（圆心在左侧、半径 260、扫角 ±66°）而不是目测曲线。

输出：
  icon-arc-light.png  / icon-arc-dark.png / icon-arc-clear.png
  icon-arc-compare.png（新版浅/深/透明 + 上一版菜单栏款浅色 对比）
"""
from PIL import Image, ImageDraw, ImageFont
from pathlib import Path
import math

HERE = Path(__file__).resolve().parent
N = 1024
SS = 4                      # 超采样
S = N * SS
BOX = (102 * SS, 102 * SS, 922 * SS, 922 * SS)
RAD = 196 * SS

# ---- 几何（1024 坐标系，按截图比例换算）----
# 圆弧：圆心在画面左侧外，" ) " 形，中间最靠右
ARC_CX, ARC_CY, ARC_R = 78, 466, 232
ARC_A0, ARC_A1 = -66, 66
ARC_W = 18

PILLS = [
    # (rect, 主色 key, 圆点 r)
    ((426, 168, 840, 305), "dim", 36),      # 上
    ((428, 418, 840, 558), "ink", 42),      # 中（选中）
    ((428, 704, 839, 838), "dim", 36),      # 下
]
DASHES = [
    (334, 223, 384, 238, "dash"),           # 上短刻度
    (337, 474, 369, 492, "dash"),           # 中短刻度·淡段
    (369, 474, 421, 492, "ink"),            # 中短刻度·实段（连到药丸）
    (334, 759, 384, 774, "dash"),           # 下短刻度
]

PALETTES = {
    "light": dict(bg_top=(250, 251, 253), bg_bot=(228, 232, 239),
                  arc=(201, 201, 207), ink=(36, 36, 39),
                  dim=(138, 138, 141), dot_dim=(176, 178, 186),
                  dot_ink=(255, 255, 255), dash=(180, 182, 190)),
    "dark":  dict(bg_top=(60, 66, 76), bg_bot=(20, 23, 29),
                  arc=(150, 156, 168), ink=(248, 248, 250),
                  dim=(110, 116, 128), dot_dim=(176, 182, 194),
                  dot_ink=(36, 36, 39), dash=(150, 156, 168)),
    "clear": dict(bg_top=None, bg_bot=None,
                  arc=(168, 174, 186), ink=(36, 36, 39),
                  dim=(138, 138, 141), dot_dim=(190, 192, 198),
                  dot_ink=(255, 255, 255), dash=(168, 174, 186)),
}


def sc(v):
    return int(round(v * SS))


def rounded_mask():
    m = Image.new("L", (S, S), 0)
    ImageDraw.Draw(m).rounded_rectangle(BOX, radius=RAD, fill=255)
    return m


def base_gradient(top, bottom):
    grad = Image.new("RGB", (S, S))
    d = ImageDraw.Draw(grad)
    x0, y0, x1, y1 = BOX
    for y in range(y0, y1):
        p = (y - y0) / (y1 - y0)
        c = tuple(int(top[i] * (1 - p) + bottom[i] * p) for i in range(3))
        d.line([(x0, y), (x1, y)], fill=c)
    rgba = grad.convert("RGBA")
    rgba.putalpha(rounded_mask())
    d = ImageDraw.Draw(rgba)
    d.rounded_rectangle(BOX, radius=RAD, outline=(255, 255, 255, 60), width=3 * SS)
    return rgba.resize((N, N), Image.LANCZOS)


def draw_glyph(pal):
    """在高分辨率透明画布上画整套图形，返回 1024 RGBA。"""
    img = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    color = lambda key: tuple(pal[key]) + (255,)

    # 1) 圆弧：真圆采样，round 端点
    pts = []
    steps = 240
    for i in range(steps + 1):
        a = math.radians(ARC_A0 + (ARC_A1 - ARC_A0) * i / steps)
        x = ARC_CX + ARC_R * math.cos(a)
        y = ARC_CY - ARC_R * math.sin(a)   # -sin：a 从负到正时 y 从上到下
        pts.append((sc(x), sc(y)))
    d.line(pts, fill=color("arc"), width=sc(ARC_W), joint="curve")
    for px, py in (pts[0], pts[-1]):
        rr = sc(ARC_W / 2)
        d.ellipse((px - rr, py - rr, px + rr, py + rr), fill=color("arc"))

    # 2) 短刻度
    for x0, y0, x1, y1, key in DASHES:
        d.rounded_rectangle((sc(x0), sc(y0), sc(x1), sc(y1)),
                            radius=sc((y1 - y0) / 2), fill=color(key))

    # 3) 三颗药丸 + 圆点
    for (x0, y0, x1, y1), key, r in PILLS:
        d.rounded_rectangle((sc(x0), sc(y0), sc(x1), sc(y1)),
                            radius=sc((y1 - y0) / 2), fill=color(key))
        cx, cy = (x0 + x1) / 2, (y0 + y1) / 2
        dot = "dot_ink" if key == "ink" else "dot_dim"
        d.ellipse((sc(cx - r), sc(cy - r), sc(cx + r), sc(cy + r)), fill=color(dot))

    return img.resize((N, N), Image.LANCZOS)


def make(kind):
    pal = PALETTES[kind]
    glyph = draw_glyph(pal)
    if kind == "clear":
        # 透明底：整体放大一点，四周留边
        g = glyph.resize((int(N * 1.16), int(N * 1.16)), Image.LANCZOS)
        out = Image.new("RGBA", (N, N), (0, 0, 0, 0))
        off = (int(N * 1.16) - N) // 2
        out.paste(g, (-off, -off))
        return out
    img = base_gradient(pal["bg_top"], pal["bg_bot"])
    img.alpha_composite(glyph)
    return img


def make_compare():
    items = [
        ("icon-arc-light.png", "弧形款 · 浅", "弧向右凸 · 真正的圆弧"),
        ("icon-arc-dark.png", "弧形款 · 深", "黑底白图"),
        ("icon-arc-clear.png", "弧形款 · 透明", "纯图形"),
        ("icon-menubar-light.png", "上一版 · 浅", "竖线款（对比）"),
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
    sheet.save(HERE / "icon-arc-compare.png")
    print("saved icon-arc-compare.png")


if __name__ == "__main__":
    for kind in ("light", "dark", "clear"):
        name = f"icon-arc-{kind}.png"
        make(kind).save(HERE / name)
        print("saved", name)
    make_compare()

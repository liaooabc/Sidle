#!/usr/bin/env python3
"""把 App.swift 里的菜单栏图标几何（竖线 + 三颗药丸）放大成应用图标预览。

菜单栏基准坐标在 18x18 里：
  竖线  x=2.2 y=4.2 w=2.0 h=9.6
  上药丸 x=6.5 y=4.5  w=4.3 h=1.6   淡
  中药丸 x=7.2 y=8.15 w=5.2 h=1.7   实心、更靠右（暗示弧线）
  下药丸 x=6.5 y=11.9 w=4.3 h=1.6   淡
这里是同一组相对比例，只放大到 1024 图标里。

输出：
  icon-menubar-light.png  浅底深图
  icon-menubar-dark.png   深底浅图
  icon-menubar-clear.png  透明底纯图形
  icon-menubar-compare.png 与当前图标的三方对比
"""
from PIL import Image, ImageDraw, ImageFont, ImageFilter
from pathlib import Path

HERE = Path(__file__).resolve().parent
S = 4  # 超采样
N = 1024 * S

# 主体圆角方块：1024 画布留 102 边距（跟官方 icns 一致）
BOX = (102 * S, 102 * S, 922 * S, 922 * S)
RAD = 196 * S

# 菜单栏图案中心 (7.3, 9) → 图标中心 (512, 512)，放大系数
K = 44.0 * S
CX, CY = 512.0 * S, 512.0 * S
MX, MY = 7.3, 9.0


def icon_pt(x, y):
    return (CX + (x - MX) * K, CY + (y - MY) * K)


def pill(d, x, y, w, h, color, alpha=1.0):
    x0, y0 = icon_pt(x, y)
    rw, rh = w * K, h * K
    box = (x0, y0, x0 + rw, y0 + rh)
    r = rh / 2
    if alpha >= 1:
        d.rounded_rectangle(box, radius=r, fill=color)
    else:
        layer = Image.new("RGBA", (N, N), (0, 0, 0, 0))
        ld = ImageDraw.Draw(layer)
        ld.rounded_rectangle(box, radius=r, fill=color)
        a = layer.getchannel("A").point(lambda v: int(v * alpha))
        layer.putalpha(a)
        d.bitmap((0, 0), layer)


def rounded_mask():
    m = Image.new("L", (N, N), 0)
    ImageDraw.Draw(m).rounded_rectangle(BOX, radius=RAD, fill=255)
    return m


def base_gradient(top, bottom):
    grad = Image.new("RGB", (N, N))
    gd = ImageDraw.Draw(grad)
    for y in range(BOX[1], BOX[3]):
        p = (y - BOX[1]) / (BOX[3] - BOX[1])
        c = tuple(int(top[i] * (1 - p) + bottom[i] * p) for i in range(3))
        gd.line([(BOX[0], y), (BOX[2], y)], fill=c)
    rgba = grad.convert("RGBA")
    rgba.putalpha(rounded_mask())   # 关键：圆角外必须透明，否则会露出黑边
    return rgba


def draw_glyph(img, color, dim_color=None):
    d = ImageDraw.Draw(img)
    # 贴边竖线
    pill(d, 2.2, 4.2, 2.0, 9.6, color)
    # 三颗药丸：中间实心、上下淡一档（用实色灰，缩到 32pt 仍可辨）
    dim = 0.42
    pill(d, 6.5, 4.5, 4.3, 1.6, dim_color or color, 1.0 if dim_color else dim)
    pill(d, 7.2, 8.15, 5.2, 1.7, color, 1.0)
    pill(d, 6.5, 11.9, 4.3, 1.6, dim_color or color, 1.0 if dim_color else dim)
    return img


def finish(img, name):
    out = img.resize((1024, 1024), Image.LANCZOS)
    out.save(HERE / name)
    print("saved", name)


def make_light():
    img = Image.new("RGBA", (N, N), (0, 0, 0, 0))
    base = base_gradient((250, 251, 253), (228, 232, 239))
    # 内侧顶部高光
    hi = Image.new("RGBA", (N, N), (0, 0, 0, 0))
    hd = ImageDraw.Draw(hi)
    hd.rounded_rectangle(BOX, radius=RAD, fill=(255, 255, 255, 0))
    for i in range(26):
        bd = tuple(v - i * S for v in BOX)
        hd.rounded_rectangle(bd, radius=RAD - i * S, outline=(255, 255, 255, 9), width=S)
    base = Image.alpha_composite(base, hi)
    # 外描边 + 轻阴影
    sd = ImageDraw.Draw(base)
    sd.rounded_rectangle(BOX, radius=RAD, outline=(255, 255, 255, 235), width=3 * S)
    img.alpha_composite(base)
    draw_glyph(img, (28, 34, 44, 255), (168, 176, 190, 255))
    return img


def make_dark():
    img = Image.new("RGBA", (N, N), (0, 0, 0, 0))
    base = base_gradient((60, 66, 76), (20, 23, 29))
    sd = ImageDraw.Draw(base)
    sd.rounded_rectangle(BOX, radius=RAD, outline=(255, 255, 255, 48), width=3 * S)
    img.alpha_composite(base)
    draw_glyph(img, (255, 255, 255, 255))
    return img


def make_clear():
    img = Image.new("RGBA", (N, N), (0, 0, 0, 0))
    # 透明底：图形放大到铺满九成画布
    global K, CX, CY
    ok, oc, om = K, CX, CY
    K, CX, CY = 92.0 * S, 512.0 * S, 512.0 * S
    draw_glyph(img, (28, 34, 44, 255))
    K, CX, CY = ok, oc, om
    return img


def make_compare():
    cur = Image.open(HERE / "icon.png").convert("RGBA").resize((520, 520), Image.LANCZOS)
    light = Image.open(HERE / "icon-menubar-light.png").convert("RGBA").resize((520, 520), Image.LANCZOS)
    dark = Image.open(HERE / "icon-menubar-dark.png").convert("RGBA").resize((520, 520), Image.LANCZOS)
    clear = Image.open(HERE / "icon-menubar-clear.png").convert("RGBA").resize((520, 520), Image.LANCZOS)
    cw = 560
    sheet = Image.new("RGB", (cw * 4, 620), (238, 239, 242))
    d = ImageDraw.Draw(sheet)
    try:
        font = ImageFont.truetype("/System/Library/Fonts/STHeiti Medium.ttc", 26)
        small = ImageFont.truetype("/System/Library/Fonts/STHeiti Medium.ttc", 18)
    except OSError:
        font = small = ImageFont.load_default()
    for i, (im, title, sub) in enumerate([
        (cur, "现在", "三层元素，偏复杂"),
        (light, "菜单栏款 · 浅", "白底深图"),
        (dark, "菜单栏款 · 深", "黑底白图"),
        (clear, "菜单栏款 · 透明", "纯图形"),
    ]):
        x = i * cw
        bg = Image.new("RGBA", (cw, 540), (238, 239, 242, 255))
        bg.alpha_composite(im, ((cw - 520) // 2, 6))
        sheet.paste(bg.convert("RGB"), (x, 0))
        d.text((x + 24, 552), title, font=font, fill=(30, 32, 36))
        d.text((x + 24, 586), sub, font=small, fill=(110, 114, 122))
    sheet.save(HERE / "icon-menubar-compare.png")
    print("saved icon-menubar-compare.png")


if __name__ == "__main__":
    finish(make_light(), "icon-menubar-light.png")
    finish(make_dark(), "icon-menubar-dark.png")
    finish(make_clear(), "icon-menubar-clear.png")
    make_compare()

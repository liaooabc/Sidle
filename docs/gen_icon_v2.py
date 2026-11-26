#!/usr/bin/env python3
"""两版精简应用图标预览：只保留「竖线 + 三颗药丸」这一组识别符号。

A 版「留白 · 浅」：白底深图，扁平干净
B 版「夜色 · 深」：深底浅图，沉稳质感

几何沿用菜单栏图标（竖线 + 三药丸），去掉弧形刻度、药丸里的圆点/灰条、连接线。
只出预览，不改动工程图标资源。
"""
from PIL import Image, ImageDraw, ImageFont
from pathlib import Path

HERE = Path(__file__).resolve().parent
S = 4
N = 1024 * S

BOX = (102 * S, 102 * S, 922 * S, 922 * S)
RAD = 196 * S

K = 44.0 * S
CX, CY = 512.0 * S, 512.0 * S
MX, MY = 7.3, 9.0


def icon_pt(x, y):
    return (CX + (x - MX) * K, CY + (y - MY) * K)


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
    rgba.putalpha(rounded_mask())
    return rgba


def add_pill(img, x, y, w, h, color):
    lay = Image.new("RGBA", (N, N), (0, 0, 0, 0))
    ld = ImageDraw.Draw(lay)
    x0, y0 = icon_pt(x, y)
    rw, rh = w * K, h * K
    ld.rounded_rectangle((x0, y0, x0 + rw, y0 + rh), radius=rh / 2, fill=color)
    img.alpha_composite(lay)


def draw_glyph(img, main, dim):
    add_pill(img, 2.2, 4.2, 2.0, 9.6, main)     # 左侧竖线
    add_pill(img, 6.5, 4.5, 4.3, 1.6, dim)      # 上药丸（淡）
    add_pill(img, 7.2, 8.15, 5.2, 1.7, main)    # 中药丸（实心）
    add_pill(img, 6.5, 11.9, 4.3, 1.6, dim)     # 下药丸（淡）


def inner_highlight(base, strength):
    hi = Image.new("RGBA", (N, N), (0, 0, 0, 0))
    hd = ImageDraw.Draw(hi)
    for i in range(22):
        bd = tuple(v - i * S for v in BOX)
        hd.rounded_rectangle(bd, radius=RAD - i * S,
                             outline=(255, 255, 255, strength), width=S)
    return Image.alpha_composite(base, hi)


def make_light():
    img = Image.new("RGBA", (N, N), (0, 0, 0, 0))
    base = inner_highlight(base_gradient((252, 253, 255), (233, 237, 243)), 10)
    sd = ImageDraw.Draw(base)
    sd.rounded_rectangle(BOX, radius=RAD, outline=(255, 255, 255, 230), width=3 * S)
    img.alpha_composite(base)
    draw_glyph(img, (36, 42, 52, 255), (170, 178, 190, 255))
    return img


def make_dark():
    img = Image.new("RGBA", (N, N), (0, 0, 0, 0))
    base = inner_highlight(base_gradient((58, 65, 78), (18, 21, 28)), 6)
    sd = ImageDraw.Draw(base)
    sd.rounded_rectangle(BOX, radius=RAD, outline=(255, 255, 255, 40), width=3 * S)
    img.alpha_composite(base)
    draw_glyph(img, (248, 250, 252, 255), (255, 255, 255, 115))
    return img


def finish(img, name):
    img.resize((1024, 1024), Image.LANCZOS).save(HERE / name)
    print("saved", name)


def make_compare():
    cur = Image.open(HERE / "icon.png").convert("RGBA").resize((440, 440), Image.LANCZOS)
    a = Image.open(HERE / "icon-v2-light.png").convert("RGBA").resize((440, 440), Image.LANCZOS)
    b = Image.open(HERE / "icon-v2-dark.png").convert("RGBA").resize((440, 440), Image.LANCZOS)
    cw = 480
    sheet = Image.new("RGB", (cw * 3, 560), (240, 241, 244))
    d = ImageDraw.Draw(sheet)
    try:
        font = ImageFont.truetype("/System/Library/Fonts/STHeiti Medium.ttc", 24)
        small = ImageFont.truetype("/System/Library/Fonts/STHeiti Medium.ttc", 17)
    except OSError:
        font = small = ImageFont.load_default()
    for i, (im, title, sub) in enumerate([
        (cur, "现在", "元素多、偏复杂"),
        (a, "A 留白 · 浅", "白底深图，扁平干净"),
        (b, "B 夜色 · 深", "深底浅图，沉稳质感"),
    ]):
        bg = Image.new("RGBA", (cw, 460), (240, 241, 244, 255))
        bg.alpha_composite(im, ((cw - 440) // 2, 6))
        sheet.paste(bg.convert("RGB"), (i * cw, 0))
        d.text((i * cw + 20, 478), title, font=font, fill=(28, 30, 34))
        d.text((i * cw + 20, 516), sub, font=small, fill=(110, 114, 122))
    sheet.save(HERE / "icon-v2-compare.png")
    print("saved icon-v2-compare.png")


if __name__ == "__main__":
    finish(make_light(), "icon-v2-light.png")
    finish(make_dark(), "icon-v2-dark.png")
    make_compare()

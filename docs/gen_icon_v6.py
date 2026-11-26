#!/usr/bin/env python3
"""多版图标候选，均基于「左胶囊 + 右月牙开两道缝」这一咬合结构。

变化维度：圆底色（墨黑 / 靛蓝 / 深紫 / 青绿）、是否带白色方底、
图形反相（白圆黑图）、缝的粗细、胶囊长短。全部透明背景，另出铺浅底示意。
"""
from PIL import Image, ImageDraw, ImageFont, ImageChops
from pathlib import Path

HERE = Path(__file__).resolve().parent
S = 4
N = 1024 * S


def sc(v):
    return int(round(v * S))


CIRCLE = (sc(512), sc(508), sc(258))
BOX = (sc(102), sc(102), sc(922), sc(922))
RAD = sc(196)


def bezier_points(segments, n=64):
    pts = []
    for p0, p1, p2, p3 in segments:
        for i in range(n + 1):
            t = i / n
            u = 1 - t
            x = u**3*p0[0] + 3*u*u*t*p1[0] + 3*u*t*t*p2[0] + t**3*p3[0]
            y = u**3*p0[1] + 3*u*u*t*p1[1] + 3*u*t*t*p2[1] + t**3*p3[1]
            pts.append((sc(x), sc(y)))
    return pts


def shape(gap=9, cap_top=325, cap_bottom=695):
    """左胶囊 + 右月牙；gap 控制两道缝半厚，cap_* 控制胶囊长短。"""
    m = Image.new("L", (N, N), 0)
    d = ImageDraw.Draw(m)
    d.rounded_rectangle((sc(345), sc(cap_top), sc(435), sc(cap_bottom)),
                        radius=sc(45), fill=255)
    poly = bezier_points([
        ((460, 352), (470, 330), (512, 328), (538, 348)),
        ((538, 348), (640, 380), (700, 470), (695, 510)),
        ((695, 510), (690, 580), (600, 650), (460, 668)),
        ((460, 668), (476, 580), (476, 440), (460, 352)),
    ])
    d.polygon(poly, fill=255)
    for y in (455, 555):
        d.rectangle((sc(450), sc(y-gap), sc(710), sc(y+gap)), fill=0)
    return m


def white_square():
    m = Image.new("L", (N, N), 0)
    ImageDraw.Draw(m).rounded_rectangle(BOX, radius=RAD, fill=255)
    return m


def render(circle_top, circle_bottom, glyph_color, shape_mask, with_square=False):
    img = Image.new("RGBA", (N, N), (0, 0, 0, 0))
    if with_square:
        sq = white_square()
        base = Image.new("RGBA", (N, N), (250, 250, 252, 255))
        base.putalpha(sq)
        img.alpha_composite(base)

    cx, cy, r = CIRCLE
    cb = (cx-r, cy-r, cx+r, cy+r)
    cmask = Image.new("L", (N, N), 0)
    ImageDraw.Draw(cmask).ellipse(cb, fill=255)

    grad = Image.new("RGB", (N, N))
    gd = ImageDraw.Draw(grad)
    for y in range(cb[1], cb[3]):
        p = (y-cb[1]) / (cb[3]-cb[1])
        gd.line([(cb[0], y), (cb[2], y)],
                fill=tuple(int(circle_top[i]*(1-p) + circle_bottom[i]*p)
                           for i in range(3)))
    circ = grad.convert("RGBA")
    circ.putalpha(cmask)

    light = Image.new("RGBA", (N, N), (0, 0, 0, 0))
    ld = ImageDraw.Draw(light)
    for i in range(7):
        ib = (cb[0]+sc(i*2), cb[1]+sc(i*2), cb[2]-sc(i*2), cb[3]-sc(i*2))
        ld.arc(ib, start=188, end=352, fill=(255, 255, 255, 12), width=sc(2))
    light.putalpha(ImageChops.multiply(light.getchannel("A"), cmask))
    circ = Image.alpha_composite(circ, light)
    img.alpha_composite(circ)

    glyph = Image.new("RGBA", (N, N), glyph_color)
    glyph.putalpha(ImageChops.multiply(shape_mask, cmask))
    img.alpha_composite(glyph)
    return img.resize((1024, 1024), Image.LANCZOS)


def on_bg(im, bg, name):
    canv = Image.new("RGBA", im.size, bg)
    canv.alpha_composite(im)
    canv.convert("RGB").save(HERE / name)


VARIANTS = [
    ("icon-v6-ink.png",      "墨黑 · 经典",   (56, 60, 66),   (16, 18, 23),   (255, 255, 255, 255), False, dict(gap=9)),
    ("icon-v6-square.png",   "墨黑 · 带白底", (56, 60, 66),   (16, 18, 23),   (255, 255, 255, 255), True,  dict(gap=9)),
    ("icon-v6-indigo.png",   "深靛蓝",        (58, 72, 122),  (18, 24, 54),   (255, 255, 255, 255), False, dict(gap=9)),
    ("icon-v6-purple.png",   "深紫",          (78, 54, 104),  (26, 16, 40),   (255, 255, 255, 255), False, dict(gap=9)),
    ("icon-v6-teal.png",     "青绿",          (32, 98, 94),   (8, 32, 36),    (255, 255, 255, 255), False, dict(gap=9)),
    ("icon-v6-white.png",    "白圆黑图",      (255, 255, 255), (238, 240, 244), (30, 34, 42, 255),   False, dict(gap=9)),
    ("icon-v6-thingap.png",  "墨黑 · 细缝",   (56, 60, 66),   (16, 18, 23),   (255, 255, 255, 255), False, dict(gap=5)),
    ("icon-v6-shortcap.png", "墨黑 · 短胶囊", (56, 60, 66),   (16, 18, 23),   (255, 255, 255, 255), False, dict(gap=9, cap_top=372, cap_bottom=648)),
]


def make_compare():
    cw, ch, cols = 400, 470, 4
    rows = (len(VARIANTS) + cols - 1) // cols
    sheet = Image.new("RGB", (cw*cols, ch*rows), (228, 230, 235))
    d = ImageDraw.Draw(sheet)
    try:
        font = ImageFont.truetype("/System/Library/Fonts/STHeiti Medium.ttc", 21)
        small = ImageFont.truetype("/System/Library/Fonts/STHeiti Medium.ttc", 14)
    except OSError:
        font = small = ImageFont.load_default()
    for i, (name, title, *_rest) in enumerate(VARIANTS):
        im = Image.open(HERE / name).convert("RGBA").resize((360, 360), Image.LANCZOS)
        col, row = i % cols, i // cols
        x, y = col*cw, row*ch
        bg = Image.new("RGBA", (cw, 400), (228, 230, 235, 255))
        bg.alpha_composite(im, ((cw-360)//2, 8))
        sheet.paste(bg.convert("RGB"), (x, y))
        d.text((x+16, y+408), title, font=font, fill=(28, 30, 34))
        d.text((x+16, y+440), name[7:-4], font=small, fill=(120, 124, 132))
    sheet.save(HERE / "icon-v6-compare.png")
    print("saved icon-v6-compare.png")


if __name__ == "__main__":
    for name, title, top, bottom, glyph, sq, kw in VARIANTS:
        im = render(top, bottom, glyph, shape(**kw), with_square=sq)
        im.save(HERE / name)
        on_bg(im, (228, 230, 235, 255), name.replace(".png", "-onlight.png"))
        print("saved", name)
    make_compare()

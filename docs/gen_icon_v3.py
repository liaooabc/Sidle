#!/usr/bin/env python3
"""两版「流动性」应用图标预览。

设计语言借鉴参考图：白底圆角方 + 中央深墨大圆（渐变/内高光/投影）
+ 圆内白色镂空（左胶囊、右月牙），靠曲线、渐变、投影做出立体与流动感。
图形为原创几何，不描摹参考图的具体标识。

A「墨圆 · 静」：贴近参考图，形状端正，纯墨色
B「墨圆 · 动」：月牙更弯、尖角更甩，深墨带冷蓝渐变
"""
from PIL import Image, ImageDraw, ImageFont, ImageFilter, ImageChops
from pathlib import Path

HERE = Path(__file__).resolve().parent
S = 4
N = 1024 * S


def sc(v):
    return int(round(v * S))


BOX = (sc(102), sc(102), sc(922), sc(922))
RAD = sc(196)
CIRCLE = (sc(512), sc(508), sc(258))   # cx, cy, r


def rounded_mask(box=BOX, rad=RAD):
    m = Image.new("L", (N, N), 0)
    ImageDraw.Draw(m).rounded_rectangle(box, radius=rad, fill=255)
    return m


def bezier_points(segments, n=56):
    pts = []
    for p0, p1, p2, p3 in segments:
        for i in range(n + 1):
            t = i / n
            u = 1 - t
            x = u**3*p0[0] + 3*u*u*t*p1[0] + 3*u*t*t*p2[0] + t**3*p3[0]
            y = u**3*p0[1] + 3*u*u*t*p1[1] + 3*u*t*t*p2[1] + t**3*p3[1]
            pts.append((sc(x), sc(y)))
    return pts


def make_base():
    base = Image.new("RGB", (N, N), (255, 255, 255))
    bd = ImageDraw.Draw(base)
    for y in range(BOX[1], BOX[3]):
        p = (y - BOX[1]) / (BOX[3] - BOX[1])
        bd.line([(BOX[0], y), (BOX[2], y)],
                fill=(int(255 - 9*p), int(255 - 9*p), int(255 - 7*p)))
    base = base.convert("RGBA")
    base.putalpha(rounded_mask())
    hi = Image.new("RGBA", (N, N), (0, 0, 0, 0))
    hd = ImageDraw.Draw(hi)
    for i in range(24):
        b = tuple(v - sc(i) for v in BOX)
        hd.rounded_rectangle(b, radius=RAD - sc(i),
                             outline=(255, 255, 255, 10), width=S)
    return Image.alpha_composite(base, hi)


def make_circle(top, bottom):
    cx, cy, r = CIRCLE
    cb = (cx - r, cy - r, cx + r, cy + r)
    cmask = Image.new("L", (N, N), 0)
    ImageDraw.Draw(cmask).ellipse(cb, fill=255)

    grad = Image.new("RGB", (N, N))
    gd = ImageDraw.Draw(grad)
    for y in range(cb[1], cb[3]):
        p = (y - cb[1]) / (cb[3] - cb[1])
        c = tuple(int(top[i]*(1-p) + bottom[i]*p) for i in range(3))
        gd.line([(cb[0], y), (cb[2], y)], fill=c)
    circ = grad.convert("RGBA")
    circ.putalpha(cmask)

    # 圆内上缘高光 + 下缘微反光
    light = Image.new("RGBA", (N, N), (0, 0, 0, 0))
    ld = ImageDraw.Draw(light)
    for i in range(7):
        ib = (cb[0] + sc(i*2), cb[1] + sc(i*2), cb[2] - sc(i*2), cb[3] - sc(i*2))
        ld.arc(ib, start=188, end=352, fill=(255, 255, 255, 12), width=sc(2))
        ld.arc(ib, start=8, end=172, fill=(190, 205, 225, 6), width=sc(2))
    light.putalpha(ImageChops.multiply(light.getchannel("A"), cmask))
    circ = Image.alpha_composite(circ, light)
    return circ, cmask


def make_shape_mask(variant):
    mask = Image.new("L", (N, N), 0)
    d = ImageDraw.Draw(mask)

    if variant == "a":
        # 左胶囊：上宽下略收
        d.rounded_rectangle((sc(358), sc(330), sc(478), sc(694)),
                            radius=sc(59), fill=255)
        # 右月牙：小圆头 → 外弧 → 内弧收回，底端成尖
        poly = bezier_points([
            ((596, 382), (622, 376), (648, 388), (648, 416)),
            ((648, 416), (742, 452), (738, 650), (568, 752)),
            ((568, 752), (566, 610), (574, 448), (596, 382)),
        ])
    else:
        # B 版：胶囊略窄，月牙外弧更鼓、尖角更向左下甩
        d.rounded_rectangle((sc(366), sc(336), sc(478), sc(700)),
                            radius=sc(55), fill=255)
        poly = bezier_points([
            ((592, 374), (620, 368), (650, 382), (650, 412)),
            ((650, 412), (756, 448), (748, 672), (548, 760)),
            ((548, 760), (552, 608), (566, 440), (592, 374)),
        ])
    d.polygon(poly, fill=255)
    return mask


def make_icon(variant, top, bottom):
    img = Image.new("RGBA", (N, N), (0, 0, 0, 0))
    img.alpha_composite(make_base())

    circ, cmask = make_circle(top, bottom)

    # 大圆投到底白底上的柔和阴影
    csh = cmask.filter(ImageFilter.GaussianBlur(sc(18)))
    csh = Image.new("L", (N, N), 0) if False else csh
    shifted = Image.new("L", (N, N), 0)
    shifted.paste(csh, (0, sc(14)))
    shadow = Image.new("RGBA", (N, N), (0, 0, 0, 0))
    shadow.putalpha(shifted.point(lambda v: int(v * 0.16)))
    img.alpha_composite(shadow)
    img.alpha_composite(circ)

    smask = make_shape_mask(variant)
    smask = ImageChops.multiply(smask, cmask)

    # 镂空的内投影：偏移 + 模糊，做出「挖进圆里」的立体感
    soft = smask.filter(ImageFilter.GaussianBlur(sc(8)))
    drop = Image.new("L", (N, N), 0)
    drop.paste(soft, (0, sc(10)))
    drop = ImageChops.multiply(drop, cmask)
    inner_shadow = Image.new("RGBA", (N, N), (0, 0, 0, 0))
    inner_shadow.putalpha(drop.point(lambda v: int(v * 0.42)))
    img.alpha_composite(inner_shadow)

    white = Image.new("RGBA", (N, N), (255, 255, 255, 255))
    white.putalpha(smask)
    img.alpha_composite(white)
    return img.resize((1024, 1024), Image.LANCZOS)


def finish(img, name):
    img.save(HERE / name)
    print("saved", name)


def make_compare():
    cur = Image.open(HERE / "icon.png").convert("RGBA").resize((440, 440), Image.LANCZOS)
    a = Image.open(HERE / "icon-v3-still.png").convert("RGBA").resize((440, 440), Image.LANCZOS)
    b = Image.open(HERE / "icon-v3-flow.png").convert("RGBA").resize((440, 440), Image.LANCZOS)
    cw = 480
    sheet = Image.new("RGB", (cw*3, 560), (240, 241, 244))
    d = ImageDraw.Draw(sheet)
    try:
        font = ImageFont.truetype("/System/Library/Fonts/STHeiti Medium.ttc", 24)
        small = ImageFont.truetype("/System/Library/Fonts/STHeiti Medium.ttc", 17)
    except OSError:
        font = small = ImageFont.load_default()
    for i, (im, title, sub) in enumerate([
        (cur, "现在", "元素多、偏死板"),
        (a, "A 墨圆 · 静", "贴近参考，曲线圆润"),
        (b, "B 墨圆 · 动", "弧度更甩，带冷色"),
    ]):
        bg = Image.new("RGBA", (cw, 460), (240, 241, 244, 255))
        bg.alpha_composite(im, ((cw - 440)//2, 6))
        sheet.paste(bg.convert("RGB"), (i*cw, 0))
        d.text((i*cw + 20, 478), title, font=font, fill=(28, 30, 34))
        d.text((i*cw + 20, 516), sub, font=small, fill=(110, 114, 122))
    sheet.save(HERE / "icon-v3-compare.png")
    print("saved icon-v3-compare.png")


if __name__ == "__main__":
    finish(make_icon("a", (56, 60, 66), (16, 18, 23)), "icon-v3-still.png")
    finish(make_icon("b", (42, 54, 66), (11, 17, 25)), "icon-v3-flow.png")
    make_compare()

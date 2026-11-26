#!/usr/bin/env python3
"""两版「流动性 + 软件识别度」应用图标预览。

壳：借鉴参考图的质感——白底圆角方 + 中央深墨大圆（渐变/内高光/投影）
    + 白色镂空带内阴影。
字：Sidle 自己的符号——游标竖线 + 三颗药丸，三颗沿弧线错落排布，
    中间最长最实、上下短而淡，胶囊形圆润，像拨盘转到某一帧。

A「墨圆 · 静」：纯墨渐变，弧度适中，端正
B「墨圆 · 动」：冷蓝渐变，弧度更弯、中间药丸更长，动势更强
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

    light = Image.new("RGBA", (N, N), (0, 0, 0, 0))
    ld = ImageDraw.Draw(light)
    for i in range(7):
        ib = (cb[0] + sc(i*2), cb[1] + sc(i*2), cb[2] - sc(i*2), cb[3] - sc(i*2))
        ld.arc(ib, start=188, end=352, fill=(255, 255, 255, 12), width=sc(2))
        ld.arc(ib, start=8, end=172, fill=(190, 205, 225, 6), width=sc(2))
    light.putalpha(ImageChops.multiply(light.getchannel("A"), cmask))
    circ = Image.alpha_composite(circ, light)
    return circ, cmask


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


def arc_band(d, ctrl, w, value=255):
    """沿贝塞尔中心线画一条等宽、圆头的粗弧（游标）。"""
    pts = bezier_points([ctrl])
    half = sc(w / 2)
    left, right = [], []
    for i, p in enumerate(pts):
        a = pts[max(0, i-1)]
        b = pts[min(len(pts)-1, i+1)]
        dx, dy = b[0] - a[0], b[1] - a[1]
        length = (dx*dx + dy*dy) ** 0.5 or 1.0
        nx, ny = -dy / length, dx / length
        left.append((p[0] + nx*half, p[1] + ny*half))
        right.append((p[0] - nx*half, p[1] - ny*half))
    d.polygon(left + right[::-1], fill=value)
    for p in (pts[0], pts[-1]):
        d.ellipse((p[0]-half, p[1]-half, p[0]+half, p[1]+half), fill=value)


def make_shape_mask(variant):
    mask = Image.new("L", (N, N), 0)
    d = ImageDraw.Draw(mask)

    def pill(x, y, w, h, value=255):
        d.rounded_rectangle((sc(x), sc(y), sc(x+w), sc(y+h)),
                            radius=sc(h/2), fill=value)

    if variant == "a":
        # 游标：短粗、向右微弯的弧；整组图形在黑圆内居中
        arc_band(d, ((366, 412), (382, 464), (382, 552), (366, 604)), 30)
        # 三药丸沿 ) 弧错落：上淡 / 中实且最长 / 下淡
        pill(398, 384, 182, 44, 168)
        pill(434, 479, 242, 48, 255)
        pill(398, 588, 182, 44, 168)
    else:
        # B 版：弧更弯，中间更长，上下两颗更靠左
        pill(324, 366, 24, 294)
        pill(360, 388, 182, 44, 168)
        pill(430, 484, 252, 50, 255)
        pill(360, 604, 182, 44, 168)
    return mask


def make_icon(variant, top, bottom):
    img = Image.new("RGBA", (N, N), (0, 0, 0, 0))
    img.alpha_composite(make_base())

    circ, cmask = make_circle(top, bottom)

    # 大圆投到底白底上的柔和阴影
    csh = cmask.filter(ImageFilter.GaussianBlur(sc(18)))
    shifted = Image.new("L", (N, N), 0)
    shifted.paste(csh, (0, sc(14)))
    shadow = Image.new("RGBA", (N, N), (0, 0, 0, 0))
    shadow.putalpha(shifted.point(lambda v: int(v * 0.16)))
    img.alpha_composite(shadow)
    img.alpha_composite(circ)

    smask = ImageChops.multiply(make_shape_mask(variant), cmask)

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
    a = Image.open(HERE / "icon-v4-still.png").convert("RGBA").resize((440, 440), Image.LANCZOS)
    b = Image.open(HERE / "icon-v4-flow.png").convert("RGBA").resize((440, 440), Image.LANCZOS)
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
        (a, "A 墨圆 · 静", "竖线+三药丸，端正"),
        (b, "B 墨圆 · 动", "弧更弯，动势更强"),
    ]):
        bg = Image.new("RGBA", (cw, 460), (240, 241, 244, 255))
        bg.alpha_composite(im, ((cw - 440)//2, 6))
        sheet.paste(bg.convert("RGB"), (i*cw, 0))
        d.text((i*cw + 20, 478), title, font=font, fill=(28, 30, 34))
        d.text((i*cw + 20, 516), sub, font=small, fill=(110, 114, 122))
    sheet.save(HERE / "icon-v4-compare.png")
    print("saved icon-v4-compare.png")


def make_cutout():
    """只留黑色圆盘，圆内元素从盘上抠成透明镂空，背景全透明。"""
    circ, cmask = make_circle((56, 60, 66), (16, 18, 23))
    smask = ImageChops.multiply(make_shape_mask("a"), cmask)
    # 元素一律完全抠空（含原本淡一档的上下药丸）
    smask = smask.point(lambda v: 255 if v > 0 else 0)
    circ.putalpha(ImageChops.subtract(cmask, smask))
    return circ.resize((1024, 1024), Image.LANCZOS)


def make_invert():
    """镂空版反色：白圆 + 实心黑色弧/三药丸，背景透明。"""
    cx, cy, r = CIRCLE
    cb = (cx - r, cy - r, cx + r, cy + r)

    img = Image.new("RGBA", (N, N), (0, 0, 0, 0))
    cmask = Image.new("L", (N, N), 0)
    ImageDraw.Draw(cmask).ellipse(cb, fill=255)

    # 白圆：顶部纯白 → 底部微灰，细描边勾出边界
    grad = Image.new("RGB", (N, N), (255, 255, 255))
    gd = ImageDraw.Draw(grad)
    for y in range(cb[1], cb[3]):
        p = (y - cb[1]) / (cb[3] - cb[1])
        gd.line([(cb[0], y), (cb[2], y)],
                fill=(int(255 - 12*p), int(255 - 12*p), int(255 - 11*p)))
    circ = grad.convert("RGBA")
    circ.putalpha(cmask)
    ed = ImageDraw.Draw(circ)
    ed.ellipse(cb, outline=(208, 212, 220, 255), width=sc(2))
    img.alpha_composite(circ)

    # 元素：全部实心黑（含原本淡一档的上下药丸）
    smask = make_shape_mask("a").point(lambda v: 255 if v > 0 else 0)
    smask = ImageChops.multiply(smask, cmask)
    glyph = Image.new("RGBA", (N, N), (30, 34, 42, 255))
    glyph.putalpha(smask)
    img.alpha_composite(glyph)
    return img.resize((1024, 1024), Image.LANCZOS)


if __name__ == "__main__":
    finish(make_icon("a", (56, 60, 66), (16, 18, 23)), "icon-v4-still.png")
    finish(make_icon("b", (42, 54, 66), (11, 17, 25)), "icon-v4-flow.png")
    finish(make_cutout(), "icon-v4-cutout.png")
    finish(make_invert(), "icon-v4-invert.png")
    make_compare()

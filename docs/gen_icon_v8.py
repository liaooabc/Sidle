#!/usr/bin/env python3
"""推倒重来的三个方向，各出一版。白圆 + 黑图形，透明背景。

1 轨道+药丸：不闭合圆弧轨道 + 几颗药丸，一颗高亮
2 S 形流动：两条弧带盘成 S，负空间是 S
3 菜单图标整体立体版：竖线 + 三药丸紧密排成一整块，圆润有厚度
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


def bg_circle(img):
    cx, cy, r = CIRCLE
    cb = (cx-r, cy-r, cx+r, cy+r)
    cmask = Image.new("L", (N, N), 0)
    ImageDraw.Draw(cmask).ellipse(cb, fill=255)
    grad = Image.new("RGB", (N, N), (255, 255, 255))
    gd = ImageDraw.Draw(grad)
    for y in range(cb[1], cb[3]):
        p = (y-cb[1]) / (cb[3]-cb[1])
        gd.line([(cb[0], y), (cb[2], y)],
                fill=(int(255-12*p), int(255-12*p), int(255-11*p)))
    circ = grad.convert("RGBA")
    circ.putalpha(cmask)
    ed = ImageDraw.Draw(circ)
    ed.ellipse(cb, outline=(208, 212, 220, 255), width=sc(2))
    img.alpha_composite(circ)
    return cmask


def render(shape_mask):
    img = Image.new("RGBA", (N, N), (0, 0, 0, 0))
    cmask = bg_circle(img)
    glyph = Image.new("RGBA", (N, N), (30, 34, 42, 255))
    glyph.putalpha(ImageChops.multiply(shape_mask, cmask))
    img.alpha_composite(glyph)
    return img.resize((1024, 1024), Image.LANCZOS)


def arc_points(cx, cy, r, a0, a1, n=100):
    import math
    pts = []
    for i in range(n+1):
        a = math.radians(a0 + (a1-a0)*i/n)
        pts.append((cx + r*math.cos(a), cy + r*math.sin(a)))
    return pts


def pill_on_arc(d, cx, cy, r, angle, w, h, value=255):
    """在圆弧某角度放一颗沿切线方向的药丸。"""
    import math
    a = math.radians(angle)
    x = cx + r*math.cos(a)
    y = cy + r*math.sin(a)
    rw, rh = sc(w), sc(h)
    # 用带旋转的圆角矩形：画在临时层再旋转
    layer = Image.new("L", (N, N), 0)
    ld = ImageDraw.Draw(layer)
    ld.rounded_rectangle((sc(x-rw/2), sc(y-rh/2), sc(x+rw/2), sc(y+rh/2)),
                         radius=sc(rh/2), fill=value)
    rot = layer.rotate(-(angle+90), resample=Image.BICUBIC, center=(sc(x), sc(y)))
    d.bitmap((0, 0), rot, fill=value)


# ---------- 方向 1：轨道 + 药丸 ----------
def dir1():
    m = Image.new("L", (N, N), 0)
    d = ImageDraw.Draw(m)
    cx, cy = 512, 508
    r = 170
    # 不闭合圆弧轨道：右侧开口的 C 形（像拨盘侧面）
    pts = arc_points(cx, cy, r, 55, 305, n=140)
    d.line([(sc(x), sc(y)) for x, y in pts], fill=140, width=sc(20), joint="curve")
    for x, y in (pts[0], pts[-1]):
        d.ellipse((sc(x)-sc(10), sc(y)-sc(10), sc(x)+sc(10), sc(y)+sc(10)), fill=140)
    # 轨道上三颗药丸，一颗高亮；药丸沿切线、贴轨道均匀排布
    for ang, w, h, val in [(95, 74, 28, 255), (180, 74, 28, 120), (265, 74, 28, 120)]:
        pill_on_arc(d, cx, cy, r, ang, w, h, val)
    return m


# ---------- 方向 2：S 形流动 ----------
def dir2():
    m = Image.new("L", (N, N), 0)
    d = ImageDraw.Draw(m)
    # 一条连续 S 曲线：顶部 (560,340) → 右鼓 → 中心 → 左鼓 → 底部 (464,676)
    p0 = (560, 340)
    p1 = (700, 440)
    p2 = (324, 576)
    p3 = (464, 676)
    pts = []
    for i in range(121):
        t = i/120
        u = 1-t
        x = u**3*p0[0] + 3*u*u*t*p1[0] + 3*u*t*t*p2[0] + t**3*p3[0]
        y = u**3*p0[1] + 3*u*u*t*p1[1] + 3*u*t*t*p2[1] + t**3*p3[1]
        pts.append((sc(x), sc(y)))
    d.line(pts, fill=255, width=sc(48), joint="curve")
    for x, y in (p0, p3):
        d.ellipse((sc(x)-sc(24), sc(y)-sc(24), sc(x)+sc(24), sc(y)+sc(24)), fill=255)
    return m


# ---------- 方向 3：菜单图标整体立体版 ----------
def dir3():
    m = Image.new("L", (N, N), 0)
    d = ImageDraw.Draw(m)
    # 一根游标竖线（圆润）
    d.rounded_rectangle((sc(318), sc(400), sc(344), sc(616)), radius=sc(13), fill=255)
    # 三颗药丸沿弧线紧密排成一整块，彼此几乎相接
    pills = [
        (372, 396, 168, 52, 150),
        (400, 476, 232, 56, 255),
        (372, 560, 168, 52, 150),
    ]
    for x, y, w, h, v in pills:
        d.rounded_rectangle((sc(x), sc(y), sc(x+w), sc(y+h)), radius=sc(h/2), fill=v)
    return m


def on_bg(im, name):
    canv = Image.new("RGBA", im.size, (228, 230, 235, 255))
    canv.alpha_composite(im)
    canv.convert("RGB").save(HERE / name)


def make_compare():
    ims = [Image.open(HERE / f"icon-v8-dir{i}.png").convert("RGBA").resize((440, 440), Image.LANCZOS)
           for i in (1, 2, 3)]
    cw = 480
    sheet = Image.new("RGB", (cw*3, 560), (228, 230, 235))
    d = ImageDraw.Draw(sheet)
    try:
        font = ImageFont.truetype("/System/Library/Fonts/STHeiti Medium.ttc", 24)
        small = ImageFont.truetype("/System/Library/Fonts/STHeiti Medium.ttc", 17)
    except OSError:
        font = small = ImageFont.load_default()
    for i, (im, title, sub) in enumerate([
        (ims[0], "方向 1 · 轨道+药丸", "一眼是转盘选择"),
        (ims[1], "方向 2 · S 形流动", "极简有品牌感"),
        (ims[2], "方向 3 · 整体药丸", "最像软件"),
    ]):
        bg = Image.new("RGBA", (cw, 460), (228, 230, 235, 255))
        bg.alpha_composite(im, ((cw-440)//2, 6))
        sheet.paste(bg.convert("RGB"), (i*cw, 0))
        d.text((i*cw+20, 478), title, font=font, fill=(28, 30, 34))
        d.text((i*cw+20, 516), sub, font=small, fill=(110, 114, 122))
    sheet.save(HERE / "icon-v8-compare.png")
    print("saved icon-v8-compare.png")


if __name__ == "__main__":
    for i, fn in enumerate((dir1, dir2, dir3), 1):
        im = render(fn())
        im.save(HERE / f"icon-v8-dir{i}.png")
        on_bg(im, f"icon-v8-dir{i}-onlight.png")
        print("saved", f"icon-v8-dir{i}.png")
    make_compare()

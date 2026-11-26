#!/usr/bin/env python3
"""两版「咬合成整体」图标预览：白圆 + 黑色图形，透明背景。

方案一「贴合」：游标弧贴住三颗药丸，四者共用一条向右凸的走势，
    右端连成月牙状轮廓，间距压到极小。
方案二「两形」：只做两个形状——左胶囊当游标，右月牙当列表，
    月牙里开两道细缝暗示三颗药丸（最接近参考图的整体感）。
"""
from PIL import Image, ImageDraw, ImageFont, ImageChops
from pathlib import Path

HERE = Path(__file__).resolve().parent
S = 4
N = 1024 * S


def sc(v):
    return int(round(v * S))


CIRCLE = (sc(512), sc(508), sc(258))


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
    pts = bezier_points([ctrl])
    half = sc(w / 2)
    left, right = [], []
    for i, p in enumerate(pts):
        a = pts[max(0, i-1)]
        b = pts[min(len(pts)-1, i+1)]
        dx, dy = b[0]-a[0], b[1]-a[1]
        length = (dx*dx + dy*dy) ** 0.5 or 1.0
        nx, ny = -dy/length, dx/length
        left.append((p[0]+nx*half, p[1]+ny*half))
        right.append((p[0]-nx*half, p[1]-ny*half))
    d.polygon(left + right[::-1], fill=value)
    for p in (pts[0], pts[-1]):
        d.ellipse((p[0]-half, p[1]-half, p[0]+half, p[1]+half), fill=value)


def make_white_circle():
    cx, cy, r = CIRCLE
    cb = (cx-r, cy-r, cx+r, cy+r)
    cmask = Image.new("L", (N, N), 0)
    ImageDraw.Draw(cmask).ellipse(cb, fill=255)
    grad = Image.new("RGB", (N, N), (255, 255, 255))
    gd = ImageDraw.Draw(grad)
    for y in range(cb[1], cb[3]):
        p = (y - cb[1]) / (cb[3] - cb[1])
        gd.line([(cb[0], y), (cb[2], y)],
                fill=(int(255-12*p), int(255-12*p), int(255-11*p)))
    circ = grad.convert("RGBA")
    circ.putalpha(cmask)
    ed = ImageDraw.Draw(circ)
    ed.ellipse(cb, outline=(208, 212, 220, 255), width=sc(2))
    return circ, cmask


def shape_unified():
    m = Image.new("L", (N, N), 0)
    d = ImageDraw.Draw(m)
    arc_band(d, ((406, 400), (422, 455), (422, 565), (406, 620)), 30)
    d.rounded_rectangle((sc(421), sc(390), sc(570), sc(460)), radius=sc(35), fill=255)
    d.rounded_rectangle((sc(438), sc(470), sc(670), sc(540)), radius=sc(35), fill=255)
    d.rounded_rectangle((sc(421), sc(550), sc(570), sc(620)), radius=sc(35), fill=255)
    return m


def shape_two():
    m = Image.new("L", (N, N), 0)
    d = ImageDraw.Draw(m)
    d.rounded_rectangle((sc(345), sc(325), sc(435), sc(695)), radius=sc(45), fill=255)
    poly = bezier_points([
        ((460, 352), (470, 330), (512, 328), (538, 348)),
        ((538, 348), (640, 380), (700, 470), (695, 510)),
        ((695, 510), (690, 580), (600, 650), (460, 668)),
        ((460, 668), (476, 580), (476, 440), (460, 352)),
    ])
    d.polygon(poly, fill=255)
    for y in (455, 555):
        d.rectangle((sc(450), sc(y-9), sc(710), sc(y+9)), fill=0)
    return m


def render(mask):
    circ, cmask = make_white_circle()
    img = Image.new("RGBA", (N, N), (0, 0, 0, 0))
    img.alpha_composite(circ)
    glyph = Image.new("RGBA", (N, N), (30, 34, 42, 255))
    glyph.putalpha(ImageChops.multiply(mask, cmask))
    img.alpha_composite(glyph)
    return img.resize((1024, 1024), Image.LANCZOS)


def on_bg(im, bg, name):
    canv = Image.new("RGBA", im.size, bg)
    canv.alpha_composite(im)
    canv.convert("RGB").save(HERE / name)
    print("saved", name)


def make_compare():
    old = Image.open(HERE / "icon-v4-invert.png").convert("RGBA").resize((440, 440), Image.LANCZOS)
    a = Image.open(HERE / "icon-v5-unified.png").convert("RGBA").resize((440, 440), Image.LANCZOS)
    b = Image.open(HERE / "icon-v5-two.png").convert("RGBA").resize((440, 440), Image.LANCZOS)
    cw = 480
    sheet = Image.new("RGB", (cw*3, 560), (228, 230, 235))
    d = ImageDraw.Draw(sheet)
    try:
        font = ImageFont.truetype("/System/Library/Fonts/STHeiti Medium.ttc", 24)
        small = ImageFont.truetype("/System/Library/Fonts/STHeiti Medium.ttc", 17)
    except OSError:
        font = small = ImageFont.load_default()
    for i, (im, title, sub) in enumerate([
        (old, "上一版", "四个形状分散"),
        (a, "方案一 · 贴合", "弧贴药丸，连成月牙"),
        (b, "方案二 · 两形", "胶囊+月牙，开缝暗示"),
    ]):
        bg = Image.new("RGBA", (cw, 460), (228, 230, 235, 255))
        bg.alpha_composite(im, ((cw-440)//2, 6))
        sheet.paste(bg.convert("RGB"), (i*cw, 0))
        d.text((i*cw+20, 478), title, font=font, fill=(28, 30, 34))
        d.text((i*cw+20, 516), sub, font=small, fill=(110, 114, 122))
    sheet.save(HERE / "icon-v5-compare.png")
    print("saved icon-v5-compare.png")


def render_dark(mask):
    """黑白互换：黑圆 + 白色图形，背景透明。"""
    cx, cy, r = CIRCLE
    cb = (cx-r, cy-r, cx+r, cy+r)
    cmask = Image.new("L", (N, N), 0)
    ImageDraw.Draw(cmask).ellipse(cb, fill=255)

    grad = Image.new("RGB", (N, N))
    gd = ImageDraw.Draw(grad)
    for y in range(cb[1], cb[3]):
        p = (y - cb[1]) / (cb[3] - cb[1])
        gd.line([(cb[0], y), (cb[2], y)],
                fill=(int(56-40*p), int(60-42*p), int(66-43*p)))
    circ = grad.convert("RGBA")
    circ.putalpha(cmask)

    light = Image.new("RGBA", (N, N), (0, 0, 0, 0))
    ld = ImageDraw.Draw(light)
    for i in range(7):
        ib = (cb[0]+sc(i*2), cb[1]+sc(i*2), cb[2]-sc(i*2), cb[3]-sc(i*2))
        ld.arc(ib, start=188, end=352, fill=(255, 255, 255, 12), width=sc(2))
    light.putalpha(ImageChops.multiply(light.getchannel("A"), cmask))
    circ = Image.alpha_composite(circ, light)

    img = Image.new("RGBA", (N, N), (0, 0, 0, 0))
    img.alpha_composite(circ)
    glyph = Image.new("RGBA", (N, N), (255, 255, 255, 255))
    glyph.putalpha(ImageChops.multiply(mask, cmask))
    img.alpha_composite(glyph)
    return img.resize((1024, 1024), Image.LANCZOS)


if __name__ == "__main__":
    a = render(shape_unified())
    b = render(shape_two())
    a.save(HERE / "icon-v5-unified.png")
    b.save(HERE / "icon-v5-two.png")
    print("saved icon-v5-unified.png / icon-v5-two.png")
    on_bg(a, (228, 230, 235, 255), "icon-v5-unified-onlight.png")
    on_bg(b, (228, 230, 235, 255), "icon-v5-two-onlight.png")
    dark = render_dark(shape_two())
    dark.save(HERE / "icon-v5-two-invert.png")
    print("saved icon-v5-two-invert.png")
    on_bg(dark, (228, 230, 235, 255), "icon-v5-two-invert-onlight.png")
    on_bg(dark, (45, 48, 56, 255), "icon-v5-two-invert-ondark.png")
    make_compare()

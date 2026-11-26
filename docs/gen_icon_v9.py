#!/usr/bin/env python3
"""方向 3 微调：竖线加粗、缩短、改成向右微弯的弧；药丸不动。"""
from PIL import Image, ImageDraw, ImageFont, ImageChops
from gen_icon_v6 import sc, N, HERE, bezier_points
from gen_icon_v8 import render


def arc_band(d, ctrl, w, value=255):
    pts = bezier_points([ctrl])
    half = sc(w/2)
    left, right = [], []
    for i, p in enumerate(pts):
        a, b = pts[max(0, i-1)], pts[min(len(pts)-1, i+1)]
        dx, dy = b[0]-a[0], b[1]-a[1]
        length = (dx*dx + dy*dy) ** 0.5 or 1.0
        nx, ny = -dy/length, dx/length
        left.append((p[0]+nx*half, p[1]+ny*half))
        right.append((p[0]-nx*half, p[1]-ny*half))
    d.polygon(left + right[::-1], fill=value)
    for p in (pts[0], pts[-1]):
        d.ellipse((p[0]-half, p[1]-half, p[0]+half, p[1]+half), fill=value)


# 整体等比放大：以圆心为中心，把「椭圆游标 + 三颗药丸」这一组铺满圆内
ZOOM = 1.7
CX, CY = 512, 508


def Z(x, y):
    return (CX + (x - CX) * ZOOM, CY + (y - CY) * ZOOM)


def dir3_new():
    m = Image.new("L", (N, N), 0)
    d = ImageDraw.Draw(m)
    # 游标：与菜单栏一致的直椭圆，位置随之放大
    x0, y0 = Z(387, 444)
    x1, y1 = Z(423, 576)
    d.ellipse((sc(x0), sc(y0), sc(x1), sc(y1)), fill=255)
    # 三颗药丸：相对位置、长短层次不变，整体等比放大
    for x, y, w, h, v in [
        (429, 396, 130, 52, 150),
        (457, 476, 180, 56, 255),
        (429, 560, 130, 52, 150),
    ]:
        ax, ay = Z(x, y)
        bx, by = Z(x + w, y + h)
        d.rounded_rectangle((sc(ax), sc(ay), sc(bx), sc(by)),
                            radius=sc(h * ZOOM / 2), fill=v)
    return m


def on_bg(im, name):
    canv = Image.new("RGBA", im.size, (228, 230, 235, 255))
    canv.alpha_composite(im)
    canv.convert("RGB").save(HERE / name)


def make_compare():
    old = Image.open(HERE / "icon-v9-dir3-beforezoom.png").convert("RGBA").resize((440, 440), Image.LANCZOS)
    new = Image.open(HERE / "icon-v9-dir3.png").convert("RGBA").resize((440, 440), Image.LANCZOS)
    cw = 480
    sheet = Image.new("RGB", (cw*2, 560), (228, 230, 235))
    d = ImageDraw.Draw(sheet)
    try:
        font = ImageFont.truetype("/System/Library/Fonts/STHeiti Medium.ttc", 24)
        small = ImageFont.truetype("/System/Library/Fonts/STHeiti Medium.ttc", 17)
    except OSError:
        font = small = ImageFont.load_default()
    for i, (im, title, sub) in enumerate([
        (old, "放大前", "整组居中，留白偏多"),
        (new, "整体放大铺满", "相对位置不变"),
    ]):
        bg = Image.new("RGBA", (cw, 460), (228, 230, 235, 255))
        bg.alpha_composite(im, ((cw-440)//2, 6))
        sheet.paste(bg.convert("RGB"), (i*cw, 0))
        d.text((i*cw+20, 478), title, font=font, fill=(28, 30, 34))
        d.text((i*cw+20, 516), sub, font=small, fill=(110, 114, 122))
    sheet.save(HERE / "icon-v9-compare.png")
    print("saved icon-v9-compare.png")


if __name__ == "__main__":
    im = render(dir3_new())
    im.save(HERE / "icon-v9-dir3.png")
    print("saved icon-v9-dir3.png")
    on_bg(im, "icon-v9-dir3-onlight.png")
    make_compare()

#!/usr/bin/env python3
"""只加大月牙外弧鼓度的预览；其余（尖角、直边、缝、白圆黑图配色）完全不动。

对比图：原版（icon-v6-white.png） vs 外弧鼓度加大版。
"""
from PIL import Image, ImageDraw, ImageFont
from gen_icon_v6 import sc, N, HERE, bezier_points, render


def shape_bulge():
    m = Image.new("L", (N, N), 0)
    d = ImageDraw.Draw(m)
    d.rounded_rectangle((sc(345), sc(325), sc(435), sc(695)),
                        radius=sc(45), fill=255)
    poly = bezier_points([
        ((460, 352), (470, 330), (512, 328), (538, 348)),
        # 外弧上半：控制点右推 700 -> 742
        ((538, 348), (652, 378), (742, 465), (738, 505)),
        # 外弧下半：控制点右推 690/600 -> 732/620
        ((738, 505), (732, 585), (620, 655), (460, 668)),
        # 内弧不变
        ((460, 668), (476, 580), (476, 440), (460, 352)),
    ])
    d.polygon(poly, fill=255)
    # 缝右端跟着加长，才能切透鼓出的月牙
    for y in (455, 555):
        d.rectangle((sc(450), sc(y-9), sc(750), sc(y+9)), fill=0)
    return m


def on_bg(im, bg, name):
    canv = Image.new("RGBA", im.size, bg)
    canv.alpha_composite(im)
    canv.convert("RGB").save(HERE / name)


def make_compare():
    old = Image.open(HERE / "icon-v6-white.png").convert("RGBA").resize((440, 440), Image.LANCZOS)
    new = Image.open(HERE / "icon-v7-bulge.png").convert("RGBA").resize((440, 440), Image.LANCZOS)
    cw = 480
    sheet = Image.new("RGB", (cw*2, 560), (228, 230, 235))
    d = ImageDraw.Draw(sheet)
    try:
        font = ImageFont.truetype("/System/Library/Fonts/STHeiti Medium.ttc", 24)
        small = ImageFont.truetype("/System/Library/Fonts/STHeiti Medium.ttc", 17)
    except OSError:
        font = small = ImageFont.load_default()
    for i, (im, title, sub) in enumerate([
        (old, "原版", "外弧较平"),
        (new, "外弧鼓度加大", "月牙更饱满"),
    ]):
        bg = Image.new("RGBA", (cw, 460), (228, 230, 235, 255))
        bg.alpha_composite(im, ((cw-440)//2, 6))
        sheet.paste(bg.convert("RGB"), (i*cw, 0))
        d.text((i*cw+20, 478), title, font=font, fill=(28, 30, 34))
        d.text((i*cw+20, 516), sub, font=small, fill=(110, 114, 122))
    sheet.save(HERE / "icon-v7-compare.png")
    print("saved icon-v7-compare.png")


if __name__ == "__main__":
    im = render((255, 255, 255), (238, 240, 244),
                (30, 34, 42, 255), shape_bulge())
    im.save(HERE / "icon-v7-bulge.png")
    print("saved icon-v7-bulge.png")
    on_bg(im, (228, 230, 235, 255), "icon-v7-bulge-onlight.png")
    make_compare()

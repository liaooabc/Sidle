#!/usr/bin/env python3
"""深色版：沿用 gen_icon_v10 的分层光影逻辑，只把配色换成
「深石墨冷蓝玻璃盘 + 冷白元件」，用于 .icon 的 dark/tinted 特化。
浅色版继续用 gen_icon_v10 输出的 icon-v10-liquid-glass.png。
"""
from PIL import Image, ImageDraw, ImageFilter, ImageChops
from gen_icon_v10 import (
    sc, N, HERE, CX, CY, R, layer, vgrad, shapes, on_bg, make_compare,
)

# 深色版配色
GLASS = (236, 243, 252)          # 元件冷白


def glass_disc_dark(img):
    cb = (sc(CX - R), sc(CY - R), sc(CX + R), sc(CY + R))
    cmask = Image.new("L", (N, N), 0)
    ImageDraw.Draw(cmask).ellipse(cb, fill=255)

    # 外投影：深色盘在深背景上也要有边界，投影更重
    sh = ImageChops.offset(cmask, 0, sc(9))
    sh = sh.filter(ImageFilter.GaussianBlur(sc(19)))
    sh = sh.point(lambda v: v * 120 // 255)
    img.alpha_composite(layer(sh, (4, 6, 12)))

    # 盘体：冷石墨渐变，顶部带冷蓝、底部更深
    disc = vgrad((64, 73, 88), (27, 33, 45), (CX-R, CY-R, CX+R, CY+R))
    disc.putalpha(cmask)
    img.alpha_composite(disc)

    # 盘内边缘一圈冷光内高光
    ring = Image.new("L", (N, N), 0)
    ImageDraw.Draw(ring).ellipse(
        (cb[0]+sc(3), cb[1]+sc(3), cb[2]-sc(3), cb[3]-sc(3)),
        outline=255, width=sc(7),
    )
    ring = ImageChops.multiply(ring, cmask).filter(ImageFilter.GaussianBlur(sc(5)))
    img.alpha_composite(layer(ring, (176, 200, 232), 140))

    # 顶部弧形环境反光
    hi = Image.new("L", (N, N), 0)
    ImageDraw.Draw(hi).arc(
        (cb[0]+sc(8), cb[1]+sc(8), cb[2]-sc(8), cb[3]-sc(8)),
        225, 315, fill=255, width=sc(13),
    )
    hi = hi.filter(ImageFilter.GaussianBlur(sc(10)))
    hi = ImageChops.multiply(hi, cmask)
    img.alpha_composite(layer(hi, (206, 224, 246), 135))

    # 底部内反光：暗示盘体厚度
    lo = Image.new("L", (N, N), 0)
    ImageDraw.Draw(lo).arc(
        (cb[0]+sc(4), cb[1]+sc(4), cb[2]-sc(4), cb[3]-sc(4)),
        45, 135, fill=255, width=sc(10),
    )
    lo = lo.filter(ImageFilter.GaussianBlur(sc(9)))
    lo = ImageChops.multiply(lo, cmask)
    img.alpha_composite(layer(lo, (96, 118, 152), 95))

    # 一圈冷蓝边界
    ed = Image.new("L", (N, N), 0)
    ImageDraw.Draw(ed).ellipse(cb, outline=255, width=sc(2))
    img.alpha_composite(layer(ed, (124, 146, 182), 170))
    return cmask


def glass_piece_dark(img, mask, elev, alpha):
    # 投在下层的阴影：深色盘上用更深的冷黑
    sh = ImageChops.offset(mask, sc(2), sc(5 + 7*elev))
    sh = sh.filter(ImageFilter.GaussianBlur(sc(7 + 9*elev)))
    sh = sh.point(lambda v: int(v * (0.26 + 0.20*elev)))
    img.alpha_composite(layer(sh, (2, 4, 9)))

    # 玻璃主体：冷白上亮下暗，透出盘体的冷灰
    body = vgrad(
        tuple(min(255, c + 10) for c in GLASS),
        tuple(max(0, c - 34) for c in GLASS),
    )
    body.putalpha(mask.point(lambda v: v * alpha // 255))
    img.alpha_composite(body)

    # 顶部镜面高光
    top = ImageChops.subtract(mask, ImageChops.offset(mask, 0, sc(5)))
    top = top.filter(ImageFilter.GaussianBlur(sc(3)))
    img.alpha_composite(layer(top, (255, 255, 255), int(90 + 80*elev)))

    # 底部暗边
    bot = ImageChops.subtract(mask, ImageChops.offset(mask, 0, -sc(5)))
    bot = bot.filter(ImageFilter.GaussianBlur(sc(3)))
    img.alpha_composite(layer(bot, (8, 12, 22), 110))

    # 轮廓细反光
    inner = mask.filter(ImageFilter.MinFilter(sc(4) + 1))
    rim = ImageChops.subtract(mask, inner)
    img.alpha_composite(layer(rim, (250, 253, 255), int(70 + 45*elev)))


def render_dark():
    img = Image.new("RGBA", (N, N), (0, 0, 0, 0))
    glass_disc_dark(img)
    cur, pills = shapes()
    glass_piece_dark(img, cur, 0.65, 235)       # 游标
    glass_piece_dark(img, pills[0], 0.40, 170)  # 上淡
    glass_piece_dark(img, pills[2], 0.40, 170)  # 下淡
    glass_piece_dark(img, pills[1], 1.00, 255)  # 中间：最亮最实、浮最高
    return img.resize((1024, 1024), Image.LANCZOS)


if __name__ == "__main__":
    im = render_dark()
    im.save(HERE / "icon-v11-liquid-glass-dark.png")
    on_bg(im, "icon-v11-liquid-glass-dark-onlight.png", (150, 154, 162, 255))
    on_bg(im, "icon-v11-liquid-glass-dark-ondark.png", (30, 33, 40, 255))

    # 深浅并排对比
    light = Image.open(HERE / "icon-v10-liquid-glass.png").convert("RGBA").resize((440, 440), Image.LANCZOS)
    dark = im.resize((440, 440), Image.LANCZOS)
    from PIL import ImageFont
    cw = 480
    sheet = Image.new("RGB", (cw*2, 560), (228, 230, 235))
    d = ImageDraw.Draw(sheet)
    try:
        font = ImageFont.truetype("/System/Library/Fonts/STHeiti Medium.ttc", 24)
        small = ImageFont.truetype("/System/Library/Fonts/STHeiti Medium.ttc", 17)
    except OSError:
        font = small = ImageFont.load_default()
    for i, (pic, mid, title, sub) in enumerate([
        (light, (228, 230, 235, 255), "浅色版", "冷白玻璃盘 + 深墨元件"),
        (dark, (150, 154, 162, 255), "深色版", "深石墨冷蓝盘 + 冷白元件"),
    ]):
        bg = Image.new("RGBA", (cw, 460), mid)
        bg.alpha_composite(pic, ((cw-440)//2, 6))
        sheet.paste(bg.convert("RGB"), (i*cw, 0))
        d.text((i*cw+20, 478), title, font=font, fill=(28, 30, 34))
        d.text((i*cw+20, 516), sub, font=small, fill=(110, 114, 122))
    sheet.save(HERE / "icon-v11-light-dark-compare.png")
    print("saved icon-v11-liquid-glass-dark.png + compare")

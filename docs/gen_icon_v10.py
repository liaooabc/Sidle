#!/usr/bin/env python3
"""定稿图形（椭圆游标 + 三药丸，整体放大铺满）→ macOS 27 液态玻璃分层渲染。

分层：玻璃盘（渐变 + 内高光 + 外投影）→ 每个元件各自的投影 → 玻璃主体
→ 顶部高光 → 底部暗边 → 轮廓细反光。中间药丸浮得最高最实，上下淡一档、略沉。
"""
from PIL import Image, ImageDraw, ImageFilter, ImageChops, ImageFont
from gen_icon_v9 import sc, N, HERE, Z, ZOOM

CX, CY, R = 512, 508, 258
DARK = (32, 38, 50)


def layer(mask, rgb, alpha=255):
    """把 L 遮罩染成指定颜色的 RGBA 层。"""
    a = mask if alpha == 255 else mask.point(lambda v: v * alpha // 255)
    im = Image.new("RGBA", (N, N), (rgb[0], rgb[1], rgb[2], 0))
    im.putalpha(a)
    return im


def vgrad(top, bottom, box=None):
    im = Image.new("RGBA", (N, N), (0, 0, 0, 0))
    d = ImageDraw.Draw(im)
    if box is None:
        x0, y0, x1, y1 = 0, 0, N, N
    else:
        x0, y0, x1, y1 = [sc(v) for v in box]
    for y in range(y0, y1):
        p = (y - y0) / max(1, y1 - y0)
        c = tuple(int(top[i] + (bottom[i] - top[i]) * p) for i in range(3)) + (255,)
        d.line([(x0, y), (x1, y)], fill=c)
    return im


def shapes():
    """定稿的四个元件遮罩（4x 分辨率）。"""
    x0, y0 = Z(387, 444)
    x1, y1 = Z(423, 576)
    cur = Image.new("L", (N, N), 0)
    ImageDraw.Draw(cur).ellipse((sc(x0), sc(y0), sc(x1), sc(y1)), fill=255)
    pills = []
    for x, y, w, h in [
        (429, 396, 130, 52),
        (457, 476, 180, 56),
        (429, 560, 130, 52),
    ]:
        ax, ay = Z(x, y)
        bx, by = Z(x + w, y + h)
        m = Image.new("L", (N, N), 0)
        ImageDraw.Draw(m).rounded_rectangle(
            (sc(ax), sc(ay), sc(bx), sc(by)), radius=sc(h * ZOOM / 2), fill=255
        )
        pills.append(m)
    return cur, pills


def glass_disc(img):
    cb = (sc(CX - R), sc(CY - R), sc(CX + R), sc(CY + R))
    cmask = Image.new("L", (N, N), 0)
    ImageDraw.Draw(cmask).ellipse(cb, fill=255)

    # 外投影：让整块玻璃浮在背景上
    sh = ImageChops.offset(cmask, 0, sc(8))
    sh = sh.filter(ImageFilter.GaussianBlur(sc(18)))
    sh = sh.point(lambda v: v * 70 // 255)
    img.alpha_composite(layer(sh, (58, 66, 80)))

    # 盘体：上白下微冷灰的通透渐变
    disc = vgrad((253, 254, 255), (224, 230, 239), (CX-R, CY-R, CX+R, CY+R))
    disc.putalpha(cmask)
    img.alpha_composite(disc)

    # 盘内边缘一圈内高光
    ring = Image.new("L", (N, N), 0)
    ImageDraw.Draw(ring).ellipse(
        (cb[0]+sc(3), cb[1]+sc(3), cb[2]-sc(3), cb[3]-sc(3)),
        outline=255, width=sc(7),
    )
    ring = ImageChops.multiply(ring, cmask).filter(ImageFilter.GaussianBlur(sc(5)))
    img.alpha_composite(layer(ring, (255, 255, 255), 155))

    # 顶部弧形环境反光（左上→右上）
    hi = Image.new("L", (N, N), 0)
    ImageDraw.Draw(hi).arc(
        (cb[0]+sc(8), cb[1]+sc(8), cb[2]-sc(8), cb[3]-sc(8)),
        225, 315, fill=255, width=sc(13),
    )
    hi = hi.filter(ImageFilter.GaussianBlur(sc(10)))
    hi = ImageChops.multiply(hi, cmask)
    img.alpha_composite(layer(hi, (255, 255, 255), 140))

    # 底部内反光：暗示盘体厚度
    lo = Image.new("L", (N, N), 0)
    ImageDraw.Draw(lo).arc(
        (cb[0]+sc(4), cb[1]+sc(4), cb[2]-sc(4), cb[3]-sc(4)),
        45, 135, fill=255, width=sc(10),
    )
    lo = lo.filter(ImageFilter.GaussianBlur(sc(9)))
    lo = ImageChops.multiply(lo, cmask)
    img.alpha_composite(layer(lo, (146, 158, 178), 75))

    # 一圈极细边界
    ed = Image.new("L", (N, N), 0)
    ImageDraw.Draw(ed).ellipse(cb, outline=255, width=sc(2))
    img.alpha_composite(layer(ed, (168, 180, 198), 150))
    return cmask


def glass_piece(img, mask, elev, alpha):
    """浮起高度 elev（0..1）决定投影距离/模糊与高光强度。"""
    # 投在下层的柔和阴影
    sh = ImageChops.offset(mask, sc(2), sc(5 + 7*elev))
    sh = sh.filter(ImageFilter.GaussianBlur(sc(7 + 9*elev)))
    sh = sh.point(lambda v: int(v * (0.16 + 0.18*elev)))
    img.alpha_composite(layer(sh, (14, 18, 28)))

    # 玻璃主体：上亮下暗，透出底板的白
    body = vgrad(
        tuple(min(255, c + 18) for c in DARK),
        tuple(max(0, c - 14) for c in DARK),
    )
    body.putalpha(mask.point(lambda v: v * alpha // 255))
    img.alpha_composite(body)

    # 顶部镜面高光
    top = ImageChops.subtract(mask, ImageChops.offset(mask, 0, sc(5)))
    top = top.filter(ImageFilter.GaussianBlur(sc(3)))
    img.alpha_composite(layer(top, (255, 255, 255), int(55 + 85*elev)))

    # 底部暗边
    bot = ImageChops.subtract(mask, ImageChops.offset(mask, 0, -sc(5)))
    bot = bot.filter(ImageFilter.GaussianBlur(sc(3)))
    img.alpha_composite(layer(bot, (6, 9, 16), 95))

    # 轮廓细反光（磨一圈内边）
    inner = mask.filter(ImageFilter.MinFilter(sc(4) + 1))
    rim = ImageChops.subtract(mask, inner)
    img.alpha_composite(layer(rim, (186, 202, 224), int(45 + 35*elev)))


def render():
    img = Image.new("RGBA", (N, N), (0, 0, 0, 0))
    glass_disc(img)
    cur, pills = shapes()
    glass_piece(img, cur, 0.65, 230)        # 游标
    glass_piece(img, pills[0], 0.40, 165)   # 上淡
    glass_piece(img, pills[2], 0.40, 165)   # 下淡
    glass_piece(img, pills[1], 1.00, 255)   # 中间：最实、浮最高
    return img.resize((1024, 1024), Image.LANCZOS)


def on_bg(im, name, bg=(228, 230, 235, 255)):
    canv = Image.new("RGBA", im.size, bg)
    canv.alpha_composite(im)
    canv.convert("RGB").save(HERE / name)


def make_compare(new):
    flat = Image.open(HERE / "icon-v9-dir3.png").convert("RGBA").resize((440, 440), Image.LANCZOS)
    glass = new.resize((440, 440), Image.LANCZOS)
    cw = 480
    sheet = Image.new("RGB", (cw*2, 560), (228, 230, 235))
    d = ImageDraw.Draw(sheet)
    try:
        font = ImageFont.truetype("/System/Library/Fonts/STHeiti Medium.ttc", 24)
        small = ImageFont.truetype("/System/Library/Fonts/STHeiti Medium.ttc", 17)
    except OSError:
        font = small = ImageFont.load_default()
    for i, (im, title, sub) in enumerate([
        (flat, "定稿 · 扁平", "当前预览"),
        (glass, "液态玻璃 · 分层", "高光 / 投影 / 浮起层次"),
    ]):
        bg = Image.new("RGBA", (cw, 460), (228, 230, 235, 255))
        bg.alpha_composite(im, ((cw-440)//2, 6))
        sheet.paste(bg.convert("RGB"), (i*cw, 0))
        d.text((i*cw+20, 478), title, font=font, fill=(28, 30, 34))
        d.text((i*cw+20, 516), sub, font=small, fill=(110, 114, 122))
    sheet.save(HERE / "icon-v10-compare.png")
    print("saved icon-v10-compare.png")


if __name__ == "__main__":
    im = render()
    im.save(HERE / "icon-v10-liquid-glass.png")
    on_bg(im, "icon-v10-liquid-glass-onlight.png")
    on_bg(im, "icon-v10-liquid-glass-ondark.png", (44, 48, 58, 255))
    make_compare(im)
    print("saved icon-v10-liquid-glass.png + onlight/ondark")

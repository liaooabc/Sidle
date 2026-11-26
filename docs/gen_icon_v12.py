#!/usr/bin/env python3
"""纯黑白版：对定稿浅/深两版做去色保形，RGB 转灰阶、alpha 原样保留。
构图、玻璃高光、投影、分层全部不动，只去掉冷蓝/冷白色偏。
"""
from pathlib import Path
from PIL import Image, ImageDraw, ImageOps, ImageFont

HERE = Path(__file__).resolve().parent


def to_gray(path, out):
    im = Image.open(HERE / path).convert("RGBA")
    gray = ImageOps.grayscale(im.convert("RGB")).convert("RGB")
    gray.putalpha(im.getchannel("A"))
    gray.save(HERE / out)
    print("saved", out)
    return gray


light = to_gray("icon-v10-liquid-glass.png", "icon-v12-light-bw.png")
dark = to_gray("icon-v11-liquid-glass-dark.png", "icon-v12-dark-bw.png")

# 深浅并排对比
a = light.resize((440, 440), Image.LANCZOS)
b = dark.resize((440, 440), Image.LANCZOS)
cw = 480
sheet = Image.new("RGB", (cw*2, 560), (228, 230, 235))
d = ImageDraw.Draw(sheet)
try:
    font = ImageFont.truetype("/System/Library/Fonts/STHeiti Medium.ttc", 24)
    small = ImageFont.truetype("/System/Library/Fonts/STHeiti Medium.ttc", 17)
except OSError:
    font = small = ImageFont.load_default()
for i, (pic, mid, title, sub) in enumerate([
    (a, (235, 235, 235, 255), "浅色版", "白盘 + 黑元件"),
    (b, (150, 150, 150, 255), "深色版", "黑盘 + 白元件"),
]):
    bg = Image.new("RGBA", (cw, 460), mid)
    bg.alpha_composite(pic, ((cw-440)//2, 6))
    sheet.paste(bg.convert("RGB"), (i*cw, 0))
    d.text((i*cw+20, 478), title, font=font, fill=(28, 30, 34))
    d.text((i*cw+20, 516), sub, font=small, fill=(110, 114, 122))
sheet.save(HERE / "icon-v12-bw-compare.png")
print("saved icon-v12-bw-compare.png")

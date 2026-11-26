#!/usr/bin/env python3
"""定稿图形 → SVG 矢量剪影图层，对齐 Sentry 的图标结构：
一个 path（外圆 + evenodd 挖空游标椭圆和三颗药丸），圆盘直径 ~73%，
系统按 is-glass 渲染液态玻璃，深浅靠两套 SVG + 渐变填充自动切换。

关键：SVG 必须是纯剪影（实心圆 + 挖空孔），不能带明暗纹理，
否则 glass 层会把纹理当折射提示，产生斜杠和灰影。
所有路径用 C/Q 贝塞尔，不用 A 命令（actool 的 SVG 解析器对 A 支持有歧义）。
"""
import json
from pathlib import Path

HERE = Path(__file__).resolve().parent
OUT = HERE / "Sidle.icon.svg"
ASSETS = OUT / "Assets"
ASSETS.mkdir(parents=True, exist_ok=True)

CX, CY, R = 512, 508, 372
ZOOM = 1.7
K = 744 / 516
KAPPA = 0.5522847498  # 圆/椭圆的贝塞尔近似系数


def Z(x, y):
    a = CX + (x - CX) * ZOOM
    b = CY + (y - CY) * ZOOM
    return (CX + (a - CX) * K, CY + (b - CY) * K)


def ellipse(cx, cy, rx, ry):
    """4 段三次贝塞尔画完整椭圆。"""
    kx, ky = rx * KAPPA, ry * KAPPA
    f = lambda v: f"{v:.1f}"
    return (f"M {f(cx-rx)} {f(cy)} "
            f"C {f(cx-rx)} {f(cy-ky)} {f(cx-kx)} {f(cy-ry)} {f(cx)} {f(cy-ry)} "
            f"C {f(cx+kx)} {f(cy-ry)} {f(cx+rx)} {f(cy-ky)} {f(cx+rx)} {f(cy)} "
            f"C {f(cx+rx)} {f(cy+ky)} {f(cx+kx)} {f(cy+ry)} {f(cx)} {f(cy+ry)} "
            f"C {f(cx-kx)} {f(cy+ry)} {f(cx-rx)} {f(cy+ky)} {f(cx-rx)} {f(cy)} Z")


def roundrect(x0, y0, x1, y1):
    """胶囊：两端半圆，用 4 段三次贝塞尔。"""
    r = (y1 - y0) / 2
    k = r * KAPPA
    f = lambda v: f"{v:.1f}"
    return (f"M {f(x0+r)} {f(y0)} "
            f"L {f(x1-r)} {f(y0)} "
            f"C {f(x1-r+k)} {f(y0)} {f(x1)} {f(y0+r-k)} {f(x1)} {f(y0+r)} "
            f"C {f(x1)} {f(y1-r+k)} {f(x1-r+k)} {f(y1)} {f(x1-r)} {f(y1)} "
            f"L {f(x0+r)} {f(y1)} "
            f"C {f(x0+r-k)} {f(y1)} {f(x0)} {f(y1-r+k)} {f(x0)} {f(y1-r)} "
            f"C {f(x0)} {f(y0+r-k)} {f(x0+r-k)} {f(y0)} {f(x0+r)} {f(y0)} Z")


def build_path():
    parts = [ellipse(CX, CY, R, R)]
    # 游标：竖直椭圆
    x0, y0 = Z(387, 444)
    x1, y1 = Z(423, 576)
    parts.append(ellipse((x0+x1)/2, (y0+y1)/2, (x1-x0)/2, (y1-y0)/2))
    # 三颗药丸
    for x, y, w, h in [
        (441, 396, 130, 52),   # 上下短药丸右移 12（定版调整）
        (457, 476, 180, 56),
        (441, 560, 130, 52),   # 上下短药丸右移 12（定版调整）
    ]:
        p0 = Z(x, y)
        p1 = Z(x+w, y+h)
        parts.append(roundrect(p0[0], p0[1], p1[0], p1[1]))
    return " ".join(parts)


PATH = build_path()

for name, fill in [
    ("mark-day.svg", "#111214"),     # light 外观：黑盘
    ("mark-night.svg", "#E8E9EC"),   # dark 外观：白盘
]:
    svg = (f'<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" '
           f'viewBox="0 0 1024 1024">\n'
           f'  <path fill="{fill}" fill-rule="evenodd" d="{PATH}"/>\n'
           f'</svg>\n')
    (ASSETS / name).write_text(svg, encoding="utf-8")
    print("wrote", name)

icon_json = {
    "fill-specializations": [
        {
            "value": {
                "linear-gradient": [
                    "extended-srgb:0.07059,0.07059,0.07843,1.00000",
                    "extended-srgb:0.01176,0.01176,0.01569,1.00000",
                ]
            }
        },
        {
            "appearance": "dark",
            "value": {
                "linear-gradient": [
                    "extended-srgb:0.91373,0.92157,0.93333,1.00000",
                    "extended-srgb:0.76078,0.77255,0.79216,1.00000",
                ]
            }
        },
    ],
    "groups": [
        {
            "layers": [
                {
                    "image-name": "mark-day.svg",
                    "name": "Mark_Day",
                    "is-glass": True,
                    "opacity-specializations": [
                        {"appearance": "dark", "value": 0.0}
                    ],
                },
                {
                    "image-name": "mark-night.svg",
                    "name": "Mark_Night",
                    "is-glass": True,
                    "opacity-specializations": [
                        {"appearance": "light", "value": 0.0}
                    ],
                },
            ],
            "shadow": {"kind": "neutral", "opacity": 0.5},
            "translucency": {"enabled": True, "value": 0.35},
            "specular": {"enabled": True, "value": 0.5},
        }
    ],
    "supported-platforms": {
        "circles": ["watchOS"],
        "squares": "shared",
    },
}
(OUT / "icon.json").write_text(
    json.dumps(icon_json, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
)
print("wrote icon.json; path length", len(PATH))

#!/usr/bin/env python3
"""把定稿的浅色/深色液态玻璃图装进 Sidle.icon。

做法：只用一个非玻璃的 Content 层放完整烘焙图，靠 light/dark/tinted 特化
自动切换深浅；原生玻璃的 Apps / Backplate 层设为 hidden，避免和烘焙图叠加。
"""
import json
from pathlib import Path
from PIL import Image

ROOT = Path("/Users/hushixiong/Documents/我的软件/Sidle")
DOCS = ROOT / "docs"
ICON = ROOT / "Resources" / "Sidle.icon"
ASSETS = ICON / "Assets"

LIGHT = Image.open(DOCS / "icon-v13-light-bw.png").convert("RGBA")
DARK = Image.open(DOCS / "icon-v13-dark-bw.png").convert("RGBA")
assert LIGHT.size == (1024, 1024) and DARK.size == (1024, 1024)

LIGHT.save(ASSETS / "content-light.png")
DARK.save(ASSETS / "content-dark.png")
print("wrote content-light.png / content-dark.png")

spec = {
    "hidden": False,
    "layers": [
        {
            "hidden": False,
            "image-name-specializations": [
                {"value": "content-light.png"},
                {"appearance": "dark", "value": "content-dark.png"},
                {"appearance": "tinted", "value": "content-dark.png"},
            ],
            "name": "Content",
        }
    ],
    "name": "Content",
}

icon_json = {
    "features": ["specular-location"],
    "groups": [
        spec,
        {"hidden": True, "layers": [], "name": "Apps"},
        {"hidden": True, "layers": [], "name": "Backplate"},
    ],
    "supported-platforms": {"squares": ["macOS"]},
}

(ICON / "icon.json").write_text(
    json.dumps(icon_json, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
)
print("wrote icon.json (Content only; Apps/Backplate hidden)")

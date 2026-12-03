#!/usr/bin/env python3
"""检查 L("…") 的 key 是否都在英文表里。缺一条就告警，但不阻断构建。"""
import re
from pathlib import Path

root = Path(__file__).resolve().parent.parent
used = set()
for f in sorted((root / "Sources").glob("*.swift")):
    for line in f.read_text(encoding="utf-8").splitlines():
        # 注释里的 L("…") 只是文档示例，不算真实调用
        if line.lstrip().startswith("//"):
            continue
        used |= set(re.findall(r'L\("((?:[^"\\]|\\.)*)"\)', line))

table = root / "Resources/en.lproj/Localizable.strings"
translated = set(re.findall(r'^\s*"((?:[^"\\]|\\.)*)"\s*=',
                            table.read_text(encoding="utf-8"), re.M))

missing = sorted(used - translated)
if not missing:
    print(f"  本地化检查：{len(used)} 个文案 key 全部有英文（表内 {len(translated)} 条）")
else:
    print(f"  ⚠ 本地化检查：{len(missing)} 个文案缺英文，英文系统会显示中文：")
    for key in missing:
        print(f"      {key}")

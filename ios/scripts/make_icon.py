#!/usr/bin/env python3
"""生成 1024 图标：与安卓图标2同源（橙色命令方块立方体 + 白色播放键）。

与安卓同造型、差异兼容：iOS 无自适应裁剪，立方体满幅放大；
背景色 #0F1F18，格纹简化。PIL 程序绘制，不抄游戏贴图。
用法: python3 scripts/make_icon.py [输出路径]
"""
import sys
from PIL import Image, ImageDraw

S = 1024
SCALE = S / 108.0

img = Image.new("RGB", (S, S), (0x0F, 0x1F, 0x18))
d = ImageDraw.Draw(img)


def poly(points, color):
    d.polygon([(x * SCALE, y * SCALE) for x, y in points], fill=color)


# 顶面 / 左面 / 右面
poly([(54, 20), (86, 34), (54, 54), (22, 34)], (0xF5, 0xAA, 0x52))
poly([(22, 34), (54, 54), (54, 88), (22, 68)], (0xCD, 0x6E, 0x26))
poly([(54, 54), (86, 34), (86, 68), (54, 88)], (0xE8, 0x87, 0x32))
# 命令方块面板格纹（简化：每面两格，小尺寸更清楚）
for pts in [
    [(64, 55), (76, 49), (76, 61), (64, 67)],
    [(64, 70), (76, 64), (76, 74), (64, 80)],
]:
    poly(pts, (0xAF, 0x58, 0x1C))
for pts in [
    [(32, 49), (44, 56), (44, 68), (32, 61)],
    [(32, 64), (44, 71), (44, 80), (32, 73)],
]:
    poly(pts, (0x96, 0x4A, 0x16))
poly([(54, 28), (66, 34), (54, 40), (42, 34)], (0xD9, 0x8A, 0x38))
# 白色播放键
poly([(45, 41), (68, 54), (45, 67)], (0xFF, 0xFF, 0xFF))

out = sys.argv[1] if len(sys.argv) > 1 else "AppIcon.png"
img.save(out)
print("wrote", out)

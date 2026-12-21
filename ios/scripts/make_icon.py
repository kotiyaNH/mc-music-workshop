#!/usr/bin/env python3
"""生成 1024 图标：与安卓图标2同源（橙色命令方块立方体 + 白色播放键）。

安卓矢量 res/drawable/ic_launcher_foreground.xml（108 视口）+ 背景色 #1E2129，
这里按相同坐标/配色用 PIL 程序绘制，不抄游戏贴图。
用法: python3 scripts/make_icon.py [输出路径]
"""
import sys
from PIL import Image, ImageDraw

S = 1024
SCALE = S / 108.0

img = Image.new("RGB", (S, S), (0x1E, 0x21, 0x29))
d = ImageDraw.Draw(img)


def poly(points, color):
    d.polygon([(x * SCALE, y * SCALE) for x, y in points], fill=color)


# 顶面 / 左面 / 右面
poly([(54, 18), (88, 36), (54, 54), (20, 36)], (0xF2, 0xA2, 0x4B))
poly([(20, 36), (54, 54), (54, 92), (20, 74)], (0xC9, 0x6A, 0x24))
poly([(54, 54), (88, 36), (88, 74), (54, 92)], (0xE0, 0x7F, 0x2E))
# 命令方块面板格纹（右面）
for pts in [
    [(60, 58), (68, 54), (68, 62), (60, 66)],
    [(72, 52), (80, 48), (80, 56), (72, 60)],
    [(60, 70), (68, 66), (68, 74), (60, 78)],
    [(72, 64), (80, 60), (80, 68), (72, 72)],
]:
    poly(pts, (0xA8, 0x54, 0x1A))
# 面板格纹（左面）
for pts in [
    [(26, 50), (34, 54), (34, 62), (26, 58)],
    [(38, 56), (46, 60), (46, 68), (38, 64)],
    [(26, 62), (34, 66), (34, 74), (26, 70)],
    [(38, 68), (46, 72), (46, 80), (38, 76)],
]:
    poly(pts, (0x8F, 0x47, 0x14))
# 顶面格纹
for pts in [
    [(54, 26), (64, 31), (54, 36), (44, 31)],
    [(38, 33), (44, 36), (38, 39), (32, 36)],
    [(70, 33), (76, 36), (70, 39), (64, 36)],
]:
    poly(pts, (0xD9, 0x8A, 0x38))
# 白色播放键
poly([(46, 40), (70, 54), (46, 68)], (0xFF, 0xFF, 0xFF))

out = sys.argv[1] if len(sys.argv) > 1 else "AppIcon.png"
img.save(out)
print("wrote", out)

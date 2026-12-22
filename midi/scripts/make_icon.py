import sys, os
from PIL import Image, ImageDraw

# 同心信号图标（G）：三层声波环围播放键。莫奈色彩（睡莲系）：
# 雾蓝 / 丁香紫 / 鼠尾草绿 / 藕粉，底色深蓝紫（深版）与奶油丁香（浅版）。
S = 1024
RINGS = [(170, 150, 198), (125, 158, 196), (140, 184, 164)]  # 丁香紫/雾蓝/鼠尾草
CENTER = (246, 242, 235)  # 奶油白
PLAY_DARK = (52, 56, 84)
PLAY_LIGHT = (84, 92, 128)


def draw_icon(dark, tinted=False):
    if dark:
        top, bot = (52, 56, 88), (34, 38, 64)
    else:
        top, bot = (240, 236, 246), (222, 226, 240)
    img = Image.new("RGB", (S, S), top)
    d = ImageDraw.Draw(img, "RGBA")
    for y in range(S):
        t = y / S
        d.line([(0, y), (S, y)],
               fill=tuple(int(top[i] + (bot[i] - top[i]) * t) for i in range(3)))
    cx = cy = S // 2
    rings = [(150, 150, 150), (180, 180, 180), (210, 210, 210)] if tinted else RINGS
    for r, c in zip((376, 284, 192), rings):
        d.arc([cx - r, cy - r, cx + r, cy + r], start=-60, end=240,
              fill=c + (255,), width=68)
    center = (230, 230, 230) if tinted else CENTER
    d.ellipse([cx - 84, cy - 84, cx + 84, cy + 84], fill=center + (255,))
    play = (60, 60, 60) if tinted else (PLAY_DARK if dark else PLAY_LIGHT)
    d.polygon([(cx - 28, cy - 40), (cx - 28, cy + 40), (cx + 44, cy)], fill=play + (255,))
    return img


out = sys.argv[1] if len(sys.argv) > 1 else "AppIcon.png"
base = os.path.dirname(out)
draw_icon(False).save(out)
draw_icon(True).save(os.path.join(base, "AppIcon-Dark.png"))
draw_icon(True, True).save(os.path.join(base, "AppIcon-Tinted.png"))
print("icons done")

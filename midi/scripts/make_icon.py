import sys, os, math
from PIL import Image, ImageDraw, ImageFont

# 多线条 Duet 图标（27.8.28，与网站 .347 同语言）：
# 奶油纸/暖黑底，陶土橙主线+金线+暖墨/暖白线+淡橙线
# 交织游荡打圈横穿，粗线、无光点；不规则字标 MC
# （字号错落基线微扰衬线）。深浅两版+Tinted 灰阶。
S = 1024
SS = 4  # 超采样抗锯齿


def line_points(phase, freq_x, freq_y, amp, t0=2.2, steps=220):
    pts = []
    for i in range(steps + 1):
        at = t0 - (steps - i) * 0.05
        tt = at * 0.84 + 0.9 * math.sin(at * 0.31 + phase) + phase
        x = 0.5 + amp * math.sin(tt * freq_x) \
            + 0.09 * math.sin(tt * 1.93 + phase) \
            + 0.04 * math.cos(tt * 3.11 + phase * 2)
        y = 0.48 + amp * math.sin(tt * freq_y + 2.1) \
            + 0.08 * math.cos(tt * 1.57 + phase) \
            + 0.035 * math.sin(tt * 2.71)
        pts.append((x, y))
    return pts


def draw_icon(dark, tinted=False):
    size = S * SS
    if tinted:
        bg, ink = (24, 24, 24), (235, 235, 235)
        lines = [((220, 220, 220), 52), ((170, 170, 170), 28),
                 ((200, 200, 200), 22), ((150, 150, 150), 30)]
    elif dark:
        bg, ink = (26, 22, 19), (245, 240, 233)      # 暖黑/暖白
        lines = [((217, 119, 87), 52), ((201, 162, 39), 28),
                 ((245, 240, 233), 22), ((217, 119, 87), 30)]
    else:
        bg, ink = (250, 249, 245), (45, 37, 32)      # 奶油纸/暖墨
        lines = [((217, 119, 87), 52), ((201, 162, 39), 28),
                 ((45, 37, 32), 22), ((217, 119, 87), 30)]
    img = Image.new("RGB", (size, size), bg)
    d = ImageDraw.Draw(img, "RGBA")
    specs = [(0.0, 0.71, 0.53, 0.64, 255), (2.4, 0.97, 0.67, 0.56, 200),
             (4.9, 0.59, 0.83, 0.52, 150), (7.3, 1.13, 0.91, 0.58, 95)]
    for (phase, fx, fy, amp, alpha), (color, width) in zip(specs, lines):
        pts = [(x * size, y * size)
               for x, y in line_points(phase, fx, fy, amp)]
        for i in range(1, len(pts)):
            ratio = i / len(pts)
            breathe = 0.88 + 0.24 * math.sin(i * 0.11 + phase)
            w = max(2, int((8 + width * ratio) * breathe * SS / 2))
            a = int(alpha * (0.45 + 0.55 * ratio))
            d.line([pts[i - 1], pts[i]], fill=color + (a,), width=w)
            r = w / 2
            d.ellipse([pts[i][0] - r, pts[i][1] - r,
                       pts[i][0] + r, pts[i][1] + r],
                      fill=color + (a,))
    # 不规则字标 MC：衬线、字号错落、基线微扰（无光点）
    font_paths = ["/usr/share/fonts/truetype/dejavu/DejaVuSerif-Bold.ttf",
                  "/System/Library/Fonts/Supplemental/Georgia Bold.ttf",
                  "/System/Library/Fonts/Supplemental/Georgia.ttf",
                  "/Library/Fonts/Georgia.ttf"]
    font_path = next((p for p in font_paths if os.path.exists(p)), None)
    if True:
        # 半透明底衬保证字标可读（奶油/暖黑同底色 72%）
        d.rounded_rectangle(
            [size * 0.30, size * 0.60, size * 0.70, size * 0.84],
            radius=size * 0.06, fill=bg + (184,))
        if font_path:
            f_m = ImageFont.truetype(font_path, int(size * 0.20))
            f_c = ImageFont.truetype(font_path, int(size * 0.155))
        else:
            f_m = ImageFont.load_default(size=int(size * 0.20))
            f_c = ImageFont.load_default(size=int(size * 0.155))
        d.text((size * 0.345, size * 0.615), "M", font=f_m, fill=ink)
        d.text((size * 0.555, size * 0.665), "C", font=f_c,
               fill=(217, 119, 87) if not tinted else ink)
    return img.resize((S, S), Image.LANCZOS)


out = sys.argv[1] if len(sys.argv) > 1 else "AppIcon.png"
base = os.path.dirname(out)
draw_icon(False).save(out)
draw_icon(True).save(os.path.join(base, "AppIcon-Dark.png"))
draw_icon(True, True).save(os.path.join(base, "AppIcon-Tinted.png"))
print("icons done")

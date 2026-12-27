import sys, os, math
from PIL import Image, ImageDraw

# 多线条 Duet 图标（27.8.28，与网站 .347 同语言）：
# 奶油纸/暖黑底，陶土橙主线+金线+暖墨/暖白线+淡橙线
# 交织游荡打圈横穿，粗线、无光点；极简音符代替文字
# （椭圆音符头+符干+符尾一笔，多线条穿绕）。深浅两版+Tinted 灰阶。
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
    # 极简音符代替文字：椭圆音符头（功能形状）+ 粗符干 + 符尾，
    # 多线条在后穿绕；不加任何装饰圆点/光点。
    note = ink
    flag = (217, 119, 87) if not tinted else ink
    # 符尾：从符干顶端向右下弯的实心一笔（三次贝塞尔采样）
    def cubic(p0, p1, p2, p3, n=40):
        out = []
        for i in range(n + 1):
            t = i / n
            u = 1 - t
            out.append(tuple(
                u**3 * p0[k] + 3 * u*u*t * p1[k] + 3 * u*t*t * p2[k] + t**3 * p3[k]
                for k in (0, 1)))
        return out
    outer = cubic((0.575, 0.235), (0.76, 0.26), (0.80, 0.38), (0.70, 0.52))
    inner = cubic((0.70, 0.52), (0.72, 0.40), (0.68, 0.34), (0.575, 0.36))
    d.polygon([(x * size, y * size) for x, y in outer + inner], fill=flag)
    # 符干
    d.line([(0.575 * size, 0.715 * size), (0.575 * size, 0.235 * size)],
           fill=note, width=int(size * 0.055))
    # 音符头：倾斜椭圆（独立层旋转后贴回）
    head = Image.new("RGBA", (int(size * 0.42), int(size * 0.32)), (0, 0, 0, 0))
    hd = ImageDraw.Draw(head)
    hd.ellipse([size * 0.04, size * 0.055, size * 0.38, size * 0.265],
               fill=note + (255,))
    head = head.rotate(18, resample=Image.BICUBIC, expand=False)
    img.paste(head, (int(size * 0.21), int(size * 0.565)), head)
    return img.resize((S, S), Image.LANCZOS)


if __name__ == "__main__":
    out = sys.argv[1] if len(sys.argv) > 1 else "AppIcon.png"
    base = os.path.dirname(out)
    draw_icon(False).save(out)
    draw_icon(True).save(os.path.join(base, "AppIcon-Dark.png"))
    draw_icon(True, True).save(os.path.join(base, "AppIcon-Tinted.png"))
    print("icons done")

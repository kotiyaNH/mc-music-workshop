#!/usr/bin/env python3
"""生成 12 张预制封面（莫奈色、极简单主体、大留白、无文字）。

程序化绘制：1024 超采样绘制后降到 512x512，JPEG q80 优化。
输出到 App/Assets.xcassets/CoverPreset<Name>.imageset/，
与 PresetCover.swift 的 assetName 一一对应；改图只跑本脚本。
"""
import json
import math
import os
import random

from PIL import Image, ImageDraw, ImageFilter

S = 1024          # 超采样画布
OUT = 512         # 成品边长
ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
ASSETS = os.path.join(ROOT, "App", "Assets.xcassets")


def hx(c):
    return tuple(int(c[i:i + 2], 16) for i in (0, 2, 4))


def lerp(a, b, t):
    return tuple(round(a[i] + (b[i] - a[i]) * t) for i in range(3))


def vgrad(top, bottom, split=1.0, mid=None):
    """纵向渐变底（可选中段色，split 为中段位置）。"""
    strip = Image.new("RGB", (1, S))
    px = strip.load()
    for y in range(S):
        t = y / (S - 1)
        if mid is not None and t < split:
            px[0, y] = lerp(top, mid, t / split)
        elif mid is not None:
            px[0, y] = lerp(mid, bottom, (t - split) / (1 - split))
        else:
            px[0, y] = lerp(top, bottom, t)
    return strip.resize((S, S))


def layer():
    return Image.new("RGBA", (S, S), (0, 0, 0, 0))


def paste(base, lay, blur=0):
    if blur:
        lay = lay.filter(ImageFilter.GaussianBlur(blur))
    base.paste(Image.alpha_composite(base.convert("RGBA"), lay)
               .convert("RGB"), (0, 0))
    return base


def glow(base, cx, cy, r, color, alpha=110):
    lay = layer()
    d = ImageDraw.Draw(lay)
    d.ellipse([cx - r, cy - r, cx + r, cy + r],
              fill=color + (alpha,))
    return paste(base, lay, blur=r * 0.55)


def disc(base, cx, cy, r, color, alpha=255, blur=2):
    lay = layer()
    d = ImageDraw.Draw(lay)
    d.ellipse([cx - r, cy - r, cx + r, cy + r],
              fill=color + (alpha,))
    return paste(base, lay, blur=blur)


def dashes(base, y0, y1, color, seed, alpha=70, count=90,
           len_rng=(26, 90), width=7):
    """水面碎笔触：低对比横短线，莫奈式破色但不抢主体。"""
    rnd = random.Random(seed)
    lay = layer()
    d = ImageDraw.Draw(lay)
    for _ in range(count):
        y = rnd.uniform(y0, y1)
        x = rnd.uniform(-40, S - 60)
        ln = rnd.uniform(*len_rng) * (0.5 + (y - y0) / max(y1 - y0, 1))
        a = int(alpha * rnd.uniform(0.35, 1.0))
        d.line([x, y, x + ln, y], fill=color + (a,),
               width=max(2, int(width * rnd.uniform(0.6, 1.3))))
    return paste(base, lay, blur=3)


def ridge(base, base_y, amp, color, seed, alpha=255, blur=2):
    """远山剪影：正弦叠加的柔和山脊线。"""
    rnd = random.Random(seed)
    p1, p2 = rnd.uniform(0, 6.28), rnd.uniform(0, 6.28)
    pts = []
    for x in range(0, S + 16, 16):
        y = (base_y - amp * (0.55 + 0.45 * math.sin(x / S * 5.1 + p1))
             - amp * 0.35 * math.sin(x / S * 11.7 + p2))
        pts.append((x, y))
    lay = layer()
    d = ImageDraw.Draw(lay)
    d.polygon(pts + [(S, S), (0, S)], fill=color + (alpha,))
    return paste(base, lay, blur=blur)


# ---------- 12 张构图（单主体 + 大留白） ----------

def sunrise():
    img = vgrad(hx("F6D9B8"), hx("7FA8A0"), split=0.58,
                mid=hx("EFC39A"))
    img = glow(img, 512, 590, 300, hx("F2A65A"), 120)
    img = disc(img, 512, 590, 118, hx("E8843C"))
    img = dashes(img, 640, 1000, hx("F7E3C2"), 11, alpha=80)
    img = dashes(img, 660, 1000, hx("4E7D78"), 12, alpha=38)
    return img


def moonrise():
    img = vgrad(hx("2E3A5C"), hx("8FA3B8"), split=0.62,
                mid=hx("5B6E94"))
    img = glow(img, 640, 330, 260, hx("E9E4D2"), 90)
    mask = Image.new("L", (S, S), 0)
    md = ImageDraw.Draw(mask)
    md.ellipse([640 - 104, 330 - 104, 640 + 104, 330 + 104], fill=255)
    md.ellipse([598 - 92, 300 - 92, 598 + 92, 300 + 92], fill=0)
    mask = mask.filter(ImageFilter.GaussianBlur(2))
    img.paste(Image.new("RGB", (S, S), hx("F2EDDC")), (0, 0), mask)
    img = ridge(img, 880, 90, hx("33415E"), 21)
    img = ridge(img, 960, 70, hx("232F47"), 22)
    return img


def waves():
    img = vgrad(hx("BFDCD2"), hx("3E7C74"), split=0.45,
                mid=hx("7FB5A6"))
    lay = layer()
    d = ImageDraw.Draw(lay)
    for i, (cy, amp, a, w) in enumerate([(400, 46, 215, 30),
                                         (500, 52, 175, 26),
                                         (605, 58, 140, 22),
                                         (715, 64, 105, 18)]):
        pts = [(x, cy + amp * math.sin(x / S * 6.28 * 1.5 + i * 0.9))
               for x in range(-20, S + 21, 12)]
        d.line(pts, fill=hx("EFF6EE") + (a,), width=w,
               joint="curve")
    img = paste(img, lay, blur=4)
    img = dashes(img, 830, 1000, hx("DCEFE4"), 31, alpha=55)
    return img


def mountains():
    img = vgrad(hx("E8DCC8"), hx("A8B8A4"), split=0.55,
                mid=hx("D8D2B4"))
    img = disc(img, 300, 270, 74, hx("E4B15C"), alpha=235)
    img = ridge(img, 700, 150, hx("7E9478"), 41, alpha=210)
    img = ridge(img, 820, 130, hx("55705C"), 42)
    img = ridge(img, 950, 100, hx("38503F"), 43)
    return img


def bridge():
    img = vgrad(hx("DCE8D8"), hx("5E8C72"), split=0.52,
                mid=hx("A9C4A4"))
    lay = layer()
    d = ImageDraw.Draw(lay)
    # 拱桥：粗弧线 + 两端桥墩，水中倒影淡一档
    d.arc([132, 300, 892, 760], start=180, end=360,
          fill=hx("7A9B76") + (255,), width=44)
    for x in (140, 884):
        d.line([x, 505, x, 680], fill=hx("7A9B76") + (255,),
               width=34)
    img = paste(img, lay, blur=2)
    img = dashes(img, 660, 1000, hx("E6EFE0"), 51, alpha=70)
    img = dashes(img, 660, 1000, hx("3E6650"), 52, alpha=50)
    return img


def lotus():
    img = vgrad(hx("9DBFA8"), hx("2F5D4C"), split=0.5,
                mid=hx("5E8C72"))
    img = dashes(img, 120, 980, hx("CFE3D2"), 61, alpha=42,
                 count=70)
    lay = layer()
    d = ImageDraw.Draw(lay)
    cx, cy = 512, 560
    # 五瓣莲：旋转椭圆瓣，中心暖黄
    for ang, ln, wd, col in [(-58, 250, 108, "E8B7C8"),
                             (58, 250, 108, "E8B7C8"),
                             (-30, 300, 122, "F0CBD8"),
                             (30, 300, 122, "F0CBD8"),
                             (0, 330, 132, "F6DCE4")]:
        petal = Image.new("RGBA", (S, S), (0, 0, 0, 0))
        pd = ImageDraw.Draw(petal)
        pd.ellipse([cx - wd / 2, cy - ln, cx + wd / 2, cy + 40],
                   fill=hx(col) + (255,))
        petal = petal.rotate(ang, center=(cx, cy),
                             resample=Image.BICUBIC)
        lay = Image.alpha_composite(lay, petal)
    img = paste(img, lay, blur=2)
    img = disc(img, cx, cy - 30, 42, hx("EFC65C"))
    return img


def fog():
    img = vgrad(hx("D8D5CC"), hx("8E968C"), split=0.5,
                mid=hx("B9BCAE"))
    img = glow(img, 512, 360, 150, hx("EFE9DA"), 150)
    img = disc(img, 512, 360, 78, hx("F4EFE0"), alpha=170, blur=26)
    for i, (y, a) in enumerate([(560, 120), (660, 150),
                                (770, 180), (890, 215)]):
        lay = layer()
        d = ImageDraw.Draw(lay)
        d.rectangle([-40, y, S + 40, S + 40],
                    fill=hx("6E7A6C") + (a,))
        img = paste(img, lay, blur=46)
    return img


def stars():
    img = vgrad(hx("232946"), hx("4A5578"), split=0.6,
                mid=hx("333C5E"))
    rnd = random.Random(71)
    lay = layer()
    d = ImageDraw.Draw(lay)
    for _ in range(110):
        x, y = rnd.uniform(30, S - 30), rnd.uniform(30, 700)
        r = rnd.uniform(2.2, 6.5)
        a = int(rnd.uniform(90, 255))
        d.ellipse([x - r, y - r, x + r, y + r],
                  fill=hx("F4EFE0") + (a,))
    img = paste(img, lay, blur=1.6)
    # 一颗主星：四芒
    lay = layer()
    d = ImageDraw.Draw(lay)
    cx, cy, r = 512, 400, 118
    d.polygon([(cx, cy - r), (cx + 20, cy - 20), (cx + r, cy),
               (cx + 20, cy + 20), (cx, cy + r), (cx - 20, cy + 20),
               (cx - r, cy), (cx - 20, cy - 20)],
              fill=hx("F2D98C") + (255,))
    img = paste(img, lay, blur=2)
    img = glow(img, cx, cy, 190, hx("F2D98C"), 70)
    img = ridge(img, 940, 80, hx("1B2138"), 72)
    return img


def willow():
    img = vgrad(hx("E4EAD2"), hx("7C9A6E"), split=0.55,
                mid=hx("B9C79A"))
    rnd = random.Random(81)
    lay = layer()
    d = ImageDraw.Draw(lay)
    # 垂柳：自顶部垂下的柔弧线束
    for i in range(46):
        x0 = 90 + i * 18.5 + rnd.uniform(-7, 7)
        ln = rnd.uniform(560, 900) * (1 - abs(i - 23) / 60)
        sway = rnd.uniform(-46, 46)
        pts = [(x0 + sway * math.sin(t / ln * 1.5), t)
               for t in range(0, int(ln), 22)]
        col = hx("5E7F52") if i % 3 else hx("8FAE74")
        d.line(pts, fill=col + (185,), width=13)
    img = paste(img, lay, blur=6)
    img = dashes(img, 880, 1000, hx("EFF2DC"), 82, alpha=65)
    return img


def wheat():
    img = vgrad(hx("F2E3BC"), hx("C99B4E"), split=0.58,
                mid=hx("E4C67E"))
    img = disc(img, 720, 250, 80, hx("F6EFD8"), alpha=220, blur=8)
    lay = layer()
    d = ImageDraw.Draw(lay)
    cx = 430
    d.line([cx, 990, cx, 430], fill=hx("9A7226") + (255,),
           width=13)
    # 麦穗：粒为斜置椭圆小图块，沿穗轴交错贴位
    for i in range(8):
        y = 500 - i * 40
        for sgn in (-1, 1):
            tile = Image.new("RGBA", (90, 150), (0, 0, 0, 0))
            td = ImageDraw.Draw(tile)
            td.ellipse([18, 8, 72, 142], fill=hx("D9A83E") + (255,))
            tile = tile.rotate(sgn * 38, resample=Image.BICUBIC,
                               expand=True)
            lay.alpha_composite(tile,
                                (int(cx + sgn * 46 - tile.width / 2),
                                 int(y - tile.height / 2)))
    # 穗尖一粒直立
    tile = Image.new("RGBA", (90, 160), (0, 0, 0, 0))
    ImageDraw.Draw(tile).ellipse([20, 6, 70, 154],
                                 fill=hx("E2B44A") + (255,))
    lay.alpha_composite(tile, (cx - 45, 130))
    img = paste(img, lay, blur=2)
    return img


def iris():
    img = vgrad(hx("DCD2E4"), hx("6E5E94"), split=0.55,
                mid=hx("A493C2"))
    lay = layer()
    d = ImageDraw.Draw(lay)
    cx, cy = 512, 600
    d.line([cx, 1010, cx, cy + 60], fill=hx("4E6B52") + (255,),
           width=16)
    # 鸢尾三瓣：上立两瓣 + 下垂一瓣
    for ang, ln, wd, col in [(-34, 320, 128, "8B76B8"),
                             (34, 320, 128, "8B76B8"),
                             (0, 360, 142, "A58CCB")]:
        petal = Image.new("RGBA", (S, S), (0, 0, 0, 0))
        pd = ImageDraw.Draw(petal)
        pd.ellipse([cx - wd / 2, cy - ln, cx + wd / 2, cy + 30],
                   fill=hx(col) + (255,))
        petal = petal.rotate(ang, center=(cx, cy),
                             resample=Image.BICUBIC)
        lay = Image.alpha_composite(lay, petal)
    img = paste(img, lay, blur=2)
    img = disc(img, cx, cy - 44, 36, hx("F2D98C"))
    img = dashes(img, 880, 1000, hx("E8E0F2"), 91, alpha=55)
    return img


def arch_shape(d, x0, x1, top, color):
    r = (x1 - x0) / 2
    d.pieslice([x0, top, x1, top + 2 * r], start=180, end=360,
               fill=color)
    d.rectangle([x0, top + r, x1, S], fill=color)


def arch():
    img = vgrad(hx("EAD9C2"), hx("8C6A52"), split=0.6,
                mid=hx("C4A17E"))
    lay = layer()
    arch_shape(ImageDraw.Draw(lay), 302, 722, 190,
               hx("5E4634") + (255,))
    img = paste(img, lay, blur=2)
    lay = layer()
    arch_shape(ImageDraw.Draw(lay), 366, 658, 268,
               hx("F2DCAE") + (255,))
    img = paste(img, lay, blur=2)
    img = disc(img, 512, 540, 72, hx("E8A85C"))
    img = dashes(img, 780, 1000, hx("FFF3DC"), 95, alpha=65,
                 count=36)
    return img


PRESETS = [
    ("Sunrise", sunrise), ("Moonrise", moonrise),
    ("Waves", waves), ("Mountains", mountains),
    ("Bridge", bridge), ("Lotus", lotus),
    ("Fog", fog), ("Stars", stars),
    ("Willow", willow), ("Wheat", wheat),
    ("Iris", iris), ("Arch", arch),
]


def main():
    total = 0
    for name, fn in PRESETS:
        img = fn().resize((OUT, OUT), Image.LANCZOS)
        folder = os.path.join(ASSETS, f"CoverPreset{name}.imageset")
        os.makedirs(folder, exist_ok=True)
        fname = f"cover-preset-{name.lower()}.jpg"
        path = os.path.join(folder, fname)
        img.save(path, "JPEG", quality=80, optimize=True,
                 progressive=True)
        with open(os.path.join(folder, "Contents.json"), "w") as f:
            json.dump({"images": [{"filename": fname,
                                   "idiom": "universal",
                                   "scale": "1x"}],
                       "info": {"author": "xcode", "version": 1}},
                      f, indent=2)
            f.write("\n")
        size = os.path.getsize(path)
        total += size
        print(f"{name:10s} {size / 1024:6.1f} KB  {path}")
    print(f"TOTAL      {total / 1024:6.1f} KB  ({total} bytes)")


if __name__ == "__main__":
    main()

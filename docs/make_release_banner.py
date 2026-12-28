#!/usr/bin/env python3
"""生成 Release / README 头图：多线条不规则游荡 + 口号不规则字。

每跑一次线条都不一样：默认用系统随机源播种（不写死种子、不套固定弧线模板），
每根线从随机边缘入场、航向带随机曲率游走、打圈/横穿/竖穿后从另一侧出屏。
要复现某一张时传 --seed。

用法:
    python3 docs/make_release_banner.py [--out docs/release-banner.png] [--seed N]
"""
import argparse
import math
import os
import random
import sys

from PIL import Image, ImageDraw, ImageFont

W, H = 1600, 900
SS = 2  # 超采样倍数，缩回后线条更顺
CREAM = (250, 249, 245)       # #FAF9F5 奶油纸
INK = (45, 37, 32)            # 暖墨
SLOGAN = "为解决问题的人打造的移动端应用"

# (颜色, 线宽@1x)：陶土橙主线、金线、暖墨、淡橙……无圆点、无光点
LINES = [
    ((217, 119, 87), 6.0),    # 陶土橙 #D97757 主线
    ((201, 162, 39), 3.0),    # 金
    ((107, 93, 82), 2.6),     # 暖灰墨
    ((232, 196, 176), 4.4),   # 淡橙
    ((196, 96, 63), 3.4),     # 深陶土
    ((154, 138, 122), 2.2),   # 浅暖灰
    ((224, 160, 128), 3.8),   # 中淡橙
]

FONT_BOLD = "/usr/share/fonts/opentype/noto/NotoSerifCJK-Bold.ttc"
FONT_REG = "/usr/share/fonts/opentype/noto/NotoSerifCJK-Regular.ttc"


def wandering_path(rng: random.Random):
    """一根不规则游荡的线：随机边缘入场，曲率随机游走，出屏结束。"""
    # 随机选一条边入场，航向朝屏内带随机偏角
    edge = rng.randrange(4)
    t = rng.uniform(0.05, 0.95)
    margin = 120
    if edge == 0:    # 左
        x, y, heading = -margin, t * H, rng.uniform(-0.9, 0.9)
    elif edge == 1:  # 右
        x, y, heading = W + margin, t * H, math.pi + rng.uniform(-0.9, 0.9)
    elif edge == 2:  # 上
        x, y, heading = t * W, -margin, math.pi / 2 + rng.uniform(-0.9, 0.9)
    else:            # 下
        x, y, heading = t * W, H + margin, -math.pi / 2 + rng.uniform(-0.9, 0.9)

    # 每根线有自己的脾气：弯曲强度、打圈倾向、步长都随机
    turn_bias = rng.uniform(-0.028, 0.028)     # 持续偏转（打圈倾向）
    turn_noise = rng.uniform(0.02, 0.075)      # 航向抖动强度
    step = rng.uniform(13, 22)
    min_len = rng.uniform(1500, 2600)          # 至少游荡这么长才许出屏
    max_len = min_len + rng.uniform(900, 1800)

    pts = [(x, y)]
    travelled = 0.0
    ang_vel = turn_bias
    while travelled < max_len:
        # 角速度随机游走并向 turn_bias 回归：曲率忽大忽小、方向随时反转
        ang_vel += rng.gauss(0, turn_noise * 0.35) + (turn_bias - ang_vel) * 0.04
        ang_vel = max(-0.16, min(0.16, ang_vel))
        heading += ang_vel
        # 还没游荡够时，靠近边缘就轻轻往屏内掰，避免早早出屏变成短弧
        if travelled < min_len:
            cx, cy = W / 2, H / 2
            dist_edge = min(x, W - x, y, H - y)
            if dist_edge < 190:
                to_center = math.atan2(cy - y, cx - x)
                diff = (to_center - heading + math.pi) % (2 * math.pi) - math.pi
                heading += diff * 0.045
        x += math.cos(heading) * step
        y += math.sin(heading) * step
        travelled += step
        pts.append((x, y))
        if travelled >= min_len and not (-margin <= x <= W + margin and -margin <= y <= H + margin):
            break
    return pts


def draw_lines(img: Image.Image, rng: random.Random):
    d = ImageDraw.Draw(img)
    specs = LINES[:]
    rng.shuffle(specs)  # 每张图哪根线粗哪根细、谁先谁后也不同
    for color, width in specs:
        pts = [(x * SS, y * SS) for x, y in wandering_path(rng)]
        d.line(pts, fill=color, width=max(2, round(width * SS)), joint="curve")


def draw_slogan(img: Image.Image, rng: random.Random):
    """口号居中不规则字：大小错落、基线起伏、粗细混排、个别字微倾、两字陶土橙。"""
    chars = list(SLOGAN)
    sizes = [rng.choice([76, 84, 92, 100, 108, 116]) for _ in chars]
    # 保证错落感：相邻字号拉开
    for i in range(1, len(sizes)):
        if abs(sizes[i] - sizes[i - 1]) < 12:
            sizes[i] = 116 if sizes[i - 1] <= 92 else 76
    fonts = []
    for s in sizes:
        path = FONT_BOLD if rng.random() < 0.72 else FONT_REG
        fonts.append(ImageFont.truetype(path, s * SS))
    widths = []
    for ch, f in zip(chars, fonts):
        box = f.getbbox(ch)
        widths.append(box[2] - box[0])
    gap = 6 * SS
    total = sum(widths) + gap * (len(chars) - 1)
    max_total = 1400 * SS
    if total > max_total:  # 等比缩到版心内
        scale = max_total / total
        sizes = [max(40, int(s * scale)) for s in sizes]
        fonts = [ImageFont.truetype(FONT_BOLD if rng.random() < 0.72 else FONT_REG, s * SS)
                 for s in sizes]
        widths = [f.getbbox(ch)[2] - f.getbbox(ch)[0] for ch, f in zip(chars, fonts)]
        total = sum(widths) + gap * (len(chars) - 1)

    orange_idx = set(rng.sample(range(len(chars)), 2))
    x = (W * SS - total) // 2
    cy = H * SS // 2
    for i, (ch, f, w) in enumerate(zip(chars, fonts, widths)):
        color = (217, 119, 87) if i in orange_idx else INK
        tile = Image.new("RGBA", (w + 40 * SS, 170 * SS), (0, 0, 0, 0))
        td = ImageDraw.Draw(tile)
        box = f.getbbox(ch)
        td.text((20 * SS - box[0], 20 * SS - box[1]), ch, font=f, fill=color + (255,))
        angle = rng.uniform(-3.2, 3.2) if rng.random() < 0.45 else 0.0
        if angle:
            tile = tile.rotate(angle, resample=Image.BICUBIC, expand=False)
        jitter = rng.randint(-15, 15) * SS
        img.paste(tile, (x - 20 * SS, cy - 85 * SS + jitter), tile)
        x += w + gap


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default=os.path.join(os.path.dirname(os.path.abspath(__file__)),
                                                  "release-banner.png"))
    ap.add_argument("--seed", type=int, default=None,
                    help="不传则每跑一次随机生成一张不同的图")
    args = ap.parse_args()

    seed = args.seed if args.seed is not None else int.from_bytes(os.urandom(8), "big")
    rng = random.Random(seed)
    img = Image.new("RGB", (W * SS, H * SS), CREAM)
    draw_lines(img, rng)
    draw_slogan(img, rng)
    img = img.resize((W, H), Image.LANCZOS)
    img.save(args.out, "PNG")
    print(f"seed={seed} -> {args.out} ({W}x{H})")


if __name__ == "__main__":
    sys.exit(main())

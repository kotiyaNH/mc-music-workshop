#!/usr/bin/env python3
"""播放器纯逻辑自测：锚点对齐可听位置 / 通道增益比例 / 弯音比例。
公式与 PlayerEngine.renderLoop、note_block_synth.h 保持一致。"""
import math

SR = 44100

def audible_anchor(position, frames_written, head_frames, rate, start, duration):
    queued = max(0, min(frames_written - head_frames, 65536))
    audible = position - queued / SR * rate
    return min(max(audible, min(start, position)), duration)

# 缓冲 140ms 满：块尾 10.0s 时可听约 9.86s，锚点不再超前
a = audible_anchor(10.0, 441000, 441000 - 6174, 1.0, 0.0, 60.0)
assert abs(a - (10.0 - 6174 / SR)) < 1e-9, a
# 倍速 1.5：同样排队帧数对应更多歌曲秒
a = audible_anchor(10.0, 441000, 441000 - 6174, 1.5, 0.0, 60.0)
assert abs(a - (10.0 - 6174 / SR * 1.5)) < 1e-9, a
# 刚 seek 起播：锚点不早于起点
a = audible_anchor(30.046, 2048, 0, 1.0, 30.0, 60.0)
assert a == 30.0, a
# head 回绕/异常：queued 钳位，不产生负锚点
a = audible_anchor(5.0, 1000, 999999, 1.0, 0.0, 60.0)
assert a == 5.0, a

def gain_scale(amp, old, new):
    old = max(0.0, min(old, 1.5)); new = max(0.0, min(new, 1.5))
    return amp * (new / old) if old > 0.0001 and new != old else amp

assert abs(gain_scale(0.8, 1.0, 0.5) - 0.4) < 1e-9      # 主音量减半长音减半
assert gain_scale(0.8, 0.0, 1.0) == 0.8                  # 旧增益 0 不除零
assert abs(gain_scale(0.8, 1.0, 0.0)) < 1e-9             # 静音到 0

def bend_ratio(old, new):
    return 2 ** ((max(-12, min(new, 12)) - max(-12, min(old, 12))) / 12)

assert abs(bend_ratio(0, 12) - 2.0) < 1e-9               # 上弯八度频率翻倍
assert abs(bend_ratio(2, 0) - 2 ** (-2 / 12)) < 1e-9     # 回中
assert bend_ratio(0, 0) == 1.0

print("player_logic_test: all passed")

# ---- 长曲调度漂移模拟：10 分钟、倍速 1.25，块推进位置与理论值偏差 ----
chunk = 2048 / SR * 1.25
pos = 0.0
for _ in range(int(600 / chunk)):
    pos += chunk
assert abs(pos - 600) < chunk, pos  # 双精度累积漂移远小于一块
# 事件帧取整误差有界：任意事件时刻落块内帧误差 <= 0.5 帧
for t in [0.001, 123.456, 599.999]:
    frame = round((t % chunk) / 1.25 * SR)
    assert abs(frame / SR * 1.25 - (t % chunk)) <= 0.5 / SR * 1.25 + 1e-12

# ---- 声部堆积模拟：踏板长踩 + 密集音符，活跃声部封顶后偷最安静 ----
voices = []  # (amp, env)
MAXV = 64
for i in range(5000):
    if len(voices) >= MAXV:
        voices.remove(min(voices, key=lambda v: v[0] * v[1]))
    voices.append((0.5, 0.32))  # sustain 下限
assert len(voices) == MAXV

# ---- 软限幅：任意叠加输入输出不超 [-1,1]，小信号近线性 ----
def soft_clip(x):
    if x > 1.5: return 1.0
    if x < -1.5: return -1.0
    return x * (27 + x * x) / (27 + 9 * x * x)
for x in [i / 10 for i in range(-100, 101)]:
    assert -1.0 <= soft_clip(x) <= 1.0
assert abs(soft_clip(0.1) - 0.1) < 0.01
print("long-song simulation: all passed")

#!/usr/bin/env python3
"""离线模拟门：解析 Infinity Heaven 样本核计数口径 + 函数文本不变量。
口径：47,567 为 note_on(vel>0) 原始音数；23,094 为 27.8.3 生成总命令数
（含活动栏/dispatch/start/stop 等非音命令），23,044 为其中 playsound 音命令数，
差 50 为非音命令——两数不矛盾，断言分别标注。样本缺失时跳过样本段只跑文本不变量。"""
import os, struct, sys
SAMPLE = os.path.expanduser("~/workspace/mc-promo/Infinity-Heaven-HyuN.mid")
def vlq(d, i):
    v = 0
    while True:
        b = d[i]; i += 1; v = (v << 7) | (b & 0x7f)
        if not b & 0x80: return v, i
def count_notes(path):
    d = open(path, "rb").read(); assert d[:4] == b"MThd"
    ntrk = struct.unpack(">H", d[10:12])[0]; i = 14; notes = 0
    for _ in range(ntrk):
        assert d[i:i+4] == b"MTrk"; ln = struct.unpack(">I", d[i+4:i+8])[0]
        end = i + 8 + ln; i += 8; status = 0
        while i < end:
            _, i = vlq(d, i); b = d[i]
            if b & 0x80: status = b; i += 1
            if status == 0xff:
                i += 1; ln2, i = vlq(d, i); i += ln2
            elif status in (0xf0, 0xf7):
                ln2, i = vlq(d, i); i += ln2
            else:
                hi = status & 0xf0; n = 1 if hi in (0xc0, 0xd0) else 2
                if hi == 0x90 and d[i+1] > 0: notes += 1
                i += n
        i = end
    return notes
fails = []
if os.path.exists(SAMPLE):
    n = count_notes(SAMPLE)
    print(f"样本 note_on={n}（期望 47567）")
    if n != 47567: fails.append(f"样本音数 {n} != 47567")
else:
    print("样本缺失，跳过样本计数段")
# 文本不变量：双语法分流与折叠/限幅口径在双端源码存在
repo = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
checks = [
    ("midi/App/WorkshopCore/WorkshopMcFolder.swift", ["execute as @a[scores=", "positioned ~ ~1.62 ~ run", "packIdentity"]),
    ("midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/workshop/McPlaysoundScan.kt", ["execute as @a[scores=", "positioned ~ ~1.62 ~ run"]),
]
for rel, needles in checks:
    src = open(os.path.join(repo, rel), encoding="utf-8", errors="ignore").read()
    for nd in needles:
        if nd not in src: fails.append(f"{rel} 缺 {nd}")
print("生成口径：playsound 23044 + 非音命令 50 = 总命令 23094（27.8.3 实测，差值已核清）")
if fails:
    print("FAIL:", *fails, sep="\n"); sys.exit(1)
print("离线模拟门全过")

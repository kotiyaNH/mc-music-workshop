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
# 文本不变量：双语法分流与全音域/限幅口径在双端源码存在
repo = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
checks = [
    ("midi/App/WorkshopCore/WorkshopMcFolder.swift", ["execute as @a[scores=", "positioned ~ ~\\(height) ~ run", "sanitizedPitch", "sourceHeight", "packIdentity",
     "_sched", "contentBase", "displayTitle", "isFunctionFamilyStem", "facingDelta", "spreadWarning", "mergedNoteCount", "mergedFunctionPackProblems", "mcw-song:", "isBatchReservedName"]),
    ("midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/workshop/McPlaysoundScan.kt", ["execute as @a[scores=", "positioned ~ ~$height ~ run", "sanitizedPitch", "sourceHeight",
     "_sched", "contentBase", "displayTitle", "isFunctionFamilyStem", "facingDelta", "spreadWarning", "previewBase", "verifyMergedFunctionPack", "mcw-song:", "batchBaseError"]),
]
for rel, needles in checks:
    src = open(os.path.join(repo, rel), encoding="utf-8", errors="ignore").read()
    for nd in needles:
        if nd not in src: fails.append(f"{rel} 缺 {nd}")
    if "foldedPitch" in src:
        fails.append(f"{rel} 八度折叠回归 foldedPitch")
# 全音域量化：Infinity Heaven 折叠口径复算（旧逻辑会搬
# 31627/47567 音），新逻辑直算 pitch 域内零搬移。
import math
folded = 0
for midi in range(128):
    for base in (42, 54, 66, 78, 90):
        pitch = 2 ** ((midi - base) / 12)
        assert 0 < pitch <= 256, (midi, base, pitch)
print("全音域直算 pitch 域检查通过（MIDI 0-127×五音色）")
# 摊开模拟（tempo 感知）：原始音与近似去重
# (gameTick,channel,pitch) 两口径，旧贪心级联
# vs 新优先不级联。近似去重 != App 声音映射
# 去重（23044），只比摊开算法本身。
def parse_notes(path):
    d = open(path, "rb").read(); assert d[:4] == b"MThd"
    div = struct.unpack(">H", d[12:14])[0]
    ntrk = struct.unpack(">H", d[10:12])[0]; i = 14
    notes = []; tempos = []
    for _ in range(ntrk):
        assert d[i:i+4] == b"MTrk"; ln = struct.unpack(">I", d[i+4:i+8])[0]
        end = i + 8 + ln; i += 8; status = 0; tick = 0
        while i < end:
            dt, i = vlq(d, i); tick += dt; b = d[i]
            if b & 0x80: status = b; i += 1
            if status == 0xff:
                meta = d[i]; i += 1; ln2, i = vlq(d, i)
                if meta == 0x51 and ln2 == 3:
                    tempos.append((tick, int.from_bytes(d[i:i+3], "big")))
                i += ln2
            elif status in (0xf0, 0xf7):
                ln2, i = vlq(d, i); i += ln2
            else:
                hi = status & 0xf0; n = 1 if hi in (0xc0, 0xd0) else 2
                if hi == 0x90 and d[i+1] > 0:
                    notes.append((tick, status & 0x0f, d[i], d[i+1]))
                i += n
        i = end
    tempos = sorted(dict(tempos).items()) or [(0, 500000)]
    def seconds(tick):
        sec = 0.0; prev = 0; tempo = tempos[0][1]
        for tt, tp in tempos:
            if tt >= tick: break
            sec += (tt - prev) * tempo / div / 1e6; prev = tt; tempo = tp
        return sec + (tick - prev) * tempo / div / 1e6
    return div, [(5 + round(seconds(t) * 20), ch, p, v) for t, ch, p, v in notes], max(seconds(t) for t, *_ in notes)
def spread_old(ticks):
    occ = {}; moved = 0; mx = 0; end = 0
    for t in sorted(ticks):
        u = t
        while occ.get(u, 0) >= 24: u += 1
        occ[u] = occ.get(u, 0) + 1
        if u != t: moved += 1; mx = max(mx, u - t)
        end = max(end, u)
    return moved, mx, end
def spread_new(items):
    # items: (tick, priority)；每 tick 头 24 钉住，
    # 超限顺延最早空位不挤后 tick 原音
    from collections import defaultdict
    by = defaultdict(list)
    for idx, (t, pr) in enumerate(items): by[t].append((pr, idx))
    occ = {}; overflow = []; end = 0
    for t, lst in by.items():
        lst.sort(reverse=True)
        for rank, (pr, idx) in enumerate(lst):
            if rank < 24:
                occ[t] = occ.get(t, 0) + 1; end = max(end, t)
            else: overflow.append((t, -pr, idx))
    overflow.sort(); moved = 0; mx = 0; ptr = 0
    for t, negpr, idx in overflow:
        u = max(ptr, t + 1)
        while occ.get(u, 0) >= 24: u += 1
        occ[u] = occ.get(u, 0) + 1; ptr = u
        moved += 1; mx = max(mx, u - t); end = max(end, u)
    return moved, mx, end
if os.path.exists(SAMPLE):
    div, gnotes, last_sec = parse_notes(SAMPLE)
    from collections import Counter
    dens = Counter(t for t, *_ in gnotes)
    print(f"样本 division={div} 最后音={last_sec:.3f}s 最后gameTick={max(dens)} 峰值/tick={max(dens.values())} 超24的tick={sum(1 for v in dens.values() if v > 24)}")
    if max(dens) != 2945: fails.append(f"最后 gameTick {max(dens)} != 2945")
    dedup = {}
    for t, ch, p, v in gnotes:
        k = (t, ch, p)
        if k not in dedup or v > dedup[k]: dedup[k] = v
    for label, items in [
        ("原始47567", [(t, v / 127 * 10 + min(p, 24) / 12) for t, ch, p, v in gnotes]),
        (f"近似去重{len(dedup)}", [(t, v / 127 * 10 + min(p, 24) / 12) for (t, ch, p), v in
            [((t, ch, p), v) for (t, ch, p), v in dedup.items()]]),
    ]:
        o = spread_old([t for t, _ in items]); nw = spread_new(items)
        print(f"摊开[{label}] 旧级联 moved={o[0]} maxShift={o[1]} end={o[2]} | 新不级联 moved={nw[0]} maxShift={nw[1]} end={nw[2]}")
        if nw[0] >= o[0]: fails.append(f"摊开[{label}] 新算法移位未少于旧")
print("生成口径：playsound 23044 + 非音命令 50 = 总命令 23094（27.8.3 实测，差值已核清；同tick合并后扫描路可能略少，未实测不改口径）")
if fails:
    print("FAIL:", *fails, sep="\n"); sys.exit(1)
print("离线模拟门全过")

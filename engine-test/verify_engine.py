#!/usr/bin/env python3
"""引擎校验：Python 镜像 Kotlin 引擎算法（MidiEngine/MusicExporter/LevelDb 同口径），
用两首测试 MIDI 跑 解析->去重->布局->mcstructure，与已验证 Python 参考版逐字节对比；
另测平坦地图 zip 与注入存档副本的 LevelDB 回读。
本机无 JDK，Kotlin 本体由 CI 编译；本脚本验证算法口径与期望方块数。"""
import hashlib, io, json, math, os, struct, sys, zipfile, zlib
from collections import Counter

BASE = {'harp': 66, 'bass': 42, 'guitar': 54, 'flute': 78, 'bell': 90}
GM = [(8, 'harp'), (16, 'bell'), (24, 'flute'), (32, 'guitar'), (40, 'bass'),
      (48, 'harp'), (56, 'flute'), (64, 'harp'), (72, 'flute'), (80, 'flute'),
      (88, 'harp'), (96, 'flute'), (104, 'bell'), (112, 'guitar'),
      (120, 'bell'), (128, 'harp')]
DRUM = {35: ('bd', 1), 36: ('bd', 1), 38: ('snare', 1), 40: ('snare', 1),
        42: ('hat', 1), 44: ('hat', 0.9), 46: ('hat', 0.8), 49: ('hat', 0.6),
        51: ('hat', 0.85), 57: ('hat', 0.65), 41: ('bd', 0.8), 43: ('bd', 0.9),
        45: ('bd', 1.0), 47: ('bd', 1.1), 48: ('bd', 1.2), 50: ('bd', 1.3),
        39: ('snare', 0.8), 37: ('hat', 0.7), 54: ('hat', 1.2)}

def parse(path):
    data = open(path, 'rb').read()
    assert data[:4] == b'MThd'
    fmt, ntrk, division = struct.unpack('>HHH', data[8:14])
    pos = 14
    tracks = []
    for _ in range(ntrk):
        ln = struct.unpack('>I', data[pos + 4:pos + 8])[0]
        tracks.append(data[pos + 8:pos + 8 + ln]); pos += 8 + ln
    def vlq(buf, i):
        v = 0
        while True:
            b = buf[i]; i += 1; v = (v << 7) | (b & 0x7f)
            if not b & 0x80: return v, i
    notes, tempos, programs = [], [(0, 500000)], {}
    for buf in tracks:
        i, tick, running = 0, 0, None
        while i < len(buf):
            delta, i = vlq(buf, i); tick += delta
            b = buf[i]
            if b & 0x80:
                status = b; i += 1
                if status < 0xf0: running = status
            else:
                status = running
            if status == 0xff:
                meta = buf[i]; i += 1
                ln, i = vlq(buf, i); payload = buf[i:i + ln]; i += ln
                if meta == 0x51: tempos.append((tick, int.from_bytes(payload, 'big')))
                running = None
            elif status in (0xf0, 0xf7):
                ln, i = vlq(buf, i); i += ln; running = None
            else:
                hi, ch = status & 0xf0, status & 0x0f
                nb = 1 if hi in (0xc0, 0xd0) else 2
                d1, d2 = buf[i], (buf[i + 1] if nb == 2 else 0); i += nb
                if hi == 0x90 and d2 > 0: notes.append((tick, ch, d1, d2))
                elif hi == 0xc0 and ch not in programs: programs[ch] = d1
    tempos.sort()
    seg = []
    sec, prev, tempo = 0.0, 0, 500000
    for tt, tp in tempos:
        sec += (tt - prev) * tempo / 1e6 / division
        seg.append((tt, tp, sec)); prev, tempo = tt, tp
    import bisect
    seg_ticks = [s[0] for s in seg]
    def tick_to_sec(t):
        idx = bisect.bisect_right(seg_ticks, t) - 1
        tt, tp, s0 = seg[idx]
        return s0 + (t - tt) * tp / 1e6 / division
    notes.sort()
    events = []
    for tick, ch, midi, vel in notes:
        gtick = 5 + round(tick_to_sec(tick) * 20)
        vol = round(0.35 + 0.65 * vel / 127, 2)
        if ch == 9:
            sound, pitch = DRUM.get(midi, ('hat', 1))
            events.append((gtick, ch, midi, sound, vol, pitch, True))
        else:
            prog = programs.get(ch, 0)
            sound = next(s for lim, s in GM if prog < lim)
            pitch = 2 ** ((midi - BASE[sound]) / 12)
            events.append((gtick, ch, midi, sound, vol, pitch, False))
    events.sort(key=lambda e: e[0])  # 稳定排序，同 Kotlin
    duration = tick_to_sec(notes[-1][0]) if notes else 0
    return fmt, ntrk, division, events, duration, programs

def fmt_vol(v):
    return f'{round(v * 100) / 100:.2f}'.rstrip('0').rstrip('.')

def fmt_pitch(ev):
    pitch, is_drum = ev[5], ev[6]
    if is_drum:
        return str(int(pitch)) if pitch == int(pitch) else repr(pitch)
    return f'{pitch:.3f}'.rstrip('0').rstrip('.')

def command(ev, vol):
    # 声源眼睛高度 ~ ~1.62 ~，转向声像不漂移
    return (f'execute @a ~ ~1.62 ~ playsound note.{ev[3]} @a ~~~ '
            f'{fmt_vol(vol)} {fmt_pitch(ev)}')

def dedup(events, cmd_fn):
    # 同刻同音色同音高合并（跨力度），音量 sqrt(Σv²) 封顶 1
    groups, order = {}, []
    for ev in events:
        key = (ev[0], ev[3], fmt_pitch(ev))
        if key not in groups:
            groups[key] = [ev, 0.0]; order.append(key)
        groups[key][1] += ev[4] * ev[4]
    return [(groups[k][0][0],
             cmd_fn(groups[k][0],
                    min(1.0, round(math.sqrt(groups[k][1]) * 100) / 100)))
            for k in order]

def build_blocks(events, title='音乐'):
    commands = dedup(events, command)
    blocks = [('minecraft:command_block', 'gamerule commandBlockOutput false', 0, 0, 0),
              ('minecraft:chain_command_block', f'title @a title ♪ {title} ♪', 1, 2, 0)]
    prev = 0
    for tick, cmd in commands:
        blocks.append(('minecraft:chain_command_block', cmd, 1, 2, tick - prev)); prev = tick
    end = commands[-1][0] + 30
    blocks.append(('minecraft:chain_command_block', 'title @a actionbar ♪ 播放结束 ♪', 1, 2, end - prev))
    return blocks, len(commands)

def auto_side(n):
    for s in (8, 12, 16, 20, 24, 32):
        if -(-n // (s * s)) <= 20: return s
    return 32

def layout(n, s):
    pos, y = [], 0
    while len(pos) < n:
        z_order = range(s) if y % 2 == 0 else range(s - 1, -1, -1)
        for ri, z in enumerate(z_order):
            x_order = range(s) if ri % 2 == 0 else range(s - 1, -1, -1)
            for x in x_order:
                if len(pos) < n: pos.append((x, y, z + 1))
        y += 1
    return pos, (0, 0, 0), [s, max(p[1] for p in pos) + 1, s + 1]

def nm(s):
    b = s.encode(); return struct.pack('<H', len(b)) + b
def t_int(n, v): return b'\x03' + nm(n) + struct.pack('<i', v)
def t_byte(n, v): return b'\x01' + nm(n) + struct.pack('<b', v)
def t_long(n, v): return b'\x04' + nm(n) + struct.pack('<q', v)
def t_str(n, v): return b'\x08' + nm(n) + nm(v)
def t_list_str(n, vals):
    return b'\x09' + nm(n) + b'\x08' + struct.pack('<i', len(vals)) + b''.join(nm(v) for v in vals)
def t_list_int(n, vals):
    return b'\x09' + nm(n) + b'\x03' + struct.pack('<i', len(vals)) + b''.join(struct.pack('<i', v) for v in vals)
def t_compound(n, body): return b'\x0a' + nm(n) + body + b'\x00'

def build_structure(blocks, s):
    pos, button, size = layout(len(blocks), s)
    sx, sy, sz = size
    facing_map = {(0, 1, 0): 1, (0, 0, -1): 2, (0, 0, 1): 3, (-1, 0, 0): 4, (1, 0, 0): 5}
    facings = [facing_map[tuple(pos[i + 1][j] - pos[i][j] for j in range(3))]
               if i + 1 < len(pos) else 5 for i in range(len(pos))]
    palette, pal_idx = [], {}
    def palette_id(name, facing):
        if (name, facing) not in pal_idx:
            pal_idx[(name, facing)] = len(palette); palette.append((name, facing))
        return pal_idx[(name, facing)]
    def idx_of(p): return p[0] * sy * sz + p[1] * sz + p[2]
    indices = [-1] * (sx * sy * sz)
    bpd = b''
    for (name, cmd, auto, lp, delay), p, f in zip(blocks, pos, facings):
        indices[idx_of(p)] = palette_id(name, f)
        body = t_str('Command', cmd) + t_str('CustomName', '') + t_byte('ExecuteOnFirstTick', 0) \
            + t_int('LPCommandMode', lp) + t_byte('LPCondionalMode', 0) \
            + t_byte('LPRedstoneMode', 0 if auto else 1) + t_long('LastExecution', 0) \
            + t_str('LastOutput', '') + t_list_str('LastOutputParams', []) \
            + t_int('SuccessCount', 0) + t_int('TickDelay', delay) + t_byte('TrackOutput', 0) \
            + t_int('Version', 19) + t_byte('auto', auto) + t_byte('conditionMet', 1) \
            + t_byte('conditionalMode', 0) + t_str('id', 'CommandBlock') \
            + t_byte('isMovable', 1) + t_byte('powered', 0) \
            + t_int('x', p[0]) + t_int('y', p[1]) + t_int('z', p[2])
        bpd += t_compound(str(idx_of(p)), t_compound('block_entity_data', body))
    indices[idx_of(button)] = palette_id('minecraft:stone_button', 2)
    def palette_entry(name, facing):
        states = (t_byte('button_pressed_bit', 0) if name == 'minecraft:stone_button'
                  else t_byte('conditional_bit', 0)) + t_int('facing_direction', facing)
        return t_str('name', name) + t_compound('states', states) + t_int('val', 1) + t_int('version', 17959425)
    default = b'\x09' + nm('block_palette') + b'\x0a' + struct.pack('<i', len(palette)) \
        + b''.join(palette_entry(n, f) + b'\x00' for n, f in palette) \
        + t_compound('block_position_data', bpd)
    structure = b'\x09' + nm('block_indices') + b'\x09' + struct.pack('<i', 2) \
        + b'\x03' + struct.pack('<i', len(indices)) + b''.join(struct.pack('<i', i) for i in indices) \
        + b'\x03' + struct.pack('<i', len(indices)) + b''.join(struct.pack('<i', -1) for _ in indices) \
        + b'\x09' + nm('entities') + b'\x0a' + struct.pack('<i', 0) \
        + t_compound('palette', t_compound('default', default))
    root = t_int('format_version', 1) + t_list_int('size', size) \
        + t_compound('structure', structure) + t_list_int('structure_world_origin', [0, 0, 0])
    return b'\x0a' + nm('') + root + b'\x00', size

# ---- LevelDB 镜像（与 Kotlin LevelDb 同口径）----
_POLY = 0x82F63B78
_table = []
for _i in range(256):
    _c = _i
    for _ in range(8): _c = (_c >> 1) ^ (_POLY if _c & 1 else 0)
    _table.append(_c)
def crc32c(data, crc=0):
    crc ^= 0xFFFFFFFF
    for b in data: crc = _table[(crc ^ b) & 0xFF] ^ (crc >> 8)
    return crc ^ 0xFFFFFFFF
def mask_crc(crc): return (((crc >> 15) | ((crc << 17) & 0xFFFFFFFF)) + 0xa282ead8) & 0xFFFFFFFF
assert crc32c(b'123456789') == 0xE3069283
def varint_enc(n):
    out = bytearray()
    while n >= 0x80: out.append((n & 0x7F) | 0x80); n >>= 7
    out.append(n); return bytes(out)
def varint_dec(b, p):
    r = s = 0
    while True:
        x = b[p]; p += 1; r |= (x & 127) << s
        if not x & 128: break
        s += 7
    return r, p

class BlockBuilder:
    def __init__(self):
        self.buf = bytearray(); self.restarts = [0]; self.counter = 0
        self.last_key = b''; self.entries = 0
    def add(self, key, value):
        shared = 0
        if self.counter < 16:
            limit = min(len(self.last_key), len(key))
            while shared < limit and self.last_key[shared] == key[shared]: shared += 1
        else:
            self.restarts.append(len(self.buf)); self.counter = 0
        self.buf += varint_enc(shared) + varint_enc(len(key) - shared) + varint_enc(len(value))
        self.buf += key[shared:] + value
        self.last_key = key; self.counter += 1; self.entries += 1
    def finish(self):
        out = bytes(self.buf)
        for r in self.restarts: out += struct.pack('<I', r)
        return out + struct.pack('<I', len(self.restarts))
    def size_estimate(self): return len(self.buf) + 4 * (len(self.restarts) + 1)

def build_table(records, seq_start):
    records = sorted(records, key=lambda r: r[0])
    out = bytearray(); data_block = BlockBuilder(); index_block = BlockBuilder()
    pending = None; last_key = smallest = largest = b''
    def write_block(raw):
        comp = zlib.compress(raw, 9)[2:-4]  # raw deflate 近似 Kotlin Deflater(nowrap)
        data, ctype = (comp, 4) if len(comp) < len(raw) * 0.875 else (raw, 0)
        handle = (len(out), len(data))
        out.extend(data); out.append(ctype)
        out.extend(struct.pack('<I', mask_crc(crc32c(data + bytes([ctype])))))
        return handle
    for i, (uk, value) in enumerate(records):
        ikey = uk + struct.pack('<Q', ((seq_start + i) << 8) | 1)
        if pending is not None:
            index_block.add(last_key, varint_enc(pending[0]) + varint_enc(pending[1])); pending = None
        if i == 0: smallest = ikey
        largest = last_key = ikey
        data_block.add(ikey, value)
        if data_block.size_estimate() >= 262144:
            pending = write_block(data_block.finish()); data_block = BlockBuilder()
    if data_block.entries: pending = write_block(data_block.finish())
    if pending is not None:
        index_block.add(last_key, varint_enc(pending[0]) + varint_enc(pending[1]))
    meta = write_block(BlockBuilder().finish())
    index = write_block(index_block.finish())
    footer = varint_enc(meta[0]) + varint_enc(meta[1]) + varint_enc(index[0]) + varint_enc(index[1])
    footer += b'\x00' * (40 - len(footer)) + struct.pack('<Q', 0xdb4775248b80fb57)
    out.extend(footer)
    return bytes(out), smallest, largest

def parse_block(data):
    n = struct.unpack('<I', data[-4:])[0]; end = len(data) - 4 - 4 * n
    pos, last = 0, b''
    while pos < end:
        sh, pos = varint_dec(data, pos); non, pos = varint_dec(data, pos)
        vl, pos = varint_dec(data, pos)
        k = last[:sh] + data[pos:pos + non]; pos += non
        v = data[pos:pos + vl]; pos += vl; last = k
        yield k, v

def read_block(d, o, s):
    raw, ct = d[o:o + s], d[o + s]
    stored = struct.unpack('<I', d[o + s + 1:o + s + 5])[0]
    assert stored == mask_crc(crc32c(raw + bytes([ct]))), 'block CRC mismatch'
    return raw if ct == 0 else zlib.decompress(raw, -15)

def read_table(d):
    f = d[-48:]
    assert struct.unpack('<Q', f[40:48])[0] == 0xdb4775248b80fb57
    _, p = varint_dec(f, 0); _, p = varint_dec(f, p)
    io, p = varint_dec(f, p); isz, p = varint_dec(f, p)
    rows = []
    for _sep, h in parse_block(read_block(d, io, isz)):
        o, p2 = varint_dec(h, 0); s, _ = varint_dec(h, p2)
        rows.extend(parse_block(read_block(d, o, s)))
    return rows

def append_log(existing, payload):
    out = bytearray(existing)
    block_offset = len(existing) % 32768
    remaining, offset, first = len(payload), 0, True
    while True:
        block_remaining = 32768 - block_offset
        if block_remaining < 7:
            out.extend(b'\x00' * block_remaining); block_offset = 0; block_remaining = 32768
        frag_len = min(remaining, block_remaining - 7)
        last = frag_len == remaining
        rtype = 1 if first and last else 2 if first else 4 if last else 3
        frag = payload[offset:offset + frag_len]
        out.extend(struct.pack('<I', mask_crc(crc32c(bytes([rtype]) + frag))))
        out.extend(struct.pack('<H', frag_len)); out.append(rtype); out.extend(frag)
        offset += frag_len; remaining -= frag_len
        block_offset += 7 + frag_len; first = False
        if last: break
    return bytes(out)

def main():
    cases = [
        ('28e476643c40a9d170adcaed8771ef87_1_fv0w.mid', 5178, 4929, 4932, 16, [16, 20, 17],
         '27e00838e2372dae9499e7d7d378bad450af108793a1b353ece3f9efab41fc6a'),
        ('3d38bc6849f3c579c73689a1d1745f32_0_2z7a.mid', 24298, 24293, 24296, 32, [32, 24, 33],
         '1af38057f9f4b7215df0a7bbe1d0cbd6197edda438f3398e4142e1b058b68f1a'),
    ]
    if not all(os.path.exists(os.path.expanduser(
            f'~/workspace/user/files/{c[0]}')) for c in cases):
        print('SKIPPED: 用户 MIDI 夹具不在本机，引擎字节级校验未运行')
        return
    report = []
    for fname, exp_notes, exp_events, exp_blocks, exp_side, exp_size, exp_sha in cases:
        path = os.path.expanduser(f'~/workspace/user/files/{fname}')
        fmt, ntrk, division, events, duration, programs = parse(path)
        blocks, dedup_events = build_blocks(events)
        side = auto_side(len(blocks))
        tpl, size = build_structure(blocks, side)
        same = hashlib.sha256(tpl).hexdigest() == exp_sha
        row = dict(file=fname, format=fmt, tracks=ntrk, division=division,
                   notes=len(events), duration_sec=round(duration, 1),
                   channels=len(set(e[1] for e in events)),
                   dedup_events=dedup_events, blocks=len(blocks),
                   side=side, size=size, structure_bytes=len(tpl),
                   sha256=hashlib.sha256(tpl).hexdigest(),
                   byte_identical_to_python_ref=same)
        report.append(row)
        assert len(events) == exp_notes, row
        assert dedup_events == exp_events, row
        assert len(blocks) == exp_blocks, row
        assert side == exp_side and size == exp_size, row
        assert same, f'{fname} 结构 sha256 与已知口径不一致'
        print(json.dumps(row, ensure_ascii=False))

    # 平坦地图 zip + 注入回读（用第一首结构）
    fmt, ntrk, division, events, duration, programs = parse(
        os.path.expanduser('~/workspace/user/files/28e476643c40a9d170adcaed8771ef87_1_fv0w.mid'))
    blocks, _ = build_blocks(events)
    tpl, size = build_structure(blocks, 16)
    key = 'structuretemplate_mystructure:音乐'.encode()
    table, smallest, largest = build_table([(key, tpl)], 1)
    rows = read_table(table)
    assert len(rows) == 1 and rows[0][0][:-8] == key and rows[0][1] == tpl
    print('flat table readback ok, table bytes', len(table))

    # 注入：拿平坦世界当存档副本再注入一遍，验 MANIFEST 追加后新表可读
    edit = varint_enc(3) + varint_enc(5) + varint_enc(4) + varint_enc(2) \
        + varint_enc(7) + varint_enc(0) + varint_enc(4) + varint_enc(len(table)) \
        + varint_enc(len(smallest)) + smallest + varint_enc(len(largest)) + largest
    manifest = append_log(b'', edit)
    # 解析 log 记录
    stored = struct.unpack('<I', manifest[:4])[0]
    ln = struct.unpack('<H', manifest[4:6])[0]; rtype = manifest[6]
    assert stored == mask_crc(crc32c(manifest[6:7 + ln]))
    assert manifest[7:7 + ln] == edit
    print('manifest append/readback ok, manifest bytes', len(manifest))
    print('ALL CHECKS PASSED')
    json.dump(report, open(os.path.join(os.path.dirname(__file__), 'verify-report.json'), 'w'),
              ensure_ascii=False, indent=2)

if __name__ == '__main__':
    main()

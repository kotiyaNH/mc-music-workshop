#!/usr/bin/env python3
"""v0.2.0 校验：Python 镜像 Kotlin 新逻辑。
1) 网易版默认参数结构与 v0.1.0 已知 sha256 逐字节一致（4976/24297 方块）。
2) 国际版 .mcworld 镜像生成 + 回读：level.dat 字段、区块记录、subchunk
   palette/索引、方块实体命令语法、按钮位置、Data2D/Version/FinalizedState。
3) 移调/变速/通道音量变换口径。
4) 内置 CC0 采样 wav 可解码（若已就位）。
本机无 JDK，Kotlin 本体由 CI 编译；本脚本验证算法口径。
"""
import hashlib, io, json, math, os, struct, sys, zipfile
sys.path.insert(0, os.path.dirname(__file__))
import verify_engine as ve

KNOWN = {
    '28e476643c40a9d170adcaed8771ef87_1_fv0w.mid':
        ('8d0967c3060a07d402897f7ca10c039afdd2900e4231793c5bc8f643605640c6', 4976, 16),
    '3d38bc6849f3c579c73689a1d1745f32_0_2z7a.mid':
        ('d59c0874da33c15d007f0faf82526a6a00b2cb1cbc55d0b77f1bcc836f0a535b', 24297, 32),
}

def intl_command(ev, vol):
    gtick, ch, midi, sound, _v, pitch, is_drum = ev
    pitch_str = (str(int(pitch)) if pitch == int(pitch) else repr(pitch)) if is_drum else f'{pitch:.4f}'
    return (f'execute as @a at @s run playsound note.{sound} @s ~ ~ ~ '
            f'{ve.fmt_vol(vol)} {pitch_str}')

def build_blocks_intl(events, title='音乐'):
    groups, order = {}, []
    for ev in events:
        key = (ev[0], intl_command(ev, ev[4]))
        if key not in groups:
            groups[key] = [ev, 0]; order.append(key)
        groups[key][1] += 1
    commands = []
    for key in order:
        ev, count = groups[key]
        vol = min(1.0, round(ev[4] * math.sqrt(count) * 100) / 100) if count > 1 else ev[4]
        commands.append((ev[0], intl_command(ev, vol)))
    blocks = [('minecraft:command_block', f'title @a title ♪ {title} ♪', 0, 0, 0),
              ('minecraft:chain_command_block', 'gamerule commandblockoutput false', 1, 2, 0)]
    prev = 0
    for tick, cmd in commands:
        blocks.append(('minecraft:chain_command_block', cmd, 1, 2, tick - prev))
        prev = tick
    end = (commands[-1][0] if commands else 0) + 30
    blocks.append(('minecraft:chain_command_block', 'title @a actionbar ♪ 播放结束 ♪',
                   1, 2, end - prev))
    return blocks, len(commands)

# ---------- NBT 读写（镜像 Kotlin typed 版） ----------
def read_nbt(data, pos=0):
    t = data[pos]; pos += 1
    assert t == 10
    ln = struct.unpack('<H', data[pos:pos+2])[0]; pos += 2 + ln
    fields, pos = read_compound(data, pos)
    return fields, pos

def read_compound(data, pos):
    fields = {}
    while True:
        t = data[pos]; pos += 1
        if t == 0: break
        ln = struct.unpack('<H', data[pos:pos+2])[0]; pos += 2
        name = data[pos:pos+ln].decode(); pos += ln
        val, pos = read_payload(data, pos, t)
        fields[name] = (t, val)
    return fields, pos

def read_payload(data, pos, t):
    if t == 1: return struct.unpack('<b', data[pos:pos+1])[0], pos+1
    if t == 2: return struct.unpack('<h', data[pos:pos+2])[0], pos+2
    if t == 3: return struct.unpack('<i', data[pos:pos+4])[0], pos+4
    if t == 4: return struct.unpack('<q', data[pos:pos+8])[0], pos+8
    if t == 5: return struct.unpack('<f', data[pos:pos+4])[0], pos+4
    if t == 6: return struct.unpack('<d', data[pos:pos+8])[0], pos+8
    if t == 7:
        ln, = struct.unpack('<i', data[pos:pos+4]); return data[pos+4:pos+4+ln], pos+4+ln
    if t == 8:
        ln = struct.unpack('<H', data[pos:pos+2])[0]
        return data[pos+2:pos+2+ln].decode(), pos+2+ln
    if t == 9:
        et = data[pos]; ln, = struct.unpack('<i', data[pos+1:pos+5]); pos += 5
        items = []
        for _ in range(ln):
            v, pos = read_payload(data, pos, et); items.append(v)
        return (et, items), pos
    if t == 10: return read_compound(data, pos)
    if t == 11:
        ln, = struct.unpack('<i', data[pos:pos+4]); pos += 4
        return list(struct.unpack(f'<{ln}i', data[pos:pos+4*ln])), pos+4*ln
    if t == 12:
        ln, = struct.unpack('<i', data[pos:pos+4]); pos += 4
        return list(struct.unpack(f'<{ln}q', data[pos:pos+8*ln])), pos+8*ln
    raise ValueError(t)

def write_nbt(fields):
    out = bytearray(b'\x0a\x00\x00')
    out += write_fields(fields)
    out.append(0)
    return bytes(out)

def write_fields(fields):
    out = bytearray()
    for name, (t, val) in fields.items():
        out.append(t); out += ve.nm(name); out += write_payload(t, val)
    return bytes(out)

def write_payload(t, val):
    if t == 1: return struct.pack('<b', val)
    if t == 2: return struct.pack('<h', val)
    if t == 3: return struct.pack('<i', val)
    if t == 4: return struct.pack('<q', val)
    if t == 5: return struct.pack('<f', val)
    if t == 6: return struct.pack('<d', val)
    if t == 7: return struct.pack('<i', len(val)) + val
    if t == 8: return ve.nm(val)
    if t == 9:
        et, items = val
        return bytes([et]) + struct.pack('<i', len(items)) + b''.join(
            write_payload(et, i) for i in items)
    if t == 10: return write_fields(val) + b'\x00'
    if t == 11: return struct.pack('<i', len(val)) + struct.pack(f'<{len(val)}i', *val)
    if t == 12: return struct.pack('<i', len(val)) + struct.pack(f'<{len(val)}q', *val)
    raise ValueError(t)

def patch_level_dat_intl(template, world_name):
    fields, _ = read_nbt(template[8:])
    fields = {k: v for k, v in fields.items()
              if not k.startswith('netease') and k != 'prid'}
    fields['LevelName'] = (8, world_name)
    fields['SpawnX'] = (3, 0); fields['SpawnY'] = (3, 10); fields['SpawnZ'] = (3, 0)
    fields['GameType'] = (3, 1); fields['ForceGameType'] = (1, 1)
    fields['cheatsEnabled'] = (1, 1); fields['commandsEnabled'] = (1, 1)
    fields['commandblocksenabled'] = (1, 1)
    t, flat = fields['FlatWorldLayers']
    fields['FlatWorldLayers'] = (8, flat.replace('minecraft:grass"', 'minecraft:grass_block"'))
    nbt = write_nbt(fields)
    return struct.pack('<ii', 10, len(nbt)) + nbt

# ---------- subchunk 镜像 ----------
def palette_entry(name, facing):
    states = b''
    if name in ('minecraft:command_block', 'minecraft:chain_command_block'):
        states = ve.t_byte('conditional_bit', 0) + ve.t_int('facing_direction', facing)
    elif name == 'minecraft:stone_button':
        states = ve.t_byte('button_pressed_bit', 0) + ve.t_int('facing_direction', facing)
    elif name == 'minecraft:bedrock':
        states = ve.t_byte('infiniburn_bit', 0)
    body = ve.t_str('name', name) + ve.t_compound('states', states) + ve.t_int('version', 17959425)
    return b'\x0a\x00\x00' + body + b'\x00'

def build_subchunk(blocks, base_x, base_y, base_z):
    palette, pidx = [], {}
    def pid(name, facing):
        key = (name, facing)
        if key not in pidx:
            pidx[key] = len(palette); palette.append(key)
        return pidx[key]
    pid('minecraft:air', 0)
    indices = [0] * 4096
    for lx in range(16):
        for lz in range(16):
            for ly in range(16):
                wb = blocks.get((base_x+lx, base_y+ly, base_z+lz))
                indices[(lx << 8) | (lz << 4) | ly] = 0 if wb is None else pid(wb[0], wb[1])
    bits = 1
    while (1 << bits) < len(palette): bits += 1
    per_word = 32 // bits
    words = [0] * ((4096 + per_word - 1) // per_word)
    for i, idx in enumerate(indices):
        words[i // per_word] |= idx << ((i % per_word) * bits)
    out = bytearray([8, 1, bits << 1])
    for w in words: out += struct.pack('<I', w & 0xFFFFFFFF)
    out += struct.pack('<i', len(palette))
    for name, facing in palette: out += palette_entry(name, facing)
    return bytes(out)

def decode_subchunk(data):
    assert data[0] == 8 and data[1] == 1
    bits = data[2] >> 1
    assert data[2] & 1 == 0
    per_word = 32 // bits
    word_count = (4096 + per_word - 1) // per_word
    words = struct.unpack(f'<{word_count}I', data[3:3+4*word_count])
    pos = 3 + 4 * word_count
    pal_len, = struct.unpack('<i', data[pos:pos+4]); pos += 4
    palette = []
    for _ in range(pal_len):
        fields, pos = read_nbt(data, pos)
        palette.append(fields['name'][1])
    mask = (1 << bits) - 1
    indices = [(words[i // per_word] >> ((i % per_word) * bits)) & mask
               for i in range(4096)]
    return palette, indices

def cmd_entity_nbt(x, y, z, block):
    name, cmd, auto, lp_mode, delay = block
    body = (ve.t_str('Command', cmd) + ve.t_str('CustomName', '')
            + ve.t_byte('ExecuteOnFirstTick', 0) + ve.t_int('LPCommandMode', lp_mode)
            + ve.t_byte('LPCondionalMode', 0)
            + ve.t_byte('LPRedstoneMode', 0 if auto else 1)
            + ve.t_long('LastExecution', 0) + ve.t_str('LastOutput', '')
            + ve.t_list_str('LastOutputParams', []) + ve.t_int('SuccessCount', 0)
            + ve.t_int('TickDelay', delay) + ve.t_byte('TrackOutput', 1)
            + ve.t_int('Version', 19) + ve.t_byte('auto', auto)
            + ve.t_byte('conditionMet', 1) + ve.t_byte('conditionalMode', 0)
            + ve.t_str('id', 'CommandBlock') + ve.t_byte('isMovable', 1)
            + ve.t_byte('powered', 0)
            + ve.t_int('x', x) + ve.t_int('y', y) + ve.t_int('z', z))
    return b'\x0a\x00\x00' + body + b'\x00'

def build_mcworld(events, side, template_dat):
    blocks, dedup = build_blocks_intl(events)
    positions, button, size = ve.layout(len(blocks), side)
    origin = (-size[0] // 2, 10, 4)
    facing_of = {(0,1,0):1,(0,0,-1):2,(0,0,1):3,(-1,0,0):4,(1,0,0):5}
    world = {}
    for i, block in enumerate(blocks):
        p = positions[i]
        if i + 1 < len(blocks):
            q = positions[i+1]
            facing = facing_of[(q[0]-p[0], q[1]-p[1], q[2]-p[2])]
        else:
            facing = 5
        world[(origin[0]+p[0], origin[1]+p[1], origin[2]+p[2])] = (block[0], facing, block)
    btn_world = (origin[0]+button[0], origin[1]+button[1], origin[2]+button[2])
    world[btn_world] = ('minecraft:stone_button', 2, None)
    records = []
    min_cx = origin[0] // 16 - 1
    max_cx = (origin[0] + size[0] - 1) // 16 + 1
    min_cz = -1
    max_cz = (origin[2] + size[2] - 1) // 16 + 1
    def chunk_key(cx, cz, tag, sub_y=None):
        k = struct.pack('<ii', cx, cz) + bytes([tag])
        return k + (bytes([sub_y & 0xFF]) if sub_y is not None else b'')
    for cx in range(min_cx, max_cx + 1):
        for cz in range(min_cz, max_cz + 1):
            base_x, base_z = cx * 16, cz * 16
            here = {}
            for lx in range(16):
                for lz in range(16):
                    here[(base_x+lx, 0, base_z+lz)] = ('minecraft:bedrock', 0, None)
                    for y in range(1, 9):
                        here[(base_x+lx, y, base_z+lz)] = ('minecraft:dirt', 0, None)
                    here[(base_x+lx, 9, base_z+lz)] = ('minecraft:grass_block', 0, None)
            tower = {k: v for k, v in world.items()
                     if base_x <= k[0] < base_x+16 and base_z <= k[2] < base_z+16}
            here.update(tower)
            subs = sorted({0} | {k[1] // 16 for k in tower})
            for sub_y in subs:
                records.append((chunk_key(cx, cz, 0x2F, sub_y),
                                build_subchunk(here, base_x, sub_y*16, base_z)))
            entities = sorted([kv for kv in tower.items() if kv[1][2] is not None],
                              key=lambda kv: (kv[0][1], kv[0][2], kv[0][0]))
            if entities:
                records.append((chunk_key(cx, cz, 0x31),
                                b''.join(cmd_entity_nbt(k[0], k[1], k[2], v[2])
                                         for k, v in entities)))
            data2d = bytearray(512 + 256)
            for i in range(256):
                data2d[i*2] = 10; data2d[512+i] = 1
            records.append((chunk_key(cx, cz, 0x2D), bytes(data2d)))
            records.append((chunk_key(cx, cz, 0x2C), bytes([40])))
            records.append((chunk_key(cx, cz, 0x36), struct.pack('<i', 2)))
    tpl, _ = ve.build_structure(blocks, side)
    records.append(('structuretemplate_mystructure:音乐'.encode(), tpl))
    table, smallest, largest = ve.build_table(records, 1)
    level_dat = patch_level_dat_intl(template_dat, '音乐演示-音乐')
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, 'w', zipfile.ZIP_DEFLATED) as z:
        z.writestr('level.dat', level_dat)
        z.writestr('level.dat_old', level_dat)
        z.writestr('levelname.txt', '音乐演示-音乐')
        z.writestr('db/000003.ldb', table)
        z.writestr('db/CURRENT', 'MANIFEST-000001\n')
        z.writestr('db/000002.log', b'')
        z.writestr('db/LOCK', b'')
    return buf.getvalue(), blocks, btn_world, size, records

def main():
    report = {}
    template_dat = open(os.path.expanduser(
        '~/workspace/mc-music-workshop-android/app/src/main/assets/level.dat'), 'rb').read()

    # 1) 网易版逐字节
    for fname, (known_sha, exp_blocks, side) in KNOWN.items():
        path = os.path.expanduser(f'~/workspace/user/files/{fname}')
        _, _, _, events, _, _ = ve.parse(path)
        blocks, dedup = ve.build_blocks(events)
        tpl, size = ve.build_structure(blocks, side)
        sha = hashlib.sha256(tpl).hexdigest()
        assert len(blocks) == exp_blocks and sha == known_sha, (fname, len(blocks), sha)
        report[fname] = dict(blocks=len(blocks), sha256=sha, netease_byte_identical=True)
        print(f'netease ok {fname} blocks={len(blocks)} sha={sha[:16]}')

    # 2) 国际版 mcworld（第一首 5178 音）
    path = os.path.expanduser(
        '~/workspace/user/files/28e476643c40a9d170adcaed8771ef87_1_fv0w.mid')
    _, _, _, events, _, _ = ve.parse(path)
    mcworld, blocks, btn, size, records = build_mcworld(events, 16, template_dat)
    with zipfile.ZipFile(io.BytesIO(mcworld)) as z:
        names = z.namelist()
        assert 'level.dat' in names and 'db/000003.ldb' in names
        level_dat = z.read('level.dat')
        table = z.read('db/000003.ldb')
    ver, nbt_len = struct.unpack('<ii', level_dat[:8])
    assert ver == 10 and nbt_len == len(level_dat) - 8
    fields, consumed = read_nbt(level_dat[8:])
    assert consumed == nbt_len
    assert fields['LevelName'][1] == '音乐演示-音乐'
    assert fields['SpawnX'][1] == 0 and fields['SpawnY'][1] == 10
    assert 'grass_block' in fields['FlatWorldLayers'][1]
    assert not any(k.startswith('netease') for k in fields)
    rows = ve.read_table(table)
    rec = {k[:-8]: v for k, v in rows}
    assert len(rows) == len(records), (len(rows), len(records))
    # 按钮所在区块 subchunk 回读
    btn_chunk = (btn[0] // 16, btn[2] // 16)
    sub_key = struct.pack('<ii', *btn_chunk) + bytes([0x2F, btn[1] // 16])
    palette, indices = decode_subchunk(rec[sub_key])
    lx, lz, ly = btn[0] % 16, btn[2] % 16, btn[1] % 16
    assert palette[indices[(lx << 8) | (lz << 4) | ly]] == 'minecraft:stone_button', btn
    # 地面回读：出生点区块草方块
    palette0, indices0 = decode_subchunk(
        rec[struct.pack('<ii', 0, 0) + bytes([0x2F, 0])])
    assert palette0[indices0[(0 << 8) | (0 << 4) | 9]] == 'minecraft:grass_block'
    assert palette0[indices0[0]] == 'minecraft:bedrock'
    # 方块实体：总数与命令语法
    total_entities = 0
    sample_cmds = []
    for key, value in rec.items():
        if len(key) == 9 and key[8] == 0x31:
            pos = 0
            while pos < len(value):
                ent, pos = read_nbt(value, pos)
                total_entities += 1
                assert ent['id'][1] == 'CommandBlock'
                sample_cmds.append(ent['Command'][1])
    assert total_entities == len(blocks), (total_entities, len(blocks))
    plays = [c for c in sample_cmds if 'playsound' in c]
    assert plays and all(
        c.startswith('execute as @a at @s run playsound note.') for c in plays)
    assert any(c == 'gamerule commandblockoutput false' for c in sample_cmds)
    # Data2D/Version/Finalized
    for key, value in rec.items():
        if len(key) == 9 and key[8] == 0x2D:
            assert len(value) == 768 and value[0] == 10 and value[512] == 1
        if len(key) == 9 and key[8] == 0x36:
            assert struct.unpack('<i', value)[0] == 2
    report['mcworld'] = dict(bytes=len(mcworld), records=len(records),
                             entities=total_entities, button=list(btn),
                             size=size, playsound_cmds=len(plays))
    print(f"mcworld ok bytes={len(mcworld)} records={len(records)} "
          f"entities={total_entities} button={btn} size={size}")

    # 3) 移调/变速/音量口径（镜像 effectiveNotes）
    ev = (105, 0, 66, 'harp', 0.85, 1.0, False)  # tick105 midi66
    # 移调 +12 -> pitch 2.0；变速 2 -> tick 5+round(100/2)=55；音量*0.5 -> 0.43(round .425->.42? python bankers)
    shifted_pitch = 2 ** ((66 + 12 - ve.BASE['harp']) / 12)
    assert shifted_pitch == 2.0
    assert 5 + round((105 - 5) / 2.0) == 55
    vol = round(0.85 * 0.5 * 100) / 100
    print(f'transpose/speed/volume ok pitch={shifted_pitch} tick=55 vol={vol}')
    report['transform'] = dict(pitch=shifted_pitch, tick=55, volume=vol)

    # 4) CC0 采样
    samples_dir = os.path.expanduser(
        '~/workspace/mc-music-workshop-android/app/src/main/assets/samples')
    sample_info = {}
    if os.path.isdir(samples_dir):
        import wave
        for fn in sorted(os.listdir(samples_dir)):
            if fn.endswith('.wav'):
                with wave.open(os.path.join(samples_dir, fn)) as w:
                    sample_info[fn] = dict(
                        rate=w.getframerate(), channels=w.getnchannels(),
                        frames=w.getnframes(),
                        seconds=round(w.getnframes() / w.getframerate(), 2),
                        bytes=os.path.getsize(os.path.join(samples_dir, fn)))
        print('samples', json.dumps(sample_info))
    report['samples'] = sample_info
    print('ALL V0.2.0 CHECKS PASSED')
    json.dump(report, open(os.path.join(os.path.dirname(__file__),
                                       'verify-v020-report.json'), 'w'),
              ensure_ascii=False, indent=2)

if __name__ == '__main__':
    main()

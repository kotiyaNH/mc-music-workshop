#!/usr/bin/env python3
"""v0.2.1 校验：镜像 Kotlin 性能修复后的语义。
1) 结构字节与已知 sha256 一致（播放优化后口径）。
2) mcworld 新分组（按区块一次分组 + 地面按 y 计算）与旧版逐区块全扫
   解码后的方块集合一致；方块实体数/命令一致；大曲跳过兜底模板。
3) SSTable 新打包（块封口后换新 builder + Deflater 1 级）回读记录
   与输入逐条一致；旧版 builder 不重置会串块（回归用例）。
4) 大曲各阶段耗时对比（本机 Python 口径，只看相对量级）。
本机无 JDK，Kotlin 本体由 CI 编译；本脚本验证算法口径。
"""
import hashlib, io, json, os, struct, sys, time, zipfile, zlib
sys.path.insert(0, os.path.dirname(__file__))
import verify_engine as ve
import verify_v020 as v20

MIDI_DIR = os.path.expanduser('~/workspace/user/files')
TEMPLATE_MAX = 8000


def build_subchunk_new(tower_here, sub_y):
    """镜像 v0.2.1 buildSubChunk：本地索引打包 + 地面按世界 y 计算。"""
    palette, pidx = [], {}
    def pid(name, facing):
        key = (name, facing)
        if key not in pidx:
            pidx[key] = len(palette); palette.append(key)
        return pidx[key]
    pid('minecraft:air', 0)
    indices = [0] * 4096
    base_y = sub_y * 16
    for lx in range(16):
        for lz in range(16):
            for ly in range(16):
                wb = tower_here.get((sub_y << 12) | (lx << 8) | (lz << 4) | ly)
                wy = base_y + ly
                if wb is not None:
                    indices[(lx << 8) | (lz << 4) | ly] = pid(wb[0], wb[1])
                elif wy == 0:
                    indices[(lx << 8) | (lz << 4) | ly] = pid('minecraft:bedrock', 0)
                elif 1 <= wy <= 8:
                    indices[(lx << 8) | (lz << 4) | ly] = pid('minecraft:dirt', 0)
                elif wy == 9:
                    indices[(lx << 8) | (lz << 4) | ly] = pid('minecraft:grass_block', 0)
    bits = 1
    while (1 << bits) < len(palette):
        bits += 1
    per_word = 32 // bits
    words = [0] * ((4096 + per_word - 1) // per_word)
    for i, v in enumerate(indices):
        words[i // per_word] |= v << ((i % per_word) * bits)
    out = bytearray([8, 1, bits << 1])
    for w in words:
        out += struct.pack('<I', w & 0xFFFFFFFF)
    out += struct.pack('<i', len(palette))
    for name, facing in palette:
        out += v20.palette_entry(name, facing)
    return bytes(out)


def build_table_new(records, seq_start, level=1):
    """镜像 v0.2.1 buildTable：封口换新 builder、Deflater 低等级。"""
    recs = sorted(records, key=lambda r: r[0])
    out = bytearray()
    data_block = ve.BlockBuilder()
    index_block = ve.BlockBuilder()
    pending = None
    last_key = b''
    smallest = largest = b''

    def write_block(raw):
        comp = zlib.compress(raw, level)[2:-4]  # raw deflate
        use = len(comp) < len(raw) * 0.875
        data = comp if use else raw
        typ = 4 if use else 0
        handle = (len(out), len(data))
        out.extend(data); out.append(typ)
        out.extend(struct.pack('<I', ve.mask_crc(ve.crc32c(data + bytes([typ])))))
        return handle

    for i, (ukey, value) in enumerate(recs):
        ikey = ukey + struct.pack('<Q', ((seq_start + i) << 8) | 1)
        if pending is not None:
            index_block.add(last_key, ve.varint_enc(pending[0]) + ve.varint_enc(pending[1]))
            pending = None
        if i == 0:
            smallest = ikey
        largest = ikey; last_key = ikey
        data_block.add(ikey, value)
        if data_block.size_estimate() >= 262144:
            pending = write_block(data_block.finish())
            data_block = ve.BlockBuilder()  # v0.2.1 修复点
    if data_block.entries > 0:
        pending = write_block(data_block.finish())
    if pending is not None:
        index_block.add(last_key, ve.varint_enc(pending[0]) + ve.varint_enc(pending[1]))
    meta = write_block(ve.BlockBuilder().finish())
    index = write_block(index_block.finish())
    footer = bytearray()
    for off, sz in (meta, index):
        footer += ve.varint_enc(off) + ve.varint_enc(sz)
    footer += b'\x00' * (40 - len(footer))
    footer += struct.pack('<Q', 0xdb4775248b80fb57)
    out += footer
    return bytes(out), smallest, largest


def mcworld_records_new(events, side):
    """镜像 v0.2.1 buildMcWorld 的分组与记录生成（不含 level.dat/zip）。"""
    blocks, _ = v20.build_blocks_intl(events)
    positions, button, size = ve.layout(len(blocks), side)
    origin_x, origin_y, origin_z = -size[0] // 2, 10, 4
    facing_of = {(0, 1, 0): 1, (0, 0, -1): 2, (0, 0, 1): 3, (-1, 0, 0): 4, (1, 0, 0): 5}
    by_chunk, entities_by_chunk = {}, {}
    def put(wx, wy, wz, wb):
        cx, cz = wx // 16, wz // 16
        sub_y = wy // 16
        local = (sub_y << 12) | ((wx - cx * 16) << 8) | ((wz - cz * 16) << 4) | (wy - sub_y * 16)
        by_chunk.setdefault((cx, cz), {})[local] = wb
        if wb[2] is not None:
            entities_by_chunk.setdefault((cx, cz), []).append((wx, wy, wz))
    for i, block in enumerate(blocks):
        p = positions[i]
        if i + 1 < len(blocks):
            q = positions[i + 1]
            facing = facing_of.get((q[0] - p[0], q[1] - p[1], q[2] - p[2]), 5)
        else:
            facing = 5
        put(origin_x + p[0], origin_y + p[1], origin_z + p[2], (block[0], facing, block))
    put(origin_x + button[0], origin_y + button[1], origin_z + button[2],
        ('minecraft:stone_button', 2, None))
    records = []
    entity_total = 0
    min_cx, max_cx = origin_x // 16 - 1, (origin_x + size[0] - 1) // 16 + 1
    min_cz, max_cz = -1, (origin_z + size[2] - 1) // 16 + 1
    for cx in range(min_cx, max_cx + 1):
        for cz in range(min_cz, max_cz + 1):
            tower = by_chunk.get((cx, cz), {})
            subs = sorted({0} | {k >> 12 for k in tower})
            for sub_y in subs:
                key = struct.pack('<ii', cx, cz) + bytes([0x2F, sub_y & 0xFF])
                records.append((key, build_subchunk_new(tower, sub_y)))
            ents = sorted(entities_by_chunk.get((cx, cz), []),
                          key=lambda t: (t[1], t[2], t[0]))
            if ents:
                entity_total += len(ents)
                blob = bytearray()
                for wx, wy, wz in ents:
                    sub_y = wy // 16
                    local = (sub_y << 12) | ((wx - cx * 16) << 8) | \
                        ((wz - cz * 16) << 4) | (wy - sub_y * 16)
                    blob += v20.cmd_entity_nbt(wx, wy, wz, tower[local][2])
                records.append((struct.pack('<ii', cx, cz) + bytes([0x31]), bytes(blob)))
            data2d = bytearray(512 + 256)
            for i in range(256):
                data2d[i * 2] = 10
                data2d[512 + i] = 1
            records.append((struct.pack('<ii', cx, cz) + bytes([0x2D]), bytes(data2d)))
            records.append((struct.pack('<ii', cx, cz) + bytes([0x2C]), bytes([40])))
            records.append((struct.pack('<ii', cx, cz) + bytes([0x36]),
                            bytes([2, 0, 0, 0])))
    return records, len(blocks), entity_total, size


def decoded_world(records):
    """把记录解码成世界坐标方块集合 + 实体命令列表，用于新旧语义对比。"""
    world, commands = {}, []
    for key, value in records:
        if len(key) < 9:
            continue
        cx, cz = struct.unpack('<ii', key[:8])
        tag = key[8]
        if tag == 0x2F:
            sub_y = struct.unpack('<b', key[9:10])[0]
            palette, indices = v20.decode_subchunk(value)
            for idx, pal_idx in enumerate(indices):
                name = palette[pal_idx]
                if name != 'minecraft:air':
                    lx, lz, ly = idx >> 8, (idx >> 4) & 15, idx & 15
                    world[(cx * 16 + lx, sub_y * 16 + ly, cz * 16 + lz)] = name
        elif tag == 0x31:
            pos = 0
            while pos < len(value):
                fields, pos = v20.read_nbt(value, pos)
                commands.append((fields['x'][1], fields['y'][1], fields['z'][1],
                                 fields['Command'][1], fields['TickDelay'][1]))
    return world, sorted(commands)


def main():
    if not all(os.path.exists(os.path.join(MIDI_DIR, f)) for f in v20.KNOWN):
        print('SKIPPED: 用户 MIDI 夹具不在本机，字节级校验未运行')
        return
    report = {}
    template_dat = open(os.path.join(
        os.path.dirname(__file__), '..', 'app', 'src', 'main', 'assets',
        'level.dat'), 'rb').read()
    for fname, (sha, block_count, side) in v20.KNOWN.items():
        _, _, _, events, _, _ = ve.parse(os.path.join(MIDI_DIR, fname))
        # 1) 结构字节不变
        blocks, _ = ve.build_blocks(events)
        structure, _ = ve.build_structure(blocks, side)
        assert hashlib.sha256(structure).hexdigest() == sha, fname
        assert len(blocks) == block_count
        # 2) mcworld 新旧语义一致（旧版含兜底模板记录，单独剔除后对比）
        t0 = time.perf_counter()
        old_zip = v20.build_mcworld(events, side, template_dat)[0]
        t_old = time.perf_counter() - t0
        with zipfile.ZipFile(io.BytesIO(old_zip)) as z:
            old_table = z.read('db/000003.ldb')
        old_records = [(k[:-8], v) for k, v in ve.read_table(old_table)]
        old_records = [r for r in old_records
                       if not r[0].startswith(b'structuretemplate_')]
        t0 = time.perf_counter()
        new_records, nblocks, entity_total, size = mcworld_records_new(events, side)
        t_new = time.perf_counter() - t0
        assert nblocks == block_count and entity_total == block_count
        old_world, old_cmds = decoded_world(old_records)
        new_world, new_cmds = decoded_world(new_records)
        assert old_world == new_world, (fname, len(old_world), len(new_world))
        assert old_cmds == new_cmds, fname
        assert all('execute as @a at @s positioned ~ ~1.62 ~ run playsound' in c[3]
                   for c in new_cmds if 'playsound' in c[3])
        # 3) 新打包回读逐条一致（含跨 256KB 块封口）
        table, smallest, largest = build_table_new(new_records, 1, level=1)
        back = [(k[:-8], v) for k, v in ve.read_table(table)]
        assert back == sorted(new_records, key=lambda r: r[0]), fname
        # 4) 压缩等级耗时对比（同一批记录）
        timings = {}
        for level in (9, 1):
            t0 = time.perf_counter()
            build_table_new(new_records, 1, level=level)
            timings[f'deflate{level}'] = round(time.perf_counter() - t0, 3)
        report[fname] = {
            'blocks': block_count, 'size': list(size),
            'records': len(new_records), 'world_blocks': len(new_world),
            'template_fallback': block_count <= TEMPLATE_MAX,
            'old_mcworld_sec': round(t_old, 3),
            'new_records_sec': round(t_new, 3),
            'table_bytes': len(table), 'timings': timings,
        }
        print(fname, report[fname])
    # 回归：多块封口后记录不串（旧 builder 不重置的 bug 场景）
    many = [(f'key{i:05d}'.encode(), os.urandom(300)) for i in range(3000)]
    table, _, _ = build_table_new(many, 1, level=1)
    back = [(k[:-8], v) for k, v in ve.read_table(table)]
    assert back == sorted(many, key=lambda r: r[0])
    print('multi-block table regression ok, bytes', len(table))
    out = os.path.join(os.path.dirname(__file__), 'verify-v021-report.json')
    json.dump(report, open(out, 'w'), ensure_ascii=False, indent=2)
    print('ALL OK ->', out)


if __name__ == '__main__':
    main()

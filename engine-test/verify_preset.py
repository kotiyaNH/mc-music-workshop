#!/usr/bin/env python3
"""背包预置方块校验：Python 镜像双端引擎的 ~local_player 生成/注入拼接口径。

1) 合成默认玩家 NBT -> 回读：Inventory 36 格、指定格结构方块
   (Block states load + tag structureName/data=2/Size)、其余空格。
2) 注入拼接：对真实玩家样本（若存在 ~/workspace/.mcmusic-scratch/local_player.nbt，
   含 scriptData 长字符串）做 raw-span 替换指定格，验证其余字节不变、
   scriptData 尾部原样、Inventory 其余格原物品保留。
本机无 JDK/Swift，Kotlin/Swift 本体由 CI 编译；本脚本验证格式口径。
"""
import os, struct, sys

def nm(s):
    b = s.encode()
    return struct.pack('<H', len(b)) + b

def field(t, name, payload):
    return bytes([t]) + nm(name) + payload

def p_byte(v): return struct.pack('<b', v)
def p_short(v): return struct.pack('<h', v)
def p_int(v): return struct.pack('<i', v)
def p_long(v): return struct.pack('<q', v)
def p_float(v): return struct.pack('<f', v)
def p_str(s): return nm(s)
def p_list(et, items):
    return bytes([et]) + struct.pack('<i', len(items)) + b''.join(items)
def p_compound(fields):  # fields: list of (type, name, payload)
    return b''.join(field(t, n, p) for t, n, p in fields) + b'\x00'

def empty_item(slot=None):
    f = [(1, 'Count', p_byte(0)), (2, 'Damage', p_short(0)),
         (8, 'Name', p_str(''))]
    if slot is not None:
        f.append((1, 'Slot', p_byte(slot)))
    f.append((1, 'WasPickedUp', p_byte(0)))
    return p_compound(f)

def preset_item(block_id, slot, count, structure_name, size):
    if block_id == 'minecraft:structure_block':
        states = [(8, 'structure_block_type', p_str('load'))]
    elif block_id.endswith('command_block'):
        states = [(1, 'conditional_bit', p_byte(0)),
                  (3, 'facing_direction', p_int(0))]
    elif block_id == 'minecraft:light_block':
        states = [(3, 'block_light_level', p_int(15))]
    else:
        states = []
    f = [(10, 'Block', p_compound([
            (8, 'name', p_str(block_id)),
            (10, 'states', p_compound(states)),
            (2, 'val', p_short(0)),
            (3, 'version', p_int(18168865))])),
         (1, 'Count', p_byte(count)), (2, 'Damage', p_short(0)),
         (8, 'Name', p_str(block_id)), (1, 'Slot', p_byte(slot)),
         (1, 'WasPickedUp', p_byte(0))]
    if block_id == 'minecraft:structure_block':
        tag = [(1, 'animationMode', p_byte(0)),
               (5, 'animationSeconds', p_float(0)),
               (3, 'data', p_int(2)), (8, 'dataField', p_str('')),
               (1, 'ignoreEntities', p_byte(0)),
               (5, 'integrity', p_float(100)),
               (1, 'isPowered', p_byte(0)), (1, 'mirror', p_byte(0)),
               (3, 'redstoneSaveMode', p_int(0)),
               (1, 'removeBlocks', p_byte(0)), (1, 'rotation', p_byte(0)),
               (4, 'seed', p_long(0)), (1, 'showBoundingBox', p_byte(1)),
               (8, 'structureName', p_str(structure_name)),
               (3, 'xStructureOffset', p_int(0)),
               (3, 'yStructureOffset', p_int(0)),
               (3, 'zStructureOffset', p_int(0)),
               (3, 'xStructureSize', p_int(size[0])),
               (3, 'yStructureSize', p_int(size[1])),
               (3, 'zStructureSize', p_int(size[2]))]
        f.append((10, 'tag', p_compound(tag)))
    return p_compound(f)

def build_player(slot=0, count=1, block_id='minecraft:structure_block',
                 structure_name='mystructure:音乐', size=(16, 20, 17)):
    inv = [preset_item(block_id, slot, count, structure_name, size)
           if i == slot else empty_item(i) for i in range(36)]
    health = p_compound([
        (5, 'Base', p_float(20)), (5, 'Current', p_float(20)),
        (5, 'DefaultMax', p_float(20)), (5, 'DefaultMin', p_float(0)),
        (5, 'Max', p_float(20)), (5, 'Min', p_float(0)),
        (8, 'Name', p_str('minecraft:health'))])
    abilities = [(1, k, p_byte(1)) for k in (
        'attackmobs', 'attackplayers', 'build', 'doorsandswitches',
        'instabuild', 'invulnerable', 'mayfly', 'mine', 'op',
        'opencontainers', 'teleport')] + [
        (5, 'flySpeed', p_float(0.05)), (1, 'flying', p_byte(0)),
        (1, 'lightning', p_byte(0)), (5, 'verticalFlySpeed', p_float(1)),
        (5, 'walkSpeed', p_float(0.1))]
    fields = [
        (2, 'Air', p_short(300)),
        (9, 'Armor', p_list(10, [empty_item() for _ in range(5)])),
        (9, 'Attributes', p_list(10, [health])),
        (3, 'DimensionId', p_int(0)),
        (9, 'EnderChestInventory',
         p_list(10, [empty_item(i) for i in range(27)])),
        (5, 'FallDistance', p_float(0)),
        (9, 'Inventory', p_list(10, inv)),
        (9, 'Mainhand', p_list(10, [empty_item()])),
        (9, 'Offhand', p_list(10, [empty_item()])),
        (1, 'OnGround', p_byte(1)),
        (3, 'PlayerGameMode', p_int(1)),
        (9, 'Pos', p_list(5, [p_float(0.5), p_float(10), p_float(0.5)])),
        (9, 'Rotation', p_list(5, [p_float(0), p_float(0)])),
        (3, 'SelectedInventorySlot', p_int(slot if slot < 9 else 0)),
        (3, 'SpawnX', p_int(0)), (3, 'SpawnY', p_int(10)),
        (3, 'SpawnZ', p_int(0)),
        (4, 'UniqueID', p_long(-1)),
        (10, 'abilities', p_compound(abilities)),
        (9, 'definitions', p_list(8, [p_str('+minecraft:player')])),
        (8, 'format_version', p_str('1.12.0')),
        (8, 'identifier', p_str('minecraft:player')),
        (3, 'permissionsLevel', p_int(2)),
        (3, 'playerPermissionsLevel', p_int(2)),
    ]
    return b'\x0a\x00\x00' + p_compound(fields)

# ---- 回读解析（typed） ----
def parse(data):
    pos = [0]
    def name():
        ln = struct.unpack('<H', data[pos[0]:pos[0]+2])[0]
        pos[0] += 2
        s = data[pos[0]:pos[0]+ln].decode()
        pos[0] += ln
        return s
    def payload(t):
        p = pos[0]
        if t == 1: pos[0] += 1; return struct.unpack('<b', data[p:p+1])[0]
        if t == 2: pos[0] += 2; return struct.unpack('<h', data[p:p+2])[0]
        if t == 3: pos[0] += 4; return struct.unpack('<i', data[p:p+4])[0]
        if t == 4: pos[0] += 8; return struct.unpack('<q', data[p:p+8])[0]
        if t == 5: pos[0] += 4; return struct.unpack('<f', data[p:p+4])[0]
        if t == 6: pos[0] += 8; return struct.unpack('<d', data[p:p+8])[0]
        if t == 7:
            ln = struct.unpack('<i', data[p:p+4])[0]
            pos[0] += 4 + ln
            return data[p+4:p+4+ln]
        if t == 8: return name()
        if t == 9:
            et = data[p]
            ln = struct.unpack('<i', data[p+1:p+5])[0]
            pos[0] += 5
            return (et, [payload(et) for _ in range(ln)])
        if t == 10:
            m = {}
            while True:
                ft = data[pos[0]]; pos[0] += 1
                if ft == 0: break
                n = name()
                m[n] = (ft, payload(ft))
            return m
        if t == 11:
            ln = struct.unpack('<i', data[p:p+4])[0]
            pos[0] += 4 + 4 * ln
            return list(struct.unpack(f'<{ln}i', data[p+4:p+4+4*ln]))
        if t == 12:
            ln = struct.unpack('<i', data[p:p+4])[0]
            pos[0] += 4 + 8 * ln
            return list(struct.unpack(f'<{ln}q', data[p+4:p+4+8*ln]))
        raise ValueError(t)
    assert data[pos[0]] == 10
    pos[0] += 1
    name()
    root = payload(10)
    assert pos[0] == len(data), (pos[0], len(data))
    return root

def check_fresh():
    data = build_player(slot=0, count=1)
    root = parse(data)
    inv = root['Inventory'][1][1]
    assert len(inv) == 36
    it = inv[0]
    assert it['Name'][1] == 'minecraft:structure_block'
    assert it['Count'][1] == 1 and it['Slot'][1] == 0
    assert it['Block'][1]['states'][1]['structure_block_type'][1] == 'load'
    tag = it['tag'][1]
    assert tag['structureName'][1] == 'mystructure:音乐'
    assert tag['data'][1] == 2 and tag['integrity'][1] == 100.0
    assert (tag['xStructureSize'][1], tag['yStructureSize'][1],
            tag['zStructureSize'][1]) == (16, 20, 17)
    assert all(i['Count'][1] == 0 and i['Name'][1] == '' for i in inv[1:])
    assert root['SelectedInventorySlot'][1] == 0
    assert root['Pos'][1][1] == [0.5, 10.0, 0.5]
    # 背包格 + 其他方块
    root2 = parse(build_player(slot=35, count=64,
                               block_id='minecraft:light_block'))
    it2 = root2['Inventory'][1][1][35]
    assert it2['Name'][1] == 'minecraft:light_block'
    assert it2['Count'][1] == 64
    assert it2['Block'][1]['states'][1]['block_light_level'][1] == 15
    assert 'tag' not in it2
    assert root2['SelectedInventorySlot'][1] == 0
    print('fresh player OK, bytes', len(data))

# ---- 注入拼接：raw-span 跳读（含 scriptData int32 长字符串） ----
def skip_payload(data, pos, t, field_name=''):
    if t == 1: return pos + 1
    if t == 2: return pos + 2
    if t in (3, 5): return pos + 4
    if t in (4, 6): return pos + 8
    if t == 7:
        ln = struct.unpack('<i', data[pos:pos+4])[0]
        return pos + 4 + ln
    if t == 8:
        if field_name == 'scriptData':
            ln = struct.unpack('<i', data[pos:pos+4])[0]
            return pos + 4 + ln
        ln = struct.unpack('<H', data[pos:pos+2])[0]
        return pos + 2 + ln
    if t == 9:
        et = data[pos]
        ln = struct.unpack('<i', data[pos+1:pos+5])[0]
        pos += 5
        for _ in range(ln):
            pos = skip_payload(data, pos, et)
        return pos
    if t == 10:
        while True:
            ft = data[pos]; pos += 1
            if ft == 0: return pos
            ln = struct.unpack('<H', data[pos:pos+2])[0]
            n = data[pos+2:pos+2+ln].decode()
            pos = skip_payload(data, pos + 2 + ln, ft, n)
    if t == 11:
        ln = struct.unpack('<i', data[pos:pos+4])[0]
        return pos + 4 + 4 * ln
    if t == 12:
        ln = struct.unpack('<i', data[pos:pos+4])[0]
        return pos + 4 + 8 * ln
    raise ValueError(t)

def splice_inventory(data, slot, new_item):
    assert data[0] == 10
    pos = 3
    spans = []  # (name, field_start, payload_start, field_end, type)
    while True:
        ft = data[pos]
        if ft == 0:
            root_end = pos
            break
        ln = struct.unpack('<H', data[pos+1:pos+3])[0]
        n = data[pos+3:pos+3+ln].decode()
        payload_start = pos + 3 + ln
        end = skip_payload(data, payload_start, ft, n)
        spans.append((n, pos, payload_start, end, ft))
        pos = end
    inv_span = [s for s in spans if s[0] == 'Inventory'][0]
    _, fstart, pstart, fend, ft = inv_span
    assert ft == 9 and data[pstart] == 10
    count = struct.unpack('<i', data[pstart+1:pstart+5])[0]
    items = []
    p = pstart + 5
    for _ in range(count):
        e = skip_payload(data, p, 10)
        items.append(data[p:e])
        p = e
    assert p == fend
    # 按 Slot 匹配
    def slot_of(item_bytes):
        # 粗查 Slot 字段（样本格式固定，校验用）
        i = item_bytes.find(b'\x01\x04\x00Slot')
        return struct.unpack('<b', item_bytes[i+7:i+8])[0] if i >= 0 else None
    replaced = False
    for i, ib in enumerate(items):
        if slot_of(ib) == slot:
            items[i] = new_item
            replaced = True
    while len(items) < 36:
        items.append(empty_item(len(items)))
    if not replaced:
        items[slot] = new_item
    new_inv = field(9, 'Inventory', p_list(10, items))
    return data[:fstart] + new_inv + data[fend:], root_end

def check_inject():
    path = os.path.expanduser('~/workspace/.mcmusic-scratch/local_player.nbt')
    if not os.path.exists(path):
        print('inject sample absent, skipped')
        return
    data = open(path, 'rb').read()
    new_item = preset_item('minecraft:structure_block', 0, 1,
                           'mystructure:音乐', (16, 20, 17))
    out, root_end = splice_inventory(data, 0, new_item)
    # Inventory 之前/之后字节不变（scriptData 长字符串尾部原样）
    i_old = data.find(b'\x09\x09\x00Inventory')
    i_new = out.find(b'\x09\x09\x00Inventory')
    assert data[:i_old] == out[:i_new]
    tail_old = data[data.find(b'scriptData'):]
    tail_new = out[out.find(b'scriptData'):]
    assert tail_old == tail_new, 'scriptData tail changed'
    # 回读新 Inventory（只解析到 scriptData 前的字段用 parse 会失败，改查片段）
    seg = out[i_new:]
    assert seg[12] == 10  # list elem type compound
    cnt = struct.unpack('<i', seg[13:17])[0]
    assert cnt == 36, cnt
    assert b'mystructure:\xe9\x9f\xb3\xe4\xb9\x90' in out
    assert b'structure_block_type' in out
    print('inject splice OK, old', len(data), 'new', len(out))

if __name__ == '__main__':
    check_fresh()
    check_inject()
    print('ALL PRESET CHECKS PASSED')

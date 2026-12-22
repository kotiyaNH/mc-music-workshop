#!/usr/bin/env python3
"""Kotlin ParsedMidi 的 Python 等价镜像验证（本机无安卓工具链时用）。

用法: python3 verify_midi.py <file.mid>
校验: 解析统计、播放事件排序、按静音通道重建后重解析音符数变化。
"""
import struct
import sys
from collections import Counter, defaultdict, deque


def vlq(value):
    out = [value & 0x7F]
    value >>= 7
    while value:
        out.insert(0, (value & 0x7F) | 0x80)
        value >>= 7
    return bytes(out)


def parse(data):
    assert data[:4] == b"MThd", "not midi"
    hlen = struct.unpack(">I", data[4:8])[0]
    fmt, ntrk, division = struct.unpack(">HHH", data[8:14])
    pos = 8 + hlen
    tracks, tempos = [], []
    programs, note_counts = {}, Counter()
    active = defaultdict(deque)
    raw_notes, raw_events = [], []
    max_tick = 0
    for _ in range(ntrk):
        chunk_id = data[pos:pos + 4]
        chunk_len = struct.unpack(">I", data[pos + 4:pos + 8])[0]
        pos += 8
        end = pos + chunk_len
        if chunk_id != b"MTrk":
            pos = end
            continue
        events, tick, running, p = [], 0, 0, pos

        def read_vlq(p):
            value = 0
            for _ in range(4):
                byte = data[p]
                p += 1
                value = (value << 7) | (byte & 0x7F)
                if not byte & 0x80:
                    return value, p
            return value, p

        while p < end:
            delta, p = read_vlq(p)
            tick += delta
            if p >= end:
                break
            status = data[p]
            if status & 0x80 == 0:
                status = running
            else:
                p += 1
                if status < 0xF0:
                    running = status
            if status == 0xFF:
                typ = data[p]
                p += 1
                length, p = read_vlq(p)
                payload = data[p:p + length]
                events.append((tick, bytes([0xFF, typ]) + vlq(length) + payload, None))
                if typ == 0x51 and length == 3:
                    tempos.append((tick, int.from_bytes(payload, "big")))
                p += length
            elif status in (0xF0, 0xF7):
                length, p = read_vlq(p)
                payload = data[p:p + length]
                events.append((tick, bytes([status]) + vlq(length) + payload, None))
                p += length
            elif 0x80 <= status <= 0xEF:
                kind, channel = status & 0xF0, status & 0x0F
                data_len = 1 if kind in (0xC0, 0xD0) else 2
                d1 = data[p]
                d2 = data[p + 1] if data_len == 2 else 0
                events.append((tick, bytes([status, d1, d2][:1 + data_len]), channel))
                p += data_len
                raw_events.append((tick, kind, channel, d1, d2))
                if kind == 0x90 and d2 > 0:
                    active[(channel << 8) | d1].append((tick, d2))
                    note_counts[channel] += 1
                elif kind in (0x80, 0x90):
                    stack = active[(channel << 8) | d1]
                    if stack:
                        start_tick, velocity = stack.popleft()
                        raw_notes.append((start_tick, max(tick, start_tick + 1),
                                          d1, channel, velocity))
                elif kind == 0xC0 and channel not in programs:
                    programs[channel] = d1
            else:
                break
            max_tick = max(max_tick, tick)
        tracks.append(events)
        pos = end
    for key, stack in active.items():
        for start_tick, velocity in stack:
            raw_notes.append((start_tick, max(max_tick, start_tick + 1),
                              key & 0xFF, key >> 8, velocity))

    def tick_to_seconds_factory():
        if division & 0x8000:
            fps = -(division >> 8) if (division >> 8) < 128 else 256 - (division >> 8)
            rate = max(1.0, fps * (division & 0xFF))
            return lambda t: t / rate
        ppq = max(1, division)
        sorted_tempos = sorted(tempos)
        if not sorted_tempos or sorted_tempos[0][0] != 0:
            sorted_tempos.insert(0, (0, 500_000))
        segments, acc = [], 0.0
        for i, (tick, mpq) in enumerate(sorted_tempos):
            if i > 0:
                prev_tick, prev_mpq = sorted_tempos[i - 1]
                acc += (tick - prev_tick) * (prev_mpq / 1_000_000 / ppq)
            segments.append((tick, acc, mpq / 1_000_000 / ppq))

        def convert(tick):
            seg = segments[0]
            for cand in segments:
                if cand[0] <= tick:
                    seg = cand
            return seg[1] + (tick - seg[0]) * seg[2]
        return convert

    convert = tick_to_seconds_factory()
    notes = sorted(raw_notes)
    play_events = [(convert(t), kind, ch, d1, d2)
                   for t, kind, ch, d1, d2 in sorted(raw_events, key=lambda e: e[0])]
    return {
        "format": fmt, "division": division, "tracks": tracks,
        "duration": convert(max_tick), "notes": notes,
        "note_counts": dict(sorted(note_counts.items())),
        "programs": dict(sorted(programs.items())),
        "events": play_events,
    }


def filtered_data(parsed, muted):
    out = bytearray(b"MThd")
    out += struct.pack(">IHHH", 6,
                       1 if len(parsed["tracks"]) > 1 else parsed["format"],
                       len(parsed["tracks"]), parsed["division"])
    for events in parsed["tracks"]:
        body, last_tick, has_end = bytearray(), 0, False
        for tick, raw, channel in events:
            if channel is not None and channel in muted:
                continue
            body += vlq(max(0, tick - last_tick)) + raw
            last_tick = tick
            if len(raw) >= 2 and raw[0] == 0xFF and raw[1] == 0x2F:
                has_end = True
        if not has_end:
            body += vlq(0) + bytes([0xFF, 0x2F, 0x00])
        out += b"MTrk" + struct.pack(">I", len(body)) + body
    return bytes(out)


def main():
    path = sys.argv[1]
    data = open(path, "rb").read()
    parsed = parse(data)
    print(f"format={parsed['format']} division={parsed['division']} "
          f"duration={parsed['duration']:.2f}s notes={len(parsed['notes'])}")
    print(f"channels={parsed['note_counts']}")
    print(f"programs={parsed['programs']}")
    times = [e[0] for e in parsed["events"]]
    assert times == sorted(times), "events not sorted"
    assert all(n[1] > n[0] for n in parsed["notes"]), "note end <= start"
    # 静音鼓组通道 9 后重建再解析
    reparsed = parse(filtered_data(parsed, {9}))
    expected = len(parsed["notes"]) - parsed["note_counts"].get(9, 0)
    print(f"muted-drums notes={len(reparsed['notes'])} expected={expected}")
    assert len(reparsed["notes"]) == expected
    assert 9 not in reparsed["note_counts"]
    print("OK")


if __name__ == "__main__":
    main()

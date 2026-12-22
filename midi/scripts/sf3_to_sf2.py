#!/usr/bin/env python3
"""把 SF3（Ogg 压缩采样）音色库解码成未压缩 SF2。

用途：FluidR3Mono_GM 官方只发 SF3 版，双端引擎（TinySoundFont /
AVAudioUnitSampler）只吃 SF2。构建时下载官方 SF3（MIT 许可证），
逐采样用 ffmpeg 解码 Ogg -> PCM16，采样率封顶 22050Hz 控制包体，
重建 smpl/shdr（start/end 改帧偏移，loop 点按采样率比例缩放）。
输出确定性：同一输入 + 同一 ffmpeg 大版本结果一致，CI 校验字节数。
"""
import struct
import subprocess
import sys

MAX_RATE = 22050


def main() -> int:
    src, dst = sys.argv[1], sys.argv[2]
    data = open(src, "rb").read()
    if data[:4] != b"RIFF" or data[8:12] != b"sfbk":
        print("not a SoundFont file", file=sys.stderr)
        return 1
    pos = 12
    info = None
    smpl = None
    pdta_chunks = []
    while pos + 8 <= len(data):
        cid = data[pos:pos + 4]
        size = struct.unpack("<I", data[pos + 4:pos + 8])[0]
        body = data[pos + 8:pos + 8 + size]
        if cid == b"LIST":
            typ = body[:4]
            if typ == b"INFO":
                info = bytearray(body)
            elif typ in (b"sdta", b"pdta"):
                p = 4
                while p + 8 <= len(body):
                    sc = body[p:p + 4]
                    ss = struct.unpack("<I", body[p + 4:p + 8])[0]
                    if typ == b"sdta" and sc == b"smpl":
                        smpl = body[p + 8:p + 8 + ss]
                    if typ == b"pdta":
                        pdta_chunks.append((sc, bytearray(body[p + 8:p + 8 + ss])))
                    p += 8 + ss + (ss & 1)
        pos += 8 + size + (size & 1)
    if info is None or smpl is None or not pdta_chunks:
        print("missing INFO/sdta/pdta", file=sys.stderr)
        return 1
    shdr = dict(pdta_chunks)[b"shdr"]
    count = len(shdr) // 46
    out = bytearray()
    frame = 0
    for i in range(count - 1):  # 末条是 EOS 终端记录
        rec = shdr[i * 46:(i + 1) * 46]
        start, end, loop_start, loop_end, rate = struct.unpack(
            "<IIIII", rec[20:40])
        new_rate = min(rate, MAX_RATE)
        proc = subprocess.run(
            ["ffmpeg", "-v", "error", "-i", "pipe:0", "-f", "s16le",
             "-ac", "1", "-ar", str(new_rate), "pipe:1"],
            input=smpl[start:end], capture_output=True)
        if proc.returncode != 0:
            print(f"decode failed sample {i}: {proc.stderr[:200]!r}",
                  file=sys.stderr)
            return 1
        pcm = proc.stdout
        frames = len(pcm) // 2
        scale = new_rate / rate
        new_ls = min(int(round(loop_start * scale)), frames)
        new_le = min(int(round(loop_end * scale)), frames)
        struct.pack_into("<IIIII", shdr, i * 46 + 20,
                         frame, frame + frames,
                         frame + new_ls, frame + new_le, new_rate)
        out += pcm
        frame += frames + 46  # SF2 规范：每采样后 46 帧零填充
        out += b"\0" * 92

    def chunk(cid: bytes, body: bytes) -> bytes:
        raw = cid + struct.pack("<I", len(body)) + body
        return raw + (b"\0" if len(body) & 1 else b"")

    sdta = b"sdta" + chunk(b"smpl", bytes(out))
    pdta = b"pdta" + b"".join(chunk(cid, bytes(body))
                               for cid, body in pdta_chunks)
    riff_body = (b"sfbk" + chunk(b"LIST", bytes(info))
                 + chunk(b"LIST", sdta) + chunk(b"LIST", pdta))
    with open(dst, "wb") as fh:
        fh.write(b"RIFF" + struct.pack("<I", len(riff_body)) + riff_body)
    print(f"wrote {dst}: {len(riff_body) + 8} bytes")
    return 0


if __name__ == "__main__":
    sys.exit(main())

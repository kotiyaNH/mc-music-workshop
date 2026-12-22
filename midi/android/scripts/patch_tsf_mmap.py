#!/usr/bin/env python3
"""把 TinySoundFont 改成 mmap 零拷贝采样读取（构建时对下载的 tsf.h 打补丁）。

为什么需要：原版 tsf_load 会把 sf2 的 smpl 采样整份读入内存并转成 float
（tsf_load_samples 里 TSF_MALLOC(smplCount * sizeof(float)) 再逐个转换），
1GB 音色库 ≈ 2GB 常驻内存 + 整份读取转换，必卡甚至被系统杀掉。
打补丁后 fontSamples 直接指向 mmap 映射的原始 int16 采样，渲染时
按需分页调入，常驻内存只跟正在响的乐器采样工作集有关，与库大小无关。

补丁内容（全部断言替换次数，上游变更时构建直接失败而不是悄悄坏掉）：
1. struct tsf.fontSamples: float* -> const short*，加 fontSamplesMapped 标记
2. tsf_load_samples: 不再 malloc+拷贝+转换，改为向宿主钩子
   tsf_mmap_samples_hook 索要指向映射内存的指针（钩子在 native_synth.cpp
   实现，负责边界/对齐校验并推进流位置）
3. tsf_voice_render: input 改 const short*，插值时乘 1/32767
   （与原版预转换数值等价）
4. tsf_load / tsf_close: 映射采样不 TSF_FREE（由宿主 munmap）

注意：SF3（Ogg Vorbis 压缩采样）本就不支持——我们没编 stb_vorbis，
导入侧会明确报错；DLS 同样不支持。补丁不改变这一点。
"""
import sys

MARKER = "TSF_MMAP_PATCHED"


def replace(src, old, new, count, what):
    found = src.count(old)
    if found != count:
        raise SystemExit(
            f"patch failed: {what}: expected {count} occurrence(s), found {found}"
        )
    return src.replace(old, new)


def main():
    path = sys.argv[1] if len(sys.argv) > 1 else "app/src/main/cpp/tsf.h"
    with open(path, "rb") as f:
        # 上游文件混排 CRLF/LF，统一成 LF 再做精确替换
        src = f.read().decode("utf-8").replace("\r\n", "\n")
    if MARKER in src:
        print("tsf.h already patched, skip")
        return

    # 1) fontSamples 类型 + 映射标记
    src = replace(
        src,
        "\tfloat* fontSamples;",
        "\tconst short* fontSamples; int fontSamplesMapped; /* " + MARKER + " */",
        1,
        "fontSamples field",
    )

    # 2) tsf_load_samples 签名与实现（非 vorbis 分支）
    src = replace(
        src,
        "static int tsf_load_samples(void** pRawBuffer, float** pFloatBuffer,",
        "extern const short* tsf_mmap_samples_hook(void* streamData, unsigned int chunkSize, unsigned int* outCount);\n"
        "static int tsf_load_samples(void** pRawBuffer, const short** pFloatBuffer,",
        1,
        "tsf_load_samples signature",
    )
    src = replace(
        src,
        "\t// Inline convert the samples from short to float\n"
        "\tfloat *res, *out; const short *in;\n"
        "\t(void)pRawBuffer;\n"
        "\t*pSmplCount = chunkSmpl->size / (unsigned int)sizeof(short);\n"
        "\t*pFloatBuffer = (float*)TSF_MALLOC(*pSmplCount * sizeof(float));\n"
        "\tif (!*pFloatBuffer || !stream->read(stream->data, *pFloatBuffer, chunkSmpl->size)) return 0;\n"
        "\tfor (res = *pFloatBuffer, out = res + *pSmplCount, in = (short*)res + *pSmplCount; out != res;)\n"
        "\t\t*(--out) = (float)(*(--in) / 32767.0);",
        "\t// mmap zero-copy: samples stay int16 in the file mapping,\n"
        "\t// converted on the fly in tsf_voice_render (patched).\n"
        "\t(void)pRawBuffer;\n"
        "\t*pFloatBuffer = tsf_mmap_samples_hook(stream->data, chunkSmpl->size, pSmplCount);\n"
        "\tif (!*pFloatBuffer) return 0;",
        1,
        "tsf_load_samples body",
    )

    # 3) voice render 读取 int16
    src = replace(
        src,
        "\tfloat* input = f->fontSamples;",
        "\tconst short* input = f->fontSamples;",
        1,
        "voice render input",
    )
    src = replace(
        src,
        "float alpha = (float)(tmpSourceSamplePosition - pos), val = (input[pos] * (1.0f - alpha) + input[nextPos] * alpha);",
        "float alpha = (float)(tmpSourceSamplePosition - pos), val = ((input[pos] * (1.0f - alpha) + input[nextPos] * alpha) * (1.0f / 32767.0f));",
        3,
        "voice render interpolation",
    )

    # 4) tsf_load 里 floatBuffer 类型、标记、释放
    src = replace(
        src,
        "\tfloat* floatBuffer = TSF_NULL;",
        "\tconst short* floatBuffer = TSF_NULL;",
        1,
        "floatBuffer decl",
    )
    src = replace(
        src,
        "\t\tres->fontSamples = floatBuffer;",
        "\t\tres->fontSamples = floatBuffer; res->fontSamplesMapped = 1;",
        1,
        "fontSamples assign",
    )
    src = replace(
        src,
        "\tTSF_FREE(rawBuffer);   TSF_FREE(floatBuffer);",
        "\tTSF_FREE(rawBuffer); /* floatBuffer points into host mmap, never freed here */",
        1,
        "floatBuffer free",
    )
    src = replace(
        src,
        "\t\tTSF_FREE(f->fontSamples);",
        "\t\tif (!f->fontSamplesMapped) TSF_FREE((void*)f->fontSamples);",
        1,
        "fontSamples free",
    )

    with open(path, "wb") as f:
        f.write(src.encode("utf-8"))
    print(f"patched {path} for mmap zero-copy samples")


if __name__ == "__main__":
    main()

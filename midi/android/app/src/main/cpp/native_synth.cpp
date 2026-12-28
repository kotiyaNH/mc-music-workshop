// TinySoundFont (MIT, Bernhard Schelling) 的 JNI 桥。
// tsf.h 由构建工作流按固定 commit 下载、校验 SHA-256、再用
// scripts/patch_tsf_mmap.py 打 mmap 零拷贝补丁后放进本目录，
// 不把第三方源码提交进仓库；许可证全文在仓库 THIRD_PARTY_NOTICES.md。
//
// 大音色库（1GB+）不卡的原理：原版 tsf 会把采样整份读入并转 float
// （1GB 库 ≈ 2GB 常驻）。补丁后 fontSamples 直接指向本文件 mmap 的
// 原始 int16 采样，渲染按需分页调入，常驻内存只与正在响的乐器采样
// 工作集有关；加载只解析 pdta 元数据，不读采样区。
#include <jni.h>
#include <fcntl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <memory>
#include <mutex>
#include <thread>
#include <unordered_map>
#include <unordered_set>

#define TSF_IMPLEMENTATION
#include "tsf.h"
#include "note_block_synth.h"

namespace {
// 渲染线程与控制调用（切歌/静音/暂停）可能并发，统一用一把锁串行化，
// 避免 TSF 文档里提到的 note_on 与 render 并发问题。
// 例外：create 的解析与 prewarm 的触页不持锁（见各自注释），否则
// 加载大库/预热期间渲染会被堵住造成卡顿。prewarm/destroy 竞态
// 靠句柄注册表 + alive 标记 + 预热引用计数兜底（见 SynthWrapper）。
std::mutex g_mutex;

// mmap 流：tsf_load 通过它读 pdta 元数据；smpl 采样区不读，
// 由 tsf_mmap_samples_hook 直接给出映射内指针。
struct MmapStream {
    const uint8_t* base;
    size_t total;
    size_t pos;
};

int mmapRead(void* data, void* ptr, unsigned int size) {
    auto* stream = static_cast<MmapStream*>(data);
    if (stream->pos > stream->total) return 0;
    size_t available = stream->total - stream->pos;
    size_t count = size < available ? size : available;
    std::memcpy(ptr, stream->base + stream->pos, count);
    stream->pos += count;
    return static_cast<int>(count);
}

int mmapSkip(void* data, unsigned int count) {
    auto* stream = static_cast<MmapStream*>(data);
    if (stream->pos > stream->total || count > stream->total - stream->pos) {
        return 0;
    }
    stream->pos += count;
    return 1;
}

struct SynthWrapper {
    tsf* synth;
    void* map;
    size_t mapSize;
    int fd;
    // destroy 先置 false 再等 prewarmUsers 归零才 close/munmap；
    // prewarm 每 preset/region 前及触页途中周期检查，见 prewarm。
    std::atomic<bool> alive{true};
    std::atomic<int> prewarmUsers{0};

    SynthWrapper(tsf* synthIn, void* mapIn, size_t mapSizeIn, int fdIn)
        : synth(synthIn), map(mapIn), mapSize(mapSizeIn), fd(fdIn) {}
};

// 句柄注册表（g_mutex 保护）：句柄是单调递增 id 而非裸指针，
// destroy 后旧句柄查不到即 no-op，不会解引用已释放内存，也没有
// 地址复用（ABA）误认新库的问题。shared_ptr 让 prewarm 持有期间
// wrapper 本体不被释放；synth/mmap 的释放由 alive+引用计数串行化。
std::unordered_map<jlong, std::shared_ptr<SynthWrapper>> g_wrappers;
jlong g_nextHandle = 1;

// 调用方必须持 g_mutex。
std::shared_ptr<SynthWrapper> lookupWrapperLocked(jlong handle) {
    auto it = g_wrappers.find(handle);
    return it != g_wrappers.end() ? it->second : nullptr;
}

// 调用方必须持 g_mutex（prewarm/presetCount 自行短暂持锁查找）。
tsf* fromHandle(jlong handle) {
    std::shared_ptr<SynthWrapper> wrapper = lookupWrapperLocked(handle);
    return wrapper != nullptr && wrapper->alive.load()
               ? wrapper->synth
               : nullptr;
}

// 采样区可用样本数：fontSamples 必须落在 mmap 内，region 的
// offset/end/loop 点都以此为界。畸形 sf2 的 region 可指向映射外，
// 预热触页/渲染读采样都会 SIGBUS，必须先钳制。
int64_t maxSampleCount(const SynthWrapper* wrapper) {
    if (wrapper == nullptr || wrapper->synth == nullptr ||
        wrapper->synth->fontSamples == nullptr) {
        return 0;
    }
    const auto* base = static_cast<const uint8_t*>(wrapper->map);
    const auto* samples = reinterpret_cast<const uint8_t*>(
        wrapper->synth->fontSamples);
    if (samples < base || samples > base + wrapper->mapSize) return 0;
    return static_cast<int64_t>(base + wrapper->mapSize - samples) /
           static_cast<int64_t>(sizeof(short));
}

// 加载后钳制全部 region 到采样区内：越界 end/loop 点截到边界，
// offset 已越界的 region 置空（end=offset），渲染/预热都不会
// 读映射外。只钳不拒绝：一套库里个别坏 preset 不拖垮整库。
void sanitizeRegions(SynthWrapper* wrapper) {
    const int64_t maxSamples = maxSampleCount(wrapper);
    tsf* synth = wrapper->synth;
    for (int p = 0; p < synth->presetNum; p++) {
        tsf_preset& preset = synth->presets[p];
        for (int r = 0; r < preset.regionNum; r++) {
            tsf_region& region = preset.regions[r];
            int64_t offset = static_cast<int64_t>(region.offset);
            int64_t end = static_cast<int64_t>(region.end);
            if (offset < 0 || offset > maxSamples) {
                region.offset = 0;
                region.end = 0;
                region.loop_start = 0;
                region.loop_end = 0;
                continue;
            }
            if (end < offset) end = offset;
            if (end > maxSamples) end = maxSamples;
            region.end = static_cast<decltype(region.end)>(end);
            int64_t loopStart = static_cast<int64_t>(region.loop_start);
            int64_t loopEnd = static_cast<int64_t>(region.loop_end);
            if (loopStart < offset || loopStart > end) {
                loopStart = offset;
            }
            if (loopEnd < loopStart || loopEnd > end) loopEnd = end;
            region.loop_start =
                static_cast<decltype(region.loop_start)>(loopStart);
            region.loop_end =
                static_cast<decltype(region.loop_end)>(loopEnd);
        }
    }
}

// 软削波（防爆音限幅）：小信号近线性，天花板 -1dB。
// SF2 render 与 renderMix（SF2+音符盒统一混音）共用本函数，
// 两条链路同一限幅口径。
float softClip(float x) {
    if (!std::isfinite(x)) return 0.0f;  // NaN/Inf 转 int16 是 UB
    // tanh 全程连续：旧分段公式在 |x|=1.5 处值≈0.929 却直接
    // 跳 1.0，密集段穿越阈值产生 0.07 阶跃咔哒/失真。
    // 天花板降到 -1dB（0.891）：y = 0.891*tanh(x/0.891)，
    // 膝点按原比例缩放（输入膝点同步 ×0.891），零点斜率
    // 仍为 1，小信号音量不变，峰值平滑渐近 ±0.891，
    // 给后级重采样/编码留 1dB 余量防真峰值过冲。
    constexpr float kCeiling = 0.794f;  // -2dB 限幅-1+SRC余量-1
    return kCeiling * std::tanh(x / kCeiling);
}

// TPDF 抖动转 PCM16：旧版 float 直接截断转 int16，低电平
// （混响尾巴/长衰减/小音量）产生量化失真与直流偏置；
// 三角分布抖动 ±1 LSB + 四舍五入把量化噪声白化，细节更干净。
// xorshift32 极便宜，渲染线程内状态不加锁。
inline int16_t toPcmDithered(float x) {
    if (!std::isfinite(x)) return 0;
    if (x == 0.0f) return 0;  // 真静音不加抖动噪声
    static thread_local uint32_t rng = 0x9E3779B9u;
    auto nextUniform = []() {
        rng ^= rng << 13;
        rng ^= rng >> 17;
        rng ^= rng << 5;
        return static_cast<float>(rng >> 8) * (1.0f / 16777216.0f);
    };
    float dither = (nextUniform() - nextUniform()) / 32767.0f;
    float v = (x + dither) * 32767.0f;
    v = v >= 0.0f ? v + 0.5f : v - 0.5f;
    if (v > 32767.0f) v = 32767.0f;
    if (v < -32768.0f) v = -32768.0f;
    return static_cast<int16_t>(v);
}

// 浮点混音 scratch（渲染线程内复用不分配）。
bool validChannel(jint channel) { return channel >= 0 && channel < 16; }
jint clampInt(jint value, jint lo, jint hi) {
    return value < lo ? lo : (value > hi ? hi : value);
}
float clampFinite(float value, float lo, float hi, float fallback) {
    if (!std::isfinite(value)) return fallback;
    return value < lo ? lo : (value > hi ? hi : value);
}

// direct buffer 写入边界：offset/frames 必须落在容量内，
// 否则写穿 buffer 堆损坏（调用方传错偏移时兜底）
int16_t* checkedBufferData(JNIEnv* env, jobject buffer,
                           jint offsetFrames, jint frames) {
    if (buffer == nullptr || offsetFrames < 0 || frames <= 0) {
        return nullptr;
    }
    auto* data = static_cast<int16_t*>(
        env->GetDirectBufferAddress(buffer));
    if (data == nullptr) return nullptr;
    jlong capacity = env->GetDirectBufferCapacity(buffer);
    int64_t needed = (static_cast<int64_t>(offsetFrames) + frames) * 2 *
                     static_cast<int64_t>(sizeof(int16_t));
    if (capacity < needed) return nullptr;
    return data;
}

// 音符盒句柄注册表（g_mutex 保护）：与 TSF 句柄同理，裸指针
// 句柄在 destroy 后被旧调用方误用会解引用已释放内存；注册表
// 查不到即 no-op，也没有地址复用（ABA）误认新合成器的问题。
std::unordered_set<jlong> g_noteBlocks;
noteblock::Synth* noteBlockFromHandle(jlong handle) {
    if (g_noteBlocks.find(handle) == g_noteBlocks.end()) return nullptr;
    return reinterpret_cast<noteblock::Synth*>(
        static_cast<intptr_t>(handle));
}

float* mixScratch(int frames) {
    static thread_local float* scratch = nullptr;
    static thread_local int scratchFrames = 0;
    if (frames > scratchFrames) {
        delete[] scratch;
        scratch = new float[static_cast<size_t>(frames) * 2];
        scratchFrames = frames;
    }
    return scratch;
}
}  // namespace

// 补丁后的 tsf_load_samples 调用此钩子索要采样指针。
// streamData 是上面的 MmapStream；校验边界与 2 字节对齐后推进流位置，
// 返回指向映射内存的 int16 采样（不拷贝、不转换）。
extern "C" const short* tsf_mmap_samples_hook(void* streamData,
                                              unsigned int chunkSize,
                                              unsigned int* outCount) {
    auto* stream = static_cast<MmapStream*>(streamData);
    if (stream == nullptr || stream->pos > stream->total ||
        chunkSize > stream->total - stream->pos) {
        return nullptr;
    }
    const uint8_t* ptr = stream->base + stream->pos;
    if ((reinterpret_cast<uintptr_t>(ptr) & 1u) != 0) {
        return nullptr;  // 采样未对齐的畸形文件，拒绝加载走回退
    }
    stream->pos += chunkSize;
    *outCount = chunkSize / static_cast<unsigned int>(sizeof(short));
    return reinterpret_cast<const short*>(ptr);
}

extern "C" {

// 加载 sf2：open + mmap 整文件（只建映射不读采样），tsf 只解析元数据。
// 不持 g_mutex：切换大库时旧库可继续播放，加载成功后再由上层切换。
JNIEXPORT jlong JNICALL
Java_ci_kz_kotiya_midiplayer_NativeSynth_create(JNIEnv* env, jobject /*thiz*/,
                                                jstring path, jint sampleRate) {
    if (path == nullptr || sampleRate < 8000 || sampleRate > 192000) {
        return 0;
    }
    const char* cpath = env->GetStringUTFChars(path, nullptr);
    if (cpath == nullptr) return 0;
    int fd = open(cpath, O_RDONLY | O_CLOEXEC);
    env->ReleaseStringUTFChars(path, cpath);
    if (fd < 0) return 0;
    struct stat st;
    if (fstat(fd, &st) != 0 || st.st_size < 44) {
        close(fd);
        return 0;
    }
    size_t mapSize = static_cast<size_t>(st.st_size);
    void* map = mmap(nullptr, mapSize, PROT_READ, MAP_PRIVATE, fd, 0);
    if (map == MAP_FAILED) {
        close(fd);
        return 0;
    }
    const auto* bytes = static_cast<const uint8_t*>(map);
    // RIFF/sfbk 魔数（SF3 也是 sfbk，导入侧已按 OggS 采样拦截）
    if (std::memcmp(bytes, "RIFF", 4) != 0 ||
        std::memcmp(bytes + 8, "sfbk", 4) != 0) {
        munmap(map, mapSize);
        close(fd);
        return 0;
    }
    MmapStream mmapStream{bytes, mapSize, 0};
    tsf_stream stream;
    stream.data = &mmapStream;
    stream.read = &mmapRead;
    stream.skip = &mmapSkip;
    tsf* synth = tsf_load(&stream);
    if (synth == nullptr || tsf_get_presetcount(synth) <= 0) {
        if (synth != nullptr) tsf_close(synth);
        munmap(map, mapSize);
        close(fd);
        return 0;
    }
    {
        SynthWrapper probe(synth, map, mapSize, fd);
        if (maxSampleCount(&probe) <= 0) {
            tsf_close(synth);
            munmap(map, mapSize);
            close(fd);
            return 0;
        }
        sanitizeRegions(&probe);
    }
    // -10dB 全局增益：本地实测 0dB 时几个音叠加就削波，密集多轨更严重
    tsf_set_output(synth, TSF_STEREO_INTERLEAVED, sampleRate, -10.0f);
    // 128 声部足够密集多轨；256 只会让极端段落 CPU 翻倍导致卡顿
    tsf_set_max_voices(synth, 128);
    // 预建 16 个通道，避免渲染中途分配通道
    for (int channel = 0; channel < 16; channel++) {
        tsf_channel_set_presetnumber(synth, channel, 0, channel == 9 ? 1 : 0);
    }
    auto wrapper = std::make_shared<SynthWrapper>(synth, map, mapSize, fd);
    std::lock_guard<std::mutex> lock(g_mutex);
    jlong handle = g_nextHandle++;
    g_wrappers.emplace(handle, wrapper);
    return handle;
}

JNIEXPORT void JNICALL
Java_ci_kz_kotiya_midiplayer_NativeSynth_destroy(JNIEnv* /*env*/, jobject /*thiz*/,
                                                 jlong handle) {
    std::shared_ptr<SynthWrapper> wrapper;
    {
        std::lock_guard<std::mutex> lock(g_mutex);
        wrapper = lookupWrapperLocked(handle);
        if (wrapper == nullptr) return;  // 已销毁/无效句柄：no-op
        // 先摘注册表并标记 dead：此后 render/noteOn/presetCount
        // 查不到句柄直接 no-op，prewarm 查到旧副本也会在触页前
        // 因 alive=false 退出，绝不摸即将解除的映射。
        g_wrappers.erase(handle);
        wrapper->alive.store(false);
    }
    // 等正在触页的 prewarm 退出再 close/munmap（use-after-free
    // 防线）。等待期间不持 g_mutex，其他库的渲染/控制不受堵；
    // prewarm 每 region 前及每 64 页检查 alive，等待有界。
    // seq_cst 原子保证：prewarm 若读到 alive=true，其引用计数
    // 自增必被这里看见（Dekker 式 store-load 顺序）。
    // 等待加超时（26.4.0）：旧版无界忙等，prewarm 若卡在
    // 缺页/慢存储上 destroy 线程永久挂死。5 秒未退则放弃
    // close/munmap、故意泄漏该映射（进程内至多一份），
    // 绝不在 prewarm 还摸页时解除映射（use-after-free）；
    // wrapper 由 shared_ptr 随 prewarm 退出自然释放本体，
    // synth/mmap/fd 不回收是超时路径的代价，换不挂死。
    const auto deadline = std::chrono::steady_clock::now() +
                          std::chrono::seconds(5);
    while (wrapper->prewarmUsers.load() > 0) {
        if (std::chrono::steady_clock::now() >= deadline) {
            return;
        }
        std::this_thread::sleep_for(std::chrono::milliseconds(1));
    }
    std::lock_guard<std::mutex> lock(g_mutex);
    tsf_close(wrapper->synth);
    munmap(wrapper->map, wrapper->mapSize);
    close(wrapper->fd);
    // wrapper 本体由 shared_ptr 在最后一个持有者（本函数或
    // 刚退出的 prewarm）释放时销毁。
}

JNIEXPORT jint JNICALL
Java_ci_kz_kotiya_midiplayer_NativeSynth_presetCount(JNIEnv* /*env*/,
                                                     jobject /*thiz*/,
                                                     jlong handle) {
    // 持 g_mutex 查注册表：与 destroy 串行，句柄已销毁返回 0，
    // 不解引用已释放的 wrapper/synth。
    std::lock_guard<std::mutex> lock(g_mutex);
    tsf* synth = fromHandle(handle);
    return synth != nullptr ? tsf_get_presetcount(synth) : 0;
}

// 预热：后台线程触碰当前曲用到的 preset 采样页，把缺页抖动从
// 渲染线程挪到加载阶段。encodedPresets 每项 = bank<<8 | program。
// 触页不持 g_mutex（可能读盘，持锁会堵渲染）；与 destroy 并发
// 安全：短暂持锁查注册表拿 shared_ptr 并登记引用计数，destroy
// 标记 dead 后等引用归零才 close/munmap，本函数每 preset/region
// 前及触页途中周期检查 alive，dead 立即退出。
// 触页总量封顶，避免把整个大库读进页缓存挤掉其他应用。
JNIEXPORT void JNICALL
Java_ci_kz_kotiya_midiplayer_NativeSynth_prewarm(JNIEnv* env, jobject /*thiz*/,
                                                 jlong handle,
                                                 jintArray encodedPresets) {
    if (encodedPresets == nullptr) return;
    std::shared_ptr<SynthWrapper> wrapper;
    {
        std::lock_guard<std::mutex> lock(g_mutex);
        wrapper = lookupWrapperLocked(handle);
    }
    if (wrapper == nullptr) return;  // 已销毁：不解引用旧句柄
    // 先登记引用再查 alive（顺序不可换，见 destroy 注释）；
    // RAII 保证任何退出路径都归还计数，destroy 的等待不会挂死。
    wrapper->prewarmUsers.fetch_add(1);
    struct PrewarmGuard {
        SynthWrapper* wrapper;
        ~PrewarmGuard() { wrapper->prewarmUsers.fetch_sub(1); }
    } guard{wrapper.get()};
    if (!wrapper->alive.load()) return;
    tsf* synth = wrapper->synth;
    // 触页前再验采样边界（加载时已钳制，这里防御性复核）：
    // region 越界直接跳过，绝不摸映射外内存
    const int64_t maxSamples = maxSampleCount(wrapper.get());
    if (maxSamples <= 0) return;
    jsize count = env->GetArrayLength(encodedPresets);
    if (count <= 0) return;
    jint* wanted = env->GetIntArrayElements(encodedPresets, nullptr);
    if (wanted == nullptr) return;
    const size_t kMaxTouchBytes = 192u * 1024u * 1024u;
    size_t touched = 0;
    volatile uint8_t sink = 0;
    for (int p = 0; p < synth->presetNum && touched < kMaxTouchBytes; p++) {
        if (!wrapper->alive.load()) break;  // destroy 中：立即停触页
        const tsf_preset& preset = synth->presets[p];
        bool match = false;
        for (jsize i = 0; i < count; i++) {
            int bank = wanted[i] >> 8;
            int program = wanted[i] & 0xFF;
            if (preset.bank == bank && preset.preset == program) {
                match = true;
                break;
            }
        }
        if (!match) continue;
        for (int r = 0; r < preset.regionNum && touched < kMaxTouchBytes; r++) {
            if (!wrapper->alive.load()) break;
            const tsf_region& region = preset.regions[r];
            if (region.end <= region.offset) continue;
            if (static_cast<int64_t>(region.offset) < 0 ||
                static_cast<int64_t>(region.end) > maxSamples) {
                continue;
            }
            const auto* begin = reinterpret_cast<const uint8_t*>(
                synth->fontSamples + region.offset);
            size_t bytes = static_cast<size_t>(region.end - region.offset) *
                           sizeof(short);
            if (bytes > kMaxTouchBytes - touched) {
                bytes = kMaxTouchBytes - touched;
            }
            for (size_t off = 0; off < bytes; off += 4096) {
                // 大 region 触页途中周期复查（每 64 页=256KB）：
                // destroy 等待的上限就是这一小段缺页时间
                if (off > 0 && (off % (4096u * 64u)) == 0 &&
                    !wrapper->alive.load()) {
                    break;
                }
                sink ^= begin[off];
            }
            if (!wrapper->alive.load()) break;
            touched += bytes;
        }
    }
    (void)sink;
    env->ReleaseIntArrayElements(encodedPresets, wanted, JNI_ABORT);
}

JNIEXPORT void JNICALL
Java_ci_kz_kotiya_midiplayer_NativeSynth_reset(JNIEnv* /*env*/, jobject /*thiz*/,
                                               jlong handle) {
    std::lock_guard<std::mutex> lock(g_mutex);
    tsf* synth = fromHandle(handle);
    if (synth != nullptr) tsf_reset(synth);
}

JNIEXPORT void JNICALL
Java_ci_kz_kotiya_midiplayer_NativeSynth_setPreset(JNIEnv* /*env*/, jobject /*thiz*/,
                                                   jlong handle, jint channel,
                                                   jint program, jboolean drums) {
    std::lock_guard<std::mutex> lock(g_mutex);
    tsf* synth = fromHandle(handle);
    if (synth != nullptr && validChannel(channel)) {
        tsf_channel_set_presetnumber(
            synth, channel, clampInt(program, 0, 127), drums ? 1 : 0);
    }
}

JNIEXPORT void JNICALL
Java_ci_kz_kotiya_midiplayer_NativeSynth_noteOn(JNIEnv* /*env*/, jobject /*thiz*/,
                                                jlong handle, jint channel,
                                                jint pitch, jint velocity) {
    std::lock_guard<std::mutex> lock(g_mutex);
    tsf* synth = fromHandle(handle);
    if (synth != nullptr && validChannel(channel)) {
        tsf_channel_note_on(
            synth, channel, clampInt(pitch, 0, 127),
            static_cast<float>(clampInt(velocity, 0, 127)) / 127.0f);
    }
}

JNIEXPORT void JNICALL
Java_ci_kz_kotiya_midiplayer_NativeSynth_noteOff(JNIEnv* /*env*/, jobject /*thiz*/,
                                                 jlong handle, jint channel, jint pitch) {
    std::lock_guard<std::mutex> lock(g_mutex);
    tsf* synth = fromHandle(handle);
    if (synth != nullptr && validChannel(channel)) {
        tsf_channel_note_off(synth, channel, clampInt(pitch, 0, 127));
    }
}

JNIEXPORT void JNICALL
Java_ci_kz_kotiya_midiplayer_NativeSynth_control(JNIEnv* /*env*/, jobject /*thiz*/,
                                                 jlong handle, jint channel,
                                                 jint controller, jint value) {
    std::lock_guard<std::mutex> lock(g_mutex);
    tsf* synth = fromHandle(handle);
    if (synth != nullptr && validChannel(channel)) {
        tsf_channel_midi_control(synth, channel,
                                 clampInt(controller, 0, 127),
                                 clampInt(value, 0, 127));
    }
}

JNIEXPORT void JNICALL
Java_ci_kz_kotiya_midiplayer_NativeSynth_pitchWheel(JNIEnv* /*env*/, jobject /*thiz*/,
                                                    jlong handle, jint channel, jint value) {
    std::lock_guard<std::mutex> lock(g_mutex);
    tsf* synth = fromHandle(handle);
    if (synth != nullptr && validChannel(channel)) {
        tsf_channel_set_pitchwheel(synth, channel,
                                   clampInt(value, 0, 16383));
    }
}

JNIEXPORT void JNICALL
Java_ci_kz_kotiya_midiplayer_NativeSynth_soundsOff(JNIEnv* /*env*/, jobject /*thiz*/,
                                                   jlong handle, jint channel) {
    std::lock_guard<std::mutex> lock(g_mutex);
    tsf* synth = fromHandle(handle);
    if (synth != nullptr && validChannel(channel)) {
        tsf_channel_sounds_off_all(synth, channel);
    }
}

// 渲染 frames 帧立体声 PCM16 到 direct ByteBuffer 的 offsetFrames 处。
// 用 direct buffer 零拷贝：旧版 GetShortArrayElements 每小段渲染都可能
// 整数组拷贝，密集事件时一帧几十次拷贝，是卡顿来源之一。
JNIEXPORT void JNICALL
Java_ci_kz_kotiya_midiplayer_NativeSynth_render(JNIEnv* env, jobject /*thiz*/,
                                                jlong handle, jobject buffer,
                                                jint offsetFrames, jint frames) {
    std::lock_guard<std::mutex> lock(g_mutex);
    tsf* synth = fromHandle(handle);
    auto* data = checkedBufferData(env, buffer, offsetFrames, frames);
    if (data == nullptr) return;
    // 先清零：句柄无效时旧版直接返回，buffer 里残留上一块音频
    // 被 AudioTrack 反复播放 = 听到的「音频重复」
    std::memset(data + offsetFrames * 2, 0,
                static_cast<size_t>(frames) * 2 * sizeof(int16_t));
    if (synth != nullptr) {
        // 防爆音限幅兜底：浮点渲染 + 软削波再转 PCM16。
        // 旧版 tsf_render_short 硬削波，曲目后段声部堆积（踏板长音+
        // 密集多轨）叠加超限就破音崩坏；软限幅把峰值压回 [-1,1]，
        // 小信号近线性不改变正常音量。
        float* scratch = mixScratch(frames);
        tsf_render_float(synth, scratch, frames, 0);
        int16_t* out = data + offsetFrames * 2;
        for (int i = 0; i < frames * 2; i++) {
            out[i] = toPcmDithered(softClip(scratch[i]));
        }
    }
}

// 多音色混音渲染：多个 TSF 句柄（每套 SF2 库一个）+ 音符盒句柄
// 浮点求和后统一软削波转 PCM16。handles 可为空数组，
// noteBlockHandle 可为 0；全部无效时清零该段（防旧音频重复）。
// 全程持 g_mutex，与各句柄的 noteOn/control/destroy 串行化。
JNIEXPORT void JNICALL
Java_ci_kz_kotiya_midiplayer_NativeSynth_renderMix(
    JNIEnv* env, jobject /*thiz*/, jlongArray handles,
    jlong noteBlockHandle, jobject buffer, jint offsetFrames, jint frames) {
    std::lock_guard<std::mutex> lock(g_mutex);
    auto* data = checkedBufferData(env, buffer, offsetFrames, frames);
    if (data == nullptr) return;
    float* scratch = mixScratch(frames);
    std::memset(scratch, 0, static_cast<size_t>(frames) * 2 * sizeof(float));
    if (handles != nullptr) {
        jsize count = env->GetArrayLength(handles);
        if (count > 0) {
            jlong* values = env->GetLongArrayElements(handles, nullptr);
            if (values != nullptr) {
                for (jsize i = 0; i < count; i++) {
                    // 同一库句柄重复出现只渲染一次，防双倍音量
                    bool duplicate = false;
                    for (jsize j = 0; j < i; j++) {
                        if (values[j] == values[i]) duplicate = true;
                    }
                    if (duplicate) continue;
                    tsf* synth = fromHandle(values[i]);
                    if (synth != nullptr) {
                        // mixing=1：在已有浮点上累加
                        tsf_render_float(synth, scratch, frames, 1);
                    }
                }
                env->ReleaseLongArrayElements(handles, values, JNI_ABORT);
            }
        }
    }
    auto* noteBlock = noteBlockFromHandle(noteBlockHandle);
    // 无活跃声部/淡出尾时跳过音符盒整段渲染（旧版恒双
    // 渲染：SF2 模式下音符盒每块空转清零+扫描 64 声部）。
    // Kotlin 侧快照已按模式只传一路句柄，这里再兜一层。
    if (noteBlock != nullptr && noteBlock->hasActiveVoices()) {
        noteBlock->renderFloat(scratch, frames, true);
    }
    int16_t* out = data + offsetFrames * 2;
    for (int i = 0; i < frames * 2; i++) {
        out[i] = toPcmDithered(softClip(scratch[i]));
    }
}


JNIEXPORT jlong JNICALL
Java_ci_kz_kotiya_midiplayer_NoteBlockSynth_create(JNIEnv* /*env*/,
                                                   jobject /*thiz*/,
                                                   jint sampleRate) {
    if (sampleRate < 8000 || sampleRate > 192000) return 0;
    auto* synth = new noteblock::Synth(sampleRate);
    jlong handle =
        static_cast<jlong>(reinterpret_cast<intptr_t>(synth));
    std::lock_guard<std::mutex> lock(g_mutex);
    g_noteBlocks.insert(handle);
    return handle;
}

JNIEXPORT void JNICALL
Java_ci_kz_kotiya_midiplayer_NoteBlockSynth_destroy(JNIEnv* /*env*/,
                                                    jobject /*thiz*/,
                                                    jlong handle) {
    std::lock_guard<std::mutex> lock(g_mutex);
    // 查注册表：重复 destroy/旧句柄直接 no-op，防 double-free
    auto* synth = noteBlockFromHandle(handle);
    if (synth == nullptr) return;
    g_noteBlocks.erase(handle);
    delete synth;
}

JNIEXPORT void JNICALL
Java_ci_kz_kotiya_midiplayer_NoteBlockSynth_reset(JNIEnv* /*env*/,
                                                  jobject /*thiz*/,
                                                  jlong handle) {
    std::lock_guard<std::mutex> lock(g_mutex);
    auto* synth = noteBlockFromHandle(handle);
    if (synth != nullptr) synth->reset();
}

JNIEXPORT void JNICALL
Java_ci_kz_kotiya_midiplayer_NoteBlockSynth_soundsOff(JNIEnv* /*env*/,
                                                      jobject /*thiz*/,
                                                      jlong handle,
                                                      jint channel) {
    std::lock_guard<std::mutex> lock(g_mutex);
    auto* synth = noteBlockFromHandle(handle);
    if (synth != nullptr && validChannel(channel)) {
        synth->soundsOffChannel(channel);
    }
}

JNIEXPORT void JNICALL
Java_ci_kz_kotiya_midiplayer_NoteBlockSynth_noteOn(
    JNIEnv* /*env*/, jobject /*thiz*/, jlong handle, jint channel,
    jint instrument, jint pitch, jint velocity, jfloat channelGain,
    jfloat pan, jfloat bendSemitones) {
    std::lock_guard<std::mutex> lock(g_mutex);
    auto* synth = noteBlockFromHandle(handle);
    if (synth != nullptr && validChannel(channel)) {
        synth->noteOn(channel, clampInt(instrument, 0, 127),
                      clampInt(pitch, 0, 127),
                      clampInt(velocity, 0, 127),
                      clampFinite(channelGain, 0.0f, 1.0f, 0.0f),
                      clampFinite(pan, -1.0f, 1.0f, 0.0f),
                      clampFinite(bendSemitones, -24.0f, 24.0f, 0.0f));
    }
}

JNIEXPORT void JNICALL
Java_ci_kz_kotiya_midiplayer_NoteBlockSynth_noteOnMerged(
    JNIEnv* /*env*/, jobject /*thiz*/, jlong handle, jint channel,
    jint instrument, jint pitch, jint velocity, jfloat channelGain,
    jfloat pan, jfloat bendSemitones, jfloat gainMultiplier) {
    std::lock_guard<std::mutex> lock(g_mutex);
    auto* synth = noteBlockFromHandle(handle);
    if (synth != nullptr && validChannel(channel)) {
        synth->noteOn(channel, clampInt(instrument, 0, 127),
                      clampInt(pitch, 0, 127),
                      clampInt(velocity, 0, 127),
                      clampFinite(channelGain, 0.0f, 1.0f, 0.0f),
                      clampFinite(pan, -1.0f, 1.0f, 0.0f),
                      clampFinite(bendSemitones, -24.0f, 24.0f, 0.0f),
                      clampFinite(gainMultiplier, 1.0f, 8.0f, 1.0f));
    }
}

JNIEXPORT void JNICALL
Java_ci_kz_kotiya_midiplayer_NoteBlockSynth_noteOff(
    JNIEnv* /*env*/, jobject /*thiz*/, jlong handle, jint channel,
    jint pitch) {
    std::lock_guard<std::mutex> lock(g_mutex);
    auto* synth = noteBlockFromHandle(handle);
    if (synth != nullptr && validChannel(channel)) {
        synth->noteOff(channel, clampInt(pitch, 0, 127));
    }
}

JNIEXPORT void JNICALL
Java_ci_kz_kotiya_midiplayer_NoteBlockSynth_setPedal(
    JNIEnv* /*env*/, jobject /*thiz*/, jlong handle, jint channel,
    jboolean down) {
    std::lock_guard<std::mutex> lock(g_mutex);
    auto* synth = noteBlockFromHandle(handle);
    if (synth != nullptr && validChannel(channel)) {
        synth->setPedal(channel, down);
    }
}

JNIEXPORT void JNICALL
Java_ci_kz_kotiya_midiplayer_NoteBlockSynth_setModulation(
    JNIEnv* /*env*/, jobject /*thiz*/, jlong handle, jint channel,
    jfloat depth) {
    std::lock_guard<std::mutex> lock(g_mutex);
    auto* synth = noteBlockFromHandle(handle);
    if (synth != nullptr && validChannel(channel)) {
        synth->setModulation(channel,
                             clampFinite(depth, 0.0f, 1.0f, 0.0f));
    }
}

JNIEXPORT void JNICALL
Java_ci_kz_kotiya_midiplayer_NoteBlockSynth_setChannelGain(
    JNIEnv* /*env*/, jobject /*thiz*/, jlong handle, jint channel,
    jfloat gain) {
    std::lock_guard<std::mutex> lock(g_mutex);
    auto* synth = noteBlockFromHandle(handle);
    if (synth != nullptr && validChannel(channel)) {
        synth->setChannelGain(channel,
                              clampFinite(gain, 0.0f, 1.0f, 0.0f));
    }
}

JNIEXPORT void JNICALL
Java_ci_kz_kotiya_midiplayer_NoteBlockSynth_setChannelPan(
    JNIEnv* /*env*/, jobject /*thiz*/, jlong handle, jint channel,
    jfloat pan) {
    std::lock_guard<std::mutex> lock(g_mutex);
    auto* synth = noteBlockFromHandle(handle);
    if (synth != nullptr && validChannel(channel)) {
        synth->setChannelPan(channel,
                             clampFinite(pan, -1.0f, 1.0f, 0.0f));
    }
}

JNIEXPORT void JNICALL
Java_ci_kz_kotiya_midiplayer_NoteBlockSynth_setChannelBend(
    JNIEnv* /*env*/, jobject /*thiz*/, jlong handle, jint channel,
    jfloat bendSemitones) {
    std::lock_guard<std::mutex> lock(g_mutex);
    auto* synth = noteBlockFromHandle(handle);
    if (synth != nullptr && validChannel(channel)) {
        synth->setChannelBend(
            channel, clampFinite(bendSemitones, -24.0f, 24.0f, 0.0f));
    }
}

JNIEXPORT void JNICALL
Java_ci_kz_kotiya_midiplayer_NoteBlockSynth_render(JNIEnv* env,
                                                   jobject /*thiz*/,
                                                   jlong handle,
                                                   jobject buffer,
                                                   jint offsetFrames,
                                                   jint frames) {
    std::lock_guard<std::mutex> lock(g_mutex);
    auto* synth = noteBlockFromHandle(handle);
    auto* data = checkedBufferData(env, buffer, offsetFrames, frames);
    if (data == nullptr) return;
    if (synth != nullptr) {
        synth->render(data + offsetFrames * 2, frames);
    } else {
        // 句柄无效也清零，避免上一块音频被反复播放（音频重复）
        std::memset(data + offsetFrames * 2, 0,
                    static_cast<size_t>(frames) * 2 * sizeof(int16_t));
    }
}

}  // extern "C"

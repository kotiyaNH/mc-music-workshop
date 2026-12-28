// 音符盒风格合成引擎（自研合成配方，不含任何游戏原版采样/素材）。
// 触发式衰减：noteOn 后按乐器包络自然衰减完，与游戏里音符盒一致，
// noteOff 不截断（长音自然衰减）。纯 C++ 无 JNI 依赖，可本地编译渲染验证。
//
// v0.1.2 性能重写（修真机播放卡顿）：
// - 正弦查表（4096 点+线性插值）替代每采样 std::sin；
// - 包络改递推乘法（env *= decay），不再每采样 std::exp；
// - 声像增益/相位增量在 noteOn 预计算，渲染内层无 sqrt/除法；
// - 声部上限 160 -> 64 + 偷最安静，衰减到听不见立即释放；
// - 主增益按块计算一次，不再逐采样 sqrt。
// 本地基准（密集触发 174 音/秒、混合乐器）：旧版约 2.4x 实时，
// 新版见 README/汇报数据。
#pragma once

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <cstring>

namespace noteblock {

// 乐器编号与 Kotlin 侧 NoteBlockMapping 保持一致
enum Instrument : int {
    kHarp = 0, kBell = 1, kPling = 2, kGuitar = 3, kBass = 4,
    kBit = 5, kFlute = 6, kChime = 7, kBanjo = 8, kXylophone = 9,
    kCowBell = 10, kBd = 11, kSnare = 12, kHat = 13, kClick = 14,
};

namespace detail {
// 正弦表：进程内只建一次（magic static 线程安全）
inline const std::array<float, 4096>& sineTable() {
    static const std::array<float, 4096> table = [] {
        std::array<float, 4096> t{};
        for (int i = 0; i < 4096; i++) {
            t[i] = std::sin(6.283185307179586f * static_cast<float>(i) / 4096.0f);
        }
        return t;
    }();
    return table;
}

// phase 单位：周。任意实数相位均可。
inline float sine(float phase) {
    const auto& table = sineTable();
    float p = phase - std::floor(phase);
    float pos = p * 4096.0f;
    int i0 = static_cast<int>(pos) & 4095;
    int i1 = (i0 + 1) & 4095;
    float frac = pos - std::floor(pos);
    return table[i0] + (table[i1] - table[i0]) * frac;
}

inline float triangle(float phase) {
    float p = phase - std::floor(phase);
    return p < 0.5f ? (4.0f * p - 1.0f) : (3.0f - 4.0f * p);
}
}  // namespace detail

struct Voice {
    bool active = false;
    int instrument = kHarp;
    int channel = 0;
    float phase = 0.0f;      // 主振荡相位（周）
    float phaseInc = 0.0f;   // 每采样相位增量（周）
    float modPhase = 0.0f;   // FM/颤音/鼓体相位（周）
    float modInc = 0.0f;
    float age = 0.0f;        // 秒（仅用于释放判断，粗粒度推进）
    float amp = 0.0f;        // 力度×通道音量
    float panL = 0.7071f;    // 预计算声像增益
    float panR = 0.7071f;
    // 递推包络：env 主包络，auxA/auxB 谐波或调制衰减，attack 起音（长笛）
    float env = 1.0f;
    float envDecay = 1.0f;
    float auxA = 1.0f;
    float auxADecay = 1.0f;
    float auxB = 1.0f;
    float auxBDecay = 1.0f;
    float attack = 1.0f;
    float attackGain = 1.0f;  // 全乐器起音斜坡 0->1（约 1.5ms）
    float baseAmp = 0.0f;     // 不含通道增益的力度幅值（增益恢复用）
    float noiseState = 0.0f;
    float lpState = 0.0f;
    uint32_t rng = 22222u;
    int pitch = -1;
    bool held = false;       // noteOn 后未 noteOff（长音保持）
    bool pedalHeld = false;  // 已 noteOff 但延音踏板踩着
    float sustain = 0.0f;    // 保持电平（env 衰减下限，0=纯触发式）
    float vibPhase = 0.0f;   // CC1 调制轮颤音相位（周）
    float lastOut = 0.0f;    // 上一采样单声道输出（抢占淡出尾起点）
    // 声部抢占/同音重触发的旧声部淡出尾（约 1.5ms，与 iOS
    // CoreSynth 同口径）：旧波形不硬切到 0，防瞬断 click。
    float fadeSample = 0.0f;
    float fadePanL = 0.0f;
    float fadePanR = 0.0f;
    int fadeRemaining = 0;
    int fadeTotal = 1;
};

class Synth {
  public:
    explicit Synth(int sampleRate)
        : sampleRate_(sampleRate > 0 ? sampleRate : 44100),
          dt_(1.0f / static_cast<float>(sampleRate_)) {
        (void)detail::sineTable();  // 提前建表，不占渲染时间
    }

    void reset() {
        // 3ms 淡出而非硬切（seek/切歌咔哒）；包络衰减到阈值
        // 后 renderVoice 自动释放
        for (auto& v : voices_) {
            if (!v.active) continue;
            v.held = false;
            v.pedalHeld = false;
            v.sustain = 0.0f;
            if (v.env > 0.32f) v.env = 0.32f;
            v.envDecay = std::exp(-300.0f * dt_);
        }
        for (int i = 0; i < 16; i++) {
            pedal_[i] = false;
            channelGain_[i] = 1.0f;
            channelPan_[i] = 0.0f;
            channelBend_[i] = 0.0f;
            modDepth_[i] = 0.0f;
        }
    }

    // 实时通道增益：按比例缩放正在响的声部（长音跟主音量/每轨音量/CC7）
    void setChannelGain(int channel, float gain) {
        if (channel < 0 || channel >= 16) return;
        float clamped = std::clamp(gain, 0.0f, 1.0f);
        if (clamped != channelGain_[channel]) {
            // 按 baseAmp 精确重算：旧版比例缩放时 old≈0 直接跳过，
            // 静音后恢复长音 amp 停在近 0 永无声；old 略超阈值
            // ratio 又可上万倍瞬时饱和
            for (auto& v : voices_) {
                if (v.active && v.channel == channel) {
                    v.amp = v.baseAmp * clamped;
                }
            }
        }
        channelGain_[channel] = clamped;
    }

    // 实时声像：同通道声部统一移到新声像
    void setChannelPan(int channel, float pan) {
        if (channel < 0 || channel >= 16) return;
        float p = std::clamp(pan, -1.0f, 1.0f);
        channelPan_[channel] = p;
        float panL = std::sqrt(0.5f * (1.0f - p));
        float panR = std::sqrt(0.5f * (1.0f + p));
        for (auto& v : voices_) {
            if (v.active && v.channel == channel) {
                v.panL = panL;
                v.panR = panR;
            }
        }
    }

    // 实时弯音：按半音差缩放相位增量（鼓件不弯；长笛颤音 modInc 不缩放）
    void setChannelBend(int channel, float bendSemitones) {
        if (channel < 0 || channel >= 16) return;
        float clamped = std::clamp(bendSemitones, -12.0f, 12.0f);
        float delta = clamped - channelBend_[channel];
        channelBend_[channel] = clamped;
        if (delta == 0.0f) return;
        float ratio = std::pow(2.0f, delta / 12.0f);
        for (auto& v : voices_) {
            if (!v.active || v.channel != channel) continue;
            if (v.instrument >= kBd) continue;
            v.phaseInc *= ratio;
            if (v.instrument == kBell || v.instrument == kChime ||
                v.instrument == kCowBell || v.instrument == kSnare) {
                v.modInc *= ratio;
            }
        }
    }

    // noteOff：长音进入释放衰减；踏板踩着时先挂起，抬踏板再释放。
    // 鼓件为触发式，noteOff 不截断（与游戏一致）。
    void noteOff(int channel, int pitch) {
        for (auto& v : voices_) {
            if (!v.active || v.channel != channel || v.pitch != pitch) continue;
            if (v.instrument >= kBd) continue;
            if (channel >= 0 && channel < 16 && pedal_[channel]) {
                v.pedalHeld = true;
            } else {
                // 长音保持期间 env 已衰减到近 0，松开时先把 env
                // 抬回 sustain 电平再衰减，否则瞬间静音（无释放尾巴）
                if (v.env < v.sustain) v.env = v.sustain;
                v.held = false;
            }
        }
    }

    void setPedal(int channel, bool down) {
        if (channel < 0 || channel >= 16) return;
        pedal_[channel] = down;
        if (!down) {
            for (auto& v : voices_) {
                if (v.active && v.channel == channel && v.pedalHeld) {
                    v.pedalHeld = false;
                    if (v.env < v.sustain) v.env = v.sustain;
                    v.held = false;
                }
            }
        }
    }

    // CC1 调制轮深度 0..1：渲染时对旋律声部加 5.5Hz 颤音
    // （满深度约 ±10 音分），鼓件不颤。Kotlin 侧 chase/seek
    // 同步本值，reset 清零。
    void setModulation(int channel, float depth) {
        if (channel < 0 || channel >= 16) return;
        modDepth_[channel] = std::isfinite(depth)
            ? std::clamp(depth, 0.0f, 1.0f) : 0.0f;
    }

    // renderMix 跳过无声合成器用：无活跃声部且无淡出尾时
    // 整段渲染只是清零+软削波，纯浪费。
    bool hasActiveVoices() const {
        for (const auto& v : voices_) {
            if (v.active || v.fadeRemaining > 0) return true;
        }
        return false;
    }

    void soundsOffChannel(int channel) {
        // 3ms 淡出而非硬切声部（静音/试听清理咔哒）
        for (auto& v : voices_) {
            if (!v.active || v.channel != channel) continue;
            v.held = false;
            v.pedalHeld = false;
            v.sustain = 0.0f;
            if (v.env > 0.32f) v.env = 0.32f;
            v.envDecay = std::exp(-300.0f * dt_);
        }
    }

    // pitch: MIDI 音高 0..127，直接换算频率，不限制游戏 25 音范围；
    // 超出听力/奈奎斯特的做保护（钳到 30Hz..16kHz 并衰减极高音）。
    // gainMultiplier：Kestrel 黑 MIDI 合并增益（同通道同音高同
    // 力度同时刻重复音合一声部，增益按重复数相加，封顶 8 倍）。
    // 不能借道 channelGain 实现：它钳 1.0 且 setChannelGain 会
    // 缩放同通道已有长音，事后恢复又按 baseAmp 重算抹掉合并
    // 增益。故倍率单独乘进本声部 baseAmp：后续 setChannelGain
    // 按 baseAmp*通道增益重算时倍率比例保留，已有长音不受影响。
    void noteOn(int channel, int instrument, int pitch, int velocity,
                float channelGain, float pan, float bendSemitones,
                float gainMultiplier = 1.0f) {
        if (velocity <= 0) return;
        if (channel >= 0 && channel < 16) {
            // 与 Kotlin 侧同步调用口径一致：先把已有声部带到最新值
            setChannelGain(channel, channelGain);
            setChannelPan(channel, pan);
            setChannelBend(channel, bendSemitones);
        }
        // 同通道同音高已有声部：复用重触发，不叠加双声部
        // （用户曲有 274 次同音重叠触发，叠加会忽大忽小）
        Voice* voice = nullptr;
        if (instrument < kBd) {
            for (auto& v : voices_) {
                if (v.active && v.channel == channel && v.pitch == pitch &&
                    v.instrument == instrument) {
                    voice = &v;
                    break;
                }
            }
        }
        if (voice == nullptr) voice = allocate();
        if (voice == nullptr) return;
        float semis = static_cast<float>(pitch - 69) + bendSemitones;
        float freq = 440.0f * std::pow(2.0f, semis / 12.0f);
        freq = std::clamp(freq, 30.0f, 16000.0f);
        float vel = static_cast<float>(std::clamp(velocity, 1, 127)) / 127.0f;
        // 力度曲线与 iOS CoreSynth.velocityTable 同口径：
        // 峰值 0.38*(v/127)^1.35。旧版 0.25+0.75v^2 低力度
        // 地板 0.25，合并 8 倍时低力度音直接顶进 tanh 饱和，
        // 双端动态差数倍；新曲线低力度合并仍留余量。
        float baseAmp = 0.38f * std::pow(vel, 1.35f);
        // 极高音刺耳衰减
        if (freq > 6000.0f) baseAmp *= 6000.0f / freq;
        float multiplier = std::isfinite(gainMultiplier)
            ? std::clamp(gainMultiplier, 1.0f, 8.0f) : 1.0f;
        baseAmp *= multiplier;
        float amp = baseAmp * std::clamp(channelGain, 0.0f, 1.0f);

        // 抢占/重触发：旧声部上一采样作淡出尾起点，1.5ms
        // 线性淡出叠加在新声部上（新声部自身有 1.5ms 起音
        // 斜坡），波形不阶跃到 0，防 click。
        if (voice->active && std::abs(voice->lastOut) > 0.0001f) {
            voice->fadeSample = voice->lastOut;
            voice->fadePanL = voice->panL;
            voice->fadePanR = voice->panR;
            voice->fadeTotal = std::max(
                1, static_cast<int>(sampleRate_ * 0.0015f));
            voice->fadeRemaining = voice->fadeTotal;
        } else {
            voice->fadeRemaining = 0;
        }
        voice->active = true;
        voice->instrument = instrument;
        voice->channel = channel;
        voice->phase = 0.0f;
        voice->phaseInc = freq * dt_;
        voice->modPhase = 0.0f;
        voice->modInc = 0.0f;
        voice->age = 0.0f;
        voice->amp = amp;
        voice->baseAmp = baseAmp;
        voice->attackGain = 0.0f;
        float p = std::clamp(pan, -1.0f, 1.0f);
        voice->panL = std::sqrt(0.5f * (1.0f - p));
        voice->panR = std::sqrt(0.5f * (1.0f + p));
        voice->env = 1.0f;
        voice->auxA = 1.0f;
        voice->auxB = 1.0f;
        voice->attack = 1.0f;
        voice->noiseState = 0.0f;
        voice->lpState = 0.0f;
        voice->pitch = pitch;
        voice->vibPhase = 0.0f;
        voice->lastOut = 0.0f;
        voice->held = instrument < kBd;
        voice->pedalHeld = false;
        // 长音保持电平：按住期间 env 不低于 sustain，松开后才衰减完。
        // 旧版纯触发衰减（harp 4.5/s）让长音 1 秒后只剩约 1%，
        // 听感就是「声音越来越小」。
        voice->sustain = 0.32f;
        voice->rng = 22222u + static_cast<uint32_t>(pitch * 131 + channel * 17 +
                                                    instrument * 7);

        // 各乐器包络衰减率（/秒）与 FM 频率比，noteOn 时换算成递推系数
        float envRate = 4.5f, auxARate = 9.0f, auxBRate = 16.0f;
        switch (instrument) {
            case kHarp: envRate = 4.5f; auxARate = 9.0f; auxBRate = 16.0f; break;
            case kGuitar: envRate = 3.8f; auxARate = 10.0f; auxBRate = 18.0f; break;
            case kBanjo: envRate = 9.0f; auxARate = 14.0f; break;
            case kBass: envRate = 3.2f; auxARate = 8.0f; break;
            case kBell:
                envRate = 1.6f; auxARate = 3.0f; auxBRate = 4.0f;
                voice->modInc = freq * 3.01f * dt_;
                break;
            case kChime:
                envRate = 1.2f; auxARate = 2.5f; auxBRate = 5.0f;
                voice->modInc = freq * 4.16f * dt_;
                break;
            case kCowBell:
                envRate = 5.0f; auxARate = 8.0f;
                voice->modInc = freq * 1.5f * dt_;
                break;
            case kFlute:
                envRate = 1.8f;
                voice->attack = 0.0f;  // 起音递推爬升
                voice->modInc = 5.5f * dt_;  // 颤音 5.5Hz
                break;
            case kPling: envRate = 5.5f; auxARate = 12.0f; break;
            case kBit: envRate = 4.0f; break;
            case kXylophone: envRate = 11.0f; auxARate = 22.0f; break;
            case kBd: envRate = 11.0f; auxARate = 45.0f; break;
            case kSnare:
                envRate = 16.0f; auxARate = 30.0f;
                voice->modInc = 195.0f * dt_;  // 鼓体 195Hz
                break;
            case kHat: envRate = 55.0f; break;
            case kClick:
            default: envRate = 35.0f; break;
        }
        if (instrument == kBell || instrument == kChime ||
            instrument == kFlute) {
            voice->sustain = 0.45f;
        } else if (instrument == kBanjo || instrument == kXylophone ||
                   instrument == kPling) {
            voice->sustain = 0.18f;
        }
        voice->envDecay = std::exp(-envRate * dt_);
        voice->auxADecay = std::exp(-auxARate * dt_);
        voice->auxBDecay = std::exp(-auxBRate * dt_);
    }

    // 渲染 frames 帧立体声浮点交织到 out（软削波前口径，含主增益）。
    // mix=false 先清零该段；mix=true 在已有浮点上累加，供多音色
    // renderMix 把多个 TSF 句柄 + 音符盒求和后统一软削波。
    void renderFloat(float* out, int frames, bool mix) {
        if (out == nullptr || frames <= 0) return;
        if (!mix) {
            std::memset(out, 0,
                        static_cast<size_t>(frames) * 2 * sizeof(float));
        }
        int activeCount = 0;
        bool anyFade = false;
        for (const auto& v : voices_) {
            if (v.active) activeCount++;
            if (v.fadeRemaining > 0) anyFade = true;
        }
        if (activeCount == 0 && !anyFade) return;
        // 有效声部补偿（与 iOS sqrt(8/n) 同口径）：8 声部内
        // 不压，密集段按 sqrt 回退防 tanh 全程饱和；50ms
        // 平滑防声部进出时增益阶跃泵动。主增益近 1：力度
        // 峰值 0.38 已含缩放，旧 0.26 无补偿口径废弃。
        float target = activeCount > 8
            ? std::sqrt(8.0f / static_cast<float>(activeCount))
            : 1.0f;
        float smooth = std::min(
            1.0f, static_cast<float>(frames) /
                      (static_cast<float>(sampleRate_) * 0.05f));
        compGain_ += (target - compGain_) * smooth;
        const float gain = kMasterGain * compGain_;
        for (int i = 0; i < frames; i++) {
            float left = 0.0f;
            float right = 0.0f;
            for (auto& v : voices_) {
                if (v.active) {
                    float sample = renderVoice(v);
                    left += sample * v.panL;
                    right += sample * v.panR;
                }
                if (v.fadeRemaining > 0) {
                    float f = static_cast<float>(v.fadeRemaining) /
                              static_cast<float>(v.fadeTotal);
                    left += v.fadeSample * v.fadePanL * f;
                    right += v.fadeSample * v.fadePanR * f;
                    v.fadeRemaining--;
                }
            }
            out[i * 2] += left * gain;
            out[i * 2 + 1] += right * gain;
        }
    }

    // 渲染 frames 帧立体声 PCM16 交织到 out（先清零该段）。
    void render(int16_t* out, int frames) {
        if (out == nullptr || frames <= 0) return;
        std::memset(out, 0, static_cast<size_t>(frames) * 2 * sizeof(int16_t));
        static thread_local float* scratch = nullptr;
        static thread_local int scratchFrames = 0;
        if (frames > scratchFrames) {
            delete[] scratch;
            scratch = new float[static_cast<size_t>(frames) * 2];
            scratchFrames = frames;
        }
        renderFloat(scratch, frames, false);
        for (int i = 0; i < frames * 2; i++) {
            out[i] = toPcm(softClip(scratch[i]));
        }
    }

  private:
    static constexpr int kMaxVoices = 64;
    static constexpr float kMasterGain = 0.9f;

    int sampleRate_;
    float dt_;
    Voice voices_[kMaxVoices];
    bool pedal_[16] = {};
    float channelGain_[16] = {1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1};
    float channelPan_[16] = {};
    float channelBend_[16] = {};
    float modDepth_[16] = {};
    float compGain_ = 1.0f;  // 有效声部补偿平滑状态

    Voice* allocate() {
        Voice* quietest = nullptr;
        float quietestLevel = 1e9f;
        for (auto& v : voices_) {
            if (!v.active) return &v;
            // 保持中的长音实际电平是 sustain 下限，env 已衰减到近 0；
            // 按 env 判最安静会优先偷掉正在响的长音
            float audibleEnv = (v.held || v.pedalHeld)
                ? std::max(v.env, v.sustain) : v.env;
            float level = v.amp * audibleEnv;
            // 保护保持中长音与起音中声部（与 iOS 抢占评分
            // 同向）：优先偷已释放/衰减尾声部，淡出尾兜底。
            if (v.held || v.pedalHeld) level *= 1.5f;
            if (v.age < 0.02f) level *= 2.0f;
            if (level < quietestLevel) {
                quietestLevel = level;
                quietest = &v;
            }
        }
        return quietest;  // 满了就偷最安静的
    }

    static float softClip(float x) {
        if (!std::isfinite(x)) return 0.0f;
        // 与 native_synth.cpp 同一 tanh 连续软削波、天花板
        // -1dB（0.891，膝点按原比例缩放，零点斜率仍为 1）。
        // 本函数只用于音符盒独立 render（模拟器）；主引擎
        // renderMix 走 native_synth.cpp 的统一 softClip。
        constexpr float kCeiling = 0.794f;  // -2dB 限幅-1+SRC余量-1
        return kCeiling * std::tanh(x / kCeiling);
    }

    static int16_t toPcm(float x) {
        if (!std::isfinite(x)) return 0;
        float clamped = std::clamp(x, -1.0f, 1.0f);
        float v = clamped * 32767.0f;
        // 四舍五入而非截断，低电平不偏置
        return static_cast<int16_t>(v >= 0.0f ? v + 0.5f : v - 0.5f);
    }

    static float noise(Voice& v) {
        v.rng = v.rng * 1664525u + 1013904223u;
        return static_cast<float>((v.rng >> 9) & 0xFFFF) / 32768.0f - 1.0f;
    }

    // 单声部一个采样；推进相位与递推包络，衰减完自动释放。
    float renderVoice(Voice& v) {
        using detail::sine;
        using detail::triangle;
        float sample = 0.0f;
        switch (v.instrument) {
            case kHarp:  // 三角波+谐波，拨弦快速衰减
                sample = 0.75f * triangle(v.phase) +
                         0.35f * sine(v.phase * 2.0f) * v.auxA +
                         0.15f * sine(v.phase * 3.0f) * v.auxB;
                break;
            case kGuitar:  // 更亮的拨弦
                sample = triangle(v.phase) * 0.6f +
                         sine(v.phase * 2.0f) * 0.45f +
                         sine(v.phase * 3.0f) * 0.3f * v.auxA +
                         sine(v.phase * 4.0f) * 0.18f * v.auxB;
                break;
            case kBanjo:  // 短拨弦
                sample = 0.7f * triangle(v.phase) +
                         0.4f * sine(v.phase * 2.0f) * v.auxA;
                break;
            case kBass:  // 正弦+少量谐波
                sample = (sine(v.phase) +
                          0.25f * sine(v.phase * 2.0f) * v.auxA) * 0.95f;
                break;
            case kBell: {  // FM 金属感长衰减
                float mod = sine(v.modPhase) * 2.2f * v.auxA;
                sample = sine(v.phase + mod * 0.08f) * 0.8f +
                         sine(v.phase * 2.76f) * 0.25f * v.auxB;
                break;
            }
            case kChime: {  // 风铃：更高更亮的 FM
                float mod = sine(v.modPhase) * 1.6f * v.auxA;
                sample = sine(v.phase + mod * 0.06f) * 0.7f +
                         sine(v.phase * 4.2f) * 0.2f * v.auxB;
                break;
            }
            case kCowBell: {  // FM 方波感
                float mod = sine(v.modPhase) * 1.2f * v.auxA;
                float sq = sine(v.phase + mod * 0.05f) >= 0.0f ? 0.55f : -0.55f;
                sample = sq + 0.3f * sine(v.phase * 1.5f);
                break;
            }
            case kFlute: {  // 正弦+颤音+呼吸噪声
                // 颤音附加相位（attack 同时兼作颤音深度爬升）
                v.phase += v.phaseInc * 0.004f * sine(v.modPhase) * v.attack;
                float breath = noise(v) * 0.05f;
                v.noiseState += 0.08f * (breath - v.noiseState);
                sample = (sine(v.phase) * 0.85f +
                          sine(v.phase * 2.0f) * 0.12f + v.noiseState) *
                         v.attack;
                // 起音约 25ms 爬满（递推）
                v.attack += (1.0f - v.attack) * 0.001f;
                if (v.attack > 1.0f) v.attack = 1.0f;
                break;
            }
            case kPling: {  // 方波感短促（电钢琴感）
                float s = sine(v.phase);
                float sq = s >= 0.0f ? 0.4f : -0.4f;
                sample = sq + s * 0.55f +
                         sine(v.phase * 3.0f) * 0.12f * v.auxA;
                break;
            }
            case kBit: {  // 方波 + 一阶低通去毛刺
                float p = v.phase - std::floor(v.phase);
                float sq = (p < 0.5f ? 0.5f : -0.5f);
                v.lpState += 0.35f * (sq - v.lpState);
                sample = v.lpState * 1.4f;
                break;
            }
            case kXylophone:  // 木质敲击短衰减
                sample = sine(v.phase) * 0.9f +
                         sine(v.phase * 3.9f) * 0.3f * v.auxA;
                break;
            case kBd:  // 底鼓：正弦频率下滑（auxA 为下滑包络）
                v.phase += v.phaseInc * 2.2f * v.auxA;
                sample = sine(v.phase) * 1.1f;
                break;
            case kSnare: {  // 军鼓：噪声+195Hz 体
                float n = noise(v);
                v.noiseState += 0.45f * (n - v.noiseState);
                float body = sine(v.modPhase) * v.auxA * 0.7f;
                sample = (n - v.noiseState) * 0.75f + body;
                break;
            }
            case kHat: {  // 踩镲：高通噪声极短
                float n = noise(v);
                v.noiseState += 0.12f * (n - v.noiseState);
                sample = (n - v.noiseState) * 0.55f;
                break;
            }
            case kClick:
            default:  // 木质 click
                sample = sine(v.phase) * 0.8f;
                break;
        }
        float envLevel = v.env;
        if ((v.held || v.pedalHeld) && envLevel < v.sustain) {
            envLevel = v.sustain;
        }
        // 全乐器 1.5ms 起音斜坡：旧版除长笛外 phase=0 首采样
        // 即阶跃（如 triangle(0)=-1），每音起音咔哒；偷声部/
        // 重触发同样从 0 爬升，不硬切旧波形
        if (v.attackGain < 1.0f) {
            v.attackGain = std::min(1.0f, v.attackGain + dt_ / 0.0015f);
        }
        float out = sample * envLevel * v.amp * v.attackGain;
        // CC1 颤音：相位增量按 5.5Hz 正弦微调（满深度
        // ±0.6% ≈ ±10 音分），只作用旋律声部。
        float vibFactor = 1.0f;
        if (v.instrument < kBd && v.channel >= 0 && v.channel < 16 &&
            modDepth_[v.channel] > 0.0f) {
            v.vibPhase += 5.5f * dt_;
            if (v.vibPhase > 1.0f) v.vibPhase -= std::floor(v.vibPhase);
            vibFactor = 1.0f + modDepth_[v.channel] * 0.006f *
                                   detail::sine(v.vibPhase);
        }
        v.phase += v.phaseInc * vibFactor;
        if (v.phase > 1e6f) v.phase -= std::floor(v.phase);
        v.modPhase += v.modInc;
        if (v.modPhase > 1e6f) v.modPhase -= std::floor(v.modPhase);
        v.env *= v.envDecay;
        v.auxA *= v.auxADecay;
        v.auxB *= v.auxBDecay;
        v.age += dt_;
        // 衰减到听不见（约 -62dB）立即释放，省 CPU；
        // 按住/踏板保持的长音不释放（上限 30 秒防泄漏）
        bool sustaining = (v.held || v.pedalHeld) && v.sustain > 0.0f;
        if ((!sustaining && v.age > 0.03f && v.env * v.amp < 0.0008f) ||
            v.age > 30.0f) {
            v.active = false;
        }
        v.lastOut = v.active ? out : 0.0f;
        return out;
    }
};

}  // namespace noteblock

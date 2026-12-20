# 内置音色采样说明（MC 音乐工坊 v0.2.0）

全部采样来自 CC0 采样库 **VCSL**（github.com/sgossner/VCSL）与 **VSCO-2-CE**
（github.com/sgossner/VSCO-2-CE），两仓根目录 `LICENSE` 均为 CC0 1.0 Universal
（https://raw.githubusercontent.com/sgossner/VCSL/master/LICENSE 、
https://raw.githubusercontent.com/sgossner/VSCO-2-CE/master/LICENSE ）：
作者已放弃版权，可自由使用、修改、再分发，包括商业用途，无需署名。
**未使用任何 Mojang 原版采样。**

## 清单

| id | 乐器 | 来源仓库 | 原始文件路径 | 文件名音名 | 文件名解析 MIDI | 实测基频 | 建议 base MIDI | 时长 | 大小 |
|---|---|---|---|---|---|---|---|---|---|
| harp | 音乐会竖琴 pluck | VCSL | `Chordophones/Composite Chordophones/Concert Harp/KSHarp_F4_mf1.wav` | F4 | 65 | 348.9 Hz | **65** | 1.80 s | 79,458 B |
| bass | 独奏低音提琴 pizz | VSCO-2-CE | `Strings/Solo Contrabass/Pizz/BKCtbss_Pizz_F#0_v3_rr1.wav` | F#0 | 30 | 91.2 Hz | **42** | 1.80 s | 79,458 B |
| guitar | Strumstick 指弹（见注 1） | VCSL | `Chordophones/Composite Chordophones/Strumstick/Finger/Strumstick_Finger_Str3_Main_F#3_vl2_rr1.wav` | F#3 | 54 | 370.1 Hz | **66** | 1.80 s | 79,458 B |
| bell | 钟琴 glockenspiel（中力度） | VCSL | `Idiophones/Struck Idiophones/Glockenspiel/glock_medium_G4_01.wav` | G4 | 67 | 787.6 Hz | **79** | 1.80 s | 79,458 B |
| flute | 长笛 sustain 无颤音 | VSCO-2-CE | `Woodwinds/Flute/susNV/LDFlute_susNV_A3_v3_1.wav` | A3 | 57 | 440.1 Hz | **69** | 1.80 s | 79,560 B |
| bd | Bass Drum 1（中力度） | VCSL | `Membranophones/Struck Membranophones/Bass Drum 1/BDrumNew_hit_v5_rr1_Sum.wav` | — | 0 | — | **0** | 1.00 s | 44,178 B |
| snare | Snare Drum, Modern 1（响弦开） | VCSL | `Membranophones/Struck Membranophones/Snare Drum, Modern 1/Snare2_HitSN_v5_rr1_Mid.wav` | — | 0 | — | **0** | 0.50 s | 22,128 B |
| hat | Hi-Hat Cymbal 闭镲击打 | VCSL | `Idiophones/Struck Idiophones/Hi-Hat Cymbal/HiHat_HitC_v3_rr1_Mid.wav` | — | 0 | — | **0** | 0.30 s | 13,310 B |

8 个 wav 合计 **477,008 字节（约 466 KiB）**。

## 注

1. **guitar 无真吉他源**：经 GitHub git-trees 全仓检索，VCSL 与 VSCO-2-CE 均无
   guitar / nylon / classical / ukulele 采样。故用 VCSL 里最接近的指弹拨弦乐器
   Strumstick（手指拨弦）替代，音色为明亮拨弦、接近尼龙吉他拨弦听感；
   如以后找到 CC0 真吉他单音可直接替换 `guitar.wav`（保持 base MIDI 66 附近选音）。
2. **文件名八度与实际音高不一致（重要）**：上表「文件名解析 MIDI」按 F#4=66
   （C4=60）从文件名音名解析；但 FFT 实测基频显示 bass / guitar / bell / flute
   的实际音高比文件名高一个八度（源库的记谱/移调乐器命名习惯，如钟琴记谱音
   实际高八度发声），只有 harp 与文件名一致。**播放变调请用「建议 base MIDI」
   一列**（实测基频取整：harp 65、bass 42、guitar 66、bell 79、flute 69，
   鼓为 0 不变调），否则这四件会整体低一个八度。bass 实测 91.2 Hz 约比
   F#2（92.5 Hz）低 25 音分，为 pizz 起音音高沉降，base 仍取 42。

## 处理方式（ffmpeg）

原始文件经 GitHub API contents 接口定位后，用 raw.githubusercontent.com 单文件下载
（未整仓 clone）。每件统一处理：

- 去静音头：`silenceremove=start_periods=1:start_threshold=-50dB`；
- 裁剪：有音高乐器 1.8 s、bd 1.0 s、snare 0.5 s、hat 0.3 s；
- 淡入 5 ms 防咔哒；淡出（qsin 曲线）：有音高乐器末 0.30 s、bd 末 0.20 s、
  snare 末 0.15 s、hat 末 0.08 s；
- 立体声按 0.5·L + 0.5·R 下混单声道，重采样 22050 Hz；
- 峰值归一化到 −1.0 dBFS（两遍 volumedetect 测峰后加增益：
  harp +21.9 dB、bass +25.8 dB、guitar +12.2 dB、bell +28.4 dB、flute +20.6 dB、
  bd +9.3 dB、snare +21.7 dB、hat +24.4 dB）；
- 输出 16-bit PCM WAV（pcm_s16le / 22050 Hz / 单声道）。

校验：8 个文件均经 ffprobe 确认 codec=pcm_s16le、sample_rate=22050、channels=1、
bits=16，ffmpeg 全量解码无错误，成品峰值均为 −1.0 dBFS，起音（1% 峰值阈值）
均在 1 ms 内，成品 FFT 基频与上表一致。
